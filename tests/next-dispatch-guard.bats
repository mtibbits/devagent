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
  [ "${BASH_REMATCH[1]}" = "$4" ] && [ "${BASH_REMATCH[2]}" = "$1" ] && [ "${BASH_REMATCH[3]}" = "$2" ] \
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
  [[ "$lead" == *'`→ Run /devagent:<this step> <project> <issue>`'* ]]
  [[ "$lead" == *'/scripts/next.sh'* ]]
  [[ "$lead" == *'`libexec/long-run.sh`'* ]]
  [[ "$lead" == *'no operator message since'* ]]
}

# _tree — a copied tree whose commit.sh is a stub (the in-process script
# step): with STUB_HOLD it appends that file to the tracker's events (a hold
# appearing while the step runs); with STUB_MARK it writes the marker into $D;
# it always marks row 12. Issue-7's checklist is rewritten so commit is next and
# draftmr (skill-backed) follows it.
_tree() {
  root="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$root"
  cp -r "$PLUGIN_ROOT/scripts" "$root/scripts"
  cp -r "$PLUGIN_ROOT/templates" "$root/templates"
  cat > "$root/scripts/commit.sh" <<'STUB'
#!/usr/bin/env bash
if [ -n "${STUB_HOLD:-}" ]; then cat "$STUB_HOLD" >> "$QB_DIR/events.tsv"; fi
if [ -n "${STUB_MARK:-}" ]; then
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#7\nreason screen\nevent ? ?\n' > "$D/QUARANTINE"
fi
sed -i 's/^- \[ \] 12\. commit$/- [x] 12. commit/' "$D/checklist.md"
echo STUB-COMMIT
exit 0
STUB
  chmod +x "$root/scripts/commit.sh"
  cat > "$D/checklist.md" <<'CL'
# Checklist — Issue-7

Template: standard

## Revision 1

- [x] 0. pull
- [x] 2. draft
- [x] 4. scope
- [x] 8. branch
- [ ] 12. commit
- [ ] 14. draftmr
- [ ] 24. cleanup

## Log
CL
}

# _hold — the tracker hold record, staged aside in hold.tsv.
_hold() {
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  mv "$QB_DIR/events.tsv" "$QB_DIR/hold.tsv"
}

# _no_draftmr — no tier line, header, Run line or CHAIN: for the skill step.
_no_draftmr() {
  [[ "$output" != *"step 14 (draftmr)"* ]] || { echo "draftmr printed: $output" >&2; return 1; }
  [[ "$output" != *"→ Run"* ]] && [[ "$output" != *"CHAIN:"* ]]
}

@test "reguard: a hold staged during an in-process script step refuses 11 before the skill dispatch" {
  qf_policy separate
  _tree
  _hold
  printf '\n[project.wid.step_models]\nthinking = "opus"\n' >> "$DA_HOME/config.toml"
  run --separate-stderr env D="$D" STUB_HOLD="$QB_DIR/hold.tsv" bash "$root/scripts/next.sh" wid
  [ "$status" -eq 11 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$output" == *"dispatch: wid/Issue-7 — step 12 (commit), script-backed"* ]]
  [[ "$output" == *STUB-COMMIT* ]]
  _no_draftmr
  grep -qx -- '- \[x\] 12. commit' "$D/checklist.md"
  grep -qx -- '- \[ \] 14. draftmr' "$D/checklist.md"
  [ "$(sed -n 3p "$D/QUARANTINE")" = "reason tracker" ]
  [ "$(sed -n 4p "$D/QUARANTINE")" = "event 2026-11-02T10:00:00Z 5" ]
  [ "$(qf_calls | tr '\n' ' ')" = "whoami events whoami events " ] || { qf_calls >&2; return 1; }
  local want="$stderr"
  run --separate-stderr "$PLUGIN_ROOT/scripts/quarantine-check.sh" wid Issue-7
  [ "$status" -eq 11 ]
  [ "$stderr" = "$want" ]
}

@test "reguard: a tracker read failing at the reguard refuses 10 before the skill dispatch" {
  qf_policy separate
  _tree
  echo 1 > "$QB_DIR/events.2.rc"
  run --separate-stderr env D="$D" bash "$root/scripts/next.sh" wid
  [ "$status" -eq 10 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == *"try later (exit 10)"* ]]
  [[ "$output" == *STUB-COMMIT* ]]
  _no_draftmr
  [ ! -e "$D/QUARANTINE" ]
}

