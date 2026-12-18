#!/usr/bin/env bats
# #937: scripts/estimate-source.sh, the keyed estimate source reader, through
# its wrapper: project resolution and the quarantine answer.
bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'helpers/common'

setup() {
    devagent_test_setup
    ES="$DEVAGENT_ROOT/scripts/estimate-source.sh"
    FIX="$DEVAGENT_ROOT/tests/fixtures/estimate-source"
}
teardown() { devagent_test_teardown; }

@test "estimate-source answers quarantined for a marked issue dir" {
    cp "$FIX/plan-est.md" "$DEVDOC_DIR/Issue-1/imPlan.md"
    printf 'devagent-quarantine 1\n' > "$DEVDOC_DIR/Issue-1/QUARANTINE"
    run --separate-stderr bash "$ES" --issue-dir "$DEVDOC_DIR/Issue-1" est
    [ "$status" -eq 1 ]
    [[ "$output" == *'"status": "unevaluated"'* ]]
    [[ "$output" == *'"source": null'* ]]
    [[ "$output" == *'"class": "quarantined"'* ]]
    [[ "$output" != *'4-6h'* ]]
}

@test "estimate-source --project reads the plan value" {
    cp "$FIX/plan-est.md" "$DEVDOC_DIR/Issue-1/imPlan.md"
    run --separate-stderr bash "$ES" --project "$TEST_PROJECT" Issue-1 est
    [ "$status" -eq 0 ]
    [[ "$output" == *'"source": "plan"'* ]]
    [[ "$output" == *'"raw": "4-6h"'* ]]
    [ -z "$stderr" ]
}

@test "estimate-source usage errors exit 2" {
    run --separate-stderr bash "$ES" --project "$TEST_PROJECT" Issue-1 foo
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    run --separate-stderr bash "$ES" --project "$TEST_PROJECT" Issue-99 est
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    run --separate-stderr bash "$ES" est
    [ "$status" -eq 2 ]
}

@test "estimate-source exits 3 when the devdoc does not resolve" {
    run --separate-stderr bash "$ES" --project no-such-project Issue-1 est
    [ "$status" -eq 3 ]
    [ -z "$output" ]
}
