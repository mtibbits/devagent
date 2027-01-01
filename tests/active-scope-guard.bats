#!/usr/bin/env bats
# #572: active_resolve_project_try / active_context_project / active_guard_scope
load 'helpers/common'

setup() {
  devagent_test_setup
  # second project + pointer on B; not a git repo until _wt_setup makes it one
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

# ---- #658: linked worktrees ---------------------------------------------------
# A linked worktree belongs to the project whose repository it was made from, at
# any path. The fixtures use real `git worktree add` at ad hoc paths (never
# `<source_dir>-wt`), so a guard that matched a path pattern would fail here.

# _commit_repo <dir> — make <dir> a one-commit repository
_commit_repo() {
  mkdir -p "$1"
  git -C "$1" -c init.defaultBranch=main init -q
  git -C "$1" -c user.email=t@example.com -c user.name=T -c commit.gpgsign=false \
    commit -q --allow-empty -m init
}
_wt_add() { git -C "$1" worktree add -q --detach "$2"; }

# _wt_setup — WT_A, a worktree of $TEST_PROJECT; WT_B, one of projB
_wt_setup() {
  _commit_repo "$SRC_B"
  WT_A="$DEVAGENT_TMP/ad hoc/tree-one"
  WT_B="$DEVAGENT_TMP/ad hoc/tree-two"
  _wt_add "$SOURCE_DIR" "$WT_A"
  _wt_add "$SRC_B" "$WT_B"
  [ -f "$WT_A/.git" ] && [ -f "$WT_B/.git" ] || { echo "fixture: not linked worktrees"; return 1; }
}

# _add_project <name> <source_dir>
_add_project() {
  printf '\n[project.%s]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' \
    "$1" "$2" "$DEVAGENT_TMP/devdoc/$1" >> "$HOME/.claude/devagent/config.toml"
}

# _guard_from <cwd> <resolved> <env|pointer> [VAR=value] — run the guard from
# <cwd> under the shell options its callers use, with <resolved> coming from that
# source. GIT_CALLS is the number of git calls made through DEVAGENT_GIT's wrapper.
_guard_from() {
  local cwd="$1" resolved="$2" from="$3" log="$BATS_TEST_TMPDIR/git.log" shim="$BATS_TEST_TMPDIR/git-logged"
  shift 3
  local -a vars=("DEVAGENT_GIT=$shim")
  if [ "$from" = env ]; then
    vars+=("DEVAGENT_ACTIVE_PROJECT=$resolved")
  else
    printf 'active_project = "%s"\n' "$resolved" > "$HOME/.claude/devagent/state/_active.toml"
  fi
  printf '#!/bin/sh\necho call >> "%s"\nexec git "$@"\n' "$log" > "$shim"
  chmod +x "$shim"
  : > "$log"
  run env "${vars[@]}" "$@" bash -c "cd \"\$1\" || exit 98
$(_src)
set -euo pipefail
type active_guard_scope >/dev/null || exit 99
active_resolve_project_try ''
active_guard_scope demo" _ "$cwd"
  GIT_CALLS="$(wc -l < "$log" | tr -d ' ')"
}
_why() { echo "rc=$status git_calls=$GIT_CALLS output=[$output]"; return 1; }
# _died_naming <ctx project> — the refusal, naming the project $PWD belongs to
_died_naming() {
  [ "$status" -ne 0 ] && [[ "$output" == *"SCOPE MISMATCH"* ]] \
    && [[ "$output" == *"inside project '$1'"* ]] || _why
}
_silent() { [ "$status" -eq 0 ] && [ -z "$output" ] || _why; }

@test "context: a linked worktree at an ad hoc path names its project (#658)" {
  _wt_setup
  mkdir -p "$WT_A/a/b"
  run bash -c "cd '$WT_A'; $(_src); active_context_project"
  [ "$status" -eq 0 ]
  [ "$output" = "$TEST_PROJECT" ]
  run bash -c "cd '$WT_A/a/b'; $(_src); active_context_project"
  [ "$status" -eq 0 ]
  [ "$output" = "$TEST_PROJECT" ]
  # a config spelling only an identity comparison matches
  devagent_config_set "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.source_dir" "$SOURCE_DIR/."
  run bash -c "cd '$WT_A'; $(_src); active_context_project"
  [ "$status" -eq 0 ]
  [ "$output" = "$TEST_PROJECT" ]
}

@test "guard: from projA's worktree with projB resolved it dies SCOPE MISMATCH (#658 AC1)" {
  _wt_setup
  local from
  for from in pointer env; do
    _guard_from "$WT_A" projB "$from"
    _died_naming "$TEST_PROJECT"
    [[ "$output" == *"projB/Issue-9"* ]] || _why
    [[ "$output" == *"$TEST_PROJECT/Issue-1"* ]] || _why
    [[ "$output" == *"from $from"* ]] || _why
    [ "$GIT_CALLS" -eq 1 ] || _why
  done
}

@test "guard: from projB's worktree it passes silently on the fast path (#658 AC1)" {
  _wt_setup
  mkdir -p "$WT_B/deep/er"
  _guard_from "$WT_B" projB pointer
  _silent
  [ "$GIT_CALLS" -eq 1 ] || _why
  _guard_from "$WT_B/deep/er" projB env
  _silent
  # the fast path: one config read, no project enumeration
  _hrun "$WT_B" "active_resolve_project_try ''
_mark
active_guard_scope demo"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(_spawns_after_mark)" -eq 1 ]
}

