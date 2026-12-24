#!/usr/bin/env bats

load 'helpers'

SKILL="${REPO_ROOT:-$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)}/skills/core-redissue/SKILL.md"
CMD="${REPO_ROOT:-$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)}/commands/redissue.md"

@test "core-redissue: SKILL.md exists with correct frontmatter" {
  [ -f "${SKILL}" ]
  assert_file_grep "${SKILL}" "^name: core-redissue$"
}

@test "core-redissue: documents Blocking/Recommended/Nits sections" {
  assert_file_grep "${SKILL}" "### Blocking"
  assert_file_grep "${SKILL}" "### Recommended"
  assert_file_grep "${SKILL}" "### Nits"
}

@test "core-redissue: documents verdict triad" {
  grep -qF 'Verdict: ship | revise | split' "${SKILL}" || { echo "missing verdict triad"; false; }
}

@test "core-redissue: forbids editing draft.md" {
  assert_file_grep "${SKILL}" "Do not edit .draft.md"
}

@test "core-redissue: slash command writes redteam.md next to draft" {
  assert_file_grep "${CMD}" "redteam.md"
  assert_file_grep "${CMD}" "draft.md"
}

@test "core-redissue: no workflow handoff boilerplate (#130)" {
  # Captures live in Captures/<slug>/ with no checklist.md and no step, so the
  # copied numbered-workflow handoff block is wrong here and must be deleted.
  run grep -q '## Completion handoff' "${SKILL}"
  [ "$status" -ne 0 ]
  run grep -q 'continue on to /devagent' "${SKILL}"
  [ "$status" -ne 0 ]
  run grep -q 'checklist\.md' "${SKILL}"
  [ "$status" -ne 0 ]
}

@test "core-redissue: reviews tiers.toml when present (#1101)" {
  assert_file_grep "${SKILL}" "tiers_path"
  assert_file_grep "${SKILL}" "tiers.toml"
  assert_file_grep "${SKILL}" "Do not edit .draft.md. or .tiers.toml."
  assert_file_grep "${CMD}" "tiers.toml"
  assert_file_grep "${CMD}" "tiers_path"
}

# --- the stamp (#968) ---------------------------------------------------------

@test "core-redissue: the skill names --begin before the read and --end after the write" {
  local begin read write end
  begin="$(grep -nF 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/stamp-review.sh" --begin "<draft_path>"' "${SKILL}" | cut -d: -f1)"
  read="$(grep -nE '^[0-9]+\. Read the draft' "${SKILL}" | cut -d: -f1)"
  write="$(grep -nF 'Write to `<devdoc>/Captures/<slug>/redteam.md`' "${SKILL}" | cut -d: -f1)"
  end="$(grep -nF 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/stamp-review.sh" --end "<draft_path>"' "${SKILL}" | cut -d: -f1)"
  # one line each.
  [[ "$begin" =~ ^[0-9]+$ && "$read" =~ ^[0-9]+$ && "$write" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] || { echo "begin=$begin read=$read write=$write end=$end" >&2; false; }
  [ "$begin" -lt "$read" ]
  [ "$read" -lt "$write" ]
  [ "$write" -lt "$end" ]
  # the output contract the stamp enforces.
  tr -s '[:space:]' ' ' < "${SKILL}" | grep -qF 'exactly one `### Blocking (N)` heading'
}

@test "core-redissue: the command and the skill carry the canonical grant, so a stamp call never prompts" {
  local pair='Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)'
  # both call the script; tests/test_frontmatter_yaml.py pins the pair tree-wide (#548, #584).
  grep '^allowed-tools: ' "${CMD}" | grep -qF "$pair"
  grep '^allowed-tools: ' "${SKILL}" | grep -qF "$pair"
  assert_file_grep "${CMD}" "stamp-review.sh"
}
