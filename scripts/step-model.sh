#!/usr/bin/env bash
# scripts/step-model.sh — CLI face of step_models_tier (#150 table, #151 consumer).
#   step-model.sh <project> <step-num> [issue-dir]
# Echoes the configured tier (exit 0) or prints nothing and exits nonzero when
# no tier resolves — callers treat empty as "no override; inherit session model".
#
# Exit codes (#458): 0 = tier on stdout · 2 = the reserved per-issue `inherit`
# marker (the operator explicitly wants the session model) · 3 = nothing
# resolved · 1 = error (bad marker, message on stderr — a stop condition for
# dispatchers, never an inherit). 2 and 3 are distinct because they are NOT
# interchangeable for a caller whose fallback is something other than inherit:
# steps bound to a dedicated agent (#458/#527: 5 improve, 16 redmr, 17 preship) fall back to
# that agent's pinned model, so 2 must still inherit while 3 takes the agent
# default. Callers whose fallback IS inherit may keep collapsing every nonzero
# (`$(... || true)` yields empty for 1, 2 and 3 alike).
#
# Only that fallback INTERPRETATION is what #458 subsumes, and only in the
# callers — resolution here is unchanged: marker (#291) > per-step > class >
# default resolves identically for every step.
# Read-only. Used by checking-class skills (improve 5, review 15, redmr 16,
# preship 17) to resolve the subagent dispatch model override.
# issue-dir (#291): an empty argument is an error (#884: a caller's unset
# $ISSUE_DIR must not read the active issue). When omitted, derived from state so
# a per-issue .devagent-step-models marker is honored — but only while
# active_issue is non-empty (cleanup clears active_issue and not issue_dir; a
# finished issue's marker must not leak).
# An explicit third arg bypasses state (tests/tools).
set -euo pipefail
DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
. "$DEVAGENT_ROOT/scripts/lib/io.sh"
. "$DEVAGENT_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
. "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
. "$DEVAGENT_ROOT/scripts/lib/state.sh"
project="${1:?usage: step-model.sh <project> <step-num> [issue-dir]}"
step="${2:?usage: step-model.sh <project> <step-num> [issue-dir]}"
issue_dir="${3:-}"
if [[ $# -ge 3 && -z "$issue_dir" ]]; then
  die "the issue-dir argument is empty — pass the issue's directory, or leave the argument out to use the active issue (#884)"
fi
if [[ -n "$issue_dir" ]]; then
quarantine_guard_dir "step-model" "$issue_dir"
else
quarantine_guard_marker "step-model" "$project"
fi
if [[ -z "$issue_dir" ]]; then
  if [[ -n "${DEVAGENT_ACTIVE_ISSUE:-}" ]]; then
    # #240: pinned session — derive ITS dir, gated on the issue's TABLE
    # existing (plan v2 rule 12): after cleanup GCs the table, a leftover
    # .devagent-step-models marker must not keep steering dispatches.
    . "$DEVAGENT_ROOT/scripts/lib/active.sh"
    if state_context_has "$project" "${DEVAGENT_ACTIVE_ISSUE}" 2>/dev/null; then
      issue_dir="$(issue_context_dir "$project" 2>/dev/null || true)"
    fi
  else
    ai="$(state_get "$project" active_issue 2>/dev/null || true)"
    if [[ -n "$ai" && "$ai" != "null" ]]; then
      issue_dir="$(state_get "$project" issue_dir 2>/dev/null || true)"
    fi
  fi
fi
step_models_tier "$project" "$step" "$issue_dir"
