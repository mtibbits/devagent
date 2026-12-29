#!/usr/bin/env bats
# tests/register-line.bats — #1355, #1358: the match rule and the read rule for
# the pothole register, and the one line that says how it was checked. The rules
# and the line's forms are written in several homes, so this file writes them down
# once and checks each home against them; the forms also go through the real lint. What
# the lint accepts is tested in tests/dispatch-lint.bats.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/_helpers'      # setup_phase9_env
load 'lib/rounds-docs'   # _flat, _in, _has, _lacks, _section
load 'lib/pothole-run'   # _run_id, _page_codes, _entry_ids
. "${BATS_TEST_DIRNAME}/lib/changelog-text.bash"

R="$PLUGIN_ROOT"
AG="$R/agents/plan-improver.md"
SK="$R/skills/core-improve/SKILL.md"
LINT="$R/scripts/dispatch-lint.sh"

WHOLE_FORM='Pothole register: read whole, <N> entries'
PART_FORM='Pothole register: not read whole: <reason>'
MATCH_FORM='Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>'

# The rule, as every reader's instructions carry it (line wrapping is free).
READ_RULE='Read all of it. Run the command above on its own. When its output is too large for a command result, the result shows only a preview and names the file that holds the whole output: read that file with the Read tool and `allow_large: true`. If that is refused or comes back short, read consecutive pages with `offset` and `limit`, each starting at the line after the last one, to the final line. Never cut lines short, sample the file, or search it instead of reading it.'

# The match rule (#1358): how a reader gets the fitting entries without reading
# the register. <step> is the home's own word, improve or draft.
MATCH_RULE='Do not read the register yourself. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/pothole-pages.sh" write <project> <Issue-N> --for <step>` on its own. Start one agent with the Agent tool: `subagent_type: devagent:pothole-matcher`, the text after `prompt=` as its prompt, no `model`, and `run_in_background: false` when the tool offers it. Its reply may arrive later as a notification: until it has arrived, run nothing and end your turn. If anything else wakes you first (a notice that it stopped, a message that it did not return), that is a failure. After the reply run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/pothole-pages.sh" check <run> '"'<line>'"'`, where `<line>` is the last line of the reply that starts with `matched ` or `FAILED `, copied as it stands but for any `'"'"'`, or nothing when there is none. On exit 0, Read every `read=` file whole, judge those entries, and copy the text after `line=` as the register line. If one of them cannot be read whole, do not start again: write `Pothole register: not read whole: a match file could not be read` instead, use no entry from the others, and go on as after a second failure. On any other exit, or after such a failure, start again from `write`, once. After a second failure write `Pothole register: not read whole: the matcher failed twice: <reason>`, with the refusal ids or `did not return` as the reason, and use no entry from either reply.'

# The one case in which the reader reads the register itself.
NO_AGENT='When no agent can be started, because you have no Agent tool or the call says that this agent type or nesting is not available, read the whole register yourself, as follows, and write the `read whole` form:'
SHOW='bash "${CLAUDE_PLUGIN_ROOT}/scripts/template.sh" --project <project> show potholes'

# What <N> counts, also when a small register arrives whole and no file is named.
COUNT_RULE="\`<N>\` is what \`grep -c '^- ' <that file>\` prints, or, when the result showed all of it, the number of its lines that start \`- \`."

