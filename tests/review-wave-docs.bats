#!/usr/bin/env bats
# tests/review-wave-docs.bats — #669: the homes of one review wave per issue pin
# its claims as tokens, not sentences: commands/implement.md (the saved
# whole-branch review), commands/review.md (step 15's range, the MR body, the
# three header lines), agents/branch-reviewer.md (both dispatchers).
# Not tagged for Git Bash: it reads documents.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'

R="$PLUGIN_ROOT"
IMPL="$R/commands/implement.md"
REV="$R/commands/review.md"
BR="$R/agents/branch-reviewer.md"
LOOP="$R/docs/fix-recheck-rounds.md"

setup() { setup_tmp_devagent_home; }
teardown() { teardown_tmp_devagent_home; }

# _flat, _has, _lacks, _section, _block and _in.
load 'lib/rounds-docs'

# _item <file> <start> <end>: the lines from the first one starting <start> up
# to the next one starting <end>, flattened.
_item() { awk -v s="$2" -v e="$3" 'index($0, s) == 1 && !on {on = 1; print; next} on && index($0, e) == 1 {exit} on {print}' "$1" | _flat; }

# _bullet <file> <marker>: the bullet of implement.md's Tree and finish rules
# that holds <marker>, from its `   - **` line to the next one or to an
# unindented line, flattened.
_bullet() {
  awk -v m="$2" '/^   - \*\*/ {if (on) exit; if (index($0, m)) on = 1}
    on && /^[^ ]/ && NF {exit}
    on {print}' "$1" | _flat
}

@test "implement.md saves its final review as the whole-branch review (#669 A)" {
  local b
  b="$(_bullet "$IMPL" 'whole-branch review')"
  [ -n "$b" ] || { echo "no Tree and finish rules bullet names the whole-branch review" >&2; return 1; }
  _in 'implement.md whole-branch bullet' "$b" \
    'analysis/<date>-implement-review.md' 'subagent_type: devagent:branch-reviewer' \
    'whole-branch review <Issue-N>' 'baseline_sha' 'Report contract' \
    '--class review --kind full' 'never resolved by step-model.sh' '## Rulings' \
    'range: <baseline>..<reviewed> (whole branch)' 'context: inline' 'analysis/rejected/'
}

@test "review.md item 4 takes its diff scope from review-wave.sh range and maps every exit (#669 A)" {
  local i4
  i4="$(_item "$REV" '4. ' '4a. ')"
  _in 'review.md item 4' "$i4" \
    'review-wave.sh" <project> <Issue-N> range' 'rc 1 or 2' 'STOP' '9, 10 or 11' \
    'whole-branch review <Issue-N>' 'step-15 delta review <Issue-N>'
  [[ "$i4" != *'diff scope = `baseline_sha..HEAD`'* ]] || { echo "item 4 still fixes the scope at baseline_sha..HEAD" >&2; return 1; }
}

@test "review.md hands the reviewer mr.md, and in delta mode the implement review with its rulings (#669 A)" {
  local i4
  i4="$(_item "$REV" '4. ' '4a. ')"
  _in 'review.md item 4' "$i4" \
    '[DESCRIPTION]' 'mr.md' 'a claim in it that the branch contradicts is a finding' \
    'implement review' '## Rulings' 'reported again only if the ruling is wrong' \
    "review \`mr.md\` and the implement review's open findings"
}

@test "review.md names implement's final review as owner of the whole branch (#669 A)" {
  _has "$REV" "owns the whole branch" 'preship digest'
}

@test "review.md writes range: as header line 3; a re-check writes the fix range (#669 A)" {
  local i5 i4a
  i5="$(_item "$REV" '5. ' '5a. ')"
  i4a="$(_item "$REV" '4a. ' '5. ')"
  _in 'review.md item 5' "$i5" 'range:' 'line 3' '(fix range)' 'ancestor=no'
  _in 'review.md item 4a' "$i4a" 'step-15 re-check <Issue-N>'
}

@test "the Report contract names three header lines, the third range: (#669 A)" {
  local blk
  blk="$(awk '/## Report contract \(devAgent\)/ {on = 1} on && /^   ```$/ {exit} on' "$REV" | _flat)"
  _in 'Report contract block' "$blk" 'three header lines' '`context: subagent`' '`model:` line' '`range:` line'
  [[ "$blk" != *'two header lines'* ]] || { echo "the block still says two header lines" >&2; return 1; }
}

@test "the loop's R6 says the report sits under its header lines, review's third range: (#669 A)" {
  _has "$LOOP" "under its header lines (review's third is \`range:\`, commands/review.md item 5)"
  _lacks "$LOOP" 'under the two header lines'
}

@test "branch-reviewer names both dispatchers and the range its prompt names (#669 A)" {
  local desc first body
  desc="$(sed -n 's/^description: //p' "$BR")"
  _in 'branch-reviewer description' "$desc" 'step 15' 'step 9' 'the range its prompt names'
  first="$(awk '/^# branch-reviewer$/ {on = 1; next} on && NF {print; exit}' "$BR")"
  _in 'branch-reviewer first body line' "$first" 'step 15' 'step 9'
  body="$(awk 'c == 2 {print} /^---$/ {c++}' "$BR")"
  [ "${#body}" -lt 2860 ] || { echo "branch-reviewer body is ${#body} characters" >&2; return 1; }
}
