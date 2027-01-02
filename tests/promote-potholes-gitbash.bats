#!/usr/bin/env bats
# bats file_tags=gitbash
# #1056: on a case-insensitive filesystem (Windows, macOS default) a register path typed
# in another letter case names the same file. Its repo-relative path must come from git
# (devdoc_rel), never from a string compare of the typed path: with the compare the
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

@test "#912 --check-curation reads both sides through git's path" {
    seed_project_layer '- a curated line (Issue-12).'
    alt="$DEVDOC_REPO/TESTPROJ"
    [ -d "$alt" ] || alt="$DEVDOC_DIR"                  # a case-sensitive filesystem: the typed case is the real one
    export TEMPLATE_PATHS_OVERRIDE_potholes="$alt/templates/potholes.md"
    printf '%s\n' "$(sed 's/ (Issue-12)/ (Issue-13)/' "$PROJ_REG")" > "$PROJ_REG"
    devdoc_commit drop
    run bash "$PP" "$TEST_PROJECT" --check-curation --layer project --base HEAD^ --to HEAD
    [ "$status" -eq 1 ]
    [[ "$output" == *"missing token: Issue-12 (was on: - a curated line (Issue-12).)"* ]]
    run bash "$PP" "$TEST_PROJECT" --check-curation --layer project --base HEAD
    [ "$status" -eq 0 ]
    [ "$output" = 'no change between HEAD and the working tree' ]
}

@test "#1360 a curation is drafted, applied and followed by a drain" {
    seed_project_layer '- one: a lesson in many more words than it needs (Issue-12).' '- two: an old lesson (Issue-13).'
    cur="$DEVAGENT_ROOT/scripts/curate-potholes.sh"
    run bash "$cur" start "$TEST_PROJECT" --layer project --triggers 3
    [ "$status" -eq 0 ]
    id="$(sed -n 's/^draft: //p' <<< "$output")"; dir="$DEVDOC_DIR/PotholeCurations/$id"
    eid() { sed -n "s/^\[\(E[0-9.]*\)\] - $1: .*/\1/p" "$dir/entries-01.md"; }
    printf '%s\n' '## 1 shorten' "entry: $(eid one)" 'new: - one: a lesson (Issue-12).' 'reason: shorter' \
        '## 2 drop' "entry: $(eid two)" 'reason: the tool is gone' > "$dir/proposals.md"
    run bash "$cur" check "$TEST_PROJECT" "$id"
    [ "$status" -eq 0 ]
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- a neutral line (Issue-1)."
    run bash "$cur" apply "$TEST_PROJECT" "$id" "$(cut -c1-12 "$dir/checked")"
    [ "$status" -eq 0 ]
    grep -qxF -- '- one: a lesson (Issue-12).' "$PROJ_REG"
    grep -q '^- \[Docs / edit-neighborhood hygiene\] two: an old lesson .* dropped by curation: the tool is gone (Issue-13)\.$' "$PROJ_REG"
    [ -z "$(git -C "$DEVDOC_REPO" status --porcelain -- testproj/templates testproj/PotholeCurations)" ]
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 0 ]
    grep -qxF -- '- a neutral line (Issue-1).' "$PROJ_REG"
}