# The homes of both rules. skills/core-improve/SKILL.md is none: its fork has the agent
# file as its system prompt, so it only points to rule 2.
READ_HOMES=(agents/plan-improver.md docs/draft-dispatch-contract.md commands/draft.md)
FORM_HOMES=("${READ_HOMES[@]}" scripts/dispatch-lint.sh templates/imPlan_template.md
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

@test "#1355 #1358 the three forms are written the same in every home" {
  local f form
  for f in "${FORM_HOMES[@]}"; do
    for form in "$WHOLE_FORM" "$PART_FORM" "$MATCH_FORM"; do
      grep -qF -- "$form" "$R/$f" || { echo "$f lacks: $form" >&2; false; }
    done
  done
}

@test "#1355 the forms in the agent file pass the real lint" {
  local d="$BATS_TEST_TMPDIR" fence
  # Rule 2's fence that holds the forms, its indent removed.
  fence="$(awk '/^2\. \*\*/{on=1} /^3\. \*\*/{exit} on' "$AG" | grep -E '^ *Pothole register: ' | sed 's/^ *//')"
  [ "$(grep -c '' <<< "$fence")" -eq 3 ]
  _report "$(grep 'read whole, ' <<< "$fence" | sed 's/<N>/477/')" > "$d/whole.md"
  run --separate-stderr bash "$LINT" "$d/whole.md" subagent --class improve --kind full
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  [ "$output" = 'bugs=0' ]
  _report "$(grep 'not read whole' <<< "$fence" | sed 's/<reason>/the Read was refused/')" > "$d/part.md"
  run --separate-stderr bash "$LINT" "$d/part.md" subagent --class improve --kind full
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  [ "$output" = 'bugs=0 register=partial' ]
  _report "$(grep 'matched, ' <<< "$fence" | sed -e 's/<M>/41/' -e 's/<N>/477/' -e 's/<12 hex>/0123456789ab/')" > "$d/match.md"
  run --separate-stderr bash "$LINT" "$d/match.md" subagent --class improve --kind full
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  [ "$output" = 'bugs=0' ]
}

# _stops <label> <text>: the text stops the tripwire on a partial read, and says
# how the entries are counted.
_stops() {
  _in "$1" "$2" \
    'If the command fails, or you did not read every line, write the `not read whole` form with the reason and stop the tripwire there: judge no trigger and report no pothole finding from the part you read.' \
    "$COUNT_RULE"
}

@test "#1355 a partial read stops the improver's tripwire" {
  local rule
  rule="$(_rule2)"
  _stops 'plan-improver rule 2' "$rule"
  # Control: without the sentence the same check fails.
  run _stops control "${rule//judge no trigger/judge what you read}"
  [ "$status" -eq 1 ]
  # The skill, which a re-check also loads, says that a re-check writes no line.
  _in 'core-improve step 3' "$(_step3)" 'as rule 2 of your system prompt says' 'not on a re-check'
  # The agent shows the forms in a fence, and the lint does not read inside one.
  _in 'plan-improver rule 2' "$rule" 'without the code fence'
}

@test "#1355 the improver's example report passes the lint" {
  local d="$BATS_TEST_TMPDIR"
  {
    printf 'context: subagent\nmodel: opus\n\n'
    awk '/^# Improve findings/{on=1} on && /^```$/{exit} on' "$AG"
  } | sed -e 's/^B bugs, S side-effects, A ambiguities$/1 bug, 1 side-effect, 1 ambiguity/' \
    -e 's/<M>/41/' -e 's/<N>/477/' -e 's/<12 hex>/0123456789ab/' > "$d/example.md"
  grep -qx 'Pothole register: matched, 41 of 477 entries, every page returned, sha256 0123456789ab' "$d/example.md"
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

# ---- #1358: the matcher's route.

# _norm <file>: the file flattened, its own step word turned into <step>.
_norm() { _flat "$1" | sed 's/--for \(improve\|draft\)`/--for <step>`/g'; }

# _own_step <home>: the step word that home must use.
_own_step() { case "$1" in *improve*) echo improve ;; *) echo draft ;; esac; }

@test "#1358 the match rule is word for word the same in every home" {
  local f
  for f in "${READ_HOMES[@]}"; do
    _in "$f" "$(_norm "$R/$f")" "$MATCH_RULE"
    _has "$R/$f" "write <project> <Issue-N> --for $(_own_step "$f")\`"
  done
}

@test "#1358 the show potholes command is the last command before the read rule, for a reader with no agent" {
  local f flat before
  for f in "${READ_HOMES[@]}"; do
    flat="$(_flat "$R/$f")"
    before="${flat%%"$READ_RULE"*}"
    [ "$before" != "$flat" ] || { echo "$f has no read rule" >&2; false; }
    [[ "$before" == *"$NO_AGENT"*"$SHOW"* ]] || { echo "$f: the no-agent paragraph does not lead to the command" >&2; false; }
    before="${before##*"$SHOW"}"
    [[ "$before" != *'scripts/'* ]] || { echo "$f: another command follows: $before" >&2; false; }
  done
}

# _matched_route <label> <text>: what the improver does with the matcher: one
# retry, what a second failure ends, a failed write, and the no-agent path.
_matched_route() {
  _in "$1" "$2" 'start again from `write`, once.' \
    'After a second failure stop the tripwire: judge no trigger and report no pothole finding.' \
    'When `write` itself fails, do not run it again: write the `not read whole` form with its message as the reason, and stop the tripwire.' \
    "$NO_AGENT"
}

@test "#1358 the improver's text states the one retry, the second failure and the no-agent path" {
  local rule
  rule="$(_rule2)"
  _matched_route 'plan-improver rule 2' "$rule"
  # Controls: each planted change is seen.
  run _matched_route control "${rule/, once./.}"
  [ "$status" -eq 1 ]
  run _matched_route control "${rule/After a second failure stop the tripwire/After a second failure go on}"
  [ "$status" -eq 1 ]
  run _matched_route control "${rule/you have no Agent tool/you prefer to}"
  [ "$status" -eq 1 ]
}

