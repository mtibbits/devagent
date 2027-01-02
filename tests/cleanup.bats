#!/usr/bin/env bats
load 'helpers/common'
load 'helpers/devdoc-repo'
load 'helpers/devdoc-sync'
load 'lib/file-gate-fixture'
. "${BATS_TEST_DIRNAME}/lib/printed-command.bash"

setup() {
    devagent_test_setup
    # The closeout steps terminal, lessons-learned seeded and the register fixture,
    # all BEFORE the devdoc seed commit (tests/helpers/devdoc-sync.bash).
    sync_closeout_ready "$DEVDOC_DIR/Issue-1"
    ( cd "$SOURCE_DIR" && git checkout -q -b feat/1-x )
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "feat/1-x"
    ( cd "$DEVDOC_DIR" \
      && git -c init.defaultBranch=main init -q \
      && git config user.email t@example.com \
      && git config user.name Test \
      && git add . \
      && git commit -q -m "seed" )
    # Local main branch in source repo for the checkout.
    ( cd "$SOURCE_DIR" && git branch -f main )
}
# #735: cleanup starts the actuals rebuild detached; wait for it (bounded) so no
# test leaves a process writing into a removed tmp dir.
_wait_rebuild() {
    local pidf="$HOME/.claude/devagent/actuals-rebuild.pid" pid n=0
    [ -f "$pidf" ] || return 0
    pid="$(cat "$pidf")"
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 600 ]; do sleep 0.1; n=$((n + 1)); done
}
teardown() { _wait_rebuild; devagent_test_teardown; }

# #735: the [archive] tests reach the actuals rebuild, whose milestones run
# dispatches the project's github issue_source: stub it, and catch any real CLI.
_stub_backends() {
    . "$BATS_TEST_DIRNAME/helpers/wbs-tracker.bash"
    export WBS_STUB_ROOT="$DEVAGENT_TMP"
    export DEVAGENT_ISSUE_BACKEND_DIR="$DEVAGENT_TMP/backends"
    export DEVAGENT_CODE_BACKEND_DIR="$DEVAGENT_TMP/code-backends"
    wbs_tracker_install_stub "$DEVAGENT_ISSUE_BACKEND_DIR"
    wbs_mr_install_stub "$DEVAGENT_CODE_BACKEND_DIR"
    wbs_tracker_install_shims "$DEVAGENT_TMP/shims" "$DEVAGENT_TMP/network.log"
    export PATH="$DEVAGENT_TMP/shims:$PATH"
}

# #611: a line staged for the PROJECT layer (the devdoc register the setup committed).
stage_in_project_layer() {
    bash "$DEVAGENT_ROOT/scripts/promote-potholes.sh" "$TEST_PROJECT" "$DEVDOC_DIR/Issue-1" \
        --add --layer project "Docs / edit-neighborhood hygiene" "- a neutral line (Issue-1)."
}

@test "cleanup.sh switches source tree to main, commits devdoc, clears active_issue" {
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    cur="$( cd "$SOURCE_DIR" && git rev-parse --abbrev-ref HEAD )"
    [ "$cur" = "main" ]
    n=$( cd "$DEVDOC_DIR" && git rev-list --count HEAD )
    [ "$n" -ge 2 ]
    grep -q '^active_issue *= *""' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

@test "cleanup.sh skips devdoc commit when commit_devdoc=false" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.commit_devdoc" false
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    n=$( cd "$DEVDOC_DIR" && git rev-list --count HEAD )
    [ "$n" -eq 1 ]
}

@test "cleanup names the PINNED issue (not the shared slot) in the devdoc commit (#331)" {
    # Shared slot stays Issue-1; a pinned session cleans up Issue-2. The devdoc
    # commit message (from issue_arg) must name Issue-2 — before the fix issue_arg
    # was arg→SHARED state = Issue-1, naming the other session's issue.
    mkdir -p "$DEVDOC_DIR/Issue-2"
    sed 's/Issue-1/Issue-2/' "$DEVDOC_DIR/Issue-1/checklist.md" > "$DEVDOC_DIR/Issue-2/checklist.md"
    seed_lessons_learned "$DEVDOC_DIR/Issue-2"   # #594: inherits lessonslearned [x]
    DEVAGENT_ACTIVE_ISSUE=Issue-2 run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    msg="$( cd "$DEVDOC_DIR" && git log -1 --format='%s' )"
    [[ "$msg" == *"Issue-2"* ]]
    [[ "$msg" != *"Issue-1 cleanup"* ]]
}

@test "cleanup.sh commits an entirely-untracked (fresh) issue dir (#140)" {
    # A fresh Issue-2 dir created this cycle is fully untracked; with
    # commit_devdoc=true the auto-commit must still see it (the old tracked-only
    # diff guard was blind to untracked files).
    mkdir -p "$DEVDOC_DIR/Issue-2"
    sed 's/Issue-1/Issue-2/' "$DEVDOC_DIR/Issue-1/checklist.md" > "$DEVDOC_DIR/Issue-2/checklist.md"
    seed_lessons_learned "$DEVDOC_DIR/Issue-2"   # #594: inherits lessonslearned [x]
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" active_issue "Issue-2"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" issue_dir "$DEVDOC_DIR/Issue-2"
    before=$( cd "$DEVDOC_DIR" && git rev-list --count HEAD )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-2
    [ "$status" -eq 0 ]
    after=$( cd "$DEVDOC_DIR" && git rev-list --count HEAD )
    [ "$after" -eq $((before + 1)) ]
    # the previously-untracked dir is now tracked and the tree is clean
    ( cd "$DEVDOC_DIR" && git ls-files --error-unmatch Issue-2/checklist.md )
    [ -z "$( cd "$DEVDOC_DIR" && git status --porcelain )" ]
}

@test "cleanup.sh reconciles the WBS leaf for the completed issue to [x]" {
    # Mark every step except step 23 done in the seeded checklist;
    # cleanup will mark step 23 itself, then call wbs update.
    sed -i 's/^- \[ \]\([ ]*\([0-9]*\)\.\)/- [x]\1/' \
        "$DEVDOC_DIR/Issue-1/checklist.md"
    # Re-mark step 23 as pending so cleanup has work to do.
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' '
    # Seed a WBS with the issue's leaf in-progress.
    cat > "$DEVDOC_DIR/WBS.md" <<EOF
# $TEST_PROJECT WBS

- [ ] Plan {est: 1w}
  - [~] Working leaf {issue: Issue-1, est: 1w}
EOF
    ( cd "$DEVDOC_DIR" && git add -A && \
        git -c user.email=t@x -c user.name=t commit -q -m "seed wbs" )
    # #703: the config's issue_source is a tracker source; a stub backend
    # reports Issue-1 closed (no real gh call).
    . "$BATS_TEST_DIRNAME/helpers/wbs-tracker.bash"
    export WBS_STUB_ROOT="$DEVAGENT_TMP"
    export DEVAGENT_ISSUE_BACKEND_DIR="$DEVAGENT_TMP/backends"
    wbs_tracker_install_stub "$DEVAGENT_ISSUE_BACKEND_DIR"
    printf '1\tdone\n' > "$DEVAGENT_TMP/state-list.github"
    # a github source needs `gh` on PATH to be looked up (no gh means "no
    # lookup", as on a gh-less box); the shim proves the stub made no call
    wbs_tracker_install_shims "$DEVAGENT_TMP/shims" "$DEVAGENT_TMP/network.log"
    PATH="$DEVAGENT_TMP/shims:$PATH" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ ! -e "$DEVAGENT_TMP/network.log" ]
    # cleanup marks its own step 23, then calls wbs update, which takes
    # the tracker's closed state and flips the leaf to [x].
    grep -qxF -- '  - [x] Working leaf {issue: Issue-1, est: 1w, status_src: tracker}' "$DEVDOC_DIR/WBS.md"
}

@test "cleanup.sh soft-passes when no WBS.md exists (--if-exists)" {
    # No WBS.md in this fixture by default — cleanup should not fail
    # nor warn.
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"wbs reconcile failed"* ]]
}

@test "cleanup.sh clears per-issue keys (mr_url/baseline_sha/revision) (#98)" {
    f="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" set "$f" mr_url "https://example.com/pr/9"
    python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" set "$f" baseline_sha "abc123"
    python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" set-int "$f" revision 3
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -qE '^mr_url = ""$' "$f"
    grep -qE '^baseline_sha = ""$' "$f"
    grep -qE '^revision = 1$' "$f"
    # Quoted "24" is deliberate: cleanup re-sets last_step via the string-typed
    # state_set AFTER the clear, preserving today's stored form exactly.
    grep -qE '^last_step = "24"$' "$f"
}

@test "#1363 cleanup.sh empties the verified head, how it was recorded and the preship pin" {
    f="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    devagent_state_set "$f" verified_head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    devagent_state_set "$f" verified_by forward
    devagent_state_set "$f" preship_pin_head bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    # The project-level lines themselves: state_issue_get could answer from elsewhere.
    grep -E '^(verified_|preship_pin_head)' "$f" >&2
    grep -qxF 'verified_head = ""' "$f"
    grep -qxF 'verified_by = ""' "$f"
    grep -qxF 'preship_pin_head = ""' "$f"
}

@test "cleanup.sh garbage-collects the issue's [context] snapshot (#98 review m4)" {
    f="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" set "$f" context.Issue-1.branch "feat/1-x"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    run python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" get "$f" context.Issue-1.branch
    [ "$status" -ne 0 ]
}

@test "cleanup.sh GCs the snapshot when \$2 is the issue-dir PATH (#98 redmr MIN-3)" {
    f="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" set "$f" context.Issue-1.branch "feat/1-x"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" "$DEVDOC_DIR/Issue-1"
    [ "$status" -eq 0 ]
    run python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" get "$f" context.Issue-1.branch
    [ "$status" -ne 0 ]
}

@test "cleanup 1 reaches the GC block: [context.Issue-1] is gone and active_issue is cleared (#1098)" {
    f="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" set "$f" context.Issue-1.branch "feat/1-x"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" 1
    [ "$status" -eq 0 ]
    run python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" get "$f" context.Issue-1.branch
    [ "$status" -ne 0 ]
    grep -q '^active_issue *= *""' "$f"
    [ -z "$(python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" list-keys "$f" context | grep -x 1)" ]
}

@test "cleanup.sh blocks when lessonslearned is pending (#231)" {
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 22 ' '
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *lessonslearned* ]]
    # fail-closed: no side effects — step 23 still pending, branch unchanged
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' ' cleanup
    [ "$( cd "$SOURCE_DIR" && git rev-parse --abbrev-ref HEAD )" = "feat/1-x" ]
}

@test "cleanup.sh proceeds when lessonslearned is skipped [-] (#231)" {
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 22 '-'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
}

@test "cleanup.sh proceeds when the checklist has no lessonslearned step (#231)" {
    delete_step "$DEVDOC_DIR/Issue-1/checklist.md" 22
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
}

# --- #242: generalized closeout gate ----------------------------------------

@test "cleanup dies naming ALL non-terminal closeout steps (#242)" {
    # Re-pend 17 and 18 (setup marked them [x]); 19 stays [x].
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 20 ' '
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 21 ' '
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT"
    [ "$status" -ne 0 ]
    [[ "$output" == *"updatewbs:[ ]"* ]]
    [[ "$output" == *"impact:[ ]"* ]]
    # No side effect ran: step 23 unmarked, source repo still on the branch.
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' ' cleanup
    [ "$(cd "$SOURCE_DIR" && git branch --show-current)" = "feat/1-x" ]
}

@test "cleanup proceeds when closeout steps are [x]/[-] mixed (#242)" {
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 20 '-'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
}

@test "cleanup: absent closeout steps do not gate (#242)" {
    delete_step "$DEVDOC_DIR/Issue-1/checklist.md" 20
    delete_step "$DEVDOC_DIR/Issue-1/checklist.md" 21
    delete_step "$DEVDOC_DIR/Issue-1/checklist.md" 22
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
}

