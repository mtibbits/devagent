---
description: Measure and record the real-world impact of a merged change.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note: paths to evidence files]"
---

# /devagent:impact

Step 22 of the 25-step devAgent workflow. Invokes the `core-impact`
skill to write `<issue-dir>/impact.md`.

## Argument parsing

Per `commands/draft.md`. `$NOTE` is the conventional channel for
operator-supplied evidence paths (e.g.,
"benchmark plot at /abs/path/to/plot.png; baseline csv at /abs/path/baseline.csv").

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project> <issue>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note. After a matching dispatch the token is already the full id: act on it without that call.

Questions, holds, answers and Stops follow
`${CLAUDE_PLUGIN_ROOT}/skills/next/references/operator-questions.md`: read it
before you ask, stop on a Stop entry, or act on an answer.

1. Resolve `project`, `issue-dir`, `$NOTE`.
2. Verify state file shows the issue is merged (mr_url present and
   mr-state is `merged`). Not merged is a wait: measuring impact on
   un-merged code is meaningless. Nothing is asked, and no STUCK is written.
   Mark the row and log it, once; when the row is already `[?]`, only print
   that the issue is not merged:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" impact '?'
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" impact "waiting: the issue is not merged"
   ```

   Say that `/devagent:sync <project>` reopens the step after the merge, and
   that running `/devagent:impact <project> <issue>` again after the merge
   does too: sync reads only the project's shared issue, so it never reopens a
   parked or a pinned one. Then stop, with no completion handoff.
3. Invoke `core-impact` with `$ISSUE_DIR`, `$NOTE` and `project` (step 6's
   `cost-report.sh --project <project> --issue <Issue-N> --summary --time --since <created>`,
   `<created>` being `issue.md`'s `- Created:` value; with none, `--since` is dropped).
4. The skill reads a recorded answer, settles its questions before
   `impact.md` is written, acts, logs the acted-on entry, writes impact.md and
   calls `scripts/checklist-log.sh`.

## Questions

Ask with `hold.sh <project> <issue> --step impact` as the reference says,
before `impact.md` is written.

**No measurements**

    ## Question

    The issue has a performance label, and no measurements were found. Write qualitative notes only, or stop?

    ## Impediment

    The note names no evidence path, and none was found. Searched: <where, under analysis/ and elsewhere>.
    Note: <the note, when there is one>

    ## Options

    - `qualitative-only` (recommended) Say under Quantifiable that no measurement was found, and claim no speed-up.
    - `stop` Mark impact stuck; put the measurements in analysis/ or name them in the note, then unstick.

    ## Evidence

    - Labels: <labels>

The Evidence line is the `- Labels:` header line of `issue.md` as it stands.
What was searched goes in the Impediment.

- `qualitative-only`: under `## Quantifiable` write
  `Quantifiable measurement not run because no measurement was found; see Qualitative section.`
  and claim no speed-up anywhere in the file. The workflow cost and estimate
  lines are written as always.
- `stop`: as the reference says.

**The note contradicts the evidence**

    ## Question

    The note's figures differ from the evidence. Use the evidence, or record both?

    ## Impediment

    <each figure of the note that differs, and where the measured one was found>
    Note: <the note>

    ## Options

    - `use-evidence` (recommended) Write the measured figures only.
    - `record-both` Write the measured figures, and the note's marked as the operator's and unconfirmed.

    ## Evidence

    - <file>: <measured line>; note: <the note's figure>

One Evidence line for each figure that differs: the file, its line that holds
the measured figure, copied as it stands, and the note's figure.

- `use-evidence`: write the measured figures only. The note's figures appear
  nowhere in `impact.md`.
- `record-both`: write the measured figures, and beside each the note's
  figure, marked `(operator's note, unconfirmed)`. Compute no delta from the
  note's figure.

## Halt and ask if

- Stop: a Workflow item stops on a script's exit; its stderr is the reason. A
  trust or quarantine code is the first paragraph's, not this entry's. Stop as
  operator-questions.md says.
- Ask: the issue has a `performance` label, the note names no evidence path,
  and none is found in `analysis/` ("No measurements").
- Ask: the note's figures differ from the evidence ("The note contradicts the
  evidence").

## Skipping policy

Never auto-skip. This step does not ask to be skipped, in either mode: it
runs. The operator skips it by saying so in the note; then mark it `[-]` and
log the note.

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" impact x
```

This step marks itself BY NAME, not by number — the row's number differs
between a pre-#558 checklist and a current one, and the name does not.
Use `-` instead of `x` if the step was skipped. Then run the Logging command above (if this
skill/command defines one).

**STOP.** Do not invoke any other `/devagent:*` command on your own.
End your final message with this exact question (substituting the
correct next-step slash command from the checklist):

> Would you like to continue on to /devagent:<next-step-name>?

The next-step name is the first step in the issue's checklist.md not
marked `[x]` or `[-]` -- read that line, take the verb after the
step number, and substitute it into the question.

The only exception: if you were invoked under a `/devagent:next
--auto` or `--through` chain (recognizable because the preceding
turn's tool output contained a `CHAIN: /devagent:next ...` line),
then do NOT ask the question -- instead invoke that exact CHAIN:
command verbatim to continue the chain.

If the operator typed a one-off `/devagent:<name>` directly (no
preceding CHAIN: line), DO ask the question and wait for the
operator's answer. Do not advance even if your internal TODO list
still has steps after this one -- the operator's last explicit
instruction is the authoritative scope.
