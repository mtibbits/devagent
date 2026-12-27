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
  'lessonslearned|**lessonsLearned.md has content**|append overwrite stop|- lessonsLearned.md blob <hash>'
  "lessonslearned|**The note contradicts the log**|follow-log record-both|- log: <entry>; note: <the note's claim>"
  'lessonslearned|**Few lessons for a long log**|write-what-is-supported stop|- candidate: <claim>'
)

# CLOSEOUT_FILES: the command and skill files of the steps converted so far.
CLOSEOUT_FILES=(
  commands/document.md skills/core-document-actual-work/SKILL.md
  commands/draftmr.md skills/core-draft-mr/SKILL.md
  commands/impact.md skills/core-impact/SKILL.md
  commands/lessonslearned.md skills/core-lessons-learned/SKILL.md
)

DOC="$R/commands/document.md"
DOC_SK="$R/skills/core-document-actual-work/SKILL.md"
DMR="$R/commands/draftmr.md"
DMR_SK="$R/skills/core-draft-mr/SKILL.md"
IMP="$R/commands/impact.md"
IMP_SK="$R/skills/core-impact/SKILL.md"
LLC="$R/commands/lessonslearned.md"
LLC_SK="$R/skills/core-lessons-learned/SKILL.md"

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
    'lessonslearned overwrite')
      local h st="$D/potholes-promotion.md" pp="$S/promote-potholes.sh"
      printf '### the entry that was there\n- Tags: [reference]\n' > "$D/lessonsLearned.md"
      run "$S/redraft.sh" toy Issue-7 --blob --file lessonsLearned.md
      [ "$status" -eq 0 ] || { echo "--blob --file: rc=$status $output" >&2; return 1; }
      [[ "$output" =~ ^lessonsLearned\.md\ blob\ [0-9a-f]{40,64}$ ]] || { echo "--blob --file: $output" >&2; return 1; }
      run "$S/redraft.sh" toy Issue-7 --save-replaced --file lessonsLearned.md
      [ "$status" -eq 0 ] || { echo "--save-replaced --file: rc=$status $output" >&2; return 1; }
      [ "$output" = "$D/lessonsLearned-replaced.md" ]
      cmp "$output" "$D/lessonsLearned.md"
      # Two ops staged from the old file: one --drop 1 for each block clears them.
      h="$(grep -m1 '^## ' "$R/templates/potholes.md")"; h="${h#'## '}"
      run "$pp" toy "$D" --add --layer project "$h" '- the first staged line (Issue-7).'
      [ "$status" -eq 0 ] || { echo "--add 1: rc=$status $output" >&2; return 1; }
      run "$pp" toy "$D" --add --layer project "$h" '- the second staged line (Issue-7).'
      [ "$status" -eq 0 ] || { echo "--add 2: rc=$status $output" >&2; return 1; }
      grep -qx 'status: pending' "$st"
      [ "$(grep -c '^## ' "$st")" -eq 2 ]
      run "$pp" toy "$D" --drop 1; [ "$status" -eq 0 ] || { echo "--drop 1: rc=$status $output" >&2; return 1; }
      run "$pp" toy "$D" --drop 1; [ "$status" -eq 0 ] || { echo "--drop 1 again: rc=$status $output" >&2; return 1; }
      grep -qx 'status: dropped (all ops)' "$st"
      # The new file then stages its own.
      run "$pp" toy "$D" --add --layer project "$h" '- a line of the new file (Issue-7).'
      [ "$status" -eq 0 ] || { echo "--add after the drops: rc=$status $output" >&2; return 1; }
      grep -qx 'status: pending' "$st"
      [ "$(grep -c '^## ' "$st")" -eq 1 ] ;;
  esac
}

