#!/usr/bin/env bats
# #458: the dedicated checker agents for steps 16 (redmr) and 17 (preship).
# #527: + the step-5 (improve) agent — same structural pins, third row.
#
# These agents are the STRUCTURAL half of fresh-context checking: the isolation
# is enforced by the harness (tool denial + pinned model + system prompt) rather
# than depending on the model choosing to spawn a generic subagent correctly.
# The named failure mode is silently-ignored frontmatter — `claude plugin
# validate --strict` never opens these files (verified 2.1.211), so these
# canaries plus the live smoke test are the only gates. Field spellings are
# probe-verified: agents take `disallowedTools` (camelCase); the hyphenated
# `disallowed-tools` is the SKILL.md spelling and is silently ignored here.
# The Write/Edit denial is tool-level isolation, not a filesystem sandbox —
# that residual is adjudicated ACCEPTED in #529; each agent header carries
# the caveat (swept by the #529 test below).
# #1220: the agents also carry a `tools:` allowlist. The deny line is kept so a
# harness that ignores `tools:` still denies Write/Edit. The form was probed on
# Linux and Windows at #1220; the `disallowed-tools-enforced` rung baseline in
# evals/smoke/smoke.json records that evidence per host.
# #1222: + the step-15 reviewer (branch-reviewer), dispatched by commands/review.md's
# subagent_type binding; it pins neither model nor effort.
# #1221: agents/plan-drafter.md is the step-2 planner the draft dispatch
# contract binds, and a WRITING agent. It is kept out of the checker loops on
# purpose: each of those names its three files. It is also outside the #529
# sweep, which selects its files by the string `disallowedTools`.
# #1241: + the verifier's delta-mode rules (the last section): its two rendered
# examples go through the parser, the lint, `list` and `delta-check` as written.

load 'lib/bats-helpers'
load 'helpers/common'
load 'helpers/preship-delta-check'   # #1241: pdc_run, for the rendered delta example
load 'lib/rounds-docs'               # #1241: _flat and _in
bats_require_minimum_version 1.5.0

REPO="${BATS_TEST_DIRNAME}/.."
PRESHIP="$REPO/agents/preship-verifier.md"
REDTEAM="$REPO/agents/redteam-reviewer.md"
IMPROVE="$REPO/agents/plan-improver.md"
REVIEWER="$REPO/agents/branch-reviewer.md"
TOOLS_LINE='tools: Bash, Read, Grep, Glob, ToolSearch, SubagentHandback, Monitor, TaskStop, WebFetch'   # #1220: change only with a new two-host probe, recorded in the rung baseline
# \bEdit\b cannot match inside NotebookEdit: no word boundary between k and E.
# Keep in step with WRITE in tests/helpers/smoke_rung_record.py.
WRITE_TOOL_ERE='^tools:.*\b(Write|Edit|NotebookEdit)\b'
DRAFTER="$REPO/agents/plan-drafter.md"
MATCHER="$REPO/agents/pothole-matcher.md"
DRAFT_CONTRACT="$REPO/docs/draft-dispatch-contract.md"
# #1221: one predicate for the self-check and the real check (register Issue-585).
DRAFTER_BANNED_ERE='^tools:.*\bNotebookEdit\b'   # #1358: Agent is allowed, for the pothole matcher

# Read each frontmatter ONCE per test rather than re-awking per assertion.
setup() {
    FM_PRESHIP="$(skill_frontmatter "$PRESHIP")"
    FM_REDTEAM="$(skill_frontmatter "$REDTEAM")"
    FM_IMPROVE="$(skill_frontmatter "$IMPROVE")"
    FM_REVIEWER="$(skill_frontmatter "$REVIEWER")"
}
# Only a test that built a project fixture (devagent_test_setup) has one to remove.
teardown() { [ -z "${DEVAGENT_TMP:-}" ] || devagent_test_teardown; }

@test "the checker agents and the step-15 reviewer exist at the plugin's auto-discovered agents/ root (#458/#527/#1222)" {
  # agents/ is scanned by default; plugin.json must NOT gain an "agents" key —
  # that REPLACES the default scan rather than adding to it.
  [ -s "$PRESHIP" ]
  [ -s "$REDTEAM" ]
  [ -s "$IMPROVE" ]
  [ -s "$REVIEWER" ]
  run grep -c '"agents"' "$REPO/.claude-plugin/plugin.json"
  [ "$output" -eq 0 ]
}

@test "agent identity comes from name: frontmatter and matches its binding (#458/#527)" {
  run grep -c '^name: preship-verifier$' <<<"$FM_PRESHIP"
  [ "$output" -eq 1 ]
  run grep -c '^name: redteam-reviewer$' <<<"$FM_REDTEAM"
  [ "$output" -eq 1 ]
  run grep -c '^name: plan-improver$' <<<"$FM_IMPROVE"
  [ "$output" -eq 1 ]
  # #1222: review.md binds the reviewer by subagent_type (the #1222 binding test).
  run grep -c '^name: branch-reviewer$' <<<"$FM_REVIEWER"
  [ "$output" -eq 1 ]
  # The skills bind these exact names; a typo'd agent: silently falls back to
  # general-purpose (no system prompt, no tool denial, no isolation).
  run grep -c '^agent: devagent:preship-verifier$' "$REPO/skills/core-preship/SKILL.md"
  [ "$output" -eq 1 ]
  run grep -c '^agent: devagent:redteam-reviewer$' "$REPO/skills/core-redmr/SKILL.md"
  [ "$output" -eq 1 ]
  run grep -c '^agent: devagent:plan-improver$' "$REPO/skills/core-improve/SKILL.md"
  [ "$output" -eq 1 ]
}

@test "all checker agents deny Write/Edit with the camelCase agent spelling (#458/#527)" {
  local fm
  for fm in "$FM_PRESHIP" "$FM_REDTEAM" "$FM_IMPROVE" "$FM_REVIEWER"; do
    run grep -c '^disallowedTools:' <<<"$fm"
    [ "$output" -eq 1 ] || { echo "no disallowedTools in: $fm" >&2; false; }
    grep -qE '^disallowedTools:.*\bWrite\b' <<<"$fm"
    grep -qE '^disallowedTools:.*\bEdit\b' <<<"$fm"
    # The hyphenated skill spelling here would be silently ignored — the exact
    # failure mode this issue exists to close.
    run grep -c '^disallowed-tools:' <<<"$fm"
    [ "$output" -eq 0 ] || { echo "uses the SKILL spelling (silently ignored on agents)" >&2; false; }
  done
}

@test "#1220 every checker agent carries the probe-verified tools: allowlist beside its deny line" {
  local fm want
  for fm in "$FM_PRESHIP" "$FM_REDTEAM" "$FM_IMPROVE" "$FM_REVIEWER"; do
    run grep -c '^tools:' <<<"$fm"
    [ "$output" -eq 1 ] || { echo "want exactly one tools: line in: $fm" >&2; false; }
    # #1358: the improver starts the pothole matcher; matcher-only-guard.sh
    # refuses it every other agent.
    want="$TOOLS_LINE"
    if [ "$fm" = "$FM_IMPROVE" ]; then want="$TOOLS_LINE, Agent"; fi
    [ "$(grep '^tools:' <<<"$fm")" = "$want" ] || { echo "tools: line drifted from the probe-verified form in: $fm" >&2; false; }
    # A skill spelling is silently ignored on an agent, and allowed-tools would
    # also enrol the file as a #531 carrier.
    run grep -cE '^(allowed-tools|allowedTools|allowed_tools):' <<<"$fm"
    [ "$output" -eq 0 ] || { echo "skill-style allowlist spelling in: $fm" >&2; false; }
  done
}

