#!/usr/bin/env bats
# Issue arg vs active-state cross-check (#70).
#
# ship.sh / commit.sh / mergetoall.sh accept an explicit issue arg ($2) used for
# tracker routing / commit-message {{issue}}, but issue_dir/branch/baseline come
# from state (the active issue). A mismatched explicit arg would operate on the
# active issue's branch while attributing the work to a different issue. Mirror
# the comments.sh/revise.sh guard: die on mismatch. The active-fallback path
# (no explicit arg) must remain unaffected.

load 'helpers/common'

setup() {
    devagent_test_setup
    # A second issue dir, so the explicit arg names a real-looking but
    # NON-active issue.
    mkdir -p "$DEVDOC_DIR/Issue-2"
    # Branch + markers as if /devagent:branch had run for the ACTIVE issue (1).
    ( cd "$SOURCE_DIR" \
      && git checkout -q -b dev/all-prs \
      && git checkout -q -b feat/1-x \
      && echo hi > a.txt && git add a.txt \
      && git -c user.email=t@example.com -c user.name=Test commit -q -m "feat: x" )
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "feat/1-x"
    echo "feature" > "$DEVDOC_DIR/Issue-1/.devagent-type"
    echo "active work" > "$DEVDOC_DIR/Issue-1/.devagent-title"
}
teardown() { devagent_test_teardown; }

# --- commit.sh -------------------------------------------------------------

@test "commit.sh dies loudly for an arg'd issue with no recorded branch (#70→#240)" {
    # #240 supersedes the arg-vs-state crosscheck: an explicit arg IS the
    # issue; its keys come from its own [context] table. Issue-2 has no
    # recorded branch → loud die, nothing committed (same protection, new
    # contract: the active branch can no longer be stamped with the wrong id).
    ( cd "$SOURCE_DIR" && echo more >> a.txt && git add a.txt )
    local before; before="$( cd "$SOURCE_DIR" && git rev-parse HEAD )"
    run "$DEVAGENT_ROOT/scripts/commit.sh" "$TEST_PROJECT" Issue-2
    [ "$status" -ne 0 ]
    [[ "$output" == *"no branch recorded"* ]]
    # Load-bearing: nothing was committed (HEAD unchanged) — died before commit.
    [ "$( cd "$SOURCE_DIR" && git rev-parse HEAD )" = "$before" ]
}

@test "commit.sh accepts the matching explicit issue arg (#70 no false-positive)" {
    mkdir -p "$DEVDOC_DIR/templates"
    printf '%s\n' '{{type}}: {{title}}' '' 'Issue: {{issue}}' \
        > "$DEVDOC_DIR/templates/commit_template.md"
    ( cd "$SOURCE_DIR" && echo more >> a.txt && git add a.txt )
    run "$DEVAGENT_ROOT/scripts/commit.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    ( cd "$SOURCE_DIR" && git log -1 --pretty=%B ) | grep -q "Issue: Issue-1"
}

# --- mergetoall.sh ---------------------------------------------------------

@test "mergetoall.sh dies loudly for an arg'd issue with no recorded branch (#70→#240)" {
    run "$DEVAGENT_ROOT/scripts/mergetoall.sh" "$TEST_PROJECT" Issue-2
    [ "$status" -ne 0 ]
    [[ "$output" == *"no branch in state"* ]]
}

@test "mergetoall.sh resolves a bare-number arg to the full id (#70→#240→#1098)" {
    # #1098 supersedes the old refusal: "1" names the one existing Issue-1, so
    # the run is the full-id run (it squash-merges, so one run, on the fixture:
    # Issue-1's own row is marked); a number naming no dir exits 14, nothing written.
    local f="$HOME/.claude/devagent/state/$TEST_PROJECT.toml" before
    before="$(cksum < "$f")"
    run "$DEVAGENT_ROOT/scripts/mergetoall.sh" "$TEST_PROJECT" 9
    [ "$status" -eq 14 ]
    [[ "$output" == *"'9' names no issue for $TEST_PROJECT (tried: Issue-9)"* ]]
    [ "$(cksum < "$f")" = "$before" ]
    run "$DEVAGENT_ROOT/scripts/mergetoall.sh" "$TEST_PROJECT" 1
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    grep -qE '^- \[x\] +[0-9]+\. mergetoall' "$DEVDOC_DIR/Issue-1/checklist.md"
}

# --- ship.sh ---------------------------------------------------------------

@test "ship.sh dies loudly for an arg'd issue with no recorded branch (#70→#240)" {
    run "$DEVAGENT_ROOT/scripts/ship.sh" "$TEST_PROJECT" Issue-2
    [ "$status" -ne 0 ]
    [[ "$output" == *"no branch in state"* ]]
    # Load-bearing: ship did not complete — step 18 is not marked done on the
    # active issue's checklist (it aborted at the cross-check, before push).
    run assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x ship
    [ "$status" -ne 0 ]
}
