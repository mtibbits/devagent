#!/usr/bin/env bats
load 'helpers/common'
bats_require_minimum_version 1.5.0   # run --separate-stderr (#843)
. "${BATS_TEST_DIRNAME}/lib/printed-command.bash"

setup() { devagent_test_setup; }
teardown() { devagent_test_teardown; }

@test "branch.sh creates feat/<num>-<slug> for a feature issue" {
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "make widgets faster" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    ( cd "$SOURCE_DIR" && git rev-parse --abbrev-ref HEAD ) | grep -qx "feat/1-make-widgets-faster"
    grep -q '^branch *= *"feat/1-make-widgets-faster"' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    grep -q '\[x\]  8. branch' "$DEVDOC_DIR/Issue-1/checklist.md"
    grep -q 'branch: created feat/1-make-widgets-faster' "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "branch.sh 1 is branch.sh Issue-1: the branch and [context.Issue-1].branch (#1098)" {
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "make widgets faster" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" 1
    [ "$status" -eq 0 ]
    ( cd "$SOURCE_DIR" && git rev-parse --abbrev-ref HEAD ) | grep -qx "feat/1-make-widgets-faster"
    [ "$(python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" get "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" context.Issue-1.branch)" = "feat/1-make-widgets-faster" ]
    grep -q '\[x\]  8. branch' "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "branch.sh cuts from a local-branch .devagent-baseline (dev/all-prs shape) [#162]" {
    # Reproduce the Issue-Fork-135 scenario: a file that exists ONLY on an
    # integration branch. The override must cut the branch from there, not main.
    ( cd "$SOURCE_DIR" \
      && git checkout -q -b dev/all-prs \
      && touch HARNESS && git add HARNESS && git commit -q -m "harness on integration branch" \
      && git checkout -q main )
    local base_sha; base_sha="$( cd "$SOURCE_DIR" && git rev-parse dev/all-prs )"
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "stacked feature" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    echo "dev/all-prs" > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    # New branch tip == integration-branch tip (cut from the override, not main).
    [ "$( cd "$SOURCE_DIR" && git rev-parse HEAD )" = "$base_sha" ]
    # The integration-only file is present on the new branch.
    [ -f "$SOURCE_DIR/HARNESS" ]
    grep -q "^baseline_sha *= *\"$base_sha\"" "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "branch.sh cuts from a remote-ref .devagent-baseline (remote/branch shape) [#162]" {
    local remote="$DEVAGENT_TMP/remote.git"
    git init -q --bare "$remote"
    ( cd "$SOURCE_DIR" \
      && git remote add intremote "$remote" \
      && git checkout -q -b intbranch \
      && touch RFILE && git add RFILE && git commit -q -m "remote int" \
      && git push -q intremote intbranch \
      && git checkout -q main \
      && git branch -q -D intbranch )
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "remote base" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    echo "intremote/intbranch" > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    # The remote-only file is present → branch was cut from the fetched remote ref.
    [ -f "$SOURCE_DIR/RFILE" ]
}

@test "branch.sh dies on an unresolvable .devagent-baseline — no HEAD fallback [#162]" {
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "bad base" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    echo "no/such/ref" > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    echo "$output" | grep -qi "does not resolve"
    # No branch was created; still on main, state branch not a feat/ branch.
    ( cd "$SOURCE_DIR" && git rev-parse --abbrev-ref HEAD ) | grep -qx "main"
    # Non-vacuous negative assertion: a bare `! grep` is exempt from bats set -e
    # and would silently pass (SC2314). Capture with run, then assert the status.
    run grep -q '^branch *= *"feat/' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ "$status" -ne 0 ]
}

@test "branch.sh rejects a .devagent-baseline with shell metacharacters [#162]" {
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "meta base" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    printf 'main; rm -rf /\n' > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    echo "$output" | grep -qi "invalid baseline"
}

@test "branch.sh rejects an empty/whitespace .devagent-baseline [#162]" {
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "empty base" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    printf '   \n' > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    echo "$output" | grep -qi "empty"
}

@test "branch.sh reports an unreachable configured remote distinctly, never wrong-bases [#244]" {
    # origin is CONFIGURED but UNREACHABLE: its URL points at a path that does
    # not exist, so `git fetch origin` fails. default_baseline (origin/main)
    # then can't resolve. This must be diagnosed as the remote being unreachable
    # (offline/transient) — NOT as a pruned/typo'd ref — and must never fall back
    # to HEAD (no wrong-base).
    ( cd "$SOURCE_DIR" && git remote add origin "$DEVAGENT_TMP/does-not-exist.git" )
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "offline base" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    echo "$output" | grep -qi "unreachable"                     # the new offline/transient diagnosis
    echo "$output" | grep -qi "refusing to fall back"           # still no HEAD fallback (#72 invariant)
    # The unreachable case must NOT be mislabeled as a pruned/typo'd ref.
    run grep -qi "pruned" <<<"$output"
    [ "$status" -ne 0 ]
    # No branch created: still on main, state branch not a feat/ branch.
    ( cd "$SOURCE_DIR" && git rev-parse --abbrev-ref HEAD ) | grep -qx "main"
    run grep -q '^branch *= *"feat/' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ "$status" -ne 0 ]
}

@test "branch.sh diagnoses an AUTH fetch failure distinctly, still no wrong-base (#269)" {
    # origin is configured; the fetch fails with an auth-class stderr. The
    # unreachable-remote diagnostic must name auth (not network), and must still
    # refuse the HEAD fallback (#72 invariant unchanged).
    ( cd "$SOURCE_DIR" && git remote add origin "$DEVAGENT_TMP/does-not-exist.git" )
    cat > "$DEVAGENT_TMP/fakegit-auth" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = fetch ]; then echo "fatal: could not read Username: HTTP 403: Bad credentials" >&2; exit 1; fi
exec git "$@"
EOF
    chmod +x "$DEVAGENT_TMP/fakegit-auth"
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "auth base" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    export NOTE=""
    DEVAGENT_GIT="$DEVAGENT_TMP/fakegit-auth" run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    out="$output"                                       # snapshot: `run` below clobbers $output
    echo "$out" | grep -qi "authentication"             # #269 auth-classified
    echo "$out" | grep -qi "refusing to fall back"      # #72 invariant preserved
    run grep -qi "network/availability" <<<"$out"       # NOT the network message
    [ "$status" -ne 0 ]
}

@test "branch.sh diagnoses a NETWORK fetch failure distinctly, still no wrong-base (#269)" {
    ( cd "$SOURCE_DIR" && git remote add origin "$DEVAGENT_TMP/does-not-exist.git" )
    cat > "$DEVAGENT_TMP/fakegit-net" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = fetch ]; then echo "fatal: unable to access: Could not resolve host: github.com" >&2; exit 1; fi
exec git "$@"
EOF
    chmod +x "$DEVAGENT_TMP/fakegit-net"
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "net base" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    export NOTE=""
    DEVAGENT_GIT="$DEVAGENT_TMP/fakegit-net" run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    out="$output"                                       # snapshot: `run` below clobbers $output
    echo "$out" | grep -qi "network/availability"       # #269 network-classified
    echo "$out" | grep -qi "refusing to fall back"
    run grep -qi "authentication" <<<"$out"              # NOT the auth message
    [ "$status" -ne 0 ]
}

@test "branch.sh creates a git worktree when use_worktree=true" {
    # Insert use_worktree + worktree_root into the [project.testproj] block.
    python3 - "$HOME/.claude/devagent/config.toml" "$TEST_PROJECT" "$DEVAGENT_TMP/wtroot" <<'PY'
import sys, re
path, proj, root = sys.argv[1:]
text = open(path).read()
insert = f'use_worktree   = true\nworktree_root  = "{root}"\n'
text = re.sub(rf'(\[project\.{re.escape(proj)}\]\n)', r'\1' + insert, text, count=1)
open(path, 'w').write(text)
PY

    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "wt test" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ -d "$DEVAGENT_TMP/wtroot/issue-1/.git" ] || [ -f "$DEVAGENT_TMP/wtroot/issue-1/.git" ]
    grep -q "worktree_path *= *\"$DEVAGENT_TMP/wtroot/issue-1\"" "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "branch.sh gives Issue-N and Issue-Fork-N distinct worktree leaves (#332)" {
    python3 - "$HOME/.claude/devagent/config.toml" "$TEST_PROJECT" "$DEVAGENT_TMP/wtroot" <<'PY'
import sys, re
path, proj, root = sys.argv[1:]
text = open(path).read()
insert = f'use_worktree   = true\nworktree_root  = "{root}"\n'
text = re.sub(rf'(\[project\.{re.escape(proj)}\]\n)', r'\1' + insert, text, count=1)
open(path, 'w').write(text)
PY
    # Origin twin and its fork twin share the number 42; distinct titles keep the
    # branch NAMES apart so this isolates the worktree-LEAF collision.
    mkdir -p "$DEVDOC_DIR/Issue-42" "$DEVDOC_DIR/Issue-Fork-42"
    echo feature > "$DEVDOC_DIR/Issue-42/.devagent-type";      echo "origin work" > "$DEVDOC_DIR/Issue-42/.devagent-title"
    echo feature > "$DEVDOC_DIR/Issue-Fork-42/.devagent-type"; echo "fork work"   > "$DEVDOC_DIR/Issue-Fork-42/.devagent-title"
    cp "$DEVDOC_DIR/Issue-1/checklist.md" "$DEVDOC_DIR/Issue-42/checklist.md"
    cp "$DEVDOC_DIR/Issue-1/checklist.md" "$DEVDOC_DIR/Issue-Fork-42/checklist.md"

    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-42
    [ "$status" -eq 0 ]
    # Born-red: the fork twin collapsed onto issue-42 → `git worktree add` "already exists".
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-Fork-42
    [ "$status" -eq 0 ]

    [ -e "$DEVAGENT_TMP/wtroot/issue-42/.git" ]
    [ -e "$DEVAGENT_TMP/wtroot/issue-fork-42/.git" ]
}

