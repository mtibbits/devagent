#!/usr/bin/env bats
# tests/suite-shard.bats — #1034: scripts/ci/suite-shard.sh, which bats files one shard
# of test.yml's `bats` job runs, and scripts/ci/suite-weights.txt, the checked-in
# table it reads. The rule (largest first, ties by path, each onto the least-loaded
# shard) and every guard are driven on planted lists and tables; the guards of its
# twin, `gitbash-tagged.sh shard` (tests/gitbash-ci.bats), are each carried here.
bats_require_minimum_version 1.5.0   # run --separate-stderr wherever stderr is pinned

load 'lib/bats-helpers'

setup() {
  SS="$PLUGIN_ROOT/scripts/ci/suite-shard.sh"
  D="$BATS_TEST_TMPDIR/t"
  W="$BATS_TEST_TMPDIR/weights.txt"
  mkdir -p "$D"
}

# weights <name>=<secs>...: the table at $W, a header and one row per pair.
weights() {
  local kv
  { echo '# weights'; for kv in "$@"; do printf '%s.bats %s\n' "${kv%%=*}" "${kv#*=}"; done; } > "$W"
}
# files <name>...: FILES holds "$D/<name>.bats" for each, in argument order.
files() {
  local n
  FILES=()
  for n in "$@"; do FILES+=("$D/$n.bats"); done
}
# shard_union <k> <table> <file>...: every shard's output, joined and sorted; fails
# on a non-zero rc or an empty shard.
shard_union() {
  local k="$1" t="$2" i out all="" rc
  shift 2
  for ((i = 1; i <= k; i++)); do
    out="$("$SS" "$i" "$k" "$t" "$@" 2>/dev/null)"; rc=$?
    [ "$rc" -eq 0 ] || { echo "shard $i of $k: rc $rc" >&2; return 1; }
    [ -n "$out" ] || { echo "shard $i of $k: empty" >&2; return 1; }
    all+="$out"$'\n'
  done
  printf '%s' "$all" | LC_ALL=C sort
}
@test "shard: every file lands in exactly one shard" {
  local k got want
  weights a=50 b=40 c=30 d=20 e=10
  files a b c d e f g
  want="$(printf '%s\n' "${FILES[@]}" | LC_ALL=C sort)"
  for k in 1 2 3 7; do
    got="$(shard_union "$k" "$W" "${FILES[@]}")" || { echo "K=$k: a shard failed"; return 1; }
    [ "$got" = "$want" ] || { echo "K=$k: got [$got]"; return 1; }
    [ -z "$(printf '%s\n' "$got" | uniq -d)" ] || { echo "K=$k: a repeat"; return 1; }
  done
}

@test "shard: largest first onto the least-loaded shard, ties to the lower index" {
  weights a=5 b=4 c=3 d=3 e=2 f=1
  files a b c d e f
  run --separate-stderr "$SS" 1 2 "$W" "${FILES[@]}"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "$D/a.bats" "$D/d.bats" "$D/f.bats")" ]
  [ "${stderr##*$'\n'}" = "suite-shard: shard 1 of 2: 3 files, weight 9s" ]
  run --separate-stderr "$SS" 2 2 "$W" "${FILES[@]}"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "$D/b.bats" "$D/c.bats" "$D/e.bats")" ]
  [ "${stderr##*$'\n'}" = "suite-shard: shard 2 of 2: 3 files, weight 9s" ]
}

