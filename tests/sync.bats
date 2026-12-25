#!/usr/bin/env bats
load 'helpers/common'

setup() {
    devagent_test_setup
    # Pretend Issue-1 was shipped and has an MR URL stored.
    # Insert mr_url before [parked] so it is a top-level TOML key.
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" mr_url "https://github.com/acme/testproj/pull/77"
    # Mark the ship step (18) done so sync considers this issue.
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 18 x

    # Stub code/github.sh mr-state to return "merged".
    mkdir -p "$DEVAGENT_TMP/fake-code"
    cat > "$DEVAGENT_TMP/fake-code/github.sh" <<EOF
#!/usr/bin/env bash
echo "code/github \$@" >> "$DEVAGENT_STUB_LOG"
[ "\$1" = "mr-state" ] && echo merged
EOF
    chmod +x "$DEVAGENT_TMP/fake-code/github.sh"
    export DEVAGENT_CODE_BACKEND_DIR="$DEVAGENT_TMP/fake-code"

    mkdir -p "$DEVAGENT_TMP/fake-issue"
    cat > "$DEVAGENT_TMP/fake-issue/github.sh" <<EOF
#!/usr/bin/env bash
echo "issue/github \$@" >> "$DEVAGENT_STUB_LOG"
EOF
    chmod +x "$DEVAGENT_TMP/fake-issue/github.sh"
    export DEVAGENT_ISSUE_BACKEND_DIR="$DEVAGENT_TMP/fake-issue"
}
teardown() { devagent_test_teardown; }

@test "sync.sh detects merged MR and fires on_merge transition" {
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    devagent_assert_logged "code/github mr-state https://github.com/acme/testproj/pull/77"
    devagent_assert_logged "issue/github transition acme/testproj 1 on_merge --project testproj"
    # the marker regex sync.sh itself reads (the positive leg of every negative
    # grep below), on the line that names what landed (#710)
    grep -qE '  sync: .* merged' "$DEVDOC_DIR/Issue-1/checklist.md"
    grep -qF 'sync: Issue-1 merged → on_merge landed: "Done" on acme/testproj' "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "sync.sh fail-closes the on_merge transition when transition_issue is off (#219)" {
    # Default test config sets transition_issue=true; turn it off for this project.
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.transition_issue" false
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    # The merge is still detected (mr-state queried) ...
    devagent_assert_logged "code/github mr-state https://github.com/acme/testproj/pull/77"
    # ... but NO remote transition is fired without the gate.
    devagent_refute_logged "transition"
    # The operator is told why.
    [[ "$output" == *"transition_issue"* ]]
    # And the idempotence marker is NOT written, so enabling the gate later still fires.
    run grep -E '  sync: .* merged' "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$status" -eq 1 ]
}

@test "sync.sh skips issues whose MR is still open" {
    cat > "$DEVAGENT_TMP/fake-code/github.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "mr-state" ] && echo open
EOF
    chmod +x "$DEVAGENT_TMP/fake-code/github.sh"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    devagent_refute_logged "on_merge"
}

@test "sync.sh --all iterates every configured project" {
    cat >> "$HOME/.claude/devagent/config.toml" <<EOF

[project.other]
source_dir       = "$DEVAGENT_TMP/src/other"
devdoc_dir       = "$DEVAGENT_TMP/devdoc/other"
default_baseline = "origin/main"
all_prs_branch   = "dev/all-prs"
branch_prefix_map = { bug = "fix", feature = "feat" }

[project.other.permissions]
push_mr = true
merge_to_all_prs = true
commit_devdoc = false
transition_issue = true
cleanup_on_merge = false

[project.other.issue_source]
backend = "github"
repo    = "acme/other"
dir_prefix = "Issue-"

[project.other.code_source]
backend  = "github"
upstream = "acme/other"
fork     = "me/other"

[project.other.issue_workflow]
on_draft_start = "In Progress"
on_ship        = "In Review"
on_merge       = "Done"
EOF
    # #107/F7: give 'other' a SHIPPED issue too, so --all has real per-project
    # work — otherwise the test passes even when --all iterates ZERO projects.
    mkdir -p "$DEVAGENT_TMP/devdoc/other/Issue-1"
    printf -- '- [x] 18. ship\n\n## Log\n' > "$DEVAGENT_TMP/devdoc/other/Issue-1/checklist.md"
    cat > "$HOME/.claude/devagent/state/other.toml" <<EOF
active_issue = "Issue-1"
issue_dir = "$DEVAGENT_TMP/devdoc/other/Issue-1"
mr_url = "https://github.com/acme/other/pull/88"
branch = ""

[parked]
EOF
    run "$DEVAGENT_ROOT/scripts/sync.sh" --all
    [ "$status" -eq 0 ]
    # --all must process EVERY configured project — assert the per-project
    # mr-state call for both, not merely rc 0 (the old vacuous assertion).
    devagent_assert_logged "code/github mr-state https://github.com/acme/testproj/pull/77"
    devagent_assert_logged "code/github mr-state https://github.com/acme/other/pull/88"
}

