#!/usr/bin/env bats
# tests/next-dispatch-guard.bats — #1228: the skill-backed dispatch grammar that
# the 17 step commands' lead keys on (a command loaded straight from a matching
# next.sh dispatch skips its own quarantine-check.sh), and next.sh's re-guard
# before a skill-backed dispatch that follows an in-process script step.
# Method for the re-guard legs (tests/watchdog-dispatch.bats): the REAL next.sh
# runs from a copied tree in which the one script-backed step used here
# (commit) is a stub, so no real commit runs.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'
load 'lib/dispatch-grammar'

ID=0f8fad5b-d9cb-469f-a165-70867728950e

setup() {
  qf_project
  D="$DEVDOC/Issue-7"
}

teardown() { teardown_tmp_devagent_home; }

# _pin_dispatch <project> <issue> <n> <step> — the last `dispatch: ` line is
# the skill-backed line for these four, exactly one dispatch line is
# skill-backed, and the first later line that is not a `long-run: ` line is its
# `→ Run` line, with at most one `long-run: ` line between them.
_pin_dispatch() {
  local i last=-1 skill=0 j wraps=0
  for i in "${!lines[@]}"; do
    [[ "${lines[$i]}" == "dispatch: "* ]] || continue
    last=$i
    [[ "${lines[$i]}" == *", skill-backed" ]] && skill=$((skill + 1))
  done
  (( last >= 0 )) || { echo "no dispatch line in: $output" >&2; return 1; }
  [[ "${lines[$last]}" =~ $DISPATCH_RE ]] || { echo "not the grammar: ${lines[$last]}" >&2; return 1; }
  [ "${BASH_REMATCH[1]}" = "$1" ] && [ "${BASH_REMATCH[2]}" = "$2" ] \
    && [ "${BASH_REMATCH[3]}" = "$3" ] && [ "${BASH_REMATCH[4]}" = "$4" ] \
    || { echo "captures: ${BASH_REMATCH[*]:1}" >&2; return 1; }
  [ "$skill" -eq 1 ] || { echo "skill-backed dispatch lines: $skill" >&2; return 1; }
  j=$((last + 1))
  while [[ "${lines[$j]:-}" == "long-run: "* ]]; do wraps=$((wraps + 1)); j=$((j + 1)); done
  (( wraps <= 1 )) || { echo "long-run lines: $wraps" >&2; return 1; }
  WRAPS=$wraps
  [[ "${lines[$j]:-}" =~ $RUN_RE ]] || { echo "after the header: ${lines[$j]:-}" >&2; return 1; }
  [ "${BASH_REMATCH[1]}" = "$4" ] && [ "${BASH_REMATCH[2]}" = "$1" ] \
    || { echo "run captures: ${BASH_REMATCH[*]:1}" >&2; return 1; }
}

@test "grammar: explicit project - the skill-backed dispatch line and its Run line" {
  run --separate-stderr "$PLUGIN_ROOT/scripts/next.sh" wid
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  _pin_dispatch wid Issue-7 4 scope
  [ "$WRAPS" -eq 0 ]
}

@test "grammar: pointer-resolved project - the same two lines" {
  cat >> "$DA_HOME/config.toml" <<CFG

[project.other]
source_dir = "$BATS_TEST_TMPDIR/other"
devdoc_dir = "$BATS_TEST_TMPDIR/devDoc/other"
CFG
  mkdir -p "$BATS_TEST_TMPDIR/other"
  printf 'active_project = "wid"\n' > "$DA_HOME/state/_active.toml"
  cd "$BATS_TEST_TMPDIR/wid"
  run --separate-stderr "$PLUGIN_ROOT/scripts/next.sh"
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  _pin_dispatch wid Issue-7 4 scope
}

@test "grammar: DEVAGENT_ACTIVE_ISSUE pin - the line names the pinned issue" {
  sed -i 's/^- \[x\] 2\. draft$/- [ ] 2. draft/' "$DEVDOC/Issue-8/checklist.md"
  run --separate-stderr env DEVAGENT_ACTIVE_ISSUE=Issue-8 "$PLUGIN_ROOT/scripts/next.sh" wid
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  _pin_dispatch wid Issue-8 2 draft
  grep -qx 'active_issue = "Issue-7"' "$DA_HOME/state/wid.toml"
}

@test "grammar: under the watchdog wrap the Run line follows the one long-run line" {
  run --separate-stderr env DEVAGENT_UNATTENDED=1 DEVAGENT_WATCHDOG_WRAP=1 "CLAUDE_CODE_SESSION_ID=$ID" \
    "$PLUGIN_ROOT/scripts/next.sh" wid
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  _pin_dispatch wid Issue-7 4 scope
  [ "$WRAPS" -eq 1 ]
}

@test "grammar: the step-command lead quotes the pinned dispatch grammar" {
  local lead
  lead="$(awk '/^## Workflow/{on=1; next} on && NF {print; exit}' "$PLUGIN_ROOT/commands/draftmr.md")"
  [[ "$lead" == *'`dispatch:`'* ]]
  [[ "$lead" == *'`, skill-backed`'* ]]
  [[ "$lead" == *'`→ Run /devagent:<this step> <project>`'* ]]
  [[ "$lead" == *'/scripts/next.sh'* ]]
  [[ "$lead" == *'`libexec/long-run.sh`'* ]]
  [[ "$lead" == *'no operator message since'* ]]
}
