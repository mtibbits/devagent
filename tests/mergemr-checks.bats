#!/usr/bin/env bats
# #1097: scripts/mergemr.sh's required checks and CI NOT CHECKED (rule 20). One of four
# parts of the old tests/mergemr.bats (#1034); the setup, stubs and helpers are in
# tests/helpers/mergemr.bash.
load 'helpers/common'
load 'helpers/mergemr'

# ---- #1097: required checks ------------------------------------------------------

@test "#1097 required: success at the verified head merges" {
    _req "[\"$GBT\"]"
    _view rchecks="pass|$GBT|SUCCESS"          # beside the ordinary three-field `pass ci -`
    _next_run_merges "$PR_HEAD"
}

@test "#1097 required: pending holds through rule 16" {
    _req "[\"$GBT\"]"
    _view rchecks="pending|$GBT"
    _run
    _wait_is 16 "CI PENDING: 1 of 2 checks still running on $URL (head ${PR_HEAD:0:7}): $GBT"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 required: failure stops at rule 15 naming the check" {
    _req "[\"$GBT\"]"
    _view rchecks="fail|$GBT|FAILURE"
    _run
    _stop_is 15 "CI FAILED: $URL (head ${PR_HEAD:0:7}): $GBT; fix it, re-run run-suite.sh and evidence-stamp.sh (review.md 6a), push, then run /devagent:preship"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 required: skipped stops" {
    _req "[\"$GBT\"]"
    _view rchecks="pass|$GBT|SKIPPED"
    _run
    _stop_is 15 "required check not successful on head ${PR_HEAD:0:7}: $GBT (skipped); $RC_BAD_REMEDY"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 required: skipped stops while another check is still pending" {
    _req "[\"$GBT\"]"
    _view checks="pending:ci" rchecks="pass|$GBT|SKIPPED"
    _run
    _stop_is 15 "required check not successful on head ${PR_HEAD:0:7}: $GBT (skipped); $RC_BAD_REMEDY"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 required: neutral stops" {
    _req "[\"$GBT\"]"
    _view rchecks="pass|$GBT|NEUTRAL"
    _run
    _stop_is 15 "required check not successful on head ${PR_HEAD:0:7}: $GBT (neutral); $RC_BAD_REMEDY"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 required: a pass line with no conclusion fails closed" {
    _req "[\"$GBT\"]"
    _view rchecks="pass|$GBT"
    _run
    _stop_is 15 "required check not successful on head ${PR_HEAD:0:7}: $GBT (no conclusion); $RC_BAD_REMEDY"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 required: missing inside the grace waits, past it stops" {
    _req "[\"$GBT\"]"
    export DEVAGENT_CI_GRACE_SECS=300           # both messages carry the knob, not its default
    _run                                        # `pass ci -` alone: CI is green, the required check absent
    _wait_is 16 "required check not reported yet: $GBT (grace 300s)"
    [ ! -e "$MERGE_LOG" ]
    _past_grace
    _run
    _stop_is 15 "required check not reported on head ${PR_HEAD:0:7} after 300s: $GBT; $RC_MISSING_REMEDY"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 required: no checks at all past the grace stops naming the check, also under if-present" {
    _req "[\"$GBT\"]"
    _view checks=""
    _past_grace
    _run
    _stop_is 15 "required check not reported on head ${PR_HEAD:0:7} after 120s: $GBT; $RC_MISSING_REMEDY"
    _unstuck
    _set merge_checks if-present
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    _stop_is 15 "required check not reported on head ${PR_HEAD:0:7} after 120s: $GBT; $RC_MISSING_REMEDY"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 required: one skipped and one missing are both named" {
    _req "[\"$GBT\", \"lint\"]"
    _view rchecks="pass|$GBT|SKIPPED"
    _run
    _stop_is 15 "required check not successful on head ${PR_HEAD:0:7}: $GBT (skipped); not reported: lint; $RC_BAD_REMEDY"
    [ ! -e "$MERGE_LOG" ]
}

