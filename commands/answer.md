---
description: Record the operator's answer to an operator question and put the held step back in line
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "<project> <issue> [NN] [<option-id>] [--text-file <path>] | <project> <issue> NN --finish | <project> --capture <slug> [NN] [<option-id>] [--text-file <path>] | <project> --capture <slug> NN --finish"
disable-model-invocation: true
---

# /devagent:answer

**Usage:**
`/devagent:answer <project> <issue> [NN] [<option-id>] [--text-file <path>]`
`/devagent:answer <project> <issue> NN --finish`
`/devagent:answer <project> --capture <slug> [NN] [<option-id>] [--text-file <path>]`
`/devagent:answer <project> --capture <slug> NN --finish`

Records the operator's reply to an operator question of the issue: a question
STUCK (an unattended hold) or an open record under `questions/` (an in-session
ask). Give an option id, a `--text-file`, or both; free text comes only from a
file, so the reply's text never reaches the shell. The text is joined to
one line and may be at most 2,000 characters. With `NN`, that question;
without it, the issue's only open question (with several open, the command
refuses and lists them).

In this order, each step skipped when it is already done: append the
`## Answer` block; perform the chosen option's action, if it has one, and
record it (`Action:`); return the held row to `[P]` (the issue is parked) or
`[~]` (it is not) and log the answer; move the STUCK to
`questions/<NN>-<step>.md`; append `Done:`; append one `answered` line to the
launcher notifications file (its detail ends `; resume` when the row went back
to `[P]`); append `Notified:`. For a parked issue it then prints
`/devagent:resume <project> <issue>`, for an operator who runs no launcher on
that issue. `--finish` completes an answer that stopped part-way, from the
first step not done; a plain re-run of the same answer does the same, and a
different answer to an answered question is refused.

## A tagged option grants (#965)

An option can carry an action tag, and choosing that option performs the
action once. The one tag is `[grant: <scope> +<N>]`: a tagged option grants
`N` more rounds, from 1 to 9, to a capped loop. The answer writes the grant,
and nothing else may. For `improve`, `review`, `redmr` and `split` it is one
entry in the issue's checklist log:

    - <YYYY-MM-DD HH:MM>  grant: <scope> +<N> (question <NN>)

For `crrf` it is one line of the capture's `grants.log`,
`grant: crrf +<N> (question <NN>)`. A grant is accepted only on its own
question (`improve`, `review` and `redmr` at the step of that name, `split` at
`scope`, `crrf` at a capture's `crrf` question); on any other the answer is
refused `tag-check`.

## A capture's question (#965)

With `--capture <slug>` in the issue's place, the question is one about the
capture draft `<devdoc>/Captures/<slug>/`: the capture's `STUCK`, or an open
record under its `questions/`. `NN` counts within the capture. The order is
the one above, less what a capture does not have. It has no checklist, so no
row is returned and no log entry is written, and nothing is resumed. The
STUCK moves to `Captures/<slug>/questions/<NN>-<step>.md`, the `answered`
line names the capture and always ends `; no resume`, and no
`/devagent:resume` line is printed. `/devagent:file` refuses the capture
until its questions are done.

The refusal rules are worded for an issue and read the same for a capture: in
`no-question` and `list`, "the issue" is the capture. `capture` means `<slug>`
names no draft under the project's `Captures` directory. An issue id written
beside `--capture` is never taken for an issue. An issue id that is not a
number of two to four digits is read as the option id when it stands alone,
as is any word after `NN`, and the call is refused: `option`; `no-question`
when no open question matches; `ambiguous` when no `NN` is given and several
questions are open; `recorded` when question `NN` is already answered. Before
another word such an id makes the call `usage`, as any third word does. A
number of two to four digits, alone or before another word, is read as `NN`.

A capture `STUCK` that does not read as a question (a plain `STUCK`, or one
whose `Kind:` line is damaged) takes no answer: a call that names no other
open question refuses `no-question`. A question `STUCK` with no answer line
has no number, and every answer to the capture refuses `number` while it
stands. Repair the file or remove it.

## Exits

| Exit | Meaning | What to do |
|---|---|---|
| 0 | done (also an identical re-run, or `--finish` with nothing left) | resume, if printed |
| 2 | refused, nothing written (`answer.sh: refused (<id>): <rule>`) | fix the call the rule names |
| 3 | could not run or could not tell, nothing written | read the `answer.sh: cannot …` line and fix its cause |
| 4 | the question lock's wait ran out, nothing written | if no devagent command is running, remove the named `questions/.lock`, then run the command again |
| 5 | a step after `## Answer` and before `Done:` failed; the answer is unfinished | run `/devagent:answer <project> <issue> NN --finish` (for a capture, `<project> --capture <slug> NN --finish`); when it exits 5 again, follow "An unfinished answer, by hand" in `skills/next/references/operator-questions.md` |
| 1 | `Done:` is written but the `answered` line was not appended | run the same `--finish` form to re-send it |
| 9, 10, 11 | a trust or quarantine refusal (a capture has no quarantine check) | as the entry check's message says |

## Only the operator answers

The model never invokes this command (`disable-model-invocation: true`), and
`answer.sh` refuses in an unattended session. Apart from the operator's own
typed command, the model runs `answer.sh` only with `--in-session`, to record
a reply the operator just gave in this session (the option they chose, or
their own text written verbatim to a file for `--text-file`), or with
`--finish`, which records nothing new. These are guards against accidents, not
a security boundary.

## Run the script

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" $ARGUMENTS
```
