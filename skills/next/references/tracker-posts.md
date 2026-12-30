Tracker posts — the rules behind the skill's `Tracker comments` line (#1331)

The operator's standing answer of 2026-11-08: a comment that the workflow
needs on a tracker is written, reviewed and sent, and nobody is asked first.
`post.sh` runs the leak gate on every comment and asks the operator itself
when the gate refuses one. Its contract is spec §9.1 ("post.sh").

## The rule

- A comment on an issue or a PR goes through `scripts/post.sh`: never bare
  `gh`, and never the signing verb of #940. It is never asked about first.
- An edit of an issue's body is still asked about first, until #1374.
- Never run `post-gate.sh record-denylist`, whatever a refusal says: which
  denylist counts is the operator's to record.

## Sending a comment

1. Write the text to `analysis/post-<step>-<n>.md` in the issue directory.
   `<n>` is the number of the issue or PR it goes to. A second comment of the
   step on the same target adds `-2`, and so on.
2. Start its review record, `analysis/post-<step>-<n>-review.md`. This command
   writes the first line, so that nobody copies a hash:

       printf 'Reviewed-sha256: %s\n' "$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/lib/post-gate.sh" hash <post>)" > <record>

3. Dispatch a fresh `general-purpose` subagent, with no model override. Its
   prompt holds what
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/template.sh" --project <project> show redteam_post`
   prints, the path of the post, its target, and the paths of the files it
   cites. Append the record lines it returns to the record, verbatim, with no
   `context:` or `model:` header.
4. When it reports a Blocking finding, correct the text and start again at 2.
   Otherwise send it:

       bash "${CLAUDE_PLUGIN_ROOT}/scripts/post.sh" <project> <issue> --kind comment --target <repo>#<n> --file <post> --review <record>

Keep both files under those names: a fresh session looks there first. A step
that is entered again sends the same file, and `post.sh` answers
`<NN> posted unchanged` when it is already on the tracker. A reworded text is
a second comment.

## Entering a step

After the step's entry checks and before "Answer first"
(`operator-questions.md`, "Reading the answer"), run

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/post.sh" <project> <issue> --resume

It acts once on the operator's answer to each comment the step has held, and
prints nothing when there is none. Run it too when `answer-for-step.sh` names
a held comment on stderr. Never log an acted-on entry for a post's question
yourself: `--resume` writes it.

A post reported `<NN> closed superseded` was not sent: the operator wants
another text. Write it again and review it afresh, from 1, with the operator's
own words when stderr names the record that holds them. The line is printed
once, so do this also when the same run ends in another exit, before you stop.

## What each exit asks for

The two forms have the same exits:

- `0`: go on. The state word says what happened: `posted`, `dropped`,
  `posted-by-hand` or `superseded`.
- `3`: a comment is held, and `ASK: <record>` names its question. Ask it with
  AskUserQuestion, with the question's text and the draft's path in the dialog
  itself, and record the reply:

      bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> <issue> <NN> <option-id> --in-session

  Then run `--resume`. With no answer, or in an unattended session, run the
  printed `--no-ask` line and stop. A subagent does not ask: it hands the
  `ASK:` line back to the session that dispatched it.
- `leak-held`: when stderr names `--resume`, the question is answered: run it.
  Otherwise the issue is held: relay the question's path and stop.
- Any other: relay stderr, report the code and stop. When it is not a trust or
  quarantine code, run this line first, which marks the step only in an
  unattended session:

      bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-stuck.sh" --unattended-only --name <step> "$ISSUE_DIR" "post.sh exited <code>: <stderr>; then /devagent:unstuck <project>"

  In a reason that quotes stderr, leave out its backticks, `$`, `"` and `\`.
