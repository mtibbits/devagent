#!/usr/bin/env bash
# scripts/suite-slot.sh — #1278: run one heavy command under the machine's
# suite slot (one full test suite per machine at a time).
#
#   suite-slot.sh run [--project <p>] [--] <command> [<arg>...]
#
# The project comes from --project, else DEVAGENT_ACTIVE_PROJECT. When the
# slot is off (no [defaults] suite_slot_dir, the project has not set
# suite_slot = true, or there is no project) it prints one note and execs the
# command. When it is on, it waits for the slot (scripts/lib/suite-slot.sh),
# runs the command in its own process group, and releases the slot when the
# command ends, or on TERM, INT or HUP once the command's group has had the
# signal and its leader is reaped. Inside another holder (the same
# DEVAGENT_SUITE_SLOT_TOKEN) it execs the command: the slot is taken once.
#
# Exits: the command's own code; 64 usage; 75 busy (the wait bound passed);
# 78 refused (an unknown project, a bad config value or seam, a symbolic link,
# a create error); 143/130/129 on TERM/INT/HUP.

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/paths.sh
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=scripts/lib/io.sh
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=scripts/lib/config.sh
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=scripts/lib/upstream.sh
source "$PLUGIN_ROOT/scripts/lib/upstream.sh"
# shellcheck source=scripts/lib/suite-slot.sh
source "$PLUGIN_ROOT/scripts/lib/suite-slot.sh"

usage() {
  info "${1:+$1; }usage: suite-slot.sh run [--project <p>] [--] <command> [<arg>...]" || true
  exit 64
}

if [ "${1:-}" != run ]; then
  [ -n "${1:-}" ] || usage
  usage "unknown subcommand '$1'"
fi
shift
project="" project_given=0
while [ $# -gt 0 ]; do
  case "$1" in
    --) shift; break ;;
    --project)
      [ $# -ge 2 ] || usage "--project needs a value"
      project="$2" project_given=1
      shift 2 ;;
    --*) usage "unknown option '$1'" ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || usage "no command"
if [ "$project_given" = 1 ] && [ -z "$project" ]; then usage "--project is empty"; fi
[ -n "$project" ] || project="${DEVAGENT_ACTIVE_PROJECT:-}"

if [ -z "$project" ]; then
  info "suite slot: off (no project (pass --project or set DEVAGENT_ACTIVE_PROJECT)); running without it" || true
  exec "$@"
fi
if ! config_is_project "$project"; then
  info "suite slot: unknown project '$project': $(config_path) has no [project.$project]; nothing was run" || true
  exit 78
fi
rc=0
suite_slot_resolve "$project" || rc=$?
if [ "$rc" -ne 0 ]; then
  info "suite slot: $SUITE_SLOT_ERR; nothing was run" || true
  exit 78
fi
if [ "$SUITE_SLOT_ON" != 1 ]; then
  info "suite slot: off ($SUITE_SLOT_OFF_WHY); running without it" || true
  exec "$@"
fi

# Armed before the wait: a signal during it runs nothing and holds nothing.
CMD_PID=""
# shellcheck disable=SC2317,SC2329  # invoked by the TERM, INT and HUP traps
on_signal() {   # <signal> <exit code>
  if [ -n "$CMD_PID" ]; then
    kill -s "$1" -- "-$CMD_PID" 2>/dev/null || kill -s "$1" "$CMD_PID" 2>/dev/null || true
    wait "$CMD_PID" 2>/dev/null || true
    # The leader is reaped. A background child of a non-interactive shell in
    # the group starts with SIGINT ignored, so whatever is left gets TERM: a
    # heavy run must not go on outside the slot.
    if kill -0 -- "-$CMD_PID" 2>/dev/null; then kill -TERM -- "-$CMD_PID" 2>/dev/null || true; fi
    CMD_PID=""
  fi
  exit "$2"
}
# The EXIT handler ignores further TERM/INT/HUP first: the process is ending,
# and a signal must not cut the release short.
trap 'trap "" TERM INT HUP; suite_slot_release' EXIT
trap 'on_signal TERM 143' TERM
trap 'on_signal INT 130' INT
trap 'on_signal HUP 129' HUP

cmd="$*"
rc=0
suite_slot_acquire "$project" "${DEVAGENT_ACTIVE_ISSUE:--}" "$cmd" || rc=$?
case "$rc" in
  0) ;;
  1) info "$SUITE_SLOT_MSG" || true; exit 75 ;;
  *) info "$SUITE_SLOT_MSG" || true; exit 78 ;;
esac
if [ "$SUITE_SLOT_OWNED" != 1 ]; then
  # Reentrant: an outer holder with this token owns the slot and its release.
  trap - EXIT TERM INT HUP
  exec "$@"
fi

# Its own process group (job control on), so SIGINT is not ignored in it and
# a signal reaches the whole group. A signal between the spawn and CMD_PID is
# only recorded, and re-raised once CMD_PID is set.
_suite_slot_defer_on
set -m
"$@" <&0 &
CMD_PID=$!
set +m
_suite_slot_defer_off
rc=0
wait "$CMD_PID" || rc=$?
CMD_PID=""
exit "$rc"
