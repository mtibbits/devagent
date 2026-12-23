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

R="$PLUGIN_ROOT"
S="$R/scripts"
OQF="$R/skills/next/references/operator-questions.md"
SPEC="$R/docs/specs/2026-05-19-devagent-plugin-design.md"
RULE='## Every halt is an Ask or a Stop (#1339)'

load 'lib/rounds-docs'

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
    '`Note: <note>`' 'does not ask to be skipped'
}

@test "#1339 the reference's two checklist-stuck lines run as written" {
  local lines first second
  _toy
  lines="$(_section "$OQF" "$RULE" | grep -E '^ +bash .*checklist-stuck\.sh' | sed -E 's/^ +//')"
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

@test "#1339 spec 7.6 states the rule" {
  local p
  p="$(awk '/^\*\*Every halt is an Ask or a Stop \(#1339\)\.\*\*/ {on = 1} on && /^$/ {exit} on' "$SPEC" | _flat)"
  [ -n "$p" ] || { echo "no paragraph in spec 7.6" >&2; return 1; }
  _in "spec 7.6" "$p" 'Ask' 'Stop' '--unattended-only' '#1340' 'draft, prune, tighten, implement and quality'
}