@test "cleanup.sh removes the issue's keyed analyze build dirs, sparing siblings (#351)" {
    key="$(printf '%s-%s' "$TEST_PROJECT" "Issue-1" | tr -c 'A-Za-z0-9' '-')"
    mkdir -p "$SOURCE_DIR/build-$key" "$SOURCE_DIR/build-$key-asan" "$SOURCE_DIR/build-$key-tsan"
    # A different issue's dir whose key is a PREFIX (Issue-1 vs Issue-10) must survive.
    mkdir -p "$SOURCE_DIR/build-${TEST_PROJECT}-Issue-10-asan"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ ! -d "$SOURCE_DIR/build-$key" ]
    [ ! -d "$SOURCE_DIR/build-$key-asan" ]
    [ ! -d "$SOURCE_DIR/build-$key-tsan" ]
    [ -d "$SOURCE_DIR/build-${TEST_PROJECT}-Issue-10-asan" ]   # prefix guard: not wiped
}

@test "unpinned cleanup of a NON-active issue leaves the shared slot intact (#417)" {
    # Shared slot owns Issue-1 (from setup) with its live top-level branch context.
    # Clean a DIFFERENT issue (Issue-2) from an UNPINNED session: the shared slot
    # and Issue-1's context must survive (the old guard keyed on pin-absence and
    # wiped them).
    mkdir -p "$DEVDOC_DIR/Issue-2"
    cp "$DEVDOC_DIR/Issue-1/checklist.md" "$DEVDOC_DIR/Issue-2/checklist.md"
    seed_lessons_learned "$DEVDOC_DIR/Issue-2"   # #594: inherits lessonslearned [x]
    ( cd "$DEVDOC_DIR" && git add . && git commit -q -m "seed Issue-2" )
    unset DEVAGENT_ACTIVE_ISSUE
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-2
    [ "$status" -eq 0 ]
    # active_issue pointer + Issue-1's top-level branch mirror untouched.
    grep -q '^active_issue *= *"Issue-1"' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    grep -q '^branch *= *"feat/1-x"' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "#418: cleanup clears+stamps+resets in ONE transaction — no crash window" {
    # Shim python3 to log every _toml.py argv, then exec the real interpreter.
    REAL_PY="$(command -v python3)"
    mkdir -p "$DEVAGENT_TMP/shim"
    cat > "$DEVAGENT_TMP/shim/python3" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$DEVAGENT_TMP/toml-calls.log"
exec "$REAL_PY" "\$@"
SH
    chmod +x "$DEVAGENT_TMP/shim/python3"
    : > "$DEVAGENT_TMP/toml-calls.log"
    PATH="$DEVAGENT_TMP/shim:$PATH" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    # ONE transact carries BOTH the pointer clear (active_issue) AND the per-issue
    # reset (branch) — proving the clear+set is a single atomic call, not two.
    fused="$(grep 'transact' "$DEVAGENT_TMP/toml-calls.log" | grep 'active_issue' | grep 'branch')"
    [ -n "$fused" ]
    # The old separate set-many writing active_issue is gone.
    run bash -c "grep -c 'set-many .*active_issue' '$DEVAGENT_TMP/toml-calls.log'"
    [ "$output" -eq 0 ]
    # Behavior unchanged: pointer cleared + closeout stamped.
    grep -q '^active_issue *= *""' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    grep -q '^last_step_name *= *"cleanup"' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "#586: cleanup DIES before the tree restore when a promotion claim is unbacked" {
    printf '%s\n' '- 2026-08-01 10:00  lessonslearned: lessonsLearned.md written: 4 entries; 2 patterns promoted to potholes register' \
        >> "$DEVDOC_DIR/Issue-1/checklist.md"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"CLAIMS a register promotion"* ]]
    # died BEFORE the side effect: the tree is still on the issue branch
    cur="$( cd "$SOURCE_DIR" && git rev-parse --abbrev-ref HEAD )"
    [ "$cur" = "feat/1-x" ]
}

@test "#586/#611: cleanup drains a PENDING promotion after the restore, committing the devdoc register ITSELF, then its own devdoc commit carries the rest" {
    stage_in_project_layer
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -q 'a neutral line (Issue-1).' "$DEVDOC_DIR/templates/potholes.md"
    run bash -c "cd '$DEVDOC_DIR' && git log -2 --format='%s|%ae'"
    [ "${lines[0]}" = "devdoc: Issue-1 cleanup|devagent@local" ]
    [ "${lines[1]}" = "chore: promote pothole-register entries from #1|t@example.com" ]
    run bash -c "cd '$DEVDOC_DIR' && git show --stat --format= HEAD"
    [[ "$output" != *"templates/potholes.md"* ]]           # never via cleanup's git add -A
    run bash -c "cd '$DEVDOC_DIR' && git show --stat --format= HEAD~1"
    [[ "$output" == *"templates/potholes.md"* ]]
    cur="$( cd "$SOURCE_DIR" && git rev-parse --abbrev-ref HEAD )"
    [ "$cur" = "main" ]
    grep -q '^status: applied' "$DEVDOC_DIR/Issue-1/potholes-promotion.md"
}

@test "#611: end-to-end on a FRESH project with no layer file — --add then cleanup bootstraps, lands and commits in one run" {
    rm -f "$DEVDOC_DIR/templates/potholes.md"; ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "no register" )
    stage_in_project_layer
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ -f "$DEVDOC_DIR/templates/potholes.md" ]
    grep -q 'a neutral line (Issue-1).' "$DEVDOC_DIR/templates/potholes.md"
    run bash -c "cd '$DEVDOC_DIR' && git log --format=%s | grep -c 'promote pothole-register'"
    [ "$output" = "1" ]
    run bash -c "cd '$DEVDOC_DIR' && git status --porcelain"
    [ -z "$output" ]
}

@test "#586/#611: a DEFERRED drain (dirty register) warns and completes cleanup" {
    stage_in_project_layer
    printf '%s\n' '- foreign (Issue-3).' >> "$DEVDOC_DIR/templates/potholes.md"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]                       # a deferral is not a failure
    [[ "$output" == *pending* ]]
    [[ "$output" == *"--drop"* ]]             # #612: the multi-cause message names the op-validation close too
    [[ "$output" == *"register-contract violation"* ]]   # #613: and the file-contract class, with its by-hand remedy
    grep -q '^status: pending' "$DEVDOC_DIR/Issue-1/potholes-promotion.md"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    # #611 review: the DEFERred layer file is NOT swept by cleanup's own devdoc commit
    run bash -c "cd '$DEVDOC_DIR' && git log -1 --format=%s"
    [ "$output" = "devdoc: Issue-1 cleanup" ]
    run bash -c "cd '$DEVDOC_DIR' && git show --stat --format= HEAD"
    [[ "$output" != *"templates/potholes.md"* ]]
    run bash -c "cd '$DEVDOC_DIR' && git status --porcelain -- templates/potholes.md"
    [[ "$output" == " M templates/potholes.md" ]]            # the foreign edit is still theirs to commit
}

@test "#611: commit_devdoc=false → the drain DEFERS naming the flag and cleanup completes without any devdoc commit" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.commit_devdoc" false
    stage_in_project_layer
    before="$(cd "$DEVDOC_DIR" && git rev-parse HEAD)"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *commit_devdoc* ]]
    [ "$(cd "$DEVDOC_DIR" && git rev-parse HEAD)" = "$before" ]
}

@test "#611/#749: a FAILED layer lookup warns but still commits only the owned paths, never the layer" {
    devagent_config_set "$HOME/.claude/devagent/config.toml" paths.potholes_workflow "relative/wf.md"   # relative global key → resolver dies
    printf '%s\n' '- foreign (Issue-3).' >> "$DEVDOC_DIR/templates/potholes.md"
    before="$(cd "$DEVDOC_DIR" && git rev-parse HEAD)"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"register layer lookup failed"*"still takes only Issue-1's owned paths"* ]]
    [[ "$output" != *"REFUSED"* ]] || false
    [ "$(cd "$DEVDOC_DIR" && git rev-list --count "$before"..HEAD)" -eq 1 ]
    run git -C "$DEVDOC_DIR" show --name-only --format= HEAD
    [[ "$output" == *"Issue-1/checklist.md"* ]]
    [[ "$output" != *"potholes.md"* ]] || false
    run bash -c "cd '$DEVDOC_DIR' && git status --porcelain -- templates/potholes.md"
    [[ "$output" == " M templates/potholes.md" ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

@test "#611: cleanup's own devdoc commit never sweeps a dirty file OUTSIDE devdoc_dir (a workflow register at the repo root)" {
    parent="$DEVAGENT_TMP/devdoc"
    rm -rf "$DEVDOC_DIR/.git"
    ( cd "$parent" && git -c init.defaultBranch=main init -q && git config user.email t@example.com && git config user.name Test && git add -A && git commit -q -m seed )
    printf '# stray edit\n' > "$parent/templates-wf.md"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    run bash -c "cd '$parent' && git status --porcelain"
    [[ "$output" == *"?? templates-wf.md"* ]]                # still untracked, not committed
    run bash -c "cd '$parent' && git log -1 --format=%s"
    [ "$output" = "devdoc: Issue-1 cleanup" ]
}

# --- #595: the oneshot no-repo-diff boundary gate -----------------------------

# A genuine oneshot issue: the real template's rows (0/9/11/23/24) with
# everything before cleanup terminal, so cleanup IS the current step. Built by
# the checklist-init.sh SUBPROCESS, never by sourcing checklist_init here.
make_oneshot_issue() {
    local d="$DEVDOC_DIR/Issue-1" s
    rm -f "$d/checklist.md"
    ISSUE_ID=Issue-1 bash "$DEVAGENT_ROOT/scripts/checklist-init.sh" --template oneshot --project "$TEST_PROJECT" "$d"
    for s in 0 9 11 23; do mark_step "$d/checklist.md" "$s" x; done
    ( cd "$SOURCE_DIR" && git checkout -q main \
      && git update-ref refs/remotes/origin/main "$(git rev-parse main)" )
}

@test "cleanup REFUSES a oneshot with an unpublished commit (#595 AC1)" {
    make_oneshot_issue
    ( cd "$SOURCE_DIR" && echo x > f.txt && git add f.txt \
      && git commit -q -m "the oneshot committed" )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"oneshot boundary VIOLATED"* ]]
    [[ "$output" == *"--retier standard"* ]]
    # Refused BEFORE any side effect: step unmarked, devdoc untouched, so the
    # re-run after a retier starts clean.
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 24 ' ' cleanup
    n=$( cd "$DEVDOC_DIR" && git rev-list --count HEAD )
    [ "$n" -eq 1 ]
}

@test "cleanup REFUSES a oneshot with a dirty tree (#595 AC1)" {
    make_oneshot_issue
    ( cd "$SOURCE_DIR" && echo changed >> README.md )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"oneshot boundary VIOLATED"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 24 ' ' cleanup
}

@test "cleanup REFUSES on indeterminate — fail-safe (#595 AC3)" {
    make_oneshot_issue
    ( cd "$SOURCE_DIR" && git update-ref -d refs/remotes/origin/main )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"INDETERMINATE"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 24 ' ' cleanup
}

@test "cleanup COMPLETES a clean oneshot (#595 AC2)" {
    make_oneshot_issue
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 24 x cleanup
}

@test "a bare cleanup re-run after a clean oneshot close still completes (#595 redmr M1)" {
    # After state_cleanup_finish active_issue is "" and issue_dir is left
    # standing; pre-#595 a bare re-run completed on that slot, and the gate
    # must not turn it into 'could not RUN (rc=1)'.
    make_oneshot_issue
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [[ "$output" != *"could not RUN"* ]]
    [[ "$output" == *"oneshot-zerodiff: clean"* ]]
}

@test "cleanup COMPLETES an acknowledged oneshot, loudly (#595 seam)" {
    make_oneshot_issue
    printf 'deploy target, not git-measurable\n' \
        > "$DEVDOC_DIR/Issue-1/.devagent-oneshot-ack"
    ( cd "$SOURCE_DIR" && echo x > f.txt && git add f.txt && git commit -q -m c )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"NOT CHECKED"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 24 x cleanup
}

