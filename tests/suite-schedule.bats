#!/usr/bin/env bats
# #1265 suite_schedule: the shared presence predicate (scripts/lib/suite-presence.sh)
# and the read-only helper scripts/suite-schedule.sh <project> <Issue-N>.
load 'helpers/common'

setup() {
    devagent_test_setup
}
teardown() { devagent_test_teardown; }

# Probe <dir> in a subshell and print "<has_bats>/<has_pytest>".
_probe() {
    ( cd "$1" && . "$DEVAGENT_ROOT/scripts/lib/suite-presence.sh" \
        && suite_presence_probe && printf '%s/%s\n' "$SUITE_HAS_BATS" "$SUITE_HAS_PYTEST" )
}

@test "#1265 presence: bats only" {
    d="$DEVAGENT_TMP/p-bats"; mkdir -p "$d/tests"; : > "$d/tests/a.bats"
    run _probe "$d"
    [ "$status" -eq 0 ]
    [ "$output" = "true/false" ]
}

@test "#1265 presence: nested pytest only" {
    d="$DEVAGENT_TMP/p-py"; mkdir -p "$d/tests/unit"; : > "$d/tests/unit/test_x.py"
    run _probe "$d"
    [ "$status" -eq 0 ]
    [ "$output" = "false/true" ]
}

@test "#1265 presence: none" {
    d="$DEVAGENT_TMP/p-empty"; mkdir -p "$d/tests"
    run _probe "$d"
    [ "$status" -eq 0 ]
    [ "$output" = "false/false" ]
    d2="$DEVAGENT_TMP/p-missing"; mkdir -p "$d2"
    run _probe "$d2"
    [ "$status" -eq 0 ]
    [ "$output" = "false/false" ]
}

@test "#1265 presence: one home" {
    local f
    for f in scripts/run-suite.sh; do
        grep -q 'suite_presence_probe' "$DEVAGENT_ROOT/$f"
        [ "$(grep -cF 'compgen -G "tests/*.bats"' "$DEVAGENT_ROOT/$f" || true)" -eq 0 ]
        [ "$(grep -cF -- "-name 'test_*.py'" "$DEVAGENT_ROOT/$f" || true)" -eq 0 ]
    done
    # The lib holds both predicates.
    grep -qF 'compgen -G "tests/*.bats"' "$DEVAGENT_ROOT/scripts/lib/suite-presence.sh"
    grep -qF -- "-name 'test_*.py'" "$DEVAGENT_ROOT/scripts/lib/suite-presence.sh"
}
