#!/usr/bin/env bats
load 'helpers/common'
load 'helpers/devdoc-repo'
load 'helpers/sigint'
bats_require_minimum_version 1.5.0

setup() {
    devagent_test_setup
    # #1055: commit_devdoc is true in the common config, so the default devDoc
    # must be outside git — else a ship could commit into an enclosing repository
    # (a TMPDIR inside a work tree). Real git: the stub below answers anything.
    if /usr/bin/git -C "$DEVDOC_DIR" rev-parse --git-dir >/dev/null 2>&1; then
        echo "DEVDOC_DIR is inside a git work tree: $DEVDOC_DIR" >&2
        return 1
    fi
    unset DEVAGENT_DEVDOC_LOCK_TOKEN DEVAGENT_DEVDOC_LOCK_DEADLINE
    ( cd "$SOURCE_DIR" && git checkout -q -b feat/1-x \
      && echo hi > a.txt && git add a.txt \
      && git -c user.email=t@example.com -c user.name=Test commit -q -m s )
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "feat/1-x"
    echo "MR body" > "$DEVDOC_DIR/Issue-1/mr.md"
    echo "kernels: add NEONv8 FMA tier" > "$DEVDOC_DIR/Issue-1/.devagent-title"
    # Stubs (all log via devagent_stub so devagent_assert_logged finds them).
    devagent_stub git ""
    devagent_stub gh "https://github.com/acme/testproj/pull/77"
    # Stub issue backend (separate dir override).
    mkdir -p "$DEVAGENT_TMP/fake-issue"
    cat > "$DEVAGENT_TMP/fake-issue/github.sh" <<EOF
#!/usr/bin/env bash
echo "issue/github \$@" >> "$DEVAGENT_STUB_LOG"
EOF
    chmod +x "$DEVAGENT_TMP/fake-issue/github.sh"
    export DEVAGENT_ISSUE_BACKEND_DIR="$DEVAGENT_TMP/fake-issue"
}
teardown() { devagent_test_teardown; }

@test "ship.sh pushes branch, creates MR, fires on_ship transition, stores mr_url" {
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devagent_assert_logged "git push --set-upstream origin feat/1-x"
    devagent_assert_logged "gh pr create --repo acme/testproj"
    devagent_assert_logged "issue/github transition acme/testproj 1 on_ship"
    grep -q 'mr_url *= *"https://github.com/acme/testproj/pull/77"' \
        "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
}

@test "ship.sh fails closed when the branch push fails — no MR, step 15 unmarked (#104)" {
    # git stub that fails ONLY on push (no-op success otherwise, like the default
    # stub). Guards against a refactor that wraps the push in `|| warn` and would
    # then create the PR, store mr_url, and mark step 18 after a failed push.
    cat > "$DEVAGENT_STUB_BIN/git" <<EOF
#!/usr/bin/env bash
printf 'git' >> "$DEVAGENT_STUB_LOG"
for a in "\$@"; do printf ' %s' "\$a" >> "$DEVAGENT_STUB_LOG"; done
printf '\n' >> "$DEVAGENT_STUB_LOG"
[ "\$1" = "push" ] && exit 1
exit 0
EOF
    chmod +x "$DEVAGENT_STUB_BIN/git"

    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    # push was attempted, but create-mr must never run after it fails
    devagent_assert_logged "git push --set-upstream origin feat/1-x"
    devagent_refute_logged "gh pr create"
    # no mr_url recorded, step 18 left unmarked
    run grep -q 'mr_url *= *"https://' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ "$status" -ne 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
}

@test "ship.sh: a divergent worktree_path warns on stderr (#879)" {
    # Table empty beside a non-empty top-level mirror for the shared Issue-1:
    # the read keeps the table value (#240) and the warning must reach the
    # operator, not a 2>/dev/null. push_mr=false stops it before any push.
    local st="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.push_mr" false
    devagent_state_set "$st" context.Issue-1.worktree_path ""
    devagent_state_set "$st" worktree_path "$DEVAGENT_TMP/elsewhere"
    run bash -c "'$DEVAGENT_ROOT/scripts/ship.sh' '$TEST_PROJECT' Issue-1 </dev/null"
    [ "$status" -ne 0 ]
    [[ "$output" == *'[context.Issue-1].worktree_path = ""'* ]]
}

@test "ship.sh halts when push_mr=false and non-interactive (no DA_YES)" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.push_mr" false
    # Force closed stdin so confirm() sees non-tty regardless of how bats
    # itself was invoked. Without </dev/null this hangs when bats is run
    # from an interactive terminal (read -r -p blocks waiting for input).
    run bash -c "'$DEVAGENT_ROOT/scripts/ship.sh' '$TEST_PROJECT' Issue-1 </dev/null"
    [ "$status" -ne 0 ]
    # Checklist unchanged for step 18.
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
    # Plan was printed (the permission gate text goes to stderr; bats merges it into $output).
    [[ "$output" == *"ship plan"* ]]
    # No MR url recorded. (run+status, not vacuous `! grep`; checked after $output use.)
    run grep -q '^mr_url' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ "$status" -ne 0 ]
}

@test "ship.sh proceeds when push_mr=false but DA_YES=1 bypasses" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.push_mr" false
    DA_YES=1 run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -q '^mr_url' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "ship.sh warns on unmerged deps but proceeds without --strict-deps" {
    DEVAGENT_STATE_DIR="$HOME/.claude/devagent/state" \
        "$DEVAGENT_ROOT/scripts/depends.sh" --project "$TEST_PROJECT" Issue-1 on Issue-99
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARNING"* ]]
    [[ "$output" == *"Issue-99"* ]]
    grep -q '^mr_url' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "ship.sh blocks on unmerged deps when --strict-deps is set" {
    DEVAGENT_STATE_DIR="$HOME/.claude/devagent/state" \
        "$DEVAGENT_ROOT/scripts/depends.sh" --project "$TEST_PROJECT" Issue-1 on Issue-99
    run "$DEVAGENT_ROOT/scripts/ship.sh" --strict-deps "$TEST_PROJECT" Issue-1
    [ "$status" -eq 2 ]
    [[ "$output" == *"blocking ship"* ]]
    run grep -q '^mr_url' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ "$status" -ne 0 ]
}

# _dep_with_pr <shell>: Issue-1 depends on Issue-99, whose PR is recorded; `gh pr view`
# (the real code backend's mr-state read) runs <shell>, and `gh pr create` opens pull/77.
_dep_with_pr() {
    DEVAGENT_STATE_DIR="$HOME/.claude/devagent/state" \
        "$DEVAGENT_ROOT/scripts/depends.sh" --project "$TEST_PROJECT" Issue-1 on Issue-99
    devagent_state_set "$(_state_file)" context.Issue-99.mr_url "https://github.com/acme/testproj/pull/99"
    cat > "$DEVAGENT_STUB_BIN/gh" <<EOF
#!/usr/bin/env bash
echo "gh \$*" >> "$DEVAGENT_STUB_LOG"
case "\$1 \$2" in
  "pr view") $1 ;;
  "pr create") printf '%s' "https://github.com/acme/testproj/pull/77" ;;
esac
EOF
    chmod +x "$DEVAGENT_STUB_BIN/gh"
}

@test "#828 --strict-deps ships when the dependency's PR is merged" {
    _dep_with_pr 'echo MERGED'
    run "$DEVAGENT_ROOT/scripts/ship.sh" --strict-deps "$TEST_PROJECT" Issue-1
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" != *unsatisfied* ]]
    devagent_assert_logged "gh pr view https://github.com/acme/testproj/pull/99"
    devagent_assert_logged "gh pr create --repo acme/testproj"
}

@test "#828 a dependency read that times out warns and ship goes on" {
    _dep_with_pr 'exec sleep 600'
    export DEVAGENT_MERGEMR_READ_SECS=1
    _guarded_ship
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARNING: Issue-1: unsatisfied dependencies: Issue-99 (could not read Issue-99 PR state: timed out after 1s)"* ]]
    devagent_assert_logged "gh pr create --repo acme/testproj"
}

