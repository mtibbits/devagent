#!/usr/bin/env bats
# #125: the command docs must document the invocation their scripts actually
# accept (contracts re-derived from HEAD). Canary — pins each corrected form so
# the docs can't drift back.

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

REPO="${BATS_TEST_DIRNAME}/.."
C="$REPO/commands"

# --- Category 1: project is a REQUIRED positional $1 (die without) ----------
@test "project-required command docs show <project>, not optional/omitted (#125)" {
  local f
  for f in park resume switch stuck catchup unstuck where pull; do
    grep -qF '<project>' "$C/$f.md" || { echo "$f.md missing <project>" >&2; return 1; }
    # the old optional/wrong bracket form must be gone from the usage/hint
    run grep -F '[project]' "$C/$f.md"
    [ "$status" -ne 0 ] || { echo "$f.md still shows optional [project]" >&2; return 1; }
  done
}

# --- Category 2: project is the --project FLAG, not a positional ------------
@test "--project command docs document the flag and drop the positional [project] (#125)" {
  local f
  for f in depends grep history template; do
    grep -qF -- '--project' "$C/$f.md" || { echo "$f.md missing --project" >&2; return 1; }
    run grep -F '[project]' "$C/$f.md"
    [ "$status" -ne 0 ] || { echo "$f.md still shows positional [project]" >&2; return 1; }
  done
}

# --- sync: --all | <project> -----------------------------------------------
@test "sync.md documents the --all and <project> forms (#125)" {
  grep -qF -- '--all' "$C/sync.md"
  run grep -F '[issue-dir]' "$C/sync.md"      # the old bogus hint
  [ "$status" -ne 0 ]
}

# --- skills/next: the stale zero-diff QUALITY paragraph is gone (#116 auto-skip)
@test "next skill's quality zero-diff prose matches quality.md's auto-skip (#125/#116)" {
  F="$REPO/skills/next/SKILL.md"
  run grep -F 'must be manually marked' "$F"
  [ "$status" -ne 0 ]
  run grep -F 'A follow-up is tracked' "$F"
  [ "$status" -ne 0 ]
  grep -qF 'auto-marks step 10' "$F"
}

