#!/usr/bin/env bats
# #572: active_resolve_project_try / active_context_project / active_guard_scope
load 'helpers/common'

setup() {
  devagent_test_setup
  # second project + pointer on B; no git repo — nothing in this file runs
  # git against projB (born-red no-ops at its born_red gate first)
  devagent_fixture_projB
  LIB="$BATS_TEST_DIRNAME/../scripts/lib"
}
teardown() { devagent_test_teardown; }

_src() { echo ". '$LIB/paths.sh'; . '$LIB/io.sh'; . '$LIB/config.sh'; . '$LIB/state.sh'; . '$LIB/active.sh'"; }

@test "try: sets BOTH project and source in the CALLING shell (#572)" {
  run bash -c "$(_src); active_resolve_project_try ''; echo \"\$ACTIVE_RESOLVED_PROJECT/\$ACTIVE_RESOLVED_FROM\""
  [ "$status" -eq 0 ]
  [ "$output" = "projB/pointer" ]
}

@test "try: an arg resolves as FROM=arg (#572)" {
  run bash -c "$(_src); active_resolve_project_try '$TEST_PROJECT'; echo \"\$ACTIVE_RESOLVED_FROM\""
  [ "$output" = "arg" ]
}

@test "try: a 2+-project fallback does NOT kill the caller (#572 U3)" {
  rm -f "$HOME/.claude/devagent/state/_active.toml"
  # `type` preamble: a missing function must redden this test, not vacuously
  # green it via a swallowed 127 (register: Issue-316)
  run bash -c "$(_src); type active_resolve_project_try >/dev/null 2>&1 || exit 99; set -e; active_resolve_project_try '' 2>/dev/null || true; echo AFTER=\$ACTIVE_RESOLVED_PROJECT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"AFTER="* ]]
}

@test "try: failure RE-EMITS the engine's stderr for unsuppressed sites (#572 U3 amendment)" {
  rm -f "$HOME/.claude/devagent/state/_active.toml"
  run bash -c "$(_src); active_resolve_project_try '' || true; :"
  [[ "$output" == *"projects configured"* ]]
}

@test "context: \$PWD inside a configured source_dir names that project (#572 U1/U2)" {
  run bash -c "cd '$SOURCE_DIR'; $(_src); active_context_project"
  [ "$status" -eq 0 ]
  [ "$output" = "$TEST_PROJECT" ]
}

@test "context: a SUBDIRECTORY of source_dir still names the project (#572)" {
  mkdir -p "$SOURCE_DIR/a/b"
  run bash -c "cd '$SOURCE_DIR/a/b'; $(_src); active_context_project"
  [ "$output" = "$TEST_PROJECT" ]
}

@test "context: \$PWD under no configured source_dir returns 1, prints nothing (#572)" {
  run bash -c "cd '$DEVAGENT_TMP'; $(_src); active_context_project"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "guard: MISMATCH dies naming BOTH projects and BOTH issues (#572 AC2)" {
  run bash -c "cd '$SOURCE_DIR'; $(_src); active_resolve_project_try ''; active_guard_scope demo"
  [ "$status" -ne 0 ]
  [[ "$output" == *"projB"*    ]]   # the resolved project
  [[ "$output" == *"Issue-9"*  ]]   # its issue
  [[ "$output" == *"$TEST_PROJECT"* ]]   # the project under work
  [[ "$output" == *"Issue-1"*  ]]   # the issue under work
  [[ "$output" == *"pointer"*  ]]   # where the resolution came from
  [[ "$output" == *"SCOPE MISMATCH"* ]]
}

@test "guard: an explicit arg is never guarded (#572 — FROM=arg)" {
  run bash -c "cd '$SOURCE_DIR'; $(_src); active_resolve_project_try 'projB'; active_guard_scope demo"
  [ "$status" -eq 0 ]
}

@test "guard: an ENV pin is guarded exactly like the pointer (#572 — env is not trusted)" {
  run bash -c "cd '$SOURCE_DIR'; export DEVAGENT_ACTIVE_PROJECT=projB; $(_src); active_resolve_project_try ''; active_guard_scope demo"
  [ "$status" -ne 0 ]
  [[ "$output" == *"env"* ]]
}

@test "guard: agreeing context allows silently (#572)" {
  run bash -c "cd '$SOURCE_DIR'; export DEVAGENT_ACTIVE_PROJECT=$TEST_PROJECT; $(_src); active_resolve_project_try ''; active_guard_scope demo"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "guard: UNDETERMINED context allows but WARNS naming project AND source (#572 Q2 contract)" {
  run bash -c "cd '$DEVAGENT_TMP'; $(_src); active_resolve_project_try ''; active_guard_scope demo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING"* ]]
  [[ "$output" == *"projB"*   ]]   # the resolved project — REQUIRED
  [[ "$output" == *"pointer"* ]]   # its resolution source — REQUIRED
  [[ "$output" == *"Issue-9"* ]]   # its issue, when state names one
}

