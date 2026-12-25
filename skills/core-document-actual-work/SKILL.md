---
name: core-document-actual-work
description: "Step 11: record what was actually built versus planned, terse when there is no deviation"
when_to_use: After /devagent:quality and before /devagent:commit. Run as part of /devagent:document.
user-invocable: false
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
---

# devagent-document-actual-work

Step 11 of the devAgent 25-step workflow. Writes
`<issue-dir>/actualWork.md` recording what was actually built. The
contract: **be terse when there is no deviation from `imPlan.md`**.
Most of the time, the plan is the work; the actualWork file is short.

## Overview

The plan answers "what should we build?" The actual-work file answers
"what did we build, and where did it differ?" Reviewers and future
operators read actualWork.md first when context-switching back to an
issue, so it must be honest about deviations.

The skill's bias is toward brevity. A plan that was executed
faithfully gets a 3-line actualWork.md — not a synthesised novel.

## Inputs

- `$ISSUE_DIR`, `$NOTE`.
- Reads:
  - `<issue-dir>/imPlan.md` (the contract).
  - `git diff <baseline_sha>..HEAD` for the issue branch, in the issue's
    recorded tree (Checklist item 2).
  - Per-task commit messages since baseline, and the tree's uncommitted changes.
  - This step's answered question records, through `answer-for-step.sh`.
  - Resolved `actualWork_template.md` (per spec §12 registry: project paths →
    `<devdoc>/templates/` → plugin `${CLAUDE_PLUGIN_ROOT}/templates/actualWork_template.md`).
- Writes: creates `<issue-dir>/actualWork.md` from the resolved
  `actualWork_template.md` (§12; see Reads).

## Checklist

Settle the question before you write: walk item 2, gather every point, and
write nothing until the question is answered. The question, its options and
what each answer does are in `commands/document.md`, `## Questions`; the calls
are in `skills/next/references/operator-questions.md`. First run
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> document --blocking`.
Exit 1 or 2 is a Stop (`## Halt and ask if`). A line is an answer to act on. An
answered record created since the log's last `revise:` entry still stands for
the same points ("Answers that stand" in the reference); a stop does not stand.
A run with no `$NOTE` takes the note from the `Note:` line of this step's
newest finished record created since that `revise:` entry; with no `Note:`
line there, there is no note, and older records are not read. An Evidence line
is copied from the finished record while its point is the same. Log the
acted-on entry when the answer is applied, before `actualWork.md` is written.
No answer lets this step claim something untrue.

1. **Resolve template.** Walk the §12 artifact registry to find
   `actualWork_template.md` (project `[project.<name>.paths]` →
   `<devdoc>/templates/` → plugin default) — mirrors core-draft-mr. Use the
   resolved file as the structure for the actualWork.md this step writes; a
   project/devdoc override is honored, not silently bypassed.
