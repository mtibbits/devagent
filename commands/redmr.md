---
description: Run red-team adversarial review of the MR before shipping.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill, Agent
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:redmr

Step 16 of the 25-step devAgent workflow. The red-team runs in the
`devagent:redteam-reviewer` agent, which cannot write files and carries the
adversarial stance, severity taxonomy, and output contract as its system
prompt; it attacks the MR body and diff using the resolved `redteam_mr.md`
(§12 registry: project paths → devdoc → plugin default). This command resolves
the tier, dispatches, writes the returned report to
`<issue-dir>/analysis/YYYY-MM-DD-redmr.md`, and enforces the blocking gate.

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note.

1. Resolve `project`, `issue-dir`, `$NOTE`.
2. Verify `mr.md` exists.
3. **Dispatch** per the contract below. The checker authors the report and
   returns it; it cannot write files.
4. **Write the returned body VERBATIM** to
   `<issue-dir>/analysis/YYYY-MM-DD-redmr.md` (create `analysis/` if missing).
   Never rewrite the checker's findings in place — triage them, act on them,
   but leave the record as authored.
5. Validate the report (below), then log the finding counts in the
   parser-compatible format from spec §14.4:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" redmr "Red-team: B blocking, M major, m minor, I info (template: $TEMPLATE_PATH); note: $NOTE"
   ```

   The `N blocking` token is machine-parsed by statusreport (`failed_redteam`,
   regex `\d+\s+blocking`) — never reword it; the old template vocabulary
   ("N block") is invisible to that parser.
6. **Refuse silent advance.** If B > 0, do not advance: report the failure and
   tell the operator to address findings before re-running, or mark `[!]`
   stuck via `/devagent:stuck`. Under dispatch the checker only reports
   counts — this gate is yours to enforce.
7. **Commit applied fixes (#148).** If addressing findings modified (or added)
   any tracked file in the project source repo — the issue branch — `git add`
   + `git commit -s` them before marking step 16. A new signed-off commit, not
   an amend (the fix delta stays auditable; amending after a prior ship would
   force-push). ship.sh (18) refuses to push when tracked files are modified.
   Committing here also re-anchors the report to `baseline..HEAD`, so the
   report and the pushed branch cannot diverge (the #101/#102 failure). Devdoc
   artifacts (analysis/, mr.md) are NOT committed here; they are committed with
   the issue folder at ship and again at cleanup, under `commit_devdoc`.
7a. **Re-stamp the Evidence block (#894), only when this step committed** (a fix,
   a merge-forward), so mr.md's `suite:` line names HEAD again. After a
   merge-forward, run `rebaseline.sh` before the re-stamp (#885):

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/rebaseline.sh" <project> <Issue-N>   # merge-forward only
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/run-suite.sh" <project> <Issue-N>
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/evidence-stamp.sh" <project> <Issue-N>
   ```

   The environment, `--attest-tree` and refusal rules are `commands/review.md`
   item 6a's. No commit: skip this item. Under final-head, deferred as
   `commands/review.md` item 6b says.
