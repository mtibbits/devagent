#!/usr/bin/env bats
# #1318: scripts/scope-rules.sh, scope's one door to the split rules: a pending
# answer first, then waivers from the answered records, then R1, R2 and T1.
# Records are written by the real hold.sh and answer.sh.
bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/rounds-docs'

setup() {
  setup_tmp_devagent_home
  _toy
  sed -i -e 's/^- \[x\]  4\. scope/- [~]  4. scope/' -e 's/^- \[~\]  5\. improve/- [ ]  5. improve/' "$CK"
  Q="$BATS_TEST_TMPDIR/q.md"
}
teardown() { teardown_tmp_devagent_home; }

# _plan <prod> <tests> [<hours>]: a plan whose scope line has those figures.
_plan() { _plan_bins "prod: $1, tests: $2, docs: 0, other: 0" "${3:-3h}"; }
_plan_bins() {
  printf '%s\n' '# Issue-7' '' '## Scope evaluation' '' '### Size estimate' '- prose' \
    "- Estimate (scope): {est: ${2:-3h}, tok: ?, $1}" > "$D/imPlan.md"
}
# _threshold <toml line>...: keys of the project's own table.
_threshold() { printf '%s\n' "$@" >> "$DA_HOME/config.toml"; }

# The skill's own question blocks, so what the operator reads is what is tested.
_skill_q() {
  _block "$PLUGIN_ROOT/skills/core-scope/SKILL.md" "$1" | sed 's/<issue>/Issue-7/g' > "$Q"
  [ -s "$Q" ]
}
_split_q() { _skill_q '**The split question.**'; }
_retry_q() { _skill_q '**The threshold question.**'; }

_rules() { run --separate-stderr "$PLUGIN_ROOT/scripts/scope-rules.sh" toy Issue-7; }
_row() { ( _lib; checklist_step_state_by_name "$CK" scope ); }
_reason() { printf '%s\n' "$output" | sed -n 's/^reason: //p'; }
_acted() { "$PLUGIN_ROOT/scripts/checklist-log.sh" "$D" scope "acted on question $1 ($2)"; }
# _ask <reason> and _reply <NN> <option>: an in-session question, answered.
_ask() { run "$PLUGIN_ROOT/scripts/hold.sh" toy Issue-7 --step scope --reason "$1" --question-file "$Q"; [ "$status" -eq 3 ]; }
_reply() { "$PLUGIN_ROOT/scripts/answer.sh" toy Issue-7 "$1" "$2" --in-session; }
# _waive <NN>: hold on the rules that fire now, answer keep-whole, act on it.
_waive() { _split_q; _rules; _ask "$(_reason)"; _reply "$1" keep-whole; _acted "$1" keep-whole; }

@test "R1 over the threshold exits 5 and its reason names production" {
  _plan 1200 0
  _rules
  [ "$status" -eq 5 ]
  [ "$(_reason)" = "scope: R1 fired, production 1200 > 1000" ]
  [ -z "$stderr" ]
}

@test "a plan under both thresholds exits 0 with its log line, and the door writes nothing" {
  _plan 200 300
  local before; before="$(_snap)"
  _rules
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "log: size=prod:200 tests:300 docs:0 other:0 hours:3, flags=none" ]
  [ "$(_snap)" = "$before" ]
}

@test "an unacted scope answer exits 7 before the plan is read" {
  _plan 1200 0
  _split_q; _rules; _ask "$(_reason)"; _reply 01 keep-whole
  rm "$D/imPlan.md"
  _rules
  [ "$status" -eq 7 ]
  [ "$output" = "answer: questions/01-scope.md keep-whole" ]
}

@test "a keep-whole waiver outlives a re-draft and a newer answered retry record" {
  _plan 1200 0
  _waive 01
  _retry_q; _ask "scope: malformed threshold split_r1_prod_lines"; _reply 02 retry; _acted 02 retry
  _plan 1900 100
  _threshold 'split_r2_code_lines = 9000'
  _rules
  [ "$status" -eq 0 ]
  [[ "$output" == *"waived: R1 (questions/01-scope.md)"* ]]
  [[ "$output" == *$'\nflags: R1:waived\n'* ]]
}

