#!/usr/bin/env bash
# scripts/hold.sh — #962: a step's one helper for an operator question.
#
#   hold.sh <project> <issue> --step <step-name> --reason <one line> --question-file <path>
#   hold.sh <project> <issue> --step <step-name> --no-ask [--reason <one line> --question-file <path>]
#   hold.sh <project> <issue> --notify-only --step <name> (--reason <one line> --question-file <path> [--no-ask] | --no-ask)
#   hold.sh <project> <issue> --notify-only --reason <text> [--no-ask]
#
# Interactive (no unattended marker, no --no-ask): writes the open record
# questions/<NN>-<step>.md, prints its path and exits 3 — the session asks.
# Unattended or --no-ask: holds — writes the question STUCK, marks the step
# `[?]`, parks the issue, appends one `hold` line to the notifications file and
# prints the STUCK's path.
# Either mode refuses a step that has an unfinished answer, or a record that
# cannot be read (#1244): such a question is never asked again.
# Spec §5.3, §7.3; the format lives in scripts/lib/question-actions.sh.
#
# --notify-only (#965) stops nothing: no STUCK, no row mark, no park and no
# checklist log entry. With no --step it is a notice, which tells the operator
# its reason and takes no lock and writes nothing in the issue directory:
# unattended or --no-ask it appends one `notify` line and prints nothing;
# interactive it prints the reason and appends nothing. With --step it is a
# notify-only question: with a question file it writes a new record
# questions/<NN>-<step>.md whose second header line is `Blocking:    no` and
# prints its path, then, unattended or --no-ask, appends one `notify` line
# (exit 0), or, interactive, exits 3 and the session asks. --no-ask with no
# question file writes no record: it sends the line for the step's open
# notify-only record. <step> is a row of the active revision block or any
# other lower-case name (`Step: - <name>`).
#
# Exits: 0 held (also a completed re-entry), a notice told, or a notify-only
# question's line sent; 3 ask; 2 refused (`hold.sh: refused (<id>): <rule>` on
# stderr); 1 a lock timeout, a notify check that could not run, a failed write,
# or a hold or notify line not appended (a notify-only question's path is on
# stdout exactly when its record is on disk); a trust or quarantine code;
# park's code after a refused park (2 and 3 reported as 1).

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/state.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/log.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/notify.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"

# The rule printed with each refusal id. A rule never repeats question text.
declare -A HOLD_RULE=(
  [usage]='hold.sh <project> <issue> --step <step-name> (--reason <one line> --question-file <path> | --no-ask [--reason <one line> --question-file <path>]) | hold.sh <project> <issue> --notify-only --step <name> (--reason <one line> --question-file <path> [--no-ask] | --no-ask) | hold.sh <project> <issue> --notify-only --reason <text> [--no-ask]'
  [issue]='the issue has no checklist'
  [no-log]='the checklist has no ## Log section'
  [step]='--step must name a row of the active revision block'
  [step-done]='--step names a row marked [x] or [-]'
  [reason]='--reason must be one non-blank line of at most 200 bytes'
  [notice-reason]='a notice reason is one non-blank line of at most 120 bytes'
  [step-name]='--step of a notify-only or capture question is a lower-case letter, then lower-case letters, digits or -'
  [question-file]='the question file cannot be read'
  [heading]='the only ## headings are Question, Impediment, Options and Evidence, once each, in that order, with nothing before the first'
  [section]='each of the four sections must be present and hold a non-blank line'
  [option]='every non-blank ## Options line must be an option line (- `<id>` [(recommended)] <text>), and there must be one'
  [option-id]='option ids must be unique'
  [recommended]='exactly one option must be (recommended)'
  [tag]='an option tag must be registered'
  [tag-check]='an option tag value was refused by its check'
  [no-question]='--no-ask with no question file needs an open record for the step'
  [one-stop]='the issue already has a STUCK; one stop at a time'
  [unfinished]='the step has an unfinished answer; finish it with /devagent:answer … --finish'
  [unreadable]='cannot read <path>; fix it, then retry'
  [notify]='the notifications check refused the hold line'
)

