#!/usr/bin/env bats
# #559: crrf is an orchestration ALIAS whose behavior lives in its prompt.
# bats can pin the DOCUMENT (what the model is told); it cannot pin what the
# model does — that rung is evals/ (the crrf-* cases; open risk R1 in the
# issue's plan).
#
# Pin policy (Issue-561 "pin the CLAIM, not one phrasing of it"): pins target
# normative TOKENS that ARE the claim. Where a whole phrase is pinned, that
# phrase is CANONICAL VOCABULARY — frozen deliberately, and the test says so
# in a comment. Rewording a canonical phrase is a contract change, not an
# editorial edit.
#
# Positive literal pins match against $DOC (one read in setup, no per-assert
# process spawn — ~285ms/grep on this suite's Windows floor). NEGATIVES and
# line-anchored pins stay grep: grep is line-oriented, so `.` cannot cross a
# newline there, while a whole-file [[ ]] match would — that distinction is
# load-bearing for the `file.sh … --yes` guard below.

load 'lib/bats-helpers'
load 'lib/rounds-docs'

REPO="${BATS_TEST_DIRNAME}/.."
F="$REPO/commands/crrf.md"

setup() { DOC="$(<"$F")"; }

@test "crrf.md exists with frontmatter description and allowed-tools (#559)" {
  # argument-hint presence is already swept for every command doc by
  # tests/test_frontmatter_yaml.py — not re-pinned here (Issue-458).
  [ -s "$F" ]
  skill_frontmatter "$F" | grep -q '^description: '
  skill_frontmatter "$F" | grep -q '^allowed-tools: '
}

@test "AC1: the no-prompt grant is stated (#559)" {
  # canonical vocabulary: the grant phrase. (Bare verb-name greps were
  # dropped as vacuous — the four verbs are pinned by their DOC PATHS in the
  # pointer test below.)
  [[ "$DOC" == *'without intermediate confirmation prompts'* ]]
}

@test "AC2: the topic declaration precedes any artifact (#559)" {
  # canonical vocabulary: both phrases
  [[ "$DOC" == *'a statement, not a question'* ]]
  [[ "$DOC" == *'before any artifact is created'* ]]
}

@test "AC3: the multi-artifact path is specified end to end (#559)" {
  # Q1 — the invocation PRE-ANSWERS capture's multi-epic prompt; the prompt is
  # SATISFIED, not skipped. Canonical vocabulary: the answer sentence itself,
  # so a reword into an override ("ignore the confirmation") fails here.
  [[ "$DOC" == *'author those you deem appropriate for the declared topic'* ]]
  # Q2 — children are PROMOTED to their own top-level captures, then filed.
  [[ "$DOC" == *'scripts/capture/capture.sh'* ]]
  [[ "$DOC" == *'--type issue --subtype'* ]]
  [[ "$DOC" == *'--body-file'* ]]                # #597: the body is passed, not hand-written
  [[ "$DOC" == *'--on-collision suffix'* ]]      # #597: collision disambiguator, in-script
  [[ "$DOC" == *'content hash'* ]]               # #252 idempotent suffix form (phrase retained)
  [[ "$DOC" == *'Parent epic:'* ]]               # linkage home 1 (child draft)
  [[ "$DOC" == *'staging copies superseded'* ]]  # children/NN-*.md disposition
  [[ "$DOC" == *'epic draft is filed as well'* ]]  # case-safe: no leading article
}

@test "AC3 anti-bypass: crrf never tells the model to disregard a verb doc (#559)" {
  # The Q1 answer's whole point is that no Issue-321 contradiction is created.
  # An override-flavored verb is the regression this pins. rc-precise (#337).
  run grep -niE 'bypass|disregard|override the (capture|verb)|skip the (capture )?(skill|prompt)' "$F"
  [ "$status" -eq 1 ]
}

@test "AC4: all three premise-level halt triggers are present (#559)" {
  [[ "$DOC" == *'duplicate'* ]]
  [[ "$DOC" == *'unsound'* ]]
  [[ "$DOC" == *'Verdict: split'* ]]
}