@test "guard: the UNDETERMINED warning names the issue it was given, not the slot's (#884)" {
  run bash -c "cd '$DEVAGENT_TMP'; $(_src); active_resolve_project_try ''; active_guard_scope demo Issue-5"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING"* ]]
  [[ "$output" == *"projB/Issue-5"* ]]
  [[ "$output" != *"Issue-9"* ]]
}

@test "guard: the UNDETERMINED warning names the ENV source when the pin resolved it (#572 Q2)" {
  run bash -c "cd '$DEVAGENT_TMP'; export DEVAGENT_ACTIVE_PROJECT=projB; $(_src); active_resolve_project_try ''; active_guard_scope demo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"env"*   ]]
  [[ "$output" == *"projB"* ]]
}

@test "guard: an undecidable run is never SILENT — stderr is non-empty (#572 Q2)" {
  run bash -c "cd '$DEVAGENT_TMP'; $(_src); type active_guard_scope >/dev/null 2>&1 || exit 99; active_resolve_project_try ''; active_guard_scope demo 2>&1 1>/dev/null"
  [ "$status" -eq 0 ]
  [ -n "$output" ]
}

@test "guard: a FAILED config enumeration is loud, never a silent allow (#572 register Issue-314)" {
  printf '[[[ this is not toml' > "$HOME/.claude/devagent/config.toml"
  run bash -c "cd '$SOURCE_DIR'; export DEVAGENT_ACTIVE_PROJECT=projB; $(_src); active_resolve_project_try ''; active_guard_scope demo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING"* ]]
  [[ "$output" == *"enumeration"* ]]   # names the cause, not just "no project"
  [[ "$output" == *"projB"* ]]
  [[ "$output" == *"env"* ]]
}

@test "convention parity: --project flag and positional scope both resolve FROM=arg, neither guarded (#572 Task 6)" {
  # control: the BARE invocation from projA's tree with the pointer on projB
  # IS guarded — without this, the two allow-legs below prove nothing
  run bash -c "cd '$SOURCE_DIR'; bash '$LIB/../depends.sh' list"
  [ "$status" -ne 0 ]
  [[ "$output" == *"SCOPE MISMATCH"* ]]
  # flag convention: an explicit --project is FROM=arg -> never guarded
  run bash -c "cd '$SOURCE_DIR'; bash '$LIB/../depends.sh' --project projB list"
  [[ "$output" != *"SCOPE MISMATCH"* ]]
  # positional convention: same conditions, same bypass (born-red is an
  # opt-in no-op for a project without born_red=true, so rc 0 and quiet)
  run bash -c "cd '$SOURCE_DIR'; bash '$LIB/../born-red.sh' projB"
  [ "$status" -eq 0 ]
  [[ "$output" != *"SCOPE MISMATCH"* ]]
}

@test "guard: DEVAGENT_SCOPE_GUARD_OVERRIDE=1 restores today's behavior (#572 opt-out)" {
  run bash -c "cd '$SOURCE_DIR'; export DEVAGENT_SCOPE_GUARD_OVERRIDE=1; $(_src); active_resolve_project_try ''; active_guard_scope demo"
  [ "$status" -eq 0 ]
}

