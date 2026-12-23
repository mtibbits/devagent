#!/usr/bin/env bats
# tests/doctor-size-bins.bats — #937: doctor checks each project's line-bin
# override <devdoc>/size-bins.toml through `size-bins.sh check --devdoc`.
# Untagged like every doctor test file: the doctor harness is unproven under Git Bash.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/doctor-harness'

setup() {
  setup_tmp_devagent_home
  seed_doctor_project
  stub_claude_cli enabled   # the quiet state: no live `claude plugin list` (#585)
  FIX="$PLUGIN_ROOT/tests/fixtures/size-bins"
}

teardown() { teardown_tmp_devagent_home; }

@test "doctor: a malformed size-bins.toml fails naming the entry" {
  cp "$FIX/malformed-bad-bin.toml" "$DA_HOME/fake-devdoc/size-bins.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh"
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | grep -qxF -- "  FAIL size-bins.toml — size-bins.toml is malformed: $DA_HOME/fake-devdoc/size-bins.toml: bins[1]: bin 'prd' is not production, tests, docs or other"
  [ "${lines[-1]}" = "FAIL (1 error(s))" ]
}

@test "doctor: a valid size-bins.toml reports ok and adds no failure" {
  cp "$FIX/devagent.toml" "$DA_HOME/fake-devdoc/size-bins.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -qxF -- "  OK   size-bins.toml: 7 entries"
}

@test "doctor: an absent size-bins.toml prints no size-bins line" {
  run "$PLUGIN_ROOT/scripts/doctor.sh"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c 'size-bins')" -eq 0 ]
}
