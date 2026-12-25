#!/usr/bin/env bats
# #885: scripts/mergemr.sh, the merge step: rule 19 (the merge), on_merge, other
# backends, remedy execution (Issue-594), the real code backend, commands/mergemr.md
# (Issue-461) and rule 17 for a head recorded by forward (#1125). One of four parts of
# the old tests/mergemr.bats (#1034); the setup, stubs and helpers are in
# tests/helpers/mergemr.bash.
load 'helpers/common'
load 'helpers/mergemr'

# ---- rule 19: the merge ----------------------------------------------------------------

@test "#885 green: squash merges with method, match-head, subject and body; marks [x]" {
    _view closes="acme/testproj 5;Other-Org/tracker 12" \
          trailers="Signed-off-by: Tess <tess@example.com>;Co-authored-by: Bot <bot@example.com>"
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    echo "$output" >&2
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(cat "$MERGE_LOG")" = "$(_argv "$URL" --method squash --match-head-commit "$PR_HEAD" \
        --subject "Add the thing (#77)" \
        --body "$(printf 'Closes #5\nCloses Other-Org/tracker#12\n\nSigned-off-by: Tess <tess@example.com>\nCo-authored-by: Bot <bot@example.com>')")" ]
    _mrlog | grep -qxF "merged $URL by squash at $PR_HEAD → cccccccccccccccccccccccccccccccccccccccc"
    grep -qE '^last_step = "20"' "$STATE"
    [ "$(_transitions)" -eq 1 ]
    [ ! -e "$ISSUE_DIR/STUCK" ]
}

@test "#885 green: body keeps Signed-off-by, drops Co-authored-by under include_coauthor=false, writes owner/name#N" {
    _setb include_coauthor false
    _view closes="Other-Org/tracker 12" \
          trailers="Co-authored-by: Bot <bot@example.com>;Signed-off-by: Ann <ann@example.com>;signed-off-by: Bob <bob@example.com>"
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(cat "$MERGE_LOG")" = "$(_argv "$URL" --method squash --match-head-commit "$PR_HEAD" \
        --subject "Add the thing (#77)" \
        --body "$(printf 'Closes Other-Org/tracker#12\n\nSigned-off-by: Ann <ann@example.com>\nsigned-off-by: Bob <bob@example.com>')")" ]
}

