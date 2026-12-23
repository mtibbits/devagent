#!/usr/bin/env bats
# #106 (F10): teardown_tmp_devagent_home must clean a tmp home even when the system
# temp dir is not /tmp (macOS / sandboxed TMPDIR). Uses /var/tmp as a real non-/tmp
# base to prove the ${TMPDIR:-/tmp} clause.

# shellcheck disable=SC2016  # #1275: the child scripts and the rm stub are single-quoted on purpose
load 'lib/bats-helpers'

@test "teardown_tmp_devagent_home removes a home under a non-/tmp TMPDIR (#106)" {
  local base; base="$(mktemp -d --tmpdir=/var/tmp da106.XXXXXX)"
  export TMPDIR="$base"
  DA_HOME="$(mktemp -d --tmpdir="$base" home.XXXXXX)"
  [ -d "$DA_HOME" ]
  [[ "$DA_HOME" != /tmp/* ]]          # genuinely outside /tmp
  teardown_tmp_devagent_home
  [ ! -d "$DA_HOME" ]                 # removed via the ${TMPDIR}/* clause
  rm -rf "$base"
}

# #1275: release_test_scratch frees a passing test's $BATS_TEST_TMPDIR at teardown.
# Each unit case runs the helper in a child bash with the bats variables it reads set
# explicitly; this test's own shell never sets BATS_TEST_COMPLETED (bats reads it).
# The child first proves the function exists (exit 97 otherwise), so a case cannot
# pass at a base that lacks it. The child then runs $_sr_body (default: the helper).
_SR_CHILD='. "$1"; [ "$(type -t release_test_scratch)" = function ] || exit 97; '

# _sr_root: a run root R with a numbered test dir R/test/7 holding a file and a subdir,
# and a sibling name file and a sibling test dir.
_sr_root() {
  R="$(mktemp -d "$BATS_TEST_TMPDIR/sr.XXXXXX")"
  mkdir -p "$R/test/7/sub" "$R/test/8"
  echo f >"$R/test/7/f"; echo x >"$R/test/8/x"; echo n >"$R/test/7.name"
}

# _sr_run <completed> <cleanup> <run|-> <tmp> [env-args...]: the helper in a child;
# a <run> of - unsets BATS_RUN_TMPDIR (the outer bats exports the real one). A caller
# sets _sr_body to run another script after the existence check. rv comes first: env
# reads no option after the first assignment.
_sr_run() {
  local c="$1" k="$2" r="$3" t="$4" rv; shift 4
  if [ "$r" = - ]; then rv=(-u BATS_RUN_TMPDIR); else rv=(BATS_RUN_TMPDIR="$r"); fi
  run env "${rv[@]}" "$@" BATS_TEST_COMPLETED="$c" BATS_TEMPDIR_CLEANUP="$k" \
    BATS_TEST_TMPDIR="$t" bash -c "$_SR_CHILD${_sr_body:-release_test_scratch}" _ "$PLUGIN_ROOT/tests/lib/bats-helpers.bash"
}

@test "release_test_scratch removes a passing test's scratch dir (#1275)" {
  _sr_root
  _sr_run 1 1 "$R" "$R/test/7"
  [ "$status" -eq 0 ]
  [ ! -e "$R/test/7" ]
  [ -f "$R/test/7.name" ]
  [ -f "$R/test/8/x" ]
}

@test "release_test_scratch keeps a failing test's scratch (#1275)" {
  _sr_root
  _sr_run "" 1 "$R" "$R/test/7"
  [ "$status" -eq 0 ]
  [ -f "$R/test/7/f" ]
}

@test "release_test_scratch keeps scratch under --no-tempdir-cleanup (#1275)" {
  _sr_root
  _sr_run 1 "" "$R" "$R/test/7"
  [ "$status" -eq 0 ]
  [ -f "$R/test/7/f" ]
}

@test "release_test_scratch removes nothing outside the run's test dir (#1275)" {
  _sr_root
  local out; out="$(mktemp -d "$BATS_TEST_TMPDIR/out.XXXXXX")"; echo o >"$out/f"
  _sr_run 1 1 "$R" "$out"                      # outside R
  [ "$status" -eq 0 ]; [ -f "$out/f" ]
  _sr_run 1 1 "$R" "$R/test"                   # the run's test dir itself
  [ "$status" -eq 0 ]; [ -f "$R/test/7/f" ]
  echo s >"$R/test/7/sub/s"                    # nested below a test dir
  _sr_run 1 1 "$R" "$R/test/7/sub"
  [ "$status" -eq 0 ]; [ -f "$R/test/7/sub/s" ]
  mkdir -p "$R/x"                              # a .. path that resolves into R/test/7
  _sr_run 1 1 "$R/x/.." "$R/x/../test/7"
  [ "$status" -eq 0 ]; [ -f "$R/test/7/f" ]
  _sr_run 1 1 - "$R/test/7"                    # no run dir known: removes nothing
  [ "$status" -eq 0 ]; [ -f "$R/test/7/f" ]
}

@test "release_test_scratch keeps a scratch dir that is itself on PATH, not one whose sibling is (#1275)" {
  _sr_root
  _sr_run 1 1 "$R" "$R/test/7" PATH="$R/test/7:$PATH"
  [ "$status" -eq 0 ]; [ -f "$R/test/7/f" ]
  _sr_run 1 1 "$R" "$R/test/7" PATH="$R/test/70:$R/test/70/bin:$PATH"   # a name prefix only
  [ "$status" -eq 0 ]; [ ! -e "$R/test/7" ]
}

@test "release_test_scratch never fails a teardown (#1275)" {
  _sr_root
  local bin; bin="$(mktemp -d "$BATS_TEST_TMPDIR/bin.XXXXXX")"
  printf '#!/bin/sh\nexit 1\n' >"$bin/rm"; chmod +x "$bin/rm"
  _sr_run 1 1 "$R" "$R/test/7" PATH="$bin:$PATH"
  [ "$status" -eq 0 ]
  [ -f "$R/test/7/f" ]                          # the failing rm ran and changed nothing
}

@test "a real bats run releases passing tests' scratch and keeps failing ones' (#1275)" {
  local fx="$PLUGIN_ROOT/tests/fixtures/scratch-release/release.bats" rec
  rec="$(mktemp -d "$BATS_TEST_TMPDIR/rec.XXXXXX")"
  mkdir -p "$BATS_TEST_TMPDIR/inner"
  run env SR_REC="$rec" TMPDIR="$BATS_TEST_TMPDIR/inner" bats --tap "$fx"
  echo "$output"
  [[ "$output" =~ (^|$'\n')"ok 1 " ]]
  [[ "$output" =~ (^|$'\n')"not ok 2 " ]]
  [[ "$output" =~ (^|$'\n')"ok 3 " ]]
  [[ "$output" =~ (^|$'\n')"ok 4 " ]]
  [[ "$output" =~ (^|$'\n')"ok 5 "[^$'\n']*"# skip" ]]
  [[ "$output" =~ (^|$'\n')"ok 6 " ]]
  [ -f "$rec/checked" ]
  # --no-tempdir-cleanup keeps every test's scratch: t1's dir survives.
  rm -f "$rec/checked"
  run env SR_REC="$rec" SR_MODE=keep TMPDIR="$BATS_TEST_TMPDIR/inner" bats --tap --no-tempdir-cleanup "$fx"
  echo "$output"
  [[ "$output" =~ (^|$'\n')"ok 1 " ]]
  [[ "$output" =~ (^|$'\n')"not ok 2 " ]]
  [[ "$output" =~ (^|$'\n')"ok 6 " ]]
  [ -f "$rec/checked" ]
}

@test "a test whose PATH reaches into its scratch keeps it and its bats run stays green (#1275)" {
  local rec; rec="$(mktemp -d "$BATS_TEST_TMPDIR/rec.XXXXXX")"
  mkdir -p "$BATS_TEST_TMPDIR/inner"
  run env SR_REC="$rec" TMPDIR="$BATS_TEST_TMPDIR/inner" bats --tap "$PLUGIN_ROOT/tests/fixtures/scratch-release/path.bats"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" =~ (^|$'\n')"ok 3 " ]]
  [ -f "$rec/checked" ]
}

@test "teardown_tmp_devagent_home removes DA_HOME and then a passing test's scratch (#1275)" {
  _sr_root
  mkdir -p "$R/tmp"
  local _sr_body='DA_HOME="$(mktemp -d)"; export DA_HOME
    teardown_tmp_devagent_home || exit 95
    [ ! -e "$DA_HOME" ] || exit 96'
  _sr_run 1 1 "$R" "$R/test/7" TMPDIR="$R/tmp"
  [ "$status" -eq 0 ]
  [ ! -e "$R/test/7" ]
}

@test "teardown_tmp_devagent_home keeps the scratch and fails when DA_HOME's removal fails (#1275)" {
  _sr_root
  mkdir -p "$R/tmp" "$R/bin"
  # an rm that fails only on DA_HOME; every other rm is the real one
  printf '#!/bin/sh\ncase "$*" in *"$DA_HOME"*) exit 3 ;; esac\nexec %s "$@"\n' "$(command -v rm)" >"$R/bin/rm"
  chmod +x "$R/bin/rm"
  local _sr_body='DA_HOME="$(mktemp -d)"; export DA_HOME; teardown_tmp_devagent_home'
  _sr_run 1 1 "$R" "$R/test/7" PATH="$R/bin:$PATH" TMPDIR="$R/tmp"
  [ "$status" -eq 3 ]
  [ -f "$R/test/7/f" ]
}
