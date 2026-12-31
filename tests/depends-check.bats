#!/usr/bin/env bats
# tests/depends-check.bats — #1092: depends_decide (lib/depends.sh), the one decision on
# whether an issue's dependencies are satisfied, and two of its three callers: rule 7 of
# the merge step and `depends.sh check`. The third, ship's preflight (#828), is tested in
# lib_depends.bats and ship.bats. The merge step's own rule-7 tests stay in
# mergemr-rules.bats and mergemr-gates.bats; the fixture and stubs are theirs.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'helpers/common'
# shellcheck disable=SC2034  # trust-fixture reads it, before setup sets DEVAGENT_ROOT
PLUGIN_ROOT="${BATS_TEST_DIRNAME%/tests}"
load 'lib/trust-fixture'
load 'helpers/mergemr'

# _decide [<mode>] [<issue>...]: run depends_decide once per issue (default Issue-1) under
# errexit, with the libraries depends.sh has loaded, and print the globals the last call
# left.
_decide() {
    local mode="${1:-}"; [ $# -eq 0 ] || shift
    cat > "$DEVAGENT_TMP/decide.sh" <<'EOF2'
set -euo pipefail
for l in depends state active quarantine ci; do . "$DEVAGENT_ROOT/scripts/lib/$l.sh"; done
mode="$1"; shift
for issue in "$@"; do depends_decide "$TEST_PROJECT" "$issue" ${mode:+"$mode"}; done
echo "order=${DEPS_ORDER[*]-}"
for d in "${DEPS_ORDER[@]+"${DEPS_ORDER[@]}"}"; do echo "$d=${DEPS_STATUS[$d]-unset}|${DEPS_REASON[$d]-unset}"; done
echo "stop=$DEPS_STOP"
echo "noclass=$DEPS_NO_CLASS"
echo "sizes=${#DEPS_STATUS[@]} ${#DEPS_REASON[@]}"
EOF2
    [ $# -gt 0 ] || set -- Issue-1
    run bash "$DEVAGENT_TMP/decide.sh" "$mode" "$@" </dev/null
    echo "status=$status output=$output" >&2
}

# ---- depends_decide --------------------------------------------------------------

_mixed() {   # Issue-2's PR read fails, Issue-3's PR is merged, Issue-4 is open
    _deps Issue-2 Issue-3 Issue-4; _dep_url Issue-2; _dep_url Issue-3
    echo 1 > "$STUB_DIR/mrstate.2.rc"
    echo MERGED > "$STUB_DIR/mrstate.3"
    printf 'open\t-\n' > "$STUB_DIR/sc.4"
}

@test "#1092 depends_decide: without a mode every dependency gets a status past a failed read" {
    _mixed
    _decide
    [ "$status" -eq 0 ]
    [ "$output" = "order=Issue-2 Issue-3 Issue-4
Issue-2=unknown|could not read Issue-2 PR state: stub: mr-state failed
Issue-3=satisfied|
Issue-4=waiting|open, no PR
stop=could not read Issue-2 PR state: stub: mr-state failed
noclass=
sizes=3 3" ]
}

@test "#1092 depends_decide: first-unknown returns after the first failed read" {
    _mixed
    _decide first-unknown
    [ "$status" -eq 0 ]
    [[ "$output" == *"Issue-3=unset|unset"* ]]
    [[ "$output" == *"stop=could not read Issue-2 PR state: stub: mr-state failed"* ]]
    [ "$(_calls mr-state)" -eq 1 ]
    [ "$(_calls issue-mrs)" -eq 0 ]
    devagent_refute_logged "state-class"
}

@test "#1092 depends_decide: DEPS_NO_CLASS is set only when the first unknown is a missing verb" {
    _jira_tracker
    _deps Issue-2 Issue-3
    _decide first-unknown
    [[ "$output" == *"stop=cannot read Issue-2 tracker state on jira"$'\n'"noclass=Issue-2"* ]]
    export STUB_JIRA_SC_RC=78
    _decide first-unknown
    [[ "$output" == *"stop=cannot read Issue-2 tracker state on jira"$'\n'"noclass=Issue-2"* ]]
    # an earlier dependency's PR read fails: that is the first unknown, in either mode
    _dep_url Issue-3
    echo 1 > "$STUB_DIR/mrstate.3.rc"
    _decide first-unknown
    [[ "$output" == *"stop=could not read Issue-3 PR state: stub: mr-state failed"$'\n'"noclass="$'\n'* ]]
    _decide
    [[ "$output" == *"Issue-2=unknown|cannot read Issue-2 tracker state on jira"* ]]
    [[ "$output" == *"stop=could not read Issue-3 PR state: stub: mr-state failed"$'\n'"noclass="$'\n'* ]]
}

@test "#1092 depends_decide: an invalid id is unknown and reaches no backend" {
    _deps Issue.2 Issue-3
    echo merged > "$STUB_DIR/im.3"
    _decide first-unknown
    [[ "$output" == *"stop=could not read Issue.2 PR state: not a valid issue id"* ]]
    [ ! -s "$STUB_DIR/calls" ]
    _decide
    [[ "$output" == *"Issue.2=unknown|could not read Issue.2 PR state: not a valid issue id"* ]]
    [[ "$output" == *"Issue-3=satisfied|"* ]]
    devagent_refute_logged "state-class"
}

@test "#1092 depends_decide: a mode word it does not know is refused" {
    _deps Issue-2
    _decide first-unknwon
    [ "$status" -eq 1 ]
    [[ "$output" == *"depends_decide: unknown mode 'first-unknwon'"* ]]
}

@test "#1092 depends_decide: an unparseable state file makes each dependency unknown" {
    _deps Issue-2 Issue-3; _dep_url Issue-2
    printf 'done\t-\n' > "$STUB_DIR/sc.2"
    printf 'done\t-\n' > "$STUB_DIR/sc.3"
    echo merged > "$STUB_DIR/im.3"
    printf '\n[broken\n' >> "$STATE"
    _decide
    [ "$status" -eq 0 ]
    [[ "$output" == *"Issue-2=unknown|could not read Issue-2 PR state: the state file cannot be read"* ]]
    [[ "$output" == *"Issue-3=unknown|could not read Issue-3 PR state: the state file cannot be read"* ]]
    _decide first-unknown
    [[ "$output" == *"stop=could not read Issue-2 PR state: the state file cannot be read"* ]]
    [ ! -s "$STUB_DIR/calls" ]
    devagent_refute_logged "state-class"
}

@test "#1092 depends_decide: a second call starts clean" {
    _mixed
    _decide "" Issue-1 Issue-9
    [ "$status" -eq 0 ]
    [ "$output" = "order=
stop=
noclass=
sizes=0 0" ]
}

# ---- the merge step as a caller --------------------------------------------------

# _code <file>: its lines that are no comment.
_code() { grep -vE '^[[:space:]]*#' "$DEVAGENT_ROOT/$1"; }

@test "#1092 mergemr.sh holds no rule-7 decision" {
    local lib me w
    lib="$(_code scripts/lib/depends.sh)" me="$(_code scripts/mergemr.sh)"
    for w in issue-mrs state-class; do
        [[ "$lib" == *" $w "* ]]           # control: the words are where the decision is
        [[ "$me" != *" $w "* ]]
    done
    [ "$(grep -c 'depends_decide' <<<"$me")" -eq 1 ]
}

# Unreachable while depends_decide keeps its contract, so the state is forced through a
# copy of the plugin whose decision leaves a dependency with no status.
@test "#1092 deps: a dependency with no status never reaches the merge call (forced state)" {
    local root="$DEVAGENT_TMP/root"
    mkdir -p "$root"
    cp -R "$DEVAGENT_ROOT/scripts" "$root/scripts"
    printf '%s\n' 'depends_decide() { declare -gA DEPS_STATUS=() DEPS_REASON=(); DEPS_ORDER=(Issue-2) DEPS_STOP="" DEPS_NO_CLASS=""; }' \
        >> "$root/scripts/lib/depends.sh"
    DEVAGENT_ROOT="$root" run "$root/scripts/mergemr.sh" "$TEST_PROJECT" </dev/null
    _wait_is 7 "waiting for Issue-2 (undecided)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1092 deps: mergemr waits on an invalid id instead of ending without a word" {
    _deps Issue.2
    _run
    _wait_is 7 "could not read Issue.2 PR state: not a valid issue id"
    [ ! -e "$MERGE_LOG" ]
    devagent_refute_logged "state-class"
}

# ---- depends.sh check ------------------------------------------------------------

# _check [<arg>...]: run the verb (default: Issue-1), stdout and stderr apart.
_check() {
    [ $# -gt 0 ] || set -- Issue-1
    run --separate-stderr "$DEVAGENT_ROOT/scripts/depends.sh" --project "$TEST_PROJECT" check "$@" </dev/null
    echo "status=$status output=$output stderr=$stderr" >&2
}
_no_reads() { [ ! -s "$STUB_DIR/calls" ] && [ ! -s "$DEVAGENT_STUB_LOG" ]; }
T=$'\t'

@test "#1092 check: every status word, reason text and column" {
    local n
    _deps Issue-{2..16}
    for n in 2 3 4 5 6 7; do _dep_url "Issue-$n"; done
    echo MERGED > "$STUB_DIR/mrstate.2"
    echo OPEN > "$STUB_DIR/mrstate.3"
    echo draft > "$STUB_DIR/mrstate.4"
    echo CLOSED > "$STUB_DIR/mrstate.5"
    echo 1 > "$STUB_DIR/mrstate.6.rc"
    echo odd > "$STUB_DIR/mrstate.7"
    echo merged > "$STUB_DIR/im.8"
    echo open > "$STUB_DIR/im.9"
    printf 'done\tcompleted\n' > "$STUB_DIR/sc.10"
    printf 'open\t-\n' > "$STUB_DIR/sc.11"
    printf 'in_progress\t-\n' > "$STUB_DIR/sc.12"
    printf 'not_planned\tnot\tplanned\r\n' > "$STUB_DIR/sc.13"
    printf 'duplicate\t-\n' > "$STUB_DIR/sc.14"
    : > "$STUB_DIR/sc.16"                                    # 15 has no file: a failed read
    _check
    [ "$status" -eq 3 ]
    [ "$output" = "Issue-2${T}satisfied${T}
Issue-3${T}waiting${T}PR open
Issue-4${T}waiting${T}PR open
Issue-5${T}waiting${T}PR closed unmerged
Issue-6${T}unknown${T}could not read Issue-6 PR state: stub: mr-state failed
Issue-7${T}unknown${T}could not read Issue-7 PR state: unrecognised mr-state output 'odd'
Issue-8${T}satisfied${T}
Issue-9${T}waiting${T}PR open
Issue-10${T}satisfied${T}
Issue-11${T}waiting${T}open, no PR
Issue-12${T}waiting${T}open, no PR
Issue-13${T}waiting${T}closed: not planned
Issue-14${T}waiting${T}closed: duplicate
Issue-15${T}unknown${T}could not read Issue-15 tracker state: stub: no tracker state for #15
Issue-16${T}unknown${T}could not read Issue-16 tracker state: unrecognised state-class output" ]
    [ -z "$stderr" ]
}

@test "#1092 check: a failed issue-mrs batch marks its dependencies unknown and no other" {
    _deps Issue-2 Issue-3 Issue-4; _dep_url Issue-2
    echo MERGED > "$STUB_DIR/mrstate.2"
    export STUB_IM_RC=1
    _check
    [ "$status" -eq 3 ]
    [ "$output" = "Issue-2${T}satisfied${T}
Issue-3${T}unknown${T}could not read Issue-3, Issue-4 linked PRs: stub: issue-mrs failed
Issue-4${T}unknown${T}could not read Issue-3, Issue-4 linked PRs: stub: issue-mrs failed" ]
    devagent_refute_logged "state-class"
}

@test "#1092 check: no issue tracker configured" {
    _set issue_source.repo ""
    _deps Issue-2
    _check
    [ "$status" -eq 3 ]
    [ "$output" = "Issue-2${T}unknown${T}could not read Issue-2 tracker state: no issue tracker configured" ]
}

@test "#1092 check: a tracker without state-class is unknown, with no advice about a step" {
    local rc
    _jira_tracker
    _deps Issue-2
    for rc in 2 78; do
        export STUB_JIRA_SC_RC="$rc"
        _check
        [ "$status" -eq 3 ]
        [ "$output" = "Issue-2${T}unknown${T}cannot read Issue-2 tracker state on jira" ]
    done
}

@test "#1092 check: exit 0 only when every row is satisfied, or there are none" {
    _deps Issue-2 Issue-3; _dep_url Issue-2
    echo MERGED > "$STUB_DIR/mrstate.2"
    echo merged > "$STUB_DIR/im.3"
    _check
    [ "$status" -eq 0 ]
    [ "$output" = "Issue-2${T}satisfied${T}
Issue-3${T}satisfied${T}" ]
    echo open > "$STUB_DIR/im.3"
    _check
    [ "$status" -eq 3 ]
    : > "$STUB_DIR/calls"
    _check Issue-9
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ -z "$stderr" ]
    _no_reads
    rm "$HOME/.claude/devagent/state/$TEST_PROJECT.depends.toml"
    _check
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "#1092 check: usage errors exit 2 and read nothing" {
    local a
    _deps Issue-2; _dep_url Issue-2
    for a in "" "Isue-5" "Issue-1 x" "Issue-1 --fork" "--origin" "1 --origin x" "1 x" "-- Issue-1"; do
        # shellcheck disable=SC2086  # word-split each case on purpose
        run --separate-stderr "$DEVAGENT_ROOT/scripts/depends.sh" --project "$TEST_PROJECT" check $a </dev/null
        echo "[$a] status=$status output=$output" >&2
        [ "$status" -eq 2 ]
        [ -z "$output" ]
        [[ "$stderr" == *"check <issue>"* ]]
    done
    _no_reads
}

@test "#1092 check: an unknown project or an unreadable depends file exits 1" {
    run --separate-stderr "$DEVAGENT_ROOT/scripts/depends.sh" --project nosuch check Issue-1 </dev/null
    echo "status=$status stderr=$stderr" >&2
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"unknown project 'nosuch'"* ]]
    # a directory in the file's place: no permission bit, so it holds for root too
    mkdir "$HOME/.claude/devagent/state/$TEST_PROJECT.depends.toml"
    _check
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"cannot read"*"$TEST_PROJECT.depends.toml"* ]]
}

@test "#1092 check: a dependency file it cannot parse exits 1, never 0 with no rows" {
    local f="$HOME/.claude/devagent/state/$TEST_PROJECT.depends.toml" body
    for body in '[Issue-1]\r\ndepends_on = ["Issue-2"]\r\n' \
                '[Issue-1]\ndepends_on = [\n  "Issue-2",\n]\n' \
                '["Issue-1"]\ndepends_on = ["Issue-2"]\n' \
                '[[Issue-1]]\ndepends_on = ["Issue-2"]\n' \
                '[Issue-1]\ndepends_on = "Issue-2"\n' \
                'not a dependency file\n'; do
        # shellcheck disable=SC2059  # the body is the format
        printf "$body" > "$f"
        _check
        [ "$status" -eq 1 ]
        [ -z "$output" ]
        [[ "$stderr" == *"cannot read"*"$f"* ]]
    done
    _no_reads
    # control: a table with no depends_on is an issue with no dependencies
    printf '[Issue-1]\n[Issue-7]\ndepends_on = ["Issue-8"]\n' > "$f"
    _check
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    # control: another issue's hand-written one-line table, comments and spacing are read
    printf '# by hand\n[Issue-7]\ndepends_on = [ "Issue-8" ]\n\n[Issue-1]\ndepends_on = [ "Issue-2",  "Issue-3" ]\n' > "$f"
    echo merged > "$STUB_DIR/im.2"; echo merged > "$STUB_DIR/im.3"
    _check
    [ "$status" -eq 0 ]
    [ "$output" = "Issue-2${T}satisfied${T}
Issue-3${T}satisfied${T}" ]
}

@test "#1092 check: a file another table breaks is reported as that, not as this issue's table" {
    local f="$HOME/.claude/devagent/state/$TEST_PROJECT.depends.toml"
    printf '[Issue-1]\ndepends_on = ["Issue-2"]\n[https://github.com/o/r/issues/5]\ndepends_on = ["Issue-3"]\n' > "$f"
    _check
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [[ "$stderr" == *"cannot read $f: "*"line 3"* ]]
    [[ "$stderr" != *"on one line under"* ]]
    # control: a table of the issue's own in another form names that form
    printf '[Issue-1]\ndepends_on = [\n  "Issue-2",\n]\n' > "$f"
    _check
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"on one line under [Issue-1]"* ]]
    _no_reads
}

@test "#1092 check: an unparseable state file never satisfies" {
    _deps Issue-2; _dep_url Issue-2
    echo merged > "$STUB_DIR/im.2"
    printf 'done\t-\n' > "$STUB_DIR/sc.2"
    printf '\n[broken\n' >> "$STATE"
    _check
    [ "$status" -eq 3 ]
    [ "$output" = "Issue-2${T}unknown${T}could not read Issue-2 PR state: the state file cannot be read" ]
}

# _tree: every path under $HOME and the devdoc, with each file's bytes.
_tree() {
    find "$HOME" "$DEVDOC_DIR" \( -type d -print \) -o \( -type f -exec sha256sum {} + \) | LC_ALL=C sort
}

@test "#1092 check: writes nothing, and asks the tracker only to read" {
    unset DEVAGENT_UNATTENDED      # an unattended session leaves the watchdog's mark (#932)
    _deps Issue-2 Issue-3 Issue-4; _dep_url Issue-2
    echo OPEN > "$STUB_DIR/mrstate.2"
    echo merged > "$STUB_DIR/im.3"
    printf 'open\t-\n' > "$STUB_DIR/sc.4"
    local before; before="$(_tree)"
    for f in "$TEST_PROJECT.depends.toml" "$TEST_PROJECT.toml" checklist.md; do
        [[ "$before" == *"/$f"* ]]                # the three files the issue names are in it
    done
    _check
    [ "$status" -eq 3 ]
    diff <(echo "$before") <(_tree)
    [ "$(sort -u "$STUB_DIR/calls" | xargs)" = "issue-mrs mr-state" ]
    [ "$(cat "$DEVAGENT_STUB_LOG")" = "issue/github state-class acme/testproj 4" ]
}

# _refusing_policy: the project is in trust scope and may not write its tracker, which
# the trust check refuses (9).
_refusing_policy() {
    _setb permissions.transition_issue false
    trust_fixture_policy "$HOME/.config/devagent/trust" \
        'scopes = ["github:github.com/acme/testproj"]' 'worker_identities = ["github:1001"]'
}

@test "#1092 check: a refusing trust policy exits 9 before any read; record and list are not checked" {
    _deps Issue-2; _dep_url Issue-2
    echo MERGED > "$STUB_DIR/mrstate.2"
    _check                                         # control: without the policy it reads
    [ "$status" -eq 0 ]
    [ "$(_calls mr-state)" -eq 1 ]
    : > "$STUB_DIR/calls"; : > "$DEVAGENT_STUB_LOG"
    _refusing_policy
    _check
    [ "$status" -eq 9 ]
    [ -z "$output" ]
    _no_reads
    run "$DEVAGENT_ROOT/scripts/depends.sh" --project "$TEST_PROJECT" list
    [ "$status" -eq 0 ]
    run "$DEVAGENT_ROOT/scripts/depends.sh" --project "$TEST_PROJECT" Issue-1 on Issue-3
    [ "$status" -eq 0 ]
}

@test "#1092 check: a flag after a full id is refused before the trust check" {
    _refusing_policy
    _check Issue-1 --fork
    [ "$status" -eq 2 ]
    _no_reads
}

@test "#1092 check: a non-GitHub code backend decides nothing and names itself" {
    local be
    _deps Issue-2 Issue-3; _dep_url Issue-2
    echo MERGED > "$STUB_DIR/mrstate.2"
    for be in gitlab local ""; do
        _set code_source.backend "$be"
        _check
        [ "$status" -eq 3 ]
        [ "$output" = "Issue-2${T}unknown${T}dependencies are not decided on the ${be:-(none)} code backend
Issue-3${T}unknown${T}dependencies are not decided on the ${be:-(none)} code backend" ]
    done
    _no_reads
}

@test "#1092 check: each read is bounded, one after another" {
    _deps Issue-2 Issue-3; _dep_url Issue-2; _dep_url Issue-3
    export STUB_MRSTATE_SLEEP=10 DEVAGENT_MERGEMR_READ_SECS=1
    _check
    [ "$status" -eq 3 ]
    [ "$output" = "Issue-2${T}unknown${T}could not read Issue-2 PR state: timed out after 1s
Issue-3${T}unknown${T}could not read Issue-3 PR state: timed out after 1s" ]
}
