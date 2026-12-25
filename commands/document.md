---
description: Record actual work versus the plan for the active issue.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:document

Step 11 of the 25-step devAgent workflow. Invokes the
`core-document-actual-work` skill to write
`<issue-dir>/actualWork.md`.

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project> <issue>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note. After a matching dispatch the token is already the full id: act on it without that call.

Questions, holds, answers and Stops follow
`${CLAUDE_PLUGIN_ROOT}/skills/next/references/operator-questions.md`: read it
before you ask, stop on a Stop entry, or act on an answer.

1. Resolve `project`, `issue-dir`, `$NOTE`.
2. Verify the issue has a baseline (needed to diff actual against plan). Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`
   (`<Issue-N>` is the issue directory's name). A non-zero exit or an empty
   `baseline_sha=` line is a Stop (`## Halt and ask if`) —
   UNLESS the issue's ACTIVE revision block (the last `## Revision N`;
   earlier blocks may predate a #537 retier) does not contain the branch
   step (step 8), as in the research and oneshot checklists.
   A prerequisite whose producing step is absent from the issue's checklist is N/A, not a halt:
   skip this check, the call included, and proceed without a diff baseline.
3. **Oneshot verify beat — classify the repo footprint (#595).** When
   `checklist.md`'s `Template:` header is `oneshot`, run the boundary check.
   `$project` is the project resolved in item 1; `$ISSUE_ID` is the issue
   dir's basename (e.g. `Issue-595`):

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/oneshot-zerodiff.sh" "$project" "$ISSUE_ID"
   ```

   Record its verdict line in actualWork.md as part of the execution evidence.
   `clean` is the expected answer. `indeterminate` with "on '<branch>', not the
   base branch" is the routine case — the shared tree is on a sibling issue's
   branch; check out the base and re-run. `violated` means the tree carries
   unpublished changes: judge whether this action produced them, and if so
   escalate NOW with `/devagent:revise <project> --retier standard` (restarts
   the issue at draft) rather than at cleanup (24), where the same check refuses
   to close. This beat is ADVISORY — cleanup owns the enforcement.
4. **Suite schedule (#1265).** Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/suite-schedule.sh" <project> <Issue-N>`
   and log its stderr verbatim when it is not empty. A non-zero exit keeps
   today's behaviour and logs
   `suite_schedule: helper failed (rc <n>); every-commit behaviour`. When it
   prints `final-head` and the active revision block has a draftmr row (step
   14) that is not `[-]`, run no full suite, whatever asks for it. If this step
   changes code or tests, run their affected tests (`docs/affected-tests.md`).
   An explicit operator request still runs the full suite.
5. Invoke `core-document-actual-work` with `$ISSUE_DIR` and
   `$NOTE`. The skill reads a recorded answer, gathers every point, asks
   once, acts and logs the acted-on entry. Under item 4's rule, tell it to put the affected-tests clause
   before `; note:` in its log line, ending
   `whole suite deferred to draftmr (suite_schedule: final-head)`.
6. The skill writes actualWork.md and calls `scripts/checklist-log.sh`.

## Questions

Ask with `hold.sh <project> <issue> --step document` as the reference says,
before `actualWork.md` is written. The skill gathers every point first
(`skills/core-document-actual-work/SKILL.md`, Checklist item 2), so there is one
question, however many points there are.

**The record does not match the plan**

    ## Question

    <N> points of the work do not match the plan, or are not shown. Record them as found, or stop?

    ## Impediment

    <what was compared: the tree, the baseline, the tests and the log entries that were read>
    Note: <the note, when there is one>

    ## Options

    - `record-as-found` (recommended) Write each into actualWork.md as what it is: not in the plan, no commit found, or not shown. Nothing is claimed as done.
    - `stop` Mark document stuck; commit, test or edit the plan, then unstick.

    ## Evidence

    - unplanned commit: <sha> <subject>
    - no commit found: <task heading>
    - not shown: <Definition of done item>

One Evidence line for each point, in that order; a kind that has no point is
dropped. The sha has 12 characters, so the line is the same in a later run.
The answer stands for the lines it lists: with a new point, ask again and list
them all.

- `record-as-found`: write each point in these exact marks, and claim nothing
  as done:
  - under `## Summary`, for a task: `[no commit found for this task]`
  - under `## Summary`, for a commit: `- <sha> <subject>: [not in the plan, not explained]`
  - under `## Verification`, for an item: `- <item>: [not shown by the evidence]`,
    without saying whether it was done

  A file with any such mark is not the terse case. No box of `imPlan.md` is
  ticked.
- `stop`: as the reference says.

## Halt and ask if

- Stop: item 2's call exits non-zero or prints no baseline **and** the branch step (8) is present in the
  issue's checklist (do what its `fix:` lines say, or run `/devagent:branch`). If the checklist omits branch
  (research), the baseline is N/A — do not halt. Stop as operator-questions.md
  says.
- Stop: imPlan.md lacks `## Definition of done` section **and** the draft step (2)
  **and** the tighten step (7) are present in the active revision block (run
  `/devagent:tighten`). If the active revision block omits draft (oneshot), the
  producing step is
  absent and the check is N/A — record execution evidence (command output, service-answers
  proof) against the issue body's acceptance criteria instead. If the active
  block has no tighten row (e.g. starter, docs-only, research), tighten
  produces the Definition of done and is absent, so the check is not
  applicable: the plan's tasks and the issue's acceptance criteria are the
  work statement, and the unticked acceptance-criteria boxes in the issue
  body are not a reason to ask. An active block with a tighten row
  (standard, perf) still halts. Stop as operator-questions.md says.
- Stop: a Workflow item stops on a script's exit; its stderr is the reason. A
  trust or quarantine code is the first paragraph's, not this entry's. Stop as
  operator-questions.md says.
- Ask: a commit that matches no task and is not explained, a planned task with
  no commit found, or a Definition of done item that the diff, the tests and
  the log do not show to be met ("The record does not match the plan"). One
  question for all of them. An unticked box alone is not a reason to ask.

## Skipping policy

Never auto-skip; documenting deviations is the entire value of this
step. This step does not ask to be skipped, in either mode: it runs. The
operator skips it by saying so in the note; then mark it `[-]` and log the
note.

## Source-repo stragglers

actualWork.md and wbs.md live in the devdoc, not the project source
repo — this step normally leaves the source tree untouched. If
writing the record surfaced a straggler in the source repo (a file
implement/quality commits missed), `git add` and `git commit -s` it
now. The commit step (12) comes next and verifies everything is
committed; analyze (13) then runs against the committed work.

**Not on a oneshot issue (#595).** The oneshot tier has no commit step (12) to
carry such a commit, and a one-shot that commits has already left its tier —
there is nothing to be a straggler FROM. Do not commit here: run the boundary
check above, and escalate with `--retier standard` if the action really did
change the repo. (Keyed on the `Template:` header, not on the absence of step
12: the research tier omits 12 as well, and this paragraph does not apply to
it.)

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" document x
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
