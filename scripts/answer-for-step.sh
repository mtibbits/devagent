#!/usr/bin/env bash
# scripts/answer-for-step.sh — #1244: the door a step run by the model reads
# its operator answer through.
#
#   answer-for-step.sh <project> <issue> <step> [--blocking | --notify-only]
#   answer-for-step.sh <project> --capture <slug> <step>
#   answer-for-step.sh <project> --capture <slug> --acted <NN>
#
# The first two forms read. Each prints answer_for_step's line,
# `<record path><TAB><option id | (none)>`: the step's newest done answer,
# unless a step has logged that it acted on it (an issue) or the record holds
# its `Acted:` line (a capture, #965). They print nothing when there is no
# such answer. The reader and every rule of it live in
# scripts/lib/question-actions.sh; this script checks its arguments and finds
# the issue directory, or the capture's through question_capture_dir, nothing
# more.
# The answer to a post's question is never the step's (#1331): the read passes
# it over. When a post the step holds has such an answer waiting, the first
# form says so on stderr with the command that acts on it (_name_held_answers);
# stdout and the exit are the same.
# The read forms are read-only: no lock, no trust or quarantine call, no
# refusal on the unattended marker, and the project, the issue or the capture
# and the step come from argv alone, never from the active issue. Spec §7.6.
#
# The third form is the door's one write (#965): it records that the caller
# acted on the answer of the capture's question <NN>, by appending
# `Acted:       <ISO 8601>` to that question's done record (answer_acted),
# under the capture's question lock. It prints nothing. A caller runs it
# before `file.sh` files the capture, so that the line is in the commit that
# files it. A script that writes under the devdoc is an entry point, so this
# form alone reaches trust_entry_check; a capture has no quarantine guard. An
# issue's answer has no such form: its step logs the acted-on entry through
# checklist-log.sh.
#
# Exits: 0 with the line or with nothing; 2 a usage error (the three usage
# lines on stderr, nothing on stdout): a flag in the wrong form; a step the
# issue's checklist does not name, unless the call is --notify-only and the
# step is a step name (#965); a capture's step that is no step name; an <NN>
# that is not two to four digits; a slug that names no capture draft of the
# project. 1 it cannot tell or cannot record (the project's devdoc directory
# does not resolve, the questions cannot be listed, the issue's checklist.md
# is there and cannot be read, the answer's `Option:` is not an option id, or,
# for --acted, the capture has no done record of that number, the question
# lock is busy or the record cannot be written): stop and report. --acted
# also exits with the entry check's trust code.

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"

# _usage: the three usage lines, one per form, exit 2. A printf, not die: die
# exits 1 and puts the script name in front of a line that already starts
# with it.
_usage() {
  printf 'answer-for-step.sh: usage: answer-for-step.sh %s\n' \
    '<project> <issue> <step> [--blocking | --notify-only]' \
    '<project> --capture <slug> <step>' \
    '<project> --capture <slug> --acted <NN>' >&2
  exit 2
}

# _name_held_answers: one stderr line for each held comment or body edit of the
# step whose answer is done and not acted on.
_name_held_answers() {
  local list state nn st kind path rc what
  [[ -d "$issue_dir/posts" ]] || return 0
  list="$(question_list "$issue_dir")" || return 0
  while IFS=$'\t' read -r state nn st kind path; do
    [[ "$state" == "done" && "$st" == "$step" && "$kind" == blocking && "${path##*/}" != STUCK ]] || continue
    question_post "$path" || continue
    case "$_QP_PATH" in
      *-comment.md) what=comment ;;
      *-edit-body.md) what=edit ;;
      *) continue ;;
    esac
    [[ "$(stuck_header_value "$issue_dir/${_QP_PATH%.md}.state" State)" == held ]] || continue
    rc=0
    question_acted_logged "$issue_dir" "$nn" || rc=$?
    (( rc == 1 )) || continue
    printf "answer-for-step.sh: question %s is a held %s's (%s) and is answered; run post.sh %s %s --resume first\n" \
      "$nn" "$what" "$_QP_PATH" "$project" "$issue" >&2
  done <<< "$list"
}

