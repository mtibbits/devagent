#!/usr/bin/env bats
# tests/register-line.bats — #1355: the read rule for the pothole register and
# the one line that says whether it was read whole. The rule and the line's two
# forms are written in several homes, so this file writes both down once and
# checks each home against them; the forms also go through the real lint. What
# the lint accepts is tested in tests/dispatch-lint.bats.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/rounds-docs'   # _flat, _in, _has, _lacks, _section
. "${BATS_TEST_DIRNAME}/lib/changelog-text.bash"

R="$PLUGIN_ROOT"
AG="$R/agents/plan-improver.md"
SK="$R/skills/core-improve/SKILL.md"
LINT="$R/scripts/dispatch-lint.sh"

WHOLE_FORM='Pothole register: read whole, <N> entries'
PART_FORM='Pothole register: not read whole: <reason>'

# The rule, as every reader's instructions carry it (line wrapping is free).
READ_RULE='Read all of it. Run the command above on its own. When its output is too large for a command result, the result shows only a preview and names the file that holds the whole output: read that file with the Read tool and `allow_large: true`. If that is refused or comes back short, read consecutive pages with `offset` and `limit`, each starting at the line after the last one, to the final line. Never cut lines short, sample the file, or search it instead of reading it.'

# What <N> counts, also when a small register arrives whole and no file is named.
COUNT_RULE="\`<N>\` is what \`grep -c '^- ' <that file>\` prints, or, when the result showed all of it, the number of its lines that start \`- \`."

READ_HOMES=(agents/plan-improver.md skills/core-improve/SKILL.md
  docs/draft-dispatch-contract.md commands/draft.md)
FORM_HOMES=(agents/plan-improver.md skills/core-improve/SKILL.md scripts/dispatch-lint.sh
  docs/draft-dispatch-contract.md commands/draft.md templates/imPlan_template.md
  docs/specs/2026-05-19-devagent-plugin-design.md)

# _between <file> <from> <to>: the lines from the one that starts with <from>
# up to the next that starts with <to>, flattened.
_between() {
  awk -v a="$2" -v b="$3" 'index($0, a) == 1 {on = 1} on && index($0, b) == 1 {exit} on' "$1" | _flat
}

_rule2() { _between "$AG" '2. **Resolve the pothole register' '3. **'; }
_step3() { _between "$SK" '3. **Resolve the pothole register' '4. **'; }

# _report <register line>: a first-run improve report with no bug.
_report() {
  printf 'context: subagent\nmodel: opus\n\n# Improve findings\n\n## Summary\n0 bugs, 0 side-effects, 0 ambiguities\n%s\n\n### Bugs\nNone.\n\n### Unintended side effects\nNone found here.\n\n### Ambiguities\nNone at all.\n' "$1"
}

@test "#1355 the read rule is word for word the same in every home" {
  local f
  for f in "${READ_HOMES[@]}"; do _has "$R/$f" "$READ_RULE"; done
}

@test "#1355 both forms are written the same in every home" {
  local f
  for f in "${FORM_HOMES[@]}"; do
    grep -qF -- "$WHOLE_FORM" "$R/$f" || { echo "$f lacks: $WHOLE_FORM" >&2; false; }
    grep -qF -- "$PART_FORM" "$R/$f" || { echo "$f lacks: $PART_FORM" >&2; false; }
  done
}

@test "#1355 the forms in the agent file pass the real lint" {
  local d="$BATS_TEST_TMPDIR" fence
  # Rule 2's fence that holds the forms, its indent removed.
  fence="$(awk '/^2\. \*\*/{on=1} /^3\. \*\*/{exit} on' "$AG" | grep -E '^ *Pothole register: ' | sed 's/^ *//')"
  [ "$(grep -c '' <<< "$fence")" -eq 2 ]
  _report "$(sed -n 1p <<< "$fence" | sed 's/<N>/477/')" > "$d/whole.md"
  run --separate-stderr bash "$LINT" "$d/whole.md" subagent --class improve --kind full
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  [ "$output" = 'bugs=0' ]
  _report "$(sed -n 2p <<< "$fence" | sed 's/<reason>/the Read was refused/')" > "$d/part.md"
  run --separate-stderr bash "$LINT" "$d/part.md" subagent --class improve --kind full
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  [ "$output" = 'bugs=0 register=partial' ]
}

# _stops <label> <text>: the text stops the tripwire on a partial read, and says
# how the entries are counted.
_stops() {
  _in "$1" "$2" \
    'If the command fails, or you did not read every line, write the second form with the reason and stop the tripwire there: judge no trigger and report no pothole finding from the part you read.' \
    "$COUNT_RULE"
}

