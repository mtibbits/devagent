#!/usr/bin/env bats
# #1168: commands/efficiency.md — its call lines, stop rules and hand commit — and the README
# row and changelog entry for /devagent:efficiency.

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"
. "${BATS_TEST_DIRNAME}/lib/changelog-text.bash"

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
DOC="$REPO/commands/efficiency.md"
SCRIPT="$REPO/scripts/efficiency.sh"

WRITE_CALL='bash "${CLAUDE_PLUGIN_ROOT}/scripts/efficiency.sh" $ARGUMENTS'
CLOSE_CALL='bash "${CLAUDE_PLUGIN_ROOT}/scripts/efficiency.sh" <project> --close <path>'

@test "command doc: three calls, timeout, stop rules" {
  [ -f "$DOC" ]
  # each call is a whole line of a fenced block (indented under its list item)
  local body; body="$(sed 's/^ *//' "$DOC")"
  grep -qxF "$WRITE_CALL" <<< "$body"
  grep -qxF "$CLOSE_CALL" <<< "$body"
  # the flags the calls use exist in the script's usage (seed 461: arity)
  grep -qxF 'usage: efficiency.sh [project] [--last N]' "$SCRIPT"
  grep -qxF '       efficiency.sh [project] --close <file>' "$SCRIPT"
  grep -qF '600000' "$DOC"
  grep -qF 'run_in_background' "$DOC"
  grep -qF '`core-efficiency`' "$DOC"
  grep -qF 'no `wrote: ` line' "$DOC"
  grep -qF 'the `project: ` line' "$DOC"
  # the resume branch: the one-open refusal's file is answered, then closed
  grep -qF 'an open review of this host exists' "$DOC"
  # the notes the plan's Improvements require
  grep -qF 'unowned' "$DOC"
  grep -qF 'Git Bash and WSL' "$DOC"
}

@test "command doc: frontmatter grants the #548 pair plus Read, Edit, Skill" {
  grep -qxF 'allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Edit, Skill' "$DOC"
  grep -qxF 'argument-hint: "[project] [--last N] | [project] --close <file>"' "$DOC"
  run grep -q '^disable-model-invocation:' "$DOC"
  [ "$status" -eq 1 ]
}

@test "command doc: the forced-kill hand commit" {
  grep -qxF 'git -C <devdoc_dir> add -- EfficiencyReviews/<host>/<name>.md' "$DOC"
  grep -qxF 'git -C <devdoc_dir> commit -s -m "efficiency(<project>): <host>/<name>" -- EfficiencyReviews/<host>/<name>.md' "$DOC"
}

@test "README row and changelog entry" {
  grep -qF '| `efficiency` |' "$REPO/README.md"
  local cl; cl="$(changelog_text "$REPO")"
  [[ "$cl" == *"(#1168)"* ]]
  [[ "$cl" == *"/devagent:efficiency"* ]]
}

@test "#1169: efficiency.py's REVIEW_LAST_DEFAULT equals efficiency.sh's default --last" {
  local sh_last py_last
  sh_last="$(sed -n 's/^  last=\([0-9][0-9]*\)$/\1/p' "$SCRIPT")"
  py_last="$(sed -n 's/^REVIEW_LAST_DEFAULT = \([0-9][0-9]*\).*/\1/p' "$REPO/scripts/lib/efficiency.py")"
  [ -n "$sh_last" ] && [ "$sh_last" = "$py_last" ]
}

@test "#1169 docs: the --due usage line" {
  grep -qxF '       efficiency.sh <project> --due <Issue-N>' "$SCRIPT"
}

@test "#1169 docs: efficiency_review_every in the skeleton and the configuration reference, and the changelog names the due line" {
  grep -qxF '# efficiency_review_every = 10' "$REPO/templates/config.toml.skel"
  grep -qF 'efficiency_review_every' "$REPO/docs/configuration.md"
  local cl; cl="$(changelog_text "$REPO")"
  [[ "$cl" == *"efficiency review due for"* ]]
}
