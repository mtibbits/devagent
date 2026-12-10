#!/usr/bin/env bash
# scripts/answer-for-step.sh — #1244: the door a step run by the model reads
# its operator answer through.
#
#   answer-for-step.sh <project> <issue> <step> [--blocking | --notify-only]
#
# Prints answer_for_step's line, `<record path><TAB><option id | (none)>`: the
# step's newest done answer, unless a step has logged that it acted on it.
# Prints nothing when there is no such answer. The reader and every rule of it
# live in scripts/lib/question-actions.sh; this script checks its arguments
# and finds the issue directory, nothing more.
# Read-only: no lock, no trust or quarantine call, no refusal on the
# unattended marker, and the project, the issue and the step come from argv
# alone, never from the active issue. Spec §7.6.
#
# Exits: 0 with the line or with nothing; 2 a usage error (the usage line on
# stderr, nothing on stdout), a step the issue's checklist does not name
# included, unless the call is --notify-only and the step is a step name
# (#965); 1 it cannot tell (the project's devdoc directory does not resolve,
# the questions cannot be listed, the issue's checklist.md is there and cannot
# be read, or the answer's `Option:` is not an option id): stop and report.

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
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"

# _usage: the one usage line, exit 2. A printf, not die: die exits 1 and puts
# the script name in front of a line that already starts with it.
_usage() {
  printf 'answer-for-step.sh: usage: answer-for-step.sh <project> <issue> <step> [--blocking | --notify-only]\n' >&2
  exit 2
}

flag=""
_pos=()
while (( $# )); do
  case "$1" in
    --blocking|--notify-only)
      [[ -z "$flag" ]] || _usage
      flag="$1" ;;
    -*) _usage ;;
    *) _pos+=("$1") ;;
  esac
  shift
done
(( ${#_pos[@]} == 3 )) || _usage
project="${_pos[0]}" issue="${_pos[1]}" step="${_pos[2]}"
# An empty step names no step: no record's step is empty, so it would read as
# "no answer" where the call is wrong.
[[ -n "$step" ]] || _usage
# The issue id shape hold.sh checks: one path component, so the directory read
# is the named issue's own.
[[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || _usage
config_is_project "$project" || _usage

# Not issue_dir_for: inside a `$( )` its project_devdoc_dir death ends only the
# inner shell, and it goes on to print `/<issue>` with status 0. Resolved here,
# the failure is this script's exit 1 with project_devdoc_dir's message; the
# path is issue_dir_for's, `<devdoc>/<issue>`.
devdoc="$(project_devdoc_dir "$project")" || exit 1
issue_dir="${devdoc%/}/$issue"
[[ -d "$issue_dir" ]] || _usage
# A step the issue's checklist does not name (a misspelling) is a usage error,
# never "no answer": the step would ask again. As hold.sh's --step check.
# With --notify-only a step that is no row is read when it is a step name
# (question_step_name_ok), as hold.sh's `--notify-only --step` takes it
# (#965): a notify-only question is asked at any step, `reap` for one.
step_is_row=1
if [[ -f "$issue_dir/checklist.md" && -r "$issue_dir/checklist.md" ]]; then
  checklist_active_step_state_by_name "$issue_dir/checklist.md" "$step" > /dev/null 2>&1 || step_is_row=0
fi
if (( ! step_is_row )); then
  [[ "$flag" == --notify-only ]] || _usage
  question_step_name_ok "$step" || _usage
fi

rc=0
line="$(answer_for_step "$issue_dir" "$step" ${flag:+"$flag"})" || rc=$?
(( rc == 0 )) || die "cannot tell: the questions in $issue_dir cannot be listed, its checklist.md cannot be read, or the answer's Option: is not an option id"
[[ -z "$line" ]] || printf '%s\n' "$line"
