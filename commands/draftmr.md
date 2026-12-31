---
description: Draft the MR body for the active issue.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:draftmr

Step 14 of the 25-step devAgent workflow. Invokes the
`core-draft-mr` skill to fill the resolved `mr_template.md` (§12 registry: project paths → devdoc → plugin default) from the
issue's artifacts and write `<issue-dir>/mr.md`.

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project> <issue>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note. After a matching dispatch the token is already the full id: act on it without that call.

Questions, holds, answers and Stops follow
`${CLAUDE_PLUGIN_ROOT}/skills/next/references/operator-questions.md`: read it
before you ask, stop on a Stop entry, or act on an answer.

1. Resolve `project`, `issue-dir`, `$NOTE`.
2. Verify analyze step completed (`<issue-dir>/analysis/` exists) — UNLESS the
   issue's `checklist.md` does not contain the analyze step (step 13), as in the
   docs-only checklist, OR step 13 is marked `[-]` (self-skipped: the project
   sets `analyze = "none"`, #55 — the skip reason is in the checklist log). A
   prerequisite whose producing step is absent from the issue's checklist or
   legitimately self-skipped is **N/A**: skip this check and proceed, do not
   halt. Otherwise a missing `analysis/` is a Stop (`## Halt and ask if`).

   Then check that the scan finished (#692). It is a Stop when the project's
   family is `shellcheck` and the newest shellcheck artifact is not a completed
   scan, whatever mark step 13 carries, a `[-]` set by hand included; never take
   counts from an earlier-dated artifact. The family is `analyze` in the
   project's table of `config.toml`; absent means `cmake`, and a value that is no
   known family, or that cannot be read, counts as `shellcheck` here, as preship
   refuses it too. A completed scan has
   `shellcheck: exit=0` or `shellcheck: exit=1` as its first line that starts
   `shellcheck:`, and a line that starts `NEW findings:` after it; with no
   `shellcheck:` line, a `NEW findings:` line follows the `scope:` line. A later
   line that starts `shellcheck: aborted (` means it did not complete. Under any
   other known family, quote no shellcheck counts and do not halt. This comes before
   both questions, so it holds for `keep` too.
3. Verify actualWork.md exists. If not, it is a Stop (`## Halt and ask if`).
4. Invoke `core-draft-mr`. The skill reads a recorded answer, settles both
   questions before `mr.md` is written, acts, logs the acted-on entry, and
   calls `scripts/checklist-log.sh`.

## Questions

Ask with `hold.sh <project> <issue> --step draftmr` as the reference says, in
this order, both before `mr.md` is written.

**Open analyzer findings**

    ## Question

    The analyzer output has <N> findings that nobody addressed. Stop, or list them in the MR?

    ## Impediment

    <the artifacts that were read, and what actualWork.md and the log say about their other findings>
    Note: <the note, when there is one>

    ## Options

    - `stop` (recommended) Mark draftmr stuck; fix them and run /devagent:analyze again, or log why they stand, then unstick.
    - `list-in-mr` Name each open finding in the MR body, and go on.

    ## Evidence

    - <tool>: <finding line>

One Evidence line for each open finding, with the finding line as the artifact
prints it. `<tool>` is the artifact's name without its date, so that a re-run
with the same finding matches. The artifacts are the newest per name of the
step-13 family (`skills/core-draft-mr/SKILL.md`, Checklist item 6). A finding
line is, for

- `shellcheck`: each line between `NEW findings: <N>` and
  `-- review before the commit gate`, and none when `<N>` is 0;
- `static`: each table row under the heading that starts `## Novel Findings`,
  without the two header rows;
- `asan` and `tsan`: each line that starts `SUMMARY: ` and names a sanitizer,
  one per report;
- `ubsan`: each line that contains `runtime error: `, because UBSan prints no
  summary line by default.

No other line is a finding, and an artifact with none has no finding. A finding
is open when neither `actualWork.md` nor the checklist log says how it was
dealt with. With the analyze row absent from the checklist or marked `[-]`,
there is no artifact and nothing to ask.

- `stop`: as the reference says. Its reason names
  `/devagent:analyze <project> <issue>` too: after a fix the newest artifact
  still reports the finding until analyze runs again.
- `list-in-mr`: write `- Open analyzer finding (<tool>): <finding line>` for
  each, in the Testing section, with a path under the tree written relative to
  its root: ship posts `mr.md` as it is, and nothing screens it. The Evidence
  line keeps the artifact's own text. Log the acted-on entry before the second
  question: the answer is found again in its record, and the lines are written
  once, with the body.

**mr.md has content**

    ## Question

    mr.md already holds a body. Rewrite it, keep it, or stop?

    ## Impediment

    Draftmr writes mr.md, and one is there. <its first heading, and the head its Evidence block names>
    Note: <the note, when there is one>

    ## Options

    - `rewrite` (recommended) Save it beside as mr-replaced.md, then write a new body.
    - `keep` Use the body that is there and renew its Evidence block, after a fresh run of the suite; missing Merge gate lines are added. A stale count in it stops the step.
    - `stop` Mark draftmr stuck and leave the body as it is.

    ## Evidence

    - mr.md blob <hash>

The Evidence line is the output of
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --blob --file mr.md`,
copied as printed after `- `. A missing or empty `mr.md` (the script's
`no-file` refusal) is no body: ask nothing.

In a revision block after the first (the last `## Revision N` of `checklist.md`
has N over 1) the earlier body is expected: save it with `rewrite`'s call and
write a new body, with no question.

- `rewrite`: run
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --save-replaced --file mr.md`,
  which prints the copy's path. Any other exit than 0 is a Stop (`## Halt and
  ask if`), never an unsaved overwrite. Log the acted-on entry, then do the
  skill's items 1 to 7, item 4a's copy of the gate lines first.
- `keep`: items 1 to 5 are skipped, except that item 4a's missing `open:` lines
  are added, and the body is not written again. The
  answer stands only under the same `Note:` line, as draft's `keep` does, and
  only while `claims-check.sh` exits 0: when a `keep` was already acted on and
  the check exits 3, ask again, with the stale lines in the Impediment. The
  unchanged body would otherwise bring back the same Stop. In this order:
  1. Log the acted-on entry.
  2. Run
     `bash "${CLAUDE_PLUGIN_ROOT}/scripts/claims-check.sh" <project> <issue>`,
     because the kept counts and boxes were written at an older head, and a
     stale one is found before the suite is paid for. Exit 0: go on. Exit 3: a
     Stop, with no completion mark; its reason names each line the report calls
     stale, and its repair is to correct them in `mr.md` (write the skips
     beside a pytest pass count that is true), or to answer `rewrite`: either
     way the step asks again. Exit 1 or 2: the script-exit Stop.
  3. Of item 6, run the suite call. In the Evidence block that is there,
     replace the `born-red:` line and the `analyzer:` lines with the ones item
     6 derives now (the old ones are removed, never added to). Add the
     `open:` lines that item 4a finds missing, under a new `## Merge gates`
     heading between Testing and Evidence when the body has none; then the stamp
     call, and item 7. A body with no Evidence block stays as it is, with the
     stamper's warning; preship refuses such a body when the run's `file_modes:`
     line starts `no-op` or `(unknown)` (#697). With `list-in-mr`, the findings
     list is added too. Nothing else in the body changes.
  4. Run `claims-check.sh` again, with the same exits: only now can it compare
     a suite total with the run.
  5. The step's own log line says what happened:
     `mr.md kept (question <NN>), Evidence block renewed; note: $NOTE`. When
     step 3 added gate lines, log a second line, `merge gates added: <n>`.
- `stop`: as the reference says.

## Halt and ask if

- Stop: the analyze step did not run (no analysis/ dir) **and** the analyze step (13) is
  present in the issue's checklist **and** not marked `[-]` (run
  `/devagent:analyze`). If the checklist
  omits analyze (docs-only) or step 13 self-skipped (`analyze = "none"`, #55),
  analyze is N/A — do not halt. Stop as operator-questions.md says.
- Stop: the configured family is `shellcheck` and the newest shellcheck
  artifact is not a completed scan (#692): step 13 failed, whatever its
  checklist mark says. Re-run `/devagent:analyze`; never take counts from an
  earlier-dated artifact. Under any other known family, quote no
  shellcheck counts and do not halt. Stop as operator-questions.md says.
- Stop: actualWork.md is missing (run `/devagent:document`). Stop as
  operator-questions.md says.
- Stop: a Workflow item stops on a script's exit; its stderr is the reason. A
  trust or quarantine code is the first paragraph's, not this entry's. Stop as
  operator-questions.md says.
- Ask: an analyzer artifact reports a finding that nobody addressed ("Open
  analyzer findings").
- Ask: `mr.md` already holds a body, in the first revision block ("mr.md has
  content").

## Skipping policy

Never auto-skip. This step does not ask to be skipped, in either mode: it
runs. The operator skips it by saying so in the note; then mark it `[-]` and
log the note.

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" draftmr x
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
