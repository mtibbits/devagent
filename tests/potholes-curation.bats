#!/usr/bin/env bats
# #912: the check of a hand-curated register layer — potholes_curation_check on fixture
# files, then promote-potholes.sh --check-curation in the fixture's devDoc repository.
bats_require_minimum_version 1.5.0
load 'helpers/common'
load 'helpers/potholes-fixture'

H='## Docs / edit-neighborhood hygiene'
# The base layer: two twins of the seed (one with two tokens) and four own lines.
T1='- seed alpha (testproj Issue-7; zzq Issue-3).'
T2='- seed beta (testproj Issue-8).'
O1='- own one (zzq Issue-11).'
O2='- own two (zzq Issue-12).'
O3='- own three (testproj Issue-13).'
O4='- own four (zzq Issue-14).'
MERGED='- own one and two (zzq Issue-11; zzq Issue-12).'
DROPPED='- own one and two (zzq Issue-11).'                    # MERGED without Issue-12
O4_T2='- own four (zzq Issue-14; testproj Issue-8).'          # O4 with T2's token
RET='## Retired (mechanised)'

setup() {
    potholes_fixture_setup
    use_workflow
    potholes_lib
    printf '%s\n' '# Pothole register' '' "$H" \
        '- seed alpha (Issue-7).' '- seed beta (Issue-8).' '- seed gamma (Issue-9).' > "$SEED"
    seed_workflow_layer "$T1" "$T2" "$O1" "$O2" "$O3" "$O4"
    BASE="$DEVAGENT_TMP/base.md"
    TO="$DEVAGENT_TMP/to.md"
    cp "$WF" "$BASE"
}
teardown() { devagent_test_teardown; }

to_layer() { WF="$TO" seed_workflow_layer "$@"; }
check()    { run --separate-stderr potholes_curation_check workflow "$BASE" "$TO" "$SEED" LAYER; }
# What follows the report: two lines and the indented table rows.
findings() { printf '%s\n' "$output" | tail -n +3 | grep -v '^  ' || true; }

# --- the lib function ------------------------------------------------------------

@test "floor: potholes_curation_check is defined" {
    [ "$(type -t potholes_curation_check)" = function ]
}

@test "merging two own lines with both tokens is clean" {
    to_layer "$T1" "$T2" "$MERGED" "$O3" "$O4"
    check
    [ "$status" -eq 0 ]
    [ "$output" = "bullets: 6 -> 5 active, 0 -> 0 retired; file bytes: $(($(wc -c < "$BASE"))) -> $(($(wc -c < "$TO")))
active bullets, seed twins, own lines per section (before -> after):
  6 2 4 -> 5 2 3  $H" ]
    [ -z "$stderr" ]
}

@test "a merge that drops one token names it" {
    to_layer "$T1" "$T2" "$DROPPED" "$O3" "$O4"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = "missing token: zzq Issue-12 (was on: $O2)" ]
}

@test "an edited twin and a deleted twin are both lost" {
    to_layer "$T1" '- seed beta, edited (testproj Issue-8).' "$O1" "$O2" "$O3" "$O4"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'lost seed twin: - seed beta (Issue-8).' ]
    to_layer "$T1" "$O1" "$O2" "$O3" "$O4_T2"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'lost seed twin: - seed beta (Issue-8).' ]
}

# The Retired lines come from the real ops, so this fixture cannot drift from _retire_result.
retire_with_the_ops() {
    devdoc_commit base
    bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer workflow "$T2" "a check"
    bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer workflow "$O1" "a check"
    bash "$PP" "$TEST_PROJECT" "$ID" --apply
    cp "$WF" "$TO"
    grep -qF 'seed beta — mechanised by a check' "$TO"
}

@test "a twin and an own line retired by --retire and --apply are kept" {
    retire_with_the_ops
    check
    [ "$status" -eq 0 ]
    [[ "$output" == "bullets: 6 -> 4 active, 0 -> 2 retired; "* ]]
    [ -z "$(findings)" ]
}

@test "a retired line whose text was edited is a lost twin" {
    retire_with_the_ops
    sed -i 's/seed beta — mechanised/seed betas — mechanised/' "$TO"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'lost seed twin: - seed beta (Issue-8).' ]
}