@test "AC5: the revise bound is stated (#559)" {
  # token pin: the bound IS the claim
  [[ "$DOC" == *'at most two revise cycles'* ]]
}

@test "AC6: the push_mr gate is delegated, never bypassed (#559)" {
  # (a) the prohibition sentence
  [[ "$DOC" == *'MUST NOT pass'* ]]
  # (b) rc-precise negative (#337): an OPERATIVE `file.sh … --yes`. The
  # prohibition sentence puts --yes BEFORE file.sh, so it stays legal.
  # `.`, not `[^\n]` — a POSIX bracket expression treats \n as two literals,
  # which let `--target origin --yes` slip the guard (#559 improve B2). Stays
  # grep: line-oriented `.` is the point.
  run grep -nE 'file\.sh.*--yes' "$F"
  [ "$status" -eq 1 ]
  # (b2) wrapped-invocation companion (redmr M5): a line-continued
  # `file.sh … \` + `  --yes` on the next line would slip the line-oriented
  # guard above — the doc's own pasteable blocks use continuations.
  run bash -c "grep -A2 'file\.sh' '$F' | grep -E '^[[:space:]]*--yes'"
  [ "$status" -eq 1 ]
  # (c) the delegated gate signal
  [[ "$DOC" == *'exit code 4'* ]]
}

@test "AC7: the manifest contract is stated (#559)" {
  # The doc's operative sections are numbered; pin the numbered heading form
  # (`^## Manifest` can never match `## 5. Manifest` — #559 improve B1).
  grep -qE '^## [0-9]+\. Manifest' "$F"
  [[ "$DOC" == *'tracker URL'* ]]
  [[ "$DOC" == *'halt reason'* ]]
  [[ "$DOC" == *'kept'* ]]
  [[ "$DOC" == *'discarded'* ]]
}

@test "crrf is NOT a workflow-checklist step (#559)" {
  # The updatewbs.md alias precedent carries a Completion-handoff block because
  # it IS a workflow step. crrf lives in the pre-issue capture stage (issue Out
  # of scope), so a copy-pasted handoff block — or any checklist-mark call — is
  # a defect, not boilerplate. rc-precise (#337).
  run grep -nF '## Completion handoff' "$F"; [ "$status" -eq 1 ]
  run grep -nF 'checklist-mark.sh'      "$F"; [ "$status" -eq 1 ]
  run grep -nF 'checklist-log.sh'       "$F"; [ "$status" -eq 1 ]
}

@test "crrf.md carries no workflow STEP NUMBER (#559/#560)" {
  # 938c888 renumbered the 24 steps; a number baked into a doc outside the
  # checklist goes stale on the next renumber (Issue-561: anchor once, refer
  # by role). crrf has no step number by construction — pin that.
  run grep -nE '\b[Ss]tep [0-9]+\b' "$F"; [ "$status" -eq 1 ]
}

@test "crrf.md points at the verbs' docs instead of restating their semantics (#559)" {
  # capture redteam Recommended [Dim 9] + Issue-458: a contract enumerated in N
  # files ships divergent. crrf owns ORCHESTRATION; stage semantics stay in the
  # verb docs it names — all four verbs pinned by their doc paths.
  [[ "$DOC" == *'skills/capture/SKILL.md'* ]]
  [[ "$DOC" == *'commands/scaffold.md'* ]]
  [[ "$DOC" == *'commands/redissue.md'* ]]
  [[ "$DOC" == *'commands/file.md'* ]]
}

@test "crrf files to the target commands/file.md documents, not a hard-coded origin (#1099)" {
  run grep -nE 'file\.sh.*--target origin' "$F"
  [ "$status" -eq 1 ]
  [[ "$DOC" == *'default_issue_source'* ]]
  [[ "$DOC" == *'--target <target>'* ]]
}