@test "a standard-tier cleanup spawns no checker at all (#595 AC2, r1 SE1/SE2)" {
    # The positive-capability control (register Issue-107), and the tier read
    # lives in cleanup.sh, so a non-oneshot close must not gain even the
    # checker's n/a line.
    grep -q '^Template: standard$' "$DEVDOC_DIR/Issue-1/checklist.md"
    ( cd "$SOURCE_DIR" && echo dirty >> README.md )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"oneshot-zerodiff"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

@test "an --auto chain STOPS on the oneshot boundary refusal (#595 U3)" {
    make_oneshot_issue
    ( cd "$SOURCE_DIR" && echo x > f.txt && git add f.txt \
      && git commit -q -m "the oneshot committed" )
    run "$DEVAGENT_ROOT/scripts/next.sh" "$TEST_PROJECT" --auto
    [ "$status" -ne 0 ]
    [[ "$output" == *"step 24 (cleanup), script-backed"* ]]
    [[ "$output" == *"oneshot boundary VIOLATED"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 24 ' ' cleanup
}

# --- #594: the lessons-lint gate (keyed on the FILE, not the glyph) ------------

@test "cleanup REFUSES a red lessonsLearned.md, naming file and finding, before any side effect (#594)" {
    seed_red_lessons "$DEVDOC_DIR/Issue-1"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"Issue-1/lessonsLearned.md"* ]]
    [[ "$output" == *"entry has no tag"* ]]
    [[ "$output" == *"(#594)"* ]]
    # The die precedes the tree restore: still on the issue branch, 23 unmarked.
    [ "$(cd "$SOURCE_DIR" && git branch --show-current)" = "feat/1-x" ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' ' cleanup
}

@test "cleanup REFUSES lessonslearned [x] with NO lessonsLearned.md: a missing input is a failure (#594)" {
    rm -f "$DEVDOC_DIR/Issue-1/lessonsLearned.md"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"no lessonsLearned.md"* ]]
    [ "$(cd "$SOURCE_DIR" && git branch --show-current)" = "feat/1-x" ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' ' cleanup
}

@test "cleanup proceeds when lessonslearned is skipped [-] and the file is absent (#594 skip seam)" {
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 22 '-'
    rm -f "$DEVDOC_DIR/Issue-1/lessonsLearned.md"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

@test "cleanup REFUSES a red lessonsLearned.md even under a [-] glyph: the gate is keyed on the file (#594)" {
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 22 '-'
    seed_red_lessons "$DEVDOC_DIR/Issue-1"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"entry has no tag"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' ' cleanup
}

@test "cleanup passes a lint-clean lessonsLearned.md and the closeout is unchanged (#594)" {
    before=$( cd "$DEVDOC_DIR" && git rev-list --count HEAD )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"lessons-lint"* ]]
    [ "$( cd "$DEVDOC_DIR" && git rev-list --count HEAD )" -eq $((before + 1)) ]
    [ "$(cd "$SOURCE_DIR" && git branch --show-current)" = "main" ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

@test "the refusal's FIRST remedy works end to end: tag the entry, re-run, the closeout lands (#594)" {
    seed_red_lessons "$DEVDOC_DIR/Issue-1"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    # The message names the remedy it is about to be held to.
    [[ "$output" == *"- Tags: ["* ]]
    [[ "$output" == *"actionable reference norm pattern"* ]]
    # Execute it literally: an indented Tags line under the flat entry.
    printf '%s\n' '  - Tags: [pattern]' >> "$DEVDOC_DIR/Issue-1/lessonsLearned.md"
    before=$( cd "$DEVDOC_DIR" && git rev-list --count HEAD )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$( cd "$DEVDOC_DIR" && git rev-list --count HEAD )" -eq $((before + 1)) ]
    [[ "$( cd "$DEVDOC_DIR" && git log -1 --format='%s' )" == *"Issue-1"* ]]
    ( cd "$DEVDOC_DIR" && git ls-files --error-unmatch Issue-1/lessonsLearned.md )
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

@test "cleanup proceeds with NO lessonslearned row and no file: the glyph read is errexit-safe (#594)" {
    delete_step "$DEVDOC_DIR/Issue-1/checklist.md" 22
    rm -f "$DEVDOC_DIR/Issue-1/lessonsLearned.md"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

@test "cleanup REFUSES when the lessons lint COULD NOT RUN: an unproven invariant does not close (#594)" {
    devagent_stub stub-lint "stub: cannot lint" 2
    LESSONS_LINT="$DEVAGENT_STUB_BIN/stub-lint" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not lint"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' ' cleanup
}

@test "the refusal's DE-SCOPING remedy works end to end: --by-name marks [-], the closeout lands (#594 review L1)" {
    # The skip remedy is a product surface like the first one: printed as a
    # pasteable command, so it is held to running as printed. Without --by-name
    # checklist-mark reads "lessonslearned" as a step NUMBER and exits 1.
    rm -f "$DEVDOC_DIR/Issue-1/lessonsLearned.md"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [[ "$output" == *"checklist-mark --by-name"* ]]
    # Execute it literally, through the script the slash command wraps.
    run "$DEVAGENT_ROOT/scripts/checklist-mark.sh" --by-name "$DEVDOC_DIR/Issue-1" lessonslearned -
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 22 '-' lessonslearned
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

# ---- #885: self-marks by name -----------------------------------------------
@test "#885 cleanup marks its row by name on a checklist whose row number differs" {
    # A row inserted before updatewbs leaves cleanup at 24 (setup marked 20-22 [x];
    # the shift keeps their glyphs).
    shift_steps_from "$DEVDOC_DIR/Issue-1/checklist.md" updatewbs
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"refusing to mark"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 24 x cleanup
}

@test "#885 cleanup refuses while mergemr is [?], naming /devagent:mergemr" {
    # A mergemr row waiting on the PR (setup marked updatewbs..lessonslearned [x]; the
    # shift keeps their glyphs and leaves cleanup at 24).
    shift_steps_from "$DEVDOC_DIR/Issue-1/checklist.md" updatewbs
    sed -i -E 's/^(- \[.\] 19\. mergetoall)$/\1\n- [?] 20. mergemr/' "$DEVDOC_DIR/Issue-1/checklist.md"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 20 '?' mergemr
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"closeout steps not terminal: mergemr:[?]"* ]]
    [[ "$output" == *"run /devagent:mergemr first"* ]]
    # No side effect ran: cleanup unmarked, source repo still on the branch.
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 24 ' ' cleanup
    [ "$(cd "$SOURCE_DIR" && git branch --show-current)" = "feat/1-x" ]
}

@test "#885 a migrated checklist advances ship → mergemr → cleanup, each script marking by name" {
    # The setup's checklist is in the #558 scheme (closeout 20-23, no mergemr row).
    # Migrating it inserts mergemr at 20 and moves cleanup to 24; each script then
    # finds its own row by name. Zero-diff branch: ship auto-skips [-], so mergemr
    # takes rule 1 ([-], no PR) and nothing reaches a backend.
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    local state="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    run bash "$DEVAGENT_ROOT/scripts/migrate-checklist-numbering.sh" "$DEVDOC_DIR/Issue-1"
    [ "$status" -eq 0 ]
    [[ "$output" == *"+mergemr"* ]]
    assert_step "$cl" 20 ' ' mergemr
    assert_step "$cl" 24 ' ' cleanup
    devagent_state_set "$state" baseline_sha "$(git -C "$SOURCE_DIR" rev-parse feat/1-x)"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$cl" 18 '-' ship
    run "$DEVAGENT_ROOT/scripts/mergemr.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$cl" 20 '-' mergemr
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"refusing to mark"* ]]
    assert_step "$cl" 24 x cleanup
    assert_step "$cl" 21 x updatewbs
}

# --- #731: the transcript archive runs at cleanup when [archive] is configured ---

# _seed_transcript: one Claude Code session under a fixture CLAUDE_CONFIG_DIR.
_seed_transcript() {
    export CLAUDE_CONFIG_DIR="$DEVAGENT_TMP/claude"
    mkdir -p "$CLAUDE_CONFIG_DIR/projects/c--src-x"
    printf '%s\n' '{"type":"assistant","sessionId":"S","message":{"id":"m1","usage":{"input_tokens":1},"content":[]}}' \
        > "$CLAUDE_CONFIG_DIR/projects/c--src-x/S.jsonl"
}

@test "cleanup.sh archives transcripts when [archive] is configured (#731)" {
    _seed_transcript
    _stub_backends
    printf '\n[archive]\ntranscripts_dir = "%s"\nhost_id = "h1"\n' "$DEVAGENT_TMP/archive" \
        >> "$HOME/.claude/devagent/config.toml"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ -f "$DEVAGENT_TMP/archive/h1/c--src-x/S.jsonl.gz" ]
    [ -f "$DEVAGENT_TMP/archive/h1/last-run" ]
    [[ "$output" == *"h1: new 1, grown 0, unchanged 0, diverged 0, excluded 0"* ]]
}

# _prepend_config: put top-level keys before every table header of config.toml.
_prepend_config() {
    local cfg="$HOME/.claude/devagent/config.toml"
    { printf '%s\n' "$1"; cat "$cfg"; } > "$cfg.new" && mv "$cfg.new" "$cfg"
}

@test "cleanup.sh archives when [archive] is written as dotted keys (#731)" {
    _seed_transcript
    _stub_backends
    _prepend_config "archive.transcripts_dir = \"$DEVAGENT_TMP/archive\"
archive.host_id = \"h1\""
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ -f "$DEVAGENT_TMP/archive/h1/c--src-x/S.jsonl.gz" ]
    [[ "$output" == *"h1: new 1, grown 0, unchanged 0, diverged 0, excluded 0"* ]]
}

@test "cleanup.sh archives when [archive] is written as an inline table (#731)" {
    _seed_transcript
    _stub_backends
    _prepend_config "archive = { transcripts_dir = \"$DEVAGENT_TMP/archive\", host_id = \"h1\" }"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ -f "$DEVAGENT_TMP/archive/h1/c--src-x/S.jsonl.gz" ]
    [[ "$output" == *"h1: new 1, grown 0, unchanged 0, diverged 0, excluded 0"* ]]
}

@test "cleanup.sh warns once and completes when the archive fails (#731)" {
    _seed_transcript
    _stub_backends
    printf '\n[archive]\ntranscripts_dir = "%s"\nhost_id = "h1"\n' "$DEVDOC_DIR/archive" \
        >> "$HOME/.claude/devagent/config.toml"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -c 'cleanup: transcript archive failed (non-fatal)')" -eq 1 ]
    [[ "$output" == *"is inside a git work tree"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    grep -q '^active_issue *= *""' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ ! -e "$DEVDOC_DIR/archive" ]
}

@test "cleanup.sh does not archive without [archive] (#731)" {
    _seed_transcript
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"archive-transcripts"* ]]
    [[ "$output" != *"transcript archive"* ]]
    [ -z "$(find "$DEVAGENT_TMP" -name last-run)" ]
}

# --- #749: cleanup commits only the paths it owns -----------------------------

