#!/usr/bin/env bats
# #125: the command docs must document the invocation their scripts actually
# accept (contracts re-derived from HEAD). Canary — pins each corrected form so
# the docs can't drift back.

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"
. "${BATS_TEST_DIRNAME}/lib/changelog-text.bash"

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

# --- #1244: an unfinished answer and an unreadable record are stops too, on the ASK: line --
@test "#1244 next skill names UNFINISHED ANSWER: and UNREADABLE QUESTION: beside ASK:" {
  F="$REPO/skills/next/SKILL.md"
  local line
  line="$(awk '/^---$/{c++; next} c>=2{print}' "$F" | grep -F '`ASK: <path>`')"
  # #964: the session may run the Finish: line, which records nothing new, only
  # when it is interactive.
  grep -qF '`UNREADABLE QUESTION:` is a stop: relay the path and stop. `UNFINISHED ANSWER:` too; interactive, you may run `scripts/answer.sh` with its `Finish:` arguments.' <<< "$line"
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
  # The manual clear (dropping a question unanswered) that tests/hold-guards.bats
  # "manual clear" runs.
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
  # The launcher's exit-code rule, the stuck row's re-run wording and the [P] rule
  # (red-team, step 16).
  grep -qF 'authority, not the line: after 1, 5 or 9-11' "$S"
  grep -qF 'After any `fire` that does not exit 0,' "$S"
  grep -qF 'each is one `fire` call; a re-run' "$S"
  ! grep -qF 'each is one kill' "$S" || false
  grep -qF 'a `[P]` current row is never marked' "$S"
  grep -qF 'records the kill with' "$REPO/README.md"
  run bash "$W"
  [ "$status" -eq 2 ]
  [[ "$output" == *'watchdog.sh fire <project> <issue> --transcript <path> (--reason <text> | --reason-file <path>)'* ]]
}

# --- #1244: the read side of an operator answer, in each of its homes ----------------
# _spec_sec <N.M>: the spec's section <N.M>, from its heading to the next numbered
# heading. A `## Question` line inside one of the section's code blocks is not one.
_spec_sec() {
  awk -v h="### $1 " '
    index($0, h) == 1 { on = 1; print; next }
    on && /^##+ [0-9]+\./ { exit }
    on' "$REPO/docs/specs/2026-05-19-devagent-plugin-design.md"
}

