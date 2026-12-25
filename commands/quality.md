---
description: Review and tighten code quality on the active issue's branch.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:quality

Step 10 of the 25-step devAgent workflow. Runs two passes on the
changed code:

1. The `simplify` skill (reuse, quality, efficiency review).
2. A coding-standards conformance pass against the project's
   `coding_standards.md`, resolved per the spec §12 artifact registry
   (project paths → `<devdoc>/templates/` → plugin default for `coding_standards.md`).

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project> <issue>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note. After a matching dispatch the token is already the full id: act on it without that call.

Questions, holds, answers and Stops follow
`${CLAUDE_PLUGIN_ROOT}/skills/next/references/operator-questions.md`: read it
before you ask, stop on a Stop entry, or act on an answer.

1. Resolve `project`, `issue-dir`, `$NOTE`.

   **Answer first (#1339).** Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> quality --blocking`.
   Exit 1 or 2 is a Stop (`## Halt and ask if`). A line is an answer to act on, as
   `## Questions` says; a text answer is followed as written. `stop` is acted
   on at once. Any other answer waits for item 4's uncommitted-changes check,
   so that the files a standing `leave-out` lists are known.
2. **Suite schedule (#1265).** Before anything else runs, run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/suite-schedule.sh" <project> <Issue-N>`
   and log its stderr verbatim when it is not empty. A non-zero exit keeps
   today's behaviour and logs
   `suite_schedule: helper failed (rc <n>); every-commit behaviour`. When it
   prints `final-head` and the active revision block has a draftmr row (step
   14) that is not `[-]`, run no full suite, whatever asks for it (simplify's
   reviewers included). Run the affected tests of this step's changes instead
   (`docs/affected-tests.md`), and fix a red one before the next commit. An
   explicit operator request still runs the full suite.
3. Resolve the coding-standards artifact path:
   - `${config.project.<name>.paths.coding_standards}` if set
   - else `<devdoc_dir>/templates/coding_standards.md` if exists
   - else `<plugin_root>/templates/coding_standards.md`
4. **Uncommitted changes (#1339), before the zero-diff gate.** Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --tree`,
   which prints `tree=<dir> head=<sha>`, the issue's recorded tree, then

   ```bash
   git -C "<dir>" status --porcelain --untracked-files=all
   ```

   When either call exits non-zero, that is a Stop (`## Halt and ask if`): do
   not go on to the zero-diff gate.

   Implement commits per task, so each line is a stray edit, or a fix that an
   interrupted quality run left. When a line is not
   in a standing `leave-out` answer (`## Questions`), ask "Uncommitted changes
   at entry" now, before anything is read for review or changed.

   **Zero-diff gate.** Verify the tree is on the issue's branch, then check
   for any change since the baseline SHA. Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`,
   `<Issue-N>` being the issue directory's name. Its `tree=` is `<dir>`, and its
   `branch=` and `baseline_sha=` lines are the issue's own values. A non-zero
   exit is a Stop. An empty `branch=` or `baseline_sha=` is a Stop. Then:

   ```bash
   git -C "<dir>" branch --show-current
   git -C "<dir>" rev-list HEAD "^<baseline_sha>"
   git -C "<dir>" status --porcelain
   ```

   The first must print the `branch=` value; another branch is a Stop. When any
   of the three exits non-zero, that is a Stop too, never a zero diff.

   If the last two are both empty — no commits ahead of baseline and no
   working-tree changes (an artifact-only issue) — there is nothing to
   review. Auto-mark this step `[-]` by name, log, and skip the rest of this
   workflow WITHOUT asking the operator. This mirrors the script-level
   zero-diff guards in commit/ship/mergetoall (#3):

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" quality -
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" quality "auto-skipped: zero diff (artifact-only issue)"
   ```

   Otherwise, continue to the simplify pass.
5. Invoke the `simplify` skill on the changed diff, `<baseline_sha>..HEAD` in
   `<dir>`, and name both in its arguments. Put this reporting
   rule in its arguments, for every reviewer it dispatches: "Return at most
   8 findings, one line each: file:line, the problem, the fix. Quote no
   code." Each reviewer's reply lands in this session and is re-read on every
   later call; Issue-660's four replies came to about 40K characters.
   Under item 2's rule, also put in its arguments: "Do not run the full
   suite; run only the affected tests of a change (`docs/affected-tests.md`)."
   Also put in its arguments: "Do not make a change that reaches a file outside
   the diff: report it as a finding marked `outside the diff`." With files left
   out (item 4), add: "Do not read or change these files: <files>."
6. Read the resolved `coding_standards.md` and check each rule
   against the changed files, less those left out.
7. Apply the fixes inside the diff and commit them (`## Commit your fixes`).
   Then, when simplify reported findings marked `outside the diff`, ask "A
   change outside the diff" once for all of them. The commit comes first:
   otherwise the resumed step would find its own fixes uncommitted.
8. On completion:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" quality "Quality pass: K simplify findings applied, S standards findings applied; note: $NOTE"
```

   Under item 2's rule, put the affected-tests clause before `; note:`:
   `; affected tests at <sha7>: <test files> (green); whole suite deferred to draftmr (suite_schedule: final-head)`,
   or `; affected tests at <sha7>: none (not run); …` for the empty set.

   With files left out, put `; left out: <files>` before `; note:`, and after a
   file that is also in the issue's diff
   `(its committed part was not reviewed)`. When nothing was left to review, K
   and S are 0 and the step is still marked `[x]`, not `[-]`.

## Questions

Ask with `hold.sh <project> <issue> --step quality` as the reference says.

**Uncommitted changes at entry**

    ## Question

    <K> uncommitted paths are in the tree at quality's start. Stop, or leave them out?

    ## Impediment

    Implement commits per task, so these are stray edits in <dir>, or fixes that an interrupted quality run left. Also in this issue's diff: <files, or none>.
    Note: <the note, when there is one>

    ## Options

    - `stop` (recommended) Mark quality stuck.
    - `leave-out` Quality neither reads nor changes these files. Commit, stash or remove them before commit (step 12): it refuses a dirty tree, but commits a file that is staged or listed in .devagent-scope.

    ## Evidence

    - <status line>

One Evidence line for each line item 4 printed, as printed.

- `leave-out`: log the acted-on entry and go on. It stands for the lines it
  lists; with a new line, ask again and list them all. Until the step ends, the
  files are not read, changed or committed, and item 8's log line names them.
- `stop`: as the reference says; no file is touched.

**A change outside the diff**

    ## Question

    <M> simplifications reach files outside the diff. Skip them, or apply them?

    ## Impediment

    Applying them widens the change beyond the issue. So far: <K> simplify findings applied, <S> standards findings applied. HEAD: <sha>.
    Note: <the note, when there is one>

    ## Options

    - `skip` (recommended) Leave them out and add them to imPlan-potentialFutureEnhancements.md.
    - `apply` Make the wider changes.

    ## Evidence

    - <file>: <the change>

One Evidence line for each finding. Each answer stands for the findings it
lists. When HEAD is still the Impediment's commit at the start of the resumed
step, go to item 8 after acting, with the Impediment's counts plus what `apply`
added; else run items 5 to 7 again.

- `skip`: append each finding to `imPlan-potentialFutureEnhancements.md` (create
  it when it is absent) under a `## Source: Quality (<date>)` heading, as one
  line that starts at column 0, since reap reads only such lines, and with the
  change first, since reap cuts its title at the first dot:

      - <the change> (<file>), skipped at quality.

  Then log the acted-on entry.
- `apply`: make the listed changes, run their tests, commit them
  (`## Commit your fixes`), then log the acted-on entry.

## Halt and ask if

- Ask: the issue's recorded tree has uncommitted changes that no standing
  answer covers ("Uncommitted changes at entry").
- Stop: `coding_standards.md` resolves from none of the three registry layers:
  restore the plugin's `templates/coding_standards.md`, or set the project's
  `paths.coding_standards`. Stop as operator-questions.md says.
- Stop: a Workflow item stops on a script's exit; its stderr is the reason. A
  trust or quarantine code is the first paragraph's, not this entry's. Stop as
  operator-questions.md says.
- Stop: the issue has no recorded branch or baseline, or its tree is on another
  branch (item 4): do what the `fix:` lines of the call say, or check the
  issue's branch out in that tree. An empty value with exit 0 means the branch
  step is not done: run `/devagent:branch`. Stop as operator-questions.md says.
- Ask: simplify reports a change that reaches a file outside the diff ("A
  change outside the diff").

## Skipping policy

Auto-skip ONLY on a true zero diff (artifact-only issue — see Workflow
item 4): mark `[-]`, log, and advance without operator confirmation,
matching the script-level guards from #3.

Otherwise, however small the diff: this step does not ask to be skipped, in
either mode: it runs. The operator skips it by saying so in the note; then mark
it `[-]` and log the note.

## Commit your fixes

If this step changed any tracked file or created one, commit the fixes by path,
in item 4's `<dir>`:
`git add -- <new files>` for the files a fix created, then
`git commit -s -- <paths>` with every path the fixes touched; never `git add -A`
and never a commit without paths, which would sweep in a file the operator had
staged. Make it their own commit — not an amend — so the quality delta
stays auditable next to implement's task commits. The commit step
(12) then verifies everything is on the branch, and analyze (13)
runs against the committed work. Do not leave quality fixes sitting
uncommitted in the working tree.

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" quality x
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