@test "#885 green: a PR that only says Related: #N gets no Closes line" {
    _view closes=""
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    [ "$(cat "$MERGE_LOG")" = "$(_argv "$URL" --method squash --match-head-commit "$PR_HEAD" \
        --subject "Add the thing (#77)" --body "Signed-off-by: Tess <tess@example.com>")" ]
}

@test "#885 green: squash with no closes and no trailers still passes an empty --body" {
    _view trailers=""
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    [ "$(cat "$MERGE_LOG")" = "$(_argv "$URL" --method squash --match-head-commit "$PR_HEAD" \
        --subject "Add the thing (#77)" --body "")" ]
}

@test "#885 green: rebase passes no subject or body" {
    _set merge_method rebase
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(cat "$MERGE_LOG")" = "$(_argv "$URL" --method rebase --match-head-commit "$PR_HEAD")" ]
    _mrlog | grep -qxF "merged $URL by rebase at $PR_HEAD → cccccccccccccccccccccccccccccccccccccccc"
}

@test "#885 green: [defaults] merge_method applies" {
    devagent_config_set "$CFG" defaults.merge_method merge
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    [ "$(cat "$MERGE_LOG")" = "$(_argv "$URL" --method merge --match-head-commit "$PR_HEAD")" ]
}

@test "#885 R9: a fork_first PR on the fork passes (case-insensitive) and merges" {
    _setb fork_first true
    devagent_state_set "$STATE" mr_url "https://github.com/Me/TestProj/pull/77"
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(_merges)" -eq 1 ]
}

@test "#885 R17: no checks after the grace merges under if-present" {
    _set merge_checks if-present
    _view checks=""
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    devagent_state_set "$STATE" ci_seen_head "$PR_HEAD"
    devagent_state_set "$STATE" ci_seen_at 1000
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(_merges)" -eq 1 ]
}

@test "#885 merge accepted with auto-merge on: [?]; the next run is R12 with no second merge-mr" {
    _view out=after automerge=on
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '?' mergemr
    [[ "$output" == *"mergemr: waiting (19): merge accepted; PR still open (merge queue or auto-merge)"* ]]
    [ ! -e "$ISSUE_DIR/STUCK" ]
    _mrlog | grep -qxF "merge accepted $URL by squash at $PR_HEAD; PR still open"
    [ "$(_merges)" -eq 1 ]
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/CLEAN)"
    [ "$(_merges)" -eq 1 ]
}

@test "#885 merge accepted into a merge queue: [?]; the next run is R12 with no second merge-mr" {
    _view out=after queue=true
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '?' mergemr
    [[ "$output" == *"mergemr: waiting (19): merge accepted; PR still open (merge queue or auto-merge)"* ]]
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/CLEAN)"
    [ "$(_merges)" -eq 1 ]
}

@test "#885 a PR ejected from the queue falls through to the merge" {
    _view queue=true
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
    _view queue=false
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(_merges)" -eq 1 ]
}

@test "#885 a disallowed method is [!] with gh's text" {
    _set merge_method merge
    export MERGE_RC=1 STUB_MERGE_ERR="GraphQL: Merge commits are not allowed on this repository (mergePullRequest)"
    _run
    _stop_is 19 "merge call failed: GraphQL: Merge commits are not allowed on this repository (mergePullRequest); then run /devagent:unstuck"
    [ "$(_merges)" -eq 1 ]
    [ "$(_transitions)" -eq 0 ]
}

@test "#885 a merge-mr timeout is [!]" {
    export STUB_MERGE_SLEEP=10 DEVAGENT_MERGEMR_MERGE_SECS=1
    _run
    _stop_is 19 "merge call failed: timed out after 1s; then run /devagent:unstuck"
}

@test "#885 a failed or timed-out re-read after the merge waits, no STUCK" {
    export STUB_VIEW_AFTER_RC=1
    _run
    _wait_is 19 "could not read PR after merge: stub: re-read failed"
    [ "$(_merges)" -eq 1 ]
    rm -f "$STUB_DIR/merged" "$MERGE_LOG"
    unset STUB_VIEW_AFTER_RC
    export STUB_VIEW_AFTER_SLEEP=10 DEVAGENT_MERGEMR_READ_SECS=1
    _run
    _wait_is 19 "could not read PR after merge: timed out after 1s"
}

@test "#885 a PR found closed on the re-read is rule 4" {
    _view out=after state=closed
    _run
    _stop_is 4 "PR closed unmerged. To close out an abandoned PR, run /devagent:unstuck, then mark this step [-] with /devagent:checklist-mark"
}

@test "#885 squash with more commits than were read is [!]; merge_method=merge still merges" {
    _view commits="120 100"
    _run
    _stop_is 19 "PR has 120 commits but 100 were read; the squash trailers would be incomplete. Merge it by hand, then run /devagent:unstuck and mark this step [x] with /devagent:checklist-mark"
    [ ! -e "$MERGE_LOG" ]
    bash "$DEVAGENT_ROOT/scripts/checklist-unstuck.sh" --pending "$ISSUE_DIR"
    _set merge_method merge
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
}

@test "#885 quiet waiting: three unchanged waits log once; a changed reason logs again" {
    _view draft=true
    _run; _run; _run
    _wait_is 5 "draft PR"
    [ "$(_mrlog | grep -cxF 'waiting (5): draft PR')" -eq 1 ]
    _view base=dev
    _run
    _wait_is 6 "stacked on dev"
    _view draft=true
    _run
    [ "$(_mrlog | grep -cxF 'waiting (5): draft PR')" -eq 2 ]
    [ "$(_mrlog | grep -cxF 'waiting (6): stacked on dev')" -eq 1 ]
}

@test "#885 quiet waiting: an unchanged wait in a CRLF checklist logs once" {
    _view draft=true
    _run
    _wait_is 5 "draft PR"
    sed -i 's/\r*$/\r/' "$CL"
    _run; _run
    [ "$status" -eq 0 ]
    [ "$(_mrlog | tr -d '\r' | grep -cxF 'waiting (5): draft PR')" -eq 1 ]
}

# ---- on_merge ---------------------------------------------------------------------------

@test "#885 on_merge fires once across mergemr then sync" {
    _view state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    [ "$(_transitions)" -eq 1 ]
    STUB_MRSTATE=MERGED run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [ "$(_transitions)" -eq 1 ]
    [ "$(_marker | wc -l)" -eq 1 ]
}

@test "#885 on_merge fires once across sync then mergemr" {
    mark_step "$CL" 20 '?'
    STUB_MRSTATE=MERGED run "$DEVAGENT_ROOT/scripts/sync.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [ "$(_transitions)" -eq 1 ]
    assert_step "$CL" 20 ' ' mergemr
    _view state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(_transitions)" -eq 1 ]
    [ "$(_marker | wc -l)" -eq 1 ]
}

@test "#885 the marker line mergemr writes equals sync's byte-for-byte" {
    _view state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    [ "$(_marker)" = 'sync: Issue-1 merged → on_merge landed: "Done" on acme/testproj' ]
}

@test "#885 transition_issue=false: no call, no marker; enabling it later fires once" {
    _setb permissions.transition_issue false
    _view state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(_transitions)" -eq 0 ]
    [ -z "$(_marker)" ]
    _setb permissions.transition_issue true
    _run
    [ "$status" -eq 0 ]
    [ "$(_transitions)" -eq 1 ]
    _run
    [ "$(_transitions)" -eq 1 ]
}

@test "#885 an 'unmerged' mergemr line is not a merge marker" {
    _view state=closed
    _run
    [ "$status" -eq 1 ]
    grep -qF 'mergemr: STUCK: mergemr rule 4: PR closed unmerged' "$CL"
    [ -z "$(_marker)" ]
    bash "$DEVAGENT_ROOT/scripts/checklist-unstuck.sh" --pending "$ISSUE_DIR"
    _view state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    [ "$(_transitions)" -eq 1 ]
}

# ---- other backends ---------------------------------------------------------------------

@test "#885 other backend: mr-state merged/closed/open give [x]/[!]/[?] under both merge_mr values" {
    _gitlab
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        rm -f "$ISSUE_DIR/STUCK"; mark_step "$CL" 20 ' '
        STUB_MRSTATE=MERGED run "$MM" "$TEST_PROJECT" </dev/null
        [ "$status" -eq 0 ]
        assert_step "$CL" 20 x mergemr
        _mrlog | grep -qxF "PR $URL merged (merge commit -)"
        STUB_MRSTATE=closed run "$MM" "$TEST_PROJECT" </dev/null
        _stop_is 4 "PR closed unmerged. To close out an abandoned PR, run /devagent:unstuck, then mark this step [-] with /devagent:checklist-mark"
        rm -f "$ISSUE_DIR/STUCK"; mark_step "$CL" 20 ' '
        STUB_MRSTATE=OPEN run "$MM" "$TEST_PROJECT" </dev/null
        _wait_is 8 "waiting for merge (merge step supports github only)"
    done
    [ "$(_calls mr-view)" -eq 0 ]
    [ ! -e "$MERGE_LOG" ]
    [ "$(_transitions)" -eq 1 ]
}

@test "#885 other backend: a draft mr-state is the rule 5 [?] under both merge_mr values" {
    _gitlab
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        STUB_MRSTATE=draft run "$MM" "$TEST_PROJECT" </dev/null
        _wait_is 5 "draft PR"
    done
    [ "$(_calls mr-view)" -eq 0 ]
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 other backend: mr-state exiting 78 or 2 is the cannot-read [?] under both merge_mr values" {
    _gitlab
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        for rc in 78 2; do
            STUB_MRSTATE_RC=$rc run "$MM" "$TEST_PROJECT" </dev/null
            _wait_is read "cannot read PR state on gitlab; merge by hand, then mark this step [x] with /devagent:checklist-mark"
        done
    done
    [ "$(_calls mr-view)" -eq 0 ]
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 other backend: a failed or timed-out mr-state is the read [?]" {
    _gitlab
    STUB_MRSTATE_RC=1 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is read "could not read PR $URL: stub: mr-state failed"
    STUB_MRSTATE_SLEEP=10 DEVAGENT_MERGEMR_READ_SECS=1 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is read "could not read PR $URL: timed out after 1s"
}

@test "#885 other backend: ship [-] and no mr_url keep rules 1-2" {
    _gitlab
    devagent_state_set "$STATE" mr_url ""
    _run
    _stop_is 2 "no PR URL recorded for this issue; merge the PR by hand, then run /devagent:unstuck and mark this step [x] with /devagent:checklist-mark"
    [ "$(_calls mr-state)" -eq 0 ]
}

# ---- remedy execution (Issue-594): run each message's own steps ----------------------

@test "#885 remedy R2: merge by hand, unstuck, mark [x]" {
    devagent_state_set "$STATE" mr_url ""
    _run
    [ "$status" -eq 1 ]
    run bash "$DEVAGENT_ROOT/scripts/checklist-unstuck.sh" --pending "$ISSUE_DIR"
    [ "$status" -eq 0 ]
    run bash "$DEVAGENT_ROOT/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" mergemr x
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
}

@test "#885 remedy R4: unstuck, mark [-]" {
    _view state=closed
    _run
    [ "$status" -eq 1 ]
    run bash "$DEVAGENT_ROOT/scripts/checklist-unstuck.sh" --pending "$ISSUE_DIR"
    [ "$status" -eq 0 ]
    run bash "$DEVAGENT_ROOT/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" mergemr -
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 - mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
}

@test "#885 remedy R10: run preship; the stop clears and the next run merges" {
    devagent_state_set "$STATE" verified_head ""
    _run
    [ "$status" -eq 1 ]
    _preship
    assert_step "$CL" 20 ' ' mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
}

@test "#885 remedy R14: merge forward, rebaseline, push, preship; the next run merges" {
    local origin="$DEVAGENT_TMP/origin.git" upwc="$DEVAGENT_TMP/upwc" h2
    git -c init.defaultBranch=main init -q --bare "$origin"
    ( cd "$SOURCE_DIR" && git remote add origin "$origin" && git push -q origin main && git fetch -q origin )
    git clone -q -b main "$origin" "$upwc"
    ( cd "$upwc" && git config user.email u@example.com && git config user.name U \
      && echo up > up.txt && git add up.txt && git commit -q -m up && git push -q origin main )
    _view mergeable=CONFLICTING mergestate=DIRTY
    _run
    [ "$status" -eq 1 ]
    # #1125: git itself finds no conflict here (the forge's word stands alone).
    [ "$(_reason)" = "mergemr rule 14: conflict with main (git finds no conflict between ${PR_HEAD:0:7} and $(git -C "$upwc" rev-parse HEAD | cut -c1-7)); $R14_TODAY" ]
    ( cd "$SOURCE_DIR" && git fetch -q origin && git merge -q --no-edit origin/main )
    run "$DEVAGENT_ROOT/scripts/rebaseline.sh" "$TEST_PROJECT"
    echo "$output" >&2
    [ "$status" -eq 0 ]
    h2="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    _view head="$h2"                       # pushed: the PR now shows the merged-forward head
    _preship
    assert_step "$CL" 20 ' ' mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    grep -qxF "[$h2]" "$MERGE_LOG"
}

# _behind_remedy [no-merge|forward]: rule 14's behind stop (#1077), then its remedy as
# printed; with no-merge everything but the merge-forward, with forward the light verb in
# place of preship. Sets BH2, the head it ends on.
_behind_remedy() {
    _behind_origin
    _run
    _stop_is 14 "$(_bh_text 1 "$BASE_TIP")"
    if [ "${1:-}" = no-merge ]; then
        git -C "$SOURCE_DIR" commit -q --allow-empty -m "a new head"
    else
        ( cd "$SOURCE_DIR" && git fetch -q origin && git merge -q --no-edit origin/main )
    fi
    run "$DEVAGENT_ROOT/scripts/rebaseline.sh" "$TEST_PROJECT"
    echo "$output" >&2
    [ "$status" -eq 0 ]
    BH2="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    git -C "$SOURCE_DIR" push -q origin feat/1-x
    _view head="$BH2"                      # the PR shows the pushed head
    if [ "${1:-}" = forward ]; then
        run "$DEVAGENT_ROOT/scripts/preship-verified-head.sh" forward "$TEST_PROJECT"
        echo "$output" >&2
        [ "$status" -eq 0 ]
    else
        _preship
    fi
    assert_step "$CL" 20 ' ' mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
}

@test "#1077 remedy R14 behind: merge forward, rebaseline, push, preship; the next run merges" {
    _behind_remedy
    _next_run_merges "$BH2"
    [ "$(tail -n 1 "$STUB_DIR/mr-behind.args")" = "$URL main $BH2" ]
}

@test "#1077 remedy R14 behind: without the merge-forward the next run stops again" {
    _behind_remedy no-merge
    _run
    _stop_is 14 "$(_bh_text 1 "$BASE_TIP" "$BH2")"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1077 remedy R14 behind: with verify = ci, forward clears the stop; the head merges only on green CI" {
    _mf '"ci"' -
    echo "## Summary" > "$ISSUE_DIR/mr.md"     # forward reads it for a merge gate
    _behind_remedy forward
    _view head="$BH2" checks="pending:ci"
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '?' mergemr
    [ ! -e "$MERGE_LOG" ]
    _view head="$BH2"
    _next_run_merges "$BH2"
}

@test "#1077 order: the behind read is the last backend call before merge-mr" {
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    [ "$(cat "$STUB_DIR/calls")" = $'mr-view\nmr-behind\nmerge-mr\nmr-view' ]
}

@test "#885 remedy R15: fix, push, preship; the next run merges" {
    local h2
    _view checks="fail:ci"
    _run
    [ "$status" -eq 1 ]
    ( cd "$SOURCE_DIR" && echo fix > fix.txt && git add fix.txt && git commit -q -m fix )
    h2="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    _view head="$h2"
    _preship
    assert_step "$CL" 20 ' ' mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    grep -qxF "[$h2]" "$MERGE_LOG"
}

@test "#885 remedy R17: set merge_checks = if-present, unstuck; the next run merges" {
    _view checks=""
    devagent_state_set "$STATE" ci_seen_head "$PR_HEAD"
    devagent_state_set "$STATE" ci_seen_at 1000
    _run
    [ "$status" -eq 1 ]
    _set merge_checks if-present
    run bash "$DEVAGENT_ROOT/scripts/checklist-unstuck.sh" --pending "$ISSUE_DIR"
    [ "$status" -eq 0 ]
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
}

@test "#885 remedy trailer truncation: merge by hand, unstuck, mark [x]" {
    _view commits="120 100"
    _run
    [ "$status" -eq 1 ]
    run bash "$DEVAGENT_ROOT/scripts/checklist-unstuck.sh" --pending "$ISSUE_DIR"
    [ "$status" -eq 0 ]
    run bash "$DEVAGENT_ROOT/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" mergemr x
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
    [ ! -e "$MERGE_LOG" ]
}

@test "#885 remedy failed merge: unstuck; the next run merges" {
    export MERGE_RC=1
    _run
    [ "$status" -eq 1 ]
    run bash "$DEVAGENT_ROOT/scripts/checklist-unstuck.sh" --pending "$ISSUE_DIR"
    [ "$status" -eq 0 ]
    unset MERGE_RC
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
    [ "$(_merges)" -eq 2 ]
}

# ---- the real code backend ----------------------------------------------------------------

# _real_backend <behind-count>: mergemr.sh over the shipped code/github.sh and the gh
# stub. GraphQL replies in call order: mr-view, mr-behind (#1077), the re-read's mr-view.
_real_backend() {
    local fix="$DEVAGENT_ROOT/tests/fixtures/code-github"
    unset DEVAGENT_CODE_BACKEND_DIR
    mkdir -p "$DEVAGENT_TMP/ghbin" "$DEVAGENT_TMP/gql"
    cp "$DEVAGENT_ROOT/tests/fixtures/gh-stub" "$DEVAGENT_TMP/ghbin/gh"
    chmod +x "$DEVAGENT_TMP/ghbin/gh"
    export PATH="$DEVAGENT_TMP/ghbin:$PATH"
    export GH_STUB_GRAPHQL_DIR="$DEVAGENT_TMP/gql"
    cp "$fix/mr-view-gql-open.json" "$GH_STUB_GRAPHQL_DIR/1.json"
    cp "$fix/mr-behind-gql-$1.json" "$GH_STUB_GRAPHQL_DIR/2.json"
    cp "$fix/mr-view-gql-open.json" "$GH_STUB_GRAPHQL_DIR/3.json"
    jq --arg h "$PR_HEAD" '.headRefOid = $h | .closingIssuesReferences = []
        | .commits |= map(.messageBody = "no trailers here")' \
        "$fix/mr-view-open.json" > "$DEVAGENT_TMP/pr-view.json"
    export GH_STUB_PR_VIEW_FILE="$DEVAGENT_TMP/pr-view.json"
    export GH_STUB_PR_MERGE_LOG="$DEVAGENT_TMP/gh-merge.log"
}

@test "#1077 real backend leg: behind by 2 stops, no gh pr merge" {
    _real_backend 2
    _run
    _stop_is 14 "$(_bh_text 2 0f1e2d3)"
    [ ! -e "$GH_STUB_PR_MERGE_LOG" ]
}

@test "#885 real backend leg: mergemr.sh -> code/github.sh -> gh shows [--body] []" {
    _real_backend 0
    _run
    echo "$output" >&2
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '?' mergemr
    [[ "$output" == *"mergemr: waiting (19): merge accepted; PR still open (merge queue or auto-merge)"* ]]
    cat "$GH_STUB_PR_MERGE_LOG" >&2
    [ "$(sed -n 1p "$GH_STUB_PR_MERGE_LOG")" = "[pr] [merge] [$URL] [--squash] [--match-head-commit] [$PR_HEAD] [--subject] [Fix the volk thing (#9)] [--body] []" ]
    [ "$(sed -n 2p "$GH_STUB_PR_MERGE_LOG")" = "GH_PROMPT_DISABLED=1 stdin=notty" ]
    [ "$(wc -l < "$GH_STUB_PR_MERGE_LOG")" -eq 2 ]
}

# ---- commands/mergemr.md (Issue-461: a doc an agent executes is product behaviour) ----

@test "#885 every fenced command in commands/mergemr.md runs with its placeholders filled" {
    local doc="$DEVAGENT_ROOT/commands/mergemr.md" line cmd n=0
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    while IFS= read -r line; do
        n=$((n + 1))
        cmd="${line//<project>/$TEST_PROJECT}"
        cmd="${cmd//<issue-dir>/$ISSUE_DIR}"
        cmd="${cmd// \[issue\]/}"
        [[ "$cmd" != *'<'* && "$cmd" != *'['[a-z]* ]] || { echo "unfilled placeholder: $line" >&2; return 1; }
        CLAUDE_PLUGIN_ROOT="$DEVAGENT_ROOT" run bash -c "$cmd" </dev/null
        echo "cmd=[$cmd] status=$status output=$output" >&2
        [ "$status" -eq 0 ]
        [[ "$output" != *usage:* ]]
    done < <(awk '/^```/ { f = !f; next } f && /^bash "\$\{CLAUDE_PLUGIN_ROOT\}\/scripts\// { print }' "$doc")
    [ "$n" -eq 3 ]
    assert_step "$CL" 20 - mergemr
    # the bang line hands the script the command's arguments unchanged
    grep -qxF '!`bash "${CLAUDE_PLUGIN_ROOT}/scripts/mergemr.sh" $ARGUMENTS`' "$doc"
}

@test "#1077 docs: row 14 and the read row state the behind texts" {
    local doc="$DEVAGENT_ROOT/commands/mergemr.md" row t
    row="$(grep -F '| 14 |' "$doc")"
    for t in 'which head ' ' does not contain (behind by '; do
        grep -qF -- "$t" <<<"$row" || { echo "row 14 lacks: $t" >&2; return 1; }
        grep -qF -- "$t" "$MM"
    done
    row="$(grep -F '| read |' "$doc")"
    for t in 'could not read whether the PR is behind ' ' has no mr-behind; merge the PR by hand'; do
        grep -qF -- "$t" <<<"$row" || { echo "the read row lacks: $t" >&2; return 1; }
        grep -qF -- "$t" "$MM"
    done
}

# #713: under a trust policy in scope the policy alone decides merge_mr, and the
# decision is read only AFTER the entry check — a gate read before it saw config.
@test "#713 trust: a policy-closed merge_mr is not opened by config merge_mr=true" {
    cat > "$DEVAGENT_TMP/fake-issue/github.sh" <<'STUB'
#!/usr/bin/env bash
v="$1"; shift
echo "issue/github $v $*" >> "$DEVAGENT_STUB_LOG"
case "$v" in
  whoami) echo 1001 ;;
  events) printf '2026-01-01T00:00:00Z\t?\t3003\tuser\tcreated\t\n' ;;
  state-class) cat "$STUB_DIR/sc.$2" 2>/dev/null || exit 1 ;;
