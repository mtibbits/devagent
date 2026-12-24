#!/usr/bin/env bats
# tests/step-questions.bats — #1339: every halt of draft, prune, tighten,
# implement and quality is an Ask (a recorded question) or a Stop. The rule is
# pinned in skills/next/references/operator-questions.md and spec §7.6; each
# step's documented questions are extracted from its command file and run
# through hold.sh, answer.sh, resume.sh and answer-for-step.sh as written.
# Not tagged for Git Bash: its subject is documents, and the scripts it runs
# have tagged files of their own.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/rounds-docs'
load 'lib/step-questions'

SPEC="$R/docs/specs/2026-05-19-devagent-plugin-design.md"

setup() {
  setup_tmp_devagent_home
  unset DEVAGENT_UNATTENDED
}
teardown() { teardown_tmp_devagent_home; }

# ---- the reference and the spec ----------------------------------------------

@test "#1339 the reference states the entry form, the unattended Stop and the standing answers" {
  local t
  t="$(_section "$OQF" "$RULE" | _flat)"
  [ -n "$t" ] || { echo "no section: $RULE" >&2; return 1; }
  _in "the rule" "$t" '`Ask:`' '`Stop:`' 'at least two options' \
    '--unattended-only' 'writes nothing and exits 0' '/devagent:unstuck <project>' \
    '`stop` and `retry` never stand' '`revise:`' \
    'one `- ` line per item' 'never reworded' 'its line is identical now' \
    'copy that line instead of wording it again' \
    '`Note: <note>`' 'does not ask to be skipped'
}

@test "#1339 the reference's two checklist-stuck lines run as written" {
  local lines first second
  _toy
  lines="$(_stuck_lines)"
  [ "$(grep -c . <<< "$lines")" -eq 2 ] || { echo "lines: $lines" >&2; return 1; }
  lines="${lines//<step>/prune}"; lines="${lines//<project>/toy}"
  first="$(sed -n 1p <<< "$lines")"; second="$(sed -n 2p <<< "$lines")"
  [[ "$first" == *--unattended-only* && "$second" != *--unattended-only* ]]
  export CLAUDE_PLUGIN_ROOT="$R" ISSUE_DIR="$D"
  local before; before="$(_snap)"
  run bash -c "$first"
  [ "$status" -eq 0 ]
  [ "$(_snap)" = "$before" ]
  DEVAGENT_UNATTENDED=1 run bash -c "$first"
  [ "$status" -eq 0 ]
  grep -qE '^- \[!\]  6\. prune' "$CK"
  grep -qE '^Reason: .*/devagent:unstuck toy$' "$D/STUCK"
  run "$S/unstuck.sh" toy
  [ "$status" -eq 0 ]
  run bash -c "$second"
  [ "$status" -eq 0 ]
  grep -qE '^- \[!\]  6\. prune' "$CK"
  grep -qE '^Reason: .*operator chose stop .*/devagent:unstuck toy$' "$D/STUCK"
}

@test "#1339 an unattended ask that hold.sh refuses is a Stop, and leaves a STUCK" {
  local q="$BATS_TEST_TMPDIR/q.md" why line t id
  t="$(_section "$OQF" "$RULE" | _flat)"
  _in "the Stop's reason" "$t" 'leave out its backticks, `$`, `"` and `\`' 'A STUCK that is already there stays'
  _in "A refused ask" "$t" 'On `hold.sh` exit 1 or 2 the ask is a Stop' 'the line `hold.sh` printed is the reason' \
    'not a Stop: `step-done`'
  _at quality
  export CLAUDE_PLUGIN_ROOT="$R" ISSUE_DIR="$D"
  for id in heading option; do                    # the `option` rule quotes backticks
    _q_doc quality '**Uncommitted changes at entry**' "$q"
    case "$id" in
      heading) printf '\n## Stray\n' >> "$q" ;;
      option) sed -i 's/^- `stop`/- stop/' "$q" ;;
    esac
    DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step quality --reason r --question-file "$q"
    [ "$status" -eq 2 ]
    [[ "$output" == "hold.sh: refused ($id)"* ]] || { echo "$id: $output" >&2; return 1; }
    [ ! -e "$D/STUCK" ]
    why="$(tr -d '`$"\\' <<< "$output")"
    line="$(_stuck_lines | sed -n 1p)"
    line="${line//<step>/quality}"; line="${line//<project>/toy}"; line="${line//<what is wrong>: <repair>/$why}"
    DEVAGENT_UNATTENDED=1 run bash -c "$line"
    [ "$status" -eq 0 ] || { echo "$id: $output" >&2; return 1; }
    [ "$(_row quality)" = '!' ]
    grep -qE "^Reason: +hold\\.sh: refused \\($id\\)" "$D/STUCK"
    rm "$D/STUCK"; _at quality
  done
}