@test "a waiver for R1 alone leaves R2 holding" {
  _plan 1200 0
  _waive 01
  _plan 1200 600
  _rules
  [ "$status" -eq 5 ]
  [ "$(_reason)" = "scope: R2 fired, production+tests 1800 >= 1500" ]
  _waive 02
  _rules
  [ "$status" -eq 0 ]
  [[ "$output" == *"flags=R1:waived,R2:waived" ]]
}

@test "one keep-whole on a two-rule reason waives both rules" {
  _plan 1200 600
  _split_q
  # Typed out, not relayed: records in the field hold this text, so a rewording
  # of scope-rules.py's reason must keep reading it.
  _ask "scope: R1 fired, production 1200 > 1000; R2 fired, production+tests 1800 >= 1500"
  _reply 01 keep-whole; _acted 01 keep-whole
  _rules
  [ "$status" -eq 0 ]
  [[ "$output" == *"waived: R1 (questions/01-scope.md)"* ]]
  [[ "$output" == *"waived: R2 (questions/01-scope.md)"* ]]
}

@test "a keep-whole log line with no record is no waiver" {
  _plan 1200 0
  _acted 01 keep-whole
  _rules
  [ "$status" -eq 5 ]
}

@test "an open keep-whole question is no waiver" {
  _plan 1200 0
  _split_q; _rules; _ask "$(_reason)"
  _rules
  [ "$status" -eq 5 ]
}

@test "a record whose By: is neither value, or whose option waives nothing, is no waiver" {
  _plan 1200 0
  _waive 01
  _rules; [ "$status" -eq 0 ]
  cp "$D/questions/01-scope.md" "$BATS_TEST_TMPDIR/good.md"
  sed -i 's/^By: .*/By:          scope/' "$D/questions/01-scope.md"
  _rules
  [ "$status" -eq 5 ]
  sed 's/^Option: .*/Option:      split-by-hand/' "$BATS_TEST_TMPDIR/good.md" > "$D/questions/01-scope.md"
  _rules
  [ "$status" -eq 5 ]
}

@test "a keep-whole record whose reason names no rule waives nothing, and the door names it" {
  local r
  _plan 1200 0
  _split_q
  for r in "reason: scope: R1 fired, production 1200 > 1000" "scope: R1 fired (production 1200 > 1000)"; do
    _ask "$r"; _reply 01 keep-whole; _acted 01 keep-whole
    _rules
    [ "$status" -eq 5 ]
    [ "${lines[-2]}" = "warning: questions/01-scope.md answers keep-whole, but its Reason: names no fired rule, so it waives nothing" ]
    rm -r "${D:?}/questions"
  done
  # It is said only while a rule holds.
  _ask "$r"; _reply 01 keep-whole; _acted 01 keep-whole
  _waive 02
  _rules
  [ "$status" -eq 0 ]
  [[ "$output" != *"warning:"* ]]
}

@test "a threshold in [defaults] decides when the project has none" {
  _plan 200 0
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" defaults.split_r1_prod_lines 100
  _rules
  [ "$status" -eq 5 ]
  [ "$(_reason)" = "scope: R1 fired, production 200 > 100" ]
}

@test "devagent override: 1,200 lines under commands/, skills/ and templates/ fire R1" {
  local bins
  printf '%s\n' '400 commands/a.md' '500 skills/b/SKILL.md' '300 templates/c.md' > "$D/listing.txt"
  bins="$("$PLUGIN_ROOT/scripts/size-bins.sh" total --issue-dir "$D" "$D/listing.txt")"
  _plan_bins "$bins"
  _rules
  [ "$status" -eq 0 ]
  printf '%s\n' 'bins = [' '  ["commands/**", "production"],' '  ["skills/**", "production"],' \
    '  ["templates/**", "production"],' ']' > "$DEVDOC/size-bins.toml"
  bins="$("$PLUGIN_ROOT/scripts/size-bins.sh" total --issue-dir "$D" "$D/listing.txt")"
  _plan_bins "$bins"
  _rules
  [ "$status" -eq 5 ]
  [ "$(_reason)" = "scope: R1 fired, production 1200 > 1000" ]
}

