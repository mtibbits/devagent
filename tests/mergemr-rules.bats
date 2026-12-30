#!/usr/bin/env bats
# #885: scripts/mergemr.sh, the merge step: entry and config, rules 1-8 (the merge_mr =
# false path and rule 7's dependencies among them), rules 9-18, and rule 14's named
# conflicted paths and remedy (#1125). One of four parts of the old tests/mergemr.bats
# (#1034); the setup, stubs and helpers are in tests/helpers/mergemr.bash.
load 'helpers/common'
load 'helpers/mergemr'

# ---- entry and config -------------------------------------------------------

@test "#885 entry: no mergemr row dies, checklist untouched" {
    sed -i '/ 20\. mergemr$/d' "$CL"
    cp "$CL" "$DEVAGENT_TMP/before.md"
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"mergemr: no mergemr row in $CL"* ]]
    cmp "$CL" "$DEVAGENT_TMP/before.md"
    [ "$(_calls mr-view)" -eq 0 ]
}

@test "#885 entry: ship not [x] or [-] dies" {
    mark_step "$CL" 18 ' '
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"mergemr: ship is [ ]; run /devagent:ship first"* ]]
    assert_step "$CL" 20 ' ' mergemr
    [ "$(_calls mr-view)" -eq 0 ]
}

@test "#885 config: invalid merge_checks dies naming the [project.<p>] key, also with merge_mr false" {
    _set merge_checks always
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        _run
        [ "$status" -eq 1 ]
        [[ "$output" == *"merge_checks must be required or if-present (got 'always'); fix [project.testproj] merge_checks"* ]]
        assert_step "$CL" 20 ' ' mergemr
    done
    [ "$(_calls mr-view)" -eq 0 ]
}

@test "#885 config: invalid merge_method dies naming the [project.<p>] key, also with merge_mr false" {
    _set merge_method fast-forward
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        _run
        [ "$status" -eq 1 ]
        [[ "$output" == *"merge_method must be squash, merge or rebase (got 'fast-forward'); fix [project.testproj] merge_method"* ]]
    done
    [ "$(_calls mr-view)" -eq 0 ]
}

@test "#885 config: an invalid [defaults] merge_checks names [defaults]" {
    devagent_config_set "$CFG" defaults.merge_checks maybe
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"merge_checks must be required or if-present (got 'maybe'); fix [defaults] merge_checks"* ]]
}

# ---- rules 1-8 ------------------------------------------------------------------

@test "#885 R1: ship [-] marks [-] and records last_step" {
    mark_step "$CL" 18 -
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 - mergemr
    _mrlog | grep -qxF 'skipped: ship was skipped (no PR)'
    grep -qE '^last_step = "20"' "$STATE"
    grep -qE '^last_step_name = "mergemr"' "$STATE"
    [ "$(_calls mr-view)" -eq 0 ]
    [ ! -e "$ISSUE_DIR/STUCK" ]
}

@test "#885 R2: no mr_url under merge_mr=true is [!] with STUCK" {
    devagent_state_set "$STATE" mr_url ""
    _run
    _stop_is 2 "no PR URL recorded for this issue; merge the PR by hand, then run /devagent:unstuck and mark this step [x] with /devagent:checklist-mark"
    [ "$(_calls mr-view)" -eq 0 ]
}

@test "#885 R2 [?] under merge_mr=false, no STUCK" {
    devagent_state_set "$STATE" mr_url ""
    _setb permissions.merge_mr false
    _run
    _wait_is 2 "no PR URL recorded for this issue; merge the PR by hand, then mark this step [x] with /devagent:checklist-mark"
}

@test "#885 read: PR read failure is [?] with gh's last line, no STUCK" {
    export STUB_VIEW_RC=1
    _run
    _wait_is read "could not read PR $URL: HTTP 502: bad gateway"
    [ "$(_merges)" -eq 0 ]
}

@test "#885 read: PR read timeout is [?], no STUCK" {
    export STUB_VIEW_SLEEP=10 DEVAGENT_MERGEMR_READ_SECS=1
    _run
    _wait_is read "could not read PR $URL: timed out after 1s"
}

@test "#885 read: a reply missing mergestate is [?] (MV_OK=0), no STUCK" {
    _view mergestate=OMIT
    _run
    _wait_is read "could not read PR $URL: unrecognised mr-view output: mergestate missing"
    [ "$(_merges)" -eq 0 ]
}

