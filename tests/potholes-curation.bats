#!/usr/bin/env bats
# #912: the check of a hand-curated register layer — potholes_curation_check on fixture
# files, then promote-potholes.sh --check-curation in the fixture's devDoc repository.
bats_require_minimum_version 1.5.0
load 'helpers/common'
load 'helpers/potholes-fixture'
load 'helpers/devdoc-repo'

H='## Docs / edit-neighborhood hygiene'
# The base layer: two twins of the seed (one with two tokens) and four own lines.
T1='- seed alpha (testproj Issue-7; zzq Issue-3).'
T2='- seed beta (testproj Issue-8).'
O1='- own one (zzq Issue-11).'
O2='- own two (zzq Issue-12).'
O3='- own three (testproj Issue-13).'
O4='- own four (zzq Issue-14).'
MERGED='- own one and two (zzq Issue-11; zzq Issue-12).'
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

to_layer() { printf '%s\n' '# WF' '' "$H" "$@" > "$TO"; }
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
    to_layer "$T1" "$T2" '- own one and two (zzq Issue-11).' "$O3" "$O4"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = "missing token: zzq Issue-12 (was on: $O2)" ]
}

@test "an edited twin and a deleted twin are both lost" {
    to_layer "$T1" '- seed beta, edited (testproj Issue-8).' "$O1" "$O2" "$O3" "$O4"
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'lost seed twin: - seed beta (Issue-8).' ]
    to_layer "$T1" "$O1" "$O2" "$O3" '- own four (zzq Issue-14; testproj Issue-8).'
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
}

@test "a bullet directly before a heading fails through the file contract" {
    to_layer "$T1" "$T2" "$O1" "$O2" "$O3" "$O4" '## Next'
    check
    [ "$status" -eq 1 ]
    [ "$(findings)" = 'LAYER:10: bullet immediately before a ## heading' ]
}

@test "a base line that no seed line matches is not a twin" {
    to_layer "$T1" "$O1" "$O2" "$O3" '- own four (zzq Issue-14; testproj Issue-8).'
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
    to_layer "$T1" "$O1" "$O2" "$O3" '- own four (zzq Issue-14; testproj Issue-8).'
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
    to_layer "$T1" '- seed beta, edited (testproj Issue-8).' '- own one and two (zzq Issue-11).' "$O3" "$O4"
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
