#!/usr/bin/env bats
# #1265 Hypotheses 2-4 in the docs the steps execute, the affected-tests rule
# (docs/affected-tests.md) and its citations, and the spec/config/README/changelog
# text. One file holds every home to its claim.

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"
. "${BATS_TEST_DIRNAME}/lib/changelog-text.bash"

ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
AT="$ROOT/docs/affected-tests.md"

# _has <file> <fixed string>...: every string occurs in <file>, naming the first miss.
_has() {
    local f="$1" s t; shift
    t="$(<"$f")"
    for s in "$@"; do
        [[ "$t" == *"$s"* ]] || { echo "missing from ${f#"$ROOT"/}: $s" >&2; return 1; }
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
        [[ "$r" == *"$s"* ]] || { echo "missing from region: $s" >&2; return 1; }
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

@test "#1265 quality: the schedule gate runs before simplify, and simplify is told" {
    flat="$(tr -s '[:space:]' ' ' < "$ROOT/commands/quality.md")"
    a="$(grep -bo 'scripts/suite-schedule.sh' <<< "$flat" | head -1 | cut -d: -f1)"
    b="$(grep -bo 'Invoke the `simplify` skill' <<< "$flat" | head -1 | cut -d: -f1)"
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]
    _rhas "$flat" "Do not run the full suite; run only the affected tests of a change"
}

@test "#1265 steps 9-11 completion lines name what ran" {
    _has "$ROOT/commands/implement.md" "$DEFER_CLAUSE" 'all tests pass' 'affected tests at <sha7>:'
    _has "$ROOT/commands/quality.md" "$DEFER_CLAUSE" 'affected tests at <sha7>:'
    _has "$ROOT/commands/document.md" "$DEFER_CLAUSE"
}

# ---- Task 7: review, redmr and the red-team rule (Hypothesis 4) ----------------

RS_FENCE='bash "${CLAUDE_PLUGIN_ROOT}/scripts/run-suite.sh" <project> <Issue-N>'
STAMP_FENCE='bash "${CLAUDE_PLUGIN_ROOT}/scripts/evidence-stamp.sh" <project> <Issue-N>'
REBASE_FENCE='bash "${CLAUDE_PLUGIN_ROOT}/scripts/rebaseline.sh" <project> <Issue-N>'
RED_LOG='bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" redmr "final suite run red at <sha7> (<counts>); step 16 not advanced"'

@test "#1265 review 6a keeps its complete procedure" {
    r="$(_region "$ROOT/commands/review.md" '6a. **Re-stamp' '6b. ')"
    [ -n "$r" ]
    local l
    for l in "$REBASE_FENCE" "$RS_FENCE" "$STAMP_FENCE"; do
        [ "$(grep -cF -- "$l" <<< "$r")" -eq 1 ] || { echo "6a: not once: $l" >&2; return 1; }
    done
    _rhas "$r" '--attest-tree'
    flat="$(tr -s '[:space:]' ' ' <<< "$r")"
    _rhas "$flat" 'item 6b says when this item is deferred'
}

@test "#1265 review 6b defers 6a only with step 16 pending" {
    r="$(_region "$ROOT/commands/review.md" '6b. ' '7. Log:')"
    [ -n "$r" ]
    flat="$(tr -s '[:space:]' ' ' <<< "$r")"
    _rhas "$flat" "$HELPER_CALL" 'final-head' 'docs/affected-tests.md' 'rebaseline.sh' 'at once' \
        '7b' '[-]' 'active revision block' '[x]' 'checklist_active_step_state_by_name' "$HELPER_FAILED"
}

@test "#1265 redmr 7b: stamper first; on refusal or a red artifact, 6a" {
    r="$(_region "$ROOT/commands/redmr.md" '7b. ' '## Dispatch contract')"
    [ -n "$r" ]
    flat="$(tr -s '[:space:]' ' ' <<< "$r")"
    _rhas "$flat" "$HELPER_CALL" 'final-head' 'evidence-stamp.sh' 'refuses' 'newest' 'head:' 'notok' \
        'pytest: (error)' "6a's procedure" '[x]' 'dirty: yes' 'TREE UNATTESTED' \
        "$HELPER_FAILED" 'stderr' 'non-zero exit also runs this item' \
        '`--attest-tree` first' 'TREE UNATTESTED after attesting'
    # The stamper runs first: its mention precedes the 6a fallback.
    a="$(grep -bo 'evidence-stamp.sh' <<< "$flat" | head -1 | cut -d: -f1)"
    b="$(grep -bo "6a's procedure" <<< "$flat" | head -1 | cut -d: -f1)"
    [ "$a" -lt "$b" ]
    r7a="$(_region "$ROOT/commands/redmr.md" '7a. ' '7b. ')"
    _rhas "$(tr -s '[:space:]' ' ' <<< "$r7a")" 'deferred as `commands/review.md` item 6b says'
}

@test "#1265 redmr: a red final run is a round (#930) with its own line" {
    _has "$ROOT/commands/redmr.md" "$RED_LOG"
    msg='final suite run red at <sha7> (<counts>); step 16 not advanced'
    run grep -qE '[0-9]+[[:space:]]+blocking' <<< "$msg"
    [ "$status" -eq 1 ]
    [[ "$msg" != *blocking* ]]
    r="$(_region "$ROOT/commands/redmr.md" '7b. ' '## Dispatch contract')"
    flat="$(tr -s '[:space:]' ' ' <<< "$r")"
    _rhas "$flat" 'failed_redteam' '/devagent:stuck' '#930' 'record --tripped'
}

