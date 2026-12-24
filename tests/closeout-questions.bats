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
)

# CLOSEOUT_FILES: the command and skill files of the steps converted so far.
CLOSEOUT_FILES=(commands/document.md skills/core-document-actual-work/SKILL.md)

DOC="$R/commands/document.md"
DOC_SK="$R/skills/core-document-actual-work/SKILL.md"

# _option_scripts <step> <id>: the scripts, other than `stop`'s, that the option
# names accept the call from the resumed step.
_option_scripts() { :; }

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
  _check_questions 1
}

@test "#1340 no closeout step asks to be skipped" {
  [ "${#CLOSEOUT_FILES[@]}" -eq 2 ]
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
