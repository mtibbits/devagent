#!/usr/bin/env bats

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"
R="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
load 'lib/rounds-docs'
CS="$R/skills/core-scope/SKILL.md"
SC="$R/commands/scope.md"

setup() {
  HARNESS="$BATS_TEST_DIRNAME/lib/skill-fixture-check.sh"
  SKILL="$BATS_TEST_DIRNAME/../skills/core-scope"
  FIXT="$BATS_TEST_DIRNAME/fixtures/issue-scope"
}

@test "core-scope passes structural checks" {
  run bash "$HARNESS" "$SKILL" "$FIXT"
  [ "$status" -eq 0 ]
}

@test "core-scope SKILL.md lists all 6 scope questions" {
  for q in "scope" "out of scope" "size" "ambiguity" "preconditions" "success"; do
    grep -qi "$q" "$SKILL/SKILL.md" || { echo "missing question: $q"; false; }
  done
}

@test "core-scope appends to Scope evaluation section" {
  grep -qE 'Scope evaluation' "$SKILL/SKILL.md"
}

@test "core-scope fixture: imPlan.md present" {
  [ -s "$FIXT/imPlan.md" ]
  [ -s "$FIXT/issue.md" ]
  [ -s "$FIXT/checklist.md" ]
}

# #738: the structured estimate line scope writes, read back by plan-estimate.sh.
_scope_size_block() {
  awk '/^## Output format/ { f = 1; next } f && /^## Halt and ask/ { exit } f' "$SKILL/SKILL.md" \
    | awk '/^### Size estimate/ { g = 1; next } g && /^###/ { exit } g && NF { print }'
}

@test "core-scope output block carries one Estimate (scope) line under Size estimate (#738)" {
  got="$(_scope_size_block)"
  want="$(printf '%s\n%s' '- ~XXX LOC across N files; ~Y hours.' '- Estimate (scope): {est: <agent time>, tok: <tokens>, prod: <lines>, tests: <lines>, docs: <lines>, other: <lines>}')"
  [ "$got" = "$want" ]
}

@test "core-scope Size question defines the estimate's units and span (#738)" {
  x="$(awk '/^3\. \*\*Size\.\*\*/ { f = 1; print; next } f && (/^[0-9]+\. \*\*/ || /^## /) { exit } f { print }' "$SKILL/SKILL.md" | tr '\n' ' ' | tr -s ' ')"
  for s in 'agent wall' 'input-token equivalents' 'pull to cleanup' 'low-high' 'Estimate (scope)'; do
    printf '%s\n' "$x" | grep -qF -- "$s" || { echo "missing: $s"; false; }
  done
}

@test "core-scope's estimate line is one plan-estimate reads (#738)" {
  plan="$BATS_TEST_TMPDIR/imPlan.md"
  { echo '### Size estimate'; _scope_size_block | sed -e 's/<agent time>/3-5h/' -e 's/<tokens>/8-12M/' -e 's/<lines>/100-200/g'; } > "$plan"
  run bash "$BATS_TEST_DIRNAME/../scripts/plan-estimate.sh" --json "$plan"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | python3 -c 'import json,sys; r=json.load(sys.stdin); assert (r["status"], r["source"]) == ("present", "scope"), r; assert (r["est"]["class"], r["est"]["low"], r["est"]["high"]) == ("time", 3, 5), r; assert r["tok"]["class"] == "tokens", r'
  grep -v 'Estimate (scope)' "$plan" > "$plan.bare"
  run bash "$BATS_TEST_DIRNAME/../scripts/plan-estimate.sh" --json "$plan.bare"
  [ "$status" -eq 1 ]
}

# #937: the four line bins, the size-bins classifier and the --size-check gate.
_scope_size_question() {
  awk '/^3\. \*\*Size\.\*\*/ { f = 1; print; next } f && (/^[0-9]+\. \*\*/ || /^## /) { exit } f { print }' "$SKILL/SKILL.md" | tr '\n' ' ' | tr -s ' '
}

@test "core-scope Size question names the four bins, size-bins total and --size-check (#937)" {
  x="$(_scope_size_question)"
  for s in '`prod` production (source, scripts, executable prompt logic)' '`tests` (tests, fixtures, harnesses)' '`docs` (README, spec, notes, prose)' '`other` (generated files, sample data, lock files)' 'scripts/size-bins.sh" total --issue-dir "$ISSUE_DIR"' 'scripts/plan-estimate.sh" --size-check "$ISSUE_DIR/imPlan.md"' 'size-bins.toml' 'tok: ?' 'rewrite this run'"'"'s line'; do
    printf '%s\n' "$x" | grep -qF -- "$s" || { echo "missing: $s"; false; }
  done
}

@test "core-scope's size-bins total exit map names every exit (#937)" {
  m="$(_scope_size_question | grep -o 'Exit map for `size-bins.sh total`:[^.]*\.')"
  [ -n "$m" ]
  for e in 'exit 0 → use' 'exit 1 (' 'exit 2 (' 'exit 3 (malformed override) → stop' 'exit 4 ('; do
    printf '%s\n' "$m" | grep -qF -- "$e" || { echo "missing: $e"; false; }
  done
  printf '%s\n' "$m" | grep -qF -- 'never class the paths by hand'
}

