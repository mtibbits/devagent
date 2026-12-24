#!/usr/bin/env bats
# tests/closeout-questions.bats — #1340: every halt of document, draftmr, impact
# and lessonslearned is an Ask (a recorded question) or a Stop, as #1339 made
# the planning and build steps'. Each step's documented questions are extracted
# from its command file and run through hold.sh, answer.sh, resume.sh and
# answer-for-step.sh as written, with the harness tests/step-questions.bats uses
# (tests/lib/step-questions.bash). A file of its own, because that one already
# takes about a minute and CI shards by file.
# Not tagged for Git Bash: its subject is documents, and the scripts it runs
# have tagged files of their own.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/rounds-docs'
load 'lib/step-questions'

setup() {
  setup_tmp_devagent_home
  unset DEVAGENT_UNATTENDED
}
teardown() { teardown_tmp_devagent_home; }

# _Q: `<step>|<marker in commands/<step>.md>|<option ids in order>|<an Evidence line>`,
# one row per question. The first id is the recommended one.
_Q=(
  'document|**The record does not match the plan**|record-as-found stop|- not shown: <Definition of done item>'
  'draftmr|**Open analyzer findings**|stop list-in-mr|- <tool>: <finding line>'
  'draftmr|**mr.md has content**|rewrite keep stop|- mr.md blob <hash>'
  'impact|**No measurements**|qualitative-only stop|- Labels: <labels>'
  "impact|**The note contradicts the evidence**|use-evidence record-both|- <file>: <measured line>; note: <the note's figure>"
)

# CLOSEOUT_FILES: the command and skill files of the steps converted so far.
CLOSEOUT_FILES=(
  commands/document.md skills/core-document-actual-work/SKILL.md
  commands/draftmr.md skills/core-draft-mr/SKILL.md
  commands/impact.md skills/core-impact/SKILL.md
)

DOC="$R/commands/document.md"
DOC_SK="$R/skills/core-document-actual-work/SKILL.md"
DMR="$R/commands/draftmr.md"
DMR_SK="$R/skills/core-draft-mr/SKILL.md"
IMP="$R/commands/impact.md"
IMP_SK="$R/skills/core-impact/SKILL.md"

# _option_scripts <step> <id>: the scripts, other than `stop`'s, that the option
# names accept the call from the resumed step.
_option_scripts() {
  case "$1 $2" in
    'draftmr rewrite')
      printf 'the body that was there\n' > "$D/mr.md"
      run "$S/redraft.sh" toy Issue-7 --blob --file mr.md
      [ "$status" -eq 0 ] || { echo "--blob --file: rc=$status $output" >&2; return 1; }
      [[ "$output" =~ ^mr\.md\ blob\ [0-9a-f]{40,64}$ ]] || { echo "--blob --file: $output" >&2; return 1; }
      run "$S/redraft.sh" toy Issue-7 --save-replaced --file mr.md
      [ "$status" -eq 0 ] || { echo "--save-replaced --file: rc=$status $output" >&2; return 1; }
      [ "$output" = "$D/mr-replaced.md" ]
      cmp "$output" "$D/mr.md" ;;
  esac
}