esac
exit 0
STUB
    local pol="$HOME/.config/devagent/trust"
    mkdir -p "$pol"
    # #714: an in-scope policy carries its quarantine label; the stub's events
    # (the created record alone, #1048) reads as not quarantined.
    printf '%s\n' 'scopes = ["github:github.com/acme/testproj"]' 'worker_identities = ["github:1001"]' \
        'quarantine = "devagent:quarantine"' \
        'approval = { kind = "label", id = "LA_ready" }' 'screen_model = "off"' > "$pol/policy.toml"
    run "$MM" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ] || { echo "$output" >&2; false; }
    [ ! -s "$MERGE_LOG" ]
    grep -q 'issue/github whoami' "$DEVAGENT_STUB_LOG"
    # positive control: the policy opens it.
    printf '%s\n' 'merge_mr = true' >> "$pol/policy.toml"
    run "$MM" "$TEST_PROJECT" Issue-1
    [ -s "$MERGE_LOG" ] || { echo "$output" >&2; false; }
}

# ---- #1125: rule 17 for a head recorded by forward ------------------------------

@test "#1125 R17: a forwarded head merges on green" {
    devagent_state_set "$STATE" verified_by forward
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(_merges)" -eq 1 ]
    grep -qxF "[$PR_HEAD]" "$MERGE_LOG"
}

