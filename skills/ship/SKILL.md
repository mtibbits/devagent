---
name: ship
description: "Step 18: push branch and open MR, fire on_ship issue transition."
when_to_use: Workflow step 18, after preship passes — push the issue branch and open its MR.
argument-hint: "[project] [issue [--origin|--fork]] [--strict-deps]"
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
---

# /devagent:ship

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

Invokes `scripts/ship.sh` with the parsed arguments per spec §6.1.

The script honors all permission gates from `[project.<name>.permissions]`.
With `--auto`, the chaining layer suppresses the inter-step prompt but does
**not** suppress permission gates (spec §7.2).

Before opening the MR, `ship.sh` checks each recorded dependency by the merge
step's rule, and warns for each that is not satisfied or could not be read.
`--strict-deps` makes that a hard block (exit 2, no MR opened).

## Fork targeting

Three project-level settings under `[project.<name>]` control where
the MR lands:

| Setting              | Behavior                                                  |
|----------------------|-----------------------------------------------------------|
| (defaults)           | MR opens directly against `code_source.upstream`.         |
| `fork_first = true`  | MR opens against `code_source.fork` first; upstream PR is intended as a later step. The `on_ship` issue transition fires on the upstream tracker only with `permissions.transition_issue = true` (#710). |
| `fork_only = true`   | MR opens against `code_source.fork`. The upstream tracker is NOT transitioned. Use when you're iterating on the fork and not yet ready to engage upstream. Implies `fork_first = true`; requires `code_source.fork` to be set. |

Concretely, `fork_only = true` lets you build a backlog of changes on
your `code_source.fork` (recording per-issue context, checklist
progress, fork PRs) without notifying the upstream tracker until you
choose to flip the flag and re-engage. The upstream PR is then opened
manually (e.g. `gh pr create --repo <upstream-owner>/<repo> ...`)
because the workflow can't infer when readiness has been reached.

## Draft PRs

`ship_as_draft` in `config.toml` controls whether PRs open as drafts
(global default → project override). For per-issue draft state, create
a marker file:

```bash
touch <issue-dir>/.devagent-draft
```

When present, `ship.sh` forces `--draft` on the PR regardless of
project config. Remove the marker to resume normal (non-draft) behavior
on the next ship invocation.

## Local code backend

With `code_source.backend = "local"` (#1016) nothing is pushed and
`push_mr` is not asked: ship prints its plan and records a local MR in the
repo's git dir. `--draft` does not apply. After a hand merge a re-ship
refuses; ship from a new branch: create it, set `branch` to it by hand in
the state file's `[context.<issue>]` table and top-level mirror, and run
ship again.

## Pre-push hooks (#1251)

Ship pushes from the issue's tree (its worktree, else `source_dir`), so
pre-push hooks run there. A failing hook stops ship with nothing pushed and
step 18 unmarked, including under `--auto`: fix the branch, re-run
`run-suite.sh`, `evidence-stamp.sh` and `/devagent:preship` on the new head,
then re-run ship.

## Time limits (#1064)

Run ship with the longest Bash tool timeout (600000 ms); it refuses without
`timeout(1)`. Bounds in seconds: `DEVAGENT_MERGEMR_READ_SECS` (20, each
dependency read), `DEVAGENT_SHIP_READ_SECS` (20, each stacked-parent read),
`DEVAGENT_SHIP_PUSH_SECS` (420, each push and its hook),
`DEVAGENT_SHIP_CREATE_SECS` (120, opening the PR), `DEVAGENT_FETCH_TIMEOUT`
(30, each fork-first fetch; it only warns). A push cannot
prompt: load the ssh key or credential helper first. If `create-mr` timed out,
or ship was killed, the PR may exist: check before a re-run.

## devDoc commit (#1055)

With `commit_devdoc = true` and the devDoc in git, ship's last action
commits the issue folder alone (zero-diff skip too). Best effort: a failure
prints one `devdoc commit … skipped` warning; the exit is unchanged. Cleanup
commits later changes. Spec §3.3.

## Run the script

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/ship.sh" <argument tail>

Run this now, forwarding the invocation's argument tail verbatim.
