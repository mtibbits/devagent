---
description: One-screen rehydration of an issue
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "<project> [issue [--origin|--fork]]"
---

# /devagent:catchup

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

**Usage:** `/devagent:catchup <project> [issue [--origin|--fork]]`

Synthesises issue title, current step, STUCK, head of imPlan, tail of
actualWork, last 2 comments, last 5 log entries (spec §6.5).

## Run the script

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/catchup.sh" $ARGUMENTS
```
