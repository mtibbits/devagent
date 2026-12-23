---
name: core-tighten
description: "Step 7: final pre-implementation review of a pruned plan — lock task ordering, file paths, and test plan"
when_to_use: After /devagent:prune has produced a minimal plan and before /devagent:branch. Run as part of /devagent:tighten.
user-invocable: false
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
---

# devagent-tighten

Step 7 of the devAgent 25-step workflow. The last review pass on
`<issue-dir>/imPlan.md` before any code is written. Locks down the
plan so the implementing engineer (often a fresh subagent in a fresh
session) needs zero context-discovery to start.

## Overview

After prune, the plan is minimal. Tighten makes it executable:
- Tasks are in dependency order, smallest first.
- Each task names the file path(s) it touches with absolute paths.
- Each task has a one-line test plan (or explicit "no test, because…").
- The plan has a "Definition of done" matching the Scope evaluation's
  success criteria.

## Inputs

- `$ISSUE_DIR`, `$NOTE`.
- Reads: full `<issue-dir>/imPlan.md`, scope evaluation, any
  `<issue-dir>/issue.md` clarifications.
- Writes: modifies `<issue-dir>/imPlan.md` in place; may append a
  `## Definition of done` section; writes the
  `- Estimate (confirmed): {…}` line directly below the scope estimate
  line (#738). After this skill, `commands/tighten.md` copies that line's
  values onto the issue's `WBS.md` leaf with `scripts/wbs-estimate.sh
  confirm` (#754), so the line must be exactly in the form below: a
  malformed confirmed line stops the copy (exit 3) until it is fixed.

## Checklist

Decide before you edit. Read the plan once for a dependency cycle, for a
success criterion with no task or a need for more than one round of
restructuring, and for a task with no test plan, in that order, and edit
nothing until every question is answered. The questions, their options and what
each answer does are in `commands/tighten.md`, `## Questions`; the calls are in
`skills/next/references/operator-questions.md`. First run
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> tighten --blocking`.
Exit 1 or 2 is a Stop (`## Halt and ask if`). A line is an answer to act on. The first
answer is found again in its record after the second one, so the accepted lines
of both are written once, in the editing pass. A resumed run takes the note
from its question's `Note:` line. Log the acted-on entry after the edit.

1. **Task ordering.** Are tasks listed in dependency order? Smallest
   first? Reorder if not. Number tasks 1..N after reordering.
2. **Task dependencies.** Mark explicit cross-references with
   `(depends on task N)` notation. A cycle is a Stop.
3. **File paths.** Every task names the absolute file path(s) it
   modifies or creates. "Update the parser" → "Update
   `/abs/path/to/foo_module.c:142-160`". Verify a cited path or range
   with `grep -n` or `sed -n '<a>,<b>p'` on that range. Never read a whole
   source file into the session: Issue-660's tighten read 55 KB of two
   scripts to check a handful of anchors, and the session re-read them on
   every call after.
4. **Test plan.** Every task has a one-line test plan or an explicit
   "no test, because…" justification. Write the one it lacks; when you can
   write neither, ask "A task has no test plan".
   When tighten passes `final-head` (#1265), each task's test plan names its
   targeted tests, the Definition of done names draftmr's run and redmr's final
   run as the whole-suite check, and no whole-suite run goes before step 14.
5. **Definition of done.** Append `## Definition of done` mapping
   each Scope > Success criterion to the task(s) that fulfill it.
6. **Confirm the estimate.** Find the last `Estimate (scope)` line under
   a `### Size estimate` heading. Judge it against the tightened task
   list: the whole issue, pull to cleanup (on a revision, what is already
   spent plus what remains). Then write
   `- Estimate (confirmed): {est: <agent time>, tok: <tokens>}`
   directly below it: the same values when the estimate stands, new ones
   when it does not. Always write it, changed or not: its presence is what
   "confirmed" means on disk, and the impact step reports an estimate
   without it as not confirmed. Units are the scope line's: `est` is agent
   wall time in `h`, `d` or `w`, `tok` is input-token equivalents in `k`
   or `M`, each one value or a `low-high` range. The label is exactly
   `Estimate (confirmed)`, and nothing follows the closing `}`. Never edit
   or delete the scope line. On a re-run, replace the confirmed line
   already there instead of adding a second. With no scope estimate line,
   write none, and add `no scope estimate line` to the log line's `note:`.
7. **Re-read silently.** A fresh subagent should be able to start
   task 1 with zero clarifying questions. If you would ask one,
   tighten the plan until you wouldn't.

## Output format (in imPlan.md)

The scope step wrote the first two lines; this step adds the third:

```markdown
### Size estimate
- ~XXX LOC across N files; ~Y hours.
- Estimate (scope): {est: <agent time>, tok: <tokens>, prod: <lines>, tests: <lines>, docs: <lines>, other: <lines>}
- Estimate (confirmed): {est: <agent time>, tok: <tokens>}
```

## Halt and ask if

- Stop: the tasks have a dependency cycle. The reason names its tasks, for
  example `cycle: task 3 -> task 5 -> task 3`, and the repair is to edit
  imPlan.md. Stop as operator-questions.md says.
- Stop: an item stops on a script's exit; its stderr is the reason. Stop as
  operator-questions.md says.
- Ask: a success criterion of the Scope section has no task, or the plan needs
  more than one round of restructuring ("The plan falls short",
  `commands/tighten.md`).
- Ask: a task has no test plan and no "no test, because…", and you can write
  neither ("A task has no test plan", `commands/tighten.md`).

## Skipping policy

Never auto-skip. This step does not ask to be skipped, in either mode: it
runs. The operator skips it by saying so in the note; then mark it `[-]` and
log the note.
A skipped tighten leaves the estimate unconfirmed, and the impact step
reports it as `estimate not confirmed`. A skipped or hand-marked tighten
also copies nothing onto the `WBS.md` leaf: its checklist log shows no
`wbs_estimate` line, and the leaf keeps `?w` until a later copy. A copy that
exits 1 logs `wbs_estimate: skipped (<cause>); re-run: …`; the step
proceeds, and the re-run is by hand.

## Logging

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" tighten "Tightened; N tasks, M depend-edges, Definition of done has S criteria; note: $NOTE"
```

## Templates referenced

- the resolved `imPlan_template.md` (§12 registry: project paths → devdoc → plugin default) (canonical base sections:
  Goal, Approach, Tasks, Validation, Out of scope, Open questions — this step
  appends the `## Definition of done` section, which the template does not define).
