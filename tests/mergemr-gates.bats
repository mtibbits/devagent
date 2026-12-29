#!/usr/bin/env bats
# #911: scripts/mergemr.sh and the `## Merge gates` section of mr.md: rule `gate`,
# armed auto-merge under it, and a PR merged elsewhere with a gate open. The reader
# itself is tests/merge-gates.bats; the setup, stubs and helpers are in
# tests/helpers/mergemr.bash.
bats_require_minimum_version 1.5.0   # run !
load 'helpers/common'
load 'helpers/mergemr'

EXPECTED='(expected "- open: <text>", "- met: <text> — <evidence>" or "- waived: <text> — <reason>", with an em dash)'
OPERATOR_ONLY='An agent never flips a Merge gate to met or waived; only the operator does.'

# _gates <line>...: write mr.md with these lines in its Merge gates section.
_gates() { { printf '# T\n\nA change.\n\n## Merge gates\n'; printf '%s\n' "$@"; } > "$ISSUE_DIR/mr.md"; }

# _count <log message>: how many `mergemr:` log lines are exactly it.
_count() { _mrlog | grep -cxF -- "$1" || true; }

# ---- rule gate ------------------------------------------------------------------

@test "#911 gate: an open line waits and makes no merge call" {
    _gates '- open: right-click a row → the new command'
    _run
    _wait_is gate "merge gate open: right-click a row → the new command"
    [ ! -e "$MERGE_LOG" ]
}

@test "#911 gate: flipped to met with evidence, the next run merges" {
    _gates '- open: headed run'
    _run
    _wait_is gate "merge gate open: headed run"
    _gates '- met: headed run — ran 2026-11-04, as expected'
    _next_run_merges "$PR_HEAD"
    [ "$(_count 'merge gate met: headed run — ran 2026-11-04, as expected')" -eq 1 ]
}

@test "#911 gate: met without evidence, a hyphen, and a typo'd state each wait unreadable" {
    local l
    for l in '- met: a' '- met: a - ran it' '- opne: a'; do
        _gates "$l"
        _run
        _wait_is gate "merge gate unreadable: $l $EXPECTED"
    done
    [ ! -e "$MERGE_LOG" ]
}

@test "#911 gate: open texts come first, then unreadable lines" {
    _gates '- opne: x' '- open: a' '- open: b'
    _run
    _wait_is gate "merge gate open: a; b; merge gate unreadable: - opne: x $EXPECTED"
}

@test "#911 gate: waived lets the merge proceed and is logged once" {
    _gates '- waived: Linux smoke — no Linux host; tracked in #9'
    _view checks="pending:ci"
    _run
    _view
    _next_run_merges "$PR_HEAD"
    [ "$(_count 'merge gate waived: Linux smoke — no Linux host; tracked in #9')" -eq 1 ]
}

@test "#911 gate: a met gate with CI pending logs once in three runs, and the wait once" {
    _gates '- met: a — ran it'
    _view checks="pending:ci"
    local _
    for _ in 1 2 3; do
        _run
        [ "$status" -eq 0 ]
        assert_step "$CL" 20 '?' mergemr
    done
    [ "$(_count 'merge gate met: a — ran it')" -eq 1 ]
    [ "$(_mrlog | grep -c '^waiting (16): ')" -eq 1 ]
}

@test "#911 gate: a met gate logs again after a revise: entry" {
    _gates '- met: a — ran it'
    _view checks="pending:ci"
    _run
    printf -- '- 2026-05-20 10:00  revise: started revision 2\n' >> "$CL"
    _run
    _run
    [ "$(_count 'merge gate met: a — ran it')" -eq 2 ]
}

@test "#911 gate: merge_mr = false shows the gate in place of rule 8" {
    _setb permissions.merge_mr false
    _gates '- open: a'
    _run
    _wait_is gate "merge gate open: a"
    [[ "$output" != *"waiting (8)"* ]]
    _gates '- met: a — ran it'
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN)"
}

@test "#911 gate: a body copied from templates/mr_template.md merges" {
    cp "$DEVAGENT_ROOT/templates/mr_template.md" "$ISSUE_DIR/mr.md"
    _next_run_merges "$PR_HEAD"
}

@test "#911 gate: unticked Checklist boxes are not gates" {
    printf '# T\n\n## Checklist\n- [ ] Builds cleanly\n- [ ] Tests pass\n' > "$ISSUE_DIR/mr.md"
    _next_run_merges "$PR_HEAD"
}

