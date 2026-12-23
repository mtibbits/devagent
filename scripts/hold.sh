#!/usr/bin/env bash
# scripts/hold.sh — #962: a step's one helper for an operator question.
#
#   hold.sh <project> <issue> --step <step-name> --reason <one line> --question-file <path>
#   hold.sh <project> <issue> --step <step-name> --no-ask [--reason <one line> --question-file <path>]
#   hold.sh <project> <issue> --notify-only --step <name> (--reason <one line> --question-file <path> [--no-ask] | --no-ask)
#   hold.sh <project> <issue> --notify-only --reason <text> [--no-ask]
#   hold.sh <project> --capture <slug> [--notify-only] --step <name> [--run r<N>] (--reason <one line> --question-file <path> | --no-ask [--reason <one line> --question-file <path>])
#   hold.sh <project> --capture <slug> [--notify-only] --reason <text> [--no-ask]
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
# (exit 0), or, interactive, exits 3 and the session asks. A step has one
# notify-only question at a time, until its answer is acted on: over its open
# record the same question is a re-run (no new record), and any other is
# refused (`notify-pending`). --no-ask
# with no question file writes no record: it sends the line for the step's
# open notify-only record. <step> is a row of the active revision block or any
# other lower-case name (`Step: - <name>`).
#
# --capture <slug> (#965) names a capture draft, `<devdoc>/Captures/<slug>`, in
# the issue's place, and implies --notify-only: it stops no issue. With no
# --step it is a capture notice, the notice above with `capture` on its line.
# With --step it is a capture question, written in the capture's directory
# with `Step: - <name>[ r<N>]`, no `Blocking:` line and the answer line
# `/devagent:answer <project> --capture <slug> <NN> <id>`. Unattended or
# --no-ask it is the capture's STUCK, with one `notify` line, and its path is
# printed; interactive it is the open record questions/<NN>-<name>.md, exit 3.
# A capture has one STUCK at a time: over its own unanswered question STUCK of
# the step, the same question in either mode sends the line again and leaves
# the STUCK as it is; another question is refused (`capture-stuck`), and a
# STUCK whose answer is unfinished is refused with its finish line
# (`capture-unfinished`).
#
# Exits: 0 held (also a completed re-entry), a notice told, or a notify-only
# or capture question's line sent; 3 ask; 2 refused (`hold.sh: refused (<id>):
# <rule>` on stderr); 1 a lock timeout, a notify check that could not run, a
# failed write, or a hold or notify line not appended (a notify-only
# question's path, or a capture's STUCK path, is on stdout exactly when it is
# on disk); a trust or quarantine code; park's code after a refused park (2
# and 3 reported as 1).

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
  [usage]='hold.sh <project> <issue> --step <step-name> (--reason <one line> --question-file <path> | --no-ask [--reason <one line> --question-file <path>]) | hold.sh <project> <issue> --notify-only --step <name> (--reason <one line> --question-file <path> [--no-ask] | --no-ask) | hold.sh <project> <issue> --notify-only --reason <text> [--no-ask] | hold.sh <project> --capture <slug> [--notify-only] --step <name> [--run r<N>] (--reason <one line> --question-file <path> | --no-ask [--reason <one line> --question-file <path>]) | hold.sh <project> --capture <slug> [--notify-only] --reason <text> [--no-ask]'
  [issue]='the issue has no checklist'
  [no-log]='the checklist has no ## Log section'
  [step]='--step must name a row of the active revision block'
  [step-done]='--step names a row marked [x] or [-]'
  [reason]='--reason must be one non-blank line of at most 200 bytes'
  [notice-reason]='a notice reason is one non-blank line of at most 120 bytes'
  [step-name]='--step of a notify-only or capture question is a lower-case letter, then lower-case letters, digits or -, and is not grant, round, redraft or wave'
  [capture]='--capture must name a draft under the project'"'"'s Captures directory'
  [run]='--run must be r and digits'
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
  [capture-stuck]='the capture already has a STUCK: answer it with /devagent:answer <project> --capture <slug>, or remove a STUCK that is no question'
  [capture-unfinished]='the capture'"'"'s question STUCK has an unfinished answer; finish it with <path>'
  [notify-pending]='the step already has a notify-only question whose answer is not yet acted on, <path>: answer it, or act on its answer, first, or ask the new one at another step name'
  [unfinished]='the step has an unfinished answer; finish it with /devagent:answer … --finish'
  [unreadable]='cannot read <path>; fix it, then retry'
  [notify]='the notifications check refused the hold line'
)

