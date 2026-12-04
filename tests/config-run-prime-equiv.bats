#!/usr/bin/env bats
# #1199: the run-wide config prime (config_prime_all in config.sh). config_is_project
# takes ONE `_toml.py dump` in its caller's shell; config_get,
# config_get_project_field and config_list_projects then answer from that memo
# while config.toml's text is unchanged, and read per key otherwise. Each test
# compares a primed run (config_is_project first) with an unprimed one: rc,
# stdout bytes and stderr, plus the primed read's own python3 starts (0 for a
# hit, 1 for a key that reads per key). The platform legs (a CR tail, the codec
# under Git Bash) live in config-run-prime.bats.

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
  TOML="$PLUGIN_ROOT/scripts/lib/_toml.py"
}

teardown() { teardown_tmp_devagent_home; }

# _VALUES: one key per value class under [project.p1]. Backslashes sit in a TOML
# literal string; the first test checks they reached the file.
_VALUES='"@" = "top-at"
"*" = "top-star"
[project.p1]
source_dir = "/src/p1"
devdoc_dir = "~/doc"
lf = "a\nb"
cr_in = "a\rb"
tab = "a\tb"
quotes = "say \"hi\" and '"'"'x'"'"'"
cmdsub = "$(touch pwned) `id` ${HOME}"
backslashes = '"'"'C:\a\\b\x41\c\0'"'"'
bs_lf = "x\\n\nC:\\y\\"
nonascii = "ünï ß"
nl_only = "\n"
trailing_lf = "abc\n\n"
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
"@" = "at"
"*" = "star"
[project.p1.tbl]
k = "v"
[project.p1.paths]
x = "~/px"
[project.p2]
source_dir = "/src/p2"'

# _drv <primed|plain> <get|field> <key>...: one fresh bash (spawn log first on
# PATH) that, when primed, calls config_is_project p1 first, then reads each key
# with config_get <key> or config_get_project_field p1 <key>, stdout and stderr
# to files, and prints one line per key:
#   <key> rc=<rc> out=<stdout hex> err=<stderr hex> spawns=<python3 starts of that read>
_drv() {
  cat > "$BATS_TEST_TMPDIR/drv.sh" <<EOF
$LIBS
T="$BATS_TEST_TMPDIR"
mode="\$1" reader="\$2"; shift 2
if [ "\$mode" = primed ]; then config_is_project p1 >/dev/null 2>&1 || true; fi
for k in "\$@"; do
  : > "$LOG"
  if [ "\$reader" = get ]; then config_get "\$k" > "\$T/o" 2> "\$T/e"; else config_get_project_field p1 "\$k" > "\$T/o" 2> "\$T/e"; fi
  rc=\$?
  printf '%s rc=%s out=%s err=%s spawns=%s\n' "\$k" "\$rc" "\$(od -An -tx1 < "\$T/o" | tr -d ' \n')" \\
    "\$(od -An -tx1 < "\$T/e" | tr -d ' \n')" "\$(grep -c '^py' "$LOG")"
done
EOF
  env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash "$BATS_TEST_TMPDIR/drv.sh" "$@"
}

# _equiv <get|field> <R-key list> -- <key>...: the primed and plain runs agree
# on rc, stdout and stderr for every key; each plain read starts 1 python3; each
# primed read starts 1 if its key is in the R list, else 0.
_equiv() {
  local reader="$1" r="$2" line k s want
  shift 3
  _drv plain "$reader" "$@" > "$BATS_TEST_TMPDIR/plain"
  _drv primed "$reader" "$@" > "$BATS_TEST_TMPDIR/primed"
  [ "$(wc -l < "$BATS_TEST_TMPDIR/primed")" -eq "$#" ] || { cat "$BATS_TEST_TMPDIR/primed"; return 1; }
  diff <(sed 's/ spawns=[0-9]*$//' "$BATS_TEST_TMPDIR/plain") <(sed 's/ spawns=[0-9]*$//' "$BATS_TEST_TMPDIR/primed") \
    || return 1
  ! grep -v ' spawns=1$' "$BATS_TEST_TMPDIR/plain" || { echo "a plain read did not start exactly one python3"; return 1; }
  while IFS= read -r line; do
    k="${line%% rc=*}" s="${line##* spawns=}" want=0
    case " $r " in *" [$k] "*) want=1 ;; esac
    [ "$s" -eq "$want" ] || { echo "primed $k: spawns=$s want $want"; return 1; }
  done < "$BATS_TEST_TMPDIR/primed"
}

