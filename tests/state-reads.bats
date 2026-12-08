#!/usr/bin/env bats
# #1199 (AC4): state_get reads per key, as before #1199, which caches config
# reads but not state reads. These pin what a state read gives back: the value
# `$( state_get … )` captures equals the text `_toml.py get` prints minus its
# trailing LFs (what $( … ) keeps), byte for byte, for every value class a
# tracker can put in a state file; rc 1 for an absent key or a table, rc 2 and a
# repair message for an unparseable file; and a value written from this shell,
# a $( … ) subshell or a child script is read back in the parent.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'

setup() {
  setup_tmp_devagent_home
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  LIBS="source '$PLUGIN_ROOT/scripts/lib/paths.sh'; source '$PLUGIN_ROOT/scripts/lib/io.sh'; source '$PLUGIN_ROOT/scripts/lib/config.sh'; source '$PLUGIN_ROOT/scripts/lib/state.sh'"
}

teardown() { teardown_tmp_devagent_home; }

# _hexget <project> <key>: rc, then $( state_get ) as hex, then stderr
_hexget() {
  run --separate-stderr bash -c "$LIBS
    v=\"\$(state_get '$1' '$2')\"; rc=\$?
    printf 'rc=%s hex=' \"\$rc\"; printf '%s' \"\$v\" | od -An -tx1 | tr -d ' \n'"
}

@test "state_get: present, missing, table, array, unparseable and LF, TAB, quotes and \$(...) values read back byte-identical" {
  # each value's bytes are hand-derived below; the file is written by printf
  printf '%s\n' 'active_issue = "Issue-1"' 'lf = "a\nb"' 'tab = "a\tb"' \
    'quotes = "say \"hi\" and '"'"'x'"'"'"' 'cmdsub = "$(touch pwned) `id`"' \
    'trailing = "x\n\n"' 'arr = ["a", "b"]' '[tbl]' 'k = 1' > "$DA_HOME/state/p.toml"
  local k want
  while IFS='|' read -r k want; do
    _hexget p "$k"
    [ "$output" = "$want" ] && [ -z "$stderr" ] || { echo "$k: got '$output' stderr '$stderr' want '$want'"; false; }
  done <<'EOF'
active_issue|rc=0 hex=49737375652d31
lf|rc=0 hex=610a62
tab|rc=0 hex=610962
quotes|rc=0 hex=736179202268692220616e6420277827
cmdsub|rc=0 hex=2428746f7563682070776e6564292060696460
trailing|rc=0 hex=78
arr|rc=0 hex=5b2261222c202262225d
missing|rc=1 hex=
tbl|rc=1 hex=
EOF
  # $(…) in a value stayed data: nothing ran
  [ ! -e pwned ] && [ ! -e "$DA_HOME/pwned" ]
  # no state file: rc 1, silent
  _hexget nostate active_issue
  [ "$output" = "rc=1 hex=" ] && [ -z "$stderr" ] || { echo "$output / $stderr"; false; }
  # unparseable: rc 2 and the repair message
  printf 'x = [\n' > "$DA_HOME/state/p.toml"
  _hexget p active_issue
  [ "$output" = "rc=2 hex=" ] || { echo "$output"; false; }
  [ "$stderr" = "state_get: state file for 'p' is unparseable and needs repair: $DA_HOME/state/p.toml" ] || { echo "$stderr"; false; }
}

@test "state_get: a write from this shell, a subshell and a child script is read back in the parent" {
  run --separate-stderr bash -c "$LIBS
    state_set p v 'one'; state_get p v
    x=\"\$(state_set p v \$'two\nlines')\"; state_get p v
    ( state_set p v 'three' ); state_get p v
    bash -c \"$LIBS; state_set p v 'four'\"; state_get p v"
  [ "$status" -eq 0 ] && [ -z "$stderr" ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = $'one\ntwo\nlines\nthree\nfour' ] || { printf '%s\n' "$output"; false; }
}
