#!/usr/bin/env bats

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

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
  for s in 'agent wall' 'input-token equivalents' 'pull to cleanup' 'low-high' '300 LOC' 'Estimate (scope)'; do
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

@test "core-scope still halts on 300 LOC and logs size=X LOC (#937 leaves them to #1318)" {
  awk '/^## Halt and ask if/ { f = 1; next } f && /^## / { exit } f' "$SKILL/SKILL.md" | grep -qF -- '300 LOC — propose splitting the issue.'
  awk '/^## Halt and ask if/ { f = 1; next } f && /^## / { exit } f' "$SKILL/SKILL.md" | grep -qF -- '`--size-check` still fails after one rewrite: show its line and ask.'
  grep -qF -- 'size=X LOC' "$SKILL/SKILL.md"
}
