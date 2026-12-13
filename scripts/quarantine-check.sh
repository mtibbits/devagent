#!/usr/bin/env bash
# scripts/quarantine-check.sh — the first action of every skill-backed step
# command (#714), skipped only right after a matching next.sh dispatch, which
# re-runs the trust and quarantine checks (#1228). Exits 0 silently, 11 on a
# quarantined issue (the fixed message on stderr), 9/10 on a trust refusal, and
# (#1098) by id from the exit registry: issue-not-found (14) or
# issue-ambiguous (15) for a bare issue number that names no issue or more than
# one; 2 for a source flag with no bare number before it, or a config it cannot
# read.
#
# Usage: quarantine-check.sh [project] [issue [--origin|--fork]] [ignored…]
# The command's own $ARGUMENTS pass through: a first token that is not a
# configured project is ignored. The next token is the issue when
# issue_token_class calls it one (#1098, spec §6.1): all digits, resolved to
# the one existing <dir_prefix><number> before the guard keys on it, or a full
# id (a configured dir_prefix plus a rest of its backend's shape, or the
# Issue-N / Issue-Fork-N shape). Any other token (a free-form note) is not
# passed on, so the pin or the active issue is checked instead (#1047: the
# guard itself checks whatever id it is given).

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
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/issue-resolve.sh"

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
# #1098: only an issue token is the issue checked (a bare number resolved
# first); a note is dropped, so the pin or the active issue is checked.
issue_token_class "$project" "${1:-}" || { echo "quarantine-check: $IRES_ERR" >&2; exit 2; }
[ "$IRES_CLASS" != flag ] || { echo "quarantine-check: --origin and --fork need a bare issue number before them" >&2; exit 2; }
[ "$IRES_CLASS" != other ] || set --
issue_resolve_or_exit "quarantine-check" "$project" "" "${1:-}" "${2:-}"
quarantine_guard "quarantine-check" "$project" "$IRES_ID"
active_guard_scope quarantine-check
