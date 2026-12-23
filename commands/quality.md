---
description: Review and tighten code quality on the active issue's branch.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:quality

Step 10 of the 25-step devAgent workflow. Runs two passes on the
changed code:

1. The `simplify` skill (reuse, quality, efficiency review).
2. A coding-standards conformance pass against the project's
   `coding_standards.md`, resolved per the spec §12 artifact registry
   (project paths → `<devdoc>/templates/` → plugin default for `coding_standards.md`).

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project> <issue>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note. After a matching dispatch the token is already the full id: act on it without that call.

1. Resolve `project`, `issue-dir`, `$NOTE`.
2. **Suite schedule (#1265).** Before anything else runs, run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/suite-schedule.sh" <project> <Issue-N>`
   and log its stderr verbatim when it is not empty. A non-zero exit keeps
   today's behaviour and logs
   `suite_schedule: helper failed (rc <n>); every-commit behaviour`. When it
   prints `final-head` and the active revision block has a draftmr row (step
   14) that is not `[-]`, run no full suite, whatever asks for it (simplify's
   reviewers included). Run the affected tests of this step's changes instead
   (`docs/affected-tests.md`), and fix a red one before the next commit. An
   explicit operator request still runs the full suite.
3. Resolve the coding-standards artifact path:
   - `${config.project.<name>.paths.coding_standards}` if set
   - else `<devdoc_dir>/templates/coding_standards.md` if exists
   - else `<plugin_root>/templates/coding_standards.md`
4. **Zero-diff gate.** Verify the working tree is on the issue's branch,
   then check for any change since the baseline SHA. Resolve
   `baseline_sha` from `~/.claude/devagent/state/<project>.toml` and
   `source_dir` from config, then:

   ```bash
   git -C "$source_dir" rev-list HEAD "^$baseline_sha" 2>/dev/null
   git -C "$source_dir" status --porcelain
   ```

   If both are empty — no commits ahead of baseline and no
   working-tree changes (an artifact-only issue) — there is nothing to
   review. Auto-mark this step `[-]` by name, log, and skip the rest of this
   workflow WITHOUT asking the operator. This mirrors the script-level
   zero-diff guards in commit/ship/mergetoall (#3):

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" quality -
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" quality "auto-skipped: zero diff (artifact-only issue)"
   ```

   Otherwise, continue to the simplify pass.
5. Invoke the `simplify` skill on the changed diff. Put this reporting
   rule in its arguments, for every reviewer it dispatches: "Return at most
   8 findings, one line each: file:line, the problem, the fix. Quote no
   code." Each reviewer's reply lands in this session and is re-read on every
   later call; Issue-660's four replies came to about 40K characters.
   Under item 2's rule, also put in its arguments: "Do not run the full
   suite; run only the affected tests of a change (`docs/affected-tests.md`)."
6. Read the resolved `coding_standards.md` and check each rule
   against the changed files.
7. Apply fixes (or surface them for operator decision per simplify's
   own halt-and-ask rules).
8. On completion:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" quality "Quality pass: K simplify findings applied, S standards findings applied; note: $NOTE"
```

   Under item 2's rule, put the affected-tests clause before `; note:`:
   `; affected tests at <sha7>: <test files> (green); whole suite deferred to draftmr (suite_schedule: final-head)`,
   or `; affected tests at <sha7>: none (not run); …` for the empty set.

## Halt and ask if

- Working tree has uncommitted changes at entry (implement commits
  per-task, so these are stray operator edits — confirm before
  reformatting).
- Coding-standards file cannot be resolved from any of the three
  registry layers.
- Simplify proposes a refactor that would touch files outside the
  current diff (surfaces a scope-creep risk).

## Skipping policy

Auto-skip ONLY on a true zero diff (artifact-only issue — see Workflow
item 4): mark `[-]`, log, and advance without operator confirmation,
matching the script-level guards from #3.

For a tiny-but-nonzero diff (< 5 LOC) where no standards apply, do NOT
auto-skip — surface "minimal diff; mark step `[-]` skipped?" for
operator confirmation.

## Commit your fixes

If this step changed any tracked file, `git add` and `git commit -s`
the fixes as their own commit — not an amend — so the quality delta
stays auditable next to implement's task commits. The commit step
(12) then verifies everything is on the branch, and analyze (13)
runs against the committed work. Do not leave quality fixes sitting
uncommitted in the working tree.

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" quality x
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
