#!/usr/bin/env bats
# #795: template.sh list's spawn count, pinned by driving the checked-in
# benchmark (tests/bench/template-list.sh) in --count-only mode, so the bench's
# own argument parsing, fixture and verdict check stay runnable. Wall time is
# reported by the bench, never gated here.

load 'helpers/common'

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
BENCH="$REPO/tests/bench/template-list.sh"

setup() { devagent_test_setup; }
teardown() { devagent_test_teardown; }

@test "template-list bench --count-only: one get-many spawn and a clean verdict (#795)" {
  run bash "$BENCH" --count-only
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  printf '%s\n' "$output" | grep -qx 'spawns=1 verbs=get-many:1 list_ms_median=- list_ms_spread=- list_ms_min=- list_ms_max=-' \
    || { echo "$output"; false; }
}