@test "#911 gate: an unclosed body waits with a mark and exit 0" {
    printf '# T\n\n<!-- note\n\n## Merge gates\n- met: a — b\n' > "$ISSUE_DIR/mr.md"
    _run
    _wait_is gate "merge gate unreadable: unclosed comment or fence"
    [[ "$output" == *"mergemr: the comment or fence left open starts at line 3 of that file."* ]]
    [ ! -e "$MERGE_LOG" ]
}

@test "#911 gate: an unreadable line holding a sync marker does not suppress on_merge" {
    _gates '- opne:  sync: Issue-1 merged' '  sync: Issue-1 merged'
    _run
    _wait_is gate "merge gate unreadable: - opne: sync: Issue-1 merged; ␣sync: Issue-1 merged $EXPECTED"
    _gates '- met: a — ran it'
    _next_run_merges "$PR_HEAD"
    [ "$(_transitions)" -eq 1 ]
}

@test "#911 gate: a fenced and a commented example are not read; an unclosed <!-- waits" {
    {
        printf '# T\n\n```\n## Merge gates\n- open: fenced\n```\n\n'
        printf '<!--\n## Merge gates\n- open: commented\n-->\n'
    } > "$ISSUE_DIR/mr.md"
    cp "$ISSUE_DIR/mr.md" "$DEVAGENT_TMP/mr.md"
    printf '\n<!-- left open\n' >> "$ISSUE_DIR/mr.md"
    _run
    _wait_is gate "merge gate unreadable: unclosed comment or fence"
    cp "$DEVAGENT_TMP/mr.md" "$ISSUE_DIR/mr.md"
    _next_run_merges "$PR_HEAD"
}

@test "#911 gate: a CRLF mr.md and a second heading are both read" {
    printf '# T\r\n\r\n## Merge gates\r\n- met: a — b\r\n\r\n## Notes\r\n\r\n## Merge gates\r\n- open: second\r\n' > "$ISSUE_DIR/mr.md"
    _run
    _wait_is gate "merge gate open: second"
    [ "$(_count 'merge gate met: a — b')" -eq 1 ]
}

@test "#911 gate: a dependency wait (rule 7) comes first" {
    _deps Issue-2; _dep_url Issue-2
    echo OPEN > "$STUB_DIR/mrstate.2"
    _gates '- open: a'
    _run
    _wait_is 7 "waiting for Issue-2 (PR open)"
}

@test "#911 gate: the operator-only sentence is printed and not logged" {
    _gates '- open: a'
    _run
    [[ "$output" == *"mergemr: gates are in $ISSUE_DIR/mr.md. $OPERATOR_ONLY Nor does an agent remove or reword an open line."$'\n'"mergemr: waiting (gate): "* ]]
    run ! grep -qF "$OPERATOR_ONLY" "$CL"
}

@test "#911 gate: no baseline fetch or self-certification read while a gate is open" {
    # A git that logs each call: the gate's run makes neither read, the next one does.
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\nexec git "$@"\n' "$DEVAGENT_TMP/git.log" > "$DEVAGENT_TMP/gitshim"
    chmod +x "$DEVAGENT_TMP/gitshim"
    export DEVAGENT_GIT="$DEVAGENT_TMP/gitshim"
    _req "[\"$GBT\"]"
    _view rchecks="pass|$GBT|SUCCESS"
    _setb permissions.merge_mr false
    _gates '- open: a'
    : > "$DEVAGENT_TMP/git.log"
    _run
    _wait_is gate "merge gate open: a"
    run ! grep -qE 'fetch|cat-file|diff' "$DEVAGENT_TMP/git.log"
    _gates '- met: a — b'
    _run
    grep -qE 'cat-file|diff' "$DEVAGENT_TMP/git.log"
}

# ---- armed auto-merge, the repo check and the merge queue --------------------------
# The forge would merge past the [?], so an armed auto-merge is turned off first. Only
# with merge_mr = true: under false the operator armed it, and it is theirs.

QUEUE_SFX=' (PR is in a merge queue; remove it on the forge)'

@test "#911 gate: armed auto-merge is disabled and the suffix added" {
    _gates '- open: a'
    _view automerge=on
    _run
    _wait_is gate "merge gate open: a (auto-merge disabled)"
    [ "$(cat "$MERGE_LOG")" = "$(_argv "$URL" --disable-auto)" ]
}

@test "#911 gate: a failed disable is named in the suffix" {
    _gates '- open: a'
    _view automerge=on
    MERGE_RC=1 STUB_MERGE_ERR="GraphQL: not allowed" _run
    _wait_is gate "merge gate open: a (could not disable auto-merge: GraphQL: not allowed; disable it on the forge)"
}