@test "#749: cleanup's commit holds only the issue dir (subdirectory fixture)" {
    devdoc_parent_repo_fixture
    printf 'edit
' >> "$DEVDOC_DIR/Issue-2/checklist.md"                     # another issue's dirt
    mkdir -p "$DEVDOC_DIR/Captures/c1"; printf 'draft
' > "$DEVDOC_DIR/Captures/c1/draft.md"   # a fresh capture
    printf 'staged
' >> "$DEVDOC_REPO/proj2/Issue-9/checklist.md"           # another project's STAGED edit
    ( cd "$DEVDOC_REPO" && git add proj2/Issue-9/checklist.md )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    run git -C "$DEVDOC_REPO" show --name-only --format= HEAD
    [ -n "$output" ]
    [ -z "$(printf '%s
' "$output" | grep -v '^testproj/Issue-1/')" ]
    run git -C "$DEVDOC_REPO" status --porcelain --untracked-files=all
    [[ "$output" == *" M testproj/Issue-2/checklist.md"* ]]
    [[ "$output" == *"?? testproj/Captures/c1/draft.md"* ]]
    [[ "$output" == *"M  proj2/Issue-9/checklist.md"* ]]
}

@test "#749: cleanup's commit carries WBS.md when it changed, and a hand edit with it" {
    sed -i 's/^- \[ \]\([ ]*\([0-9]*\)\.\)/- [x]\1/' "$DEVDOC_DIR/Issue-1/checklist.md"
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' '
    printf '%s
' "# $TEST_PROJECT WBS" '' '- [ ] Plan {est: 1w}' '  - [~] Working leaf {issue: Issue-1, est: 1w}' > "$DEVDOC_DIR/WBS.md"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "seed wbs" )
    printf '%s
' '- [ ] Hand-added {est: 1d}' >> "$DEVDOC_DIR/WBS.md"      # the operator's own edit
    . "$BATS_TEST_DIRNAME/helpers/wbs-tracker.bash"
    export WBS_STUB_ROOT="$DEVAGENT_TMP"
    export DEVAGENT_ISSUE_BACKEND_DIR="$DEVAGENT_TMP/backends"
    wbs_tracker_install_stub "$DEVAGENT_ISSUE_BACKEND_DIR"
    printf '1	done
' > "$DEVAGENT_TMP/state-list.github"
    wbs_tracker_install_shims "$DEVAGENT_TMP/shims" "$DEVAGENT_TMP/network.log"
    PATH="$DEVAGENT_TMP/shims:$PATH" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    run git -C "$DEVDOC_DIR" show --name-only --format= HEAD
    [[ "$output" == *"WBS.md"* ]]
    run git -C "$DEVDOC_DIR" show HEAD:WBS.md
    [[ "$output" == *"Hand-added"* ]]
    [[ "$output" == *"[x] Working leaf"* ]]
    [ -z "$(git -C "$DEVDOC_DIR" status --porcelain -- WBS.md)" ]
}

@test "#749: cleanup commits a deletion inside the issue dir" {
    printf 'old
' > "$DEVDOC_DIR/Issue-1/old.md"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "old" )
    rm "$DEVDOC_DIR/Issue-1/old.md"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    run git -C "$DEVDOC_DIR" show --name-status --format= HEAD
    [[ "$output" == *"D	Issue-1/old.md"* ]]
    [ -z "$(git -C "$DEVDOC_DIR" status --porcelain -- Issue-1)" ]
}

@test "#749: devdoc status calls run with GIT_OPTIONAL_LOCKS=0 and leave the index untouched" {
    printf 'notes
' > "$DEVDOC_DIR/Issue-1/notes.md"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "notes" )
    touch -d '2001-01-01 00:00:00' "$DEVDOC_DIR/Issue-1/notes.md"   # stat-dirty, content unchanged
    w="$(devdoc_git_logging_wrapper "$DEVAGENT_TMP/git.log")"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devdoc_assert_status_rows_readonly "$DEVAGENT_TMP/git.log" "$DEVDOC_DIR"
}

@test "#749: cleanup names a mid-merge devdoc repository" {
    ( cd "$DEVDOC_DIR" && git checkout -q -b side && printf 's
' > side.txt && git add side.txt       && git commit -q -m side && git checkout -q main && git merge -q --no-commit --no-ff side )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"mid-merge"* ]]
    git -C "$DEVDOC_DIR" rev-parse -q --verify MERGE_HEAD
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 '~' cleanup
    grep -q 'cleanup_open: NOT closed - devdoc repository mid-merge' "$DEVDOC_DIR/Issue-1/checklist.md"
}

# --- #749: unowned paths are reported, not swept ------------------------------

# _age15 <path>… — every file under each path 15 days old.
_age15() { find "$@" -exec touch -d '15 days ago' {} +; }

@test "#749: unowned paths are counted on one info line" {
    mkdir -p "$DEVDOC_DIR/Issue-2" "$DEVDOC_DIR/Captures/c1"
    printf 'x\n' > "$DEVDOC_DIR/Issue-2/checklist.md"
    printf 'draft\n' > "$DEVDOC_DIR/Captures/c1/draft.md"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -c 'unowned path(s)')" -eq 1 ]
    [[ "$output" == *"cleanup: 2 unowned path(s) under $DEVDOC_DIR left uncommitted (not Issue-1's): "* ]]
    [[ "$output" == *"Captures/c1/"* ]]
    [[ "$output" == *"Issue-2/"* ]]
    [[ "$output" != *"WARNING:"* ]]
}

@test "#749: an in-flight issue dir 15 days old keeps the line info" {
    mkdir -p "$DEVDOC_DIR/Issue-2"
    printf 'x\n' > "$DEVDOC_DIR/Issue-2/checklist.md"
    _age15 "$DEVDOC_DIR/Issue-2"
    printf '\n[context.Issue-2]\nbranch = "feat/2-x"\n' >> "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"cleanup: 1 unowned path(s)"*"Issue-2/"* ]]
    [[ "$output" != *"WARNING:"* ]]
}

@test "#749: a filed capture 15 days old makes the line a warn (subdirectory fixture)" {
    devdoc_parent_repo_fixture
    mkdir -p "$DEVDOC_DIR/Captures/c-old" "$DEVDOC_DIR/Captures/c-new" "$DEVDOC_DIR/Issue-3"
    printf 'draft\n' > "$DEVDOC_DIR/Captures/c-old/draft.md"
    printf 'issue = 5\n' > "$DEVDOC_DIR/Captures/c-old/filed.toml"
    _age15 "$DEVDOC_DIR/Captures/c-old"
    printf 'draft\n' > "$DEVDOC_DIR/Captures/c-new/draft.md"
    printf 'a\n' > "$DEVDOC_DIR/Issue-3/a.md"
    ( cd "$DEVDOC_REPO" && git add -A testproj/Issue-3 && git commit -q -m i3 && git mv testproj/Issue-3/a.md testproj/Issue-3/b.md )
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    line="$(printf '%s\n' "$output" | grep 'unowned path(s)')"
    [[ "$line" == *"WARNING: cleanup: 3 unowned path(s)"* ]]
    [[ "$line" == *" - older than 7 days and not in flight: Captures/c-old/; commit or remove them by hand"* ]]
    [[ "$line" == *"Captures/c-new/"* ]]
    [[ "$line" == *"Issue-3/"* ]]
    [[ "$line" != *"testproj/"* ]]
    [[ "$line" != *"Captures/,"* ]]
    [[ "$line" != *"Captures/ "* ]]
}

@test "#1055: a capture filed by file.sh and aged 15 days is not in cleanup's unowned report" {
    unset DEVAGENT_ISSUE_BACKEND
    export DEVAGENT_ISSUE_BACKEND_DIR="$DEVAGENT_TMP/file-backends"
    mkdir -p "$DEVAGENT_ISSUE_BACKEND_DIR"
    printf '%s\n' '#!/usr/bin/env bash' '[ "${1:-}" = create ] || exit 1' 'echo 4242' \
        > "$DEVAGENT_ISSUE_BACKEND_DIR/github.sh"
    chmod +x "$DEVAGENT_ISSUE_BACKEND_DIR/github.sh"
    mkdir -p "$DEVDOC_DIR/Captures/c-filed" "$DEVDOC_DIR/Captures/c-old"
    printf '# A filed capture\n' > "$DEVDOC_DIR/Captures/c-filed/draft.md"
    fg_setup
    fg_ready "$TEST_PROJECT" github acme/testproj
    fg_stamp c-filed "$DEVDOC_DIR"
    DEVAGENT_DEVDOC_DIR="$DEVDOC_DIR" DEVAGENT_PERMISSION_PUSH_MR=true \
        run "$DEVAGENT_ROOT/scripts/capture/file.sh" --slug c-filed --target origin
    [ "$status" -eq 0 ]
    [ "$(git -C "$DEVDOC_DIR" log -1 --format=%s)" = "devdoc: file c-filed as acme/testproj#4242" ]
    printf 'draft\n' > "$DEVDOC_DIR/Captures/c-old/draft.md"
    printf 'issue = 5\n' > "$DEVDOC_DIR/Captures/c-old/filed.toml"
    _age15 "$DEVDOC_DIR/Captures/c-filed" "$DEVDOC_DIR/Captures/c-old"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    line="$(printf '%s\n' "$output" | grep 'unowned path(s)')"
    [[ "$line" == *"WARNING: cleanup: 1 unowned path(s)"* ]]
    [[ "$line" == *"Captures/c-old/"* ]]
    [[ "$line" != *"Captures/c-filed/"* ]]
}

@test "#749: no unowned paths prints no line" {
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"unowned"* ]]
}

@test "#749: a register layer the drain deferred on is not listed" {
    stage_in_project_layer
    printf '%s\n' '- foreign (Issue-3).' >> "$DEVDOC_DIR/templates/potholes.md"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *pending* ]]                                 # the drain did defer
    [[ "$output" != *"unowned"* ]]
}

# --- #749: cleanup holds the repository lock; a failed close is never closed ---

_state_file() { printf '%s\n' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"; }
_seed_context() { printf '\n[context.Issue-1]\nbranch = "feat/1-x"\n' >> "$(_state_file)"; }
_all_rows_done() {
    sed -i 's/^- \[ \]/- [x]/' "$DEVDOC_DIR/Issue-1/checklist.md"
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' '
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "rows done" )
}

@test "#749: a lock timeout at hold 2 returns the row to [~], keeps state, and a re-run closes" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _seed_context
    cp "$(_state_file)" "$DEVAGENT_TMP/state.before"
    before="$(git -C "$DEVDOC_DIR" rev-parse HEAD)"
    lp="$(devdoc_lock_stub_holder "$DEVDOC_DIR" Issue-2)"
    DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"$lp"* ]]
    [[ "$output" == *"pid 4242"* ]]
    [[ "$output" == *"for Issue-2"* ]]
    [[ "$output" == *"cleanup: devdoc lock timeout - the cleanup step is left [~] and the issue's state is kept"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 '~' cleanup
    grep -q 'cleanup_open: NOT closed - devdoc lock timeout' "$DEVDOC_DIR/Issue-1/checklist.md"
    cmp "$(_state_file)" "$DEVAGENT_TMP/state.before"
    [ "$(git -C "$DEVDOC_DIR" rev-parse HEAD)" = "$before" ]
    rm -f "$lp/holder" && rmdir "$lp"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    [ "$(git -C "$DEVDOC_DIR" rev-list --count "$before"..HEAD)" -eq 1 ]
    grep -q '^active_issue *= *""' "$(_state_file)"
}

@test "#749: a lock timeout at hold 1 leaves [~] and the promotion pending" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    stage_in_project_layer
    before="$(git -C "$DEVDOC_DIR" rev-parse HEAD)"
    devdoc_lock_stub_holder "$DEVDOC_DIR" Issue-2
    DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 '~' cleanup
    grep -q '^status: pending' "$DEVDOC_DIR/Issue-1/potholes-promotion.md"
    [ "$(git -C "$DEVDOC_DIR" rev-parse HEAD)" = "$before" ]
}

@test "#749: an index.lock at commit time leaves [~] and state; a re-run completes" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _seed_context
    g="$DEVAGENT_TMP/gate"; w="$(devdoc_git_gate_wrapper "$g" commit 999)"
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=50 DEVAGENT_DEVDOC_INDEX_POLL_MS=10   # held past the bound (#1056)
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"cleanup: devdoc commit failed: git commit failed (another git process still holds "*".git/index.lock after 50 ms; "*" - the cleanup step is left [~]"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 '~' cleanup
    grep -q '^\[context\.Issue-1\]' "$(_state_file)"
    grep -q '^active_issue *= *"Issue-1"' "$(_state_file)"
    [ ! -e "$(devdoc_lock_test_path "$DEVDOC_DIR")" ]
    rm -f "$DEVDOC_DIR/.git/index.lock"                       # the other writer finished
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    ! grep -q '^\[context\.Issue-1\]' "$(_state_file)" || false
    [ -z "$(git -C "$DEVDOC_DIR" status --porcelain -- Issue-1)" ]
}

@test "#749: a failing pre-commit hook leaves [~] and state; a re-run completes" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _seed_context
    printf '#!/bin/sh\nexit 1\n' > "$DEVDOC_DIR/.git/hooks/pre-commit"; chmod +x "$DEVDOC_DIR/.git/hooks/pre-commit"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 '~' cleanup
    grep -q 'cleanup_open: NOT closed - devdoc commit failed' "$DEVDOC_DIR/Issue-1/checklist.md"
    grep -q '^\[context\.Issue-1\]' "$(_state_file)"
    rm -f "$DEVDOC_DIR/.git/hooks/pre-commit"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    ! grep -q '^\[context\.Issue-1\]' "$(_state_file)" || false
}

# _status_stub <word> — a DEVAGENT_GIT whose `status` fails, as git does on a bad index,
# when an argument holds <word>; every other call is the real git.
_status_stub() {
    cat > "$DEVAGENT_TMP/status-stub" <<EOF
#!/usr/bin/env bash
case " \$* " in *" status "*"$1"*) echo "fatal: synthetic status failure" >&2; exit 128 ;; esac
exec git "\$@"
EOF
    chmod +x "$DEVAGENT_TMP/status-stub"
    printf '%s\n' "$DEVAGENT_TMP/status-stub"
}

