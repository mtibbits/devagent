#!/usr/bin/env bash
# issue-resolve.sh — the issue a command's leading token names (#1098,
# spec §6.1). The model calls it before acting on a step command's arguments;
# scripts call the library (scripts/lib/issue-resolve.sh) directly.
#
# Usage: issue-resolve.sh <project> <token> [--origin|--fork]
#   <project>  a configured project, or '' to resolve it as quarantine-check.sh
#              does (pin, then the global pointer)
#   <token>    the first argument after the project
#
# Prints the full issue id on stdout and exits 0 when <token> is an issue
# token: all digits (resolved against the devdoc: the one existing
# <dir_prefix><token>), or a full id (printed as given). Reads only; writes
# nothing.
#
# Exit: 0 printed; 1 unknown or unresolvable project, or a library failure;
# 2 usage (wrong argument count, a third argument that is not --origin or
# --fork, a source flag after a full id or with no number, an unreadable
# config); and by id from the exit registry (scripts/lib/refusals.sh):
# issue-not-found (14) the number names no issue, issue-ambiguous (15) more
# than one, issue-not-token (16) the token is not an issue token, so it starts
# the note (stdout empty).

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
source "$PLUGIN_ROOT/scripts/lib/refusals.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/issue-resolve.sh"

usage() {
  echo "issue-resolve: $1" >&2
  echo "usage: issue-resolve.sh <project> <token> [--origin|--fork]" >&2
  exit 2
}

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then usage "expected two or three arguments, got $#"; fi
project="$1" tok="$2" flag="${3-}"
if [ -z "$project" ]; then
  active_resolve_project_try "" 2>/dev/null || die "no project given and none could be resolved"
  project="$ACTIVE_RESOLVED_PROJECT"
fi
config_is_project "$project" || die "unknown project '$project'"
if [ "$#" -eq 3 ]; then
  case "$flag" in
    --origin|--fork) ;;
    *) usage "the third argument must be --origin or --fork, got '$flag'" ;;
  esac
fi

issue_token_class "$project" "$tok" || { echo "issue-resolve: $IRES_ERR" >&2; exit 2; }
case "$IRES_CLASS" in
  flag)
    usage "--origin and --fork need a bare issue number before them" ;;
  other)
    echo "issue-resolve: '$tok' is not an issue token (it starts the note)" >&2
    exit "$(trust_exit_code issue-not-token)" ;;
  full)
    [ -z "$flag" ] || { echo "issue-resolve: --origin and --fork apply only to a bare issue number, got '$tok'" >&2; exit 2; }
    printf '%s\n' "$tok"
    exit 0 ;;
esac
devdoc="$(project_devdoc_dir "$project")"
# Not the column-0 resolve line of ISSUE_RESOLVE_POINTS: this script is the
# model's door to the rule, not an entry point that acts on the issue.
rc=0
issue_resolve "$project" "$devdoc" "$tok" "$flag" dir || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "issue-resolve: $IRES_ERR" >&2
  # the one run-time surface of #1098's breaking change: a number-first note
  [ "$rc" -ne "$(trust_exit_code issue-not-found)" ] \
    || echo "issue-resolve: if '$tok' starts a note, put -- before it" >&2
  exit "$rc"
fi
printf '%s\n' "$IRES_ID"