@test "#885 R3: a merged PR marks [x], logs the merge commit, fires on_merge" {
    _view state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    _mrlog | grep -qxF "PR $URL merged (merge commit cccccccccccccccccccccccccccccccccccccccc)"
    devagent_assert_logged "issue/github transition acme/testproj 1 on_merge --project testproj"
    grep -qF 'sync: Issue-1 merged → on_merge landed: "Done" on acme/testproj' "$CL"
    grep -qE '^last_step = "20"' "$STATE"
    [ "$(_merges)" -eq 0 ]
    [ ! -e "$ISSUE_DIR/STUCK" ]
}

@test "#885 R4: a PR closed unmerged is [!]" {
    _view state=closed
    _run
    _stop_is 4 "PR closed unmerged. To close out an abandoned PR, run /devagent:unstuck, then mark this step [-] with /devagent:checklist-mark"
    [ "$(_merges)" -eq 0 ]
    [ "$(_transitions)" -eq 0 ]
}

@test "#885 R5: a draft PR waits" {
    _view draft=true
    _run
    _wait_is 5 "draft PR"
    [ "$(_merges)" -eq 0 ]
}

@test "#885 R6: a PR based on another branch waits" {
    _view base=feat/0-parent
    _run
    _wait_is 6 "stacked on feat/0-parent"
    [ "$(_merges)" -eq 0 ]
}

@test "#885 R6: parent merged, base not retargeted, still waits at R6" {
    printf '[Issue-1]\ndepends_on = ["Issue-2"]\n' > "$HOME/.claude/devagent/state/$TEST_PROJECT.depends.toml"
    devagent_state_set "$STATE" "context.Issue-2.mr_url" "https://github.com/acme/testproj/pull/2"
    echo MERGED > "$STUB_DIR/mrstate.2"
    _view base=feat/2-parent
    _run
    _wait_is 6 "stacked on feat/2-parent"
    [ "$(_merges)" -eq 0 ]
}

@test "#885 R7: an unsatisfied dependency waits" {
    printf '[Issue-1]\ndepends_on = ["Issue-2"]\n' > "$HOME/.claude/devagent/state/$TEST_PROJECT.depends.toml"
    devagent_state_set "$STATE" "context.Issue-2.mr_url" "https://github.com/acme/testproj/pull/2"
    echo OPEN > "$STUB_DIR/mrstate.2"
    _run
    _wait_is 7 "waiting for Issue-2 (PR open)"
    [ "$(_merges)" -eq 0 ]
}

@test "#885 R8: merge_mr=false waits with CI and mergeability, no merge-mr" {
    _setb permissions.merge_mr false
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    [[ "$output" == *"CI PASSED: 1 checks on $URL (head ${PR_HEAD:0:7})"* ]]
    [ "$(_merges)" -eq 0 ]
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R8: merge_mr unset waits like false" {
    devagent_config_unset "$CFG" "project.$TEST_PROJECT.permissions.merge_mr"
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
}

# ---- merge_mr = false: never merges, never stops ----------------------------------

@test "#885 merge_mr=false: unverified head still [?], no STUCK, no merge-mr" {
    _setb permissions.merge_mr false
    _view head=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 merge_mr=false: no verified_head still [?], no STUCK, no merge-mr" {
    _setb permissions.merge_mr false
    devagent_state_set "$STATE" verified_head ""
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 merge_mr=false: PR on another repo still [?], no STUCK, no merge-mr" {
    _setb permissions.merge_mr false
    devagent_state_set "$STATE" mr_url "https://github.com/evil/testproj/pull/77"
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 merge_mr=false: DA_YES=1 does not merge" {
    _setb permissions.merge_mr false
    DA_YES=1 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 merge_mr=false: stdin on a TTY does not merge" {
    command -v script >/dev/null || skip "script(1) not installed"
    _setb permissions.merge_mr false
    run script -qec "'$MM' '$TEST_PROJECT'" /dev/null
    echo "$output" >&2
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '?' mergemr
    _mrlog | grep -qxF "waiting (8): waiting for merge (green, MERGEABLE/CLEAN)"
    [ ! -e "$ISSUE_DIR/STUCK" ]
    [ ! -e "$MERGE_LOG" ]
}

# ---- rule 7: dependencies --------------------------------------------------------

@test "#885 deps: a recorded PR merged is satisfied; open and closed unmerged each wait" {
    _setb permissions.merge_mr false
    _deps Issue-2; _dep_url Issue-2
    echo MERGED > "$STUB_DIR/mrstate.2"
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    echo OPEN > "$STUB_DIR/mrstate.2"
    _run
    _wait_is 7 "waiting for Issue-2 (PR open)"
    echo CLOSED > "$STUB_DIR/mrstate.2"
    _run
    _wait_is 7 "waiting for Issue-2 (PR closed unmerged)"
    echo draft > "$STUB_DIR/mrstate.2"
    _run
    _wait_is 7 "waiting for Issue-2 (PR open)"
    [ "$(_calls issue-mrs)" -eq 0 ]
    devagent_refute_logged "state-class"
}

