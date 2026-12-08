#!/usr/bin/env bats
# #1265 Hypotheses 2-4 in the docs the steps execute, the affected-tests rule
# (docs/affected-tests.md) and its citations, and the spec/config/README/changelog
# text. One file holds every home to its claim.

ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
AT="$ROOT/docs/affected-tests.md"

# _has <file> <fixed string>...: every string occurs in <file>, naming the first miss.
_has() {
    local f="$1" s; shift
    for s in "$@"; do
        grep -qF -- "$s" "$f" || { echo "missing from ${f#"$ROOT"/}: $s" >&2; return 1; }
    done
}
# _region <file> <start fixed string> <end fixed string>: lines from the first start
# match up to (not including) the next end match.
_region() {
    awk -v s="$2" -v e="$3" 'index($0, s) { on = 1 } on && !first && index($0, s) { first = 1; print; next }
        on && index($0, e) { exit } on { print }' "$1"
}
# _rhas <region text> <fixed string>...
_rhas() {
    local r="$1" s; shift
    for s in "$@"; do
        grep -qF -- "$s" <<< "$r" || { echo "missing from region: $s" >&2; return 1; }
    done
}

# ---- Task 4: docs/affected-tests.md -------------------------------------------

@test "#1265 affected-tests.md holds the rule" {
    _has "$AT" '^..' 'merge commits' 'basename' 'find' 'scripts/lib/' 'hooks/lib/' \
        'tests/lib/' 'tests/helpers/' 'load' 'stem' 'never triggers a whole-suite run' \
        'empty set' "suite's environment"
}

@test "#1265 affected-tests.md states both log grammars and the empty form" {
    _has "$AT" \
        'affected tests at <sha7>: <test file> [<test file> ...] (<green|red>)' \
        'affected tests at <sha7>: none (not run)' \
        '; affected tests at <sha7>: <test file> [<test file> ...] (<green|red>); whole suite deferred to draftmr (suite_schedule: final-head)'
}

@test "#1265 no step home copies the library rule" {
    _has "$AT" "by the library's stem"
    run grep -rlF "by the library's stem" "$ROOT/commands" "$ROOT/agents" "$ROOT/skills"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

# ---- Task 5: plans (Hypothesis 2) ----------------------------------------------

BUDGET_SENTENCE="suite_schedule is final-head: name each task's targeted tests, schedule no whole-suite run before step 14, and meet any pothole entry's whole-suite request with draftmr's and redmr's final runs."
HELPER_CALL='bash "${CLAUDE_PLUGIN_ROOT}/scripts/suite-schedule.sh" <project> <Issue-N>'
_body() { awk '/^---$/{c++; next} c>=2{print}' "$1"; }

@test "#1265 draft: the Plan budget carries the suite rule" {
    r="$(_region "$ROOT/commands/draft.md" '**Plan budget' '**Fallback (superpowers absent):**')"
    [ -n "$r" ]
    flat="$(tr -s '[:space:]' ' ' <<< "$r")"
    _rhas "$flat" 'scripts/suite-schedule.sh" <project> <Issue-N>' 'final-head' 'before step 14' \
        'docs/affected-tests.md' 'final runs' "$BUDGET_SENTENCE" 'checklist-log.sh' 'STOP' \
        'draft-dispatch contract rule 2'
}

@test "#1265 plan-drafter carries the rule in one sentence" {
    flat="$(_body "$ROOT/agents/plan-drafter.md" | tr -s '[:space:]' ' ')"
    _rhas "$flat" 'final-head' 'before step 14' 'suite_schedule is final-head'
    [ "$(grep -o 'final-head' <<< "$flat" | wc -l)" -eq 1 ]
    [[ "$flat" != *"This file adds no rules of its own."* ]]
}

@test "#1265 plan-improver: a deferred whole-suite request is met" {
    r="$(_region "$ROOT/agents/plan-improver.md" '4. **Pothole register tripwire' '## Artifact format')"
    [ -n "$r" ]
    flat="$(tr -s '[:space:]' ' ' <<< "$r")"
    _rhas "$flat" "$HELPER_CALL" 'final-head' 'final runs' 'not a Bug'
}

@test "#1265 tighten runs the helper and core-tighten keeps the run out" {
    r="$(_region "$ROOT/commands/tighten.md" '3. Run the suite-schedule helper' '4. The skill')"
    flat="$(tr -s '[:space:]' ' ' <<< "$r")"
    _rhas "$flat" "$HELPER_CALL" 'STOP' 'checklist-log.sh' 'core-tighten'
    r="$(_region "$ROOT/skills/core-tighten/SKILL.md" '4. **Test plan.**' '5. **Definition of done.**')"
    flat="$(tr -s '[:space:]' ' ' <<< "$r")"
    _rhas "$flat" 'final-head' 'targeted tests' 'before step 14' 'Definition of done' \
        "draftmr's run" "redmr's final run"
}

# ---- Task 6: steps 9-11 (Hypothesis 3) -----------------------------------------

DEFER_CLAUSE='whole suite deferred to draftmr (suite_schedule: final-head)'
HELPER_FAILED='suite_schedule: helper failed (rc <n>); every-commit behaviour'

@test "#1265 implement: Tree and finish rules skip the whole suite under final-head" {
    r="$(_region "$ROOT/commands/implement.md" '**Tree and finish rules (#1153).**' '5. Implementation happens')"
    [ -n "$r" ]
    flat="$(tr -s '[:space:]' ' ' <<< "$r")"
    _rhas "$flat" "$HELPER_CALL" 'final-head' 'executing-plans' 'subagent-driven-development' \
        'full suite' 'docs/affected-tests.md' '$NOTE' 'draftmr' 'checklist_active_step_state_by_name' \
        "$HELPER_FAILED" 'run the full suite once before committing'
}

@test "#1265 quality and document carry the steps 9-11 rule" {
    local f
    for f in quality document; do
        flat="$(tr -s '[:space:]' ' ' < "$ROOT/commands/$f.md")"
        _rhas "$flat" "$HELPER_CALL" 'final-head' 'docs/affected-tests.md' 'operator' 'draftmr' \
            "$HELPER_FAILED"
    done
}

@test "#1265 steps 9-11 completion lines name what ran" {
    _has "$ROOT/commands/implement.md" "$DEFER_CLAUSE" 'all tests pass' 'affected tests at <sha7>:'
    _has "$ROOT/commands/quality.md" "$DEFER_CLAUSE" 'affected tests at <sha7>:'
    _has "$ROOT/commands/document.md" "$DEFER_CLAUSE"
}