@test "branch.sh warns loudly when the default baseline falls back to HEAD (missing remote) [#72]" {
    # Fixture default_baseline is origin/main with no 'origin' remote → the
    # default path genuinely can't resolve and falls back to HEAD. That must be LOUD.
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "warn me" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]                                          # offline-fixture behavior preserved
    echo "$output" | grep -qi "falling back to HEAD"            # the #72 loud warning
    ( cd "$SOURCE_DIR" && git rev-parse --abbrev-ref HEAD ) | grep -qx "feat/1-warn-me"
}

@test "branch.sh refuses HEAD fallback when the remote exists but the ref is missing [#72]" {
    # origin now EXISTS (empty bare → no 'main' ref): an unresolvable origin/main
    # is a pruned/typo'd ref, NOT a missing remote — must die, never stack on HEAD.
    local remote="$DEVAGENT_TMP/origin.git"
    git init -q --bare "$remote"
    ( cd "$SOURCE_DIR" && git remote add origin "$remote" )
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "ref gone" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    echo "$output" | grep -qi "refusing to fall back"
    # No branch created: still on main, state branch not a feat/ branch.
    ( cd "$SOURCE_DIR" && git rev-parse --abbrev-ref HEAD ) | grep -qx "main"
    run grep -q '^branch *= *"feat/' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ "$status" -ne 0 ]
}

@test "twin Issue-N / Issue-Fork-N with the same slug get DISTINCT branches (#422)" {
    # #332 fixed the worktree leaf; the branch NAME still stripped "Fork-" and
    # collapsed the twins → the second `checkout -b`/`worktree add -b` died
    # "already exists". Non-fork stays feat/42-…; fork becomes feat/fork-42-….
    local id
    for id in Issue-42 Issue-Fork-42; do
        mkdir -p "$DEVDOC_DIR/$id"
        cp "$DEVDOC_DIR/Issue-1/checklist.md" "$DEVDOC_DIR/$id/checklist.md"
        echo "feature"         > "$DEVDOC_DIR/$id/.devagent-type"
        echo "same title slug" > "$DEVDOC_DIR/$id/.devagent-title"
    done
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-42
    [ "$status" -eq 0 ]
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-Fork-42
    [ "$status" -eq 0 ]                                  # must NOT die "already exists"
    ( cd "$SOURCE_DIR" && git rev-parse --verify feat/42-same-title-slug >/dev/null )
    ( cd "$SOURCE_DIR" && git rev-parse --verify feat/fork-42-same-title-slug >/dev/null )
}

@test "branch.sh worktree_root falls back to <source_dir>-wt when unset (#536 Task 0)" {
    # COVERAGE GATE for the #536 baseline extraction: every other worktree test
    # INJECTS worktree_root, so branch.sh's `|| echo "$source_dir-wt"` fallback was
    # unexercised — an extraction that stopped setting $source_dir would die
    # unbound under `set -u` and still ship green. This pins the fallback line.
    python3 - "$HOME/.claude/devagent/config.toml" "$TEST_PROJECT" <<'PY'
import sys, re
path, proj = sys.argv[1:]
text = open(path).read()
# use_worktree ONLY — worktree_root deliberately absent
text = re.sub(rf'(\[project\.{re.escape(proj)}\]\n)', r'\1' + 'use_worktree   = true\n', text, count=1)
open(path, 'w').write(text)
PY
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "wt fallback" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    # derived from source_dir, not from a configured worktree_root
    [ -d "$SOURCE_DIR-wt/issue-1/.git" ] || [ -f "$SOURCE_DIR-wt/issue-1/.git" ]
    grep -q "worktree_path *= *\"$SOURCE_DIR-wt/issue-1\"" "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "#885 branch marks its row by name on a checklist whose row number differs" {
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "make widgets faster" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    shift_steps_from "$DEVDOC_DIR/Issue-1/checklist.md" branch      # branch is now 9
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"refusing to mark"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 9 x branch
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 10 ' ' implement
    grep -q '^last_step[[:space:]]*=[[:space:]]*"9"' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

# ---- #1076: a revision re-runs branch on the recorded branch ----

_STATE() { printf '%s\n' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"; }

# _ctx <key> / _top <key>: the issue-table / top-level value of <key>.
_ctx() { _devagent_toml get "$(_STATE)" "context.Issue-1.$1"; }
_top() { _devagent_toml get "$(_STATE)" "$1"; }

# _rev2: append a Revision 2 block with the REAL producer (revise.sh's call).
_rev2() {
    bash -c '. "$1/scripts/lib/revision.sh"; revision_block_text 2 "$2"' _ "$DEVAGENT_ROOT" "$TEST_PROJECT" \
        >> "$DEVDOC_DIR/Issue-1/checklist.md"
}

# _head: the source tree's current branch.
_head() { git -C "$SOURCE_DIR" rev-parse --abbrev-ref HEAD; }

# _first_run: step 8 once, one commit on the branch, main moves on (so a
# re-resolved HEAD-fallback baseline would differ from B0, #118), a Revision 2
# block appended, and the step pointer (last_step/last_step_name) in the issue
# table reset.
_first_run() {
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "make widgets faster" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    export NOTE=""
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    echo work >> "$SOURCE_DIR/README.md"
    git -C "$SOURCE_DIR" commit -qam work
    WORK_SHA="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    B0="$(_ctx baseline_sha)"
    BR0="$(_ctx branch)"
    [ "$BR0" = "feat/1-make-widgets-faster" ]
    git -C "$SOURCE_DIR" checkout -q main
    git -C "$SOURCE_DIR" commit -q --allow-empty -m "main moves"
    _rev2
    _devagent_toml set-many "$(_STATE)" \
        int context.Issue-1.last_step 0 str context.Issue-1.last_step_name ""
}

# _reused_count: how many `branch: reused` log lines the checklist holds.
_reused_count() {
    grep -c 'branch: reused' "$DEVDOC_DIR/Issue-1/checklist.md" || true
}

@test "#1076 branch re-run in a revision checks out the recorded branch, keeps branch and baseline_sha, marks the active row" {
    _first_run
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_head)" = "feat/1-make-widgets-faster" ]
    [ "$(git -C "$SOURCE_DIR" rev-parse HEAD)" = "$WORK_SHA" ]
    [ "$(_ctx branch)" = "$BR0" ]
    [ "$(_ctx baseline_sha)" = "$B0" ]
    [ "$(_top branch)" = "$BR0" ]
    [ "$(_top baseline_sha)" = "$B0" ]
    [ "$(_ctx last_step)" = "8" ]
    [ "$(_ctx last_step_name)" = "branch" ]
    assert_step "$cl" 8 x branch
    [ "$(grep -c '^- \[x\]  8\. branch' "$cl")" -eq 2 ]
    [ "$(grep -c 'branch: reused feat/1-make-widgets-faster (recorded)' "$cl")" -eq 1 ]
    [[ "$output" != *"falling back to HEAD"* ]]
}

@test "#1076 branch re-run after a title change reuses the recorded branch and cuts no second branch" {
    _first_run
    printf '%s' "make widgets much faster" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_head)" = "feat/1-make-widgets-faster" ]
    [ "$(git -C "$SOURCE_DIR" branch --list 'feat/1-*' | wc -l)" -eq 1 ]
    [ "$(_ctx branch)" = "$BR0" ]
}

@test "#1076 branch re-run with the recorded branch deleted dies naming it, creates nothing, and the named remedy works" {
    _first_run
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    git -C "$SOURCE_DIR" branch -q -D feat/1-make-widgets-faster
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"recorded branch 'feat/1-make-widgets-faster'"* ]]
    [[ "$output" == *'does not exist'* ]]
    [[ "$output" == *'git branch feat/1-make-widgets-faster <remote>/feat/1-make-widgets-faster'* ]]
    [[ "$output" == *'[context.Issue-1].branch = ""'* ]]
    [ "$(git -C "$SOURCE_DIR" for-each-ref --format='%(refname:short)' refs/heads | sort | tr '\n' ' ')" = "main " ]
    [ "$(_head)" = "main" ]
    assert_step "$cl" 8 ' ' branch
    [ "$(_ctx branch)" = "$BR0" ]
    [ "$(_reused_count)" -eq 0 ]
    # Leg 2: the restore remedy, walked in the shape the message names.
    git -C "$SOURCE_DIR" branch feat/1-make-widgets-faster "$WORK_SHA"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(git -C "$SOURCE_DIR" rev-parse HEAD)" = "$WORK_SHA" ]
    [ "$(_reused_count)" -eq 1 ]
}