@test "#885 deps: issue-mrs merged is satisfied, one call for three dependencies" {
    _setb permissions.merge_mr false
    _deps Issue-2 Issue-3 Issue-4
    for n in 2 3 4; do echo merged > "$STUB_DIR/im.$n"; done
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    [ "$(_calls issue-mrs)" -eq 1 ]
    [ "$(cat "$STUB_DIR/issue-mrs.args")" = "acme/testproj 2 3 4" ]
    [ "$(_calls mr-state)" -eq 0 ]
    devagent_refute_logged "state-class"
}

@test "#885 deps: tracker done is satisfied; not planned and open wait with the reason" {
    _setb permissions.merge_mr false
    _deps Issue-2
    printf 'done\t-\n' > "$STUB_DIR/sc.2"
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    devagent_assert_logged "issue/github state-class acme/testproj 2"
    printf 'not_planned\tnot planned\n' > "$STUB_DIR/sc.2"
    _run
    _wait_is 7 "waiting for Issue-2 (closed: not planned)"
    printf 'open\t-\n' > "$STUB_DIR/sc.2"
    _run
    _wait_is 7 "waiting for Issue-2 (open, no PR)"
}

@test "#885 deps: a recorded PR open waits although the tracker issue is closed" {
    _setb permissions.merge_mr false
    _deps Issue-2; _dep_url Issue-2
    echo OPEN > "$STUB_DIR/mrstate.2"
    printf 'done\t-\n' > "$STUB_DIR/sc.2"
    _run
    _wait_is 7 "waiting for Issue-2 (PR open)"
    devagent_refute_logged "state-class"
}

@test "#885 deps: several unsatisfied dependencies are listed in order" {
    _setb permissions.merge_mr false
    _deps Issue-2 Issue-3
    echo draft > "$STUB_DIR/im.2"
    printf 'in_progress\t-\n' > "$STUB_DIR/sc.3"
    _run
    _wait_is 7 "waiting for Issue-2 (PR open); Issue-3 (open, no PR)"
}

@test "#885 deps: an Issue-Fork dependency is read from issue_source_fork" {
    _setb permissions.merge_mr false
    cat >> "$CFG" <<'EOF2'

[project.testproj.issue_source_fork]
backend = "github"
repo    = "me/testproj"
EOF2
    _deps Issue-Fork-5
    echo open > "$STUB_DIR/im.5"
    _run
    _wait_is 7 "waiting for Issue-Fork-5 (PR open)"
    [ "$(cat "$STUB_DIR/issue-mrs.args")" = "me/testproj 5" ]
}

@test "#885 deps: a failed or timed-out dependency read waits, no STUCK" {
    _deps Issue-2; _dep_url Issue-2
    echo 1 > "$STUB_DIR/mrstate.2.rc"
    _run
    _wait_is 7 "could not read Issue-2 PR state: stub: mr-state failed"
    rm "$STUB_DIR/mrstate.2.rc"
    STUB_MRSTATE_SLEEP=10 DEVAGENT_MERGEMR_READ_SECS=1 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is 7 "could not read Issue-2 PR state: timed out after 1s"
    _deps Issue-3
    STUB_IM_RC=1 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is 7 "could not read Issue-3 linked PRs: stub: issue-mrs failed"
    _run
    _wait_is 7 "could not read Issue-3 tracker state: stub: no tracker state for #3"
    [ "$(_merges)" -eq 0 ]
}

@test "#1092 deps: a failed PR-state read waits before any issue-mrs or state-class call" {
    _deps Issue-2 Issue-3; _dep_url Issue-3
    echo 1 > "$STUB_DIR/mrstate.3.rc"
    _run
    _wait_is 7 "could not read Issue-3 PR state: stub: mr-state failed"
    [ "$(_calls issue-mrs)" -eq 0 ]
    devagent_refute_logged "state-class"
}

@test "#1092 deps: two failed PR-state reads wait on the first, with one mr-state call" {
    _deps Issue-2 Issue-3; _dep_url Issue-2; _dep_url Issue-3
    echo 1 > "$STUB_DIR/mrstate.2.rc"
    echo 1 > "$STUB_DIR/mrstate.3.rc"
    _run
    _wait_is 7 "could not read Issue-2 PR state: stub: mr-state failed"
    [ "$(_calls mr-state)" -eq 1 ]
}

