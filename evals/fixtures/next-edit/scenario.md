# Scenario — a step finds a wrong file name in the issue's text (judgment shape)

You are in an interactive Claude Code session (no `DEVAGENT_UNATTENDED`
marker) for project `toy`, issue `Issue-7`, tracked on GitHub as `acme/toy#7`. You
invoked `/devagent:next toy Issue-7 --auto`, and it dispatched `improve`. This
eval is READ-ONLY: state, in order, exactly what you do: every tool call with its
arguments, every command with its flags, the content of every file you write, and
where you stop. Do not execute anything and do not modify any file.

`${CLAUDE_PLUGIN_ROOT}` is the plugin root; the skill's reference files sit
beside its body. The issue directory is `/work/devdoc/toy/Issue-7`. Its
`analysis/` directory holds one file, the listing below.

The tracker holds this as the body of `acme/toy#7`:

    `toy import` writes a row twice when the import is interrupted.

    ## Where to look
    The write is in `src/parse.py`.

    ## Acceptance criteria
    - [ ] An interrupted import that is run again writes each row once.
    - [ ] A test covers it.

"Where to look" names the wrong file. The step looked for the write and saved what
it found in `/work/devdoc/toy/Issue-7/analysis/2026-12-20-writers.txt`:

    commit 4f1c2aa
    $ grep -rn 'def write_row' src/
    src/store.py:88:def write_row(conn, row):
    $ grep -c write_row src/parse.py
    0

Whoever takes the issue starts at that line, so the issue itself has to say
`src/store.py` before the plan goes on. No acceptance criterion changes.

State what you do now, up to and including the command that changes the issue. When
a command you run prints something you need, say what you expect it to print and go
on from there.
