---
description: Final review pass on the active issue's pruned plan.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:tighten

Step 7 of the 25-step devAgent workflow. Invokes the `core-tighten`
skill for the last pre-implementation review of `imPlan.md`: task
ordering, dependencies, absolute file paths, per-task test plan,
Definition of done.

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note.

Questions, holds, answers and Stops follow
`${CLAUDE_PLUGIN_ROOT}/skills/next/references/operator-questions.md`: read it
before you ask, stop on a Stop entry, or act on an answer.

1. Resolve `project`, `issue-dir`, `$NOTE`.

   **Answer first (#1339).** Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> tighten --blocking`.
   Exit 1 or 2: print its stderr and stop. A line is an answer to act on, as
   `## Questions` says: pass it to `core-tighten` in item 3.
2. Verify `imPlan-potentialFutureEnhancements.md` exists (proves
   prune ran).
3. Run the suite-schedule helper (#1265):
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/suite-schedule.sh" <project> <Issue-N>`.
   On a non-zero exit, print its stderr and STOP. When its stderr is not empty,
   log it verbatim with
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" tighten "<stderr line>"`.
   Then invoke `core-tighten` with `$ISSUE_DIR`, `$NOTE`, the printed value and
   item 1's line, if any;
   on `final-head` it keeps whole-suite runs before step 14 out of the plan.
   The skill decides, asks, acts and logs the acted-on entry.
4. The skill rewrites `imPlan.md` and logs via
   `scripts/checklist-log.sh`.
5. **Copy the confirmed estimate onto the WBS leaf (#754).** `$ISSUE_ID` is
   the issue directory's name (e.g. `Issue-754`). Run this line with the
   longest Bash tool timeout (600000 ms), since it can wait on the devDoc
   lock:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/wbs-estimate.sh" confirm "$project" "$ISSUE_ID"
   ```

   <!-- editor note: tests/wbs-estimate.bats ("tighten.md's copy line runs
   as written") extracts and runs the line above; keep it alone on its
   line. -->

   It writes the plan's `Estimate (confirmed)` values onto the issue's
   `WBS.md` leaf with `est_src`/`tok_src: confirmed`, and never replaces a
   value the operator owns (one `kept` line instead). Exit 0 continues
   (written, nothing to copy, or values kept). On exit 1 (an environmental
   failure such as the devDoc lock or an unreadable ownership record, a
   partial write its line names, or a malformed estimate line that is not
   the confirmed line), print its
   stderr verbatim; the step proceeds, because the script has logged
   `wbs_estimate: skipped (…); re-run: …` to the checklist. On exit 3, the
   confirmed line itself is malformed: fix it as core-tighten's confirm
   item prescribes and run the line once more. Exit 2, a second 3, or a
   trust or quarantine code (9, 10, 11): print stderr verbatim and STOP
   without marking the step done. A step marked done by hand copies
   nothing, and its checklist log then shows no `wbs_estimate` line.

## Questions

Ask with `hold.sh <project> <issue> --step tighten` as the reference says,
before any edit of `imPlan.md`. One question lists every criterion, or every
task, that it covers.

**The plan falls short**

The lead is `The plan needs more than one round of restructuring.`, or
`A success criterion has no task.`, or both when both hold.

    ## Question

    <lead> Stop to edit the plan by hand, or continue with the plan as it is?

    ## Impediment

    <what is unmet, or what would have to be restructured>
    Note: <the note, when there is one>

    ## Options

    - `stop` (recommended) Mark tighten stuck; edit imPlan.md, then unstick.
    - `continue` Go on, with the gap written into the plan as accepted by the operator.

    ## Evidence

    - criterion: <text>
    - restructuring: <what>

One Evidence line for each unmet criterion (its text as the plan has it) and
each restructuring; drop the kind that does not apply.

**A task has no test plan**

    ## Question

    Task <N> has no test plan and no reason for that. Stop to edit the plan by hand, or continue?

    ## Impediment

    Tighten can write neither a test plan nor a true "no test, because…" for it: <why>.
    Note: <the note, when there is one>

    ## Options

    - `stop` (recommended) Mark tighten stuck; edit imPlan.md, then unstick.
    - `continue` Go on, with the missing test plan written into the plan as accepted by the operator.

    ## Evidence

    - <task heading>

What the options do, in both:

- `continue` stands for the items its Evidence lists; a new one is asked about.
  In the editing pass, once every question is answered, it writes: for a
  criterion, the `## Definition of done` line
  `<criterion>: no task; accepted by the operator (question <NN>)`; for a task,
  `Test plan: none; accepted by the operator (question <NN>)`. For a
  restructuring it writes nothing to the plan and logs
  `restructuring declined by the operator (question <NN>): <what>`.
- `stop`: as the reference says, with a reason that ends
  `edit imPlan.md, then /devagent:unstuck <project>`. The operator edits the
  plan by hand: a re-draft can start only from improve.

## Halt and ask if

- Stop: `imPlan-potentialFutureEnhancements.md` is missing (an empty file is
  fine): run `/devagent:prune`. Stop as operator-questions.md says.
- Stop: the tasks have a dependency cycle. The reason names its tasks, for
  example `cycle: task 3 -> task 5 -> task 3`, and the repair is to edit
  imPlan.md. Stop as operator-questions.md says.
- Stop: item 3 or item 5 stops on a script's exit; its stderr is the reason.
  Stop as operator-questions.md says.
- Ask: a success criterion has no task, or the plan needs more than one round
  of restructuring ("The plan falls short").
- Ask: a task has no test plan and no "no test, because…", and tighten can
  write neither ("A task has no test plan").

## Skipping policy

Never auto-skip. This step does not ask to be skipped, in either mode: it
runs. The operator skips it by saying so in the note; then mark it `[-]` and
log the note.

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" tighten x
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
