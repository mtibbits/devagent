---
description: Reactivate a parked issue, flipping [P] back to [~]
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "<project> <issue> [--origin|--fork]"
---

# /devagent:resume

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

**Usage:** `/devagent:resume <project> <issue> [--origin|--fork]`

Reactivates a previously parked issue: flips its `[P]` step back to `[~]`,
removes it from the `[parked]` table, and promotes it to `active_issue`.

The row that actually carries `[P]` is the one flipped — the active revision
block's if one is there, otherwise the first in the file (#587; closeout step
numbers are reused across revision blocks, so the row is located by LINE, never
by number).

## A held issue (#963)

While the issue's `STUCK` is an operator question (`Kind: question`, written
by a hold, #962), resume refuses: the issue stays parked until its question is answered. It changes nothing, prints the `STUCK` path and its
answer line on stderr, and exits `operator-question` (the code is in
`scripts/lib/refusals.sh`).
On that exit, stop: the issue is held. Report the `STUCK` path and the answer line to the operator; do not retry, unstick, resume or re-pull the issue. Any other `STUCK` is handled as before.

## After the answer

`/devagent:answer` moves the question `STUCK` into the issue's `questions/`
history and returns the held row to `[P]` when the issue is parked, so resume
then flips that row to `[~]` as above and `/devagent:next` re-runs the held
step. A launcher resumes on an `answered` line whose detail ends `; resume`;
the operator who runs no launcher on the issue resumes by hand, as the answer
command prints. An issue whose park was refused was never parked: the answer
returns its row to `[~]`, and there is nothing to resume.

## Run the script

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/resume.sh" $ARGUMENTS
```