@test "a retired-shaped twin outside the Retired section is a lost twin" {
    retire_with_the_ops
    line="$(grep -F 'seed beta — mechanised' "$TO")"
    to_layer "$T1" "$line" "$O1" "$O2" "$O3" "$O4"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'lost seed twin: - seed beta (Issue-8).
LAYER:5: retired-shaped line outside the Retired section' ]
    printf '%s\n' '# WF' '' "$line" '' "$H" "$T1" "$O1" "$O2" "$O3" "$O4" > "$TO"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'lost seed twin: - seed beta (Issue-8).
LAYER:3: retired-shaped line outside the Retired section' ]
}

@test "a bullet directly before a heading fails through the file contract" {
    to_layer "$T1" "$T2" "$O1" "$O2" "$O3" "$O4" '## Next'
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'LAYER:10: bullet immediately before a ## heading' ]
}

@test "a base line that no seed line matches is not a twin" {
    to_layer "$T1" "$O1" "$O2" "$O3" "$O4_T2"
    check
    [ "$status" -eq 1 ]                                   # control: the full seed holds the line
    sed -i '/seed beta/d' "$SEED"
    check
    [ "$status" -eq 0 ]
    [[ "$output" == *"  6 1 5 -> 5 1 4  $H"* ]]
}

@test "tokens compare case-insensitively and by project" {
    to_layer "$T1" "$T2" '- own one (ZZQ Issue-11).' "$O2" "$O3" "$O4"
    check
    [ "$status" -eq 0 ]
    to_layer "$T1" "$T2" '- own one (testproj Issue-11).' "$O2" "$O3" "$O4"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = "missing token: zzq Issue-11 (was on: $O1)" ]
}

@test "the twins column equals the union read's copies of the seed" {
    printf '%s\n' "$T2" '' '## Other' "$T1" "$O1" '' "$RET" \
        '- [x] seed gamma — mechanised by y (zzq Issue-9).' >> "$BASE"
    cp "$BASE" "$TO"
    check
    [ "$status" -eq 0 ]
    column="$(printf '%s\n' "$output" | awk '/^  /{n += $2} END{print n}')"
    copies="$(potholes_entries seed "$SEED" workflow "$BASE" | awk -F'\t' '$1 == "copy" && $3 == "seed"' | wc -l)"
    [ "$column" -eq 4 ]
    [ "$copies" -eq 4 ]
}

@test "a twin moved above the first heading is lost, a token there still counts" {
    printf '%s\n' '# WF' '' "$T2" '' "$H" "$T1" "$O1" "$O2" "$O3" "$O4" > "$TO"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'lost seed twin: - seed beta (Issue-8).' ]
    cp "$TO" "$BASE"                                      # the same position in the base: no twin to keep
    to_layer "$T1" "$O1" "$O2" "$O3" "$O4_T2"
    check
    [ "$status" -eq 0 ]
}

@test "a CRLF copy fails on the contract only" {
    sed 's/$/\r/' "$BASE" > "$TO"
    check
    [ "$status" -eq 1 ]
    [[ "$(findings)" == *"LAYER:1: CR byte"* ]]
    [ -z "$(findings | grep -v '^LAYER:')" ]
}

@test "an empty --to file reports every token and twin, Retired tokens included" {
    printf '%s\n' '' "$RET" '- [x] gone — mechanised by y (zzq Issue-20).' >> "$BASE"
    : > "$TO"
    check
    [ "$status" -eq 1 ]
    [ "$(findings | grep -c '^missing token: ')" -eq 8 ]
    [ "$(findings | grep -c '^lost seed twin: ')" -eq 2 ]
    [ "$(findings | wc -l)" -eq 10 ]
}

@test "an unreadable file, an unknown layer or a failed awk returns 2" {
    cp "$BASE" "$TO"
    for f in base to seed; do
        b="$BASE" t="$TO" s="$SEED"
        case "$f" in base) b="$BASE.none" ;; to) t="$TO.none" ;; seed) s="$SEED.none" ;; esac
        run --separate-stderr potholes_curation_check workflow "$b" "$t" "$s"
        [ "$status" -eq 2 ]
        [[ "$stderr" == *"cannot read"*".none"* ]]
    done
    run --separate-stderr potholes_curation_check nope "$BASE" "$TO" "$SEED"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown layer 'nope'"* ]]
    mkdir "$DEVAGENT_TMP/noawk"
    printf '#!/bin/sh\nexit 127\n' > "$DEVAGENT_TMP/noawk/awk"
    chmod +x "$DEVAGENT_TMP/noawk/awk"
    PATH="$DEVAGENT_TMP/noawk:$PATH" run --separate-stderr potholes_curation_check workflow "$BASE" "$TO" "$SEED"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"awk failed (rc 127)"* ]]
}