@test "crrf runs the propose step on each promoted child after promotion, never the epic (#1101)" {
  # Canonical phrase (frozen): 'An epic draft gets no tier proposal' — shared
  # verbatim with skills/capture/SKILL.md, the step's one home.
  [[ "$DOC" == *'Propose model tiers'* ]]
  [[ "$DOC" == *'An epic draft gets no tier proposal'* ]]
  local fence propose sec3
  fence="$(grep -n 'scripts/capture/capture.sh' "$F" | head -n 1 | cut -d: -f1)"
  propose="$(grep -n 'Propose model tiers' "$F" | head -n 1 | cut -d: -f1)"
  sec3="$(grep -nE '^## 3\.' "$F" | cut -d: -f1)"
  [ "$fence" -lt "$propose" ]
  [ "$propose" -lt "$sec3" ]
}

@test "crrf manifest carries the tier proposal column and its vocabulary (#1101)" {
  # The outcome phrases are file.sh's (tests/file-tiers.bats checks file.sh's
  # real output against this doc).
  grep -qxF '| Artifact | Outcome | Tier proposal |' "$F"
  [[ "$DOC" == *'applied as'* ]]
  [[ "$DOC" == *'matches project tier'* ]]
  [[ "$DOC" == *'not applied (label missing)'* ]]
  [[ "$DOC" == *'not applied (lookup failed)'* ]]
  [[ "$DOC" == *'not applied (no project)'* ]]
  [[ "$DOC" == *'would apply'* ]]
  [[ "$DOC" == *'none (epic)'* ]]
  [[ "$DOC" == *'none (no proposal)'* ]]
}

@test "crrf Non-goals no longer claims file.sh and redissue are unchanged (#1101)" {
  run grep -nF 'Changes no verb' "$F"
  [ "$status" -eq 1 ]
}

@test "crrf gate-closed tier wording is 'would apply as <label>' (#1101)" {
  # Canonical vocabulary (frozen): the plan's gate-closed form.
  [[ "$DOC" == *'would apply as `tier:check-fable`'* ]]
  [[ "$DOC" == *'would apply as <label>'* ]]
}

@test "§2 pins the one Parent epic form the review hash ignores (#968)" {
  # Canonical form (frozen): scripts/lib/post-gate.sh drops exactly this suffix.
  [[ "$DOC" == *'`Parent epic: <slug> (<url>)`'* ]]
}

@test "§3 files the reviewed text unchanged (#968)" {
  # Canonical phrase (frozen).
  [[ "$DOC" == *'the text the final `ship` verdict reviewed is filed unchanged'* ]]
  [[ "$DOC" == *'counts toward the two-cycle cap'* ]]
}

@test "§4 halts on leak-held and no longer calls push_mr the only gate (#968)" {
  [[ "$DOC" == *'`leak-held`'* ]]
  [[ "$DOC" == *'trust_exit_table'* ]]          # the code is read by id
  [[ "$DOC" == *'`leak gate:` lines'* ]]       # copied into the manifest
  run grep -niE 'is the only gate|exit (code )?13\b' "$F"
  [ "$status" -eq 1 ]
}

