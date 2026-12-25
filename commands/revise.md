---
description: Start a new revision pass; appends "## Revision N" to checklist and chains to /devagent:next
argument-hint: "[project] [issue [--origin|--fork]] [--no-chain] [--retier <tier>]"
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
---

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

Run the revise script and report the result.

````bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/revise.sh" $ARGUMENTS
````

Then:
- If the script prints a line starting with `CHAIN: `, treat the remainder as the next slash command to invoke. Per spec §7, the same `--auto` semantics that govern `/devagent:next` apply transitively here: if the operator passed `--auto` upstream, continue chaining; otherwise pause and ask.
- If the script exited non-zero because `revisions/r<N>/comments.md` is missing, tell the user to run `/devagent:comments` first.
- If the script exited non-zero naming `/devagent:unstuck`, the issue is stuck (a `STUCK` file plus a `[!]` row in any revision block) and nothing was written (#880). The routine case is a mergemr stop (CI red, a forge block or requested changes) that was marked stuck. Tell the operator to run `/devagent:unstuck <project>` and then re-run `/devagent:revise`; do not follow any `CHAIN:`.
- The next step on the new revision is `draft` (step 2). The `draft` skill reads the issue's own comments, the file on the `pending_comments_file=` line of `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`, and includes them as user-intent context in the new plan.

## A quarantined issue (#714, #1277)

While the issue is quarantined, revise exits `quarantine-refused` before it writes anything, and prints that
issue's quarantine message. With no active issue, no session pin and no open issue to pick, a bare
`revise` checks the issue a finished `cleanup` left in the state's `issue_dir`.
On that exit, stop and report the message to the operator. With no active issue, pulling or resuming another issue moves the project on
("Exit codes" in `commands/pull.md`).

## A held issue (#963)

While the issue's `STUCK` is an operator question (`Kind: question`, written
by a hold, #962), revise refuses, with or without `--retier`: a new revision block would move
the active block off the held row. It changes nothing, prints the `STUCK` path and its
answer line on stderr, and exits `operator-question` (the code is in
`scripts/lib/refusals.sh`).
On that exit, stop: the issue is held. Report the `STUCK` path and the answer line to the operator; do not retry, unstick, resume or re-pull the issue. Any other `STUCK` is handled as before.

## `--retier <tier>` — tier escalation valve (#537)

`revise.sh --retier <tier> [project] [issue]` promotes a misclassified
issue to a different workflow tier (the usual case: a oneshot that turned
out to produce a repo diff → `--retier standard`). It is a REVISION, not an
edit-in-place: it appends a `## Revision N` block carrying the new tier's
checklist rows (excluding rows 0/1/3 — pull, research, spike: a pending
`0. pull` would re-point next.sh at pull, and research/spike are flag-driven,
#535/#536/#558), updates the `Template:` header, resets the step pointer
in the same issue-keyed state transaction (#414 shape), and logs a
discriminating `retier: <old> → <new>` entry. Never destructive: the log
and all prior revision blocks are preserved. Unlike an MR-feedback revise
it does NOT require `revisions/r<N>/comments.md` and does not set
`pending_comments_file`. The tier is validated against the same allowlist
pull.sh uses (legal names: the spec §6.3 tier table).

Known limitation (pre-existing for every non-standard-template issue, not
introduced by retier): a subsequent GENUINE revise appends
`revision_block.md`, which is standard-shaped regardless of the
`Template:` header — after `--retier <non-standard>`, that next
MR-feedback block reintroduces standard-only rows. Tier-shaped revision
blocks are a recorded future enhancement. Similarly, retier updates the
`Template:` header but leaves any tier-specific header prose from the
original scaffold in place (e.g. oneshot's Boundary paragraph) — human-
facing only; read the header line, not the prose, for the current tier.
