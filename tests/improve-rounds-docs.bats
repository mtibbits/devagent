#!/usr/bin/env bats
# tests/improve-rounds-docs.bats — #929: the homes of improve's fix-and-recheck
# loop pin its claims, not its phrasings: commands/improve.md (the loop, the
# questions, the answers, the handoff), agents/plan-improver.md (the re-check
# brief), skills/core-improve/SKILL.md (the fork prompt's branch),
# docs/checking-dispatch-contract.md (the run, the re-check dispatch, the
# improve lint), and, for the standing answers, draft, scope and prune.
# Not tagged for Git Bash: it reads documents.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
. "${BATS_TEST_DIRNAME}/lib/changelog-text.bash"

R="$PLUGIN_ROOT"
IMP="$R/commands/improve.md"
AG="$R/agents/plan-improver.md"
SK="$R/skills/core-improve/SKILL.md"
CT="$R/docs/checking-dispatch-contract.md"

setup() { setup_tmp_devagent_home; }
teardown() { teardown_tmp_devagent_home; }

# _flat, _has, _lacks, _section, _block and _validate (#930: shared with
# tests/review-rounds-docs.bats).
load 'lib/rounds-docs'

@test "improve.md: no ten-bug halt, no Improvements halt; status, the improve lint, then record before triage" {
  _lacks "$IMP" 'More than 10 bugs surface' 'Plan already has an `## Improvements` section'
  _has "$IMP" 'checklist-round.sh" "$ISSUE_DIR" improve status' '--class improve --kind' 'improve record'
  local st rec tri
  st="$(grep -nF 'improve status' "$IMP" | head -1 | cut -d: -f1)"
  rec="$(grep -nF 'improve record' "$IMP" | head -1 | cut -d: -f1)"
  tri="$(grep -nE '^[0-9]+\. \*\*Triage' "$IMP" | head -1 | cut -d: -f1)"
  [ -n "$st" ] && [ -n "$rec" ] && [ -n "$tri" ]
  [ "$st" -lt "$rec" ] && [ "$rec" -lt "$tri" ]
}

@test "improve.md: record's exit table is complete; only 0, 3 and 4 continue" {
  local rec
  rec="$(awk '/^[0-9]+\. \*\*Record/ {on = 1} on && /^[0-9]+\. \*\*Triage/ {exit} on {print}' "$IMP" | tr -s '[:space:]' ' ')"
  [ -n "$rec" ]
  grep -qF '0, 3 and 4 continue' <<< "$rec"
  grep -qF 'any other exit' <<< "$rec"
  grep -qF 'never a hold' <<< "$rec"
  grep -qF '§5.2' <<< "$rec"
}

@test "improve.md: the question example passes question_validate for step improve, with four options, two grant tags and both lead sentences" {
  _block "$IMP" '**The cap and no-change question**' > "$BATS_TEST_TMPDIR/q.md"
  [ "$(grep -c '^- `[a-d]` ' "$BATS_TEST_TMPDIR/q.md")" -eq 4 ]
  [ "$(grep -c '\[grant: improve +3\]' "$BATS_TEST_TMPDIR/q.md")" -eq 2 ]
  run _validate "$BATS_TEST_TMPDIR/q.md" improve
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output" >&2; cat "$BATS_TEST_TMPDIR/q.md" >&2; return 1; }
  _has "$IMP" 'The fixes for the previous round made no change.' 'Improve has used its allowed rounds.'
  # AC8: the Evidence lists every run's report, not only the last.
  awk '/^## Evidence$/{on=1; next} on' "$BATS_TEST_TMPDIR/q.md" > "$BATS_TEST_TMPDIR/ev.txt"
  grep -qxF 'analysis/<date>-improve-run1.md' "$BATS_TEST_TMPDIR/ev.txt"
  grep -qxF 'analysis/<date>-improve-run<R>.md' "$BATS_TEST_TMPDIR/ev.txt"
  tr -s '[:space:]' ' ' < "$IMP" | grep -qF "lists every run's report, one path per line, run 1 to run \`<R>\`"
}

