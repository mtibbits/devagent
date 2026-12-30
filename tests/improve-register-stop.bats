#!/usr/bin/env bats
# tests/improve-register-stop.bats — #1355: improve's stop on a report that says
# the pothole register was not read whole, played as commands/improve.md writes it
# through the real scripts: the lint's register=partial, redraft.sh --retire
# improve, then checklist-stuck.sh --unattended-only. Also the reports adopted
# before the register line existed. The prose itself is pinned in
# tests/improve-rounds-docs.bats.
# Not tagged for Git Bash: tests/improve-rounds.bats runs the same scripts there.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'helpers/improve-rounds'   # setup, the played steps and the fixtures

PART='Pothole register: not read whole: the Read was refused'
REASON="the pothole register was not read whole (the Read was refused): clear the cause"

# _partial <run>: a first run whose checker read only part of the register, adopted.
_partial() {
  REG="$PART" _rep "$D/analysis/$TODAY-improve-run$1.candidate.md" subagent 2
  _adopt "$1" subagent full
  [ "$BUGS" = 2 ]
  [ "$REG_TOKEN" = 'register=partial' ]
}

_retire() { run --separate-stderr "$S/redraft.sh" toy Issue-7 --retire improve; }

# _stuck <reason>: the stop's line, in the caller's mode.
_stuck() { run --separate-stderr "$S/checklist-stuck.sh" --unattended-only --name improve "$D" "$1; then /devagent:unstuck toy"; }

_rounds() { grep -cE '^- [0-9-]+ [0-9:]+  round: ' "$CK" || true; }

# _relint: the resume's lint of run 1's adopted report (step 4).
_relint() { run --separate-stderr "$S/dispatch-lint.sh" "$D/analysis/$TODAY-improve-run1.md" subagent --class improve --kind full --adopted; }

@test "#1355 a partial first run is retired and the next dispatch is a first run" {
  local f="$D/analysis/$TODAY-improve-run1.md" before
  _status
  before="$output"
  [ "$before" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ]
  _partial 1
  cp "$f" "$BATS_TEST_TMPDIR/report.md"
  _retire
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
  [ "$output" = "$D/analysis/rejected/$TODAY-improve-run1-retired1.md" ]
  cmp "$output" "$BATS_TEST_TMPDIR/report.md"
  [ ! -e "$f" ]
  _status
  [ "$output" = "$before" ]
  [ "$(_rounds)" -eq 0 ]
  # Its whole read is adopted under the same run number, and recorded.
  _rep "$D/analysis/$TODAY-improve-run1.candidate.md" subagent 2
  _adopt 1 subagent full
  [ -z "$REG_TOKEN" ]
  _record "$BUGS"
  [ "$output" = "run=1 rounds=0 allowance=3" ]
}

@test "#1358 a report whose matcher failed twice is retired like a partial read" {
  export DEVAGENT_UNATTENDED=1
  local why='the matcher failed twice: wrong-code bad-line'
  PART="Pothole register: not read whole: $why" _partial 1
  _retire
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
  [ "$output" = "$D/analysis/rejected/$TODAY-improve-run1-retired1.md" ]
  _stuck "the pothole register was not read whole ($why): clear the cause, see $output"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
  grep -qF "($why): clear the cause" "$D/STUCK"
  _status
  [ "$output" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ]
  # The entry names this case, and the lint would not take an unfilled reason.
  tr -s '[:space:]' ' ' < "$PLUGIN_ROOT/commands/improve.md" | grep -qF 'or the matcher failed twice'
  REG='Pothole register: not read whole: the matcher failed twice: <reason>' \
    _rep "$D/analysis/$TODAY-improve-run1.candidate.md" subagent 2
  run "$S/dispatch-lint.sh" "$D/analysis/$TODAY-improve-run1.candidate.md" subagent --class improve --kind full
  [ "$status" -eq 1 ]
}

@test "#1355 unattended, the partial stop leaves a STUCK with the reason, and after unstuck the next run is first" {
  export DEVAGENT_UNATTENDED=1
  _partial 1
  _retire
  [ "$status" -eq 0 ]
  _stuck "$REASON, see $output"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
  grep -qF "$REASON, see $D/analysis/rejected/$TODAY-improve-run1-retired1.md" "$D/STUCK"
  _rows "$CK" | grep -qxF -- '- [!]  5. improve'
  [ "$(_rounds)" -eq 0 ]
  unset DEVAGENT_UNATTENDED
  run "$S/unstuck.sh" toy
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output" >&2; false; }
  [ ! -e "$D/STUCK" ]
  _status
  [ "$output" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ]
  [ -z "$(find "$D/analysis" -maxdepth 1 -name '*-improve-run*')" ]
}

