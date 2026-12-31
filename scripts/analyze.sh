#!/usr/bin/env bash
# scripts/analyze.sh — step 13. Dispatches the project's analyzer family per
# the optional `analyze` config key (#55): cmake (default — static then
# sanitizers per spec §6.3), shellcheck (diff-scoped analysis of shell files, those with
# no extension included, of SC2314 in *.bats, and of *.py with flake8 when it is on PATH
# (#1066); untracked files whole, #591), or none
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

# _shellcheck_legs - print the log line's `legs:` clause, from the artifact the family has
# just written: the newest one, because a run can cross midnight (#1066). Nothing when there
# is no artifact, or one that names no legs. It only words the log, so it never fails.
_shellcheck_legs() {
    local art="" f line sc="" sc2314="" fl=""
    for f in "$issue_dir"/analysis/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-shellcheck.txt; do
        [ ! -f "$f" ] || art="$f"
    done
    [ -r "$art" ] || return 0
    # The sections stand below the findings, so the last match is the section's own line.
    while IFS= read -r line; do
        case "$line" in
            'shellcheck: '*) sc="${sc:-${line#shellcheck: }}" ;;
            'sc2314: '*) sc2314="${line#sc2314: }" ;;
            'flake8: '*) fl="${line#flake8: }" ;;
        esac
    done < "$art"
    [ -n "$sc2314" ] && [ -n "$fl" ] || return 0
    printf ' legs: shellcheck %s, sc2314 %s, flake8 %s;' \
        "${sc:-not run (no shell file changed)}" "$sc2314" "$fl"
}

rc=0
case "$mode" in
cmake)
    { "$DEVAGENT_ANALYZE_STATIC" "$project" "$issue_arg" \
        && "$DEVAGENT_ANALYZE_SANITIZERS" "$project" "$issue_arg"; } || rc=$?
    log_line="static + sanitizers complete"
    ;;
shellcheck)
    "$DEVAGENT_ANALYZE_SHELLCHECK" "$project" "$issue_arg" || rc=$?
    log_line="shellcheck (diff-scoped) complete;$(_shellcheck_legs) sanitizers skipped: none exist for bash (bats suite is the dynamic coverage)"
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
        outcome="is pending [ ]"
    else
        warn "step $self_num (analyze) could not be reopened in $issue_dir/checklist.md: its mark does not describe this failed run (#692)"
        exit "$rc"
    fi
    ( log_append "$issue_dir" analyze "failed: the $mode family exited $rc; this step $outcome${NOTE:+ — $NOTE}" ) \
        || warn "the failed run could not be logged in $issue_dir/checklist.md (#692)"
    info "step $self_num (analyze) $outcome: the $mode family exited $rc"
    exit "$rc"
fi

state_ctx_set_many "$project" "$issue_arg" str last_step "$self_num" str last_step_name "analyze"
checklist_mark_by_name "$issue_dir/checklist.md" analyze x
log_append "$issue_dir" analyze "${log_line}${NOTE:+ — $NOTE}"
checklist_print_next_hint "$issue_dir/checklist.md" "$project" "$issue_arg"
