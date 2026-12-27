#!/usr/bin/env bats

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

setup() {
  HARNESS="$BATS_TEST_DIRNAME/lib/skill-fixture-check.sh"
  SKILL="$BATS_TEST_DIRNAME/../skills/core-draft-mr"
  FIXT="$BATS_TEST_DIRNAME/fixtures/issue-draftmr"
}

@test "core-draft-mr passes structural checks" {
  run bash "$HARNESS" "$SKILL" "$FIXT"
  [ "$status" -eq 0 ]
}

@test "core-draft-mr references mr_template.md" {
  grep -q 'mr_template.md' "$SKILL/SKILL.md"
}

@test "core-draft-mr writes mr.md" {
  grep -qE '\bmr\.md\b' "$SKILL/SKILL.md"
}

@test "devagent-draftmr fixture exists" {
  [ -s "$FIXT/imPlan.md" ]
  [ -s "$FIXT/actualWork.md" ]
  [ -s "$FIXT/checklist.md" ]
}

@test "core-draft-mr writes Related: disk:<N>, never Closes #<N>, for a disk issue (#1009)" {
  grep -qF 'write `Related: disk:<N>`, never `Closes #<N>`' "$SKILL/SKILL.md"
}

@test "core-draft-mr states the claim forms, the name-the-commit rule and (N new) (#1122)" {
  local f="$SKILL/SKILL.md" p
  for p in '`tests/x.bats` (27 tests)' '`: 14/14`' '`N/N bats`' '`N pytest`' '`N commits`' '`N files changed`' \
           "grep -cE '^[[:blank:]]*@test[[:blank:]]' <file>" '14/14 at `<sha>`' '`(N new)`' 'never `— N tests`' \
           'claims-check.sh' 'out of code spans'; do
    grep -qF -- "$p" "$f" || { echo "missing: $p"; return 1; }
  done
}

# ---- #911: the Merge gates section ----------------------------------------------------

_flat() { tr -s '[:space:]' ' ' < "$1"; }
_has_all() {   # <file> <phrase>...
  local f="$1" t p; shift
  t="$(_flat "$f")"
  for p in "$@"; do
    [[ "$t" == *"$p"* ]] || { echo "${f##*/} lacks: $p" >&2; return 1; }
  done
}

@test "#911 draftmr: the gate item states each source, the carry-forward and the exclusions" {
  _has_all "$SKILL/SKILL.md" \
    '4a. **Write the Merge gates section**' \
    'between `## Testing` and `## Evidence`' \
    'never wrapped. Write `open:` lines only.' \
    'Before `mr.md` is overwritten, in a revision and on `rewrite` alike' \
    'Copy the raw lines at those numbers, in any state, unchanged and in order' \
    'name it in this step'\''s final message' \
    'Exit 4, no such file: nothing to carry' \
    'Any other exit is the script-exit Stop; its repair is to close the comment or fence' \
    'the Testing section or `actualWork.md` says has not been run and that the workflow cannot run itself' \
    'each condition that `imPlan.md` or an answer in `intent.md` puts before the merge' \
    'a task scheduled between ship and merge' \
    'A later answer replaces an earlier one' \
    '"The head will move" is not a hold: write the line even when the plan expects a later commit to stop mergemr' \
    'for a check that already has one, in any state' \
    'can only run after the merge (it belongs to impact)' \
    'green CI at the verified head, a recorded dependency' \
    'With nothing owed, write no section' \
    '`<issue-dir>/intent.md`, when it exists, for its `## Answers`'
}

@test "#911 draftmr: keep adds only missing open lines" {
  _has_all "$BATS_TEST_DIRNAME/../commands/draftmr.md" \
    'items 1 to 5 are skipped, except that item 4a'\''s missing `open:` lines are added, and the body is not written again' \
    'Add the `open:` lines that item 4a finds missing, under a new `## Merge gates` heading between Testing and Evidence when the body has none; then the stamp call' \
    'log a second line, `merge gates added: <n>`' \
    'items 1 to 7, item 4a'\''s copy of the gate lines first'
}

@test "#911 draftmr: the published merge-gates.sh call runs with a space in the issue directory" {
  local d="$BATS_TEST_TMPDIR/an issue" cmd
  mkdir "$d"
  printf '## Merge gates\n- open: a\n- met: b — c\n' > "$d/mr.md"
  [ "$(grep -c 'scripts/merge-gates.sh"' "$SKILL/SKILL.md")" -eq 1 ]
  cmd="$(grep -F 'scripts/merge-gates.sh"' "$SKILL/SKILL.md")"
  CLAUDE_PLUGIN_ROOT="$BATS_TEST_DIRNAME/.." run bash -c "${cmd//<issue-dir>/$d}"
  [ "$status" -eq 0 ]
  [ "$output" = $'2\topen\ta\n3\tmet\tb — c' ]
}
