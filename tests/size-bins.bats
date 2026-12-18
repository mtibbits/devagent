#!/usr/bin/env bats
# #937: scripts/size-bins.sh, the first-match line-bin classifier and its
# override file <devdoc>/size-bins.toml, through the wrapper's selectors.
bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'helpers/common'

setup() {
    devagent_test_setup
    SB="$DEVAGENT_ROOT/scripts/size-bins.sh"
    FIX="$DEVAGENT_ROOT/tests/fixtures/size-bins"
    LISTING="$DEVAGENT_TMP/listing.txt"
    printf '%s\n' '400 commands/a.md' '400 skills/x/SKILL.md' '400 templates/t.md' > "$LISTING"
}
teardown() { devagent_test_teardown; }

@test "size-bins total: 1,200 devagent lines are production with the override, docs without" {
    run --separate-stderr bash "$SB" total --project "$TEST_PROJECT" "$LISTING"
    [ "$status" -eq 0 ]
    [ "$output" = "prod: 0, tests: 0, docs: 1200, other: 0" ]
    cp "$FIX/devagent.toml" "$DEVDOC_DIR/size-bins.toml"
    run --separate-stderr bash "$SB" total --project "$TEST_PROJECT" "$LISTING"
    [ "$status" -eq 0 ]
    [ "$output" = "prod: 1200, tests: 0, docs: 0, other: 0" ]
    [ -z "$stderr" ]
}

@test "size-bins total output reads back through plan-estimate --size-check" {
    cp "$FIX/devagent.toml" "$DEVDOC_DIR/size-bins.toml"
    run --separate-stderr bash "$SB" total --project "$TEST_PROJECT" "$LISTING"
    [ "$status" -eq 0 ]
    plan="$DEVAGENT_TMP/imPlan.md"
    printf '%s\n' '# Issue-1' '' '### Size estimate' "- Estimate (scope): {est: 3-5h, tok: ?, $output}" > "$plan"
    run --separate-stderr bash "$DEVAGENT_ROOT/scripts/plan-estimate.sh" --size-check "$plan"
    [ "$status" -eq 0 ]
    [ "$output" = "size: prod:1200 tests:0 docs:0 other:0 hours:4" ]
}

@test "size-bins refuses a malformed override for classify, total and check (exit 3)" {
    cp "$FIX/malformed-bad-bin.toml" "$DEVDOC_DIR/size-bins.toml"
    run --separate-stderr bash "$SB" classify --project "$TEST_PROJECT" a.py
    [ "$status" -eq 3 ]
    [ -z "$output" ]
    [[ "$stderr" == "size-bins.toml is malformed: $DEVDOC_DIR/size-bins.toml: bins[1]: bin 'prd'"* ]]
    run --separate-stderr bash "$SB" total --project "$TEST_PROJECT" "$LISTING"
    [ "$status" -eq 3 ]
    [ -z "$output" ]
    run --separate-stderr bash "$SB" check --project "$TEST_PROJECT"
    [ "$status" -eq 3 ]
    [[ "$output" == "size-bins.toml is malformed: $DEVDOC_DIR/size-bins.toml: bins[1]: bin 'prd'"* ]]
}

@test "size-bins --issue-dir reads the parent's override" {
    cp "$FIX/devagent.toml" "$DEVDOC_DIR/size-bins.toml"
    run --separate-stderr bash "$SB" classify --issue-dir "$DEVDOC_DIR/Issue-1" commands/foo.md
    [ "$status" -eq 0 ]
    [ "$output" = $'production\tcommands/foo.md\toverride:0' ]
    run --separate-stderr bash "$SB" check --issue-dir "$DEVDOC_DIR/Issue-1"
    [ "$status" -eq 0 ]
    [ "$output" = "size-bins.toml ok: 7 entries" ]
}

@test "size-bins check --devdoc wins over --project" {
    other="$DEVAGENT_TMP/other-devdoc"
    mkdir -p "$other"
    cp "$FIX/malformed-bad-bin.toml" "$DEVDOC_DIR/size-bins.toml"
    cp "$FIX/devagent.toml" "$other/size-bins.toml"
    run --separate-stderr bash "$SB" check --project "$TEST_PROJECT" --devdoc "$other"
    [ "$status" -eq 0 ]
    [ "$output" = "size-bins.toml ok: 7 entries" ]
}

@test "size-bins check is silent when no override exists" {
    run --separate-stderr bash "$SB" check --project "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ -z "$stderr" ]
}

@test "size-bins usage errors exit 2" {
    run --separate-stderr bash "$SB"
    [ "$status" -eq 2 ]
    run --separate-stderr bash "$SB" classify --project "$TEST_PROJECT" --issue-dir "$DEVDOC_DIR/Issue-1" a.py
    [ "$status" -eq 2 ]
    run --separate-stderr bash "$SB" classify a.py
    [ "$status" -eq 2 ]
    run --separate-stderr bash "$SB" total --devdoc "$DEVDOC_DIR" "$LISTING"
    [ "$status" -eq 2 ]
    printf '%s\n' '10 a.py' 'not a line' > "$LISTING"
    run --separate-stderr bash "$SB" total --project "$TEST_PROJECT" "$LISTING"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"line 2"* ]]
}

@test "size-bins exits 1 when the devdoc does not resolve" {
    run --separate-stderr bash "$SB" check --project no-such-project
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    run --separate-stderr bash "$SB" check --issue-dir "$DEVAGENT_TMP/no/such/Issue-1"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}
