#!/usr/bin/env bats
# bats file_tags=gitbash
# #1199: the run-wide config prime's platform legs, run under Git Bash too
# (the value-class table is config-run-prime-equiv.bats, Linux only). Git Bash's
# $( … ) strips a CR before a trailing LF and Linux keeps it, so a value whose
# text ends in CR is read per key, never answered from the memo; every other E
# value is decoded with printf %b and must equal the unprimed read here. A write
# from any shell or process is read back (the memo's staleness check).
# Test names stay ASCII (register Issue-1234: an empty-locale Git Bash shell
# skips non-ASCII names).

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
. "$BATS_TEST_DIRNAME/lib/python3-spawn-log.bash"

setup() {
  setup_tmp_devagent_home
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  LIBS="source '$PLUGIN_ROOT/scripts/lib/paths.sh'; source '$PLUGIN_ROOT/scripts/lib/io.sh'; source '$PLUGIN_ROOT/scripts/lib/config.sh'"
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  LOG="$BATS_TEST_TMPDIR/py.log"
}

teardown() { teardown_tmp_devagent_home; }

# _cap <primed|plain> <field>: config_get_project_field p1 <field> as $( … )
# captures it on this platform, as hex, then the CR count of that capture (CRs
# counted with tr, never grep: register Issue-923), then the read's python3 starts.
_cap() {
  env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS
    [ '$1' = plain ] || config_is_project p1 >/dev/null
    : > '$LOG'
    v=\"\$(config_get_project_field p1 '$2')\"
    printf '%s' \"\$v\" | od -An -tx1 | tr -d ' \n'; echo
    printf '%s' \"\$v\" | tr -cd '\r' | wc -c
    grep -c '^py' '$LOG' || true"
}

@test "run prime: a CR-tail value reads per key and equals config_get as captured on this platform" {
  printf '[project.p1]\ncrt = "abc\\r"\ncrlf = "abc\\r\\n"\ncrcr = "a\\r\\r\\n"\n' > "$DA_HOME/config.toml"
  local f plain primed
  for f in crt crlf crcr; do
    plain="$(_cap plain "$f")" primed="$(_cap primed "$f")"
    # same bytes and CR count; the primed read went per key: one start
    [ "$(sed -n 1,2p <<< "$primed")" = "$(sed -n 1,2p <<< "$plain")" ] || { echo "$f: primed=$primed plain=$plain"; false; }
    [ "$(sed -n 3p <<< "$primed")" -eq 1 ] || { echo "$f: primed starts: $primed"; false; }
  done
}

@test "run prime: E values decode to the unprimed read on this platform" {
  # LF inside, CR inside, trailing LFs, backslashes beside an LF, non-ASCII, a
  # C0 byte and DEL beside an LF: each a primed hit (no start), equal to the plain read
  printf '[project.p1]\nlf = "a\\nb"\ncr = "a\\rb"\ntl = "c\\n\\n"\nbs = "x\\\\n\\nC:\\\\y\\\\"\nuni = "\\u00fc\\nz"\nctl = "a\\u001b\\nb\\u007f"\n' \
    > "$DA_HOME/config.toml"
  grep -qF 'bs = "x\\n\nC:\\y\\"' "$DA_HOME/config.toml" || { od -c "$DA_HOME/config.toml"; false; }
  local f plain primed
  for f in lf cr tl bs uni ctl; do
    plain="$(_cap plain "$f")" primed="$(_cap primed "$f")"
    [ "$(sed -n 1,2p <<< "$primed")" = "$(sed -n 1,2p <<< "$plain")" ] || { echo "$f: primed=$primed plain=$plain"; false; }
    [ "$(sed -n 3p <<< "$primed")" -eq 0 ] || { echo "$f: primed starts: $primed"; false; }
  done
  # the decoded bytes, spot-checked against literals
  [ "$(_cap primed bs | sed -n 1p)" = 785c6e0a433a5c795c ]
  [ "$(_cap primed uni | sed -n 1p)" = c3bc0a7a ]
}

# #1199 redmr: the memo is safe only because each hit re-reads config.toml's
# text with $(<f), which this platform's bash implements differently (no fork
# on 5.3): writes from every kind of writer are read back here, under Git Bash
# too. The values carry no leading /, which MSYS would convert on its way to
# python3. (Moved from config-run-prime-equiv.bats, which is Linux only.)
@test "run prime: writes from this shell, a subshell, a child bash and a hand edit are read back in the parent" {
  local TOML="$PLUGIN_ROOT/scripts/lib/_toml.py"
  printf '[project.p1]\nsource_dir = "s0"\n' > "$DA_HOME/config.toml"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS
    c=\"\$DA_HOME/config.toml\"
    config_is_project p1; config_get_project_field p1 source_dir
    python3 '$TOML' set \"\$c\" project.p1.source_dir s1; config_get_project_field p1 source_dir
    ( python3 '$TOML' set \"\$c\" project.p1.source_dir s2 ); config_get_project_field p1 source_dir
    x=\"\$(python3 '$TOML' set \"\$c\" project.p1.source_dir s3)\"; config_get_project_field p1 source_dir
    bash -c \"python3 '$TOML' set '\$c' project.p1.source_dir s4\"; config_get_project_field p1 source_dir
    printf '[project.p2]\nsource_dir = \"hand\"\n' >> \"\$c\"
    config_get_project_field p2 source_dir; config_list_projects | tr '\n' ' '; echo
    config_is_project p2 && echo p2-known"
  [ "$status" -eq 0 ] && [ -z "$stderr" ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = $'s0\ns1\ns2\ns3\ns4\nhand\np1 p2 \np2-known' ] || { printf '%s\n' "$output"; false; }
}
