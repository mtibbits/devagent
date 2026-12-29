---
description: "Step 19: squash-merge the issue branch into the local all_prs_branch (e.g. dev/all-prs). Local only — does not close the PR."
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[project] [issue [--origin|--fork]]"
---

# /devagent:mergetoall

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

Invokes `scripts/mergetoall.sh` with the parsed arguments per spec §6.1.

**Optional step, off by default:** checklists scaffold row 19 pre-skipped
`[-]`; configuring the per-project `all_prs_branch` flips it back to pending
at scaffold time. The script keeps its own unconfigured/zero-diff auto-skip
as a runtime backstop — that covers config REMOVED mid-issue only. Adding
`all_prs_branch` mid-issue does not re-open an already-scaffolded `[-]` row
(next.sh never dispatches a skipped row); opt that issue in manually:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name <issue-dir> mergetoall " "
```

The manual opt-in is per-revision: `/devagent:revise` (and `--retier`)
re-applies the config-derived glyph in the new revision block, matching
research/spike semantics — re-mark after revising if still wanted.

**What it does (local only):**
1. `git checkout <all_prs_branch>` (e.g. `dev/all-prs`)
2. `git merge --squash <issue-branch>`
3. `git commit` with the branch tip's subject

**What it does NOT do:**
- No `gh pr close` or `gh pr merge` — the PR (if any) is untouched.
- No `git push` of `<all_prs_branch>` UNLESS the per-project
  `all_prs_auto_push = true` flag is set, in which case it does
  `git push <all_prs_remote> <all_prs_branch>` after the local
  merge. Push failure is non-fatal (warning, local commit retained).
  The push has `DEVAGENT_MERGETOALL_PUSH_SECS` seconds (420), its pre-push
  hook included, and cannot prompt; a timeout, or no `timeout(1)` on PATH,
  counts as a failed push (#1064). Ctrl-C during the push takes effect when
  the push returns: the step is finished, then the script exits 130, which
  stops a chain. When you run the script yourself with the flag set, give the
  Bash call the longest timeout (600000 ms).
  The fetch of the base branch before the merge has `DEVAGENT_FETCH_TIMEOUT`
  seconds (30); a failed or expired one only warns (#843).
  `all_prs_remote` defaults to `source_remote` (which defaults to
  `origin`).

Honors `permissions.merge_to_all_prs` only; `permissions.merge_mr` no
longer gates this step (#885: it approves `/devagent:mergemr`). With `--auto`, the
chaining layer suppresses the inter-step prompt but does **not**
suppress permission gates (spec §7.2).

## Requires green CI (#782)

When the issue has a recorded MR (`mr_url`, set by ship), the script reads
the MR's CI once (bounded at 20 s) after its auto-skips and before it
fetches or prompts, prints one `CI …:` line, and acts on it:

- **Green** (`CI PASSED`), a backend with no `mr-checks` (`CI NOT
  CHECKED`), or the local code backend (`CI not applicable: local code
  backend`, #1016; the backend is not called): merges as before. A configured backend whose script is missing
  reads `CI UNKNOWN` and holds.
- **Pending or unknown** (`CI PENDING`, `CI UNKNOWN`): exits `ci-hold` (17)
  with `mergetoall: not merging until CI is green; nothing was marked`, also
  from a `/devagent:next` that dispatched it (#1086; the exit table is in
  `commands/pull.md`). Row 19 stays `[ ]`; run `/devagent:next` again once CI
  has finished. Do not poll for it. If `CI UNKNOWN` comes back on later runs,
  waiting may not clear it: tell the operator its reason. Red CI, a closed MR,
  a branch that is not the MR head and a failed merge exit 1.
- **No checks** (`CI NONE`): holds the same way for 120 s after devagent
  first sees a new head commit (checks may not have registered yet), then
  merges.
- **Red** (`CI FAILED`): marks row 19 `[!]` and writes `STUCK` with the
  `CI FAILED:` line. The remedy depends on the failure:
  - a test failure: push a fix to the issue branch;
  - a check shown with `[ACTION_REQUIRED]`, `[STARTUP_FAILURE]`,
    `[CANCELLED]` or `[TIMED_OUT]`: approve or re-run the workflow on the
    forge.

  Either way, then run `/devagent:unstuck` and `/devagent:next`.
- **Merged MR**: prints no CI line and merges as before.
- **Closed, unmerged MR**: prints no CI line, merges nothing, marks row 19
  `[!]`, writes `STUCK` with `PR closed unmerged; …` and exits 1 (#1086). If
  you reopen the PR, run `/devagent:unstuck` and re-run this step. To close
  out an abandoned PR, run `/devagent:unstuck`, then mark the step `[-]` with
  `/devagent:checklist-mark`; mergemr stops on the same closed PR, so its row
  needs the same. When row 19 is already `[x]`, a re-run exits 1 and marks
  nothing: the earlier merge stands.
- **Local branch is not the MR head** (a commit not pushed yet, or a
  branch behind a push made elsewhere): exits 1 with `mergetoall: local
  <branch> (<sha7>) is not the MR head CI checked (<sha7>)`, nothing
  marked. Push or pull the branch, let CI run on it, and re-run. The
  squash takes the local branch, so this keeps unchecked code out of
  `all_prs_branch`.

`DA_YES=1` does not bypass this: the CI check runs before the permission
gate. The only way past a red or pending CI is the reviewed de-scope
`ci_gate = "off"` (per project, or under `[defaults]`), which skips the
read entirely. For a closed MR, use the two remedies above instead.

## If the permission gate prompts

If `merge_to_all_prs = false` (or unset) and you (the model) are
running this without an interactive tty, the gate will halt. Do NOT
flip `merge_to_all_prs = true` in `~/.claude/devagent/config.toml`
on your own — that's a self-elevation the auto-classifier blocks and
that bakes an indefinite policy change into a one-time decision.

Instead:
1. Surface the halt to the operator with a brief summary of what the
   gate is gating (local squash-merge into the all_prs_branch — no
   remote effect).
2. If the operator approves, re-run with `DA_YES=1` prefix for a
   one-time bypass:
   `DA_YES=1 bash "${CLAUDE_PLUGIN_ROOT}/scripts/mergetoall.sh" ...`
3. If the operator says "yes, and always" — only THEN ask them to
   set `merge_to_all_prs = true` permanently (they can edit
   `config.toml` themselves or grant you explicit permission to do
   the edit).

!`bash "${CLAUDE_PLUGIN_ROOT}/scripts/mergetoall.sh" $ARGUMENTS`
