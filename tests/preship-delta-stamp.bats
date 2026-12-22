#!/usr/bin/env bats
# tests/preship-delta-stamp.bats — #1241, #1323: `preship-preflight.sh mode`, the mode decider:
# the model stamp, the file's life and the interface.
# One of four parts; the fixture and helpers are in tests/helpers/preship-delta.bash.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
load 'helpers/common'
load 'helpers/preship-delta'
bats_require_minimum_version 1.5.0

# ---- the stamp: one leg per row of rung 1's table ----------------------------------

# _marker <text>: the per-issue marker.
_marker() { printf '%s' "$1" > "$ISSUE_DIR/.devagent-step-models"; }
# _tier <tier>: [project.<p>.step_models] checking.
_tier() { devagent_config_set "$CFG" "project.$TEST_PROJECT.step_models.checking" "$1"; }

@test "#1241 mode: a fable marker stamps \"fable (per-issue)\", as step-model.sh 17 resolves fable" {
    _marker fable
    run --separate-stderr bash "$DEVAGENT_ROOT/scripts/step-model.sh" "$TEST_PROJECT" 17 "$ISSUE_DIR"
    [ "$status" -eq 0 ]
    [ "$output" = fable ]                          # the tier a full run is dispatched at
    _passed 'fable (per-issue)'
    _fix src/a.sh
    _moved 101112
    _mode
    _delta
    _passed opus                                   # the same marker, and a head verified by a run stamped opus
    _fix src/b.sh
    _moved 101113
    _mode
    _full 'model opus is not fable (per-issue)' 2
}

@test "#1241 mode: a configured tier stamps the plain tier" {
    _tier sonnet
    _passed sonnet
    _fix src/fix.sh
    _moved
    _mode
    _delta
}

@test "#1241 mode: an inherit marker stamps \"inherit (per-issue)\"" {
    _tier sonnet
    _marker inherit
    _passed 'inherit (per-issue)'
    _fix src/fix.sh
    _moved
    _mode
    _delta
}

@test "#1241 mode: a configured inherit tier stamps \"inherit\"" {
    _tier inherit
    _passed inherit
    _fix src/fix.sh
    _moved
    _mode
    _delta
}

@test "#1241 mode: with no tier configured the stamp is \"agent-default (preship-verifier)\"" {
    run --separate-stderr bash "$DEVAGENT_ROOT/scripts/step-model.sh" "$TEST_PROJECT" 17 "$ISSUE_DIR"
    [ "$status" -eq 3 ]
    _passed 'agent-default (preship-verifier)'
    _fix src/fix.sh
    _moved
    _mode
    _delta
}

@test "#1241 mode full: step-model.sh exited 1 (a marker it refuses)" {
    _passed
    _fix src/fix.sh
    _moved
    _marker 'two tokens'
    _mode
    _full 'step-model.sh exited 1'
}

@test "#1241 mode full: stamp (step-model exit <rc>), for an exit that is not 0, 1, 2 or 3" {
    _passed
    _fix src/fix.sh
    _moved
    local root="$DEVAGENT_TMP/root"                # the real scripts, with step-model.sh replaced
    mkdir "$root"
    cp -r "$DEVAGENT_ROOT/scripts" "$root/"
    printf '%s\n' '#!/usr/bin/env bash' 'exit 7' > "$root/scripts/step-model.sh"
    run --separate-stderr bash "$root/scripts/preship-preflight.sh" mode "$TEST_PROJECT" Issue-1 "$ISSUE_DIR"
    _full 'stamp (step-model exit 7)'
}

# ---- the file and the interface ----------------------------------------------------

@test "#1241 mode: the named issue decides, also when the shared active_issue is another issue's" {
    _marker fable
    _passed 'fable (per-issue)'
    _fix src/fix.sh
    _moved
    # Issue-1's own table gets what it read from the shared slot. The slot then goes
    # to Issue-9, which has no marker, and whose pin, baseline, verified_by and
    # verdict would each give a full run.
    _set issue_dir "$ISSUE_DIR"
    _set branch feat/1-x
    _set baseline_sha "$C0"
    mkdir -p "$DEVDOC_DIR/Issue-9"
    devagent_state_set "$STATE" active_issue Issue-9
    devagent_state_set "$STATE" issue_dir "$DEVDOC_DIR/Issue-9"
    devagent_state_set "$STATE" baseline_sha "$VH"
    devagent_state_set "$STATE" preship_pin_head "$VH"
    devagent_state_set "$STATE" verified_by forward
    devagent_state_set "$STATE" preship_verdict fail
    _mode
    _delta
    _split
    [ "$(_hdr pin)" = "$PIN" ]
    printf 'src/fix.sh\0' | cmp - "$D.changes"
    [ ! -e "$DEVDOC_DIR/Issue-9/.preship-delta" ]
}

@test "#1241 mode: a stale .preship-delta is removed on full" {
    _passed
    _moved
    echo 'preship-delta 1' > "$ISSUE_DIR/.preship-delta"
    _mode
    _full 'the pin is verified_head'               # which asserts the file is gone
}

@test "#1241 mode: an extra argument is usage, and supersede stays last in the usage string" {
    _passed
    _fix src/fix.sh
    _moved
    _mode extra
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [[ "$stderr" == *"preship-preflight: mode takes no arguments"* ]]
    [ "$(_modelog | wc -l)" -eq 0 ]
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
    local usage
    usage="$(grep -m1 '^usage=' "$PF")"
    [[ "$usage" == *'| reports | mode | delta-check | supersede"' ]]
}

@test "#1241 mode: a failed log write exits with the writer's code, prints nothing and leaves no .preship-delta" {
    _passed
    _fix src/fix.sh
    _moved
    local root="$DEVAGENT_TMP/root"                # the real scripts, with checklist-log.sh replaced
    mkdir "$root"
    cp -r "$DEVAGENT_ROOT/scripts" "$root/"
    printf '%s\n' '#!/usr/bin/env bash' 'exit 7' > "$root/scripts/checklist-log.sh"
    run --separate-stderr bash "$root/scripts/preship-preflight.sh" mode "$TEST_PROJECT" Issue-1 "$ISSUE_DIR"
    [ "$status" -eq 7 ]
    [ -z "$output" ]
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
    devagent_config_unset "$CFG" "project.$TEST_PROJECT.preship.delta"     # and on full
    run --separate-stderr bash "$root/scripts/preship-preflight.sh" mode "$TEST_PROJECT" Issue-1 "$ISSUE_DIR"
    [ "$status" -eq 7 ]
    [ -z "$output" ]
}
