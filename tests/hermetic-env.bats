#!/usr/bin/env bats
# #322: the hermetic-env guard must be sourced by every setup layer and must
# neutralize the #240 pins + hostile git config, so one developer-shell export
# (DEVAGENT_ACTIVE_PROJECT/ISSUE) or a hostile global gitconfig can't fail the
# suite. Regression guard for the 44+-test exposure (measured 68 here).

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
# #585: bare-setup file, so the guard is sourced at FILE scope like every other one.
# This file also sources it INSIDE test 2 on purpose — that is the assertion under
# test, not the file's own hermeticity. Until the enrollment grep was anchored to
# column 0, that in-test line was what made this file look guarded.
. "$REPO/tests/lib/hermetic-env.bash"

@test "every setup layer sources the hermetic-env guard (#322)" {
  local layer
  for layer in helpers/common.bash lib/bats-helpers.bash helpers.bash \
               helpers/auth_setup.bash helpers/fixtures.bash wbs.bats; do
    grep -q 'hermetic-env' "$REPO/tests/$layer" \
      || { echo "$layer does not source lib/hermetic-env.bash" >&2; false; }
  done
}

@test "hermetic-env neutralizes the #240 pins and hostile git config (#322)" {
  unset _DEVAGENT_HERMETIC_HOMES   # this test is the FIRST source of the guard in a fresh shell
  export DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-99 DEVAGENT_SUITE_JOBS=9 DEVAGENT_FETCH_TIMEOUT=9 DEVAGENT_BC_MAX_PAGES=2 BC_MAX_PAGES=2 CLAUDE_CONFIG_DIR=/x/claude DA_HOME=/x/da DEVAGENT_UNATTENDED=1 CLAUDE_CODE_SESSION_ID=0f8fad5b-d9cb-469f-a165-70867728950e DEVAGENT_WATCHDOG_TRANSCRIPT=/x/t.jsonl DEVAGENT_WATCHDOG_WRAP=1 DEVAGENT_TEST_HOOK_STAMP_SEAM=/x/seam
  . "$REPO/tests/lib/hermetic-env.bash"
  [ -z "${DEVAGENT_ACTIVE_PROJECT:-}" ]
  [ -z "${DEVAGENT_ACTIVE_ISSUE:-}" ]
  [ -z "${DEVAGENT_SUITE_JOBS:-}" ]                       # #593: the one-run jobs override
  [ -z "${DEVAGENT_FETCH_TIMEOUT:-}" ]   # #660: the one-run fetch bound
  [ -z "${DEVAGENT_BC_MAX_PAGES:-}" ]   # #774: the paging cap
  [ -z "${BC_MAX_PAGES:-}" ]
  [ -z "${CLAUDE_CONFIG_DIR:-}" ]   # #731: the operator's transcripts
  [ -z "${DA_HOME:-}" ]             # #731: the operator's archive config
  [ -z "${DEVAGENT_UNATTENDED:-}" ] # #961: the launcher's unattended marker
  [ -z "${CLAUDE_CODE_SESSION_ID:-}" ]         # #932: the id the heartbeat is keyed by
  [ -z "${DEVAGENT_WATCHDOG_TRANSCRIPT:-}" ]   # #932: check's transcript path
  [ -z "${DEVAGENT_WATCHDOG_WRAP:-}" ]         # #932: the launcher's wrapping opt-in
  [ -z "${DEVAGENT_TEST_HOOK_STAMP_SEAM:-}" ]  # #1234: the hook stamp's slow-path test seam
  [ "$GIT_CONFIG_GLOBAL" = /dev/null ]
  [ "$GIT_CONFIG_SYSTEM" = /dev/null ]
}

@test "every source of hermetic-env unsets the session id and the transcript path (#932)" {
  # Like the marker, and unlike DA_HOME: a second source in the same shell clears them too.
  . "$REPO/tests/lib/hermetic-env.bash"
  export CLAUDE_CODE_SESSION_ID=0f8fad5b-d9cb-469f-a165-70867728950e DEVAGENT_WATCHDOG_TRANSCRIPT=/x/t.jsonl
  . "$REPO/tests/lib/hermetic-env.bash"
  [ -z "${CLAUDE_CODE_SESSION_ID:-}" ]
  [ -z "${DEVAGENT_WATCHDOG_TRANSCRIPT:-}" ]
}

@test "a re-source of hermetic-env keeps the DA_HOME and CLAUDE_CONFIG_DIR a setup exported (#731)" {
  # First source in a shell clears the operator's inherited values; a test body that
  # loads a harness (which re-sources this guard) after setup exported its own tmp
  # DA_HOME / CLAUDE_CONFIG_DIR must keep them, else the test writes to /config.toml.
  export DA_HOME="$BATS_TEST_TMPDIR/da" CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/claude"
  . "$REPO/tests/lib/hermetic-env.bash"
  [ "$DA_HOME" = "$BATS_TEST_TMPDIR/da" ]
  [ "$CLAUDE_CONFIG_DIR" = "$BATS_TEST_TMPDIR/claude" ]
}