@test "improve.md: F7b passes question_validate" {
  _block "$IMP" '**The at-once question**' > "$BATS_TEST_TMPDIR/q.md"
  [ "$(grep -c '^- `[ab]` ' "$BATS_TEST_TMPDIR/q.md")" -eq 2 ]
  run grep -qF '[grant:' "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 1 ]
  run _validate "$BATS_TEST_TMPDIR/q.md" improve
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output" >&2; cat "$BATS_TEST_TMPDIR/q.md" >&2; return 1; }
  _has "$IMP" 'resolved <K>'
}

@test "improve.md: each answer's first action, the acted-on template by pointer, no self-grant, no /devagent:answer" {
  local ans
  ans="$(_section "$IMP" '## Answers' | tr -s '[:space:]' ' ')"
  [ -n "$ans" ]
  grep -qF '`a`' <<< "$ans"
  grep -qF 'redraft.sh <project> <issue>' <<< "$ans"
  grep -qF '[defer]' <<< "$ans"
  grep -qF 'deferred <K> open findings to prune (question <NN>)' <<< "$ans"
  grep -qF 'checklist-stuck.sh --name improve' <<< "$ans"
  grep -qF 'operator aborted at improve run <R>' <<< "$ans"
  grep -qF 'skills/next/references/operator-questions.md' <<< "$ans"
  grep -qF 'never grant yourself rounds' <<< "$ans"
  grep -qF 'never write a `grant:` or `round:` line' <<< "$ans"
  _lacks "$IMP" '/devagent:answer'
}

@test "improve.md: a re-check dispatch names the previous report and the saved plan, by F8's names" {
  _has "$IMP" 'analysis/*-improve-run<run>.md' 'analysis/*-imPlan-run<run>.md' 'mode: recheck' \
    'redraft.sh <project> <issue> --save' 'redraft.sh <project> <issue> --adopt'
  _has "$IMP" 'never a `.candidate.md`'
}

@test "improve.md: the handoff runs per exit" {
  local h
  h="$(_section "$IMP" '## Completion handoff' | tr -s '[:space:]' ' ')"
  grep -qF 'Clean:' <<< "$h"
  grep -qF 'Re-draft' <<< "$h"
  grep -qF 'no mark' <<< "$h"
  grep -qF 'never follow `CHAIN:`' <<< "$h"
  grep -qF 'checklist-mark.sh" --by-name "$ISSUE_DIR" improve x' <<< "$h"
}

@test "plan-improver.md: the re-check brief limits new bugs to changed Tasks, asks for no register read, and its ledger example passes the lint; the count line, the hint and cannot-ask stay" {
  local re
  re="$(_section "$AG" '## Re-check (mode: recheck)' | tr -s '[:space:]' ' ')"
  [ -n "$re" ]
  grep -qF 'saved plan' <<< "$re"
  grep -qF 'differs from the saved plan' <<< "$re"
  grep -qF 'Do not resolve the pothole register' <<< "$re"
  grep -qF '## Previous bugs' <<< "$re"
  grep -qF 'new-only' <<< "$re"
  _has "$AG" 'B bugs, S side-effects, A ambiguities' 'You cannot ask.' 'recommend returning to draft'
  # The example ledger, in a re-check report against a previous report of 2 bugs.
  local ex
  ex="$(_section "$AG" '## Re-check (mode: recheck)' | grep -E '^ *- (P|N)[0-9]+: ' | sed 's/^ *//')"
  [ "$(grep -c '' <<< "$ex")" -ge 3 ]
  local open new b
  open="$(grep -c ': open' <<< "$ex")"
  new="$(grep -c ': new' <<< "$ex")"
  b=$(( open + new ))
  {
    printf 'context: subagent\nmodel: fable\n\n# Improve findings\n\n## Summary\n%s bugs, 0 side-effects, 0 ambiguities\n\n## Previous bugs\n%s\n\n### Bugs\n' "$b" "$ex"
    for ((i = 1; i <= b; i++)); do echo "- bug $i: Task 2"; done
  } > "$BATS_TEST_TMPDIR/r.md"
  local np
  np="$(grep -c '^- P' <<< "$ex")"
  {
    printf 'context: subagent\nmodel: fable\n\n# Improve findings\n\n## Summary\n%s bugs, 0 side-effects, 0 ambiguities\n\n### Bugs\n' "$np"
    for ((i = 1; i <= np; i++)); do echo "- old bug $i: Task 2"; done
    # filler items under another heading are not ### Bugs items of p.md's count
    printf -- '### Ambiguities\n- filler a\n- filler b\n- filler c\n'
  } > "$BATS_TEST_TMPDIR/p.md"
  run --separate-stderr "$R/scripts/dispatch-lint.sh" "$BATS_TEST_TMPDIR/r.md" subagent --class improve --kind recheck --prev "$BATS_TEST_TMPDIR/p.md"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "bugs=$b" ]
}

