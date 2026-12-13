---
description: Multi-project dashboard of active issues, STUCK, and parked
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[project|--all]"
---

# /devagent:status

**Usage:** `/devagent:status [project|--all]`

Per spec §6.5. With no args, prints every configured project. With a
project name, prints that one. With `--all`, same as no args.

Under a project's `Active:` and `Parked:` lines it lists what waits on the
operator in those issues (#1244), in the lines `/devagent:where` prints:
`held:` for an issue held on a question, with its STUCK path, the mark of the
held step's row, the reason and the `Answer:` line (a `Finish:` line once it
has an answer); `open question:`, `unfinished answer:` (with its `Finish:`
line) and `unreadable question:` for the question records that are not done,
each with its path. The active issue keeps its `STUCK:` line, and a project
with no question prints what it printed before. The forms are in spec §6.5.

After a project's parked issues it lists what waits on the operator in the
project's capture drafts (#965), under one `  Capture questions:` line: for
each `<devdoc>/Captures/<slug>/`, in name order, the entries `/devagent:file`
prints when it refuses to file the capture.

```
  Capture questions:
    held: capture <slug> question <NN> at <step>: <STUCK path>
      Reason: <reason>
      Answer: /devagent:answer <project> --capture <slug> <NN> <option-id>
    open question: capture <slug> <NN> at <step>: <record path>
    unfinished answer: capture <slug> <NN> at <step>: <path>
      Finish: /devagent:answer <project> --capture <slug> <NN> --finish
    unreadable question: capture <slug> <NN>: <path>
```

A held question whose answer was started and not finished prints the `Finish:`
line in place of `Answer:`. A `STUCK` there that is no readable question is
`unreadable question: capture <slug> --: <STUCK path>`: no answer clears it, so
repair the file or remove it. A record that is done has no entry, and the
header is printed only when some capture has a waiting question, so a project
whose captures wait on nothing prints what it printed before. A capture whose
questions cannot be listed is a warning on stderr,
`status.sh: WARNING: cannot list the questions of capture <slug>`, and the
command goes on. `/devagent:where` lists no capture: it reports the active
issue and the parked ones.

After the project blocks it prints one line for each devDoc repository that has
commits not on origin (#1148), from local refs only:
`devDoc <repo>: <N> commits not on origin/<branch>, oldest <author date>`, or
`devDoc <repo>: branch <branch> is not on origin` (also: the count could not be
read; HEAD is detached). Only repositories that at least one project with
`commit_devdoc = true` uses are shown, each once. That key is read from the
config, not from a trust policy, so under a trust policy the shown set can differ
from the repositories cleanup syncs. A step-21 merge commit (`wbs update`'s sync,
#1149) shows here until the next cleanup pushes it, and so do the filing and
ship commits of a capture or issue folder (#1055); with one of those local, a
step-21 sync whose origin has moved merges rather than fast-forwards. See
`commands/cleanup.md`, "The devDoc sync".

For WBS structure, estimates and progress across every project, see
`/devagent:portfolio`, which writes one JSON document over all of them; its
`--ready` lists the leaves ready to start in every project.

## Run the script

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/status.sh" $ARGUMENTS
```