@test "core-scope writes the listing with the Write tool, not mktemp (#937)" {
  x="$(_scope_size_question)"
  printf '%s\n' "$x" | grep -qF -- 'with the Write tool to `$ISSUE_DIR/analysis/<date>-size-listing.txt`'
  [ "$(printf '%s\n' "$x" | grep -o 'mktemp' | wc -l)" -eq "$(printf '%s\n' "$x" | grep -o 'no `mktemp`' | wc -l)" ]
}

@test "core-scope's six-key line reads back with --size-check exit 0 (#937)" {
  plan="$BATS_TEST_TMPDIR/imPlan.md"
  { echo '### Size estimate'; _scope_size_block | sed -e 's/<agent time>/3-5h/' -e 's/<tokens>/?/' -e 's/<lines>/100-200/g'; } > "$plan"
  run bash "$BATS_TEST_DIRNAME/../scripts/plan-estimate.sh" --size-check "$plan"
  [ "$status" -eq 0 ]
  [ "$output" = 'size: prod:150 tests:150 docs:150 other:150 hours:4' ]
}

@test "core-scope's size-check rewrite rule is unchanged (#937)" {
  _section "$CS" '## Halt and ask if' | grep -qF -- '`--size-check` still fails after one rewrite: show its line and ask.'
}

# #1318: the split rules in place of the 300-LOC / 1-day halt.
_rules_text() { _section "$CS" '## Split rules' | _flat; }
# _step <N>: one numbered step of "## Split rules", flattened.
_step() {
  _section "$CS" '## Split rules' \
    | awk -v n="$1" '$0 ~ "^" n "\\. " {on = 1; print; next} on && /^[^ ]/ {exit} on' | _flat
}
# _question <marker>: that question block, its placeholders filled.
_question() {
  _block "$CS" "$1" | sed -e 's/<issue>/Issue-7/g' -e 's/revision <N>/revision 2/g' \
    -e 's/<\([^>]*\)>/\1/g'
}
_ids() { sed -n 's/^- `\([a-z0-9-]*\)`.*/\1/p' "$1" | paste -sd' '; }

@test "core-scope and scope.md carry no 300-LOC or 1-day halt (#1318)" {
  local f
  for f in "$CS" "$SC"; do
    [ -s "$f" ]
    run grep -nE '300[ -]LOC|1[ -]day|size=X LOC' "$f"
    [ "$status" -eq 1 ]
  done
  _lacks "$CS" 'not an input to the split threshold'
}

@test "core-scope names R1, R2 and T1 with their shipped values and config keys (#1318)" {
  _in "Split rules" "$(_rules_text)" \
    'R1: production over 1,000 lines (`split_r1_prod_lines`)' \
    'R2: production plus tests at 1,500 lines or more (`split_r2_code_lines`)' \
    'T1: over 7 agent hours (`split_t1_hours`)' 'never holds'
}

@test "core-scope's two questions pass question_validate with the exact option ids (#1318)" {
  local q="$BATS_TEST_TMPDIR/q.md"
  _question '**The split question.**' > "$q"
  _validate "$q" scope
  [ "$(_ids "$q")" = "split-by-hand keep-whole" ]
  grep -q '^- `split-by-hand` (recommended) ' "$q"
  _question '**The threshold question.**' > "$q"
  _validate "$q" scope
  [ "$(_ids "$q")" = "retry" ]
}

@test "a filled question passes with its evidence heading in backticks and is refused with it bare (#1318)" {
  local q="$BATS_TEST_TMPDIR/q.md"
  _question '**The split question.**' > "$q"
  grep -qF '`## Scope evaluation (revision 2)`' "$q"
  _validate "$q" scope
  sed -i 's/^.*`\(## Scope evaluation (revision 2)\)`.*$/\1/' "$q"
  grep -qx '## Scope evaluation (revision 2)' "$q"
  run _validate "$q" scope
  [ "$status" -eq 2 ]
  _in "step 5" "$(_step 5)" 'No line of it starts with `## ` except the four headings'
}

@test "core-scope raises the ambiguity halt before it runs scope-rules.sh (#1318)" {
  _in "step 2" "$(_step 2)" 'Ambiguity halt' 'before the split rules' 'never completes without step 3' \
    'the production and the test lines'
  _in "step 3" "$(_step 3)" 'scripts/scope-rules.sh" "$PROJECT" <issue>' '### Split rules'
  [[ "$(_step 1)$(_step 2)" != *'scripts/scope-rules.sh'* ]]
  _section "$CS" '## Halt and ask if' | _flat | grep -qF 'More than 3 ambiguities surface'
}