@test "every awk gives the same report" {
    to_layer "$T1" '- seed beta, edited (testproj Issue-8).' "$DROPPED" "$O3" "$O4"
    check
    want="$status $output"
    [[ "$want" == "1 "*"missing token: zzq Issue-12"*"lost seed twin: - seed beta"* ]]
    ran=0
    for a in gawk mawk busybox; do
        if ! command -v "$a" > /dev/null; then echo "# $a is not installed" >&3; continue; fi
        dir="$DEVAGENT_TMP/awk-$a"
        mkdir "$dir"
        if [ "$a" = busybox ]; then prog='busybox awk'; else prog="$a"; fi
        printf '#!/bin/sh\nexec %s "$@"\n' "$prog" > "$dir/awk"
        chmod +x "$dir/awk"
        PATH="$dir:$PATH" check
        [ "$status $output" = "$want" ]
        ran=$((ran + 1))
    done
    [ "$ran" -ge 1 ]
}

@test "a long line is cut at a blank" {
    # 96 bytes, a blank, then a word whose three-byte dash covers byte 100.
    head="- $(printf 'word %.0s' {1..18})word"
    [ "$(printf '%s' "$head" | wc -c)" -eq 96 ]
    printf '%s\n' "$head xy—zz and more (zzq Issue-21)." >> "$BASE"
    cp "$WF" "$TO"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = "missing token: zzq Issue-21 (was on: $head ...)" ]
}

# --- promote-potholes.sh --check-curation ------------------------------------------

mode()   { run --separate-stderr bash "$PP" "$TEST_PROJECT" --check-curation "$@"; }
sha()    { git -C "$DEVDOC_REPO" rev-parse HEAD; }
refused() { [ "$status" -eq 2 ] && [ -z "$output" ] && [[ "$stderr" == *"--check-curation: $1"* ]]; }

@test "an uncommitted edit is checked with no flags" {
    devdoc_commit base
    seed_workflow_layer "$T1" "$T2" "$DROPPED" "$O3" "$O4"
    mode --layer workflow
    [ "$status" -eq 1 ]
    [ "$(findings)" = "missing token: zzq Issue-12 (was on: $O2)" ]
    seed_workflow_layer "$T1" "$T2" "$MERGED" "$O3" "$O4"
    mode --layer workflow
    [ "$status" -eq 0 ]
    [[ "$output" == *"  6 2 4 -> 5 2 3  $H" ]]
}

@test "--base C^ --to C leaves a later drop out" {
    devdoc_commit base
    seed_workflow_layer "$T1" "$T2" "$MERGED" "$O3" "$O4"
    devdoc_commit curation
    c="$(sha)"
    seed_workflow_layer "$T1" "$T2" "$MERGED" "$O3"
    devdoc_commit drop
    mode --layer workflow --base "$c^" --to "$c"
    [ "$status" -eq 0 ]
    [[ "$output" == *"  6 2 4 -> 5 2 3  $H" ]]
    mode --layer workflow --base "$c^"
    [ "$status" -eq 1 ]
    [ "$(findings)" = "missing token: zzq Issue-14 (was on: $O4)" ]
}

@test "an unchanged file says so" {
    devdoc_commit base
    mode --layer workflow
    [ "$status" -eq 0 ]
    [ "$output" = 'no change between HEAD and the working tree' ]
    mode --layer workflow --base HEAD --to HEAD
    [ "$status" -eq 0 ]
    [ "$output" = 'no change between HEAD and HEAD' ]
}