@test "sync.sh --all continues past a project whose mr-state fails (#141)" {
    # Second project, also shipped with an mr_url.
    cat >> "$HOME/.claude/devagent/config.toml" <<EOF

[project.other]
source_dir       = "$DEVAGENT_TMP/src/other"
devdoc_dir       = "$DEVAGENT_TMP/devdoc/other"
default_baseline = "origin/main"
all_prs_branch   = "dev/all-prs"
branch_prefix_map = { bug = "fix", feature = "feat" }

[project.other.issue_source]
backend = "github"
repo    = "acme/other"
dir_prefix = "Issue-"

[project.other.code_source]
backend  = "github"
upstream = "acme/other"
fork     = "me/other"

[project.other.issue_workflow]
on_merge = "Done"
EOF
    mkdir -p "$DEVAGENT_TMP/devdoc/other/Issue-1"
    printf -- '- [x] 18. ship\n\n## Log\n' > "$DEVAGENT_TMP/devdoc/other/Issue-1/checklist.md"
    cat > "$HOME/.claude/devagent/state/other.toml" <<EOF
active_issue = "Issue-1"
issue_dir = "$DEVAGENT_TMP/devdoc/other/Issue-1"
mr_url = "https://github.com/acme/other/pull/88"
branch = ""

[parked]
EOF
    # Make EVERY mr-state call FAIL (network/auth-style). The call is still
    # logged before the non-zero exit. Order-independent: pre-fix the first
    # project's failure aborts the loop so the second is never reached.
    cat > "$DEVAGENT_TMP/fake-code/github.sh" <<EOF
#!/usr/bin/env bash
echo "code/github \$@" >> "$DEVAGENT_STUB_LOG"
[ "\$1" = "mr-state" ] && { echo "mr-state: boom" >&2; exit 1; }
EOF
    chmod +x "$DEVAGENT_TMP/fake-code/github.sh"
    run "$DEVAGENT_ROOT/scripts/sync.sh" --all
    [ "$status" -eq 0 ]
    # Both projects were attempted despite the mr-state failures.
    devagent_assert_logged "code/github mr-state https://github.com/acme/testproj/pull/77"
    devagent_assert_logged "code/github mr-state https://github.com/acme/other/pull/88"
    # and the per-project failure is surfaced, not swallowed.
    [[ "$output" == *"mr-state failed"* ]]
}

@test "sync.sh detects a MERGED (uppercase) state — github mr-state returns uppercase (#43)" {
    # `gh pr view --json state` (via code/github.sh mr-state) returns "MERGED",
    # not "merged"; sync must compare case-insensitively.
    cat > "$DEVAGENT_CODE_BACKEND_DIR/github.sh" <<EOF
#!/usr/bin/env bash
echo "code/github \$@" >> "$DEVAGENT_STUB_LOG"
[ "\$1" = "mr-state" ] && echo MERGED
EOF
    chmod +x "$DEVAGENT_CODE_BACKEND_DIR/github.sh"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    devagent_assert_logged "issue/github transition acme/testproj 1 on_merge"
    grep -q 'sync: Issue-1 merged' "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "sync.sh fires on_merge for a re-shipped revision despite revision 1's stale sync marker (#318)" {
    # Post-revise: revision 1 shipped and synced (marker in ## Log), revision 2
    # re-shipped. The file-wide idempotence grep matched revision 1's stale marker
    # and suppressed revision 2's merge forever. Revision-scoped read must fire.
    cat > "$DEVDOC_DIR/Issue-1/checklist.md" <<'EOF'
# Issue-1 — Workflow checklist

## Revision 1

- [x]  0. pull
- [x] 18. ship
- [x] 23. cleanup

## Log
- 2026-05-19 14:00  pull: fixture seed
- 2026-05-19 15:00  sync: Issue-1 merged → on_merge fired
- 2026-05-19 16:00  revise: revision 2 started, 2 comments to address

## Revision 2

- [ ]  2. draft
- [x] 18. ship
- [ ] 23. cleanup
EOF
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    devagent_assert_logged "issue/github transition acme/testproj 1 on_merge"
    # A FRESH marker was appended (rev-1's seeded marker + the new one = 2),
    # proving the fire logged its own idempotence marker past the revise boundary.
    [ "$(grep -c 'sync: Issue-1 merged' "$DEVDOC_DIR/Issue-1/checklist.md")" -eq 2 ]
    # Exactly once: a SECOND sync must not re-fire (marker now after the boundary).
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    run bash -c "grep -c 'transition acme/testproj 1 on_merge' '$DEVAGENT_STUB_LOG'"
    [ "$output" -eq 1 ]
}

