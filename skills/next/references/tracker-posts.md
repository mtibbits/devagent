Tracker posts — the rules behind the skill's `Tracker comments and issue-body
edits` line (#1331, #1374)

The operator's standing answer of 2026-11-08: a comment, or an edit of an
issue's body, that the workflow needs on a tracker is written, reviewed and
sent, and nobody is asked first. `post.sh` runs the leak gate on every post and
asks the operator itself when the gate refuses one. Its contract is spec §9.1
("post.sh").

## The rule

- A comment on an issue or a PR goes through `scripts/post.sh`: never bare
  `gh`, and never the signing verb of #940. It is never asked about first.
- An edit of an issue's body goes through `post.sh --kind edit-body`: never bare
  `gh`, and it is never asked about first. `post.sh` does not refresh the local
  `issue.md`: a step that relies on that file refreshes it.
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

## Sending an edit of an issue's body

This is for a GitHub issue. No other backend has these verbs, and nothing here
changes what a step does on another tracker.

An edit is three files in `analysis/`, where `<n>` is the issue's number:

- `edit-<step>-<n>.base.md`, the base: the issue's body as you read it;
- `edit-<step>-<n>.md`, the text: the whole new body;
- `edit-<step>-<n>-review.md`, the review record.

Put all the step's changes to one issue into one edit. A further edit adds `-2`
after `<n>`, and so on. Files already under the plain name are this edit when the
base compared with the text shows the change you intend. When it shows another
change, or the files belong to another repo's issue of the same number, take
the next free suffix.

1. A file is missing: go to 2. All three are there: ask whether they were
   staged.

       bash "${CLAUDE_PLUGIN_ROOT}/scripts/post-staged.sh" <project> <issue> --base <base> --file <post>

   `staged`: go to 5 with the files as they are. `superseded` or `none`: go to 2.
   On a non-zero exit remove nothing: do what "Any other" below says, with
   `post-staged.sh exited <code>` in the reason.
2. Remove the text and the record. Then save the body that the issue has now:

       bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue/github.sh" issue-body <repo> <n> > <base>

   On a non-zero exit do what "Any other" below says, with the reason
   `issue-body exited <code>: <stderr>; then /devagent:unstuck <project>`. Nothing
   is staged yet, so there is no held post to ask about.
3. Copy the base to the text's name and edit the copy. Never edit the base.
4. Start the review record. `Base-read` keeps a rebuilt edit with the same bytes
   apart from the one that was closed:

       printf 'Reviewed-sha256: %s\nBase-read: %s\n' "$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/lib/post-gate.sh" hash <post>)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > <record>

   Then have it reviewed as in 3 of a comment. The prompt also says that this is
   an edit and gives the path of the base. When the review reports a Blocking
   finding, correct the text and repeat 4.
5. Send it:

       bash "${CLAUDE_PLUGIN_ROOT}/scripts/post.sh" <project> <issue> --kind edit-body --base <base> --target <repo>#<n> --file <post> --review <record>

`posted unchanged`, `posted-by-hand unchanged` and `dropped unchanged` mean that
nothing is left to do. Only `closed superseded` starts again, at 2.

## Entering a step

After the step's entry checks and before "Answer first"
(`operator-questions.md`, "Reading the answer"), run

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/post.sh" <project> <issue> --resume

It acts once on the operator's answer to each comment and each edit the step has
held, and prints nothing when there is none. Run it too when
`answer-for-step.sh` names a held comment or a held edit on stderr. Never log an
acted-on entry for a post's question yourself: `--resume` writes it.

A post reported `<NN> closed superseded` was not sent: the operator wants
another text. Make it again and review it afresh, with the operator's own words
when stderr names the record that holds them: a comment from 1 of its section,
an edit from 2 of its own, on a fresh base. Do this also when the same run ends
in another exit, before you stop. The line comes again when the same files are
sent again.

## What each exit asks for

Every form has the same exits:

- `0`: go on. The state word says what happened: `posted`, `dropped`,
  `posted-by-hand` or `superseded`.
- `3`: a comment or an edit is held, and `ASK: <record>` names its question. Ask
  it with AskUserQuestion, with the question's text and the draft's path in the
  dialog itself, and record the reply:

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
