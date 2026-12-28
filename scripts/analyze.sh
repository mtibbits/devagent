#!/usr/bin/env bash
# scripts/analyze.sh — step 13. Dispatches the project's analyzer family per
# the optional `analyze` config key (#55): cmake (default — static then
# sanitizers per spec §6.3), shellcheck (diff-scoped bash analysis; untracked
# shell files whole, #591), or none
# (self-marks the step [-] with a logged reason — the acceptance criterion is
# that a non-C project never needs a manual skip).
# No sub-step tracking in the checklist (spec §18).
# A family that exits non-zero reopens the step (#692): its row goes back to [ ], so an
# [x] from an earlier run does not stand over a failed one. A [!] row stays [!], because
# unstuck.sh needs it to clear STUCK. The exit status is the family's own.
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
. "$DEVAGENT_ROOT/scripts/lib/io.sh"
. "$DEVAGENT_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
. "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
. "$DEVAGENT_ROOT/scripts/lib/state.sh"
. "$DEVAGENT_ROOT/scripts/lib/active.sh"
. "$DEVAGENT_ROOT/scripts/lib/checklist.sh"
. "$DEVAGENT_ROOT/scripts/lib/log.sh"
. "$DEVAGENT_ROOT/scripts/lib/issue-resolve.sh"

: "${DEVAGENT_ANALYZE_STATIC:=$DEVAGENT_ROOT/scripts/analyze-static.sh}"
: "${DEVAGENT_ANALYZE_SANITIZERS:=$DEVAGENT_ROOT/scripts/analyze-sanitizers.sh}"
: "${DEVAGENT_ANALYZE_SHELLCHECK:=$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh}"

project="${1:-}"
[ -n "$project" ] || die "project required"
config_is_project "$project" || die "unknown project '$project'"
issue_resolve_or_exit "analyze" "$project" "" "${2:-}" "${3:-}" dir strict
# #1098: from here $2 is the resolved full id (or empty).
set -- "$project" "$IRES_ID"
quarantine_guard_marker "analyze" "$project" "${2:-}"

issue_arg="${2:-}"
if [ -z "$issue_arg" ]; then
    # #240: mutating steps never act on a scan-GUESSED issue (the scan tier
    # can adopt a parked issue's checklist) — pin/state only, else die.
    # (stderr NOT suppressed: an invalid pin must die loudly here, F6.)
    active_resolve_issue_src "$project" || true
    if [ -z "$ACTIVE_RESOLVED_ISSUE" ] || [ "$ACTIVE_ISSUE_RESOLVED_FROM" = "scan" ]; then
        die "no active issue and no issue arg"
    fi
    issue_arg="$ACTIVE_RESOLVED_ISSUE"
fi

issue_dir="$(issue_context_dir "$project" "$issue_arg" 2>/dev/null || true)"
[ -d "$issue_dir" ] || die "issue_dir not set or missing"
# #885: this step's row, found by NAME (numbers are positions a renumber moves);
# resolved before any work so a checklist without the row dies with nothing done.
self_num="$(checklist_step_num_by_name "$issue_dir/checklist.md" analyze)" || die "no step named 'analyze' in $issue_dir/checklist.md"

# #55: analyzer family. Absent or explicitly empty ⇒ cmake (byte-compatible
# with pre-knob behavior); anything else unknown dies before any analyzer,
# state write, or checklist mark, and so does a key that cannot be read (#692).
mode="$(config_analyze_family "$project")" \
    || die "cannot read the analyze key of [project.$project] in $(config_path) (legal: cmake | shellcheck | none)"

rc=0
case "$mode" in
cmake)
    "$DEVAGENT_ANALYZE_STATIC" "$project" "$issue_arg" || rc=$?
    if [ "$rc" -eq 0 ]; then
        "$DEVAGENT_ANALYZE_SANITIZERS" "$project" "$issue_arg" || rc=$?
    fi
    log_line="static + sanitizers complete"
    ;;
shellcheck)
    "$DEVAGENT_ANALYZE_SHELLCHECK" "$project" "$issue_arg" || rc=$?
    log_line="shellcheck (diff-scoped) complete; sanitizers skipped: none exist for bash (bats suite is the dynamic coverage)"
    ;;
none)
    state_ctx_set_many "$project" "$issue_arg" str last_step "$self_num" str last_step_name "analyze"
    checklist_mark_by_name "$issue_dir/checklist.md" analyze -
    log_append "$issue_dir" analyze "skipped: analyze = \"none\" for project '$project' — no analyzer family applies${NOTE:+ — $NOTE}"
    checklist_print_next_hint "$issue_dir/checklist.md" "$project" "$issue_arg"
    exit 0
    ;;
*)
    die "unknown analyze value '$mode' for project '$project' (legal: cmake | shellcheck | none)"
    ;;
esac

# #692: the failed run. last_step is left alone. Each write runs in a subshell, because
# its die would otherwise replace the family's exit status.
if [ "$rc" -ne 0 ]; then
    if [ "$(checklist_step_state_by_name "$issue_dir/checklist.md" analyze || true)" = "!" ]; then
        outcome="stays [!]"
    elif (
        checklist_mark_by_name "$issue_dir/checklist.md" analyze " "
    ); then
        outcome="is pending again [ ]"
    else
        warn "step $self_num (analyze) could not be reopened in $issue_dir/checklist.md: its mark does not describe this failed run (#692)"
        exit "$rc"
    fi
    ( log_append "$issue_dir" analyze "failed: the $mode family exited $rc; this step $outcome${NOTE:+ — $NOTE}" ) \
        || warn "the failed run could not be logged in $issue_dir/checklist.md (#692)"
    echo "analyze.sh: step $self_num (analyze) $outcome: the $mode family exited $rc" >&2
    exit "$rc"
fi

state_ctx_set_many "$project" "$issue_arg" str last_step "$self_num" str last_step_name "analyze"
checklist_mark_by_name "$issue_dir/checklist.md" analyze x
log_append "$issue_dir" analyze "${log_line}${NOTE:+ — $NOTE}"
checklist_print_next_hint "$issue_dir/checklist.md" "$project" "$issue_arg"
