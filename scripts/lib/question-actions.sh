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
# #965 adds the first production option tag, `grant`: its check, its perform
# (a line of the checklist's `## Log`, or of a capture's grants.log) and the
# reader of the grant lines (question_grant_total); and, for a
# notify-only question, the name rule of a step that is no checklist row
# (question_step_name_ok), the mark that makes a render a `Blocking: no` record
# (question_mark_nonblocking) and the finder of a step's open one
# (question_open_notify_record). It also adds the questions of a capture
# draft: the capture form of a record (`Step: - <name>[ r<N>]`, the capture
# answer line), the one resolver of a capture's directory
# (question_capture_dir) and the capture report (question_report_capture). An
# option's action is performed in the capture's directory when its question
# is a capture's. The answer a caller has yet to act on is read for a capture
# too (answer_for_step --capture), and the caller marks it acted on in the
# record itself (answer_acted --capture, the library's one write to a record
# that is done).
#
# #1290: the list and the report (`_question_list_into`, `_question_report_into`) are
# called by the functions here and by the SessionStart renderer, hooks/lib/rehydrate.sh,
# which passes a loader of its own: one reader for both.
#
# Sourced only. Sourcing prints nothing and sets no shell option. Every
# function returns a status and never exits. Requires paths.sh, io.sh and
# checklist.sh;
# question_action_perform and question_action_perform_held also need config.sh
# (issue_dir_for), and question_report_parked and question_capture_dir need it
# for project_devdoc_dir. question_capture_dir sources
# scripts/capture/lib/paths.sh itself when devagent_capture_dir is not defined.
# The grant's perform needs log.sh (log_append): a caller that performs a
# grant sources it, and the perform sources it itself, from this file's
# directory, when log_append is not defined.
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
# #965: the answer line of a capture's question, with the same groups (1 the
# number, 2 the option id). It has one field more than an issue's, so no line
# matches both. Both are read through _question_answer_match.
QUESTION_CAPTURE_ANSWER_RE='^/devagent:answer [^ ]+ --capture [^ ]+ ([0-9]{2,4}) ([a-z0-9][a-z0-9-]{0,31})$'
QUESTION_SECTIONS=(Question Impediment Options Evidence)
# #965: the name of a step that is no checklist row (a notify-only question's
# `--step` outside the active revision block). A letter first, as the
# notifications file's `step` rule asks. Read through question_step_name_ok.
QUESTION_STEP_NAME_RE='^[a-z][a-z0-9-]{0,63}$'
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
# #965: a grant. The value of a `[grant: <scope> +<N>]` tag (group 1 the scope,
# 2 the N), and the line the perform writes under the checklist's `## Log`,
# whole (group 1 the scope, 2 the N, 4 the question number, when it has one).
# A capture's grant is a line of its grants.log, whole, with the same groups;
# its one scope is crrf.
# These are the only spellings: every reader goes through question_grant_total.
QUESTION_GRANT_SCOPES='improve|review|redmr|split|crrf'
QUESTION_GRANT_VALUE_RE="^($QUESTION_GRANT_SCOPES) \\+([1-9])\$"
QUESTION_GRANT_LOG_RE="^- [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}  grant: ($QUESTION_GRANT_SCOPES) \\+([1-9])( \\(question ([0-9]+)\\))?\$"
QUESTION_GRANT_FILE_RE='^grant: (crrf) \+([1-9])( \(question ([0-9]+)\))?$'

# #1331: a post's question names its post's text, and nothing else, as its
# `## Evidence`. Read through question_post.
QUESTION_POST_RE='^posts/[0-9]{2,4}-[a-z][a-z-]*\.md$'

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

