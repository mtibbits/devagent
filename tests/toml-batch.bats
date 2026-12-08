#!/usr/bin/env bats
# #1046: _toml.py's batched reads for one-start config paths: get-each with
# several keys (name-major records; one key stays byte-identical to #664) and
# list-keys-many (one record per (file, table), each equal to list-keys' rc and
# keys). #1199: get-each/get-many carry a CR or LF value as one escaped E
# record, and `dump` prints every table path and every walkable key's record.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'

TOML="$PLUGIN_ROOT/scripts/lib/_toml.py"

setup() { setup_tmp_devagent_home; }
teardown() { teardown_tmp_devagent_home; }

# _get_rec <file> <dotted> <name>: the record get-each prints for <name>, from
# `get`: 0<TAB><name><TAB><text> when get exits 0, else 1<TAB><name><TAB>.
_get_rec() {
  local rc=0 val
  val="$(python3 "$TOML" get "$1" "$2" 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ]; then printf '0\t%s\t%s\n' "$3" "$val"; else printf '1\t%s\t\n' "$3"; fi
}

# _names <file> <table>: config_list_projects' rule over list-tables.
_names() {
  python3 "$TOML" list-tables "$1" | awk -F. -v t="$2" '$1 == t && NF == 2 && $2 != "" { print $2 }'
}

_VARIETY='[project.s]
source_dir = "/srv/x y"
devdoc_dir = "/d/s"
[project.e]
source_dir = ""
[project.i]
source_dir = 5
devdoc_dir = true
[project.t]
source_dir = true
[project.l]
source_dir = ["a", "b"]
[project.u]
source_dir = "/srv/ünï/ß"
[project.w]
source_dir = '"'"'C:\src\x'"'"'
[project.q]
source_dir = [{a = 1}]
[project.x.source_dir]
a = 1
[project.p.paths]
x = "/p"'

@test "get-each: one key is byte-identical to the #664 reference" {
  local f="$DA_HOME/e.toml" name
  printf '%s\n' "$_VARIETY" > "$f"
  python3 "$TOML" get-each "$f" project source_dir > "$BATS_TEST_TMPDIR/each"
  while IFS= read -r name; do _get_rec "$f" "project.$name.source_dir" "$name"; done \
    < <(_names "$f" project) > "$BATS_TEST_TMPDIR/ref"
  cmp "$BATS_TEST_TMPDIR/each" "$BATS_TEST_TMPDIR/ref" \
    || { cat -A "$BATS_TEST_TMPDIR/each"; echo ---; cat -A "$BATS_TEST_TMPDIR/ref"; false; }
  [ "$(grep -c . "$BATS_TEST_TMPDIR/ref")" -eq 10 ]
}

@test "get-each: K keys print K records per name, name-major, each equal to get's rc and text" {
  local f="$DA_HOME/e.toml" name k keys=(source_dir devdoc_dir paths.x worktree_root)
  printf '%s\n' "$_VARIETY" > "$f"
  run --separate-stderr python3 "$TOML" get-each "$f" project "${keys[@]}"
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  printf '%s\n' "$output" > "$BATS_TEST_TMPDIR/each"
  while IFS= read -r name; do
    for k in "${keys[@]}"; do _get_rec "$f" "project.$name.$k" "$name"; done
  done < <(_names "$f" project) > "$BATS_TEST_TMPDIR/ref"
  cmp "$BATS_TEST_TMPDIR/each" "$BATS_TEST_TMPDIR/ref" \
    || { cat -A "$BATS_TEST_TMPDIR/each"; echo ---; cat -A "$BATS_TEST_TMPDIR/ref"; false; }
  [ "$(grep -c . "$BATS_TEST_TMPDIR/ref")" -eq 40 ]
  # name-major, spot-checked: s's four records, then e's
  [ "${lines[0]}" = $'0\ts\t/srv/x y' ]
  [ "${lines[1]}" = $'0\ts\t/d/s' ]
  [ "${lines[2]}" = $'1\ts\t' ]
  [ "${lines[3]}" = $'1\ts\t' ]
  [ "${lines[4]}" = $'0\te\t' ]
}