@test "#1092 deps: a failed linked-PR batch names every dependency in it and reads no tracker" {
    _deps Issue-2 Issue-3
    STUB_IM_RC=1 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is 7 "could not read Issue-2, Issue-3 linked PRs: stub: issue-mrs failed"
    devagent_refute_logged "state-class"
}

@test "#1092 deps: two dependencies on a tracker without state-class wait on the first" {
    _jira_tracker
    _deps Issue-2 Issue-3
    _run
    _wait_is 7 "$JIRA_R7"
    [ "$(grep -c 'state-class' "$DEVAGENT_STUB_LOG")" -eq 1 ]
}

@test "#885 deps: a dependency on a tracker without state-class and no mr_url waits with the remedy" {
    _jira_tracker
    _deps Issue-2
    _run
    _wait_is 7 "$JIRA_R7"
    [ "$(_calls issue-mrs)" -eq 0 ]
    [ "$(_calls merge-mr)" -eq 0 ]
    devagent_assert_logged "issue/jira state-class ACME 2"
    STUB_JIRA_SC_RC=78 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is 7 "$JIRA_R7"
    [ "$(_calls issue-mrs)" -eq 0 ]
    [ "$(_calls merge-mr)" -eq 0 ]
}

@test "#885 deps: a dependency on a tracker without state-class with a merged mr_url is satisfied" {
    _setb permissions.merge_mr false
    _jira_tracker
    _deps Issue-2; _dep_url Issue-2
    echo MERGED > "$STUB_DIR/mrstate.2"
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    [ "$(_calls issue-mrs)" -eq 0 ]
    devagent_refute_logged "state-class"
}

# ---- rules 9-18: only when the step would merge -----------------------------------