@test "guard: an EMPTY or 0 override does NOT disable the guard (#572 — presence is not truth)" {
  # assert the TAG, not just rc != 0 — a missing function's 127 must not
  # vacuously green this at baseline (register: Issue-85 / born-red discipline)
  run bash -c "cd '$SOURCE_DIR'; export DEVAGENT_SCOPE_GUARD_OVERRIDE=; $(_src); active_resolve_project_try ''; active_guard_scope demo"
  [ "$status" -ne 0 ]
  [[ "$output" == *"SCOPE MISMATCH"* ]]
  run bash -c "cd '$SOURCE_DIR'; export DEVAGENT_SCOPE_GUARD_OVERRIDE=0; $(_src); active_resolve_project_try ''; active_guard_scope demo"
  [ "$status" -ne 0 ]
  [[ "$output" == *"SCOPE MISMATCH"* ]]
}

# ---- #664: active_context_project characterization ---------------------------
# Green on the per-project loop and on the batched read alike; each is red
# under its named mutant (recorded in actualWork).

@test "context: with missing, empty and non-dir source_dirs among N projects, cwd under one names it (#664)" {
  # mutant: `-ef` → `=` in the ancestor walk. The named project's source_dir is
  # spelled with a trailing `/.`, so only an identity comparison matches it.
  mkdir -p "$DEVAGENT_TMP/src/named/sub"
  : > "$DEVAGENT_TMP/src/afile"
  cat >> "$HOME/.claude/devagent/config.toml" <<EOF

[project.nosrc]
devdoc_dir = "$DEVAGENT_TMP/devdoc/nosrc"

[project.emptysrc]
source_dir = ""

[project.filesrc]
source_dir = "$DEVAGENT_TMP/src/afile"

[project.gonesrc]
source_dir = "$DEVAGENT_TMP/src/gone"

[project.named]
source_dir = "$DEVAGENT_TMP/src/named/."
EOF
  run bash -c "cd '$DEVAGENT_TMP/src/named/sub'; $(_src); type active_context_project >/dev/null || exit 99; active_context_project"
  [ "$status" -eq 0 ]
  [ "$output" = "named" ]
}

@test "context: two projects sharing a source_dir: the first in config order wins (#664)" {
  # mutant: iterate the enumerated names in reverse
  mkdir -p "$DEVAGENT_TMP/src/twin"
  cat >> "$HOME/.claude/devagent/config.toml" <<EOF

[project.twinA]
source_dir = "$DEVAGENT_TMP/src/twin"

[project.twinB]
source_dir = "$DEVAGENT_TMP/src/twin"
EOF
  run bash -c "cd '$DEVAGENT_TMP/src/twin'; $(_src); type active_context_project >/dev/null || exit 99; active_context_project"
  [ "$status" -eq 0 ]
  [ "$output" = "twinA" ]
}

@test "context: an unparseable config warns \"project enumeration failed (cannot cross-check scope): _toml: <config path>...\" and returns 2 (#664)" {
  # mutant: drop the `|| { warn …; return 2; }` arm of the enumeration
  printf '[[[ this is not toml' > "$HOME/.claude/devagent/config.toml"
  run bash -c "cd '$SOURCE_DIR'; $(_src); type active_context_project >/dev/null || exit 99; active_context_project"
  [ "$status" -eq 2 ]
  # the path as python prints it (Windows form on Git Bash), so match its tail
  [[ "$output" == *"WARNING: active_context_project: project enumeration failed (cannot cross-check scope): _toml: "*"config.toml: "* ]]
  # one _toml message: get-each's own stderr is discarded (C2)
  [ "$(printf '%s\n' "$output" | grep -o '_toml:' | wc -l | tr -d ' ')" -eq 1 ]
}

