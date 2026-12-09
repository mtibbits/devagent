#!/usr/bin/env bash
# scripts/history.sh — entry point for /devagent:history
#
# Forms:
#   history.sh [--project P]                 → all issues in project
#   history.sh [--project P] <issue> [--origin|--fork]  → one issue (a bare number: #1098)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Only needs devdoc-dir resolution (#246) — source the config trio directly
# instead of the whole dependency-CRUD library.
# shellcheck source=lib/paths.sh
. "${SCRIPT_DIR}/lib/paths.sh"
# shellcheck source=lib/io.sh
. "${SCRIPT_DIR}/lib/io.sh"
# shellcheck source=lib/config.sh
. "${SCRIPT_DIR}/lib/config.sh"
# #331: state.sh + active.sh for the documented arg→env→pointer→fallback resolver.
# shellcheck source=lib/state.sh
. "${SCRIPT_DIR}/lib/state.sh"
# shellcheck source=lib/active.sh
. "${SCRIPT_DIR}/lib/active.sh"
# shellcheck source=lib/history.sh
. "${SCRIPT_DIR}/lib/history.sh"
# shellcheck source=/dev/null
. "${SCRIPT_DIR}/lib/issue-resolve.sh"

usage() {
  cat <<'EOF' >&2
Usage:
  /devagent:history [--project P] [issue [--origin|--fork]]
EOF
  exit 2
}

PROJECT=""
ISSUE=""
ISSUE_FLAG=""
prev=""

while [ $# -gt 0 ]; do
  case "$1" in
    --project) PROJECT="$2"; prev=""; shift 2 ;;
    --project=*) PROJECT="${1#--project=}"; prev=""; shift ;;
    -h|--help) usage ;;
    # #1098: a source flag belongs to the issue positional just before it.
    --origin|--fork)
      if [ "$prev" != issue ] || [ -n "$ISSUE_FLAG" ]; then usage; fi
      ISSUE_FLAG="$1"; prev=""; shift ;;
    -?*) usage ;;
    *) ISSUE="$1"; prev=issue; shift ;;
  esac
done

# #331: documented arg→env→pointer→fallback chain (was env-only).
PROJECT="$(active_resolve_project "${PROJECT}" 2>/dev/null || true)"
if [ -z "${PROJECT}" ]; then
  printf 'history: no project (pass --project, set DEVAGENT_ACTIVE_PROJECT, or configure one)\n' >&2
  usage
fi

# #1098: the id names a directory; refuse a malformed one before any read
# (the #1047 park refusal), then resolve a bare number to its one full id.
if [ -n "${ISSUE}" ] && ! _state_issue_id_ok "${ISSUE}"; then
  printf 'history: invalid issue id '"'"'%s'"'"' (allowed: A-Za-z0-9 _ -)\n' "${ISSUE}" >&2
  exit 2
fi
issue_resolve_or_exit "history" "${PROJECT}" "" "${ISSUE}" "${ISSUE_FLAG}" dir
ISSUE="$IRES_ID"

# #239: propagate the resolver's die (it exits only the $(...) subshell, leaving
# the parent with DEVDOC="" → a redundant second 'devdoc dir not found:' line).
DEVDOC="$(project_devdoc_dir "${PROJECT}")" || exit 2
# Retained for the distinct configured-but-missing-on-disk case (resolver returns
# a non-empty path with rc 0, so the line above does not fire).
if [ ! -d "${DEVDOC}" ]; then
  printf 'history: devdoc dir not found: %s\n' "${DEVDOC}" >&2
  exit 2
fi

format_rows() {
  awk -F'|' '{ printf "%s  %-14s  %s: %s\n", $1, $2, $3, $4 }'
}

if [ -n "${ISSUE}" ]; then
  history_issue "${DEVDOC}/${ISSUE}" | format_rows
else
  history_project "${DEVDOC}" | format_rows
fi
