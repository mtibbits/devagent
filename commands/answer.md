---
description: Record the operator's answer to an operator question and put the held step back in line
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "<project> <issue> [NN] [<option-id>] [--text-file <path>] | <project> <issue> NN --finish"
disable-model-invocation: true
---

# /devagent:answer

**Usage:**
`/devagent:answer <project> <issue> [NN] [<option-id>] [--text-file <path>]`
`/devagent:answer <project> <issue> NN --finish`

Records the operator's reply to an operator question of the issue: a question
STUCK (an unattended hold) or an open record under `questions/` (an in-session
ask). Give an option id, a `--text-file`, or both; free text comes only from a
file, so nothing the operator typed reaches the shell. The text is joined to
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

## Exits

| Exit | Meaning | What to do |
|---|---|---|
| 0 | done (also an identical re-run, or `--finish` with nothing left) | resume, if printed |
| 2 | refused, nothing written (`answer.sh: refused (<id>): <rule>`) | fix the call the rule names |
| 3 | could not run or could not tell, nothing written | read the `answer.sh: cannot …` line and fix its cause |
| 4 | the question lock's wait ran out, nothing written | if no devagent command is running, remove the named `questions/.lock`, then run the command again |
| 5 | a step after `## Answer` and before `Done:` failed; the answer is unfinished | run `/devagent:answer <project> <issue> NN --finish`; when it exits 5 again, follow "An unfinished answer, by hand" in `skills/next/references/operator-questions.md` |
| 1 | `Done:` is written but the `answered` line was not appended | run `/devagent:answer <project> <issue> NN --finish` to re-send it |
| 9, 10, 11 | a trust or quarantine refusal | as the entry check's message says |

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
