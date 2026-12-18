#!/usr/bin/env bash
set -euo pipefail
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
source "$PLUGIN_ROOT/scripts/lib/io.sh"
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
source "$PLUGIN_ROOT/scripts/lib/log.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"

[[ $# -ge 3 ]] || {
  echo "usage: checklist-log.sh <issue-dir> <step-name> <message...>" >&2
  exit 2
}
issue_dir="$1"; step="$2"; shift 2

# #965: this is the one door to the log with a free step name and a free
# message, so it refuses what only the operator may write. A `grant` line is
# written by the answer command, a `round` line by the round counter and a
# `redraft` line by scripts/redraft.sh (#929), all through log_append; a line break or a carriage return would open a second
# line under any name. A `wave` line is written by scripts/review-wave.sh (#669). A backslash followed by n or r is two characters and is
# written as it is. Both refusals come before the entry check and write nothing.
declare -A LOG_RULE=(
  [reserved]='the step names grant, round, redraft and wave are written only by the answer command, the round counter, the re-draft and the review wave'
  [line-break]='a step name or message holds a line break or a carriage return'
)

# _refuse <id>: the refusal line, exit 2. A rule never repeats the step name or
# the message.
_refuse() {
  printf 'checklist-log.sh: refused (%s): %s\n' "$1" "${LOG_RULE[$1]}" >&2
  exit 2
}

# The step name as the reserved rule reads it: outer blanks (any white space)
# removed, lower-cased.
step_lc="${step#"${step%%[![:space:]]*}"}"
step_lc="${step_lc%"${step_lc##*[![:space:]]}"}"
case "${step_lc,,}" in
  grant|round|redraft|wave) _refuse reserved ;;
esac
case "$step$*" in
  *$'\n'*|*$'\r'*) _refuse line-break ;;
esac

trust_entry_check_devdoc "checklist-log" "$(dirname -- "$issue_dir")"
quarantine_guard_dir "checklist-log" "$issue_dir"
log_append "$issue_dir" "$step" "$*"
