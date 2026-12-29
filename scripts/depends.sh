#!/usr/bin/env bash
# scripts/depends.sh — entry point for /devagent:depends
#
# Grammar:
#   depends.sh [--project P] <A> [--origin|--fork] on <B> [--origin|--fork]
#                                            record A depends on B (#1098: a bare
#                                            number names the default source's issue
#                                            when no dir exists)
#   depends.sh [--project P] check <issue> [--origin|--fork]
#                                            is each dependency of <issue> satisfied?
#                                            (#1092: rule 7 of the merge step, read-only;
#                                            rows and exits in commands/depends.md)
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
  /devagent:depends [--project P] check <issue> [--origin|--fork]
  /devagent:depends [--project P] list

Examples:
  /devagent:depends --project volk Issue-676 on Issue-Fork-12
  /devagent:depends check Issue-676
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

# #1098: an optional source flag right after an issue (a bare number only).
_is_src_flag() { [ "$1" = --origin ] || [ "$1" = --fork ]; }

# #1092: `check`. It writes nothing, and prints one `<dep><TAB><status><TAB><reason>` row
# per dependency: exit 0 when every row is satisfied (or there is none), else 3. Usage is
# settled first, since the trust check can make a call.
if [ "${ARGS[0]}" = "check" ]; then
  if [ "${#ARGS[@]}" -lt 2 ] || [ "${#ARGS[@]}" -gt 3 ]; then usage; fi
  if [ "${#ARGS[@]}" -eq 3 ] && ! _is_src_flag "${ARGS[2]}"; then usage; fi
  config_is_project "${PROJECT}" || die "unknown project '${PROJECT}'"
  if ! issue_token_class "${PROJECT}" "${ARGS[1]}"; then
    printf 'depends: %s\n' "$IRES_ERR" >&2
    exit 2
  fi
  case "$IRES_CLASS:${#ARGS[@]}" in
    digits:*|full:2) ;;
    *) printf 'depends: expected "check <issue>" got: %s\n' "${ARGS[*]}" >&2; usage ;;
  esac
  # shellcheck source=/dev/null
  . "${SCRIPT_DIR}/lib/ci.sh"
# At column 0: the entry-point censuses grep for these calls anchored. The marker-only
# guard is deliberate: in trust scope quarantine_guard can re-apply the label and write
# the marker, and this verb only reads.
trust_entry_check "depends" "$PROJECT"
issue_resolve_or_exit "depends" "$PROJECT" "" "${ARGS[1]}" "${ARGS[2]:-}" default strict
quarantine_guard_dir "depends" "$(issue_dir_for "$PROJECT" "$IRES_ID" 2>/dev/null || true)"
  # An unreadable graph must not pass for one with no dependencies.
  graph="$(depends_state_file "${PROJECT}")"
  if [ -e "$graph" ] || [ -L "$graph" ]; then
    if [ ! -f "$graph" ] || [ ! -r "$graph" ]; then die "cannot read $graph"; fi
  fi
  depends_decide "${PROJECT}" "$IRES_ID"
  rc=0
  for dep in "${DEPS_ORDER[@]+"${DEPS_ORDER[@]}"}"; do
    [ "${DEPS_STATUS[$dep]}" = satisfied ] || rc=3
    # a tab inside a reason would add a field; the reads have deleted every CR
    printf '%s\t%s\t%s\n' "$dep" "${DEPS_STATUS[$dep]}" "${DEPS_REASON[$dep]//$'\t'/ }"
  done
  exit "$rc"
fi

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