# _question_check [<step> <subject>]: validate what _question_load read. Sets
# _QV_ERR to the refusal id (empty when valid), _QV_REC to the recommended id
# and _QV_IDS to every option id in file order. Each option tag's check gets
# <step> and <subject> (question_action_check). Runs under LC_ALL=C.
_question_check() {
  local LC_ALL=C
  local step="${1-}" subject="${2-}"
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
    question_action_check "$tag" "$val" "$step" "$subject" || rc=$?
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

# question_validate <file> [<step> <subject>]: 0, or 2 with the refusal id on
# stdout. <step> is the name of the step the question is asked at and
# <subject> is `issue` or `capture`: an option tag's check gets both, and a
# check that needs them refuses when they are left out.
question_validate() {
  [[ -f "$1" && -r "$1" ]] || { _QV_ERR=question-file; printf '%s\n' "$_QV_ERR"; return 2; }
  _question_load < "$1"
  _question_check "${2-}" "${3-}" || { printf '%s\n' "$_QV_ERR"; return 2; }
  return 0
}

# question_render <file> <project> <issue> <step> <N> <reason> <last-good> <NN> <created> [<subject>]
# The STUCK (and open record) text on stdout: the header, a blank line, the
# file's four sections, `## How to answer` and the answer block. 2 (with the
# refusal id on stdout) when the file is not a valid question; it is validated
# at the first word of <step> and at <subject> (`issue` when left out). The
# header is checklist.sh's stuck_render with kind `question` (#972), so every
# STUCK writer shares one header.
question_render() {
  local file="$1" project="$2" issue="$3" step="$4" num="$5" reason="$6"
  local last_good="${7:-(none)}" nn="$8" created="$9" subject="${10:-issue}" others="" id
  [[ "$nn" =~ ^[0-9]{2,4}$ ]] || { printf 'number\n'; return 2; }
  question_validate "$file" "${step%% *}" "$subject" > /dev/null || { printf '%s\n' "$_QV_ERR"; return 2; }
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

# question_mark_nonblocking <render>: make a render that is not yet published a
# notify-only record (#965): `Blocking:    no` becomes its second line, after
# `Kind:        question`. The file is rewritten in place, so it keeps its
# mode. 1, with nothing written, when it cannot be read, when its first line
# is not the question's `Kind:` line, or when its header already has a
# `Blocking:` line; 1 as well when the write fails.
question_mark_nonblocking() {
  local line
  local -a lines=()
  [[ -f "$1" && -r "$1" ]] || return 1
  mapfile -t lines 2>/dev/null < "$1" || return 1
  [[ "${lines[0]-}" == "Kind:        question" ]] || return 1
  # The header ends at the first blank line or `## ` heading, as
  # stuck_header_value reads it.
  for line in "${lines[@]:1}"; do
    [[ "$line" =~ [^[:space:]] && "$line" != "## "* ]] || break
    [[ "$line" != Blocking:* ]] || return 1
  done
  printf '%s\n' "${lines[0]}" 'Blocking:    no' "${lines[@]:1}" > "$1"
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

# question_step_name_ok <name>: 0 iff <name> can be the step of a question that
# is asked at no checklist row (QUESTION_STEP_NAME_RE, under LC_ALL=C), other
# than grant, round, redraft and wave, which checklist-log.sh reserves: the acted-on entry of
# such a step could never be logged. It is written `Step:        - <name>`.
question_step_name_ok() {
  local LC_ALL=C
  [[ "$1" =~ $QUESTION_STEP_NAME_RE && "$1" != grant && "$1" != round && "$1" != redraft && "$1" != wave ]]
}

# question_step_row <file>: the `Step:` header as written (`5 improve`).
question_step_row() {
  local v
  v="$(stuck_header_value "$1" Step)"
  [[ -n "$v" ]] || return 1
  printf '%s\n' "$v"
}

# question_step <file>: the step NAME of the `Step:` header, which is its
# second word (`5 improve` → improve; `- reap` → reap; a capture's
# `- crrf r3` → crrf). 1, printing nothing, when the header has no second
# word: a `Step:` of one word names no step.
question_step() {
  local v
  v="$(question_step_row "$1")" || return 1
  _question_step_in "$v"
  [[ -n "$_QF_STEP" ]] || return 1
  printf '%s\n' "$_QF_STEP"
}

# _question_step_in <Step: value>: _QF_STEP = its second word, or empty. The value has
# no blank at either end (_stuck_header_in).
_question_step_in() {
  _QF_STEP="${1#"${1%%[$' \t']*}"}"
  _QF_STEP="${_QF_STEP#"${_QF_STEP%%[!$' \t']*}"}"
  _QF_STEP="${_QF_STEP%%[$' \t']*}"
}

# _question_answer_match <line>: 0 iff <line> is an answer line, an issue's
# (QUESTION_ANSWER_RE) or a capture's (QUESTION_CAPTURE_ANSWER_RE).
# BASH_REMATCH then holds the number (1) and the option id (2).
_question_answer_match() {
  local LC_ALL=C
  [[ "$1" =~ $QUESTION_ANSWER_RE || "$1" =~ $QUESTION_CAPTURE_ANSWER_RE ]]
}

# question_answer_line <file>: the answer line, read only after the
# `## How to answer` heading (a quoted answer line in a section never counts).
question_answer_line() {
  local -a _qf_lines=()
  [[ -f "$1" ]] || return 1
  _lines_load "$1" _qf_lines || return 1
  _question_answer_in _qf_lines || return 1
  printf '%s\n' "$_QF_ANS"
}

# _question_answer_in <array>: _QF_ANS = question_answer_line's answer and _QF_NN its
# number; 1, both empty, when there is none.
_question_answer_in() {
  local LC_ALL=C _qf_l _qf_on=0
  local -n _qf_a="$1"
  _QF_ANS="" _QF_NN=""
  for _qf_l in "${_qf_a[@]}"; do
    _qf_l="${_qf_l%$'\r'}"
    if (( ! _qf_on )); then
      [[ "$_qf_l" != "## How to answer" ]] || _qf_on=1
      continue
    fi
    _question_answer_match "$_qf_l" || continue
    _QF_ANS="$_qf_l" _QF_NN="${BASH_REMATCH[1]}"
    return 0
  done
  return 1
}

# question_number <file>: the NN of the answer line.
question_number() {
  local LC_ALL=C line
  line="$(question_answer_line "$1")" || return 1
  _question_answer_match "$line" || return 1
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
  local -a _qf_lines=()
  _QS_STATE="" _QS_VALUE=""
  [[ -f "$1" && -r "$1" ]] || return 1
  _lines_load "$1" _qf_lines || return 1
  _question_scan_in _qf_lines "${2:-}"
}

# _question_scan_in <array> [<Key>]: _question_scan's answer for the lines in <array>.
_question_scan_in() {
  local LC_ALL=C _qf_key="${2:-}" _qf_l _qf_on=0 _qf_fin=0
  local _qf_val_re='^[ ]+([^ ].*)$' _qf_done_re='^Done:[ ]+[^ ]'
  local -n _qf_a="$1"
  _QS_STATE="" _QS_VALUE=""
  for _qf_l in "${_qf_a[@]}"; do
    _qf_l="${_qf_l//$'\r'/}"
    if (( ! _qf_on )); then
      [[ "$_qf_l" != "## Answer" ]] || _qf_on=1
      continue
    fi
    [[ ! "$_qf_l" =~ $_qf_done_re ]] || _qf_fin=1
    if [[ -n "$_qf_key" && -z "$_QS_VALUE" && "$_qf_l" == "$_qf_key:"* && "${_qf_l#"$_qf_key:"}" =~ $_qf_val_re ]]; then
      _QS_VALUE="${BASH_REMATCH[1]}"
    fi
  done
  if (( ! _qf_on )); then
    _QS_STATE=open
  elif (( _qf_fin )); then
    _QS_STATE="done"
  else
    _QS_STATE=unfinished
  fi
}

# _question_facts <file> [<loader>]: what the list and the report say of one question,
# from one load of it: _QF_STATE (question_state's; `unfinished` for a file it cannot
# read), _QF_NN and _QF_ANS (the answer line), _QF_STEP, _QF_KIND (`blocking` or
# `notify-only`) and _QF_REASON; each of the others is empty when the file has none.
# <loader> is _lines_loader or one like it. 1 when the file cannot be read, 2 when the
# loader refuses it.
_question_facts() {
  local _qf_rc=0
  _QF_STATE=unfinished _QF_NN="" _QF_ANS="" _QF_STEP="" _QF_KIND=blocking _QF_REASON=""
  [[ -f "$1" && -r "$1" ]] || return 1
  "${2:-_lines_loader}" "$1" || _qf_rc=$?
  (( _qf_rc == 0 )) || return "$_qf_rc"
  # 2>/dev/null as for _checklist_load: both set LC_ALL locally.
  _question_scan_in "$_LN_RAW" 2>/dev/null
  _QF_STATE="$_QS_STATE"
  _question_answer_in "$_LN_RAW" 2>/dev/null || true
  _stuck_header_in "$_LN_TEXT" Step
  _question_step_in "$_CL_VALUE"
  _stuck_header_in "$_LN_TEXT" Blocking
  [[ "$_CL_VALUE" != no ]] || _QF_KIND=notify-only
  _stuck_header_in "$_LN_TEXT" Reason
  _QF_REASON="$_CL_VALUE"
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

# question_post <file>: 0 iff the question is one post.sh asked about a post
# (#1331): the only non-blank line of its first `## Evidence` section is a
# post's text (QUESTION_POST_RE). _QP_PATH is that line, and empty on every 1, a
# file it cannot read included. The question itself decides, never the post's
# sidecar, which holds only the newest number. Call it bare, never inside
# `$( ... )`.
question_post() {
  local LC_ALL=C cr=$'\r' line seen="" on=0
  _QP_PATH=""
  [[ -f "$1" && -r "$1" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line//"$cr"/}"
    if (( ! on )); then
      [[ "$line" != "## Evidence" ]] || on=1
      continue
    fi
    [[ "$line" != "## "* ]] || break
    [[ "$line" =~ [^[:space:]] ]] || continue
    [[ -z "$seen" ]] || return 1
    seen="$line"
  done < "$1"
  [[ "$seen" =~ $QUESTION_POST_RE ]] || return 1
  _QP_PATH="$seen"
}

# question_acted_logged <issue-dir> <NN>: does the checklist log hold the
# acted-on entry of question <NN>? 0 it does; 1 it does not, or there is no
# checklist.md; 2 it cannot tell: a checklist.md that is there and cannot be
# read is never "not acted on". <NN> is the number as the file name pads it:
# the entry is matched up to the `(` after it, so `2` is not `02`, and
# neither is `020`.
question_acted_logged() {
  local rc=0
  grep -Eq "$QUESTION_ACTED_ENTRY_RE $2 \\(" "$1/checklist.md" 2>/dev/null || rc=$?
  (( rc != 0 )) || return 0
  if (( rc > 1 )) && [[ -e "$1/checklist.md" ]]; then return 2; fi
  return 1
}

# question_finish_line <project> <issue> <NN>: the ONE spelling of the line
# that finishes an answer, `/devagent:answer <project> <issue> <NN> --finish`.
# Given `--capture <slug>` in the issue's place it is a capture's finish line.
# With no <NN> (a STUCK with no answer line) it prints a pointer to the STUCK's
# `## How to answer` section instead and returns 1.
question_finish_line() {
  local rc=0
  _question_finish_into "$@" || rc=1
  printf '%s\n' "$_QF_FINISH"
  return "$rc"
}

# _question_finish_into <project> <issue> <NN>: _QF_FINISH = question_finish_line's line,
# and its rc.
_question_finish_into() {
  _QF_FINISH="(no answer line; read the STUCK's ## How to answer section)"
  [[ -n "${3:-}" ]] || return 1
  _QF_FINISH="/devagent:answer $1 $2 $3 --finish"
}

# _question_open_named <dir> <step> blocking|notify-only: the path of the
# highest-numbered record of <dir>/questions named `NN-<step>.md` whose state is
# `open` (question_state) and whose header has a `Blocking: no` line
# (notify-only) or has none (blocking), or nothing.
_question_open_named() {
  local dir="$1/questions" step="$2" want="$3" f name nn best="" bestn=-1
  [[ -d "$dir" ]] || return 0
  for f in "$dir"/*.md; do
    [[ -f "$f" ]] || continue
    name="${f##*/}"
    nn="${name%%-*}"
    [[ "$nn" =~ ^[0-9]{2,4}$ && "$name" == "$nn-$step.md" ]] || continue
    _question_facts "$f" || continue
    [[ "$_QF_KIND" == "$want" && "$_QF_STATE" == open ]] || continue
    if (( 10#$nn > bestn )); then bestn=$((10#$nn)); best="$f"; fi
  done
  [[ -z "$best" ]] || printf '%s\n' "$best"
}

# question_open_record <issue-dir> <step>: the path of the highest-numbered open
# in-session record for <step> — named `NN-<step>.md`, no `Blocking: no` header
# line, state `open` (question_state) — or nothing.
question_open_record() { _question_open_named "$1" "$2" blocking; }

# question_open_notify_record <dir> <step>: the path of the highest-numbered
# open notify-only record for <step> (#965) — named `NN-<step>.md`, a
# `Blocking: no` header line, state `open` — or nothing. <dir> is an issue
# directory or a capture directory.
question_open_notify_record() { _question_open_named "$1" "$2" notify-only; }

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
# tell" is never "no questions". A capture's directory is listed the same way
# (#965).
question_list() {
  _question_list_into "$1" || return 1
  (( ${#_QL_ROWS[@]} == 0 )) || printf '%s\n' "${_QL_ROWS[@]}"
}

# _question_list_into <dir> [<loader>]: _QL_ROWS = question_list's lines, one element
# each; 1 as question_list, 2 when the loader refused a file.
_question_list_into() {
  local _qf_d="$1" _qf_load="${2:-_lines_loader}" _qf_f _qf_name _qf_nn _qf_snn="" _qf_step
  local _qf_key _qf_i _qf_j _qf_rc _qf_word='^[^[:space:]]+$'
  local -a _qf_files=() _qf_nums=() _qf_names=() _qf_keys=()
  _QL_ROWS=()
  [[ -d "$_qf_d" ]] || return 1
  if [[ -e "$_qf_d/questions" || -L "$_qf_d/questions" ]]; then
    [[ -d "$_qf_d/questions" && -r "$_qf_d/questions" && -x "$_qf_d/questions" ]] || return 1
  fi
  _stuck_kind_into "$_qf_d" "$_qf_load" || return 2
  if [[ "$_CL_KIND" == question ]]; then
    _qf_files+=("$_qf_d/STUCK") _qf_nums+=(-) _qf_names+=("")
  fi
  for _qf_f in "$_qf_d/questions"/*.md; do
    [[ -e "$_qf_f" || -L "$_qf_f" ]] || continue
    _qf_name="${_qf_f##*/}" _qf_nn="${_qf_name%%-*}"
    [[ "$_qf_nn" =~ ^[0-9]{2,4}$ && "$_qf_name" == "$_qf_nn-"*.md ]] || continue
    _qf_name="${_qf_name#"$_qf_nn-"}"
    _qf_files+=("$_qf_f") _qf_nums+=("$_qf_nn") _qf_names+=("${_qf_name%.md}")
  done
  for _qf_i in "${!_qf_files[@]}"; do
    _qf_f="${_qf_files[_qf_i]}" _qf_nn="${_qf_nums[_qf_i]}" _qf_rc=0
    _question_facts "$_qf_f" "$_qf_load" || _qf_rc=$?
    (( _qf_rc != 2 )) || return 2
    if [[ "$_qf_f" == "$_qf_d/STUCK" ]]; then
      _qf_snn="$_QF_NN" _qf_nn="${_QF_NN:--}"
    elif [[ "$_QF_STATE" == open && -n "$_qf_snn" ]] && (( 10#$_qf_nn == 10#$_qf_snn )); then
      continue   # the takeover leftover: an open record with the STUCK's number
    fi
    _qf_step="$_QF_STEP"
    [[ "$_qf_step" =~ $_qf_word ]] || _qf_step="${_qf_names[_qf_i]}"
    [[ "$_qf_step" =~ $_qf_word ]] || _qf_step=-
    _qf_key=-1
    [[ "$_qf_nn" == - ]] || _qf_key=$((10#$_qf_nn))
    # A stable insertion: no sort(1), and equal numbers keep their order.
    _qf_j=${#_qf_keys[@]}
    while (( _qf_j > 0 && _qf_keys[_qf_j - 1] > _qf_key )); do
      _qf_keys[_qf_j]="${_qf_keys[_qf_j - 1]}" _QL_ROWS[_qf_j]="${_QL_ROWS[_qf_j - 1]}"
      _qf_j=$((_qf_j - 1))
    done
    _qf_keys[_qf_j]="$_qf_key"
    _QL_ROWS[_qf_j]="$_QF_STATE"$'\t'"$_qf_nn"$'\t'"$_qf_step"$'\t'"$_QF_KIND"$'\t'"$_qf_f"
  done
}

# _question_row_in <row>: _QF_ROW = the five fields of one of question_list's lines
# (state, NN, step, kind, path).
_question_row_in() {
  local _qf_r="$1" _qf_i
  _QF_ROW=()
  for _qf_i in 0 1 2 3; do
    _QF_ROW[_qf_i]="${_qf_r%%$'\t'*}"
    _qf_r="${_qf_r#*$'\t'}"
  done
  _QF_ROW[4]="$_qf_r"
}

# question_unfinished_record <issue-dir> <step>: the lowest-numbered blocking
# record of <step> — named `<NN>-<step>.md`, question_open_record's rule, so
# the ask, hold.sh's refusal and next's stop never disagree on a record — whose
# answer is unfinished or that cannot be read. Sets _QU_STATE (`unfinished` or
# `unreadable`; empty when there is none), _QU_NN and _QU_PATH: call it bare,
# never inside `$( ... )`. The list reports a file it cannot read as
# unfinished; _question_scan tells the two apart. 1 when the list fails.
question_unfinished_record() {
  local list
  local -a _qf_rows=()
  _QU_STATE="" _QU_NN="" _QU_PATH=""
  list="$(question_list "$1")" || return 1
  [[ -z "$list" ]] || mapfile -t _qf_rows <<< "$list"
  _question_unfinished_in _qf_rows "$2"
  [[ -z "$_QU_STATE" ]] || _question_scan "$_QU_PATH" || _QU_STATE=unreadable
}

# _question_unfinished_in <rows-array> <step>: question_unfinished_record's pick from
# question_list's lines, in the same three globals; _QU_STATE is `unfinished` for a
# record that cannot be read too.
_question_unfinished_in() {
  local -n _qf_a="$1"
  local _qf_l
  _QU_STATE="" _QU_NN="" _QU_PATH=""
  for _qf_l in "${_qf_a[@]}"; do
    _question_row_in "$_qf_l"
    [[ "${_QF_ROW[0]}" == unfinished && "${_QF_ROW[3]}" == blocking && "${_QF_ROW[4]##*/}" == "${_QF_ROW[1]}-$2.md" ]] || continue
    _QU_STATE=unfinished _QU_NN="${_QF_ROW[1]}" _QU_PATH="${_QF_ROW[4]}"
    return 0
  done
}

# answer_for_step <issue-dir> <step> [--blocking | --notify-only]: the answer
# <step> has yet to act on, as `<record path><TAB><option id>`, with `(none)`
# for an answer that names no option. Of question_list's records (never the
# STUCK) whose step is <step> and whose state is `done` — with --blocking only
# the blocking ones, with --notify-only only the notify-only ones — it takes
# the highest number. A post's question (question_post, #1331) is passed over:
# post.sh --resume acts on its answer, which is neither returned nor hides an
# older one of the step's own. If <issue-dir>/checklist.md holds that number's
# acted-on entry (question_acted_logged) it prints nothing: the newest answer
# hides every older one, acted on or not. Returns 0; 2, printing nothing, unless it is given two arguments or
# two and one of the flags; 1, printing nothing, when the list fails, when
# checklist.md is there and cannot be read (a missing one holds no entry), or
# when the answer's `Option:` value is not an option id.
#
# answer_for_step --capture <capture-dir> <step> (#965): the same for a
# capture's question. A capture has no checklist, so the acted-on mark is on
# the record itself: it prints nothing when the newest done record of <step>
# has an `Acted:` value in its `## Answer` block (answer_acted writes it). The
# step is the name in `Step:`, never the run beside it. This form takes no
# --blocking or --notify-only: a capture's record has no `Blocking:` line.
# Returns 0; 2, printing nothing, for any other shape (not exactly these three
# arguments, or a <step> that is no step name, which no capture record has);
# 1, printing nothing, when the list fails, when the record cannot be read, or
# when its `Option:` value is not an option id.
answer_for_step() {
  local d step want="" capture=0 list state nn st kind path best="" bestn="" opt rc=0
  if [[ "${1-}" == --capture ]]; then
    { (( $# == 3 )) && question_step_name_ok "$3"; } || return 2
    capture=1 d="$2" step="$3"
  else
    (( $# == 2 || $# == 3 )) || return 2
    d="$1" step="$2"
    case "${3-}" in
      --blocking) want=blocking ;;
      --notify-only) want=notify-only ;;
      *) (( $# == 2 )) || return 2 ;;
    esac
  fi
  list="$(question_list "$d")" || return 1
  # The list is in number order, so the last match is the highest number.
  while IFS=$'\t' read -r state nn st kind path; do
    [[ "$state" == "done" && "$st" == "$step" && "${path##*/}" != STUCK ]] || continue
    [[ -z "$want" || "$kind" == "$want" ]] || continue
    (( capture )) || ! question_post "$path" || continue
    best="$path" bestn="$nn"
  done <<< "$list"
  [[ -n "$best" ]] || return 0
  if (( capture )); then
    # The mark is a value of the record's own block, through its one reader.
    # A record it cannot read is "cannot tell", never an answer to act on.
    _question_scan "$best" Acted || return 1
    [[ -z "$_QS_VALUE" ]] || return 0
  else
    question_acted_logged "$d" "$bestn" || rc=$?
    (( rc != 0 )) || return 0
    # "Cannot tell" is never an answer to act on.
    (( rc == 1 )) || return 1
  fi
  opt="$(question_answer_value "$best" Option)"
  # An option id has the options grammar's shape (QUESTION_OPTION_RE), and
  # `(none)` is a text-only answer; any other value is "cannot tell", never
  # forwarded to the step.
  [[ -z "$opt" || "$opt" == "(none)" || "$opt" =~ ^[a-z0-9][a-z0-9-]{0,31}$ ]] || return 1
  printf '%s\t%s\n' "$best" "${opt:-(none)}"
}

# answer_acted --capture <capture-dir> <NN>: record that the caller acted on
# the answer of the capture's question <NN> (#965), so that answer_for_step
# --capture does not return it again. It appends one line to the question's
# done record, padded as every key of the `## Answer` block:
#
#   Acted:       <ISO 8601>
#
# <NN> is two to four digits and is compared as a number, as the answer
# command compares it. The record is looked up first, so a capture with no
# such record gets no questions/ directory; then, under the capture's question
# lock, it is read again and the line is appended, after a newline when the
# record does not end in one. Returns 0 when the line is appended or the
# record already has an `Acted:` value (nothing is written then); 2 for any
# other shape; 1 when the list fails, when no record of that number is done
# (none at all, an open or an unfinished one; the STUCK never counts), when
# the lock is busy (question_lock's line is on stderr) or when the write
# fails. It takes the lock itself, so a caller that holds it must not call
# this. An issue's answer has no such mark: its step logs the acted-on entry
# through checklist-log.sh.
answer_acted() {
  local d nn list state n path rec="" rc=0
  { (( $# == 3 )) && [[ "$1" == --capture && "$3" =~ ^[0-9]{2,4}$ ]]; } || return 2
  d="$2" nn="$3"
  list="$(question_list "$d")" || return 1
  while IFS=$'\t' read -r state n _ _ path; do
    [[ "$state" == "done" && "$n" != - && "${path##*/}" != STUCK ]] || continue
    (( 10#$n == 10#$nn )) || continue
    rec="$path"
    break
  done <<< "$list"
  [[ -n "$rec" ]] || return 1
  question_lock "$d" || return 1
  # Read under the lock: another caller may have marked it since the list.
  if ! _question_scan "$rec" Acted || [[ "$_QS_STATE" != "done" ]]; then
    rc=1
  elif [[ -z "$_QS_VALUE" ]]; then
    question_append "$rec" "$(question_kv Acted "$(date -Iseconds)")" 2>/dev/null || rc=1
  fi
  question_unlock
  return "$rc"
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
question_report() { _question_report issue "$@"; }

# question_report_capture <project> <slug> <capture-dir> <indent>: the same
# report for the questions of a capture draft (#965), the lines `file` and
# `status` print:
#   held: capture <slug> question <NN> at <step>: <STUCK path>
#     Reason: <the Reason: value | (no reason)>
#     Answer: <the `## How to answer` line | (no answer line)>
#   open question: capture <slug> <NN> at <step>: <record path>
#   unfinished answer: capture <slug> <NN> at <step>: <path>
#     Finish: /devagent:answer <project> --capture <slug> <NN> --finish
#   unreadable question: capture <slug> <NN>: <path>
# A capture has no checklist, so its `held:` line has no row mark. A capture
# draft is filed only when nothing waits on the operator, so a STUCK there
# that the list does not take as a question (a plain STUCK, one whose `Kind:`
# line is damaged, one that cannot be read) is never left out: it is the
# first line, with `--` for its number:
#   unreadable question: capture <slug> --: <STUCK path>
# Returns 0; 1, printing nothing, when the list fails.
question_report_capture() { _question_report capture "$@"; }

# _question_stray_stuck <dir> <list>: 0 iff <dir> has a STUCK (a link of that
# name included) that <list>, question_list's rows of <dir>, does not take as
# a question. The rows end in their path, and only the STUCK's is <dir>/STUCK.
_question_stray_stuck() {
  [[ -e "$1/STUCK" || -L "$1/STUCK" ]] && [[ "$2"$'\n' != *$'\t'"$1/STUCK"$'\n'* ]]
}

# question_capture_waits <dir>: 0 when something in the capture waits on the
# operator (a question not done, or a STUCK the list does not take as a
# question: "cannot tell" is never "no question"), 1 when nothing does, 2
# when its questions cannot be listed. capture/file.sh refuses to file on 0.
question_capture_waits() {
  local list state path
  list="$(question_list "$1")" || return 2
  ! _question_stray_stuck "$1" "$list" || return 0
  while IFS=$'\t' read -r state _ _ _ path; do
    [[ -n "$path" && "$state" != "done" ]] && return 0
  done <<< "$list"
  return 1
}

# _question_report issue|capture <project> <issue|slug> <dir> <indent>: the ONE
# walker of question_report and question_report_capture, so the two cannot
# drift. The subject decides the label (`<issue>` | `capture <slug>`), the
# row mark of the `held:` line (` [<mark>]` | none), what the finish line
# names (`<issue>` | `--capture <slug>`) and whether a STUCK that is no
# question is listed (a capture's is), and nothing else.
_question_report() {
  _question_report_into "$@" || return 1
  printf '%s' "$_QR_OUT"
}

# _question_report_into issue|capture <project> <issue|slug> <dir> <indent> [<loader>]:
# _QR_OUT = _question_report's text. With no loader the rows are question_list's; with
# one, every file is read through it. 1 when the list fails, 2 when the loader refused a
# file.
_question_report_into() {
  local subject="$1" project="$2" name="$3" d="$4" ind="$5" load="${6:-}"
  local label="$name" target="$name" list="" row rc mark="" note
  local state nn step kind path
  local -a rows=()
  _QR_OUT=""
  if [[ "$subject" == capture ]]; then
    label="capture $name" target="--capture $name"
  fi
  if [[ -n "$load" ]]; then
    _question_list_into "$d" "$load" || return
    rows=("${_QL_ROWS[@]}")
    (( ${#rows[@]} == 0 )) || printf -v list '%s\n' "${rows[@]}"
  else
    list="$(question_list "$d")" || return 1
    [[ -z "$list" ]] || mapfile -t rows <<< "$list"
  fi
  if [[ "$subject" == capture ]] && _question_stray_stuck "$d" "${list%$'\n'}"; then
    _QR_OUT+="${ind}unreadable question: $label --: $d/STUCK"$'\n'
  fi
  for row in "${rows[@]}"; do
    _question_row_in "$row"
    state="${_QF_ROW[0]}" nn="${_QF_ROW[1]}" step="${_QF_ROW[2]}" kind="${_QF_ROW[3]}" path="${_QF_ROW[4]}"
    rc=0
    if [[ "$state" == unfinished || "${path##*/}" == STUCK ]]; then
      _question_facts "$path" "$load" || rc=$?
      (( rc != 2 )) || return 2
    fi
    if [[ "$state" == unfinished ]] && (( rc )); then
      _QR_OUT+="${ind}unreadable question: $label $nn: $path"$'\n'
    elif [[ "${path##*/}" == STUCK ]]; then
      if [[ "$subject" == issue ]]; then
        _question_mark_into "$d/checklist.md" "$step" "$load" || return 2
        mark=" [$_QF_MARK]"
      fi
      _QR_OUT+="${ind}held: $label question $nn at $step$mark: $path"$'\n'
      _QR_OUT+="$ind  Reason: ${_QF_REASON:-(no reason)}"$'\n'
      if [[ "$state" == open ]]; then
        _QR_OUT+="$ind  Answer: ${_QF_ANS:-(no answer line)}"$'\n'
      else
        # The list's `-` is no number: the builder then gives its pointer.
        [[ "$nn" != - ]] || nn=""
        _question_finish_into "$project" "$target" "$nn" || true
        _QR_OUT+="$ind  Finish: $_QF_FINISH"$'\n'
      fi
    elif [[ "$state" == open ]]; then
      note=""
      [[ "$kind" == blocking ]] || note=" ($kind)"
      _QR_OUT+="${ind}open question: $label $nn at $step$note: $path"$'\n'
    elif [[ "$state" == unfinished ]]; then
      _question_finish_into "$project" "$target" "$nn" || true
      _QR_OUT+="${ind}unfinished answer: $label $nn at $step: $path"$'\n'
      _QR_OUT+="$ind  Finish: $_QF_FINISH"$'\n'
    fi
  done
}

# _question_mark_into <checklist> <step> [<loader>]: _QF_MARK = the glyph of the row
# named <step> in the active revision block, or `no row`; 2 when the loader refused.
_question_mark_into() {
  local _qf_rc=0
  _QF_MARK="no row"
  [[ -f "$1" ]] || return 0
  if [[ -z "${3:-}" ]]; then
    _QF_MARK="$(checklist_active_step_state_by_name "$1" "$2" 2>/dev/null)" || _QF_MARK="no row"
    return 0
  fi
  "$3" "$1" || _qf_rc=$?
  (( _qf_rc != 2 )) || return 2
  (( _qf_rc == 0 )) || return 0
  _checklist_active_in "$_LN_RAW"
  if _checklist_find_in "$_LN_RAW" "$_CL_ACTIVE" name "$2"; then _QF_MARK="$_CL_GLYPH"; fi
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

# ---- a capture's directory (#965) -------------------------------------------

# _question_capture_slug_ok <slug>: 0 iff <slug> can name a capture that is
# asked a question. It passes devagent_validate_slug (not empty, no leading
# `.`, no `/`, no line break) and holds no space, no control character and no
# leading `-`: the notifications file's `capture` rule, and what the capture
# answer line can carry. Bytes, under LC_ALL=C: a control character is a C0
# one, DEL, or a C1 one as UTF-8 writes it (0xC2, then 0x80 to 0x9F). The
# caller has sourced scripts/capture/lib/paths.sh.
_question_capture_slug_ok() {
  local LC_ALL=C
  devagent_validate_slug "${1-}" 2> /dev/null || return 1
  case "$1" in
    -*|*' '*|*[[:cntrl:]]*|*$'\xc2'[$'\x80'-$'\x9f']*) return 1 ;;
  esac
  return 0
}

# question_capture_dir <project> <slug>: the directory of the capture <slug> of
# <project> on stdout, `<devdoc>/Captures/<slug>`. The ONE resolver of a
# capture that is asked a question: hold.sh, answer.sh and answer-for-step.sh
# call it and resolve none themselves. The devdoc is the named project's own
# (project_devdoc_dir), never an ambient DEVAGENT_DEVDOC_DIR: that variable is
# set to it only for the one call of devagent_capture_dir
# (scripts/capture/lib/paths.sh, sourced here when it is not yet). In order:
# the slug rule (_question_capture_slug_ok); the devdoc; then the directory,
# which must exist, hold a draft.md and have the devdoc's Captures directory
# as its parent (`-ef`, so a link that leads out of Captures is refused).
# Returns 2, printing nothing, for a slug or a capture it refuses; 1 when the
# devdoc does not resolve (project_devdoc_dir's message is on stderr) or the
# capture library cannot be sourced. It never exits, so it can be called
# inside `$( ... )`. Needs config.sh.
question_capture_dir() {
  local project="${1-}" slug="${2-}" devdoc dir lib
  if ! declare -F devagent_capture_dir > /dev/null; then
    devagent_parent_into lib "${BASH_SOURCE[0]}"
    # shellcheck source=/dev/null
    source "$lib/../capture/lib/paths.sh" || return 1
  fi
  _question_capture_slug_ok "$slug" || return 2
  devdoc="$(project_devdoc_dir "$project")" || return 1
  dir="$(DEVAGENT_DEVDOC_DIR="$devdoc" devagent_capture_dir "$slug" 2> /dev/null)" || return 2
  [[ -d "$dir" && -f "$dir/draft.md" && "$dir/.." -ef "${devdoc%/}/Captures" ]] || return 2
  printf '%s\n' "$dir"
}

# question_next_number <issue-dir>: one more than the highest number among the
# questions/ file names, the records redraft.sh --held set aside
# (analysis/rejected/<NN>-*.question, #1315), the STUCK's answer line, the
# `question NN` numbers
# of the checklist log's hold-line and park entries, and the `(question NN)`
# of grant lines, the checklist's and grants.log's; `01` when there is none.
# A hand-removed STUCK or questions/ therefore never frees its number, and a
# grant is never skipped as already written for a reused one. 1 past 9999.
question_next_number() {
  local d="$1" f name nn top=0
  for f in "$d/questions"/*.md "$d/analysis/rejected"/*.question; do
    [[ -e "$f" ]] || continue
    name="${f##*/}"; nn="${name%%-*}"
    [[ "$nn" =~ ^[0-9]{2,4}$ ]] || continue
    (( 10#$nn > top )) && top=$((10#$nn))
  done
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
      -e 's/^- [0-9-]+ [0-9:]+  grant: [a-z]+ \+[1-9] \(question ([0-9]{2,4})\)\r?$/\1/p' \
      "$d/checklist.md")
  fi
  if [[ -f "$d/grants.log" ]]; then
    while IFS= read -r nn; do
      [[ "$nn" =~ ^[0-9]{2,4}$ ]] || continue
      (( 10#$nn > top )) && top=$((10#$nn))
    done < <(sed -nE 's/^grant: [a-z]+ \+[1-9] \(question ([0-9]{2,4})\)\r?$/\1/p' "$d/grants.log")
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

# question_append <file> <line>...: append the lines to <file>, after a
# newline when the file does not end in one. 1 when the write fails, with the
# shell's message on stderr. answer.sh's `## Answer` block, the acted-on mark
# of a capture's answer and the grant's grants.log line are written through it.
question_append() {
  local f="$1" out
  shift
  printf -v out '%s\n' "$@"
  [[ ! -s "$f" || -z "$(tail -c 1 "$f" 2>/dev/null)" ]] || out=$'\n'"$out"
  printf '%s' "$out" >> "$f"
}

# question_kv <Key> <value>: a line of an `## Answer` block, the label plus
# padding to 13 columns.
question_kv() { printf '%-13s%s' "$1:" "$2"; }

# question_move <src> <dst>: mv -f, tried 5 times 0.2s apart. W:d-749: a
# Windows rename can fail while a reader holds the target open. 1 when every
# try fails; mv's messages are dropped.
question_move() {
  local _try
  for _try in 1 2 3 4 5; do
    mv -f "$1" "$2" 2>/dev/null && return 0
    sleep 0.2
  done
  return 1
}

# ---- the option-tag registry ----------------------------------------------
# A tag names an action an option performs when it is chosen (`[grant: …]`).
# Registration is by function name; a re-source keeps what is registered.
declare -gA _QA_CHECK _QA_PERFORM _QA_RECHECK
declare -ga _QA_TAGS

# question_action_register <tag> <check-fn> <perform-fn> [recheck]: 1 on a bad
# tag, a tag registered with other functions, or an undefined function. The
# same registration again (a re-source) is 0 and changes nothing. The word
# `recheck` is for a perform that looks for its own effect before it writes:
# question_action_perform_held runs it again when the question's marker
# exists, and it writes its effect only if it is missing. The registry repairs
# nothing by itself: that second call is the caller's to make, and answer.sh
# makes it only until it has recorded `Action:`.
question_action_register() {
  local tag="$1" check="$2" perform="$3" recheck="${4-}"
  [[ "$tag" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || return 1
  [[ -z "$recheck" || "$recheck" == recheck ]] || return 1
  if [[ -n "${_QA_CHECK[$tag]+set}" ]]; then
    [[ "${_QA_CHECK[$tag]}" == "$check" && "${_QA_PERFORM[$tag]}" == "$perform" \
       && "${_QA_RECHECK[$tag]-}" == "$recheck" ]]
    return
  fi
  declare -F "$check" > /dev/null && declare -F "$perform" > /dev/null || return 1
  _QA_CHECK[$tag]="$check"
  _QA_PERFORM[$tag]="$perform"
  _QA_RECHECK[$tag]="$recheck"
  _QA_TAGS+=("$tag")
}

# question_action_check <tag> <value> [<step> <subject>]: 0 accepted, 1
# refused, 2 unregistered. It calls `<check-fn> <value> <step> <subject>`:
# <step> is the name of the step the question is asked at and <subject> is
# `issue` or `capture`, each empty when the caller left it out.
question_action_check() {
  [[ -n "${_QA_CHECK[$1]+set}" ]] || return 2
  "${_QA_CHECK[$1]}" "$2" "${3-}" "${4-}" || return 1
}

# _question_action_dir <project> <issue|slug> <subject>: the directory an
# action's marker and lock live in. For subject `issue`, or none, it is
# issue_dir_for's; for `capture` it is the capture's own, question_capture_dir's
# (#965). 1 for any other subject, and for a slug that resolves to no capture.
# Call it inside `$( ... )`: issue_dir_for exits when it cannot resolve.
_question_action_dir() {
  case "${3-}" in
    ""|issue) issue_dir_for "$1" "$2" 2>/dev/null ;;
    capture) question_capture_dir "$1" "$2" 2>/dev/null || return 1 ;;
    *) return 1 ;;
  esac
}

# question_action_perform_held <tag> <value> <project> <issue|slug> <NN> [<step> <subject>]:
# the perform, once per question, for a caller that holds the question lock; it
# takes no lock and releases none. It returns 0 at once when
# questions/.performed-<NN>-<tag> exists, unless the tag is registered
# `recheck`; else it checks the value (1 refused), calls
# `<perform-fn> <value> <project> <issue|slug> <NN> <step> <subject>`, and
# writes that marker when the perform succeeded, returning the perform's
# status. 2 unregistered; 1 also for a <NN> that is not two to four digits or a
# directory that does not resolve (_question_action_dir). With subject
# `capture` the fourth argument is the capture's slug, and the marker is in
# the capture's directory.
question_action_perform_held() {
  local tag="$1" value="$2" project="$3" issue="$4" nn="$5" step="${6-}" subject="${7-}"
  local d marker rc=0
  [[ -n "${_QA_CHECK[$tag]+set}" ]] || return 2
  [[ "$nn" =~ ^[0-9]{2,4}$ ]] || return 1
  nn="$(printf '%02d' "$((10#$nn))")"
  d="$(_question_action_dir "$project" "$issue" "$subject")" || return 1
  marker="$d/questions/.performed-$nn-$tag"
  if [[ -e "$marker" && -z "${_QA_RECHECK[$tag]-}" ]]; then return 0; fi
  "${_QA_CHECK[$tag]}" "$value" "$step" "$subject" || return 1
  "${_QA_PERFORM[$tag]}" "$value" "$project" "$issue" "$nn" "$step" "$subject" || rc=$?
  (( rc != 0 )) || : > "$marker"
  return "$rc"
}

# question_action_perform <tag> <value> <project> <issue|slug> <NN> [<step> <subject>]:
# the same perform for a caller that does not hold the lock: question_lock,
# question_action_perform_held, question_unlock, and the held perform's
# status. The checks that need no lock (registered, the number's shape, the
# directory) run first, so a call that fails one takes no lock. 1 also when
# the lock times out.
question_action_perform() {
  local tag="$1" nn="$5" d rc=0
  [[ -n "${_QA_CHECK[$tag]+set}" ]] || return 2
  [[ "$nn" =~ ^[0-9]{2,4}$ ]] || return 1
  d="$(_question_action_dir "$3" "$4" "${7-}")" || return 1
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

# ---- the grant (#965) -------------------------------------------------------
# `[grant: <scope> +<N>]` on an option: the operator who chooses it grants N
# more rounds to a capped loop. A grant is bound to its question:
#
#   scope                    subject   the question's step
#   improve, review, redmr   issue     the scope's own name
#   split                    issue     scope
#   crrf                     capture   crrf
#
# On an issue the grant is one line under the checklist's `## Log`, written by
# log_append under the step name `grant`:
#   - <YYYY-MM-DD HH:MM>  grant: <scope> +<N> (question <NN>)
# On a capture, which has no checklist, it is one line of the capture's own
# grants.log:
#   grant: crrf +<N> (question <NN>)
# Only the perform below writes either: checklist-log.sh refuses that step
# name, and nothing else writes a grants.log.

# _question_grant_check <value> <step> <subject>: 0 iff <value> is a grant and
# the table above has its scope at <step> on <subject>. It fails closed: with
# no step or no subject nothing is accepted.
_question_grant_check() {
  local LC_ALL=C step="${2-}" subject="${3-}" scope
  [[ "${1-}" =~ $QUESTION_GRANT_VALUE_RE ]] || return 1
  scope="${BASH_REMATCH[1]}"
  case "$subject:$scope" in
    issue:improve|issue:review|issue:redmr) [[ "$step" == "$scope" ]] ;;
    issue:split) [[ "$step" == scope ]] ;;
    capture:crrf) [[ "$step" == crrf ]] ;;
    *) return 1 ;;
  esac
}

# _question_grant_scan <dir> <scope> [<NN>]: the ONE reader of grant lines. A
# scope has one home in <dir>: crrf's is <dir>/grants.log (<dir> a capture's
# directory), and every other scope's, an empty one's too, is
# <dir>/checklist.md (<dir> an issue's). Lines end at LF, and one CR before it
# is dropped: a CR is never a line break. A line counts only when the whole of
# it is a grant. In a checklist that is QUESTION_GRANT_LOG_RE, and only inside
# the Log section, which is what log_append writes to: from the first heading
# that starts `## Log` to the next `## ` heading. In a grants.log it is
# QUESTION_GRANT_FILE_RE, on any line.
# Sets _QG_FILE, the home it read; _QG_TOTAL, the sum of N over the lines of
# <scope>; and _QG_HAS, 1 when a line of any scope names question <NN> as
# written. The last two are 0 when there is no such file. Returns 1 for a file
# that is there and cannot be read. The globals belong to the shell that
# called it: never read them across a `$( ... )`.
_question_grant_scan() {
  local LC_ALL=C scope="$2" nn="${3-}" file="$1/checklist.md" line re="$QUESTION_GRANT_LOG_RE" log=1 on=0
  local -a body=()
  # A grants.log has no sections: every line of it is read.
  if [[ "$scope" == crrf ]]; then file="$1/grants.log" re="$QUESTION_GRANT_FILE_RE" log=0 on=1; fi
  _QG_FILE="$file" _QG_TOTAL=0 _QG_HAS=0
  if [[ ! -e "$file" && ! -L "$file" ]]; then return 0; fi
  [[ -f "$file" && -r "$file" ]] || return 1
  mapfile -t body 2>/dev/null < "$file" || return 1
  for line in "${body[@]}"; do
    line="${line%$'\r'}"
    if (( log )) && [[ "$line" == "## "* ]]; then
      (( ! on )) || break
      [[ "$line" != "## Log"* ]] || on=1
      continue
    fi
    (( on )) || continue
    [[ "$line" =~ $re ]] || continue
    [[ "${BASH_REMATCH[1]}" != "$scope" ]] || _QG_TOTAL=$(( _QG_TOTAL + BASH_REMATCH[2] ))
    [[ -z "$nn" || "${BASH_REMATCH[4]}" != "$nn" ]] || _QG_HAS=1
  done
  return 0
}

# question_grant_total <dir> <scope>: the rounds granted to <scope>, as one
# number: the sum of N over the grant lines of <scope>'s home in <dir>, `0`
# when there is none or no such file. For improve, review, redmr and split
# <dir> is an issue's directory and the home is its checklist.md; for crrf
# <dir> is a capture's directory and the home is its grants.log. In a
# checklist it sums the whole `## Log`: a grant is the operator's decision and
# outlives a revision, and the Log has no revision boundary, so a cap that
# counts by revision filters by the revision's start time itself. Returns 1,
# printing nothing, for a home that is there and cannot be read ("cannot tell"
# is never "none"), and 2, printing nothing, for no <dir> or a <scope> that is
# none of improve, review, redmr, split and crrf. Every cap and round counter
# reads grants through this function, never a regex of its own.
question_grant_total() {
  [[ -n "${1-}" ]] || return 2
  [[ "${2-}" =~ ^($QUESTION_GRANT_SCOPES)$ ]] || return 2
  _question_grant_scan "$1" "$2" || return 1
  printf '%s\n' "$_QG_TOTAL"
}

# _question_grant_perform <value> <project> <issue|slug> <NN> <step> <subject>:
# write the grant's line, once per question: when a grant line of the scope's
# home (_question_grant_scan) already names question <NN> (any scope), nothing
# is written. So it is registered `recheck`: run again over its marker before
# the answer has recorded `Action:`, it writes its line back if it is missing,
# and never a second one. answer.sh performs an action only until `Action:` is
# recorded, so a line lost after that is not restored. On an issue the line
# goes through log_append; on a capture it is appended to the capture's
# grants.log. 1, nothing written, for a value its own check refuses, a
# directory that does not resolve, a checklist that is missing, cannot be read
# or has no `## Log`, and a grants.log that cannot be read or appended to (the
# reason is on stderr). log_append exits on failure, so it runs in a subshell:
# an exit here would leave the question lock behind.
_question_grant_perform() {
  local value="${1-}" nn="${4-}" step="${5-}" subject="${6-}" d lib scope
  _question_grant_check "$value" "$step" "$subject" || return 1
  [[ "$nn" =~ ^[0-9]{2,4}$ ]] || return 1
  # The check has bound the scope to the subject: crrf is a capture's.
  scope="${value%% *}"
  d="$(_question_action_dir "${2-}" "${3-}" "$subject")" || return 1
  if ! _question_grant_scan "$d" "$scope" "$nn"; then
    printf 'grant: cannot read %s; nothing was granted\n' "$_QG_FILE" >&2
    return 1
  fi
  (( ! _QG_HAS )) || return 0
  if [[ "$scope" == crrf ]]; then
    if ! question_append "$_QG_FILE" "grant: $value (question $nn)" 2>/dev/null; then
      printf 'grant: cannot write %s; nothing was granted\n' "$_QG_FILE" >&2
      return 1
    fi
    return 0
  fi
  if ! declare -F log_append > /dev/null; then
    devagent_parent_into lib "${BASH_SOURCE[0]}"
    # shellcheck source=/dev/null
    source "$lib/log.sh" || return 1
  fi
  ( log_append "$d" grant "$value (question $nn)" ) || return 1
}

# Production tags. #1356 registers `rerecord` here.
question_action_register grant _question_grant_check _question_grant_perform recheck
