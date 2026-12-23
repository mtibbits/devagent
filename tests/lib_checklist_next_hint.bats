#!/usr/bin/env bats

load 'lib/bats-helpers'

setup() {
  setup_tmp_devagent_home
  CL="$BATS_TEST_TMPDIR/checklist.md"
  cat > "$CL" <<'EOF'
- [x]  0. pull
- [x]  2. draft
- [ ]  4. scope
- [ ]  5. improve
EOF
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/state.sh"
  source "$PLUGIN_ROOT/scripts/lib/issue-resolve.sh"
  source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
}

teardown() { teardown_tmp_devagent_home; }

@test "next_command returns the right slash command from the checklist" {
  run checklist_next_command "$CL"
  [ "$status" -eq 0 ]
  [ "$output" = "/devagent:scope" ]
  # #884: given the project and issue, the command names both
  run checklist_next_command "$CL" alpha Issue-7
  [ "$status" -eq 0 ]
  [ "$output" = "/devagent:scope alpha Issue-7" ]
}

@test "next_command returns 'done' when all steps are checked" {
  cat > "$CL" <<'EOF'
- [x]  0. pull
- [x]  2. draft
EOF
  run checklist_next_command "$CL"
  [ "$status" -eq 0 ]
  [ "$output" = "done" ]
}

@test "print_next_hint asks the question on stderr by default" {
  run checklist_print_next_hint "$CL"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Would you like to continue on to /devagent:scope?"* ]]
}

@test "print_next_hint stays silent when DEVAGENT_CHAIN_ACTIVE=1" {
  DEVAGENT_CHAIN_ACTIVE=1 run checklist_print_next_hint "$CL"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "print_next_hint announces workflow completion when done" {
  cat > "$CL" <<'EOF'
- [x]  0. pull
- [x]  2. draft
EOF
  run checklist_print_next_hint "$CL"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Workflow complete on this issue"* ]]
  [[ "$output" != *"Would you like to continue"* ]]
}

@test "print_next_hint asks with project and issue (#884)" {
  run checklist_print_next_hint "$CL" alpha Issue-7
  [ "$status" -eq 0 ]
  grep -qxF "Would you like to continue on to /devagent:scope alpha Issue-7?" <<<"$output"
}

# _hint_calls <scripts dir>: every call of checklist_print_next_hint outside its
# definition, one `<file>:<call>` per line.
_hint_calls() {
  grep -rnE '^[[:space:]]*checklist_print_next_hint([[:space:]]|$)' "$1" --include='*.sh' \
    | sed -E 's/:[0-9]+:[[:space:]]*/:/'
}

# _hint_unscoped <scripts dir>: the calls without exactly three quoted arguments,
# the last two a project and an issue variable.
_hint_unscoped() {
  _hint_calls "$1" \
    | grep -vE ':checklist_print_next_hint "[^"]+" "\$project" "\$issue_(arg|id)"$' || true
}

@test "census: every checklist_print_next_hint caller passes project and issue (#884)" {
  local bad copy="$BATS_TEST_TMPDIR/scripts"
  [ "$(_hint_calls "$PLUGIN_ROOT/scripts" | wc -l)" -eq 9 ]
  bad="$(_hint_unscoped "$PLUGIN_ROOT/scripts")"
  [ -z "$bad" ] || { echo "$bad" >&2; false; }
  # control: a planted one-argument call is caught
  mkdir -p "$copy"
  cp "$PLUGIN_ROOT/scripts/ship.sh" "$copy/"
  [ -z "$(_hint_unscoped "$copy")" ]
  printf 'checklist_print_next_hint "$issue_dir/checklist.md"\n' >> "$copy/ship.sh"
  [ "$(_hint_unscoped "$copy" | wc -l)" -eq 1 ]
}