# _assert_left_open_on_status — the last run left the close open, naming the failed probe.
_assert_left_open_on_status() {
    [ "$status" -ne 0 ]
    grep -q 'cleanup_open: NOT closed - devdoc commit failed: git status failed' "$DEVDOC_DIR/Issue-1/checklist.md"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 '~' cleanup
    grep -q '^\[context\.Issue-1\]' "$(_state_file)"
    [ "$(git -C "$DEVDOC_DIR" rev-parse HEAD)" = "$before" ]
    [ ! -e "$(devdoc_lock_test_path "$DEVDOC_DIR")" ]
}

@test "#1056 a corrupt devDoc index leaves the close open" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _seed_context
    before="$(git -C "$DEVDOC_DIR" rev-parse HEAD)"
    printf 'garbage\n' > "$DEVDOC_DIR/.git/index"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    _assert_left_open_on_status
}

@test "#1056 a failing WBS.md probe is an error, not an omission" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _seed_context
    before="$(git -C "$DEVDOC_DIR" rev-parse HEAD)"
    w="$(_status_stub WBS.md)"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    _assert_left_open_on_status
    DEVAGENT_GIT="$w" run bash -c '
        . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/devdoc-repo.sh"
        devdoc_owned_pathspecs "$2" "$2/Issue-1"' _ "$DEVAGENT_ROOT" "$DEVDOC_DIR"
    [ "$status" -eq 3 ]
}

@test "#1056 a failing probe of the owned paths leaves the close open" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _seed_context
    before="$(git -C "$DEVDOC_DIR" rev-parse HEAD)"
    w="$(_status_stub Issue-1)"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    _assert_left_open_on_status
}

@test "#1056 a briefly held index.lock does not fail the close" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    before="$(git -C "$DEVDOC_DIR" rev-parse HEAD)"
    g="$DEVAGENT_TMP/gate"; w="$(devdoc_git_gate_wrapper "$g" commit 2)"
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=30000 DEVAGENT_DEVDOC_INDEX_POLL_MS=10
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    [ "$(git -C "$DEVDOC_DIR" rev-list --count "$before"..HEAD)" -eq 1 ]
    [ "$(git -C "$DEVDOC_DIR" log -1 --format='%an <%ae>|%s')" = "devagent <devagent@local>|devdoc: Issue-1 cleanup" ]
    [[ "$(git -C "$DEVDOC_DIR" log -1 --format=%B)" != *Signed-off-by* ]]
    run git -C "$DEVDOC_DIR" show --name-only --format= HEAD
    [[ "$output" == *"Issue-1/checklist.md"* ]]
    [ -z "$(printf '%s\n' "$output" | grep -v '^Issue-1/')" ]
}

@test "#749: a GC failure after the commit leaves [~] and the context" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _seed_context
    g="$DEVAGENT_TMP/gate"; w="$(devdoc_git_gate_wrapper "$g")"; : > "$g/ro-state"
    p="$DEVAGENT_TMP/ro-probe"; mkdir -p "$p"; chmod a-w "$p"
    if ( : > "$p/x" ) 2>/dev/null; then chmod u+w "$p"; skip "a dir stays writable after chmod a-w (root or noacl)"; fi
    chmod u+w "$p"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    chmod u+w "$HOME/.claude/devagent/state"                  # restore before any assertion can fail
    [ "$status" -ne 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 '~' cleanup
    grep -q 'cleanup_open: NOT closed' "$DEVDOC_DIR/Issue-1/checklist.md"
    grep -q '^\[context\.Issue-1\]' "$(_state_file)"
    [ ! -e "$(devdoc_lock_test_path "$DEVDOC_DIR")" ]
}

@test "#749: cleanup is the recorded holder at each devdoc commit" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    stage_in_project_layer
    w="$(devdoc_git_logging_wrapper "$DEVAGENT_TMP/git.log")"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    run awk -F'\t' '$1 == "commit" { print $6 " " $7 " " $8 }' "$DEVAGENT_TMP/git.log"
    [ "$(printf '%s\n' "$output" | wc -l)" -ge 2 ]                          # the drain's commit and cleanup's
    [ "$(printf '%s\n' "$output" | sort -u | wc -l)" -eq 1 ]                # one holder throughout
    [[ "$output" == [0-9]*" Issue-1 cleanup.sh"* ]]
}

@test "#749: GC runs after the commit" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _seed_context
    g="$DEVAGENT_TMP/gate"; w="$(devdoc_git_gate_wrapper "$g")"; : > "$g/snap-state"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -q '^\[context\.Issue-1\]' "$g/state-snap/$TEST_PROJECT.toml"     # still there at commit time
    ! grep -q '^\[context\.Issue-1\]' "$(_state_file)" || false                      # gone at exit
}

@test "#749: the lock is released before the push" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    git init -q --bare "$DEVAGENT_TMP/remote.git"
    git -C "$DEVDOC_DIR" remote add origin "$DEVAGENT_TMP/remote.git"
    w="$(devdoc_git_logging_wrapper "$DEVAGENT_TMP/git.log")"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    run awk -F'\t' '$1 == "push" { print $6 " " $9 }' "$DEVAGENT_TMP/git.log"
    [ "$output" = "- -" ]                                                    # no holder record, no token
    git -C "$DEVAGENT_TMP/remote.git" rev-parse -q --verify refs/heads/main
}

@test "#749: no backend call runs while cleanup holds the lock" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _all_rows_done
    stage_in_project_layer
    printf '%s\n' "# $TEST_PROJECT WBS" '' '- [ ] Plan {est: 1w}' '  - [~] Working leaf {issue: Issue-1, est: 1w}' > "$DEVDOC_DIR/WBS.md"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "seed wbs" )
    lp="$(devdoc_lock_test_path "$DEVDOC_DIR")"
    mkdir -p "$DEVAGENT_TMP/lockcheck"
    cat > "$DEVAGENT_TMP/lockcheck/github.sh" <<EOF
#!/usr/bin/env bash
if [ -e "$lp" ]; then echo held >> "$DEVAGENT_TMP/lock-seen"; else echo free >> "$DEVAGENT_TMP/lock-seen"; fi
[ "\$1" = state-list ] && { printf '1\tdone\n'; exit 0; }
exit 78
EOF
    chmod +x "$DEVAGENT_TMP/lockcheck/github.sh"
    . "$BATS_TEST_DIRNAME/helpers/wbs-tracker.bash"
    wbs_tracker_install_shims "$DEVAGENT_TMP/shims" "$DEVAGENT_TMP/network.log"
    DEVAGENT_ISSUE_BACKEND_DIR="$DEVAGENT_TMP/lockcheck" PATH="$DEVAGENT_TMP/shims:$PATH" \
        run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ -s "$DEVAGENT_TMP/lock-seen" ]
    ! grep -q held "$DEVAGENT_TMP/lock-seen" || false
    grep -qxF -- '  - [x] Working leaf {issue: Issue-1, est: 1w, status_src: tracker}' "$DEVDOC_DIR/WBS.md"
}

@test "#749: closing an unpinned issue with no WBS leaf leaves WBS.md unchanged" {
    _all_rows_done
    printf '%s\n' "# $TEST_PROJECT WBS" '' '- [ ] Other {issue: Issue-7, est: 1w}' > "$DEVDOC_DIR/WBS.md"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "seed wbs" )
    cp "$DEVDOC_DIR/WBS.md" "$DEVAGENT_TMP/wbs.before"
    DEVAGENT_WBS_OFFLINE=1 run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    cmp "$DEVDOC_DIR/WBS.md" "$DEVAGENT_TMP/wbs.before"
}

@test "#749: a pinned close still auto-adds the pinned issue as today" {
    mkdir -p "$DEVDOC_DIR/Issue-2"
    sed 's/Issue-1/Issue-2/' "$DEVDOC_DIR/Issue-1/checklist.md" > "$DEVDOC_DIR/Issue-2/checklist.md"
    seed_lessons_learned "$DEVDOC_DIR/Issue-2"
    printf '%s\n' "# $TEST_PROJECT WBS" '' '- [ ] Other {issue: Issue-7, est: 1w}' > "$DEVDOC_DIR/WBS.md"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "seed wbs" )
    DEVAGENT_WBS_OFFLINE=1 DEVAGENT_ACTIVE_ISSUE=Issue-2 run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    grep -q 'Unassigned' "$DEVDOC_DIR/WBS.md"
    grep -q '{issue: Issue-2' "$DEVDOC_DIR/WBS.md"
}

@test "#749: cleanup warns and completes when the WBS replace fails" {
    _all_rows_done
    printf '%s\n' "# $TEST_PROJECT WBS" '' '- [ ] Plan {est: 1w}' '  - [~] Working leaf {issue: Issue-1, est: 1w}' > "$DEVDOC_DIR/WBS.md"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "seed wbs" )
    DEVAGENT_WBS_OFFLINE=1 DEVAGENT_TEST_WBS_REPLACE_FAILS=99 run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"cleanup: wbs reconcile failed (non-fatal) - the WBS leaf for Issue-1 was NOT updated; after the close, re-run /devagent:wbs update $TEST_PROJECT"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    grep -qxF -- '  - [~] Working leaf {issue: Issue-1, est: 1w}' "$DEVDOC_DIR/WBS.md"
}

@test "#749: a devdoc_dir configured in another letter case still commits (case-insensitive filesystems)" {
    alt="$(dirname "$DEVDOC_DIR")/TESTPROJ"
    [ -d "$alt" ] || skip "case-sensitive filesystem: $alt is not $DEVDOC_DIR"
    devagent_config_set "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.devdoc_dir" "$alt"
    before="$(git -C "$DEVDOC_DIR" rev-parse HEAD)"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"devdoc commit skipped"* ]]
    [[ "$output" != *"unowned"* ]]
    [ "$(git -C "$DEVDOC_DIR" rev-list --count "$before"..HEAD)" -eq 1 ]
    run git -C "$DEVDOC_DIR" show --name-only --format= HEAD
    [[ "$output" == *"Issue-1/checklist.md"* ]]
}

@test "#749: commit_devdoc=false closes with no lock taken" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.commit_devdoc" false
    devdoc_lock_stub_holder "$DEVDOC_DIR" Issue-2
    DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

@test "#749 review: an issue dir outside the devdoc repo warns to commit by hand and lists no unowned dir" {
    git -C "$DEVDOC_DIR/Issue-1" init -q
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"is not inside the git repository holding"*"devdoc commit skipped; commit it by hand"* ]]
    [[ "$output" != *"unowned"* ]] || false
}

@test "#749 red-team: one close's lock waits share one deadline (the reconcile's wait shortens hold 2's)" {
    _all_rows_done
    printf '%s\n' "# $TEST_PROJECT WBS" '' '- [ ] Plan {est: 1w}' '  - [~] Working leaf {issue: Issue-1, est: 1w}' > "$DEVDOC_DIR/WBS.md"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "seed wbs" )
    devdoc_lock_stub_holder "$DEVDOC_DIR" Issue-2
    DEVAGENT_WBS_OFFLINE=1 DEVAGENT_DEVDOC_LOCK_TIMEOUT=2 run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"gave up after this run's shared lock deadline"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 '~' cleanup
}

@test "cleanup closes a starter checklist with mergemr [x] and no updatewbs/impact/lessonslearned rows (#989)" {
    # No _one_commit_ahead here: cleanup.sh reads neither commits-ahead nor
    # baseline_sha; the AC's "one commit ahead" binds the ship limb (ship.bats).
    make_starter_issue 20
    run grep -cE '^- \[.\] +(21|22|23)\. ' "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$output" -eq 0 ]
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"closeout steps not terminal"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 24 x cleanup
}