@test "a value that is no commit exits 2 and never reaches git show" {
    devdoc_commit base
    seed_workflow_layer "$T1" "$T2" "$MERGED" "$O3" "$O4"
    log="$DEVAGENT_TMP/git.log"
    export DEVAGENT_GIT="$DEVAGENT_TMP/git-argv"             # argv only: the shared logging wrapper runs five more processes a call
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\nexec git "$@"\n' "$log" > "$DEVAGENT_GIT"
    chmod +x "$DEVAGENT_GIT"
    mode --layer workflow
    [ "$status" -eq 0 ]
    [ "$(grep -c ' show ' "$log")" -eq 1 ]                   # control: a good call is logged
    for v in -x nosuchrev '^HEAD'; do
        for flag in --base --to; do
            : > "$log"
            mode --layer workflow "$flag" "$v"
            refused "$flag '$v' is not a commit in $DEVDOC_REPO (this check needs git 2.30 or later)"
            [ "$(grep -cF -- "rev-parse --verify --end-of-options $v^{commit}" "$log")" -eq 1 ]
            [ "$(grep -c ' show ' "$log")" -eq 0 ]
        done
    done
}

@test "usage errors exit 2" {
    devdoc_commit base
    for args in '--nope' 'stray' '--base' '--to' '--base=HEAD'; do
        mode --layer workflow "$args"
        [ "$status" -eq 2 ]
        [[ "$stderr" == *'promote-potholes.sh <project> --check-curation --layer project|workflow [--base <rev>] [--to <rev>]'* ]]
    done
    for flag in --base --to; do
        mode --layer workflow "$flag" ''
        [ "$status" -eq 2 ]
        [[ "$stderr" == *"usage: "* ]]
    done
}

@test "layer refusals are _layer_target's" {
    devdoc_commit base
    mode
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"--check-curation: --layer project|workflow is REQUIRED"* ]]
    mode --base HEAD --layer
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"--check-curation: --layer project|workflow is REQUIRED"* ]]
    mode --layer nope
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"--check-curation: unknown layer 'nope' (project|workflow)"* ]]
    unset TEMPLATE_PATHS_OVERRIDE_potholes_workflow
    mode --layer workflow
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"--check-curation: --layer workflow, but no workflow register is configured"* ]]
}

@test "a file git cannot give exits 2: never committed, or not at that revision" {
    first="$(sha)"
    rel=templates/potholes.md
    mode --layer workflow
    refused "$rel is not in the last commit, so there is nothing to compare it with: commit it first"
    mode --layer workflow --base HEAD
    refused "$rel is not in the last commit, so there is nothing to compare it with: commit it first"
    devdoc_commit base
    mode --layer workflow --base "$first"
    refused "$rel does not exist at --base $first: pass a later --base"
    mode --layer workflow --to "$first"
    refused "$rel does not exist at --to $first"
    git -C "$DEVDOC_REPO" checkout -q "$first"            # the directory is there, the file is nowhere
    mkdir -p "${WF%/*}"
    [ ! -e "$WF" ]
    mode --layer workflow
    refused "$WF exists neither in the working tree nor in the last commit"
}

@test "a layer path that looks like pathspec magic is read as a path" {
    export TEMPLATE_PATHS_OVERRIDE_potholes_workflow="$DEVDOC_REPO/:x/potholes.md"
    mkdir "$DEVDOC_REPO/:x"
    cp "$WF" "$DEVDOC_REPO/:x/potholes.md"
    devdoc_commit base
    mode --layer workflow
    [ "$status" -eq 0 ]
    [ "$output" = 'no change between HEAD and the working tree' ]
}

@test "a layer gone from the working tree exits 2" {
    devdoc_commit base
    rm "$WF"
    mode --layer workflow
    refused "$WF cannot be read in the working tree"
    git -C "$DEVDOC_REPO" rm -q templates/potholes.md
    [ ! -d "$DEVDOC_REPO/templates" ]                    # git removes the emptied directory
    mode --layer workflow
    refused "$WF's directory does not exist in the working tree"
}

@test "a layer outside any repository exits 2" {
    mkdir "$DEVAGENT_TMP/plain"
    cp "$WF" "$DEVAGENT_TMP/plain/potholes.md"
    export TEMPLATE_PATHS_OVERRIDE_potholes_workflow="$DEVAGENT_TMP/plain/potholes.md"
    mode --layer workflow
    refused "$DEVAGENT_TMP/plain/potholes.md is not inside a git repo"
}

