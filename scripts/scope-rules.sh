#!/usr/bin/env bash
# scripts/scope-rules.sh — the scope step's one door to the split rules (#1318;
# lib/scope-rules.py, lib/scope-rules.sh; spec §13.9). Read-only: it writes
# nothing, and it never reads checklist.md for a waiver.
#   scope-rules.sh <project> <issue>
# In order: an answered scope question the step has not acted on yet, the
# operator's waivers, then the plan's checked size line against R1, R2 and T1.
# stdout is the record scope copies into its evaluation: `thresholds:`,
# `warning:`, `R1:`, `R2:`, `T1:`, `waived:`, `flags:`, then `log:` (exit 0) or
# `reason:` (exits 5 and 6, hold.sh's --reason).
# Exit: 0 complete: no rule fired, or every fired rule is waived
#       1 cannot tell (the devdoc, the questions, the config or the plan cannot
#         be read, or the issue is quarantined): one `cannot` line on stderr
#       2 usage, or no such issue dir
#       3 the size line is absent or incomplete (plan-estimate.sh --size-check's
#         line)
#       4 internal error
#       5 hold: R1 or R2 fired with no waiver
#       6 hold: a malformed R1 or R2 threshold (`threshold:` lines)
#       7 an answer waits: `answer: <record> <option>`; act on it first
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
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/scope-rules.sh"

_usage() {
  printf 'scope-rules.sh: usage: scope-rules.sh <project> <issue>\n' >&2
  [ -z "${1:-}" ] || printf 'scope-rules.sh: %s\n' "$1" >&2
  exit 2
}
_cannot() { printf 'scope-rules: cannot %s\n' "$1" >&2; exit 1; }

[ "$#" -eq 2 ] || _usage
project="$1" issue="$2"
_state_issue_id_ok "$issue" || _usage "bad issue id '$issue'"
# Not issue_dir_for: under `||` a failed lookup still prints `/<issue>`.
devdoc="$(project_devdoc_dir "$project")" || _cannot "resolve the devdoc of project '$project'"
issue_dir="${devdoc%/}/$issue"
[ -d "$issue_dir" ] || _usage "no such issue dir: $issue_dir"
! quarantine_marked "$issue_dir" || _cannot "evaluate $issue: it is quarantined"

answer="$(answer_for_step "$issue_dir" scope --blocking)" \
  || _cannot "read the scope answers in $issue_dir"
if [ -n "$answer" ]; then
  record="${answer%%$'\t'*}"
  printf 'answer: %s %s\n' "${record#"$issue_dir/"}" "${answer#*$'\t'}"
  exit 7
fi

waivers="$(scope_waivers "$issue_dir")" || _cannot "list the questions in $issue_dir"
waived=()
# The last --waived of a rule wins, so the record named is the newest.
while IFS= read -r waiver; do
  case "$waiver" in
    "") ;;
    none=*) printf 'warning: %s answers keep-whole, but its Reason: names no fired rule, so it waives nothing\n' "${waiver#none=}" ;;
    *) waived+=(--waived "$waiver") ;;
  esac
done <<< "$waivers"
exec python3 "$PLUGIN_ROOT/scripts/lib/scope-rules.py" decide --config "$(config_path)" \
  --project "$project" --issue-dir "$issue_dir" ${waived[@]+"${waived[@]}"}