# _option_bullet <command file> <id>: what the option does, the bullet under
# ## Questions that starts `- `<id>`: ` or `- `<id>`, `, flattened.
_option_bullet() {
  _section "$1" '## Questions' | awk -v id="$2" '
    index($0, "- `" id "`: ") == 1 || index($0, "- `" id "`, ") == 1 {on = 1; print; next}
    on && (/^- `/ || /^\*\*/ || /^[^ ]/ && !/^$/) {on = 0}
    on {print}' | _flat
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

# _preamble <skill file>: its Checklist section before item 1, flattened.
_preamble() { _section "$1" '## Checklist' | awk '/^1\. / {exit} {print}' | _flat; }

# _item <file> <section> <N>: item N of a numbered section, flattened.
_item() { _section "$1" "$2" | awk -v n="$3" 'index($0, n ". ") == 1 {on = 1} index($0, n + 1 ". ") == 1 {on = 0} on' | _flat; }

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
  # Issue #1340's table: eight questions.
  _check_questions 8
}

@test "#1340 no closeout step asks to be skipped" {
  [ "${#CLOSEOUT_FILES[@]}" -eq 8 ]
  _check_skips "${CLOSEOUT_FILES[@]}"
}

@test "#1340 each question is asked from one place" {
  local step marker ids name cmd skill hits id n=0
  while IFS='|' read -r step marker ids _; do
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
  head="$(_preamble "$DOC_SK")"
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
  "${g[@]}" commit -q -s -m seed
  _tset baseline_sha "\"$("${g[@]}" rev-parse HEAD)\""
  _tset branch '"main"'
  mkdir -p "$SRC/tests" "$BATS_TEST_TMPDIR/bin"
  printf '%s\n' '@test "a" { true; }' > "$SRC/tests/x.bats"
  "${g[@]}" add tests/x.bats
  "${g[@]}" commit -q -s -m "add a test"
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
  ! grep -qF '0000000000000000000000000000000000000000' "$D/mr.md" \
    || { echo "the old head is still in the Evidence block" >&2; return 1; }
  # Every line outside the three stamped ones is byte-identical.
  cmp <(grep -vE "$stamped" "$BATS_TEST_TMPDIR/before.md") <(grep -vE "$stamped" "$D/mr.md")
  [ "$(grep -cE "$stamped" "$D/mr.md")" -eq 3 ]
  # The stamper adds no born-red: or analyzer: line, and the one that is there is backed.
  [ "$(grep -c '^born-red: ' "$D/mr.md")" -eq 1 ]
  [ "$(grep -c '^analyzer: ' "$D/mr.md")" -eq 1 ]
  run "$S/preship-evidence.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "preship-evidence rc=$status $output" >&2; return 1; }
  [[ "$output" != *repeated* && "$output" != *'not backed'* ]] || { echo "$output" >&2; return 1; }
  k="$(_option_bullet "$DMR" keep)"
  _in "commands/draftmr.md, keep" "$k" "items 1 to 5 are skipped, except that item 4a's missing \`open:\` lines are added, and the body is not written again" \
    'replace the `born-red:` line and the `analyzer:` lines with the ones item 6 derives now (the old ones are removed, never added to)' \
    'then the stamp call, and item 7' 'only now can it compare a suite total with the run' \
    'A body with no Evidence block stays as it is' \
    'only under the same `Note:` line' '`mr.md kept (question <NN>), Evidence block renewed; note: $NOTE`'
  _has "$DMR_SK" 'After `keep` nothing was drafted' '`mr.md kept (question <NN>), Evidence block renewed; note: $NOTE`'
  # The skill keeps one line for each call, because two tests run them as written.
  [ "$(grep -c 'scripts/run-suite.sh"' "$DMR_SK")" -eq 1 ]
  [ "$(grep -c 'scripts/evidence-stamp.sh"' "$DMR_SK")" -eq 1 ]
  ! grep -qE 'scripts/(run-suite|evidence-stamp)\.sh' "$DMR" \
    || { echo "commands/draftmr.md repeats a call of item 6" >&2; return 1; }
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
  # The same body with the true count passes, though its Evidence block is stale.
  _kept_body 1
  run "$S/claims-check.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "true count: rc=$status $output" >&2; return 1; }
  [[ "$output" != *"mr.md:$n: MISMATCH"* ]] || { echo "$output" >&2; return 1; }
  k="$(_option_bullet "$DMR" keep)"
  _in "commands/draftmr.md, keep" "$k" 'scripts/claims-check.sh" <project> <issue>' \
    'Exit 0: go on.' 'Exit 3: a Stop, with no completion mark' \
    'names each line the report calls stale' 'correct them in `mr.md`' 'answer `rewrite`' \
    'Exit 1 or 2: the script-exit Stop' 'before the suite is paid for'
  # Checked before the suite call, and once more after the stamp.
  [[ "$k" == *'claims-check.sh'*'run the suite call'*'the stamp call'*'Run `claims-check.sh` again'* ]]
  _in "commands/draftmr.md, keep" "$k" 'write the skips beside a pytest pass count that is true'
}

@test "#1340 a keep that met a stale count is asked about again, so rewrite can be chosen" {
  local blob k f="$BATS_TEST_TMPDIR/q.md"
  _at draftmr
  _mr_repo
  _kept_body 27
  _answered draftmr '**mr.md has content**' keep
  "$S/checklist-log.sh" "$D" draftmr 'acted on question 01 (keep)' > /dev/null
  blob="$("$S/redraft.sh" toy Issue-7 --blob --file mr.md)"
  DEVAGENT_UNATTENDED=1 run "$S/checklist-stuck.sh" --unattended-only --name draftmr "$D" 'stale count; then /devagent:unstuck toy'
  [ "$status" -eq 0 ] || { echo "stuck rc=$status $output" >&2; return 1; }
  [ "$(_row draftmr)" = '!' ]
  run "$S/unstuck.sh" toy
  [ "$status" -eq 0 ] || { echo "unstuck rc=$status $output" >&2; return 1; }
  # The body is the same, so the Evidence line alone would let `keep` stand; the count is still stale.
  [ "$("$S/redraft.sh" toy Issue-7 --blob --file mr.md)" = "$blob" ]
  run "$S/claims-check.sh" toy Issue-7
  [ "$status" -eq 3 ] || { echo "claims-check rc=$status $output" >&2; return 1; }
  k="$(_option_bullet "$DMR" keep)"
  _in "commands/draftmr.md, keep" "$k" 'and only while `claims-check.sh` exits 0' \
    'was already acted on and the check exits 3, ask again'
  _in "the skill, before item 1" "$(_preamble "$DMR_SK")" \
    'only under the same `Note:` line and while `claims-check.sh` exits 0'
  # The second ask is accepted, and `rewrite` answers it.
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step draftmr --reason r --question-file "$f"
  [ "$status" -eq 0 ] || { echo "asks again: rc=$status $output" >&2; return 1; }
  run "$S/answer.sh" toy Issue-7 02 rewrite
  [ "$status" -eq 0 ] || { echo "answer rc=$status $output" >&2; return 1; }
  run "$S/resume.sh" toy Issue-7
  _door draftmr
  [ "$output" = "$D/questions/02-draftmr.md"$'\t'rewrite ] || { echo "door: $output" >&2; return 1; }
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
    '`asan` and `tsan`: each line that starts `SUMMARY: ` and names a sanitizer, one per report' \
    '`ubsan`: each line that contains `runtime error: `' \
    'No other line is a finding, and an artifact with none has no finding.' \
    "the artifact's name without its date" 'Checklist item 6'
  # The words are the analyzers' own: a change to what they print reddens here.
  grep -qF 'echo "NEW findings: $new_count (' "$S/analyze-shellcheck.sh"
  grep -qF 'echo "-- review before the commit gate"' "$S/analyze-shellcheck.sh"
  grep -qF '## Novel Findings (' "$R/static_analysis_diff.py"
  grep -qF '"runtime error:"' "$R/static_analysis_diff.py"
  # After a fix the newest artifact still reports the finding until analyze runs again.
  _q_doc draftmr '**Open analyzer findings**' "$f"
  grep -qE '^- `stop` \(recommended\) .*run /devagent:analyze again' "$f"
  _in "commands/draftmr.md, stop" "$(_option_bullet "$DMR" stop)" '`/devagent:analyze <project> <issue>`'
}

@test "#1340 draftmr asks before it writes, and a later revision saves the body with no question" {
  local head q l
  head="$(_preamble "$DMR_SK")"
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
  item="$(_item "$IMP" '## Workflow' 2)"
  _in "commands/impact.md, item 2" "$item" 'Not merged is a wait' \
    'Nothing is asked, and no STUCK is written' 'when the row is already `[?]`, only print' \
    '`/devagent:sync <project>` reopens the step after the merge' \
    '`/devagent:impact <project> <issue>` again after the merge does too' \
    'never reopens a parked or a pinned one' 'stop, with no completion handoff'
  _has "$R/docs/requirements.md" 'The impact step waits on an unmerged issue, marking its row waiting'
}

@test "#1340 impact asks before it writes, and marks the note's figure as unconfirmed" {
  local head q b
  head="$(_preamble "$IMP_SK")"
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

# ---- lessonslearned ------------------------------------------------------------

@test "#1340 lessonslearned's questions are held, answered, returned until logged, and stop marks the step" { _cycle lessonslearned; }

@test "#1340 reap reads no saved copy" {
  local claim='A saved copy must give no capture'
  _at lessonslearned
  printf '%s\n' '# Issue-7 — Lessons learned' '' "### $claim" '- Evidence: e' '- Consequence: c' '- Tags: [actionable]' \
    > "$D/lessonsLearned-replaced.md"
  export DEVAGENT_DEVDOC_DIR="$DEVDOC" DEVAGENT_PLUGIN_DIR="$R" DEVAGENT_PROJECT=toy
  run "$S/capture/reap.sh"
  [ "$status" -eq 0 ] || { echo "reap rc=$status $output" >&2; return 1; }
  ! grep -rqF -- "$claim" "$DEVDOC/Captures" 2>/dev/null \
    || { echo "reap read the saved copy" >&2; return 1; }
  # The control: the same entry in lessonsLearned.md gives one capture.
  cp "$D/lessonsLearned-replaced.md" "$D/lessonsLearned.md"
  run "$S/capture/reap.sh"
  [ "$status" -eq 0 ] || { echo "reap rc=$status $output" >&2; return 1; }
  [ "$(grep -rlF -- "$claim" "$DEVDOC/Captures" | grep -c '/draft\.md$')" -eq 1 ]
  _in "commands/lessonslearned.md, overwrite" "$(_option_bullet "$LLC" overwrite)" \
    'scripts/redraft.sh" <project> <issue> --save-replaced --file lessonsLearned.md' \
    'never an unsaved overwrite' 'has a `status: pending` line' \
    'scripts/promote-potholes.sh" "$PROJECT" "$ISSUE_DIR" --drop 1' 'once for each `## ` block' \
    'once the other questions are settled' 'a `stop` there leaves the file and its pending entries as they are'
  # In this order: the save, the drops, the acted-on entry, the new file.
  [[ "$(_option_bullet "$LLC" overwrite)" == *'--save-replaced'*'--drop 1'*'acted-on entry'*'the new file'* ]]
  # A drained staging file takes no op, in either option: it is moved aside as the script says.
  _in "commands/lessonslearned.md, Questions" "$(_section "$LLC" '## Questions' | _flat)" \
    'A staging file that was already applied is a record: `promote-potholes.sh` adds no op to it' \
    'mv -n "$ISSUE_DIR/potholes-promotion.md" "$ISSUE_DIR/potholes-promotion.md.drained"'
  grep -qF 'move it aside (mv $stage $stage.drained) and stage again' "$S/promote-potholes.sh"
  _in "commands/lessonslearned.md, append" "$(_option_bullet "$LLC" append)" 'write no entry that is already there'
}

@test "#1340 lessonslearned with a short log asks nothing" {
  local item f h
  item="$(_item "$LLC" '## Workflow' 2)"
  _in "commands/lessonslearned.md, item 2" "$item" 'fewer than two entries is not a halt' \
    'is itself no reason to ask: write what it supports' \
    'A `lessonsLearned.md` with content is still settled first' 'A file with no entry says so in one line'
  # Never an unconditional exemption: it would write over an existing file.
  _lacks "$LLC" 'and ask nothing. A file'
  _lacks "$LLC_SK" 'asks nothing: write what it supports'
  _lacks "$LLC" '> 2 entries' 'Fewer than 2'
  for f in "$LLC" "$LLC_SK"; do
    h="$(_section "$f" '## Halt and ask if' | _flat)"
    [[ "$h" != *'ewer than 2 log'* && "$h" != *'fewer than two entries'* ]] \
      || { echo "${f#"$R/"}: the halt section names the short log" >&2; return 1; }
  done
  # The third question is for a long log only, and keeps the log's length out of its Evidence.
  _in "commands/lessonslearned.md, Questions" "$(_section "$LLC" '## Questions' | _flat)" \
    'fewer than two candidate lessons' 'more than five entries' '`- candidate: none`' \
    "The log's length is only in the question"
  h="$(_preamble "$LLC_SK")"
  _in "the skill, before item 1" "$h" \
    'scripts/answer-for-step.sh" <project> <issue> lessonslearned --blocking`. Exit 1 or 2 is a Stop (`## Halt and ask if`).' \
    '`commands/lessonslearned.md`, `## Questions`' '"lessonsLearned.md has content"' \
    'content and settle that first' '"The note contradicts the log"' '"Few lessons for a long log"' \
    'write nothing until every question is answered' 'A log with fewer than two entries is itself no reason to ask' \
    "the log's last \`revise:\` entry" 'No answer lets this step claim something untrue.'
  [[ "$h" == *'"lessonsLearned.md has content"'*'"The note contradicts the log"'*'"Few lessons for a long log"'* ]]
  # A written file with no entry passes the lint that cleanup runs.
  printf '%s\n' '# Issue-7 — Lessons learned' '' 'No lesson: the log has one entry.' > "$BATS_TEST_TMPDIR/ll.md"
  run "$S/lessons-lint.sh" "$BATS_TEST_TMPDIR/ll.md"
  [ "$status" -eq 0 ] || { echo "lint rc=$status $output" >&2; return 1; }
}

@test "#1340 an unconfirmed lesson is not staged" {
  local b e="$BATS_TEST_TMPDIR/ll.md"
  b="$(_option_bullet "$LLC" record-both)"
  _in "commands/lessonslearned.md, record-both" "$b" "an entry of its own whose heading ends \`(operator's note, unconfirmed)\`" \
    'tagged `reference`' 'stages no entry with that mark'
  # Item 7 has the exception, and each promote-potholes command keeps its own line.
  _in "the skill, item 7" "$(_item "$LLC_SK" '## Checklist' 7)" \
    "Stage no entry whose heading ends \`(operator's note, unconfirmed)\`"
  # The documented entry is one the lint accepts.
  { printf '%s\n\n' '# Issue-7 — Lessons learned'
    _block "$LLC" '- `record-both`: ' | sed -n '/^  ### /,/^$/p' | sed -E 's/^  //'; } > "$e"
  grep -qE "^### .* \(operator's note, unconfirmed\)$" "$e" || { cat "$e" >&2; return 1; }
  grep -qxF -- '- Tags: [reference]' "$e"
  run "$S/lessons-lint.sh" "$e"
  [ "$status" -eq 0 ] || { echo "lint rc=$status $output" >&2; return 1; }
  ! grep -qE '(^|[^0-9])25([^0-9]|$)' "$LLC_SK" \
    || { echo "the skill has a bare 25" >&2; return 1; }
}

# ---- the whole issue -----------------------------------------------------------

@test "#1340 eight questions, in four steps and eight files" {
  local step n
  [ "$(_q_rows | cut -d'|' -f1 | uniq | tr '\n' ' ')" = 'document draftmr impact lessonslearned ' ]
  for step in document:1 draftmr:2 impact:2 lessonslearned:3; do
    n="$(_q_rows "${step%:*}" | grep -c .)"
    [ "$n" -eq "${step#*:}" ] || { echo "${step%:*}: $n questions, want ${step#*:}" >&2; return 1; }
    # Its command file and its skill are among the eight, and each has the section.
    [[ " ${CLOSEOUT_FILES[*]} " == *" commands/${step%:*}.md "* ]]
    [[ " ${CLOSEOUT_FILES[*]} " == *" $(_skill_of "${step%:*}") "* ]]
    grep -qxF '## Questions' "$R/commands/${step%:*}.md"
    ! grep -qxF '## Questions' "$R/$(_skill_of "${step%:*}")" \
      || { echo "the skill of ${step%:*} has ## Questions" >&2; return 1; }
  done
  # The requirements name the four steps where they name #1339's five.
  _has "$R/docs/requirements.md" \
    'the draft, prune, tighten, implement, quality, document, draftmr, impact and lessonslearned steps mark themselves stuck' \
    'The draft, prune, tighten, implement, quality, document, draftmr, impact and lessonslearned steps ask their operator decisions this way.'
}

@test "#1340 the changelog names the four steps that now hold" {
  . "$R/tests/lib/changelog-text.bash"
  local e s
  e="$(changelog_text "$R" | grep -F '(#1340)')"
  [ -n "$e" ] || { echo "no #1340 entry" >&2; return 1; }
  for s in document draftmr impact lessonslearned; do
    [[ "$e" == *"\`$s\`"* ]] || { echo "the entry does not name $s" >&2; return 1; }
  done
  [[ "$e" == *'hold their questions for the operator (#1340).**'* ]]
  _in "the #1340 entry" "$e" 'does not match the plan' 'unticked box' 'before they replace it' \
    'waits' 'no longer ask to be skipped'
}
