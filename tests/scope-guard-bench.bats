#!/usr/bin/env bats
# #664: the scope guard's spawn ledger, pinned by driving the checked-in
# benchmark (tests/bench/scope-guard-bench.sh) in --count-only mode. The bar is
# a count of python3 spawns made between active_guard_scope's entry and return,
# taken with the shared python3 spawn log (tests/lib/python3-spawn-log.bash);
# it does not depend on the number of configured projects, so it is pinned at
# two values of N. Wall time is reported by the bench, never gated here.

load 'helpers/common'
. "$BATS_TEST_DIRNAME/lib/python3-spawn-log.bash"

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
BENCH="$REPO/tests/bench/scope-guard-bench.sh"

setup_file() {
  # one --count-only run at N=2 and N=6 serves both ledger tests
  BENCH_OUT="$BATS_FILE_TMPDIR/bench.out"
  # errexit is on here: capture the rc, or a failing bench aborts setup_file and
  # the ledger tests never print bench.err
  local rc=0
  bash "$BENCH" --count-only --projects 2,6 \
    > "$BENCH_OUT" 2> "$BATS_FILE_TMPDIR/bench.err" || rc=$?
  echo "$rc" > "$BATS_FILE_TMPDIR/bench.rc"
  export BENCH_OUT
}

setup() { devagent_test_setup; LIB="$REPO/scripts/lib"; }
teardown() { devagent_test_teardown; }

_src() { echo ". '$LIB/paths.sh'; . '$LIB/io.sh'; . '$LIB/config.sh'; . '$LIB/state.sh'; . '$LIB/active.sh'"; }

# _field <row> <key> — the value of key=<value> in one bench row
_field() { printf '%s\n' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p"; }

# _row <N> <leg> — the bench row for that N and leg (exactly one, or fail)
_row() {
  local rows
  rows="$(grep -E "^projects=$1 leg=$2 " "$BENCH_OUT")"
  [ "$(printf '%s\n' "$rows" | grep -c .)" -eq 1 ] || { echo "want 1 row for N=$1 leg=$2, got: $rows" >&2; return 1; }
  printf '%s\n' "$rows"
}

# _ledger <field> <leg:want>... — the bench ran clean, and <field> is <want> on
# each leg at N=2 and at N=6
_ledger() {
  [ "$(cat "$BATS_FILE_TMPDIR/bench.rc")" -eq 0 ] || { cat "$BATS_FILE_TMPDIR/bench.err"; return 1; }
  local field="$1" n pair leg want row got
  shift
  for n in 2 6; do
    for pair in "$@"; do
      want="${pair#*:}"; leg="${pair%%:*}"
      row="$(_row "$n" "$leg")" || return 1
      got="$(_field "$row" "$field")"
      [ "$got" = "$want" ] || { echo "N=$n $leg $field=$got, want $want: $row"; return 1; }
    done
  done
}

@test "spawn log: one config_get_project_field logs exactly one py line, one config_list_projects one (#664 U2 control)" {
  type python3_spawn_log_install
  python3_spawn_log_install "$DEVAGENT_TMP/shim" "$DEVAGENT_TMP/py.log"
  run bash -c "PATH='$DEVAGENT_TMP/shim':\"\$PATH\"; $(_src); config_get_project_field '$TEST_PROJECT' source_dir"
  [ "$status" -eq 0 ]
  [ "$output" = "$SOURCE_DIR" ]
  run grep -c '^py' "$DEVAGENT_TMP/py.log"
  [ "$output" -eq 1 ]
  # the one line is the get of that field, argv TAB-joined after the tag
  run awk -F'\t' '$1=="py" && $3=="get" && $5=="project.'"$TEST_PROJECT"'.source_dir"' "$DEVAGENT_TMP/py.log"
  [ -n "$output" ]
  : > "$DEVAGENT_TMP/py.log"
  run bash -c "PATH='$DEVAGENT_TMP/shim':\"\$PATH\"; $(_src); config_list_projects"
  [ "$status" -eq 0 ]
  [ "$output" = "$TEST_PROJECT" ]
  run grep -c '^py' "$DEVAGENT_TMP/py.log"
  [ "$output" -eq 1 ]
  run awk -F'\t' '$1=="py" && $3=="list-tables"' "$DEVAGENT_TMP/py.log"
  [ -n "$output" ]
}

@test "spawn log: refuses a bindir whose python3 is already the shim (#664 Issue-657)" {
  type python3_spawn_log_install
  python3_spawn_log_install "$DEVAGENT_TMP/shim" "$DEVAGENT_TMP/py.log"
  # a second install with the shim first on PATH would exec itself forever
  PATH="$DEVAGENT_TMP/shim:$PATH" run python3_spawn_log_install "$DEVAGENT_TMP/shim" "$DEVAGENT_TMP/py.log"
  [ "$status" -eq 2 ]
  [[ "$output" == *"already the shim"* ]]
}

@test "bench: guard_spawns fast=1 undecidable=3 mismatch=4 arg=0 worktree=1 wt-mismatch=4 at N=2 and N=6 (#664, #658)" {
  _ledger guard_spawns fast:1 undecidable:3 mismatch:4 arg:0 worktree:1 wt-mismatch:4
}

@test "bench: script_spawns fast=2 undecidable=4 mismatch=5 arg=1 worktree=2 wt-mismatch=5 at N=2 and N=6 (#664, #658)" {
  _ledger script_spawns fast:2 undecidable:4 mismatch:5 arg:1 worktree:2 wt-mismatch:5
}

@test "bench: guard_git_spawns is 0 outside a worktree and 1 in one, at N=2 and N=6 (#658)" {
  _ledger guard_git_spawns fast:0 undecidable:0 mismatch:0 arg:0 worktree:1 wt-mismatch:1
}

@test "bench: a zero-padded N (08) counts as eight, not an octal error (#664)" {
  run bash "$BENCH" --count-only --projects 08
  [ "$status" -eq 0 ] || { echo "rc=$status: $output"; false; }
  [[ "$output" == *"projects=8 leg=fast "* ]]
}

@test "bench: refuses --reps 4 without --count-only, rc 2 (#664 AC1 reps >= 5)" {
  run bash "$BENCH" --reps 4 --projects 2
  [ "$status" -eq 2 ]
  [[ "$output" == *"--reps"* ]]
  # the same R with --count-only is accepted: the floor guards timed reps only
  run bash "$BENCH" --reps 4 --count-only --projects 2
  [ "$status" -eq 0 ]
}

@test "bench: a tree whose guard never refuses fails the mismatch leg, rc 1 naming it (#664)" {
  local t="$DEVAGENT_TMP/mutant"
  mkdir -p "$t"
  cp -R "$REPO/scripts" "$t/"
  # remove ONLY the guard's die arm: the undecidable warning survives, so the
  # mismatch leg is the first whose verdict check can fail
  sed -i 's|^  die "\$label: \${ACTIVE_SCOPE_MISMATCH_TAG}.*|  [ "$ctx" = "$project" ] \|\| return 0|' "$t/scripts/lib/active.sh"
  # the mutation landed (else this test would pass on an intact tree's failure)
  run grep -c 'ACTIVE_SCOPE_MISMATCH_TAG} —' "$t/scripts/lib/active.sh"
  [ "$output" -eq 0 ]
  run bash "$BENCH" --tree "$t" --count-only --projects 2
  [ "$status" -eq 1 ]
  [[ "$output" == *"leg=mismatch"* ]]
  [[ "$output" == *"SCOPE MISMATCH"* ]]
  # the legs before it passed their own verdict checks on the mutant
  [[ "$output" == *"projects=2 leg=undecidable "* ]]
}