@test "sync.sh does not fire on_merge while the active revision is unshipped (#318)" {
    # Revision 1 shipped (historical [x] 15); operator revised to revision 2, not
    # yet shipped. A merged mr-state must NOT fire — the file-wide ship grep
    # matched revision 1's [x] 15 and fired prematurely.
    cat > "$DEVDOC_DIR/Issue-1/checklist.md" <<'EOF'
# Issue-1 — Workflow checklist

## Revision 1

- [x]  0. pull
- [x] 18. ship

## Log
- 2026-05-19 14:00  pull: fixture seed
- 2026-05-19 16:00  revise: revision 2 started, 1 comments to address

## Revision 2

- [ ]  2. draft
- [ ] 18. ship
EOF
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    devagent_refute_logged "on_merge"
}

# --- #363: sync unblocks + queues the closeout ------------------------------

@test "sync unblocks a [?] closeout step to [ ] on merge, logs it (#363)" {
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 21 '?'
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 21 ' ' impact
    grep -q 'unblocked .* closeout step' "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "sync prints CLOSEOUT nudge naming pending + the next command (#363)" {
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [[ "$output" == *"CLOSEOUT: $TEST_PROJECT/Issue-1 merged"* ]]
    [[ "$output" == *"pending:"* ]]
    [[ "$output" == *"run /devagent:next $TEST_PROJECT Issue-1 --auto"* ]]
}

@test "sync re-nudges on a second run w/o extra log lines; silent after cleanup (#363)" {
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [[ "$output" == *"CLOSEOUT:"* ]]
    local n1; n1="$(grep -c '  sync:' "$DEVDOC_DIR/Issue-1/checklist.md")"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"     # marker present now
    [[ "$output" == *"CLOSEOUT:"* ]]
    local n2; n2="$(grep -c '  sync:' "$DEVDOC_DIR/Issue-1/checklist.md")"
    [ "$n1" -eq "$n2" ]                                       # no extra log on marker-present path
    sed -i -E 's/^- \[ \] (19|2[0-3])\./- [x] \1./' "$DEVDOC_DIR/Issue-1/checklist.md"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [[ "$output" != *"CLOSEOUT:"* ]]                          # all closeout terminal → silent
}

@test "sync unblocks+nudges with transition_issue off; #219 preserved (#363)" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.transition_issue" false
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 21 '?'
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 21 ' ' impact
    [[ "$output" == *"CLOSEOUT:"* ]]                                       # nudged
    [[ "$output" == *"transition_issue"* ]]                               # #219 skip-warn
    # marker NOT written — grep sync.sh's own marker regex, so a reworded marker
    # line cannot pass this vacuously (#710)
    run grep -E '  sync: .* merged' "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$status" -eq 1 ]
}

@test "sync leaves a NON-closeout [?] untouched (#363)" {
    # single-digit steps are space-aligned ("  7."), so match flexibly.
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 9 '?'
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 9 '?' implement
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 9 '?' implement
}

@test "sync does nothing (no CLOSEOUT) when the MR is still open (#363)" {
    cat > "$DEVAGENT_TMP/fake-code/github.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "mr-state" ] && echo open
EOF
    chmod +x "$DEVAGENT_TMP/fake-code/github.sh"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [[ "$output" != *"CLOSEOUT:"* ]]
}

@test "sync warns+skips on mr-state failure, checklist byte-identical (#363)" {
    cat > "$DEVAGENT_TMP/fake-code/github.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "mr-state" ] && exit 1
EOF
    chmod +x "$DEVAGENT_TMP/fake-code/github.sh"
    before="$(md5sum "$DEVDOC_DIR/Issue-1/checklist.md")"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"mr-state failed"* ]]
    after="$(md5sum "$DEVDOC_DIR/Issue-1/checklist.md")"
    [ "$before" = "$after" ]
}

