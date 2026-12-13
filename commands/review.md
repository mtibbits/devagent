---
description: Run code review on the active issue's branch.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:review

Step 15 of the 25-step devAgent workflow. Invokes the upstream
`superpowers:requesting-code-review` skill against the issue's
branch diff. Produces a review report that the operator addresses
before the red-team step (14).

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note.

1. Resolve `project`, `issue-dir`, `$NOTE`.
2. Verify mr.md exists (proves draftmr ran) and branch is set.
3. Resolve coding_standards artifact per spec §12 and pass its path
   to the wrapped skill as context.
4. Invoke `superpowers:requesting-code-review` with the diff scope
   = `baseline_sha..HEAD` on the issue's branch. This wrapper already
   dispatches a fresh-context subagent; per #151, resolve the model
   override first —
   `tier="$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/step-model.sh" <project> 15 || true)"`
   — and pass it on the dispatch (omit when empty ⇒ inherit the session
   model; if the tier is unavailable, retry once with no override and
   record the degradation in the artifact header). A per-issue
   `.devagent-step-models` marker (#291) may supply the tier — a stderr
   `per-issue` provenance line means record the `(per-issue)` header
   form. A nonzero exit WITH an error on stderr (stderr WITHOUT a
   `per-issue` provenance line) is a bad marker: STOP and fix or remove
   it — do NOT dispatch on inherit.

   **Reviewer agent (#1222).** Dispatch the reviewer with the Agent tool,
   `subagent_type: devagent:branch-reviewer`, passing the tier above as its
   `model` (or no `model`, to inherit). This overrides the upstream skill's
   line that says to dispatch a `general-purpose` subagent, and the
   `Subagent (general-purpose):` header of its template: fill only the text
   under the template's `prompt: |` into the Agent prompt, but never dispatch
   it as `general-purpose`.

   **Report contract — put it IN the dispatch prompt (#598).** Step 5a
   lints the saved report, and the reviewer never reads this file, so it
   can meet the lint first-pass only if the prompt it receives states the
   contract. The upstream skill has you fill its reviewer template into
   the dispatch prompt; append the lines INSIDE this fence (without the
   fence markers or this list's 3-space indent), verbatim, to the end of
   that prompt:

   ```text
   ## Report contract (devAgent) — in addition to any output format above
   Your report is saved beneath two header lines that the dispatching
   session writes itself: `context: subagent`, then a `model:` line. Do
   not write them; begin with the report.
   The report must carry at least one verdict signal from this set, the
   full set `dispatch-lint.sh --class review` accepts:
   - a whole-word token: `SHIP`, `SHIP-WITH-NITS`, `FIX-BEFORE-SHIP`,
     `NO-SHIP`, `PASS`, or `FAIL`;
   - a count line that starts with a number followed by the word
     `blocking` (count your Critical, must-fix, findings as blocking),
     e.g. `1 blocking, 2 important, 3 minor`;
   - a `## Blocking` section header;
   - a line that begins `Verdict:`.
   Simplest: end the report with a count line and a `Verdict:` line that
   names one of the tokens above.
   ```
   <!-- Editor note (#598): tests/dispatch-lint.bats derives the lint's
        --class review signal set and asserts that the block above names
        exactly that set, in backticks, in one blank-line-free paragraph,
        once in this file. So: no blank line inside the fence; keep this
        note directly under the fence (no blank line between them), and
        never spell the signal tokens, or the section-header, verdict-line
        and digit-led count-line literals, in this note: the test would
        read them here instead of in the block. Edit the block and the
        test together. -->

   **Fallback (superpowers absent):** if that Skill invocation errors
   (`Unknown skill: superpowers:requesting-code-review`, #541), run the
   review exactly as this wrapper already specifies — dispatch the
   fresh-context reviewer (`subagent_type: devagent:branch-reviewer`, tier as
   above) over `baseline_sha..HEAD` with the
   coding-standards context and the Report contract block above appended
   to its prompt — without the upstream skill's framing. Print the nudge
   line verbatim and continue:
   `recommended: claude plugin install superpowers@claude-plugins-official`
5. Save the review output to `<issue-dir>/analysis/YYYY-MM-DD-review.md`
   (**canonical location**; `<issue-dir>/review.md` at the root is accepted
   legacy — some recent issues wrote it there. #360: prefer `analysis/` going
   forward; statusreport surfaces a `context: inline` report from either place),
   headed by the #151 artifact lines, which YOU write above the returned
   report (the Report contract leaves them to you): `context: subagent` (or
   `context: inline` when no subagent mechanism exists) and
   `model: <tier>|inherit|inherit (fallback from <tier>)|<tier> (per-issue)|inherit (per-issue)`.
5a. **Report validation — retry-then-stuck (#360).** When the review ran
   DISPATCHED, validate the artifact before adopting it:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/dispatch-lint.sh" "<review artifact>"
   subagent --class review`. On FAIL (a garbled / no-tool-use report — the
   #117/#122/#76/#315 misfire class): archive the reject to
   `<issue-dir>/analysis/rejected/<date>-review-attempt<N>.md`, re-dispatch ONCE
   (again `subagent_type: devagent:branch-reviewer`)
   with an explicit "your previous response did no work — actually do the work
   with tools" nudge and the Report contract block from item 4 above
   re-appended to the re-dispatch prompt, and on a second FAIL mark the step
   `[!]` with the reason.
   Never adopt a garbled report as a review (the #315 lesson). Inline runs skip
   the lint.
6. **Commit applied fixes (#148).** If addressing review findings
   modified (or added) any tracked file in the project source repo —
   the issue branch — `git add` the files and `git commit -s` them
   BEFORE marking the step. A new signed-off commit, not an amend:
   the review-fix delta stays auditable. All source-repo work is
   committed as of step 12; from this step on,
   uncommitted fixes are a defect — ship.sh (18) refuses to push when
   tracked files are modified. Devdoc artifacts (analysis/, mr.md) are
   NOT committed here; they are committed with the issue folder at ship and
   again at cleanup, under `commit_devdoc`.
6a. **Re-stamp the Evidence block (#894), only when this step committed.**
   (Under `suite_schedule = "final-head"`, item 6b says when this item is
   deferred.) Any commit made during this step (a fix, a merge-forward) moves HEAD past the
   suite-count artifact, so mr.md's `suite:` line names an old SHA. Re-measure,
   then re-stamp, in the environment the project's suite runs in (README
   "Running the test suite"). After a merge-forward, run `rebaseline.sh` before
   the re-stamp, so `baseline_sha` names the new merge base and the diff the
   later steps read is the branch's own (#885; it refuses an ambiguous or
   backwards base and says why):

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/rebaseline.sh" <project> <Issue-N>   # merge-forward only
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/run-suite.sh" <project> <Issue-N>
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/evidence-stamp.sh" <project> <Issue-N>
   ```

   A stamp from another environment's artifact needs `--attest-tree`, gathered as
   `agents/preship-verifier.md` describes for `TREE UNATTESTED`. If the stamper
   refuses, follow its printed remedy; never edit the three lines by hand. No commit:
   skip this item, because the block is still current.
6b. **Deferred under final-head (#1265).** Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/suite-schedule.sh" <project> <Issue-N>`
   and log its stderr verbatim when it is not empty. 6a is deferred when it
   prints `final-head` and the active revision block (the last `## Revision N`)
   has a redmr row (step 16) that is neither `[x]` nor `[-]`
   (`checklist_active_step_state_by_name <checklist> redmr`). Then:
   - after a fix commit, run and log that commit's affected tests
     (`docs/affected-tests.md`), and fix a red one before the next commit;
   - after a merge-forward, run `rebaseline.sh` at once, and let its tests wait;
   - the suite and the stamp wait for redmr item 7b.

   Otherwise run 6a: under every-commit, an ignored opt-in, no step 16, or step
   16 `[-]`. A non-zero helper exit also runs 6a, and logs
   `suite_schedule: helper failed (rc <n>); every-commit behaviour`.
7. Log:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" review "Review: F findings (B blocking, N nits); see analysis/YYYY-MM-DD-review.md; note: $NOTE"
   ```

## Halt and ask if

- mr.md does not exist (draftmr step skipped).
- The wrapped skill returns blocking findings — do not silently
  advance. Surface the findings and let the operator decide whether
  to address, mark `[!]` stuck, or override.

## Skipping policy

Never auto-skip; review is a quality gate.

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" review x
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