@test "#1076 branch re-run after the recorded branch is set to \"\" cuts a fresh branch by the existing path" {
    _first_run
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    git -C "$SOURCE_DIR" branch -q -D feat/1-make-widgets-faster
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    # The "" remedy, in the shape the message names (set it, do not delete it).
    _devagent_toml set "$(_STATE)" context.Issue-1.branch '""'
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_head)" = "feat/1-make-widgets-faster" ]
    [ "$(git -C "$SOURCE_DIR" rev-parse HEAD)" != "$WORK_SHA" ]
    [ "$(grep -c 'branch: created' "$cl")" -eq 2 ]
}

@test "#1076 branch re-run that git checkout refuses fails as git reports and marks nothing" {
    _first_run
    local cl="$DEVDOC_DIR/Issue-1/checklist.md" LS0
    echo dirty > "$SOURCE_DIR/README.md"
    LS0="$(_ctx last_step)"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"would be overwritten"* ]]
    [ "$(_head)" = "main" ]
    assert_step "$cl" 8 ' ' branch
    [ "$(_ctx last_step)" = "$LS0" ]
    [ "$(_reused_count)" -eq 0 ]
}

@test "#1076 branch re-run dies when it cannot tell whether the recorded branch exists" {
    _first_run
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    cat > "$DEVAGENT_TMP/fakegit-rp" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" --verify --quiet refs/heads/"*) echo "fatal: simulated" >&2; exit 128 ;;
esac
exec git "$@"
EOF
    chmod +x "$DEVAGENT_TMP/fakegit-rp"
    DEVAGENT_GIT="$DEVAGENT_TMP/fakegit-rp" run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not check whether recorded branch 'feat/1-make-widgets-faster' exists"* ]]
    [[ "$output" != *"does not exist"* ]]
    [ "$(_head)" = "main" ]
    assert_step "$cl" 8 ' ' branch
}

@test "#1076 branch re-run never takes the reuse path with use_worktree=true" {
    _first_run
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.use_worktree" true
    devagent_config_set "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.worktree_root" "$DEVAGENT_TMP/wtroot"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [[ "$output" != *"reused"* ]]
    [ "$(_reused_count)" -eq 0 ]
    [ "$(_ctx branch)" = "$BR0" ]
}

@test "#1076 #944 branch re-run with a dead recorded worktree_path dies and never takes the reuse path" {
    _first_run
    devagent_state_set "$(_STATE)" context.Issue-1.worktree_path "$DEVAGENT_TMP/handmade"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"recorded worktree '$DEVAGENT_TMP/handmade' for Issue-1 is not a live worktree"* ]]
    [[ "$output" != *"reused"* ]]
    [ "$(_reused_count)" -eq 0 ]
    [ "$(_head)" = "main" ]
    [ "$(_ctx branch)" = "$BR0" ]
    [ "$(_ctx worktree_path)" = "$DEVAGENT_TMP/handmade" ]
}

@test "#1076 branch re-run while already on the recorded branch with a non-conflicting dirty tree reuses it" {
    _first_run
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    git -C "$SOURCE_DIR" checkout -q feat/1-make-widgets-faster
    echo extra >> "$SOURCE_DIR/README.md"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_head)" = "feat/1-make-widgets-faster" ]
    [ "$(git -C "$SOURCE_DIR" rev-parse HEAD)" = "$WORK_SHA" ]
    git -C "$SOURCE_DIR" status --porcelain | grep -qxF ' M README.md'
    assert_step "$cl" 8 x branch
    [ "$(_reused_count)" -eq 1 ]
}

@test "#1076 branch on an unparseable state file dies before any branch is created (D0)" {
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "make widgets faster" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    printf 'this is = not = valid toml\n' >> "$(_STATE)"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *'cannot read [context.Issue-1].branch (or worktree_path) from '* ]]
    [ "$(git -C "$SOURCE_DIR" for-each-ref --format='%(refname:short)' refs/heads | sort | tr '\n' ' ')" = "main " ]
    [ "$(_head)" = "main" ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 ' ' branch
}

@test "#1076 branch re-run warns that a per-issue baseline or type marker is not applied" {
    _first_run
    echo main > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    echo bug > "$DEVDOC_DIR/Issue-1/.devagent-type"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -qF ".devagent-baseline ('main') is not applied on a re-run: keeping recorded branch 'feat/1-make-widgets-faster' and its recorded baseline_sha" <<<"$output"
    grep -qF ".devagent-type 'bug' maps to prefix 'fix', but the recorded branch 'feat/1-make-widgets-faster' keeps its name" <<<"$output"
    [ "$(_ctx baseline_sha)" = "$B0" ]
    [ "$(_head)" = "feat/1-make-widgets-faster" ]
}

# ---- #1016: a local code backend cuts from a local default_baseline, no fetch ----

# _fetch_shim: a git on PATH that writes $FETCH_MARKER on `fetch` and exits 1,
# else runs the real git.
_fetch_shim() {
    FETCH_MARKER="$DEVAGENT_TMP/fetched"
    local real; real="$(command -v git)"
    cat > "$DEVAGENT_STUB_BIN/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = fetch ] && { echo "git \$*" >> "$FETCH_MARKER"; exit 1; }; done
exec "$real" "\$@"
EOF
    chmod +x "$DEVAGENT_STUB_BIN/git"
}

# _local_baseline_fixture <backend>: default_baseline = "main", no remote, HEAD on
# another branch one commit ahead of main.
_local_baseline_fixture() {
    local cfg="$HOME/.claude/devagent/config.toml"
    devagent_config_set "$cfg" "project.$TEST_PROJECT.code_source.backend" "$1"
    devagent_config_set "$cfg" "project.$TEST_PROJECT.default_baseline" main
    ( cd "$SOURCE_DIR" && git checkout -q -b other && git commit -q --allow-empty -m ahead )
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "local thing" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    export NOTE=""
    _fetch_shim
}

@test "#1016 branch (local): cuts from main with no fetch and no fallback warning (AC 10)" {
    _local_baseline_fixture local
    local main_sha; main_sha="$(git -C "$SOURCE_DIR" rev-parse main)"
    [ "$main_sha" != "$(git -C "$SOURCE_DIR" rev-parse HEAD)" ]
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -q "^baseline_sha *= *\"$main_sha\"" "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ ! -e "$FETCH_MARKER" ]
    [[ "$output" != *"falling back to HEAD"* ]]
}

@test "#1016 branch (github, no remote): the fetch still runs" {
    _local_baseline_fixture github
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ -e "$FETCH_MARKER" ]
}

@test "#1016 branch (no code_source.backend): not local, the fetch runs and nothing breaks" {
    _local_baseline_fixture github
    devagent_config_unset "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.code_source.backend"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ -e "$FETCH_MARKER" ]
}

@test "#1016 branch (local): an unresolvable default_baseline dies with no HEAD fallback" {
    _local_baseline_fixture local
    git -C "$SOURCE_DIR" branch -q -m main master
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"default_baseline 'main'"* ]]
    [[ "$output" == *"a local project's default_baseline must be an existing local branch"* ]]
    [[ "$output" != *"falling back to HEAD"* ]]
    [ "$(git -C "$SOURCE_DIR" for-each-ref --format='%(refname:short)' refs/heads | sort | tr '\n' ' ')" = "master other " ]
    [ ! -e "$FETCH_MARKER" ]
}

@test "#1016 branch (local): a leftover origin/main default_baseline dies, not a frozen remote-tracking ref" {
    _local_baseline_fixture local
    devagent_config_set "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.default_baseline" origin/main
    git -C "$SOURCE_DIR" update-ref refs/remotes/origin/main main
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"default_baseline 'origin/main'"* ]]
    [[ "$output" == *"a local project's default_baseline must be an existing local branch"* ]]
    [ "$(git -C "$SOURCE_DIR" for-each-ref --format='%(refname:short)' refs/heads | sort | tr '\n' ' ')" = "main other " ]
    [ ! -e "$FETCH_MARKER" ]
}

# ---- #1122: baseline_ref_name, the no-fetch half of baseline_resolve -----------------
# _brn [<marker text>]: run baseline_ref_name in a fresh shell from cwd /, with every git
# call logged and failed, and print REF|OVERRIDE|PWD|SHA-set. The marker is written first
# when given.
_brn() {
    [ "$#" -eq 0 ] || printf '%s\n' "$1" > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    printf '%s\n' '#!/usr/bin/env bash' "echo \"\$*\" >> '$DEVAGENT_TMP/git.log'" 'exit 97' > "$DEVAGENT_TMP/gitlog-shim"
    chmod +x "$DEVAGENT_TMP/gitlog-shim"
    run env DEVAGENT_GIT="$DEVAGENT_TMP/gitlog-shim" bash -c '
        r="$1"; . "$r/scripts/lib/paths.sh"; . "$r/scripts/lib/io.sh"; . "$r/scripts/lib/config.sh"
        . "$r/scripts/lib/baseline.sh"
        cd / && baseline_ref_name "$2" "$3"
        printf "%s|%s|%s|%s\n" "$BASELINE_REF" "$BASELINE_OVERRIDE" "$PWD" "${BASELINE_SHA+set}"' \
        _ "$DEVAGENT_ROOT" "$TEST_PROJECT" "$DEVDOC_DIR/Issue-1"
}