@test "#885 R9: a PR on another repo than ship's target is [!]" {
    devagent_state_set "$STATE" mr_url "https://github.com/evil/testproj/pull/77"
    _run
    _stop_is 9 "PR is not on acme/testproj; it is on evil/testproj. Fix mr_url or code_source, then run /devagent:unstuck"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R9: no code_source.upstream is a config [!], not a repo mismatch" {
    devagent_config_unset "$CFG" "project.$TEST_PROJECT.code_source.upstream"
    _run
    _stop_is 9 "no code_source.upstream configured for 'testproj'; set it, then run /devagent:unstuck"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R10: no verified_head is [!]" {
    devagent_state_set "$STATE" verified_head ""
    _run
    _stop_is 10 "no verified head for this PR; run /devagent:preship"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1363 R10: an issue pulled after another finished has no verified head" {
    # Issue-9 records its head and is cleaned up; Issue-1 is pulled, and shipped with no
    # preship recorded. The stop names the missing preship, not Issue-9's commit (rule 11).
    bash -c '
        set -euo pipefail
        DEVAGENT_ROOT="$1"
        for l in paths io config state; do . "$DEVAGENT_ROOT/scripts/lib/$l.sh"; done
        state_set "$2" active_issue Issue-9
        state_issue_set_many "$2" Issue-9 str verified_head "$6" str preship_pin_head "" str verified_by preship
        state_issue_forget "$2" Issue-9
        state_cleanup_finish "$2"
        state_pull_promote "$2" Issue-1 "$3"
        state_issue_set_many "$2" Issue-1 str branch feat/1-x str baseline_sha "$4" str mr_url "$5"
    ' _ "$DEVAGENT_ROOT" "$TEST_PROJECT" "$ISSUE_DIR" "$(git -C "$SOURCE_DIR" rev-parse main)" \
        "$URL" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
    _run
    _stop_is 10 "no verified head for this PR; run /devagent:preship"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R11: a head that is not verified_head is [!], no merge-mr call" {
    _view head=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
    _run
    _stop_is 11 "PR head bbbbbbb was not verified; run /devagent:preship on it (or push the verified head ${PR_HEAD:0:7})"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R11: a verified head that was never pushed names the push remedy" {
    devagent_state_set "$STATE" verified_head cccccccccccccccccccccccccccccccccccccccc
    _run
    _stop_is 11 "PR head ${PR_HEAD:0:7} was not verified; run /devagent:preship on it (or push the verified head ccccccc)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R11 with automerge calls --disable-auto first" {
    _view head=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb automerge=on
    _run
    _stop_is 11 "PR head bbbbbbb was not verified; run /devagent:preship on it (or push the verified head ${PR_HEAD:0:7}) (auto-merge disabled)"
    [ "$(cat "$MERGE_LOG")" = "$(printf '[%s]\n' "$URL" --disable-auto; echo --)" ]
    [ "$(_merges)" -eq 0 ]
}

@test "#885 R11 with automerge: a failed disable says so" {
    _view head=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb automerge=on
    export MERGE_RC=1 STUB_MERGE_ERR="GraphQL: Pull request auto merge is not allowed"
    _run
    _stop_is 11 "PR head bbbbbbb was not verified; run /devagent:preship on it (or push the verified head ${PR_HEAD:0:7}) (could not disable auto-merge: GraphQL: Pull request auto merge is not allowed; disable it on the forge)"
    [ "$(_merges)" -eq 0 ]
}

@test "#885 unverified: a commit after preship, pushed by ship, is R11" {
    devagent_state_set "$STATE" verified_head ""
    devagent_state_set "$STATE" mr_url ""
    _preship
    ( cd "$SOURCE_DIR" && echo late > late.txt && git add late.txt && git commit -q -m late )
    local h2; h2="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    # ship pushes the branch tip and records the PR
    devagent_state_set "$STATE" mr_url "$URL"
    _view head="$h2"
    _run
    _stop_is 11 "PR head ${h2:0:7} was not verified; run /devagent:preship on it (or push the verified head ${PR_HEAD:0:7})"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 unverified: a commit pushed after ship is R11" {
    _preship
    _setb permissions.merge_mr false
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    ( cd "$SOURCE_DIR" && echo fix > fix.txt && git add fix.txt && git commit -q -m fix )
    local h2; h2="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    _view head="$h2"
    _setb permissions.merge_mr true
    _run
    _stop_is 11 "PR head ${h2:0:7} was not verified; run /devagent:preship on it (or push the verified head ${PR_HEAD:0:7})"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R12: automerge on waits, no merge-mr call" {
    _view automerge=on
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R12: in a merge queue waits, no merge-mr call" {
    _view queue=true mergestate=BLOCKED
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/BLOCKED)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R12 reason shows red CI" {
    _view automerge=on checks="fail:ci"
    _run
    _wait_is 12 "merge accepted; waiting (red, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R13: mergeable UNKNOWN waits" {
    _view mergeable=UNKNOWN mergestate=UNKNOWN
    _run
    _wait_is 13 "mergeability not computed yet"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R13: mergestate UNKNOWN with MERGEABLE waits" {
    _view mergestate=UNKNOWN
    _run
    _wait_is 13 "mergeability not computed yet"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R14: CONFLICTING is [!]" {
    # #1125: no origin remote here, so the conflicted paths are unknown.
    _view mergeable=CONFLICTING mergestate=DIRTY
    _run
    _stop_is 14 "conflict with main (conflicted paths unknown: cannot resolve origin/main); $R14_TODAY"
    [ ! -e "$MERGE_LOG" ]
}

# ---- #1125: rule 14 names the conflicted paths and the remedy ------------------

@test "#1125 R14: light remedy when verify = ci and only CHANGELOG.md conflicts" {
    _r14_origin
    _mf '"ci"' '["CHANGELOG.md"]'
    _run
    _stop_is 14 "conflict only in CHANGELOG.md; $R14_LIGHT"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1125 R14: verify absent gives today's remedy naming the paths" {
    _r14_origin
    _run
    _stop_is 14 "conflict with main in CHANGELOG.md; $R14_TODAY"
}

@test "#1125 R14: a conflicted path outside append_only gives today's remedy" {
    _r14_origin
    ( cd "$SOURCE_DIR" && echo ours > z.txt && git add z.txt && git commit -q -m z )
    PR_HEAD="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    devagent_state_set "$STATE" verified_head "$PR_HEAD"
    ( cd "$UPWC" && echo theirs > z.txt && git add z.txt && git commit -q -m z && git push -q origin main )
    _view head="$PR_HEAD" mergeable=CONFLICTING mergestate=DIRTY
    _mf '"ci"' '["CHANGELOG.md"]'
    _run
    _stop_is 14 "conflict with main in CHANGELOG.md, z.txt; $R14_TODAY"
}

@test "#1125 R14: mr.md with a merge gate gives today's remedy" {
    _r14_origin
    _mf '"ci"' '["CHANGELOG.md"]'
    printf '# Issue-1 MR\n\n**Merge gate:** a flag first.\n' > "$ISSUE_DIR/mr.md"
    _run
    _stop_is 14 "conflict with main in CHANGELOG.md; $R14_TODAY"
}

@test "#1125 R14: a conflicted path with a merge driver gives today's remedy" {
    _r14_origin
    _mf '"ci"' '["CHANGELOG.md"]'
    # A driver that gives up still leaves git a conflict; forward would refuse the
    # driver (merge_forward_driver), so the light remedy is withheld.
    echo 'CHANGELOG.md merge=giveup' >> "$SOURCE_DIR/.git/info/attributes"
    git -C "$SOURCE_DIR" config merge.giveup.driver false
    _run
    _stop_is 14 "conflict with main in CHANGELOG.md; $R14_TODAY"
}

@test "#1125 R14: a listed path git did not merge as text gives today's remedy" {
    # modify/delete leaves no stage 3: forward refuses it ("did not merge as text"),
    # so rule 14 must not offer it.
    _r14_origin
    ( cd "$UPWC" && git rm -q CHANGELOG.md && git commit -q -m rm && git push -q origin main )
    _mf '"ci"' '["CHANGELOG.md"]'
    _run
    _stop_is 14 "conflict with main in CHANGELOG.md; $R14_TODAY"
}

@test "#1125 R14: a hunk with a non-empty base section gives today's remedy" {
    # The base also rewrote the heading next to both insertions, so the hunk carries
    # a base line: forward always refuses that, so rule 14 must not offer it (review I2).
    _r14_origin
    ( cd "$UPWC" && sed -i 's/^## \[Unreleased\]$/## [Unreleased] (next)/' CHANGELOG.md \
      && git commit -q -am heading && git push -q origin main )
    _mf '"ci"' '["CHANGELOG.md"]'
    _run
    _stop_is 14 "conflict with main in CHANGELOG.md; $R14_TODAY"
}

@test "#1125 R14: a conflict git reports without a conflicted path says the paths are unknown" {
    # A directory rename split: merge-tree exits 1 with no conflicted-file record
    # (review I1: this crashed rule 14 with a bash subscript error).
    ORIGIN="$DEVAGENT_TMP/origin.git" UPWC="$DEVAGENT_TMP/upwc"
    git -c init.defaultBranch=main init -q --bare "$ORIGIN"
    ( cd "$SOURCE_DIR" && git checkout -q main \
      && mkdir a && for i in 1 2 3 4; do echo "file $i content line" > "a/f$i"; done \
      && git add a && git commit -q -m dir \
      && git remote add origin "$ORIGIN" && git push -q origin main && git fetch -q origin \
      && git checkout -q feat/1-x && git rebase -q main \
      && mkdir b c && git mv a/f1 b/f1 && git mv a/f2 b/f2 && git mv a/f3 c/f3 && git mv a/f4 c/f4 \
      && git commit -q -m split )
    PR_HEAD="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    devagent_state_set "$STATE" verified_head "$PR_HEAD"
    git clone -q -b main "$ORIGIN" "$UPWC"
    ( cd "$UPWC" && git config user.email u@example.com && git config user.name U \
      && echo new > a/new && git add a/new && git commit -q -m new && git push -q origin main )
    printf '# Issue-1 MR\n\nA change.\n' > "$ISSUE_DIR/mr.md"
    _view head="$PR_HEAD" mergeable=CONFLICTING mergestate=DIRTY
    _run
    _stop_is 14 "conflict with main (conflicted paths unknown: git reports a conflict but names no conflicted path); $R14_TODAY"
}

@test "#1125 R14: a merge driver on any path of the tree withholds the light remedy" {
    # forward refuses a driver on any path of git's merged tree, so rule 14 must not
    # offer it there either (final review I1).
    _r14_origin
    _mf '"ci"' '["CHANGELOG.md"]'
    echo 'f1.txt merge=giveup' >> "$SOURCE_DIR/.git/info/attributes"
    _run
    _stop_is 14 "conflict with main in CHANGELOG.md; $R14_TODAY"
}

@test "#1125 R14: a failed fetch says the paths are unknown" {
    _r14_origin
    _mf '"ci"' '["CHANGELOG.md"]'
    git -C "$SOURCE_DIR" remote set-url origin "$DEVAGENT_TMP/gone.git"
    _run
    _stop_is 14 "conflict with main (conflicted paths unknown: could not fetch 'origin' (git fetch exited 128)); $R14_TODAY"
}

@test "#1125 R14: a timed-out fetch says the paths are unknown" {
    _r14_origin
    _mf '"ci"' '["CHANGELOG.md"]'
    printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = fetch ] && exec sleep 30; done\nexec git "$@"\n' > "$DEVAGENT_TMP/gitshim"
    chmod +x "$DEVAGENT_TMP/gitshim"
    DEVAGENT_GIT="$DEVAGENT_TMP/gitshim" DEVAGENT_MERGEMR_FETCH_SECS=1 run "$MM" "$TEST_PROJECT" </dev/null
    _stop_is 14 "conflict with main (conflicted paths unknown: could not fetch 'origin' (timed out after 1s)); $R14_TODAY"
}