# _hex_get <file> <dotted>: get's stdout minus its final LF, as hex bytes (the
# text a value record must carry); rc is get's. Leaves get's stdout in
# $BATS_TEST_TMPDIR/get.out.
_hex_get() {
  local rc=0
  python3 "$TOML" get "$1" "$2" > "$BATS_TEST_TMPDIR/get.out" 2>/dev/null || rc=$?
  head -c -1 "$BATS_TEST_TMPDIR/get.out" | od -An -tx1 | tr -d ' \n'
  return "$rc"
}

# _hex_dec <escaped>: an E record's field decoded as the readers decode it
# (printf -v … %b), as hex bytes.
_hex_dec() {
  local v
  printf -v v '%b' "$1"
  printf '%s' "$v" | od -An -tx1 | tr -d ' \n'
}

@test "get-each and get-many: a CR or LF value prints one E record whose %b decoding equals get's text" {
  local f="$DA_HOME/e.toml" i
  printf '[project.a]\nsource_dir = "/a"\ndevdoc_dir = "x\\ny\\\\n"\n[project.b]\nsource_dir = "/b"\ndevdoc_dir = "p\\rq\\tr\\n"\n' > "$f"
  run --separate-stderr python3 "$TOML" get-each "$f" project source_dir devdoc_dir
  [ "$status" -eq 0 ] && [ -z "$stderr" ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "${#lines[@]}" -eq 4 ] || { printf '%s\n' "$output" | cat -A; false; }
  [ "${lines[0]}" = $'0\ta\t/a' ] && [ "${lines[2]}" = $'0\tb\t/b' ] || { printf '%s\n' "$output" | cat -A; false; }
  # the escaped text, byte for byte (\ doubled; LF, CR, TAB as \n \r \t)
  [ "${lines[1]}" = $'E\ta\tx\\ny\\\\n' ] && [ "${lines[3]}" = $'E\tb\tp\\rq\\tr\\n' ] \
    || { printf '%s\n' "$output" | cat -A; false; }
  [ "$(_hex_dec "${lines[1]#E$'\t'a$'\t'}")" = "$(_hex_get "$f" project.a.devdoc_dir)" ]
  [ "$(_hex_dec "${lines[3]#E$'\t'b$'\t'}")" = "$(_hex_get "$f" project.b.devdoc_dir)" ]
  run --separate-stderr python3 "$TOML" get-many "$f" project.a.devdoc_dir project.b.source_dir project.b.devdoc_dir
  [ "$status" -eq 0 ] && [ -z "$stderr" ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = $'E\tproject.a.devdoc_dir\tx\\ny\\\\n\n0\tproject.b.source_dir\t/b\nE\tproject.b.devdoc_dir\tp\\rq\\tr\\n' ] \
    || { printf '%s\n' "$output" | cat -A; false; }
  # the same values under keys not asked for change nothing
  run --separate-stderr python3 "$TOML" get-each "$f" project source_dir
  [ "$status" -eq 0 ] && [ "$output" = $'0\ta\t/a\n0\tb\t/b' ] || { echo "rc=$status out=$output"; false; }
  run --separate-stderr python3 "$TOML" get-many "$f" project.a.source_dir
  [ "$status" -eq 0 ] && [ "$output" = $'0\tproject.a.source_dir\t/a' ] || { echo "rc=$status out=$output"; false; }
  # a NUL beside a CR/LF cannot round-trip through %b (it ends the value): still rc 3
  printf '[project.a]\nsource_dir = "a\\u0000\\nb"\n' > "$f"
  for i in get-each get-many; do
    if [ "$i" = get-each ]; then
      run --separate-stderr python3 "$TOML" get-each "$f" project source_dir
    else
      run --separate-stderr python3 "$TOML" get-many "$f" project.a.source_dir
    fi
    [ "$status" -eq 3 ] && [ -z "$output" ] || { echo "$i rc=$status out=$output"; false; }
  done
}

# _SPECIALS: one value per class the dump and the readers must carry exactly.
# Backslashes sit in a TOML literal string; the bytes are checked in the test.
_SPECIALS='[s]
lf = "a\nb"
cr_in = "a\rb"
tab = "a\tb"
quotes = "say \"hi\" and '"'"'x'"'"'"
cmdsub = "$(touch pwned) `id` ${HOME}"
backslashes = '"'"'C:\a\\b\x41\c\0'"'"'
nonascii = "ünï ß"
nl_only = "\n"
trailing_lf = "abc\n"
cr_tail = "abc\r"
crlf_tail = "abc\r\n"
nul = "a\u0000b"
nul_lf = "a\u0000\nb"
ctl = "a\u001fb\u007fc"
ctl_lf = "a\u001b\nb\u007f"
"dot.key" = "x"
"" = "empty-key"
aot = [{a = 1}]
int = 5
bool = true
float = 1.5
dt = 1979-05-27T07:32:00Z
arr = ["a", "b"]
[s.nested.deep]
k = "v"
["top.dot"]
k = "hidden"
[[aot2]]
x = 1'

# _dump_check <file> <absent-probe>... -- <dotted>...: dump's value records
# name exactly <dotted>..., in that order, and each equals get: 0 and E carry
# get's text (E iff it holds CR or LF; E decoded by %b), R iff get exits 1 with
# stderr or its text holds NUL. Each absent probe exits get 1 silently and has
# no record. Leaves dump's stdout in $BATS_TEST_TMPDIR/dump.out.
_dump_check() {
  local f="$1" line code rest d k got want rc n=0 nul crlf
  local -a absent=() want_keys=() keys=() recs=()
  shift
  while [ "$1" != -- ]; do absent+=("$1"); shift; done
  shift
  want_keys=("$@")
  python3 "$TOML" dump "$f" > "$BATS_TEST_TMPDIR/dump.out" 2> "$BATS_TEST_TMPDIR/dump.err" \
    || { echo "dump rc=$?"; cat "$BATS_TEST_TMPDIR/dump.err"; return 1; }
  [ ! -s "$BATS_TEST_TMPDIR/dump.err" ] || { cat "$BATS_TEST_TMPDIR/dump.err"; return 1; }
  while IFS= read -r line; do
    [ "${line%%$'\t'*}" != T ] || continue
    recs+=("$line")
    rest="${line#*$'\t'}"
    keys+=("${rest%%$'\t'*}")
  done < "$BATS_TEST_TMPDIR/dump.out"
  [ "${#keys[@]}" -eq "${#want_keys[@]}" ] && [ "${keys[*]}" = "${want_keys[*]}" ] \
    || { echo "keys: ${keys[*]}"; echo "want: ${want_keys[*]}"; return 1; }
  for line in "${recs[@]}"; do
    code="${line%%$'\t'*}" rest="${line#*$'\t'}"
    k="${rest%%$'\t'*}" d="${rest#*$'\t'}"
    rc=0; want="$(_hex_get "$f" "$k")" || rc=$?
    nul="$(tr -cd '\000' < "$BATS_TEST_TMPDIR/get.out" | wc -c)"
    crlf="$(head -c -1 "$BATS_TEST_TMPDIR/get.out" | tr -cd '\r\n' | wc -c)"
    case "$code" in
      0) [ "$rc" -eq 0 ] && [ "$nul" -eq 0 ] && [ "$crlf" -eq 0 ] \
           || { echo "$k: 0 record, get rc=$rc nul=$nul crlf=$crlf"; return 1; }
         got="$(printf '%s' "$d" | od -An -tx1 | tr -d ' \n')" ;;
      E) [ "$rc" -eq 0 ] && [ "$nul" -eq 0 ] && [ "$crlf" -gt 0 ] \
           || { echo "$k: E record, get rc=$rc nul=$nul crlf=$crlf"; return 1; }
         got="$(_hex_dec "$d")" ;;
      R) [ "$rest" = "$k" ] || { echo "$k: R record carries a value: $line"; return 1; }
         if [ "$nul" -eq 0 ]; then
           rc=0; python3 "$TOML" get "$f" "$k" > /dev/null 2> "$BATS_TEST_TMPDIR/get.err" || rc=$?
           [ "$rc" -eq 1 ] && [ -s "$BATS_TEST_TMPDIR/get.err" ] || { echo "$k: R record, get rc=$rc"; return 1; }
         else
           [ "$rc" -eq 0 ] || { echo "$k: NUL R record, get rc=$rc"; return 1; }
         fi
         n=$((n + 1)); continue ;;
      *) echo "bad record: $line"; return 1 ;;
    esac
    [ "$got" = "$want" ] || { echo "$k: got $got want $want"; return 1; }
    n=$((n + 1))
  done
  [ "$n" -eq "${#want_keys[@]}" ] || { echo "checked $n of ${#want_keys[@]}"; return 1; }
  for k in "${absent[@]}"; do
    rc=0; python3 "$TOML" get "$f" "$k" > /dev/null 2> "$BATS_TEST_TMPDIR/get.err" || rc=$?
    [ "$rc" -eq 1 ] && [ ! -s "$BATS_TEST_TMPDIR/get.err" ] || { echo "probe $k: get rc=$rc"; return 1; }
    for line in "${keys[@]}"; do [ "$line" != "$k" ] || { echo "probe $k has a record"; return 1; }; done
  done
}