@test "#1355 a partial read stops the improver's tripwire" {
  local rule step
  rule="$(_rule2)"
  step="$(_step3)"
  _stops 'plan-improver rule 2' "$rule"
  _stops 'core-improve step 3' "$step"
  # Control: without the sentence the same check fails.
  run _stops control "${rule/judge no trigger/judge what you read}"
  [ "$status" -eq 1 ]
  # The skill, which a re-check also loads, says that a re-check writes no line.
  _in 'core-improve step 3' "$step" 'not on a re-check'
  # The agent shows the forms in a fence, and the lint does not read inside one.
  _in 'plan-improver rule 2' "$rule" 'without the code fence'
}

@test "#1355 the improver's example report passes the lint" {
  local d="$BATS_TEST_TMPDIR"
  {
    printf 'context: subagent\nmodel: opus\n\n'
    awk '/^# Improve findings/{on=1} on && /^```$/{exit} on' "$AG"
  } | sed -e 's/^B bugs, S side-effects, A ambiguities$/1 bug, 1 side-effect, 1 ambiguity/' \
    -e 's/<N>/477/' > "$d/example.md"
  grep -qx 'Pothole register: read whole, 477 entries' "$d/example.md"
  run --separate-stderr bash "$LINT" "$d/example.md" subagent --class improve --kind full
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  [ "$output" = 'bugs=1' ]
}

@test "#1355 the agent forbids a second line that starts Pothole register:" {
  _has "$AG" "The register line is the tripwire's status" \
    'No other line of `## Summary` may start with "Pothole register:"' \
    'a re-check writes no such line'
  _lacks "$AG" "or the tripwire's status is prose" 'dispatch defect in prose'
}

# ---- The planner, on both routes: commands/draft.md drafts inline, and a
# dispatched planner reads docs/draft-dispatch-contract.md instead.

_draft_register() { _between "$R/commands/draft.md" '   **Pothole register' '3. **Check for pending'; }
_rule8() { _between "$R/docs/draft-dispatch-contract.md" '8. **The whole register.**' '9. **'; }

# _finishes <label> <text>: the text finishes the plan after a partial read, and
# says so in it.
_finishes() {
  _in "$1" "$2" \
    'If you could not read all of it, write the second form with the reason, head the list of matches `Matches (incomplete):`, and finish the plan.' \
    "The improve step's own whole read is the backstop." \
    "$COUNT_RULE"
}

@test "#1355 a partial read at draft is written, marks the matches incomplete and finishes the plan" {
  local text
  text="$(_draft_register)"
  _finishes "draft.md's register paragraph" "$text"
  # A dispatched planner does the read, so the main session does not do it too.
  _in "draft.md's register paragraph" "$text" "When a planner will be dispatched, go straight to item 3: the contract's rule 8 gives the read to the planner." \
    'If the draft later falls back to inline, do this read first and write the line for your own read.'
  _finishes "the draft contract's rule 8" "$(_rule8)"
  # Control: without the mark the same check fails.
  run _finishes control "${text/Matches (incomplete):/Matches:}"
  [ "$status" -eq 1 ]
  _in "the draft contract's rule 8" "$(_rule8)" 'template.sh" --project <project> show potholes' '## Potholes considered' \
    "\`\${CLAUDE_PLUGIN_ROOT}\` is the directory that holds this file's \`docs/\`"
  _in "the draft contract's rule 2" \
    "$(_between "$R/docs/draft-dispatch-contract.md" '2. **Package intent' '3. **')" "rule 8's whole register read"
}

@test "#1355 an unedited template makes no register claim" {
  local t="$R/templates/imPlan_template.md"
  run grep -cE '^Pothole register: ' "$t"
  [ "$output" = 0 ]
  _in 'the plan template' "$(_section "$t" '## Potholes considered' | _flat)" "$WHOLE_FORM" "$PART_FORM" '`Matches (incomplete):`'
}

# ---- The records of the rule.

@test "#1355 the spec's §5.2 states both forms, --adopted and register=partial" {
  local five
  five="$(awk '/^### 5\.2/{on=1; print; next} on && /^### /{exit} on' "$R/docs/specs/2026-05-19-devagent-plugin-design.md" | _flat)"
  _in 'spec §5.2' "$five" "$WHOLE_FORM" "$PART_FORM" '`--adopted`' 'register=partial' \
    'before the run is recorded' '`--retire improve`' 'a new first run'
}

@test "#1355 a changelog entry describes the change" {
  local cl
  cl="$(changelog_text "$R")"
  [ -n "$(_cl_entry '(#1355)' 'pothole register' 'restart' <<< "$cl")" ]
}
