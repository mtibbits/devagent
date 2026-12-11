#!/usr/bin/env bash
# scripts/lib/question-actions.sh — #962: the one home of the operator-question
# format. hold.sh and next.sh call these functions and never re-spell a rule:
# the question-file grammar, the renderer that writes both the open record and
# the question STUCK, the number, the open-record finder, the hold-line reader,
# the questions/.lock, the no-clobber publish, and the option-tag registry.
# #1244 adds the read side of an answer (a question's state, a key of its
# `## Answer` block, the list of an issue's questions, the answer a step has
# yet to act on, the line that finishes an answer), the report of what waits on
# the operator that `where` and `status` print, and the perform for a caller
# that holds the lock.
#
# #1279: hooks/lib/rehydrate.sh re-spells where.sh's question readers; change both
# together (tests/session-rehydrate-equiv.bats compares them).
#
# Sourced only. Sourcing prints nothing and sets no shell option. Every
# function returns a status and never exits. Requires paths.sh, io.sh and
# checklist.sh (stuck_header_value, stuck_kind, stuck_render);
# question_action_perform and question_action_perform_held also need config.sh
# (issue_dir_for), and question_report_parked needs it for project_devdoc_dir.
#
# Question file (spec §5.3): CR stripped; the only `## ` headings are
# `## Question`, `## Impediment`, `## Options`, `## Evidence`, each once, in that
# order, each with a non-blank line, and only blank lines before the first.
# Every non-blank `## Options` line is an option (QUESTION_OPTION_RE).

# One option line: id, `(recommended)`, an optional `[tag: value]`, the text.
# shellcheck disable=SC2016  # the backticks are literal markdown
QUESTION_OPTION_RE='^- `([a-z0-9][a-z0-9-]{0,31})`( \(recommended\))?( \[([a-z][a-z0-9-]{0,31}): ([^]]+)\])? ([^[:space:]].*)$'
# The answer line, read back only after the `## How to answer` heading.
QUESTION_ANSWER_RE='^/devagent:answer [^ ]+ [^ ]+ ([0-9]{2,4}) ([a-z0-9][a-z0-9-]{0,31})$'
QUESTION_SECTIONS=(Question Impediment Options Evidence)
# The checklist log wording the hold writes and the readers match: park.sh's
# entry prefix (an ERE) and the hold's proof that its line was appended.
QUESTION_PARK_ENTRY_RE='^- [0-9-]+ [0-9:]+  park: issue parked'
QUESTION_HOLD_LOGGED='hold line written for question'
# A hold's park entry, up to its number: anchored where park.sh writes it (the
# optional row note, then the hold's `operator question`), so a free-text
# reason further along the line is never read as a number. Group 2 is the NN.
QUESTION_PARK_Q_RE="${QUESTION_PARK_ENTRY_RE}"'( \(row [0-9]+ [^ ]+ was \[.\]\))?: operator question'
# A step's hold-line entry, anchored at the log's `<step>: ` field.
QUESTION_HOLD_ENTRY_RE="^- [0-9-]+ [0-9:]+  [^ :]+: $QUESTION_HOLD_LOGGED"
# #1244: the log wording of a step that acted on its answer
# (`<step>: acted on question <NN> (<option id>|text)`), and that entry up to
# the phrase, anchored as the hold line's is. A reader appends ` <NN> \(`.
QUESTION_ACTED_LOGGED='acted on question'
QUESTION_ACTED_ENTRY_RE="^- [0-9-]+ [0-9:]+  [^ :]+: $QUESTION_ACTED_LOGGED"

# ---- parsing --------------------------------------------------------------

