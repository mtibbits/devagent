#!/usr/bin/env bash
# scripts/ci/suite-shard.sh — #1034: which bats files one shard of the `bats` job in
# .github/workflows/test.yml runs. Reads no devagent config or state; every input is
# an argument.
#
# Usage: suite-shard.sh <index> <count> <weights-file> <file>...
#   Print shard <index> of <count> (1-based) of <file>..., one a line. Files are
#   taken by weight, largest first, ties by path under LC_ALL=C (so the answer never
#   depends on argument order), each onto the least-loaded shard (ties: the lowest
#   index). bats runs a shard's files in the printed order, and the CI readers in
#   scripts/ci/suite-timing.sh walk the log in that order.
#
#   <weights-file> rows are "<basename> <seconds>": the basename matches
#   ^[A-Za-z0-9_][A-Za-z0-9._-]*\.bats$ (a leading underscore is allowed, for
#   _toml.bats) and the seconds ^(0|[1-9][0-9]{0,4})$ (no leading zero, so no weight
#   is ever read as octal). Blank and '#' lines are skipped, a CR at line end is
#   stripped, and a last row with no trailing newline is read. A row naming no listed
#   file is ignored. A listed file with no row weighs DEFAULT_SECS and is named on
#   stderr by the shard that holds it.
#
#   A weight only balances the shards: it never selects. Every listed file is in
#   exactly one of the <count> shards, row or no row.
#
#   stdout  the shard's files; empty on any non-zero exit
#   stderr  suite-shard: unlisted <file> (weighted 15s)            per unlisted file of this shard
#           suite-shard: shard <i> of <k>: <n> files, weight <w>s  last line, rc 0
#           suite-shard: <reason>                                  rc 2 or 3
#   rc 0  listed
#   rc 2  usage (index or count not ^[1-9][0-9]{0,2}$, index > count, no file, a path
#         holding a tab or newline), an unreadable table, a malformed or duplicate
#         row, two files of one basename
#   rc 3  the shard is empty (fewer files than shards)
#
# DEFAULT_SECS: run 47478423089 (7a847c8) summed 4182 s of test time over 296 files,
# 14.1 s a file; 15 rounds it up. Precedent: `gitbash-tagged.sh shard` (#1197), the
# same rule for the Git Bash shards, whose default is 60 s and whose ties follow the
# argument order. Its guards are carried here, each with a test in
# tests/suite-shard.bats. The table is scripts/ci/suite-weights.txt; its header has
# the refresh recipe.

set -uo pipefail
export LC_ALL=C

DEFAULT_SECS=15
num_re='^[1-9][0-9]{0,2}$'
row_re='^([A-Za-z0-9_][A-Za-z0-9._-]*\.bats) (0|[1-9][0-9]{0,4})$'

die() { local rc="$1"; shift; printf 'suite-shard: %s\n' "$*" >&2; exit "$rc"; }
usage() { die 2 "usage: suite-shard.sh <index> <count> <weights-file> <file>..."; }

[ $# -ge 4 ] || usage
idx="$1" cnt="$2" tab="$3"
shift 3
[[ $idx =~ $num_re ]] || die 2 "bad shard index: $idx"
[[ $cnt =~ $num_re ]] || die 2 "bad shard count: $cnt"
[ "$idx" -le "$cnt" ] || die 2 "shard index $idx > count $cnt"
{ [ -f "$tab" ] && [ -r "$tab" ]; } || die 2 "cannot read weights: $tab"

declare -A secs=() seen=()
n=0
while IFS= read -r line || [ -n "$line" ]; do
  n=$((n + 1))
  line="${line%$'\r'}"
  [ -z "$line" ] && continue
  [[ $line == '#'* ]] && continue
  [[ $line =~ $row_re ]] || die 2 "bad weights line $n: $line"
  name="${BASH_REMATCH[1]}"
  [ -z "${secs[$name]+x}" ] || die 2 "duplicate weights row: $name"
  secs[$name]=$((10#${BASH_REMATCH[2]}))
done < "$tab"

rows=""
for f in "$@"; do
  [[ $f == *$'\t'* || $f == *$'\n'* ]] && die 2 "a file path holds a tab or newline: ${f@Q}"
  b="${f##*/}"
  [ -z "${seen[$b]+x}" ] || die 2 "duplicate file basename: $b"
  seen[$b]=1
  rows+="${secs[$b]:-$DEFAULT_SECS}"$'\t'"$f"$'\n'
done

# Largest first, ties by path (bytewise: LC_ALL=C above).
mapfile -t order < <(printf '%s' "$rows" | sort -t $'\t' -k1,1nr -k2)

declare -a load=()
for ((s = 1; s <= cnt; s++)); do load[s]=0; done
mine=()
for r in "${order[@]}"; do
  w="${r%%$'\t'*}"
  best=1
  for ((s = 2; s <= cnt; s++)); do
    [ "${load[s]}" -lt "${load[best]}" ] && best="$s"
  done
  load[best]=$((load[best] + w))
  [ "$best" -eq "$idx" ] && mine+=("${r#*$'\t'}")
done

[ ${#mine[@]} -gt 0 ] || die 3 "shard $idx of $cnt is empty ($# files for $cnt shards)"
for f in "${mine[@]}"; do
  printf '%s\n' "$f"
  [ -n "${secs[${f##*/}]+x}" ] \
    || printf 'suite-shard: unlisted %s (weighted %ss)\n' "$f" "$DEFAULT_SECS" >&2
done
printf 'suite-shard: shard %s of %s: %s files, weight %ss\n' \
  "$idx" "$cnt" "${#mine[@]}" "${load[idx]}" >&2