@test "#1339 spec 7.6 states the rule" {
  local p
  p="$(awk '/^\*\*Every halt is an Ask or a Stop \(#1339\)\.\*\*/ {on = 1} on && /^$/ {exit} on' "$SPEC" | _flat)"
  [ -n "$p" ] || { echo "no paragraph in spec 7.6" >&2; return 1; }
  _in "spec 7.6" "$p" 'Ask' 'Stop' '--unattended-only' '#1340' 'draft, prune, tighten, implement and quality' \
    'The steps draft, prune, tighten, implement and quality (#1339), and document, draftmr, impact and lessonslearned (#1340), follow this'
}

# ---- the documented questions --------------------------------------------------

# _Q: `<step>|<marker in commands/<step>.md>|<option ids in order>|<an Evidence line>`,
# one row per question. The first id is the recommended one.
_Q=(
  'draft|**An existing plan**|overwrite keep stop|- imPlan.md blob <hash>'
  'prune|**No task left**|keep-all stop|- <task heading>'
  'prune|**The note keeps an off-scope item**|keep defer|- <item>'
  'tighten|**The plan falls short**|stop continue|- criterion: <text>'
  'tighten|**A task has no test plan**|stop continue|- <task heading>'
  'implement|**A task fails**|stop retry|- <failing command>'
  'quality|**Uncommitted changes at entry**|stop leave-out|- <status line>'
  'quality|**A change outside the diff**|skip apply|- <file>: <the change>'
)

@test "#1339 each documented question has its options, the first recommended, and its Evidence line" {
  # Issue #1339's table: eight questions.
  _check_questions 8
}

# _option_scripts <step> <id>: the scripts, other than `stop`'s, that the option
# names accept the call from the resumed step.
_option_scripts() {
  case "$1 $2" in
    'draft overwrite')
      run "$S/redraft.sh" toy Issue-7 --blob
      [ "$status" -eq 0 ] || { echo "--blob: rc=$status $output" >&2; return 1; }
      run "$S/redraft.sh" toy Issue-7 --save-replaced
      [ "$status" -eq 0 ] || { echo "--save-replaced: rc=$status $output" >&2; return 1; }
      cmp "$output" "$D/imPlan.md" ;;
    'draft keep')
      run "$S/transition-draft-start.sh" toy Issue-7
      [ "$status" -eq 0 ] || { echo "transition-draft-start: rc=$status $output" >&2; return 1; } ;;
  esac
}

@test "#1339 draft's question is held, answered, returned until logged, and stop marks the step" { _cycle draft; }

@test "#1339 prune's questions are held, answered, returned until logged, and stop marks the step" { _cycle prune; }

@test "#1339 tighten's questions are held, answered, returned until logged, and stop marks the step" { _cycle tighten; }

@test "#1339 implement's question is held, answered, returned until logged, and stop marks the step" { _cycle implement; }

@test "#1339 quality's questions are held, answered, returned until logged, and stop marks the step" { _cycle quality; }

# ---- the Skipping policy -------------------------------------------------------

SKIP_FILES=(commands/draft.md commands/prune.md skills/core-prune/SKILL.md
  commands/tighten.md skills/core-tighten/SKILL.md
  commands/implement.md commands/quality.md)

@test "#1339 no converted step asks to be skipped" {
  _check_skips "${SKIP_FILES[@]}"
}

# ---- draft ---------------------------------------------------------------------

@test "#1339 redraft.sh --saved exits 1 from a first draft" {
  local before
  _at draft
  before="$(_snap)"
  run "$S/redraft.sh" toy Issue-7 --saved
  [ "$status" -eq 1 ]
  [ "$(_snap)" = "$before" ]
  rm "$CK"
  "$S/checklist-init.sh" --template starter --project toy "$D" > /dev/null
  "$S/checklist-mark.sh" "$D" 0 x > /dev/null
  before="$(_snap)"
  run "$S/redraft.sh" toy Issue-7 --saved
  [ "$status" -eq 1 ]
  [ "$(_snap)" = "$before" ]
}

@test "#1339 draft applies the existing-plan entry before it fires on_draft_start" {
  local a h t
  a="$(grep -nF 'answer-for-step.sh" <project> <issue> draft --blocking' "$R/commands/draft.md" | head -1 | cut -d: -f1)"
  h="$(grep -nF 'An existing plan' "$R/commands/draft.md" | head -1 | cut -d: -f1)"
  t="$(grep -nF 'transition-draft-start.sh' "$R/commands/draft.md" | head -1 | cut -d: -f1)"
  [ -n "$a" ]
  [ -n "$h" ]
  [ -n "$t" ]
  [ "$a" -lt "$t" ]
  [ "$h" -lt "$t" ]
  _has "$R/commands/draft.md" 'redraft.sh" <project> <issue> --save-replaced' 'redraft.sh" <project> <issue> --blob' \
    'never overwrite an unsaved plan' '`keep` stands only under the same `Note:` line too'
}

# ---- tighten -------------------------------------------------------------------

@test "#1339 tighten's continue says what it writes and what it only logs" {
  local f="$BATS_TEST_TMPDIR/q.md"
  _q_doc tighten '**The plan falls short**' "$f"
  grep -qxF -- '- `continue` Go on: an unmet criterion is written into the plan as accepted by the operator; a restructuring is only logged as declined.' "$f"
}