@test "#1265 redmr: skipping runs 6a's procedure" {
    r="$(_region "$ROOT/commands/redmr.md" '## Skipping policy' '## Completion handoff')"
    flat="$(tr -s '[:space:]' ' ' <<< "$r")"
    _rhas "$flat" 'final-head' "6a's procedure"
}

@test "#1265 redteam-reviewer: the stale-suite rule applies only under final-head" {
    flat="$(_body "$ROOT/agents/redteam-reviewer.md" | tr -s '[:space:]' ' ')"
    _rhas "$flat" "$HELPER_CALL" 'final-head' 'not a finding' 'still a defect' \
        'the directory that holds mr.md'
}

@test "#1265 the checking dispatch prompt is unchanged (but for the tree, #751)" {
    flat="$(tr -s '[:space:]' ' ' < "$ROOT/docs/checking-dispatch-contract.md")"
    _rhas "$flat" 'The dispatch prompt contains only: the project name, the issue'"'"'s tree (the `tree=` line of `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`), the output artifact path, the `model:` value to stamp, and this step'"'"'s inputs — `<INPUTS>`. `<TEMPLATE-RES>` Do NOT paste'
    flat="$(tr -s '[:space:]' ' ' < "$ROOT/commands/redmr.md")"
    _rhas "$flat" '- **`<INPUTS>`** (rung-3 path packaging) — the absolute paths of `mr.md`, `imPlan.md`, and `actualWork.md`, plus the diff spec `<baseline_sha>..HEAD`.'
}

@test "#1265 the final-head homes are exactly these" {
    got="$(cd "$ROOT" && grep -rl 'final-head' commands/ agents/ skills/ docs/affected-tests.md | sort)"
    want="$(printf '%s\n' agents/plan-drafter.md agents/plan-improver.md agents/redteam-reviewer.md \
        commands/document.md commands/draft.md commands/implement.md commands/quality.md \
        commands/redmr.md commands/review.md commands/tighten.md docs/affected-tests.md \
        skills/core-tighten/SKILL.md | sort)"
    [ "$got" = "$want" ] || { diff <(echo "$want") <(echo "$got") >&2; false; }
    local f
    for f in $got; do
        case "$f" in agents/plan-drafter.md|skills/core-tighten/SKILL.md|docs/affected-tests.md) continue ;; esac
        grep -qF 'scripts/suite-schedule.sh' "$ROOT/$f" || { echo "no helper call in $f" >&2; return 1; }
    done
}

@test "#1265 every documented helper call passes project and issue" {
    local lines n=0 l
    lines="$(cd "$ROOT" && grep -rhF 'scripts/suite-schedule.sh"' commands/ agents/ skills/ docs/ README.md || true)"
    while IFS= read -r l; do
        [ -n "$l" ] || continue
        n=$((n + 1))
        [[ "$l" == *'scripts/suite-schedule.sh" <project> <Issue-N>'* ]] || { echo "bad call: $l" >&2; return 1; }
    done <<< "$lines"
    [ "$n" -ge 9 ]
}

# ---- Task 8: spec, configuration, requirements, README, changelog --------------

SPEC="$ROOT/docs/specs/2026-05-19-devagent-plugin-design.md"

@test "#1265 configuration.md documents suite_schedule" {
    grep -qE '^# suite_schedule += "final-head" +# optional \(#1265\)' "$ROOT/docs/configuration.md"
    _has "$ROOT/docs/configuration.md" '"every-commit" (default) | "final-head"' 'docs/affected-tests.md' \
        'Evidence'
}

@test "#1265 the spec says when steps 9-16 run the suite under each schedule" {
    _has "$SPEC" 'suite_schedule' 'every-commit' 'final-head' 'suite-runs.log' 'failed_redteam' \
        'scripts/suite-schedule.sh' 'docs/affected-tests.md'
    n="$(grep -nF 'review and redmr re-run' "$SPEC" | head -1 | cut -d: -f1)"
    [ -n "$n" ]
    sed -n "$((n > 3 ? n - 3 : 1)),$((n + 3))p" "$SPEC" | grep -qF 'every-commit'
    # The run log's grammar is in the run-suite section.
    _has "$SPEC" '<start> head=<sha> bats=<B> pytest=<P> outcome=<O> wall_s=<N>'
}

@test "#1265 the spec's docs/ layout lists affected-tests.md" {
    grep -qE '^│   ├── affected-tests\.md +# #1265' "$SPEC"
}

@test "#1265 requirements carry the opt-in and the run log" {
    _has "$ROOT/docs/requirements.md" \
        'or, for a project with `suite_schedule = "final-head"`, once before the redmr step completes.' \
        "appends each started run's outcome to the issue's run log"
    grep -qE '^- FR-146: ' "$ROOT/docs/requirements.md"
    awk '/^- FR-146: /{f=1} f{print} f && /\}$/{exit}' "$ROOT/docs/requirements.md" | grep -qF '{refines: SR-18}'
}

@test "#1265 README names both schedules and the run log" {
    _has "$ROOT/README.md" 'suite-runs.log' 'suite_schedule' 'every-commit' 'final-head'
}

@test "#1265 changelog entries name the helper and the log" {
    local cl; cl="$(changelog_text "$ROOT")"
    _rhas "$cl" '- **Added: `scripts/suite-schedule.sh` and a suite run log (#1265).**' \
        '- **Changed: steps 2-16 under `suite_schedule = "final-head"` (#1265).**' \
        'suite-runs.log'
}