@test "cleanup refuses a starter checklist while mergemr is [?], naming only mergemr (#989)" {
    make_starter_issue 18
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 20 '?'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"closeout steps not terminal: mergemr:[?]"* ]]
    [[ "$output" != *"updatewbs"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 24 ' ' cleanup
}

# ---- #1148: cleanup syncs the devDoc with origin ------------------------------------
# _net_secs <calls> — the summed seconds of the wrapper's network calls (end - start).
_net_secs() {
    awk '$1 == "start" { s[$2] = $3 } $1 == "end" { t += $3 - s[$2] } END { printf "%.3f\n", t / 1000000 }' "$1"
}

@test "#1148 diverged close: origin holds all three commits" {
    sync_close_fixture
    sync_commit "$DEVDOC_REPO" statusreport.md 'report' 'statusreport: 2026-11-19'
    sr="$(git -C "$DEVDOC_REPO" rev-parse HEAD)"
    sync_other other.md 'from A' 'A: other.md'
    a="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    o="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    cl="$(git -C "$DEVDOC_REPO" log --format=%H --grep='^devdoc: Issue-1 cleanup$' -1)"
    [ -n "$cl" ]
    for c in "$a" "$sr" "$cl"; do git -C "$SYNC_ORIGIN" merge-base --is-ancestor "$c" "$o"; done
    [ "$(git -C "$SYNC_ORIGIN" rev-list --merges --count "$o")" = 1 ]
    [[ "$output" != *"devDoc sync"* ]]
}

@test "#1148 conflict at close: closed, one WARNING, status line" {
    sync_close_fixture
    sync_commit "$DEVDOC_REPO" shared.md 'from B' 'B: shared.md'
    sync_other shared.md 'from A' 'A: shared.md'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    grep -q '^active_issue *= *""' "$(_state_file)"
    [ "$(grep -c 'WARNING: devDoc sync' <<< "$output")" = 1 ]
    line="$(grep 'WARNING: devDoc sync' <<< "$output")"
    [[ "$line" == *shared.md* && "$line" == *"2 commits not on origin/main"* && "$line" == *"by hand"* ]]
    run "$DEVAGENT_ROOT/scripts/status.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"devDoc $(cd "$DEVDOC_REPO" && pwd -P): 2 commits not on origin/main, oldest "* ]]
}

@test "#1148 bounded: one budget for all network calls" {
    sync_close_fixture
    sync_other other.md 'from A' 'A: other.md'
    o="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    w="$(sync_git_wrapper "$DEVAGENT_TMP/w1" slow:2)"
    DEVAGENT_DEVDOC_SYNC_SECS=4 DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"time budget ran out"* ]]
    grep -q '^end ls-remote .* ok$' "$DEVAGENT_TMP/w1/calls"
    grep -q '^end fetch .* term$' "$DEVAGENT_TMP/w1/calls"
    ! grep -qx push "$DEVAGENT_TMP/w1/calls" || false
    awk -v t="$(_net_secs "$DEVAGENT_TMP/w1/calls")" 'BEGIN { exit !(t <= 4 + 5) }'
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$o" ]
    # run 2: under 1 s is left after the first call, so no second call starts
    rm -rf "$DEVAGENT_TMP/a"; teardown; setup; sync_close_fixture
    sync_other other.md 'from A' 'A: other.md'
    w="$(sync_git_wrapper "$DEVAGENT_TMP/w2" slow:1.5)"
    DEVAGENT_DEVDOC_SYNC_SECS=2 DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"time budget ran out"* ]]
    [ "$(grep -c '^start ' "$DEVAGENT_TMP/w2/calls")" = 1 ]
    awk -v t="$(_net_secs "$DEVAGENT_TMP/w2/calls")" 'BEGIN { exit !(t <= 2 + 5) }'
}

@test "#1148 lock: HEAD read and move are held; network calls are not" {
    sync_close_fixture
    sync_other other.md 'from A' 'A: other.md'
    w="$(devdoc_git_logging_wrapper "$DEVAGENT_TMP/git.log")"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    log="$DEVAGENT_TMP/git.log"
    for sub in merge merge-tree commit-tree; do
        [ "$(awk -F'\t' -v s="$sub" '$1 == s' "$log" | wc -l)" -ge 1 ]
        [ -z "$(awk -F'\t' -v s="$sub" '$1 == s && $8 != "cleanup.sh"' "$log")" ]
    done
    for sub in ls-remote fetch push; do
        [ "$(awk -F'\t' -v s="$sub" '$1 == s' "$log" | wc -l)" -ge 1 ]
        [ -z "$(awk -F'\t' -v s="$sub" '$1 == s && $8 != "-"' "$log")" ]
    done
    # between the last fetch and the first merge-tree: the re-check (symbolic-ref) and
    # the HEAD read (rev-parse … HEAD^{commit}) exist and are all held
    run awk -F'\t' '$1 == "fetch" { f = NR } $1 == "merge-tree" && !m { m = NR } { r[NR] = $1 "\t" $8 "\t" $10 }
        END { for (i = f + 1; i < m; i++) print r[i] }' "$log"
    awk -F'\t' '$1 == "symbolic-ref" { f = 1 } END { exit !f }' <<< "$output"
    [ -z "$(awk -F'\t' '$1 == "symbolic-ref" && $2 != "cleanup.sh"' <<< "$output")" ]
    awk -F'\t' '$1 == "rev-parse" && $3 ~ /HEAD\^\{commit\}/ { f = 1 } END { exit !f }' <<< "$output"
    [ -z "$(awk -F'\t' '$1 == "rev-parse" && $3 ~ /HEAD\^\{commit\}/ && $2 != "cleanup.sh"' <<< "$output")" ]
    # and no HEAD read anywhere in the sync runs unheld
    [ -z "$(awk -F'\t' '$1 == "rev-parse" && $10 ~ /HEAD\^\{commit\}/ && $8 != "cleanup.sh"' "$log")" ]
}

@test "#1148 off: no network call, no new output" {
    sync_close_fixture
    git -C "$DEVDOC_REPO" remote remove origin                       # leg a: no origin
    o="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    w="$(sync_git_wrapper "$DEVAGENT_TMP/w1" log)"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    ! grep -q '^start ' "$DEVAGENT_TMP/w1/calls" || false
    [[ "$output" != *"devDoc sync"* && "$output" != *"WARNING:"* ]]
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$o" ]
    teardown; setup; sync_close_fixture                             # leg b: commit_devdoc=false
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.commit_devdoc" false
    sync_commit "$DEVDOC_REPO" local.md local 'B: local'
    o="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    w="$(sync_git_wrapper "$DEVAGENT_TMP/w2" log)"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    ! grep -q '^start ' "$DEVAGENT_TMP/w2/calls" || false
    [[ "$output" != *"devDoc sync"* && "$output" != *"WARNING:"* ]]
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$o" ]
}


# --- #735: the detached actuals rebuild ---------------------------------------------


# _archive_cfg [extra]: an [archive] table (plus extra lines) in config.toml.
_archive_cfg() {
    printf '\n[archive]\ntranscripts_dir = "%s"\nhost_id = "h1"\n%s' "$DEVAGENT_TMP/archive" "${1:-}" \
        >> "$HOME/.claude/devagent/config.toml"
}

# _actuals_file <hours-ago> [actuals_version]: the version defaults to the
# reader's own (ACTUALS_READER), so a freshness test is not a version test (#1281).
_actuals_file() {
    local version="${2:-}"
    [ -n "$version" ] ||
        version="$(sed -n 's/^ACTUALS_READER = "\(.*\)"$/\1/p' "$DEVAGENT_ROOT/scripts/lib/portfolio-check.py")"
    python3 - "$HOME/.claude/devagent/actuals.json" "$1" "$version" <<'PY'
import json, sys
from datetime import datetime, timedelta, timezone
version = sys.argv[3]
at = (datetime.now(timezone.utc) - timedelta(hours=float(sys.argv[2]))).strftime("%Y-%m-%dT%H:%M:%SZ")
doc = {"actuals_version": version, "generated_at": at, "inputs": {"archive": None, "hosts": [], "project": None},
       "issues": [], "projects": [], "unassigned": [], "sources": [],
       "time_rule": {"attention_cap_s": 900.0, "idle_gap_s": 300.0, "tool_gap_s": 3600.0}}
open(sys.argv[1], "w").write(json.dumps(doc))
PY
}

_stamp() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["generated_at"])' "$1"; }

@test "cleanup.sh skips the actuals rebuild while actuals.json is younger than actuals_max_age_hours (#735)" {
    _seed_transcript
    _stub_backends
    _archive_cfg
    _actuals_file 1
    local before
    before="$(sha256sum "$HOME/.claude/devagent/actuals.json")"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"actuals"* ]]
    [ ! -e "$HOME/.claude/devagent/actuals-rebuild.pid" ]
    [ "$(sha256sum "$HOME/.claude/devagent/actuals.json")" = "$before" ]
}

@test "cleanup.sh rebuilds a fresh actuals.json written at an older actuals_version (#1281)" {
    _seed_transcript
    _stub_backends
    _archive_cfg
    _actuals_file 1 1.0
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(grep -c '^cleanup.sh: rebuilding actuals.json in the background (log: ' <<<"$output")" -eq 1 ]
    _wait_rebuild
    # the rebuild ran and replaced the 1.0 file with one at the reader's version
    # (its status is 4 here: the stubs lack sources the 1.0 fixture did not list)
    grep -q "^actuals: wrote $HOME/.claude/devagent/actuals.json (" "$HOME/.claude/devagent/actuals-rebuild.log"
    local want
    want="$(sed -n 's/^ACTUALS_READER = "\(.*\)"$/\1/p' "$DEVAGENT_ROOT/scripts/lib/portfolio-check.py")"
    [ -n "$want" ]
    [ "$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["actuals_version"])' "$HOME/.claude/devagent/actuals.json")" = "$want" ]
}

@test "cleanup.sh rebuilds actuals.json in the background when it is missing, and when it is older (#735)" {
    _seed_transcript
    _stub_backends
    _archive_cfg 'actuals_max_age_hours = 1'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(grep -c '^cleanup.sh: rebuilding actuals.json in the background (log: ' <<<"$output")" -eq 1 ]
    _wait_rebuild
    [ -f "$HOME/.claude/devagent/actuals.json" ]
    grep -q "^actuals: wrote $HOME/.claude/devagent/actuals.json (" "$HOME/.claude/devagent/actuals-rebuild.log"
    [ "$(stat -c %a "$HOME/.claude/devagent/actuals-rebuild.log")" = 600 ]
    # a 2 h old file under a 1 h max age is rebuilt too: generated_at moves
    _actuals_file 2
    local old
    old="$(_stamp "$HOME/.claude/devagent/actuals.json")"
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' '
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" active_issue "Issue-1"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    _wait_rebuild
    [ "$(_stamp "$HOME/.claude/devagent/actuals.json")" != "$old" ]
}

@test "cleanup.sh warns once and completes when the actuals rebuild cannot start (#735)" {
    _seed_transcript
    _stub_backends
    _archive_cfg 'actuals_max_age_hours = 0'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(grep -c 'cleanup: actuals rebuild failed (non-fatal)' <<<"$output")" -eq 1 ]
    [[ "$output" == *"actuals: [archive].actuals_max_age_hours must be a number of hours, 0 < x <= 168: 0"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    grep -q '^active_issue *= *""' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ ! -e "$HOME/.claude/devagent/actuals-rebuild.pid" ]
}

@test "cleanup.sh warns once at the next close when a background rebuild failed, keeping its log (#735)" {
    _seed_transcript
    _stub_backends
    _archive_cfg
    mkdir -p "$HOME/.claude/devagent/actuals.json"   # a directory: the build cannot write it
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"the last actuals rebuild"* ]]
    _wait_rebuild
    [ "$(cat "$HOME/.claude/devagent/actuals-rebuild.status")" = 2 ]
    grep -q "^actuals: cannot write $HOME/.claude/devagent/actuals.json" "$HOME/.claude/devagent/actuals-rebuild.log"
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' '
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" active_issue "Issue-1"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(grep -c "cleanup: the last actuals rebuild failed (exit 2; log: $HOME/.claude/devagent/actuals-rebuild.log.1)" <<<"$output")" -eq 1 ]
    grep -q "^actuals: cannot write $HOME/.claude/devagent/actuals.json" "$HOME/.claude/devagent/actuals-rebuild.log.1"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    _wait_rebuild
}

@test "cleanup.sh reports a degraded rebuild (exit 4) at the next close, even on a fresh file (#735)" {
    _seed_transcript
    _stub_backends
    _archive_cfg
    _actuals_file 1
    echo 4 > "$HOME/.claude/devagent/actuals-rebuild.status"
    echo "actuals: WARNING: 1 source(s) missing that the replaced file had: tracker (x)" \
        > "$HOME/.claude/devagent/actuals-rebuild.log"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(grep -c "cleanup: the last actuals rebuild wrote actuals.json without a source the file it replaced had (log: $HOME/.claude/devagent/actuals-rebuild.log.1)" <<<"$output")" -eq 1 ]
    grep -q 'tracker (x)' "$HOME/.claude/devagent/actuals-rebuild.log.1"
    [ ! -e "$HOME/.claude/devagent/actuals-rebuild.status" ]
    [ ! -e "$HOME/.claude/devagent/actuals-rebuild.pid" ]   # fresh: no new rebuild
}