@test "every source of hermetic-env unsets the screen seams (#717)" {
  export DEVAGENT_TEST_SCREEN_CLI=/x/claude DEVAGENT_TEST_SCREEN_TIMEOUT=1 DEVAGENT_TEST_SCREEN_MANAGED=/x/managed
  . "$REPO/tests/lib/hermetic-env.bash"
  [ -z "${DEVAGENT_TEST_SCREEN_CLI+set}" ]
  [ -z "${DEVAGENT_TEST_SCREEN_TIMEOUT+set}" ]
  [ -z "${DEVAGENT_TEST_SCREEN_MANAGED+set}" ]
}

@test "every source of hermetic-env unsets the suite slot's token and seams (#1278)" {
  local n names=(DEVAGENT_SUITE_SLOT_TOKEN DEVAGENT_SUITE_SLOT_TEST_SEAMS
    DEVAGENT_SUITE_SLOT_BEAT_SECS DEVAGENT_SUITE_SLOT_POLL_SECS DEVAGENT_SUITE_SLOT_STALE_POLLS
    DEVAGENT_SUITE_SLOT_NOTE_SECS DEVAGENT_SUITE_SLOT_TOUCH_SECS DEVAGENT_SUITE_SLOT_GAP_SECS
    DEVAGENT_SUITE_SLOT_CLOCK_SKEW DEVAGENT_SUITE_SLOT_TRACE DEVAGENT_SUITE_SLOT_RECHECK_GATE
    DEVAGENT_SUITE_SLOT_MKDIR_GATE)
  for n in "${names[@]}"; do export "$n=1"; done
  . "$REPO/tests/lib/hermetic-env.bash"
  for n in "${names[@]}"; do
    [ -z "${!n+set}" ] || { echo "still set: $n"; return 1; }
  done
}

@test "every source of hermetic-env unsets ship's and mergetoall's bounds (#1064)" {
  local n names=(DEVAGENT_SHIP_READ_SECS DEVAGENT_SHIP_PUSH_SECS DEVAGENT_SHIP_CREATE_SECS
    DEVAGENT_MERGETOALL_PUSH_SECS)
  for n in "${names[@]}"; do export "$n=1"; done
  . "$REPO/tests/lib/hermetic-env.bash"
  for n in "${names[@]}"; do
    [ -z "${!n+set}" ] || { echo "still set: $n"; return 1; }
  done
}

@test "#1056 every source unsets the index wait knobs" {
  local n names=(DEVAGENT_DEVDOC_INDEX_WAIT_MS DEVAGENT_DEVDOC_INDEX_POLL_MS)
  for n in "${names[@]}"; do export "$n=1"; done
  . "$REPO/tests/lib/hermetic-env.bash"
  for n in "${names[@]}"; do
    [ -z "${!n+set}" ] || { echo "still set: $n"; return 1; }
  done
}

@test "every source of hermetic-env unsets the sweep seams and leaves DEVAGENT_RUN_TOKEN (#973)" {
  local n names=(DEVAGENT_RUNS_TEST_SEAMS DEVAGENT_RUNS_GRACE_MS DEVAGENT_RUNS_BOUND_MS DEVAGENT_RUNS_KILL_FAILS
    DEVAGENT_RUNS_WSL_STUB DEVAGENT_RUNS_LXSS DEVAGENT_RUNS_HOST DEVAGENT_RUNS_WSL_BOUND_MS
    DEVAGENT_RUNS_PID_WAIT_MS DEVAGENT_RUNS_GUARD_IDLE WSLENV)
  for n in "${names[@]}"; do export "$n=1"; done
  export DEVAGENT_RUN_TOKEN="${DEVAGENT_RUN_TOKEN:+$DEVAGENT_RUN_TOKEN }outer"
  OSTYPE=linux-gnu . "$REPO/tests/lib/hermetic-env.bash"   # Git Bash: the next test
  for n in "${names[@]}"; do
    [ -z "${!n+set}" ] || { echo "still set: $n"; return 1; }
  done
  [[ "$DEVAGENT_RUN_TOKEN" == *outer ]]
}

@test "on Git Bash hermetic-env makes a wrapped run see no WSL (#974)" {
  local out
  out="$(env OSTYPE=msys bash -c 'OSTYPE=msys; . "$1"; env' _ "$REPO/tests/lib/hermetic-env.bash" | grep '^DEVAGENT_RUNS_' | sort)"
  [ "$out" = "DEVAGENT_RUNS_LXSS=absent"$'\n'"DEVAGENT_RUNS_TEST_SEAMS=1" ] || { echo "$out" >&2; false; }
  out="$(bash -c 'OSTYPE=linux-gnu; . "$1"; env' _ "$REPO/tests/lib/hermetic-env.bash" | grep '^DEVAGENT_RUNS_' || true)"
  [ -z "$out" ] || { echo "$out" >&2; false; }
}