7b. **Final suite run (#1265).** When
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/suite-schedule.sh" <project> <Issue-N>`
   prints `final-head`, the pass about to mark step 16 `[x]` does this first.
   Log its stderr verbatim when it is not empty. A non-zero exit also runs this
   item, and logs `suite_schedule: helper failed (rc <n>); every-commit behaviour`
   (a current stamp makes it a no-op).
   Run the stamper (`evidence-stamp.sh`) as 6a says: an artifact from another
   environment gets `--attest-tree` first, so a current one is not re-run. If it
   still refuses on the artifact (none, its `head:` not HEAD, `dirty: yes`,
   TREE UNATTESTED after attesting), or the newest
   `analysis/<date>-suite-count.txt` is red (non-zero `notok=`, failed or errors
   count, or `pytest: (error)`), run review.md 6a's procedure. A red final run
   stops step 16 as item 6 does (statusreport's `failed_redteam` will not
   show it). After the adopted report, log, with `<counts>` the artifact's
   `bats:` and `pytest:` lines joined by `; `:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" redmr "final suite run red at <sha7> (<counts>); step 16 not advanced"
   ```

   The operator then picks another pass or `/devagent:stuck`. Whichever of this
   issue and #930 lands second makes this a #930 `round:`.

## Dispatch contract

The shared checking-class dispatch procedure — tier resolution and the rc
exit-code table, the fresh-context path-packaging rule, the artifact-header
model enumeration, the degraded-harness fallback, and the dispatch-lint
retry-then-stuck protocol — is single-sourced in
`docs/checking-dispatch-contract.md` (#528). Read that file and follow it
verbatim, substituting this step's per-step deltas:

- **`<INTRO>`** — Fresh context is what makes the attack real; the model
  override is conditional.
- **`<STEP>`** (canonical step number) — `16`; the main session resolves the
  tier per rung 1 with `bash "${CLAUDE_PLUGIN_ROOT}/scripts/step-model.sh" <project> 16`.
- **`<AGENT>`** (bound agent) — `redteam-reviewer`: rc 0 dispatches the Agent
  tool with `subagent_type: devagent:redteam-reviewer`; rc 3 dispatches the
  Agent tool with an explicit `model: opus` (the wrapper-carried step default)
  and stamps `agent-default (redteam-reviewer)`.
- **`<SKILL>`** (rc-2 fork-prompt skill) — `core-redmr`.
- **`<INPUTS>`** (rung-3 path packaging) — the absolute paths of `mr.md`,
  `imPlan.md`, and `actualWork.md`, plus the diff spec `<baseline_sha>..HEAD`.
- **`<TEMPLATE-RES>`** (rung-3 self-resolution) — the checker resolves the
  red-team template itself via `template.sh --project <project> show
  redteam_mr`.
- **`<CLASS>`** (rung-6 dispatch-lint class) — `--class redmr`.
- **`<REJECT-SLUG>`** (rung-6 rejected-artifact slug) — `redmr`.

## Halt and ask if

- `mr.md` missing.
- The red-team template cannot be resolved (the checker reports this).
- BLOCKING findings — do NOT advance to ship.
- A red final suite run (item 7b) — do NOT mark step 16.
- The checker returns findings it could not classify — surface them un-tagged
  and triage with the operator rather than inventing a severity.

## Skipping policy

Never auto-skip; red-team is an unconditional gate on shipping upstream per
spec §6.3 principle and the operator's principal value prop. If the operator
insists on skipping (private fork-only experimentation, etc.), surface "this
means shipping un-red-teamed; confirm?" and require acknowledgement. Under
final-head (item 7b), a confirmed skip runs review.md 6a's procedure before
marking `-`.

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" redmr x
```

This step marks itself BY NAME, not by number — the row's number differs
between a pre-#558 checklist and a current one, and the name does not.
Use `-` instead of `x` if the step was skipped. Then run the Logging command above (if this
skill/command defines one).

**STOP.** Do not invoke any other `/devagent:*` command on your own.
End your final message with this exact question (substituting the
correct next-step slash command from the checklist):

> Would you like to continue on to /devagent:<next-step-name>?

The next-step name is the first step in the issue's checklist.md not
marked `[x]` or `[-]` -- read that line, take the verb after the
step number, and substitute it into the question.

The only exception: if you were invoked under a `/devagent:next
--auto` or `--through` chain (recognizable because the preceding
turn's tool output contained a `CHAIN: /devagent:next ...` line),
then do NOT ask the question -- instead invoke that exact CHAIN:
command verbatim to continue the chain.

If the operator typed a one-off `/devagent:<name>` directly (no
preceding CHAIN: line), DO ask the question and wait for the
operator's answer. Do not advance even if your internal TODO list
still has steps after this one -- the operator's last explicit
instruction is the authoritative scope.