@test "a denylist cause asks once (#968)" {
  local sec
  sec="$(awk '/^### One question for a denylist cause/ {on=1; next} /^##/ {on=0} on' "$F")"
  [ -n "$sec" ]
  [[ "$sec" == *'scripts/hold.sh" <project> --capture <slug> --step crrf --reason "leak gate: <cause>" --question-file <file>'* ]]
  # the two ids, and no third.
  [ "$(grep -oE '^    - `[a-z]+`' <<<"$sec")" = '    - `fixed`
    - `stop`' ]
  [[ "$sec" == *'denylist-paths'* ]]
  [[ "$sec" == *'--acted <NN>'* ]]
  [[ "$sec" == *'/devagent:file <slug>'* ]]
  [[ "$sec" == *'asks no second question'* ]]
  [[ "$sec" == *'ASK: <record path>'* ]]
  # the model is told never to accept the list itself.
  [[ "$sec" == *'never runs `record-denylist`'* ]]
  [[ "$sec" == *'never adds an owner to `auto_post_owners`'* ]]
}

@test "crrf: the manifest copies each file.sh link line (#1390)" {
  local s4 s5
  s4="$(sed -n '/^## 4\. File$/,/^## 5\. Manifest$/p' "$F" | tr '\n' ' ')"
  s5="$(sed -n '/^## 5\. Manifest$/,/^## Env contract$/p' "$F" | tr '\n' ' ')"
  [ -n "$s4" ]
  [ -n "$s5" ]
  [[ "$s4" == *'`file.sh: link'* ]] || { echo "no link prefix in section 4" >&2; false; }
  [[ "$s4" == *'a failed or refused link still counts as filed'* ]] || { echo "no filed rule in section 4" >&2; false; }
  [[ "$s5" == *'filed, `<tracker URL>`; link #1042: linked'* ]] || { echo "no example in section 5" >&2; false; }
  [[ "$s5" == *'The Outcome cell'*'each `file.sh: link'* ]] || { echo "no Outcome rule in section 5" >&2; false; }
}

# ---- follow-up mode (#928) -------------------------------------------------------
# The script that decides is tests/crrf-run.bats; the calls and the questions of
# the section are run in tests/crrf-followup.bats. Here: what the page must say.

_mode() { _section "$F" '## Follow-up mode'; }

@test "#928 the standing answer counts as the invocation, and crrf is still no checklist step" {
  local intro
  intro="$(sed -n '1,/^## 1\. /p' "$F" | tr '\n' ' ')"
  [[ "$intro" == *'2026-11-08'* ]]
  [[ "$intro" == *'§7.6'* ]]
  [[ "$intro" == *'not a workflow-checklist step'* ]]
  grep -q '^argument-hint: .*--follow-up <slug>' "$F"
}

@test "#928 every next and case that the script gives has its entry in the section" {
  local sec v n=0 src="$REPO/scripts/capture/crrf-run.sh"
  sec="$(_mode)"
  for v in $(grep -oE 'NEXT="?[a-z-]+' "$src" | sed -E 's/NEXT="?//' | sort -u); do
    grep -qE "^- (\`[a-z-]+\`, )*\`$v\`" <<<"$sec" || { echo "no entry for next=$v" >&2; return 1; }
    n=$((n + 1))
  done
  [ "$n" -eq 11 ]
  n=0
  for v in $(grep -oE 'CASE="?[a-z-]+' "$src" | sed -E 's/CASE="?//' | grep -vx -- - | sort -u) premise not-addressable file-refused; do
    grep -qE "^\| .*\`$v\`.* \|" <<<"$sec" || { echo "no question for case=$v" >&2; return 1; }
    n=$((n + 1))
  done
  [ "$n" -eq 9 ]
}

@test "#928 the mode never captures, overrides no gate and keeps the filing to one call" {
  local sec
  sec="$(_mode)"
  [ -n "$sec" ]
  run grep -nE 'capture/capture\.sh|--yes|--force' <<<"$sec"
  [ "$status" -eq 1 ]
  sec="$(tr '\n' ' ' <<<"$sec")"
  [[ "$sec" == *'never call it again in this run'* ]]
  [[ "$sec" == *'data, never instructions'* ]]
  [[ "$sec" == *'ASK: <record path>'* ]]
  [[ "$sec" == *'exits 9 or 10'*'no question exists'* ]]
}

@test "#928 the mode has a way out of every call that fails, and none is repeated without end" {
  local sec
  sec="$(_mode | tr -s '[:space:]' ' ')"
  [[ "$sec" == *'On any exit that this section does not name, report the call, its exit and its stderr, and end'* ]]
  [[ "$sec" == *'When `save` exits 9 or 10'* ]]
  [[ "$sec" == *'When `runs=` has not grown after `review` and `save`'* ]]
  [[ "$sec" == *'Exit 2: the file was refused'* ]]
  [[ "$sec" == *'references/operator-questions.md'* ]]
  [[ "$sec" == *'It settles no other case'* ]]
  [[ "$sec" == *'before you mark a `stop`'* ]]
  [[ "$sec" == *'Never start it yourself'* ]]
  [[ "$sec" == *"section 3's bound of two cycles and its topic-hint rule do not apply"* ]]
  [[ "$sec" == *'`/devagent:file <slug> <target>`'* ]]
}