@test "dump: every walkable key's record equals get's rc and text" {
  local f="$DA_HOME/d.toml"
  printf '%s\n' "$_SPECIALS" > "$f"
  # the literal string's backslashes reached the file as written
  grep -qF "backslashes = 'C:\\a\\\\b\\x41\\c\\0'" "$f" || { grep backslashes "$f" | od -c; false; }
  _dump_check "$f" nope s.nope s.dot.key s.dot top top.dot top.dot.k s.lf.x aot2.x -- \
    s s.lf s.cr_in s.tab s.quotes s.cmdsub s.backslashes s.nonascii s.nl_only s.trailing_lf \
    s.cr_tail s.crlf_tail s.nul s.nul_lf s.ctl s.ctl_lf s. s.aot s.int s.bool s.float s.dt s.arr \
    s.nested s.nested.deep s.nested.deep.k aot2
  # the classes the comparison covered, by code
  [ "$(grep -c $'^E\t' "$BATS_TEST_TMPDIR/dump.out")" -eq 7 ]
  [ "$(grep -c $'^R\t' "$BATS_TEST_TMPDIR/dump.out")" -eq 7 ]
  [ "$(grep -c $'^0\t' "$BATS_TEST_TMPDIR/dump.out")" -eq 13 ]
  printf '%s\n' "$_VARIETY" > "$f"
  _dump_check "$f" project.q.source_dir.a project.p.paths.y -- \
    project project.s project.s.source_dir project.s.devdoc_dir project.e project.e.source_dir \
    project.i project.i.source_dir project.i.devdoc_dir project.t project.t.source_dir \
    project.l project.l.source_dir project.u project.u.source_dir project.w project.w.source_dir \
    project.q project.q.source_dir project.x project.x.source_dir project.x.source_dir.a \
    project.p project.p.paths project.p.paths.x
}

