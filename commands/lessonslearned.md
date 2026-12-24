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

Questions, holds, answers and Stops follow
`${CLAUDE_PLUGIN_ROOT}/skills/next/references/operator-questions.md`: read it
before you ask, stop on a Stop entry, or act on an answer.

1. Resolve `project`, `issue-dir`, `$NOTE`.
2. Read the checklist log. A log with fewer than two entries is not a halt,
   and is itself no reason to ask: write what it supports. A
   `lessonsLearned.md` with content is still settled first (`## Questions`).
   A file with no entry says so in one line.
3. Invoke `core-lessons-learned`. The skill reads a recorded answer, settles
   its questions before `lessonsLearned.md` is written, acts, logs the
   acted-on entry, and calls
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

## Questions

Ask with `hold.sh <project> <issue> --step lessonslearned` as the reference
says, in this order, all before `lessonsLearned.md` is written.

**lessonsLearned.md has content**

    ## Question

    lessonsLearned.md already has content. Append to it, overwrite it, or stop?

    ## Impediment

    Lessonslearned writes lessonsLearned.md, and one is there. <how many entries it holds, and their tags>
    Note: <the note, when there is one>

    ## Options

    - `append` (recommended) Add the new entries below the ones that are there.
    - `overwrite` Save it beside as lessonsLearned-replaced.md, clear the pothole entries still pending, and write it again.
    - `stop` Mark lessonslearned stuck and leave the file as it is.

    ## Evidence

    - lessonsLearned.md blob <hash>

The Evidence line is the output of
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --blob --file lessonsLearned.md`,
copied as printed after `- `. A missing or empty file (the script's `no-file`
refusal) is no content: ask nothing.

- `append`: add the new entries below the ones that are there, and write no
  entry that is already there. Stage register ops for the new entries only.
- `overwrite`, once the other questions are settled (a `stop` there leaves the
  file and its pending entries as they are), in this order:
  1. Run
     `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --save-replaced --file lessonsLearned.md`,
     which prints the copy's path. Any other exit than 0 is a Stop (`## Halt
     and ask if`), never an unsaved overwrite.
  2. Only while `<issue-dir>/potholes-promotion.md` has a `status: pending`
     line, run this once for each `## ` block of it, so that the ops staged
     from the old file are cleared:
     `bash "${CLAUDE_PLUGIN_ROOT}/scripts/promote-potholes.sh" "$PROJECT" "$ISSUE_DIR" --drop 1`
  3. Log the acted-on entry.
  4. Write the new file, which stages its own ops.
- `stop`: as the reference says.

A staging file that was already applied is a record: `promote-potholes.sh` adds
no op to it. With `append` or `overwrite`, before the first op is staged, move
it aside:
`mv -n "$ISSUE_DIR/potholes-promotion.md" "$ISSUE_DIR/potholes-promotion.md.drained"`

**The note contradicts the log**

    ## Question

    The note's account differs from the log. Follow the log, or record both?

    ## Impediment

    <each claim of the note that differs, and the log entry or deviation that shows otherwise>
    Note: <the note>

    ## Options

    - `follow-log` (recommended) Write the lesson as the log and the deviations show it.
    - `record-both` Write the log's account, and the note's marked as the operator's and unconfirmed.

    ## Evidence

    - log: <entry>; note: <the note's claim>

One Evidence line for each claim that differs: the log entry, or the
deviation, and the note's claim.

- `follow-log`: write the lesson as the log and the deviations show it. The
  note's account appears nowhere in the file.
- `record-both`: write the log's account. Give the note's lesson an entry of
  its own whose heading ends `(operator's note, unconfirmed)`, tagged
  `reference`:

      ### <the note's claim> (operator's note, unconfirmed)
      - Evidence: the operator's note; the log shows otherwise: <entry>
      - Consequence: <one line: what to do differently next time>
      - Tags: [reference]

  The skill's item 7 stages no entry with that mark.

**Few lessons for a long log**

    ## Question

    Only <N> candidate lessons were found for a log of <M> entries. Write what is supported, or stop?

    ## Impediment

    <what was read: the log, the deviations, the redmr reports, impact.md; and why so little came of it>
    Note: <the note, when there is one>

    ## Options

    - `write-what-is-supported` (recommended) Write those entries, and no filler.
    - `stop` Mark lessonslearned stuck; say in the note what was missed, then unstick.

    ## Evidence

    - candidate: <claim>

Ask when fewer than two candidate lessons surface and the log has more than
five entries. One Evidence line for each candidate, or the one line
`- candidate: none`. The log's length is only in the question: holding and
answering add entries, so in Evidence it would never match again.

- `write-what-is-supported`: write those entries, and no filler. With no
  candidate, the file says so in one line.
- `stop`: as the reference says.

## Halt and ask if

- Stop: a Workflow item stops on a script's exit; its stderr is the reason. A
  trust or quarantine code is the first paragraph's, not this entry's. Stop as
  operator-questions.md says.
- Ask: `lessonsLearned.md` already has content ("lessonsLearned.md has
  content").
- Ask: the note's account differs from the log or the deviations ("The note
  contradicts the log").
- Ask: fewer than two candidate lessons for a log of more than five entries
  ("Few lessons for a long log").

## Skipping policy

Never auto-skip. This step does not ask to be skipped, in either mode: it
runs. The operator skips it by saying so in the note; then mark it `[-]` and
log the note.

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
