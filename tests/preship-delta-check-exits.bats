#!/usr/bin/env bats
# tests/preship-delta-check-exits.bats - #1241, #1324: `preship-preflight.sh delta-check`:
# what it cannot check, usage, the archive, and the record gate.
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

# ---- refused: what it could not read or run -------------------------------------------

@test "#1241 delta-check refuses: a git failure is could not check" {
    pdc_before_check() {
        _gitwrap ls-tree 3
        export DEVAGENT_GIT="$GITWRAP"
    }
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: git ls-tree exited 3"
}

@test "#1241 delta-check refuses: a recorded tree that is not one is could not check" {
    pdc_before_check() { devagent_state_set "$STATE" worktree_path "$DEVAGENT_TMP/not-a-tree"; }
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: no usable tree"
}

@test "#1241 delta-check refuses: no place for its work files is could not check" {
    pdc_before_check() { export TMPDIR="$DEVAGENT_TMP/none"; }
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: no work directory"
}

@test "#1241 delta-check refuses: a .preship-delta of another version is could not check" {
    pdc_before_check() { sed -i '1s/.*/preship-delta 2/' "$ISSUE_DIR/.preship-delta"; }
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: .preship-delta is not version 1"
}

@test "#1241 delta-check refuses: a .preship-delta cut after its header is could not check" {
    pdc_before_check() {
        head -n 7 "$ISSUE_DIR/.preship-delta" > "$DEVAGENT_TMP/cut"
        mv "$DEVAGENT_TMP/cut" "$ISSUE_DIR/.preship-delta"
    }
    ERR="preship-preflight: delta-check: preship-delta-check: ValueError: .preship-delta's lists do not match its counts"
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: preship-delta-check.py exited 2"
}

@test "#1241 delta-check refuses: a check script that cannot run is could not check" {
    pdc_before_check() { _python3_stub 127; }   # the shell's exit with no python3
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: preship-delta-check.py exited 127"
}

@test "#1241 delta-check refuses: a check script that exits 0 and prints no line is could not check" {
    pdc_before_check() { _python3_stub 0; }
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    _refused "could not check: preship-delta-check.py exited 0"
}

# ---- usage, and the archive ------------------------------------------------------------

@test "#1241 delta-check: no .preship-delta is usage and moves nothing" {
    pdc_before_check() { rm -- "$ISSUE_DIR/.preship-delta"; }
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    [ "$status" -eq 2 ] || { _show; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == "preship-preflight: delta-check: no .preship-delta in '$ISSUE_DIR'"* ]] || { _show; return 1; }
    cmp "$PDC_ARTIFACT" "$ISSUE_DIR/preship.md"
    [ ! -e "$REJ" ]
    [ -z "$(_newlog)" ]
}

@test "#1241 delta-check: an extra argument is usage, and .preship-delta is removed" {
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md" now
    [ "$status" -eq 2 ] || { _show; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == "preship-preflight: delta-check takes no arguments"* ]] || { _show; return 1; }
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
    cmp "$PDC_ARTIFACT" "$ISSUE_DIR/preship.md"
    [ ! -e "$REJ" ]
    [ -z "$(_newlog)" ]
}

@test "#1241 delta-check: no preship.md is usage, and .preship-delta is removed" {
    pdc_before_check() { rm -- "$ISSUE_DIR/preship.md"; }
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    [ "$status" -eq 2 ] || { _show; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == "preship-preflight: delta-check: no preship.md in '$ISSUE_DIR'"* ]] || { _show; return 1; }
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
    [ ! -e "$REJ" ]
    [ -z "$(_newlog)" ]
}

@test "#1241 delta-check: a taken archive name gets the next number" {
    pdc_before_check() { mkdir -p "$REJ" && echo older > "$REJ/2026-07-09-preship-delta-refused1.md"; }
    BLOCK=""
    _artifact
    pdc_run "$BOUND" "$ART"
    _refused "no Batched carried tests block" 2
    [ "$(cat "$REJ/2026-07-09-preship-delta-refused1.md")" = older ]
    [ "$(find "$REJ" -type f | wc -l)" -eq 2 ]
}

@test "#1241 delta-check: a failed archive move exits 1 and logs nothing" {
    pdc_before_check() { : > "$REJ"; }   # a file where the directory goes
    BLOCK=""
    _artifact
    pdc_run "$BOUND" "$ART"
    [ "$status" -eq 1 ] || { _show; return 1; }
    [ -z "$output" ]
    [ "$stderr" = "preship-preflight: delta-check refused the artifact (no Batched carried tests block) but could not move preship.md into analysis/rejected/; nothing is logged" ] || { _show; return 1; }
    cmp "$PDC_ARTIFACT" "$ISSUE_DIR/preship.md"
    [ -f "$REJ" ]
    [ ! -s "$REJ" ]
    [ -z "$(_newlog)" ]
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
}

@test "#1241 delta-check: an acceptance that cannot be logged exits 1 and prints nothing" {
    pdc_before_check() { sed -i 's/^## Log.*/## Notes/' "$CL"; }   # log_append needs the section
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    [ "$status" -eq 1 ] || { _show; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == *"'## Log' section missing"* ]] || { _show; return 1; }
    cmp "$PDC_ARTIFACT" "$ISSUE_DIR/preship.md"
    [ ! -e "$REJ" ]
    [ -z "$(_newlog)" ]
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
}

@test "#1241 delta-check: a refusal that cannot be logged exits 1 and prints nothing" {
    pdc_before_check() { sed -i 's/^## Log.*/## Notes/' "$CL"; }
    BLOCK=""
    _artifact
    pdc_run "$BOUND" "$ART"
    [ "$status" -eq 1 ] || { _show; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == *"'## Log' section missing"* ]] || { _show; return 1; }
    cmp "$PDC_ARTIFACT" "$REJ/2026-07-09-preship-delta-refused1.md"
    [ ! -e "$ISSUE_DIR/preship.md" ]
    [ -z "$(_newlog)" ]
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
}

# ---- the gate is unchanged -------------------------------------------------------------

@test "#1241 record still refuses a moved HEAD after an accepted delta-check" {
    pdc_run "$BOUND" "$PDC_FIX/check-artifact.md"
    _accepted 1/2 1/1
    run pd_pvh verdict
    [ "$output" = "verdict pass $PIN" ]
    ( cd "$SOURCE_DIR" && echo later > src/later.sh && git add src/later.sh && git commit -q -m later )
    local now
    now="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    run pd_pvh record
    [ "$status" -ne 0 ]
    [[ "$output" == *"preship-verified-head: HEAD moved during preship (${PIN:0:7} "*" ${now:0:7}); nothing recorded"* ]]
    [ "$(_state verified_head)" = "$VH" ]
    [ "$(_state verified_by)" = preship ]
    [ "$(_state preship_pin_head)" = "$PIN" ]
}