@test "a symlinked layer exits 2, in the working tree and at a revision" {
    mv "$WF" "$DEVDOC_REPO/real.md"
    ln -s ../real.md "$WF"
    devdoc_commit link
    mode --layer workflow
    refused "workflow register $WF is a symlink"
    rm "$WF"
    seed_workflow_layer "$T1"
    mode --layer workflow
    refused "templates/potholes.md is not a regular file at --base HEAD"
    devdoc_commit file
    mode --layer workflow --to HEAD^
    refused "templates/potholes.md is not a regular file at --to HEAD^"
}

@test "the mode writes nothing" {
    devdoc_commit base
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer workflow "${H#'## '}" "- a neutral line ($TEST_PROJECT Issue-1)."
    devdoc_commit staged
    mkdir "$WF.lock" "$DEVAGENT_TMP/tmp"
    state() {
        sha256sum "$WF" "$ID/potholes-promotion.md" "$DEVDOC_REPO/.git/index"
        GIT_OPTIONAL_LOCKS=0 git -C "$DEVDOC_REPO" status --porcelain
        sha
    }
    # <status> <text of the output or the refusal> <flag>...
    unchanged() {
        local want="$1" text="$2" before; shift 2
        touch -d '2001-01-01 00:00:00' "$WF"             # stat-dirty: a refreshed index would differ
        before="$(state)"
        TMPDIR="$DEVAGENT_TMP/tmp" mode --layer workflow "$@"
        [ "$status" -eq "$want" ] || return 1
        [[ "$output$stderr" == *"$text"* ]] || return 1
        [ "$(state)" = "$before" ] || return 1
        [ -z "$(ls -A "$DEVAGENT_TMP/tmp")" ]
    }
    unchanged 2 "--base 'nosuchrev' is not a commit" --base nosuchrev
    seed_workflow_layer "$T1" "$T2" "$MERGED" "$O3" "$O4"
    unchanged 0 "  6 2 4 -> 5 2 3  $H"
    seed_workflow_layer "$T1" "$T2" "$DROPPED" "$O3" "$O4"
    unchanged 1 'missing token: zzq Issue-12'
}

@test "the project layer is checked in the bare form" {
    seed_project_layer '- another project line (Issue-12).'
    sed -i 's/another project line (Issue-12)/another project line (Issue-13)/' "$PROJ_REG"
    mode --layer project
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'missing token: Issue-12 (was on: - another project line (Issue-12).)' ]
}

@test "a contract break names the layer file, not a temp copy" {
    devdoc_commit base
    seed_workflow_layer "$T1" "$T2" "$O1" "$O2" "$O3" "$O4" '## Next'
    mode --layer workflow
    [ "$status" -eq 1 ]
    [ "$(findings)" = "$WF:10: bullet immediately before a ## heading" ]
    devdoc_commit broken
    mode --layer workflow --base HEAD^ --to HEAD
    [ "$status" -eq 1 ]
    [ "$(findings)" = "$WF at HEAD:10: bullet immediately before a ## heading" ]
}

@test "the header and usage list the mode" {
    line='<project> --check-curation --layer project|workflow [--base <rev>] [--to <rev>]'
    sed '/^set -euo/q' "$PP" | grep -qF -- "$line"
    run bash "$PP"
    [ "$status" -eq 2 ]
    [[ "$output" == *"promote-potholes.sh $line"* ]]
}

# --- #1360: dropped lessons. Guards: green before the form existed in the lib, but for
# the file contract's own line. ---------------------------------------------------------

@test "#1360: a dropped line keeps its citations" {
    to_layer "$T1" "$T2" "$O1" "$O2" "$O3" '' "$RET" \
        "- [Docs / edit-neighborhood hygiene] own four${POTHOLES_DROPPED_SEP}too narrow (zzq Issue-14)."
    check
    [ "$status" -eq 0 ]
    [ -z "$(findings)" ]
}

@test "#1360: a dropped copy of a seed entry is a lost copy" {
    to_layer "$T1" "$O1" "$O2" "$O3" "$O4" '' "$RET" \
        "- [Docs / edit-neighborhood hygiene] seed beta${POTHOLES_DROPPED_SEP}too narrow (testproj Issue-8)."
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'lost seed twin: - seed beta (Issue-8).' ]
}
