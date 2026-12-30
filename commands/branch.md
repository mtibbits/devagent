---
description: "Step 8: create issue branch from default_baseline (or a per-issue baseline override)."
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[project] [issue [--origin|--fork]]"
---

# /devagent:branch

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

Invokes `scripts/branch.sh` with the parsed arguments per spec §6.1.

## Per-issue baseline override (#162)

By default the branch is cut from the project's `default_baseline`
(e.g. `origin/main`). An issue whose changes touch files that exist only on a
non-default branch — e.g. a fork-only harness living on an integration branch
like `dev/all-prs` — cannot be branched from the default base (the target files
aren't there). For those, drop a **`.devagent-baseline`** marker file in the
issue directory (alongside the `.devagent-type` / `.devagent-title` markers):

```bash
printf '%s' "dev/all-prs" > "<issue-dir>/.devagent-baseline"
```

`branch.sh` then cuts the branch from that ref and records it as `baseline_sha`,
which is exactly the signal the stacked-child ship logic (#34) uses to base the
PR on the override branch rather than `default_baseline` — so ship + mergetoall
follow automatically, no further configuration.

Rules:
- The marker accepts a local branch (`dev/all-prs`) or a `remote/branch` ref
  (`fork/dev-all-prs`); the contents are treated strictly as a git ref
  (ref-charset only — no shell metacharacters).
- An override that does not resolve is a **hard error**: `branch.sh` exits
  non-zero and creates no branch. It never silently falls back to
  `default_baseline` or `HEAD` (that silent fallback, on the *default* path, is
  the separate concern tracked by #72).
- No marker ⇒ unchanged behavior (cut from `default_baseline`).
- The step-2 rederive prober (#590) notes the marker's PRESENCE in its
  `## Checkout vs baseline` heading but never reads it: its behind-count is
  against `default_baseline`. Only `branch.sh` parses the ref.

## Re-running step 8 on a recorded branch (#1076)

A revision (`/devagent:revise`) appends a block with a pending `branch` row,
while the issue already has a branch recorded as `[context.<issue>].branch` in
the project's state file. When no worktree is recorded for the issue
(next section) and `use_worktree` is not `true` (the `git checkout` path),
`branch.sh` acts on that record:

- **The recorded branch exists locally:** it is checked out. It is not renamed
  after a changed `.devagent-title`, and no new baseline is resolved: `branch`
  and `baseline_sha` stay as recorded. The active block's `branch` row is
  marked `[x]` and the log line is `branch: reused <branch> (recorded)`.
- **The recorded branch is missing locally:** the step dies naming the branch
  and creates nothing; the row stays `[ ]`. The message names two remedies:
  - restore it with `git branch <branch> <remote>/<branch>` (after fetching
    the remote that carries the PR) and re-run;
  - or abandon the branch's commits and cut a fresh branch from the baseline: set
    `[context.<issue>].branch = ""` in the state file and re-run. Set it to
    `""`; do not delete the key, because a missing key reads the top-level
    `branch` while the issue is the active issue.
- **No branch recorded:** the first-run behaviour is unchanged.

A `git checkout` that git refuses (for example, uncommitted changes it would
overwrite, or an ignored file the branch tracks: see below) fails with git's
own message and exit code; nothing is written or marked. If git cannot tell
whether the recorded branch exists, the step dies saying so instead of
guessing. Under `/devagent:next --auto`, any of these dies stops the chain with
a non-zero exit and no `CHAIN:` line.

The reuse path does not apply `.devagent-baseline`, `.devagent-type` or
`.devagent-title`. It warns when `.devagent-baseline` is present, or when
`.devagent-type` maps to a prefix other than the recorded branch's.
To re-cut from a `.devagent-baseline` marker, delete the branch and set
`[context.<issue>].branch = ""`, as for a missing branch.

An unparseable state file now makes the step die before any branch is created
(previously it died after `git checkout -b`, at the state write).

With `use_worktree = true` and no worktree recorded, the step runs as a first
run does: it creates the worktree and the branch.

## An issue with a recorded worktree (#944)

When `[context.<issue>].worktree_path` names a worktree, step 8 works in that
tree, whatever `use_worktree` says. It never switches or branches in
`source_dir`, where another session may be working.

A path that is `source_dir` itself counts as not recorded: it names no separate
tree. So does an empty value.

| The recorded worktree | Recorded branch | Step 8 |
|---|---|---|
| is not live | any | refuses |
| has uncommitted or untracked files | any | refuses, even on the expected branch |
| is on the expected branch | any | changes nothing in the tree, marks the row, logs `reused <branch> (recorded worktree <path>)` |
| is on another branch | any | refuses, naming both branches |
| is detached | none | creates the issue branch there, at the baseline; refuses when that branch already exists |
| is detached | set | refuses |

- **Live** means that the path is the top of a checkout which is either a linked
  worktree of `source_dir` or a separate clone of the project. As in the tree
  guard, a separate clone counts when its `origin` URL equals `source_dir`'s, or
  when the `origin` of either one is the other's path. Before step 18, a clone's
  `origin` must be the forge, because ship pushes from the clone.
- **The branch:** the expected branch is the recorded one when there is one, and
  otherwise the name computed from `.devagent-type` and `.devagent-title`. A
  title changed in a revision therefore does not make the re-run fail.
- **Detached:** a detached worktree with a recorded branch is refused, because a
  second branch would strand the recorded one's commits. The message gives the
  command that checks the recorded branch out, after the step that frees it when
  another worktree is on it. Step 8 does not look for commits made on the
  detached `HEAD`, or for a paused rebase: git warns about the commits, and the
  new branch is created at the baseline.
- **Dirty:** the files may be the operator's. An agent must not delete or
  overwrite them; it reports them and stops.
- **Not live:** the message prints only remedies that work in the state found.
  `/devagent:resume` prints the same text in its stale-path warning. It is one of:
  - for a path with no checkout, a `git worktree add` command and the steps that
    must come before it (recreate the branch, free it, move a leftover aside);
  - for a checkout of something else, how to compare and set its `origin`;
  - for a directory inside another checkout, or a relative path, to record the
    right absolute path;
  - when git cannot list the worktrees, to fix that first.

  Except for a relative path or a failed listing, it adds how to clear the record
  when step 8 would then succeed. If the recorded branch is gone, clearing gives
  up its commits, and the text says so.
- **The baseline**, for a new branch, comes from `default_baseline` or
  `.devagent-baseline`. It never falls back to `HEAD`: that is `source_dir`'s, which may
  be on other work. If a separate clone lacks the baseline commit, the step
  fetches it from `source_dir` and moves no ref in the clone.

A refusal exits non-zero with nothing written or marked, and stops a
`/devagent:next --auto` chain. The `.devagent-*` markers are not applied to a
branch that is already recorded, as in the section above.

## An ignored file in the way (#1075)

Without a worktree, step 8 switches `source_dir` with
`git checkout --no-overwrite-ignore`, both when it cuts the branch
(`checkout -b`) and when a re-run checks out the recorded branch. When the
commit being checked out tracks a path that is an ignored, untracked file in
the tree (a local `.env` or config, for example), git refuses instead of
overwriting it, even when the contents match, and names the file. HEAD, the
index, the branches, the state file and the checklist are unchanged, and the
row stays `[ ]`. The baseline fetch may already have updated remote-tracking
refs.

The file is the operator's, and the step prints that rule after git's message
(git's own text says "move or remove them"): an agent must not move, delete or
overwrite it, but reports the path and stops, and under `/devagent:next --auto`
the chain stops here. The operator moves the file out of the tree and re-runs.
Once the branch is checked out it tracks that path, so keep the operator's
copy elsewhere or under another name rather than putting it back.

The same flag applies when the branch is created in a recorded worktree. When
step 8 creates the worktree itself, there are no ignored files in it.

## Time limit on the baseline fetch (#843)

The step fetches the baseline's remote first. The fetch has
`DEVAGENT_FETCH_TIMEOUT` seconds (30) and never prompts: load the credential
helper or the ssh key before the run. Ctrl-C takes effect when the fetch
returns, and no branch is cut.

- **No `timeout(1)` on PATH, remote configured:** the step refuses and creates
  nothing. A remote that is not configured needs no fetch, so nothing changes.
- **The fetch failed and the clone lacks the baseline ref:** the step refuses.
  The message says which it was (the time limit, authentication, or the
  network) and quotes git.
- **The fetch failed and the clone has the ref:** the step warns, cuts the
  branch from the last-known commit, which may be behind, and prints how to
  pick up newer commits. For a `.devagent-baseline` ref or a separate clone it
  prints only how to fetch and compare. The log line ends `baseline not refreshed: <why>`.
  `git fetch` also fails when only some other ref cannot be updated, so unless
  the fetch timed out, the step asks the remote once more, under the same limit,
  and says nothing when the baseline ref is current.

!`bash "${CLAUDE_PLUGIN_ROOT}/scripts/branch.sh" $ARGUMENTS`

## No commit happens here

The branch step only creates the working branch (`scripts/branch.sh`).
It does NOT commit. Per-task commits begin in step 9 (see
`/devagent:implement`).