# ---- implement -----------------------------------------------------------------

@test "#1339 implement logs retry before it asks again, and repeats no finished task" {
  local q r
  q="$(_section "$R/commands/implement.md" '## Questions' | _flat)"
  r="${q#*- \`retry\`: }"; r="${r%%- \`stop\`: *}"
  [ "$r" != "$q" ]
  _in "retry" "$r" 'start at the failed task' 'Do not repeat a finished task' \
    'log the acted-on entry when the attempt ends, passed or failed, and before any new question' \
    'ask again with the new failure'
  _in "Questions" "$q" 'the executing skill or its subagent says to stop and ask'
}

# ---- quality -------------------------------------------------------------------

QU="$R/commands/quality.md"

@test "#1339 quality checks the recorded tree before the zero-diff gate and before simplify" {
  local c g s item
  item="$(awk '/^4\. /{on = 1} /^5\. /{on = 0} on' "$QU")"
  c="$(grep -nF -- '--untracked-files=all' <<< "$item" | head -1 | cut -d: -f1)"
  g="$(grep -nF 'rev-list HEAD' <<< "$item" | head -1 | cut -d: -f1)"
  [ -n "$c" ]
  [ -n "$g" ]
  [ "$c" -lt "$g" ]
  _in "item 4" "$(_flat <<< "$item")" 'redraft.sh" <project> <issue> --tree' 'Uncommitted changes at entry' \
    'before the zero-diff gate' 'When either call exits non-zero, that is a Stop' 'do not go on to the zero-diff gate' \
    'or a fix that an interrupted quality run left'
  s="$(grep -nE '^5\. Invoke the `simplify` skill' "$QU" | cut -d: -f1)"
  [ -n "$s" ]
  [ "$(grep -nF -- '--untracked-files=all' "$QU" | head -1 | cut -d: -f1)" -lt "$s" ]
}

@test "#1339 quality keeps left-out files out of its commit and names them in its log line" {
  local t
  t="$(_section "$QU" '## Commit your fixes' | _flat)"
  _in "Commit your fixes" "$t" '`git add -- <new files>`' '`git commit -s -- <paths>`' \
    'never `git add -A` and never a commit without paths'
  # No other form of a signed commit is left in the file.
  run bash -c 'tr -s "[:space:]" " " < "$1" | grep -oE "git commit -s.{11}" | sort -u' _ "$QU"
  [ "$output" = 'git commit -s -- <paths>' ] || { echo "$output" >&2; return 1; }
  _has "$QU" '; left out: <files>' '(its committed part was not reviewed)'
}

@test "#1339 a question of quality uses each count letter for one number" {
  local f="$BATS_TEST_TMPDIR/q.md" l
  _q_doc quality '**A change outside the diff**' "$f"
  for l in '<M>' '<K>' '<S>'; do
    [ "$(grep -oF "$l" "$f" | wc -l)" -eq 1 ] || { echo "$l is not used once" >&2; return 1; }
  done
}

@test "#1339 a skipped simplification is a bullet reap reads" {
  local dv="$BATS_TEST_TMPDIR/reap" line
  _has "$QU" '## Source: Quality (<date>)'
  line="$(_section "$QU" '## Questions' | sed -nE 's/^ +(- <the change> \(<file>\), skipped at quality\..*)$/\1/p' | head -1)"
  [ -n "$line" ] || { echo "no documented bullet" >&2; return 1; }
  line="${line//<file>/lib/a.sh}"; line="${line//<the change>/share the parser}"
  mkdir -p "$dv/Issue-7"
  printf '%s\n' '## Source: Quality (2026-12-23)' "$line" > "$dv/Issue-7/imPlan-potentialFutureEnhancements.md"
  printf '[project.toy]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' "$BATS_TEST_TMPDIR" "$dv" > "$DA_HOME/config.toml"
  mkdir -p "$BATS_TEST_TMPDIR/state"
  DEVAGENT_PROJECT=toy DEVAGENT_DEVDOC_DIR="$dv" DEVAGENT_PLUGIN_DIR="$R" \
    DEVAGENT_STATE_DIR="$BATS_TEST_TMPDIR/state" run "$S/capture/reap.sh"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(find "$dv/Captures" -name draft.md | wc -l)" -eq 1 ]
  grep -qE '^# .*share the parser' "$dv/Captures"/*/draft.md
}

# ---- the changelog and the requirements -----------------------------------------

@test "#1339 the changelog names the five steps that now hold" {
  . "$R/tests/lib/changelog-text.bash"
  local e s
  e="$(changelog_text "$R" | grep -F '(#1339)')"
  [ -n "$e" ] || { echo "no #1339 entry" >&2; return 1; }
  for s in draft prune tighten implement quality '--unattended-only'; do
    [[ "$e" == *"\`$s\`"* ]] || { echo "the entry does not name $s" >&2; return 1; }
  done
}