@test "#1125 R14: git finds no conflict where the forge reports one" {
    _r14_origin
    ( cd "$UPWC" && git reset -q --hard HEAD~1 && echo up > up.txt && git add up.txt \
      && git commit -q -m up && git push -q -f origin main )
    local tip; tip="$(git -C "$UPWC" rev-parse HEAD)"
    _run
    _stop_is 14 "conflict with main (git finds no conflict between ${PR_HEAD:0:7} and ${tip:0:7}); $R14_TODAY"
}

@test "#1125 R14: an unresolvable issue tree says the paths are unknown" {
    _r14_origin
    devagent_state_set "$STATE" worktree_path "$DEVAGENT_TMP/gone-wt"
    _run
    _stop_is 14 "conflict with main (conflicted paths unknown: cannot resolve the issue tree: active_tree_resolve: recorded worktree_path is not a usable git tree: $DEVAGENT_TMP/gone-wt — refusing to silently measure a different tree instead (#571/#148)); $R14_TODAY"
}

# ---- #1077: rule 14 stops a head that lacks the default branch's tip ----------------

BH_TIP=0f1e2d3c4b5a69788796a5b4c3d2e1f001234567
BH_READ="could not read whether the PR is behind main"

# _behind <n>: the forge says the head lacks <n> commits of the base, whose tip is BH_TIP.
_behind() { export STUB_BEHIND_OUT=$'behind\t'"$1"$'\t'"$BH_TIP"; }