@test "baseline_ref_name: marker beats default_baseline, no git call (#1122)" {
    _brn
    [ "$status" -eq 0 ]
    [ "$output" = "origin/main|0|/|" ]                        # default_baseline, no override
    _brn ' dev/all-prs '
    [ "$status" -eq 0 ]
    [ "$output" = "dev/all-prs|1|/|" ]                        # the marker wins, whitespace stripped
    [ ! -e "$DEVAGENT_TMP/git.log" ]                          # no fetch, no rev-parse: no git at all
}

@test "baseline_ref_name: invalid marker dies with the #162 message (#1122)" {
    _brn 'main; rm -rf /'
    [ "$status" -eq 1 ]
    [[ "$output" == *"invalid baseline ref 'main;rm-rf/' in $DEVDOC_DIR/Issue-1/.devagent-baseline (allowed: A-Za-z0-9 . _ / -)"* ]]
    _brn '   '
    [ "$status" -eq 1 ]
    [[ "$output" == *"$DEVDOC_DIR/Issue-1/.devagent-baseline is empty (no baseline ref)"* ]]
    [ ! -e "$DEVAGENT_TMP/git.log" ]
}

# ---- #944: baseline_resolve's no-fallback mode ----

# _brs [<mode>]: baseline_resolve in a fresh shell; prints REF|SHA|OVERRIDE|SOURCE_DIR|PWD.
_brs() {
    run bash -c 'set -euo pipefail
        r="$1"; for l in paths io config conn-diag upstream baseline; do . "$r/scripts/lib/$l.sh"; done
        : "${DEVAGENT_GIT:=git}"
        baseline_resolve "$2" "$3" ${4+"$4"}
        printf "%s|%s|%s|%s|%s\n" "$BASELINE_REF" "$BASELINE_SHA" "$BASELINE_OVERRIDE" "$BASELINE_SOURCE_DIR" "$PWD"' \
        _ "$DEVAGENT_ROOT" "$TEST_PROJECT" "$DEVDOC_DIR/Issue-1" "$@"
}

@test "#944 baseline_resolve no-fallback dies where the default mode uses HEAD" {
    local head; head="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    _brs                                                       # control: today's fallback
    [ "$status" -eq 0 ]
    [[ "$output" == *"falling back to HEAD"* ]]
    [[ "$output" == *"origin/main|$head|0|$SOURCE_DIR|"* ]]
    _brs no-fallback
    [ "$status" -eq 1 ]
    [[ "$output" == *"default_baseline 'origin/main' is unresolvable and remote 'origin' is not configured; refusing to fall back to the HEAD of $SOURCE_DIR"* ]]
    [[ "$output" == *"$DEVDOC_DIR/Issue-1/.devagent-baseline"* ]]
    [[ "$output" != *"falling back to HEAD"* ]]
    [[ "$output" != *"$head"* ]]
}

@test "#944 baseline_resolve no-fallback resolves a marker and a remote ref as the default mode does" {
    local want
    echo main > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    _brs; [ "$status" -eq 0 ]; want="$output"
    [[ "$want" == "main|"*"|1|"* ]]
    _brs no-fallback
    [ "$status" -eq 0 ]
    [ "$output" = "$want" ]
    rm "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    git init -q --bare "$DEVAGENT_TMP/r.git"
    git -C "$SOURCE_DIR" remote add origin "$DEVAGENT_TMP/r.git"
    git -C "$SOURCE_DIR" push -q origin main
    _brs; [ "$status" -eq 0 ]; want="$output"
    [[ "$want" == "origin/main|"*"|0|"* ]]
    _brs no-fallback
    [ "$status" -eq 0 ]
    [ "$output" = "$want" ]
}

@test "#944 baseline_resolve refuses a mode it does not know" {
    _brs no-fallbak
    [ "$status" -eq 1 ]
    [[ "$output" == *"baseline_resolve: unknown mode 'no-fallbak'"* ]]
}

# ---- #1075 an ignored file the checked-out commit tracks is refused, not overwritten ----

@test "#1075 branch refuses to overwrite an ignored file the baseline tracks, and a re-run after moving it aside cuts the branch" {
    git -C "$SOURCE_DIR" branch withcfg
    track_and_ignore_local_cfg withcfg main
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "make widgets faster" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    echo "withcfg" > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    export NOTE=""
    local cl="$DEVDOC_DIR/Issue-1/checklist.md" h0
    h0="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    cp "$(_STATE)" "$DEVAGENT_TMP/state.before"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$(cat "$SOURCE_DIR/local.cfg")" = OPERATOR ]
    [ "$status" -ne 0 ]
    [[ "$output" == *"would be overwritten"*"local.cfg"* ]]
    [[ "$output" == *"local.cfg"*"is the operator's: do not move, delete or overwrite it"* ]]
    [ "$(git -C "$SOURCE_DIR" rev-parse HEAD)" = "$h0" ]
    [ -z "$(git -C "$SOURCE_DIR" status --porcelain)" ]
    [ -z "$(git -C "$SOURCE_DIR" branch --list 'feat/1-*')" ]
    assert_step "$cl" 8 ' ' branch
    ! grep -q 'branch: created' "$cl" || false
    cmp "$DEVAGENT_TMP/state.before" "$(_STATE)"
    # Leg 2: the operator's remedy — move the file out of the tree, re-run.
    mv "$SOURCE_DIR/local.cfg" "$DEVAGENT_TMP/local.cfg"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_head)" = "feat/1-make-widgets-faster" ]
}

@test "#1075 branch re-run refuses to overwrite an ignored file the recorded branch tracks, and moving it aside lets the re-run reuse it" {
    _first_run
    track_and_ignore_local_cfg feat/1-make-widgets-faster main
    local cl="$DEVDOC_DIR/Issue-1/checklist.md" LS0
    LS0="$(_ctx last_step)"
    cp "$(_STATE)" "$DEVAGENT_TMP/state.before"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$(cat "$SOURCE_DIR/local.cfg")" = OPERATOR ]
    [ "$status" -ne 0 ]
    [[ "$output" == *"would be overwritten"*"local.cfg"* ]]
    [[ "$output" == *"local.cfg"*"is the operator's: do not move, delete or overwrite it"* ]]
    [ "$(_head)" = "main" ]
    [ -z "$(git -C "$SOURCE_DIR" status --porcelain)" ]
    assert_step "$cl" 8 ' ' branch
    [ "$(_ctx last_step)" = "$LS0" ]
    [ "$(_reused_count)" -eq 0 ]
    cmp "$DEVAGENT_TMP/state.before" "$(_STATE)"
    # Leg 2: the operator's remedy — move the file out of the tree, re-run.
    mv "$SOURCE_DIR/local.cfg" "$DEVAGENT_TMP/local.cfg"
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_reused_count)" -eq 1 ]
    [ "$(_head)" = "feat/1-make-widgets-faster" ]
}

# ---- #944: step 8 acts in the issue's recorded worktree, never in source_dir ----

LANE_BR=feat/1-make-widgets-faster

# _markers: type, title and a baseline that resolves with no remote.
_markers() {
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "make widgets faster" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    echo main > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    export NOTE=""
}

# _record_wt <path>: in both homes, since Issue-1 is the shared active issue.
_record_wt() {
    devagent_state_set "$(_STATE)" context.Issue-1.worktree_path "$1"
    devagent_state_set "$(_STATE)" worktree_path "$1"
}

# _lane: a detached linked worktree one commit behind main, recorded for Issue-1, with
# source_dir on another branch that has its own commit (so its HEAD is never the baseline).
_lane() {
    _markers
    WT="$DEVAGENT_TMP/lane"
    git -C "$SOURCE_DIR" worktree add -q --detach "$WT"
    git -C "$SOURCE_DIR" commit -q --allow-empty -m "main moves"
    MAIN_SHA="$(git -C "$SOURCE_DIR" rev-parse main)"
    git -C "$SOURCE_DIR" checkout -q -b sib
    git -C "$SOURCE_DIR" commit -q --allow-empty -m "sibling work"
    SIB_SHA="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    _record_wt "$WT"
}

_step8() { run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1; echo "$output"; }
_wt_head() { git -C "$WT" symbolic-ref --quiet --short HEAD || echo detached; }
_refs() { git -C "$SOURCE_DIR" for-each-ref --format='%(refname) %(objectname)'; }
_src_unmoved() { [ "$(_head)" = sib ] && [ "$(git -C "$SOURCE_DIR" rev-parse HEAD)" = "$SIB_SHA" ]; }