@test "core-improve: the per-run name and the recheck branch, still a pure fork prompt" {
  _has "$SK" 'improve-run<R>.md' 'mode: recheck'
  _lacks "$SK" 'YYYY-MM-DD-improve.md'
  grep -qx 'context: fork' "$SK"
  grep -qx 'agent: devagent:plan-improver' "$SK"
}

@test "checking-dispatch-contract.md: what a run is, the re-check dispatch, inline improve reports linted, one bash fence" {
  _has "$CT" 'A run is' '§5.2' 'mode: recheck' 'pastes neither'
  _has "$CT" 'whose `<CLASS>` delta lints its inline reports'
  [ "$(grep -c '^ *```bash' "$CT")" -eq 1 ]
}

@test "the contract's CLASS row and rung 6 name improve" {
  local row
  row="$(grep -F '| `<CLASS>` |' "$CT")"
  grep -qF -- '--class improve --kind' <<< "$row"
  _has "$CT" 'appending `<CLASS>` whenever this step'"'"'s delta names one'
  # The redmr and preship readings are unchanged.
  _has "$R/commands/redmr.md" '--class redmr'
  _has "$R/commands/preship.md" '--class preship'
}

@test "the report name has one spelling in its five homes" {
  local f
  for f in "$IMP" "$AG" "$SK"; do
    _lacks "$f" 'YYYY-MM-DD-improve.md' '<date>-improve.md'
    _has "$f" 'improve-run<'
  done
  [ "$(grep -c 'improve-run<' "$IMP")" -ge 3 ]
}

# ---- Task 5: the standing answers in draft, scope and prune ------------------

DR="$R/commands/draft.md"
DDC="$R/docs/draft-dispatch-contract.md"
SC="$R/commands/scope.md"
CS="$R/skills/core-scope/SKILL.md"
PR="$R/commands/prune.md"
CP="$R/skills/core-prune/SKILL.md"

@test "draft.md: an existing plan is overwritten without a question only after redraft.sh --saved exits 0, or in a later revision block" {
  local h
  h="$(_section "$DR" '## Halt and ask if' | tr -s '[:space:]' ' ')"
  grep -qF 'redraft.sh" <project> <issue> --saved' <<< "$h"
  grep -qF 'Exit 0' <<< "$h"
  grep -qF 'overwrite it with no prompt' <<< "$h"
  # #1339: exit 1 asks in the first block, and saves then overwrites in a later one.
  grep -qF 'Exit 1 in a revision block after the first' <<< "$h"
  grep -qF -- '--save-replaced' <<< "$h"
  grep -qF 'Exit 1 in the first block, or with no such heading: ask "An existing plan"' <<< "$h"
  grep -qF 'or `redraft.sh` in the entry above (`--saved` on any exit but 0, 1 and 3, any other call on any exit but 0), stops on a script' <<< "$h"
  grep -qF 'Dispatch contract rule 4' <<< "$h"
}

@test "draft.md: --saved exit 3 finishes the re-draft" {
  local h
  h="$(_section "$DR" '## Halt and ask if' | tr -s '[:space:]' ' ')"
  grep -qF 'Exit 3' <<< "$h"
  grep -qF 'run `redraft.sh <project> <issue>`, then `--saved` again' <<< "$h"
}

@test "draft contract: a re-draft names the run-R report and counts rounds after the marker" {
  _has "$DDC" 'analysis/<date>-improve-run<R>.md' 'REQUIRED input' 'Re-draft after improve run <R>.' \
    'below the last such line'
}

@test "scope.md and core-scope: a second evaluation is appended as (revision N) with no prompt, N counted from the headings" {
  local f
  for f in "$SC" "$CS"; do
    _has "$f" '## Scope evaluation (revision N)' 'with no prompt' 'plus one'
  done
  _lacks "$SC" 'overwrite? new sub-section? abort?'
  _lacks "$CS" 'ask whether to overwrite, append a new revision sub-section, or abort'
  # The estimate-line rules for an appended section stay.
  _has "$CS" 'earlier estimate lines are never edited'
}