# _refuse <id> [<path>]: the refusal line, exit 2. With <path>, the rule's
# `<path>` is replaced by it. Outside the usage line, a rule's `<project>` and
# `<slug>` are the call's own, once it has a capture.
_refuse() {
  local rule="${HOLD_RULE[$1]}"
  (( $# < 2 )) || rule="${rule%%<path>*}$2${rule#*<path>}"
  if [[ "$1" != usage && -n "${capture:-}" ]]; then
    rule="${rule//<project>/$project}"
    rule="${rule//<slug>/$capture}"
  fi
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
# subject_dir is the directory the question is written in: the issue's, or the
# capture's (#965).
_HOLD_MADE_QDIR=0 _HOLD_TMP=""
_hold_exit() {
  # errexit is live in a trap: one failing rm must not skip the unlock or turn
  # the script's status into 1.
  set +e
  question_unlock
  [[ -z "$_HOLD_TMP" ]] || rm -f "$_HOLD_TMP" 2>/dev/null
  if (( _HOLD_MADE_QDIR )); then rmdir "$subject_dir/questions" 2>/dev/null || true; fi
}

# _one_line <text> <max>: 0 iff <text> is one non-blank line of at most <max>
# bytes. Bytes, under LC_ALL=C, whatever the session locale.
_one_line() {
  local LC_ALL=C
  [[ "$1" == *[![:space:]]* && "$1" != *$'\n'* && "$1" != *$'\r'* && ${#1} -le $2 ]]
}

# _run_ok <text>: 0 iff <text> is a capture step's run, `r` and digits (bytes,
# under LC_ALL=C).
_run_ok() {
  local LC_ALL=C
  [[ "$1" =~ ^r[0-9]+$ ]]
}

# _lock: take the question lock of the subject's directory, held to the end
# through the one EXIT trap. A timeout exits 1.
_lock() {
  [[ -d "$subject_dir/questions" ]] || _HOLD_MADE_QDIR=1
  trap _hold_exit EXIT
  question_lock "$subject_dir" || exit 1
}

# _number: set nn to the next question number; call it inside the lock. Exits 1
# when none is left.
_number() {
  nn="$(question_next_number "$subject_dir")" \
    || { echo "hold.sh: no question number is left (9999 used) in $subject_dir" >&2; exit 1; }
}

# _render_to <tmp> <question-file> <NN> [<step text> <who> <subject>]: render
# the question into <tmp> with the umask mode (stuck_umask_mode, checklist.sh:
# the one home, #972). A step that is no checklist row (step_num `-`) has no
# last good row. A capture question gives the last three: its step with the
# run (`crrf r3`), what its answer line names (`--capture <slug>`) and the
# subject `capture`; left out, they are the step, the issue and `issue`.
_render_to() {
  local last_good="(none)"
  [[ "$step_num" == - ]] || last_good="$(stuck_last_good "$checklist" "$step_num")" || return 1
  question_render "$2" "$project" "${5:-$issue}" "${4:-$step}" "$step_num" "$reason" \
    "$last_good" "$3" "$(date -Iseconds)" "${6:-issue}" > "$1" || return 1
  chmod "$(stuck_umask_mode)" "$1"
}

# _notice <issue=<issue> | capture=<slug>>: the notice (#965). The operator is
# told the reason, and nothing is stopped. It takes no lock and writes nothing
# in the subject's directory: no STUCK, no row mark, no park, no checklist log
# entry. The unattended way it appends one `notify` line, which names the
# issue or the capture as given, and prints nothing; interactive it prints
# the reason and appends nothing. It always exits.
_notice() {
  local fields=(event=notify "project=$project" "$1" "detail=$reason")
  _one_line "$reason" 120 || _refuse notice-reason
  if (( unattended )); then
    _notify_checked "${fields[@]}"
    notify_append "${fields[@]}" || exit 1
    exit 0
  fi
  printf '%s\n' "$reason"
  exit 0
}

# _refuse_unfinished: inside the lock, in both modes. A blocking record of the
# step whose answer is unfinished, or that cannot be read
# (question_unfinished_record), is never asked again: it is refused, and
# nothing is written.
_refuse_unfinished() {
  question_unfinished_record "$subject_dir" "$step" \
    || { echo "hold.sh: cannot list the questions of $subject_dir" >&2; exit 1; }
  [[ "$_QU_STATE" != unreadable ]] || _refuse unreadable "$_QU_PATH"
  [[ "$_QU_STATE" != unfinished ]] || _refuse unfinished
}

# _question_of_record issue|capture: with no question file (--no-ask only),
# the question is the step's open record's: its four sections, checked as a
# question file's are at that subject, and its reason. Sets qfile and reason.
_question_of_record() {
  [[ -n "$record" ]] || _refuse no-question
  _HOLD_TMP="$(mktemp "$subject_dir/questions/.body.XXXXXX")"
  question_body "$record" > "$_HOLD_TMP"
  _id="$(question_validate "$_HOLD_TMP" "$step" "$1")" || _refuse "${_id:-question-file}"
  qfile="$_HOLD_TMP"
  reason="$(question_reason "$record")"
}

# _render_numbered [<step text> <who> <subject>]: the open record's number,
# else the next, and the question rendered once for either branch into a temp
# under questions/ (_render_to, which takes the three arguments). Sets nn and
# tmp.
_render_numbered() {
  if [[ -n "$record" ]]; then
    nn="${record##*/}"; nn="${nn%%-*}"
  else
    _number
  fi
  tmp="$(mktemp "$subject_dir/questions/.tmp.XXXXXX")"
  _render_to "$tmp" "$qfile" "$nn" "$@" || { rm -f "$tmp"; exit 1; }
}

# _publish_stuck <id>: publish the render as the subject's STUCK, never over
# one that is there. A STUCK that appeared is another stop, refused as <id>
# (`one-stop`; a capture's is `capture-stuck`); none at all is a failed write.
_publish_stuck() {
  question_publish "$tmp" "$subject_dir/STUCK" && return 0
  [[ -e "$subject_dir/STUCK" || -L "$subject_dir/STUCK" ]] && _refuse "$1"
  echo "hold.sh: could not write $subject_dir/STUCK" >&2
  exit 1
}

# _publish_ask: the ask. Publish the render as the step's open record (an
# earlier one is rewritten in place), print its path and exit 3.
_publish_ask() {
  [[ -n "$record" ]] || record="$subject_dir/questions/$nn-$step.md"
  if question_move "$tmp" "$record"; then
    _HOLD_MADE_QDIR=0
    printf '%s\n' "$record"
    exit 3
  fi
  rm -f "$tmp"
  echo "hold.sh: could not write $record" >&2
  exit 1
}

# ---- the capture forms (#965) ------------------------------------------------
# _capture_line <NN>: set _cline to the fields of the capture question's
# `notify` line.
_capture_line() {
  _cline=(event=notify "project=$project" "capture=$capture" "step=$step"
          "question=$subject_dir/STUCK" "detail=capture question $1 at $step")
}

# _notify_pending: inside the lock, before a new notify-only record. Refuses
# (`notify-pending`) while the step has a notify-only record that is not done
# (open, unfinished, or one it cannot read) or a done answer the door would
# still return (answer_for_step --notify-only: not acted on). A list or a log
# it cannot read exits 1: "cannot tell" is never "nothing pending".
_notify_pending() {
  local list state st kind path pend
  list="$(question_list "$issue_dir")" \
    || { echo "hold.sh: cannot list the questions of $issue_dir" >&2; exit 1; }
  while IFS=$'\t' read -r state _ st kind path; do
    if [[ "$kind" == notify-only && "$st" == "$step" && "$state" != "done" ]]; then
      _refuse notify-pending "$path"
    fi
  done <<< "$list"
  pend="$(answer_for_step "$issue_dir" "$step" --notify-only)" \
    || { echo "hold.sh: cannot read the answers of $issue_dir" >&2; exit 1; }
  [[ -z "$pend" ]] || _refuse notify-pending "${pend%%$'\t'*}"
}

# _notify_only_line <NN> <record>: the notify-only question's line, into
# _nline (its fields, for _notify_checked and notify_append).
_notify_only_line() {
  _nline=(event=notify "project=$project" "issue=$issue" "step=$step"
          "question=$2" "detail=notify-only question $1 at $step")
}

# _capture_send <NN>: append the capture question's line and print the STUCK's
# path, whatever the append's status: the STUCK is in place. Exits 0, or 1
# when the line was not appended.
_capture_send() {
  local rc=0
  _capture_line "$1"
  notify_append "${_cline[@]}" || rc=1
  printf '%s\n' "$subject_dir/STUCK"
  exit "$rc"
}

# _capture: the capture notice and the capture question. It is called between
# the entry check and the quarantine guard, since a capture has no guard, and
# it always exits. It resolves the capture through question_capture_dir, the
# one resolver, and never marks a row, parks an issue or writes a log entry.
# Checks, in order: the capture; for a notice its reason, and the notice ends
# there; the step name; the run; the reason; the question file; the unattended
# way, the line. Then, inside the capture's question lock, in both modes: the
# capture's STUCK, an unfinished answer, the step's open record, the number
# and the render, and the publish.
_capture() {
  local rc=0 stuck kind n0 rname rrun step_row="$step${run:+ $run}"
  subject_dir="$(question_capture_dir "$project" "$capture")" || rc=$?
  (( rc != 2 )) || _refuse capture
  (( rc == 0 )) || exit 1
  (( ! notice )) || _notice "capture=$capture"
  question_step_name_ok "$step" || _refuse step-name
  [[ -z "$run" ]] || _run_ok "$run" || _refuse run
  (( ! have_r )) || _one_line "$reason" 200 || _refuse reason
  if (( have_q )); then
    _id="$(question_validate "$qfile" "$step" capture)" || _refuse "${_id:-question-file}"
  fi
  stuck="$subject_dir/STUCK"
  # The line's own checks, before anything is written. The number here only
  # fills the detail's shape; the real one is taken, or read, under the lock.
  if (( unattended )); then
    n0="$(question_next_number "$subject_dir" 2>/dev/null)" || n0=01
    _capture_line "$n0"
    _notify_checked "${_cline[@]}"
  fi
  _lock
  # A capture has one STUCK at a time. Its own unanswered question STUCK of
  # this step was raised the unattended way, so the same question again is a
  # re-run in either mode: an open record with its number goes, the line is
  # sent again (no log proves an earlier send, and a second line is harmless)
  # and the STUCK's bytes stay. A question file with other sections is another
  # question, refused; a question STUCK whose answer is unfinished is refused
  # with its finish line; any other STUCK is refused.
  kind="$(stuck_kind "$subject_dir")"
  if [[ "$kind" != none ]]; then
    if [[ "$kind" == question && "$(question_step "$stuck")" == "$step" ]] \
       && ! question_answered "$stuck" \
       && nn="$(question_number "$stuck")"; then
      if (( have_q )) && [[ "$(question_body "$qfile")" != "$(question_body "$stuck")" ]]; then
        _refuse capture-stuck
      fi
      # An interactive call sends a line here too, so it checks it here.
      if (( ! unattended )); then
        _capture_line "$nn"
        _notify_checked "${_cline[@]}"
      fi
      record="$(question_open_record "$subject_dir" "$step")"
      rname="${record##*/}"
      [[ "${rname%%-*}" != "$nn" ]] || rm -f "$record"
      _capture_send "$nn"
    fi
    if [[ "$kind" == question ]] && _question_scan "$stuck" \
       && [[ "$_QS_STATE" == unfinished ]] && nn="$(question_number "$stuck")"; then
      _refuse capture-unfinished "$(question_finish_line "$project" "--capture $capture" "$nn")"
    fi
    _refuse capture-stuck
  fi
  _refuse_unfinished
  record="$(question_open_record "$subject_dir" "$step")"
  if (( ! have_q )); then
    _question_of_record capture
    # --run comes with a question file, so here the run is the record's own:
    # the third word of its `Step:` row (`- crrf r3`).
    IFS=$' \t' read -r _ rname rrun _ <<< "$(question_step_row "$record")"
    [[ "$rname" != "$step" ]] || ! _run_ok "$rrun" || step_row="$step $rrun"
  fi
  step_num=-
  _render_numbered "$step_row" "--capture $capture" capture
  if (( unattended )); then
    _publish_stuck capture-stuck
    [[ -z "$record" ]] || rm -f "$record"
    _capture_send "$nn"
  fi
  _publish_ask
}

# ---- argv ----------------------------------------------------------------
project="" issue="" step="" reason="" qfile="" capture="" run="" no_ask=0 notify_only=0
_pos=()
# A value flag's value is never empty, so a set variable is a repeated flag.
while (( $# )); do
  case "$1" in
    --step|--reason|--question-file|--capture|--run)
      (( $# >= 2 )) && [[ -n "$2" ]] || _refuse usage
      case "$1" in
        --step) [[ -z "$step" ]] || _refuse usage; step="$2" ;;
        --reason) [[ -z "$reason" ]] || _refuse usage; reason="$2" ;;
        --question-file) [[ -z "$qfile" ]] || _refuse usage; qfile="$2" ;;
        --capture) [[ -z "$capture" ]] || _refuse usage; capture="$2" ;;
        --run) [[ -z "$run" ]] || _refuse usage; run="$2" ;;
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
if [[ -n "$capture" ]]; then
  # --capture <slug> (#965) takes the issue's place, and implies --notify-only:
  # a capture question or notice stops no issue.
  (( ${#_pos[@]} == 1 )) || _refuse usage
  project="${_pos[0]}"
  [[ -n "$project" ]] || _refuse usage
  notify_only=1
else
  (( ${#_pos[@]} == 2 )) || _refuse usage
  project="${_pos[0]}" issue="${_pos[1]}"
  [[ -n "$project" && -n "$issue" ]] || _refuse usage
  # The tracker id shape (the notifications file's issue rule): no path, so the
  # id the quarantine guard checks is the directory written to. No dot either:
  # the state layer refuses one (a dot nests a TOML table), so the park would
  # record a parked entry state_list_parked never lists.
  [[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] && _state_issue_id_ok "$issue" || _refuse usage
  # --run is the run of a capture's step.
  [[ -z "$run" ]] || _refuse usage
fi
# --notify-only with no --step is a notice (#965); every other form names a step.
notice=0
if (( notify_only )) && [[ -z "$step" ]]; then notice=1; fi
(( notice )) || [[ -n "$step" ]] || _refuse usage
have_r=0 have_q=0
[[ -z "$reason" ]] || have_r=1
[[ -z "$qfile" ]] || have_q=1
if (( notice )); then
  # A notice is its reason, and has no question file and no run.
  (( have_r && ! have_q )) || _refuse usage
  [[ -z "$run" ]] || _refuse usage
else
  # --reason and --question-file come together; neither is legal only with --no-ask.
  (( have_r == have_q )) || _refuse usage
  (( have_q || no_ask )) || _refuse usage
  # --run comes with a question file: with none, the open record's row has it.
  [[ -z "$run" ]] || (( have_q )) || _refuse usage
fi
config_is_project "$project" || _refuse usage

# The unattended way: the marker is set, or --no-ask is given. A notice and a
# notify-only or capture question then send their line, and the hold's own
# flow holds.
unattended=0
if (( no_ask )) || devagent_unattended; then unattended=1; fi

trust_entry_check "hold" "$project"
# A capture has no quarantine guard: its flow leaves here (#965).
if [[ -n "$capture" ]]; then _capture; fi
quarantine_guard "hold" "$project" "$issue"

issue_dir="$(issue_dir_for "$project" "$issue" 2>/dev/null)" || _refuse issue
subject_dir="$issue_dir"
checklist="$issue_dir/checklist.md"
[[ -f "$checklist" ]] || _refuse issue
grep -q '^## Log' "$checklist" || _refuse no-log

# ---- the notice (#965): the operator is told, and nothing is stopped --------
(( ! notice )) || _notice "issue=$issue"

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
    _notify_only_line "$_nn" "$issue_dir/questions/$_nn-$step.md"
    _notify_checked "${_nline[@]}"
  fi
  _lock
  # One notify-only question per step at a time, until its answer is acted on:
  # the same question again is a re-run of the open record (its bytes stay,
  # its line is sent again; the fallback of an ask that could not be shown),
  # and any other is refused (_notify_pending), so the door, which reads a
  # step's newest answer, never passes one over.
  record="$(question_open_notify_record "$issue_dir" "$step")"
  if (( have_q )) && [[ -n "$record" ]]; then
    [[ "$(question_body "$qfile")" == "$(question_body "$record")" ]] || _refuse notify-pending "$record"
    nn="${record##*/}"; nn="${nn%%-*}"
  elif (( have_q )); then
    _notify_pending
    # A new record: _render_numbered takes the next number while record is
    # empty.
    _render_numbered
    question_mark_nonblocking "$tmp" || { rm -f "$tmp"; exit 1; }
    record="$issue_dir/questions/$nn-$step.md"
    question_publish "$tmp" "$record" || { echo "hold.sh: could not write $record" >&2; exit 1; }
    _HOLD_MADE_QDIR=0
  else
    # --no-ask alone: the line of the step's open record, whose bytes stay.
    [[ -n "$record" ]] || _refuse no-question
    nn="${record##*/}"; nn="${nn%%-*}"
  fi
  # The record's path, whatever the exit from here on: the record is on disk.
  printf '%s\n' "$record"
  # The ask: the session shows the question; no line.
  (( unattended )) || exit 3
  _notify_only_line "$nn" "$record"
  notify_append "${_nline[@]}" || exit 1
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
_refuse_unfinished

record="$(question_open_record "$issue_dir" "$step")"

# With no question file (--no-ask only), the question is the open record's.
(( have_q )) || _question_of_record issue

# The open record's number, else the next; rendered once for either branch.
_render_numbered

if (( unattended )); then
  _publish_stuck one-stop
  _hold "$nn" "$reason" "$record"
fi

# The ask: publish the render as the open record, exit 3.
_publish_ask
