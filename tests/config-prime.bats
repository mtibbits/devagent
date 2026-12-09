#!/usr/bin/env bats
# #1046: config.sh's process-local prime memo. A prime makes one batched read
# (get-each, get-many or list-keys-many); config_get_project_field,
# config_list_projects and config_list_keys then answer from it, and fall to
# today's per-key read on any miss. The memo is never exported, keyed on
# DA_HOME and HOME, and a failed batch stores nothing.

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

# _edge: the #664 each: edge fixture, plus devdoc_dir and a dotted field.
_edge() {
  cat > "$DA_HOME/config.toml" <<'EOF'
["project.x"]
source_dir = "/phantom"

[project.abs]
source_dir = "/abs/path"
devdoc_dir = "~/doc"
[project.drive]
source_dir = "c:/src/drive"
[project.space]
source_dir = "/a b/c"
[project.uni]
source_dir = "/srv/ünï/ß"
[project.bs]
source_dir = 'C:\src\bs'
[project.tilde]
source_dir = "~"
[project.tildex]
source_dir = "~/x"
[project.tildeu]
source_dir = "~nosuchuser664/x"
[project.empty]
source_dir = ""
worktree_root = ""
[project.missing]
devdoc_dir = "/d"
[project.int]
source_dir = 5
[project.bool]
source_dir = true
[project.tv.source_dir]
a = 1
[project.q]
source_dir = [{a = 1}]
[project.share1]
source_dir = "/shared"
[project.share2]
source_dir = "/shared"
[project.subonly.permissions]
transition_issue = true
[project."a.b"]
source_dir = "/dotted"
[project.""]
source_dir = "/empty-name"
EOF
}

# _sh <body>: run <body> in a fresh bash with the libraries sourced and the
# spawn log first on PATH; the log is emptied first.
_sh() {
  : > "$LOG"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS; $1"
}

# _spawns [verb]: the spawn log's line count (of that _toml.py verb).
_spawns() {
  if [ -z "${1:-}" ]; then grep -c '^py' "$LOG"; else awk -F'\t' -v v="$1" '$1 == "py" && $3 == v' "$LOG" | grep -c .; fi
}

# The dump both sides print: rc and bytes of every field of every listed name.
_DUMP='while IFS= read -r p; do
  [ -n "$p" ] || continue
  for f in source_dir devdoc_dir worktree_root permissions.transition_issue; do
    rc=0; v="$(config_get_project_field "$p" "$f" 2>/dev/null)" || rc=$?
    printf "%s\t%s\t%s\t[%s]\n" "$p" "$f" "$rc" "$v"
  done
done < <(config_list_projects)'

@test "prime_each: K fields of N projects cost one get-each; later reads spawn nothing and equal the unprimed reads (rc, bytes)" {
  _edge
  _sh "$_DUMP"
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  local ref="$output"
  _sh "config_prime_each source_dir devdoc_dir worktree_root permissions.transition_issue; $_DUMP"
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$output" = "$ref" ] || { diff <(echo "$ref") <(echo "$output"); false; }
  [ "$(_spawns)" -eq 1 ] && [ "$(_spawns get-each)" -eq 1 ] || { cat "$LOG"; false; }
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 72 ]
  printf '%s\n' "$output" | grep -Fqx $'tildex\tsource_dir\t0\t['"$HOME"'/x]'
  printf '%s\n' "$output" | grep -Fqx $'abs\tdevdoc_dir\t0\t['"$HOME"'/doc]'
  printf '%s\n' "$output" | grep -Fqx $'tv\tsource_dir\t1\t[]'
  printf '%s\n' "$output" | grep -Fqx $'q\tsource_dir\t1\t[]'
  printf '%s\n' "$output" | grep -Fqx $'subonly\tpermissions.transition_issue\t0\t[true]'
}