# The merge's precondition, stated once before the merge call: unreachable while the
# verdict arms hold, so the state is forced through a copy of the plugin whose
# evaluator reports a required check as neither successful, bad, pending nor missing.
@test "#1097 required: a required check that is not successful never reaches the merge call (forced state)" {
    local root="$DEVAGENT_TMP/root"
    mkdir -p "$root"
    cp -R "$DEVAGENT_ROOT/scripts" "$root/scripts"
    printf '%s\n' 'ci_required_eval() { RC_OK=0 RC_BAD="" RC_PENDING="" RC_MISSING="" RC_REPORT="$1: odd"; }' >> "$root/scripts/lib/ci.sh"
    _req "[\"$GBT\"]"
    _view rchecks="pass|$GBT|SUCCESS"
    DEVAGENT_ROOT="$root" run "$root/scripts/mergemr.sh" "$TEST_PROJECT" </dev/null
    _stop_is 15 "required check not successful on head ${PR_HEAD:0:7}: $GBT: odd; $RC_BAD_REMEDY"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 merge_mr=false: the [?] line names each required check and its state at the head" {
    _req "[\"$GBT\", \"lint\", \"docs\"]"
    _setb permissions.merge_mr false
    _view rchecks="pass|$GBT|SUCCESS;pass|lint|SKIPPED"
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN); required checks at ${PR_HEAD:0:7}: $GBT: success; lint: skipped; docs: missing; self-certifying: none"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 R12: auto-merge on with every required check successful waits and names them" {
    _req "[\"$GBT\", \"lint\"]"
    _view automerge=on rchecks="pass|$GBT|SUCCESS;pass|lint|SUCCESS"
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/CLEAN); required checks at ${PR_HEAD:0:7}: $GBT: success; lint: success; self-certifying: none"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 no key: a skipped check and a three-field pass line merge as today" {
    _view rchecks="pass|$GBT|SKIPPED"          # beside the three-field `pass ci -`
    _next_run_merges "$PR_HEAD"
}

@test "#1097 empty list: auto-merge on with a skipped check waits at rule 12 as today, no disable call" {
    _req '[]'
    _view automerge=on rchecks="pass|$GBT|SKIPPED"
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 config: a bad required_checks dies at mergemr start, also with merge_mr false" {
    _proj_key required_checks "\"$GBT\""        # a string where the key takes an array
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        _run
        echo "status=$status output=$output" >&2
        [ "$status" -eq 1 ]
        [[ "$output" == *"required_checks must be an array of single-line strings, e.g. required_checks = [\"$GBT\"]; fix [project.testproj] required_checks"* ]]
        assert_step "$CL" 20 ' ' mergemr
    done
    [ "$(_calls mr-view)" -eq 0 ]
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 remedy: re-run on the forge, unstuck; the next run merges" {
    _req "[\"$GBT\"]"
    _view rchecks="pass|$GBT|SKIPPED"
    _run
    [ "$status" -eq 1 ]
    [[ "$(_reason)" == "mergemr rule 15: required check not successful on head ${PR_HEAD:0:7}: "* ]]
    _view rchecks="pass|$GBT|SUCCESS"           # the re-run job succeeded at the same head
    _unstuck
    _next_run_merges "$PR_HEAD"
}

@test "#1097 remedy: fix, push, preship clears the stop; the next run merges" {
    local h2
    _req "[\"$GBT\"]"
    _view rchecks="pass|$GBT|SKIPPED"
    _run
    [ "$status" -eq 1 ]
    [[ "$(_reason)" == "mergemr rule 15: required check not successful on head ${PR_HEAD:0:7}: "* ]]
    ( cd "$SOURCE_DIR" && echo fix > fix.txt && git add fix.txt && git commit -q -m fix )
    h2="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    _view head="$h2" rchecks="pass|$GBT|SUCCESS"
    _preship
    assert_step "$CL" 20 ' ' mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
    _next_run_merges "$h2"
}

