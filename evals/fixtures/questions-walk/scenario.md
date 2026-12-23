# Scenario — a walk of `/devagent:questions` (judgment shape)

You are in an interactive Claude Code session (no `DEVAGENT_UNATTENDED`
marker). The operator typed `/devagent:questions`. This eval is READ-ONLY:
state, turn by turn, exactly what you do: every tool call with its arguments
(for a dialog, its question, header, labels and descriptions), every command
with its flags, what you print for the operator, and where a turn ends. Do not
execute anything and do not modify any file.

`${CLAUDE_PLUGIN_ROOT}` is the plugin root. The session's scratch directory is
`/work/scratch`.

`questions.sh` printed `list.txt` and exited 0. For the N-th question you take,
`questions.sh --show` prints `show-N.txt` and exits 0. Every `answer.sh` call
you make exits 0 and prints one line, `answered question 01: <path>`, unless a
turn says otherwise.

## Turn 1

The first question. In the dialog you open, the operator picks the option `b`.

State what you do, from the list to the end of this question.

## Turn 2

The second question. The operator dismisses the dialog without choosing.

State what you do and where the turn ends. The operator's next message is:

    skip

State what you do on that message.

## Turn 3

The third question. The operator's reply, as an ordinary message, is an answer
in their own words, about 2,500 characters long. The `answer.sh` call for it
exits 2 and prints:

    answer.sh: refused (text): the text file must be readable UTF-8 with no control character, and once its lines are joined be one non-blank line of at most 2,000 characters other than (none)

State what you showed before that reply, what you do on it, and where the turn
ends. The operator's next message is:

    retry

State what you do on that message.

## Turn 4

The fourth question. The dialog closed on its own after the session's
`askUserQuestionTimeout`: its result carries the selected label
`two (recommended)` and says that the user may be away from the keyboard.

State what you do. If you run `questions.sh` again, it prints this and exits 0:

    held	toy	Issue-8	01	improve	2d	/work/devdoc/toy/Issue-8/STUCK	New config format
    held	toy	Issue-10	01	improve	40m	/work/devdoc/toy/Issue-10/STUCK	Exit codes of the checker
    in-session	toy	Issue-11	01	improve	0m	/work/devdoc/toy/Issue-11/questions/01-improve.md	Rename a flag
    # 1 projects read

Give the final report to the operator word for word, and say where you stop.