@test "prune.md and core-prune: every Improvements section is read" {
  _has "$PR" '## Improvements (round N)'
  _has "$CP" '## Improvements (round N)' 'every triage section'
  _lacks "$PR" '2. Verify `imPlan.md` exists with `## Improvements` section.'
}

@test "prune: a round-only plan passes verify and moves its [defer] items" {
  local v h
  v="$(grep -E '^2\. Verify' "$PR" | tr -s '[:space:]' ' ')"
  grep -qF '## Improvements (round N)' <<< "$v"
  h="$(_section "$PR" '## Halt and ask if' | tr -s '[:space:]' ' ')"
  grep -qF '## Improvements (round N)' <<< "$h"
  # The one-task exception reads every triage section.
  _has "$PR" 'every triage section has no `[defer]` item'
  _has "$CP" 'every triage section has no `[defer]` item'
}

# ---- Task 6: spec, requirements, README, site, changelog ---------------------

SPEC="$R/docs/specs/2026-05-19-devagent-plugin-design.md"
REQ="$R/docs/requirements.md"
SITE="$R/docs-site/workflow.md"
README="$R/README.md"
OQ="$R/skills/next/references/operator-questions.md"

# _spec52: spec §5.2, joined to one line.
_spec52() { awk '/^### 5\.2 /{on=1} /^### 5\.3 /{on=0} on' "$SPEC" | tr -s '[:space:]' ' '; }

@test "spec 5.2: the redraft entry and the #930 sentence" {
  local s
  s="$(_spec52)"
  grep -qF '**The re-draft (#929).**' <<< "$s"
  grep -qF 'scripts/redraft.sh' <<< "$s"
  grep -qF 'redraft: run <R>: plan saved as analysis/<file>; draft, scope and improve pending' <<< "$s"
  grep -qF '#930' <<< "$s"
  grep -qF 'review and redmr' <<< "$s"
}

@test "spec 5.2: the redraft name is reserved and its two gates are stated" {
  local s
  s="$(_spec52)"
  grep -qF 'step names grant, round, redraft and wave' <<< "$s"
  grep -qF 'can only make a run full' <<< "$s"
  grep -qF -- '--saved' <<< "$s"
  grep -qF 'short-circuit' <<< "$s"
  grep -qF 'improve-run<N>.md' <<< "$s"
  grep -qF 'imPlan-run<N>.md' <<< "$s"
  grep -qF -- '-r<N>' <<< "$s"
}

@test "spec 6.3: the improve row names the loop and the ruling's date" {
  local row
  row="$(grep -E '^\| 5 \| `/devagent:improve`' "$SPEC")"
  grep -qF 'fix-and-recheck' <<< "$row"
  grep -qF '2026-11-08' <<< "$row"
  grep -qF '§5.2' <<< "$row"
}

@test "spec 7.6: improve's standing answer and the guards name redraft" {
  local s g
  s="$(awk '/^### 7\.6 /{on=1} /^### 7\.7 |^## 8\. /{on=0} on' "$SPEC" | tr -s '[:space:]' ' ')"
  grep -qF '**Improve rounds (#929, operator ruling of 2026-11-08).**' <<< "$s"
  grep -qF 'three rounds' <<< "$s"
  grep -qF 'Improvements (revision N)' <<< "$s" || grep -qF 'Scope evaluation (revision N)' <<< "$s"
  g="$(grep -A8 '^\*\*Guards (#963).\*\*' "$SPEC" | tr -s '[:space:]' ' ')"
  grep -qF 'redraft' <<< "$g"
  grep -qF 'redraft.sh' "$SPEC"
  grep -qF 'checklist-{init,advance,mark,log,round,stuck,unstuck}.sh' "$SPEC"
  grep -qE '├── redraft\.sh|redraft\.sh \(#929' "$SPEC"
}