@test "#1125 R17: a forwarded head waits while CI is pending" {
    devagent_state_set "$STATE" verified_by forward
    _view checks="pending:ci"
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '?' mergemr
    [[ "$output" == *"mergemr: waiting (16): "* ]]
    [ "$(_merges)" -eq 0 ]
}

@test "#1125 R17: a forwarded head stops at rule 15 on red" {
    devagent_state_set "$STATE" verified_by forward
    _view checks="fail:ci"
    _run
    _stop_is 15 "CI FAILED: $URL (head ${PR_HEAD:0:7}): ci; fix it, re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"
    [ "$(_merges)" -eq 0 ]
}

@test "#1125 R17: a forwarded head with no checks stops under required" {
    devagent_state_set "$STATE" verified_by forward
    _no_checks_past_grace
    _run
    _stop_is 17 "head ${PR_HEAD:0:7} was recorded by forward and merges only on green CI (none); to verify it in full, $R17_FWD_RECIPE"
    [ "$(_merges)" -eq 0 ]
}

@test "#1125 R17: a forwarded head with no checks stops under if-present" {
    _set merge_checks if-present
    devagent_state_set "$STATE" verified_by forward
    _no_checks_past_grace
    _run
    _stop_is 17 "head ${PR_HEAD:0:7} was recorded by forward and merges only on green CI (none); to verify it in full, $R17_FWD_RECIPE"
    [ "$(_merges)" -eq 0 ]
}