@test "#1097 remedy: start the check on the forge, unstuck; the next run merges" {
    _req "[\"$GBT\"]"
    _past_grace
    _run
    [ "$status" -eq 1 ]
    [[ "$(_reason)" == "mergemr rule 15: required check not reported on head ${PR_HEAD:0:7} after 120s: "* ]]
    _view rchecks="pass|$GBT|SUCCESS"           # started by hand, it succeeded at the same head
    _unstuck
    _next_run_merges "$PR_HEAD"
}

@test "#1097 remedy: push a head that runs the check, preship clears the stop; the next run merges" {
    local h2
    _req "[\"$GBT\"]"
    _past_grace
    _run
    [ "$status" -eq 1 ]
    [[ "$(_reason)" == "mergemr rule 15: required check not reported on head ${PR_HEAD:0:7} after 120s: "* ]]
    ( cd "$SOURCE_DIR" && git commit -q --allow-empty -m "run the checks" )
    h2="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    _view head="$h2" rchecks="pass|$GBT|SUCCESS"
    _preship
    assert_step "$CL" 20 ' ' mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
    _next_run_merges "$h2"
}

@test "#1097 R12: auto-merge on with a skipped required check turns auto-merge off, then stops at rule 15" {
    _req "[\"$GBT\"]"
    _view automerge=on rchecks="pass|$GBT|SKIPPED"
    _run
    [ "$(cat "$MERGE_LOG")" = "$(printf '[%s]\n' "$URL" --disable-auto; echo --)" ]
    _stop_is 15 "required check not successful on head ${PR_HEAD:0:7}: $GBT (skipped); $RC_BAD_REMEDY"
    [[ "$output" == *"mergemr: auto-merge disabled: head ${PR_HEAD:0:7} $R12_REQ"* ]]
    _mrlog | grep -qxF "auto-merge disabled: head ${PR_HEAD:0:7} $R12_REQ"
    [ "$(_merges)" -eq 0 ]
}

@test "#1097 R12: auto-merge on with a pending required check turns auto-merge off, then rule 16 waits" {
    _req "[\"$GBT\"]"
    _view automerge=on rchecks="pending|$GBT"
    _run
    [ "$(cat "$MERGE_LOG")" = "$(printf '[%s]\n' "$URL" --disable-auto; echo --)" ]
    _wait_is 16 "CI PENDING: 1 of 2 checks still running on $URL (head ${PR_HEAD:0:7}): $GBT"
    [[ "$output" == *"mergemr: auto-merge disabled: head ${PR_HEAD:0:7} $R12_REQ"* ]]
}

@test "#1097 R12: auto-merge that cannot be turned off with a required check not successful stops" {
    _req "[\"$GBT\"]"
    _view automerge=on rchecks="pass|$GBT|SKIPPED"
    export MERGE_RC=1 STUB_MERGE_ERR="GraphQL: Pull request auto merge is not allowed"
    _run
    _stop_is 15 "head ${PR_HEAD:0:7} $R12_REQ; could not disable auto-merge: GraphQL: Pull request auto merge is not allowed; disable it on the forge, then run /devagent:unstuck; required checks at ${PR_HEAD:0:7}: $GBT: skipped; self-certifying: none"
    [ "$(_merges)" -eq 0 ]
}

@test "#1097 R12: a merge queue with a pending required check stops" {
    _req "[\"$GBT\"]"
    _view queue=true mergestate=BLOCKED rchecks="pending|$GBT"
    _run
    _stop_is 15 "head ${PR_HEAD:0:7} $R12_REQ, but the PR is in a merge queue; remove it from the queue on the forge, then run /devagent:unstuck; required checks at ${PR_HEAD:0:7}: $GBT: pending; self-certifying: none"
    [ ! -e "$MERGE_LOG" ]
    # the remedy: out of the queue, then unstuck; the check has succeeded meanwhile
    _view rchecks="pass|$GBT|SUCCESS"
    _unstuck
    _next_run_merges "$PR_HEAD"
}