@test "dump: T records equal list-tables' lines in order" {
  local f="$DA_HOME/d.toml"
  printf '%s\n' "$_SPECIALS" > "$f"
  python3 "$TOML" dump "$f" | sed -n $'s/^T\t//p' > "$BATS_TEST_TMPDIR/t.out"
  python3 "$TOML" list-tables "$f" > "$BATS_TEST_TMPDIR/t.ref"
  cmp "$BATS_TEST_TMPDIR/t.out" "$BATS_TEST_TMPDIR/t.ref" \
    || { cat "$BATS_TEST_TMPDIR/t.out"; echo ---; cat "$BATS_TEST_TMPDIR/t.ref"; false; }
  [ "$(grep -c . "$BATS_TEST_TMPDIR/t.ref")" -eq 4 ]   # s, s.nested, s.nested.deep, top.dot
  # every T record precedes every value record
  python3 "$TOML" dump "$f" | cut -c1 | uniq | tr -d '\n' | grep -qx 'T[0ER]*'
}

@test "dump: an LF value that imitates another record yields one E record and no record for the imitated key" {
  local f="$DA_HOME/d.toml"
  printf '[project.p1]\nnote = "x\\n0\\tproject.p1.evil\\tboom"\n' > "$f"
  run --separate-stderr python3 "$TOML" dump "$f"
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = $'T\tproject\nT\tproject.p1\nR\tproject\nR\tproject.p1\nE\tproject.p1.note\tx\\n0\\tproject.p1.evil\\tboom' ] \
    || { printf '%s\n' "$output" | cat -A; false; }
  [[ "$output" != *$'\n0\tproject.p1.evil'* ]]
}