@test "cleanup.sh does not start a second actuals rebuild while one runs (#735)" {
    _seed_transcript
    _stub_backends
    _archive_cfg
    sleep 30 &
    local pid=$!
    echo "$pid" > "$HOME/.claude/devagent/actuals-rebuild.pid"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    kill "$pid" 2>/dev/null || true
    [ "$status" -eq 0 ]
    [[ "$output" == *"cleanup.sh: an actuals rebuild is already running (pid $pid); not starting another"* ]]
    [ ! -e "$HOME/.claude/devagent/actuals.json" ]
}

@test "cleanup.sh does not rebuild actuals without [archive] (#735)" {
    _seed_transcript
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"actuals"* ]]
    [ ! -e "$HOME/.claude/devagent/actuals.json" ]
    [ ! -e "$HOME/.claude/devagent/actuals-rebuild.pid" ]
}


@test "cleanup.sh ignores a pid file older than the rebuild bound, even when its pid is alive (#735)" {
    _seed_transcript
    _stub_backends
    _archive_cfg
    sleep 30 &
    local pid=$!
    echo "$pid" > "$HOME/.claude/devagent/actuals-rebuild.pid"
    touch -d '20 minutes ago' "$HOME/.claude/devagent/actuals-rebuild.pid"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    kill "$pid" 2>/dev/null || true
    [ "$status" -eq 0 ]
    [[ "$output" != *"already running"* ]]
    [ "$(grep -c '^cleanup.sh: rebuilding actuals.json in the background (log: ' <<<"$output")" -eq 1 ]
}

@test "cleanup.sh stays silent on a fresh actuals.json even while a rebuild pid is alive (#735)" {
    _seed_transcript
    _stub_backends
    _archive_cfg
    _actuals_file 1
    sleep 30 &
    local pid=$!
    echo "$pid" > "$HOME/.claude/devagent/actuals-rebuild.pid"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    kill "$pid" 2>/dev/null || true
    [ "$status" -eq 0 ]
    [[ "$output" != *"actuals"* ]]
}

# --- #754: the estimate ownership record is owned like WBS.md -------------------

@test "#754: cleanup's commit carries the ownership record with WBS.md" {
    printf '%s\n' "# $TEST_PROJECT WBS" '' '- [ ] Plan {est: 1w}' '  - [~] Working leaf {issue: Issue-1, est: ?w}' > "$DEVDOC_DIR/WBS.md"
    printf '# p\n\n### Size estimate\n\n- Estimate (confirmed): {est: 4-6h, tok: 1M}\n' > "$DEVDOC_DIR/Issue-1/imPlan.md"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "seed wbs" )
    _stub_backends
    run bash "$DEVAGENT_ROOT/scripts/wbs-estimate.sh" confirm "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [ -f "$DEVDOC_DIR/WBS-ownership.jsonl" ]
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [[ "$output" != *"unowned"* ]]
    run git -C "$DEVDOC_DIR" show --name-only --format= HEAD
    [[ "$output" == *"WBS.md"* ]]
    [[ "$output" == *"WBS-ownership.jsonl"* ]]
    run git -C "$DEVDOC_DIR" show HEAD:WBS-ownership.jsonl
    [[ "$output" == *'{"issue": "Issue-1", "key": "est", "value": "4-6h", "src": "confirmed"}'* ]]
    [ -z "$(git -C "$DEVDOC_DIR" status --porcelain -- WBS.md WBS-ownership.jsonl)" ]
}

@test "#754: an unchanged record is not owned; a changed one is never reported unowned" {
    printf '{"devagent_wbs_ownership": 1}\n' > "$DEVDOC_DIR/WBS-ownership.jsonl"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m "record" )
    . "$DEVAGENT_ROOT/scripts/lib/devdoc-repo.sh"
    devdoc_owned_pathspecs "$DEVDOC_DIR" "$DEVDOC_DIR/Issue-1"
    [[ " ${DEVDOC_OWNED[*]} " != *"WBS-ownership.jsonl"* ]]
    printf '{"issue": "Issue-1", "key": "est", "value": "1h", "src": "confirmed"}\n' >> "$DEVDOC_DIR/WBS-ownership.jsonl"
    devdoc_owned_pathspecs "$DEVDOC_DIR" "$DEVDOC_DIR/Issue-1"
    [[ " ${DEVDOC_OWNED[*]} " == *":(top,literal)WBS-ownership.jsonl "* ]]
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"unowned"* ]]
    [ -z "$(git -C "$DEVDOC_DIR" status --porcelain -- WBS-ownership.jsonl)" ]
}

# ---- #1075 the tree restore refuses, not overwrites, an ignored file the base branch tracks ----

@test "#1075 cleanup refuses to overwrite an ignored file the base branch tracks, leaves the close unrecorded, and a re-run after moving it aside closes" {
    track_and_ignore_local_cfg main feat/1-x
    local cl="$DEVDOC_DIR/Issue-1/checklist.md" st dd0
    st="$(_state_file)"
    dd0="$(git -C "$DEVDOC_DIR" rev-parse HEAD)"
    cp "$st" "$DEVAGENT_TMP/state.before"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$(cat "$SOURCE_DIR/local.cfg")" = OPERATOR ]
    [ "$status" -ne 0 ]
    [[ "$output" == *"would be overwritten"*"local.cfg"* ]]
    [[ "$output" == *"local.cfg"*"is the operator's: do not move, delete or overwrite it"* ]]
    [ "$(git -C "$SOURCE_DIR" rev-parse --abbrev-ref HEAD)" = "feat/1-x" ]
    [ -z "$(git -C "$SOURCE_DIR" status --porcelain)" ]
    assert_step "$cl" 23 ' ' cleanup
    ! grep -q 'cleanup_open' "$cl" || false
    [ "$(git -C "$DEVDOC_DIR" rev-parse HEAD)" = "$dd0" ]
    cmp "$DEVAGENT_TMP/state.before" "$st"
    # Leg 2: the operator's remedy — move the file out of the tree, re-run.
    mv "$SOURCE_DIR/local.cfg" "$DEVAGENT_TMP/local.cfg"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(git -C "$SOURCE_DIR" rev-parse --abbrev-ref HEAD)" = "main" ]
    assert_step "$cl" 23 x cleanup
}

# ---- #1169 the efficiency review nudge: cleanup runs efficiency.sh --due last ----

_due_line() {
    printf 'efficiency review due for %s: %s issue(s) closed on this host are not yet reviewed, the oldest 0 day(s) ago; run /devagent:efficiency %s' \
        "$TEST_PROJECT" "$1" "$TEST_PROJECT"
}
_due_list() {
    local keys
    keys="$(python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" list-keys "$(_state_file)" efficiency_closed_here || true)"
    echo $keys
}
# _due_shim <log>: a python3 on PATH that appends `due<TAB>held|free` (the devDoc lock) to <log>
# for `efficiency.py due` (exiting 1 there when SHIM_FAIL=1) and `archive` for the transcript
# archive helper, then runs the real python3.
_due_shim() {
    local real lp
    real="$(command -v python3)"
    lp="$(devdoc_lock_test_path "$DEVDOC_DIR")"
    mkdir -p "$DEVAGENT_TMP/pyshim"
    cat > "$DEVAGENT_TMP/pyshim/python3" <<EOF
#!/usr/bin/env bash
case " \$* " in
  *"efficiency.py due "*)
    if [ -e "$lp" ]; then s=held; else s=free; fi
    printf 'due\t%s\n' "\$s" >> "$1"
    [ "\${SHIM_FAIL:-0}" != 1 ] || exit 1 ;;
  *archive-transcripts.py*) printf 'archive\n' >> "$1" ;;
esac
exec "$real" "\$@"
EOF
    chmod +x "$DEVAGENT_TMP/pyshim/python3"
    export PATH="$DEVAGENT_TMP/pyshim:$PATH"
}

@test "#1169: cleanup records its issue and prints the due line once the count is reached" {
    devagent_config_set_int "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.efficiency_review_every" 1
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" | grep -qxF "$(_due_line 1)"
    [ "$(_due_list)" = "Issue-1" ]
}

@test "#1169: the due check runs after the devDoc lock is released and after the push" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _stub_backends
    git init -q --bare "$DEVAGENT_TMP/remote.git"
    git -C "$DEVDOC_DIR" remote add origin "$DEVAGENT_TMP/remote.git"
    printf '\n[archive]\ntranscripts_dir = "%s"\nhost_id = "h1"\n' "$DEVAGENT_TMP/archive" \
        >> "$HOME/.claude/devagent/config.toml"
    w="$(devdoc_git_logging_wrapper "$DEVAGENT_TMP/git.log")"
    _due_shim "$DEVAGENT_TMP/git.log"
    DEVAGENT_GIT="$w" run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    local log="$DEVAGENT_TMP/git.log" due last_push last_archive
    [ "$(grep -c '^due' "$log")" -eq 1 ]
    grep -qx "due	free" "$log"
    due="$(grep -n '^due' "$log" | cut -d: -f1)"
    last_push="$(awk -F'\t' '$1 == "push" { n = NR } END { print n + 0 }' "$log")"
    last_archive="$(grep -n '^archive$' "$log" | tail -n 1 | cut -d: -f1)"
    [ "$last_push" -gt 0 ] && [ -n "$last_archive" ]
    [ "$due" -gt "$last_push" ]
    [ "$due" -gt "$last_archive" ]
}

@test "#1169: with commit_devdoc false the due check still runs" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.commit_devdoc" false
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(git -C "$DEVDOC_DIR" rev-list --count HEAD)" -eq 1 ]
    [ "$(_due_list)" = "Issue-1" ]
}

@test "#1169: a pinned session records its own issue, not the shared slot's" {
    mkdir -p "$DEVDOC_DIR/Issue-2"
    sed 's/Issue-1/Issue-2/' "$DEVDOC_DIR/Issue-1/checklist.md" > "$DEVDOC_DIR/Issue-2/checklist.md"
    seed_lessons_learned "$DEVDOC_DIR/Issue-2"
    DEVAGENT_ACTIVE_ISSUE=Issue-2 run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [ "$(_due_list)" = "Issue-2" ]
}

@test "#1169: a failing due check warns and the close still exits 0" {
    _due_shim "$DEVAGENT_TMP/due.log"
    SHIM_FAIL=1 run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -qx "due	free" "$DEVAGENT_TMP/due.log"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    [[ "$output" == *"cleanup: efficiency review check failed (exit 1, non-fatal)"* ]]
}

# --- #1155: [pulled] --------------------------------------------------------

@test "#1155: cleanup removes the issue's [pulled] and [parked] entries and keeps another issue's" {
    f="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    T="$DEVAGENT_ROOT/scripts/lib/_toml.py"
    python3 "$T" set-bool "$f" parked.Issue-1 true
    python3 "$T" set-bool "$f" pulled.Issue-1 true
    python3 "$T" set-bool "$f" pulled.Issue-2 true
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    run python3 "$T" get "$f" parked.Issue-1
    [ "$status" -eq 1 ]
    run python3 "$T" get "$f" pulled.Issue-1
    [ "$status" -eq 1 ]
    run python3 "$T" get "$f" pulled.Issue-2
    [ "$status" -eq 0 ]
}

@test "#1155: an issue dir only [pulled] names is in flight" {
    mkdir -p "$DEVDOC_DIR/Issue-2"
    printf 'x\n' > "$DEVDOC_DIR/Issue-2/checklist.md"
    _age15 "$DEVDOC_DIR/Issue-2"
    printf '\n[pulled]\n"Issue-2" = true\n' >> "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"cleanup: 1 unowned path(s)"*"Issue-2/"* ]]
    [[ "$output" != *"WARNING:"* ]]
}

# --- #944: an issue with a recorded worktree leaves source_dir where it is --------------