@test "sync closeout flip lands in the ACTIVE revision block (#363)" {
    # Revision 1 (above ## Log) has closeout [x]; the active revision-2 block has [?].
    cat > "$DEVDOC_DIR/Issue-1/checklist.md" <<'CL'
# Issue-1 — checklist

- [x] 18. ship
- [x] 21. impact

## Log
- 2026-05-19 10:00  ship: MR
- 2026-05-19 11:00  revise: round 2

## Revision 2
- [x] 18. ship
- [?] 21. impact
CL
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    # The rev-1 line stays [x]; the active rev-2 line flips to [ ].
    grep -qE '^- \[x\] 21\. impact' "$DEVDOC_DIR/Issue-1/checklist.md"    # rev-1 untouched
    awk '/## Revision 2/{f=1} f && /21\. impact/{print}' "$DEVDOC_DIR/Issue-1/checklist.md" | grep -qE '^- \[ \] 21\. impact'
}

@test "sync.md carries the Closeout-handoff (CLOSEOUT) section (#363)" {
    grep -q 'Closeout handoff' "$DEVAGENT_ROOT/commands/sync.md"
    grep -q 'CLOSEOUT:' "$DEVAGENT_ROOT/commands/sync.md"
}

@test "sync re-unblocks a [?] closeout step set AFTER the merge marker (#421)" {
    # First sync writes the merge marker (marker-absent path fires on_merge).
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    grep -q 'sync: Issue-1 merged' "$DEVDOC_DIR/Issue-1/checklist.md"
    # A closeout step lands on [?] AFTER the marker (e.g. impact halted transiently).
    mark_step "$DEVDOC_DIR/Issue-1/checklist.md" 21 '?'
    # The next sync takes the marker-PRESENT early-return path — it must still unblock.
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 21 ' ' impact
}

# ---- #710: sync's log records the real outcome ----

# _rc_stub: the issue stub exits with the code in $DEVAGENT_TMP/rc, so one test
# can fail a transition and then let it land.
_rc_stub() {
    printf '%s\n' "$1" > "$DEVAGENT_TMP/rc"
    cat > "$DEVAGENT_TMP/fake-issue/github.sh" <<STUB
#!/usr/bin/env bash
echo "issue/github \$@" >> "$DEVAGENT_STUB_LOG"
exit "\$(cat "$DEVAGENT_TMP/rc")"
STUB
    chmod +x "$DEVAGENT_TMP/fake-issue/github.sh"
}

@test "sync: a transition that did not land writes no marker and retries next run (#710)" {
    _rc_stub 4
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"warning: on_merge transition failed for testproj/Issue-1 (exit 4) — continuing per spec §11 — no merge marker written; sync retries it next run"* ]]
    run grep -E '  sync: .* merged' "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$status" -eq 1 ]
    # the tracker recovers: the next sync retries, lands, and writes the marker
    printf '0\n' > "$DEVAGENT_TMP/rc"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [ "$(grep -c 'transition acme/testproj 1 on_merge' "$DEVAGENT_STUB_LOG")" -eq 2 ]
    grep -qF 'sync: Issue-1 merged → on_merge landed: "Done" on acme/testproj' "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "sync: an old 'on_merge fired' line still suppresses a re-fire (#710)" {
    printf '%s\n' '- 2026-05-19 15:00  sync: Issue-1 merged → on_merge fired' >> "$DEVDOC_DIR/Issue-1/checklist.md"
    grep -q '^## Log' "$DEVDOC_DIR/Issue-1/checklist.md"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    run grep -c 'transition' "$DEVAGENT_STUB_LOG"
    [ "$output" -eq 0 ]
}

@test "sync: an unmapped on_merge writes no marker, so a mapping added later still fires (#710)" {
    devagent_config_unset "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.issue_workflow.on_merge"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    devagent_assert_logged "issue/github transition acme/testproj 1 on_merge --project testproj"
    run grep -E '  sync: .* merged' "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$status" -eq 1 ]
}