# ---- #664: the source_dir hand-forward (C3) ----------------------------------
# _hrun <cwd> <body> — run <body> in a fresh bash from <cwd>, the libs sourced and
# the python3 spawn log first on PATH. The body calls `_mark` once the guard has
# returned; _spawns_after_mark counts the python3 spawns after it. The install is
# safe per call: this bats process's own PATH never leads to the shim.
_hrun() {
  local cwd="$1" body="$2"
  . "$BATS_TEST_DIRNAME/lib/python3-spawn-log.bash"
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
  cat > "$BATS_TEST_TMPDIR/h.sh" <<EOF
cd '$cwd' || exit 98
PATH='$BATS_TEST_TMPDIR/shim':"\$PATH"
$(_src)
_mark() { printf '@mark\n' >> '$BATS_TEST_TMPDIR/py.log'; }
$body
EOF
  : > "$BATS_TEST_TMPDIR/py.log"
  run bash "$BATS_TEST_TMPDIR/h.sh"
}
_spawns_after_mark() {
  awk '/^@mark$/ {on = 1; next} on && /^py\t/ {c++} END {print c + 0}' "$BATS_TEST_TMPDIR/py.log"
}
# a fresh read in its own process, no handoff possible
_fresh_read() { bash -c "$(_src); config_get_project_field '$1' source_dir"; }
# _read_spawned <want> — the _hrun body succeeded, printed <want>, and its read
# after the mark went to config (exactly one spawn): nothing was handed forward
_read_spawned() {
  [ "$status" -eq 0 ] || { echo "rc=$status: $output"; return 1; }
  [ "$output" = "$1" ] || { echo "output=[$output], want [$1]"; return 1; }
  [ "$(_spawns_after_mark)" -eq 1 ] || { echo "spawns after mark: $(_spawns_after_mark), want 1"; return 1; }
}

@test "handoff: after the agreeing fast path the resolved source_dir read spawns nothing and prints the bytes a fresh read prints (#664)" {
  _hrun "$SRC_B" "active_resolve_project_try ''
active_guard_scope demo
_mark
config_get_project_field projB source_dir > '$BATS_TEST_TMPDIR/handed.out'; echo \"rc=\$?\""
  [ "$status" -eq 0 ]
  [ "$output" = "rc=0" ]
  _fresh_read projB > "$BATS_TEST_TMPDIR/fresh.out"
  cmp "$BATS_TEST_TMPDIR/handed.out" "$BATS_TEST_TMPDIR/fresh.out"
  [ "$(_spawns_after_mark)" -eq 0 ]
}

@test "handoff: the undecidable leg hands forward too (#664)" {
  _hrun "$DEVAGENT_TMP" "active_resolve_project_try ''
active_guard_scope demo 2>/dev/null
_mark
config_get_project_field projB source_dir > '$BATS_TEST_TMPDIR/handed.out'"
  [ "$status" -eq 0 ]
  _fresh_read projB > "$BATS_TEST_TMPDIR/fresh.out"
  cmp "$BATS_TEST_TMPDIR/handed.out" "$BATS_TEST_TMPDIR/fresh.out"
  [ "$(_spawns_after_mark)" -eq 0 ]
}

@test "handoff: FROM=arg and the override hand nothing forward; the read spawns once (#664 control)" {
  # FROM=arg
  _hrun "$SRC_B" "active_resolve_project_try projB
active_guard_scope demo
_mark
config_get_project_field projB source_dir"
  _read_spawned "$SRC_B"
  # the override leg
  _hrun "$SRC_B" "export DEVAGENT_SCOPE_GUARD_OVERRIDE=1
active_resolve_project_try ''
active_guard_scope demo
_mark
config_get_project_field projB source_dir"
  _read_spawned "$SRC_B"
}

@test "handoff: a read of another FIELD of the resolved project still spawns (#664)" {
  _hrun "$SRC_B" "active_resolve_project_try ''
active_guard_scope demo
_mark
config_get_project_field projB devdoc_dir"
  _read_spawned "$DOC_B"
}

