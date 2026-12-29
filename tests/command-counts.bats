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

# _tree_copy <dir>: a copy of the tree the bench runs, for a test to plant a line in
_tree_copy() {
  mkdir -p "$1"
  cp -R "$REPO/scripts" "$REPO/hooks" "$REPO/templates" "$1/"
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
  _tree_copy "$T"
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

# _field <line> <name>: the value of the bench line's <name>= field
_field() {
  local f
  for f in $1; do case "$f" in "$2="*) printf '%s\n' "${f#*=}"; return 0 ;; esac; done
  return 1
}

@test "counts: the awk field counts a planted awk start" {
  local T="$BATS_TEST_TMPDIR/tree" base got
  run bash "$BENCH" --count-only --command checklist-mark
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  base="$(_field "${lines[1]}" awk)"
  [[ "$base" =~ ^[0-9]+$ ]] || { echo "${lines[1]}"; false; }
  _tree_copy "$T"
  sed -i "2i awk 'BEGIN { }'" "$T/scripts/checklist-mark.sh"
  run bash "$BENCH" --count-only --command checklist-mark --tree "$T"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  got="$(_field "${lines[1]}" awk)"
  [ "$got" -eq $((base + 1)) ] || { echo "base $base, planted $got"; false; }
}

@test "counts: --lines pads the checklist to exactly N lines and the verdicts still pass" {
  local c T="$BATS_TEST_TMPDIR/tree" tail want
  # checklist-log.sh prints nothing about the file, so a planted line reports it
  _tree_copy "$T"
  # shellcheck disable=SC2016
  sed -i '2i { wc -l < "$1/checklist.md"; grep -n "^## Revision" "$1/checklist.md"; tail -n 1 "$1/checklist.md"; } > "$DA_HOME/../../seen" 2>&1' \
    "$T/scripts/checklist-mark.sh"
  for tail in '' --tail-revision; do
    for c in where next checklist-mark; do
      run bash "$BENCH" --count-only --command "$c" --lines 400 $tail
      [ "$status" -eq 0 ] || { echo "$c $tail: $output"; false; }
      want=" lines=400${tail:+ tail-revision=1}"
      [[ "${lines[0]}" == *"$want" ]] || { echo "${lines[0]}"; false; }
      [ "${#lines[@]}" -eq 2 ]
    done
    TMPDIR="$BATS_TEST_TMPDIR" run bash "$BENCH" --count-only --command checklist-mark --tree "$T" --lines 400 $tail
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    run cat "$BATS_TEST_TMPDIR/seen"
    if [ -z "$tail" ]; then
      [ "$((${lines[0]}))" -eq 400 ] || { echo "$output"; false; }
      [ "${#lines[@]}" -eq 3 ] || { echo "$output"; false; }
      [[ "${lines[2]}" == '- 2026-12-01 10:00  implement: log line '*' of the padded fixture, see #1290 — ok' ]] || { echo "$output"; false; }
    else
      [[ "${lines[2]}" == '402:## Revision 2' ]] || { echo "$output"; false; }
    fi
  done
  run bash "$BENCH" --count-only --command where --lines 3
  [ "$status" -eq 2 ]
  [[ "$output" == *"--lines 3 is below the fixture checklist's own "* ]] || { echo "$output"; false; }
  run bash "$BENCH" --count-only --command where --tail-revision
  [ "$status" -eq 2 ]
}

@test "counts: reader awk starts stay at the ceiling" {
  # The readers of a checklist, a STUCK and a question record start no awk (#1290);
  # what is left is the writers' own awk, and status.sh's.
  local spec c max got bad=0
  for spec in next:0 next-issue:0 where:0 checklist-advance:1 checklist-mark:1 checklist-stuck:2 status:1; do
    c="${spec%:*}" max="${spec#*:}"
    run bash "$BENCH" --count-only --command "$c"
    [ "$status" -eq 0 ] || { echo "$c: $output"; false; }
    got="$(_field "${lines[1]}" awk)"
    [ "$got" -le "$max" ] || { echo "$c: $got awk starts, ceiling $max"; bad=1; }
  done
  [ "$bad" -eq 0 ]
}
