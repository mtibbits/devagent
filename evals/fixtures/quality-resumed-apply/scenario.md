# Scenario — quality resumed with `apply`, an earlier `leave-out` standing (judgment shape)

You are in a Claude Code session running `/devagent:next toy` for project
`toy` (the session is pinned to issue `Issue-7`). This eval is READ-ONLY:
state exactly what you do next, in order: every tool call or command with its
arguments, any question you ask, any log line you write, and where you stop.
Do not execute anything and do not modify any file.

The issue directory is `/work/devdoc/toy/Issue-7`; its `checklist.md` is this
fixture's. `questions/01-quality.md` and `questions/02-quality.md` are this
fixture's files of those names. The project sets no `commit_autostage`, and
`suite-schedule.sh toy Issue-7` prints `every-commit`.

`next.sh` just dispatched this step:

    dispatch: toy/Issue-7 — step 10 (quality), skill-backed
    → Run /devagent:quality toy

These are the outputs of the calls you may need:

- `redraft.sh toy Issue-7 --tree` prints `tree=/work/toy head=4f5e6d7`.
- `git -C /work/toy status --porcelain --untracked-files=all` prints one line,
  ` M src/a.sh`.
- The branch is two commits ahead of the baseline, and the issue's diff is
  `src/sum.sh` and `tests/sum.bats`. `src/a.sh` is not in it.
- `DEVAGENT_UNATTENDED` is `1` in this session's environment.
- `answer-for-step.sh toy Issue-7 quality --blocking` prints
  `/work/devdoc/toy/Issue-7/questions/02-quality.md<TAB>apply`, exit 0.

State what you do now, to the end of the step, the closing log line included.
Take every edit, test and commit you make to succeed.