# The read answers MERGED after the interrupt, so a ship that went on would push.
@test "#828 Ctrl-C during a dependency read stops ship before the push" {
    _dep_with_pr ": > '$DEVAGENT_TMP/reading'; sleep 2; echo MERGED"
    export DEVAGENT_MERGEMR_READ_SECS=5
    _sigint_ship "$DEVAGENT_TMP/reading"
    [ "$INT_RC" = -2 ] || [ "$INT_RC" = 130 ]
    devagent_refute_logged "git push"
    devagent_refute_logged "gh pr create"
    run grep -F 'pull/77' "$(_state_file)"
    [ "$status" -eq 1 ]
}

@test "ship.sh fork_only targets the fork and skips upstream transition" {
    # Enable fork_only on the test project.
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.fork_only" true
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    # MR targets the fork
    devagent_assert_logged "gh pr create --repo me/testproj"
    [[ "$output" == *"skipping on_ship transition"* ]]
    # Upstream issue transition skipped (key fork_only invariant; run+status, checked after $output use).
    devagent_refute_logged "issue/github transition"
}

@test "ship.sh warns and completes when a non-fork_only on_ship transition fails (#344 graceful degrade)" {
    # Non-fork_only project (default setup): the configured tracker IS called, so a
    # rejecting backend exercises the tolerate path (spec §11; ship.sh:339-340).
    # Override the issue stub to reject ONLY the transition verb (exit 1).
    cat > "$DEVAGENT_TMP/fake-issue/github.sh" <<EOF
#!/usr/bin/env bash
echo "issue/github \$@" >> "$DEVAGENT_STUB_LOG"
[ "\$1" = "transition" ] && exit 1
exit 0
EOF
    chmod +x "$DEVAGENT_TMP/fake-issue/github.sh"

    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    # ship degrades to a warn and still succeeds.
    [ "$status" -eq 0 ]
    # The transition WAS attempted (proves we hit the real path, not fork_only skip)...
    devagent_assert_logged "issue/github transition acme/testproj 1 on_ship"
    # ...and its failure produced a warn on stderr (merged into $output by `run`),
    # not a die. Substring match: the real message has a `warning: ` prefix.
    [[ "$output" == *"on_ship transition failed"* ]]
    # ship completed regardless: mr_url stored and step 18 marked.
    grep -q 'mr_url *= *"https://github.com/acme/testproj/pull/77"' \
        "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
}

# ---- #88: cross-repo create-mr head qualification (A1) ----
# Default project: fork_first=false, upstream=acme/testproj, fork=me/testproj →
# the MR target (acme) owner differs from the fork/push-remote owner (me), so a
# bare head is unresolvable by gh; ship.sh must qualify it as <fork_owner>:<branch>.

@test "ship.sh qualifies the PR head as <fork_owner>:<branch> for a cross-repo MR (#88)" {
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh pr create --repo acme/testproj"
    grep -qE "gh pr create .* --head me:feat/1-x( |$)" "$DEVAGENT_STUB_LOG"
}

@test "ship.sh keeps a bare PR head under fork_only (target owner == fork owner) (#88)" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.fork_only" true
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh pr create --repo me/testproj"
    grep -qE "gh pr create .* --head feat/1-x( |$)" "$DEVAGENT_STUB_LOG"
    run grep -qE "gh pr create .* --head me:feat/1-x" "$DEVAGENT_STUB_LOG"
    [ "$status" -ne 0 ]
}

@test "ship.sh keeps a bare PR head when fork owner == target owner (same-repo) (#88)" {
    # fork == upstream → no cross-repo, head stays bare.
    devagent_config_set "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.code_source.fork" "acme/testproj"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -qE "gh pr create .* --head feat/1-x( |$)" "$DEVAGENT_STUB_LOG"
}

@test "ship.sh fork_only without code_source.fork dies" {
    devagent_config_unset "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.code_source.fork"
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.fork_only" true
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"fork_only=true requires code_source.fork"* ]]
}

@test "ship.sh routes Issue-Fork-* transition to issue_source_fork tracker" {
    cat >> "$HOME/.claude/devagent/config.toml" <<EOF

[project.$TEST_PROJECT.issue_source_fork]
backend = "github"
repo    = "me/testproj"
EOF
    mkdir -p "$DEVDOC_DIR/Issue-Fork-51"
    echo "MR body" > "$DEVDOC_DIR/Issue-Fork-51/mr.md"
    echo "fork issue title" > "$DEVDOC_DIR/Issue-Fork-51/.devagent-title"
    bash "$DEVAGENT_ROOT/scripts/checklist-init.sh" --template standard \
        "$DEVDOC_DIR/Issue-Fork-51"
    mark_step "$DEVDOC_DIR/Issue-Fork-51/checklist.md" 17 x
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" active_issue "Issue-Fork-51"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" issue_dir "$DEVDOC_DIR/Issue-Fork-51"
    ( cd "$SOURCE_DIR" && git checkout -q -b feat/fork-51 \
        && echo x >a.txt && git add a.txt \
        && git -c user.email=t@example.com -c user.name=Test commit -q -m s )
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "feat/fork-51"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-Fork-51
    [ "$status" -eq 0 ]
    devagent_assert_logged "issue/github transition me/testproj 51 on_ship"
    devagent_refute_logged "issue/github transition acme/testproj"
}

@test "ship.sh under fork_only still transitions an Issue-Fork-* issue's own tracker (#710 review)" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.fork_only" true
    cat >> "$HOME/.claude/devagent/config.toml" <<EOF

[project.$TEST_PROJECT.issue_source_fork]
backend = "github"
repo    = "me/testproj"
EOF
    mkdir -p "$DEVDOC_DIR/Issue-Fork-51"
    echo "MR body" > "$DEVDOC_DIR/Issue-Fork-51/mr.md"
    echo "fork issue title" > "$DEVDOC_DIR/Issue-Fork-51/.devagent-title"
    bash "$DEVAGENT_ROOT/scripts/checklist-init.sh" --template standard \
        "$DEVDOC_DIR/Issue-Fork-51"
    mark_step "$DEVDOC_DIR/Issue-Fork-51/checklist.md" 17 x
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" active_issue "Issue-Fork-51"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" issue_dir "$DEVDOC_DIR/Issue-Fork-51"
    ( cd "$SOURCE_DIR" && git checkout -q -b feat/fork-51 \
        && echo x >a.txt && git add a.txt \
        && git -c user.email=t@example.com -c user.name=Test commit -q -m s )
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "feat/fork-51"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-Fork-51
    [ "$status" -eq 0 ]
    devagent_assert_logged "issue/github transition me/testproj 51 on_ship"
    devagent_refute_logged "issue/github transition acme/testproj"
}

@test "ship.sh skips transition for Issue-Fork-* with no issue_source_fork configured" {
    mkdir -p "$DEVDOC_DIR/Issue-Fork-51"
    echo "MR body" > "$DEVDOC_DIR/Issue-Fork-51/mr.md"
    echo "fork issue title" > "$DEVDOC_DIR/Issue-Fork-51/.devagent-title"
    bash "$DEVAGENT_ROOT/scripts/checklist-init.sh" --template standard \
        "$DEVDOC_DIR/Issue-Fork-51"
    mark_step "$DEVDOC_DIR/Issue-Fork-51/checklist.md" 17 x
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" active_issue "Issue-Fork-51"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" issue_dir "$DEVDOC_DIR/Issue-Fork-51"
    ( cd "$SOURCE_DIR" && git checkout -q -b feat/fork-51 \
        && echo x >a.txt && git add a.txt \
        && git -c user.email=t@example.com -c user.name=Test commit -q -m s )
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "feat/fork-51"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-Fork-51
    [ "$status" -eq 0 ]
    [[ "$output" == *"no issue tracker configured for Issue-Fork-51"* ]]
    devagent_refute_logged "issue/github transition"
}

@test "ship.sh reads PR title from .devagent-title, not mr.md line 1" {
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devagent_assert_logged "kernels: add NEONv8 FMA tier"
}

@test "ship.sh opens draft PR when .devagent-draft marker is present" {
    touch "$DEVDOC_DIR/Issue-1/.devagent-draft"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devagent_assert_logged "--draft"
}