@test "#1358 a matched run does not meet the stop sentence" {
  local t before
  t="$(_rule2)"
  before="${t%%"$NO_AGENT"*}"
  [ "$before" != "$t" ]
  # A matched run never reads every line, so the sentence stands only after it.
  [[ "$before" != *'did not read every line'* ]]
  [[ "${t#*"$NO_AGENT"}" == *'did not read every line'* ]]
  # The tripwire's own item judges what the matcher returned.
  _in 'checklist item 4' "$(_between "$AG" '4. **Pothole register tripwire' '## ')" \
    'not when the register line is the `not read whole` form' 'the entries in the `read=` files'
}

@test "#1358 check's line passes the real lint" {
  local d="$BATS_TEST_TMPDIR" out run_id dir id line
  setup_phase9_env
  mkdir -p "$DEVAGENT_TEST_DEVDOC/Issue-7"
  printf '# A made-up issue\n' > "$DEVAGENT_TEST_DEVDOC/Issue-7/issue.md"
  printf '# A made-up plan\n\n## Tasks\n- one\n' > "$DEVAGENT_TEST_DEVDOC/Issue-7/imPlan.md"
  out="$(bash "$R/scripts/pothole-pages.sh" write testproj Issue-7 --for improve)"
  run_id="$(_run_id <<< "$out")"
  dir="$DA_HOME/state/pothole-pages/$run_id"
  [ "$(sed -n 's/^pages=\([0-9]*\) .*/\1/p' <<< "$out")" -eq 1 ]
  id="$(_entry_ids "$dir" | sed -n 1p)"
  [ -n "$id" ]
  line="$(bash "$R/scripts/pothole-pages.sh" check "$run_id" "matched 1 $id pages 1 $(_page_codes "$dir")" | sed -n 's/^line=//p')"
  teardown_phase9_env
  [[ "$line" == 'Pothole register: matched, 1 of '* ]]
  _report "$line" > "$d/r.md"
  run --separate-stderr bash "$LINT" "$d/r.md" subagent --class improve --kind full
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  [ "$output" = 'bugs=0' ]
}

@test "#1358 improve.md tells a checker that stops without a report that the matcher did not return, once" {
  _in 'improve.md' "$(_flat "$R/commands/improve.md")" \
    'send it one message, `The matcher did not return.`' 'A second stop with no report is a crash'
}

# ---- The planner, on both routes: commands/draft.md drafts inline, and a
# dispatched planner reads docs/draft-dispatch-contract.md instead.

_draft_register() { _between "$R/commands/draft.md" '   **Pothole register' '3. **Check for pending'; }
_rule8() { _between "$R/docs/draft-dispatch-contract.md" '8. **The pothole register.**' '9. **'; }

# _finishes <label> <text>: the text finishes the plan after a partial read, and
# says so in it.
_finishes() {
  _in "$1" "$2" \
    'If you could not read all of it, write the `not read whole` form with the reason, head the list of matches `Matches (incomplete):`, and finish the plan.' \
    "The improve step's own check is the backstop." \
    "$COUNT_RULE"
}

@test "#1355 a partial read at draft is written, marks the matches incomplete and finishes the plan" {
  local text
  text="$(_draft_register)"
  _finishes "draft.md's register paragraph" "$text"
  # A dispatched planner does the read, so the main session does not do it too.
  _in "draft.md's register paragraph" "$text" "When a planner will be dispatched, go straight to item 3: the contract's rule 8 gives this to the planner." \
    'If the draft later falls back to inline, do this first and write the line for your own check.'
  _finishes "the draft contract's rule 8" "$(_rule8)"
  # Control: without the mark the same check fails.
  run _finishes control "${text/Matches (incomplete):/Matches:}"
  [ "$status" -eq 1 ]
  _in "the draft contract's rule 8" "$(_rule8)" 'template.sh" --project <project> show potholes' '## Potholes considered' \
    "\`\${CLAUDE_PLUGIN_ROOT}\` is the directory that holds this file's \`docs/\`"
  _in "the draft contract's rule 2" \
    "$(_between "$R/docs/draft-dispatch-contract.md" '2. **Package intent' '3. **')" "rule 8's register check"
}

# _planned_route <label> <text>: what a planner does with the matcher: one retry,
# a plan with no matches after a second failure or a failed write, and the
# no-agent path.
_planned_route() {
  _in "$1" "$2" 'start again from `write`, once.' \
    'After a second failure list no matches and finish the plan.' \
    'When `write` itself fails, do not run it again: write the `not read whole` form with its message as the reason, list no matches and finish the plan.' \
    "$NO_AGENT"
}

