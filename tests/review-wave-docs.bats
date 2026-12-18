#!/usr/bin/env bats
# tests/review-wave-docs.bats — #669: the homes of one review wave per issue pin
# its claims as tokens, not sentences: docs/fix-recheck-rounds.md (## The wave),
# commands/review.md and commands/redmr.md (the wave deltas).
# Not tagged for Git Bash: it reads documents.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'

R="$PLUGIN_ROOT"
REV="$R/commands/review.md"
LOOP="$R/docs/fix-recheck-rounds.md"
RED="$R/commands/redmr.md"

setup() { setup_tmp_devagent_home; }
teardown() { teardown_tmp_devagent_home; }

# _flat, _has, _lacks, _section, _block and _in.
load 'lib/rounds-docs'

# _item <file> <start> <end>: the lines from the first one starting <start> up
# to the next one starting <end>, flattened.
_item() { awk -v s="$2" -v e="$3" 'index($0, s) == 1 && !on {on = 1; print; next} on && index($0, e) == 1 {exit} on {print}' "$1" | _flat; }

# _w <N>: the loop's wave item W<N>, from its bold label to the next item or heading.
_w() { awk -v n="$1" 'index($0, "**W" n " ") == 1 {on = 1; print; next} on && (/^\*\*W[0-9]+ / || /^## /) {exit} on {print}' "$LOOP" | _flat; }

@test "the loop has ## The wave after ## Answers, W1 to W4 in order" {
  local a w i n prev
  a="$(grep -n '^## Answers$' "$LOOP" | cut -d: -f1)"
  w="$(grep -n '^## The wave$' "$LOOP" | cut -d: -f1)"
  [ -n "$a" ] && [ -n "$w" ] && [ "$w" -gt "$a" ] || { echo "## The wave is not after ## Answers" >&2; return 1; }
  prev="$w"
  for i in 1 2 3 4; do
    n="$(grep -nE "^\*\*W$i " "$LOOP" | head -1 | cut -d: -f1)"
    [ -n "$n" ] && [ "$n" -gt "$prev" ] || { echo "W$i missing or out of order" >&2; return 1; }
    prev="$n"
  done
}

@test "W1 runs R9 before a cap hold; W2 makes no commit, suite run or stamp" {
  _in 'W1' "$(_w 1)" 'review-wave.sh" <project> <Issue-N> mode' 'R9' 'cap hold' 'R4.3' 'alone'
  _in 'W2' "$(_w 2)" 'review-wave.sh" <project> <Issue-N> wait' 'no commit, suite run or stamp' '--through review'
}

@test "W3 maps every answer of next" {
  _in 'W3' "$(_w 3)" 'review-wave.sh" <project> <Issue-N> next' '`alone`' '`dispatch' '`triage' '`reopen' '`done`' '`hold cap`' \
    'review-wave.sh" <project> <Issue-N> reopen' 'not marked'
}

@test "W4 is one signed-off commit, mr.md before the stamp, the claims check after it, then pass" {
  _in 'W4' "$(_w 4)" 'shared cause first' 'one signed-off commit' '`mr.md`' 'claims-check.sh" <project> <Issue-N>' \
    'after 7b under final-head' 'review-wave.sh" <project> <Issue-N> pass' 'suite-count artifact' 'exit 3'
  local w4; w4="$(_w 4)"
  # mr.md is corrected before the re-stamp, and the claims check runs after it.
  local m s c
  m="${w4%%Correct \`mr.md\`*}"; s="${w4%%re-stamp once*}"; c="${w4%%claims-check.sh*}"
  [ "${#m}" -lt "${#s}" ] && [ "${#s}" -lt "${#c}" ] || { echo "W4 order: mr.md, re-stamp, claims check" >&2; return 1; }
}

@test "the forced re-check is stated with its date and bound, and names #1315" {
  _has "$LOOP" '2026-12-17' 'even when neither report tripped' 'every committed pass' 'counts as a round' '#1315'
}

@test "review.md: the wave deltas, and the handoff marks after W2" {
  local a h
  a="$(_item "$REV" '1a. ' '2. ')"
  _in 'review.md item 1a' "$a" '<WAVE>' 'W1' 'W2' 'review-wave.sh" <project> <Issue-N> mode' 'items 6 to 6b'
  h="$(_section "$REV" '## Completion handoff' | _flat)"
  _in 'review.md handoff' "$h" 'after W2'
}

@test "redmr.md: next with every answer, reopen without marking, the skip policy, and <INPUTS> still names mr.md" {
  local a h c k
  a="$(_item "$RED" '2a. ' '3. ')"
  _in 'redmr.md item 2a' "$a" '<WAVE>' 'W3' 'W4' 'review-wave.sh" <project> <Issue-N> next'
  h="$(_section "$RED" '## Halt and ask if' | _flat)"
  _in 'redmr.md halt' "$h" 'review-wave.sh' 'rc 1 or 2' 'operator-question'
  c="$(_section "$RED" '## Completion handoff' | _flat)"
  _in 'redmr.md handoff' "$c" 'do not mark' '/devagent:review'
  k="$(_section "$RED" '## Skipping policy' | _flat)"
  _in 'redmr.md skip' "$k" 'review-wave.sh" <project> <Issue-N> reopen --skip' 'joint pass' 'waiting review report'
  _has "$RED" 'mr.md'
}

@test "every review-wave call passes <project> <Issue-N> <verb>" {
  local f bad=""
  for f in "$R"/commands/*.md "$LOOP"; do
    while IFS= read -r l; do
      [[ "$l" =~ review-wave\.sh\"\ \<project\>\ \<Issue-N\>\ (mode|next|wait|pass|reopen) ]] || bad+=" ${f#"$R/"}:[$l]"
    done < <(grep -oE 'review-wave\.sh"[^`]*' "$f" || true)
  done
  [ -z "$bad" ] || { echo "calls:$bad" >&2; return 1; }
  [ "$(grep -ohE 'review-wave\.sh"' "$R"/commands/*.md "$LOOP" | wc -l)" -ge 8 ]
}

@test "claims-check.sh names redmr's wave pass among its callers" {
  _has "$R/scripts/claims-check.sh" "The preship preflight and redmr's wave pass run it"
}