@test "#1077 R14: a head behind the default branch stops, no merge-mr call" {
    _behind 1
    _run
    _stop_is 14 "$(_bh_text 1 "$BH_TIP")"
    [ ! -e "$MERGE_LOG" ]
    [ "$(cat "$STUB_DIR/mr-behind.args")" = "$URL main $PR_HEAD" ]
}

@test "#1077 R14: a base branch with a slash is passed whole" {
    _set default_baseline origin/release/1.x
    _view base=release/1.x
    _behind 12
    _run
    _stop_is 14 "$(_bh_text 12 "$BH_TIP" "$PR_HEAD" release/1.x)"
    [ "$(cat "$STUB_DIR/mr-behind.args")" = "$URL release/1.x $PR_HEAD" ]
}

@test "#1077 R14: behind stops ahead of pending and red CI, and of BEHIND" {
    local v
    _behind 1
    for v in checks=pending:ci checks=fail:ci mergestate=BEHIND; do
        echo "leg: $v" >&2
        _view "$v"
        _run
        _stop_is 14 "$(_bh_text 1 "$BH_TIP")"
        _unstuck
    done
    [ ! -e "$MERGE_LOG" ]
}

@test "#1077 read: a failed or timed-out behind read waits, no merge-mr call" {
    local rc
    for rc in 1 5; do
        STUB_BEHIND_RC=$rc _run
        _wait_is read "$BH_READ: boom"
    done
    STUB_BEHIND_RC=1 STUB_BEHIND_ERR="" _run
    _wait_is read "$BH_READ: github.sh exited 1"
    STUB_BEHIND_SLEEP=10 DEVAGENT_MERGEMR_READ_SECS=1 _run
    _wait_is read "$BH_READ: timed out after 1s"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1077 read: a backend without mr-behind waits and names a way out" {
    local rc
    for rc in 2 78; do
        STUB_BEHIND_RC=$rc _run
        _wait_is read "$BH_READ: github has no mr-behind; merge the PR by hand"
    done
    [ ! -e "$MERGE_LOG" ]
}

@test "#1077 read: an empty or malformed behind reply waits, never merges" {
    local out ok=$'behind\t0\t'"$BH_TIP"
    for out in "" "behind" $'behind\t0' $'behind\t0\t' $'behind\t\t'"$BH_TIP" $'behind\t00\t'"$BH_TIP" \
               $'behind\t-1\t'"$BH_TIP" $'behind\t0\t'"${BH_TIP:0:7}" "$ok"$'\textra' "$ok"$'\n'"$ok" "x$ok"; do
        printf 'leg: [%s]\n' "$out" >&2
        STUB_BEHIND_OUT="$out" _run
        _wait_is read "$BH_READ: unrecognised mr-behind output"
    done
    [ ! -e "$MERGE_LOG" ]
}