@test "handoff: a relative DA_HOME hands nothing forward; the read spawns once (#664)" {
  local rel
  rel="$(realpath --relative-to="$SRC_B" "$HOME/.claude/devagent")"
  case "$rel" in /*|[A-Za-z]:*) false ;; esac   # the fixture must yield a relative path
  _hrun "$SRC_B" "export DA_HOME='$rel'
active_resolve_project_try ''
active_guard_scope demo
echo \"key=[\${_CONFIG_SRC_HANDOFF_KEY+set}]\"
_mark
config_get_project_field projB source_dir"
  [ "$status" -eq 0 ] || { echo "rc=$status: $output"; false; }
  [ "${lines[0]}" = "key=[]" ]
  [ "${lines[1]}" = "$SRC_B" ]
  [ "$(_spawns_after_mark)" -eq 1 ]
}

@test "handoff: a read for ANOTHER project still spawns (#664)" {
  _hrun "$SRC_B" "active_resolve_project_try ''
active_guard_scope demo
_mark
config_get_project_field $TEST_PROJECT source_dir"
  _read_spawned "$SOURCE_DIR"
}

@test "handoff: a later guard call with FROM=arg clears the earlier value (#664)" {
  _hrun "$SRC_B" "active_resolve_project_try ''
active_guard_scope demo
active_resolve_project_try projB
active_guard_scope demo
_mark
config_get_project_field projB source_dir"
  _read_spawned "$SRC_B"
}

@test "handoff: changing DA_HOME or HOME after the guard sends the read to config (#664)" {
  # DA_HOME was unset when the guard handed forward; setting it (to the same
  # config) changes the key
  _hrun "$SRC_B" "active_resolve_project_try ''
active_guard_scope demo
export DA_HOME=\"\$HOME/.claude/devagent\"
_mark
config_get_project_field projB source_dir"
  _read_spawned "$SRC_B"
  # HOME changes after the guard; DA_HOME keeps the config reachable
  _hrun "$SRC_B" "export DA_HOME=\"\$HOME/.claude/devagent\"
active_resolve_project_try ''
active_guard_scope demo
export HOME='$DEVAGENT_TMP/otherhome'
_mark
config_get_project_field projB source_dir"
  _read_spawned "$SRC_B"
}

@test "handoff: a child shell sees neither variable; an inherited exported handoff naming a bogus dir is ignored (#664)" {
  # the guard hands forward in THIS shell (non-vacuous), and no child sees it
  _hrun "$SRC_B" "active_resolve_project_try ''
active_guard_scope demo
echo \"parent=[\${_CONFIG_SRC_HANDOFF_KEY+set}][\${_CONFIG_SRC_HANDOFF_DIR+set}]\"
bash -c 'echo \"child=[\${_CONFIG_SRC_HANDOFF_KEY-unset}][\${_CONFIG_SRC_HANDOFF_DIR-unset}]\"'"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "parent=[set][set]" ]
  [ "${lines[1]}" = "child=[unset][unset]" ]
  # an exported pair with the right key, inherited from the environment, is not
  # a handoff: the read goes to config (no guard runs, so nothing clears it)
  _hrun "$SRC_B" "export _CONFIG_SRC_HANDOFF_KEY=\"projB\"\$'\\x1f'\"\${DA_HOME:-}\"\$'\\x1f'\"\${HOME:-}\"
export _CONFIG_SRC_HANDOFF_DIR='$DEVAGENT_TMP/bogus'
_mark
config_get_project_field projB source_dir"
  _read_spawned "$SRC_B"
}

@test "handoff: a resolved project without source_dir hands nothing forward; the read keeps rc 1 (#664)" {
  cat >> "$HOME/.claude/devagent/config.toml" <<EOF

[project.nosrc]
devdoc_dir = "$DEVAGENT_TMP/devdoc/nosrc"
EOF
  _hrun "$DEVAGENT_TMP" "export DEVAGENT_ACTIVE_PROJECT=nosrc
active_resolve_project_try ''
active_guard_scope demo 2>/dev/null
_mark
config_get_project_field nosrc source_dir; echo \"rc=\$?\""
  _read_spawned "rc=1"
}
