#!/usr/bin/env bats
# bats file_tags=gitbash
# #1056: on a case-insensitive filesystem (Windows, macOS default) a register path typed
# in another letter case names the same file. Its repo-relative path must come from git
# (_devdoc_rel), never from a string compare of the typed path: with the compare the
# dirty check read nothing and the commit named a path git does not know.
load 'helpers/common'
load 'helpers/potholes-fixture'
setup()    { potholes_fixture_setup; }
teardown() { devagent_test_teardown; }

@test "#1056 a register path typed in another letter case is still checked and committed" {
    alt="$DEVDOC_REPO/TESTPROJ"
    [ -d "$alt" ] || skip "case-sensitive filesystem: $alt is not $DEVDOC_DIR"
    seed_project_layer
    export TEMPLATE_PATHS_OVERRIDE_potholes="$alt/templates/potholes.md"
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- a neutral line (Issue-1)."
    printf 'an edit in flight\n' >> "$PROJ_REG"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]
    [[ "$output" == *"testproj/templates/potholes.md is dirty in"* ]]
    grep -qx 'an edit in flight' "$PROJ_REG"
    git -C "$DEVDOC_REPO" checkout -q -- testproj/templates/potholes.md
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 0 ]
    [ "$(git -C "$DEVDOC_REPO" show --name-only --format= HEAD)" = testproj/templates/potholes.md ]
    [ -z "$(git -C "$DEVDOC_REPO" status --porcelain -- testproj/templates)" ]
}
