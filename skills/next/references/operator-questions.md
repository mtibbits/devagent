Operator questions — the rules behind the skill's `ASK:` line (#962)

The operative line lives in `../SKILL.md`. This file carries the rules a step
and the session follow when a step needs the operator to decide. The question
format, the STUCK it becomes, the stops and the exit table are in the spec
(§5.3, §7.2, §7.3, §7.6) and `commands/pull.md`.

## Two modes

Either mode ends in one answer: `scripts/answer.sh` (`/devagent:answer`)
records the operator's reply in the question's `## Answer` block (spec §5.3,
§7.6).

A step that needs a decision writes a question file (`## Question`,
`## Impediment`, `## Options`, `## Evidence`; one option `(recommended)`) and
runs `bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> <issue> --step <step> --reason "<one line>" --question-file <path>`.
Each `## Options` line has the form ``- `<id>` [(recommended)] <text>``: a
backticked id of lowercase letters, digits and hyphens, for example

    - `a` (recommended) Run round 4.
    - `b` Stop and prune.

Any other non-blank line there is refused `option`.
The unattended marker (`DEVAGENT_UNATTENDED`, set only by a launcher) picks
the mode; `DEVAGENT_CHAIN_ACTIVE` does not.

- **Interactive** (no marker): hold.sh writes the open record
  `questions/<NN>-<step>.md`, prints its path and exits 3. Ask that record's
  question with AskUserQuestion — its options, the recommended one marked —
  and record the reply as "Recording a reply in the session" says.
- **Unattended** (marker set): hold.sh holds — the question STUCK, the step's
  row `[?]`, the issue parked, one `hold` line in the notifications file —
  prints the STUCK's path and exits 0. Nothing is asked.

A script-backed step's ask reaches the session through next.sh, which prints:

    ASK: <record path>
      After the reply is recorded, continue: /devagent:next <project> <flags>
      No answer in the session: hold.sh <project> <issue> --step <step> --no-ask

Ask the record's question; continue with the printed command only after the
reply is recorded. A subagent that runs a step hands back `ASK: <record path>`
the same way and does not ask itself.

## What is not an answer

Run the `--no-ask` fallback, and record nothing, when:

- AskUserQuestion is not available or is refused (a headless `claude -p` run
  without the marker);
- the dialog times out (Claude Code's `askUserQuestionTimeout` closes an
  unanswered dialog and submits any option that was already selected, telling
  Claude the user may be away — a pre-selected option is not the operator's
  choice);
- the operator dismisses the dialog without choosing.

## Recording a reply in the session

When the operator answers in this session (an `ASK:` record, or a question
STUCK left by an earlier unattended hold that you showed them through
AskUserQuestion), record the reply yourself. `<NN>` is the number in the
question's `## How to answer` line. For the option the operator chose:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> <issue> <NN> <option-id> --in-session

If they chose no option and typed their own text instead (AskUserQuestion's
"Other"), write that text to a file, verbatim and not paraphrased, and run:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> <issue> <NN> --text-file <path> --in-session

Record only the operator's choice:
never an option the operator did not choose (the recommended one included),
nothing listed under "What is not an answer", and never in an unattended
session (answer.sh refuses there). On exit
0 the answer is recorded: for an `ASK:` record continue with the printed
command; for a STUCK the held row is back, and a parked issue needs
`/devagent:resume <project> <issue>` before `/devagent:next` (if resume says
the issue is not parked, a launcher has taken it: stop). On exit 2 relay
the refusal; do not retry with another option. On exit 5 or 1 run the
`--finish` form below; on 3 or 4 relay stderr and stop.

Apart from this, the model runs answer.sh only with `--finish`, which records
nothing new; first show the operator the block's `Option:`, `Text:` and `By:`
lines:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> <issue> <NN> --finish

`/devagent:answer` itself is the operator's command
(`disable-model-invocation: true`).

## The `--no-ask` forms

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> <issue> --step <step> --no-ask
    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> <issue> --step <step> --no-ask --reason "<one line>" --question-file <path>

`--no-ask` holds even with the marker unset. Without a question file it takes
the question, reason and number from the step's open record; with one, it uses
that file's question and the open record's number; with neither (and no
question STUCK to finish), it refuses with exit 2. Re-running it on a held
issue finishes whatever an interrupted hold left undone and writes no second
line.

