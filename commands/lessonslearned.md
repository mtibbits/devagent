---
description: Extract reusable lessons from a completed issue.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:lessonslearned

Step 23 of the 25-step devAgent workflow. Invokes the
`core-lessons-learned` skill to write `<issue-dir>/lessonsLearned.md`.

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project> <issue>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note. After a matching dispatch the token is already the full id: act on it without that call.

1. Resolve `project`, `issue-dir`, `$NOTE`.
2. Verify checklist log has > 2 entries (otherwise nothing to learn from).
3. Invoke `core-lessons-learned`. The skill calls
   `scripts/checklist-log.sh`. `[pattern]` register promotions are STAGED
   via `promote-potholes.sh --add --layer project|workflow` into
   `<issue-dir>/potholes-promotion.md` (#586/#611) — nothing is written to
   any register at this step. The layer is the skill's judgment (domain
   content → `project`, would fire on another project's issue → `workflow`);
   `/devagent:cleanup` drains both layers into the devdoc repo with one
   path-scoped commit per layer file. A DEFER (`commit_devdoc` not true —
   the one-flag fix the message names — dirty/untracked target, mid-merge,
   containment, held lock) keeps the staging file pending with its reason;
   `promote-potholes.sh <project> --list-pending` shows the backlog and
   `--apply` is re-run once fixed. The one sanctioned hand-edit of the status
   line, `status: applied by-hand <sha>`, remains for lines landed by hand.
   Retire-on-fix and consolidate-before-add (#612) stage `--retire` /
   `--amend` ops the same way — keyed `op:` blocks in the staging file, one op
   per block, validated sequentially at the drain — and the Logging line
   carries `retired: T, amended: M` beside `register: S staged`. A STALE op is
   closed with `--drop <op>`.

## Halt and ask if

- Fewer than 2 log entries.
- lessonsLearned.md already exists with content (overwrite? append? abort?).

## Skipping policy

Never auto-skip; surface skip requests for operator confirmation.

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" lessonslearned x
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