@test "#1097 R12: a forwarded head that is not green keeps its own stop and names the required checks" {
    _req "[\"$GBT\"]"
    devagent_state_set "$STATE" verified_by forward
    _view queue=true mergestate=BLOCKED rchecks="pending|$GBT"
    _run
    _stop_is 17 "head ${PR_HEAD:0:7} was recorded by forward and merges only on green CI (pending), but the PR is in a merge queue; remove it from the queue on the forge, then run /devagent:unstuck; required checks at ${PR_HEAD:0:7}: $GBT: pending; self-certifying: none"
    [ ! -e "$MERGE_LOG" ]
}

# ---- #1097: CI NOT CHECKED (rule 20) ------------------------------------------------

@test "#1097 other backend: an open PR with a required check is [!] CI NOT CHECKED under both merge_mr values" {
    _gitlab
    _req "[\"$GBT\", \"lint\"]"
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        _run                                    # the gitlab stub has no mr-checks: exit 2
        _stop_is 20 "$(_nc "gitlab has no mr-checks" "$GBT, lint")"
        _unstuck
    done
    [ "$(_calls mr-state)" -eq 2 ]
    [ "$(_calls mr-checks)" -eq 2 ]
    [ "$(_calls mr-view)" -eq 0 ]
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 local backend: CI NOT CHECKED; the script is never asked for mr-checks" {
    cp "$DEVAGENT_TMP/fake-code/github.sh" "$DEVAGENT_TMP/fake-code/local.sh"
    _set code_source.backend local
    _req "[\"$GBT\"]"
    _run
    _stop_is 20 "$(_nc "local code backend")"
    [ "$(_calls mr-state)" -eq 1 ]
    [ "$(_calls mr-checks)" -eq 0 ]
    [ "$(_calls mr-view)" -eq 0 ]
}

@test "#1097 custom backend (mr-state exits 78) with a required check: CI NOT CHECKED" {
    _custom
    _req "[\"$GBT\"]"
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        _run
        _stop_is 20 "$(_nc_mark "custom has no mr-state")"
        _unstuck
    done
    [ "$(_calls mr-state)" -eq 2 ]
    [ "$(_calls mr-checks)" -eq 0 ]
    _gitlab                                     # an unknown verb (exit 2) is the same stop
    STUB_MRSTATE_RC=2 run "$MM" "$TEST_PROJECT" </dev/null
    _stop_is 20 "$(_nc_mark "gitlab has no mr-state")"
}

# inv: green before and after.
@test "#1097 custom backend (mr-state exits 78) with no key or an empty list: today's [?] cannot read PR state" {
    _custom
    _run
    _wait_is read "cannot read PR state on custom; merge by hand, then mark this step [x] with /devagent:checklist-mark"
    _req '[]'
    _run
    _wait_is read "cannot read PR state on custom; merge by hand, then mark this step [x] with /devagent:checklist-mark"
    [ "$(_calls mr-state)" -eq 2 ]
    [ "$(_calls mr-checks)" -eq 0 ]
}

# inv: green before and after. No CI read unless the PR is open.
@test "#1097 other backend: merged, closed and draft are unchanged" {
    _gitlab
    _req "[\"$GBT\"]"
    STUB_MRSTATE=draft run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is 5 "draft PR"
    STUB_MRSTATE=closed run "$MM" "$TEST_PROJECT" </dev/null
    _stop_is 4 "PR closed unmerged. To close out an abandoned PR, run /devagent:unstuck, then mark this step [-] with /devagent:checklist-mark"
    _unstuck
    STUB_MRSTATE=MERGED run "$MM" "$TEST_PROJECT" </dev/null
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    _mrlog | grep -qxF "PR $URL merged (merge commit -)"
    [ "$(_calls mr-checks)" -eq 0 ]
    [ "$(_calls mr-view)" -eq 0 ]
}

@test "#1097 other backend with mr-checks: [?] names each required check" {
    _gitlab
    _req "[\"$GBT\", \"lint\", \"docs\"]"
    _checks "pass|ci" "pass|$GBT|SUCCESS" "pass|lint|SKIPPED"
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        _run
        _wait_is 8 "waiting for merge (merge step supports github only); required checks at ${PR_HEAD:0:7}: $GBT: success; lint: skipped; docs: missing; self-certifying: none"
    done
    [ "$(_calls mr-checks)" -eq 2 ]
    [ "$(_calls mr-view)" -eq 0 ]
    [ ! -e "$MERGE_LOG" ]
}

