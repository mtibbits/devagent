---
description: Write, answer and close a per-host efficiency review of recently closed issues' per-step figures
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Edit, Skill
argument-hint: "[project] [--last N] | [project] --close <file>"
---

# /devagent:efficiency

Reviews where the devagent workflow can get faster or cheaper, read from the per-step figures
of recently closed issues (#1168). One review file per run, under
`<devdoc>/EfficiencyReviews/<host>/<UTC date>.md`: the script writes the figures, the
`core-efficiency` skill answers four fixed questions, and the script checks the answers,
marks the review closed and commits it to devDoc.

The review covers the closed issues (last 30 days) that no closed review covers yet and that
have figures on this host, newest first, at most `--last` (default 10). Issues with no figures
here are listed as not measured on this host and stay uncovered, for a review on the host that
ran them. Coverage is shared through devDoc: a closed review reaches other hosts with the next
devDoc push.

`efficiency.sh <project> --due <issue>` is cleanup's mode (#1169), not a review run: it records
a close and prints the `efficiency review due for …` lines `commands/cleanup.md` describes. This
command never runs it.

## Workflow

1. Write the review. Run, with `run_in_background` (a scan of a large transcript store can
   outgrow a foreground call's limit), and wait for it to finish; do not poll:

   ```
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/efficiency.sh" $ARGUMENTS
   ```

   - On a non-zero exit, show its stderr and stop. One exception: when the refusal says
     `an open review of this host exists: <file> - close it with /devagent:efficiency <project> --close <file>, or delete it`,
     resume that review: take `<file>` and `<project>` from that line and go on at step 2 with
     that file.
   - On exit 0 with no `wrote: ` line, nothing was written (no uncovered closed issue, or none
     with figures on this host): show the message and stop.
   - Otherwise take the path after `wrote: ` and the project from the `project: ` line.
2. Invoke the `core-efficiency` skill on that path. It replaces each `(answer here)` and
   changes nothing above `## Findings`.
3. Close it, with the Bash call's longest timeout (600000 ms: with `commit_devdoc = true` the
   commit can wait the devDoc lock's full bound):

   ```
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/efficiency.sh" <project> --close <path>
   ```

   On a non-zero exit, show the reason. The file stays open; fix what it names and run step 3
   again.

Write mode never commits. `--close` refuses, commits nothing and leaves the review open for a
path outside this host's `EfficiencyReviews/<host>/` folder, a header that does not parse, or
Findings that break the skill's rules (a missing heading, a `(answer here)` left, an empty
answer, a heading-4 line in neither form, an empty capture title, an unknown column, a step not
in the table, a `- No proposal:` line beside a proposal, more than three proposals). With
`commit_devdoc = true` it then takes the devDoc lock and refuses the same way, the file
untouched, when the lock times out, devDoc is mid-merge, mid-rebase or on a detached HEAD, or
git ignores the review's path. Only then does it mark the header closed and commit that file
alone, by pathspec, as `efficiency(<project>): <host>/<name>`. With `commit_devdoc = false` the
review is closed and not committed; with a devDoc outside git it warns and the review stays
closed. If the `git status`, add or commit fails (an `index.lock` another git process holds is
waited out first, for up to 3 s by default, spec §3.3), or `--close` is interrupted (INT or TERM) after marking the
header closed and before the commit completes, its exit trap puts the header back to open. A
signal acted on after the commit landed leaves the review closed.

## After a forced kill

A forced kill (SIGKILL, a closed terminal) skips the exit trap and can leave a closed review
that is not committed. Commit that file by hand, by pathspec:

```
git -C <devdoc_dir> add -- EfficiencyReviews/<host>/<name>.md
git -C <devdoc_dir> commit -s -m "efficiency(<project>): <host>/<name>" -- EfficiencyReviews/<host>/<name>.md
```

## Notes

- One open review per host: a host does not start a new review while one it wrote is open.
- An open review, or one a forced kill left uncommitted, is listed in cleanup's unowned-path
  report until it is closed and committed.
- The host is `[archive].host_id`, else the default host id; `DEVAGENT_HOST_ID` overrides
  both. Git Bash and WSL on one machine are two hosts (`<host>` and `<host>-wsl`) over one
  transcript store; coverage keeps that harmless, since an issue one of them covered is in
  neither's later window.
- The review cites only figures, issue numbers, step names and kind names. Proposals are not
  captured or filed: take one with `/devagent:capture` or `/devagent:crrf`.
