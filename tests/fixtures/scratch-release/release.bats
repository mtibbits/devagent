#!/usr/bin/env bats
# #1275 fixture for tests/lib_bats_helpers.bats (T6): run nested, in file order, with
# SR_REC an outside record dir. Not discovered by `bats tests/` (it is under
# fixtures/), by gitbash-tagged.sh select, or by CI's find -maxdepth 1.

load '../../lib/bats-helpers'

setup() { setup_tmp_devagent_home; }
teardown() { teardown_tmp_devagent_home; }

@test "t1 passes" {
  echo x >"$BATS_TEST_TMPDIR/blob"
  echo "$BATS_TEST_TMPDIR" >"$SR_REC/t1"
}

@test "t2 fails" {
  echo x >"$BATS_TEST_TMPDIR/blob"
  echo "$BATS_TEST_TMPDIR" >"$SR_REC/t2"
  false
}

@test "t3 a mid-body teardown keeps the running test's scratch" {
  echo x >"$BATS_TEST_TMPDIR/blob"
  teardown_tmp_devagent_home
  [ -f "$BATS_TEST_TMPDIR/blob" ]
}

@test "t4 a test whose cwd is its scratch" {
  cd "$BATS_TEST_TMPDIR"
  echo x >blob
  echo "$BATS_TEST_TMPDIR" >"$SR_REC/t4"
}

@test "t5 a skipped test" {
  echo x >"$BATS_TEST_TMPDIR/blob"
  echo "$BATS_TEST_TMPDIR" >"$SR_REC/t5"
  skip "a skipped test counts as passed"
}

@test "t6 earlier tests' scratch is released or kept" {
  local t1 t2 t4 t5
  t1="$(cat "$SR_REC/t1")"; t2="$(cat "$SR_REC/t2")"; t4="$(cat "$SR_REC/t4")"
  t5="$(cat "$SR_REC/t5")"
  if [ "${SR_MODE:-}" = keep ]; then
    [ -f "$t1/blob" ]
    [ -f "$t5/blob" ]
  else
    [ ! -e "$t1" ]
    [ -f "$t2/blob" ]
    [ ! -e "$t4" ]
    [ ! -e "$t5" ]
  fi
  touch "$SR_REC/checked"
}