@test "sync: no issue tracker writes the skipped marker, Issue and Issue-Fork legs (#710)" {
    devagent_config_unset "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.issue_source"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"sync: no issue tracker configured for Issue-1; skipping on_merge transition"* ]]
    grep -qF 'sync: Issue-1 merged → on_merge skipped: no issue tracker configured' "$DEVDOC_DIR/Issue-1/checklist.md"
    devagent_refute_logged "transition"
    # Issue-Fork leg: no issue_source_fork table
    mkdir -p "$DEVDOC_DIR/Issue-Fork-3"
    cp "$DEVDOC_DIR/Issue-1/checklist.md" "$DEVDOC_DIR/Issue-Fork-3/checklist.md"
    sed -i '/  sync: /d' "$DEVDOC_DIR/Issue-Fork-3/checklist.md"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" active_issue "Issue-Fork-3"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" issue_dir "$DEVDOC_DIR/Issue-Fork-3"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"sync: no issue tracker configured for Issue-Fork-3; skipping on_merge transition"* ]]
    grep -qF 'sync: Issue-Fork-3 merged → on_merge skipped: no issue tracker configured' "$DEVDOC_DIR/Issue-Fork-3/checklist.md"
}

@test "sync: fork_only skips an upstream issue's on_merge and writes the skipped marker (#710 review)" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.fork_only" true
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [[ "$output" == *"sync: fork_only: skipping on_merge transition for Issue-1 (the upstream tracker is not targeted)"* ]]
    grep -qF 'sync: Issue-1 merged → on_merge skipped: fork_only (upstream tracker not targeted)' "$DEVDOC_DIR/Issue-1/checklist.md"
    devagent_refute_logged "transition"
}

@test "sync runs the real github backend: Done lands at the gh boundary (#710)" {
    export DEVAGENT_ISSUE_BACKEND_DIR="$DEVAGENT_ROOT/scripts/issue"
    mkdir -p "$DEVAGENT_TMP/ghbin"
    cp "$DEVAGENT_ROOT/tests/fixtures/gh-stub" "$DEVAGENT_TMP/ghbin/gh"
    chmod +x "$DEVAGENT_TMP/ghbin/gh"
    export PATH="$DEVAGENT_TMP/ghbin:$PATH"
    export GH_STUB_ARGV_LOG="$DEVAGENT_TMP/gh-argv"
    export GH_STUB_REPO_LABELS='[{"name":"In Progress"},{"name":"In Review"},{"name":"Done"}]'
    export GH_STUB_LABELS_JSON='[{"name":"In Review"}]'
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    grep -qxF '[issue] [edit] [1] [--repo] [acme/testproj] [--add-label] [Done] [--remove-label] [In Review]' "$GH_STUB_ARGV_LOG"
    grep -qF 'sync: Issue-1 merged → on_merge landed: "Done" on acme/testproj' "$DEVDOC_DIR/Issue-1/checklist.md"
}

# ---- #885: the merge marker is a shared helper (lib/merge-marker.sh) ----

@test "#885 sync clears a [?] mergemr after a merge" {
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    shift_steps_from "$cl" updatewbs
    sed -i -E 's/^(- \[.\] 19\. mergetoall)$/\1\n- [?] 20. mergemr/' "$cl"
    assert_step "$cl" 20 '?' mergemr
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    assert_step "$cl" 20 ' ' mergemr
    grep -qF 'sync: unblocked 1 closeout step(s) after merge ([?]->[ ])' "$cl"
}

# _marker_line <checklist>: the last `sync:` log line, timestamp stripped.
_marker_line() {
    grep -E '^- [0-9-]+ [0-9:]+  sync: .* merged' "$1" | tail -n 1 | sed -E 's/^- [0-9-]+ [0-9:]+  //'
}

# _fire_direct: merge_marker_fire as mergemr calls it, then merge_marker_present.
_fire_direct() {
    bash -c '
        set -euo pipefail
        DEVAGENT_ROOT="$1"
        . "$DEVAGENT_ROOT/scripts/lib/paths.sh"
        . "$DEVAGENT_ROOT/scripts/lib/io.sh"
        . "$DEVAGENT_ROOT/scripts/lib/config.sh"
        . "$DEVAGENT_ROOT/scripts/lib/log.sh"
        . "$DEVAGENT_ROOT/scripts/lib/transition.sh"
        . "$DEVAGENT_ROOT/scripts/lib/merge-marker.sh"
        if merge_marker_present "$4/checklist.md"; then echo "present-before"; fi
        merge_marker_fire mergemr "$2" "$3" "$4" " — no merge marker written; a direct /devagent:mergemr run or the next sync retries it"
        if merge_marker_present "$4/checklist.md"; then echo "present-after"; fi
    ' _ "$DEVAGENT_ROOT" "$TEST_PROJECT" Issue-1 "$DEVDOC_DIR/Issue-1"
}

