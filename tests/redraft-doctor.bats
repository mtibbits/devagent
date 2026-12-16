#!/usr/bin/env bats
# tests/redraft-doctor.bats — #929: after scripts/redraft.sh sets draft, scope
# and improve pending, doctor's step-coherence check (#329) still passes: the
# re-draft clears the step pointer, as revise does (tests/revise.bats).
# Not tagged for Git Bash: it runs doctor.sh, which no tagged file runs.

load 'helpers/fixtures'
# doctor.sh shells out to `claude plugin list` (#585).
. "${BATS_TEST_DIRNAME}/lib/doctor-harness.bash"

setup() {
  fixture_init volk Issue-676
  cat >"$FIX_ISSUE_DIR/checklist.md" <<'EOF'
# Issue — Workflow checklist

Template: standard
Active revision: 1

## Revision 1

- [x]  0. pull
- [x]  2. draft
- [x]  4. scope
- [~]  5. improve
- [ ]  6. prune

## Log
- 2026-12-12 09:00  round: improve run 1; tripped; rounds 1/3; subject 1111111111111111111111111111111111111111111111111111111111111111; 14 bugs
EOF
  printf '# Plan\n' > "$FIX_ISSUE_DIR/imPlan.md"
  python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" set-int "$FIX_STATE_FILE" last_step 4
  python3 "$DEVAGENT_ROOT/scripts/lib/_toml.py" set "$FIX_STATE_FILE" last_step_name '"scope"'
}

@test "doctor's step-coherence check passes after redraft" {
  run env HOME="$HOME" DEVAGENT_ROOT="$DEVAGENT_ROOT" bash "$DEVAGENT_ROOT/scripts/redraft.sh" volk Issue-676
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output" >&2; return 1; }
  stub_claude_cli enabled
  run "$DEVAGENT_ROOT/scripts/doctor.sh" volk
  # An empty step name makes doctor skip the check (#414); without step 3
  # the check fails on last_step_name=scope.
  [[ "$output" == *"state coherence (Issue-676)"* ]] || { echo "$output" >&2; return 1; }
  [[ "$output" != *"last_step_name=scope"* ]]
}