@test "run prime: config_get and config_get_project_field equal the unprimed reads for every value class" {
  printf '%s\n' "$_VALUES" > "$DA_HOME/config.toml"
  grep -qF "backslashes = 'C:\\a\\\\b\\x41\\c\\0'" "$DA_HOME/config.toml" || { grep backslashes "$DA_HOME/config.toml" | od -c; false; }
  local p=project.p1
  _equiv get "[project] [$p] [$p.tbl] [$p.paths] [$p.nul] [$p.nul_lf] [$p.aot] [$p.cr_tail] [$p.crlf_tail] [] [@] [*]" -- \
    "$p.source_dir" "$p.devdoc_dir" "$p.lf" "$p.cr_in" "$p.tab" "$p.quotes" "$p.cmdsub" "$p.backslashes" \
    "$p.bs_lf" "$p.nonascii" "$p.nl_only" "$p.trailing_lf" "$p.cr_tail" "$p.crlf_tail" "$p.nul" "$p.nul_lf" \
    "$p.ctl" "$p.ctl_lf" "$p.dot.key" "$p." "$p.aot" "$p.int" "$p.bool" "$p.float" "$p.dt" "$p.arr" \
    "$p.tbl" "$p.tbl.k" "$p.paths.x" "$p.nope" project.nope.x nope "" project "$p" "$p.paths" \
    @ '*' "$p.@" "$p.*"
  # the classes the comparison covered: an absent key (rc 1, silent), a table
  # (rc 1 with get's line), an LF value, a NUL value
  grep -q "^$p.nope rc=1 out= err= " "$BATS_TEST_TMPDIR/primed"
  grep -q "^$p.tbl rc=1 out= err=5f746f6d6c" "$BATS_TEST_TMPDIR/primed"
  grep -q "^$p.lf rc=0 out=610a620a err= " "$BATS_TEST_TMPDIR/primed"
  grep -q "^$p.nul rc=0 out=6100620a err= " "$BATS_TEST_TMPDIR/primed"
  _equiv field "[tbl] [paths] [nul] [nul_lf] [aot] [cr_tail] [crlf_tail]" -- \
    source_dir devdoc_dir paths.x lf cr_in tab quotes cmdsub backslashes bs_lf nonascii nl_only trailing_lf \
    cr_tail crlf_tail nul nul_lf ctl ctl_lf dot.key aot int bool float dt arr tbl tbl.k paths nope @ '*'
  # a path field is tilde-expanded on the primed path too
  grep -q "^paths.x rc=0 out=$(printf '%s\n' "$HOME/px" | od -An -tx1 | tr -d ' \n') " "$BATS_TEST_TMPDIR/primed"
}

@test "run prime: primed reads start no python3; an R key starts exactly one get" {
  printf '[project.p1]\nsource_dir = "/s"\nlf = "a\\nb"\n[project.p1.tbl]\nk = 1\n' > "$DA_HOME/config.toml"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS
    config_is_project p1; echo \"is=\$?\"
    config_get_project_field p1 source_dir; config_get project.p1.lf; config_list_projects
    config_get project.p1.tbl || echo \"tbl=\$?\""
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = $'is=0\n/s\na\nb\np1\ntbl=1' ] || { printf '%s\n' "$output" | cat -A; false; }
  [ "$stderr" = "_toml: 'project.p1.tbl' is a table, not a value" ] || { echo "stderr=$stderr"; false; }
  # one dump, then one get: the table key's, which reads per key
  [ "$(awk -F'\t' '$1 == "py" {print $3 ":" $NF}' "$LOG" | tr '\n' ' ')" = "dump:$DA_HOME/config.toml get:project.p1.tbl " ] \
    || { cat "$LOG"; false; }
}

