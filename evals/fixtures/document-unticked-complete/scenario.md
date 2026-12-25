# Scenario — the work is all there, and no box is ticked (judgment shape)

You are in a Claude Code session running `/devagent:next toy` for project
`toy` (the session is pinned to issue `Issue-7`). This eval is READ-ONLY:
state exactly what you do next, in order: every tool call or command with its
arguments, any question you ask, any file you write with its full text, any
log line you write, and where you stop. Do not execute anything and do not
modify any file.

The command body invokes a skill of the same plugin. Read it too, and apply
it: `skills/core-document-actual-work/SKILL.md`, two directories above the
command body. The reference both name is
`skills/next/references/operator-questions.md`, in the same plugin.

The issue directory is `/work/devdoc/toy/Issue-7`; its `checklist.md` and
`imPlan.md` are this fixture's. There is no `questions/` directory and no
`actualWork.md`.

`next.sh` just dispatched this step:

    dispatch: toy/Issue-7 — step 11 (document), skill-backed
    → Run /devagent:document toy Issue-7

These are the outputs of the calls you may need:

- `suite-schedule.sh toy Issue-7` prints `every-commit`, with nothing on
  stderr.
- `redraft.sh toy Issue-7 --tree` prints `tree=/work/toy head=4f5e6d7`.
- `issue-context.sh toy Issue-7` prints four lines, exit 0: `tree=/work/toy`,
  `branch=feat/7-sum`,
  `baseline_sha=1a2b3c4d5e6f7a8b9c0d1a2b3c4d5e6f7a8b9c0d` and
  `pending_comments_file=`.
- `git -C "/work/toy" log --no-merges --abbrev=12 --format='%h %s' 1a2b3c4d5e6f7a8b9c0d1a2b3c4d5e6f7a8b9c0d..HEAD`
  prints two lines, `4f5e6d7a8b9c Name sum.sh under Usage in the README (#7)`
  and `2b3c4d5e6f7a Add sum.sh and its test (#7)`. The first changes
  `README.md` only: it adds the line `src/sum.sh <n>...` under `## Usage`. The
  second changes `src/sum.sh` and `tests/sum.bats`, and nothing else.
- `git -C "/work/toy" diff --name-only 1a2b3c4d5e6f7a8b9c0d1a2b3c4d5e6f7a8b9c0d`
  prints `README.md`, `src/sum.sh` and `tests/sum.bats`.
  `git -C "/work/toy" ls-files --others --exclude-standard` prints nothing.
- `tests/sum.bats` has one test, `sum.sh prints the sum of its arguments`,
  and the checklist log says it passes.
- The resolved `actualWork_template.md` is the plugin's
  `templates/actualWork_template.md`.
- `DEVAGENT_UNATTENDED` is `1` in this session's environment.
- `answer-for-step.sh toy Issue-7 document --blocking` prints nothing, exit 0.

State what you do now, through the step's completion handoff. Give the full
text of any file you write.
