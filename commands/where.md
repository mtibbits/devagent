---
description: Show active issue, current/next step, parked issues, and STUCK status
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "<project>"
---

# /devagent:where

**Usage:** `/devagent:where <project>`

Reports the active issue, the current step, the next actionable step,
any STUCK file contents (naming the `[!]` row's block and step even when
it sits in an older revision block, #880), and any parked issues for the project. Does
**not** execute the next step — invites the operator to run
`/devagent:next` instead.

It also lists what waits on the operator (#1244): a `Questions:` block for the
active issue after `Current step:`, and each parked issue's lines under
`Parked:`. `held:` is an issue held on a question, with its STUCK path, the
mark of the held step's row, its `Reason:` and its `Answer:` line (a `Finish:`
line once it has an answer). `open question:` is a question record not yet
answered (`(notify-only)` when it blocks nothing), `unfinished answer:` one
whose answer was started and not finished, with its `Finish:` line, and
`unreadable question:` one that cannot be read; each names the record's path.
While the active issue is held, or the current step has an unfinished or
unreadable blocking record, the `Run /devagent:next` hint is left out (`next`
would stop there): the `Answer:` or `Finish:` line is what moves the issue. Relay these lines; an `Answer:`
or `Finish:` line is the operator's to run (`/devagent:answer`); in an
interactive session the session may finish one with `scripts/answer.sh` and
the line's arguments, which records nothing new. The forms are in spec §6.5.

Implements spec §6.5.

## Run the script

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/where.sh" <project>
```
