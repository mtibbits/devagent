#!/usr/bin/env bats
# #1199: the python3 starts of the commands a lane runs most, pinned by driving
# the checked-in counting bench (tests/bench/command-starts.sh) in --count-only
# mode, at 2 and 10 configured projects: next.sh's skill-backed hand-off makes
# one `_toml.py dump` (config_is_project's run-wide prime) and its three state
# reads, where it made one list-tables and nine gets; the checklist-*.sh
# commands start no python3. Fork counts need a Linux strace and are reported
# by the bench, never gated here.

load 'lib/bats-helpers'

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
BENCH="$REPO/tests/bench/command-starts.sh"

# _counts <cmd> <N> [--tree DIR]: the bench's count line for <cmd> at <N>
# projects, cut after its verbs= field (the fork fields depend on the host)
_counts() {
  local cmd="$1" n="$2"
  shift 2
  run bash "$BENCH" --count-only --command "$cmd" --projects "$n" "$@"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "${#lines[@]}" -eq 2 ] || { echo "$output"; return 1; }
  printf '%s\n' "${lines[1]%% forks=*}"
}

@test "counts: next.sh skill-backed dispatch makes dump 1 and get 3 at 2 and 10 projects" {
  local n got
  for n in 2 10; do
    got="$(_counts next "$n")"
    [ "$got" = "cmd=next projects=$n py=4 verbs=_toml:dump:1,_toml:get:3" ] || { echo "got: $got"; false; }
  done
}

@test "counts: next.sh given the issue makes dump 1 and get 1 at 2 and 10 projects (#884)" {
  local n got
  for n in 2 10; do
    got="$(_counts next-issue "$n")"
    [ "$got" = "cmd=next-issue projects=$n py=2 verbs=_toml:dump:1,_toml:get:1" ] || { echo "got: $got"; false; }
  done
}

@test "counts: checklist-advance, -log, -mark and -stuck start no python3" {
  local c n got
  for c in checklist-advance checklist-log checklist-mark checklist-stuck; do
    for n in 2 10; do
      got="$(_counts "$c" "$n")"
      [ "$got" = "cmd=$c projects=$n py=0 verbs=-" ] || { echo "got: $got"; false; }
    done
  done
  # the count can rise: a copy of the tree with one planted python3 start in
  # checklist-mark.sh counts it
  local T="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$T"
  cp -R "$REPO/scripts" "$REPO/hooks" "$REPO/templates" "$T/"
  sed -i '2i python3 -c pass' "$T/scripts/checklist-mark.sh"
  got="$(_counts checklist-mark 2 --tree "$T")"
  [ "$got" = "cmd=checklist-mark projects=2 py=1 verbs=?:-:1" ] || { echo "got: $got"; false; }
}

@test "counts: where.sh makes dump 1, get 2 and list-keys 1" {
  local n got
  for n in 2 10; do
    got="$(_counts where "$n")"
    [ "$got" = "cmd=where projects=$n py=4 verbs=_toml:dump:1,_toml:get:2,_toml:list-keys:1" ] || { echo "got: $got"; false; }
  done
}