@test "prime_each: config_list_projects equals the unprimed non-empty names" {
  _edge
  _sh 'config_list_projects'
  local ref
  ref="$(printf '%s\n' "$output" | grep -v '^$')"
  _sh 'config_prime_each source_dir; config_list_projects'
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$output" = "$ref" ] || { diff <(echo "$ref") <(echo "$output"); false; }
  [ -z "$stderr" ] || { echo "stderr=$stderr"; false; }
  [ "$(_spawns)" -eq 1 ] && [ "$(_spawns get-each)" -eq 1 ] || { cat "$LOG"; false; }
  [ "${lines[0]}" = x ]
}

@test "prime_keys: one get-many; rc 0 and rc 1 hits; a path field is tilde-expanded" {
  printf '[project.p]\nsource_dir = "~/x"\nfork_only = true\n[project.p.permissions]\ntransition_issue = true\n[project.p.github_labels.on_ship]\nx = 1\n' > "$DA_HOME/config.toml"
  _sh 'config_prime_keys p source_dir fork_only permissions.transition_issue issue_workflow.on_ship github_labels.on_ship
       for f in source_dir fork_only permissions.transition_issue issue_workflow.on_ship github_labels.on_ship; do
         rc=0; v="$(config_get_project_field p "$f")" || rc=$?; printf "%s %s [%s]\n" "$f" "$rc" "$v"
       done'
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$output" = "source_dir 0 [$HOME/x]
fork_only 0 [true]
permissions.transition_issue 0 [true]
issue_workflow.on_ship 1 []
github_labels.on_ship 1 []" ] || { echo "$output"; false; }
  [ "$(_spawns)" -eq 1 ] && [ "$(_spawns get-many)" -eq 1 ] || { cat "$LOG"; false; }
  # a hit prints nothing on stderr (an unprimed read of the table says so)
  [ -z "$stderr" ] || { echo "stderr=$stderr"; false; }
}

@test "prime: an unprimed key reads through with one get" {
  printf '[project.p]\nsource_dir = "/s"\ndevdoc_dir = "~/d"\n[project.o]\nsource_dir = "/o"\n' > "$DA_HOME/config.toml"
  _sh 'config_prime_keys p source_dir
       config_get_project_field p source_dir; config_get_project_field p devdoc_dir; config_get_project_field o source_dir'
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$output" = "/s
$HOME/d
/o" ] || { echo "$output"; false; }
  [ "$(_spawns get-many)" -eq 1 ] && [ "$(_spawns get)" -eq 2 ] && [ "$(_spawns)" -eq 3 ] || { cat "$LOG"; false; }
}