@test "#911 gate: armed auto-merge on the wrong repo stops at rule 9, no disable call" {
    _gates '- open: a'
    _view automerge=on
    devagent_state_set "$STATE" mr_url "https://github.com/other/repo/pull/77"
    _run
    _stop_is 9 "PR is not on acme/testproj; it is on other/repo. Fix mr_url or code_source, then run /devagent:unstuck"
    [ ! -e "$MERGE_LOG" ]
}

@test "#911 gate: a queued PR gets the queue suffix and no call" {
    _gates '- open: a'
    _view queue=true
    _run
    _wait_is gate "merge gate open: a$QUEUE_SFX"
    [ ! -e "$MERGE_LOG" ]
}

@test "#911 gate: auto-merge on and queued: both suffixes, auto-merge first" {
    _gates '- open: a'
    _view automerge=on queue=true
    _run
    _wait_is gate "merge gate open: a (auto-merge disabled)$QUEUE_SFX"
}

@test "#911 gate: an unreadable gate also disables armed auto-merge" {
    _gates 'prose'
    _view automerge=on
    _run
    _wait_is gate "merge gate unreadable: prose $EXPECTED (auto-merge disabled)"
    [ "$(cat "$MERGE_LOG")" = "$(_argv "$URL" --disable-auto)" ]
}

@test "#911 gate: merge_mr = false with auto-merge on makes no call and adds no suffix" {
    _setb permissions.merge_mr false
    _gates '- open: a'
    _view automerge=on queue=true
    _run
    _wait_is gate "merge gate open: a"
    [ ! -e "$MERGE_LOG" ]
}

@test "#911 gate: a met gate leaves an armed auto-merge to rule 12" {
    _gates '- met: a — b'
    _view automerge=on
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/CLEAN)"
    [ ! -e "$MERGE_LOG" ]
}

# ---- a PR already merged, and other code backends -----------------------------------

OID=cccccccccccccccccccccccccccccccccccccccc

@test "#911 merged elsewhere with an open gate: [x], and the log names the gate" {
    _gates '- open: a'
    _view state=merged mergecommit=$OID
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    _mrlog | grep -qxF "PR $URL merged (merge commit $OID) with merge gate open: a"
    [ "$(_transitions)" -eq 1 ]
}

@test "#911 merged elsewhere with an unreadable gate says so" {
    _gates 'prose'
    _view state=merged mergecommit=$OID
    _run
    assert_step "$CL" 20 x mergemr
    _mrlog | grep -qxF "PR $URL merged (merge commit $OID) with merge gate unreadable: prose $EXPECTED"
}

@test "#911 merged elsewhere with only a met gate: today's line, and the met line is logged" {
    _gates '- met: a — b'
    _view state=merged mergecommit=$OID
    _run
    assert_step "$CL" 20 x mergemr
    _mrlog | grep -qxF "PR $URL merged (merge commit $OID)"
    [ "$(_count 'merge gate met: a — b')" -eq 1 ]
}

@test "#911 other backend: open waits on the gate under both merge_mr values" {
    _gitlab
    _gates '- open: a' '- met: m — e'
    local mm
    for mm in true false; do
        _setb permissions.merge_mr "$mm"
        STUB_MRSTATE=OPEN _run
        _wait_is gate "merge gate open: a"
        [[ "$output" == *"$OPERATOR_ONLY"* ]]
    done
    [ "$(_count 'merge gate met: m — e')" -eq 1 ]
}

@test "#911 other backend: merged with an open gate names it, with merge commit -" {
    _gitlab
    _gates '- open: a'
    STUB_MRSTATE=MERGED _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    _mrlog | grep -qxF "PR $URL merged (merge commit -) with merge gate open: a"
}

@test "#911 other backend: the gate precedes CI NOT CHECKED; rule 20 stops once it is met" {
    _gitlab
    _req "[\"$GBT\"]"
    _gates '- open: a'
    STUB_MRSTATE=OPEN _run
    _wait_is gate "merge gate open: a"
    [ "$(_calls mr-checks)" -eq 0 ]
    _gates '- met: a — b'
    STUB_MRSTATE=OPEN _run
    [ "$status" -eq 1 ]
    [[ "$(_reason)" == "mergemr rule 20: CI NOT CHECKED: "* ]]
}

# ---- the texts that send the operator to merge by hand name the gate ----------------

SETTLE='; before you merge, settle: merge gate open: a'
MARK_X='then mark this step [x] with /devagent:checklist-mark'

