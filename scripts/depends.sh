#!/usr/bin/env bash
# scripts/depends.sh — entry point for /devagent:depends
#
# Grammar:
#   depends.sh [--project P] <A> [--origin|--fork] on <B> [--origin|--fork]
#                                            record A depends on B (#1098: a bare
#                                            number names the default source's issue
#                                            when no dir exists)
#   depends.sh [--project P] list            print graph
#
# Project resolution: --project flag wins; otherwise tries
# DEVAGENT_ACTIVE_PROJECT env var; otherwise errors.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/depends.sh
. "${SCRIPT_DIR}/lib/depends.sh"
# #331: state.sh + active.sh for the documented arg→env→pointer→fallback resolver
# (lib/depends.sh already sources paths/io/config).
# shellcheck source=lib/state.sh
. "${SCRIPT_DIR}/lib/state.sh"
# shellcheck source=lib/active.sh
. "${SCRIPT_DIR}/lib/active.sh"
# shellcheck source=/dev/null
. "${SCRIPT_DIR}/lib/quarantine.sh"
# shellcheck source=/dev/null
. "${SCRIPT_DIR}/lib/issue-resolve.sh"

usage() {
  cat <<'EOF' >&2
Usage:
  /devagent:depends [--project P] <A> [--origin|--fork] on <B> [--origin|--fork]
  /devagent:depends [--project P] list

Examples:
  /devagent:depends --project volk Issue-676 on Issue-Fork-12
  /devagent:depends list
EOF
  exit 2
}

PROJECT=""
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --project) PROJECT="$2"; shift 2 ;;
    --project=*) PROJECT="${1#--project=}"; shift ;;
    -h|--help) usage ;;
    *) ARGS+=("$1"); shift ;;
  esac
done

# #331: documented arg→env→pointer→fallback chain (was env-only).
active_resolve_project_try "${PROJECT}" 2>/dev/null || true
PROJECT="$ACTIVE_RESOLVED_PROJECT"
if [ -z "${PROJECT}" ]; then
  printf 'depends: no project (pass --project, set DEVAGENT_ACTIVE_PROJECT, or configure one)\n' >&2
  usage
fi
active_guard_scope depends

if [ "${#ARGS[@]}" -eq 0 ]; then
  usage
fi

if [ "${ARGS[0]}" = "list" ]; then
  depends_graph "${PROJECT}"
  exit 0
fi

# #1098: an optional source flag right after each side (a bare number only).
_is_src_flag() { [ "$1" = --origin ] || [ "$1" = --fork ]; }
A="${ARGS[0]}" AF="" B="" BF="" i=1
if [ "${#ARGS[@]}" -gt 1 ] && _is_src_flag "${ARGS[1]}"; then AF="${ARGS[1]}"; i=2; fi
if [ "${#ARGS[@]}" -gt $((i + 1)) ] && [ "${ARGS[$i]}" = "on" ]; then
  B="${ARGS[$((i + 1))]}"; i=$((i + 2))
  if [ "${#ARGS[@]}" -gt "$i" ] && _is_src_flag "${ARGS[$i]}"; then BF="${ARGS[$i]}"; i=$((i + 1)); fi
fi
if [ -z "$B" ] || [ "${#ARGS[@]}" -ne "$i" ] || [ "${A#-}" != "$A" ] || [ "${B#-}" != "$B" ]; then
  printf 'depends: expected "<A> on <B>" got: %s\n' "${ARGS[*]}" >&2
  usage
fi
issue_resolve_or_exit "depends" "${PROJECT}" "" "${A}" "${AF}" default
A="$IRES_ID"
issue_resolve_or_exit "depends" "${PROJECT}" "" "${B}" "${BF}" default
B="$IRES_ID"
quarantine_guard_dir "depends" "$(issue_dir_for "${PROJECT}" "${A}" 2>/dev/null || true)"
if depends_add "${PROJECT}" "${A}" "${B}"; then
  printf 'recorded: %s depends on %s\n' "${A}" "${B}"
else
  exit $?
fi
