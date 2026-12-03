# tests/lib/notify-lock.bash — the notifications-file probe and lock holder
# shared by tests/lib_notify.bats and tests/watchdog-fire.bats (#961, #972).
# Load after lib/bats-helpers. A test that calls hold_lock ends the holder in its
# teardown when it is still running: `[ -z "${HOLDER:-}" ] || release`.
# shellcheck shell=bash
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322, #338)

# probe <verb> <args...>: tests/helpers/notify_probe.py. A native reader gets file
# paths only; every expected value is compared in bash.
probe() { python3 -X utf8 "$PLUGIN_ROOT/tests/helpers/notify_probe.py" "$@"; }

# hold_lock <name> [<verb> <target>]: start a probe holder (default: hold-lock on
# the state directory, the module's own lock); sets HOLDER (pid) and RELEASE (the
# file that ends it). The holder ends on RELEASE or after 30 s.
hold_lock() {
  local ready="$BATS_TEST_TMPDIR/$1.ready" i
  RELEASE="$BATS_TEST_TMPDIR/$1.release"
  probe "${2:-hold-lock}" "${3:-$DA_HOME/state}" "$ready" "$RELEASE" 3>&- >/dev/null 2>&1 &
  HOLDER=$!
  for i in $(seq 200); do [ -e "$ready" ] && return 0; sleep 0.05; done
  echo "the holder never became ready" >&2
  return 1
}

# release: end the holder and wait for it, so teardown never races a handle.
release() { touch "$RELEASE"; wait "$HOLDER"; HOLDER=; }