@test "shard: the answer does not depend on argument order" {
  local i k fwd rev
  weights a=50 b=40 c=30 d=30 e=10 f=40 g=5
  files a b c d e f g
  local -a back=()
  for ((i = ${#FILES[@]} - 1; i >= 0; i--)); do back+=("${FILES[i]}"); done
  tac "$W" > "$BATS_TEST_TMPDIR/rev.txt"
  for k in 2 3; do
    for ((i = 1; i <= k; i++)); do
      fwd="$("$SS" "$i" "$k" "$W" "${FILES[@]}" 2>&1)" || return 1
      rev="$("$SS" "$i" "$k" "$W" "${back[@]}" 2>&1)" || return 1
      [ "$fwd" = "$rev" ] || { echo "K=$k shard $i: [$fwd] vs [$rev]"; return 1; }
      # nor on the table's row order (the twin's "split is stable")
      rev="$("$SS" "$i" "$k" "$BATS_TEST_TMPDIR/rev.txt" "${FILES[@]}" 2>&1)" || return 1
      [ "$fwd" = "$rev" ] || { echo "K=$k shard $i: reversed table differs"; return 1; }
    done
  done
  # Equal weights are ordered by path, not by argument order.
  weights c=7 a=7 b=7
  files c a b
  run --separate-stderr "$SS" 1 1 "$W" "${FILES[@]}"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "$D/a.bats" "$D/b.bats" "$D/c.bats")" ]
}

@test "shard: a file with no row weighs 15, is named, and still runs" {
  local u="suite-shard: unlisted $D/new.bats (weighted 15s)" i hits=0 got want
  weights a=20 b=16
  files a b new
  want="$(printf '%s\n' "${FILES[@]}" | LC_ALL=C sort)"
  got="$(shard_union 2 "$W" "${FILES[@]}")"
  [ "$got" = "$want" ]
  for i in 1 2; do
    run --separate-stderr "$SS" "$i" 2 "$W" "${FILES[@]}"
    [ "$status" -eq 0 ]
    if [[ "$output" == *new.bats* ]]; then
      [ "$(grep -cxF -- "$u" <<<"$stderr")" -eq 1 ]
      hits=$((hits + 1))
    else
      [[ "$stderr" != *unlisted* ]]   # the shard that does not hold it does not name it
    fi
  done
  [ "$hits" -eq 1 ]
  # 15, not another default: b (16) and new (15) share shard 2 behind a (20) on shard 1.
  run --separate-stderr "$SS" 2 2 "$W" "${FILES[@]}"
  [ "${stderr##*$'\n'}" = "suite-shard: shard 2 of 2: 2 files, weight 31s" ]
}

@test "shard: a row with no file changes nothing" {
  local i a b
  weights a=50 b=40 c=30
  files a b c
  cp "$W" "$BATS_TEST_TMPDIR/plain.txt"
  printf 'gone.bats 999\n' >> "$W"
  for i in 1 2; do
    a="$("$SS" "$i" 2 "$BATS_TEST_TMPDIR/plain.txt" "${FILES[@]}" 2>&1)" || return 1
    b="$("$SS" "$i" 2 "$W" "${FILES[@]}" 2>&1)" || return 1
    [ "$a" = "$b" ] || { echo "shard $i: [$a] vs [$b]"; return 1; }
  done
}

@test "shard: a leading underscore and a CRLF table are read" {
  local i lf crlf
  weights _x=7 a=1 b=1
  files _x a b
  run --separate-stderr "$SS" 1 2 "$W" "${FILES[@]}"
  [ "$status" -eq 0 ]
  [ "$output" = "$D/_x.bats" ]
  [ "${stderr##*$'\n'}" = "suite-shard: shard 1 of 2: 1 files, weight 7s" ]
  weights a=50 b=40 c=30 d=20 e=10
  files a b c d e
  printf '%s\r\n' '# weights' 'a.bats 50' 'b.bats 40' 'c.bats 30' 'd.bats 20' 'e.bats 10' \
    > "$BATS_TEST_TMPDIR/crlf.txt"
  [ "$(od -An -c "$BATS_TEST_TMPDIR/crlf.txt" | grep -o '\\r' | wc -l)" -eq 6 ]
  for i in 1 2; do
    lf="$("$SS" "$i" 2 "$W" "${FILES[@]}" 2>&1)" || return 1
    crlf="$("$SS" "$i" 2 "$BATS_TEST_TMPDIR/crlf.txt" "${FILES[@]}" 2>&1)" || return 1
    [ "$lf" = "$crlf" ] || { echo "shard $i: [$lf] vs [$crlf]"; return 1; }
  done
}

@test "shard: a last row with no trailing newline is read" {
  local i a b
  weights a=50 b=40 c=30 d=20 e=99
  files a b c d e
  printf '%s' "$(cat "$W")" > "$BATS_TEST_TMPDIR/nonl.txt"
  [ "$(tail -c1 "$BATS_TEST_TMPDIR/nonl.txt" | od -An -c | tr -d ' ')" = 9 ]
  for i in 1 2; do
    a="$("$SS" "$i" 2 "$W" "${FILES[@]}" 2>&1)" || return 1
    b="$("$SS" "$i" 2 "$BATS_TEST_TMPDIR/nonl.txt" "${FILES[@]}" 2>&1)" || return 1
    [ "$a" = "$b" ] || { echo "shard $i: [$a] vs [$b]"; return 1; }
  done
  # e.bats (the last row, 99) leads shard 1: it was read, not defaulted to 15.
  run --separate-stderr "$SS" 1 2 "$BATS_TEST_TMPDIR/nonl.txt" "${FILES[@]}"
  [ "${output%%$'\n'*}" = "$D/e.bats" ]
  [[ "$stderr" != *unlisted* ]]
}

@test "shard: a malformed or duplicate row fails every shard and prints no file" {
  local row i=0 k
  files a b
  for row in 'x.bats 1.5' 'x.bats' 'x.bats 123456' 'x.bats 08' 'x.bats 010' \
             'tests/x.bats 3' 'x.bats  3' 'x.bats -1' 'x.txt 3'; do
    i=$((i + 1))
    printf '# header\n\na.bats 50\n%s\n' "$row" > "$BATS_TEST_TMPDIR/bad$i.txt"
    for k in 1 2; do
      run --separate-stderr "$SS" "$k" 2 "$BATS_TEST_TMPDIR/bad$i.txt" "${FILES[@]}"
      [ "$status" -eq 2 ] || { echo "[$row] shard $k: rc $status"; return 1; }
      [ -z "$output" ] || { echo "[$row] shard $k: printed [$output]"; return 1; }
      [ "$stderr" = "suite-shard: bad weights line 4: $row" ] || { echo "[$row]: [$stderr]"; return 1; }
    done
  done
  printf 'a.bats 50\nb.bats 40\na.bats 9\n' > "$BATS_TEST_TMPDIR/dup.txt"
  for k in 1 2; do
    run --separate-stderr "$SS" "$k" 2 "$BATS_TEST_TMPDIR/dup.txt" "${FILES[@]}"
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [ "$stderr" = "suite-shard: duplicate weights row: a.bats" ]
  done
}

@test "shard: bad arguments are usage" {
  weights a=50 b=40
  files a b
  # chk <stderr> <args...>: rc 2, nothing on stdout, exactly <stderr>.
  chk() {
    local want="$1"; shift
    run --separate-stderr "$SS" "$@"
    [ "$status" -eq 2 ] || { echo "[$*]: rc $status"; return 1; }
    [ -z "$output" ] || { echo "[$*]: printed [$output]"; return 1; }
    [ "$stderr" = "suite-shard: $want" ] || { echo "[$*]: stderr [$stderr]"; return 1; }
  }
  chk 'bad shard index: 0' 0 2 "$W" "${FILES[@]}"
  chk 'bad shard index: a' a 2 "$W" "${FILES[@]}"
  chk 'bad shard index: 1000' 1000 2 "$W" "${FILES[@]}"
  chk 'bad shard index: 01' 01 2 "$W" "${FILES[@]}"
  chk 'bad shard count: 0' 1 0 "$W" "${FILES[@]}"
  chk 'bad shard count: 1000' 1 1000 "$W" "${FILES[@]}"
  chk 'shard index 3 > count 2' 3 2 "$W" "${FILES[@]}"
  chk 'usage: suite-shard.sh <index> <count> <weights-file> <file>...' 1 2 "$W"
  chk "cannot read weights: $BATS_TEST_TMPDIR/none.txt" 1 2 "$BATS_TEST_TMPDIR/none.txt" "${FILES[@]}"
  chk "cannot read weights: $D" 1 2 "$D" "${FILES[@]}"
  chk 'duplicate file basename: x.bats' 1 2 "$W" a/x.bats b/x.bats
  chk "a file path holds a tab or newline: \$'a\\tb.bats'" 1 2 "$W" $'a\tb.bats'
}

@test "shard: an empty shard is exit 3" {
  weights a=50 b=40
  files a b
  run --separate-stderr "$SS" 3 3 "$W" "${FILES[@]}"
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  [ "$stderr" = "suite-shard: shard 3 of 3 is empty (2 files for 3 shards)" ]
  run --separate-stderr "$SS" 1 3 "$W" "${FILES[@]}"
  [ "$status" -eq 0 ]
  [ "$output" = "$D/a.bats" ]
  run --separate-stderr "$SS" 2 3 "$W" "${FILES[@]}"
  [ "$status" -eq 0 ]
  [ "$output" = "$D/b.bats" ]
}

@test "the script is committed executable" {
  [ -x "$SS" ]
  run git -C "$PLUGIN_ROOT" ls-files -s scripts/ci/suite-shard.sh
  [ "$status" -eq 0 ]
  [[ "$output" == 100755\ * ]]
}

# ---- the checked-in table, scripts/ci/suite-weights.txt --------------------------------
# K is the workflow's matrix list, counted, so the shard count has no home here.

# matrix_k: the number of entries on test.yml's `shard: [...]` line.
matrix_k() {
  local line
  line="$(grep -m1 -E '^ +shard: \[' "$PLUGIN_ROOT/.github/workflows/test.yml")" || return 1
  line="${line#*[}"; line="${line%]*}"
  tr ',' '\n' <<<"$line" | grep -c '[0-9]'
}
# live_files: FILES holds every tests/*.bats file of the tree, as the workflow lists them.
live_files() { mapfile -t FILES < <(cd "$PLUGIN_ROOT" && find tests -maxdepth 1 -name '*.bats' | LC_ALL=C sort); }

@test "the checked-in table: every tests/*.bats file lands in exactly one of K shards" {
  local k got want
  k="$(matrix_k)"
  [ "$k" -ge 2 ]
  live_files
  want="$(printf '%s\n' "${FILES[@]}")"
  got="$(cd "$PLUGIN_ROOT" && shard_union "$k" scripts/ci/suite-weights.txt "${FILES[@]}")" \
    || { echo "K=$k: a shard failed"; return 1; }
  [ "$got" = "$want" ] || { echo "K=$k: partition differs"; return 1; }
}

@test "the checked-in table: no row outweighs the mean shard" {
  # Largest first balances any table within one file of the mean; only a file heavier
  # than the mean shard unbalances it, as mergemr.bats did before #1034.
  local k total
  k="$(matrix_k)"
  total="$(awk '!/^#/ && NF == 2 { s += $2 } END { print s }' "$PLUGIN_ROOT/scripts/ci/suite-weights.txt")"
  [ "$total" -gt 0 ]
  run awk -v lim="$((total / k))" '!/^#/ && NF == 2 && $2 > lim { print }' "$PLUGIN_ROOT/scripts/ci/suite-weights.txt"
  [ -z "$output" ] || { echo "rows above $((total / k)) s (total $total over K=$k): $output"; return 1; }
}

@test "the checked-in table: a new file needs no row" {
  local k i out hits=0
  k="$(matrix_k)"
  live_files
  FILES+=(tests/zz-new.bats)
  for ((i = 1; i <= k; i++)); do
    out="$(cd "$PLUGIN_ROOT" && "$SS" "$i" "$k" scripts/ci/suite-weights.txt "${FILES[@]}" 2>/dev/null)" \
      || { echo "shard $i of $k: rc $?"; return 1; }
    grep -qxF tests/zz-new.bats <<<"$out" && hits=$((hits + 1))
  done
  [ "$hits" -eq 1 ]
}
