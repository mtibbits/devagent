#!/usr/bin/env bats
# #1168: skills/core-efficiency — the model's instructions for an efficiency review's Findings.
# One test per instruction, each pinning a key clause (seed 561), not a paragraph.
load 'lib/bats-helpers'

setup() {
  SKILL="$BATS_TEST_DIRNAME/../skills/core-efficiency/SKILL.md"
}

@test "frontmatter: hidden, Read and Edit only" {
  [ -f "$SKILL" ]
  fm="$(skill_frontmatter "$SKILL")"
  grep -qx 'name: core-efficiency' <<< "$fm"
  grep -qE '^description: ".+"$' <<< "$fm"
  grep -qE '^when_to_use: .+' <<< "$fm"
  grep -qx 'user-invocable: false' <<< "$fm"
  grep -qx 'allowed-tools: Read, Edit' <<< "$fm"
  run grep -q 'Bash' <<< "$fm"
  [ "$status" -eq 1 ]
  run grep -qF 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/' "$SKILL"
  [ "$status" -eq 1 ]
}

@test "cites only figures, issue numbers, step names and kind names" {
  grep -qiF 'cite no facts other than figures, issue numbers, step names and kind names' "$SKILL"
}

@test "quotes nothing from lessonsLearned.md or impact.md" {
  grep -qiF 'quote nothing from `lessonsLearned.md` or `impact.md`' "$SKILL"
}

@test "heading 4 forms verbatim" {
  grep -qxF -- '- Proposal: <title> (row: <step>, <column>)' "$SKILL"
  grep -qxF -- '- No proposal: <reason>' "$SKILL"
  grep -qF '`model`, `tests`, `ci`, `devagent`, `git`, `agents`, `other`, `tokens`' "$SKILL"
  grep -qF 'at most three' "$SKILL"
}

@test "leaves the header alone" {
  grep -qiF 'leave the header and everything above `## Findings` unchanged' "$SKILL"
}

@test "does not capture or file" {
  grep -qiF 'do not capture or file a proposal' "$SKILL"
  grep -qF '`/devagent:capture`' "$SKILL"
  grep -qF '`/devagent:crrf`' "$SKILL"
}

@test "reads the previous review's file" {
  grep -qF "read the previous review's file" "$SKILL"
}

@test "other and agents meanings" {
  grep -qF '`other` is other tools mixed with idle gaps that are not waits' "$SKILL"
  grep -qF '`agents` includes the double-counted agent hand-backs that carry no id' "$SKILL"
}