2. **Compare plan to diff.** For each task in `imPlan.md`, find the
   commit(s) that implemented it. Mark each task — under `## Summary` —
   as `[done as planned]`, `[done with deviation: <one-line reason>]`,
   `[skipped: <reason>]`, or `[discovered: <one-line description>]`
   for work done that wasn't in the plan.

   Gather every point before you ask, in this order:

   1. The tree is `<dir>` in the output of
      `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --tree`,
      the issue's recorded worktree: the main checkout shows no commit of an
      issue that is worked in a worktree. `<baseline_sha>` is the `baseline_sha=` line of
      `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`
      (`<Issue-N>` is the issue directory's name). The commits are
      `git -C "<dir>" log --no-merges --abbrev=12 --format='%h %s' <baseline_sha>..HEAD`.
      Uncommitted work counts too, because a tier with no implement row
      (docs-only) reaches document before commit:
      `git -C "<dir>" diff --name-only <baseline_sha>` and
      `git -C "<dir>" ls-files --others --exclude-standard`
      give the changed and the new files.
   2. A commit that matches no task is explained when the checklist log says
      why it was made (quality's fixes, a review pass), or when it is
      justifiable as `[discovered: …]`. Only the rest are points.
   3. A planned task is a point when no commit and no uncommitted change touches a file it names,
      unless it changes no repository file and the artifact it names exists.
   4. A Definition of done item is a point when the diff, the tests and the log
      do not show it to be met. An unticked box alone is not a reason to ask:
      no step ticks those boxes. Never tick one.
   5. A Definition of done item that the plan records as
      `<criterion>: no task; accepted by the operator (question <NN>)`
      (tighten's words) is no point. Write it under `## Verification` as
      `- <item>: [accepted by the operator (question <NN>)]`, and ask nothing
      about it. A task's `Test plan: none; accepted by the operator (question <NN>)` accepts a missing test plan, not missing work:
      sub-item 3 still applies to that task.

   When the branch step (8) is absent from the issue's checklist (e.g.
   research), there is no `baseline_sha` and no diff baseline — that is N/A
   and expected, not a halt: sub-items 1 to 3 do not apply, and the work is
   documented narratively instead of against a diff. With no Definition of
   done (`## Halt and ask if`), sub-items 4 and 5 do not apply.

   With no point, ask nothing. With any, ask "The record does not match the
   plan" once, with one Evidence line for each point.
3. **No deviation = terse.** If every task is `[done as planned]`, and
   there is no point and no accepted item,
   the actualWork.md is exactly this:

   ```markdown
   # Actual Work — {{ISSUE_ID}}

   ## Summary
   Plan executed as written. See `imPlan.md` for tasks; see
   `git log <baseline>..HEAD` for commits.
   ```

   This is the canonical structure reduced to just `## Summary` — omit
   `## Deviations from plan`, `## Verification`, and `### Follow-up`. No
   "summary of what was built", no filler.

4. **Deviation = explain.** For each `[deviation]`, `[skipped]`, or
   `[discovered]`, write one paragraph under the template's
   `## Deviations from plan` heading: what changed, why, what the
   operator should know later.

5. **Follow-ups.** Any `[discovered]` items that suggest future work
   get a `### Follow-up` sub-heading (the `/devagent:reap` skill
   harvests bullets under exactly this heading). It is the **last**
   section — reap harvests until the next `### ` heading or end of
   file, so anything bulleted after it would be mis-harvested.

## Output template (deviation case)

Follows `actualWork_template.md` exactly: the per-task list lands in
`## Summary`, and `### Follow-up` is last (after `## Verification`).

```markdown
# Actual Work — {{ISSUE_ID}}

**Branch:** `{{BRANCH}}` based on `{{BASELINE_REF}}` (`{{BASELINE_SHA}}`)

## Summary
- Task 1: [done as planned]
- Task 2: [done with deviation: boundary test extended to cover
  negative n after discovering related bug]
- Task 3: [discovered: foo_helper callers in bar.c had matching
  off-by-one; not fixed here per surgical-diffs principle]

## Deviations from plan
### Task 2 deviation
The plan called for a single boundary test at n=N. While writing it,
n=-1 also failed the assertion. Extended to cover that case.

## Verification
- Build: clean
- Tests: 712/712

### Follow-up
- bar.c callers should be audited; file as separate issue per
  surgical-diffs.
```

## Halt and ask if

- Stop: an item stops on a script's exit; its stderr is the reason. Stop as
  operator-questions.md says.
- Ask: the diff contains commits not attributable to any task in the plan
  AND not explained or justifiable as "discovered"; a planned task has no
  commit found; or the diff, the tests and the log do not show to be met an
  item of the plan's Definition of done ("The record does not match the
  plan", `commands/document.md`). One question for all of them. When the plan has
  no `## Definition of done` and the active revision block has no tighten
  row (e.g. starter, docs-only, research), the last is not applicable: tighten
  produces the Definition of done, so the plan's tasks and the issue's
  acceptance criteria are the work statement, and the unticked
  acceptance-criteria boxes in the issue body are not a reason to ask.
  A Definition of done that is present is still checked on every tier. An
  active block with a tighten row (standard, perf) still halts on a missing
  Definition of done (`commands/document.md` owns that Stop).

## Skipping policy

Never auto-skip. This is the **only** place deviations get documented;
skipping defeats the purpose. This step does not ask to be skipped, in either
mode: it runs. The operator skips it by saying so in the note; then mark it
`[-]` and log the note. A skipped step leaves no record of what was actually
built.

## Logging

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" document "actualWork.md written: D deviations, F follow-ups; note: $NOTE"
```

## Templates referenced

- `actualWork_template.md`, resolved per the §12 registry (project paths →
  `<devdoc>/templates/` → plugin `${CLAUDE_PLUGIN_ROOT}/templates/actualWork_template.md`) (canonical structure with
  Deviations and Follow-up sub-headings).
