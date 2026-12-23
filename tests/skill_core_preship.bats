#!/usr/bin/env bats
load 'lib/bats-helpers'

setup() {
  HARNESS="$BATS_TEST_DIRNAME/lib/skill-fixture-check.sh"
  SKILL="$BATS_TEST_DIRNAME/../skills/core-preship"
  FIXT="$BATS_TEST_DIRNAME/fixtures/issue-preship"
  # #458: the skill is now a fork prompt. Its procedure lives in the bound agent
  # and its main-session protocol in the command wrapper — each assertion below
  # names the file that OWNS the contract, so a contract deleted in the move
  # fails here rather than passing by relocation.
  AGENT="$BATS_TEST_DIRNAME/../agents/preship-verifier.md"
  CMD="$BATS_TEST_DIRNAME/../commands/preship.md"
}

@test "core-preship passes structural checks" {
  run bash "$HARNESS" "$SKILL" "$FIXT"
  [ "$status" -eq 0 ]
}

@test "core-preship is bound to the preship-verifier agent, which cannot write (#458)" {
  run grep -c '^context: fork$' "$SKILL/SKILL.md"
  [ "$output" -eq 1 ]
  run grep -c '^agent: devagent:preship-verifier$' "$SKILL/SKILL.md"
  [ "$output" -eq 1 ]
  # The isolation is the agent's, and it is a denial — not a declaration.
  grep -qE '^disallowedTools:.*\bWrite\b' "$AGENT"
  grep -qE '^disallowedTools:.*\bEdit\b' "$AGENT"
  grep -qE '^effort:[[:space:]]+\S' "$AGENT"
  # No model pin — a pinned agent model defeats the #291 inherit escape (rc 2);
  # the step default is wrapper-carried. See tests/agents.bats for the measurement.
  run grep -c '^model:' <(skill_frontmatter "$AGENT")
  [ "$output" -eq 0 ]
}

@test "the preship verifications live in the agent system prompt (#458)" {
  grep -qi 'acceptance criteria' "$AGENT"
  grep -qi 'findings applied' "$AGENT"
  grep -qi 'push preview' "$AGENT"
  grep -qi 'preship-evidence.sh' "$AGENT"
}

@test "preship fails to [!] via checklist-stuck with the correct signature (#149/#458)" {
  # No step-number argument — the script marks the CURRENT step. The failure
  # protocol binds the MAIN session, so #458 homes it in the wrapper.
  grep -q 'checklist-stuck.sh" "$ISSUE_DIR" "preship:' "$CMD"
  grep -q '/devagent:unstuck' "$CMD"
}

@test "preship zero-diff auto-skip is fail-safe (#149/#458)" {
  grep -q 'zero_diff_classify' "$CMD"
  grep -qi 'indeterminate' "$CMD"
}

@test "preship writes the checker's returned artifact verbatim (#458)" {
  # The checker cannot write files; a main session that rewrites the verdict it
  # dislikes would reinstate the #101/#102 class this step exists to catch.
  grep -qi 'verbatim' "$CMD"
}

@test "core-preship fixture exists" {
  [ -s "$FIXT/mr.md" ]
  [ -s "$FIXT/checklist.md" ]
}

@test "the preship spec-touch verification covers adds/renames/removals (#435/#458)" {
  # Lives with the procedure, in the agent system prompt.
  grep -qi 'spec-touch' "$AGENT"
  grep -qiE 'renam' "$AGENT"
  grep -qiE 'remov' "$AGENT"
  grep -qiE 'config key' "$AGENT"
  grep -qiE 'top-level director' "$AGENT"
}

# ---- #1122: the main-session preflight (between 2 and 2a) --------------------------
# commands/preship.md is a doc the main session EXECUTES (register Issue-461/583). Since
# review finding 1 every preflight call is scripts/preship-preflight.sh, whose behaviour
# tests/preship-preflight.bats runs; these tests pin the doc and its tie to the script.
# One assertion per line: in bats a failing non-final `A && B` conjunct fails nothing.

# _line_of <fixed text> - the first line number of CMD holding it (fails when absent).
_line_of() { local n; n="$(grep -nF -m1 -- "$1" "$CMD" | cut -d: -f1)"; [ -n "$n" ] || { echo "absent: $1" >&2; return 1; }; echo "$n"; }
# _preflight - the preflight section's text: from its title to step 2a.
_preflight() { awk '/^\*\*Preflight \(between 2 and 2a\)/{f=1} /^2a\. /{f=0} f' "$CMD"; }
PF='bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh"'

