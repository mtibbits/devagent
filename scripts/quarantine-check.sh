#!/usr/bin/env bash
# scripts/quarantine-check.sh — the first action of every skill-backed step
# command (#714). Exits 0 silently, 11 on a quarantined issue (the fixed
# message on stderr), 9/10 on a trust refusal.
#
# Usage: quarantine-check.sh [project] [issue-id] [ignored…]
# The command's own $ARGUMENTS pass through: a first token that is not a
# configured project is ignored, and this script hands the guard an issue
# token only when it is a configured dir_prefix followed by digits. Any other
# token (a free-form note) is not passed on, so the pin or the active issue is
# checked instead (#1047: the guard itself checks whatever id it is given).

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
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"

project=""
if [ -n "${1:-}" ] && config_is_project "$1" 2>/dev/null; then
  active_resolve_project_try "$1" 2>/dev/null || true
  project="$1"
  shift
elif active_resolve_project_try "" 2>/dev/null; then
  project="$ACTIVE_RESOLVED_PROJECT"
fi
# no project: the command's own resolution reports it.
[ -n "$project" ] || exit 0
trust_entry_check "quarantine-check" "$project"
# #1047: only a mapped issue id is the issue checked; a note is dropped.
qc_issue="${1:-}"
if [ -n "$qc_issue" ]; then
  _quarantine_source "$project" "$qc_issue"
  [ -n "$QK_SOURCE" ] || qc_issue=""
fi
quarantine_guard "quarantine-check" "$project" "$qc_issue"
active_guard_scope quarantine-check
