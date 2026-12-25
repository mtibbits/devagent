#!/usr/bin/env bash
# scripts/switch.sh — sugar: park current, resume target.
# Usage: switch.sh <project> <issue> [--origin|--fork]
#   <issue>: a full id, or a bare number (#1098) naming the one parked
#   <dir_prefix><number>; exit issue-not-found (14) / issue-ambiguous (15).

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/state.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"   # hold_guard (#963)
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/issue-resolve.sh"

main() {
  local project="${1:-}"
  local target="${2:-}"
  [[ -n "$project" ]] || die "project required"
  [[ -n "$target"  ]] || die "target issue required"
  config_is_project "$project" || die "unknown project '$project'"

  # #142: validate the target BEFORE parking the current issue, mirroring
  # resume.sh's two preconditions — otherwise a bad target parks the current
  # issue then dies, leaving a half-applied switch (no active issue, previous
  # freshly [P]-marked) for the operator to repair by hand.
  # #240: a pinned session has no business moving the SHARED pointer — its
  # pin is its issue. Refusing beats a half-applied park+suppressed-resume.
  [[ -z "${DEVAGENT_ACTIVE_ISSUE:-}" ]] \
    || die "session is issue-pinned (DEVAGENT_ACTIVE_ISSUE=${DEVAGENT_ACTIVE_ISSUE}) — switch manages the shared pointer; unset the pin or use pull/resume"

trust_entry_check "switch" "$project"
issue_resolve_or_exit "switch" "$project" "" "$target" "${3:-}" parked strict
quarantine_guard "switch" "$project" "" slot
quarantine_guard "switch" "$project" "$IRES_ID"
  target="$IRES_ID"
  local parked devdoc target_dir
  parked="$(state_list_parked "$project")"
  grep -qxF "$target" <<<"$parked" || die "'$target' not parked for $project"
  devdoc="$(config_get_project_field "$project" devdoc_dir)"
  target_dir="${devdoc%/}/$target"
  [[ -d "$target_dir" ]] || die "issue dir missing: $target_dir"
  # #963: refuse a held target before the park, so nothing is half-applied.
  hold_guard switch "$target_dir"

  local active
  active="$(state_get "$project" active_issue 2>/dev/null || true)"
  if [[ -n "$active" && "$active" != "null" && "$active" != "$target" ]]; then
    "$PLUGIN_ROOT/scripts/park.sh" "$project"
  fi
  "$PLUGIN_ROOT/scripts/resume.sh" "$project" "$target"
}

main "$@"