@test "a malformed project R1 exits 6 naming the key, the table and the value" {
  _plan 200 0
  _threshold 'split_r1_prod_lines = "1,000"'
  _rules
  [ "$status" -eq 6 ]
  [ "${lines[0]}" = 'threshold: split_r1_prod_lines in [project.toy] is malformed: "1,000"' ]
  [ "$(_reason)" = "scope: malformed threshold split_r1_prod_lines" ]
}

@test "a malformed T1 warns, uses 7 and does not hold" {
  _plan 200 0 8h
  _threshold 'split_t1_hours = 0'
  _rules
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: split_t1_hours in [project.toy] is malformed: 0; using 7 (shipped)"* ]]
  [[ "$output" == *"flags=T1" ]]
}

@test "a plan with no size line exits 3 with the size check's line" {
  printf '# Issue-7\n' > "$D/imPlan.md"
  _rules
  [ "$status" -eq 3 ]
  [ "$output" = "size absent: no structured estimate" ]
}

# _cannot: exit 1, nothing on stdout, one `scope-rules: cannot …` line.
_cannot() {
  _rules
  [ "$status" -eq 1 ] || return 1
  [ -z "$output" ] || return 1
  [ "$(grep -c '^scope-rules: cannot ' <<< "$stderr")" -eq 1 ]
}

@test "cannot tell exits 1: questions that cannot be listed, a quarantined issue, no plan, an unreadable config" {
  _plan 1200 0
  printf x > "$D/questions"
  _cannot
  rm "$D/questions"
  printf 'devagent-quarantine 1\n' > "$D/QUARANTINE"
  _cannot
  rm "$D/QUARANTINE"
  rm "$D/imPlan.md"
  _cannot
  _threshold 'split_r1_prod_lines = ['
  _cannot
}

@test "usage exits 2: arguments, a bad issue id, no such issue dir" {
  local -a args
  for args in "" "toy" "toy Issue-7 x" "toy ../Issue-7" "toy Issue-99"; do
    # shellcheck disable=SC2086 # split into words on purpose
    run --separate-stderr "$PLUGIN_ROOT/scripts/scope-rules.sh" $args
    [ "$status" -eq 2 ] || { echo "'$args' gave $status" >&2; return 1; }
    [ -z "$output" ]
  done
}

# ---- end to end, as the skill runs them -------------------------------------

@test "e2e unattended keep-whole: held, answered, acted on, complete with R1:waived" {
  _plan 1200 0
  _split_q; _rules
  DEVAGENT_UNATTENDED=1 run "$PLUGIN_ROOT/scripts/hold.sh" toy Issue-7 --step scope --reason "$(_reason)" --question-file "$Q"
  [ "$status" -eq 0 ]
  grep -qxF 'Kind:        question' "$D/STUCK"
  grep -qxF 'Step:        4 scope' "$D/STUCK"
  grep -qxF 'Reason:      scope: R1 fired, production 1200 > 1000' "$D/STUCK"
  [ "$(_row)" = "?" ]
  [ ! -e "$DEVDOC/Captures" ]
  "$PLUGIN_ROOT/scripts/answer.sh" toy Issue-7 keep-whole
  _rules
  [ "$status" -eq 7 ]
  _acted 01 keep-whole
  _rules
  [ "$status" -eq 0 ]
  [[ "$output" == *"flags=R1:waived" ]]
}

@test "e2e interactive keep-whole: asked with no STUCK, the reason in the record, complete in the same run" {
  _plan 1200 0
  _split_q; _rules
  local reason; reason="$(_reason)"
  _ask "$reason"
  [ ! -e "$D/STUCK" ]
  _reply 01 keep-whole
  grep -qxF "Reason:      $reason" "$D/questions/01-scope.md"
  _acted 01 keep-whole
  _rules
  [ "$status" -eq 0 ]
  [[ "$output" == *"flags=R1:waived" ]]
}

