#!/usr/bin/env bash
# scripts/questions.sh — #1334: every operator question that waits on this
# machine, across the configured projects, for /devagent:questions.
#
#   questions.sh
#   questions.sh --show <project> (<issue> | --capture <slug>) <NN>
#
# The first form lists. One TAB-separated row per question, eight fields, none
# empty:
#
#   KIND  PROJECT  SUBJECT  NN  STEP  WAITED  PATH  DETAIL
#
#   held         a question STUCK nobody has answered       DETAIL: the title
#   notify-only  an open question that holds nothing        the title
#   unfinished   an answer that was started, not finished   the line that finishes it
#   unreadable   a question, directory or project that cannot be read   the reason
#   in-session   an open record another session may be asking           the title
#   skipped      a question that cannot be answered here    the reason
#
# Rows come in that order of kinds; held and notify-only rows oldest first.
# SUBJECT is what answer.sh takes in the issue's place: Issue-7, or
# "--capture idea". WAITED is read from the question's Created: line ("12m",
# "5h", "3d"), "-" when it has none.
#
# The last line of stdout closes the list:
#   nothing is waiting (<N> projects read)                     exit 0, no row
#   # <N> projects read                                        exit 0
#   # <N> projects read, <M> things could not be read          exit 3
#
# The second form prints one question to ask, read again at that moment: a
# header of "key: value" lines, then its four sections, every line of their
# text behind "| ", so that question text never passes for this script's own.
# "parked:" is yes or no for a held issue, else "-". Of two questions with one
# number it takes the STUCK, as answer.sh does. It exits 0 when the question is
# held or notify-only; 4, with the one line "not asked: <kind>[: <reason>]",
# when it is anything else now ("done", or "gone" when there is none); 3 when
# it cannot be read; 2 as below.
#
# Exits: 0 everything was read; 3 at least one unreadable row, or the rows
# could not be printed; 2 refused, stdout empty: a usage error, or an
# unattended session (the marker DEVAGENT_UNATTENDED), which answers nothing.
#
# The questions are read through scripts/lib/question-actions.sh, which owns
# their format. This script writes nothing, takes no lock and makes no trust
# call: answer.sh makes its own when a reply is recorded.

set -euo pipefail

# No script-entry heartbeat: a refusal in an unattended session writes nothing.
_DEVAGENT_NO_ENTRY_BEAT=1

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"

# _refuse usage|unattended: the refusal line, exit 2.
_refuse() {
  local rule="an unattended session answers no question"
  [[ "$1" != usage ]] || rule="questions.sh | questions.sh --show <project> (<issue> | --capture <slug>) <NN>"
  printf 'questions.sh: refused (%s): %s\n' "$1" "$rule" >&2
  exit 2
}
if devagent_unattended; then _refuse unattended; fi

# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/state.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"

# The kinds, in print order. An answered question ("done") gets no row.
declare -A KIND_RANK=([held]=1 [notify-only]=2 [unfinished]=3 [unreadable]=4 [in-session]=5 [skipped]=6)
ROWS=() UNREAD=0 PROJECTS_READ=0
# The same questions by field, for --show.
Q_KIND=() Q_NN=() Q_STEP=() Q_WAITED=() Q_PATH=() Q_WHY=()

# _waited <Created: value>: set WAITED (12m, 5h, 3d, or -) and WAITED_KEY, the
# sort key (epoch seconds; 0, which sorts first, when the time is not known).
_waited() {
  local t s
  WAITED=- WAITED_KEY=0
  # date -d reads an empty string and many words as a time: ask it only a date.
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2} ]] || return 0
  t="$(date -d "$1" +%s 2>/dev/null)" && [[ "$t" =~ ^[0-9]+$ ]] || return 0
  WAITED_KEY="$t"
  s=$((NOW - t))
  (( s >= 0 )) || s=0
  if (( s < 3600 )); then WAITED="$((s / 60))m"
  elif (( s < 86400 )); then WAITED="$((s / 3600))h"
  else WAITED="$((s / 86400))d"; fi
}