# _refuse <id> [<path>]: the refusal line, exit 2. With <path>, the rule's
# `<path>` is replaced by it.
_refuse() {
  local rule="${HOLD_RULE[$1]}"
  (( $# < 2 )) || rule="${rule%%<path>*}$2${rule#*<path>}"
  printf 'hold.sh: refused (%s): %s\n' "$1" "$rule" >&2
  exit 2
}

# _notify_checked <key>=<value>...: the line's own checks, before anything is
# written. A refused line is `notify`; a check that could not run prints its
# text and exits 1.
_notify_checked() {
  local rc=0 out
  out="$(notify_check "$@" 2>&1)" || rc=$?
  (( rc != 2 )) || _refuse notify
  (( rc == 0 )) || { printf '%s\n' "$out" >&2; exit 1; }
}

# The one EXIT trap: release the lock, and remove a questions/ directory this
# run created that is still empty (a refusal after the lock writes nothing).
_HOLD_MADE_QDIR=0 _HOLD_TMP=""
_hold_exit() {
  # errexit is live in a trap: one failing rm must not skip the unlock or turn
  # the script's status into 1.
  set +e
  question_unlock
  [[ -z "$_HOLD_TMP" ]] || rm -f "$_HOLD_TMP" 2>/dev/null
  if (( _HOLD_MADE_QDIR )); then rmdir "$issue_dir/questions" 2>/dev/null || true; fi
}

# _one_line <text> <max>: 0 iff <text> is one non-blank line of at most <max>
# bytes. Bytes, under LC_ALL=C, whatever the session locale.
_one_line() {
  ( LC_ALL=C
    [[ "$1" == *[![:space:]]* && "$1" != *$'\n'* && "$1" != *$'\r'* && ${#1} -le $2 ]]
  )
}

# _lock: take the question lock of the issue directory, held to the end through
# the one EXIT trap. A timeout exits 1.
_lock() {
  [[ -d "$issue_dir/questions" ]] || _HOLD_MADE_QDIR=1
  trap _hold_exit EXIT
  question_lock "$issue_dir" || exit 1
}

# _number: set nn to the next question number; call it inside the lock. Exits 1
# when none is left.
_number() {
  nn="$(question_next_number "$issue_dir")" \
    || { echo "hold.sh: no question number is left (9999 used) in $issue_dir" >&2; exit 1; }
}

# _render_to <tmp> <question-file> <NN>: render the question into <tmp> with
# the umask mode (stuck_umask_mode, checklist.sh: the one home, #972). A step
# that is no checklist row (step_num `-`) has no last good row.
_render_to() {
  local last_good="(none)"
  [[ "$step_num" == - ]] || last_good="$(stuck_last_good "$checklist" "$step_num")" || return 1
  question_render "$2" "$project" "$issue" "$step" "$step_num" "$reason" \
    "$last_good" "$3" "$(date -Iseconds)" > "$1" || return 1
  chmod "$(stuck_umask_mode)" "$1"
}

# ---- argv ----------------------------------------------------------------
project="" issue="" step="" reason="" qfile="" no_ask=0 notify_only=0
_pos=()
# A value flag's value is never empty, so a set variable is a repeated flag.
while (( $# )); do
  case "$1" in
    --step|--reason|--question-file)
      (( $# >= 2 )) && [[ -n "$2" ]] || _refuse usage
      case "$1" in
        --step) [[ -z "$step" ]] || _refuse usage; step="$2" ;;
        --reason) [[ -z "$reason" ]] || _refuse usage; reason="$2" ;;
        --question-file) [[ -z "$qfile" ]] || _refuse usage; qfile="$2" ;;
      esac
      shift 2 ;;
    --no-ask)
      (( ! no_ask )) || _refuse usage
      no_ask=1; shift ;;
    --notify-only)
      (( ! notify_only )) || _refuse usage
      notify_only=1; shift ;;
    -*) _refuse usage ;;
    *) _pos+=("$1"); shift ;;
  esac
done
(( ${#_pos[@]} == 2 )) || _refuse usage
project="${_pos[0]}" issue="${_pos[1]}"
[[ -n "$project" && -n "$issue" ]] || _refuse usage
# --notify-only with no --step is a notice (#965); every other form names a step.
notice=0
if (( notify_only )) && [[ -z "$step" ]]; then notice=1; fi
(( notice )) || [[ -n "$step" ]] || _refuse usage
# The tracker id shape (the notifications file's issue rule): no path, so the
# id the quarantine guard checks is the directory written to. No dot either:
# the state layer refuses one (a dot nests a TOML table), so the park would
# record a parked entry state_list_parked never lists.
[[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] && _state_issue_id_ok "$issue" || _refuse usage
have_r=0 have_q=0
[[ -z "$reason" ]] || have_r=1
[[ -z "$qfile" ]] || have_q=1
if (( notice )); then
  # A notice is its reason, and has no question file.
  (( have_r && ! have_q )) || _refuse usage
else
  # --reason and --question-file come together; neither is legal only with --no-ask.
  (( have_r == have_q )) || _refuse usage
  (( have_q || no_ask )) || _refuse usage
fi
config_is_project "$project" || _refuse usage

trust_entry_check "hold" "$project"
quarantine_guard "hold" "$project" "$issue"

issue_dir="$(issue_dir_for "$project" "$issue" 2>/dev/null)" || _refuse issue
checklist="$issue_dir/checklist.md"
[[ -f "$checklist" ]] || _refuse issue
grep -q '^## Log' "$checklist" || _refuse no-log

# The unattended way: the marker is set, or --no-ask is given. A notice and a
# notify-only question then send their line, and the hold's own flow holds.
unattended=0
if (( no_ask )) || devagent_unattended; then unattended=1; fi

# ---- the notice (#965): the operator is told, and nothing is stopped --------
# No lock, and nothing written in the issue directory: no STUCK, no row mark,
# no park, no checklist log entry.
if (( notice )); then
  _one_line "$reason" 120 || _refuse notice-reason
  if (( unattended )); then
    _notify_checked event=notify "project=$project" "issue=$issue" "detail=$reason"
    notify_append event=notify "project=$project" "issue=$issue" "detail=$reason" || exit 1
    exit 0
  fi
  printf '%s\n' "$reason"
  exit 0
fi

# ---- the notify-only question (#965): never the hold below ------------------
# A record questions/<NN>-<step>.md with `Blocking: no`, and nothing else in
# the issue directory: no STUCK, no row mark, no park, no checklist log entry.
if (( notify_only )); then
  (( ! have_r )) || _one_line "$reason" 200 || _refuse reason
  # A row of the active revision block, whatever its mark, gives its number;
  # any other name is written `- <name>`.
  if ! { checklist_active_step_state_by_name "$checklist" "$step" > /dev/null 2>&1 \
         && step_num="$(checklist_step_num_by_name "$checklist" "$step")"; }; then
    question_step_name_ok "$step" || _refuse step-name
    step_num=-
  fi
  if (( have_q )); then
    _id="$(question_validate "$qfile" "$step" issue)" || _refuse "${_id:-question-file}"
  fi
  # The line's own checks, before anything is written. The number here only
  # fills the shape of the path and the detail; the real one is taken, or read
  # from the record, under the lock.
  if (( unattended )); then
    _nn="$(question_next_number "$issue_dir" 2>/dev/null)" || _nn=01
    _notify_checked event=notify "project=$project" "issue=$issue" "step=$step" \
      "question=$issue_dir/questions/$_nn-$step.md" "detail=notify-only question $_nn at $step"
  fi
  _lock
  if (( have_q )); then
    # A new record every time: a notify-only question never reuses one.
    _number
    record="$issue_dir/questions/$nn-$step.md"
    tmp="$(mktemp "$issue_dir/questions/.tmp.XXXXXX")"
    { _render_to "$tmp" "$qfile" "$nn" && question_mark_nonblocking "$tmp"; } || { rm -f "$tmp"; exit 1; }
    question_publish "$tmp" "$record" || { echo "hold.sh: could not write $record" >&2; exit 1; }
    _HOLD_MADE_QDIR=0
  else
    # --no-ask alone: the line of the step's open record, whose bytes stay.
    record="$(question_open_notify_record "$issue_dir" "$step")"
    [[ -n "$record" ]] || _refuse no-question
    nn="${record##*/}"; nn="${nn%%-*}"
  fi
  # The record's path, whatever the exit from here on: the record is on disk.
  printf '%s\n' "$record"
  # The ask: the session shows the question; no line.
  (( unattended )) || exit 3
  notify_append event=notify "project=$project" "issue=$issue" "step=$step" \
    "question=$record" "detail=notify-only question $nn at $step" || exit 1
  exit 0
fi

step_state="$(checklist_active_step_state_by_name "$checklist" "$step" 2>/dev/null)" || _refuse step
[[ "$step_state" != x && "$step_state" != - ]] || _refuse step-done
step_num="$(checklist_step_num_by_name "$checklist" "$step")" || _refuse step
(( ! have_r )) || _one_line "$reason" 200 || _refuse reason
if (( have_q )); then
  _id="$(question_validate "$qfile" "$step" issue)" || _refuse "${_id:-question-file}"
fi

# ---- the unattended way: the line's own checks, before anything is written --
# The number here only fills the detail's shape; the real one is taken under
# the lock.
if (( unattended )); then
  _nn="$(question_next_number "$issue_dir" 2>/dev/null)" || _nn=01
  _notify_checked event=hold "project=$project" "issue=$issue" "step=$step" "question=$issue_dir/STUCK" "detail=operator question $_nn at $step; parked"
fi

# ---- the lock: held to the end through the one EXIT trap -------------------
_lock

# ---- the hold --------------------------------------------------------------
# _restore_parked_row: on a parked issue whose `[P]` row is not <step>'s, return
# that row to the mark the LAST park entry naming it recorded (` ` or `~`),
# else to ` ` — the `[?]` row is the issue's one stop.
_restore_parked_row() {
  local pl line pnum pname g
  pl="$(checklist_find_glyph_line "$checklist" P)"
  [[ -n "$pl" ]] || return 0
  line="${pl%%:*}" pnum="${pl#*:}"
  pname="$(checklist_step_name_at_line "$checklist" "$line" 2>/dev/null)" || return 0
  [[ "$pname" != "$step" ]] || return 0
  g="$(sed -nE "s/${QUESTION_PARK_ENTRY_RE} \(row $pnum $pname was \[(.)\]\).*\$/\1/p" "$checklist" | tail -n 1)"
  [[ "$g" == " " || "$g" == "~" ]] || g=" "
  checklist_mark_line "$checklist" "$line" "$g"
}

_is_parked() { state_list_parked "$project" | grep -qxF -- "$issue"; }

# _hold <NN> <reason> <record-or-empty>: steps 3-7 (the STUCK is on disk).
_hold() {
  local nn="$1" why="$2" rec="$3" label park_rc=0 append_rc=0 parked=0
  [[ -z "$rec" ]] || rm -f "$rec"
  if _is_parked; then parked=1; _restore_parked_row; fi
  [[ "$(checklist_active_step_state_by_name "$checklist" "$step")" == "?" ]] \
    || checklist_mark_by_name "$checklist" "$step" '?'
  if (( parked )); then
    if grep -qE "${QUESTION_PARK_Q_RE} $nn: " "$checklist"; then
      label="parked"
    else
      label="already parked"
    fi
  else
    "$PLUGIN_ROOT/scripts/park.sh" "$project" "$issue" --reason "operator question $nn: $why" >&2 || park_rc=$?
    if (( park_rc == 0 )); then label="parked"; else label="park refused (exit $park_rc)"; fi
  fi
  if ! question_line_logged "$issue_dir" "$step" "$nn"; then
    notify_append event=hold "project=$project" "issue=$issue" "step=$step" \
      "question=$issue_dir/STUCK" "detail=operator question $nn at $step; $label" || append_rc=$?
    (( append_rc != 0 )) || log_append "$issue_dir" "$step" "$QUESTION_HOLD_LOGGED $nn"
  fi
  # The question's path, whatever the exit: the STUCK is in place, and an open
  # record the session may still hold has been removed.
  printf '%s\n' "$issue_dir/STUCK"
  if (( park_rc )); then
    (( park_rc != 2 && park_rc != 3 )) || exit 1
    exit "$park_rc"
  fi
  (( append_rc == 0 )) || exit 1
  exit 0
}

# ---- the STUCK branch, decided inside the lock (both modes) ----------------
# An unanswered question STUCK for this step is a re-entry: finish what is
# missing (record removal, `[?]`, park, line) and leave STUCK untouched. Any
# other STUCK is another stop: one stop at a time.
_kind="$(stuck_kind "$issue_dir")"
if [[ "$_kind" != none ]]; then
  if [[ "$_kind" == question && "$(question_step "$issue_dir/STUCK")" == "$step" ]] \
     && ! question_answered "$issue_dir/STUCK" \
     && nn="$(question_number "$issue_dir/STUCK")"; then
    record="$(question_open_record "$issue_dir" "$step")"
    _rn="${record##*/}"
    [[ "${_rn%%-*}" == "$nn" ]] || record=""
    _hold "$nn" "$(question_reason "$issue_dir/STUCK")" "$record"
  fi
  _refuse one-stop
fi

# ---- an answer the operator has not finished, inside the lock (both modes) --
# A blocking record of this step whose answer is unfinished, or that cannot be
# read (question_unfinished_record), is never asked again: it is refused, and
# nothing is written.
question_unfinished_record "$issue_dir" "$step" \
  || { echo "hold.sh: cannot list the questions of $issue_dir" >&2; exit 1; }
[[ "$_QU_STATE" != unreadable ]] || _refuse unreadable "$_QU_PATH"
[[ "$_QU_STATE" != unfinished ]] || _refuse unfinished

record="$(question_open_record "$issue_dir" "$step")"

# With no question file (--no-ask only), the question is the open record's.
if (( ! have_q )); then
  [[ -n "$record" ]] || _refuse no-question
  _HOLD_TMP="$(mktemp "$issue_dir/questions/.body.XXXXXX")"
  question_body "$record" > "$_HOLD_TMP"
  _id="$(question_validate "$_HOLD_TMP" "$step" issue)" || _refuse "${_id:-question-file}"
  qfile="$_HOLD_TMP"
  reason="$(question_reason "$record")"
fi

# The open record's number, else the next; rendered once for either branch.
if [[ -n "$record" ]]; then
  nn="${record##*/}"; nn="${nn%%-*}"
else
  _number
fi
tmp="$(mktemp "$issue_dir/questions/.tmp.XXXXXX")"
_render_to "$tmp" "$qfile" "$nn" || { rm -f "$tmp"; exit 1; }

if (( unattended )); then
  if ! question_publish "$tmp" "$issue_dir/STUCK"; then
    # A STUCK that appeared is another stop; none at all is a failed write.
    [[ -e "$issue_dir/STUCK" || -L "$issue_dir/STUCK" ]] && _refuse one-stop
    echo "hold.sh: could not write $issue_dir/STUCK" >&2
    exit 1
  fi
  _hold "$nn" "$reason" "$record"
fi

# The ask: publish the render as the open record, exit 3.
[[ -n "$record" ]] || record="$issue_dir/questions/$nn-$step.md"
# W:d-749: a Windows rename can fail while a reader holds the target open.
for _try in 1 2 3 4 5; do
  if mv -f "$tmp" "$record" 2>/dev/null; then
    _HOLD_MADE_QDIR=0
    printf '%s\n' "$record"
    exit 3
  fi
  sleep 0.2
done
rm -f "$tmp"
echo "hold.sh: could not write $record" >&2
exit 1
