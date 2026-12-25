---
description: Park current issue and resume a different one in one step
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "<project> <issue> [--origin|--fork]"
---

# /devagent:switch

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

**Usage:** `/devagent:switch <project> <issue> [--origin|--fork]`

Parks the currently active issue and resumes `issue` in a single
operation. Equivalent to `/devagent:park` followed by `/devagent:resume`.

## A held issue (#963)

While the issue's `STUCK` is an operator question (`Kind: question`, written
by a hold, #962), switch refuses that target, before the current issue is parked, so a refused
switch parks nothing. It changes nothing, prints the `STUCK` path and its
answer line on stderr, and exits `operator-question` (the code is in
`scripts/lib/refusals.sh`).
On that exit, stop: the issue is held. Report the `STUCK` path and the answer line to the operator; do not retry, unstick, resume or re-pull the issue. Any other `STUCK` is handled as before.

## A quarantined active issue (#1280)

While the active issue is quarantined, switch refuses with
`quarantine-refused` and names that issue. A held issue is never parked.
With no trust policy a refusal changes nothing. Under one, it normally also
empties the active slot and saves that issue's context, so the same command
would then succeed; it writes the held issue's `QUARANTINE` marker and, when it
is missing, re-applies the quarantine label on the tracker. On that exit, stop and report the message to the operator:
a person chose this command, so a person decides whether to run it again.

How the hold ends:

- Under a trust policy, a trusted approver releases the issue on the tracker,
  then `/devagent:pull <project> <n>` brings it back with its context. An
  issue that was parked comes back active: its `[P]` row reads `[~]`, or `[!]`
  when its statement of work changed and that marked it STUCK. If that pull
  exits 10 in the in-work release, the row can stay `[P]` after the retry:
  change that line of `checklist.md` to `[~]` in an editor, since
  `/devagent:checklist-mark` marks the newest revision's row, which may be
  another one. Until that pull, switch refuses it as a target, released or not.
- With no trust policy the tracker is never read, so a release there changes
  nothing here, and pulling the held issue is refused too. The hold is the
  `QUARANTINE` file in the issue's devDoc folder. It ends when that file goes:
  a host with the policy removes it when it pulls the released issue, and that
  arrives here once the issue's folder is committed and pushed there and synced
  here, often not before the issue ships or closes. The operator need not wait:
  after confirming the release, or reviewing the issue when no host has the
  policy, they may remove the file here. A session never does.

## Run the script

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/switch.sh" $ARGUMENTS
```
