---
name: core-prune
description: "Step 6: move deferred/dismissed items from the plan to the future-enhancements file, leaving a minimal load-bearing plan"
when_to_use: After /devagent:improve has tagged items and before /devagent:tighten. Run as part of /devagent:prune.
user-invocable: false
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
---

# devagent-prune

Step 6 of the devAgent 25-step workflow. Walks the Improvements section
of `<issue-dir>/imPlan.md`, the Out-of-scope section of the Scope
evaluation, and any task whose value is not load-bearing for the
issue, and migrates them to
`<issue-dir>/imPlan-potentialFutureEnhancements.md`.

## Overview

A plan accumulates well-intentioned extras through draft → scope →
improve. Prune is the deliberate "no" pass: anything not directly
serving the issue's stated goal moves to the enhancements file. The
goal is a minimal plan that, when shipped, says only what the issue
asked for.

This is the **surgical-diffs filter**: bundled fixes lose review slots
to other contributors; one issue → one minimal change.

## Inputs

- `$ISSUE_DIR`, `$NOTE`.
- Reads: `<issue-dir>/imPlan.md` (Tasks + every triage section:
  `## Improvements` and each `## Improvements (round N)`).
- Writes:
  - Modifies `<issue-dir>/imPlan.md` (removes pruned tasks/items;
    leaves a trail comment "moved to imPlan-potentialFutureEnhancements.md")
    (not on the one-task skip path).
  - Creates/appends `<issue-dir>/imPlan-potentialFutureEnhancements.md`.

## Checklist

Decide before you edit: walk items 1 to 5 and mark, and edit nothing until
every question is answered. The questions, their options and what each answer
does are in `commands/prune.md`, `## Questions`; the calls are in
`skills/next/references/operator-questions.md`. First run
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> prune --blocking`.
Exit 1 or 2 is a Stop (`## Halt and ask if`). A line is an answer to act on. A resumed
run takes the note from its question's `Note:` line. Log the acted-on entry
after the edit.

1. **Re-read the issue.** What is the *single* stated goal? In the editing
   pass, write it verbatim at the top of the section you modify.
2. **Walk Tasks top-to-bottom.** For each, ask: "does this serve the
   single goal?" If no, mark for pruning. If "kind of, also serves a
   bigger refactor", prune — that bigger refactor is its own issue.
3. **Walk every triage section** (`## Improvements` and each
   `## Improvements (round N)`). Every `[defer]` item migrates; a `[merged]`
   item was applied by improve and stays. Every
   `[dismiss]` item stays in `imPlan.md` as a brief footnote
   explaining the dismissal reasoning.
4. **Walk Scope evaluation > Out of scope.** Anything substantive
   gets a stub in the enhancements file so it's discoverable later.
5. **Settle the questions, then re-count tasks.** Ask about an item that the
   note keeps and that you marked, then count what would be left. With zero
   tasks left, ask "No task left": the prune over-pruned.
6. **Write the enhancements file** with the structure below; each
   migrated item gets its own `## Source: <where it came from>` block. When the
   file already has entries, append, don't overwrite.

## Enhancements file format

```markdown
# Issue-NNNN — Potential future enhancements

Items moved out of the in-flight plan during /devagent:prune.
Each entry preserves the source citation so it can be promoted to
its own issue later via /devagent:reap.

## Source: Tasks (pruned 2026-05-19)
- Refactor adjacent bar_helper for style consistency.

## Source: Improvements [defer] (2026-05-19)
- README update is not load-bearing for this fix.

## Source: Scope > Out of scope (2026-05-19)
- Platform-specific fast path for foo_helper.
```

## Halt and ask if

- Stop: an item stops on a script's exit; its stderr is the reason. Stop as
  operator-questions.md says.
- Ask: the note says "keep X" but X is clearly off-scope ("The note keeps an
  off-scope item", `commands/prune.md`). Never keep or prune it silently.
- Ask: no task is left after pruning ("No task left", `commands/prune.md`).

## Skipping policy

Never auto-skip a plan of two or more tasks. This step does not ask to be
skipped, in either mode: it runs. The operator skips it by saying so in the
note; then mark it `[-]` and log the note. A skip by the note also creates an
empty `imPlan-potentialFutureEnhancements.md` when it is absent, because
tighten requires the file. A plan that is already minimal is a prune that moves
nothing: log it with P = 0 and mark it `[x]`.

Exception: when the plan has exactly one task, every triage section has no
`[defer]` item, the Scope evaluation's Out of scope has nothing
substantive (the word Checklist step 4 uses), and `$NOTE` is empty, do
not ask. Write nothing to `imPlan-potentialFutureEnhancements.md`;
create it empty if it is absent, because tighten requires the file. The
triaged `[dismiss]` entries in the triage sections stand as their own
dismissal record. Log `nothing to prune: one-task plan` (Logging, skip
line) and report that the step is skipped: the command marks it `[-]`.
A one-task plan that does carry a `[defer]` item or a substantive
Out-of-scope item is not skipped: prune it like any other plan, and the
step is marked `[x]`. With a non-empty `$NOTE`, a one-task plan is not
skipped either: prune runs, as for a larger plan.

## Logging

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" prune "Pruned P items to imPlan-potentialFutureEnhancements.md; K tasks remain; note: $NOTE"
```

On the one-task skip path, run this line instead:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" prune "nothing to prune: one-task plan"
```

## Templates referenced

- the resolved `imPlan_template.md` (§12 registry: project paths → devdoc → plugin default) (target structure for the pruned
  plan; the Improvements and Scope-evaluation sections pruned here are appended by
  earlier steps, not defined by the template).