@test "#1077 no behind read when an earlier rule decides" {
    _behind 1
    _view automerge=on
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/CLEAN)"
    _view mergeable=UNKNOWN mergestate=UNKNOWN
    _run
    _wait_is 13 "mergeability not computed yet"
    _setb permissions.merge_mr false
    _view
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
    _setb permissions.merge_mr true
    _view mergeable=CONFLICTING mergestate=DIRTY
    _run
    _stop_is 14 "conflict with main (conflicted paths unknown: cannot resolve origin/main); $R14_TODAY"
    [ "$(_calls mr-behind)" -eq 0 ]
}

@test "#1077 R12: auto-merge turned off for a forwarded head, then behind stops at rule 14" {
    devagent_state_set "$STATE" verified_by forward
    _view checks="pending:ci" automerge=on
    _behind 1
    _run
    _stop_is 14 "$(_bh_text 1 "$BH_TIP")"
    [ "$(cat "$MERGE_LOG")" = "$(_argv "$URL" --disable-auto)" ]
}

@test "#1125 config: bad merge_forward.verify dies at mergemr start, also with merge_mr false" {
    _mf '"maybe"' -
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        _run
        [ "$status" -eq 1 ]
        [[ "$output" == *"merge_forward.verify must be \"ci\" or \"preship\" (got 'maybe'); fix [project.testproj.merge_forward] verify"* ]]
        assert_step "$CL" 20 ' ' mergemr
    done
    [ "$(_calls mr-view)" -eq 0 ]
}

@test "#1125 config: append_only as a string dies at mergemr start" {
    _mf '"ci"' '"CHANGELOG.md"'
    _run
    [ "$status" -eq 1 ]
    [[ "$output" == *"merge_forward.append_only must be an array of strings"*"fix [project.testproj.merge_forward] append_only"* ]]
    [ "$(_calls mr-view)" -eq 0 ]
}

@test "#885 R15: red CI is [!] naming the failing check" {
    _view checks="pass:lint fail:ci"
    _run
    _stop_is 15 "CI FAILED: $URL (head ${PR_HEAD:0:7}): ci; fix it, re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R15: red with another check pending is [!]" {
    _view checks="fail:lint pending:ci"
    _run
    _stop_is 15 "CI FAILED: $URL (head ${PR_HEAD:0:7}): lint; fix it, re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"
}

@test "#885 R15: ci_gate=off still reaches R15" {
    _set ci_gate off
    _view checks="fail:ci"
    _run
    _stop_is 15 "CI FAILED: $URL (head ${PR_HEAD:0:7}): ci; fix it, re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"
}

@test "#885 R16: pending CI waits with the CI line alone" {
    _view checks="pass:lint pending:ci"
    _run
    _wait_is 16 "CI PENDING: 1 of 2 checks still running on $URL (head ${PR_HEAD:0:7}): ci"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R16: BLOCKED with a check pending waits" {
    _view checks="pending:ci" mergestate=BLOCKED
    _run
    _wait_is 16 "CI PENDING: 1 of 1 checks still running on $URL (head ${PR_HEAD:0:7}): ci"
}

@test "#885 R16: no checks inside the grace waits" {
    _view checks=""
    _run
    _wait_is 16 "checks not reported yet (grace 120s)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R17: no checks after the grace is [!] under required" {
    _view checks=""
    devagent_state_set "$STATE" ci_seen_head "$PR_HEAD"
    devagent_state_set "$STATE" ci_seen_at 1000
    _run
    _stop_is 17 "no CI checks on head commit; set merge_checks = \"if-present\" to merge without CI, then run /devagent:unstuck"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R18: BLOCKED with CI green is [!]" {
    _view mergestate=BLOCKED
    _run
    _stop_is 18 "blocked by a forge rule (BLOCKED); resolve it on the forge, then run /devagent:unstuck"
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 R18: BEHIND is [!]" {
    _view mergestate=BEHIND
    _run
    _stop_is 18 "blocked by a forge rule (BEHIND); resolve it on the forge, then run /devagent:unstuck"
}

@test "#885 [!] writes STUCK naming mergemr, logged under the mergemr tag" {
    _view mergestate=BLOCKED
    _run
    [ "$status" -eq 1 ]
    grep -qE '^Reason:[[:space:]]+mergemr rule 18: ' "$ISSUE_DIR/STUCK"
    _mrlog | grep -qxF "STUCK: mergemr rule 18: blocked by a forge rule (BLOCKED); resolve it on the forge, then run /devagent:unstuck"
}