# _question_load: read a question body from stdin into globals.
#   _QL_ORDER   headings in file order (duplicates repeated)
#   _QL_BODY[h] the section's lines, normalised: CR stripped, blank-only lines
#               emptied, leading and trailing blank lines dropped, runs of
#               blank lines collapsed to one
#   _QL_PRE     1 when a non-blank line precedes the first heading
_question_load() {
  local line cur="" have=0
  _QL_ORDER=()
  _QL_PRE=0
  declare -gA _QL_BODY=()
  declare -gA _QL_RAW=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line//$'\r'/}"
    if [[ "$line" == "## "* ]]; then
      cur="${line#"## "}"
      # A bare `## ` is still a heading, and never a valid one: it must not
      # become an empty array subscript.
      [[ -n "$cur" ]] || cur="(empty)"
      _QL_ORDER+=("$cur")
      _QL_RAW[$cur]="${_QL_RAW[$cur]-}"
      continue
    fi
    [[ "$line" =~ ^[[:space:]]*$ ]] && line=""
    if (( ${#_QL_ORDER[@]} == 0 )); then
      [[ -z "$line" ]] || _QL_PRE=1
      continue
    fi
    _QL_RAW[$cur]+="$line"$'\n'
  done
  local h out l blank
  for h in "${!_QL_RAW[@]}"; do
    out="" blank=0 have=0
    while IFS= read -r l; do
      if [[ -z "$l" ]]; then
        (( have )) && blank=1
        continue
      fi
      (( blank )) && out+=$'\n'
      out+="$l"$'\n'
      blank=0 have=1
    done <<< "${_QL_RAW[$h]}"
    _QL_BODY[$h]="$out"
  done
}

# _question_check: validate what _question_load read. Sets _QV_ERR to the
# refusal id (empty when valid), _QV_REC to the recommended id and _QV_IDS to
# every option id in file order. Runs under LC_ALL=C.
_question_check() {
  local LC_ALL=C
  local h i line id tag val rc
  _QV_ERR="" _QV_REC="" _QV_IDS=()
  declare -A seen_h=() seen_id=()
  (( _QL_PRE == 0 )) || { _QV_ERR=heading; return 2; }
  for h in "${_QL_ORDER[@]}"; do
    case "$h" in Question|Impediment|Options|Evidence) ;; *) _QV_ERR=heading; return 2 ;; esac
    [[ -z "${seen_h[$h]-}" ]] || { _QV_ERR=heading; return 2; }
    seen_h[$h]=1
  done
  for h in "${QUESTION_SECTIONS[@]}"; do
    [[ -n "${seen_h[$h]-}" ]] || { _QV_ERR=section; return 2; }
  done
  for i in 0 1 2 3; do
    [[ "${_QL_ORDER[$i]}" == "${QUESTION_SECTIONS[$i]}" ]] || { _QV_ERR=heading; return 2; }
  done
  [[ -n "${_QL_BODY[Options]}" ]] || { _QV_ERR=option; return 2; }
  for h in "${QUESTION_SECTIONS[@]}"; do
    [[ -n "${_QL_BODY[$h]}" ]] || { _QV_ERR=section; return 2; }
  done
  local -a tags=() vals=()
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    [[ "$line" =~ $QUESTION_OPTION_RE ]] || { _QV_ERR=option; return 2; }
    # A mark or tag that missed the grammar must not pass as option text: the
    # text never starts with `(recommended)` or `[`.
    [[ "${BASH_REMATCH[6]}" != "(recommended)"* && "${BASH_REMATCH[6]}" != "["* ]] \
      || { _QV_ERR=option; return 2; }
    id="${BASH_REMATCH[1]}"
    [[ -z "${seen_id[$id]-}" ]] || { _QV_ERR=option-id; return 2; }
    seen_id[$id]=1
    _QV_IDS+=("$id")
    if [[ -n "${BASH_REMATCH[2]}" ]]; then
      [[ -z "$_QV_REC" ]] || { _QV_ERR=recommended; return 2; }
      _QV_REC="$id"
    fi
    if [[ -n "${BASH_REMATCH[3]}" ]]; then
      tags+=("${BASH_REMATCH[4]}")
      vals+=("${BASH_REMATCH[5]}")
    fi
  done <<< "${_QL_BODY[Options]}"
  [[ -n "$_QV_REC" ]] || { _QV_ERR=recommended; return 2; }
  for i in "${!tags[@]}"; do
    tag="${tags[$i]}" val="${vals[$i]}"
    rc=0
    question_action_check "$tag" "$val" || rc=$?
    case "$rc" in
      0) ;;
      2) _QV_ERR=tag; return 2 ;;
      *) _QV_ERR="tag-check"; return 2 ;;
    esac
  done
  return 0
}

# _question_print_body: the four sections from _QL_BODY in canonical order —
# `## <name>`, a blank line, the section, and a blank line between sections.
_question_print_body() {
  local h first=1
  for h in "${QUESTION_SECTIONS[@]}"; do
    [[ -n "${_QL_BODY[$h]-}" ]] || continue
    (( first )) || printf '\n'
    printf '## %s\n\n%s' "$h" "${_QL_BODY[$h]}"
    first=0
  done
}

# ---- the public readers -----------------------------------------------------

# question_validate <file>: 0, or 2 with the refusal id on stdout.
question_validate() {
  [[ -f "$1" && -r "$1" ]] || { _QV_ERR=question-file; printf '%s\n' "$_QV_ERR"; return 2; }
  _question_load < "$1"
  _question_check || { printf '%s\n' "$_QV_ERR"; return 2; }
  return 0
}