@test "guard: a worktree of projB inside projA's source_dir belongs to projB (#658)" {
  _wt_setup
  mkdir -p "$DEVAGENT_TMP/src/projC"
  _add_project projC "$DEVAGENT_TMP/src/projC"
  _wt_add "$SRC_B" "$SOURCE_DIR/nested/b"
  _guard_from "$SOURCE_DIR/nested/b" projB env
  _silent
  _guard_from "$SOURCE_DIR/nested/b" projC env
  _died_naming projB
}

@test "guard: a source_dir that is itself a linked worktree is recognised from a sibling (#658)" {
  _wt_setup
  git clone -q --bare "$SOURCE_DIR" "$DEVAGENT_TMP/src/layout.git"
  _wt_add "$DEVAGENT_TMP/src/layout.git" "$DEVAGENT_TMP/src/layout-main"
  _wt_add "$DEVAGENT_TMP/src/layout.git" "$DEVAGENT_TMP/ad hoc/layout-two"
  _add_project layout "$DEVAGENT_TMP/src/layout-main"
  _guard_from "$DEVAGENT_TMP/ad hoc/layout-two" layout env
  _silent
  _guard_from "$DEVAGENT_TMP/ad hoc/layout-two" projB env
  _died_naming layout
}

@test "guard: an exported GIT_DIR or GIT_COMMON_DIR changes nothing (#658)" {
  _wt_setup
  _guard_from "$WT_A" projB env "GIT_DIR=$SRC_B/.git"
  _died_naming "$TEST_PROJECT"
  _guard_from "$WT_A" projB env "GIT_COMMON_DIR=$SRC_B/.git"
  _died_naming "$TEST_PROJECT"
  # Controls: these three die whether or not the guard unsets them, so they
  # prove nothing about the unset list.
  _guard_from "$WT_A" projB env "GIT_WORK_TREE=$SRC_B"
  _died_naming "$TEST_PROJECT"
  _guard_from "$WT_A" projB env "GIT_INDEX_FILE=$SRC_B/.git/index"
  _died_naming "$TEST_PROJECT"
  _guard_from "$WT_A" projB env "GIT_CEILING_DIRECTORIES=$DEVAGENT_TMP/ad hoc"
  _died_naming "$TEST_PROJECT"
}

# The cases below decide as they did before #658. Most are green without it; each
# names the change that would redden it.

# _warned_once <project> <source> — allowed, with exactly the contract's one line
_warned_once() {
  [ "$status" -eq 0 ] && [ "$(printf '%s\n' "$output" | wc -l)" -eq 1 ] \
    && [[ "$output" == *"could NOT be cross-checked"* ]] \
    && [[ "$output" == *"'$1' (resolved from $2)"* ]] || _why
}