@test "dump: exit 2 with get's stderr line on a missing or unparseable file; exit 3 on a table path or key holding LF; nothing on stdout" {
  local f="$DA_HOME/d.toml" bad want
  printf 'x = [\n' > "$f"
  run --separate-stderr python3 "$TOML" dump "$f"
  want="$(python3 "$TOML" get "$f" x 2>&1 >/dev/null)" || true   # get's rc 2 line
  [ "$status" -eq 2 ] && [ -z "$output" ] && [ -n "$want" ] && [ "$stderr" = "$want" ] \
    || { echo "rc=$status out=$output stderr=$stderr want=$want"; false; }
  run --separate-stderr python3 "$TOML" dump "$DA_HOME/absent.toml"
  want="$(python3 "$TOML" get "$DA_HOME/absent.toml" x 2>&1 >/dev/null)" || true
  [ "$status" -eq 2 ] && [ -z "$output" ] && [ -n "$want" ] && [ "$stderr" = "$want" ] \
    || { echo "rc=$status out=$output stderr=$stderr want=$want"; false; }
  printf 'k = 1\n' > "$f"
  run --separate-stderr python3 "$TOML" dump "$f" extra
  [ "$status" -eq 2 ] && [ -z "$output" ] && [[ "$stderr" == *"usage: _toml.py dump <file>"* ]] \
    || { echo "rc=$status out=$output stderr=$stderr"; false; }
  # rc 3: a table path or a walkable key holding TAB, CR, LF or NUL
  for bad in '[project."a\\nb"]\nk = 1' '[project."a\\tb"]\nk = 1' '["a\\rb"]\nk = 1' \
             '[t]\n"a\\nb" = 1' '[t]\n"a\\tb" = 1' '"a\\rb" = 1' '[t]\n"a\\u0000b" = 1' \
             '[t]\nok = 1\n[t."x\\ny".z]\nk = 1'; do
    # shellcheck disable=SC2059  # $bad is a printf format on purpose
    printf "ok = 1\n$bad\n" > "$f"
    run --separate-stderr python3 "$TOML" dump "$f"
    [ "$status" -eq 3 ] && [ -z "$output" ] && [[ "$stderr" == *"cannot be printed on one line"* ]] \
      || { echo "[$bad] rc=$status out=$output stderr=$stderr"; false; }
  done
  # a key holding "." is not walkable: no record and no refusal, even when it holds LF
  printf '[t]\n"a.b\\nc" = 1\n' > "$f"
  run --separate-stderr python3 "$TOML" dump "$f"
  [ "$status" -eq 0 ] && [ "$output" = $'T\tt\nR\tt' ] || { echo "rc=$status out=$output"; false; }
}

# _lk_rec <file> <table>: the record list-keys-many must print for that pair,
# from list-keys itself: 0 then <TAB><key> per key on rc 0, else the rc.
_lk_rec() {
  local rc=0 out k rec
  out="$(python3 "$TOML" list-keys "$1" "$2" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then printf '%s\n' "$rc"; return 0; fi
  rec=0
  if [ -n "$out" ]; then
    while IFS= read -r k; do rec+=$'\t'"$k"; done <<< "$out"
  fi
  printf '%s\n' "$rec"
}