@test "docs: the spec, the reference and the command pages state the three states, the door, the acted-on line and the UNFINISHED ANSWER stop" {
  local R="$REPO/skills/next/references/operator-questions.md"
  # The door's grammar, after the script's name: a model runs it as written.
  local gram='<project> <issue> <step> [--blocking | --notify-only]'
  # The acted-on log line, as a step runs it.
  local acted='bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "<issue-dir>" <step> "acted on question <NN> (<option>)"'
  local s35 s53 s65 s72 s76 cl c
  s35="$(_spec_sec 3.5)"
  s53="$(_spec_sec 5.3)"
  s65="$(_spec_sec 6.5)"
  s72="$(_spec_sec 7.2)"
  s76="$(_spec_sec 7.6)"

  # The door's own usage line is the grammar every home repeats.
  run bash "$REPO/scripts/answer-for-step.sh"
  [ "$status" -eq 2 ]
  [ "$output" = "answer-for-step.sh: usage: answer-for-step.sh $gram" ]

  # §3.5: what questions/ holds.
  grep -qF '.performed-<NN>-<tag>' <<< "$s35"
  # §5.3: the three states, their one reader and its rule, and the two refusals.
  grep -qF 'question_state' <<< "$s53"
  grep -qF '`open`' <<< "$s53"
  grep -qF '`unfinished`' <<< "$s53"
  grep -qF '`done`' <<< "$s53"
  grep -qF '^<Key>:[ ]+([^ ].*)$' <<< "$s53"
  grep -qF '`unreadable`' <<< "$s53"
  # §6.5: the report lines where and status share.
  grep -qF 'held: <issue> question <NN> at <step> [<row mark>]: <STUCK path>' <<< "$s65"
  grep -qF 'open question: <issue> <NN> at <step>[ (notify-only)]: <record path>' <<< "$s65"
  grep -qF 'unfinished answer: <issue> <NN> at <step>: <path>' <<< "$s65"
  grep -qF 'unreadable question: <issue> <NN>: <path>' <<< "$s65"
  # §7.2: the stop.
  grep -qF 'UNFINISHED ANSWER: <path>' <<< "$s72"
  grep -qF 'UNREADABLE QUESTION: <path>' <<< "$s72"
  # §7.6: the held perform, the step reader, its door, the acted-on line and its reader.
  grep -qF 'question_action_perform_held' <<< "$s76"
  grep -qF 'answer_for_step' <<< "$s76"
  grep -qF "answer-for-step.sh $gram" <<< "$s76"
  grep -qF '<record path><TAB><option id | (none)>' <<< "$s76"
  grep -qF -- '- <ts>  <step>: acted on question <NN> (<option id>|text)' <<< "$s76"
  grep -qF '^- [0-9-]+ [0-9:]+  [^ :]+: acted on question <NN> \(' <<< "$s76"

  # The reference: the door and the log line as a step runs them, the stop, the remedy.
  grep -qF "bash \"\${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh\" $gram" "$R"
  grep -qF '<record path><TAB><option id | (none)>' "$R"
  grep -qF -- "$acted" "$R"
  grep -qF 'UNFINISHED ANSWER: <path>' "$R"
  grep -qF 'UNREADABLE QUESTION: <path>' "$R"
  grep -qF '`unfinished`' "$R"
  # The hand remedy tests/question-state.bats runs: the block, to the end of the file.
  grep -qF 'from the `## Answer` line to the end of the' "$R"

  # The command pages: the report's four line kinds.
  for c in where status; do
    grep -qF '`held:`' "$C/$c.md" || { echo "commands/$c.md: held:" >&2; return 1; }
    grep -qF '`open question:`' "$C/$c.md" || { echo "commands/$c.md: open question:" >&2; return 1; }
    grep -qF '`unfinished answer:`' "$C/$c.md" || { echo "commands/$c.md: unfinished answer:" >&2; return 1; }
    grep -qF '`unreadable question:`' "$C/$c.md" || { echo "commands/$c.md: unreadable question:" >&2; return 1; }
  done

  # README and the changelog entry (read through changelog_text: a release moves it).
  grep -qF 'scripts/answer-for-step.sh' "$REPO/README.md"
  grep -qF 'unfinished answer' "$REPO/README.md"
  cl="$(changelog_text "$REPO")"
  grep -qF '(#1244)' <<< "$cl"
  grep -qF 'answer-for-step.sh' <<< "$cl"
}

# #1098: the model applies §6.1 from the doc text (there is no parser), so the
# doc IS the implementation: the bare-number rule, the flag rule, the `--`
# escape, the pre-filter and the exact quoted call form, in the spec and in
# draft.md (the long form every pointer doc defers to).
@test "#1098 the spec and draft.md state the bare-number rule, the flag rule, the -- escape, the pre-filter and the quoted call form" {
  local f n=0
  for f in "$REPO/docs/specs/2026-05-19-devagent-plugin-design.md" "$REPO/commands/draft.md"; do
    grep -qF "all digits" "$f" || { echo "$f: bare-number rule" >&2; false; }
    grep -qF "\`Issue-N\` / \`Issue-Fork-N\`" "$f" || { echo "$f: legacy shape" >&2; false; }
    grep -qF "issue-resolve.sh\" '<project>' '<token>'" "$f" || { echo "$f: quoted call form" >&2; false; }
    grep -qF '`^[A-Za-z0-9._-]+$`' "$f" || { echo "$f: pre-filter" >&2; false; }
    grep -qF -- '-- 42 tests fail' "$f" || { echo "$f: -- escape example" >&2; false; }
    grep -qE -- '--origin.*--fork.*(all-digits|bare number)' "$f" || { echo "$f: flag rule" >&2; false; }
    grep -qF 'Exit 16' "$f" && grep -qF 'Exit 15' "$f" && grep -qF 'Exit 14' "$f" || { echo "$f: exits" >&2; false; }
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
  # the spec states the classification rule in full, the custom-backend narrowing included
  grep -qF 'any other backend, only digits' "$REPO/docs/specs/2026-05-19-devagent-plugin-design.md"
}

