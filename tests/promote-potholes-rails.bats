#!/usr/bin/env bats
# #1360: what stops a drain before it writes — each rail's whole message, its exit and an
# untouched layer. Written against promote-potholes.sh before its rails moved into
# scripts/lib/potholes-write.sh, so the drain says the same after the move.
load 'helpers/common'
load 'helpers/potholes-fixture'
load 'helpers/devdoc-repo'
setup() {
    potholes_fixture_setup
    seed_project_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- a neutral line (Issue-1)." 2>/dev/null
    W='promote-potholes.sh: WARNING: promote-potholes:'
    REL=testproj/templates/potholes.md
}
teardown() { devagent_test_teardown; }

# deferred <the one line it says>: --apply exits 3 with exactly that line on stderr
# and the layer, the history and the staged op are as they were.
deferred() {
    local sum head
    sum="$(cat "$PROJ_REG" | sha1sum)"; head="$(git -C "$DEVDOC_REPO" rev-parse HEAD)"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]
    [ "$output" = "$1" ] || { printf 'got:  %s\nwant: %s\n' "$output" "$1"; return 1; }
    [ "$(cat "$PROJ_REG" | sha1sum)" = "$sum" ]
    [ "$(git -C "$DEVDOC_REPO" rev-parse HEAD)" = "$head" ]
    grep -q '^status: pending' "$ID/potholes-promotion.md"
}

@test "control: with nothing in the way the drain writes and commits" {
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 0 ]
    [ "$output" = "promote-potholes.sh: promote-potholes: 1 op(s) applied for Issue-1 to $PROJ_REG (project layer) — committed $(git -C "$DEVDOC_REPO" rev-parse --short HEAD) on main (NOT pushed)" ]
    [ ! -e "$PROJ_REG.lock" ]
}

@test "the commit_devdoc flag is off" {
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.commit_devdoc" false
    DA_YES=1 deferred "$W permissions.commit_devdoc is not true for testproj — the devdoc-resident register(s) would go uncommitted; Issue-1 stays pending (one-flag fix: [project.testproj.permissions] commit_devdoc = true, then re-run --apply)"
}

@test "devdoc_dir is in no git repository" {
    mv "$DEVDOC_REPO/.git" "$DEVAGENT_TMP/git-aside"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]
    [ "$output" = "$W devdoc_dir $DEVDOC_DIR is not inside a git repo — Issue-1 stays pending" ]
}

@test "the devDoc repository lock is held" {
    local lp; lp="$(devdoc_lock_stub_holder "$DEVDOC_REPO" Issue-5)"
    DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]
    [ "${lines[${#lines[@]}-1]}" = "$W the devdoc repository lock was not taken (see above) — Issue-1 stays pending" ]
    [[ "$output" == *"re-run promote-potholes.sh testproj $ID --apply"* ]]
    [ -d "$lp" ]
    run grep -F 'a neutral line' "$PROJ_REG"; [ "$status" -eq 1 ]
}

@test "the layer is outside the repository holding devdoc_dir" {
    mkdir -p "$DEVAGENT_TMP/other"; git -C "$DEVAGENT_TMP/other" init -q
    cp "$PROJ_REG" "$DEVAGENT_TMP/other/p.md"
    TEMPLATE_PATHS_OVERRIDE_potholes="$DEVAGENT_TMP/other/p.md" \
        deferred "$W project register $DEVAGENT_TMP/other/p.md is not inside the git repo holding devdoc_dir ($DEVDOC_REPO) — containment bound; Issue-1 stays pending"
}

@test "the repository is mid-merge" {
    git -C "$DEVDOC_REPO" rev-parse HEAD > "$DEVDOC_REPO/.git/MERGE_HEAD"
    deferred "$W $DEVDOC_REPO is mid-merge — Issue-1 stays pending; finish the merge and re-run --apply"
}

@test "the layer is a symlink" {
    mv "$PROJ_REG" "$DEVDOC_REPO/real.md"; ln -s ../../real.md "$PROJ_REG"; devdoc_commit link
    deferred "$W project register $PROJ_REG is a symlink — refusing to write through it; Issue-1 stays pending"
}

@test "the layer is untracked" {
    git -C "$DEVDOC_REPO" rm -q --cached "$REL"; git -C "$DEVDOC_REPO" commit -qm untrack
    deferred "$W $REL is untracked in $DEVDOC_REPO (a stray skeleton?) — commit or remove it; Issue-1 stays pending"
}

@test "the layer is dirty" {
    printf '%s\n' '- a foreign line (Issue-3).' >> "$PROJ_REG"
    deferred "$W $REL is dirty in $DEVDOC_REPO (another session's in-flight edit) — Issue-1 stays pending; re-run --apply once it lands"
}

@test "the register lock is held" {
    mkdir "$PROJ_REG.lock"
    deferred "$W lock $PROJ_REG.lock is held — a concurrent closeout is writing this register, or a killed run left it; if no other --apply is running, rmdir it and re-run. Issue-1 stays pending"
    [ -d "$PROJ_REG.lock" ]
}
