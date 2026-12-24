---
description: Mark the current step stuck and write a STUCK file with a reason.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[--unattended-only] [--kind <kind>] [--body-file <path>] [--step <N> <name> | --name <step-name>] [--] <issue-dir> <reason...>"
---

Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-stuck.sh" [--unattended-only] [--kind <kind>] [--body-file <path>] [--step <N> <name> | --name <step-name>] [--] <issue-dir> <reason...>`. Forward all
arguments verbatim.

Options come before the issue directory, each at most once, and `--` ends
them; everything after the issue directory is the reason, verbatim. `--kind`
puts a `Kind:` line first in the `STUCK` header (never `question`, which only
a hold writes, nor `none`, which reads as no STUCK) and `--body-file` appends the file after one blank line (#972:
`watchdog.sh fire` writes its `Kind: watchdog` STUCK this way). `--unattended-only` (#1339) acts only in a session a launcher
started (`DEVAGENT_UNATTENDED`): without that marker the call writes nothing,
prints nothing and exits 0. With it, a STUCK that is already there stays as it is
(exit 0), and a reason of several lines is written as one. A step calls
it for a Stop (`skills/next/references/operator-questions.md`). An unknown or
repeated option, a bad kind or an unreadable or empty body file exits 2 before
the checklist is read.

## A held issue (#963)

While the issue's `STUCK` is an operator question (`Kind: question`, written
by a hold, #962), checklist-stuck refuses before it marks any row, so the open question is
never overwritten. It changes nothing, prints the `STUCK` path and its
answer line on stderr, and exits `operator-question` (the code is in
`scripts/lib/refusals.sh`). When the issue has a `questions/` directory, the check and the `STUCK` write run under the issue's question lock, the lock a hold takes while it creates `STUCK`; if the lock is still held after its wait (about 10 s, `hold: lock busy: …`), the check runs without it, so a real stop is never lost. The internal callers that run it with `|| true` (next.sh's CI gate, mergetoall, mergemr) keep the question on a refusal; the preship preflight tolerates only the `operator-question` exit and stops on any other.
On that exit, stop: the issue is held. Report the `STUCK` path and the answer line to the operator; do not retry, unstick, resume or re-pull the issue. Any other `STUCK` is handled as before.