# _option_bullet <command file> <id>: what the option does, the `- `<id>`: `
# bullet under ## Questions, flattened.
_option_bullet() {
  _section "$1" '## Questions' | awk -v id="$2" '
    index($0, "- `" id "`: ") == 1 {on = 1; print; next}
    on && (/^- `/ || /^\*\*/ || /^[^ ]/ && !/^$/) {on = 0}
    on {print}' | _flat
}

# _answered <step> <marker> <id>: the step, held unattended on that question,
# answered and resumed: the door returns the answer.
_answered() {
  local f="$BATS_TEST_TMPDIR/asked.md"
  _q_doc "$1" "$2" "$f"
  export CLAUDE_PLUGIN_ROOT="$R"
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step "$1" --reason "r" --question-file "$f"
  [ "$status" -eq 0 ] || { echo "hold rc=$status $output" >&2; return 1; }
  run "$S/answer.sh" toy Issue-7 01 "$3"
  [ "$status" -eq 0 ] || { echo "answer rc=$status $output" >&2; return 1; }
  run "$S/resume.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "resume rc=$status $output" >&2; return 1; }
  _door "$1"
  [ "$output" = "$D/questions/01-$1.md"$'\t'"$3" ] || { echo "door: $output" >&2; return 1; }
}

# _skill_of <step>: the step's skill file, a path under $R.
_skill_of() {
  case "$1" in
    document) echo skills/core-document-actual-work/SKILL.md ;;
    draftmr) echo skills/core-draft-mr/SKILL.md ;;
    impact) echo skills/core-impact/SKILL.md ;;
    lessonslearned) echo skills/core-lessons-learned/SKILL.md ;;
    *) return 1 ;;
  esac
}

# _asks <file>: the Ask entries of its "Halt and ask if" section, one a line.
_asks() {
  _section "$1" '## Halt and ask if' \
    | awk '/^- / {if (e != "") print e; e = $0; next} NF {e = e " " $0} END {if (e != "") print e}' \
    | tr -s '[:space:]' ' ' | sed -E 's/ - (Ask|Stop): /\n- \1: /g' | grep '^- Ask: ' || true
}

# _checklist <skill file>: its Checklist section, flattened.
_checklist() { _section "$1" '## Checklist' | _flat; }

# ---- the harness ---------------------------------------------------------------

@test "#1340 the shared harness fails on a question block with two recommended options, and on a skip request" {
  # The copied tree holds the two files the plants edit; the validator's
  # libraries are read in place.
  local T="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$T/commands" "$T/skills/core-prune"
  cp "$PLUGIN_ROOT/commands/prune.md" "$T/commands/"
  cp "$PLUGIN_ROOT/skills/core-prune/SKILL.md" "$T/skills/core-prune/"
  ln -s "$PLUGIN_ROOT/scripts" "$T/scripts"
  R="$T"
  _Q=('prune|**No task left**|keep-all stop|- <task heading>')
  # The copy as it stands passes both checks, so a failure below is the plant's.
  run _check_questions 1
  [ "$status" -eq 0 ] || { echo "unplanted: $output" >&2; return 1; }
  run _check_skips commands/prune.md skills/core-prune/SKILL.md
  [ "$status" -eq 0 ] || { echo "unplanted: $output" >&2; return 1; }
  # A count that is not the table's.
  run _check_questions 2
  [ "$status" -ne 0 ]
  # Two recommended options.
  sed -i -E 's/^(    - `stop`) /\1 (recommended) /' "$T/commands/prune.md"
  run _check_questions 1
  [ "$status" -ne 0 ]
  [[ "$output" == *"not one recommended"* ]] || { echo "$output" >&2; return 1; }
  # A skip request.
  printf '\nIf nothing applies, surface the skip request for confirmation.\n' >> "$T/skills/core-prune/SKILL.md"
  run _check_skips commands/prune.md skills/core-prune/SKILL.md
  [ "$status" -ne 0 ]
  [[ "$output" == *"skills/core-prune/SKILL.md still has: surface the skip request"* ]] || { echo "$output" >&2; return 1; }
}

# ---- every step ----------------------------------------------------------------

@test "#1340 each documented question has its options, the first recommended, and its Evidence line" {
  _check_questions 5
}

@test "#1340 no closeout step asks to be skipped" {
  [ "${#CLOSEOUT_FILES[@]}" -eq 6 ]
  _check_skips "${CLOSEOUT_FILES[@]}"
}

@test "#1340 each question is asked from one place" {
  local step marker ids ev name cmd skill hits id n=0
  while IFS='|' read -r step marker ids ev; do
    n=$((n + 1))
    name="${marker//\*/}"
    cmd="commands/$step.md"
    skill="$(_skill_of "$step")"
    # The marker stands alone on a line once over every command and skill: in the command file.
    hits="$(cd "$R" && grep -lxF -- "$marker" commands/*.md skills/*/SKILL.md)"
    [ "$hits" = "$cmd" ] || { echo "$marker stands in: $hits" >&2; return 1; }
    [ "$(grep -cxF -- "$marker" "$R/$cmd")" -eq 1 ] || { echo "$marker: not once in $cmd" >&2; return 1; }
    # Both files have an Ask entry that names it, and the skill's points to the command file.
    _asks "$R/$cmd" | grep -qF -- "\"$name\"" || { echo "$cmd: no Ask entry names \"$name\"" >&2; return 1; }
    _asks "$R/$skill" | grep -F -- "\"$name\"" | grep -qF -- "\`$cmd\`" \
      || { echo "$skill: no Ask entry names \"$name\" and $cmd" >&2; return 1; }
    # The skill holds no question text and no option list.
    ! grep -qE '^ *## (Question|Impediment|Options|Evidence)$' "$R/$skill" \
      || { echo "$skill has a question block" >&2; return 1; }
    for id in $ids; do
      ! grep -qE "^ *- \`$id\`( \(recommended\))? " "$R/$skill" || { echo "$skill lists option $id" >&2; return 1; }
    done
  done < <(_q_rows)
  [ "$n" -gt 0 ]
  [ "$n" -eq "${#_Q[@]}" ]
}

# ---- document ------------------------------------------------------------------

@test "#1340 document's question is held, answered, returned until logged, and stop marks the step" { _cycle document; }

@test "#1340 document gathers every point before it asks, and an unticked box is none" {
  local c head
  c="$(_checklist "$DOC_SK")"
  # The door, before item 1.
  head="$(_section "$DOC_SK" '## Checklist' | awk '/^1\. / {exit} {print}' | _flat)"
  _in "the skill, before item 1" "$head" \
    'scripts/answer-for-step.sh" <project> <issue> document --blocking`. Exit 1 or 2 is a Stop (`## Halt and ask if`).' \
    '`commands/document.md`, `## Questions`' 'write nothing until the question is answered' \
    "the log's last \`revise:\` entry" 'older records are not read' \
    'No answer lets this step claim something untrue.'
  # The three kinds, gathered from the recorded tree before the one question.
  _in "the skill's Checklist" "$c" 'Gather every point before you ask' \
    'scripts/redraft.sh" <project> <issue> --tree' \
    "git -C \"<dir>\" log --no-merges --abbrev=12 --format='%h %s' <baseline_sha>..HEAD" \
    'A commit that matches no task' 'A planned task is a point' 'A Definition of done item is a point' \
    'An unticked box alone is not a reason to ask' 'Never tick one.' \
    'once, with one Evidence line for each point'
}

@test "#1340 document writes each point as what it is" {
  local q
  q="$(_section "$DOC" '## Questions' | _flat)"
  _in "commands/document.md, Questions" "$q" \
    '`[no commit found for this task]`' \
    '`- <sha> <subject>: [not in the plan, not explained]`' \
    '`- <item>: [not shown by the evidence]`' 'without saying whether it was done' \
    'is not the terse case' 'with a new point, ask again and list them all' \
    'before `actualWork.md` is written'
}

@test "#1340 document does not ask about an item the operator accepted" {
  local c
  # Tighten writes the phrase and document reads it: a change to one reddens.
  _has "$R/commands/tighten.md" '`<criterion>: no task; accepted by the operator (question <NN>)`' \
    '`Test plan: none; accepted by the operator (question <NN>)`'
  c="$(_checklist "$DOC_SK")"
  _in "the skill's Checklist" "$c" '`<criterion>: no task; accepted by the operator (question <NN>)`' \
    'is no point' '`- <item>: [accepted by the operator (question <NN>)]`' \
    '`Test plan: none; accepted by the operator (question <NN>)` accepts a missing test plan, not missing work'
}

@test "#1340 document counts uncommitted work" {
  local c rows
  c="$(_checklist "$DOC_SK")"
  _in "the skill's Checklist" "$c" 'git -C "<dir>" diff --name-only <baseline_sha>' \
    'git -C "<dir>" ls-files --others --exclude-standard' \
    'no commit and no uncommitted change touches a file it names'
  # The tier this is for: document before commit, and no implement row.
  rows="$(grep -E '^- \[.\] +[0-9]+\. ' "$R/templates/checklist-docs-only.md" | sed -E 's/^.*\. //' | tr '\n' ' ')"
  [[ "$rows" == *"document commit "* ]] || { echo "docs-only rows: $rows" >&2; return 1; }
  [[ " $rows" != *" implement "* ]] || { echo "docs-only has an implement row" >&2; return 1; }
}

# ---- draftmr -------------------------------------------------------------------

@test "#1340 draftmr's questions are held, answered, returned until logged, and stop marks the step" { _cycle draftmr; }

# _mr_repo: toy's source as a two-commit repository on main with one bats file
# of one test, the first commit recorded as the baseline, and a bats stub on
# $BATS_TEST_TMPDIR/bin that reports that one test. Call it after _at.
_mr_repo() {
  local g=(git -C "$SRC" -c user.email=t@example.com -c user.name=Test)
  "${g[@]}" init -q -b main
  echo seed > "$SRC/README"
  "${g[@]}" add README
  "${g[@]}" commit -q -m seed
  _tset baseline_sha "\"$("${g[@]}" rev-parse HEAD)\""
  _tset branch '"main"'
  mkdir -p "$SRC/tests" "$BATS_TEST_TMPDIR/bin"
  printf '%s\n' '@test "a" { true; }' > "$SRC/tests/x.bats"
  "${g[@]}" add tests/x.bats
  "${g[@]}" commit -q -m "add a test"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "1..1"' 'echo "ok 1 a"' > "$BATS_TEST_TMPDIR/bin/bats"
  chmod +x "$BATS_TEST_TMPDIR/bin/bats"
}

# _kept_body <n>: an mr.md written at an older head. It claims <n> tests for
# tests/x.bats, and its Evidence block holds three stale stamped lines, a
# born-red: line and one analyzer: line.
_kept_body() {
  cat > "$D/mr.md" <<EOF
## Summary
Adds a test.

## Related issues
Closes #7

## Testing
- \`tests/x.bats\` ($1 tests)

## Evidence
suite: 9/9 bats @ 0000000000000000000000000000000000000000
files: 9 changed
platform: os=Old kernel=1 fs=x modes=posix
born-red: PASS (1 new test, red at baseline)
analyzer: shellcheck 0.9.0

## Checklist
- [x] Commits are signed off (\`git commit -s\`)
EOF
}

@test "#1340 draftmr's keep renews the Evidence block and nothing else" {
  local head k stamped='^(suite|files|platform): '
  _at draftmr
  _mr_repo
  _kept_body 1
  # The step-13 artifact that backs the body's analyzer: line.
  mkdir -p "$D/analysis"
  printf '%s\n' 'analyzer: shellcheck 0.9.0' 'total findings in scoped files: 0' 'NEW findings: 0 (empty scope)' \
    > "$D/analysis/2026-12-01-shellcheck.txt"
  _answered draftmr '**mr.md has content**' keep
  cp "$D/mr.md" "$BATS_TEST_TMPDIR/before.md"
  # Item 6's two calls, from the resumed step.
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run "$S/run-suite.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "run-suite rc=$status $output" >&2; return 1; }
  run "$S/evidence-stamp.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "evidence-stamp rc=$status $output" >&2; return 1; }
  head="$(git -C "$SRC" rev-parse HEAD)"
  grep -qxF "suite: 1/1 bats @ $head" "$D/mr.md" || { grep '^suite' "$D/mr.md" >&2; return 1; }
  ! grep -qF '0000000000000000000000000000000000000000' "$D/mr.md"
  # Every line outside the three stamped ones is byte-identical.
  cmp <(grep -vE "$stamped" "$BATS_TEST_TMPDIR/before.md") <(grep -vE "$stamped" "$D/mr.md")
  [ "$(grep -cE "$stamped" "$D/mr.md")" -eq 3 ]
  # The stamper adds no born-red: or analyzer: line, and the one that is there is backed.
  [ "$(grep -c '^born-red: ' "$D/mr.md")" -eq 1 ]
  [ "$(grep -c '^analyzer: ' "$D/mr.md")" -eq 1 ]
  run "$S/preship-evidence.sh" toy Issue-7
  [[ "$output" != *repeated* && "$output" != *'not backed'* ]] || { echo "$output" >&2; return 1; }
  k="$(_option_bullet "$DMR" keep)"
  _in "commands/draftmr.md, keep" "$k" 'items 1 to 5 are skipped, and the body is not written again' \
    'replace the `born-red:` line and the `analyzer:` lines with the ones item 6 derives now (the old ones are removed, never added to)' \
    'then the stamp call, and item 7' 'A body with no Evidence block stays as it is' \
    'only under the same `Note:` line' '`mr.md kept (question <NN>), Evidence block renewed; note: $NOTE`'
  _has "$DMR_SK" 'After `keep` nothing was drafted' '`mr.md kept (question <NN>), Evidence block renewed; note: $NOTE`'
  # The skill keeps one line for each call, because two tests run them as written.
  [ "$(grep -c 'scripts/run-suite.sh"' "$DMR_SK")" -eq 1 ]
  [ "$(grep -c 'scripts/evidence-stamp.sh"' "$DMR_SK")" -eq 1 ]
  ! grep -qE 'scripts/(run-suite|evidence-stamp)\.sh' "$DMR"
}

@test "#1340 draftmr's keep stops on a stale count" {
  local n k
  _at draftmr
  _mr_repo
  _kept_body 27
  _answered draftmr '**mr.md has content**' keep
  run "$S/claims-check.sh" toy Issue-7
  [ "$status" -eq 3 ] || { echo "claims-check rc=$status $output" >&2; return 1; }
  n="$(grep -n '(27 tests)' "$D/mr.md" | cut -d: -f1)"
  [[ "$output" == *"mr.md:$n: MISMATCH bats-count"* ]] || { echo "$output" >&2; return 1; }
  # The same body with the true count is clean on that line.
  _kept_body 1
  run "$S/claims-check.sh" toy Issue-7
  [[ "$output" != *"mr.md:$n: MISMATCH"* ]] || { echo "$output" >&2; return 1; }
  k="$(_option_bullet "$DMR" keep)"
  _in "commands/draftmr.md, keep" "$k" 'scripts/claims-check.sh" <project> <issue>' \
    'Exit 0: go on.' 'Exit 3: a Stop, with no completion mark' \
    'names each line the report calls stale' 'correct them in `mr.md`' 'answer `rewrite`' \
    'Exit 1 or 2: the script-exit Stop'
}

@test "#1340 a finding line is defined for each tool" {
  local q f="$BATS_TEST_TMPDIR/q.md" t
  q="$(_section "$DMR" '## Questions' | _flat)"
  for t in shellcheck static asan ubsan tsan; do
    _in "commands/draftmr.md, Questions" "$q" "\`$t\`"
  done
  _in "commands/draftmr.md, Questions" "$q" \
    'each line between `NEW findings: <N>` and `-- review before the commit gate`' \
    'each table row under the heading that starts `## Novel Findings`, without the two header rows' \
    'each line that starts `SUMMARY: ` and names a sanitizer, one per report' \
    'No other line is a finding, and an artifact with none has no finding.' \
    "the artifact's name without its date" 'Checklist item 6'
  # The words are the analyzers' own: a change to what they print reddens here.
  grep -qF 'echo "NEW findings: $new_count (' "$S/analyze-shellcheck.sh"
  grep -qF 'echo "-- review before the commit gate"' "$S/analyze-shellcheck.sh"
  grep -qF '## Novel Findings (' "$R/static_analysis_diff.py"
  # After a fix the newest artifact still reports the finding until analyze runs again.
  _q_doc draftmr '**Open analyzer findings**' "$f"
  grep -qE '^- `stop` \(recommended\) .*run /devagent:analyze again' "$f"
  _in "commands/draftmr.md, stop" "$(_option_bullet "$DMR" stop)" '`/devagent:analyze <project> <issue>`'
}

@test "#1340 draftmr asks before it writes, and a later revision saves the body with no question" {
  local head q l
  head="$(_section "$DMR_SK" '## Checklist' | awk '/^1\. / {exit} {print}' | _flat)"
  _in "the skill, before item 1" "$head" \
    'scripts/answer-for-step.sh" <project> <issue> draftmr --blocking`. Exit 1 or 2 is a Stop (`## Halt and ask if`).' \
    '`commands/draftmr.md`, `## Questions`' '"Open analyzer findings"' '"mr.md has content"' \
    'write nothing until both are settled' "the log's last \`revise:\` entry" \
    'No answer lets this step claim something untrue.'
  # In the skill the first comes before the second, and both before item 1.
  [[ "$head" == *'"Open analyzer findings"'*'"mr.md has content"'* ]]
  q="$(_section "$DMR" '## Questions' | _flat)"
  _in "commands/draftmr.md, Questions" "$q" 'in this order, both before `mr.md` is written' \
    'the last `## Revision N` of `checklist.md` has N over 1' 'the earlier body is expected' \
    'with no question' 'never an unsaved overwrite'
  [[ "$q" == *'**Open analyzer findings**'*'**mr.md has content**'* ]]
  l="$(_option_bullet "$DMR" list-in-mr)"
  _in "commands/draftmr.md, list-in-mr" "$l" '`- Open analyzer finding (<tool>): <finding line>`' \
    'in the Testing section' 'relative to its root' 'ship posts `mr.md` as it is, and nothing screens it'
  # Every fill step of the skill stays.
  [ "$(grep -cE '^[0-9]+\. \*\*Fill ' "$DMR_SK")" -eq 5 ]
  # Out of scope, word for word.
  _has "$DMR_SK" 'surface "trivial change; fill template stub only?" rather than skipping outright.'
}

# ---- impact --------------------------------------------------------------------

@test "#1340 impact's questions are held, answered, returned until logged, and stop marks the step" { _cycle impact; }

@test "#1340 impact on an unmerged issue is a wait" {
  local lines item h f
  _at impact
  export CLAUDE_PLUGIN_ROOT="$R"
  # The two documented lines, run as written.
  lines="$(_section "$IMP" '## Workflow' \
    | grep -E '^ +bash "\$\{CLAUDE_PLUGIN_ROOT\}/scripts/checklist-(mark|log)\.sh" ' | sed -E 's/^ +//')"
  [ "$(grep -c . <<< "$lines")" -eq 2 ] || { echo "lines: $lines" >&2; return 1; }
  [ "$(sed -n 1p <<< "$lines")" = 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" impact '"'?'" ]
  [ "$(sed -n 2p <<< "$lines")" = 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" impact "waiting: the issue is not merged"' ]
  ISSUE_DIR="$D" run bash -c "$lines"
  [ "$status" -eq 0 ] || { echo "rc=$status $output" >&2; return 1; }
  grep -qE '^- \[\?\] 22\. impact$' "$CK"
  [ "$(grep -c 'impact: waiting: the issue is not merged$' "$CK")" -eq 1 ]
  [ ! -e "$D/STUCK" ]
  [ ! -e "$D/questions" ]
  # An unattended next then dispatches nothing, and leaves the row.
  DEVAGENT_UNATTENDED=1 run "$S/next.sh" toy
  [ "$status" -eq 0 ] || { echo "next rc=$status $output" >&2; return 1; }
  [[ "$output" != *'dispatch:'* && "$output" != *'→ Run'* ]] || { echo "$output" >&2; return 1; }
  grep -qE '^- \[\?\] 22\. impact$' "$CK"
  [ ! -e "$D/STUCK" ]
  # The case is the Workflow's, not a halt entry of either file.
  for f in "$IMP" "$IMP_SK"; do
    h="$(_section "$f" '## Halt and ask if' | _flat)"
    [[ "$h" != *merged* ]] || { echo "${f#"$R/"}: the halt section names the unmerged case" >&2; return 1; }
  done
  item="$(_section "$IMP" '## Workflow' | awk '/^2\. / {on = 1} /^3\. / {on = 0} on' | _flat)"
  _in "commands/impact.md, item 2" "$item" 'Not merged is a wait' \
    'Nothing is asked, and no STUCK is written' 'when the row is already `[?]`, only print' \
    '`/devagent:sync <project>` reopens the step after the merge' \
    '`/devagent:impact <project> <issue>` again after the merge does too' \
    'never reopens a parked or a pinned one' 'stop, with no completion handoff'
  # sync.sh, which reopens the row, calls its cause a wait too.
  ! grep -qE '^[[:space:]]*#.*impact.*halt' "$S/sync.sh"
  grep -qF '(the impact "not merged" wait)' "$S/sync.sh"
}

@test "#1340 impact asks before it writes, and marks the note's figure as unconfirmed" {
  local head q b
  head="$(_section "$IMP_SK" '## Checklist' | awk '/^1\. / {exit} {print}' | _flat)"
  _in "the skill, before item 1" "$head" \
    'scripts/answer-for-step.sh" <project> <issue> impact --blocking`. Exit 1 or 2 is a Stop (`## Halt and ask if`).' \
    '`commands/impact.md`, `## Questions`' '"No measurements"' '"The note contradicts the evidence"' \
    'write nothing until every question is answered' "the log's last \`revise:\` entry" \
    'copy it from the finished record' 'No answer lets this step claim something untrue.'
  q="$(_section "$IMP" '## Questions' | _flat)"
  _in "commands/impact.md, Questions" "$q" 'before `impact.md` is written' \
    'the `- Labels:` header line of `issue.md` as it stands' 'What was searched goes in the Impediment'
  b="$(_option_bullet "$IMP" qualitative-only)"
  _in "commands/impact.md, qualitative-only" "$b" 'no measurement was found' 'claim no speed-up'
  b="$(_option_bullet "$IMP" use-evidence)"
  _in "commands/impact.md, use-evidence" "$b" 'the measured figures only'
  b="$(_option_bullet "$IMP" record-both)"
  _in "commands/impact.md, record-both" "$b" "\`(operator's note, unconfirmed)\`" 'no delta'
  # The comparison items keep their numbers (tests/skill_core_impact.bats reads
  # the output block, which stays directly before the halt section).
  _has "$IMP_SK" '6. **Workflow cost.**' '7. **Estimate vs actual.**'
  # The skill no longer asks whether to skip, and still says why not to.
  _has "$IMP_SK" 'qualitative notes still have value for lessons-learned'
}