@test "prime: a CR-tail value is not stored and reads per key, an LF value hits, no warning; a batch that fails (a shim exiting 3) stores nothing; every read equals the unprimed read, CONFIG_MANY_* untouched" {
  _edge
  # #1199: the LF value rides get-each's E record and is stored; the CR-tail
  # value (its text ends in CR, which $( … ) captures by platform) is not
  printf '[project.lf]\nsource_dir = "a\\nb"\n[project.crt]\nsource_dir = "c\\r"\n' >> "$DA_HOME/config.toml"
  _sh "$_DUMP"
  local ref="$output"
  _sh "config_prime_each source_dir devdoc_dir worktree_root permissions.transition_issue; $_DUMP"
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$output" = "$ref" ] || { diff <(echo "$ref") <(echo "$output"); false; }
  [ -z "$stderr" ] || { echo "stderr=$stderr"; false; }
  [ "$(_spawns get-each)" -eq 1 ] && [ "$(_spawns get)" -eq 1 ] && [ "$(_spawns)" -eq 2 ] || { cat "$LOG"; false; }
  [ "$(awk -F'\t' '$1 == "py" && $3 == "get" {print $NF}' "$LOG")" = project.crt.source_dir ] || { cat "$LOG"; false; }
  # config_prime_keys likewise: the LF field hits, the CR-tail field reads per key
  _sh 'config_get_project_field lf source_dir; config_get_project_field crt source_dir
       config_get_project_field crt devdoc_dir || echo rc=$?'
  ref="$output"
  _sh 'config_prime_keys lf source_dir; config_get_project_field lf source_dir
       config_prime_keys crt source_dir devdoc_dir; config_get_project_field crt source_dir
       config_get_project_field crt devdoc_dir || echo rc=$?'
  [ "$status" -eq 0 ] && [ -z "$stderr" ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = "$ref" ] || { printf '%s\n' "$output" "---" "$ref" | od -c; false; }
  [[ "$output" == $'a\nb\nc'* ]] && [[ "$output" == *$'\nrc=1' ]] || { printf '%s\n' "$output" | od -c; false; }
  [ "$(_spawns get-many)" -eq 2 ] && [ "$(_spawns get)" -eq 1 ] && [ "$(_spawns)" -eq 3 ] || { cat "$LOG"; false; }
  # a python3 that exits 3 for every batch verb
  _edge
  local real
  real="$(command -v python3)"
  mkdir -p "$BATS_TEST_TMPDIR/fail"
  printf '#!/usr/bin/env bash\ncase "${2:-}" in get-each|get-many|list-keys-many) exit 3 ;; esac\nexec %q "$@"\n' "$real" \
    > "$BATS_TEST_TMPDIR/fail/python3"
  chmod +x "$BATS_TEST_TMPDIR/fail/python3"
  _sh "$_DUMP"
  ref="$output"
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/fail:$PATH" bash -c "$LIBS
    declare -A CONFIG_MANY_RCS=([k]=0) CONFIG_MANY_VALUES=([k]=v)
    config_prime_each source_dir devdoc_dir worktree_root permissions.transition_issue
    config_prime_keys abs source_dir devdoc_dir
    config_prime_list_keys \"\$DA_HOME/config.toml\" project.abs
    $_DUMP
    declare -p CONFIG_MANY_RCS CONFIG_MANY_VALUES"
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$output" = "$ref
declare -A CONFIG_MANY_RCS=([k]=\"0\" )
declare -A CONFIG_MANY_VALUES=([k]=\"v\" )" ] || { echo "$output"; false; }
  [ "$stderr" = "bash: WARNING: config_prime_each: get-each failed (rc 3); reading per key
bash: WARNING: config_prime_keys: get-many failed (rc 3); reading per key
bash: WARNING: config_prime_list_keys: list-keys-many failed (rc 3); reading per key" ] || { echo "stderr=$stderr"; false; }
}

@test "prime: unprimed readers under bash -euo pipefail equal today's" {
  printf '[project.p]\nsource_dir = "~/s"\n[project.p.step_models]\nthinking = "fable"\n' > "$DA_HOME/config.toml"
  run --separate-stderr bash -c "set -euo pipefail; $LIBS
    config_get_project_field p source_dir
    rc=0; config_get_project_field p devdoc_dir || rc=\$?; echo \"rc=\$rc\"
    config_list_projects
    config_list_keys \"\$DA_HOME/config.toml\" project.p.step_models
    rc=0; config_list_keys \"\$DA_HOME/config.toml\" project.p.nope || rc=\$?; echo \"rc=\$rc\""
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr"; false; }
  [ "$output" = "$HOME/s
rc=1
p
thinking
rc=1" ] || { echo "$output"; false; }
}

@test "prime: nothing to read starts nothing" {
  printf '[project.p]\nsource_dir = "/s"\n' > "$DA_HOME/config.toml"
  _sh 'config_prime_each; config_prime_keys p; config_prime_keys "" source_dir
       config_prime_list_keys; config_prime_list_keys "$DA_HOME/config.toml"; echo done'
  [ "$status" -eq 0 ] && [ "$output" = "done" ] && [ -z "$stderr" ] || { echo "rc=$status out=$output err=$stderr"; false; }
  [ "$(_spawns)" -eq 0 ] || { cat "$LOG"; false; }
}

@test "prime: ignored when exported, after DA_HOME or HOME changes, under a relative home; gone after config_prime_clear; unseen by a child bash" {
  printf '[project.p]\nsource_dir = "/s1"\n' > "$DA_HOME/config.toml"
  local da2="$BATS_TEST_TMPDIR/da2"
  mkdir -p "$da2"
  printf '[project.p]\nsource_dir = "/s2"\n' > "$da2/config.toml"
  # each leg: prime (1 get-each), change one thing, read (1 get)
  local leg
  for leg in 'export _CONFIG_PRIME_ID' "DA_HOME='$da2'" "HOME='$BATS_TEST_TMPDIR/h2'" 'config_prime_clear' \
             "bash -c \"$LIBS; config_get_project_field p source_dir\" >/dev/null; exit 0"; do
    _sh "config_prime_each source_dir; $leg; config_get_project_field p source_dir"
    [ "$status" -eq 0 ] || { echo "[$leg] rc=$status err=$stderr"; false; }
    [ "$(_spawns get-each)" -eq 1 ] && [ "$(_spawns get)" -eq 1 ] || { echo "[$leg]"; cat "$LOG"; false; }
  done
  _sh "DA_HOME='$da2'; config_prime_each source_dir; DA_HOME='$DA_HOME'; config_get_project_field p source_dir"
  [ "$output" = /s1 ] || { echo "$output"; false; }
  # a relative home stores nothing, and starts nothing for it
  _sh "cd '$BATS_TEST_TMPDIR'; DA_HOME=da2; config_prime_each source_dir; config_get_project_field p source_dir"
  [ "$status" -eq 0 ] && [ "$output" = /s2 ] || { echo "rc=$status out=$output err=$stderr"; false; }
  [ "$(_spawns get-each)" -eq 0 ] && [ "$(_spawns get)" -eq 1 ] || { cat "$LOG"; false; }
}

@test "prime_list_keys: hits equal list-keys per pair (rc 0, 1, 2, 3); a miss reads through" {
  local f="$DA_HOME/config.toml" s="$DA_HOME/state/p.toml" miss="$DA_HOME/state/none.toml"
  printf '[project.p.step_models]\nthinking = "fable"\ndefault = "x"\n[project.p.step_models.checking]\nk = 1\n[project.q.step_models]\n[project.r]\nstep_models = "s"\n' > "$f"
  printf '[parked]\nIssue-1 = true\nIssue-2 = true\n' > "$s"
  local pairs=("$f project.p.step_models" "$f project.p.step_models.checking" "$f project.q.step_models"
               "$f project.r.step_models" "$f project.z.step_models" "$s parked" "$miss parked")
  local body='for pr in "${PAIRS[@]}"; do
      rc=0; v="$(config_list_keys ${pr% *} ${pr##* } 2>/dev/null)" || rc=$?; printf "%s|%s|[%s]\n" "${pr##* }" "$rc" "$v"
    done'
  _sh "PAIRS=($(printf '%q ' "${pairs[@]}")); $body"
  local ref="$output"
  [ "$(_spawns list-keys)" -eq 7 ] || { cat "$LOG"; false; }
  _sh "PAIRS=($(printf '%q ' "${pairs[@]}"))
       config_prime_list_keys '$f' project.p.step_models project.p.step_models.checking project.q.step_models \
         project.r.step_models project.z.step_models --file '$s' parked --file '$miss' parked
       $body"
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$output" = "$ref" ] || { diff <(echo "$ref") <(echo "$output"); false; }
  [ "$(_spawns)" -eq 1 ] && [ "$(_spawns list-keys-many)" -eq 1 ] || { cat "$LOG"; false; }
  [ "$output" = "project.p.step_models|0|[thinking
default]
project.p.step_models.checking|0|[k]
project.q.step_models|0|[]
project.r.step_models|3|[]
project.z.step_models|1|[]
parked|0|[Issue-1
Issue-2]
parked|2|[]" ] || { echo "$output"; false; }
  # a pair the prime did not name reads through
  _sh "config_prime_list_keys '$s' parked; config_list_keys '$f' project.p.step_models"
  [ "$output" = $'thinking\ndefault' ] && [ "$(_spawns list-keys)" -eq 1 ] || { echo "$output"; cat "$LOG"; false; }
}

@test "config.sh: sourcing it leaves no memo variable set" {
  run bash -c "$LIBS; declare -F config_prime_each config_prime_keys config_prime_list_keys config_prime_clear config_list_keys >/dev/null || echo missing; compgen -v | grep -E '^_CONFIG_PRIME' || echo none"
  [ "$status" -eq 0 ] && [ "$output" = none ] || { echo "$output"; false; }
}
