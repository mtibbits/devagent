#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/improve-rounds.bats — #929: improve's fix-and-recheck loop, played by
# the test body as the session plays commands/improve.md, through the real
# scripts: dispatch-lint.sh --class improve (adoption), redraft.sh (--adopt,
# --save, the re-draft), checklist-round.sh (status, record), hold.sh and
# answer.sh (the questions and grants), answer-for-step.sh (the door) and
# checklist-log.sh (the acted-on entry). A test can show the scripts give the
# loop what its prose relies on; it cannot show that a model follows the prose
# (that is Task 7's live run).
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

setup_file() {
  OQ="$(bash -c 'source "$1"; trust_exit_code operator-question' _ "$PLUGIN_ROOT/scripts/lib/refusals.sh")"
  [[ "$OQ" =~ ^[0-9]+$ ]]
  export OQ
}

setup() {
  setup_tmp_devagent_home
  _toy
  unset DEVAGENT_UNATTENDED
  printf '%s\n' '# Plan' '' '## Tasks' '' '### Task 2' '' '- the copy' '' '## Scope evaluation' '' 'ok' > "$D/imPlan.md"
  export DEVAGENT_DATE_OVERRIDE=2026-12-12
  TODAY="$DEVAGENT_DATE_OVERRIDE"
  mkdir -p "$D/analysis"
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"

# _items <n> <word>: n top-level list items.
_items() { local i; for ((i = 1; i <= $1; i++)); do printf -- '- %s %s: Task 2 breaks here\n' "$2" "$i"; done; }

# _rep <file> <ctx> <B> [<ledger line>...]: a checker report with B bugs; with
# ledger lines it is a re-check's. A first run's report holds the pothole
# register line (#1355); REG replaces it, and REG=none leaves it out.
_rep() {
  local f="$1" ctx="$2" b="$3" reg
  shift 3
  if [ "$#" -gt 0 ]; then reg="${REG-none}"; else reg="${REG-Pothole register: read whole, 3 entries}"; fi
  {
    printf 'context: %s\nmodel: fable (per-issue)\n\n# Improve findings\n\n## Summary\n%s bugs, 1 side-effect, 1 ambiguity\n' "$ctx" "$b"
    if [ "$reg" != none ]; then printf '%s\n' "$reg"; fi
    echo
    if [ "$#" -gt 0 ]; then printf '%s\n' '## Previous bugs' "$@" ''; fi
    echo '### Bugs'; _items "$b" bug; echo
    echo '### Unintended side effects'; _items 1 effect; echo
    echo '### Ambiguities'; _items 1 question
  } > "$f"
}

# _adopt <run> <ctx> <kind> [<prev>]: steps 6 (adopt) and 8's input, as
# written: the staging name, the lint in the run's context, then redraft.sh
# --adopt pass|reject. Sets BUGS from the lint on a pass; returns the lint's
# status.
_adopt() {
  local run="$1" ctx="$2" kind="$3" prev="${4-}" c rc=0 out
  c="$D/analysis/$TODAY-improve-run$run.candidate.md"
  local -a pv=()
  if [ -n "$prev" ]; then pv=(--prev "$prev"); fi
  out="$("$S/dispatch-lint.sh" "$c" "$ctx" --class improve --kind "$kind" "${pv[@]}" 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    BUGS="${out#bugs=}"
    "$S/redraft.sh" toy Issue-7 --adopt "$c" "$run" pass > /dev/null
  elif [ "$rc" -eq 1 ]; then
    "$S/redraft.sh" toy Issue-7 --adopt "$c" "$run" reject > /dev/null
  fi
  return "$rc"
}

# _record <B>: step 8: tripped when B is over ten. Leaves record's output and
# status in output/status.
_record() {
  local o=--clean
  if [ "$1" -gt 10 ]; then o=--tripped; fi
  run --separate-stderr "$S/checklist-round.sh" "$D" improve record "$o" --note "$1 bugs"
}

_status() { run --separate-stderr "$S/checklist-round.sh" "$D" improve status; }

# _fix <text>: a Task rewrite (changes the improve subject).
_fix() { sed -i "s/^- the copy.*/- the copy, $1/" "$D/imPlan.md"; }

# _f7 <lead> <R> <B>: the cap and no-change question (F7) at $BATS_TEST_TMPDIR/q.md;
# its Evidence lists every run's report, run 1 to run <R>.
_f7() {
  local ev="" r
  for ((r = 1; r <= $2; r++)); do ev+="analysis/$TODAY-improve-run$r.md"$'\n'; done
  cat > "$BATS_TEST_TMPDIR/q.md" <<Q
## Question

$1 Improve run $2 still has $3 bugs. Grant more rounds, re-draft, prune with the rest deferred, or abort?

## Impediment

Bugs per run: 14, 13, $3. Fixes applied: Task 2. Still open: bug 1.

## Options

- \`a\` (recommended) [grant: improve +3] Grant three more rounds: improve re-checks the fixed plan.
- \`b\` [grant: improve +3] Re-draft, with three more rounds.
- \`c\` Continue to prune with the open findings deferred.
- \`d\` Abort improve.

## Evidence

${ev%$'\n'}
Q
}

# _f7b: the at-once question (F7b) at $BATS_TEST_TMPDIR/q.md.
_f7b() {
  cat > "$BATS_TEST_TMPDIR/q.md" <<Q
## Question

Improve run 1 found 2 bugs that only an AC change can resolve. Apply the stated change?

## Impediment

Bugs 1 and 2 need AC3 to allow a second artifact.

## Options

- \`a\` (recommended) Apply the stated AC or scope change and continue.
- \`b\` Abort improve.

## Evidence

analysis/$TODAY-improve-run1.md
Q
}

# _hold [<rc>]: hold.sh, unattended, on $BATS_TEST_TMPDIR/q.md.
_hold() {
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step improve --reason "improve needs the operator" --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq "${1:-0}" ] || { echo "hold rc=$status out=$output" >&2; return 1; }
}

# _answer <args...>: answer.sh as the operator (marker unset).
_answer() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/answer.sh" "$@"; }

# _door: the step's door.
_door() { run --separate-stderr "$S/answer-for-step.sh" toy Issue-7 improve --blocking; }

# _acted <NN> <option> [<suffix>]: the acted-on entry, by the reference's template.
_acted() { "$S/checklist-log.sh" "$D" improve "acted on question $1 ($2)${3:+ $3}"; }

# _three_tripped: three tripped runs, each followed by --save and a fix; the
# third record exits 3 (the cap). The fix before the hold is the caller's.
_three_tripped() {
  local r
  for r in 1 2 3; do
    _record 14
    if [ "$r" -lt 3 ]; then
      [ "$status" -eq 0 ] || { echo "run $r: rc=$status err=$stderr" >&2; return 1; }
      run "$S/redraft.sh" toy Issue-7 --save
      [ "$status" -eq 0 ] || { echo "save $r: rc=$status out=$output" >&2; return 1; }
      _fix "fix $r"
    fi
  done
  [ "$status" -eq 3 ] || { echo "run 3: rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "run=3 rounds=3 allowance=3" ]
}

@test "end to end: three tripped runs, a hold, the grant answer, a fourth run" {
  _three_tripped
  # At the cap: save, rewrite, then hold (fix before hold).
  run "$S/redraft.sh" toy Issue-7 --save
  [ "$status" -eq 0 ]
  local saved="$output"
  _fix "fix 3"
  run cmp -s "$saved" "$D/imPlan.md"
  [ "$status" -eq 1 ]
  _f7 "Improve has used its allowed rounds." 3 14
  _hold 0
  [ -f "$D/STUCK" ]
  _rows "$CK" | grep -qxF -- '- [?]  5. improve'
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -qE '^- [0-9-]+ [0-9:]+  grant: improve \+3 \(question 01\)$' "$CK"
  _door
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md"$'\t'a ]
  _acted 01 a
  _fix "fix 4"
  _record 14
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "run=4 rounds=4 allowance=6" ]
}

@test "after the hold an unpinned next reports No active issue and a pinned next exits operator-question" {
  _three_tripped
  _f7 "Improve has used its allowed rounds." 3 14
  _hold 0
  DEVAGENT_ACTIVE_PROJECT=toy DEVAGENT_ACTIVE_ISSUE=Issue-7 run --separate-stderr "$S/next.sh" toy
  [ "$status" -eq "$OQ" ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  run --separate-stderr "$S/next.sh" toy
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"No active issue for project 'toy'"* ]]
}

@test "interactive: hold.sh exits 3 with the open record and an in-session answer writes the grant" {
  _three_tripped
  _f7 "Improve has used its allowed rounds." 3 14
  run env -u DEVAGENT_UNATTENDED "$S/hold.sh" toy Issue-7 --step improve --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ] || { echo "rc=$status out=$output" >&2; return 1; }
  [ "$output" = "$D/questions/01-improve.md" ]
  [ ! -e "$D/STUCK" ]
  _rows "$CK" | grep -qxF -- '- [~]  5. improve'
  _answer toy Issue-7 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -qE '^- [0-9-]+ [0-9:]+  grant: improve \+3 \(question 01\)$' "$CK"
  _status
  [[ "$output" == "run=3 rounds=3 allowance=6 next_run=4 kind=recheck" ]]
}

@test "an answer is acted on once" {
  _three_tripped
  _f7 "Improve has used its allowed rounds." 3 14
  _hold 0
  _answer toy Issue-7 01 a
  _acted 01 a
  _door
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # A second start reads the door and the status: nothing is written.
  local before; before="$(_snap)"
  _door
  [ -z "$output" ]
  _status
  [ "$status" -eq 0 ]
  [ "$(_snap)" = "$before" ]
}

@test "a re-check is not dispatched at the cap without a grant" {
  _three_tripped
  # The loop's step 3 reads these: rounds at the allowance, the last run tripped.
  _status
  [ "$output" = "run=3 rounds=3 allowance=3 next_run=4 kind=recheck" ]
  _f7 "Improve has used its allowed rounds." 3 14
  _hold 0
  _answer toy Issue-7 01 c
  _status
  [ "$output" = "run=3 rounds=3 allowance=3 next_run=4 kind=recheck" ]
}

@test "answer b: the grant, then redraft; draft is next and the next run is full" {
  _three_tripped
  run "$S/redraft.sh" toy Issue-7 --save
  _fix "fix 3"
  _f7 "Improve has used its allowed rounds." 3 14
  _hold 0
  _answer toy Issue-7 01 b
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  run "$S/redraft.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output" >&2; return 1; }
  # The saved name of run 3 holds the plan before the hold-time rewrite.
  [ "$output" = "$D/analysis/$TODAY-imPlan-run3-redraft.md" ]
  _acted 01 b
  run bash -c 'source "$1/scripts/lib/paths.sh"; source "$1/scripts/lib/io.sh"; source "$1/scripts/lib/checklist.sh"; checklist_current_step "$2"' _ "$PLUGIN_ROOT" "$CK"
  [ "$output" = 2 ]
  _status
  [ "$output" = "run=3 rounds=3 allowance=6 next_run=4 kind=full" ]
  _fix "redrafted"
  _record 14
  [ "$status" -eq 0 ]
  [ "$output" = "run=4 rounds=4 allowance=6" ]
  # Without the grant the same run is the cap.
  sed -i '/  grant: improve +3 (question 01)$/d' "$CK"
  sed -i '$d' "$CK"
  _record 14
  [ "$status" -eq 3 ]
}

@test "answer d: improve is [!] with the abort reason in STUCK" {
  _three_tripped
  _f7 "Improve has used its allowed rounds." 3 14
  _hold 0
  _answer toy Issue-7 01 d
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  run "$S/checklist-stuck.sh" --name improve "$D" "operator aborted at improve run 3"
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output" >&2; return 1; }
  _acted 01 d
  _rows "$CK" | grep -qxF -- '- [!]  5. improve'
  grep -qF 'operator aborted at improve run 3' "$D/STUCK"
}

@test "redraft exit 2 stops with no acted-on line" {
  _three_tripped
  _f7 "Improve has used its allowed rounds." 3 14
  _hold 0
  _answer toy Issue-7 01 b
  # improve is no longer current (marked done by hand): the re-draft refuses.
  sed -i 's/^- \[.\]  5\. improve$/- [x]  5. improve/' "$CK"
  run --separate-stderr "$S/redraft.sh" toy Issue-7
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"refused (not-current)"* ]]
  # No acted-on line was logged, so the door still returns the answer.
  _door
  [ "$output" = "$D/questions/01-improve.md"$'\t'b ]
}

@test "at once: a hold before record writes no round line, and the held report is recorded after the answer with no second artifact" {
  _rep "$D/analysis/$TODAY-improve-run1.candidate.md" subagent 12
  _adopt 1 subagent full
  [ "$BUGS" = 12 ]
  _f7b
  _hold 0
  _status
  [ "$output" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ]
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  # Resume from disk: an adopted report of next_run is on disk, so no dispatch.
  [ "$(find "$D/analysis" -name '*-improve-run1.md' | wc -l)" -eq 1 ]
  _acted 01 a "resolved 2"
  _record $(( BUGS - 2 ))
  [ "$status" -eq 0 ]
  [ "$output" = "run=1 rounds=0 allowance=3" ]
  grep -qE '  round: improve run 1; clean; rounds 0/3; subject [0-9a-f]{64}; 10 bugs$' "$CK"
  [ "$(find "$D/analysis" -name '*-improve-run*' | wc -l)" -eq 1 ]
}

@test "the at-once answer's resolved K reaches record" {
  _rep "$D/analysis/$TODAY-improve-run1.candidate.md" subagent 14
  _adopt 1 subagent full
  _f7b
  _hold 0
  _answer toy Issue-7 01 a
  _acted 01 a "resolved 3"
  # The door reads the entry with its suffix as acted on.
  _door
  [ -z "$output" ]
  local k
  k="$(grep -oE 'acted on question 01 \(a\) resolved [0-9]+$' "$CK")"
  k="${k##* }"
  _record $(( BUGS - k ))
  grep -qE '  round: improve run 1; tripped; rounds 1/3; subject [0-9a-f]{64}; 11 bugs$' "$CK"
}

@test "adoption: an inline report over ten bugs records a tripped round; a rejected report records nothing" {
  _rep "$D/analysis/$TODAY-improve-run1.candidate.md" inline 12
  _adopt 1 inline full
  [ -f "$D/analysis/$TODAY-improve-run1.md" ]
  _record "$BUGS"
  [ "$status" -eq 0 ]
  [ "$output" = "run=1 rounds=1 allowance=3" ]
  # Run 2: a report with no count line is rejected and archived; status is unchanged.
  _status
  local before="$output"
  printf 'context: subagent\nmodel: fable\n\n# Improve findings\n\nlots of\ndistinct\nlines of\nprose with\nno count\n' > "$D/analysis/$TODAY-improve-run2.candidate.md"
  run _adopt 2 subagent recheck "$D/analysis/$TODAY-improve-run1.md"
  [ "$status" -eq 1 ]
  [ -f "$D/analysis/rejected/$TODAY-improve-attempt1.md" ]
  [ ! -e "$D/analysis/$TODAY-improve-run2.md" ]
  _status
  [ "$output" = "$before" ]
}

@test "a rejected candidate never blocks the re-dispatch" {
  printf 'context: subagent\nmodel: fable\n\n# Improve findings\n\nlots of\ndistinct\nlines of\nprose with\nno count\n' > "$D/analysis/$TODAY-improve-run1.candidate.md"
  run _adopt 1 subagent full
  [ "$status" -eq 1 ]
  [ ! -e "$D/analysis/$TODAY-improve-run1.candidate.md" ]
  # The re-dispatch's body takes the same staging name and is adopted.
  _rep "$D/analysis/$TODAY-improve-run1.candidate.md" subagent 3
  _adopt 1 subagent full
  [ -f "$D/analysis/$TODAY-improve-run1.md" ]
}

@test "a re-check report is adopted against the previous run's report" {
  _rep "$D/analysis/$TODAY-improve-run1.candidate.md" subagent 12
  _adopt 1 subagent full
  _record "$BUGS"
  run "$S/redraft.sh" toy Issue-7 --save
  _fix "fix 1"
  _status
  [[ "$output" == *"next_run=2 kind=recheck" ]]
  local -a ledger=()
  local i
  for ((i = 1; i <= 12; i++)); do
    if [ "$i" -le 11 ]; then ledger+=("- P$i: open"); else ledger+=("- P$i: resolved"); fi
  done
  ledger+=("- N1: new - the rewrite drops a check")
  _rep "$D/analysis/$TODAY-improve-run2.candidate.md" subagent 12 "${ledger[@]}"
  _adopt 2 subagent recheck "$D/analysis/$TODAY-improve-run1.md"
  [ "$BUGS" = 12 ]
  _record "$BUGS"
  [ "$output" = "run=2 rounds=2 allowance=3" ]
}

@test "a clean, triaged run is not re-dispatched" {
  _rep "$D/analysis/$TODAY-improve-run1.candidate.md" subagent 2
  _adopt 1 subagent full
  _record "$BUGS"
  printf '\n## Improvements\n\n(triaged from analysis/%s-improve-run1.md — context: subagent)\n' "$TODAY" >> "$D/imPlan.md"
  # The loop's resume reads: the last run clean, and a triage section citing
  # that run's report: the completion handoff, no dispatch.
  grep -qE '  round: improve run 1; clean;' "$CK"
  grep -qF "analysis/$TODAY-improve-run1.md" "$D/imPlan.md"
  _status
  [ "$output" = "run=1 rounds=0 allowance=3 next_run=2 kind=full" ]
}

@test "a stop after triage resumes at the rewrite" {
  _rep "$D/analysis/$TODAY-improve-run1.candidate.md" subagent 12
  _adopt 1 subagent full
  _record "$BUGS"
  printf '\n## Improvements\n\n(triaged from analysis/%s-improve-run1.md — context: subagent)\n' "$TODAY" >> "$D/imPlan.md"
  # No saved copy of run 1 yet: the rewrite has not started. --save makes one,
  # and the Tasks are byte-identical to it until the rewrite.
  [ -z "$(find "$D/analysis" -name '*-imPlan-run1.md')" ]
  run "$S/redraft.sh" toy Issue-7 --save
  [ "$status" -eq 0 ]
  cmp "$output" "$D/imPlan.md"
  # A second stop before the rewrite: the same copy, reused.
  local again; again="$output"
  run "$S/redraft.sh" toy Issue-7 --save
  [ "$output" = "$again" ]
}

@test "a legacy -improve-r2.md file is ignored" {
  printf 'legacy\n' > "$D/analysis/2026-07-01-improve-r2.md"
  printf 'legacy\n' > "$D/analysis/2026-07-01-imPlan-r1.md"
  _rep "$D/analysis/$TODAY-improve-run1.candidate.md" subagent 12
  _adopt 1 subagent full
  _record "$BUGS"
  run "$S/redraft.sh" toy Issue-7 --save
  [ "$status" -eq 0 ]
  [ "$output" = "$D/analysis/$TODAY-imPlan-run1.md" ]
  _fix "fix 1"
  _rep "$D/analysis/$TODAY-improve-run2.candidate.md" subagent 3
  run "$S/redraft.sh" toy Issue-7 --adopt "$D/analysis/$TODAY-improve-run2.candidate.md" 2 pass
  [ "$status" -eq 0 ]
  [ "$output" = "$D/analysis/$TODAY-improve-run2.md" ]
}