@test "guard: every undecidable case still warns once and proceeds (#658 AC2)" {
  # reddens when git is asked although the nearest .git is a directory (the 0s)
  _wt_setup
  mkdir -p "$DEVAGENT_TMP/plain"
  _commit_repo "$DEVAGENT_TMP/stranger"
  _wt_add "$DEVAGENT_TMP/stranger" "$DEVAGENT_TMP/ad hoc/stranger-wt"
  _commit_repo "$DEVAGENT_TMP/gone"
  _wt_add "$DEVAGENT_TMP/gone" "$DEVAGENT_TMP/ad hoc/gone-wt"
  rm -rf "$DEVAGENT_TMP/gone"
  local row
  for row in "0 plain" "0 stranger" "1 ad hoc/stranger-wt" "1 ad hoc/gone-wt"; do
    _guard_from "$DEVAGENT_TMP/${row#* }" projB env
    _warned_once projB env
    [ "$GIT_CALLS" -eq "${row%% *}" ] || { echo "case: $row"; _why; }
  done
}

@test "guard: a git refusal or a missing git warns and proceeds, never dies (#658 AC2)" {
  # reddens when a worktree git will not answer for is decided by reading its
  # .git file instead
  _wt_setup
  # control: git itself refuses here under this variable
  run env GIT_TEST_ASSUME_DIFFERENT_OWNER=1 git -C "$WT_A" rev-parse --git-common-dir
  [ "$status" -eq 128 ]
  [[ "$output" == *"dubious ownership"* ]]
  local wt
  for wt in "$WT_A" "$WT_B"; do
    _guard_from "$wt" projB env GIT_TEST_ASSUME_DIFFERENT_OWNER=1
    _warned_once projB env
    _guard_from "$wt" projB env "DEVAGENT_GIT=$DEVAGENT_TMP/no-such-git"
    _warned_once projB env
  done
}

@test "guard: missing and non-repository source_dirs are skipped without a git call (#658 AC2)" {
  # reddens when every source_dir is put to git
  _wt_setup
  mkdir -p "$DEVAGENT_TMP/src/norepo"
  local cfg="$HOME/.claude/devagent/config.toml" p
  { printf '[project.goneproj]\nsource_dir = "%s"\n\n[project.norepo]\nsource_dir = "%s"\n\n' \
      "$DEVAGENT_TMP/src/gone" "$DEVAGENT_TMP/src/norepo"; cat "$cfg"; } > "$cfg.new"
  mv "$cfg.new" "$cfg"
  for p in projB goneproj norepo; do
    _guard_from "$WT_A" "$p" env
    _died_naming "$TEST_PROJECT"
    [ "$GIT_CALLS" -eq 1 ] || _why
  done
}

@test "guard: a submodule under a source_dir is still decided by its path (#658)" {
  # a characterisation pin: no single change to the worktree test reddens it
  _wt_setup
  git -C "$SRC_B" -c protocol.file.allow=always submodule --quiet add "$SOURCE_DIR" sub
  [ -f "$SRC_B/sub/.git" ]
  _guard_from "$SRC_B/sub" projB env
  _silent
  [ "$GIT_CALLS" -eq 0 ] || _why
  _guard_from "$SRC_B/sub" "$TEST_PROJECT" env
  _died_naming projB
}

@test "guard: two projects on one repository (#658 stated blind spot)" {
  # the first half reddens when git is asked although .git is a directory
  _wt_setup
  _add_project projC "$DEVAGENT_TMP/src/projC"
  _wt_add "$SOURCE_DIR" "$DEVAGENT_TMP/src/projC"
  _guard_from "$SOURCE_DIR" projC env
  _died_naming "$TEST_PROJECT"
  # This half pins a documented gap, not a wish: $PWD is projC's own source_dir,
  # so a refusal naming projC would be right. See docs/resolver-scope-triage.md.
  _guard_from "$DEVAGENT_TMP/src/projC" "$TEST_PROJECT" env
  _silent
  # a source_dir is tried before the repository at the same level, so the refusal
  # names projC, not the first project in config order that shares the repository
  _guard_from "$DEVAGENT_TMP/src/projC" projB env
  _died_naming projC
}

@test "common root: an exported CDPATH does not add a line to the answer (#658)" {
  # `cd .git` through CDPATH prints the directory it found, beside pwd's line
  run env CDPATH=. bash -c "$(_src); _active_common_root '$SOURCE_DIR'"
  [ "$status" -eq 0 ]
  [ "$output" = "$(cd "$SOURCE_DIR/.git" && pwd -P)" ]
}
