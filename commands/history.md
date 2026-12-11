---
description: Show chronological log across a project or single issue.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[--project P] [issue [--origin|--fork]]"
---

# /devagent:history

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

Concatenated, chronologically-merged log view drawn from the `## Log`
section of each issue's `checklist.md`.

## Usage

```
/devagent:history [--project P] [issue [--origin|--fork]]
```

Without an issue, prints every project log entry ascending. With an
issue, restricts to that issue only.

## Invocation

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/history.sh" $ARGUMENTS
```