@test "#885 the marker line is written by merge_marker_fire byte-for-byte as before" {
    local cl="$DEVDOC_DIR/Issue-1/checklist.md" seed="$DEVAGENT_TMP/seed.md" cfg="$HOME/.claude/devagent/config.toml"
    local cfgseed="$DEVAGENT_TMP/cfg.toml" outcome want via_sync via_fn
    cp "$cl" "$seed"; cp "$cfg" "$cfgseed"
    for outcome in landed no-tracker fork-only; do
        cp "$cfgseed" "$cfg"
        case "$outcome" in
            landed)     want='sync: Issue-1 merged → on_merge landed: "Done" on acme/testproj' ;;
            no-tracker) devagent_config_unset "$cfg" "project.$TEST_PROJECT.issue_source"
                        want='sync: Issue-1 merged → on_merge skipped: no issue tracker configured' ;;
            fork-only)  devagent_config_set_bool "$cfg" "project.$TEST_PROJECT.fork_only" true
                        want='sync: Issue-1 merged → on_merge skipped: fork_only (upstream tracker not targeted)' ;;
        esac
        cp "$seed" "$cl"
        run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
        [ "$status" -eq 0 ]
        via_sync="$(_marker_line "$cl")"
        cp "$seed" "$cl"
        run _fire_direct
        [ "$status" -eq 0 ]
        [[ "$output" != *"present-before"* ]]
        [[ "$output" == *"present-after"* ]]
        via_fn="$(_marker_line "$cl")"
        echo "outcome=$outcome want=[$want] sync=[$via_sync] fn=[$via_fn]" >&2
        [ "$via_sync" = "$want" ]
        [ "$via_fn" = "$want" ]
    done
}

@test "sync: a disk project's unmapped on_merge closes the file and writes the marker once (#1009)" {
    local folder="$DEVAGENT_TMP/MARK-$$/issues" cfg="$HOME/.claude/devagent/config.toml"
    mkdir -p "$folder"
    cp "$DEVAGENT_ROOT/tests/fixtures/disk-issue/minimal.md" "$folder/1.md"
    devagent_config_set "$cfg" "project.$TEST_PROJECT.issue_source.backend" disk
    devagent_config_set "$cfg" "project.$TEST_PROJECT.issue_source.repo" "$folder"
    devagent_config_unset "$cfg" "project.$TEST_PROJECT.issue_workflow.on_merge"
    export DEVAGENT_ISSUE_BACKEND_DIR="$DEVAGENT_ROOT/scripts/issue"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    grep -qx 'state: closed' "$folder/1.md"
    [ "$(grep -c 'on_merge:' "$folder/1.md")" -eq 1 ]
    [ "$(grep -c '  sync: Issue-1 merged → on_merge landed on disk$' "$DEVDOC_DIR/Issue-1/checklist.md")" -eq 1 ]
    cp "$folder/1.md" "$DEVAGENT_TMP/after-first"
    run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    cmp "$DEVAGENT_TMP/after-first" "$folder/1.md"
    [ "$(grep -c '  sync: .* merged' "$DEVDOC_DIR/Issue-1/checklist.md")" -eq 1 ]
    run grep -F "MARK-$$" "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$status" -eq 1 ]
}

@test "sync: an empty slot is not guarded through the session pin (#1047)" {
    # An empty slot with issue_dir and mr_url kept: built by hand, since cleanup
    # clears mr_url too. A session pin naming another, marked issue must not be what sync checks.
    local sf="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    _devagent_toml unset "$sf" active_issue
    grep -qE '^issue_dir *=' "$sf"
    grep -qE '^mr_url *=' "$sf"
    mkdir -p "$DEVDOC_DIR/Issue-2"
    cp "$DEVDOC_DIR/Issue-1/checklist.md" "$DEVDOC_DIR/Issue-2/checklist.md"
    printf 'devagent-quarantine 1\nkey %s/Issue-2\nreason screen\nevent ? ?\n' "$TEST_PROJECT" > "$DEVDOC_DIR/Issue-2/QUARANTINE"
    DEVAGENT_ACTIVE_ISSUE=Issue-2 run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ] || { echo "rc=$status out=$output" >&2; return 1; }
    [[ "$output" != *QUARANTINED* ]]
    devagent_refute_logged "events"
}