@test "#1355 unattended, the stop's two commands in the other order leave the report adopted" {
  export DEVAGENT_UNATTENDED=1
  _partial 1
  _stuck "$REASON"
  [ -f "$D/STUCK" ]
  _retire
  [ "$status" -ne 0 ]
  [ -f "$D/analysis/$TODAY-improve-run1.md" ]
}

@test "#1355 attended, the same stop writes nothing" {
  _partial 1
  _retire
  [ "$status" -eq 0 ]
  cp "$CK" "$BATS_TEST_TMPDIR/ck"
  _stuck "$REASON, see $output"
  [ "$status" -eq 0 ]
  [ ! -e "$D/STUCK" ]
  cmp "$CK" "$BATS_TEST_TMPDIR/ck"
}

@test "#1355 a stop between adopting and retiring halts again" {
  _partial 1
  # The next start finds the adopted report of next_run and lints it as step 4 says.
  _status
  [[ "$output" == *'next_run=1 kind=full' ]]
  _relint
  [ "$status" -eq 0 ]
  [ "$output" = 'bugs=2 register=partial' ]
}

@test "#1355 a partial run after a re-draft is a first run again" {
  _rep "$D/analysis/$TODAY-improve-run1.candidate.md" subagent 12
  _adopt 1 subagent full
  _record "$BUGS"
  run "$S/redraft.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output" >&2; false; }
  # Draft and scope are done again.
  "$S/checklist-mark.sh" --by-name "$D" draft x
  "$S/checklist-mark.sh" --by-name "$D" scope x
  _fix "redrafted"
  _status
  [[ "$output" == *'next_run=2 kind=full' ]]
  _partial 2
  _retire
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
  _status
  [[ "$output" == *'next_run=2 kind=full' ]]
  [ "$(_rounds)" -eq 1 ]
}

@test "#1355 unattended, a failed retire still leaves a STUCK" {
  export DEVAGENT_UNATTENDED=1
  _partial 1
  : > "$D/analysis/rejected"   # a plain file where the directory goes
  _retire
  [ "$status" -ne 0 ]
  [ -n "$stderr" ]
  _stuck "the pothole register was not read whole (the Read was refused), and its report could not be retired (${stderr//[\`\$\"\\]/}): clear both causes"
  [ "$status" -eq 0 ]
  grep -qF 'was not read whole (the Read was refused), and its report could not be retired (' "$D/STUCK"
  [ -f "$D/analysis/$TODAY-improve-run1.md" ]
  _relint
  [ "$output" = 'bugs=2 register=partial' ]
}

# ---- A report adopted before the register line existed has none.

# _old <run> <B>: such a report, put where that adoption left it.
_old() { REG=none _rep "$D/analysis/$TODAY-improve-run$1.md" subagent "$2"; }

@test "#1355 a report adopted before the upgrade resumes and is recorded" {
  _old 1 3
  _relint
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
  [ "$output" = 'bugs=3' ]
  _record 3
  [ "$output" = "run=1 rounds=0 allowance=3" ]
}

@test "#1355 a report held at once before the upgrade is recorded after its answer" {
  _old 1 12
  _f7b
  _hold 0
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; false; }
  _acted 01 a "resolved 2"
  _relint
  [ "$status" -eq 0 ]
  [ "$output" = 'bugs=12' ]
  _record 10
  [ "$output" = "run=1 rounds=0 allowance=3" ]
}

@test "#1355 a report adopted before the upgrade gives its bugs at the cap and serves as --prev" {
  _old 1 11
  _relint
  [ "$output" = 'bugs=11' ]
  _record 11
  run "$S/redraft.sh" toy Issue-7 --save
  [ "$status" -eq 0 ]
  _fix "fix 1"
  _status
  [[ "$output" == *'next_run=2 kind=recheck' ]]
  local -a ledger=()
  local i
  for ((i = 1; i <= 11; i++)); do ledger+=("- P$i: resolved"); done
  _rep "$D/analysis/$TODAY-improve-run2.candidate.md" subagent 0 "${ledger[@]}"
  _adopt 2 subagent recheck "$D/analysis/$TODAY-improve-run1.md"
  [ "$BUGS" = 0 ]
  [ -z "$REG_TOKEN" ]
  _record "$BUGS"
  [ "$status" -eq 0 ]
  # The cap question reads every run's count, each under its own kind.
  _relint
  [ "$output" = 'bugs=11' ]
  run --separate-stderr "$S/dispatch-lint.sh" "$D/analysis/$TODAY-improve-run2.md" subagent --class improve \
    --kind recheck --prev "$D/analysis/$TODAY-improve-run1.md" --adopted
  [ "$output" = 'bugs=0' ]
}
