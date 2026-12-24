# tests/lib/runs-fixture.bash — #973: watching and ending the processes that
# tests/fixtures/watchdog/family.sh starts. Shared by tests/longrun-sweep.bats,
# tests/long-run-contain.bats and tests/watchdog-sweep.bats, whose setup sources
# scripts/lib/runs.sh and sets F, the family's directory ($BATS_TEST_TMPDIR/family*).
# shellcheck shell=bash
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322, #338)

wait_for() {
  local end=$((SECONDS + 60))
  until "$@"; do
    [ "$SECONDS" -lt "$end" ] || { echo "timed out waiting for: $*" >&2; return 1; }
    sleep 0.05
  done
}

running() { runs_proc_start "$1" && [[ "$RUNS_STATE" != Z ]]; }
# alive / ended <name>... — each (none) of the family's processes is running.
alive() {
  local n
  for n in "$@"; do running "$(cat "$F/$n.pid")" || { echo "$n is not running" >&2; return 1; }; done
}
ended() {
  local n
  for n in "$@"; do
    [ -s "$F/$n.pid" ] || { echo "$n never started" >&2; return 1; }
    ! running "$(cat "$F/$n.pid")" || { echo "$n is still running" >&2; return 1; }
  done
}

# reap_family [<pid>...] — for teardown: end every family's processes and these
# background jobs.
reap_family() {
  local f p
  for f in "$BATS_TEST_TMPDIR"/family*/*.pid; do
    [ ! -f "$f" ] || kill -KILL "$(cat "$f")" 2>/dev/null || true
  done
  for p in "$@"; do kill -KILL "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done
}
