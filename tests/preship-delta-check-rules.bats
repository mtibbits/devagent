#!/usr/bin/env bats
# tests/preship-delta-check-rules.bats - #1241, #1324: `preship-preflight.sh delta-check`:
# the refusals of the other rules.
# The helpers and the list of the three files: tests/helpers/preship-delta-check-legs.bash.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
# shellcheck disable=SC2016  # printf formats hold literal backticks and $
# shellcheck disable=SC2030,SC2031  # each @test runs in its own subshell
# shellcheck disable=SC2329  # a leg's pdc_before_check is called by pdc_run
# shellcheck disable=SC2034  # a leg sets the artifact's parts for _artifact
load 'helpers/common'
load 'helpers/preship-delta-check'
load 'helpers/preship-delta-check-legs'
bats_require_minimum_version 1.5.0

# ---- refused: the other rules --------------------------------------------------------

@test "#1241 delta-check refuses: a missing section 4" {
    _artifact
    sed -i '/^## 4\. /,/^$/d' "$ART"
    [ "$(grep -c '^## [0-9]\. ' "$ART")" -eq 4 ]
    pdc_run "$BOUND" "$ART"
    _refused "artifact: missing section 4"
}

@test "#1241 delta-check refuses: an excerpt taken from the other section" {
    S1="$(_carry @VH@ "$F1")"
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "F1. MAJOR: the tool read a stale listing: excerpt is not a whole entry of section 1"
}

@test "#1241 delta-check refuses: a path deleted at the pin" {
    BLOCK='ok 1 drops'
    S1="$(_carry @VH@ 'AC6. The tool drops a stale file')"
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "AC6. The tool drops a stale file: tests/gone.bats is not tracked at ${PIN:0:7}"
}

@test "#1241 delta-check refuses: a carry of a carry stamped with the bound report's pinned head" {
    # check-bound-carried.md carried AC1 from @ORIG@; S1 says @VH@, that report's
    # own pinned head.
    _artifact
    pdc_run "$PDC_FIX/check-bound-carried.md" "$ART"
    _refused "AC1. The tool keeps its state: carried from ${VH:0:7}, not 89abcde"
}

@test "#1241 delta-check refuses: a not ok line" {
    BLOCK='not ok 1 keeps its state'
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "AC1. The tool keeps its state: no passing line for tests/keep.bats::keeps its state"
}

@test "#1241 delta-check refuses: no line" {
    BLOCK='ok 1 moves'
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "AC1. The tool keeps its state: no passing line for tests/keep.bats::keeps its state"
}

@test "#1241 delta-check refuses: no block" {
    BLOCK=""
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "no Batched carried tests block"
}

@test "#1241 delta-check refuses: a block after the first ### line" {
    BLOCK=""
    S1+=$'\n\nBatched carried tests:\n```\n$ bats tests/keep.bats\nok 1 keeps its state\n```'
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "no Batched carried tests block"
}

@test "#1241 delta-check refuses: a same-named test failing in a second file" {
    BLOCK=$'ok 1 keeps its state\nnot ok 2 keeps its state'
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "AC1. The tool keeps its state: no passing line for tests/keep.bats::keeps its state"
}

@test "#1241 delta-check refuses: another model" {
    MODEL=sonnet
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "model sonnet is not the bound report's agent-default (preship-verifier)"
}

@test "#1241 delta-check refuses: another carried SHA" {
    S1="$(_carry 0123456789abcdef0123456789abcdef01234567 "$AC1")"
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "AC1. The tool keeps its state: carried from 0123456, not ${VH:0:7}"
}

@test "#1241 delta-check refuses: an indented carry line" {
    # AC3's test file is in the change list. The line that carries it is indented:
    # that is still a carry, and it is not in the one form a carry has.
    BLOCK=""
    S1="$(_carry @VH@ 'AC3. The tool moves a file' | sed '2s/^/ /')"
    _artifact
    grep -q '^ carried from @VH@$' "$ART"
    pdc_run "$BOUND" "$ART"
    _refused "AC3. The tool moves a file: no closed excerpt"
}

@test "#1241 delta-check refuses: a status line that claims a carry" {
    # AC3's test file is in the change list, and the item says in its own words
    # that it was carried: the words anywhere on an item's line are a carry.
    BLOCK=""
    S1='### AC3. The tool moves a file'$'\n''PASS: carried from the last full run'$'\n''tests: tests/moves.bats::moves'
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "AC3. The tool moves a file: no closed excerpt"
}

@test "#1241 delta-check refuses: a carry claimed outside an item" {
    # AC3's test file is in the change list. The claim stands on the line above
    # the item, which is a plain entry: no rule for an item reads that line.
    BLOCK=""
    S1='AC3 carried from 0123456.'$'\n\n'"$(_entry 'AC3. The tool moves a file')"
    _artifact
    [ "$(sed -n 8p "$ART")" = 'AC3 carried from 0123456.' ]
    [ "$(sed -n 10p "$ART")" = '### AC3. The tool moves a file' ]
    pdc_run "$BOUND" "$ART"
    _refused "artifact: line 8 claims a carry outside an item"
}

@test "#1241 delta-check refuses: a section heading with a carry suffix" {
    # The parser's grammar takes the suffix (D5: a delta run has none).
    _artifact
    sed -i 's/^\(## 1\. .*: PASS\)$/\1 (carried from 0123456)/' "$ART"
    grep -q '^## 1\. Acceptance criteria executed: PASS (carried from 0123456)$' "$ART"
    pdc_run "$BOUND" "$ART"
    _refused "artifact: section 1 heading claims a carry"
}
