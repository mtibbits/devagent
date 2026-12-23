---
description: Append a timestamped entry to the checklist log.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "<issue-dir> <step-name> <message...>"
---

Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" <issue-dir> <step-name> <message...>`.
Forward all arguments verbatim.

## What it refuses (#965)

Two refusals exit 2 before anything is written, each with one line on stderr,
`checklist-log.sh: refused (<id>): <rule>`:

- `reserved`: the step name is `grant`, `round`, `redraft` or `wave`,
  compared with its outer blanks removed and in lower case, so ` Grant ` is
  refused too. Those four names are written only by the answer command, the
  round counter, the re-draft and the review wave.
- `line-break`: the step name or the message holds a real line feed or
  carriage return.

A backslash followed by `n` or `r` is two characters, not a line break: it is
accepted and written as it is.