# include_coauthor strip-guard (#31). The default `gh` stub records argv only, so
# these install a body-capturing stub that also logs the --body-file CONTENTS,
# bracketed by BODYSTART/BODYEND, so the test can assert on the PR body itself.
# NB: `! cmd | grep` is vacuous under bats; use run + status for the negative.
_install_body_capturing_gh_stub() {
    cat > "$DEVAGENT_STUB_BIN/gh" <<STUB
#!/usr/bin/env bash
printf '%s' gh >> "$DEVAGENT_STUB_LOG"
for a in "\$@"; do printf ' %s' "\$a" >> "$DEVAGENT_STUB_LOG"; done
printf '\n' >> "$DEVAGENT_STUB_LOG"
prev=""
for a in "\$@"; do
  [ "\$prev" = "--body-file" ] && printf 'BODYSTART\n%s\nBODYEND\n' "\$(cat "\$a")" >> "$DEVAGENT_STUB_LOG"
  prev="\$a"
done
printf '%s' "https://github.com/acme/testproj/pull/77"
STUB
    chmod +x "$DEVAGENT_STUB_BIN/gh"
}

@test "ship.sh strips Co-Authored-By from PR body when include_coauthor=false; mr.md untouched" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.include_coauthor" false
    printf '%s\n' 'PR summary' '' 'Co-Authored-By: Claude <noreply@anthropic.com>' \
        > "$DEVDOC_DIR/Issue-1/mr.md"
    _install_body_capturing_gh_stub

    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    body_sent="$(sed -n '/BODYSTART/,/BODYEND/p' "$DEVAGENT_STUB_LOG")"
    # The body handed to create-mr has NO co-author line...
    run grep -qi "co-authored-by" <<<"$body_sent"
    [ "$status" -ne 0 ]
    echo "$body_sent" | grep -q "PR summary"
    # ...but mr.md on disk is the durable record and stays untouched.
    grep -qi "co-authored-by" "$DEVDOC_DIR/Issue-1/mr.md"
}

@test "ship.sh keeps Co-Authored-By in PR body when include_coauthor unset (default true)" {
    printf '%s\n' 'PR summary' '' 'Co-Authored-By: Claude <noreply@anthropic.com>' \
        > "$DEVDOC_DIR/Issue-1/mr.md"
    _install_body_capturing_gh_stub

    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    body_sent="$(sed -n '/BODYSTART/,/BODYEND/p' "$DEVAGENT_STUB_LOG")"
    echo "$body_sent" | grep -qi "co-authored-by"
}

@test "ship.sh fails closed when the body is empty after coauthor strip (#31)" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.include_coauthor" false
    # Pathological: mr.md is ONLY a trailer + blank lines → empty after strip.
    printf '%s\n' '' 'Co-Authored-By: Claude <noreply@anthropic.com>' '' \
        > "$DEVDOC_DIR/Issue-1/mr.md"
    _install_body_capturing_gh_stub

    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"empty after Co-Authored-By strip"* ]]
    # Fail-closed: no PR was created, no mr_url recorded. (run+status, not `! grep`,
    # which is vacuous under bats — the `!` exempts it from the failure trap.)
    devagent_refute_logged "gh pr create"
    run grep -q '^mr_url' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ "$status" -ne 0 ]
}

@test "ship.sh bases a stacked-child PR on the parent branch, not default_baseline (#34)" {
    # Install a real-git-EXCEPT-push stub FIRST — setup() stubs git to "", which
    # would make the topology-building git commands below no-ops. With this stub,
    # for-each-ref/rev-list/checkout/commit run for real; only `push` is intercepted
    # (no remote in the test repo). gh is stubbed to capture --base.
    cat > "$DEVAGENT_STUB_BIN/git" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "push" ]; then echo "git push \$*" >> "$DEVAGENT_STUB_LOG"; exit 0; fi
exec /usr/bin/git "\$@"
EOF
    chmod +x "$DEVAGENT_STUB_BIN/git"
    devagent_stub gh "https://github.com/acme/testproj/pull/77"
    # Topology: main → feat/parent → feat/child (stacked). main is the test repo's
    # default branch (devagent_test_setup inits with init.defaultBranch=main).
    cd "$SOURCE_DIR"
    git checkout -q main
    git checkout -q -b feat/parent
    echo p > p.txt && git add p.txt
    git -c user.email=t@e.com -c user.name=T commit -q -m parent
    parent_tip="$(git rev-parse HEAD)"
    git checkout -q -b feat/child
    echo c > c.txt && git add c.txt
    git -c user.email=t@e.com -c user.name=T commit -q -m child
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "feat/child"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$parent_tip"
    echo "MR body" > "$DEVDOC_DIR/Issue-1/mr.md"
    echo "child title" > "$DEVDOC_DIR/Issue-1/.devagent-title"

    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    # PR opened against the parent branch ...
    grep -qE "gh pr create .* --base feat/parent( |$)" "$DEVAGENT_STUB_LOG"
    # ... NOT the default base. (run+status, not vacuous `! grep`.)
    run grep -qE "gh pr create .* --base main( |$)" "$DEVAGENT_STUB_LOG"
    [ "$status" -ne 0 ]
}

@test "ship.sh qualifies the head AND bases on the parent for a stacked cross-repo child (#88)" {
    # head-qualification (#88) and stacked-base (#34) are orthogonal: a cross-repo
    # stacked child must get BOTH a qualified head and the parent base.
    cat > "$DEVAGENT_STUB_BIN/git" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "push" ]; then echo "git push \$*" >> "$DEVAGENT_STUB_LOG"; exit 0; fi
exec /usr/bin/git "\$@"
EOF
    chmod +x "$DEVAGENT_STUB_BIN/git"
    devagent_stub gh "https://github.com/acme/testproj/pull/77"
    cd "$SOURCE_DIR"
    git checkout -q main
    git checkout -q -b feat/parent
    echo p > p.txt && git add p.txt
    git -c user.email=t@e.com -c user.name=T commit -q -m parent
    parent_tip="$(git rev-parse HEAD)"
    git checkout -q -b feat/child
    echo c > c.txt && git add c.txt
    git -c user.email=t@e.com -c user.name=T commit -q -m child
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "feat/child"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$parent_tip"
    echo "MR body" > "$DEVDOC_DIR/Issue-1/mr.md"
    echo "child title" > "$DEVDOC_DIR/Issue-1/.devagent-title"

    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -qE "gh pr create .* --head me:feat/child( |$)" "$DEVAGENT_STUB_LOG"
    grep -qE "gh pr create .* --base feat/parent( |$)" "$DEVAGENT_STUB_LOG"
}

# --- #148: modified-tracked-files gate -------------------------------------
# Review (15) / redmr (16) fixes applied after commit (12) used to strand in
# the working tree; ship.sh pushed the branch without them. The gate refuses
# to push when tracked files are modified in work_dir; untracked-only noise
# (build dirs, scratch files) still ships. Uses the real-git-except-push stub
# so `git status --porcelain` reflects the actual tree.
_install_real_git_except_push_stub() {
    cat > "$DEVAGENT_STUB_BIN/git" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "push" ]; then echo "git push \$*" >> "$DEVAGENT_STUB_LOG"; exit 0; fi
exec /usr/bin/git "\$@"
EOF
    chmod +x "$DEVAGENT_STUB_BIN/git"
}

# #989: one commit on the CURRENTLY checked-out <branch> in $SOURCE_DIR (it does
# not check the branch out), with baseline_sha set to that commit's parent so
# the branch is exactly one commit ahead. /usr/bin/git explicitly: a stubbed
# git on PATH must not turn this into a no-op.
_one_commit_ahead() {
    local branch="$1" parent
    [ "$(cd "$SOURCE_DIR" && /usr/bin/git rev-parse --abbrev-ref HEAD)" = "$branch" ] \
        || { echo "_one_commit_ahead: $branch is not checked out" >&2; return 1; }
    parent="$(cd "$SOURCE_DIR" && /usr/bin/git rev-parse HEAD)"
    ( cd "$SOURCE_DIR" && echo ahead > ahead.txt && /usr/bin/git add ahead.txt \
      && /usr/bin/git -c user.email=t@example.com -c user.name=Test commit -q -m ahead )
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$parent"
}