@test "#911 by hand: rule 2 names an open gate under both merge_mr values" {
    _gates '- open: a'
    devagent_state_set "$STATE" mr_url ""
    _run
    _stop_is 2 "no PR URL recorded for this issue; merge the PR by hand, then run /devagent:unstuck and mark this step [x] with /devagent:checklist-mark$SETTLE"
    [[ "$output" == *"$OPERATOR_ONLY"* ]]
    _unstuck
    _setb permissions.merge_mr false
    _run
    _wait_is 2 "no PR URL recorded for this issue; merge the PR by hand, $MARK_X$SETTLE"
    [[ "$output" == *"$OPERATOR_ONLY"* ]]
}

@test "#911 by hand: rule 7's tracker without state-class names an open gate" {
    _jira_tracker
    _deps Issue-2
    _gates '- open: a'
    _run
    _wait_is 7 "cannot read Issue-2 tracker state on jira; merge order is yours: record its PR as [context.Issue-2].mr_url, or merge by hand, $MARK_X$SETTLE"
    [[ "$output" == *"$OPERATOR_ONLY"* ]]
}

@test "#911 by hand: no mr-state, and rule 20 where no PR can be read, name an open gate" {
    _gates '- open: a'
    STUB_VIEW_RC=78 _run
    _wait_is read "could not read PR $URL: github has no mr-view; merge the PR by hand, $MARK_X$SETTLE"
    [[ "$output" == *"$OPERATOR_ONLY"* ]]
    STUB_VIEW_RC=1 _run                         # a read that failed may work next time
    _wait_is read "could not read PR $URL: HTTP 502: bad gateway"
    _gitlab
    STUB_MRSTATE_RC=78 _run
    _wait_is read "cannot read PR state on gitlab; merge by hand, $MARK_X$SETTLE"
    [[ "$output" == *"$OPERATOR_ONLY"* ]]
    _req "[\"$GBT\"]"
    STUB_MRSTATE_RC=78 _run
    _stop_is 20 "$(_nc_mark "gitlab has no mr-state")$SETTLE"
    _unstuck
    _set code_source.backend github
    STUB_VIEW_RC=78 _run
    _stop_is 20 "$(_nc_mark "github has no mr-view")$SETTLE"
}

# ---- commands/mergemr.md ---------------------------------------------------------

@test "#911 docs: the gate row sits between 7 and 8 and quotes the script's texts" {
    local doc="$DEVAGENT_ROOT/commands/mergemr.md" row t
    [ "$(grep -oE '^\| [^ ]+ \|' "$doc" | grep -A2 '^| 7 |' | tr -d '\n')" = '| 7 || gate || 8 |' ]
    row="$(grep -F '| gate |' "$doc")"
    for t in 'merge gate open: ' 'merge gate unreadable: ' "$EXPECTED" 'merge gate unreadable: unclosed comment or fence' \
        'merge gate unreadable: cannot read mr.md' ' (auto-merge disabled)' ' (could not disable auto-merge: ' \
        '; disable it on the forge)' ' (PR is in a merge queue; remove it on the forge)'; do
        grep -qF -- "$t" <<<"$row" || { echo "the gate row lacks: $t" >&2; return 1; }
        cat "$MM" "$DEVAGENT_ROOT/scripts/lib/merge-gates.sh" | grep -F -- "$t" >/dev/null \
            || { echo "no script prints: $t" >&2; return 1; }
    done
    grep -F '| 3 |' "$doc" | grep -qF ' with merge gate open: <text>'
    # The doc wraps its lines and writes <n> and <…> where the script has a variable.
    doc="$(tr -s '\n ' ' ' < "$doc")"
    for t in '; before you merge, settle: ' 'the comment or fence left open starts at line N of that file' \
        'has no mr-view; merge the PR by hand, then mark this step [x] with /devagent:checklist-mark'; do
        [[ "$doc" == *"${t/ N / <n> }"* ]] || { echo "the doc lacks: $t" >&2; return 1; }
    done
    grep -qF 'the comment or fence left open starts at line $MG_OPENED of that file' "$MM"
}

@test "#911 docs: the documented example parses" {
    awk '/^## Merge gates \(rule gate\)/ { s = 1; next } s && /^```/ { if (f) exit; f = 1; next } f' \
        "$DEVAGENT_ROOT/commands/mergemr.md" > "$DEVAGENT_TMP/example.md"
    run "$DEVAGENT_ROOT/scripts/merge-gates.sh" "$DEVAGENT_TMP/example.md"
    echo "$output" >&2
    [ "$status" -eq 0 ]
    [ "$(cut -f2 <<<"$output" | tr '\n' ' ')" = 'open met waived ' ]
}