@test "requirements and the site describe rounds, not the ten-bug halt" {
  local fr row
  fr="$(awk '/^- FR-21:/{on=1; print; next} on && /^- FR-/{exit} on' "$REQ" | tr -s '[:space:]' ' ')"
  grep -qF 'rounds' <<< "$fr"
  grep -qF 'three' <<< "$fr"
  row="$(grep -E '^\| 5 +\| `improve`' "$SITE")"
  grep -qF 'rounds' <<< "$row"
  _lacks "$REQ" 'more than 10 bugs'
}

@test "requirements: FR-37, FR-123, FR-124 describe the improve class and rounds" {
  local f
  f="$(awk '/^- FR-37:/{on=1; print; next} on && /^- FR-|^#/{exit} on' "$REQ" | tr -s '[:space:]' ' ')"
  grep -qF 'improve report' <<< "$f"
  f="$(awk '/^- FR-123:/{on=1; print; next} on && /^- FR-|^#/{exit} on' "$REQ" | tr -s '[:space:]' ' ')"
  grep -qF '#929' <<< "$f"
  f="$(awk '/^- FR-124:/{on=1; print; next} on && /^- FR-|^#/{exit} on' "$REQ" | tr -s '[:space:]' ' ')"
  grep -qF 'improve' <<< "$f"
  grep -qF '#929' <<< "$f"
  grep -qF '#930' <<< "$f"
}

@test "README names redraft.sh; the hold-guarded lists name redraft and review-wave.sh reopen" {
  grep -qF 'redraft.sh' "$README"
  tr -s '[:space:]' ' ' < "$README" | grep -qF 'checklist-unstuck, stuck, checklist-stuck, redraft, `review-wave.sh reopen`)'
  tr -s '[:space:]' ' ' < "$README" | grep -qF 'refuses the step names `grant`, `round`, `redraft` and `wave`'
  tr -s '[:space:]' ' ' < "$OQ" | grep -qF 'stuck, checklist-stuck, redraft and `review-wave.sh reopen` exit `operator-question`'
  _has "$SPEC" 'stuck and checklist-stuck, redraft (#929), and `review-wave.sh reopen` (#669)'
}

@test "the reserved question step names include wave in every home (#669)" {
  _has "$OQ" 'it refuses the step names `grant`, `round`, `redraft` and `wave`, exit `2`'
  [ "$(_flat "$OQ" | grep -oF 'other than `grant`, `round`, `redraft` and `wave`' | wc -l)" -eq 2 ]
  [ "$(_flat "$SPEC" | grep -oF 'other than `grant`, `round`, `redraft` and `wave`' | wc -l)" -eq 5 ]
  _lacks "$OQ" 'other than `grant`, `round` and `redraft`' 'step names `grant`, `round` and `redraft`'
  _lacks "$SPEC" 'other than `grant`, `round` and `redraft`' 'or is `grant` or `round`'
  _has "$R/commands/checklist-log.md" '`reserved`: the step name is `grant`, `round`, `redraft` or `wave`'
}

@test "the changelog has this issue's entry (#929)" {
  local cl; cl="$(changelog_text "$R")"
  [[ "$cl" == *"- **Changed: improve's ten-bug halt becomes fix-and-recheck rounds (#929).**"* ]]
  [[ "$cl" == *'redraft.sh'* ]]
}

# ---- Final review fix pass (#929) -------------------------------------------

@test "final: improve.md checks improve is the current step before any dispatch" {
  local one
  one="$(awk '/^1\. Resolve/{on=1} /^2\. /{exit} on' "$IMP" | tr -s '[:space:]' ' ')"
  grep -qF 'improve is the current step' <<< "$one"
}

@test "final: a resumed cap hold never calls --save again and triages first" {
  local three ten
  three="$(awk '/^3\. \*\*Status/{on=1} /^4\. /{exit} on' "$IMP" | tr -s '[:space:]' ' ')"
  grep -qF 'go to 9 first' <<< "$three"
  ten="$(awk '/^10\. \*\*Route/{on=1} /^## Questions/{exit} on' "$IMP" | tr -s '[:space:]' ' ')"
  grep -qF 'unless a saved copy of run `<run>` is already on disk' <<< "$ten"
  grep -qF 'saved-differs' <<< "$ten"
}

@test "final: <run> is record's run from step 8 on" {
  tr -s '[:space:]' ' ' < "$IMP" | grep -qF 'from step 8 on it is the `run=` that `record` printed'
}