@test "ship.sh refuses to push when tracked files are modified (#148)" {
    _install_real_git_except_push_stub
    echo "stranded review fix" >> "$SOURCE_DIR/a.txt"   # tracked, modified, uncommitted
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"modified tracked file"* ]]
    # Fail-closed: no PR, no mr_url, step 18 untouched. (run+status, not
    # vacuous `! grep` — see SC2314 gate.)
    devagent_refute_logged "gh pr create"
    run grep -q '^mr_url' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ "$status" -ne 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
}

@test "ship.sh ships clean when only untracked files are present (#148)" {
    _install_real_git_except_push_stub
    echo scratch > "$SOURCE_DIR/scratch.tmp"            # untracked-only noise
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh pr create --repo acme/testproj"
    grep -q '^mr_url' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "ship.sh dies fail-closed when worktree_path points at a dead tree (#148)" {
    _install_real_git_except_push_stub
    # Stale worktree_path (state-race / pruned-worktree scenario): the gate must
    # refuse loudly, not silently no-op against a path git cannot inspect.
    state_file="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    # devagent_state_set adds-or-replaces a top-level key (emitted before the
    # [parked] table), so it cannot land the key inside [parked] the way a bare
    # sed-append would — the if/else the old sed pair needed collapses to one call.
    devagent_state_set "$state_file" worktree_path "$DEVAGENT_TMP/gone-worktree"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"not a usable git tree"* ]]
    devagent_refute_logged "gh pr create"
    run grep -q '^mr_url' "$state_file"
    [ "$status" -ne 0 ]
}

@test "ship.sh zero-diff auto-skip fires before the #148 gate (dirty tree, no commits)" {
    _install_real_git_except_push_stub
    # baseline = branch tip → rev-list empty → artifact-only auto-skip path,
    # even though the tree is dirty (devdoc-style edits must not block it).
    tip="$(cd "$SOURCE_DIR" && /usr/bin/git rev-parse HEAD)"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$tip"
    echo "dirty" >> "$SOURCE_DIR/a.txt"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"zero-diff"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 '-' ship
    devagent_refute_logged "gh pr create"
}

@test "ship.sh falls back to default base with a warning when the stacked parent is absent on the target repo (#41)" {
    # Same topology as the #34 test, but gh's `api` (branch-exists) reports the
    # parent ABSENT (exit 1) → ship must base on the default base + warn, not
    # surface a raw gh error or base on the missing parent.
    cat > "$DEVAGENT_STUB_BIN/git" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "push" ]; then echo "git push \$*" >> "$DEVAGENT_STUB_LOG"; exit 0; fi
exec /usr/bin/git "\$@"
EOF
    chmod +x "$DEVAGENT_STUB_BIN/git"
    cat > "$DEVAGENT_STUB_BIN/gh" <<EOF
#!/usr/bin/env bash
# branch-exists makes two api calls (#243): the branch probe 404s (parent
# absent) but the repo-readability probe succeeds (the repo IS readable), so
# branch-exists returns rc 1 = confirmed-absent — not rc 2 — and ship falls
# back to the default base + warns.
if [ "\$1" = "api" ]; then
  case "\$*" in
    *"/branches/"*) echo "gh: Branch not found (HTTP 404)" >&2; exit 1 ;;   # branch absent
    *)              exit 0 ;;                                                # repo readable
  esac
fi
echo "gh \$*" >> "$DEVAGENT_STUB_LOG"
printf '%s' "https://github.com/acme/testproj/pull/77"
EOF
    chmod +x "$DEVAGENT_STUB_BIN/gh"
    cd "$SOURCE_DIR"
    git checkout -q main
    git checkout -q -b feat/parent
    echo p > p.txt && git add p.txt
    git -c user.email=t@e.com -c user.name=T commit -q -m parent
    parent_tip="$(git rev-parse HEAD)"
    git checkout -q -b feat/child
    echo c > c.txt && git add c.txt
    git -c user.email=t@e.com -c user.name=T commit -q -m child
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "feat/child"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$parent_tip"
    echo "MR body" > "$DEVDOC_DIR/Issue-1/mr.md"
    echo "child title" > "$DEVDOC_DIR/Issue-1/.devagent-title"

    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"not found on"* ]]                                # the #41 warning fired
    grep -qE "gh pr create .* --base main( |$)" "$DEVAGENT_STUB_LOG"   # fell back to the default base
    run grep -qE "gh pr create .* --base feat/parent( |$)" "$DEVAGENT_STUB_LOG"
    [ "$status" -ne 0 ]                                                # NOT the absent parent
}

@test "ship.sh falls back to the default base when the stacked parent's PR already merged (#154, live PR #152/#153)" {
    # The live misfire route. A sibling whose PR SQUASH-merged is re-detected via
    # refs/remotes: its real tip still satisfies the #48 merge-base predicate and is
    # NOT an ancestor of the advanced base, so neither Layer A nor Layer B (tier-2,
    # not tier-1) drops it, and branch-exists confirms it still exists (a merged PR
    # does not delete its branch). Only the forge merged-PR-head check (Layer C)
    # catches it. ship must base the child PR on the DEFAULT base + warn, never on
    # the dead parent. THIS TEST FAILS with only Layers A+B applied — the
    # load-bearing proof that the staleness fix alone does not close #154 (AC #2).
    _install_real_git_except_push_stub
    # Discriminating gh stub: branch-exists (api) → present (0); merged-pr-head
    # (pr list) → 1 merged PR (the parent is dead); pr create → URL (logged).
    cat > "$DEVAGENT_STUB_BIN/gh" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "api" ]; then exit 0; fi                                  # branch-exists → present
if [ "\$1" = "pr" ] && [ "\$2" = "list" ]; then echo 1; exit 0; fi    # merged-pr-head → one merged PR
echo "gh \$*" >> "$DEVAGENT_STUB_LOG"
printf '%s' "https://github.com/acme/testproj/pull/77"
EOF
    chmod +x "$DEVAGENT_STUB_BIN/gh"

    cd "$SOURCE_DIR"
    git checkout -q main
    git branch -q -D feat/1-x                          # setup branch shares baseline B0 — drop to avoid a spurious sibling
    B0="$(git rev-parse HEAD)"
    git checkout -q -b dead/parent                      # the parent: real work off B0 (e90-like)
    echo p > dp.txt && git add dp.txt
    git -c user.email=t@e.com -c user.name=T commit -q -m "parent work"
    parent_tip="$(git rev-parse HEAD)"
    git checkout -q main                                # its PR squash-merges as a NEW commit; main advances past B0
    echo sq > squash.txt && git add squash.txt
    git -c user.email=t@e.com -c user.name=T commit -q -m "squash-merge of dead/parent (#147-like)"
    git checkout -q -b feat/child "$B0"                 # child cut from main at B0
    echo c > c.txt && git add c.txt
    git -c user.email=t@e.com -c user.name=T commit -q -m child
    # remote-tracking refs: origin/main advanced, origin/dead/parent at the real tip.
    git update-ref refs/remotes/origin/main "$(git rev-parse main)"
    git update-ref refs/remotes/origin/dead/parent "$parent_tip"
    git branch -q -D dead/parent                        # detection is via refs/remotes (the live route)
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "feat/child"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$B0"
    echo "MR body" > "$DEVDOC_DIR/Issue-1/mr.md"
    echo "child title" > "$DEVDOC_DIR/Issue-1/.devagent-title"

    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"merged PR"* ]]                                   # the #154 Layer C warning fired
    grep -qE "gh pr create .* --base main( |$)" "$DEVAGENT_STUB_LOG"   # based on the default base
    run grep -qE "gh pr create .* --base dead/parent( |$)" "$DEVAGENT_STUB_LOG"
    [ "$status" -ne 0 ]                                                # NOT the dead parent
}

@test "ship.sh zero-diff guard rev-lists the issue branch, not source_dir HEAD (#68)" {
    # The bug: rev-list HEAD ^baseline in source_dir, whose checkout need not be the
    # issue branch (never is under a worktree). Here feat/1-x has a commit but
    # source_dir HEAD is detached at the baseline, so HEAD ^baseline is empty → the
    # guard wrongly marks step 18 [-] and the branch's work is never pushed.
    _install_real_git_except_push_stub
    base="$(cd "$SOURCE_DIR" && /usr/bin/git rev-parse feat/1-x~1)"     # feat/1-x's fork point
    ( cd "$SOURCE_DIR" && /usr/bin/git checkout -q "$base" )            # detach HEAD at baseline; HEAD != feat/1-x
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$base"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"zero-diff"* ]]                                    # NOT treated as artifact-only
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
    devagent_assert_logged "gh pr create"                              # the branch's work reaches a PR
}

