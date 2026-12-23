#!/usr/bin/env bats
# tests/preship-delta-state.bats — #1241, #1323: `preship-preflight.sh mode`, the mode decider:
# the full reasons of the opt-in, the state, the verdict and the baselines.
# One of four parts; the fixture and helpers are in tests/helpers/preship-delta.bash.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
load 'helpers/common'
load 'helpers/preship-delta'
bats_require_minimum_version 1.5.0

# ---- full: one leg per reason, in the conditions' order ----------------------------

@test "#1241 mode full: not enabled" {
    _passed
    _fix src/fix.sh
    _moved
    devagent_config_unset "$CFG" "project.$TEST_PROJECT.preship.delta"     # absent
    _mode
    _full 'not enabled'
    devagent_config_set_bool "$CFG" "project.$TEST_PROJECT.preship.delta" false
    _mode
    _full 'not enabled' 2
}

@test "#1241 mode full: preship.delta is not a boolean" {
    _passed
    _fix src/fix.sh
    _moved
    devagent_config_set "$CFG" "project.$TEST_PROJECT.preship.delta" true   # the string "true"
    _mode
    _full 'preship.delta is not a boolean'
}

@test "#1241 mode full: no pin" {
    _passed                                        # record cleared the pin
    _fix src/fix.sh
    _mode
    _full 'no pin'
}

@test "#1241 mode full: verified_by is empty" {
    _passed
    _fix src/fix.sh
    _moved
    _set verified_by ""
    _mode
    _full 'verified_by is empty'
}

@test "#1241 mode full: verified_by is forward" {
    _passed
    _fix src/fix.sh
    _moved
    _set verified_by forward
    _mode
    _full 'verified_by is forward'
}

@test "#1241 mode full: no verified_head" {
    _passed
    _fix src/fix.sh
    _moved
    _set verified_head ""
    _mode
    _full 'no verified_head'
}

@test "#1241 mode full: verified_head <vh7> is not a commit" {
    _passed
    _fix src/fix.sh
    _moved
    _set verified_head 1234567890123456789012345678901234567890
    _mode
    _full 'verified_head 1234567 is not a commit'
}

@test "#1241 mode full: the pin is verified_head (HEAD equal to verified_head)" {
    _passed
    _moved
    _mode
    _full 'the pin is verified_head'
}

@test "#1241 mode full: verified_head <vh7> is not an ancestor of the pin (a rebased branch)" {
    _passed
    git -C "$SOURCE_DIR" commit -q --amend -m "f1, rewritten"
    _moved
    [ "$PIN" != "$VH" ]
    _mode
    _full "verified_head ${VH:0:7} is not an ancestor of the pin"
}

@test "#1241 mode full: verdict-show exited <rc>" {
    _passed
    _fix src/fix.sh
    _moved
    git -C "$SOURCE_DIR" checkout -q --detach      # verdict-show refuses a HEAD off the issue branch
    _mode
    _full 'verdict-show exited 1'
}

@test "#1241 mode full: verdict fail" {
    _passed
    _fix src/a.sh
    _moved 101112
    _report "$(_head)" "$MODEL" clean FAIL         # the next run failed: no record
    _pvh verdict
    _fix src/b.sh
    _moved 101113
    _mode
    _full 'verdict fail'
}

@test "#1241 mode full: verdict unknown" {
    _passed
    _fix src/a.sh
    _moved 101112
    _pvh verdict --unknown                         # the next run's report was rejected twice
    _fix src/b.sh
    _moved 101113
    _mode
    _full 'verdict unknown'
}

@test "#1241 mode full: verdict none" {
    _pvh pin                                       # a pass recorded with no verdict record
    _report "$(_head)"
    _pvh record
    _fix src/fix.sh
    _moved
    _mode
    _full 'verdict none'
}

@test "#1241 mode full: verdict head is not verified_head" {
    _passed
    _fix src/a.sh
    _moved 101112
    _report "$(_head)"                             # the next run passed and was never recorded
    _pvh verdict
    _fix src/b.sh
    _moved 101113
    _mode
    _full 'verdict head is not verified_head'
}

@test "#1241 mode full: inputs changed" {
    _passed
    echo 'a new criterion' > "$ISSUE_DIR/issue.md"
    _fix src/fix.sh
    _moved
    _mode
    _full 'inputs changed'
}

@test "#1241 mode full: tree dirty at the verdict" {
    _passed "$MODEL" dirty                         # the report's own Tree at end line
    _fix src/fix.sh
    _moved
    _mode
    _full 'tree dirty at the verdict'
}

@test "#1241 mode full: tree dirty now" {
    _passed
    _fix src/fix.sh
    _moved
    echo dirt >> "$SOURCE_DIR/src/tool.sh"
    _mode
    _full 'tree dirty now'
}

@test "#1241 mode full: model <recorded> is not <stamp>" {
    _passed opus                                   # and no tier is configured: the stamp is the agent default
    _fix src/fix.sh
    _moved
    _mode
    _full 'model opus is not agent-default (preship-verifier)'
}

@test "#1241 mode full: no report matches the record" {
    _passed
    echo 'edited after the record' >> "$ISSUE_DIR/preship.md"
    _fix src/fix.sh
    _moved
    _mode
    _full 'no report matches the record'
}

@test "#1241 mode full: baseline does not resolve" {
    _passed
    _fix src/fix.sh
    _moved
    _set baseline_sha 1234567890123456789012345678901234567890
    _mode
    _full 'baseline does not resolve'
}

@test "#1241 mode full: recorded baseline <r7> is not an ancestor of baseline_sha <b7>" {
    local t
    t="$(_upstream_commit u1)"
    _merge_forward; _rebaseline                    # the passing run's baseline is the merged base commit
    _passed
    _fix src/fix.sh
    _set baseline_sha "$C0"                        # and the state's is back at the fork point
    _moved
    _mode
    _full "recorded baseline ${t:0:7} is not an ancestor of baseline_sha ${C0:0:7}"
}

@test "#1241 mode full: baseline_sha <b7> is not an ancestor of the pin" {
    _passed
    local t
    t="$(_upstream_commit u1)"
    git -C "$SOURCE_DIR" fetch -q origin           # the base moved on and nothing merged it
    _fix src/fix.sh
    _set baseline_sha "$t"
    _moved
    _mode
    _full "baseline_sha ${t:0:7} is not an ancestor of the pin"
}