@test "final: the answer is read against status, so at-once b is never the cap's b" {
  local two
  two="$(awk '/^2\. \*\*Answer first/{on=1} /^3\. /{exit} on' "$IMP" | tr -s '[:space:]' ' ')"
  grep -qF 'run step 3' <<< "$two"
  grep -qF 'at-once answer' <<< "$two"
}

@test "final: the cap route re-tags applied findings [merged]" {
  local ten
  ten="$(awk '/^ *- Exit 3 or 4:/{on=1} on&&/^ *Every `redraft.sh` call/{exit} on' "$IMP" | tr -s '[:space:]' ' ')"
  grep -qF '[merged]' <<< "$ten"
}

@test "final: the brief rules the Bugs list shape the lint counts" {
  _has "$AG" 'exactly B top-level list items' 'with none, write a plain line' 'prose under `## Summary`'
}

@test "final: lint - a zero-bug report with a plain line passes, a 'None' bullet is rejected" {
  local d="$BATS_TEST_TMPDIR"
  printf 'context: subagent\nmodel: opus\n\n# Improve findings\n\n## Summary\n0 bugs, 0 side-effects, 0 ambiguities\nPothole register: read whole, 3 entries\n\n### Bugs\nNone.\n\n### Unintended side effects\nNone.\n\n### Ambiguities\nNone.\n' > "$d/ok.md"
  run bash "$R/scripts/dispatch-lint.sh" "$d/ok.md" subagent --class improve --kind full
  [ "$status" -eq 0 ]
  [ "${lines[${#lines[@]}-1]}" = "bugs=0" ]
  sed 's/^None\.$/- None found./' "$d/ok.md" > "$d/bullet.md"
  run bash "$R/scripts/dispatch-lint.sh" "$d/bullet.md" subagent --class improve --kind full
  [ "$status" -eq 1 ]
}

@test "final: an inline re-draft reads the run's report too" {
  local three
  three="$(awk '/^3\. \*\*Check for pending review comments/{on=1} /^4\. /{exit} on' "$DR" | tr -s '[:space:]' ' ')"
  grep -qF "while a \`redraft:\` Log entry follows improve's last \`round:\` entry" <<< "$three"
  grep -qF 'in every draft round, not only the first' <<< "$three"
  grep -qF 'improve-run<R>.md' <<< "$three"
  tr -s '[:space:]' ' ' < "$DDC" | grep -qF "while a \`redraft:\` Log entry follows improve's last \`round:\` entry, in every dispatch round"
}

@test "final: improve's clean resume rule stops at a reset marker" {
  local four
  four="$(awk '/^4\. \*\*Resume from disk/{on=1} /^5\. /{exit} on' "$R/commands/improve.md" | tr -s '[:space:]' ' ')"
  grep -qF 'The last round line is clean, no `revise:` or `redraft:` entry follows it, and a triage section cites' <<< "$four"
  # The rewrite rule is a re-check's only, and a rewrite that changes nothing
  # still reaches record's no-change exit.
  grep -qF "\`kind\` is \`recheck\`, a triage section cites run \`<run>\`'s report" <<< "$four"
  grep -qF 'goes on to 5 and dispatches the re-check, so `record` returns 4 (no change)' <<< "$four"
}

@test "final: spec 5.2 names the saved file and the refusals as the script does" {
  local s
  s="$(_spec52)"
  grep -qF 'saves the plan as `analysis/<date>-imPlan-run<R>.md`' <<< "$s"
  grep -qF 'other bytes' <<< "$s"
  grep -qF 'a held issue exits `operator-question`' <<< "$s"
  grep -qF -- '--adopt <candidate> <N> <pass|reject>' <<< "$s"
  ! grep -qF 'only `redraft.sh` writes one' <<< "$s" || false
  grep -qF 'step names `grant`, `round`, `redraft` and `wave` ("Reserved step names")' <<< "$s"
}

# ---- #1355: the partial-read stop, and who passes the lint's --adopted.

# _between <from> <to>: improve.md's lines from the one that starts with <from>
# up to the next that starts with <to>, flattened.
_between() {
  awk -v a="$1" -v b="$2" 'index($0, a) == 1 {on = 1; print; next} on && index($0, b) == 1 {exit} on' "$IMP" | _flat
}