@test "e2e the skill's own hold line is one plain script call that stores the door's reason" {
  local cmd
  _plan 1200 600
  _split_q; _rules
  cmd="$(sed -n 's/^.*`\(bash "${CLAUDE_PLUGIN_ROOT}\/scripts\/scope-hold\.sh" .*\)`.*$/\1/p' "$PLUGIN_ROOT/skills/core-scope/SKILL.md")"
  # The skill's grant covers this shape only: a substitution or a pipe is refused.
  [ "$cmd" = 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/scope-hold.sh" "$PROJECT" <issue> <path>' ]
  cmd="${cmd//<issue>/Issue-7}"
  CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" PROJECT=toy run bash -c "${cmd//<path>/\"$Q\"}"
  [ "$status" -eq 3 ]
  grep -qxF "Reason:      $(_rules; _reason)" "$D/questions/01-scope.md"
}

@test "scope-hold.sh holds a malformed threshold too, and unattended it exits 0 as hold.sh does" {
  _plan 200 0
  _threshold 'split_r1_prod_lines = 0'
  _retry_q
  DEVAGENT_UNATTENDED=1 run "$PLUGIN_ROOT/scripts/scope-hold.sh" toy Issue-7 "$Q"
  [ "$status" -eq 0 ]
  grep -qxF 'Reason:      scope: malformed threshold split_r1_prod_lines' "$D/STUCK"
}

@test "scope-hold.sh exits 4 with the door's lines when nothing holds, and writes nothing" {
  local before
  _split_q
  _plan 200 0
  before="$(_snap)"
  run --separate-stderr "$PLUGIN_ROOT/scripts/scope-hold.sh" toy Issue-7 "$Q"
  [ "$status" -eq 4 ]
  [ -z "$output" ]
  [[ "$stderr" == *"flags: none"* ]]
  [[ "$stderr" == *"scope-hold: nothing to hold: scope-rules.sh exited 0"* ]]
  [ "$(_snap)" = "$before" ]
  _plan 1200 0
  _rules; _ask "$(_reason)"; _reply 01 keep-whole
  run --separate-stderr "$PLUGIN_ROOT/scripts/scope-hold.sh" toy Issue-7 "$Q"
  [ "$status" -eq 4 ]
  [[ "$stderr" == *"answer: questions/01-scope.md keep-whole"* ]]
  [[ "$stderr" == *"scope-rules.sh exited 7"* ]]
  run "$PLUGIN_ROOT/scripts/scope-hold.sh" toy Issue-7
  [ "$status" -eq 2 ]
}

@test "e2e split-by-hand: marked once with the record, and an over-threshold plan holds again" {
  _plan 1200 0
  _split_q; _rules; _ask "$(_reason)"; _reply 01 split-by-hand
  _acted 01 split-by-hand
  "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --name scope "$D" "split by hand (questions/01-scope.md)"
  [ "$(_row)" = "!" ]
  grep -qxF 'Reason:      split by hand (questions/01-scope.md)' "$D/STUCK"
  "$PLUGIN_ROOT/scripts/checklist-unstuck.sh" --in-progress "$D"
  _rules
  [ "$status" -eq 5 ]
}

@test "e2e retry: a malformed threshold holds until the config is fixed" {
  _plan 200 0
  _threshold 'split_r2_code_lines = 0'
  _retry_q; _rules
  [ "$status" -eq 6 ]
  _ask "$(_reason)"; _reply 01 retry; _acted 01 retry
  _rules
  [ "$status" -eq 6 ]
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.toy.split_r2_code_lines 1500
  _rules
  [ "$status" -eq 0 ]
}

@test "e2e a re-scope of a done row reopens it and holds" {
  _plan 1200 0
  "$PLUGIN_ROOT/scripts/checklist-mark.sh" --by-name "$D" scope x
  _split_q; _rules
  [ "$status" -eq 5 ]
  local reason; reason="$(_reason)"
  DEVAGENT_UNATTENDED=1 run "$PLUGIN_ROOT/scripts/hold.sh" toy Issue-7 --step scope --reason "$reason" --question-file "$Q"
  [ "$status" -eq 2 ]
  [[ "$output" == *"refused (step-done)"* ]]
  "$PLUGIN_ROOT/scripts/checklist-mark.sh" --by-name "$D" scope '~'
  DEVAGENT_UNATTENDED=1 run "$PLUGIN_ROOT/scripts/hold.sh" toy Issue-7 --step scope --reason "$reason" --question-file "$Q"
  [ "$status" -eq 0 ]
  [ "$(_row)" = "?" ]
}