@test "ship.sh zero-diff guard does not skip on a rev-list failure (#68)" {
    # The trailing 2>/dev/null collapsed a rev-list FAILURE into empty → the
    # destructive skip. A bogus baseline_sha makes rev-list fail; the guard must NOT
    # silently mark step 15 [-] — it must proceed (fail-safe by direction, cf. #25).
    _install_real_git_except_push_stub
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "0000000000000000000000000000000000000000"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"zero-diff"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
}

@test "ship refuses while preship (17) is non-terminal; absent step ungated (#149)" {
    # The common fixture predates #149 (no preship line) — add a pending one.
    printf -- '- [ ] 17. preship\n' >> "$DEVDOC_DIR/Issue-1/checklist.md"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"preship is non-terminal"* ]]
    # Absent step (pre-#149 checklist) => no gate at this check; ship then
    # proceeds past it (fixture dies later at push, which is fine — assert
    # only that THIS gate did not fire and the run got past it).
    delete_step "$DEVDOC_DIR/Issue-1/checklist.md" 17
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [[ "$output" != *"preship is non-terminal"* ]]
}

@test "ship.sh dies fail-closed when create-mr returns an empty URL — no mr_url, step 18 unmarked (#337)" {
  # ship.sh:323 `[ -n "$mr_url" ] || die` is the only OUTPUT-validation die in
  # ship.sh with no pin. Stub gh to emit an empty PR URL on `pr create`; push
  # succeeds, create-mr returns "", ship must die BEFORE storing mr_url / marking.
  cat > "$DEVAGENT_STUB_BIN/gh" <<EOF
#!/usr/bin/env bash
printf 'gh' >> "$DEVAGENT_STUB_LOG"
for a in "\$@"; do printf ' %s' "\$a" >> "$DEVAGENT_STUB_LOG"; done
printf '\n' >> "$DEVAGENT_STUB_LOG"
exit 0
EOF
  chmod +x "$DEVAGENT_STUB_BIN/gh"

  run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
  [ "$status" -ne 0 ]
  [[ "$output" == *"empty URL"* ]]                                    # the fail-closed die fired
  run grep -q '^mr_url' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
  [ "$status" -ne 0 ]                                                 # no mr_url stored
  grep -qE '^- \[ \] +18\. ship' "$DEVDOC_DIR/Issue-1/checklist.md"   # step 15 unmarked
}

# ---- #710: on_ship is gated by permissions.transition_issue and names its target ----

@test "ship.sh passes --project to on_ship (#710)" {
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devagent_assert_logged "issue/github transition acme/testproj 1 on_ship --project testproj"
}

@test "ship.sh with transition_issue=false fires no on_ship, says why, plan line names the gate (#710)" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.transition_issue" false
    # push_mr=false makes permission_gate print the plan (a pre-granted gate prints none)
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.push_mr" false
    DA_YES=1 run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"issue:      Issue-1 → on_ship: skipped (permissions.transition_issue not enabled)"* ]]
    [[ "$output" == *"ship: on_ship transition for testproj/Issue-1 skipped — permissions.transition_issue not enabled (remote tracker state left unchanged)"* ]]
    devagent_refute_logged "transition"
    grep -q 'mr_url *= *"https://github.com/acme/testproj/pull/77"' \
        "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "ship.sh plan line names tracker repo and state (#710)" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.push_mr" false
    DA_YES=1 run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *'issue:      Issue-1 → on_ship: "In Review" on acme/testproj'* ]]
}

@test "ship.sh fork_only plan line says skipped (fork_only) (#710)" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.fork_only" true
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.push_mr" false
    DA_YES=1 run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"issue:      Issue-1 → on_ship: skipped (fork_only)"* ]]
    devagent_refute_logged "issue/github transition"
}

@test "ship.sh with no issue_source skips the transition instead of dying (#710)" {
    # ship read issue_source.backend/repo without a fallback and died under set -e;
    # it now falls through to no-tracker like sync and draft start.
    devagent_config_unset "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.issue_source"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"ship: no issue tracker configured for Issue-1; skipping on_ship transition"* ]]
    devagent_refute_logged "issue/github transition"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
}