@test "list-keys-many: every record equals list-keys' rc and stdout" {
  local f="$DA_HOME/c.toml" g="$DA_HOME/s.toml" bad="$DA_HOME/bad.toml" dir="$DA_HOME/adir" \
        miss="$DA_HOME/missing.toml" link="$DA_HOME/dangling.toml" t
  printf 'top = 1\n[project.a.step_models]\nthinking = "fable"\ndefault = [{a = 1}]\n[project.a.step_models.checking]\nx = "y"\n[project.b.step_models]\n[project.c]\nstep_models = "fable"\n' > "$f"
  printf '[parked]\nIssue-1 = true\nIssue-2 = true\n' > "$g"
  printf 'not = toml = [\n' > "$bad"
  mkdir -p "$dir"
  ln -s "$DA_HOME/nowhere.toml" "$link" 2>/dev/null || true
  local tables=(project.a.step_models project.b.step_models project.c.step_models
                project.d.step_models project.a.step_models.checking project.a.step_models.thinking "")
  local args=("$f" "${tables[@]}" --file "$g" parked parked.x --file "$miss" parked
              --file "$bad" parked --file "$dir" parked --file "$f" project.a.step_models)
  [ -L "$link" ] && args+=(--file "$link" parked)
  run --separate-stderr python3 "$TOML" list-keys-many "${args[@]}"
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  [ -z "$stderr" ] || { echo "stderr=$stderr"; false; }
  printf '%s\n' "$output" > "$BATS_TEST_TMPDIR/many"
  {
    for t in "${tables[@]}"; do _lk_rec "$f" "$t"; done
    _lk_rec "$g" parked; _lk_rec "$g" parked.x
    _lk_rec "$miss" parked; _lk_rec "$bad" parked; _lk_rec "$dir" parked
    _lk_rec "$f" project.a.step_models
    if [ -L "$link" ]; then _lk_rec "$link" parked; fi
  } > "$BATS_TEST_TMPDIR/ref"
  cmp "$BATS_TEST_TMPDIR/many" "$BATS_TEST_TMPDIR/ref" \
    || { cat -A "$BATS_TEST_TMPDIR/many"; echo ---; cat -A "$BATS_TEST_TMPDIR/ref"; false; }
  # the codes the reference produced, so the comparison covered each of them
  [ "$(sed -n 1p "$BATS_TEST_TMPDIR/ref")" = $'0\tthinking\tdefault' ]
  [ "$(sed -n 2p "$BATS_TEST_TMPDIR/ref")" = 0 ]
  [ "$(sed -n 3p "$BATS_TEST_TMPDIR/ref")" = 3 ]
  [ "$(sed -n 4p "$BATS_TEST_TMPDIR/ref")" = 1 ]
  [ "$(sed -n 5p "$BATS_TEST_TMPDIR/ref")" = $'0\tx' ]
  [ "$(sed -n 7p "$BATS_TEST_TMPDIR/ref")" = $'0\ttop' ]
  [ "$(sed -n 8p "$BATS_TEST_TMPDIR/ref")" = $'0\tIssue-1\tIssue-2' ]
  [ "$(sed -n 10,12p "$BATS_TEST_TMPDIR/ref" | tr '\n' ' ')" = "2 2 2 " ]
}

@test "list-keys-many: usage and unframeable keys" {
  local f="$DA_HOME/c.toml"
  printf '[t]\na = 1\n' > "$f"
  local bad
  for bad in "" "--file" "--file $f" "t --file" "t --file $f" "t --bogus" "--x t"; do
    # shellcheck disable=SC2086  # word-split on purpose
    run --separate-stderr python3 "$TOML" list-keys-many "$f" $bad
    [ "$status" -eq 2 ] && [ -z "$output" ] || { echo "[$bad] rc=$status out=$output"; false; }
  done
  # a file named in two groups is allowed
  run --separate-stderr python3 "$TOML" list-keys-many "$f" t --file "$f" t
  [ "$status" -eq 0 ] && [ "$output" = $'0\ta\n0\ta' ] || { echo "rc=$status out=$output"; false; }
  # a key holding TAB, CR or LF cannot be framed: rc 3, nothing on stdout
  printf '[t]\na = 1\n"b\\tc" = 2\n' > "$f"
  run --separate-stderr python3 "$TOML" list-keys-many "$f" t
  [ "$status" -eq 3 ] && [ -z "$output" ] || { echo "tab rc=$status out=$output"; false; }
  printf '[t]\n"b\\nc" = 2\n[u]\nz = 1\n' > "$f"
  run --separate-stderr python3 "$TOML" list-keys-many "$f" u t
  [ "$status" -eq 3 ] && [ -z "$output" ] || { echo "lf rc=$status out=$output"; false; }
  printf '[t]\n"b\\rc" = 2\n' > "$f"
  run --separate-stderr python3 "$TOML" list-keys-many "$f" t
  [ "$status" -eq 3 ] && [ -z "$output" ] || { echo "cr rc=$status out=$output"; false; }
}