@test "#1358 the planner's texts state the one retry, the second failure and the no-agent path" {
  local text rule
  text="$(_draft_register)"
  rule="$(_rule8)"
  _planned_route "draft.md's register paragraph" "$text"
  _planned_route "the draft contract's rule 8" "$rule"
  # Controls: each planted change is seen.
  run _planned_route control "${rule/, once./.}"
  [ "$status" -eq 1 ]
  run _planned_route control "${rule/list no matches/list the matches}"
  [ "$status" -eq 1 ]
  run _planned_route control "${text/you have no Agent tool/you prefer to}"
  [ "$status" -eq 1 ]
  # A partial read's words stand only after the no-agent sentence.
  for text in "$text" "$rule"; do
    [[ "${text%%"$NO_AGENT"*}" != *'could not read all of it'* ]]
  done
  # The dispatching session's one message to a planner that stopped with no plan.
  _in "the draft contract's rule 2" \
    "$(_between "$R/docs/draft-dispatch-contract.md" '2. **Package intent' '3. **')" \
    'send it one message, `The matcher did not return.`' 'After a second such stop, draft inline.' \
    "has not written this round's plan (\`imPlan.md\` is missing, or unchanged since the dispatch)"
}

@test "#1358 a matched plan lists no entries that do not apply" {
  local rule='After a match list no N/A ids: the register line stands for them.'
  _in "draft.md's register paragraph" "$(_draft_register)" "$rule" 'after a whole read of your own, the triggers reviewed and deemed N/A'
  _in "the draft contract's rule 8" "$(_rule8)" "$rule"
  _in 'the plan template' "$(_section "$R/templates/imPlan_template.md" '## Potholes considered' | _flat)" "$rule"
}

@test "#1355 an unedited template makes no register claim" {
  local t="$R/templates/imPlan_template.md"
  run grep -cE '^Pothole register: ' "$t"
  [ "$output" = 0 ]
  _in 'the plan template' "$(_section "$t" '## Potholes considered' | _flat)" "$MATCH_FORM" "$WHOLE_FORM" "$PART_FORM" '`Matches (incomplete):`'
}

# ---- The records of the rule.

@test "#1355 the spec's §5.2 states both forms, --adopted and register=partial" {
  local five
  five="$(awk '/^### 5\.2/{on=1; print; next} on && /^### /{exit} on' "$R/docs/specs/2026-05-19-devagent-plugin-design.md" | _flat)"
  _in 'spec §5.2' "$five" "$WHOLE_FORM" "$PART_FORM" '`--adopted`' 'register=partial' \
    'before the run is recorded' '`--retire improve`' 'a new first run'
}

@test "#1358 the spec states the third form and the always-on hook" {
  local spec="$R/docs/specs/2026-05-19-devagent-plugin-design.md" five eight
  five="$(_between "$spec" '### 5.2' '### 5.3')"
  _in 'spec §5.2' "$five" '`devagent:pothole-matcher`' 'the matcher failed twice: <reason>' \
    'a code shows that a page was opened' 'does not look up the run behind a line' \
    'the place of one entry with the hash of another on the same page returns both' \
    'without its `## Potholes considered`, `## Scope evaluation` and `## Improvements` sections' \
    'the codes cover the register only'
  eight="$(_between "$spec" '### 8.1' '### 8.2')"
  _in 'spec §8.1' "$eight" '**Registered hook, always on:** - `matcher-only-guard.sh`' '`onFailure` stays unset' \
    'a Bash command that starts `claude` is not seen' 'with one exception, `matcher-only-guard.sh`'
  _in 'the requirements' "$(_flat "$R/docs/requirements.md")" 'FR-154: An always-on hook refuses the plan improver and the planner every agent but the pothole matcher'
}

@test "#1358 the README names the prompt, its remedy, and where the matched entries stay" {
  _in 'the README' "$(_section "$R/README.md" '## The pothole matcher' | _flat)" \
    'asks you to approve the commands and the file reads' 'or use auto mode' \
    "start the matcher a second time, it asks about that matcher's page reads too" \
    'improve stops, and a draft lists no matches; that read is not tried again' \
    'The match is tried twice, except after a declined read.' \
    '`~/.claude/devagent/state/pothole-pages/` for 24 hours' 'With a small register that saves little'
}

@test "#1358 a changelog entry describes the matcher" {
  local cl
  cl="$(changelog_text "$R")"
  [ -n "$(_cl_entry '(#1358)' 'devagent:pothole-matcher' 'always on' 'restart' <<< "$cl")" ]
}

@test "#1355 a changelog entry describes the change" {
  local cl
  cl="$(changelog_text "$R")"
  [ -n "$(_cl_entry '(#1355)' 'pothole register' 'restart' <<< "$cl")" ]
}
