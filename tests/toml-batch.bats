#!/usr/bin/env bats
# #1046: _toml.py's batched reads for one-start config paths: get-each with
# several keys (name-major records; one key stays byte-identical to #664) and
# list-keys-many (one record per (file, table), each equal to list-keys' rc and
# keys).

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

@test "get-each: a CR/LF value under any key refuses the whole call (rc 3)" {
  local f="$DA_HOME/e.toml"
  printf '[project.a]\nsource_dir = "/a"\ndevdoc_dir = "/d"\n[project.b]\nsource_dir = "/b"\ndevdoc_dir = "x\\ny"\n' > "$f"
  run --separate-stderr python3 "$TOML" get-each "$f" project source_dir devdoc_dir
  [ "$status" -eq 3 ] && [ -z "$output" ] || { echo "rc=$status out=$output"; false; }
  printf '[project.a]\nsource_dir = "/a"\ndevdoc_dir = "x\\ry"\n' > "$f"
  run --separate-stderr python3 "$TOML" get-each "$f" project source_dir devdoc_dir
  [ "$status" -eq 3 ] && [ -z "$output" ] || { echo "rc=$status out=$output"; false; }
  # the same value under a key not asked for is no refusal
  run --separate-stderr python3 "$TOML" get-each "$f" project source_dir
  [ "$status" -eq 0 ] && [ "$output" = $'0\ta\t/a' ]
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