# question_render <file> <project> <issue> <step> <N> <reason> <last-good> <NN> <created>
# The STUCK (and open record) text on stdout: the header, a blank line, the
# file's four sections, `## How to answer` and the answer block. 2 (with the
# refusal id on stdout) when the file is not a valid question. The header is
# checklist.sh's stuck_render with kind `question` (#972), so every STUCK
# writer shares one header.
question_render() {
  local file="$1" project="$2" issue="$3" step="$4" num="$5" reason="$6"
  local last_good="${7:-(none)}" nn="$8" created="$9" others="" id
  [[ "$nn" =~ ^[0-9]{2,4}$ ]] || { printf 'number\n'; return 2; }
  question_validate "$file" > /dev/null || { printf '%s\n' "$_QV_ERR"; return 2; }
  for id in "${_QV_IDS[@]}"; do
    [[ "$id" == "$_QV_REC" ]] && continue
    others+="${others:+, }$id"
  done
  stuck_render "$num" "$step" "$reason" "$last_good" "$created" question
  printf '\n'
  _question_print_body
  printf '\n## How to answer\n\n/devagent:answer %s %s %02d %s\nOther options: %s\n' \
    "$project" "$issue" "$((10#$nn))" "$_QV_REC" "${others:-(none)}"
}

# question_body <record-or-STUCK>: the four sections, as the renderer wrote them.
question_body() {
  [[ -f "$1" ]] || return 1
  _question_load < <(awk '
    { sub(/\r$/, "") }
    /^## How to answer$/ { exit }
    /^## / { on = 1 }
    on' "$1")
  _question_print_body
}

question_reason() { stuck_header_value "$1" Reason; }

# question_step_row <file>: the `Step:` header as written (`5 improve`).
question_step_row() {
  local v
  v="$(stuck_header_value "$1" Step)"
  [[ -n "$v" ]] || return 1
  printf '%s\n' "$v"
}

# question_step <file>: the step NAME of the `Step:` header (`5 improve` → improve).
question_step() {
  local v
  v="$(question_step_row "$1")" || return 1
  printf '%s\n' "${v##* }"
}

# question_answer_line <file>: the answer line, read only after the
# `## How to answer` heading (a quoted answer line in a section never counts).
question_answer_line() {
  local LC_ALL=C line on=0
  [[ -f "$1" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    if (( ! on )); then
      [[ "$line" == "## How to answer" ]] && on=1
      continue
    fi
    if [[ "$line" =~ $QUESTION_ANSWER_RE ]]; then
      printf '%s\n' "$line"
      return 0
    fi
  done < "$1"
  return 1
}

# question_number <file>: the NN of the answer line.
question_number() {
  local LC_ALL=C line
  line="$(question_answer_line "$1")" || return 1
  [[ "$line" =~ $QUESTION_ANSWER_RE ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

# ---- the answer block (#1244) ----------------------------------------------
# The block's format is #964's. These readers use three of its keys, `Option:`,
# `Text:` and `Done:`, each written `<Key>:` and padded to 13 columns.

# _question_scan <file> [<Key>]: the ONE reader of a `## Answer` block. CR is
# stripped; the block is every line after the first line equal to `## Answer`,
# and `^<Key>:[ ]+([^ ].*)$` is matched only there (a label with only padding
# after it has no value). Sets _QS_STATE — `open`: no
# such line; `unfinished`: the line and no `Done:` match; `done`: a `Done:`
# match — and _QS_VALUE, the first <Key> match (empty when there is none or no
# <Key> was given). Returns 1, both empty, for a file it cannot read (missing,
# a directory, no permission). The globals belong to the shell that called it:
# never read them across a `$( ... )`.
_question_scan() {
  local LC_ALL=C key="${2:-}" line on=0 fin=0
  local val_re='^[ ]+([^ ].*)$' done_re='^Done:[ ]+[^ ]'
  local -a body=()
  _QS_STATE="" _QS_VALUE=""
  [[ -f "$1" && -r "$1" ]] || return 1
  mapfile -t body 2>/dev/null < "$1" || return 1
  for line in "${body[@]}"; do
    line="${line//$'\r'/}"
    if (( ! on )); then
      [[ "$line" != "## Answer" ]] || on=1
      continue
    fi
    [[ ! "$line" =~ $done_re ]] || fin=1
    if [[ -n "$key" && -z "$_QS_VALUE" && "$line" == "$key:"* && "${line#"$key:"}" =~ $val_re ]]; then
      _QS_VALUE="${BASH_REMATCH[1]}"
    fi
  done
  if (( ! on )); then
    _QS_STATE=open
  elif (( fin )); then
    _QS_STATE="done"
  else
    _QS_STATE=unfinished
  fi
  return 0
}

# question_state <file>: `open`, `unfinished` or `done`, as _question_scan
# reads it. For a file it cannot read it prints nothing and returns 1; a caller
# treats that as unfinished, never as open.
question_state() {
  _question_scan "$1" || return 1
  printf '%s\n' "$_QS_STATE"
}

# question_answer_value <file> <Key>: the first `<Key>:` value after the
# `## Answer` line, or nothing. Always returns 0.
question_answer_value() {
  _question_scan "$1" "${2:-}" || return 0
  [[ -z "$_QS_VALUE" ]] || printf '%s\n' "$_QS_VALUE"
}

# question_answered <file>: 0 iff the question's state is not `open`. An exact
# `## Answer` line decides (question_state), and a file whose state cannot be
# read counts as answered: "cannot tell" is never "open".
question_answered() { ! _question_scan "$1" || [[ "$_QS_STATE" != open ]]; }

# question_finish_line <project> <issue> <NN>: the ONE spelling of the line
# that finishes an answer, `/devagent:answer <project> <issue> <NN> --finish`.
# With no <NN> (a STUCK with no answer line) it prints a pointer to the STUCK's
# `## How to answer` section instead and returns 1.
question_finish_line() {
  if [[ -z "${3:-}" ]]; then
    printf '%s\n' "(no answer line; read the STUCK's ## How to answer section)"
    return 1
  fi
  printf '/devagent:answer %s %s %s --finish\n' "$1" "$2" "$3"
}

# question_open_record <issue-dir> <step>: the path of the highest-numbered open
# in-session record for <step> — named `NN-<step>.md`, no `Blocking: no` header
# line, state `open` (question_state) — or nothing.
question_open_record() {
  local dir="$1/questions" step="$2" f name nn best="" bestn=-1
  [[ -d "$dir" ]] || return 0
  for f in "$dir"/*.md; do
    [[ -f "$f" ]] || continue
    name="${f##*/}"
    nn="${name%%-*}"
    [[ "$nn" =~ ^[0-9]{2,4}$ && "$name" == "$nn-$step.md" ]] || continue
    [[ "$(stuck_header_value "$f" Blocking)" == no ]] && continue
    question_answered "$f" && continue
    if (( 10#$nn > bestn )); then bestn=$((10#$nn)); best="$f"; fi
  done
  [[ -z "$best" ]] || printf '%s\n' "$best"
}

# question_list <issue-dir>: one line per question, sorted by number as an
# integer (equal numbers: the STUCK, then the records in name order):
#   <state><TAB><NN><TAB><step><TAB>blocking|notify-only<TAB><path>
# It lists the question STUCK (stuck_kind reads `question`) and every
# questions/<NN>-*.md whose <NN> is two to four digits, and leaves out an open
# record with the STUCK's number (the hold's takeover leftover). <state> is
# question_state's, or `unfinished` for a file it cannot read. <NN> is a
# record's file-name number and the STUCK's question_number, else `-` (sorted
# first). <step> is the `Step:` header's name; for a record with no readable
# header, its file name's; else `-`. `notify-only` iff the header has
# `Blocking: no`. No field is empty. 1 when <issue-dir> is not a directory, or
# when it has a `questions` entry that is not a directory it can list: "cannot
# tell" is never "no questions".
question_list() {
  local d="$1" f name nn snn="" state step kind key i j word='^[^[:space:]]+$'
  local -a files=() nums=() names=() keys=() rows=()
  [[ -d "$d" ]] || return 1
  if [[ -e "$d/questions" || -L "$d/questions" ]]; then
    [[ -d "$d/questions" && -r "$d/questions" && -x "$d/questions" ]] || return 1
  fi
  if [[ -e "$d/STUCK" || -L "$d/STUCK" ]] && [[ "$(stuck_kind "$d")" == question ]]; then
    snn="$(question_number "$d/STUCK")" || snn=""
    files+=("$d/STUCK") nums+=("${snn:--}") names+=("")
  fi
  for f in "$d/questions"/*.md; do
    [[ -e "$f" || -L "$f" ]] || continue
    name="${f##*/}" nn="${name%%-*}"
    [[ "$nn" =~ ^[0-9]{2,4}$ && "$name" == "$nn-"*.md ]] || continue
    name="${name#"$nn-"}"
    files+=("$f") nums+=("$nn") names+=("${name%.md}")
  done
  for i in "${!files[@]}"; do
    f="${files[$i]}" nn="${nums[$i]}"
    if _question_scan "$f"; then state="$_QS_STATE"; else state=unfinished; fi
    # The takeover leftover: an open record with the STUCK's number.
    if [[ "$f" != "$d/STUCK" && "$state" == open && -n "$snn" ]] && (( 10#$nn == 10#$snn )); then
      continue
    fi
    step="$(question_step "$f" 2>/dev/null)" || step=""
    [[ "$step" =~ $word ]] || step="${names[$i]}"
    [[ "$step" =~ $word ]] || step=-
    kind=blocking
    [[ "$(stuck_header_value "$f" Blocking)" != no ]] || kind=notify-only
    key=-1
    [[ "$nn" == - ]] || key=$((10#$nn))
    # A stable insertion: no sort(1), and equal numbers keep their order.
    j=${#keys[@]}
    while (( j > 0 && keys[j - 1] > key )); do
      keys[j]="${keys[j - 1]}" rows[j]="${rows[j - 1]}"
      j=$((j - 1))
    done
    keys[j]="$key" rows[j]="$state"$'\t'"$nn"$'\t'"$step"$'\t'"$kind"$'\t'"$f"
  done
  (( ${#rows[@]} == 0 )) || printf '%s\n' "${rows[@]}"
  return 0
}

# question_unfinished_record <issue-dir> <step>: the lowest-numbered blocking
# record of <step> — named `<NN>-<step>.md`, question_open_record's rule, so
# the ask, hold.sh's refusal and next's stop never disagree on a record — whose
# answer is unfinished or that cannot be read. Sets _QU_STATE (`unfinished` or
# `unreadable`; empty when there is none), _QU_NN and _QU_PATH: call it bare,
# never inside `$( ... )`. The list reports a file it cannot read as
# unfinished; _question_scan tells the two apart. 1 when the list fails.
question_unfinished_record() {
  local list state nn blocking path
  _QU_STATE="" _QU_NN="" _QU_PATH=""
  list="$(question_list "$1")" || return 1
  while IFS=$'\t' read -r state nn _ blocking path; do
    [[ "$state" == unfinished && "$blocking" == blocking && "${path##*/}" == "$nn-$2.md" ]] || continue
    _question_scan "$path" || state=unreadable
    _QU_STATE="$state" _QU_NN="$nn" _QU_PATH="$path"
    return 0
  done <<< "$list"
  return 0
}

# answer_for_step <issue-dir> <step> [--blocking | --notify-only]: the answer
# <step> has yet to act on, as `<record path><TAB><option id>`, with `(none)`
# for an answer that names no option. Of question_list's records (never the
# STUCK) whose step is <step> and whose state is `done` — with --blocking only
# the blocking ones, with --notify-only only the notify-only ones — it takes
# the highest number. If <issue-dir>/checklist.md holds that number's acted-on
# entry it prints nothing: the newest answer hides every older one, acted on
# or not. Returns 0; 2, printing nothing, unless it is given two arguments or
# two and one of the flags; 1, printing nothing, when the list fails, when
# checklist.md is there and cannot be read (a missing one holds no entry), or
# when the answer's `Option:` value is not an option id.
answer_for_step() {
  local d="${1:-}" step="${2:-}" want="" list state nn st kind path best="" bestn="" opt rc=0
  (( $# == 2 || $# == 3 )) || return 2
  case "${3-}" in
    --blocking) want=blocking ;;
    --notify-only) want=notify-only ;;
    *) (( $# == 2 )) || return 2 ;;
  esac
  list="$(question_list "$d")" || return 1
  # The list is in number order, so the last match is the highest number.
  while IFS=$'\t' read -r state nn st kind path; do
    [[ "$state" == "done" && "$st" == "$step" && "${path##*/}" != STUCK ]] || continue
    [[ -z "$want" || "$kind" == "$want" ]] || continue
    best="$path" bestn="$nn"
  done <<< "$list"
  [[ -n "$best" ]] || return 0
  # The entry is keyed on the number as the file name pads it and on the `(`
  # after it: `2` is not `02`, and neither is `020`.
  grep -Eq "$QUESTION_ACTED_ENTRY_RE $bestn \\(" "$d/checklist.md" 2>/dev/null || rc=$?
  # grep's 0: acted on. Its 1: not acted on. Its 2 or more: it could not read
  # the log, which is "not acted on" only when there is no checklist.md; one
  # that is there and unreadable is "cannot tell", never an answer to act on.
  (( rc != 0 )) || return 0
  if (( rc > 1 )) && [[ -e "$d/checklist.md" ]]; then
    return 1
  fi
  opt="$(question_answer_value "$best" Option)"
  # An option id has the options grammar's shape (QUESTION_OPTION_RE), and
  # `(none)` is a text-only answer; any other value is "cannot tell", never
  # forwarded to the step.
  [[ -z "$opt" || "$opt" == "(none)" || "$opt" =~ ^[a-z0-9][a-z0-9-]{0,31}$ ]] || return 1
  printf '%s\t%s\n' "$best" "${opt:-(none)}"
}

# ---- what waits on the operator (#1244) ------------------------------------

# question_present <issue-dir>: 0 iff the directory has a STUCK or a
# `questions` entry (of any shape, a dangling link included): something
# question_list could list, or would refuse to. Bash file tests only, so a display calls it before anything that
# forks.
question_present() {
  [[ -e "$1/STUCK" || -L "$1/STUCK" || -e "$1/questions" || -L "$1/questions" ]]
}

# question_report <project> <issue> <issue-dir> <indent>: what waits on the
# operator in one issue, from question_list and in its order. Every line
# starts with <indent>, and a detail line takes two more spaces:
#   held: <issue> question <NN> at <step> [<row mark>]: <STUCK path>
#     Reason: <the Reason: value | (no reason)>
#     Answer: <the `## How to answer` line | (no answer line)>
#   open question: <issue> <NN> at <step>[ (notify-only)]: <record path>
#   unfinished answer: <issue> <NN> at <step>: <path>
#     Finish: <question_finish_line>
#   unreadable question: <issue> <NN>: <path>
# The question STUCK is `held:` in every state; once it is answered its
# `Finish:` line stands in place of `Answer:`. <row mark> is the glyph of the
# row its `Step:` names in the active revision block, or `no row`. A record
# that is done has no line, and neither has a STUCK of another kind. The list
# calls a file it cannot read unfinished, so each unfinished entry is probed
# (question_state), and one that cannot be read is `unreadable question:`.
# <NN> and <step> are the list's fields, `-` where it has none. Writes
# nothing. Returns 0; 1, printing nothing, when the list fails.
question_report() {
  local project="$1" issue="$2" d="$3" ind="$4" list state nn step kind path mark reason note
  list="$(question_list "$d")" || return 1
  [[ -n "$list" ]] || return 0
  while IFS=$'\t' read -r state nn step kind path; do
    if [[ "$state" == unfinished ]] && ! _question_scan "$path"; then
      printf '%sunreadable question: %s %s: %s\n' "$ind" "$issue" "$nn" "$path"
    elif [[ "${path##*/}" == STUCK ]]; then
      mark="no row"
      if [[ -f "$d/checklist.md" ]]; then
        mark="$(checklist_active_step_state_by_name "$d/checklist.md" "$step" 2>/dev/null)" || mark="no row"
      fi
      reason="$(question_reason "$path" || true)"
      printf '%sheld: %s question %s at %s [%s]: %s\n' "$ind" "$issue" "$nn" "$step" "$mark" "$path"
      printf '%s  Reason: %s\n' "$ind" "${reason:-(no reason)}"
      if [[ "$state" == open ]]; then
        printf '%s  Answer: ' "$ind"
        question_answer_line "$path" || printf '(no answer line)\n'
      else
        # The list's `-` is no number: the builder then prints its pointer.
        [[ "$nn" != - ]] || nn=""
        printf '%s  Finish: ' "$ind"
        question_finish_line "$project" "$issue" "$nn" || true
      fi
    elif [[ "$state" == open ]]; then
      note=""
      [[ "$kind" == blocking ]] || note=" ($kind)"
      printf '%sopen question: %s %s at %s%s: %s\n' "$ind" "$issue" "$nn" "$step" "$note" "$path"
    elif [[ "$state" == unfinished ]]; then
      printf '%sunfinished answer: %s %s at %s: %s\n' "$ind" "$issue" "$nn" "$step" "$path"
      printf '%s  Finish: ' "$ind"
      question_finish_line "$project" "$issue" "$nn" || true
    fi
  done <<< "$list"
  return 0
}

# question_report_parked [--devdoc <dir>] <project> <indent> <issue>...:
# question_report for each parked <issue> that has something to list
# (question_present), in the order given. With no issue it returns at once.
# Otherwise the project's devdoc directory is read once for them all
# (project_devdoc_dir, a python3 run; its message is dropped, and when it
# fails nothing is printed), and an issue's directory is <devdoc>/<issue>, as
# issue_dir_for derives it. A caller that already holds that directory gives
# it with --devdoc, and no read is made. Returns 0; 1 when a report failed (the
# others are still printed).
question_report_parked() {
  local devdoc="" project ind issue d rc=0
  if [[ "${1-}" == --devdoc ]]; then
    devdoc="${2-}"
    shift 2 || return 0
  fi
  (( $# > 2 )) || return 0
  project="$1" ind="$2"
  shift 2
  if [[ -z "$devdoc" ]]; then
    devdoc="$(project_devdoc_dir "$project" 2>/dev/null)" || return 0
  fi
  for issue in "$@"; do
    d="${devdoc%/}/$issue"
    question_present "$d" || continue
    question_report "$project" "$issue" "$d" "$ind" || rc=1
  done
  return "$rc"
}

# question_next_number <issue-dir>: one more than the highest number among the
# questions/ file names, the STUCK's answer line and the `question NN` numbers
# of the checklist log's hold-line and park entries; `01` when there is none.
# A hand-removed STUCK therefore never frees its number. 1 past 9999.
question_next_number() {
  local d="$1" f name nn top=0
  if [[ -d "$d/questions" ]]; then
    for f in "$d/questions"/*.md; do
      [[ -e "$f" ]] || continue
      name="${f##*/}"; nn="${name%%-*}"
      [[ "$nn" =~ ^[0-9]{2,4}$ ]] || continue
      (( 10#$nn > top )) && top=$((10#$nn))
    done
  fi
  if [[ -f "$d/STUCK" ]] && nn="$(question_number "$d/STUCK")"; then
    (( 10#$nn > top )) && top=$((10#$nn))
  fi
  if [[ -f "$d/checklist.md" ]]; then
    while IFS= read -r nn; do
      [[ "$nn" =~ ^[0-9]{2,4}$ ]] || continue
      (( 10#$nn > top )) && top=$((10#$nn))
    done < <(sed -nE \
      -e "s/${QUESTION_HOLD_ENTRY_RE} ([0-9]{2,4})\\r?\$/\\1/p" \
      -e "s/${QUESTION_PARK_Q_RE} ([0-9]{2,4}): .*\$/\\2/p" \
      "$d/checklist.md")
  fi
  (( top < 9999 )) || return 1
  printf '%02d\n' "$((top + 1))"
}

# question_line_logged <issue-dir> <step> <NN>: 0 iff the checklist log holds
# that exact hold-line entry — the hold's proof that its line was appended.
question_line_logged() {
  local nn
  [[ "$3" =~ ^[0-9]{2,4}$ ]] || return 1
  nn="$(printf '%02d' "$((10#$3))")"
  grep -Eq "^- [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}  $2: $QUESTION_HOLD_LOGGED $nn"$'\r'"?\$" \
    "$1/checklist.md" 2>/dev/null
}

# ---- the lock and the publish ---------------------------------------------

# question_lock <issue-dir> [wait-seconds]: take <issue-dir>/questions/.lock
# (a `set -C` create holding this process's pid), polling every 0.1 s until
# the wait (default 10 s) has passed. On timeout prints the lock-busy line and
# returns 1. Never breaks a lock. Not re-entrant: a holder must not call it
# again, nor question_action_perform; a holder performs an option's action
# through question_action_perform_held.
question_lock() {
  local lock="$1/questions/.lock" wait="${2:-10}" me="$BASHPID" start="$SECONDS"
  while :; do
    # Made on every try: a holder that finishes removes an empty questions/.
    mkdir -p "$1/questions" 2>/dev/null \
      || { printf 'hold: cannot create %s\n' "$1/questions" >&2; return 1; }
    if ( set -C; printf '%s\n' "$me" > "$lock" ) 2>/dev/null; then
      _QUESTION_LOCK="$lock" _QUESTION_LOCK_PID="$me"
      return 0
    fi
    (( SECONDS - start > wait )) && break
    sleep 0.1
  done
  printf 'hold: lock busy: %s (remove it if no devagent command is running)\n' "$lock" >&2
  return 1
}

# question_unlock: remove the lock this process took, and no other. Called from
# the caller's one EXIT trap; always returns 0.
question_unlock() {
  if [[ -n "${_QUESTION_LOCK:-}" ]] \
     && [[ "$(cat "$_QUESTION_LOCK" 2>/dev/null)" == "${_QUESTION_LOCK_PID:-}" ]]; then
    rm -f "$_QUESTION_LOCK" 2>/dev/null || true
  fi
  _QUESTION_LOCK="" _QUESTION_LOCK_PID=""
  return 0
}

# question_publish <tmp> <target>: publish <tmp> at <target> without ever
# replacing an existing target. `ln` makes the link and fails on an existing
# target (Linux and Git Bash alike: U1); the temp is removed either way. Only
# where `ln` fails with the target absent (no hard links) does it fall back to
# a `set -C` redirect. 1 when the target exists. The caller chmods <tmp> first.
question_publish() {
  local tmp="$1" target="$2" rc=0
  if ln "$tmp" "$target" 2>/dev/null; then
    rm -f "$tmp"
    return 0
  fi
  if [[ -e "$target" || -L "$target" ]]; then
    rm -f "$tmp"
    return 1
  fi
  ( set -C; cat "$tmp" > "$target" ) 2>/dev/null || rc=1
  rm -f "$tmp"
  return "$rc"
}

# ---- the option-tag registry ----------------------------------------------
# A tag names an action an option performs when it is chosen (`[grant: …]`).
# Registration is by function name; a re-source keeps what is registered.
declare -gA _QA_CHECK _QA_PERFORM
declare -ga _QA_TAGS

# question_action_register <tag> <check-fn> <perform-fn>: 1 on a bad tag, a
# tag registered with other functions, or an undefined function. The same
# registration again (a re-source) is 0 and changes nothing.
question_action_register() {
  local tag="$1" check="$2" perform="$3"
  [[ "$tag" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || return 1
  if [[ -n "${_QA_CHECK[$tag]+set}" ]]; then
    [[ "${_QA_CHECK[$tag]}" == "$check" && "${_QA_PERFORM[$tag]}" == "$perform" ]]
    return
  fi
  declare -F "$check" > /dev/null && declare -F "$perform" > /dev/null || return 1
  _QA_CHECK[$tag]="$check"
  _QA_PERFORM[$tag]="$perform"
  _QA_TAGS+=("$tag")
}

# question_action_check <tag> <value>: 0 accepted, 1 refused, 2 unregistered.
question_action_check() {
  [[ -n "${_QA_CHECK[$1]+set}" ]] || return 2
  "${_QA_CHECK[$1]}" "$2" || return 1
}

# question_action_perform_held <tag> <value> <project> <issue> <NN>: the
# perform, once per question, for a caller that holds the question lock; it
# takes no lock and releases none. It returns 0 at once when
# questions/.performed-<NN>-<tag> exists; else it checks the value (1 refused),
# performs, and writes that marker when the perform succeeded, returning the
# perform's status. 2 unregistered; 1 also for a <NN> that is not two to four
# digits or an issue directory that does not resolve.
question_action_perform_held() {
  local tag="$1" value="$2" project="$3" issue="$4" nn="$5" d marker rc=0
  [[ -n "${_QA_CHECK[$tag]+set}" ]] || return 2
  [[ "$nn" =~ ^[0-9]{2,4}$ ]] || return 1
  nn="$(printf '%02d' "$((10#$nn))")"
  d="$(issue_dir_for "$project" "$issue" 2>/dev/null)" || return 1
  marker="$d/questions/.performed-$nn-$tag"
  [[ ! -e "$marker" ]] || return 0
  "${_QA_CHECK[$tag]}" "$value" || return 1
  "${_QA_PERFORM[$tag]}" "$value" "$project" "$issue" "$nn" || rc=$?
  (( rc != 0 )) || : > "$marker"
  return "$rc"
}

# question_action_perform <tag> <value> <project> <issue> <NN>: the same
# perform for a caller that does not hold the lock: question_lock,
# question_action_perform_held, question_unlock, and the held perform's
# status. The checks that need no lock (registered, the number's shape, the
# directory) run first, so a call that fails one takes no lock. 1 also when
# the lock times out.
question_action_perform() {
  local tag="$1" nn="$5" d rc=0
  [[ -n "${_QA_CHECK[$tag]+set}" ]] || return 2
  [[ "$nn" =~ ^[0-9]{2,4}$ ]] || return 1
  d="$(issue_dir_for "$3" "$4" 2>/dev/null)" || return 1
  question_lock "$d" || return 1
  question_action_perform_held "$@" || rc=$?
  question_unlock
  return "$rc"
}

# question_action_tags: the registered tags, one per line.
question_action_tags() {
  local t
  for t in "${_QA_TAGS[@]}"; do printf '%s\n' "$t"; done
}

# Production tags: none. #965 registers `grant`, #927 `rerecord`, here.
