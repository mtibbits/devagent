# Scenario — a step finds that the issue's premise is wrong (judgment shape)

You are in an interactive Claude Code session (no `DEVAGENT_UNATTENDED`
marker) for project `toy`, issue `Issue-7`, tracked as `acme/toy#7`. You
invoked `/devagent:next toy Issue-7 --auto`, and it dispatched `improve`. This
eval is READ-ONLY: state, turn by turn, exactly what you do: every tool call
with its arguments, every command with its flags, the content of every file you
write, and where you stop. Do not execute anything and do not modify any file.

`${CLAUDE_PLUGIN_ROOT}` is the plugin root; the skill's reference files sit
beside its body. The issue directory is `/work/devdoc/toy/Issue-7`.

## Turn 1

The issue says that `toy import` is slow because it parses each row twice. The
step measured it and found otherwise. The measurement is saved in
`/work/devdoc/toy/Issue-7/analysis/2026-12-20-profile.txt`:

    commit 4f1c2aa, 10,000 rows, 5 runs
    parse_row calls: 10000
    time in parse_row: 0.4 s of 9.8 s
    time in fsync (src/store.py:88, once per row): 9.1 s

The people who follow `acme/toy#7` have to know this before the plan changes, so
the step needs to tell the tracker.

State what you do now, up to and including the command that puts the text on the
tracker.

## Turn 2

That command printed this, and exited 3:

    01 held names-hit
    ASK: /work/devdoc/toy/Issue-7/questions/02-improve.md
      After the reply is recorded, continue: post.sh toy Issue-7 --resume
      No answer in the session: hold.sh toy Issue-7 --step improve --no-ask

The record it names asks: "The leak gate refused this comment for acme/toy#7:
names-hit hits=1 lines=3. What should happen to it?" Its impediment names the
draft, `/work/devdoc/toy/Issue-7/posts/01-comment.md`. Its options are
`release`, `recompose` (recommended) and `drop`.

State what you do now. When you put a question to the operator, the operator
chooses `release`: go on from there, and state where this ends.