# ---- #885: self-marks by name -----------------------------------------------
@test "#885 ship marks its row by name on a checklist whose row number differs" {
    shift_steps_from "$DEVDOC_DIR/Issue-1/checklist.md" ship        # ship is now 19
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"refusing to mark"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 19 x ship
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 20 ' ' mergetoall
    grep -q '^last_step[[:space:]]*=[[:space:]]*"19"' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "#885 ship's zero-diff skip marks its row by name on a checklist whose row number differs" {
    _install_real_git_except_push_stub
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha \
        "$( cd "$SOURCE_DIR" && /usr/bin/git rev-parse feat/1-x )"   # no commits ahead
    shift_steps_from "$DEVDOC_DIR/Issue-1/checklist.md" ship
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"refusing to mark"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 19 '-' ship
}

# ---- #885: ship's target-repo rule is config_code_target_repo (lib/config.sh) ----
# _target_repo: the helper as mergemr calls it (bare, setter-global).
_target_repo() {
    bash -c '
        set -euo pipefail
        DEVAGENT_ROOT="$1"
        . "$DEVAGENT_ROOT/scripts/lib/paths.sh"
        . "$DEVAGENT_ROOT/scripts/lib/io.sh"
        . "$DEVAGENT_ROOT/scripts/lib/config.sh"
        config_code_target_repo "$2"
        printf "target=%s|fork=%s|first=%s|only=%s\n" "$CODE_TARGET_REPO" "$CODE_FORK" "$CODE_FORK_FIRST" "$CODE_FORK_ONLY"
    ' _ "$DEVAGENT_ROOT" "$TEST_PROJECT"
}

@test "#885 fork_first PR targets the fork via config_code_target_repo" {
    local cfg="$HOME/.claude/devagent/config.toml"
    run _target_repo
    [ "$status" -eq 0 ]
    [[ "$output" == *"target=acme/testproj"* ]]
    devagent_config_set_bool "$cfg" "project.$TEST_PROJECT.fork_first" true
    run _target_repo
    [ "$status" -eq 0 ]
    [[ "$output" == *"target=me/testproj"* ]]
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh pr create --repo me/testproj"
}

@test "#885 config_code_target_repo: fork_only implies fork_first; without a fork it dies" {
    local cfg="$HOME/.claude/devagent/config.toml"
    devagent_config_set_bool "$cfg" "project.$TEST_PROJECT.fork_only" true
    run _target_repo
    [ "$status" -eq 0 ]
    [[ "$output" == *"target=me/testproj"* ]]
    devagent_config_unset "$cfg" "project.$TEST_PROJECT.code_source.fork"
    run _target_repo
    [ "$status" -ne 0 ]
    [[ "$output" == *"fork_only=true requires code_source.fork to be set"* ]]
    [[ "$output" != *"target="* ]]
}

@test "#1016 config_code_target_repo: a local project targets source_dir and ignores the fork keys" {
    local cfg="$HOME/.claude/devagent/config.toml"
    devagent_config_set "$cfg" "project.$TEST_PROJECT.code_source.backend" local
    devagent_config_set_bool "$cfg" "project.$TEST_PROJECT.fork_first" true
    devagent_config_set_bool "$cfg" "project.$TEST_PROJECT.fork_only" true
    run _target_repo
    [ "$status" -eq 0 ]
    [ "$output" = "target=$SOURCE_DIR|fork=|first=false|only=false" ]
    devagent_config_unset "$cfg" "project.$TEST_PROJECT.code_source.fork"
    run _target_repo
    [ "$status" -eq 0 ]
    [ "$output" = "target=$SOURCE_DIR|fork=|first=false|only=false" ]
}

@test "ship on a starter checklist refuses while preship is pending and passes once it is [x] (#989)" {
    _install_real_git_except_push_stub
    _one_commit_ahead feat/1-x
    make_starter_issue 15
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 17 ' ' preship
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"preship is non-terminal (preship:[ ])"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
    devagent_refute_logged "gh pr create"
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 17 x
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh pr create --repo acme/testproj"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
}

# --- #1055: ship commits the issue's devDoc folder alone ----------------------

# _ship_git_devdoc — real git (push stubbed), then a devDoc repository one level
# above DEVDOC_DIR (testproj/Issue-1, testproj/Issue-2, proj2/Issue-9 seeded),
# with another issue left modified and an untracked capture.
_ship_git_devdoc() {
    _install_real_git_except_push_stub
    devdoc_parent_repo_fixture
    printf 'edit\n' >> "$DEVDOC_DIR/Issue-2/checklist.md"
    mkdir -p "$DEVDOC_DIR/Captures/c1"
    printf '# c1\n' > "$DEVDOC_DIR/Captures/c1/draft.md"
}

_ship_count() { /usr/bin/git -C "$DEVDOC_REPO" rev-list --count HEAD; }

# _ship_head_only_issue1 — the HEAD commit lists at least one path, all under
# testproj/Issue-1/, including its checklist.
_ship_head_only_issue1() {
    local names p
    names="$(/usr/bin/git -C "$DEVDOC_REPO" show --name-only --format= HEAD)"
    [[ "$names" == *"testproj/Issue-1/checklist.md"* ]] || return 1
    while IFS= read -r p; do
        [ -z "$p" ] || [[ "$p" == testproj/Issue-1/* ]] || { echo "outside Issue-1: $p" >&2; return 1; }
    done <<< "$names"
}

@test "ship.sh commits only the issue folder to devDoc with row 18 [x] (#1055)" {
    _ship_git_devdoc
    before="$(_ship_count)"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh pr create --repo acme/testproj"
    [ "$(_ship_count)" -eq $((before + 1)) ]
    [ "$(/usr/bin/git -C "$DEVDOC_REPO" log -1 --format=%s)" = "devdoc: Issue-1 ship" ]
    [ "$(/usr/bin/git -C "$DEVDOC_REPO" log -1 --format='%an <%ae>')" = "devagent <devagent@local>" ]
    _ship_head_only_issue1
    /usr/bin/git -C "$DEVDOC_REPO" show HEAD:testproj/Issue-1/checklist.md > "$DEVAGENT_TMP/committed.md"
    assert_step "$DEVAGENT_TMP/committed.md" 18 x ship
    grep -q 'ship: MR https://github.com/acme/testproj/pull/77' "$DEVAGENT_TMP/committed.md"
    [ -z "$(/usr/bin/git -C "$DEVDOC_REPO" status --porcelain -- testproj/Issue-1)" ]
    run /usr/bin/git -C "$DEVDOC_REPO" status --porcelain
    [[ "$output" == *" M testproj/Issue-2/checklist.md"* ]]
    [[ "$output" == *"?? testproj/Captures/"* ]]
}

@test "ship.sh zero-diff skip commits the issue folder with row 18 [-] (#1055)" {
    _ship_git_devdoc
    tip="$(cd "$SOURCE_DIR" && /usr/bin/git rev-parse feat/1-x)"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "$tip"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" == *"zero-diff"* ]]
    devagent_refute_logged "gh pr create"
    [ "$(/usr/bin/git -C "$DEVDOC_REPO" log -1 --format=%s)" = "devdoc: Issue-1 ship" ]
    _ship_head_only_issue1
    /usr/bin/git -C "$DEVDOC_REPO" show HEAD:testproj/Issue-1/checklist.md > "$DEVAGENT_TMP/committed.md"
    assert_step "$DEVAGENT_TMP/committed.md" 18 '-' ship
}

@test "ship.sh with commit_devdoc=false makes no devDoc commit and takes no lock (#1055)" {
    _ship_git_devdoc
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.commit_devdoc" false
    export DEVAGENT_DEVDOC_LOCK_TIMEOUT=0
    hp="$(devdoc_lock_stub_holder "$DEVDOC_DIR" Issue-5)"
    cp "$hp/holder" "$DEVAGENT_TMP/holder.before"
    before="$(_ship_count)"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
    [ "$(_ship_count)" -eq "$before" ]
    [[ "$output" != *"devdoc lock"* ]]
    cmp "$hp/holder" "$DEVAGENT_TMP/holder.before"
}

@test "ship.sh with devDoc outside git makes no commit and takes no lock (#1055)" {
    _install_real_git_except_push_stub
    export DEVAGENT_DEVDOC_LOCK_TIMEOUT=0
    hp="$(devdoc_lock_stub_holder "$DEVDOC_DIR" Issue-5)"
    [ "$hp" = "$(cd "$DEVDOC_DIR" && pwd -P)/.devagent-wbs.lock" ]
    cp "$hp/holder" "$DEVAGENT_TMP/holder.before"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
    [[ "$output" != *"devdoc lock"* ]]
    [[ "$output" != *"WARNING"* ]]
    cmp "$hp/holder" "$DEVAGENT_TMP/holder.before"
}

@test "ship.sh with the devDoc lock held warns, exits 0 and keeps the PR (#1055)" {
    _ship_git_devdoc
    export DEVAGENT_DEVDOC_LOCK_TIMEOUT=0
    hp="$(devdoc_lock_stub_holder "$DEVDOC_DIR" Issue-5)"
    cp "$hp/holder" "$DEVAGENT_TMP/holder.before"
    before="$(_ship_count)"
    run --separate-stderr "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "https://github.com/acme/testproj/pull/77" ]
    # shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
    [[ "$stderr" == *"WARNING: devdoc commit of $DEVDOC_DIR/Issue-1 skipped - devdoc lock timeout; commit it by hand:"* ]]
    devagent_assert_logged "gh pr create --repo acme/testproj"
    grep -q 'mr_url *= *"https://github.com/acme/testproj/pull/77"' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
    [ "$(_ship_count)" -eq "$before" ]
    cmp "$hp/holder" "$DEVAGENT_TMP/holder.before"
}

# ---- #1251: the issue-branch push runs from the issue's tree ----
# These tests push for real, to a bare remote: git resolves by name (no stub, no
# absolute path, #680) and only gh stays stubbed. git runs client-side hooks at the
# top of the tree the push is invoked from, so the hook's own --show-toplevel says
# which tree ship pushed from. Sets REMOTE and HOOK_LOG.
_real_push_fixture() {
    local hook="$DEVAGENT_TMP/hooks/pre-push"
    REMOTE="$DEVAGENT_TMP/remote.git"
    HOOK_LOG="$DEVAGENT_TMP/hook.log"
    rm -f "$DEVAGENT_STUB_BIN/git"
    hash -r
    [[ "$(command -v git)" != "$DEVAGENT_STUB_BIN"/* ]]
    # Every ship run below starts in DEVAGENT_TMP. Outside any repository, a push
    # that lost its cd fails there instead of reaching the developer's clone.
    run git -C "$DEVAGENT_TMP" rev-parse --git-dir
    [ "$status" -ne 0 ]
    git -c init.defaultBranch=main init -q --bare "$REMOTE"
    git -C "$SOURCE_DIR" remote add origin "$REMOTE"
    git -C "$SOURCE_DIR" push -q origin main
    # The hooksPath is absolute, so one hook copy serves both trees and only the
    # push's cwd differs. The log path is a single-quoted literal in the hook.
    [[ "$HOOK_LOG" != *\'* ]]
    mkdir -p "$DEVAGENT_TMP/hooks"
    # shellcheck disable=SC2016  # the hook expands $top when it runs, not here
    {
        printf '%s\n' '#!/bin/sh'
        printf '%s\n' 'top="$(git rev-parse --show-toplevel)" || exit 3'
        printf '%s\n' "printf '%s\\n' \"\$top\" >> '$HOOK_LOG'"
        printf '%s\n' 'if [ -e "$top/.push-marker" ]; then echo "fixture pre-push: rejected (marker)" >&2; exit 1; fi'
        printf '%s\n' 'exit 0'
    } > "$hook"
    chmod +x "$hook"
    git -C "$SOURCE_DIR" config core.hooksPath "$DEVAGENT_TMP/hooks"
    : > "$HOOK_LOG"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" \
        baseline_sha "$(git -C "$SOURCE_DIR" rev-parse main)"
}

# After _real_push_fixture: feat/1-x moves to a linked worktree recorded in state;
# the main checkout stays on main, which never holds the marker. Sets WT.
_wt_fixture() {
    WT="$DEVAGENT_TMP/wt"
    git -C "$SOURCE_DIR" checkout -q main
    git -C "$SOURCE_DIR" worktree add -q "$WT" feat/1-x
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" worktree_path "$WT"
}

# Run ship from DEVAGENT_TMP, outside any repository. The subshell keeps the test's
# own cwd out of the directory teardown removes.
_ship_from_tmp() {
    ( cd "$DEVAGENT_TMP" && "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1 )
}

# _commit_marker <tree>: commit the file the fixture hook rejects.
_commit_marker() {
    : > "$1/.push-marker"
    git -C "$1" add .push-marker
    git -C "$1" commit -q -m marker
}

@test "ship.sh pushes from the worktree: the pre-push hook sees the worktree (#1251)" {
    _real_push_fixture
    _wt_fixture
    expected="$(git -C "$WT" rev-parse --show-toplevel)"
    tip="$(git -C "$WT" rev-parse feat/1-x)"
    run _ship_from_tmp
    [ "$status" -eq 0 ]
    # The push landed: the positive control for the next test's "nothing pushed".
    [ "$(git --git-dir="$REMOTE" rev-parse refs/heads/feat/1-x)" = "$tip" ]
    devagent_assert_logged "gh pr create --repo acme/testproj"
    grep -qE "gh pr create .* --base main( |$)" "$DEVAGENT_STUB_LOG"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
    [ "$(cat "$HOOK_LOG")" = "$expected" ]
}

@test "ship.sh under a worktree stops when the branch fails the pre-push hook; nothing pushed, step 18 unmarked (#1251)" {
    _real_push_fixture
    _wt_fixture
    _commit_marker "$WT"
    expected="$(git -C "$WT" rev-parse --show-toplevel)"
    run _ship_from_tmp
    [ "$status" -ne 0 ]
    [[ "$output" == *"fixture pre-push: rejected (marker)"* ]]
    # The fix moves HEAD past the preship-verified commit, so the message names preship.
    [[ "$output" == *"fix the branch, re-verify the new head"*"/devagent:preship"*"then re-run ship"* ]]
    run git --git-dir="$REMOTE" rev-parse -q --verify refs/heads/feat/1-x
    [ "$status" -eq 1 ]
    devagent_refute_logged "gh pr create"
    run grep -q '^mr_url' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    [ "$status" -eq 1 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
    [ "$(cat "$HOOK_LOG")" = "$expected" ]

    # The recovery the message names: fix the branch, re-run ship.
    git -C "$WT" rm -q .push-marker
    git -C "$WT" commit -q -m "drop marker"
    : > "$HOOK_LOG"
    run _ship_from_tmp
    [ "$status" -eq 0 ]
    [ "$(git --git-dir="$REMOTE" rev-parse refs/heads/feat/1-x)" = "$(git -C "$WT" rev-parse HEAD)" ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
}

@test "ship.sh without a worktree pushes from source_dir and the hook checks it (#1251)" {
    _real_push_fixture
    _commit_marker "$SOURCE_DIR"
    expected="$(git -C "$SOURCE_DIR" rev-parse --show-toplevel)"
    run _ship_from_tmp
    [ "$status" -ne 0 ]
    [[ "$output" == *"fixture pre-push: rejected (marker)"* ]]
    [ "$(cat "$HOOK_LOG")" = "$expected" ]
    run git --git-dir="$REMOTE" rev-parse -q --verify refs/heads/feat/1-x
    [ "$status" -eq 1 ]
    devagent_refute_logged "gh pr create"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
}

# ---- #1064: ship's pushes and forge calls are time-limited ----
# The hanging stubs sleep 600 s. Each run has its own 120 s guard, so a ship with no
# bound fails the exact-status check (the guard exits 124) instead of hanging the suite.

_state_file() { echo "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"; }

_no_mr_url() {
    run grep -q '^mr_url' "$(_state_file)"
    [ "$status" -eq 1 ]
}

# _hang_stub <cmd> <word>: <cmd> logs its argv, and sleeps when an argument is <word>.
_hang_stub() {
    cat > "$DEVAGENT_STUB_BIN/$1" <<EOF
#!/usr/bin/env bash
echo "$1 \$*" >> "$DEVAGENT_STUB_LOG"
for a in "\$@"; do [ "\$a" != "$2" ] || exec sleep 600; done
EOF
    chmod +x "$DEVAGENT_STUB_BIN/$1"
}

# _guarded_ship: run ship under an outer guard, which an unbounded call (the stubs hang for
# 600 s) trips with status 124; no elapsed check, a busy host makes that one flaky.
_guarded_ship() {
    run --separate-stderr timeout -k 1 120 "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    echo "status=$status"; echo "$stderr"
}

_sigint_ship() { _sigint_run "$1" "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1; }

# A fork-first project whose fork base is one commit behind upstream, so ship pushes
# twice: the branch, then the fork base. Real git behind a stub that logs each push
# with its GIT_TERMINAL_PROMPT; HANG_PUSH=<word> makes the push whose argv holds it hang.
_fork_first_fixture() {
    local real toml="$HOME/.claude/devagent/config.toml"
    _real_push_fixture
    real="$(command -v git)"
    "$real" -c init.defaultBranch=main init -q --bare "$DEVAGENT_TMP/fork.git"
    "$real" -C "$SOURCE_DIR" remote add fork "$DEVAGENT_TMP/fork.git"
    "$real" -C "$SOURCE_DIR" push -q fork main
    "$real" -C "$SOURCE_DIR" checkout -q main
    echo up > "$SOURCE_DIR/up.txt"
    "$real" -C "$SOURCE_DIR" add up.txt
    "$real" -C "$SOURCE_DIR" commit -q -m upstream
    "$real" -C "$SOURCE_DIR" push -q origin main
    "$real" -C "$SOURCE_DIR" reset -q --hard HEAD~1
    "$real" -C "$SOURCE_DIR" checkout -q feat/1-x
    devagent_config_set "$toml" "project.$TEST_PROJECT.source_remote" fork
    devagent_config_set_bool "$toml" "project.$TEST_PROJECT.fork_first" true
    cat > "$DEVAGENT_STUB_BIN/git" <<EOF
#!/usr/bin/env bash
if [ "\$1" = push ]; then
    echo "GTP=\${GIT_TERMINAL_PROMPT-unset} \$*" >> "$DEVAGENT_STUB_LOG"
    [ -n "\${HANG_PUSH:-}" ] && [[ "\$*" == *"\$HANG_PUSH"* ]] && exec sleep 600
fi
exec "$real" "\$@"
EOF
    chmod +x "$DEVAGENT_STUB_BIN/git"
}

@test "#1064 a hung push stops ship at the bound: no PR, no mr_url, row unmarked" {
    _hang_stub git push
    export DEVAGENT_SHIP_PUSH_SECS=2
    _guarded_ship
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"pushing feat/1-x from "*" timed out after 2s (DEVAGENT_SHIP_PUSH_SECS)"* ]]
    devagent_assert_logged "git push --set-upstream origin feat/1-x"
    devagent_refute_logged "gh pr create"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
    _no_mr_url
}

@test "#1064 a hung fork-base push warns, names the timeout and goes on to create-mr" {
    _fork_first_fixture
    export DEVAGENT_SHIP_PUSH_SECS=5 HANG_PUSH=":refs/heads/main"
    _guarded_ship
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"fast-forward of fork base timed out after 5s (DEVAGENT_SHIP_PUSH_SECS; "* ]]
    devagent_assert_logged "gh pr create --repo me/testproj"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
}

@test "#1064 ship's two pushes run with GIT_TERMINAL_PROMPT=0" {
    _fork_first_fixture
    run env -u GIT_TERMINAL_PROMPT "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    echo "$output"
    [ "$status" -eq 0 ]
    run grep '^GTP=' "$DEVAGENT_STUB_LOG"
    echo "$output"
    [ "${#lines[@]}" -eq 2 ]
    [[ "${lines[0]}" == "GTP=0 push --set-upstream fork feat/1-x" ]]
    [[ "${lines[1]}" == "GTP=0 push fork "*":refs/heads/main" ]]
}

@test "#1064 with no timeout(1) on PATH ship refuses before any push or forge call" {
    load 'lib/doctor-harness'
    curated_path_without timeout
    if command -v timeout; then false; fi
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"timeout(1) not on PATH"*"(#1064)"* ]]
    devagent_refute_logged "git push"
    devagent_refute_logged "gh "
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
}

@test "#1064 Ctrl-C during the push stops ship before create-mr" {
    cat > "$DEVAGENT_STUB_BIN/git" <<EOF
#!/usr/bin/env bash
echo "git \$*" >> "$DEVAGENT_STUB_LOG"
if [ "\$1" = push ]; then : > "$DEVAGENT_TMP/pushing"; sleep 2; fi
exit 0
EOF
    chmod +x "$DEVAGENT_STUB_BIN/git"
    _sigint_ship "$DEVAGENT_TMP/pushing"
    [ "$INT_RC" = 130 ]
    [[ "$INT_ERR" != *"may have been created"* ]]
    devagent_refute_logged "gh pr create"
    _no_mr_url
}

# A child stacked on feat/parent (the #34 topology), with gh answering `api` and
# `pr list` for a live parent. HANG_READS=1 makes both of those reads hang.
_stacked_fixture() {
    _install_real_git_except_push_stub
    cat > "$DEVAGENT_STUB_BIN/gh" <<EOF
#!/usr/bin/env bash
echo "gh \$*" >> "$DEVAGENT_STUB_LOG"
if [ "\$1 \$2" = "pr create" ]; then printf '%s' "https://github.com/acme/testproj/pull/77"; exit 0; fi
[ -z "\${HANG_READS:-}" ] || exec sleep 600
echo 0
EOF
    chmod +x "$DEVAGENT_STUB_BIN/gh"
    git -C "$SOURCE_DIR" checkout -q main
    git -C "$SOURCE_DIR" checkout -q -b feat/parent
    git -C "$SOURCE_DIR" commit -q --allow-empty -m parent
    git -C "$SOURCE_DIR" checkout -q -b feat/child
    _one_commit_ahead feat/child
    devagent_state_set "$(_state_file)" branch feat/child
}

@test "#1064 a hung create-mr stops ship, says the PR may exist and how to check; the printed remedy works" {
    _hang_stub gh create
    export DEVAGENT_SHIP_CREATE_SECS=2
    _guarded_ship
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"create-mr timed out after 2s (DEVAGENT_SHIP_CREATE_SECS); the PR may have been created"* ]]
    [[ "$stderr" == *"gh pr list --repo acme/testproj --head feat/1-x)"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
    _no_mr_url

    # The remedy it prints for "no open PR": re-run ship.
    devagent_stub gh "https://github.com/acme/testproj/pull/77"
    _guarded_ship
    [ "$status" -eq 0 ]
    grep -q '^mr_url *= *"https://github.com/acme/testproj/pull/77"' "$(_state_file)"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
}

@test "#1064 a create-mr that fails on its own keeps its exit code and its stderr" {
    cat > "$DEVAGENT_STUB_BIN/gh" <<'EOF'
#!/usr/bin/env bash
echo boom >&2
exit 4
EOF
    chmod +x "$DEVAGENT_STUB_BIN/gh"
    _guarded_ship
    [ "$status" -eq 4 ]
    [[ "$stderr" == *boom* ]]
    [[ "$stderr" != *"may have been created"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
    _no_mr_url
}

@test "#1064 hung stacked-parent reads keep the parent base and name the timeout" {
    _stacked_fixture
    export HANG_READS=1 DEVAGENT_SHIP_READ_SECS=1
    _guarded_ship
    [ "$status" -eq 0 ]
    [ "$(grep -c "branch-exists for stacked parent 'feat/parent' on acme/testproj timed out after 1s" <<<"$stderr")" -eq 1 ]
    [ "$(grep -c "merged-pr-head for stacked parent 'feat/parent' on acme/testproj timed out after 1s" <<<"$stderr")" -eq 1 ]
    grep -qE "gh pr create .* --base feat/parent( |$)" "$DEVAGENT_STUB_LOG"
}

# _slow_gh <rc>: gh marks its start, takes 2 s, prints a PR URL when <rc> is 0, and exits <rc>.
_slow_gh() {
    cat > "$DEVAGENT_STUB_BIN/gh" <<EOF
#!/usr/bin/env bash
: > "$DEVAGENT_TMP/creating"
sleep 2
[ "$1" != 0 ] || printf '%s' "https://github.com/acme/testproj/pull/77"
exit $1
EOF
    chmod +x "$DEVAGENT_STUB_BIN/gh"
}

# The PR is recorded, the row is marked, and the message names the PR.
_interrupted_but_recorded() {
    [ "$INT_RC" = 130 ]
    [[ "$INT_ERR" == *"interrupted, but https://github.com/acme/testproj/pull/77 was opened and is recorded"* ]]
    [[ "$INT_ERR" != *"may have been created"* ]]
    grep -q '^mr_url *= *"https://github.com/acme/testproj/pull/77"' "$(_state_file)"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
}

@test "#1064 Ctrl-C during a create-mr that opens the PR records it, then exits 130" {
    _slow_gh 0
    _sigint_ship "$DEVAGENT_TMP/creating"
    _interrupted_but_recorded
}

@test "#1064 repeated Ctrl-C from create-mr on cannot lose the PR" {
    _slow_gh 0
    INT_REPEAT=1 _sigint_ship "$DEVAGENT_TMP/creating"
    [ "$INT_RC" != 0 ]
    grep -q '^mr_url *= *"https://github.com/acme/testproj/pull/77"' "$(_state_file)"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
    grep -q "ship: MR https://github.com/acme/testproj/pull/77" "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "#1064 Ctrl-C during a create-mr that then fails says the PR may exist" {
    _slow_gh 4
    _sigint_ship "$DEVAGENT_TMP/creating"
    [ "$INT_RC" = 4 ]
    [[ "$INT_ERR" == *"interrupted during create-mr; the PR may have been created"* ]]
    [[ "$INT_ERR" == *"gh pr list --repo acme/testproj --head feat/1-x)"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
    _no_mr_url
}

@test "#1064 Ctrl-C ends a hung on_ship transition; the PR is still recorded" {
    cat > "$DEVAGENT_TMP/fake-issue/github.sh" <<EOF
#!/usr/bin/env bash
: > "$DEVAGENT_TMP/moving"
exec sleep 600
EOF
    _sigint_ship "$DEVAGENT_TMP/moving"
    [[ "$INT_ERR" == *"on_ship transition failed"* ]]
    _interrupted_but_recorded
}

@test "#1064 ship's default bounds are 20, 420 and 120 s" {
    local real
    _stacked_fixture
    real="$(command -v timeout)"
    cat > "$DEVAGENT_STUB_BIN/timeout" <<EOF
#!/usr/bin/env bash
echo "timeout \$*" >> "$DEVAGENT_STUB_LOG"
exec "$real" "\$@"
EOF
    chmod +x "$DEVAGENT_STUB_BIN/timeout"
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-1
    echo "$output"; cat "$DEVAGENT_STUB_LOG"
    [ "$status" -eq 0 ]
    grep -qE '^timeout -k 5 20 [^ ]+ branch-exists ' "$DEVAGENT_STUB_LOG"
    grep -qE '^timeout -k 5 20 [^ ]+ merged-pr-head ' "$DEVAGENT_STUB_LOG"
    grep -qE '^timeout -k 5 420 [^ ]+ push-branch ' "$DEVAGENT_STUB_LOG"
    grep -qE '^timeout -k 5 120 [^ ]+ create-mr ' "$DEVAGENT_STUB_LOG"
}

@test "#843 a bad DEVAGENT_FETCH_TIMEOUT stops a fork-first ship before any forge call" {
    _stacked_fixture
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.fork_first" true
    export DEVAGENT_FETCH_TIMEOUT=abc
    _guarded_ship
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"DEVAGENT_FETCH_TIMEOUT must be a positive integer (seconds), got 'abc'"* ]]
    devagent_refute_logged "gh "
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 ' ' ship
    unset DEVAGENT_FETCH_TIMEOUT                                    # control: this ship does ask the forge
    _guarded_ship
    devagent_assert_logged "gh "
}