# _refused <fragment>: run step 8 and require a refusal that names the path and changed
# nothing: no ref, no state, no mark, no move of source_dir.
_refused() {
    local refs; refs="$(_refs)"
    cp "$(_STATE)" "$DEVAGENT_TMP/state.before"
    _step8
    [ "$status" -eq 1 ]
    [[ "$output" == *"recorded worktree '"*"' for Issue-1 "*"$1"* ]]
    [[ "$output" == *"$(_ctx worktree_path)"* ]]
    [ "$(_refs)" = "$refs" ]
    cmp "$DEVAGENT_TMP/state.before" "$(_STATE)"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 ' ' branch
    _src_unmoved
}

# _printed <extended regex>: run the one command the refusal printed that matches.
_printed() { run_printed "$output" "$1"; }

_creates_in_lane() {
    _lane
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.use_worktree" "$1"
    _step8
    [ "$status" -eq 0 ]
    [ "$(_wt_head)" = "$LANE_BR" ]
    [ "$(git -C "$WT" rev-parse HEAD)" = "$MAIN_SHA" ]
    [ "$(_ctx worktree_path)" = "$WT" ]
    [ "$(_top worktree_path)" = "$WT" ]
    [ "$(_ctx branch)" = "$LANE_BR" ]
    [ "$(_ctx baseline_sha)" = "$MAIN_SHA" ]
    _src_unmoved
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 x branch
    grep -q "branch: created $LANE_BR from main" "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "#944 step 8 creates the branch in the recorded worktree (use_worktree=false)" { _creates_in_lane false; }
@test "#944 step 8 creates the branch in the recorded worktree (use_worktree=true)" { _creates_in_lane true; }

@test "#944 a dead recorded worktree dies naming it, and the printed restore command works" {
    _lane
    rm -rf "$WT"
    _refused "is not a live worktree or recognised clone of $TEST_PROJECT; refusing to branch in source_dir instead (#944)"
    _printed "git -C '[^']*' worktree add[^;]*"
    _step8
    [ "$status" -eq 0 ]
    [ "$(_wt_head)" = "$LANE_BR" ]
    _src_unmoved
}

# _respelled <worktree_root>: step 8 makes the worktree itself under a root that git spells
# another way; it is deleted; the printed restore names no impossible step and works.
_respelled() {
    local cfg="$HOME/.claude/devagent/config.toml"
    _markers
    devagent_config_set_bool "$cfg" "project.$TEST_PROJECT.use_worktree" true
    devagent_config_set "$cfg" "project.$TEST_PROJECT.worktree_root" "$1"
    _step8; [ "$status" -eq 0 ]
    WT="$(_ctx worktree_path)"
    ! git -C "$SOURCE_DIR" worktree list --porcelain | grep -qxF "worktree $WT" || { echo "same spelling: $WT"; return 1; }
    rm -rf "$WT"
    _step8; [ "$status" -eq 1 ]
    [[ "$output" != *"switch '"* ]]
    _printed "git -C '[^']*' worktree add[^;]*"
    _step8; [ "$status" -eq 0 ]
    [ "$(_wt_head)" = "$LANE_BR" ]
}

@test "#944 the printed restore works when worktree_root ends in a slash" { _respelled "$DEVAGENT_TMP/root/"; }

@test "#944 the printed restore works when worktree_root is a symlink" {
    mkdir "$DEVAGENT_TMP/real"
    ln -s "$DEVAGENT_TMP/real" "$DEVAGENT_TMP/link"
    _respelled "$DEVAGENT_TMP/link"
}

@test "#944 an empty directory inside another repository is a dead worktree" {
    _lane
    git init -q "$DEVAGENT_TMP/outer"
    mkdir "$DEVAGENT_TMP/outer/left"
    _record_wt "$DEVAGENT_TMP/outer/left"
    _refused "is not a live worktree"
}

@test "#944 a dirty recorded worktree is refused" {
    _lane
    echo x >> "$WT/README.md"
    _refused "has uncommitted or untracked files"
    git -C "$WT" checkout -q -- README.md
    touch "$WT/new"                          # refused also when the user's git hides it
    git -C "$SOURCE_DIR" config status.showUntrackedFiles no
    _refused "has uncommitted or untracked files"
    rm "$WT/new"
    # dirty wins over "already on the branch"
    git -C "$WT" checkout -q -b "$LANE_BR"
    echo x >> "$WT/README.md"
    _refused "has uncommitted or untracked files"
    [ "$(cat "$WT/README.md")" = x ]
}

@test "#944 a step-8 re-run on the same branch succeeds and changes nothing but the row" {
    _lane
    _step8; [ "$status" -eq 0 ]
    git -C "$WT" commit -q --allow-empty -m work
    local work; work="$(git -C "$WT" rev-parse HEAD)"
    _rev2
    _step8
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 x branch
    grep -qF "branch: reused $LANE_BR (recorded worktree $WT)" "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$(_ctx last_step)" = 8 ]
    # a re-drafted title, and no markers at all: the recorded branch still decides
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 ' '
    echo "another title" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    _step8; [ "$status" -eq 0 ]
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 ' '
    rm "$DEVDOC_DIR/Issue-1/.devagent-title" "$DEVDOC_DIR/Issue-1/.devagent-type"
    _step8; [ "$status" -eq 0 ]
    [ "$(_wt_head)" = "$LANE_BR" ]
    [ "$(git -C "$WT" rev-parse HEAD)" = "$work" ]
    [ "$(_ctx branch)" = "$LANE_BR" ]
    [ "$(_ctx baseline_sha)" = "$MAIN_SHA" ]
    [ "$(_ctx worktree_path)" = "$WT" ]
    [ "$(git -C "$SOURCE_DIR" branch --list 'feat/*' | wc -l)" -eq 1 ]
    _src_unmoved
}

@test "#944 a re-run succeeds under use_worktree=true after branch.sh made the worktree itself" {
    _markers
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.use_worktree" true
    _step8; [ "$status" -eq 0 ]
    WT="$(_ctx worktree_path)"
    [ "$WT" = "$SOURCE_DIR-wt/issue-1" ]
    _rev2
    _step8
    [ "$status" -eq 0 ]
    [ "$(_wt_head)" = "$LANE_BR" ]
    [ "$(_ctx worktree_path)" = "$WT" ]
}

@test "#944 a worktree on another branch is refused, naming both, and the printed command works" {
    _lane
    git -C "$WT" checkout -q -b elsewhere
    _refused "is on branch 'elsewhere', not the issue branch '$LANE_BR'; refusing to switch it (#944)"
    _printed "git -C '[^']*' checkout --detach"
    _step8; [ "$status" -eq 0 ]
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 ' '
    git -C "$WT" checkout -q elsewhere
    _refused "is on branch 'elsewhere', not the issue branch '$LANE_BR'"
    _printed "git -C '[^']*' checkout $LANE_BR"
    _step8; [ "$status" -eq 0 ]
    [ "$(_wt_head)" = "$LANE_BR" ]
}

@test "#944 a detached worktree with a recorded branch is refused, and each printed way out works" {
    _lane
    _step8; [ "$status" -eq 0 ]
    local cl="$DEVDOC_DIR/Issue-1/checklist.md" said="is detached, but branch '$LANE_BR' is already recorded; refusing to cut a second one (#944)"
    mark_step "$cl" 8 ' '
    git -C "$WT" checkout -q --detach
    _refused "$said"
    _printed "git -C '[^']*' checkout $LANE_BR"
    _step8; [ "$status" -eq 0 ]
    # the branch is gone: restore it first
    mark_step "$cl" 8 ' '
    git -C "$SOURCE_DIR" update-ref "refs/remotes/up/$LANE_BR" "$LANE_BR"
    git -C "$WT" checkout -q --detach
    git -C "$SOURCE_DIR" branch -q -D "$LANE_BR"
    _refused "$said"
    [[ "$output" == *'[context.Issue-1].branch = ""'* ]]
    output="${output//<remote>/up}"
    _printed "git -C '[^']*' branch $LANE_BR up/$LANE_BR"
    _printed "git -C '[^']*' checkout $LANE_BR"
    _step8; [ "$status" -eq 0 ]
    # abandon it, the last way out that message names
    mark_step "$cl" 8 ' '
    git -C "$WT" checkout -q --detach
    git -C "$SOURCE_DIR" branch -q -D "$LANE_BR"
    devagent_state_set "$(_STATE)" context.Issue-1.branch ""
    _step8; [ "$status" -eq 0 ]
    [ "$(git -C "$WT" rev-parse HEAD)" = "$MAIN_SHA" ]
    _src_unmoved
}

@test "#944 the printed checkout frees a branch that another tree is on" {
    _lane
    git -C "$SOURCE_DIR" branch "$LANE_BR" main
    git -C "$SOURCE_DIR" worktree add -q "$DEVAGENT_TMP/holder" "$LANE_BR"
    devagent_state_set "$(_STATE)" context.Issue-1.branch "$LANE_BR"
    _refused "switch '$DEVAGENT_TMP/holder' off $LANE_BR, then git -C '$WT' checkout $LANE_BR"
    git -C "$WT" checkout -q -b elsewhere
    _refused "switch '$DEVAGENT_TMP/holder' off $LANE_BR, then git -C '$WT' checkout $LANE_BR"
    git -C "$DEVAGENT_TMP/holder" checkout -q --detach
    _printed "git -C '[^']*' checkout $LANE_BR"
    _step8; [ "$status" -eq 0 ]
}