# _title_of issue|capture <dir>: set TITLE from the issue's issue.md (its first
# line) or the capture's draft.md (its first "# " line), or "-".
_title_of() {
  local f="$2/issue.md" line
  TITLE=-
  [[ "$1" == issue ]] || f="$2/draft.md"
  [[ -f "$f" && -r "$f" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "# "* ]]; then TITLE="${line#"# "}"; return 0; fi
    [[ "$1" == capture ]] || return 0
  done < "$f"
}

# _emit <kind> <project> <subject> <nn> <step> <path> <detail> [<created>]:
# keep one row. A control character in a field becomes a space here, so that no
# field can end a field or a line; _print_rows does the rest.
_emit() {
  local LC_ALL=C f row="" age=0
  _waited "${8-}"
  Q_KIND+=("$1") Q_NN+=("$4") Q_STEP+=("$5") Q_WAITED+=("$WAITED") Q_PATH+=("$6") Q_WHY+=("$7")
  [[ "$1" != "done" ]] || return 0
  # Only held and notify-only rows are ordered by age.
  case "$1" in held|notify-only) age="$WAITED_KEY" ;; esac
  for f in "$1" "$2" "$3" "$4" "$5" "$WAITED" "$6" "$7"; do
    row+=$'\t'"${f//[[:cntrl:]]/ }"
  done
  [[ "$1" != unreadable ]] || UNREAD=$((UNREAD + 1))
  ROWS+=("${KIND_RANK[$1]}"$'\t'"$age"$'\t'"${#ROWS[@]}$row")
}

# The one cleaner of what is printed: no format character, and a space for a
# control character. In question text a TAB stays and the others are dropped.
CLEAN_PY='
import sys, unicodedata

def clean(s, text=False):
    out = []
    for c in s:
        cat = unicodedata.category(c)
        if cat in ("Cc", "Zl", "Zp") and not (text and c == "\t"):
            c = "" if text else " "
        if cat != "Cf":
            out.append(c)
    return "".join(out)
'