# --- No command doc references the DELETED bash §6.1 parser (#121/#122) ------
# This is the precise, false-positive-free form of the #121 comment's "no
# command doc implies a BASH-level §6.1 parser": the concrete bash parser that
# existed was parse_devagent_args (deleted in #122), so banning its name is the
# testable assertion. A blanket "parses"/"parser" word-ban is WRONG — it would
# false-fire on legitimate non-§6.1 uses (redmr.md's §14.4 "parser-compatible"
# format, doctor.md's "config parses" TOML check). The correct "Invokes
# scripts/X.sh with the parsed arguments per spec §6.1" wording (the MODEL
# parses, then invokes) stays — the regex below does not match it.
@test "no command doc references the deleted parse-args parser (#125/#121)" {
  run grep -rEl 'parse_devagent_args|parse-args\.sh' "$C"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

# --- #321: the SCRIPTS' own usage() heredocs (the surface #125 missed) must show
# [--project P], not the positional [project] their parsers reject. -----------
@test "--project scripts' usage() show [--project P], not a positional [project] (#321)" {
  local f
  for f in depends grep history template; do
    grep -qF -- '[--project' "$REPO/scripts/$f.sh" || { echo "$f.sh usage missing [--project" >&2; return 1; }
    run grep -F '[project]' "$REPO/scripts/$f.sh"
    [ "$status" -ne 0 ] || { echo "$f.sh still shows positional [project]" >&2; return 1; }
  done
}

# --- #782: the next skill tells the model not to wait on CI ---------------------
@test "#782 next skill carries the no-polling rule" {
  F="$REPO/skills/next/SKILL.md"
  grep -qF 'is information, not an instruction' "$F"
  grep -qF 'never re-run `/devagent:next`, `gh pr checks` or `gh pr view`' "$F"
}

# --- #885: next.sh's mergemr WAITING line is relayed, never polled -----------------
@test "#885 next skill names the WAITING line in the no-polling rule" {
  F="$REPO/skills/next/SKILL.md"
  grep -qF '`CI PENDING:`/`CI UNKNOWN:`/`WAITING` is information, not an instruction' "$F"
  grep -qF 'to wait for CI or merge.' "$F"
}

# --- #962: next.sh's ASK: block is an instruction; operator-question is a stop ------
@test "#962 next skill names ASK: and operator-question" {
  F="$REPO/skills/next/SKILL.md"
  R="$REPO/skills/next/references/operator-questions.md"
  awk '/^---$/{c++; next} c>=2{print}' "$F" | grep -F '`ASK: <path>`' | grep -qF '`operator-question`'
  grep -qF 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh"' "$F"
  [ -f "$R" ]
  grep -qF -- '--no-ask' "$R"
}

# --- #962: the question STUCK, its answer line and Standing answers are documented --
@test "#962 docs state the question STUCK, the answer line and Standing answers" {
  S="$REPO/docs/specs/2026-05-19-devagent-plugin-design.md"
  grep -qF 'Kind:        question' "$S"
  grep -qF 'Other options: (none)' "$S"
  grep -qE '^### 7\.6 Standing answers$' "$S"
  grep -qF -- '--reason' "$REPO/commands/park.md"
}

# --- #963: the commands that refuse a held issue map exit operator-question ------
@test "#963 the guarded command docs map operator-question; sync and reap state the skip" {
  local c
  for c in pull switch resume revise unstuck checklist-unstuck stuck checklist-stuck preship updatewbs; do
    grep -qF '`operator-question`' "$REPO/commands/$c.md" || { echo "commands/$c.md" >&2; return 1; }
  done
  for c in pull switch resume revise unstuck checklist-unstuck stuck checklist-stuck; do
    grep -qF 'do not retry, unstick, resume or re-pull' "$REPO/commands/$c.md" \
      || { echo "commands/$c.md: no stop instruction" >&2; return 1; }
  done
  grep -qF 'question STUCK' "$REPO/commands/sync.md"
  grep -qF 'question STUCK' "$REPO/commands/reap.md"
  ! grep -qF 'pull emits none of these codes' "$REPO/commands/pull.md" || false
  # The manual clear (until #964) that tests/hold-guards.bats "manual clear" runs.
  local O="$REPO/skills/next/references/operator-questions.md"
  grep -qF 'scripts/checklist-log.sh" <issue-dir> <step>' "$O"
  grep -qF "scripts/checklist-mark.sh\" <issue-dir> <N> ' ' <step>" "$O"
}

# --- #972: the kill record ---------------------------------------------------------

# _fire_codes: the exit codes of the code block on stdin (the leading numbers of
# each line that starts with a digit), sorted, one line.
_fire_codes() {
  awk '/^[0-9]/ { for (i = 1; i <= NF; i++) { if ($i ~ /^[0-9]+$/) print $i; else break } }' \
    | sort -n | tr '\n' ' '
}

@test "#972 docs state fire, Kind: watchdog, the Session: line and the stuck launcher action" {
  local S="$REPO/docs/specs/2026-05-19-devagent-plugin-design.md" W="$REPO/scripts/watchdog.sh" spec hdr
  grep -qF 'watchdog.sh fire <project> <issue> --transcript <path> (--reason <text> | --reason-file <path>)' "$S"
  grep -qF 'Kind:        watchdog' "$S"
  grep -qF 'Session:     ' "$S"
  ! grep -qF 'defined by #972' "$S" || false
  # The spec's fire exit codes equal the header table's code column (S:561).
  spec="$(sed -n '/^#### The kill record (#972)$/,/^###/p' "$S" \
    | awk '/^\*\*Exit codes\.\*\*/ { go = 1 } go && /^```/ { if (inb) exit; inb = 1; next } inb' | _fire_codes)"
  hdr="$(sed -n '/^# fire exits:$/,/^#$/p' "$W" | sed -E 's/^#( +|$)//' | _fire_codes)"
  [ -n "$spec" ] && [ "$spec" = "$hdr" ] || { echo "spec [$spec] header [$hdr]" >&2; return 1; }
  [ "$spec" = '0 1 2 3 4 5 9 10 11 ' ]
  grep -qF 'records the kill with' "$REPO/README.md"
  run bash "$W"
  [ "$status" -eq 2 ]
  [[ "$output" == *'watchdog.sh fire <project> <issue> --transcript <path> (--reason <text> | --reason-file <path>)'* ]]
}