@test "preflight: every command in the section is a script call under the plugin grant (#1122 review)" {
  local t span n=0
  t="$(_preflight)"
  [ -n "$t" ]
  run grep -c '^[[:space:]]*```' <<<"$t"                               # no fenced shell to run
  [ "$output" -eq 0 ]
  run grep -c '<<' <<<"$t"                                             # no heredoc: multi-line, outside the grant (Issue-584)
  [ "$output" -eq 0 ]
  [[ "$t" == *'`$ISSUE_DIR/.preflight-reason` with the Write'* ]]      # the reason travels in a file
  while IFS= read -r span; do
    n=$((n + 1))
    [[ "$span" == 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/'* ]] || { echo "outside the grant: $span"; return 1; }
  done < <(grep -oE '`bash [^`]*`' <<<"$t" | tr -d '`')
  [ "$n" -ge 2 ]                                                       # the selector sees the calls
}

@test "preflight: each subcommand the section names is in the script's usage (#1122 review)" {
  local t sub usage
  t="$(_preflight)"
  usage="$(grep -m1 '^usage=' "$BATS_TEST_DIRNAME/../scripts/preship-preflight.sh")"
  for sub in evidence claims 'prior <L>' 'save <L>' 'log corrected <L>' 'log named-commit <L>' \
             'log left-as-written <L>' 'log unresolved <L>' 'log could-not-run' 'log preflight'; do
    [[ "$t" == *"… $sub"* || "$t" == *"preship-preflight.sh\" $sub "* ]] || { echo "doc lacks: $sub"; return 1; }
    [[ "$usage" == *"${sub%% *}"* ]] || { echo "usage lacks: $sub"; return 1; }
  done
}

@test "preflight: evidence check before the head pin, with --attestable-exit (#1122)" {
  local step2 ev pin
  step2="$(_line_of '2. Verify `mr.md` exists')"
  ev="$(_line_of "$PF evidence <project> <Issue-N>")"
  pin="$(_line_of 'preship-verified-head.sh" pin')"
  [ "$step2" -lt "$ev" ]
  [ "$ev" -lt "$pin" ]
  _preflight | grep -qF '**Preflight (between 2 and 2a)'
  _preflight | grep -qF -- '--attestable-exit'
  _preflight | grep -qi 'Zero-diff'                                    # the zero-diff decision comes first
}

@test "preflight: an evidence stop is pre-dispatch, with no preship.md (#1122)" {
  local t; t="$(_preflight)"
  [[ "$t" == *"before any dispatch"* ]]
  [[ "$t" == *"preship: evidence preflight:"* ]]
  [[ "$t" == *"no preship.md"* ]]
}

@test "preflight: an evidence stop moves an existing preship.md to analysis/<date>-<HHMMSS>-preship-superseded.md and logs it (#1122)" {
  _preflight | grep -qF 'analysis/<date>-<HHMMSS>-preship-superseded.md'
  # #1240: the mover is _supersede, shared with the supersede subcommand.
  grep -qF 'rel="analysis/$(date_tag)-$hms-preship-superseded.md"' "$BATS_TEST_DIRNAME/../scripts/preship-preflight.sh"
}

@test "preflight: no run-suite.sh or evidence-stamp.sh (#1122)" {
  local t; t="$(_preflight)"
  [[ "$t" == *'neither `run-suite.sh` nor `evidence-stamp.sh`'* ]]
  run grep -cE 'scripts/(run-suite|evidence-stamp)\.sh' <<<"$t"
  [ "$output" -eq 0 ]
}

@test "preflight: exit 4 continues, 9/10/11 quarantine (#1122)" {
  local t; t="$(_preflight)"
  [[ "$t" == *"0 or 4: continue"* ]]
  [[ "$t" == *"9, 10 or 11: the quarantine rule"* ]]
}

@test "preflight: order evidence, claims, head pin, dispatch (#1122)" {
  local ev cl pin dc
  ev="$(_line_of "$PF evidence <project> <Issue-N>")"
  cl="$(_line_of "$PF claims <project> <Issue-N>")"
  pin="$(_line_of 'preship-verified-head.sh" pin')"
  dc="$(_line_of '## Dispatch contract')"
  [ "$ev" -lt "$cl" ]
  [ "$cl" -lt "$pin" ]
  [ "$pin" -lt "$dc" ]
  _preflight | grep -qF '**evidence check, claims check, head pin, dispatch**'
}

@test "preflight: three correction rules, no Evidence-block edit (#1122)" {
  local t p; t="$(_preflight)"
  for p in 'prompt to look' 'correct the line' 'keep the value' 'name the commit' 'leave the line as written' \
           'Never edit the `## Evidence` block' '**name the commit** as `` at `<sha>` `` (the form the check reads)'; do
    [[ "$t" == *"$p"* ]] || { echo "missing: $p"; return 1; }
  done
}

@test "preflight: at most three runs; unresolved and could-not-run logged, verifier still dispatched (#1122)" {
  local t p; t="$(_preflight)"
  for p in 'at most three runs' 'unresolved' 'could not run' 'the verifier is still dispatched' 'dispatch anyway' \
           'Edit nothing after the last run'; do
    [[ "$t" == *"$p"* ]] || { echo "missing: $p"; return 1; }
  done
}

@test "preflight: each of the 7 log spellings present once (#1122)" {
  local s
  for s in "claims: mr.md:<L> corrected: '<old>' -> '<new>'" \
           "claims: mr.md:<L> named commit: '<old>' -> '<new>'" \
           "claims: mr.md:<L> left as written: '<text>' — <reason>" \
           "claims: mr.md:<L> unresolved after run <n>: '<text>'" \
           "claims: could not run (exit <rc>): <first stderr line>; verifier dispatched" \
           "preflight: moved preship.md to analysis/<date>-<HHMMSS>-preship-superseded.md" \
           "preflight: evidence exit <rc>; claims runs <n>, last exit <rc>; <the last claims summary line, or (none)>"; do
    [ "$(grep -cF -- "$s" "$CMD")" -eq 1 ] || { echo "not exactly once: $s"; return 1; }
  done
}

@test "preflight: a re-run looks up 'left as written' first (#1122)" {
  local t look act
  t="$(_preflight)"
  look="$(grep -nF 'Before acting on a report, run `… prior <L>`' <<<"$t" | cut -d: -f1)"
  act="$(grep -nF '**correct the line**' <<<"$t" | cut -d: -f1)"
  [ -n "$look" ]
  [ -n "$act" ]
  [ "$look" -le "$act" ]
  [[ "$t" == *"Do not revisit a line left as written"* ]]
}

@test "#1122 docs: the spec's step-17 row and section, FR-142 (in UC-3) and the CHANGELOG name the preflight" {
  local root="$BATS_TEST_DIRNAME/.." spec req
  spec="$root/docs/specs/2026-05-19-devagent-plugin-design.md"; req="$root/docs/requirements.md"
  grep -qE '^\| 17 \|.*main-session preflight \(#1122\): `preship-evidence.sh --attestable-exit` stops pre-dispatch; `claims-check.sh` reports stale `mr.md` claims for correction; never passes' "$spec"
  grep -qF 'claims-check.sh (#1122)' "$spec"                          # the tree
  grep -qF 'All three pytest-invoking scripts use it' "$spec"
  grep -qF 'stay with verification 3' "$spec"                          # the stated blind spot
  grep -qF -- '- FR-142: Before dispatching the preship verifier, devagent stops on evidence the verifier would fail and reports MR-body claims that differ from the branch' "$req"
  grep -E '^  \{needs: \[FR-1, ' "$req" | head -1 | grep -qF 'FR-142'
  # From [Unreleased] to the end: a release cut moves the entry under a dated section.
  local unrel; unrel="$(sed -n '/^## \[Unreleased\]/,$p' "$root/CHANGELOG.md")"
  [[ "$unrel" == *'scripts/claims-check.sh'* ]] && [[ "$unrel" == *'--attestable-exit'* ]] && [[ "$unrel" == *'(#1122)'* ]]
}

# ---- #1097: imPlan.md as a verifier input, and the post-ship stops ------------------
# Rule 1a (agents/preship-verifier.md) takes a test's name from issue.md, else imPlan.md.
# The verifier's inputs have two homes: <INPUTS> in the wrapper and the fork's own input
# list in core-preship. imPlan.md joins each only for a project with required checks, so
# every other project's dispatch is what it was.

# _flat <awk program> <file> - the lines the program selects, whitespace-normalised.
_flat() { awk "$1" "$2" | tr -s '[:space:]' ' '; }
RC_CALL='bash "${CLAUDE_PLUGIN_ROOT}/scripts/required-checks.sh" <project>'

@test "#1097 preship dispatch packages imPlan.md only for a project with required checks" {
  local inputs step s2 p pin b disp
  # the wrapper's step: one call, after the head pin and before the dispatch
  step="$(_flat '/^2b[.] /{f=1} /^3[.] /{f=0} f' "$CMD")"
  [ -n "$step" ] || { echo "no step 2b in $CMD" >&2; return 1; }
  pin="$(_line_of '2a. **Pin the head')"
  b="$(_line_of '2b. **Required checks')"
  disp="$(_line_of '3. **Dispatch**')"
  [ "$pin" -lt "$b" ]
  [ "$b" -lt "$disp" ]
  [[ "$step" == *"\`$RC_CALL\`"* ]] || { echo "step 2b lacks the call: $RC_CALL" >&2; return 1; }
  grep -qF 'usage: required-checks.sh <project>' "$BATS_TEST_DIRNAME/../scripts/required-checks.sh"   # the call's arity is the script's
  # a list that could not be read stops the wrapper; it is never an empty list (devagent Issue-713)
  for p in 'non-zero' 'STOP' 'before any dispatch' 'never "no required checks"' 'prints nothing'; do
    [[ "$step" == *"$p"* ]] || { echo "step 2b lacks: $p" >&2; return 1; }
  done
  # <INPUTS>: imPlan.md under that condition, and no other change to the list
  inputs="$(_flat '/^- [*][*]`<INPUTS>`[*][*]/{f=1; print; next} f && /^- [*][*]`</{exit} f' "$CMD")"
  [ -n "$inputs" ]
  [[ "$inputs" == *'the absolute paths of `issue.md`, `mr.md`, and the latest-dated review/redmr artifacts, plus the diff spec `<baseline_sha>..<SHA>`'* ]]
  [[ "$inputs" == *'Only when step 2b printed a required check'*'`imPlan.md`'* ]] || { echo "<INPUTS> does not name imPlan.md under the condition: $inputs" >&2; return 1; }
  [ "$(grep -c 'imPlan\.md' "$CMD")" -eq "$(awk '/^2b[.] /{f=1} /^3[.] /{f=0} f; /^- [*][*]`<INPUTS>`[*][*]/{g=1; print; next} g && /^- [*][*]`</{g=0} g' "$CMD" | grep -c 'imPlan\.md')" ]   # named nowhere unconditionally
  # the fork's list (core-preship step 2): the same condition, read off rule 1a's own first line
  s2="$(_flat '/^2[.] /{f=1} /^3[.] /{f=0} f' "$SKILL/SKILL.md")"
  [[ "$s2" == *'`<issue-dir>/issue.md`'*'`<issue-dir>/mr.md`'* ]]
  [[ "$s2" == *'Only when'*'`<issue-dir>/imPlan.md`'* ]] || { echo "core-preship step 2 does not name imPlan.md under a condition: $s2" >&2; return 1; }
  [[ "$s2" == *'`required checks: (none)`'* ]]
  [ "$(grep -c 'imPlan\.md' "$SKILL/SKILL.md")" -eq "$(awk '/^2[.] /{f=1} /^3[.] /{f=0} f' "$SKILL/SKILL.md" | grep -c 'imPlan\.md')" ]
  # and that line is the one the verifier's rule and the script both spell
  grep -qF '`required checks: (none)`' "$AGENT"
  grep -qF "printf 'required checks: (none)\n'" "$BATS_TEST_DIRNAME/../scripts/preship-deferred.sh"
}

@test "#1097 re-verifying after ship: a passing preship clears a required-check stop, never rule 20 or 21" {
  local t p mm vh
  mm="$BATS_TEST_DIRNAME/../scripts/mergemr.sh"; vh="$BATS_TEST_DIRNAME/../scripts/preship-verified-head.sh"
  t="$(_flat '/^## Re-verifying after ship$/{f=1; next} /^## /{f=0} f' "$CMD")"
  [ -n "$t" ]
  # rule 15's required-check stops, each by the text mergemr stops with
  for p in 'required check not successful on head' 'required check not reported on head' \
           'merges only when every required check is successful'; do
    [[ "$t" == *"$p"* ]] || { echo "the section lacks: $p" >&2; return 1; }
    grep -qF -- "$p" "$mm" || { echo "mergemr.sh does not stop with: $p" >&2; return 1; }
  done
  [[ "$t" == *'as it clears red CI'* ]]
  # the two operator-only stops, and each one's exit
  for p in 'rule 20' '`CI NOT CHECKED`' 'by hand' 'rule 21' '`<issue-dir>/.devagent-selfcert-ack`' 'never clears'; do
    [[ "$t" == *"$p"* ]] || { echo "the section lacks: $p" >&2; return 1; }
  done
  grep -qF '_stop 20 "CI NOT CHECKED: ' "$mm"
  grep -qF '_stop 21 "self-certifying diff' "$mm"
  # what `record` clears is the script's own list: rule 15 is in it, 20 and 21 are not
  grep -qF "clear_mergemr_stop preship '^(mergemr rule (10|11|14|15): |mergemr rule 17: head [0-9a-f]{7} was recorded by forward |preship: )'" "$vh"
}

# ---- #1240: the verdict record and the prior report -------------------------------
PVH='bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-verified-head.sh"'

@test "#1240 commands/preship.md runs supersede before dispatch, verdict after the lint and before record, and verdict --unknown after a double reject" {
  local pin sup disp lint v vu rec
  pin="$(_line_of "$PVH pin <project> <Issue-N>")"
  sup="$(_line_of "$PF supersede <project> <Issue-N> \"\$ISSUE_DIR\"")"
  disp="$(_line_of '3. **Dispatch**')"
  lint="$(_line_of 'after the rung-6 lint passes')"
  v="$(_line_of "$PVH verdict <project> <Issue-N>\`")"
  vu="$(_line_of "$PVH verdict <project> <Issue-N> --unknown")"
  rec="$(_line_of "$PVH record <project> <Issue-N>")"
  [ "$pin" -lt "$sup" ]
  [ "$sup" -lt "$disp" ]
  [ "$lint" -le "$v" ]
  [ "$v" -lt "$rec" ]
  [ "$vu" -lt "$rec" ]
  grep -qF 'double reject' <<<"$(sed -n "$((vu - 2)),$((vu + 1))p" "$CMD")"
  grep -qF 'preship: supersede failed (exit <rc>)' "$CMD"   # a refusal marks [!] and stops; no stderr typed into a command
  grep -qF 'verdict: exited <rc>; continuing' "$CMD"   # a failed verdict is logged, not a stop
}

@test "#1240 every preship-verified-head.sh verb the command names is in the script's usage line" {
  local usage verbs v n=0
  usage="$(grep -m1 'echo "usage: preship-verified-head.sh' "$BATS_TEST_DIRNAME/../scripts/preship-verified-head.sh")"
  [ -n "$usage" ]
  verbs="$(grep -oE 'preship-verified-head\.sh"? [a-z][a-z-]*' "$CMD" | awk '{print $NF}' | LC_ALL=C sort -u)"
  for v in $verbs; do
    n=$((n + 1))
    [[ "$usage" == *"|$v|"* || "$usage" == *"($v|"* || "$usage" == *"|$v)"* ]] || { echo "usage lacks: $v"; return 1; }
  done
  [ "$n" -ge 4 ]                                       # pin, verdict, record, forward
}

@test "#1240 the supersede call in commands/preship.md matches the script's usage grammar" {
  local usage call
  usage="$(grep -m1 '^usage=' "$BATS_TEST_DIRNAME/../scripts/preship-preflight.sh")"
  [[ "$usage" == *'| supersede"' ]]                    # last, and it takes no [args]
  call="$(grep -oE '`bash "\$\{CLAUDE_PLUGIN_ROOT\}/scripts/preship-preflight\.sh" supersede[^`]*`' "$CMD")"
  [ "$(wc -l <<<"$call")" -eq 1 ]
  [ "$call" = '`bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh" supersede <project> <Issue-N> "$ISSUE_DIR"`' ]
}

@test "#1240 the record's call lines are single-line script calls under the plugin grant" {
  local l n=0
  while IFS= read -r l; do
    n=$((n + 1))
    [[ "$l" == '`bash "${CLAUDE_PLUGIN_ROOT}/scripts/'* ]] || { echo "outside the grant: $l"; return 1; }
  done < <(grep -oE '`[^`]*(preship-preflight\.sh" supersede|preship-verified-head\.sh" verdict|"verdict: exited)[^`]*`' "$CMD")
  [ "$n" -eq 4 ]                                       # supersede, verdict, verdict --unknown, the log call
}

@test "#1240 commands/preship.md and the spec describe the evidence lines" {
  local spec="$BATS_TEST_DIRNAME/../docs/specs/2026-05-19-devagent-plugin-design.md"
  grep -qF 'tests: <path>::<name>' "$CMD"
  grep -qF 'fix files: <path>' "$CMD"
  grep -qF 'tests: <path>::<name>' "$spec"
  grep -qF 'fix files: <path>' "$spec"
  [[ "$(tr '\n' ' ' < "$spec" | tr -s ' ')" == *'a missing evidence line fails nothing'* ]]
}

# ---- #1241: delta mode ------------------------------------------------------------
@test "#1241 core-preship points at the agent's delta mode and names its inputs" {
  local item
  grep -qxF '## Delta mode' "$AGENT"                    # the section the pointer names is there
  # Item 5 of the fork prompt, from its number to the paragraph after the list.
  item="$(awk '/^5[.] /{f=1} f && /^Stamp the header/{exit} f' "$SKILL/SKILL.md" | tr -s '[:space:]' ' ')"
  [ -n "$item" ]
  # The three inputs the invoking session passes, then the pointer, in one sentence.
  [[ "$item" == *'When the invoking session passes `mode: delta` with the path of `.preship-delta` and the path of the bound report'*'follow your system prompt'*'`## Delta mode` (#1241).'* ]] || { echo "item 5 does not point at delta mode with its three inputs" >&2; return 1; }
  # A pointer: the rules stay in the agent, their single source.
  [ "$(grep -oF 'Delta mode' "$SKILL/SKILL.md" | wc -l)" -eq 1 ]
  [ "$(grep -cF 'carried from' "$SKILL/SKILL.md")" -eq 0 ]
  [ "$(grep -cF 'Batched carried tests' "$SKILL/SKILL.md")" -eq 0 ]
}

# The command's half (#1241 Task 6): step 2d decides the mode, <INPUTS> adds the three
# delta inputs, step 5b post-checks. The order is the operator's answer Q1 (intent.md):
# pin, supersede, mode, dispatch, write, lint, delta-check. What the two subcommands do
# is tests/preship-delta.bats and tests/preship-delta-check.bats; these legs pin the doc
# the main session executes, and its tie to the script.
_inputs_delta() { _flat '/^- [*][*]`<INPUTS>`[*][*]/{f=1; print; next} f && /^- [*][*]`</{exit} f' "$CMD"; }
_step2d() { _flat '/^2d[.] /{f=1} /^3[.] /{f=0} f' "$CMD"; }
_step5b() { _flat '/^5b[.] /{f=1} /^5a[.] /{f=0} f' "$CMD"; }
_step5a() { _flat '/^5a[.] /{f=1} /^## /{f=0} f' "$CMD"; }
# _has_all <what> <text> <phrase>... - every phrase is in the text; names the first that is not.
_has_all() {
  local what="$1" t="$2" p; shift 2
  for p in "$@"; do [[ "$t" == *"$p"* ]] || { echo "$what lacks: $p" >&2; return 1; }; done
}

@test "#1241 commands/preship.md runs mode after supersede and before dispatch, and delta-check after the lint and before verdict" {
  local c d disp w five b v mc dc s
  # The step headings by their numbers (not by 5b's wording), and 5a's verdict call.
  c="$(_line_of '2c. **')"
  d="$(_line_of '2d. **')"
  disp="$(_line_of '3. **Dispatch**')"
  w="$(_line_of '4. **Write the returned body')"
  five="$(_line_of '5. Validate (rung 6)')"
  b="$(_line_of '5b. **')"
  v="$(_line_of "$PVH verdict <project> <Issue-N>\`")"
  [ "$c" -lt "$d" ]
  [ "$d" -lt "$disp" ]
  [ "$disp" -lt "$w" ]
  [ "$w" -lt "$five" ]
  [ "$five" -lt "$b" ]
  [ "$b" -lt "$v" ]
  # Each is one step of its own, at column 0.
  for s in 2c 2d 5 5b 5a; do
    [ "$(grep -c "^${s}[.] " "$CMD")" -eq 1 ] || { echo "not one step heading: $s." >&2; return 1; }
  done
  # Each call sits inside its step.
  mc="$(_line_of "$PF mode <project> <Issue-N>")"
  dc="$(_line_of "$PF delta-check <project> <Issue-N>")"
  [ "$d" -lt "$mc" ]
  [ "$mc" -lt "$disp" ]
  [ "$b" -lt "$dc" ]
  [ "$dc" -lt "$v" ]
  # Step 5 names the order, and 5a's sentence waits for 5b on both paths.
  s="$(_flat '/^5[.] /{f=1} /^5b[.] /{f=0} f' "$CMD")"
  _has_all 'step 5' "$s" '5. Validate (rung 6), post-check a delta dispatch (5b), record the verdict (5a), then enforce the failure protocol.'
  _has_all 'step 5a' "$(_step5a)" 'dispatched, after the rung-6 lint passes; inline, right after step 4; after a delta dispatch, on both paths, only once 5b exits 0:'
}

@test "#1241 the mode and delta-check calls are single-line script calls under the grant and match the usage grammar" {
  local script="$BATS_TEST_DIRNAME/../scripts/preship-preflight.sh" usage sub call
  usage="$(grep -m1 '^usage=' "$script")"
  [[ "$usage" == *'| reports | mode | delta-check | supersede"' ]]   # bare words: neither takes [args]
  # The grant both calls run under is the command's own.
  grep -qF 'allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)' "$CMD"
  for sub in mode delta-check; do
    grep -qF "_usage \"$sub takes no arguments\"" "$script"
    # grep -o cannot cross a newline: a match is one whole backticked span on one line.
    call="$(grep -oE '`[^`]*preship-preflight\.sh" '"$sub"'( [^`]*)?`' "$CMD" || true)"
    [ -n "$call" ] || { echo "no single-line $sub call in $CMD" >&2; return 1; }
    [ "$(wc -l <<<"$call")" -eq 1 ] || { echo "not one $sub call: $call" >&2; return 1; }
    [ "$call" = "\`$PF $sub <project> <Issue-N> \"\$ISSUE_DIR\"\`" ] || { echo "the $sub call is not the usage's: $call" >&2; return 1; }
    [[ "$call" == '`bash "${CLAUDE_PLUGIN_ROOT}/scripts/'* ]] || { echo "outside the grant: $call" >&2; return 1; }
    # no second spelling of it, and no shorthand
    [ "$(grep -oF "preship-preflight.sh\" $sub" "$CMD" | wc -l)" -eq 1 ] || { echo "$sub is called more than once" >&2; return 1; }
    [ "$(grep -cF "… $sub" "$CMD")" -eq 0 ] || { echo "$sub is called by shorthand" >&2; return 1; }
  done
  # What mode prints is what step 2d reads, and every exit of it is mapped.
  _has_all 'step 2d' "$(_step2d)" 'as its own Bash call' '`delta`, then `report <path>`' 'the dispatch is a delta one' \
    '`full <reason>`, or any non-zero exit but 9, 10 or 11 (the quarantine rule): dispatch in full, with no delta input.'
  grep -qF "printf 'delta\nreport %s\n'" "$script"
  grep -qF "printf 'full %s\n'" "$script"
}

@test "#1241 a delta-check exit 3 dispatches in full once; any other non-zero exit stops [!]" {
  local script="$BATS_TEST_DIRNAME/../scripts/preship-preflight.sh" t branch
  t="$(_step5b)"
  [ -n "$t" ] || { echo "no step 5b in $CMD" >&2; return 1; }
  # when it runs: a delta dispatch only, after the lint, before 5a, dispatched or inline
  _has_all 'step 5b' "$t" "only after a delta dispatch, on both paths: after step 5's lint (an inline run has none) and before 5a, as its own Bash call:"
  # accept; the one fall-back; the hard stop: in that order
  [[ "$t" == *'Exit 0: go on to 5a.'*'Exit 3:'*'Any other exit but 9, 10 or 11 (the quarantine rule):'* ]] || { echo "step 5b does not map exit 0, exit 3 and any other exit, in that order: $t" >&2; return 1; }
  _has_all 'step 5b' "$t" \
    'Exit 3: the artifact is archived and the fall-back is logged; dispatch once more in full (no `mode:` line, no delta inputs), then steps 4, 5 and 5a as for any run, with the normal lint retry (at most four dispatches per run).' \
    "A first lint reject of a delta dispatch re-dispatches in delta mode; a second is 5a's double reject." \
    "Any other exit but 9, 10 or 11 (the quarantine rule): run 5a's \`--unknown\` call, mark the step \`[!]\` (\`preship: delta-check failed (exit <rc>)\`) and STOP"
  # after the hard stop nothing adopts the artifact: exit 1 leaves a refused one at preship.md
  [[ "${t##*Any other exit but}" == *'never the plain `verdict` call, never `record`'* ]] || { echo "step 5b's hard stop does not rule out verdict and record: $t" >&2; return 1; }
  # the fall-back is not a loop: one refusal exit in the script, and 5b runs after a delta dispatch only
  branch="$(awk '/^if \[ "\$sub" = delta-check \]; then$/{f=1} f; f && /^fi$/{exit}' "$script")"
  [ "$(grep -c '^  exit 3$' <<<"$branch")" -eq 1 ]
  grep -qF "printf 'delta-check: refused: %s\n'" <<<"$branch"
  # the [!] reason has one home
  [ "$(grep -cF 'preship: delta-check failed (exit <rc>)' "$CMD")" -eq 1 ]
}

@test "#1241 the three delta log spellings are each present once" {
  local script="$BATS_TEST_DIRNAME/../scripts/preship-preflight.sh" s block
  block="$(awk '/^## Logging$/{f=1; next} /^## /{f=0} f' "$CMD")"
  [ -n "$block" ]
  for s in 'mode <delta|full> (<reason>)' \
           'mode full (delta-check: <reason>)' \
           'delta carried <c>/<n> criteria, <f>/<m> findings'; do
    [ "$(grep -cF -- "$s" "$CMD")" -eq 1 ] || { echo "not exactly once: $s" >&2; return 1; }
    [ "$(grep -cxF -- "$s" <<<"$block")" -eq 1 ] || { echo "not a line of the Logging block: $s" >&2; return 1; }
  done
  _has_all 'Logging' "$(tr -s '[:space:]' ' ' <<<"$block")" "A run's last \`mode\` line names the mode that produced its verdict. After a 5b hard stop the \`verdict unknown\` line still says the lint rejected the report; the STUCK line has the true reason."
  # each is the script's own spelling
  grep -qF '_log "mode delta ($PRESHIP_DELTA_SUMMARY)"' "$script"
  grep -qF '_log "mode full ($PRESHIP_DELTA_REASON)"' "$script"
  grep -qF '_log "mode full (delta-check: $PRESHIP_DELTA_CHECK_LINE)"' "$script"
  grep -qF 'b"delta carried %d/%d criteria, %d/%d findings\n"' "$BATS_TEST_DIRNAME/../scripts/lib/preship-delta-check.py"
}

@test "#1241 the command resolves the tier by one step-model.sh call, whatever the mode" {
  # One call site: neither a delta dispatch nor its full fall-back resolves a second time.
  [ "$(grep -oF 'step-model.sh' "$CMD" | wc -l)" -eq 1 ]
  grep -qF '`bash "${CLAUDE_PLUGIN_ROOT}/scripts/step-model.sh" <project> 17 "$ISSUE_DIR"`' "$CMD"
  _has_all '<INPUTS>' "$(_inputs_delta)" "This command resolves the tier once per run, whatever the mode; 5b's full fall-back reuses it."
}

@test "#1241 the dispatch contract names the delta inputs as paths" {
  local doc="$BATS_TEST_DIRNAME/../docs/checking-dispatch-contract.md" r3 inputs
  r3="$(_flat '/^3[.] [*][*]Package inputs as paths/{f=1} /^4[.] /{f=0} f' "$doc")"
  [ -n "$r3" ] || { echo "no rung 3 in $doc" >&2; return 1; }
  _has_all 'rung 3' "$r3" 'A delta preship (a project with `[project.<name>.preship] delta = true`) names `.preship-delta` and the bound report as paths and pastes neither.'
  [ "$(grep -oF '.preship-delta' "$doc" | wc -l)" -eq 1 ]             # one sentence, and rung 3 holds it
  # The wrapper's <INPUTS> delta supplies the three, only for a delta dispatch, on every dispatch shape.
  inputs="$(_inputs_delta)"
  _has_all '<INPUTS>' "$inputs" \
    'Only when step 2d printed `delta` (#1241), also the line `mode: delta`, the absolute path of `<issue-dir>/.preship-delta`, and the absolute path of the bound report' \
    "(the last passing run's report: 2d's \`report\` line, under the issue dir)" \
    "on the rc-2 path the same three go in the skill's args, and an inline run reads the same three."
  [ "$(grep -oF 'mode: delta' "$CMD" | wc -l)" -eq 1 ]                 # named under that condition only
  # They are the three the agent and the fork prompt wait for, under the names used there.
  grep -qF 'Only when your dispatch prompt says `mode: delta`' "$AGENT"
  grep -qF '`[project.<name>.preship] delta = true`' "$AGENT"
  _has_all 'core-preship' "$(tr -s '[:space:]' ' ' < "$SKILL/SKILL.md")" \
    "passes \`mode: delta\` with the path of \`.preship-delta\` and the path of the bound report (the last passing run's report)"
}

@test "#1241 re-verifying after ship: the re-run is a delta run when mode says so, and the recipes before it do not change" {
  local t
  t="$(_flat '/^## Re-verifying after ship$/{f=1; next} /^## /{f=0} f' "$CMD")"
  [ -n "$t" ]
  _has_all 'Re-verifying after ship' "$t" \
    "With \`[project.<name>.preship] delta = true\` (#1241), that preship is a delta run when step 2d's \`mode\` says so; the recipes before it (\`run-suite.sh\`, \`evidence-stamp.sh\`, \`rebaseline.sh\`, push) do not change." \
    're-run `scripts/run-suite.sh` and `scripts/evidence-stamp.sh` (`commands/review.md` 6a), push, then preship.' \
    'run `scripts/rebaseline.sh` first, then the same pair, push, then preship.'
}

# ---- #1241 Task 7: the spec, the config docs and the changelog ----------------------
# Each doc that describes delta mode names its one config key in one spelling, and the
# spec's claims are tied to the scripts that own them: the reasons to the decider's
# spellings, the change list's flags to the decider's call, the log lines to the
# command's Logging block. The two files an operator copies from carry the table
# commented out: the key ships off.
SPEC1241="$BATS_TEST_DIRNAME/../docs/specs/2026-05-19-devagent-plugin-design.md"
# _para_with <file> <literal> - the blank-line-delimited block of <file> that holds
# <literal>, every '#' dropped and whitespace-normalised: a commented TOML table as prose.
_para_with() { awk -v RS= -v want="$2" 'index($0, want)' "$1" | tr '#' ' ' | tr -s '[:space:]' ' '; }
# _table_after <file> <header> - the table header that follows <header> in <file>, as
# written at the start of its line, commented out or not.
_table_after() { grep -oE '^(# )?\[[^]]+\]' "$1" | grep -A1 -xF -- "$2" | sed -n 2p; }

@test "#1241 docs: the spec, commands/preship.md, the agent, the dispatch contract, configuration.md and the skeleton each name [project.<name>.preship] and delta" {
  local root="$BATS_TEST_DIRNAME/.." cfg skel f mf ps nx para b
  cfg="$root/docs/configuration.md"; skel="$root/templates/config.toml.skel"
  # The four that describe the mode name the key in its one spelling.
  for f in "$SPEC1241" "$CMD" "$AGENT" "$root/docs/checking-dispatch-contract.md"; do
    grep -qF '[project.<name>.preship] delta' "$f" || { echo "${f##*/} does not name [project.<name>.preship] delta" >&2; return 1; }
  done

  # The spec's config paragraph sits between merge_forward's and capacity's.
  mf="$(grep -n -m1 -F '`[project.<name>.merge_forward]` (#1125) is per project' "$SPEC1241" | cut -d: -f1)"
  ps="$(grep -n -m1 -F '`[project.<name>.preship] delta` (#1241) is ' "$SPEC1241" | cut -d: -f1)"
  nx="$(grep -n -m1 -F '`[capacity]` and `[project.<name>.capacity]` (#743)' "$SPEC1241" | cut -d: -f1)"
  [ -n "$mf" ] && [ -n "$ps" ] && [ -n "$nx" ] || { echo "the spec lacks a config paragraph: merge_forward '$mf', preship '$ps', capacity '$nx'" >&2; return 1; }
  [ "$mf" -lt "$ps" ] && [ "$ps" -lt "$nx" ] || { echo "the preship paragraph (line $ps) is not between merge_forward's ($mf) and capacity's ($nx)" >&2; return 1; }
  # It gives the type, the default, the missing [defaults] layer, what any other value
  # does in mode and in doctor, and where the key meets merge_forward.
  para="$(_flat "NR >= $ps && /^\$/ {exit} NR >= $ps" "$SPEC1241")"
  _has_all "the spec's config paragraph" "$para" \
    'is a TOML boolean, default `false`, per project with no `[defaults]` layer' \
    '`full preship.delta is not a boolean`' \
    '`FAIL project.<name>.preship.delta`' \
    'after `forward` records a head (`verified_by = forward`), the next preship is a full run'
  # The reason it quotes is the decider's own spelling. Doctor's FAIL row is pinned where
  # doctor runs under its harness: tests/preship-delta-config.bats.
  grep -qF '_preship_delta_full "preship.delta is not a boolean"' "$root/scripts/lib/preship-delta.sh"

  # The layout tree names the two lib files, each under the first and the last of
  # #1241's slices that wrote it, and both are files.
  for f in preship-delta.sh preship-delta-check.py; do
    [ -f "$root/scripts/lib/$f" ]
    grep -F "#   $f " "$SPEC1241" | grep -F '#1322 ' | grep -qF '#1324 ' || { echo "the spec's layout tree does not name $f under #1322 and #1324" >&2; return 1; }
  done

  # configuration.md and the skeleton: the table beside merge_forward's, commented out,
  # its sample an unquoted TOML boolean, and neither file turns the key on.
  [ "$(_table_after "$cfg" '[project.myproj.merge_forward]')" = '# [project.myproj.preship]' ] || { echo "configuration.md: [project.myproj.preship] does not follow merge_forward's table" >&2; return 1; }
  [ "$(_table_after "$skel" '# [project.{{PROJECT}}.merge_forward]')" = '# [project.{{PROJECT}}.preship]' ] || { echo "the skeleton: [project.{{PROJECT}}.preship] does not follow merge_forward's table" >&2; return 1; }
  grep -A1 -F '# [project.myproj.preship]' "$cfg" | sed -n 2p | grep -qE '^# delta = true( |$)'
  grep -A1 -xF '# [project.{{PROJECT}}.preship]' "$skel" | sed -n 2p | grep -qE '^# delta = true( |$)'
  for f in "$cfg" "$skel"; do
    [ "$(grep -cE '^[[:space:]]*delta[[:space:]]*=' "$f")" -eq 0 ] || { echo "${f##*/} sets delta in a live line" >&2; return 1; }
    [ "$(grep -cE '^[[:space:]]*\[project\.[^]]*\.preship\]' "$f")" -eq 0 ] || { echo "${f##*/} has a live preship table" >&2; return 1; }
  done
  # Each says what the key does, its default and form, and how it meets merge_forward.
  b="$(_para_with "$cfg" '[project.myproj.preship]')"
  _has_all 'configuration.md' "$b" 'delta = true' 'by its delta from verified_head' \
    'Absent or false: every preship is a full run' 'no [defaults] layer' \
    'after `forward` records a head, the next preship is a full run'
  b="$(_para_with "$skel" '[project.{{PROJECT}}.preship]')"
  _has_all 'the skeleton' "$b" 'delta = true' 'by its delta from verified_head' \
    'Absent or false: every preship is a full run' 'no [defaults] layer' \
    'after `forward` records a head, the next preship is a full run'
}

@test "#1241 docs: FR-38 and the workflow row name the delta re-verification" {
  local root="$BATS_TEST_DIRNAME/.." req row
  [ "$(grep -c '^- FR-38: ' "$root/docs/requirements.md")" -eq 1 ]
  req="$(_flat '/^- FR-38: /{f=1} f{print} f && /[}]$/{exit}' "$root/docs/requirements.md")"
  _has_all 'FR-38' "$req" \
    'A project may also opt in to re-verifying a head that moved after a pass by its delta from the verified head' \
    'a script refuses a carry it cannot confirm, after which the check runs in full.' \
    'A pass records the verified head; a failure marks the step stuck.' \
    'A project may opt in to re-recording the head without a fresh check after a merge-forward' \
    'Each run records its verdict with the head, baseline, tree state, inputs, model and report it read, and keeps the earlier report.' \
    '{refines: SR-15}'
  row="$(grep -E '^\| 17 \| `preship` \| Verify \| ' "$root/docs-site/workflow.md")"
  [ "$(printf '%s\n' "$row" | grep -c .)" -eq 1 ]
  _has_all 'workflow row 17' "$row" \
    'each run records its verdict with the head it read and keeps the earlier report' \
    'a project that opts in re-verifies a head that moved after a pass by its delta' \
    'a script refuses a carry it cannot confirm'
  # The site page shows no issue number, and the row keeps its five cells.
  [[ "$row" != *'#'[0-9]* ]] || { echo "workflow row 17 shows an issue number" >&2; return 1; }
  [ "$(printf '%s\n' "$row" | awk -F'|' '{print NF - 2}')" -eq 5 ]
}

@test "#1241 docs: the spec's preflight paragraph names mode and delta-check" {
  local root="$BATS_TEST_DIRNAME/.." lib pre delta row subs sub n=0 r p1 p2 p3
  lib="$root/scripts/lib/preship-delta.sh"
  pre="$(_flat '/^Before the verifier is dispatched, `\/devagent:preship` runs a main-session preflight/{f=1} f && /^$/{exit} f' "$SPEC1241")"
  [ -n "$pre" ] || { echo "no preflight paragraph in the spec" >&2; return 1; }
  _has_all "the spec's preflight paragraph" "$pre" '#1323 adds `mode` and #1324 `delta-check`'
  # Its list is the script's: every subcommand of the usage line is named there.
  subs="$(sed -n 's/^usage="usage: .* is \(.*\)"$/\1/p' "$root/scripts/preship-preflight.sh" | awk -F' [|] ' '{for (i = 1; i <= NF; i++) print $i}')"
  while IFS= read -r sub; do
    sub="${sub%% *}"; n=$((n + 1))
    [[ "$pre" == *"\`$sub\`"* ]] || { echo "the spec's preflight paragraph lacks the subcommand $sub" >&2; return 1; }
  done <<< "$subs"
  [ "$n" -eq 9 ] || { echo "read $n subcommands from the usage line, want 9" >&2; return 1; }

  # The delta paragraphs follow it, before the next topic.
  p1="$(grep -n -m1 -F 'Before the verifier is dispatched, `/devagent:preship` runs a main-session preflight' "$SPEC1241" | cut -d: -f1)"
  p2="$(grep -n -m1 '^[*][*]Delta mode (#1241)[.][*][*] ' "$SPEC1241" | cut -d: -f1)"
  p3="$(grep -n -m1 '^Interpreter resolution is single-sourced' "$SPEC1241" | cut -d: -f1)"
  [ -n "$p1" ] && [ -n "$p2" ] && [ -n "$p3" ] && [ "$p1" -lt "$p2" ] && [ "$p2" -lt "$p3" ] || { echo "no Delta mode paragraph between the preflight paragraph and the next topic (lines '$p1' '$p2' '$p3')" >&2; return 1; }
  # Its paragraphs, down to the next topic: the two subcommands, the conditions' home, the
  # two diffs, the carry list, the file and the fall-back.
  delta="$(_flat "NR >= $p2 && NR < $p3" "$SPEC1241")"
  _has_all "the spec's Delta mode text" "$delta" \
    '`[project.<name>.preship] delta = true`' \
    '`preship-preflight.sh mode` decides' \
    "The script's header names \`scripts/lib/preship-delta.sh\` as the one home of the conditions and of each reason's spelling." \
    '`git diff <base> <pin>`' \
    '`git diff --name-only -z --no-renames --ignore-submodules=none <from> <pin>`' \
    'The carry list is ' '`full nothing to carry`' \
    '`<issue-dir>/.preship-delta`' \
    '`preship-preflight.sh delta-check` is the post-check' \
    'Exit 3 is the fall-back' \
    '`analysis/rejected/<date>-preship-delta-refused<N>.md`' \
    'the verifier is dispatched once more in full'
  # What it quotes is what the scripts spell: the header's pointer, the change list's
  # flags, each reason, and the log lines of the command's Logging block.
  [[ "$(sed 's/^#//' "$root/scripts/preship-preflight.sh" | tr -s ' \n' ' ')" == *'scripts/lib/preship-delta.sh, which also holds the conditions and the reasons'* ]]
  grep -qF 'diff --name-only -z --no-renames --ignore-submodules=none' "$lib"
  for r in 'nothing to carry' 'no usable tree' 'cannot write .preship-delta' 'verified_by is forward'; do
    [[ "$delta" == *"$r"* ]] || { echo "the spec's Delta mode text lacks the reason: $r" >&2; return 1; }
    grep -qE "(_preship_delta_full |_PRESHIP_DELTA_WHY=)\"${r% forward}" "$lib" || { echo "the decider has no reason: $r" >&2; return 1; }
  done
  for r in 'mode full (delta-check: <reason>)' 'delta carried <c>/<n> criteria, <f>/<m> findings'; do
    [[ "$delta" == *"\`$r\`"* ]] || { echo "the spec's Delta mode text lacks the log line: $r" >&2; return 1; }
    grep -qxF "$r" "$CMD" || { echo "commands/preship.md's Logging block lacks: $r" >&2; return 1; }
  done

  # Step 17's row carries the clause.
  row="$(grep -E '^\| 17 \| `/devagent:preship` \|' "$SPEC1241")"
  [ "$(printf '%s\n' "$row" | grep -c .)" -eq 1 ]
  _has_all "the spec's step-17 row" "$row" \
    '#1241: with `[project.<name>.preship] delta = true`, `preship-preflight.sh mode` decides' \
    'by its delta from `verified_head`' \
    '`preship-preflight.sh delta-check`' \
    'the verifier is dispatched once more in full'
}

@test "#1062 the command, the script header and the spec say record checks preship.md" {
  local root="$BATS_TEST_DIRNAME/.." cmd head spec req row
  cmd="$(_flat '/^- All PASS /{f=1; print; next} f && /^(- |## |$)/{exit} f' "$CMD")"
  head="$(sed 's/^# //' "$root/scripts/preship-verified-head.sh" | tr -s '[:space:]' ' ')"
  head="${head#* record (after }"; head="${head%% forward (#1125;*}"
  spec="$(_flat '/^Per-issue context [(]#98, #240[)]/{f=1} f && /^$/{exit} f' "$root/docs/specs/2026-05-19-devagent-plugin-design.md")"
  _has_all 'the All PASS bullet' "$cmd" 'verdict and age' 'unchanged since pin' 'delta-check'
  _has_all 'the record header entry' "$head" 'verdict and age' 'unchanged since pin' 'delta-check'
  _has_all 'the spec paragraph' "$spec" 'verdict and age' 'unchanged since pin' '`preship_pin_report`'
  req="$(_flat '/^- FR-38: /{f=1} f{print} f && /[}]$/{exit}' "$root/docs/requirements.md")"
  _has_all 'FR-38' "$req" "The head is recorded only when that run's own report exists and passes."
  row="$(grep -E '^\| 17 \| `preship` \| Verify \| ' "$root/docs-site/workflow.md")"
  _has_all 'workflow row 17' "$row" "records the head only when that run's own report passes"
}