@test "core-scope's exit map names every scope-rules.sh exit (#1318)" {
  local m e
  m="$(_step 4)"
  for e in 0 1 2 3 4 5 6 7; do
    grep -qE "(- |, )$e( →|, )" <<< "$m" || { echo "exit $e is not mapped" >&2; return 1; }
  done
  _in "step 4" "$m" '1, 2, 4 → stop and report' 'never complete' 'any other exit → the same' \
    'a second 7 for the same record'
  _in "step 3" "$(_step 3)" 'On exit 0, 5 or 6, append'
  _in "Size" "$(_scope_size_question)" 'go on with question 4' 'Split rules, step 3 reads'
}

@test "core-scope logs the acted-on line before it marks [!] (#1318)" {
  local s log mark
  s="$(_step 1)"
  _in "step 1" "$s" '--blocking' 'acted on question <NN> (<option>)' 'split by hand (questions/<NN>-scope.md)' '(text)'
  log="${s%%acted on question*}" mark="${s%%checklist-stuck.sh*}"
  [ "$mark" != "$s" ]
  [ "${#log}" -lt "${#mark}" ]
}

@test "core-scope reopens a done row before it holds (#1318)" {
  local s reopen hold
  s="$(_step 5)"
  _in "step 5" "$s" '`[x]` or `[-]`' 'checklist-mark.sh" --by-name "$ISSUE_DIR" scope '"'~'" \
    'scripts/scope-hold.sh" "$PROJECT" <issue> <path>' 'Exit 4: nothing holds now'
  reopen="${s%%checklist-mark.sh*}" hold="${s%%scripts/scope-hold.sh*}"
  [ "${#reopen}" -lt "${#hold}" ]
}

@test "a held run marks nothing, logs no completion and follows no CHAIN line (#1318)" {
  _in "step 5" "$(_step 5)" 'Exit 0: held. Stop: no mark, no completion log line, no `CHAIN:`' 'Exit 3:' '--in-session'
  _in "scope.md handoff" "$(_section "$SC" '## Completion handoff' | _flat)" \
    'only when `scope-rules.sh` exited 0' 'or the operator confirmed a skip' 'marks nothing done' \
    'no `CHAIN:` line'
}

@test "the seam statement puts the remainder first and drops or duplicates no AC (#1318)" {
  local s
  s="$(_section "$CS" '## Split rules' | awk '/^\*\*Seam\.\*\*/ {on = 1} on && /^$/ {exit} on' | _flat)"
  _in "seam" "$s" 'two or more non-empty groups' 'its own tests' 'no AC dropped or duplicated' \
    'remainder keeps the issue number and comes first' 'files nothing' 'No seam: <why>'
}

@test "core-scope's log template has the log: value and keeps N ambiguities (#1318)" {
  local s
  s="$(_section "$CS" '## Logging' | _flat)"
  _in "Logging" "$s" 'Scope evaluation appended; N ambiguities, M preconditions, <the log: value>; note: $NOTE' \
    'size=prod:150 tests:200 docs:40 other:0 hours:3, flags=none'
}

@test "core-scope never tells the model to run /devagent:answer (#1318)" {
  [ -s "$CS" ]
  _lacks "$CS" '/devagent:answer'
}

@test "the acting run appends a revision, and the filled short revision passes --size-check (#1318)" {
  local plan="$BATS_TEST_TMPDIR/imPlan.md"
  _in "step 1" "$(_step 1)" '## Scope evaluation (revision N)' 'short revision'
  _has "$CS" 'Step 4 is marked [!]; the rules were not evaluated.'
  _has "$CS" 'except a `split-by-hand` revision'
  _block "$CS" '**The short revision.**' \
    | sed -e 's/^- <.*Estimate (scope) line.*>$/- Estimate (scope): {est: 3h, tok: ?, prod: 1200, tests: 0, docs: 0, other: 0}/' \
          -e 's/<\([^>]*\)>/\1/g' > "$plan"
  grep -qxF '## Scope evaluation (revision N)' "$plan"
  run bash "$R/scripts/plan-estimate.sh" --size-check "$plan"
  [ "$status" -eq 0 ]
  [ "$output" = 'size: prod:1200 tests:0 docs:0 other:0 hours:3' ]
}

@test "commands/scope.md passes \$PROJECT to the skill (#1318)" {
  _in "scope.md workflow" "$(_section "$SC" '## Workflow' | _flat)" '`$PROJECT=<project>`'
  _in "Inputs" "$(_section "$CS" '## Inputs' | _flat)" '`$PROJECT`'
}

@test "operator-questions.md shows a one-option record with Leave it held (#1318)" {
  _has "$R/skills/next/references/operator-questions.md" 'A record with one option' '`Leave it held`' \
    'is no answer'
}

@test "the evals and their README carry no 300-LOC or 1-day verdict (#1318)" {
  local f
  for f in "$R/evals/evals.json" "$R/evals/README.md"; do
    [ -s "$f" ]
    run grep -nE '300[ -]LOC|1[ -]day' "$f"
    [ "$status" -eq 1 ]
  done
  # Question 7 stops a run with no rederive artifact before the split rules.
  for f in "$R"/evals/fixtures/scope-*/; do
    grep -q '✓' "$f"analysis/*-rederive.txt
    run grep -n '✗' "$f"analysis/*-rederive.txt
    [ "$status" -eq 1 ]
  done
}
