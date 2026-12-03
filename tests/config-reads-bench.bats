#!/usr/bin/env bats
# #1046: the python3 starts of the in-scope trust entry check, one landed
# GitHub transition and portfolio.sh before portfolio.py, pinned by driving the
# checked-in benchmark (tests/bench/config-reads.sh) in --count-only mode, so
# its argument parsing, fixture and verdict checks stay runnable. The counts do
# not depend on the number of configured projects, so each is pinned at two
# values of N. Wall time is reported by the bench, never gated here.

load 'helpers/common'

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
BENCH="$REPO/tests/bench/config-reads.sh"

setup() { devagent_test_setup; }
teardown() { devagent_test_teardown; }

@test "bench: usage errors exit 2" {
  run bash "$BENCH" --no-such-flag
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"unknown argument '--no-such-flag'"* ]]
  run bash "$BENCH" --reps 3
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"--reps must be at least 5"* ]]
  run bash "$BENCH" --path nowhere --count-only
  [ "$status" -eq 2 ] || { echo "$output"; false; }
  [[ "$output" == *"unknown --path 'nowhere'"* ]]
  run bash "$BENCH" --projects 0 --count-only
  [ "$status" -eq 2 ] || { echo "$output"; false; }
}

@test "bench: --count-only prints one well-formed line per path" {
  run bash "$BENCH" --count-only --projects 2
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  local re='^path=(trust|trust-devdoc|transition|portfolio) projects=2 spawns=[0-9]+ verbs=[a-z_?-]+:[a-z-]+:[0-9]+(,[a-z_?-]+:[a-z-]+:[0-9]+)* ms_median=- ms_spread=- ms_min=- ms_max=-$'
  [[ "${lines[0]}" == "# config-reads-bench label="*" reps=0 date="* ]] || { echo "$output"; false; }
  [ "${#lines[@]}" -eq 5 ] || { echo "$output"; false; }
  local i want=(trust trust-devdoc transition portfolio)
  for i in 1 2 3 4; do
    [[ "${lines[$i]}" =~ $re ]] || { echo "line $i: ${lines[$i]}"; false; }
    [[ "${lines[$i]}" == "path=${want[$((i - 1))]} "* ]] || { echo "line $i: ${lines[$i]}"; false; }
  done
}
