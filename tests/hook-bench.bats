#!/usr/bin/env bats
# #1234: tests/tools/hook-bench.sh times the four guard hooks against a bare-bash
# floor. These legs pin its output shape, its flag grammar, and that it never
# touches the caller's DA_HOME. No timing is asserted here.

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

REPO="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
BENCH="$REPO/tests/tools/hook-bench.sh"

@test "hook-bench: --cases off --runs 1 prints the host line, the header and four rows (#1234)" {
  run bash "$BENCH" --cases off --runs 1
  [ "$status" -eq 0 ] || { echo "$output" >&2; false; }
  [[ ${lines[0]} == '# host: '* ]]
  [ "${lines[1]}" = $'case\thook\tmedian_ms\tfloor_ms\tratio\truns' ]
  [ "${#lines[@]}" -eq 6 ] || { printf '%s\n' "${lines[@]}" >&2; false; }
  local row f
  for row in "${lines[@]:2}"; do
    IFS=$'\t' read -r -a f <<<"$row"
    [ "${#f[@]}" -eq 6 ] || { echo "row: $row" >&2; false; }
    [ "${f[0]}" = off ] && [ "${f[5]}" = 1 ]
    [[ ${f[2]} =~ ^[0-9]+(\.[0-9]+)?$ ]] && [[ ${f[4]} =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "row: $row" >&2; false; }
  done
}

@test "hook-bench: rejects an unknown flag, an empty value and --runs 0 with rc 2 (#1234)" {
  run bash "$BENCH" --bogus
  [ "$status" -eq 2 ] && [[ $output == *usage* ]]
  run bash "$BENCH" --pin ''
  [ "$status" -eq 2 ]
  run bash "$BENCH" --runs
  [ "$status" -eq 2 ]
  run bash "$BENCH" --runs 0
  [ "$status" -eq 2 ]
  run bash "$BENCH" --cases off,nope
  [ "$status" -eq 2 ]
}

@test "hook-bench: leaves the caller's DA_HOME byte-identical (#1234)" {
  export DA_HOME="$BATS_TEST_TMPDIR/sentinel"
  mkdir -p "$DA_HOME/state"
  printf '[defaults]\ngit_guard = false\n' > "$DA_HOME/config.toml"
  printf 'active_project = "x"\n' > "$DA_HOME/state/_active.toml"
  _snap() { (cd "$DA_HOME" && find . -printf '%p %s %T@\n' | LC_ALL=C sort && cat config.toml state/_active.toml); }
  local before after
  before=$(_snap)
  run bash "$BENCH" --cases off,stale --runs 1 --config "$DA_HOME/config.toml"
  [ "$status" -eq 0 ] || { echo "$output" >&2; false; }
  after=$(_snap)
  [ "$before" = "$after" ]
}