@test "#944 a computed branch that exists but is not recorded is refused by name, and each way out works" {
    _lane
    git -C "$SOURCE_DIR" branch "$LANE_BR" main
    local said="is detached, and the issue branch '$LANE_BR' already exists but is not recorded; refusing to take it over (#944)"
    _refused "$said"
    [[ "$output" != *"#1075"* ]]
    _printed "git -C '[^']*' checkout $LANE_BR"
    _step8; [ "$status" -eq 0 ]
    # or delete it
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 ' '
    devagent_state_set "$(_STATE)" context.Issue-1.branch ""
    git -C "$WT" checkout -q --detach
    _refused "$said"
    _printed "git -C '[^']*' branch -D $LANE_BR"
    _step8; [ "$status" -eq 0 ]
    [ "$(git -C "$WT" rev-parse HEAD)" = "$MAIN_SHA" ]
}

@test "#944 no HEAD fallback: an unresolvable baseline creates no branch" {
    _lane
    rm "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    local refs; refs="$(_refs)"
    _step8
    [ "$status" -eq 1 ]
    [[ "$output" == *"refusing to fall back to the HEAD of $SOURCE_DIR"* ]]
    [[ "$output" != *"falling back to HEAD"* ]]
    [ "$(_refs)" = "$refs" ]
    [ "$(_wt_head)" = detached ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 ' ' branch
}

@test "#944 the checks run before the baseline" {
    _lane
    rm "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    touch "$WT/new"
    _fetch_shim
    _refused "has uncommitted or untracked files"
    [ ! -e "$FETCH_MARKER" ]
    rm "$WT/new"
    _step8                                   # control: the shim does see the baseline's fetch
    [ -e "$FETCH_MARKER" ]
}

@test "#944 a separate clone gets the branch, also when it lacks the baseline commit" {
    _markers
    git -C "$SOURCE_DIR" remote add origin https://example.invalid/acme/testproj.git
    WT="$DEVAGENT_TMP/clone"
    git clone -q "$SOURCE_DIR" "$WT"
    git -C "$WT" remote set-url origin https://example.invalid/acme/testproj
    git -C "$WT" checkout -q --detach
    git -C "$SOURCE_DIR" commit -q --allow-empty -m "main moves"
    MAIN_SHA="$(git -C "$SOURCE_DIR" rev-parse main)"
    run git -C "$WT" cat-file -e "$MAIN_SHA"
    [ "$status" -ne 0 ]                      # the fixture: the clone does not have it
    _record_wt "$WT"
    _step8
    [ "$status" -eq 0 ]
    [ "$(_wt_head)" = "$LANE_BR" ]
    [ "$(git -C "$WT" rev-parse HEAD)" = "$MAIN_SHA" ]
    [ -z "$(git -C "$SOURCE_DIR" branch --list 'feat/*')" ]
    [ "$(_head)" = main ]
    [ "$(_ctx worktree_path)" = "$WT" ]
}

@test "#944 step 8 creates the branch in a clone made from source_dir by path" {
    _markers
    WT="$DEVAGENT_TMP/clone"
    git clone -q "$SOURCE_DIR" "$WT"
    git -C "$WT" checkout -q --detach
    _record_wt "$WT"
    _step8
    [ "$status" -eq 0 ]
    [ "$(_wt_head)" = "$LANE_BR" ]
    [ -z "$(git -C "$SOURCE_DIR" branch --list 'feat/*')" ]
    [ "$(_head)" = main ]
}

@test "#944 the ignored-file refusal holds in a recorded worktree" {
    git -C "$SOURCE_DIR" branch withcfg
    track_and_ignore_local_cfg withcfg main
    _lane
    echo withcfg > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    git -C "$WT" checkout -q --detach main
    mv "$SOURCE_DIR/local.cfg" "$WT/local.cfg"
    git -C "$WT" check-ignore -q local.cfg
    _step8
    [ "$status" -ne 0 ]
    [[ "$output" == *"local.cfg"*"is the operator's: do not move, delete or overwrite it"* ]]
    [ "$(cat "$WT/local.cfg")" = OPERATOR ]
    [ "$(_wt_head)" = detached ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 ' ' branch
}

@test "#944 a hand-made worktree already on the computed branch records it and warns about baseline_sha" {
    _lane
    git init -q --bare "$DEVAGENT_TMP/r.git"
    git -C "$SOURCE_DIR" remote add origin "$DEVAGENT_TMP/r.git"
    git -C "$SOURCE_DIR" push -q origin main
    git -C "$WT" checkout -q -b "$LANE_BR"
    _step8
    [ "$status" -eq 0 ]
    [ "$(_ctx branch)" = "$LANE_BR" ]
    [ "$(_top branch)" = "$LANE_BR" ]
    [ -z "$(_ctx baseline_sha 2>/dev/null || true)" ]
    [[ "$output" == *"no baseline_sha is recorded"*"scripts/rebaseline.sh $TEST_PROJECT Issue-1"* ]]
    run "$DEVAGENT_ROOT/scripts/rebaseline.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_ctx baseline_sha)" = "$(git -C "$WT" rev-parse HEAD)" ]
}

@test "#944 an exported GIT_DIR does not redirect step 8 away from the recorded worktree" {
    _lane
    git init -q "$DEVAGENT_TMP/other"
    GIT_DIR="$DEVAGENT_TMP/other/.git" GIT_WORK_TREE="$DEVAGENT_TMP/other" _step8
    # baseline_resolve's own calls still follow GIT_DIR, as today: main is not in that repository
    [ "$status" -eq 1 ]
    [[ "$output" == *"per-issue baseline 'main' does not resolve"* ]]
    [[ "$output" != *"not a live worktree"* ]]
    [ "$(_wt_head)" = detached ]
    git -C "$WT" checkout -q -b "$LANE_BR"
    GIT_DIR="$DEVAGENT_TMP/other/.git" GIT_WORK_TREE="$DEVAGENT_TMP/other" _step8
    [ "$status" -eq 0 ]
    _src_unmoved
}

# _same_as_unrecorded <path>: step 8 with <path> recorded, then the same run with no record,
# must end alike (exit code, source_dir's branch, recorded branch, last log line).
_outcome() {
    printf '%s|%s|%s|%s\n' "$status" "$(_head)" "$(_ctx branch)" \
        "$(grep -E '  branch: ' "$DEVDOC_DIR/Issue-1/checklist.md" | tail -1 | sed 's/^.*  branch: //')"
}
_same_as_unrecorded() {
    local want
    cp -a "$DEVAGENT_TMP" "$BATS_TEST_TMPDIR/before"
    _step8; want="$(_outcome)"
    find "$DEVAGENT_TMP" -mindepth 1 -delete
    cp -a "$BATS_TEST_TMPDIR/before/." "$DEVAGENT_TMP/"
    rm -rf "$BATS_TEST_TMPDIR/before"
    _record_wt "$1"
    _step8
    [ "$(_outcome)" = "$want" ] || { echo "want $want"; echo "got  $(_outcome)"; return 1; }
    [ "$status" -eq 0 ]
}

@test "#944 a record that is source_dir itself branches as with no record" {
    _markers
    _same_as_unrecorded "$SOURCE_DIR"
    [ "$(_head)" = "$LANE_BR" ]
    [ -z "$(_ctx worktree_path)" ]
}

@test "#944 a record that is source_dir itself takes the #1076 reuse path as with no record" {
    _first_run
    _same_as_unrecorded "$SOURCE_DIR"
    [ "$(_head)" = "$LANE_BR" ]
    [ "$(_reused_count)" -eq 1 ]
    [ "$(_ctx worktree_path)" = "$SOURCE_DIR" ]     # reuse never writes worktree_path (#1076)
}

@test "#944 a record that is source_dir itself gets a worktree under use_worktree=true, as with no record" {
    _markers
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.use_worktree" true
    _same_as_unrecorded "$SOURCE_DIR"
    [ "$(_head)" = main ]
    [ "$(_ctx worktree_path)" = "$SOURCE_DIR-wt/issue-1" ]
}

# ---- #843: the baseline fetch is bounded, never prompts, and quotes git ----

# _default843: type and title only, so step 8 cuts from default_baseline (origin/main).
_default843() { _markers; rm "$DEVDOC_DIR/Issue-1/.devagent-baseline"; }

# _dead_origin: origin is configured and answers nothing; the clone has no origin/main.
_dead_origin() { git -C "$SOURCE_DIR" remote add origin "$DEVAGENT_TMP/does-not-exist.git"; }

# _live_origin: a bare origin that has main; the clone has origin/main.
_live_origin() {
    git init -q --bare "$DEVAGENT_TMP/live.git"
    git -C "$SOURCE_DIR" remote add origin "$DEVAGENT_TMP/live.git"
    git -C "$SOURCE_DIR" push -q origin main
}

# _git843 <shell text>: DEVAGENT_GIT becomes a git that runs <shell text> on `fetch`
# (after noting the call in $FETCHED), and the real git otherwise.
_git843() {
    FETCHED="$DEVAGENT_TMP/fetched843"
    printf '%s\n' '#!/usr/bin/env bash' "if [ \"\$1\" = fetch ]; then echo \"\$*\" >> '$FETCHED'" "$1" 'fi' 'exec git "$@"' \
        > "$DEVAGENT_TMP/git843"
    chmod +x "$DEVAGENT_TMP/git843"
    export DEVAGENT_GIT="$DEVAGENT_TMP/git843"
}

# _nothing_cut: the last run refused, and left no branch, no state and no mark behind.
_nothing_cut() {
    [ "$status" -ne 0 ]
    [[ "$output" != *"falling back to HEAD"* ]]
    [ "$(_head)" = main ]
    [ "$(git -C "$SOURCE_DIR" for-each-ref --format='%(refname:short)' refs/heads)" = main ]
    [[ "$(_ctx branch)" != feat/* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 8 ' ' branch
}

# _uncut: undo a cut, so that the next step 8 resolves the baseline again instead of
# taking the #1076 reuse path.
_uncut() {
    git -C "$SOURCE_DIR" checkout -q main
    git -C "$SOURCE_DIR" branch -q -D "$LANE_BR"
    devagent_state_set "$(_STATE)" context.Issue-1.branch ""
    devagent_state_set "$(_STATE)" context.Issue-1.baseline_sha ""
}

@test "#843 a hung baseline fetch refuses within the bound and cuts no branch" {
    _default843; _dead_origin
    _git843 'exec sleep 30'
    local t0=$SECONDS
    DEVAGENT_FETCH_TIMEOUT=2 _step8
    [ $((SECONDS - t0)) -lt 15 ]
    [[ "$output" == *"unreachable (the fetch timed out after 2s; raise DEVAGENT_FETCH_TIMEOUT if the remote is only slow, or load the ssh key or credential helper if it asks for one)"* ]]
    _nothing_cut
}

@test "#843 the baseline fetch runs with GIT_TERMINAL_PROMPT=0" {
    _default843; _live_origin
    _git843 "echo \"prompt=\${GIT_TERMINAL_PROMPT-unset}\" >> '$DEVAGENT_TMP/prompt'"
    run env -u GIT_TERMINAL_PROMPT "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(cat "$DEVAGENT_TMP/prompt")" = "prompt=0" ]
}

@test "#843 without timeout(1) a configured remote is refused" {
    _default843; _live_origin                                     # the ref is in the clone: refused all the same
    load 'lib/doctor-harness'
    curated_path_without timeout
    if command -v timeout; then false; fi
    _git843 ':'
    _step8
    [[ "$output" == *"timeout(1) is not on PATH, so the fetch of 'origin' cannot be bounded"* ]]
    [[ "$output" == *"No branch or worktree was created. Put coreutils' timeout on PATH"* ]]
    [ ! -e "$FETCHED" ]
    _nothing_cut
}

@test "#843 without timeout(1) an unconfigured remote and a local backend still cut the branch" {
    _default843
    load 'lib/doctor-harness'
    curated_path_without timeout
    if command -v timeout; then false; fi
    local want; want="$(git -C "$SOURCE_DIR" rev-parse main)"
    _step8                                                     # origin/main, no such remote: HEAD
    [ "$status" -eq 0 ]
    [[ "$output" == *"falling back to HEAD"* ]]
    [ "$(_ctx baseline_sha)" = "$want" ]
    _uncut
    devagent_config_set "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.code_source.backend" local
    devagent_config_set "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.default_baseline" main
    _step8
    [ "$status" -eq 0 ]
    [ "$(_ctx baseline_sha)" = "$want" ]
}

@test "#843 a bad DEVAGENT_FETCH_TIMEOUT dies before the baseline fetch" {
    _default843; _live_origin
    _git843 ':'
    DEVAGENT_FETCH_TIMEOUT=abc _step8
    [[ "$output" == *"DEVAGENT_FETCH_TIMEOUT must be a positive integer (seconds), got 'abc'"* ]]
    [ ! -e "$FETCHED" ]
    _nothing_cut
}

@test "#843 an auth signal on line 1 of 2 still reads as auth, and git's text is quoted" {
    _default843; _dead_origin
    _git843 "printf '%s\n' 'git@host: Permission denied (publickey).' 'fatal: Could not read from remote repository.' >&2; exit 128"
    _step8
    [[ "$output" == *"authentication"* ]]
    [[ "$output" == *"git: git@host: Permission denied (publickey). | fatal: Could not read from remote repository.); refusing to fall back"* ]]
    _nothing_cut
}

@test "#843 a disabled credential prompt reads as auth" {
    _default843; _dead_origin
    _git843 "echo \"fatal: could not read Username for 'https://github.com': terminal prompts disabled\" >&2; exit 128"
    _step8
    [[ "$output" == *"authentication"* ]]
    [[ "$output" == *"terminal prompts disabled"* ]]
    _nothing_cut
}

@test "#843 a marker ref that a failed fetch could not bring says so" {
    _default843; _dead_origin
    echo origin/feature > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    _step8
    [[ "$output" == *"per-issue baseline 'origin/feature' does not resolve"* ]]
    [[ "$output" == *"the fetch of 'origin' failed ("*"does not appear to be a git repository"*"), so the ref may exist there"* ]]
    _nothing_cut
}

@test "#843 Ctrl-C during the baseline fetch cuts no branch" {
    _default843; _held_origin                                  # a run without the signal cuts the branch
    _git843 "touch '$DEVAGENT_TMP/in-fetch'; sleep 2; exit 0"
    load 'helpers/sigint'
    _sigint_run "$DEVAGENT_TMP/in-fetch" "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ "$INT_RC" = -2 ] || [ "$INT_RC" = 130 ]                  # ended by the signal, not by a refusal
    status="$INT_RC" output="$INT_ERR"
    _nothing_cut
}

# ---- #843: the fetch failed, but the clone has the baseline ref: used, with a warning ----

# _held_origin: a live origin with `main` and `feature`, both fetched; then one more local
# commit on main, so that HEAD is not origin/main. Sets HELD and HELD_FEATURE.
_held_origin() {
    _live_origin
    git -C "$SOURCE_DIR" checkout -q -b feature
    git -C "$SOURCE_DIR" commit -q --allow-empty -m feature
    git -C "$SOURCE_DIR" push -q origin feature
    git -C "$SOURCE_DIR" checkout -q main
    git -C "$SOURCE_DIR" branch -q -D feature
    git -C "$SOURCE_DIR" fetch -q origin
    git -C "$SOURCE_DIR" commit -q --allow-empty -m "local only"
    HELD="$(git -C "$SOURCE_DIR" rev-parse origin/main)"
    HELD_FEATURE="$(git -C "$SOURCE_DIR" rev-parse origin/feature)"
}

# _origin_url <dead|live>: whether origin answers.
_origin_url() {
    local url="$DEVAGENT_TMP/live.git"; [ "$1" = live ] || url="$DEVAGENT_TMP/does-not-exist.git"
    git -C "$SOURCE_DIR" remote set-url origin "$url"
}

# _origin_moves: one more commit on origin's main, made elsewhere. Sets NEW_TIP.
_origin_moves() {
    git clone -q -b main "$DEVAGENT_TMP/live.git" "$DEVAGENT_TMP/other"
    git -C "$DEVAGENT_TMP/other" -c user.email=o@e -c user.name=O commit -q --allow-empty -m newer
    git -C "$DEVAGENT_TMP/other" push -q origin main
    NEW_TIP="$(git -C "$DEVAGENT_TMP/other" rev-parse HEAD)"
}

# _step8_apart: _step8 with stdout in $output and stderr in $stderr.
_step8_apart() {
    run --separate-stderr "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    echo "$output"
    # shellcheck disable=SC2154  # $stderr is set by run --separate-stderr
    echo "$stderr"
}

@test "#843 a dead remote with origin/main in the clone: cut at the last-known commit, with a warning" {
    _default843; _held_origin; _origin_url dead
    _step8_apart
    [ "$status" -eq 0 ]
    [ "$(git -C "$SOURCE_DIR" rev-parse "$LANE_BR")" = "$HELD" ]
    [ "$(_ctx baseline_sha)" = "$HELD" ]
    [ "${lines[0]}" = "$LANE_BR" ]
    [[ "$output" != *"could not refresh"* ]]
    [[ "$stderr" == *"could not refresh 'origin/main' from remote 'origin' ("*"does not appear to be a git repository"*"); using the last-known commit ${HELD:0:7} (committed $(git -C "$SOURCE_DIR" log -1 --date=short --format=%cd "$HELD")), which may be behind"* ]]
    grep -q 'branch: created .*; baseline not refreshed: .*does not appear to be a git repository' "$DEVDOC_DIR/Issue-1/checklist.md"
    local said="$stderr"                                       # then the printed remedy, as printed
    [[ "$said" == *"to pick up newer commits once 'origin' can be fetched, before the first commit: "* ]]
    _origin_url live; _origin_moves
    run_printed "$said" "git -C '[^']*' fetch origin && git -C '[^']*' merge --ff-only origin/main"
    run_printed "$said" "bash '[^']*/scripts/rebaseline\.sh' $TEST_PROJECT Issue-1"
    [ "$(git -C "$SOURCE_DIR" rev-parse HEAD)" = "$NEW_TIP" ]
    [ "$(_head)" = "$LANE_BR" ]
    [ "$(_ctx baseline_sha)" = "$NEW_TIP" ]
}

@test "#843 the printed remedy works in a linked worktree" {
    _default843; _held_origin; _origin_url dead
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.use_worktree" true
    _step8_apart
    [ "$status" -eq 0 ]
    local said="$stderr" wt; wt="$(_ctx worktree_path)"
    [ "$wt" = "$SOURCE_DIR-wt/issue-1" ]
    _origin_url live; _origin_moves
    run_printed "$said" "git -C '[^']*' fetch origin && git -C '[^']*' merge --ff-only origin/main"
    run_printed "$said" "bash '[^']*/scripts/rebaseline\.sh' $TEST_PROJECT Issue-1"
    [ "$(git -C "$wt" rev-parse "$LANE_BR")" = "$NEW_TIP" ]
    [ "$(_ctx baseline_sha)" = "$NEW_TIP" ]
}

@test "#843 in a clone made from source_dir by path the remedy names source_dir and merges nothing" {
    # That clone's origin is source_dir, so its origin/main is source_dir's own main, with
    # the local-only commit: merging it would put the branch on the wrong base (#72).
    _default843; _held_origin
    WT="$DEVAGENT_TMP/clone"
    git clone -q "$SOURCE_DIR" "$WT"
    git -C "$WT" checkout -q --detach
    [ "$(git -C "$WT" rev-parse origin/main)" != "$HELD" ]
    _record_wt "$WT"
    _origin_url dead
    _step8_apart
    [ "$status" -eq 0 ]
    [ "$(git -C "$WT" rev-parse "$LANE_BR")" = "$HELD" ]
    [[ "$stderr" == *"once 'origin' can be fetched: git -C '$SOURCE_DIR' fetch origin, then compare 'origin/main' there with the commit used, ${HELD:0:7}"* ]]
    [[ "$stderr" != *"merge --ff-only"* ]]
    [[ "$stderr" != *"rebaseline.sh"* ]]
}

@test "#843 a fetch that fails on another ref but brought origin/main up to date: no warning" {
    _default843; _held_origin; _origin_moves
    git -C "$DEVAGENT_TMP/other" push -q -f origin HEAD:feature
    touch "$SOURCE_DIR/.git/refs/remotes/origin/feature.lock"  # as another session's fetch holds it
    _quiet_cut "$NEW_TIP"
    [ "$(git -C "$SOURCE_DIR" rev-parse origin/feature)" = "$HELD_FEATURE" ]     # that ref did fail
}

@test "#843 the question after a failed fetch has the same bound and never prompts" {
    _default843; _held_origin
    _git843 'echo "fatal: refused" >&2; exit 1'
    # The same shim, for the ls-remote: it notes its environment and hangs.
    sed -i "2i if [ \"\$1\" = ls-remote ]; then echo \"prompt=\${GIT_TERMINAL_PROMPT-unset}\" >> '$DEVAGENT_TMP/asked'; exec sleep 30; fi" "$DEVAGENT_GIT"
    local t0=$SECONDS
    DEVAGENT_FETCH_TIMEOUT=2 run env -u GIT_TERMINAL_PROMPT "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    [ $((SECONDS - t0)) -lt 15 ]
    [ "$status" -eq 0 ]
    [ "$(cat "$DEVAGENT_TMP/asked")" = "prompt=0" ]            # asked once
    [ "$(_ctx baseline_sha)" = "$HELD" ]
    [[ "$output" == *"could not refresh 'origin/main' from remote 'origin' (the fetch failed; git: fatal: refused); using the last-known commit ${HELD:0:7} "* ]]
}

@test "#843 a held lock on origin/main itself: a warning that quotes git and blames no network" {
    _default843; _held_origin; _origin_moves
    touch "$SOURCE_DIR/.git/refs/remotes/origin/main.lock"
    _step8_apart
    [ "$status" -eq 0 ]
    [ "$(_ctx baseline_sha)" = "$HELD" ]
    # git 2.53 words a held ref lock as "fetching ref <ref> failed: reference already exists"
    [[ "$stderr" =~ "could not refresh 'origin/main' from remote 'origin' (the fetch failed; git: ".*("cannot lock ref"|"fetching ref refs/remotes/origin/main failed: ") ]]
    [[ "$stderr" != *"offline"* ]]
}

@test "#843 a hung fetch with origin/main in the clone: cut within the bound, with a warning" {
    _default843; _held_origin
    _git843 'exec sleep 30'
    local t0=$SECONDS
    DEVAGENT_FETCH_TIMEOUT=2 _step8_apart
    [ $((SECONDS - t0)) -lt 15 ]
    [ "$status" -eq 0 ]
    [ "$(_ctx baseline_sha)" = "$HELD" ]
    [[ "$stderr" == *"could not refresh 'origin/main' from remote 'origin' (the fetch timed out after 2s; "*"using the last-known commit ${HELD:0:7} "* ]]
}

@test "#843 a marker's remote ref in the clone after a failed fetch: used, with a warning" {
    _default843; _held_origin; _origin_url dead
    echo origin/feature > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    [ "$HELD_FEATURE" != "$HELD" ]
    _step8_apart
    [ "$status" -eq 0 ]
    [ "$(_ctx baseline_sha)" = "$HELD_FEATURE" ]
    [[ "$stderr" == *"could not refresh 'origin/feature' from remote 'origin' ("*"using the last-known commit ${HELD_FEATURE:0:7} "* ]]
    [[ "$stderr" == *"once 'origin' can be fetched: git -C '$SOURCE_DIR' fetch origin, then compare 'origin/feature' there with the commit used, ${HELD_FEATURE:0:7}"* ]]
    [[ "$stderr" != *"rebaseline.sh"* ]]                       # it reads only default_baseline
}

@test "#843 baseline_resolve no-fallback warns as the default mode does" {
    _held_origin; _origin_url dead
    local mode
    for mode in '' no-fallback; do
        _brs $mode
        [ "$status" -eq 0 ]
        [[ "$output" == *"could not refresh 'origin/main'"* ]]
        [[ "$output" == *"origin/main|$HELD|0|"* ]]
    done
}

# _quiet_cut <sha>: step 8 cuts at <sha> and neither the output nor the log mentions a refresh.
_quiet_cut() {
    _step8
    [ "$status" -eq 0 ]
    [ "$(_ctx baseline_sha)" = "$1" ]
    [[ "$output" != *"could not refresh"* ]]
    run grep 'not refreshed' "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$status" -eq 1 ]
}

@test "#843 no refresh warning when nothing is stale" {
    _default843; _held_origin; _origin_moves
    local cfg="$HOME/.claude/devagent/config.toml" here; here="$(git -C "$SOURCE_DIR" rev-parse main)"
    _quiet_cut "$NEW_TIP"                                      # (a) a live origin that moved on
    _uncut
    _origin_url dead; _fetch_shim
    devagent_config_set "$cfg" "project.$TEST_PROJECT.default_baseline" main
    git -C "$SOURCE_DIR" remote add main "$DEVAGENT_TMP/does-not-exist.git"
    _quiet_cut "$here"                                         # (b) a local branch, also the name of a dead remote
    [ -e "$FETCH_MARKER" ]; rm "$FETCH_MARKER"
    _uncut
    git -C "$SOURCE_DIR" update-ref refs/heads/origin/zz "$HELD_FEATURE"
    devagent_config_set "$cfg" "project.$TEST_PROJECT.default_baseline" origin/zz
    _quiet_cut "$HELD_FEATURE"                                 # (c) a local branch under a dead remote's name
    [ -e "$FETCH_MARKER" ]; rm "$FETCH_MARKER"
    _uncut
    git -C "$SOURCE_DIR" remote remove origin
    git -C "$SOURCE_DIR" update-ref refs/remotes/origin/main "$HELD"
    devagent_config_set "$cfg" "project.$TEST_PROJECT.default_baseline" origin/main
    _quiet_cut "$HELD"                                         # (d) a left-over ref, no such remote
    [ -e "$FETCH_MARKER" ]; rm "$FETCH_MARKER"
    _uncut
    git -C "$SOURCE_DIR" remote add origin "$DEVAGENT_TMP/does-not-exist.git"
    devagent_config_set "$cfg" "project.$TEST_PROJECT.code_source.backend" local
    echo origin/main > "$DEVDOC_DIR/Issue-1/.devagent-baseline"
    _quiet_cut "$HELD"                                         # (e) a local code backend: no fetch
    [ ! -e "$FETCH_MARKER" ]
}