@test "#1358 only the improver and the planner have the Agent tool" {
  local f n=0 have=''
  for f in "$REPO"/agents/*.md; do
    n=$((n + 1))
    if skill_frontmatter "$f" | grep -qE '^tools:.*\bAgent\b'; then have+="$(basename "$f" .md) "; fi
  done
  [ "$n" -eq 6 ] || { echo "agents: $n" >&2; false; }
  [ "$have" = 'plan-drafter plan-improver ' ] || { echo "with Agent: $have" >&2; false; }
}

@test "#1220 the allowlist names no write tool and keeps Bash and Read (#529)" {
  # Self-check: the predicate catches a write tool, including NotebookEdit.
  grep -qE "$WRITE_TOOL_ERE" <<<'tools: Bash, Edit'
  grep -qE "$WRITE_TOOL_ERE" <<<"$TOOLS_LINE, NotebookEdit"
  run grep -E "$WRITE_TOOL_ERE" <<<"$TOOLS_LINE"
  [ "$status" -eq 1 ]
  # Belt-and-braces over the equality pin: these legs guard the constant
  # itself, and keep the #529 caveat ("you keep Bash") true.
  local fm
  for fm in "$FM_PRESHIP" "$FM_REDTEAM" "$FM_IMPROVE" "$FM_REVIEWER"; do
    grep -qE '^tools:.*\bBash\b' <<<"$fm" || { echo "no Bash in tools: of: $fm" >&2; false; }
    grep -qE '^tools:.*\bRead\b' <<<"$fm" || { echo "no Read in tools: of: $fm" >&2; false; }
  done
}

@test "checker agents pin effort but MUST NOT pin model (#458 redmr BLOCKING)" {
  # Measured at 2.1.211: the Agent tool's model param is a closed enum
  # (sonnet|opus|haiku|fable) with NO inherit value, and omitting the param
  # resolves to "the agent definition's model, or inherits from the parent".
  # So a frontmatter model pin makes the #291 'inherit' escape (rc 2)
  # unreachable — the pinned model wins on every dispatch shape. The step
  # default therefore lives in the WRAPPERS (rc-3 row); the agents stay
  # unpinned so the rc-2 skill-fork genuinely inherits the session model
  # (transcript-verified: unpinned fork ran the main chain's model).
  local fm
  for fm in "$FM_PRESHIP" "$FM_REDTEAM" "$FM_IMPROVE"; do
    grep -qE '^effort:[[:space:]]+(low|medium|high|xhigh|max)$' <<<"$fm"
    run grep -c '^model:' <<<"$fm"
    [ "$output" -eq 0 ] || { echo "agent pins a model — rc 2 becomes unreachable" >&2; false; }
  done
}

@test "#1222 branch-reviewer pins neither model nor effort (review keeps the tier-or-inherit dispatch and the session effort)" {
  # Same measured reason as the checkers' no-model test above: a model pin would
  # make review.md's omit-to-inherit dispatch unreachable. Unlike the checkers,
  # review pins no effort either, so it keeps today's session effort.
  [ -n "$FM_REVIEWER" ] || { echo "no frontmatter: $REVIEWER" >&2; false; }
  run grep -c '^model:' <<<"$FM_REVIEWER"
  [ "$output" -eq 0 ] || { echo "branch-reviewer pins a model" >&2; false; }
  run grep -c '^effort:' <<<"$FM_REVIEWER"
  [ "$output" -eq 0 ] || { echo "branch-reviewer pins an effort" >&2; false; }
}

@test "#1222 review.md binds branch-reviewer by its name: on all three dispatch paths" {
  local name review sp fb rt flat line
  name="$(sed -n 's/^name: //p' <<<"$FM_REVIEWER")"
  [ -n "$name" ]
  review="$REPO/commands/review.md"
  # Every binding names the agent. A floor, not equality, so a later legitimate
  # binding does not red; an Agent-tool subagent_type typo would not dispatch it.
  run grep -oE 'subagent_type: devagent:[A-Za-z0-9_-]+' "$review"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -ge 3 ] || { echo "want >= 3 bindings, got ${#lines[@]}" >&2; false; }
  for line in "${lines[@]}"; do
    [ "$line" = "subagent_type: devagent:$name" ] || { echo "binding drift: $line" >&2; false; }
  done
  # Each dispatch path holds its own binding; same ranges as tests/dispatch-lint.bats.
  # The backticks below are literal markdown code markup, not an expansion.
  # shellcheck disable=SC2016
  sp="$(sed -n '/Invoke `superpowers:requesting-code-review` with the diff scope/,/Fallback (superpowers absent)/p' "$review")"
  fb="$(sed -n '/Fallback (superpowers absent)/,/recommended: claude plugin install/p' "$review")"
  rt="$(sed -n '/^5a\. \*\*Report validation/,/^6\. /p' "$review")"
  [ -n "$sp" ] && [ -n "$fb" ] && [ -n "$rt" ] || { echo "a region marker moved" >&2; false; }
  grep -qF "subagent_type: devagent:$name" <<<"$sp" || { echo "superpowers path lacks the binding" >&2; false; }
  grep -qF "subagent_type: devagent:$name" <<<"$fb" || { echo "fallback path lacks the binding" >&2; false; }
  grep -qF "subagent_type: devagent:$name" <<<"$rt" || { echo "5a re-dispatch lacks the binding" >&2; false; }
  # The override of the skill's general-purpose line is pinned on its wording.
  flat="$(tr -s ' \n' '  ' <<<"$sp")"
  grep -qF 'This overrides the upstream skill' <<<"$flat" || { echo "override sentence missing" >&2; false; }
  # shellcheck disable=SC2016  # literal markdown backticks, as above
  grep -qF 'never dispatch it as `general-purpose`' <<<"$flat" || { echo "override wording missing" >&2; false; }
}

@test "preship-verifier names all six verifications (#458, #911)" {
  grep -qi 'acceptance criteria' "$PRESHIP"
  grep -qi 'findings applied' "$PRESHIP"
  grep -qi 'push preview' "$PRESHIP"
  grep -qi 'evidence cross-check' "$PRESHIP"
  grep -qi 'spec-touch' "$PRESHIP"
  grep -qi 'owed checks gated' "$PRESHIP"
}

@test "redteam-reviewer carries the severity taxonomy and template precedence (#458)" {
  local t
  for t in '[BLOCKING]' '[MAJOR]' '[MINOR]' '[INFO]'; do
    grep -qF "$t" "$REDTEAM" || { echo "missing severity tag: $t" >&2; false; }
  done
  # §12 registry stays authoritative for WHAT to attack; this file owns OUTPUT.
  grep -qF 'redteam_mr' "$REDTEAM"
  grep -qi 'authority for WHAT to attack' "$REDTEAM"
  # The statusreport-parsed count line is contract.
  grep -qF 'B blocking, M major, m minor, I info' "$REDTEAM"
}

@test "plan-improver names the three categories, the pothole tripwire, and self-resolves the register (#527)" {
  # The procedure moved skill→agent; these content pins moved with it. The
  # register self-resolution is AC4's mechanism: the #286 tripwire's input is
  # no longer a dispatch-packaging line that can silently rot (dead-tripwire
  # class) — the agent resolves `potholes` via the §12 walk itself.
  grep -qi 'bug' "$IMPROVE"
  grep -qi 'side effect' "$IMPROVE"
  grep -qi 'ambiguit' "$IMPROVE"
  grep -qi 'Pothole register tripwire' "$IMPROVE"
  grep -qF 'show potholes' "$IMPROVE"
  grep -qF 'template.sh' "$IMPROVE"
  # Findings return UNTAGGED — [merge]/[defer]/[dismiss] triage is the main
  # session's judgment, and the count line matches the wrapper's log format.
  grep -qF 'B bugs, S side-effects, A ambiguities' "$IMPROVE"
}

@test "all checker agents return the artifact instead of writing it (#458/#527)" {
  local f
  for f in "$PRESHIP" "$REDTEAM" "$IMPROVE"; do
    grep -qi 'cannot write files' "$f"
    grep -qi 'final message' "$f"
    # context: subagent is the linter's required token; a fork must never stamp
    # 'context: fork' into an artifact header.
    grep -qF 'context: subagent' "$f"
    grep -qi 'never .*context: fork' "$f"
  done
}

@test "every disallowedTools agent carries the Bash-escape residual caveat (#529)" {
  # The caveat is a contract enumerated in N homes (#458 sweep pothole): derive
  # the subject set mechanically so a fourth agent cannot land without it, and
  # guard the subject COUNT so a file move cannot silently empty the sweep (#439).
  local subjects
  subjects="$(grep -rln 'disallowedTools' "$REPO/agents")"
  run grep -c . <<<"$subjects"
  [ "$output" -ge 4 ]
  grep -qxF "$REVIEWER" <<<"$subjects" || { echo "branch-reviewer is not a #529 subject" >&2; false; }
  local f header
  while IFS= read -r f; do
    # Scope to the header slice (frontmatter + intro, above ## Operating rules):
    # the caveat is a HEADER contract, so presence buried elsewhere must not
    # pass (redmr minor). A file lacking the heading degrades to a whole-file
    # check — superset-safe for a future agent with a different layout.
    header="$(sed -n '1,/^## Operating rules$/p' "$f")"
    grep -q 'tool-level isolation, not a filesystem sandbox' <<<"$header" \
      || { echo "missing residual caveat in header: $f" >&2; false; }
    grep -q '#529' <<<"$header" \
      || { echo "caveat lacks the adjudication pointer (#529): $f" >&2; false; }
  done <<<"$subjects"
}

@test "plan-improver no longer permits reading the plugin default as a fallback (#611)" {
  run grep -n 'read the plugin default directly' "$IMPROVE"
  [ "$status" -eq 1 ]
  grep -qi 'checking with less' "$IMPROVE"
  grep -qi 'once per layer' "$IMPROVE"
}

# ---- #1221: plan-drafter, the step-2 planner (a writing agent) -----------------------
# Each test reads the frontmatter itself rather than in setup(): a missing file then
# fails only these tests, not the checker tests above.

# _drafter_body - the agent's body below its frontmatter (the size canary's idiom).
_drafter_body() { awk '/^---$/{c++; next} c>=2{print}' "$DRAFTER"; }
# _drafter_name - the agent's name: as its frontmatter carries it.
_drafter_name() { skill_frontmatter "$DRAFTER" | sed -n 's/^name: //p'; }
# _body_banned_line <body> - the body's lines that a pointer must not carry: a
# numbered rule list or a heading of its own.
_body_banned_line() { grep -E '^([0-9]+\. |## )' <<<"$1"; }

@test "#1221 plan-drafter exists at agents/ and takes its identity from name: frontmatter" {
  [ -s "$DRAFTER" ]
  local fm; fm="$(skill_frontmatter "$DRAFTER")"
  run grep -c '^name: plan-drafter$' <<<"$fm"
  [ "$output" -eq 1 ]
}

@test "#1221 plan-drafter's tools: line is the checkers' probe-verified form plus Write, Edit and Agent" {
  # Self-check: the shared predicate catches NotebookEdit, and does not match the
  # wanted line. Agent starts the pothole matcher (#1358); matcher-only-guard.sh
  # refuses the planner every other agent.
  grep -qE "$DRAFTER_BANNED_ERE" <<<'tools: Bash, NotebookEdit'
  run grep -E "$DRAFTER_BANNED_ERE" <<<"$TOOLS_LINE, Write, Edit, Agent"
  [ "$status" -eq 1 ]
  local fm; fm="$(skill_frontmatter "$DRAFTER")"
  run grep -c '^tools:' <<<"$fm"
  [ "$output" -eq 1 ]
  # Derived from the #1220 constant, so a re-probed checker line moves both.
  [ "$(grep '^tools:' <<<"$fm")" = "$TOOLS_LINE, Write, Edit, Agent" ]
  grep -qE '^tools:.*\bWrite\b' <<<"$fm"
  grep -qE '^tools:.*\bEdit\b' <<<"$fm"
  run grep -E "$DRAFTER_BANNED_ERE" <<<"$fm"
  [ "$status" -eq 1 ]
  run grep -cE '^(allowed-tools|allowedTools|allowed_tools):' <<<"$fm"
  [ "$output" -eq 0 ]
}

@test "#1221 plan-drafter pins no model or effort and stays outside the #529 disallowedTools sweep" {
  local fm; fm="$(skill_frontmatter "$DRAFTER")"
  # A model pin makes the contract's `inherit` records unreachable (see the
  # checker model-pin test above); planning keeps the session's effort.
  run grep -c '^model:' <<<"$fm"
  [ "$output" -eq 0 ]
  run grep -c '^effort:' <<<"$fm"
  [ "$output" -eq 0 ]
  # The #529 sweep greps the whole file, prose included.
  run grep -c 'disallowedTools' "$DRAFTER"
  [ "$output" -eq 0 ]
  run grep -c '^disallowed-tools:' <<<"$fm"
  [ "$output" -eq 0 ]
}

@test "#1221 plan-drafter's body points at the draft contract and restates none of its rules" {
  # Self-check: the line predicate catches a numbered rule and a heading.
  _body_banned_line $'text\n1. step'
  _body_banned_line $'text\n## Rules'
  run _body_banned_line $'text\nrule 1. here'
  [ "$status" -eq 1 ]
  local body flat
  body="$(_drafter_body)"
  [ -n "$body" ]
  # The ^-anchored negatives run on the UNFLATTENED body.
  run _body_banned_line "$body"
  [ "$status" -eq 1 ] || { echo "pointer body carries rule lines or headings: $output" >&2; false; }
  flat="$(tr -s '[:space:]' ' ' <<<"$body")"
  [[ "$flat" == *'docs/draft-dispatch-contract.md'* ]]
  [[ "$flat" == *'dispatch prompt'* ]]
  # It names which rules bind the planner and which are the main session's.
  grep -qiE 'rules 3 and 5' <<<"$flat"
  grep -qiE 'rules 2, 4 and 6' <<<"$flat"
  grep -qF 'So does rule 8: you start the pothole matcher yourself.' <<<"$flat"   # #1358
  # The deliverable is a file (a plugin agent's harness notes lean toward
  # returning text), and the planner numbers its question round per rule 4.
  grep -qi 'write the plan to the output path' <<<"$flat"
  grep -qi 'as rule 4 says' <<<"$flat"
  # The body names rules by number, so pin what those numbers are in the contract.
  grep -qE '^2\. \*\*Package intent to disk' "$DRAFT_CONTRACT"
  grep -qE '^3\. \*\*Question-return protocol' "$DRAFT_CONTRACT"
  grep -qE '^4\. \*\*Round overwrite exemption' "$DRAFT_CONTRACT"
  grep -qE '^5\. \*\*Provenance header' "$DRAFT_CONTRACT"
  grep -qE "^6\. \*\*Finalization is the MAIN session's" "$DRAFT_CONTRACT"
  grep -qE '^8\. \*\*The pothole register\.\*\*' "$DRAFT_CONTRACT"
  grep -qi 'intent.md' <<<"$flat"
  local t
  for t in 'context: subagent' 'Open questions' 'Plan budget'; do
    [[ "$flat" != *"$t"* ]] || { echo "body restates a contract duty: $t" >&2; false; }
  done
}

# _bound_agents <file> - the devagent agent names a file binds with subagent_type:.
# One predicate for the planted self-check and the real check (register Issue-585).
_bound_agents() { grep -oE 'subagent_type: devagent:[A-Za-z0-9_-]+' "$1" | sed 's/^subagent_type: devagent://' | sort -u; }

@test "#1221 the draft contract binds every planner dispatch to the agent whose name: it carries" {
  local name planted para
  name="$(_drafter_name)"
  [ -n "$name" ]
  # Self-check: a typo'd binding is read back as written, so it cannot equal the
  # name. The Agent tool rejects a mistyped subagent_type as an unknown agent
  # type, which would stop every dispatched draft.
  planted="$BATS_TEST_TMPDIR/planted.md"
  # shellcheck disable=SC2016  # literal backticks: the planted markdown code span
  printf '%s\n' 'use `subagent_type: devagent:plan-draftr` here' >"$planted"
  [ "$(_bound_agents "$planted")" = "plan-draftr" ]
  [ "$(_bound_agents "$planted")" != "$name" ]
  # Real: the contract binds this agent once, outside rule 8, and the pothole
  # matcher once, inside it (#1358); it binds no other, and both exist.
  local rule8="$BATS_TEST_TMPDIR/rule8.md" rest="$BATS_TEST_TMPDIR/rest.md" f
  awk '/^8\. /{on=1} /^9\. /{on=0} on' "$DRAFT_CONTRACT" >"$rule8"
  awk '/^8\. /{on=1} /^9\. /{on=0} !on' "$DRAFT_CONTRACT" >"$rest"
  [ "$(_bound_agents "$rest")" = "$name" ]
  [ "$(_bound_agents "$rule8")" = pothole-matcher ]
  for f in "$rest" "$rule8"; do
    run grep -c 'subagent_type: devagent:' "$f"
    [ "$output" -eq 1 ]
  done
  [ -s "$REPO/agents/$name.md" ]
  [ -s "$MATCHER" ]
  # The claim, not one phrasing (register Issue-561): the binding paragraph covers
  # the three dispatch shapes.
  para="$(awk -v RS= -v n="subagent_type: devagent:$name" 'index($0, n)' "$DRAFT_CONTRACT" | tr -s '[:space:]' ' ')"
  grep -qi 'every planner dispatch' <<<"$para"
  grep -qi 'operator' <<<"$para"
  grep -qi 'retry' <<<"$para"
  # The stale-session rule (#839): an unknown agent type STOPs the draft, and the
  # planner is never re-dispatched as general-purpose.
  grep -qi 'unknown agent type' <<<"$para"
  grep -q 'STOP' <<<"$para"
  grep -qi 'restart the session' <<<"$para"
  # shellcheck disable=SC2016  # literal backticks: the contract's code span
  grep -qi 'never retry as `general-purpose`' <<<"$para"
  # Documented home: the draft command names the agent.
  grep -qF "devagent:$name" "$REPO/commands/draft.md"
}

@test "#1358 the draft command may start an agent" {
  # An inline draft starts the matcher itself, and a dispatched one the planner.
  local fm; fm="$(skill_frontmatter "$REPO/commands/draft.md")"
  grep -qE '^allowed-tools:.*, Agent(,|$)' <<<"$fm"
  grep -qE '^allowed-tools:.*, SendMessage(,|$)' <<<"$fm"
}

@test "#1221 the spec names the planner agent in its layout tree, step table and thinking-steps bullet" {
  local spec="$REPO/docs/specs/2026-05-19-devagent-plugin-design.md" name
  name="$(_drafter_name)"
  [ -n "$name" ]
  # Register Issue-458/461: a diff that adds a surface updates the layout tree.
  awk '/^├── agents\//{f=1;print;next} f && /^├── /{exit} f' "$spec" | grep -qF "$name"
  # shellcheck disable=SC2016  # literal backticks: the spec table's code span
  grep -E '^\| 2 \| `/devagent:draft` ' "$spec" | grep -qF "devagent:$name"
  # #1358: the matcher and its hook joined the tree; steps 2 and 5 name the matcher.
  awk '/^├── agents\//{f=1;print;next} f && /^├── /{exit} f' "$spec" | grep -qF 'pothole-matcher'
  awk '/^├── hooks\//{f=1;print;next} f && /^├── /{exit} f' "$spec" | grep -qF 'matcher-only-guard.sh'
  grep -E '^\| 2 \| `/devagent:draft` ' "$spec" | grep -qF 'devagent:pothole-matcher'
  grep -E '^\| 5 \| `/devagent:improve` ' "$spec" | grep -qF 'devagent:pothole-matcher'
  # The step table and the thinking-steps bullet.
  run grep -c "devagent:$name" "$spec"
  [ "$output" -ge 2 ]
}

# ---- #1097: rule 1a, an acceptance criterion that a required CI check meets -----------
# agents/preship-verifier.md is a doc an agent EXECUTES (register Issue-461/583). The
# first test pins the tokens the rule turns on, each in the script's own spelling; the
# second runs every call the rule publishes and holds those tokens to what the script
# prints. Both read rule 1a's own text, so a call or a token that leaves the rule fails.

PD_BARE='bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-deferred.sh" <project> <Issue-N>'

# _rule_1a - rule 1a as the file's lines: from its title to verification 2's.
_rule_1a() { awk '/^ +[*][*]1a[.] /{f=1} /^2[.] [*][*]/{f=0} f' "$PRESHIP"; }
# _rule_1a_flat - the same, whitespace-normalised: the prose wraps mid-phrase.
_rule_1a_flat() { _rule_1a | tr -s '[:space:]' ' '; }
# _n_of <ERE> - the number of the first line of the verifier prompt matching it.
_n_of() { local n; n="$(grep -nE -m1 -- "$1" "$PRESHIP" | cut -d: -f1)"; [ -n "$n" ] || { echo "no line matches: $1" >&2; return 1; }; echo "$n"; }

@test "#1097 preship-verifier carries rule 1a" {
  local t p v1 at v2
  t="$(_rule_1a_flat)"
  [ -n "$t" ] || { echo "no rule 1a in $PRESHIP" >&2; return 1; }
  # under verification 1: after its title and before verification 2's
  v1="$(_n_of '^1[.] [*][*]Acceptance criteria executed')"
  at="$(_n_of '^ +[*][*]1a[.] ')"
  v2="$(_n_of '^2[.] [*][*]Findings applied')"
  [ "$v1" -lt "$at" ]
  [ "$at" -lt "$v2" ]
  for p in 'scripts/preship-deferred.sh' \
           '`deferred to CI at merge: <check>`' \
           '`self-certification warning:`' \
           '`required checks: (none)`' \
           '`code backend:`' '`mr-checks: no`' \
           "\`transcript '<test file>'\`" \
           '`issue.md`' '`imPlan.md`' \
           'not N/A' 'could not run' 'verified as worded'; do
    [[ "$t" == *"$p"* ]] || { echo "rule 1a lacks: $p" >&2; return 1; }
  done
  # the exits the script has, each with its verdict (devagent Issue-713: a new exit code)
  [[ "$t" == *'Exit 0: PASS'* ]]
  [[ "$t" == *'Exit 1: FAIL'* ]]
  [[ "$t" == *'Any other exit'*'FAIL'* ]]
  # still six verifications: 1a is a rule of the first, not one of its own
  run grep -cE '^[0-9]+[.] [*][*]' <(awk '/^## The six verifications$/{f=1} /^## Return contract$/{f=0} f' "$PRESHIP")
  [ "$output" -eq 6 ]
}

@test "#1097 every preship-deferred.sh call in the agent prompt runs with its placeholders filled" {
  # Register Issue-106: running a VARIANT of a published command is not running it. Each
  # call is read from the rule, its placeholders filled, and run as one line.
  local t line span cmd sub cfg st base pin tx i
  local -a calls=()
  t="$(_rule_1a_flat)"
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    [ "$line" = "$PD_BARE" ] || { echo "not the one-line form the tool grant covers: $line" >&2; return 1; }
    calls+=("$line")
  done < <(_rule_1a | grep -F 'preship-deferred.sh')
  [ "${#calls[@]}" -eq 1 ] || { echo "rule 1a publishes ${#calls[@]} preship-deferred.sh lines, not 1" >&2; return 1; }
  [ "$(grep -cF 'preship-deferred.sh' "$PRESHIP")" -eq 1 ]             # and the prompt none elsewhere
  # a subcommand form is a code span of the rule; it is added to the bare call
  while IFS= read -r span; do
    calls+=("$PD_BARE $span")
  done < <(grep -oE '`(static|transcript) [^`]+`' <<<"$t" | tr -d '`')
  for sub in static transcript; do                                      # every form of the script's usage
    grep -qF "$sub <" <(grep -m1 '^usage=' "$REPO/scripts/preship-deferred.sh")
    [[ " ${calls[*]} " == *"<Issue-N> $sub '"* ]] || { echo "rule 1a publishes no $sub call" >&2; return 1; }
  done

  # the fixture: a project that requires "Zeta check"; the branch adds a tagged test
  # file and a workflow file; that commit is the pinned head; a transcript is at it
  devagent_test_setup
  cfg="$HOME/.claude/devagent/config.toml"; st="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
  awk -v h="[project.$TEST_PROJECT]" '{print} $0 == h {print "required_checks = [\"Zeta check\"]"}' "$cfg" > "$cfg.new"
  mv "$cfg.new" "$cfg"
  run bash "$REPO/scripts/required-checks.sh" "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  [ "$output" = "Zeta check" ]                                          # the key took (register Issue-106)
  base="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
  mkdir -p "$SOURCE_DIR/tests" "$SOURCE_DIR/.github/workflows"
  cp "$REPO/tests/fixtures/preship-deferred/guards.bats" "$SOURCE_DIR/tests/guards.bats"
  echo 'name: ci' > "$SOURCE_DIR/.github/workflows/ci.yml"
  git -C "$SOURCE_DIR" add -A
  git -C "$SOURCE_DIR" commit -q -m head
  pin="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
  devagent_state_set "$st" baseline_sha "$base"
  devagent_state_set "$st" preship_pin_head "$pin"
  tx="2026-11-20-gitbash-guards-${pin:0:7}.txt"
  mkdir -p "$DEVDOC_DIR/Issue-1/evidence"
  printf '%s\n' "$pin" 'MINGW64_NT-10.0-26100 runner 3.5.4 x86_64 Msys' > "$DEVDOC_DIR/Issue-1/evidence/$tx"

  cd "$SOURCE_DIR"
  export CLAUDE_PLUGIN_ROOT="$REPO"
  for i in "${!calls[@]}"; do
    cmd="${calls[$i]}"
    cmd="${cmd//<project>/$TEST_PROJECT}"; cmd="${cmd//<Issue-N>/Issue-1}"
    cmd="${cmd//<check>/Zeta check}"; cmd="${cmd//<test file>/tests/guards.bats}"; cmd="${cmd//<test name>/pass: or-skip}"
    [[ "$cmd" != *'<'*'>'* ]] || { echo "a placeholder this test cannot fill: $cmd" >&2; return 1; }
    run --separate-stderr bash -c "$cmd"
    # shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
    [ "$status" -eq 0 ] || { echo "rc $status from: $cmd"; echo "stdout: $output"; echo "stderr: $stderr"; return 1; }
    # one `&&` chain per arm: inside `case ... ||` only an arm's last status counts
    case "$cmd" in
      *" static "*)     [ "$output" = "deferred to CI at merge: Zeta check" ] ;;
      *" transcript "*) [ "$output" = "transcript accepted: evidence/$tx is at the pinned head $pin" ] ;;
      *)                [ "${#lines[@]}" -eq 3 ] \
                          && [ "${lines[0]}" = "required checks: Zeta check" ] \
                          && [ "${lines[1]}" = "code backend: github (mr-checks: yes)" ] \
                          && [[ "${lines[2]}" == "self-certification warning: .github/workflows/ci.yml changed in ${base:0:7}..${pin:0:7}; "* ]] ;;
    esac || { echo "unexpected output from: $cmd"; echo "stdout: $output"; return 1; }
  done

  # a check that fails is exit 1 with its one line, never the usage exit 2
  rm -f "$DEVDOC_DIR/Issue-1/evidence/$tx"
  for cmd in "${calls[@]}"; do
    [[ "$cmd" == *" transcript "* ]] || continue
    cmd="${cmd//<project>/$TEST_PROJECT}"; cmd="${cmd//<Issue-N>/Issue-1}"; cmd="${cmd//<test file>/tests/guards.bats}"
    run --separate-stderr bash -c "$cmd"
    [ "$status" -eq 1 ] || { echo "rc $status from: $cmd"; return 1; }
    [[ "$output" == "transcript check failed: no evidence/"* ]]
  done
  # and the capability line the rule's transcript gate reads is the script's own spelling
  devagent_config_set "$cfg" "project.$TEST_PROJECT.code_source.backend" local
  run --separate-stderr bash -c "${PD_BARE/<project> <Issue-N>/$TEST_PROJECT Issue-1}"
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "code backend: local (mr-checks: no)" ]
  [[ "$t" == *'`mr-checks: no`'* ]]
}

@test "#1097 rule 1a reads the accepted transcript for the named test's ok line" {
  local t
  t="$(awk '/\*\*1a\./{f=1} /^2\. \*\*Findings/{f=0} f' "$BATS_TEST_DIRNAME/../agents/preship-verifier.md" | tr '\n' ' ' | tr -s ' ')"
  [[ "$t" == *"transcript '<test file>'"*'On exit 0, read the transcript the printed line names'* ]] || { echo "no read of the accepted transcript"; return 1; }
  [[ "$t" == *'`ok` line'* ]] || { echo "no ok line quoted"; return 1; }
  [[ "$t" == *'`not ok`'*'`# skip`'*'FAIL'* ]] || { echo "not ok / skip / absent is not FAIL"; return 1; }
}

# ---- #1240: the report grammar the shared parser reads ----------------------------
@test "#1240 the agent doc states the heading grammar, the two lines and both evidence lines" {
  local a="$PRESHIP"
  grep -qF '## 3. Push preview: FAIL' "$a"
  grep -qF '## 3. Push preview — FAIL' "$a"
  # delta-check refuses a heading that claims a carry (#1324), so none is offered.
  run grep -cF '(carried from' "$a"
  [ "$output" = 0 ]
  grep -qF 'N/A never contradicts PASS' "$a"
  grep -qF 'Pinned head: ' "$a"
  grep -qF 'Tree at end: clean|dirty' "$a"
  grep -qF 'git status --porcelain --untracked-files=no' "$a"
  grep -qF 'tests: <path>::<name>' "$a"
  grep -qF 'fix files: <path>' "$a"
  [[ "$(tr '\n' ' ' < "$a" | tr -s ' ')" == *'a missing line fails nothing; it makes the item ineligible to carry'* ]]
}

@test "#1240 the agent doc's example report parses to pass" {
  local a="$PRESHIP" ex="$BATS_TEST_TMPDIR/example.md"
  grep -qxF '<!-- example-report -->' "$a"
  # The fence right after the marker; its own fence lines dropped.
  awk 'f==0 && $0=="<!-- example-report -->" {f=1; next}
       f==1 && /^````/ {f=2; next}
       f==2 && /^````/ {exit}
       f==2 {print}' "$a" > "$ex"
  [ -s "$ex" ]
  run bash -c '. "$1/scripts/lib/preship-report.sh" && preship_report_parse "$2"' _ "$REPO" "$ex"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "verdict pass" ] || { echo "$output"; return 1; }
  grep -qE '^item 1 ' <<<"$output"
  grep -qE '^item 2 ' <<<"$output"
  grep -qE '^evidence 1 tests ' <<<"$output"
  grep -qE '^evidence 2 fix-files ' <<<"$output"
  run grep -cE '^evidence [0-9]+ [a-z-]+ [0-9]+ [0-9]+ - ' <<<"$output"   # every evidence line sits in an item
  [ "$output" -eq 0 ]
}

# ---- #1241: delta mode ----------------------------------------------------------
# The delta rules are text a verifier EXECUTES and a script then judges (register
# Issue-461/583/106). These legs read the rules from the prompt and put its two
# rendered examples, as written, through the scripts that read real reports: the
# shared parser, the rung-6 lint, Task 2's `list` and Task 4's `delta-check`.

# _flat_of <awk program> - the prompt lines the program prints, whitespace-normalised.
_flat_of() { awk "$1" "$PRESHIP" | _flat; }
# _delta_mode - the `## Delta mode` section, to the next section of the prompt
# (its example holds `## ` lines of its own, so the end is named).
_delta_mode() { awk '/^## Delta mode$/{f=1; next} /^## Return contract$/{f=0} f' "$PRESHIP"; }
# _fence_after <line> <file> - the content of the fence that is the line after the
# first line equal to <line>, without its own two fence lines. It closes on the line
# equal to its opener, so a shorter fence inside it is content. Fails when there is
# no such closed fence.
_fence_after() {
  awk -v at="$1" '
    f == 0 && $0 == at { f = 1; next }
    f == 1 { if ($0 !~ /^```+$/) exit; open = $0; f = 2; next }
    f == 2 && $0 == open { ok = 1; exit }
    f == 2 { print }
    END { exit !ok }' "$2"
}
# _example <marker> - the fence right after the prompt's line `<!-- <marker> -->`.
_example() { _fence_after "<!-- $1 -->" "$PRESHIP"; }
# _example_files <example> <dir> - the two files the example names, written under
# <dir>: the bats file of its tests: line, holding that one passing test, and the
# file of its fix files: line. Sets EX_TEST and EX_FIX, the two paths.
_example_files() {
  local t
  t="$(grep -m1 '^tests: ' "$1")"
  t="${t#tests: }"
  EX_TEST="${t%%::*}"
  EX_FIX="$(grep -m1 '^fix files: ' "$1")"
  EX_FIX="${EX_FIX#fix files: }"
  [[ "$EX_TEST" == *.bats && "$t" == *::* && -n "$EX_FIX" ]] || { echo "the example names no bats test and fix file" >&2; return 1; }
  mkdir -p "$2/$(dirname "$EX_TEST")" "$2/$(dirname "$EX_FIX")"
  printf '@test "%s" { true; }\n' "${t#*::}" > "$2/$EX_TEST"
  echo example > "$2/$EX_FIX"
}
# _runs_as_written <block> <dir> - the block's first line is `$ <command>`; run in
# <dir>, that command prints the rest of the block (register Issue-106).
_runs_as_written() {
  local cmd
  cmd="$(sed -n 1p <<<"$1")"
  [[ "$cmd" == '$ bats '* ]] || { echo "the block does not open with its command: $cmd" >&2; return 1; }
  run bash -c 'cd "$1" && eval "$2"' _ "$2" "${cmd#??}"
  [ "$status" -eq 0 ] || { echo "rc $status from: $cmd"; echo "$output"; return 1; }
  [ "$output" = "$(sed 1d <<<"$1")" ] || { echo "the block is not what its command prints:"; echo "$output"; return 1; }
}

@test "#1241 agent: delta mode states the mode header, the carried-item form and the batched block" {
  local lit n t
  # The three literals the scripts read, each stated once; the examples hold them filled in.
  for lit in '`mode: delta from <the from SHA, 40 hex>`' '`carried from <sha40>`' '`Batched carried tests:`'; do
    n="$(grep -cF -- "$lit" "$PRESHIP" || true)"
    [ "$n" -eq 1 ] || { echo "stated on $n lines, not one: $lit" >&2; return 1; }
  done
  # The mode header is the artifact format's: line 3 of a delta run, and of no other.
  t="$(_flat_of '/^## Artifact format$/{f=1} /^## The six verifications$/{f=0} f')"
  [[ "$t" == *'Line 3 is `mode: delta from <the from SHA, 40 hex>` in a delta run and absent otherwise.'* ]]
  # The rest is the section a delta dispatch reads, placed before the return contract.
  t="$(_delta_mode | _flat)"
  [ -n "$t" ] || { echo "no ## Delta mode section before ## Return contract" >&2; return 1; }
  _in 'delta mode' "$t" \
           'Only when your dispatch prompt says `mode: delta`' \
           '`[project.<name>.preship] delta = true`' \
           'both by path: the bound report, and `.preship-delta`' \
           $'`tr \'\\0\' \'\\n\' < <path>`' \
           '`from`, `pin` and `base`' \
           'after `carry <K>` and `paths <N>` the K lines `<section> <label>`, then the N changed paths; ignore the `idir` list after them' \
           'only when its section and label are one of those K lines' \
           're-run every other item in full' \
           '`git diff <base> <pin>`, reviewed under section 2' \
           'a problem found there is a new finding. One that breaks a criterion, loses data or opens a security hole is blocking and fails section 2; any other is noted there.' \
           'None fails a carried item (only `delta-check` judges those)' \
           $'Rule 1a\'s first call, verifications 3 to 5 and any later section run in full' \
           'One Bash call at the pin for every carried test' \
           '`bats --filter` or the files whole' \
           'pytest node ids with `-v`' \
           'no `--timing`, no other formatter' \
           'Section 1 holds, before its first `### ` entry, `Batched carried tests:`, then a fence with the command and its raw output' \
           'A carried test that fails or skips there has its criterion re-run in full' \
           'is its `### ` line, `carried from <sha40>` at column 0, then a fence longer than any inside it, nothing else' \
           'byte for byte from its `### ` line through its evidence line' \
           $'the SHA is the bound report\'s `Pinned head`' \
           'itself carried, copy its `carried from` line and fence content unchanged' \
           'The words `carried from` go nowhere else outside a fence: no re-run item, no note, no heading.' \
           'With nothing carried: no block, no `carried from` line.'
  # Each flag it names is one this bats has.
  run bats --help
  [[ "$output" == *'--filter'* && "$output" == *'--timing'* ]]
}

@test "#1241 agent: rules 3 and 4 are amended for carried items only" {
  local rules am rest
  rules="$(_flat_of '/^## Operating rules$/{f=1; next} /^## Artifact format$/{f=0} f')"
  am="Delta mode amends rules 3 and 4 for carried items only: a carried item's evidence is its excerpt plus the checks this run makes on it, and a carried item this run cannot confirm is re-run in full."
  # The amendment follows rule 4 and ends the operating rules; it is stated once.
  rules="${rules% }"
  [[ "$rules" == *'never as PASS, and never as a question. '"$am" ]] || { echo "the operating rules do not end with the amendment" >&2; return 1; }
  [ "$(_flat "$PRESHIP" | grep -oF -- "$am" | wc -l)" -eq 1 ]
  # For carried items only: both rules still read as they did, and nothing else in
  # the operating rules speaks of carrying or of delta mode.
  rest="${rules/"$am"/}"
  [[ "$rest" == *'3. **Evidence, never impression.** Every verification records the command you ran and its output. "Looks done" is not a verdict. 4. **You cannot ask.** A verification you cannot execute is recorded as FAIL (or N/A where the criterion genuinely cannot be run, e.g. it requires a merge) with the reason'* ]]
  [[ "$rest" != *[Cc]arr* && "$rest" != *[Dd]elta* ]] || { echo "the operating rules speak of carrying outside the amendment" >&2; return 1; }
}

@test "#1241 agent: the rendered delta example is accepted by delta-check" {
  local vh=0123456789abcdef0123456789abcdef01234567 pin=89abcdef0123456789abcdef0123456789abcdef
  local raw="$BATS_TEST_TMPDIR/delta.md" full="$BATS_TEST_TMPDIR/full.md"
  local bound="$BATS_TEST_TMPDIR/bound.md" art="$BATS_TEST_TMPDIR/artifact.md" read
  grep -qxF '<!-- example-delta-report -->' "$PRESHIP"
  _example example-delta-report > "$raw"
  _example example-report > "$full"
  # Its header: line 3 names the head the bound report verified, each carried item
  # is from that run, and the report is pinned to another head.
  [ "$(sed -n 3p "$raw")" = "mode: delta from $vh" ]
  [ "$(grep -cxF "carried from $vh" "$raw")" -eq 2 ]
  # The words are on those two lines and nowhere else, in either example: a third
  # line holding them, in any case, would be a carry claim to delta-check.
  [ "$(grep -ciE 'carried[[:space:]]+from' "$raw")" -eq 2 ]
  [ "$(grep -ciE 'carried[[:space:]]+from' "$full")" -eq 0 ]
  [ "$(grep -cxF "Pinned head: $pin" "$raw")" -eq 1 ]
  [ "$(grep -cxF "Pinned head: $vh" "$full")" -eq 1 ]
  # The bound report is the prompt's full-run example. Both go in as written but
  # for those two SHAs, which pdc_run fills with the heads of the run it makes.
  sed "s/$vh/@VH@/" "$full" > "$bound"
  sed -e "s/$vh/@VH@/" -e "s/$pin/@PIN@/" "$raw" > "$art"
  [ "$(cat "$bound" "$art" | grep -cE '[0-9a-f]{40}')" -eq 0 ]

  devagent_test_setup
  pdc_setup
  # The tier both examples stamp, and the two files they name.
  printf '\n[project.%s.step_models]\nchecking = "opus"\n' "$TEST_PROJECT" >> "$CFG"
  _example_files "$full" "$SOURCE_DIR"
  git -C "$SOURCE_DIR" add -A
  git -C "$SOURCE_DIR" commit -q -m example
  # One fix commit moves the head; .preship-delta is kept for the read below.
  # shellcheck disable=SC2329  # both are called by pdc_run
  pdc_move() { ( cd "$SOURCE_DIR" && echo fix > src/fix.sh && git add src/fix.sh && git commit -q -m fix ); }
  # shellcheck disable=SC2329
  pdc_before_check() { cp "$ISSUE_DIR/.preship-delta" "$DEVAGENT_TMP/preship-delta"; }
  pdc_run "$bound" "$art"
  # shellcheck disable=SC2154  # $stderr is set by pdc_run's run --separate-stderr
  [ "$status" -eq 0 ] || { echo "status $status"; echo "stdout: $output"; echo "stderr: $stderr"; return 1; }
  [ "$output" = "delta carried 1/1 criteria, 1/1 findings" ] || { echo "stdout: $output"; return 1; }
  [ -z "$stderr" ]
  cmp "$PDC_ARTIFACT" "$ISSUE_DIR/preship.md"            # accepted as written
  run pd_pvh verdict                                     # and the run goes on as any run does
  [ "$status" -eq 0 ]
  [ "$output" = "verdict pass $PIN" ] || { echo "$output"; return 1; }

  # .preship-delta, read by the section's own command, is laid out as the section
  # says, and its K lines are the two items the example carries.
  read="$(_delta_mode | grep -oE '`tr [^`]+`' | tr -d '`')"
  [ "$read" = "tr '\\0' '\\n' < <path>" ]
  run bash -c "${read/<path>/\"\$1\"}" _ "$DEVAGENT_TMP/preship-delta"
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "from $VH" ]
  [ "${lines[2]}" = "pin $PIN" ]
  [ "${lines[3]}" = "base $VH" ]
  [ "${lines[5]}" = "carry 2" ]
  [ "${lines[6]}" = "paths 1" ]
  [ "${lines[7]}" = "1 $(grep -m1 '^### AC1[.] ' "$raw" | cut -c5-)" ]
  [ "${lines[8]}" = "2 $(grep -m1 '^### F1[.] ' "$raw" | cut -c5-)" ]
  [ "${lines[9]}" = "src/fix.sh" ]
  [[ "${lines[10]}" == "idir "* ]]                       # the paths end there

  # The batched block is what its command prints at the pin.
  [ "$(git -C "$SOURCE_DIR" rev-parse HEAD)" = "$PIN" ]
  _runs_as_written "$(_fence_after 'Batched carried tests:' "$raw")" "$SOURCE_DIR"
}

@test "#1241 agent: the full-run example still parses pass and has no mode line, and list prints its AC1 and F1" {
  local ex="$BATS_TEST_TMPDIR/example.md" repo="$BATS_TEST_TMPDIR/repo" w="$BATS_TEST_TMPDIR" sha t
  # The tests-only form is stated once, as the artifact format's, for every run.
  t="$(_flat_of '/^## Artifact format$/{f=1} /^## The six verifications$/{f=0} f')"
  [[ "$t" == *'Write a tests-only criterion as its `### ` line, at most one line `PASS.`, and its `tests:` line, nothing else.'* ]] || { echo "the artifact format does not state the tests-only form" >&2; return 1; }
  [[ "$t" == *'Its command and output go in a fenced run block at the start of section 1, before the first `### ` entry, so rule 3 and verification 1 hold unamended.'* ]]
  [ "$(_flat "$PRESHIP" | grep -oF 'at most one line `PASS.`' | wc -l)" -eq 1 ]
  _example example-report > "$ex"
  [ "$(grep -c '^mode:' "$ex")" -eq 0 ]
  run bash -c '. "$1/scripts/lib/preship-report.sh" && preship_report_parse "$2"' _ "$REPO" "$ex"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "verdict pass" ] || { echo "$output"; return 1; }
  printf '%s\n' "$output" > "$w/records"
  # Its AC1 is in that form: the ### line, PASS., the tests: line.
  [ "$(grep -A2 '^### AC1[.] ' "$ex" | sed -n 2p)" = "PASS." ]
  [[ "$(grep -A2 '^### AC1[.] ' "$ex" | sed -n 3p)" == 'tests: '* ]]
  # Task 2's list, in a scratch repo that tracks the example's two files and has
  # changed neither: both items may be carried.
  git -c init.defaultBranch=main init -q "$repo"
  _example_files "$ex" "$repo"
  git -C "$repo" add -A
  git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q -m example
  sha="$(git -C "$repo" rev-parse HEAD)"
  git -C "$repo" ls-tree -r -z --full-tree --name-only HEAD > "$w/tree"
  [ "$(tr '\0' '\n' < "$w/tree" | paste -sd' ' -)" = "$EX_FIX $EX_TEST" ]
  : > "$w/none"
  run --separate-stderr python3 -I "$REPO/scripts/lib/preship-delta-check.py" list \
    --report "$ex" --records "$w/records" --changes "$w/none" --from-tree "$w/tree" \
    --pin-tree "$w/tree" --idir "$w/none" --prefix '' --from "$sha" --pin "$sha"
  # shellcheck disable=SC2154  # $stderr is set by run --separate-stderr
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ "${#lines[@]}" -eq 2 ] || { echo "$output"; return 1; }
  [ "${lines[0]}" = "1 $(grep -m1 '^### AC1[.] ' "$ex" | cut -c5-)" ]
  [ "${lines[1]}" = "2 $(grep -m1 '^### F1[.] ' "$ex" | cut -c5-)" ]
}

@test "#1241 agent: the full-run example with its run block passes dispatch-lint --class preship" {
  local ex="$BATS_TEST_TMPDIR/example.md" dir="$BATS_TEST_TMPDIR/repo" block
  _example example-report > "$ex"
  # The run block: the one fence between section 1's heading and its first ### entry.
  [ "$(awk '/^## 1[.] /{f=1; next} f && /^### /{exit} f' "$ex" | grep -c '^```$')" -eq 2 ] || { echo "no run block before the first ### entry" >&2; return 1; }
  block="$(_fence_after "$(grep -m1 '^## 1[.] ' "$ex")" "$ex")"
  run bash "$REPO/scripts/dispatch-lint.sh" "$ex" subagent --class preship
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  # And the block is what its command prints, with the example's test in place.
  mkdir -p "$dir"
  _example_files "$ex" "$dir"
  _runs_as_written "$block" "$dir"
  [[ "$block" == *"ok 1 $(grep -m1 '^tests: ' "$ex" | sed 's/^.*:://')" ]]
}

# The shape a real delta run writes most often: a re-run criterion's run block and the
# batched block share the slot before the first `### ` entry, in either order.
# _mixed <first> <second>: such a report, with its two blocks in that order.
_mixed() {
  local bound="$BATS_TEST_TMPDIR/bound.md" art="$BATS_TEST_TMPDIR/artifact.md" b
  # shellcheck disable=SC2034  # both blocks are read by name, through ${!b}
  local run_block=$'```\n$ bats tests/moves.bats\n1..1\nok 1 moves\n```'
  # shellcheck disable=SC2034
  local batched=$'Batched carried tests:\n```\n$ bats tests/keep.bats\n1..1\nok 1 keeps its state\n```'
  local ac1=$'### AC1. keeps\nPASS.\ntests: tests/keep.bats::keeps its state'
  local ac2=$'### AC2. moves\nPASS.\ntests: tests/moves.bats::moves'
  local rest=$'## 2. Findings applied and committed: PASS\n## 3. Push preview: PASS\n## 4. Evidence cross-check: PASS\n## 5. Spec-touch: PASS'
  {
    printf 'context: subagent\nmodel: opus\n## 1. Acceptance criteria executed: PASS\n'
    printf '%s\n%s\n%s\nPinned head: @VH@\nTree at end: clean\nVerdict: PASS\n' "$ac1" "$ac2" "$rest"
  } > "$bound"
  {
    printf 'context: subagent\nmodel: opus\nmode: delta from @VH@\n## 1. Acceptance criteria executed: PASS\n'
    for b in "$1" "$2"; do printf '%s\n' "${!b}"; done
    printf '### AC1. keeps\ncarried from @VH@\n````\n%s\n````\n' "$ac1"
    printf '%s\n%s\nPinned head: @PIN@\nTree at end: clean\nVerdict: PASS\n' "$ac2" "$rest"
  } > "$art"
  devagent_test_setup
  pdc_setup
  printf '\n[project.%s.step_models]\nchecking = "opus"\n' "$TEST_PROJECT" >> "$CFG"
  # The fix commit touches AC2's test file, so only AC1 may be carried.
  # shellcheck disable=SC2329  # called by pdc_run
  pdc_move() { ( cd "$SOURCE_DIR" && echo '# touched' >> tests/moves.bats && git commit -q -a -m fix ); }
  pdc_run "$bound" "$art"
  [ "$status" -eq 0 ] || { echo "status $status"; echo "stdout: $output"; echo "stderr: $stderr"; return 1; }
  [ "$output" = "delta carried 1/2 criteria, 0/0 findings" ] || { echo "stdout: $output"; return 1; }
  run pd_pvh verdict
  [ "$status" -eq 0 ]
  [ "$output" = "verdict pass $PIN" ] || { echo "$output"; return 1; }
}

@test "#1241 agent: a delta report with a run block before its batched block is accepted" {
  _mixed run_block batched
}

@test "#1241 agent: a delta report with a run block after its batched block is accepted" {
  _mixed batched run_block
}

# ---- #911: verification 6, owed checks gated ---------------------------------------

_v6() { awk '/^6[.] [*][*]Owed checks gated/{f=1} /^## Delta mode$/{f=0} f' "$PRESHIP"; }

@test "#911 agent: verification 6 states what is owed, the message and that open passes" {
  local t
  t="$(_v6 | _flat)"
  [ -n "$t" ] || { echo "no verification 6 before ## Delta mode" >&2; return 1; }
  _in 'verification 6' "$t" \
    'Any non-zero exit is a FAIL, and so is any `unreadable` record' \
    'a criterion only the operator can run (verification 1 records it N/A and names its gate)' \
    '`mr.md` or the latest review or redmr report says has not been run and that the workflow cannot run' \
    'Not owed: a criterion that needs a merge, or one rule 1a defers to CI' \
    'An owed check with no `open`, `met` or `waived` line is a FAIL' \
    '`owed check has no merge gate: add "- open: <what must be done>" under "## Merge gates" in mr.md`' \
    'An open gate passes'
  [ "$(_v6 | wc -c)" -le 2500 ]
  # both example reports carry the section
  [ "$(grep -cxF '## 6. Owed checks gated: PASS' "$PRESHIP")" -eq 2 ]
}

@test "#911 docs: the operator-only sentence is in all three homes" {
  local f
  for f in agents/preship-verifier.md skills/core-draft-mr/SKILL.md commands/mergemr.md; do
    grep -qF 'An agent never flips a Merge gate to met or waived; only the operator does.' "$REPO/$f" \
      || { echo "$f lacks the sentence" >&2; return 1; }
  done
}

@test "#911 agent: the published merge-gates.sh call runs with its placeholder filled" {
  local d="$BATS_TEST_TMPDIR/an issue" cmd
  mkdir "$d"
  printf '## Merge gates\n- open: a\n' > "$d/mr.md"
  [ "$(grep -c 'scripts/merge-gates.sh"' "$PRESHIP")" -eq 1 ]
  cmd="$(_v6 | grep -F 'scripts/merge-gates.sh"')"
  CLAUDE_PLUGIN_ROOT="$REPO" run bash -c "${cmd//<issue-dir>/$d}"
  [ "$status" -eq 0 ]
  [ "$output" = $'2\topen\ta' ]
}

# ---- #1358: the pothole matcher -------------------------------------------------

# What the matcher must never hold: a way to run, search, write or start anything.
MATCHER_BANNED_ERE='^tools:.*\b(Bash|Grep|Glob|Write|Edit|NotebookEdit|Agent|Task|ToolSearch|WebFetch)\b'

@test "#1358 the matcher can read and hand back, and nothing else" {
  local fm t; fm="$(skill_frontmatter "$MATCHER")"
  [ "$(grep -c '^name: pothole-matcher$' <<<"$fm")" -eq 1 ]
  [ "$(grep '^tools:' <<<"$fm")" = "tools: Read, SubagentHandback" ]
  # an allowlist needs no deny line, and the #529 sweep selects by that string
  run grep -c 'disallowedTools' "$MATCHER"
  [ "$output" -eq 0 ]
  # self-check: the predicate sees each banned tool, and passes the real line
  for t in Bash Grep Glob Write Agent; do
    grep -qE "$MATCHER_BANNED_ERE" <<<"tools: Read, $t, SubagentHandback" || { echo "blind to $t" >&2; false; }
  done
  run grep -cE "$MATCHER_BANNED_ERE" <<<"$fm"
  [ "$output" -eq 0 ]
}

@test "#1358 the matcher pins no model, so it runs on its caller's" {
  local fm; fm="$(skill_frontmatter "$MATCHER")"
  [ -n "$fm" ]
  run grep -c '^model:' <<<"$fm"
  [ "$output" -eq 0 ]
  [ "$(grep -c '^effort: high$' <<<"$fm")" -eq 1 ]
}