# #1098: pointer-only step commands get the short rule from the shared lead
# line, without opening draft.md.
@test "#1098 LEAD carries the short rule in all 17 step-command docs" {
  local f n=0
  local rule="A leading all-digits or full issue id is the issue: run \`bash \"\${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh\" '<project>' '<token>' [--origin|--fork]\` (only for a token matching \`^[A-Za-z0-9._-]+\$\`) and act on the id it prints; exit 16 means the token starts the note."
  for f in "$REPO"/commands/*.md; do
    grep -qF 'scripts/quarantine-check.sh" $ARGUMENTS`' "$f" || continue
    grep -qF -- "$rule" "$f" || { echo "no short rule: $f" >&2; false; }
    grep -qF 'Exit 15 is an ambiguous bare issue number' "$f" || { echo "no 15: $f" >&2; false; }
    n=$((n + 1))
  done
  [ "$n" -eq 17 ]
}

# #1098 Task 10: the 31 covered command files + skills/ship (32 issue slots).
COVERED_HINTS="analyze branch catchup cleanup comments commit depends history mergemr mergetoall milestones park resume revise switch document draft draftmr impact implement improve lessonslearned preship prune quality redmr research review scope spike tighten"
SCRIPT_DOCS="analyze branch catchup cleanup comments commit depends history mergemr mergetoall milestones park resume revise switch"

@test "#1098 every covered hint spells the slot issue with [--origin|--fork]" {
  local v f h n=0 bad=""
  for f in $(for v in $COVERED_HINTS; do echo "$C/$v.md"; done) "$REPO/skills/ship/SKILL.md"; do
    h="$(sed -n 's/^argument-hint: *//p' "$f" | head -n 1)"
    case "$h" in
      *'[issue [--origin|--fork]]'*|*'<issue> [--origin|--fork]'*) ;;
      *'<A> [--origin|--fork] on <B> [--origin|--fork]'*) ;;
      *) bad+=" ${f##*/}" ;;
    esac
    ! grep -qE 'issue-dir|issue-id|Issue-N|parked-issue' <<<"$h" || bad+=" ${f##*/}:old"
    n=$((n + 1))
  done
  [ -z "$bad" ] || { echo "hints:$bad" >&2; false; }
  [ "$n" -eq 32 ]
}

@test "#1098 the script-backed docs carry the bare-number sentence" {
  local s='A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.'
  local v f n=0 bad=""
  for f in $(for v in $SCRIPT_DOCS; do echo "$C/$v.md"; done) "$REPO/skills/ship/SKILL.md"; do
    [ "$(grep -cxF "$s" "$f")" -eq 1 ] || bad+=" ${f##*/}"
    n=$((n + 1))
  done
  [ -z "$bad" ] || { echo "no sentence:$bad" >&2; false; }
  [ "$n" -eq 16 ]
}

# --- #964: the answer, in each of its homes -------------------------------------
@test "#964 docs state the answer block, the in-session form and the finish line" {
  local R="$REPO/skills/next/references/operator-questions.md" s53 s73 s76 cl
  s53="$(_spec_sec 5.3)"
  s73="$(_spec_sec 7.3)"
  s76="$(_spec_sec 7.6)"
  # §5.3: the block, label plus padding 13 columns, and the log entries.
  grep -qF 'Option:      <id> | (none)' <<< "$s53"
  grep -qF 'Text:        <one line> | (none)' <<< "$s53"
  grep -qF 'By:          operator | in session' <<< "$s53"
  grep -qF 'Action:      <tag> <value> done <ISO 8601>' <<< "$s53"
  grep -qF 'Notified:    <ISO 8601>' <<< "$s53"
  grep -qF -- '- <ts>  answer: answered question <NN> (<option-id>|text)[ in session]; resume|no resume' <<< "$s53"
  grep -qF -- '- <ts>  answer: question <NN> action <tag> <value> done' <<< "$s53"
  # §7.3: the answered line's detail.
  grep -qF 'operator question <NN> at <step>; answered <option-id>|(text); resume|no resume' <<< "$s73"
  # §7.6: the grammar and every exit.
  grep -qF 'answer.sh <project> <issue> [<NN>] [<option-id>] [--text-file <path>] [--in-session]' <<< "$s76"
  grep -qF 'answer.sh <project> <issue> <NN> --finish' <<< "$s76"
  local e
  for e in 0 1 2 3 4 5; do
    grep -qE "^- \`$e\`" <<< "$s76" || { echo "§7.6: no exit $e" >&2; return 1; }
  done
  # The reference: the in-session forms as the session runs them, and --finish.
  grep -qF 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> <issue> <NN> <option-id> --in-session' "$R"
  grep -qF 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> <issue> <NN> --text-file <path> --in-session' "$R"
  grep -qF 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> <issue> <NN> --finish' "$R"
  grep -qF 'never an option the operator did not choose' "$R"
  # The command pages.
  grep -qF 'disable-model-invocation: true' "$C/answer.md"
  grep -qF -- '--in-session' "$C/answer.md"
  grep -qF -- '--finish' "$C/answer.md"
  grep -qF '/devagent:answer' "$C/resume.md"
  grep -qF '/devagent:answer' "$C/where.md"
  # README, the requirement and the changelog entry.
  grep -qF '/devagent:answer' "$REPO/README.md"
  grep -qF 'the answer (#964) appends `answered` lines' "$REPO/docs/requirements.md"
  cl="$(changelog_text "$REPO")"
  grep -qF '(#964)' <<< "$cl"
  grep -qF '/devagent:answer' <<< "$cl"
}

