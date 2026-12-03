# tests/lib/screen-stub.bash — #717: tests/fixtures/claude-stub as the screen's
# CLI, through the test seams (the caller turns them on: in scope, with
# test_seams = true). The stub runs under `env -i`, so its knobs and captures
# sit beside its copy in $STUBD.
# shellcheck shell=bash
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322, #338)

# screen_stub: copy the stub to $STUBD/claude and point the CLI seam at it;
# point the managed-settings seam at an empty dir, $BATS_TEST_TMPDIR/managed.
screen_stub() {
  STUBD="$BATS_TEST_TMPDIR/stub"
  mkdir -p "$STUBD" "$BATS_TEST_TMPDIR/managed"
  cp "$PLUGIN_ROOT/tests/fixtures/claude-stub" "$STUBD/claude"
  chmod +x "$STUBD/claude"
  export DEVAGENT_TEST_SCREEN_CLI="$STUBD/claude" DEVAGENT_TEST_SCREEN_MANAGED="$BATS_TEST_TMPDIR/managed"
}

# _calls: how many times the stub ran.
_calls() { if [ -f "$STUBD/.calls" ]; then wc -l < "$STUBD/.calls" | tr -d ' '; else echo 0; fi; }

# _mode <mode>: the stub's reply for its next calls (see claude-stub's knobs).
_mode() { echo "$1" > "$STUBD/.mode"; }
