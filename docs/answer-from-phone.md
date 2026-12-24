# Answer held questions from your phone

`/devagent:questions` asks you every operator question that waits on a
machine, one at a time, oldest first, and records each reply. Through Claude
Code's Remote Control you can run it from the Claude app on a phone.

Checked 2026-12-23, Claude Code 2.1.357: the command started from the phone, and
a tapped option, a sentence typed through "Other" and a typed option id were each
recorded as given. The dialog has changed since: it now shows the issue's title,
the step, the wait and the reason itself. That was checked in a terminal, not on
a phone.

## What it asks

- **Held questions** of every project configured on that machine: issues that
  stopped on a question, and capture drafts that wait on one.
- **Notify-only questions**, which hold nothing, after the held ones.

Held issues are checked against that machine's own state: an issue that is held
on another machine is only listed as skipped. So run one session on each machine
that holds issues. Captures and notify-only questions carry no machine, so one
that a devDoc sync brought over is asked wherever you run the command.

It only lists, at the end, an answer that was started and not finished, a
question another session may be asking, and anything it could not read.

## Set up

1. The computer must stay on, with Claude Code logged in to a claude.ai account
   on a plan that has Remote Control. An API key does not work.
2. On that computer, inside `tmux` so that the session survives a closed
   terminal, run

       claude --remote-control "questions"

   or type `/remote-control` in a session that is already open. Accept the
   confirmation it asks for the first time.
3. In the Claude app, open **Code** and pick the session.
4. Send `/devagent:questions`. If the app does not start the command, ask in
   words: "run the devagent questions command".

Use a session you started yourself. In one that a launcher started the command
is refused, because nobody is taken to be there.

## Answer

- Tap an option. The recommended one is marked; nothing is recorded until you
  choose.
- To answer in your own words, choose "Other" and type. Or close the dialog and
  send an ordinary message: it answers the question that was just shown. Your own
  words can be at most 2,000 characters; a longer answer is refused, and you can
  send a shorter one at once.
- After you close a dialog, `skip` leaves that question held and goes on, and
  `stop` ends the walk.
- A question that does not have two to four options is shown as text. Type the
  option's id, or your own words.

If a dialog times out, nothing is recorded and the walk ends. Send the command
again to go on: it asks only what is still open.

## What happens next

The command records answers; it does not continue any issue. A launcher picks an
answered issue up by itself. Without one, run the `/devagent:resume` line that
the closing report names.