# _read_issue: the first form. It always exits.
_read_issue() {
  local devdoc issue_dir step_is_row=1 rc=0 line
  # Not issue_dir_for: inside a `$( )` its project_devdoc_dir death ends only
  # the inner shell, and it goes on to print `/<issue>` with status 0. Resolved
  # here, the failure is this script's exit 1 with project_devdoc_dir's
  # message; the path is issue_dir_for's, `<devdoc>/<issue>`.
  devdoc="$(project_devdoc_dir "$project")" || exit 1
  issue_dir="${devdoc%/}/$issue"
  [[ -d "$issue_dir" ]] || _usage
  # A step the issue's checklist does not name (a misspelling) is a usage
  # error, never "no answer": the step would ask again. As hold.sh's --step
  # check. With --notify-only a step that is no row is read when it is a step
  # name (question_step_name_ok), as hold.sh's `--notify-only --step` takes it
  # (#965): a notify-only question is asked at any step, `reap` for one.
  if [[ -f "$issue_dir/checklist.md" && -r "$issue_dir/checklist.md" ]]; then
    checklist_active_step_state_by_name "$issue_dir/checklist.md" "$step" > /dev/null 2>&1 || step_is_row=0
  fi
  if (( ! step_is_row )); then
    [[ "$flag" == --notify-only ]] || _usage
    question_step_name_ok "$step" || _usage
  fi
  line="$(answer_for_step "$issue_dir" "$step" ${flag:+"$flag"})" || rc=$?
  (( rc == 0 )) || die "cannot tell: the questions in $issue_dir cannot be listed, its checklist.md cannot be read, or the answer's Option: is not an option id"
  [[ -z "$line" ]] || printf '%s\n' "$line"
  [[ "$flag" == --notify-only ]] || _name_held_answers
  exit 0
}

# _capture_dir: the capture's directory into capture_dir, through
# question_capture_dir, the one resolver (the named project's own devdoc,
# never an ambient DEVAGENT_DEVDOC_DIR). A slug it refuses is a usage error; a
# devdoc that does not resolve is exit 1 with project_devdoc_dir's message.
_capture_dir() {
  local rc=0
  capture_dir="$(question_capture_dir "$project" "$capture")" || rc=$?
  (( rc != 2 )) || _usage
  (( rc == 0 )) || exit 1
}

# _read_capture: the second form (#965). It always exits.
_read_capture() {
  local rc=0 line
  _capture_dir
  line="$(answer_for_step --capture "$capture_dir" "$step")" || rc=$?
  (( rc == 0 )) || die "cannot tell: the questions in $capture_dir cannot be listed, the answer's record cannot be read, or its Option: is not an option id"
  [[ -z "$line" ]] || printf '%s\n' "$line"
  exit 0
}

# ---- argv ----------------------------------------------------------------
flag="" capture="" acted="" capture_dir=""
_pos=()
while (( $# )); do
  case "$1" in
    --blocking|--notify-only)
      [[ -z "$flag" ]] || _usage
      flag="$1" ;;
    --capture)
      # Its value is never empty, so a set variable is a repeated flag.
      { (( $# >= 2 )) && [[ -n "$2" && -z "$capture" ]]; } || _usage
      capture="$2"
      shift ;;
    --acted)
      { (( $# >= 2 )) && [[ -n "$2" && -z "$acted" ]]; } || _usage
      acted="$2"
      shift ;;
    -*) _usage ;;
    *) _pos+=("$1") ;;
  esac
  shift
done
project="" issue="" step=""
if [[ -n "$capture" ]]; then
  # --capture <slug> takes the issue's place (#965), and neither capture form
  # takes --blocking or --notify-only: a capture's record has no `Blocking:`
  # line. With --acted the project is the one word; without it the step
  # follows. The slug is checked by its resolver.
  [[ -z "$flag" ]] || _usage
  if [[ -n "$acted" ]]; then
    (( ${#_pos[@]} == 1 )) || _usage
    [[ "$acted" =~ ^[0-9]{2,4}$ ]] || _usage
  else
    (( ${#_pos[@]} == 2 )) || _usage
    step="${_pos[1]}"
    # Every capture step is a step name (hold.sh's `step-name` rule): any
    # other word would read as "no answer" where the call is wrong.
    question_step_name_ok "$step" || _usage
  fi
  project="${_pos[0]}"
else
  [[ -z "$acted" ]] || _usage
  (( ${#_pos[@]} == 3 )) || _usage
  project="${_pos[0]}" issue="${_pos[1]}" step="${_pos[2]}"
  # An empty step names no step: no record's step is empty, so it would read
  # as "no answer" where the call is wrong.
  [[ -n "$step" ]] || _usage
  # The issue id shape hold.sh checks: one path component, so the directory
  # read is the named issue's own.
  [[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || _usage
fi
config_is_project "$project" || _usage

# The read forms leave here, before the entry check: they write nothing.
if [[ -z "$capture" ]]; then _read_issue; fi
if [[ -z "$acted" ]]; then _read_capture; fi

# ---- --acted: the door's one write (#965) ---------------------------------
# Nothing is written or made before the entry check. After it, in order: the
# capture, the record of that number, the question lock (both in
# answer_acted), the line. The EXIT trap removes a lock this process took,
# whatever ends it.
trust_entry_check "answer-for-step" "$project"
_capture_dir
trap question_unlock EXIT
rc=0
answer_acted --capture "$capture_dir" "$acted" || rc=$?
(( rc == 0 )) || die "cannot record that question $acted was acted on: the questions in $capture_dir cannot be listed or hold no done record of that number, the question lock is busy, or the record cannot be written"
