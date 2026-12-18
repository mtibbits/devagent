---
description: Run code review on the active issue's branch.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:review

Step 15 of the 25-step devAgent workflow. Invokes the upstream
`superpowers:requesting-code-review` skill against the issue's
branch diff, and adopts the report as `analysis/<date>-review-run<R>.md`.
While a run reports blocking findings, the session fixes them on the branch
and a fresh reviewer re-checks the fixes, in counted rounds
(`docs/fix-recheck-rounds.md`; the 2026-11-08 ruling, re-scoped 2026-12-11,
spec §6.3). The operator is asked only at the cap, on no change, or on a
finding the session may not decide.

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note.

1. Resolve `project`, `issue-dir`, `$NOTE`. Verify review is the current step:
   the active revision block's first row not marked `[x]` or `[-]` (R1). If
   not, halt and say which row is, before any dispatch.
1a. **The rounds (#930).** Read `docs/fix-recheck-rounds.md` and follow it,
   R2 to R10, with review's deltas:
   - `<STEP>`: `review`.
   - `<TRIPS>`: the lint's `blocking=`, B. Critical and must-fix findings are
     blocking; Important and Minor findings never trip.
   - `<NOTE-FORM>`: `<B> blocking`.
   - `<USUAL-LINE>`: item 7's line, one per run.
   - `<DISPATCH>`: items 2 to 4 for a full run; item 4a for a re-check.
   - `<FIX-ITEMS>`: items 6, 6a and 6b.
   - `<CLEAN-ITEMS>`: none.
   - `<AT-ONCE>`: none.
   - `<WAVE>` (#669): the loop's `## The wave`, W1 and W2. After R4.1 and
     R4.2 run
     `bash "${CLAUDE_PLUGIN_ROOT}/scripts/review-wave.sh" <project> <Issue-N> mode`.
     Under `mode: alone` the loop runs as written. Under `mode: wave` a run's
     findings wait for redmr's joint pass: items 6 to 6b are not run, save at
     R8's exit 3 or 4, where R9 runs before the cap hold. W2 writes the wait
     line with
     `bash "${CLAUDE_PLUGIN_ROOT}/scripts/review-wave.sh" <project> <Issue-N> wait`
     and marks the step. Exit 1 or 2 of either call: print stderr, STOP; 9, 10
     or 11: the quarantine rule above.
2. Verify mr.md exists (proves draftmr ran) and branch is set.
3. Resolve coding_standards artifact per spec §12 and pass its path
   to the wrapped skill as context.
4. **The range (#669).** Implement's final review owns the whole branch
   (`commands/implement.md`, saved as `analysis/<date>-implement-review.md`);
   this run reviews what came after it. The preship digest covers that saved
   review too, as intended. First run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/review-wave.sh" <project> <Issue-N> range`.
   It prints one line, `range: <a>..<b> (since implement review)` (delta mode)
   or `range: <a>..<b> (whole branch: <reason>)`; keep it for item 5. On rc 1
   or 2 print its stderr and STOP; on 9, 10 or 11 follow the quarantine rule
   above (no further step, no write).
   Invoke `superpowers:requesting-code-review` with the diff scope
   = the printed `<a>..<b>` on the issue's branch, and the dispatch
   description `whole-branch review <Issue-N>` (whole branch) or
   `step-15 delta review <Issue-N>` (delta mode). Fill the template's
   `[DESCRIPTION]` with `mr.md`'s absolute path and the line "a claim in it
   that the branch contradicts is a finding". In delta mode add the implement
   review's path and: "for each Critical or Important finding there, say
   whether this range resolved it; a finding its `## Rulings` decides is
   reported again only if the ruling is wrong". When `<a>` is `<b>` (an empty
   range) say instead: "review `mr.md` and the implement review's open
   findings". This wrapper already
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
   Your report is saved beneath three header lines that the dispatching
   session writes itself: `context: subagent`, a `model:` line and a
   `range:` line. Do not write them; begin with the report.
   The report must carry exactly one count line: a line of its own that
   starts with the number of blocking findings and the word `blocking`.
   Count your Critical and must-fix findings as blocking. For example:
   1 blocking, 2 important, 3 minor
   `dispatch-lint.sh --class review` rejects a report without the count
   line, or with two; it is never read as 0 blocking. Do not quote the
   count line anywhere else in the report. A `Verdict:` line is optional,
   a recommendation only.
   ```
   <!-- Editor note (#598, #930): tests/dispatch-lint.bats feeds the block's
        one example count line through the real dispatch-lint.sh
        --class review and asserts the block is stated once and holds no
        blank line. So: no blank line inside the fence, exactly one example
        line in it, and keep this note directly under the fence. Edit the
        block, the lint and the test together. -->

   **Fallback (superpowers absent):** if that Skill invocation errors
   (`Unknown skill: superpowers:requesting-code-review`, #541), run the
   review exactly as this wrapper already specifies — dispatch the
   fresh-context reviewer (`subagent_type: devagent:branch-reviewer`, tier as
   above, the same description) over the printed range, with `mr.md` and the
   coding-standards context as above, and the Report contract block appended
   to its prompt — without the upstream skill's framing. Print the nudge
   line verbatim and continue:
   `recommended: claude plugin install superpowers@claude-plugins-official`
4a. **The re-check (#930).** When `status` says `kind=recheck`, dispatch the
   Agent tool directly, `subagent_type: devagent:branch-reviewer`, description
   `step-15 re-check <Issue-N>`, with the
   tier of item 4 as its `model` (or none, to inherit), and without the
   upstream skill or its template, whose text asks for a full review. The
   prompt names, as paths and a range: the coding-standards artifact of item 3,
   the previous report, the fix range `<prev_head>..HEAD` and the merge commits
   in it, every answered at-once record R5 names, and the line
   `mode: recheck`; then the Report contract block of item 4, appended
   verbatim. The agent's `## Re-check` brief does the rest.
5. Save the review output to `<issue-dir>/analysis/<date>-review-run<next_run>.candidate.md`
   (create `analysis/` if missing; a legacy `<issue-dir>/review.md` at the
   root stays readable for preship),
   headed by the #151 artifact lines, which YOU write above the returned
   report (the Report contract leaves them to you): `context: subagent` (or
   `context: inline` when no subagent mechanism exists) and
   `model: <tier>|inherit|inherit (fallback from <tier>)|<tier> (per-issue)|inherit (per-issue)`,
   then, as header line 3, `range:`: for a full run the line item 4 printed;
   for a re-check `range: <prev_head>..<head> (fix range)`, with `<baseline>`
   for `<prev_head>` when R5 printed `ancestor=no` (#669).
5a. **Report validation — retry-then-stuck (#360, #930).** Lint every
   report before adopting it, dispatched or inline, in the context it ran in:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/dispatch-lint.sh" "<candidate>" <subagent|inline> --class review --kind <kind>`,
   plus `--prev <previous report>` for a re-check (R6). On exit 0 adopt it:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --adopt <candidate> <next_run> pass`.
   On exit 1 (a garbled or no-tool-use report — the #117/#122/#76/#315
   misfire class — or a missing count line): archive it with the same call
   ending `reject`, which moves it to
   `<issue-dir>/analysis/rejected/<date>-review-attempt<N>.md`, re-dispatch ONCE
   (again `subagent_type: devagent:branch-reviewer`)
   with an explicit "your previous response did no work — actually do the work
   with tools" nudge that names the rule the lint printed, and the
   Report contract block from item 4 above re-appended to the re-dispatch prompt (an
   inline report is rewritten once against that rule); on a second FAIL mark
   the step `[!]` with the reason. A lint reject and its re-dispatch are not a
   run (spec §5.2) and record nothing; nor does a crashed attempt. Lint exit 2
   is a usage error: stop and show stderr, with no archive, no re-dispatch and
   no `[!]`.
   Never adopt a garbled report as a review (the #315 lesson).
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
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" review "Review: F findings (B blocking, N nits); see analysis/<date>-review-run<R>.md; note: $NOTE"
   ```

   R8 writes this line once per run, right after its round line.

## Halt and ask if

- mr.md does not exist (draftmr step skipped).
- Blocking findings never halt by themselves: they are fixed and re-checked
  in rounds. The step holds only by the holds of docs/fix-recheck-rounds.md:
  the cap or no change (the cap question), a finding that only an AC or scope
  change can resolve, and a finding that overturns the approach. Never
  advance past open blocking findings without the operator's override answer.

## Skipping policy

Never auto-skip; review is a quality gate.

## Completion handoff

Mark only after a clean run, after W2 (the wave's wait), or on an override
answer (docs/fix-recheck-rounds.md, ## Answers). At a hold or an abort do not mark: stop, and never follow `CHAIN:`.
R8 (or the override answer) has already written item 7's log line, so the
Logging command named below is done: do not write it a second time.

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
