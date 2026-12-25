---
description: Execute the active issue's plan task-by-task.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:implement

Step 9 of the 25-step devAgent workflow. Invokes the upstream
`superpowers:executing-plans` skill against `<issue-dir>/imPlan.md`.

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project> <issue>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note. After a matching dispatch the token is already the full id: act on it without that call.

Questions, holds, answers and Stops follow
`${CLAUDE_PLUGIN_ROOT}/skills/next/references/operator-questions.md`: read it
before you ask, stop on a Stop entry, or act on an answer.

1. Resolve `project`, `issue-dir`, `$NOTE`.

   **Answer first (#1339).** Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> implement --blocking`.
   Exit 1 or 2 is a Stop (`## Halt and ask if`). A line: act on that answer as
   `## Questions` says, after items 2 and 3; a text answer is followed as
   written.
2. Verify the branch step has completed. Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`
   (`<Issue-N>` is the issue directory's name), which prints the issue's tree,
   branch and baseline. A non-zero exit is a Stop (`## Halt and ask if`), with or
   without a branch row. Then `branch=` must not be empty, and must equal what
   `git -C "<tree>" rev-parse --abbrev-ref HEAD` prints. If not, halt — UNLESS the
   issue's ACTIVE revision block (the last `## Revision N` in
   `checklist.md` — after a #537 retier, earlier blocks may carry rows
   the current tier omits) contains no branch row (step 8), as in the
   oneshot checklist.
   A prerequisite whose producing step is absent from the issue's checklist is N/A, not a halt
   (branch produces the branch): with no branch step, implement acts as an
   operational one-shot on the current tree, and must leave that tree with
   no unpublished change — on the base branch, no commits beyond
   `default_baseline`, no uncommitted paths — which `scripts/oneshot-zerodiff.sh`
   checks and cleanup (24) refuses on (#595). "Must produce no repo diff" is not
   the form: a shared tree cannot attribute a diff to one issue.
3. Verify `imPlan.md` has a `## Definition of done` section (proves
   tighten ran). If absent, halt — UNLESS the active revision block
   contains no draft row (step 2): the producing step is absent, so the
   check is N/A (draft produces imPlan.md); the issue body's
   `## Proposed behavior` and acceptance criteria are then the work
   statement. The check is also not applicable when the active revision
   block contains no tighten row (step 7), as in the starter checklist:
   tighten produces the Definition of done, so the plan's tasks and the
   issue's acceptance criteria are the work statement. An active block
   with a tighten row (standard, perf) still halts here.
4. Invoke `superpowers:executing-plans` with `$ISSUE_DIR/imPlan.md`
   as the plan path, under the **Tree and finish rules** below
   — UNLESS the active revision block contains no draft
   row (step 2): there is no imPlan.md, so skip the executing-plans
   dispatch and execute directly against the issue body (per item 3's
   no-draft carve-out). Pass `$NOTE` as additional context the executor
   should consider (e.g., "skip task 4 — already merged upstream").

   **Fallback (superpowers absent):** if that Skill invocation errors
   (`Unknown skill: superpowers:executing-plans`, #541), execute
   `$ISSUE_DIR/imPlan.md` directly: task-by-task in plan order, running
   each task's stated test/verify steps before moving on, one signed-off
   commit per task (`git commit -s` — the same granularity the wrapped
   skill defaults to); items 5–6 of this command apply unchanged. Print
   the nudge line verbatim and continue:
   `recommended: claude plugin install superpowers@claude-plugins-official`

   **Tree and finish rules (#1153).** These rules hold on
   `superpowers:executing-plans`, on a switch to
   `superpowers:subagent-driven-development`, and on the no-draft direct
   path. They are the operator's declared worktree preference, set through
   devagent's `use_worktree` and, where the checklist has one, the branch
   step. Follow them without asking.

   - **Work in the issue's recorded tree.** That tree is the
     `tree=` line of item 2's call.
     When the active revision block has a branch step (8), it has already
     checked the issue branch out there; without one, work on the current
     tree as item 2 says. Worktree preference: work in place. Do not
     create or enter any other worktree: no `EnterWorktree`, no
     `git worktree add`, no subagent dispatched with worktree isolation,
     and no question asking whether to create one. devagent's own scripts
     are exempt, such as born-red.sh's ephemeral baseline tree. If
     `superpowers:using-git-worktrees` loads, report that you are working
     in place in the recorded tree, and go on.
   - **Leave the branch to devagent.** Do not run
     `superpowers:finishing-a-development-branch`. Do not merge the issue
     branch, push it, delete it or open a PR from it: devagent's ship and
     mergemr steps integrate it, where the checklist has them. When the
     active revision block has no branch step (8), a push, merge or PR that
     the issue body names as the work is that work, not branch
     integration. At the executing skill's Finish stage, report its result, then continue with item 6
     and this command's Completion handoff in the same turn; do not end
     the turn at the skill's report.
   - **Suite schedule (#1265).** Run
     `bash "${CLAUDE_PLUGIN_ROOT}/scripts/suite-schedule.sh" <project> <Issue-N>`.
     When its stderr is not empty, log it verbatim with `checklist-log.sh`. A
     non-zero exit keeps today's behaviour and logs
     `suite_schedule: helper failed (rc <n>); every-commit behaviour`.
     The rule applies when the helper prints `final-head` and the active
     revision block has a draftmr row (step 14) that is not `[-]`
     (`checklist_active_step_state_by_name <checklist> draftmr`). Then this step
     runs no full suite, whatever asks for it: a plan written before this rule,
     `executing-plans`' closing run, or the implementer prompt that
     `subagent-driven-development` dispatches. In each such dispatch, replace
     that prompt's "run the full suite once before committing" line with this
     rule. What runs instead is the plan's targeted tests and the affected
     tests (`docs/affected-tests.md`): each task uses its own files, and only
     the closing request uses the plan's files. Draftmr's run satisfies the
     closing request. A red result is a failing test: fix it before the next
     task. An explicit operator request (a `$NOTE`, or one typed in this
     session) still runs the full suite. With no draftmr row, or one marked
     `[-]`, behaviour is as today.
5. Implementation happens task-by-task per the wrapped skill's
   conventions. Each task gets its own commit per executing-plans
   defaults.
6. On full completion, append a single summary log entry:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" implement "Plan implemented: N tasks done, F files changed, all tests pass; note: $NOTE"
```

   Under the Suite schedule rule above, drop `all tests pass` and put the
   affected-tests clause of `docs/affected-tests.md` before `; note:`, for
   example `Plan implemented: N tasks done, F files changed; affected tests at <sha7>: <test files> (green); whole suite deferred to draftmr (suite_schedule: final-head); note: $NOTE`.

## Questions

Ask with `hold.sh <project> <issue> --step implement` as the reference says.

**A task fails**

This is also the question when the executing skill or its subagent says to
stop and ask about a task.

    ## Question

    Task <N> fails and this step cannot fix it. Stop, or try it once more?

    ## Impediment

    <what fails, and what was tried>
    Finished tasks: <each task and its commit>. Left uncommitted: <paths, or none>.
    Note: <the note, when there is one>

    ## Options

    - `stop` (recommended) Mark implement stuck.
    - `retry` Try the task once more.

    ## Evidence

    - <task heading>
    - <failing command>
        <the last lines of its output>

The failed work stays in the tree. Neither answer stands: each covers one stop
or one attempt.

- `retry`: start at the failed task, in the tree as it is, with the question's
  Impediment as the starting point. Do not repeat a finished task. Then
  log the acted-on entry when the attempt ends, passed or failed, and before
  any new question. When it passes, go on with the next task; when it fails,
  ask again with the new failure.
- `stop`: as the reference says; the tree stays as it is.

## Halt and ask if

- Stop: the working tree is not on the issue's branch **and** the active
  revision block contains the branch step (8): check the issue's branch out in
  its recorded tree, or run `/devagent:branch`. Stop as operator-questions.md
  says.
- Stop: `imPlan.md` lacks Definition of done **and** the active revision block
  contains the draft step (2) **and** the tighten step (7). With no
  tighten row (e.g. starter) the check is not applicable; an active block
  with a tighten row (standard, perf) still halts. Run `/devagent:tighten`.
  Stop as operator-questions.md says.
- Stop: a Workflow item stops on a script's exit; its stderr is the reason. A
  trust or quarantine code is the first paragraph's, not this entry's. Stop as
  operator-questions.md says.
- Ask: a task fails and this step cannot fix it ("A task fails").

## Skipping policy

Never auto-skip a task on your own: a task is left out only when the note names
it (Workflow item 4). At the step level, never auto-skip implement itself —
without code change the rest of the pipeline is meaningless. This step does
not ask to be skipped, in either mode: it runs. The operator skips it by saying
so in the note; then mark it `[-]` and log the note.

## Commit discipline

Per-task commits (Workflow item 5 above) are the norm. Two rules make
commit (12) and ship (18) safe:

- `git add` NEW files in the same task commit that creates them; an
  untracked file that never gets added ships an incomplete PR (#25's
  failure class).
- Leave nothing uncommitted at the end of this step. The commit step
  (10) verifies everything is on the branch — it succeeds as a no-op
  when per-task commits already captured all work, and fails loudly
  on a dirty tree. Analyze (13) then runs against the committed work;
  post-analyze fixes are new signed-off commits (squash-on-merge
  absorbs the noise — spec §11).

## Completion handoff

First, **record the in-scope manifest** — only when the active project sets
`commit_autostage=true`, run record-scope so step 12's #251 autostage can stage
exactly this issue's edited files with no hand-written `.devagent-scope`. It is a
no-op for projects without `commit_autostage=true`, and it preserves an
operator-authored `.devagent-scope` (it only regenerates manifests it created).
`$ISSUE_ID` is the issue directory's name (e.g. `Issue-42`), the issue resolved in
item 1, so a named issue's work is recorded for that issue, not the active one (#1098):

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/record-scope.sh" "$project" "$ISSUE_ID"
```

Next, **run the born-red check** — only when the active project sets
`born_red=true`, run born-red so each NEW test is proven to fail at
`baseline_sha` before it can be committed (#362). It runs the new-test set in an
ephemeral worktree at baseline (never mutating your tree) and writes
`<issue-dir>/analysis/<date>-born-red.txt`. A **nonzero exit means FLAGGED** — a
new test was green at baseline (never-red / vacuous); fix it to fail without the
change, or allowlist it with a reason in `<issue-dir>/.devagent-born-red-allow`,
before marking this step. No-op for projects without `born_red=true` (and for
non-bats/pytest work). commit.sh (step 12) also hard-blocks on a FLAGGED artifact.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/born-red.sh" "$project" "$ISSUE_ID"
```

Then **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" implement x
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
