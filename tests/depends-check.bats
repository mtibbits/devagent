#!/usr/bin/env bats
# tests/depends-check.bats — #1092: depends_decide (lib/depends.sh), the one decision on
# whether an issue's dependencies are satisfied, and its two callers: rule 7 of the merge
# step and `depends.sh check`. The merge step's own rule-7 tests stay in
# mergemr-rules.bats and mergemr-gates.bats; the fixture and stubs are theirs.

load 'helpers/common'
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
    [[ "$output" == *$'\n'"noclass="$'\n'* ]]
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
        [[ "$me" != *"$w"* ]]
    done
    [[ "$me" != *_deps_check* ]]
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
