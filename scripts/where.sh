#!/usr/bin/env bash
# scripts/where.sh — reports active issue + last/next step. Does NOT execute.
# Spec §6.5.
# #1279: hooks/lib/rehydrate.sh renders this report in process for SessionStart. The
# readers are shared (#1290); this file's layout is repeated there: change both together
# (tests/session-rehydrate-equiv.bats compares them).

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
source "$PLUGIN_ROOT/scripts/lib/active.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"

# _report_parked <project>: the `Parked:` line and, under it (#1244), what
# waits on the operator in each parked issue (question_report_parked: one
# devdoc_dir read for them all). A report that fails only warns.
_report_parked() {
  local project="$1"
  local -a issues=()
  mapfile -t issues < <(state_list_parked "$project")
  (( ${#issues[@]} )) || return 0
  local joined
  printf -v joined '%s,' "${issues[@]}"
  echo "Parked: ${joined%,}"
  question_report_parked "$project" "  " "${issues[@]}" \
    || warn "cannot list the questions of a parked issue of $project"
  return 0
}

# _report_questions <project> <issue> <issue-dir> (#1244): `Questions:` and the
# issue's question_report (a held question STUCK, the records that are not
# done), or nothing when the report is empty. The file tests come first, so an
# issue with neither a STUCK nor a questions/ directory costs no fork. A report
# that fails only warns.
_report_questions() {
  local report
  question_present "$3" || return 0
  report="$(question_report "$1" "$2" "$3" "  ")" || warn "cannot list the questions of $3"
  [[ -z "$report" ]] || printf 'Questions:\n%s\n' "$report"
}

# _next_stops <issue-dir> <step> (#1244): 0 iff /devagent:next would stop
# before <step> on a question: a question STUCK, or <step>'s unfinished or
# unreadable blocking record (question_unfinished_record). A list that cannot
# be read counts as a stop: "cannot tell" is never "go on".
_next_stops() {
  question_present "$1" || return 1
  if [[ -e "$1/STUCK" || -L "$1/STUCK" ]] && [[ "$(stuck_kind "$1")" == question ]]; then
    return 0
  fi
  question_unfinished_record "$1" "$2" || return 0
  [[ -n "$_QU_STATE" ]]
}

# _report_stall <issue_dir> [<row>] (#880): print the STUCK: section. <row>, when
# given, is checklist_describe_row's text for the [!] row, so a row in an older
# revision block is named with its block.
_report_stall() {
  local issue_dir="$1" row="${2:-}"
  echo
  echo "STUCK:"
  if [[ -n "$row" ]]; then
    echo "  [!] $row"
  fi
  sed 's/^/  /' "$issue_dir/STUCK"
  echo
  echo "Run /devagent:unstuck to clear."
}

main() {
  local project="${1:-}"
  [[ -n "$project" ]] || die "project required"
  config_require_project "$project"

  echo "Project: $project"

  # #240: session view — a pinned session's `where` reports ITS issue.
  local active issue_dir
  if [[ -n "${DEVAGENT_ACTIVE_ISSUE:-}" ]]; then
    active="$(active_resolve_issue "$project" || true)"
  else
    active="$(state_get "$project" active_issue 2>/dev/null || true)"
  fi
  issue_dir="$(issue_context_dir "$project" 2>/dev/null || true)"

  if [[ -z "$active" || "$active" == "null" ]]; then
    echo "Active issue: (none)"
    echo "No active issue. Use /devagent:resume <issue> or /devagent:pull to begin."
    _report_parked "$project"
    return 0
  fi

  echo "Active issue: $active"
  [[ -n "$issue_dir" ]] || die "state.issue_dir missing for active issue"
  local checklist="$issue_dir/checklist.md"
  [[ -f "$checklist" ]] || die "checklist.md missing at $checklist"
  _checklist_prime "$checklist"   # one load for every lookup below: this command writes nothing

  local cur_step cur_state cur_name next_step next_name stall
  # #880: a STUCK [!] in ANY revision block, not only the current row.
  stall="$(checklist_sentinel_stall "$issue_dir")"
  cur_step="$(checklist_current_step "$checklist")"
  if [[ "$cur_step" == "done" ]]; then
    echo "All steps complete."
    _report_questions "$project" "$active" "$issue_dir"
    if [[ -n "$stall" ]]; then
      _report_stall "$issue_dir" "$(checklist_describe_row "$checklist" "${stall%%:*}")"
    fi
    _report_parked "$project"
    return 0
  fi
  cur_state="$(checklist_step_state "$checklist" "$cur_step")"
  cur_name="$(checklist_step_name "$checklist" "$cur_step")"
  echo "Current step: ${cur_step} (${cur_name}) [${cur_state}]"
  _report_questions "$project" "$active" "$issue_dir"

  # If stuck, surface STUCK
  if [[ "$cur_state" == "!" && -f "$issue_dir/STUCK" ]]; then
    _report_stall "$issue_dir"
    _report_parked "$project"
    return 0
  fi
  if [[ -n "$stall" ]]; then
    _report_stall "$issue_dir" "$(checklist_describe_row "$checklist" "${stall%%:*}")"
    _report_parked "$project"
    return 0
  fi

  # Compute next actionable step
  next_step="$(checklist_next_actionable "$checklist" "$cur_step")"
  if [[ -n "$next_step" ]]; then
    next_name="$(checklist_step_name "$checklist" "$next_step")"
    echo "Next step: ${next_step} (${next_name})"
  fi

  # #1244: /devagent:next does not advance an issue held on a question (a
  # question STUCK), nor past the current step's unfinished or unreadable
  # blocking record; the report's Answer:/Finish: line stands in place of the
  # hint. The file tests come first, so neither check forks without a question.
  if ! _next_stops "$issue_dir" "$cur_name"; then
    echo
    echo "Run /devagent:next to execute the next step."
  fi
  _report_parked "$project"
}

main "$@"
