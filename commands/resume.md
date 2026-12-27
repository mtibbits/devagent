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

## A quarantined active issue (#1280)

While the active issue that this resume would displace is quarantined, resume
refuses with `quarantine-refused` and names that issue. A held issue is never
parked or displaced.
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
  another one. Until that pull, resume refuses it, released or not.
- With no trust policy the tracker is never read, so a release there changes
  nothing here, and pulling the held issue is refused too. The hold is the
  `QUARANTINE` file in the issue's devDoc folder. It ends when that file goes:
  a host with the policy removes it when it pulls the released issue, and that
  arrives here once the issue's folder is committed and pushed there and synced
  here, often not before the issue ships or closes. The operator need not wait:
  after confirming the release, or reviewing the issue when no host has the
  policy, they may remove the file here. A session never does.

Under a trust policy, an active issue whose tracker history cannot be read
refuses too: with `try-later`, or with `quarantine-refused` and the slot kept
when it already has a marker. A backend with no `events` refuses with `host`.

To resume without waiting, set `DEVAGENT_ACTIVE_ISSUE=<issue>` to the issue
being resumed: a pinned session leaves the active slot alone. Keep it set for
every later command on that issue: the slot still holds the quarantined one, so
an unpinned command acts on that one and is refused.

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