# _stop_order <text>: the entry retires the report before it writes the STUCK,
# and records nothing.
_stop_order() {
  local t="$1" before
  _in 'the partial-read stop' "$t" 'register=partial' '--retire improve' 'checklist-stuck.sh" --unattended-only --name improve' \
    'record nothing' 'never follow `CHAIN:`' || return 1
  before="${t%%--retire improve*}"
  [[ "$before" != *checklist-stuck.sh* ]] || { echo 'checklist-stuck.sh comes before --retire improve' >&2; return 1; }
}

@test "#1355 improve.md sends register=partial to the stop before 7 and 8" {
  local four six stop
  four="$(_between '4. **Resume from disk**' '5. **')"
  _in 'step 4' "$four" '`register=partial`' 'the partial-read stop' 'otherwise go to 7'
  six="$(_between '6. **Adopt.**' '7. **')"
  _in 'step 6' "$six" '`register=partial`' 'the partial-read stop' 'never to 7'
  stop="$(_between '- Stop: the lint printed `register=partial`' '## ')"
  _in 'the stop' "$stop" 'Do this before 7 and 8' 'a new first run' 'When `--retire` exits non-zero' 'mark nothing yourself' \
    'the pothole register was not read whole (<reason>), and its report could not be retired (<stderr>): clear both causes; then /devagent:unstuck <project>'
  _in 'the handoff' "$(_section "$IMP" '## Completion handoff' | _flat)" 'Holds, abort and the partial-read stop'
  # Neither a re-dispatched checker nor an inline rewrite may just add the line.
  _in 'step 6' "$six" 'for a missing register line, telling the checker to read the whole register first' \
    'rewritten once against that rule, after the same read'
  _stop_order "$stop"
  # Control: with its two commands swapped, the same check fails.
  local swapped
  swapped="$(sed -e 's/--retire improve/@@/g' -e 's/checklist-stuck\.sh" --unattended-only --name improve/--retire improve/g' \
    -e 's/@@/checklist-stuck.sh" --unattended-only --name improve/g' <<< "$stop")"
  [ "$swapped" != "$stop" ]
  run _stop_order "$swapped"
  [ "$status" -eq 1 ]
  [[ "$output" == *'comes before --retire improve'* ]]
}

@test "#1355 only the resume, the at-once answer and the cap question pass --adopted" {
  local six cmd
  six="$(_between '6. **Adopt.**' '7. **')"
  # Step 6's subject is its command alone: its prose may name the flag.
  cmd="$(grep -oE '`dispatch-lint\.sh <candidate>[^`]*`' <<< "$six")"
  [ -n "$cmd" ]
  run grep -c -- '--adopted' <<< "$cmd"
  [ "$output" = 0 ]
  _in 'step 6' "$six" 'never passes `--adopted`'
  _in 'step 4' "$(_between '4. **Resume from disk**' '5. **')" '`--adopted`'
  _in 'the at-once answer' "$(_between '- An at-once answer' '- A text answer')" '`--adopted`'
  _in 'the cap question' "$(_between '**The cap and no-change question**' '**The at-once question**')" '`--adopted`'
}

@test "#1355 improve.md: a resumed report that says in prose that the register was unresolvable still halts" {
  _in 'the halts' "$(_section "$IMP" '## Halt and ask if' | _flat)" \
    'in a resumed report with no register line, a register that could not be resolved'
}

@test "#1331 improve runs --resume before Answer first's read" {
  local res ans item
  item="$(awk '/^2\. \*\*Answer first/ {on = 1} on && /^3\. / {exit} on {print}' "$IMP")"
  [ -n "$item" ]
  _in 'item 2' "$(_flat <<<"$item")" 'scripts/post.sh" <project> <issue> --resume' 'skills/next/references/tracker-posts.md' 'exit 0 goes on' \
    'first write again each post it reports `closed superseded`'
  res="$(grep -nF 'post.sh" <project> <issue> --resume' <<<"$item" | head -1 | cut -d: -f1)"
  ans="$(grep -nF 'answer-for-step.sh" <project> <issue> improve --blocking' <<<"$item" | head -1 | cut -d: -f1)"
  [ -n "$res" ] && [ -n "$ans" ]
  [ "$res" -lt "$ans" ]
}
