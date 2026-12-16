#!/usr/bin/env bats
# #1275 fixture for tests/lib_bats_helpers.bats (T9): a test whose PATH reaches into
# its own scratch keeps that scratch (bash may have hashed a command there, and bats
# runs commands after teardown); a plain passing test beside it is still released.

load '../../lib/bats-helpers'

setup() { setup_tmp_devagent_home; }
teardown() { teardown_tmp_devagent_home; }

@test "p1 a scratch bin dir first on PATH, a command hashed from it" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  ln -s "$(command -v rm)" "$BATS_TEST_TMPDIR/bin/rm"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  rm -f "$BATS_TEST_TMPDIR/none"
  [ "$(type -P rm)" = "$BATS_TEST_TMPDIR/bin/rm" ]
  echo "$BATS_TEST_TMPDIR" >"$SR_REC/p1"
}

@test "p2 a plain passing test" {
  echo "$BATS_TEST_TMPDIR" >"$SR_REC/p2"
}

@test "p3 the PATH test's scratch is kept and the plain one's released" {
  [ -e "$(cat "$SR_REC/p1")/bin/rm" ]
  [ ! -e "$(cat "$SR_REC/p2")" ]
  touch "$SR_REC/checked"
}