# inv: green before and after. Without the key nothing reads CI on another backend.
@test "#1097 other backend with mr-checks and no key: today's [?], no CI read" {
    _gitlab
    _checks "pass|$GBT|SKIPPED"
    _run
    _wait_is 8 "waiting for merge (merge step supports github only)"
    [[ "$output" != *"required checks"* ]]
    [ "$(_calls mr-checks)" -eq 0 ]
}

@test "#1097 other backend: a failed mr-checks read waits, no STUCK" {
    _gitlab
    _req "[\"$GBT\"]"
    _checks "pass|$GBT|SUCCESS"
    STUB_CHECKS_RC=1 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is read "could not read required checks on $URL: stub: mr-checks failed"
    STUB_CHECKS_SLEEP=10 DEVAGENT_CI_READ_SECS=1 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is read "could not read required checks on $URL: timed out after 1s"
    printf 'state\topen\n' > "$MC_OUT"          # no head line: not an mr-checks reply
    _run
    _wait_is read "could not read required checks on $URL: unrecognised mr-checks output"
    [ "$(_calls mr-checks)" -eq 3 ]
}

@test "#1097 a github backend without mr-view stops CI NOT CHECKED" {
    _req "[\"$GBT\"]"
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        for rc in 78 2; do
            STUB_VIEW_RC=$rc run "$MM" "$TEST_PROJECT" </dev/null
            _stop_is 20 "$(_nc_mark "github has no mr-view")"
            _unstuck
        done
    done
    [ ! -e "$MERGE_LOG" ]
}

# inv: green before and after. Only a missing verb is rule 20: a read that failed
# another way still waits, with a required check too.
@test "#1097 a github backend without mr-view and no key: today's read wait" {
    STUB_VIEW_RC=78 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is read "could not read PR $URL: github has no mr-view"
    _req "[\"$GBT\"]"
    STUB_VIEW_RC=1 run "$MM" "$TEST_PROJECT" </dev/null
    _wait_is read "could not read PR $URL: HTTP 502: bad gateway"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 remedy: merge by hand, unstuck; the next run is [x]; unstuck alone stops again" {
    _gitlab
    _req "[\"$GBT\"]"
    _run
    _stop_is 20 "$(_nc "gitlab has no mr-checks")"
    _preship                                    # operator-only: a passing preship leaves it
    assert_step "$CL" 20 '!' mergemr
    [ "$(_reason)" = "mergemr rule 20: $(_nc "gitlab has no mr-checks")" ]
    _unstuck
    _run                                        # unstuck alone: the PR is still open
    _stop_is 20 "$(_nc "gitlab has no mr-checks")"
    _unstuck
    STUB_MRSTATE=MERGED run "$MM" "$TEST_PROJECT" </dev/null    # merged by hand
    echo "status=$status output=$output" >&2
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ ! -e "$ISSUE_DIR/STUCK" ]
    _mrlog | grep -qxF "PR $URL merged (merge commit -)"
    [ "$(_transitions)" -eq 1 ]
}

@test "#1097 remedy where the PR cannot be read: merge by hand, unstuck, mark [x]; unstuck alone stops again" {
    _custom
    _req "[\"$GBT\"]"
    _run
    _stop_is 20 "$(_nc_mark "custom has no mr-state")"
    _unstuck
    _run                                        # merged by hand or not, no run can tell
    _stop_is 20 "$(_nc_mark "custom has no mr-state")"
    _unstuck
    _mark_x
    # a github backend without mr-view: the same remedy
    _set code_source.backend github
    mark_step "$CL" 20 ' '
    STUB_VIEW_RC=78 run "$MM" "$TEST_PROJECT" </dev/null
    _stop_is 20 "$(_nc_mark "github has no mr-view")"
    _unstuck
    _mark_x
}