@test "#1125 R17: a passing record clears the forward rule-17 stop; the next run merges under if-present" {
    _set merge_checks if-present
    devagent_state_set "$STATE" verified_by forward
    _no_checks_past_grace
    _run
    [ "$status" -eq 1 ]
    _preship
    assert_step "$CL" 20 ' ' mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(_merges)" -eq 1 ]
}

@test "#1125 R17: a head recorded by record behaves as today under if-present" {
    _set merge_checks if-present
    devagent_state_set "$STATE" verified_by preship
    _no_checks_past_grace
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(_merges)" -eq 1 ]
}

@test "#1125 R17: a legacy record with no verified_by behaves as today" {
    _set merge_checks if-present
    _no_checks_past_grace
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(_merges)" -eq 1 ]
}

@test "#1125 R17: a garbled verified_by is treated as forward" {
    _set merge_checks if-present
    devagent_state_set "$STATE" verified_by forwrad
    _no_checks_past_grace
    _run
    _stop_is 17 "head ${PR_HEAD:0:7} was recorded by forward and merges only on green CI (none); to verify it in full, $R17_FWD_RECIPE"
    [ "$(_merges)" -eq 0 ]
}

@test "#1125 R12: a forwarded head with auto-merge on and no checks: auto-merge off, then rule 17" {
    devagent_state_set "$STATE" verified_by forward
    _no_checks_past_grace
    _view checks="" automerge=on
    _run
    _stop_is 17 "head ${PR_HEAD:0:7} was recorded by forward and merges only on green CI (none); to verify it in full, $R17_FWD_RECIPE"
    [[ "$output" == *"mergemr: auto-merge disabled: head ${PR_HEAD:0:7} was recorded by forward and merges only on green CI (none)"* ]]
    _mrlog | grep -qxF "auto-merge disabled: head ${PR_HEAD:0:7} was recorded by forward and merges only on green CI (none)"
    [ "$(cat "$MERGE_LOG")" = "$(printf '[%s]\n' "$URL" --disable-auto; echo --)" ]
    [ "$(_merges)" -eq 0 ]
}