# _print_rows: the kept rows in order, cleaned, titles cut at 120 characters.
_print_rows() {
  (( ${#ROWS[@]} )) || return 0
  printf '%s\n' "${ROWS[@]}" \
    | LC_ALL=C sort -t $'\t' -k1,1n -k2,2n -k3,3n | cut -f4- \
    | python3 -X utf8 -c "$CLEAN_PY"'
for raw in sys.stdin.buffer.read().split(b"\n")[:-1]:
    row = [clean(f).strip() or "-" for f in raw.decode("utf-8", "replace").split("\t")]
    if row[0] in ("held", "notify-only", "in-session"):
        row[7] = row[7][:120]
    sys.stdout.buffer.write(("\t".join(row) + "\n").encode("utf-8"))
'
}

# _load_state <project>: read its state file, once per project: STATE_ACTIVE,
# STATE_PARKED (one issue per line), and STATE_BAD=1 when it cannot be read.
STATE_OF="" STATE_ACTIVE="" STATE_PARKED="" STATE_BAD=0
_load_state() {
  local rc=0
  [[ "$STATE_OF" != "$1" ]] || return 0
  STATE_OF="$1" STATE_PARKED="" STATE_BAD=0
  STATE_ACTIVE="$(state_get "$1" active_issue 2>/dev/null)" || rc=$?
  if (( rc > 1 )); then STATE_BAD=1; return 0; fi
  STATE_PARKED="$(state_list_parked "$1")"
}

# _parked <issue>: 0 when the loaded state has it parked.
_parked() { [[ $'\n'"$STATE_PARKED"$'\n' == *$'\n'"$1"$'\n'* ]]; }

# _state_knows <project> <issue>: 0 when this machine's state knows the issue: it
# is the active one, or has a parked, pulled (every pull writes it, #1155) or
# context entry. 1 when not, also when the state cannot be read (STATE_BAD).
_state_knows() {
  _load_state "$1"
  (( ! STATE_BAD )) || return 1
  [[ "$2" == "$STATE_ACTIVE" ]] || _parked "$2" || state_is_pulled "$1" "$2" || state_context_has "$1" "$2"
}

# _issue_id_ok <name>: the two checks answer.sh makes of an issue's id.
_issue_id_ok() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] && _state_issue_id_ok "$1"
}

# _refusal issue|capture <project> <name> <dir>: set REFUSAL to why answer.sh
# refuses every question of the directory, or to "". Its checks, in its order.
_refusal() {
  REFUSAL=""
  if [[ "$1" == capture ]]; then
    # The name goes into the commands the session runs, so it is held to more
    # than answer.sh asks of it. capture.sh makes only names that pass.
    if [[ ! "$3" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
      REFUSAL="its name is not safe in a command"
    elif ! question_capture_dir "$2" "$3" > /dev/null 2>&1; then
      REFUSAL="not a capture draft"
    fi
  elif ! _issue_id_ok "$3"; then
    REFUSAL="not an issue id"
  elif quarantine_marked "$4"; then
    REFUSAL="quarantined"
  elif [[ ! -f "$4/checklist.md" ]]; then
    REFUSAL="no checklist.md"
  elif ! grep -q '^## Log' "$4/checklist.md" 2>/dev/null; then
    REFUSAL="no Log section in checklist.md"
  fi
}

# _scan_dir issue|capture <project> <name> <dir>: keep a row for each question
# of one directory. The one classifier.
_scan_dir() {
  local type="$1" project="$2" name="$3" d="$4" subject="$3"
  local list state nn step kind path k why created stuck blocked=0 rec
  [[ "$type" == issue ]] || subject="--capture $name"
  if [[ ! -r "$d" || ! -x "$d" ]]; then
    _emit unreadable "$project" "$subject" - - "$d" "the directory cannot be read"
    return 0
  fi
  question_present "$d" || return 0
  if ! list="$(question_list "$d")"; then
    _emit unreadable "$project" "$subject" - - "$d/questions" "its questions cannot be listed"
    return 0
  fi
  # An ordinary STUCK of an issue is no question. A capture has no other stop,
  # so there a STUCK that is no question is damage, as status and file show it.
  if _question_stray_stuck "$d" "$list"; then
    if [[ ! -f "$d/STUCK" || ! -r "$d/STUCK" ]]; then
      _emit unreadable "$project" "$subject" - - "$d/STUCK" "the STUCK cannot be read"
    elif [[ "$type" == capture ]]; then
      _emit unreadable "$project" "$subject" - - "$d/STUCK" "the STUCK is not a question"
    fi
  fi
  [[ -n "$list" ]] || return 0
  _refusal "$type" "$project" "$name" "$d"
  _title_of "$type" "$d"
  while IFS=$'\t' read -r state nn step kind path; do
    [[ -n "$path" ]] || continue
    stuck=0
    [[ "$path" != "$d/STUCK" ]] || stuck=1
    # The list puts a STUCK with no number first.
    if (( stuck )) && [[ "$nn" == - ]]; then blocked=1; fi
    k="" why=""
    if ! _question_scan "$path"; then
      k=unreadable why="the question cannot be read"
    elif (( stuck )) && [[ "$state" == "done" ]]; then
      k=unreadable why="the STUCK holds a finished answer"
    elif [[ "$state" == "done" ]]; then
      k="done"
    elif [[ -n "$REFUSAL" ]]; then
      k=skipped why="$REFUSAL"
    elif (( blocked )); then
      k=skipped why="blocked by a STUCK with no question number"
      (( ! stuck )) || why="no question number"
    elif (( stuck )) && [[ "$type" == issue ]] && ! _state_knows "$project" "$name"; then
      # A question STUCK that devDoc sync brought here is held elsewhere: to
      # answer or finish it would mark that machine's row and write this one's
      # line.
      k=skipped why="not in this machine's state"
      (( ! STATE_BAD )) || k=unreadable why="this machine's state file cannot be read"
    elif [[ "$state" == unfinished ]]; then
      k=unfinished why="$(question_finish_line "$project" "$subject" "$nn")" || true
    elif (( ! stuck )); then
      k=in-session why="$TITLE"
      [[ "$kind" != notify-only ]] || k=notify-only
    else
      k=held why="$TITLE"
      printf -v rec '%s/questions/%02d-%s.md' "$d" "$((10#$nn))" "$step"
      if [[ -e "$rec" && "$(question_state "$rec" 2>/dev/null)" == "done" ]]; then
        k=skipped why="already answered"
      fi
    fi
    created=""
    [[ "$k" == "done" ]] || created="$(stuck_header_value "$path" Created)" || created=""
    _emit "$k" "$project" "$subject" "$nn" "$step" "$path" "${why:--}" "$created"
  done <<< "$list"
}

# _devdoc_of <project>: set PDIR to its devdoc directory. 1 when that cannot be
# read: PDIR_WHY is the reason, and PDIR the path ("" when there is none).
_devdoc_of() {
  PDIR_WHY="its devdoc directory does not resolve"
  PDIR="$(project_devdoc_dir "$1" 2>/dev/null)" || { PDIR=""; return 1; }
  PDIR="${PDIR%/}" PDIR_WHY="its devdoc directory is missing or cannot be read"
  [[ -d "$PDIR" && -r "$PDIR" && -x "$PDIR" ]]
}

# _scan_project <project>: every directory directly under its devdoc, not only
# the active and parked issues (a notify-only question can outlive cleanup),
# then its capture drafts.
_scan_project() {
  local project="$1" devdoc d name
  if ! _devdoc_of "$project"; then
    _emit unreadable "$project" - - - "$PDIR" "$PDIR_WHY"
    return 0
  fi
  devdoc="$PDIR"
  PROJECTS_READ=$((PROJECTS_READ + 1))
  for d in "$devdoc"/*/; do
    d="${d%/}" name="${d##*/}"
    [[ -d "$d" && "$name" != Captures ]] || continue
    _scan_dir issue "$project" "$name" "$d"
  done
  d="$devdoc/Captures"
  [[ -e "$d" || -L "$d" ]] || return 0
  if [[ ! -d "$d" || ! -r "$d" || ! -x "$d" ]]; then
    _emit unreadable "$project" - - - "$d" "its Captures directory cannot be read"
    return 0
  fi
  for d in "$devdoc"/Captures/*/; do
    d="${d%/}"
    [[ -d "$d" ]] || continue
    _scan_dir capture "$project" "${d##*/}" "$d"
  done
}

# _list: every row, the closing line, and the exit.
_list() {
  local names p rows
  if ! names="$(config_list_projects 2>/dev/null)"; then
    _emit unreadable - - - - "$(config_path)" "config.toml is missing or cannot be read"
  elif [[ -z "$names" ]]; then
    _emit unreadable - - - - "$(config_path)" "no project is configured"
  fi
  while IFS= read -r p; do
    [[ -z "$p" ]] || _scan_project "$p"
  done <<< "$names"
  # Read whole before anything is printed: a printer that failed part-way must
  # not be followed by a closing line.
  if ! rows="$(_print_rows)"; then
    printf 'questions.sh: cannot print the questions\n' >&2
    exit 3
  fi
  [[ -z "$rows" ]] || printf '%s\n' "$rows"
  if (( UNREAD )); then
    printf '# %s projects read, %s things could not be read\n' "$PROJECTS_READ" "$UNREAD"
    exit 3
  elif [[ -z "$rows" ]]; then
    printf 'nothing is waiting (%s projects read)\n' "$PROJECTS_READ"
  else
    printf '# %s projects read\n' "$PROJECTS_READ"
  fi
}

# _unreadable <path> <reason>: --show's exit 3.
_unreadable() {
  printf 'questions.sh: cannot read %s: %s\n' "$1" "$2" >&2
  exit 3
}

# _show <project> (<issue> | --capture <slug>) <NN>: one question to ask.
_show() {
  local type=issue project="${1-}" name nn d i pick=-1 kind parked=- h line n=0 out
  if [[ "${2-}" == --capture ]]; then
    type=capture
    shift
  fi
  (( $# == 3 )) || _refuse usage
  name="$2" nn="$3"
  [[ "$nn" =~ ^[0-9]{2,4}$ ]] || _refuse usage
  if [[ "$type" == issue ]]; then
    _issue_id_ok "$name" || _refuse usage
  else
    case "$name" in ""|.*|-*|*/*) _refuse usage ;; esac
  fi
  config_list_projects > /dev/null 2>&1 || _unreadable "$(config_path)" "config.toml is missing or cannot be read"
  config_is_project "$project" || _refuse usage
  _devdoc_of "$project" || _unreadable "${PDIR:-$project}" "$PDIR_WHY"
  d="$PDIR/$name"
  [[ "$type" == issue ]] || d="$PDIR/Captures/$name"
  [[ ! -d "$d" ]] || _scan_dir "$type" "$project" "$name" "$d"

  # The STUCK first, then a question that is not done, then a done one.
  for i in "${!Q_KIND[@]}"; do
    [[ "${Q_NN[$i]}" != - ]] || continue
    (( 10#${Q_NN[$i]} == 10#$nn )) || continue
    if [[ "${Q_PATH[$i]}" == "$d/STUCK" ]]; then pick="$i"; break; fi
    if (( pick < 0 )) || [[ "${Q_KIND[$pick]}" == "done" ]]; then pick="$i"; fi
  done
  if (( pick < 0 )); then
    # Not found among what was read: gone only when everything was.
    for i in "${!Q_KIND[@]}"; do
      [[ "${Q_KIND[$i]}" != unreadable ]] || _unreadable "${Q_PATH[$i]}" "${Q_WHY[$i]}"
    done
    printf 'not asked: gone\n'
    exit 4
  fi
  kind="${Q_KIND[$pick]}"
  case "$kind" in
    held|notify-only) ;;
    unreadable) _unreadable "${Q_PATH[$pick]}" "${Q_WHY[$pick]}" ;;
    skipped) printf 'not asked: skipped: %s\n' "${Q_WHY[$pick]}"; exit 4 ;;
    *) printf 'not asked: %s\n' "$kind"; exit 4 ;;
  esac
  if [[ "$kind" == held && "$type" == issue ]]; then
    parked=no
    ! _parked "$name" || parked=yes
  fi
  # Called bare: it leaves the sections in _QL_BODY.
  question_body "${Q_PATH[$pick]}" > /dev/null || _unreadable "${Q_PATH[$pick]}" "the question cannot be read"
  while IFS= read -r line; do
    [[ ! "$line" =~ $QUESTION_OPTION_RE ]] || n=$((n + 1))
  done <<< "${_QL_BODY[Options]-}"
  [[ "$type" == issue ]] || name="--capture $name"
  out="$(
    printf 'kind: %s\nproject: %s\nsubject: %s\nnumber: %s\nstep: %s\nwaited: %s\nparked: %s\ntitle: %s\noptions: %s\n' \
      "$kind" "$project" "$name" "${Q_NN[$pick]}" "${Q_STEP[$pick]}" "${Q_WAITED[$pick]}" "$parked" \
      "${Q_WHY[$pick]//[[:cntrl:]]/ }" "$n"
    for h in "${QUESTION_SECTIONS[@]}"; do
      printf '## %s\n' "$h"
      while IFS= read -r line; do printf '| %s\n' "$line"; done <<< "${_QL_BODY[$h]%$'\n'}"
    done
  )"
  printf '%s\n' "$out" | python3 -X utf8 -c "$CLEAN_PY"'
for raw in sys.stdin.buffer.read().split(b"\n")[:-1]:
    sys.stdout.buffer.write((clean(raw.decode("utf-8", "replace"), True) + "\n").encode("utf-8"))
'
}

NOW="$(date +%s)"
# Bash ends the script inside the prime when config.toml cannot be read, and
# both forms name that case themselves.
[[ ! -r "$(config_path)" ]] || config_prime_all
case "${1-}" in
  "") (( $# == 0 )) || _refuse usage
      _list ;;
  --show) shift
          _show "$@" ;;
  *) _refuse usage ;;
esac
