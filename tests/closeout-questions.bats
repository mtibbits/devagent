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
_Q=()

# CLOSEOUT_FILES: the command and skill files of the steps converted so far.
CLOSEOUT_FILES=()

# _option_scripts <step> <id>: the scripts, other than `stop`'s, that the option
# names accept the call from the resumed step.
_option_scripts() { :; }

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
