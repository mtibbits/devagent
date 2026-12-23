#!/usr/bin/env bats

load 'lib/bats-helpers'
load 'lib/hold-fixture'

setup() {
  setup_tmp_devagent_home
  ISSUE_DIR="$DA_HOME/Issue-1"
  "$PLUGIN_ROOT/scripts/checklist-init.sh" "$ISSUE_DIR"
  "$PLUGIN_ROOT/scripts/checklist-mark.sh" "$ISSUE_DIR" 0 x >/dev/null
}
teardown() { teardown_tmp_devagent_home; }

@test "stuck marks current step ! and writes STUCK file" {
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" "$ISSUE_DIR" "needs help with X"
  [ "$status" -eq 0 ]
  [ -f "$ISSUE_DIR/STUCK" ]
  run grep -E '^- \[!\]  2\. draft' "$ISSUE_DIR/checklist.md"
  [ "$status" -eq 0 ]
  run grep 'Reason:' "$ISSUE_DIR/STUCK"
  [[ "$output" == *"needs help with X"* ]]
}

@test "stuck refuses when checklist already done" {
  for s in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24; do
    "$PLUGIN_ROOT/scripts/checklist-mark.sh" "$ISSUE_DIR" "$s" x >/dev/null
  done
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" "$ISSUE_DIR" "why"
  [ "$status" -ne 0 ]
}

@test "#782 checklist-stuck --step marks the named row, not the current one" {
  for s in 2 4 5 6 7; do "$PLUGIN_ROOT/scripts/checklist-mark.sh" "$ISSUE_DIR" "$s" x >/dev/null; done
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --step 19 mergetoall "$ISSUE_DIR" "CI FAILED: x"
  [ "$status" -eq 0 ]
  grep -qE '^- \[!\] 19\. mergetoall' "$ISSUE_DIR/checklist.md"
  grep -qE '^- \[ \]  8\. branch' "$ISSUE_DIR/checklist.md"           # the current step is untouched
  grep -q '^Step:        19 mergetoall' "$ISSUE_DIR/STUCK"
  grep -q '^Reason:      CI FAILED: x' "$ISSUE_DIR/STUCK"
}

@test "#782 checklist-stuck --step refuses a row the checklist lacks" {
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --step 99 mergetoall "$ISSUE_DIR" "why"
  [ "$status" -ne 0 ]
  [ ! -e "$ISSUE_DIR/STUCK" ]
}

@test "#782 checklist-stuck --step refuses a row whose name differs (#558 guard)" {
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --step 18 mergetoall "$ISSUE_DIR" "why"
  [ "$status" -ne 0 ]
  [[ "$output" == *"refusing to mark step 18 as 'mergetoall'"* ]]
  grep -qE '^- \[ \] 18\. ship' "$ISSUE_DIR/checklist.md"
  [ ! -e "$ISSUE_DIR/STUCK" ]
}

@test "#782 checklist-stuck --step without a name is a usage error" {
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --step 19
  [ "$status" -eq 2 ]
  [[ "$output" == *"--step needs a step number and name"* ]]
}

@test "#885 checklist-stuck --name marks the named row, not the current one" {
  for s in 2 4 5 6 7 8 9 10 11 12 13; do "$PLUGIN_ROOT/scripts/checklist-mark.sh" "$ISSUE_DIR" "$s" x >/dev/null; done
  "$PLUGIN_ROOT/scripts/checklist-mark.sh" "$ISSUE_DIR" 19 ' ' >/dev/null
  grep -qE '^- \[ \] 14\. draftmr' "$ISSUE_DIR/checklist.md"           # 14 is current
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --name mergetoall "$ISSUE_DIR" "CI FAILED: x"
  [ "$status" -eq 0 ]
  grep -qE '^- \[!\] 19\. mergetoall' "$ISSUE_DIR/checklist.md"
  grep -qE '^- \[ \] 14\. draftmr' "$ISSUE_DIR/checklist.md"           # the current step is untouched
  grep -q '^Step:        19 mergetoall' "$ISSUE_DIR/STUCK"
  grep -q '^Reason:      CI FAILED: x' "$ISSUE_DIR/STUCK"
}

@test "#885 checklist-stuck --name dies on an absent row, checklist byte-identical" {
  # A checklist scaffolded before #885 has no mergemr row.
  sed -i -E '/^- \[.\] +20\. mergemr$/d' "$ISSUE_DIR/checklist.md"
  cp "$ISSUE_DIR/checklist.md" "$BATS_TEST_TMPDIR/before.md"
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --name mergemr "$ISSUE_DIR" "why"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no step named 'mergemr' in $ISSUE_DIR/checklist.md"* ]]
  cmp -s "$BATS_TEST_TMPDIR/before.md" "$ISSUE_DIR/checklist.md"
  [ ! -e "$ISSUE_DIR/STUCK" ]
}

@test "#885 checklist-stuck --name without a name is a usage error" {
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --name
  [ "$status" -eq 2 ]
  [[ "$output" == *"--name needs a step name"* ]]
}

