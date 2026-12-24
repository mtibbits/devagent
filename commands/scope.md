---
description: Run six-question scope evaluation on the active issue's plan.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:scope

Step 4 of the 25-step devAgent workflow. Invokes the `core-scope`
skill to walk through six structured questions and append a
`## Scope evaluation` section to `<issue-dir>/imPlan.md`.

## Argument parsing

Identical to `/devagent:draft`. See `commands/draft.md` for the full
spec §6.1 grammar. In one sentence: optional `project`, optional issue
(a leading all-digits token or full issue id (rule 2: resolved with `issue-resolve.sh`)), the rest is `$NOTE`; `--` halts positional consumption.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project> <issue>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note. After a matching dispatch the token is already the full id: act on it without that call.

1. Resolve `project`, `issue-dir`, `$NOTE`.
2. Verify `<issue-dir>/imPlan.md` exists. If not, halt: operator must
   run `/devagent:draft` first.
3. Invoke the `core-scope` skill with `$PROJECT=<project>`,
   `$ISSUE_DIR=<issue-dir>` and `$NOTE` as user intent.
4. The skill appends `## Scope evaluation` to `imPlan.md` and evaluates the
   split rules with `scripts/scope-rules.sh`.
5. The skill itself appends the log entry via
   `scripts/checklist-log.sh`.

## Halt and ask if

- `imPlan.md` is missing (run draft first).
A `## Scope evaluation` section that already exists is no halt: the skill
appends `## Scope evaluation (revision N)` with no prompt, N being the number
of headings starting `## Scope evaluation` already in the plan plus one.
- The plan has more than 3 ambiguities. The ambiguity halt comes first, before
  the split rules.
- Split rule R1 or R2 fires with no waiver: the skill holds the issue and offers
  `split-by-hand` or `keep-whole`.
- An R1 or R2 threshold in `config.toml` is malformed: the skill holds until it
  is fixed.

## Skipping policy

Never auto-skip. If the issue is a trivial typo and the six questions
don't apply, surface the skip request to the operator rather than
silently advancing.

## Completion handoff

This section applies only when `scope-rules.sh` exited 0, or the operator
confirmed a skip. A hold, or a step 4
(scope) marked `[!]`, marks nothing done and follows no `CHAIN:` line: relay
the question path or the reason, and stop.

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" scope x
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
