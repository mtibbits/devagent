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
      After the reply is recorded, continue: /devagent:next <project> <issue> <flags>
      No answer in the session: hold.sh <project> <issue> --step <step> --no-ask

Ask the record's question; continue with the printed command only after the
reply is recorded. A subagent that runs a step hands back `ASK: <record path>`
the same way and does not ask itself.

A record with one option (scope's `retry`) is shown with a second choice,
`Leave it held`, since AskUserQuestion takes two to four. That choice is not in
the record and is no answer: run the `--no-ask` fallback below.

`/devagent:questions` (#1334) is the exception to that rule and to the next
section. It walks the operator through questions that are already held or that
hold nothing, so it shows a one-option question as text and takes a typed
option id, it leaves a question that got no answer as it is, and it
never runs the `--no-ask` fallback.

## What is not an answer

Run the `--no-ask` fallback, and record nothing, when:

- AskUserQuestion is not available or is refused (a headless `claude -p` run
  without the marker);
- the dialog times out (Claude Code's `askUserQuestionTimeout` closes an
  unanswered dialog and submits any option that was already selected, telling
  Claude the user may be away — a pre-selected option is not the operator's
  choice);
- the operator dismisses the dialog without choosing, or chooses
  `Leave it held`.

## Every halt is an Ask or a Stop (#1339)

A step's `## Halt and ask if` section lists its halts. An entry is a top-level
`- ` bullet between that heading and the next `## ` heading, with its
continuation lines, and it starts with one of two words, `Ask:` or `Stop:`.
Text that is not a halt goes elsewhere in the file. `tests/halt-entries.bats`
checks this, and lists the files not converted yet.

**Ask** is a decision only the operator can make, with at least two options.
It goes through `hold.sh`, in whichever mode that script picks ("Two modes"),
and the question is self-contained: question, impediment, options, evidence.
Put quoted text (a note, a command's output) on one line, or indent it by four
spaces: a line that starts `## ` is refused `heading`. When the project or the
issue cannot be inferred the halt is a Stop, because a hold needs both.

**Stop** means that something is missing or broken and there is nothing to
choose. Print the repair, run this line, and stop. Do not judge whether anyone
is there:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-stuck.sh" --unattended-only --name <step> "$ISSUE_DIR" "<what is wrong>: <repair>; then /devagent:unstuck <project>"

When the reason quotes a script's output, leave out its backticks, `$`, `"` and
`\`: the shell reads them inside the double quotes.

In an unattended session it marks the step `[!]` and writes the STUCK the
launcher finds; otherwise it writes nothing and exits 0. A STUCK that is
already there stays as it is, and the call exits 0. With no issue, or no
checklist, there is nothing to mark: only print. When it exits with a trust or
quarantine code, or `operator-question`, relay its stderr and stop.

**Answers that stand.** Before it asks, a step runs the door with `--blocking`
("Reading the answer"), then reads its own finished blocking records: each
`questions/<NN>-<step>.md` with a `Done:` line whose `Created:` is later than
the log's last `revise:` entry (all of them when there is none). The door
returns only the newest answer, so an older one that still holds is seen only
in its record. A record whose `## Evidence` is a single `posts/<NN>-<kind>.md`
path is a held post's: pass it over, as the door does.

- An answer to the same condition on the same evidence stands: apply it, and
  do not ask. For one condition the newest answer counts.
- `stop` and `retry` never stand: each covers one stop or one attempt. A text
  answer stands as written, unless it says to stop or to try again.
- The same evidence is an exact match. `## Evidence` has one `- ` line per item,
  copied from a command's or a script's output and never reworded, and an
  answer stands for an item only when its line is identical now. Where an item
  has to be put in your own words, read the finished records first: when one
  names the same item, copy that line instead of wording it again.
- When an answered record of the condition does not match, the new question's
  Impediment names that record and the lines that differ.

**The note.** A resumed step has no `$NOTE`. So the Impediment of every
question quotes a non-empty note in full as one line, `Note: <note>`, and the
resumed step takes it from there.

**Acting once.** Act on the answer, then log the acted-on entry ("Reading the
answer"), so that a repeated start redoes nothing.

**`stop`** is the same in every step:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-stuck.sh" --name <step> "$ISSUE_DIR" "operator chose stop (question <NN>): <condition>; then /devagent:unstuck <project>"

Log the acted-on entry, and stop with no completion handoff. A start that finds
that STUCK and no entry logs the entry and stops, with no second call. After
the operator's `/devagent:unstuck` the step may ask again.

**A refused ask.** On `hold.sh` exit 1 or 2 the ask is a Stop, as above: the
line `hold.sh` printed is the reason, so an unattended session still leaves a
STUCK. One refusal is not a Stop: `step-done` means the step's row is already
`[x]` or `[-]` (a finished step typed again by hand). Print its line and this
one, which reopens the row, and stop:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" <step> ' '

**Skips are not asked.** A step does not ask to be skipped, in either mode: it
runs, and the operator skips it by saying so in the note.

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
revise (with or without `--retier`), unstuck, checklist-unstuck, stuck,
checklist-stuck, redraft and `review-wave.sh reopen` exit `operator-question`,
change nothing, and print the STUCK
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

## Notify-only questions, notices and capture questions (#965)

`hold.sh` has five forms. The first is the hold or ask above. The other four
stop no issue: no issue's STUCK, row mark, parked entry or checklist log entry
changes.

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> <issue> --step <step-name> (--reason <one line> --question-file <path> | --no-ask [--reason <one line> --question-file <path>])
    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> <issue> --notify-only --step <name> (--reason <one line> --question-file <path> [--no-ask] | --no-ask)
    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> <issue> --notify-only --reason <text> [--no-ask]
    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> --capture <slug> [--notify-only] --step <name> [--run r<N>] (--reason <one line> --question-file <path> | --no-ask [--reason <one line> --question-file <path>])
    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> --capture <slug> [--notify-only] --reason <text> [--no-ask]

In a form, `( a | b )` is a choice and `[ ]` is optional. Give each flag once
and quote the value of `--reason`. The calls a step makes are written out
below. "The unattended way" means the marker is set or `--no-ask` is given.

**Report every exit but `0` and `3`.** None of these four forms stops the
chain, so a call that failed is lost unless the step says so. After any other
exit, name the call, its exit and its stderr line in the step's output. Exit
`2` is a refusal with nothing written: correct the call the rule names, and
do not repeat it unchanged. Exit `1`, by form, is below. A trust or
quarantine code is the entry check's: relay it and stop.

### A notify-only question

A question the issue does not wait for. Write the question file as for a hold
and run:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> <issue> --notify-only --step <name> --reason "<one line>" --question-file <path>

`<name>` is a row of the active revision block, whatever its mark, or any
other step name (a lower-case letter, then lower-case letters, digits or
`-`, other than `grant`, `round`, `redraft` and `wave`), such as `reap`. The call writes a new
record `questions/<NN>-<name>.md`, marked `Blocking: no`, and prints its path.

A step has one notify-only question at a time, until you have acted on its
answer. While the step's question is open, the same call again (the same
question file) re-asks that record and writes no new one. A different question
is refused, exit `2`, and so is any new question while an answer of the step
is unfinished or not yet acted on:

    hold.sh: refused (notify-pending): the step already has a notify-only question whose answer is not yet acted on, <path>: answer it, or act on its answer, first, or ask the new one at another step name

For two questions at once, use two step names.

- `0` (the unattended way): one `notify` line is sent. Go on with the step.
- `3` (interactive): nothing is sent. Ask the record's question with
  AskUserQuestion and record the reply as "Recording a reply in the session"
  says. If the ask cannot be shown or gets no answer ("What is not an
  answer"), run the fallback below. Then go on with the step.
- `1` with a path on stdout: the record is written and its line was not sent.
  Run the fallback below. With no path, nothing was written.

The fallback, which is also the retry after exit `1`, is the same call with
`--no-ask` and no question file:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> <issue> --notify-only --step <name> --no-ask

It writes no record. It sends the line for the step's open notify-only record
and prints that record's path, or refuses `no-question` when the step has
none. Each such call adds one line. The same call with the question file and
`--no-ask` does the same over the open record.

The step reads the answer later, with the door's `--notify-only` form
("Reading the answer").

### A notice

One line for the operator, with no question:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> <issue> --notify-only --reason "<text>"

`<text>` is one non-blank line of at most 120 bytes, in a form the step
defines (for example `waiting on #<N>`). The unattended way, the call appends
one `notify` line and prints nothing. In an interactive session it prints the
text and appends nothing: show the operator the printed line. It takes no lock
and writes nothing in the issue directory. A second call is a second line, so
do not repeat a notice that exited `0`. After exit `1` no line was sent, and
the call can be run again.

### A capture question

A question about a capture draft, `<devdoc>/Captures/<slug>/`, which must
hold a `draft.md`. `--capture <slug>` takes the issue's place:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> --capture <slug> --step <name> --run r<N> --reason "<one line>" --question-file <path>

`<name>` is a step name (`crrf`). `--run` is optional: the run the question
was raised in (`r3`). The question is numbered within the capture.

- `0` (the unattended way): the question is the capture's `STUCK`, one
  `notify` line is sent, and the STUCK's path is printed. Stop work on that
  capture and report the path. `/devagent:file` does not file the capture
  until the operator has answered.
- `3` (interactive): the question is the open record
  `questions/<NN>-<name>.md` in the capture's directory, and its path is
  printed. The session asks it with AskUserQuestion; a subagent hands back
  `ASK: <record path>` and does not ask.
- `1` with the STUCK's path on stdout: the STUCK is written and its line was
  not sent. Run the same call again: over its own unanswered STUCK it sends
  the line and leaves the STUCK as it is. With no path, nothing was written.

Record the operator's reply to the ask with `answer.sh` and `--in-session`,
never the slash command (`/devagent:answer` is the operator's):

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> --capture <slug> <NN> <option-id> --in-session
    bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> --capture <slug> <NN> --text-file <path> --in-session

The rules of "Recording a reply in the session" hold: only the operator's own
choice, and never in an unattended session. A capture has no held row and is
never parked, so nothing is resumed afterwards. On exit 5 or 1, complete the
answer with:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> --capture <slug> <NN> --finish

`answer.sh` words its refusal rules for an issue, and they read the same for
a capture: in `no-question` and `list`, "the issue" is the capture.

If the ask cannot be shown or gets no answer, fall back with the same call,
`--no-ask` and no question file:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> --capture <slug> --step <name> --no-ask

It takes the question, the reason and the run from the open record, writes
the capture's `STUCK` and sends the line.

A capture has one `STUCK` at a time. Over its own unanswered question `STUCK`
for the step, the same question (or no question file) in either mode sends
the line again, exits `0` and asks nothing. A different question there, and
any other `STUCK` in the capture's directory, is refused, exit `2`:

    hold.sh: refused (capture-stuck): the capture already has a STUCK: answer it with /devagent:answer <project> --capture <slug>, or remove a STUCK that is no question

The refusal prints the call's project and slug in place of `<project>` and
`<slug>`. A question `STUCK` whose answer was started and not finished is
refused `capture-unfinished`, with the line that finishes it:

    hold.sh: refused (capture-unfinished): the capture's question STUCK has an unfinished answer; finish it with /devagent:answer <project> --capture <slug> <NN> --finish

Do not ask again. The
operator answers the question that is there. A `STUCK` that is no question (a
plain or damaged file) takes no answer: it is repaired or removed by hand.
`/devagent:file` lists such a file as `unreadable question:` under a first
line that still says "answer it", and the same remedy applies.

A step reads a capture's answer, and marks it acted on before the capture is
filed, with the door's two capture forms ("Reading the answer").

### A capture notice

The notice, about a capture draft: its line names the capture in the issue's
place.

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> --capture <slug> --reason "<text>"

### Grants

An option of a question can carry the tag `[grant: <scope> +<N>]`, after its
id and `(recommended)` and before its text:

    - `a` (recommended) [grant: improve +1] Run one more round.
    - `b` Stop and prune.

`N` is from 1 to 9. A grant is accepted only on its own question, and
`hold.sh` refuses any other (`tag-check`):

| Scope | The question | Its step |
|---|---|---|
| `improve`, `review`, `redmr` | an issue's | the scope's own name |
| `split` | an issue's | `scope` |
| `crrf` | a capture's | `crrf` |

When the operator chooses the option, the answer writes the grant: one
`grant:` entry in the issue's checklist log, or one line of the capture's
`grants.log`. Nothing else may write one. Never write a grant yourself, with
`checklist-log.sh` (it refuses the step names `grant`, `round`, `redraft` and `wave`, exit `2`)
or by editing either file, and never record an option the operator did not
choose. The granted total is read by the step's script through
`question_grant_total` (spec §5.2); do not count the lines yourself.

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
  lower-case letters, digits or `-`, other than `grant`, `round`, `redraft` and `wave`): a
  notify-only question can be asked at such a step.

After acting, log it, so that the answer is not returned again:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "<issue-dir>" <step> "acted on question <NN> (<option>)"

`<issue-dir>` is the record path without its `/questions/<NN>-<step>.md` end.
Copy `<NN>` from that file name as it stands: it is already zero-padded, and a
shortened number does not count. `<option>` is the door's second field, with
`(none)` written `text`. Only the newest finished answer is ever returned: an
older one is superseded, acted on or not.

The door passes over a held post's question (#1331): its answer is
`post.sh … --resume`'s to act on and to log. When the newest one is answered
and waits, the door says so on stderr: run `--resume`
(`tracker-posts.md`, "Entering a step").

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
- `1`: it could not record (the questions cannot be listed, the capture has
  no finished answer of that number, the question lock is busy, or the record
  cannot be written), and stderr says so. Stop and report.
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
lock: relay the line and stop. A capture's questions have their own lock,
`<devdoc>/Captures/<slug>/questions/.lock`, with the same messages and the
same remedy.