@test "#1339 --unattended-only without the marker writes nothing and exits 0" {
  local before
  before="$(DEVDOC="$ISSUE_DIR" _snap)"
  run env -u DEVAGENT_UNATTENDED "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --unattended-only --name prune "$ISSUE_DIR" "why"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # An empty marker is no marker.
  DEVAGENT_UNATTENDED="" run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --name prune --unattended-only "$ISSUE_DIR" "why"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(DEVDOC="$ISSUE_DIR" _snap)" = "$before" ]
  # No checklist: still nothing to mark, still exit 0.
  rm "$ISSUE_DIR/checklist.md"
  before="$(DEVDOC="$ISSUE_DIR" _snap)"
  run env -u DEVAGENT_UNATTENDED "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --unattended-only "$ISSUE_DIR" "why"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(DEVDOC="$ISSUE_DIR" _snap)" = "$before" ]
}

@test "#1339 --unattended-only with the marker marks the named step" {
  DEVAGENT_UNATTENDED=1 run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --unattended-only --name prune "$ISSUE_DIR" "no triage: run improve"
  [ "$status" -eq 0 ]
  grep -qE '^- \[!\]  6\. prune' "$ISSUE_DIR/checklist.md"
  grep -qE '^- \[ \]  2\. draft' "$ISSUE_DIR/checklist.md"             # the current step is untouched
  grep -q '^Step:        6 prune' "$ISSUE_DIR/STUCK"
  grep -q '^Reason:      no triage: run improve' "$ISSUE_DIR/STUCK"
  grep -q '  prune: STUCK: no triage: run improve$' "$ISSUE_DIR/checklist.md"
}

@test "#1339 --unattended-only keeps the argument errors" {
  local before m
  before="$(DEVDOC="$ISSUE_DIR" _snap)"
  for m in "" 1; do
    DEVAGENT_UNATTENDED="$m" run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --unattended-only --unattended-only "$ISSUE_DIR" "why"
    [ "$status" -eq 2 ] || { echo "twice, marker '$m': $status" >&2; return 1; }
    [[ "$output" == *"--unattended-only given twice"* ]]
    DEVAGENT_UNATTENDED="$m" run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --unattended-only --bogus "$ISSUE_DIR" "why"
    [ "$status" -eq 2 ] || { echo "unknown option, marker '$m': $status" >&2; return 1; }
    [[ "$output" == *"unknown option --bogus"* ]]
    DEVAGENT_UNATTENDED="$m" run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --unattended-only "$ISSUE_DIR"
    [ "$status" -eq 2 ] || { echo "no reason, marker '$m': $status" >&2; return 1; }
    [[ "$output" == usage:* ]]
  done
  [ "$(DEVDOC="$ISSUE_DIR" _snap)" = "$before" ]
}

@test "#1339 --unattended-only leaves a STUCK that is already there" {
  local before
  printf 'the report\n' > "$BATS_TEST_TMPDIR/body"
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --name review --kind watchdog --body-file "$BATS_TEST_TMPDIR/body" "$ISSUE_DIR" "first"
  [ "$status" -eq 0 ]
  before="$(DEVDOC="$ISSUE_DIR" _snap)"
  DEVAGENT_UNATTENDED=1 run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --unattended-only --name quality "$ISSUE_DIR" "second"
  [ "$status" -eq 0 ] || { echo "rc=$status $output" >&2; return 1; }
  [[ "$output" == *"left as it is"*"$ISSUE_DIR/STUCK"* ]]
  [ "$(DEVDOC="$ISSUE_DIR" _snap)" = "$before" ]
  # Without the option a call still replaces it.
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --name quality "$ISSUE_DIR" "second"
  [ "$status" -eq 0 ]
  grep -q '^Reason:      second' "$ISSUE_DIR/STUCK"
}

@test "#1339 --unattended-only writes a reason of several lines as one" {
  DEVAGENT_UNATTENDED=1 run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --unattended-only --name prune "$ISSUE_DIR" $'fatal: no tree\nredraft.sh: refused'
  [ "$status" -eq 0 ] || { echo "rc=$status $output" >&2; return 1; }
  grep -q '^Reason:      fatal: no tree redraft.sh: refused' "$ISSUE_DIR/STUCK"
  grep -q '  prune: STUCK: fatal: no tree redraft.sh: refused$' "$ISSUE_DIR/checklist.md"
}

@test "#1339 --unattended-only leaves an operator question alone" {
  _toy
  _question_stuck improve 5
  cp "$D/STUCK" "$BATS_TEST_TMPDIR/before"
  DEVAGENT_UNATTENDED=1 run "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --unattended-only --name improve "$D" "why"
  [ "$status" -eq 12 ]
  cmp "$BATS_TEST_TMPDIR/before" "$D/STUCK"
  grep -qE '^- \[~\]  5\. improve' "$CK"
}

@test "#1339 the command doc and the script usage name --unattended-only" {
  local doc="$PLUGIN_ROOT/commands/checklist-stuck.md"
  run "$PLUGIN_ROOT/scripts/checklist-stuck.sh"
  [[ "$output" == *"[--unattended-only]"* ]]
  grep -E '^argument-hint:' "$doc" | grep -qF -- '[--unattended-only]'
  grep -E '^Run `bash' "$doc" | grep -qF -- '[--unattended-only]'
}
