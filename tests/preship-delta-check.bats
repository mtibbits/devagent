#!/usr/bin/env bats
# tests/preship-delta-check.bats - #1241, #1324: `preship-preflight.sh delta-check`:
# what it accepts, and #1241's Post-check refusals criterion.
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

# ---- accepted ----------------------------------------------------------------------

@test "#1241 delta-check: a correct carry of one criterion and one finding is accepted" {
    # The fixture also holds a criterion run again (counted), and a `### Rule 1a`
    # and a `### What neither report has read` heading (no entry: not counted).
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    _accepted 1/2 1/1
    # The run goes on as any run does.
    run pd_pvh verdict
    [ "$status" -eq 0 ]
    [ "$output" = "verdict pass $PIN" ]
    run pd_pvh record
    [ "$status" -eq 0 ]
    [ "$(_state verified_head)" = "$PIN" ]
    [ "$(_state verified_by)" = preship ]
}

@test "#1241 delta-check: nothing carried is accepted as 0/<n>, 0/<m>" {
    BLOCK=""
    S1="$(_entry "$AC1")"$'\n\n'"$(_entry 'AC3. The tool moves a file')"
    _artifact
    pdc_run "$BOUND" "$ART"
    _accepted 0/2 0/1
}

@test "#1241 delta-check: a carry of a carry is accepted" {
    # The bound report is a delta report: its AC1 was carried from @ORIG@, and the
    # artifact repeats that line and the fence's content; its F1 is plain there, so
    # the artifact carries it from the bound report's own pinned head.
    pdc_run "$PDC_FIX/check-bound-carried.md" "$PDC_FIX/check-artifact-carried.md"
    _accepted 1/2 1/1
}

# ---- refused: issue.md's Post-check refusals criterion, in its order ------------------

@test "#1241 delta-check refuses: a criterion whose batched line is ok 3 <name> # skip" {
    BLOCK='ok 3 keeps its state # skip'
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "AC1. The tool keeps its state: no passing line for tests/keep.bats::keeps its state"
}

@test "#1241 delta-check refuses: a criterion whose test file is in the change list" {
    BLOCK='ok 1 moves'
    S1="$(_carry @VH@ 'AC3. The tool moves a file')"
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "AC3. The tool moves a file: tests/moves.bats changed since ${VH:0:7}"
}

@test "#1241 delta-check refuses: a criterion whose excerpt holds a deferred to CI at merge: line" {
    S1="$(_carry @VH@ 'AC4. The unit check is green at the merged head')"
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "AC4. The unit check is green at the merged head: holds more than its tests line"
}

@test "#1241 delta-check refuses: a finding whose fix file is in the change list" {
    S2="$(_carry @VH@ 'F2. MAJOR: the other tool kept a stale count')"
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "F2. MAJOR: the other tool kept a stale count: src/other.sh changed since ${VH:0:7}"
}

@test "#1241 delta-check refuses: a finding whose excerpt mentions a file its fix files: line omits" {
    S2="$(_carry @VH@ 'F3. MAJOR: the guide and the tool disagreed about which listing is read first')"
    _artifact
    pdc_run "$BOUND" "$ART"
    # the label is cut to 60 characters
    _refused "F3. MAJOR: the guide and the tool disagreed about which list: mentions docs/guide.md, which fix files omits"
}

@test "#1241 delta-check refuses: a finding whose excerpt is trimmed short of its fix files: line" {
    S2="$(_carry @VH@ "$F1" "$(_entry "$F1" | sed '$d')")"
    _artifact
    # the excerpt ends one line early
    [ "$(grep -c '^Located in' "$ART")" -eq 1 ]
    [ "$(grep -c '^fix files: ' "$ART")" -eq 0 ]
    pdc_run "$BOUND" "$ART"
    _refused "F1. MAJOR: the tool read a stale listing: excerpt is not a whole entry of section 2"
}

@test "#1241 delta-check refuses: an excerpt naming wbs-parser.py when two tracked files have that name" {
    S2="$(_carry @VH@ "F4. MINOR: the parser's name was ambiguous")"
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "F4. MINOR: the parser's name was ambiguous: wbs-parser.py names 2 tracked paths"
}

@test "#1241 delta-check refuses: an excerpt naming mr.md" {
    S2="$(_carry @VH@ 'F5. MINOR: the MR body named a stale count')"
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "F5. MINOR: the MR body named a stale count: mentions the issue-directory file mr.md"
}

@test "#1241 delta-check refuses: an item with no tests: or fix files: line" {
    S1="$(_carry @VH@ 'AC5. The tool prints its usage')"
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "AC5. The tool prints its usage: excerpt is not a whole entry of section 1"
}

@test "#1241 delta-check refuses: no file matches the stored hash" {
    pdc_before_check() { rm -- "$ISSUE_DIR/$PDC_BOUND_REL"; }
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "no report matches the stored hash"
}
