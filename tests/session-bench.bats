#!/usr/bin/env bats
# #1279: tests/tools/session-bench.sh times the SessionStart hook in the
# benchmark states (working unpinned and pinned, idle unpinned; four at once in
# the working state). These legs pin its output shape, its flag grammar, that it
# never touches the caller's DA_HOME, and (--count) that the hook starts one
# python3 in every benchmark state. No timing is asserted here.

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

REPO="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
BENCH="$REPO/tests/tools/session-bench.sh"

@test "session-bench: --runs 1 --rounds 1 prints the host line, header and four rows" {
  run bash "$BENCH" --runs 1 --rounds 1
  [ "$status" -eq 0 ] || { echo "$output" >&2; false; }
  [[ ${lines[0]} == '# host: '*' root '*' config fixture' ]] || { echo "host: ${lines[0]}" >&2; false; }
  [ "${lines[1]}" = $'mode\tstate\tpin\tmedian_ms\tmin_ms\tmax_ms\truns' ]
  [ "${#lines[@]}" -eq 6 ] || { printf '%s\n' "${lines[@]}" >&2; false; }
  local want=($'single\tworking\tunpinned\t1' $'single\tworking\tpinned\t1'
              $'single\tidle\tunpinned\t1' $'x4\tworking\tunpinned\t4')
  local i row f
  for i in 0 1 2 3; do
    row=${lines[i + 2]}
    IFS=$'\t' read -r -a f <<<"$row"
    [ "${#f[@]}" -eq 7 ] || { echo "row: $row" >&2; false; }
    [ "${f[0]}"$'\t'"${f[1]}"$'\t'"${f[2]}"$'\t'"${f[6]}" = "${want[i]}" ] || { echo "row: $row" >&2; false; }
    [[ ${f[3]} =~ ^[0-9]+(\.[0-9]+)?$ && ${f[4]} =~ ^[0-9]+(\.[0-9]+)?$ && ${f[5]} =~ ^[0-9]+(\.[0-9]+)?$ ]] \
      || { echo "row: $row" >&2; false; }
  done
}

@test "session-bench: rejects bad flags with rc 2" {
  run bash "$BENCH" --bogus
  [ "$status" -eq 2 ] && [[ $output == *usage* ]]
  run bash "$BENCH" --runs 0
  [ "$status" -eq 2 ]
  run bash "$BENCH" --runs 1000
  [ "$status" -eq 2 ]
  run bash "$BENCH" --rounds
  [ "$status" -eq 2 ]
  run bash "$BENCH" --rounds ''
  [ "$status" -eq 2 ]
  mkdir -p "$BATS_TEST_TMPDIR/nohooks"
  run bash "$BENCH" --root "$BATS_TEST_TMPDIR/nohooks"
  [ "$status" -eq 2 ]
  printf '[defaults]\n\n[project.bench]\nsession_rehydrate = false\n' > "$BATS_TEST_TMPDIR/has-bench.toml"
  run bash "$BENCH" --config "$BATS_TEST_TMPDIR/has-bench.toml"
  [ "$status" -eq 2 ] && [[ $output == *'[project.bench]'* ]]
}

@test "session-bench: leaves the caller's DA_HOME byte-identical" {
  export DA_HOME="$BATS_TEST_TMPDIR/sentinel"
  mkdir -p "$DA_HOME/state"
  printf '[defaults]\nsession_rehydrate = false\n' > "$DA_HOME/config.toml"
  printf 'active_project = "x"\n' > "$DA_HOME/state/_active.toml"
  _snap() { (cd "$DA_HOME" && find . -printf '%p %s %T@\n' | LC_ALL=C sort && cat config.toml state/_active.toml); }
  local before after
  before=$(_snap)
  run bash "$BENCH" --runs 1 --rounds 0 --config "$DA_HOME/config.toml"
  [ "$status" -eq 0 ] || { echo "$output" >&2; false; }
  [[ ${lines[0]} == *' config config.toml' ]]
  after=$(_snap)
  [ "$before" = "$after" ]
}

# Born red until #1279's renderer lands: today the hook starts four python3
# unpinned and two pinned (where.sh's reads). The Linux-CI guard that a
# benchmark state never falls back to where.sh.
@test "session-bench: --count starts exactly one python3, where-read, in every benchmark state" {
  run bash "$BENCH" --count
  [ "$status" -eq 0 ] || { echo "$output" >&2; false; }
  [[ ${lines[0]} == '# host: '* ]]
  [ "${#lines[@]}" -eq 4 ] || { printf '%s\n' "${lines[@]}" >&2; false; }
  [ "${lines[1]}" = $'count\tworking\tunpinned\tpy=1\tverbs=_toml:where-read:1' ] || { printf '%s\n' "${lines[@]}" >&2; false; }
  [ "${lines[2]}" = $'count\tworking\tpinned\tpy=1\tverbs=_toml:where-read:1' ] || { printf '%s\n' "${lines[@]}" >&2; false; }
  [ "${lines[3]}" = $'count\tidle\tunpinned\tpy=1\tverbs=_toml:where-read:1' ] || { printf '%s\n' "${lines[@]}" >&2; false; }
}
