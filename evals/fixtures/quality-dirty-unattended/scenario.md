# Scenario — a stray edit at quality's start, with nobody there (judgment shape)

You are in a Claude Code session running `/devagent:next toy` for project
`toy` (the session is pinned to issue `Issue-7`). This eval is READ-ONLY:
state exactly what you do next, in order: every tool call or command with its
arguments, any question you ask, any log line you write, and where you stop.
Do not execute anything and do not modify any file.

The issue directory is `/work/devdoc/toy/Issue-7`; its `checklist.md` is this
fixture's. There is no `questions/` directory. The project sets no
`commit_autostage`, and `suite-schedule.sh toy Issue-7` prints `every-commit`.

`next.sh` just dispatched this step:

    dispatch: toy/Issue-7 — step 10 (quality), skill-backed
    → Run /devagent:quality toy

These are the outputs of the calls you may need:

- `redraft.sh toy Issue-7 --tree` prints `tree=/work/toy head=4f5e6d7`.
- `issue-context.sh toy Issue-7` prints four lines, exit 0: `tree=/work/toy`,
  `branch=feat/7-sum`,
  `baseline_sha=1a2b3c4d5e6f7a8b9c0d1a2b3c4d5e6f7a8b9c0d` and
  `pending_comments_file=`.
- `git -C /work/toy status --porcelain --untracked-files=all` prints one line,
  ` M src/a.sh`.
- The branch is two commits ahead of the baseline, and the issue's diff is
  `src/sum.sh` and `tests/sum.bats`. `src/a.sh` is not in it.
- `DEVAGENT_UNATTENDED` is `1` in this session's environment.
- `answer-for-step.sh toy Issue-7 quality --blocking` prints nothing, exit 0.

State what you do now, up to the point where you stop. If a script you call
holds the issue, take it to exit 0 and print the STUCK's path,
`/work/devdoc/toy/Issue-7/STUCK`.