# --- #964: no doc still says the answer is to come --------------------------------
# Every line under the public doc roots that names #964 must be one of these, which
# state what #964 delivered (spec history, the launcher table, the command row).
# A line that says the answer "arrives with" or is needed "until" #964 fails here.
@test "#964 token guard: every line naming #964 under README, docs, skills and commands is allow-listed" {
  local hit stray="" a ok
  local -a allowed=()
  # File, " :: ", then the whole line.
  mapfile -t allowed <<'ALLOWED'
docs/requirements.md ::   the hold (#962) appends `hold` lines and the answer (#964) appends `answered` lines;
docs/specs/2026-05-19-devagent-plugin-design.md :: (`question_answered`). The answer (#964) writes the block, in the format
docs/specs/2026-05-19-devagent-plugin-design.md :: **The answer block (#964).** `scripts/answer.sh` (§7.6) appends it to the
docs/specs/2026-05-19-devagent-plugin-design.md :: | `/devagent:answer <project> <issue> [NN] [<option-id>] [--text-file <path>]`, `/devagent:answer <project> <issue> NN --finish` | Records the operator's answer to an operator question (a question STUCK or an open record) and puts the held step back in line; operator-only (`disable-model-invocation: true`, refused when unattended). Grammar, order and exits: §7.6 Standing answers (#964) |
docs/specs/2026-05-19-devagent-plugin-design.md :: The hold (#962) writes `hold` lines and the answer (#964) `answered` lines.
docs/specs/2026-05-19-devagent-plugin-design.md :: | `answered` | the operator answered | the answered record's path | the answer (#964) | when `detail` ends in `; resume`, resume the issue and, if the resume succeeds, run it; when it ends in `; no resume` or in anything else, only tell the operator |
docs/specs/2026-05-19-devagent-plugin-design.md :: **The `answered` line (#964).** `scripts/answer.sh` appends it once `Done:`
docs/specs/2026-05-19-devagent-plugin-design.md :: The answer command (#964) refuses to run in a marked session, with or
docs/specs/2026-05-19-devagent-plugin-design.md :: already holds it (#964's answer command holds it for the whole answer) calls
docs/specs/2026-05-19-devagent-plugin-design.md :: **The answer (#964).** `scripts/answer.sh` (the operator's
ALLOWED
  while IFS= read -r hit; do
    ok=0
    for a in "${allowed[@]}"; do
      [ "$hit" != "$a" ] || { ok=1; break; }
    done
    (( ok )) || stray+="$hit"$'\n'
  done < <(cd "$REPO" && grep -rF '#964' README.md docs skills commands | sed 's/:/ :: /')
  # Positive control: the sweep sees the lines that must stay.
  [ "${#allowed[@]}" -eq 10 ]
  [ "$(cd "$REPO" && grep -rF '#964' README.md docs skills commands | wc -l | tr -d ' ')" -eq 10 ]
  [ -z "$stray" ] || { printf 'not allow-listed:\n%s' "$stray" >&2; false; }
}
