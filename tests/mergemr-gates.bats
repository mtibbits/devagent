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
    [[ "$output" == *"mergemr: gates are in $ISSUE_DIR/mr.md. $OPERATOR_ONLY"$'\n'"mergemr: waiting (gate): "* ]]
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