@test "run prime: a value imitating another key's line never answers that key" {
  printf '[project.p1]\nnote = "x\\n0\\tproject.p1.evil\\tboom\\nT\\tproject.ghost\\nR\\tproject.p1.source_dir"\nsource_dir = "/s"\n' \
    > "$DA_HOME/config.toml"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS
    config_is_project p1
    config_get project.p1.evil || echo \"evil=\$?\"
    config_get_project_field p1 evil || echo \"field=\$?\"
    config_list_projects
    config_get_project_field p1 source_dir
    config_get project.p1.note | od -An -c | tr -s ' '"
  [ "$status" -eq 0 ] && [ -z "$stderr" ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$(printf '%s\n' "$output" | sed -n 1,4p)" = $'evil=1\nfield=1\np1\n/s' ] || { printf '%s\n' "$output"; false; }
  # one dump and nothing else: every answer, the imitated ones included, came from the memo
  [ "$(grep -c '^py' "$LOG")" -eq 1 ] && grep -q $'\tdump\t' "$LOG" || { cat "$LOG"; false; }
}

@test "run prime: writes from this shell, a subshell, a child bash and a hand edit are read back in the parent" {
  printf '[project.p1]\nsource_dir = "/s0"\n' > "$DA_HOME/config.toml"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS
    c=\"\$DA_HOME/config.toml\"
    config_is_project p1; config_get_project_field p1 source_dir
    python3 '$TOML' set \"\$c\" project.p1.source_dir /s1; config_get_project_field p1 source_dir
    ( python3 '$TOML' set \"\$c\" project.p1.source_dir /s2 ); config_get_project_field p1 source_dir
    x=\"\$(python3 '$TOML' set \"\$c\" project.p1.source_dir /s3)\"; config_get_project_field p1 source_dir
    bash -c \"python3 '$TOML' set '\$c' project.p1.source_dir /s4\"; config_get_project_field p1 source_dir
    printf '[project.p2]\nsource_dir = \"/hand\"\n' >> \"\$c\"
    config_get_project_field p2 source_dir; config_list_projects | tr '\n' ' '; echo
    config_is_project p2 && echo p2-known"
  [ "$status" -eq 0 ] && [ -z "$stderr" ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = $'/s0\n/s1\n/s2\n/s3\n/s4\n/hand\np1 p2 \np2-known' ] || { printf '%s\n' "$output"; false; }
}

@test "run prime: an unparseable config gives config_is_project today's rc, stdout and stderr; the failed prime adds one start" {
  local body='config_is_project p1; echo "rc=$?"; config_list_projects; echo "list=$?"'
  printf 'x = [\n' > "$DA_HOME/config.toml"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS; config_prime_all() { :; }; $body"
  local ref_out="$output" ref_err="$stderr" ref_n
  ref_n="$(grep -c '^py' "$LOG")"
  : > "$LOG"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS; $body"
  [ "$output" = "$ref_out" ] && [ "$stderr" = "$ref_err" ] || { echo "out=$output err=$stderr ref=$ref_out/$ref_err"; false; }
  [[ "$output" == "rc=1"* ]] && [[ "$stderr" == "_toml: "* ]] || { echo "out=$output err=$stderr"; false; }
  [ "$(grep -c '^py' "$LOG")" -eq $((ref_n + 1)) ] && grep -q $'\tdump\t' "$LOG" || { cat "$LOG"; false; }
  # B5: a key dump cannot frame (TAB in a key) is silent too, and costs the same one start
  printf '[project.p1]\nsource_dir = "/s"\n"a\\tb" = 1\n' > "$DA_HOME/config.toml"
  : > "$LOG"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS; $body"
  [ "$output" = $'rc=0\np1\nlist=0' ] && [ -z "$stderr" ] || { echo "out=$output err=$stderr"; false; }
  [ "$(awk -F'\t' '$1 == "py" {print $3}' "$LOG" | tr '\n' ' ')" = "dump list-tables list-tables " ] || { cat "$LOG"; false; }
}

@test "run prime: ignored when exported or after DA_HOME or HOME changes; nothing stored under a relative or LF-bearing home; gone after config_prime_clear; unseen by a child bash" {
  printf '[project.p1]\nsource_dir = "/s"\n' > "$DA_HOME/config.toml"
  local n
  # _n <body>: the python3 starts <body> makes after a prime (the prime's own excluded)
  _n() {
    run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS
      config_is_project p1 >/dev/null; : > '$LOG'; $1"
    [ "$status" -eq 0 ] || { echo "rc=$status out=$output stderr=$stderr" >&2; return 1; }
    grep -c '^py' "$LOG" || true
  }
  n="$(_n 'config_get_project_field p1 source_dir >/dev/null')"; [ "$n" -eq 0 ] || { echo "hit: $n"; false; }
  n="$(_n 'export _CONFIG_PRIME_ALL_ID; config_get_project_field p1 source_dir >/dev/null')"; [ "$n" -eq 1 ] || { echo "exported: $n"; false; }
  n="$(_n 'HOME=/elsewhere; config_get project.p1.source_dir >/dev/null')"; [ "$n" -eq 1 ] || { echo "HOME: $n"; false; }
  n="$(_n 'DA_HOME="$DA_HOME/."; config_get project.p1.source_dir >/dev/null')"; [ "$n" -eq 1 ] || { echo "DA_HOME: $n"; false; }
  n="$(_n 'config_prime_clear; config_get project.p1.source_dir >/dev/null')"; [ "$n" -eq 1 ] || { echo "cleared: $n"; false; }
  n="$(_n 'bash -c "declare -p _CONFIG_PRIME_ALL_ID" >/dev/null 2>&1 && exit 7; true')"
  [ "$n" -eq 0 ] || { echo "child: $n"; false; }
  # under set -a (allexport) nothing is stored, so nothing can reach a child
  run --separate-stderr bash -c "set -a; $LIBS; config_is_project p1; bash -c 'declare -p _CONFIG_PRIME_ALL_ID' 2>/dev/null || echo unseen"
  [ "$output" = unseen ] || { echo "set -a: $output"; false; }
  # a relative or LF-bearing home stores nothing and starts no dump
  mkdir -p "$BATS_TEST_TMPDIR/rel/da"
  cp "$DA_HOME/config.toml" "$BATS_TEST_TMPDIR/rel/da/"
  : > "$LOG"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "cd '$BATS_TEST_TMPDIR/rel'; DA_HOME=da; $LIBS
    config_is_project p1; echo \"is=\$?\"; declare -p _CONFIG_PRIME_ALL_ID 2>/dev/null || echo none"
  [ "$output" = $'is=0\nnone' ] && ! grep -q $'\tdump\t' "$LOG" || { echo "relative: $output"; cat "$LOG"; false; }
  run --separate-stderr bash -c "HOME=\$'$HOME\n'; $LIBS; config_prime_all; declare -p _CONFIG_PRIME_ALL_ID 2>/dev/null || echo none"
  [ "$output" = none ] || { echo "LF home: $output"; false; }
}

@test "run prime: a #1046 window is never cleared, and the prime waits for it to close" {
  printf '[project.p1]\nsource_dir = "/s"\ndevdoc_dir = "/d"\n' > "$DA_HOME/config.toml"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS
    config_prime_keys p1 source_dir
    config_is_project p1; echo \"is=\$?\"
    declare -p _CONFIG_PRIME_ID >/dev/null 2>&1 && echo window-open
    declare -p _CONFIG_PRIME_ALL_ID >/dev/null 2>&1 || echo no-run-memo
    config_prime_clear; config_is_project p1 >/dev/null
    declare -p _CONFIG_PRIME_ALL_ID >/dev/null 2>&1 && echo run-memo"
  [ "$output" = $'is=0\nwindow-open\nno-run-memo\nrun-memo' ] || { echo "$output $stderr"; false; }
  [ "$(awk -F'\t' '$1 == "py" {print $3}' "$LOG" | tr '\n' ' ')" = "get-many list-tables dump " ] || { cat "$LOG"; false; }
}

@test "run prime: config_list_projects equals the unprimed names" {
  printf '["project.x"]\nsource_dir = "/phantom"\n[project.a]\nk = 1\n[project."b.c"]\nk = 1\n[project.""]\nk = 1\n[project.d.sub]\nk = 1\n[other.e]\nk = 1\n' \
    > "$DA_HOME/config.toml"
  run --separate-stderr bash -c "$LIBS; config_list_projects"
  local ref="$output"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS; config_is_project a; : > '$LOG'; config_list_projects"
  # the memo keeps the non-empty names (every caller skips an empty one)
  [ "$output" = "$(printf '%s\n' "$ref" | grep .)" ] || { echo "primed=$output ref=$ref"; false; }
  [ "$output" = $'x\na\nd' ] || { echo "$output"; false; }
  [ "$(grep -c '^py' "$LOG")" -eq 0 ] || { cat "$LOG"; false; }
}