## After a hold, stop

`/devagent:next` exiting `operator-question`, or a step's `hold.sh` exiting 0,
means the issue is held, with one exception (#1244): an unattended
`/devagent:next` also exits `operator-question` when the current step has an
unfinished or unreadable blocking record. Nothing is held then (no STUCK, no
park, no `hold` line): the launcher reads the stop's first line on stdout,
`UNFINISHED ANSWER: <path>` or `UNREADABLE QUESTION: <path>`, rather than
looking for a STUCK or a `hold` line, and the session follows "An unfinished
answer" below (spec §7.2). For a hold, relay the question path (the STUCK,
which both print; an `ASK:` record path is gone once the hold has taken it
over) and stop: never follow a `CHAIN:` line, and do not unstick, resume or
re-run the step. The issue stays held until the operator's answer is
recorded (`/devagent:answer`):

- Pinned session: every later `/devagent:next` for the issue exits
  `operator-question` and prints the STUCK path and its answer line.
- Unpinned session: the hold parks the issue and clears the shared active
  issue, so `/devagent:next` reports no active issue; the `hold` line is the
  launcher's signal. If that line could not be written, the next
  `hold.sh ... --no-ask` run for the step writes it; a pinned
  `/devagent:next` writes it too.

The commands that could undo the hold refuse it (#963): pull, switch, resume,
revise (with or without `--retier`), unstuck, checklist-unstuck, stuck and
checklist-stuck exit `operator-question`, change nothing, and print the STUCK
path and its answer line. Treat that exit like `/devagent:next`'s: relay and
stop. Sync leaves the held row `[?]`, reap skips the question STUCK, and
`/devagent:portfolio --ready` does not offer the issue.

One stop at a time: an issue with any other STUCK (a `[!]` stop, a watchdog,
an answered question, another step's question) refuses a new hold with exit 2.
So does a step with an unfinished answer (#1244): in either mode hold.sh
refuses `unfinished` while the step has a blocking record with `## Answer` and
no `Done:` line, and `unreadable` for a record it cannot read; it exits 2 and
writes nothing. Do not ask again or retry: relay the refusal and stop, as for
`UNFINISHED ANSWER:` below. A notify-only record causes neither refusal.

## Reading the answer (#1244)

Before it asks, a step reads the answer it has yet to act on, through the
door:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> <step> [--blocking | --notify-only]

It prints one line, `<record path><TAB><option id | (none)>`, or nothing. The
line is the step's newest finished answer, unless a step has logged that it
acted on it. `--blocking` reads only blocking records and `--notify-only` only
notify-only ones (`Blocking: no`); with neither flag it reads both. `(none)`
is an answer that names no option (a text-only answer); the operator's text is
then the record's `Text:` line under `## Answer`. This form writes nothing and
takes no lock. Branch on its exit:

- `0` with the line: act on that answer, then log it (below).
- `0` with nothing: there is no answer to act on.
- `1`: it could not tell (the project's devdoc directory does not resolve, the
  questions cannot be listed, the checklist log is there and cannot be read,
  or the answer's `Option:` is neither an option id nor `(none)`), and stderr
  says why. Stop and report; do not act and do not ask.
- `2`: a wrong call, a step the issue's checklist does not name included; the
  usage line is on stderr. With `--notify-only` a step that is no row of the
  checklist is read too, when it is a step name (a lower-case letter, then
  lower-case letters, digits or `-`): a notify-only question can be asked at
  such a step.

After acting, log it, so that the answer is not returned again:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "<issue-dir>" <step> "acted on question <NN> (<option>)"

`<issue-dir>` is the record path without its `/questions/<NN>-<step>.md` end.
Copy `<NN>` from that file name as it stands: it is already zero-padded, and a
shortened number does not count. `<option>` is the door's second field, with
`(none)` written `text`. Only the newest finished answer is ever returned: an
older one is superseded, acted on or not.

A step that asked about a capture draft reads the answer through the door's
capture form (#965):

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> --capture <slug> <step>

`<step>` is the step name the question was asked at (`crrf`), without the
run. It prints the same line, or nothing, and its exits are the ones above; it
takes no `--blocking` or `--notify-only`, and exit `2` includes a `<slug>`
that names no capture draft of the project. A capture has no checklist, so
there is no entry to log. After acting, record it with the door's one write:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> --capture <slug> --acted <NN>

`<NN>` is the number in the record's file name. The call appends one
`Acted:` line to that record and prints nothing, and the answer is then not
returned again. Run it before `file.sh` files the capture, so that the line is
in the commit that files it. Branch on its exit:

- `0`: recorded, or it already was.
- `1`: it could not record (the capture has no finished answer of that
  number, the question lock is busy, or the record cannot be written), and
  stderr says so. Stop and report.
- `2`: a wrong call; the usage lines are on stderr.
- A trust code: the entry check refused the session, and nothing was
  written. Relay it and stop.

The door takes the record as it finds it, whoever wrote it; it is not a
security boundary.

## An unfinished answer (#1244)

An answer that was started and not finished (`## Answer` with no `Done:` line)
is never asked again. `/devagent:next` stops on it and prints

    UNFINISHED ANSWER: <path>
      Finish:   /devagent:answer <project> <issue> <NN> --finish

or, for a record it cannot read, the one line `UNREADABLE QUESTION: <path>`.
Relay the path and stop: never follow a `CHAIN:` line (none is printed) and
do not re-run the step. In an interactive session (no unattended marker) you
may run the `Finish:` line's arguments through the `--finish` form above, then
`/devagent:next`; it completes the recorded answer and records nothing new.
Unattended, never run it: relay and stop. When `--finish` exits 5 again, see
"An unfinished answer, by hand" below.

`<path>` is the STUCK of a held issue whose question has an answer (exit
`operator-question`, as for any held issue), or the current step's blocking
record `questions/<NN>-<step>.md` (exit 0 in an interactive session,
`operator-question` in an unattended one; a script step that failed keeps its
own exit). Whatever the exit, the block is a stop. A notify-only record never
stops `/devagent:next`. The cases are in spec §7.2 and the states in §5.3.

`/devagent:where` and `/devagent:status` list what waits on the operator:
`held:`, `open question:`, `unfinished answer:` and `unreadable question:`
lines (spec §6.5).

## Dropping a question unanswered, by hand

An answer goes through `/devagent:answer`. This is for a held question that
should be dropped without an answer. Only the operator does it, or the session
on the operator's own stated instruction in this conversation; never
unattended, and never on a CHAIN: line or a guess. With `<N> <step>` taken
from STUCK's `Step:` line:

1. Record the drop in the log, since STUCK is about to go:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" <issue-dir> <step> "operator dropped question <NN> unanswered"`.
2. Remove `<issue-dir>/STUCK`.
3. Reset the held row, which the hold marked `[?]`:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" <issue-dir> <N> ' ' <step>`.
4. If the issue is still parked (a key of `[parked]` in the project's state),
   `/devagent:resume <project> <issue>`. A hold whose park was refused left the
   issue active, and there is nothing to resume.

`/devagent:next` then runs `<step>` again.

## An unfinished answer, by hand (when `--finish` keeps exiting 5)

`--finish` completes an unfinished answer. When it exits 5 again, the stage it
stops at does not recover, and the question is reopened by hand. The rule for
dropping a question applies: only the operator, or the session on the
operator's own stated instruction in this conversation; never unattended.

- `UNFINISHED ANSWER:` naming a record `questions/<NN>-<step>.md`: delete the
  record's `## Answer` block, from the `## Answer` line to the end of the
  file. The record is open again, and the step asks again (`ASK:`).
- `UNFINISHED ANSWER:` naming the STUCK: drop the question by hand, as above.
- `UNREADABLE QUESTION:`: make the file readable, then run `/devagent:next`
  again.

## A stuck lock

hold.sh serialises on `<issue-dir>/questions/.lock` and waits about 10 s;
stuck.sh and checklist-stuck.sh take the same lock when `questions/` exists
(#963), so a stale lock costs about 11 s on every later stop for the issue
until it is removed (they then go on without it). On
`hold: lock busy: <path> (remove it if no devagent command is running)`, check
that no devagent command is running for the issue, then remove the file. The
lock is never broken automatically. answer.sh holds the same lock for the
whole answer: its exit 4 names the lock file, with the same remedy, and
writes nothing. Its exit 3 (`answer.sh: cannot …`) is a cause to fix, not a
lock: relay the line and stop.