# _lane_close: Issue-1 has a linked worktree; source_dir is on another session's branch
# with an uncommitted edit. Clean apart from that, so a checkout would carry the edit along.
_lane_close() {
    CL="$DEVDOC_DIR/Issue-1/checklist.md"
    git -C "$SOURCE_DIR" checkout -q -b sib
    echo mine >> "$SOURCE_DIR/README.md"
    WT="$DEVAGENT_TMP/lane"
    git -C "$SOURCE_DIR" worktree add -q "$WT" feat/1-x
    _record_lane Issue-1 "$WT"
}
_record_lane() { devagent_state_set "$(_state_file)" "context.$1.worktree_path" "$2"; }
_src_branch() { git -C "$SOURCE_DIR" symbolic-ref --short HEAD; }
_close() { run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" "${1:-Issue-1}"; echo "$output"; }

# _left_alone: source_dir did not move, and the log says so and keeps the path.
_left_alone() {
    [ "$(_src_branch)" = sib ]
    [ "$(tail -1 "$SOURCE_DIR/README.md")" = mine ]
    grep -qF "cleanup: source tree not restored (recorded worktree $1); devdoc commit and state GC follow" "$CL"
    ! grep -q 'cleanup: tree restored' "$CL" || false
}

@test "#944 cleanup leaves source_dir on its branch and prints the worktree and how to remove it" {
    _lane_close
    _close
    [ "$status" -eq 0 ]
    _left_alone "$WT"
    [[ "$output" == *"Issue-1 has a recorded worktree, so source_dir $SOURCE_DIR is left as it is, on sib (no checkout of main)"* ]]
    [[ "$output" == *"Worktree: $WT."* ]]
    assert_step "$CL" 23 x cleanup
    ! grep -q '^\[context\.Issue-1\]' "$(_state_file)" || false
    [ -d "$WT" ]
    run_printed "$output" "git -C '[^']*' worktree remove '[^']*'"
    [ ! -e "$WT" ]
}

@test "#944 cleanup skips the restore for a worktree that is gone, and its command still works" {
    _lane_close
    rm -rf "$WT"
    _close
    [ "$status" -eq 0 ]
    _left_alone "$WT"
    run_printed "$output" "git -C '[^']*' worktree remove '[^']*'"
    [ "$(git -C "$SOURCE_DIR" worktree list | wc -l)" -eq 1 ]
}

@test "#944 cleanup knows a deleted worktree recorded through a symlink" {
    _lane_close
    ln -s "$DEVAGENT_TMP" "$BATS_TEST_TMPDIR/link"
    _record_lane Issue-1 "$BATS_TEST_TMPDIR/link/lane"
    rm -rf "$WT"
    _close
    [ "$status" -eq 0 ]
    [[ "$output" != *"git does not list it"* ]]
    run_printed "$output" "git -C '[^']*' worktree remove '[^']*'"
    [ "$(git -C "$SOURCE_DIR" worktree list | wc -l)" -eq 1 ]
}

@test "#944 cleanup of a separate clone prints no git worktree command" {
    _lane_close
    git clone -q "$SOURCE_DIR" "$DEVAGENT_TMP/clone"
    _record_lane Issue-1 "$DEVAGENT_TMP/clone"
    _close
    [ "$status" -eq 0 ]
    _left_alone "$DEVAGENT_TMP/clone"
    [[ "$output" == *"It is a separate clone, not a git worktree"* ]]
    [[ "$output" != *"worktree remove"* ]]
}

@test "#944 cleanup of a recorded path git does not list says to check it by hand" {
    _lane_close
    _record_lane Issue-1 "$DEVAGENT_TMP/never"
    _close
    [ "$status" -eq 0 ]
    _left_alone "$DEVAGENT_TMP/never"
    [[ "$output" == *"git does not list it as a worktree"* ]]
    [[ "$output" != *"worktree remove"* ]]
}

@test "#944 cleanup without a recorded worktree restores the base branch and logs it as today" {
    CL="$DEVDOC_DIR/Issue-1/checklist.md"
    _record_lane Issue-1 ""                              # an empty value; the setup's state has no key at all
    _close
    [ "$status" -eq 0 ]
    [ "$(_src_branch)" = main ]
    grep -qF "cleanup: tree restored; devdoc commit and state GC follow" "$CL"
    [[ "$output" != *"recorded worktree"* ]]
}

@test "#944 cleanup reads the closing issue's record, not the shared slot's" {
    _lane_close
    git -C "$SOURCE_DIR" checkout -q -- README.md
    mkdir -p "$DEVDOC_DIR/Issue-2"
    devagent_state_set "$(_state_file)" active_issue Issue-2
    devagent_state_set "$(_state_file)" worktree_path "$WT"
    _record_lane Issue-2 "$WT"
    _record_lane Issue-1 ""
    _close Issue-1                                       # the slot's issue has one; this one does not
    [ "$status" -eq 0 ]
    [ "$(_src_branch)" = main ]
}

@test "#944 cleanup skips for the closing issue's record though the shared slot's issue has none" {
    _lane_close
    mkdir -p "$DEVDOC_DIR/Issue-2"
    devagent_state_set "$(_state_file)" active_issue Issue-2
    _close Issue-1
    [ "$status" -eq 0 ]
    _left_alone "$WT"
}

@test "#944 a close left open keeps the record, and its re-run skips again" {
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    _lane_close
    printf '#!/bin/sh\nexit 1\n' > "$DEVDOC_DIR/.git/hooks/pre-commit"; chmod +x "$DEVDOC_DIR/.git/hooks/pre-commit"
    _close
    [ "$status" -ne 0 ]
    [ "$(_devagent_toml get "$(_state_file)" context.Issue-1.worktree_path)" = "$WT" ]
    [ "$(_src_branch)" = sib ]
    rm -f "$DEVDOC_DIR/.git/hooks/pre-commit"
    _close
    [ "$status" -eq 0 ]
    _left_alone "$WT"
}

@test "#944 an unreadable state file stops cleanup before source_dir moves" {
    printf 'this is = not = valid toml\n' >> "$(_state_file)"
    _close
    [ "$status" -ne 0 ]
    [ "$(_src_branch)" = feat/1-x ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 ' ' cleanup
}

@test "#944 a record that is source_dir itself is restored as with no record" {
    CL="$DEVDOC_DIR/Issue-1/checklist.md"
    _record_lane Issue-1 "$SOURCE_DIR"
    _close
    [ "$status" -eq 0 ]
    [ "$(_src_branch)" = main ]
    grep -qF "cleanup: tree restored; devdoc commit and state GC follow" "$CL"
    [[ "$output" != *"worktree remove"* ]]
}

@test "#944 a clean oneshot whose record is source_dir itself still closes" {
    make_oneshot_issue
    _record_lane Issue-1 "$SOURCE_DIR"
    _close
    [ "$status" -eq 0 ]
    [ "$(_src_branch)" = main ]
    [[ "$output" != *"recorded worktree"* ]]
}

# --- #1359: a pothole layer over its size ceiling ----------------------------------
# The fixture's seed is a copy of the project layer, so its two entries count
# nothing; the layer's own size is what the tests add. The staged entry
# "- a neutral line (Issue-1)." is 1 trigger and 28 bytes, "- ours (Issue-9)." 18.

_ceiling_cfg() { printf '%s\n' "$@" >> "$HOME/.claude/devagent/config.toml"; }
_own_entry() {
    printf '%s\n' '- ours (Issue-9).' >> "$DEVDOC_DIR/templates/potholes.md"
    ( cd "$DEVDOC_DIR" && git add -A && git commit -q -m ours )
}
_ceiling_lines() { printf '%s\n' "$output" | grep -E 'ceiling|curation' || true; }
_over() {   # <layer> <size text> <file>
    printf "cleanup.sh: WARNING: cleanup: the pothole register's %s layer is over its ceiling (%s): a curation is due. The operator can draft one with /devagent:curate %s --layer %s. For the operator: repeat this line in your report, and do not edit %s in this session" "$1" "$2" "$TEST_PROJECT" "$1" "$3"
}

@test "#1359: over the ceiling after the drain, cleanup says a curation is due" {
    local reg="$DEVDOC_DIR/templates/potholes.md"
    _own_entry
    _ceiling_cfg "[project.$TEST_PROJECT.paths]" 'potholes_max_triggers = 1'
    stage_in_project_layer       # 1 of 1 now; the drain takes it over
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_ceiling_lines)" = "$(_over project 'triggers 2 of 1, bytes 46' "$reg")" ]
    grep -qxF -- '- a neutral line (Issue-1).' "$reg"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

@test "#1359: at the ceiling cleanup reports nothing" {
    _own_entry
    _ceiling_cfg "[project.$TEST_PROJECT.paths]" 'potholes_max_triggers = 2' 'potholes_max_bytes = 46'
    stage_in_project_layer
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -qxF -- '- a neutral line (Issue-1).' "$DEVDOC_DIR/templates/potholes.md"
    [ -z "$(_ceiling_lines)" ]
}

@test "#1359: reported when nothing is staged, and again on a re-run" {
    local want; want="$(_over project 'triggers 1, bytes 18 of 17' "$DEVDOC_DIR/templates/potholes.md")"
    _own_entry
    _ceiling_cfg "[project.$TEST_PROJECT.paths]" 'potholes_max_bytes = 17'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_ceiling_lines)" = "$want" ]
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_ceiling_lines)" = "$want" ]
}

@test "#1359: reported when the drain is deferred, for the layer as it stands" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.commit_devdoc" false
    _own_entry
    _ceiling_cfg "[project.$TEST_PROJECT.paths]" 'potholes_max_bytes = 17'
    stage_in_project_layer
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"pothole promotion DEFERRED"* ]]
    [ "$(_ceiling_lines)" = "$(_over project 'triggers 1, bytes 18 of 17' "$DEVDOC_DIR/templates/potholes.md")" ]
}

@test "#1359: both layers are reported, each against its own ceiling" {
    local wf="$DEVAGENT_TMP/shared.md"
    _own_entry
    printf '%s\n' '# WF' '' '## H' '- shared (volk Issue-2; volk Issue-3).' > "$wf"
    _ceiling_cfg '[paths]' "potholes_workflow = \"$wf\"" 'potholes_workflow_max_triggers = 1' 'potholes_workflow_max_bytes = 1000' \
        "[project.$TEST_PROJECT.paths]" 'potholes_max_bytes = 17'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_ceiling_lines)" = "$(_over workflow 'triggers 2 of 1, bytes 39 of 1000' "$wf"; echo; _over project 'triggers 1, bytes 18 of 17' "$DEVDOC_DIR/templates/potholes.md")" ]
}

@test "#1359: each invalid ceiling is warned about by key name and the close completes" {
    local cfg="$HOME/.claude/devagent/config.toml" t="project.$TEST_PROJECT.paths"
    local wf="potholes_workflow = \"$DEVAGENT_TMP/shared.md\""
    # _bad <key> <shown value>
    _bad() { printf "cleanup.sh: WARNING: cleanup: %s must be a whole number above 0, of at most 18 digits, got '%s'; this ceiling is not checked\n" "$t.$1" "$2"; }
    _own_entry
    cp "$cfg" "$DEVAGENT_TMP/clean.toml"
    _ceiling_cfg "[$t]" "$wf" 'potholes_workflow_max_triggers = 0' 'potholes_workflow_max_bytes = -5' \
        'potholes_max_triggers = 1.5' 'potholes_max_bytes = 17'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    # named, and the one valid ceiling is still checked
    [ "$(_ceiling_lines)" = "$(_bad potholes_workflow_max_triggers 0; _bad potholes_workflow_max_bytes -5; _bad potholes_max_triggers 1.5
_over project 'triggers 1 of an invalid ceiling, bytes 18 of 17' "$DEVDOC_DIR/templates/potholes.md")" ] || { _ceiling_lines; return 1; }
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
    cp "$DEVAGENT_TMP/clean.toml" "$cfg"
    _ceiling_cfg "[$t]" 'potholes_max_triggers = "lots"' 'potholes_max_bytes = ""'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_ceiling_lines)" = "$(_bad potholes_max_triggers lots; _bad potholes_max_bytes '')" ] || { _ceiling_lines; return 1; }
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}

@test "#1359: with no ceiling cleanup prints nothing new, also where the shared file's path is broken" {
    _own_entry
    _ceiling_cfg '[paths]' 'potholes_workflow = "relative/potholes.md"'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ -z "$(_ceiling_lines)" ]
    # today's two lookup messages (the devdoc exclude asks for each layer), and
    # no third from the report
    [ "$(printf '%s\n' "$output" | grep -c 'must be an ABSOLUTE path')" -eq 2 ] || { printf '%s\n' "$output"; return 1; }
}

@test "#1359: a size that cannot be measured is a warning, and the close completes" {
    _own_entry
    _ceiling_cfg '[paths]' 'potholes_workflow = "relative/potholes.md"' "[project.$TEST_PROJECT.paths]" 'potholes_max_bytes = 17'
    run "$DEVAGENT_ROOT/scripts/cleanup.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(_ceiling_lines)" = "cleanup.sh: WARNING: cleanup: the pothole register's size could not be checked against its ceiling" ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 23 x cleanup
}