@test "#1125 R12: a forwarded head with auto-merge on and CI pending: auto-merge off, then rule 16 waits" {
    devagent_state_set "$STATE" verified_by forward
    _view checks="pending:ci" automerge=on
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '?' mergemr
    [[ "$output" == *"mergemr: auto-merge disabled: "* ]]
    [[ "$output" == *"mergemr: waiting (16): "* ]]
    grep -qxF -- "[--disable-auto]" "$MERGE_LOG"
    [ "$(_merges)" -eq 0 ]
}

@test "#1125 R12: a forwarded head with auto-merge on and green CI waits, no merge-mr call" {
    devagent_state_set "$STATE" verified_by forward
    _view automerge=on
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1125 R12: a forwarded head in a merge queue without green CI stops, no merge-mr call" {
    devagent_state_set "$STATE" verified_by forward
    _view queue=true mergestate=BLOCKED checks="pending:ci"
    _run
    _stop_is 17 "head ${PR_HEAD:0:7} was recorded by forward and merges only on green CI (pending), but the PR is in a merge queue; remove it from the queue on the forge, then run /devagent:unstuck"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1125 R12: a forwarded head whose auto-merge cannot be disabled stops" {
    devagent_state_set "$STATE" verified_by forward
    _view checks="pending:ci" automerge=on
    export MERGE_RC=1 STUB_MERGE_ERR="GraphQL: Pull request auto merge is not allowed"
    _run
    _stop_is 17 "head ${PR_HEAD:0:7} was recorded by forward and merges only on green CI (pending); could not disable auto-merge: GraphQL: Pull request auto merge is not allowed; disable it on the forge, then run /devagent:unstuck"
    [ "$(_merges)" -eq 0 ]
}

@test "#1125 R12: a passing record clears the queue stop for a forwarded head" {
    devagent_state_set "$STATE" verified_by forward
    _view queue=true mergestate=BLOCKED checks="pending:ci"
    _run
    [ "$status" -eq 1 ]
    _preship
    [ ! -e "$ISSUE_DIR/STUCK" ]
    assert_step "$CL" 20 ' ' mergemr
}

@test "#1125 R17: a backend without mr-view never merges a forwarded head" {
    devagent_state_set "$STATE" verified_by forward
    STUB_VIEW_RC=78 run "$MM" "$TEST_PROJECT" </dev/null
    echo "status=$status output=$output" >&2
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 '?' mergemr
    [[ "$output" == *"mergemr: waiting (read): "* ]]
    _mrlog | grep -q '^waiting (read): '
    [ "$(_merges)" -eq 0 ]
}