@test "reguard: out of trust scope a marker written during the script step refuses 11" {
  _tree
  run --separate-stderr env D="$D" STUB_MARK=1 bash "$root/scripts/next.sh" wid
  [ "$status" -eq 11 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$output" == *STUB-COMMIT* ]]
  _no_draftmr
  [ -z "$(qf_calls)" ] || { qf_calls >&2; return 1; }
}

@test "reguard: with no hold the skill dispatch follows a second tracker read" {
  qf_policy separate
  _tree
  run --separate-stderr env D="$D" bash "$root/scripts/next.sh" wid
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$output" == *STUB-COMMIT* ]]
  _pin_dispatch wid Issue-7 14 draftmr
  [ "$(qf_calls | tr '\n' ' ')" = "whoami events whoami events " ] || { qf_calls >&2; return 1; }
}

@test "reguard: a first-iteration skill dispatch reads the tracker once" {
  qf_policy separate
  _tree
  sed -i 's/^- \[ \] 12\. commit$/- [x] 12. commit/' "$D/checklist.md"
  run --separate-stderr env D="$D" bash "$root/scripts/next.sh" wid
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$output" != *STUB-COMMIT* ]]
  _pin_dispatch wid Issue-7 14 draftmr
  [ "$(qf_calls | tr '\n' ' ')" = "whoami events " ] || { qf_calls >&2; return 1; }
}

# _guard_calls — the guard-shaped call lines on stdin, leading whitespace
# stripped, one per line: the whole call, so argument drift shows too.
_guard_calls() {
  grep -E '^[[:space:]]*[a-z_]*(guard|_check)[a-z_]*( |$)' | sed -E 's/^[[:space:]]+//' || true
}

@test "reguard: dispatch_reguard re-runs every entry guard of main except the scope guard" {
  local main helper
  main="$(awk '/^main\(\) \{/{on=1} on && /^  while :; do$/{exit} on' "$PLUGIN_ROOT/scripts/next.sh" \
    | _guard_calls | grep -v '^active_guard_scope' | tr '\n' '|')"
  # The helper's $1 is main's $project and its $2 the dispatched issue, which
  # main's guard was given as $issue_arg (#884); both call sites pass them.
  [ "$(grep -cF 'dispatch_reguard "$project" "$active"' "$PLUGIN_ROOT/scripts/next.sh")" -eq 2 ]
  helper="$(awk '/^dispatch_reguard\(\) \{/{on=1; next} on && /^\}/{exit} on' "$PLUGIN_ROOT/scripts/next.sh" \
    | _guard_calls | sed 's/"\$1"/"$project"/g; s/"\$2"/"$issue_arg"/g' | tr '\n' '|')"
  # positive control: main's entry guards, exactly, arguments included
  [ "$main" = 'trust_entry_check "next" "$project"|quarantine_guard "next" "$project" "$issue_arg"|' ] || { echo "main: $main" >&2; return 1; }
  [ -n "$helper" ] || { echo "no dispatch_reguard guard calls" >&2; return 1; }
  [ "$helper" = "$main" ] || { echo "helper: $helper main: $main" >&2; return 1; }
}

# _mark <issue>: the quarantine marker, out of trust scope.
_mark() {
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#%s\nreason screen\nevent ? ?\n' "${1#Issue-}" \
    > "$DEVDOC/$1/QUARANTINE"
}

@test "guard: next judges the dispatched issue, not the slot's (#884)" {
  # the slot names Issue-7; the fixture parks Issue-8, which next would refuse
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/state/wid.toml" parked.Issue-8
  _mark Issue-8
  run --separate-stderr "$PLUGIN_ROOT/scripts/next.sh" wid Issue-8
  [ "$status" -eq 11 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$output" != *"dispatch:"* ]]
  rm "$DEVDOC/Issue-8/QUARANTINE"
  _mark Issue-7
  run --separate-stderr "$PLUGIN_ROOT/scripts/next.sh" wid Issue-8
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$output" == *"dispatch: wid/Issue-8 "* ]]
  run --separate-stderr "$PLUGIN_ROOT/scripts/next.sh" wid
  [ "$status" -eq 11 ]
}

@test "guard: a slot moved between the guard and the read is re-guarded (#884)" {
  _tree
  _mark Issue-8
  # The slot moves right after the entry guard judged Issue-7: active_guard_scope
  # is the first call after it.
  cat >> "$root/scripts/lib/active.sh" <<SHIM
active_guard_scope() {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/state/wid.toml" active_issue '"Issue-8"'
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/state/wid.toml" issue_dir '"$DEVDOC/Issue-8"'
}
SHIM
  run --separate-stderr env D="$D" bash "$root/scripts/next.sh" wid
  [ "$status" -eq 11 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == *"widgets#8"* ]]
  [[ "$output" != *"dispatch:"* ]]
}

@test "docs: FR-91 names the next.sh dispatch exception (#1228)" {
  local req
  req="$(tr '\n' ' ' < "$PLUGIN_ROOT/docs/requirements.md" | tr -s ' ')"
  [[ "$req" == *"FR-91: Every skill-backed step first checks"* ]]
  [[ "$req" == *"loaded straight from next.sh's skill-backed dispatch line"* ]]
  [[ "$req" == *"with no operator message or tool call in between"* ]]
}
