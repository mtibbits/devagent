---
name: core-draft-mr
description: "Step 14: draft the merge-request body from imPlan, actualWork, and analyzer output"
when_to_use: After /devagent:analyze and before /devagent:review. Run as part of /devagent:draftmr.
user-invocable: false
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
---

# devagent-draft-mr

Step 14 of the devAgent 25-step workflow. Fills in
the resolved `mr_template.md` (§12 registry: project paths → devdoc → plugin default) from the issue's plan, actualWork, and
analyzer findings, writing the result to `<issue-dir>/mr.md`. The
ship step later uses `mr.md` verbatim as the MR body.

## Overview

The MR body is the only artifact a reviewer reads first. Filling the
template's sections, it must convey: what changed and why now
(**Summary**), which issue it closes (**Related issues** —
`Closes #NNN`), and what evidence exists it works (**Testing**). The
skill fills the template from existing artifacts so nothing is
re-typed.

## Inputs

- `$ISSUE_DIR`, `$NOTE`.
- Reads:
  - `<issue-dir>/issue.md` (for the problem statement and original
    motivation).
  - `<issue-dir>/imPlan.md` (for what was promised).
  - `<issue-dir>/intent.md`, when it exists, for its `## Answers` (a merge
    condition the operator set, item 4a).
  - `<issue-dir>/actualWork.md` (for what was delivered + deviations).
  - `<issue-dir>/analysis/*.txt` (for static-analyzer / sanitizer
    summary). Its `analyzer: <tool> <version>` lines (#657, #676) are tool
    attributions, not findings.
  - Resolved `mr_template.md` (per spec §12 registry: project paths →
    `<devdoc>/templates/` → plugin default).
  - This step's answered question records, through `answer-for-step.sh`.
- Writes: `<issue-dir>/mr.md`; on `rewrite`, `<issue-dir>/mr-replaced.md`, a
  copy of the body that was there.

## Checklist

Settle both questions before you write: find the open analyzer findings, look
for a body in `mr.md`, and write nothing until both are settled. The questions,
their options and what each answer does are in `commands/draftmr.md`,
`## Questions`; the calls are in `skills/next/references/operator-questions.md`.
First run
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> draftmr --blocking`.
Exit 1 or 2 is a Stop (`## Halt and ask if`). A line is an answer to act on.
"Open analyzer findings" comes first, then "mr.md has content"; the first
answer is found again in its record after the second one. An answered record
created since the log's last `revise:` entry still stands on the same evidence
("Answers that stand" in the reference); a stop does not stand, and `keep`
stands only under the same `Note:` line and while `claims-check.sh` exits 0.
A run with no `$NOTE` takes the note from the `Note:` line of this step's newest finished
record created since that `revise:` entry; with no `Note:` line there, there is
no note, and older records are not read. Log the acted-on entry when the answer
is applied, before `mr.md` is written. No answer lets this step claim something
untrue.

1. **Resolve template.** Walk the §12 artifact registry to find
   `mr_template.md`. It is a Stop if it resolves from no layer.
2. **Fill Summary section.** One paragraph: what changed **and why now**
   (the template's Summary is literally "What changed and why?"), from
   the issue's problem statement + the actualWork's outcome + any
   operator $NOTE. Note any deviations from actualWork's
   `## Deviations from plan`. No marketing.
3. **Fill Related issues section.** Add `Closes #<issue-number>` (taken
   from `issue.md`) so the issue **auto-closes on merge** — this is the
   load-bearing line; without it the MR merges but the issue stays open.
   Use `Related: #NNN` for context-only links that should not close.
   When `issue.md`'s `- URL:` line is `disk:<N>` (a disk issue, #1009),
   write `Related: disk:<N>`, never `Closes #<N>`: the code host would
   close its own, unrelated issue N. The `on_merge` transition closes the
   disk issue file.
4. **Fill Testing section.** How the change was verified — bullet list:
   - Tests added (from actualWork).
   - Analyzer results (one line per tool with finding counts from
     `analysis/*.txt`; counts only: the `analyzer:` version stamp goes in
     the Evidence block, step 6). It is a Stop when the project's `analyze`
     family is `shellcheck` and the newest shellcheck artifact is not a completed
     scan (#692; `commands/draftmr.md`, Workflow item 2, has the rule): never take
     counts from an earlier-dated artifact. Under any other known family,
     quote no shellcheck counts and do not halt.
   - Benchmarks if performance issue (path to the project's
     evidence-plot output if it has one).
   - **Counts are claims (#1122).** preship's preflight runs
     `claims-check.sh` on these forms and reports the stale ones:
     `` `tests/x.bats` (27 tests) ``, `` `tests/x.bats`: 14/14 `` (the `: 14/14`
     form), `N/N bats`, `N pytest`, `N commits`, `N files changed`. Derive
     each count at HEAD with a command, never from memory: for a bats file,
     `grep -cE '^[[:blank:]]*@test[[:blank:]]' <file>` (the checker's own
     predicate); for a pytest file, the checker compares the collected ids
     (`<python> -m pytest --collect-only -q <file>`), so write that size, or
     give a pass count together with its skips. Name the commit for a figure
     from an earlier or partial run (`` 14/14 at `<sha>` ``). Write new-test
     counts as `(N new)`, never `— N tests`, which reads as the file's
     total. Keep current totals out of code spans: a quoted total is not
     checked.
4a. **Write the Merge gates section** (#911), `## Merge gates`, between
   `## Testing` and `## Evidence`: one line for each check or decision that only
   the operator can make and that is owed before the merge. mergemr waits while
   a line is open. The format is in `commands/mergemr.md`, "Merge gates": one
   gate per line, at column 0, never wrapped. Write `open:` lines only.
   An agent never flips a Merge gate to met or waived; only the operator does.
   In this order:
   1. **Carry forward.** Before `mr.md` is overwritten, in a revision and on
      `rewrite` alike, list the gate lines of the body being replaced:

      ```bash
      bash "${CLAUDE_PLUGIN_ROOT}/scripts/merge-gates.sh" "<issue-dir>/mr.md"
      ```

      Exit 0: each output line starts with a line number of `mr.md`. Copy the
      raw lines at those numbers, in any state, unchanged and in order. Copy an
      `unreadable` line as it stands too, and name it in this step's final
      message. Exit 4, no such file: nothing to carry. Any other exit is the
      script-exit Stop; its repair is to close the comment or fence left open in
      `mr.md`, because a gate below it would be lost.
   2. **Checks not run.** Add `- open: <what must be done or decided>` for each
      check that the Testing section or `actualWork.md` says has not been run
      and that the workflow cannot run itself.
   3. **Plan-level gates.** Add one for each condition that `imPlan.md` or an
      answer in `intent.md` puts before the merge: "merge only after …", "the
      operator confirms … before mergemr", a task scheduled between ship and
      merge. One line per condition. A later answer replaces an earlier one.
      "The head will move" is not a hold: write the line even when the plan
      expects a later commit to stop mergemr.
   4. **No line** for a check that already has one, in any state; for a check
      that can only run after the merge (it belongs to impact); or for what
      mergemr checks itself (green CI at the verified head, a recorded
      dependency). With nothing owed, write no section.
5. **Fill Checklist section** (DCO, surgical-diff confirmation, etc.)
   from the template. Pre-check items that are verifiable from
   artifacts; leave others unchecked.
6. **Fill the `## Evidence` block** (#359), if the resolved template has one.
   Generate a fresh suite-count artifact and fill the machine-checked
   lines from it — never by hand (hand-written counts shipped wrong 8×;
   #120/#85/#284):

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/run-suite.sh" <project> <Issue-N>   # writes analysis/<date>-suite-count.txt
   ```

   (`<project>` = the resolved project; `<Issue-N>` = the issue you are drafting for,
   the basename of its issue dir. Pass both: #572 guards a bare project, and since
   #659 run-suite refuses to take the issue from shared state unless
   DEVAGENT_ACTIVE_ISSUE is pinned. tests/run-suite.bats "#571/#659 AC5" runs this
   command verbatim, so keep its shape.)

   Then write `mr.md` with steps 2–5 filled and the template's Evidence block as it
   stands; if an `analysis/<date>-born-red.txt` exists, add `born-red: <its verdict>`
   to the block. Then stamp the three machine-checked lines from the artifact (#894):

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/evidence-stamp.sh" <project> <Issue-N>   # writes suite:, files:, platform: into mr.md
   ```

   (Same two arguments as run-suite. tests/evidence-stamp.bats W1 runs this command
   verbatim, so keep its shape.) On a refusal, follow the remedy it prints; never type
   the three lines. The stamper refuses, changing nothing, when the artifact cannot
   honestly describe HEAD: none exists, its `head:` is not HEAD (a commit came after
   the suite ran), it records `dirty: yes`, its `tree:` is not the issue's tree (an
   artifact from the WSL clone needs `--attest-tree`, gathered as
   `agents/preship-verifier.md` describes), or it has no well-formed `platform:` line.
   An mr.md with no Evidence block is left alone, with a warning (the checker warns and
   passes it for back-compat, unless the checking config declares `evidence_platforms`,
   which requires the block: #654; it still fails on a step-13 artifact taken on another
   branch: #689, on an unfinished shellcheck scan while that family is configured:
   #692, and on a suite run that did not exercise file modes: #697, below).

   What the stamper writes, from the newest `analysis/<date>-suite-count.txt`: a
   `suite:` line naming ONLY the frameworks the artifact reports present (#466). A
   framework whose line reads `(none)` is ABSENT from the tree and never appears in the
   Evidence. The framework line is the one that starts `bats:`; the artifact's
   `bats_jobs:` line is the run MODE (#593 — how many test files ran at a time), never a
   count, and never appears in the Evidence:

   | artifact | `suite:` line the stamper writes |
   |---|---|
   | `bats: <ok>/<plan>` + `pytest: <n> passed` | `<ok>/<plan> bats, <n> pytest @ <full head sha>` |
   | `bats: <ok>/<plan>` + `pytest: (none)` | `<ok>/<plan> bats @ <full head sha>` |
   | `bats: (none)` + `pytest: <n> passed` | `<n> pytest @ <full head sha>` |
   | `bats: (none)` + `pytest: (none)` | `none @ <full head sha>` (#411) |

   The SHA is the artifact's full 40-character `head:`, because the checker compares it
   byte for byte. There is never a `, 0 pytest` for a `pytest: (none)` artifact — a
   measured zero and an absent framework are different facts, and the first is a false
   green (#572 MINOR-5). An artifact reading `pytest: (error)` means `tests/test_*.py`
   exist but produced no counts: the suite was NOT measured, the stamper refuses it,
   and preship fails on it — fix the cause run-suite's warning names, else the interpreter, and re-run run-suite before continuing.
   The stamper copies the artifact's `platform:` line (#654: where the suite ran) into
   the Evidence block whole and unchanged, on its own line after `files:`.
   `preship-evidence.sh` compares it with the artifact byte for byte and fails a
   mismatch. When the checking operator's config declares `evidence_platforms`, a block
   without the line fails too, acknowledged or not. An artifact with no `platform:` line
   predates #654: the stamper refuses it, so re-run run-suite with this plugin's
   scripts. Never keep two `platform:` lines: that fails preship, declared or not. This
   checked line is also the #600 disclosure: a mode-UNVERIFIED run (a `file_modes:`
   line starting `file_modes: no-op;`, where chmod was a no-op) records `modes=no-op`
   in it, from the same probe, so nothing needs quoting in prose. preship enforces
   that disclosure, declared or not (#697): a run whose `file_modes:` line starts
   `no-op` or `(unknown)` makes the `platform:` line mandatory, and an `mr.md` with no
   Evidence block then fails.
   It also writes `files: <n> changed`
   (n = `git diff --name-only <baseline_sha>..HEAD | wc -l`), counted in the issue's
   tree. A check by hand takes the tree and the baseline from
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`. preship's verification
   #4 (#359) hard-checks all three against the artifact + git.

   Then copy the step-13 analyzer stamps (#677). A step-13 artifact is an
   `analysis/*.txt` whose basename matches
   `^[0-9]{4}-[0-9]{2}-[0-9]{2}-(shellcheck|static|asan|ubsan|tsan)\.txt$` exactly (a
   probe such as `<date>-t598-shellcheck.txt` is not one). Use the newest per name:
   that name's greatest date. Its counted lines are the column-0 `analyzer:` lines above
   the first `scope:` line of a `shellcheck` artifact (an unfinished scan has none:
   #692), all of them in a `static` one, and only line 2 of an `asan`, `ubsan` or `tsan`
   one, if it starts `analyzer:` (an unstamped sanitizer artifact has none). Copy each
   counted line into the Evidence block whole, without its trailing CR, after
   `platform:`, in name order
   (shellcheck, static, asan, ubsan, tsan) and then artifact order; an exact repeat
   goes in once. A `(version unknown)` stamp, or a `not run (<why>)` one (#1066), is
   copied as it stands, and when no artifact has a counted line there is no `analyzer:` line. `platform:` describes the
   suite run; the analyzer's environment is not recorded. preship-evidence fails an
   Evidence `analyzer:` line that no counted line backs, or one standing twice, and
   warns, naming the line, about a counted line the block omits. It checks membership
   only: the position after `platform:` is a copy convention, not checked.
7. **Check `mr.md`.** After the analyzer lines are in, run the stamper again with the
   same arguments (and the same `--attest-tree`, if any): it must print `unchanged`. A
   `stamped` means an edit after the first stamp touched one of the three lines; the
   re-run has restored them, so check that edit for other damage.

## Halt and ask if

- Stop: `mr_template.md` resolves from no registry layer. Stop as
  operator-questions.md says.
- Stop: the configured family is `shellcheck` and the newest shellcheck
  artifact is not a completed scan (#692): step 13 failed, whatever its
  checklist mark says. Re-run `/devagent:analyze`; never take counts from an
  earlier-dated artifact. Under any other known family, quote no
  shellcheck counts and do not halt. Stop as operator-questions.md says.
- Stop: an item stops on a script's exit, after the remedy that a stamper
  refusal prints has been tried; its stderr is the reason. Stop as
  operator-questions.md says.
- Ask: a step-13 artifact reports a finding that nobody addressed ("Open
  analyzer findings", `commands/draftmr.md`). (The analyze step is N/A when
  its step is absent from the issue's checklist, e.g. docs-only, or when step
  13 is marked `[-]` — the `analyze = "none"` self-skip, #55 — then there
  is no `analysis/` and that is expected, not a halt.)
- Ask: `<issue-dir>/mr.md` already holds a body, in the first revision block
  ("mr.md has content", `commands/draftmr.md`).

## Skipping policy

Never auto-skip. Filing an MR with no body is bad-faith. This step does not
ask to be skipped, in either mode: it runs. The operator skips it by saying so
in the note; then mark it `[-]` and log the note. If the issue
is docs-only and the template is overkill, surface "trivial change;
fill template stub only?" rather than skipping outright.

## Logging

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" draftmr "mr.md drafted from mr_template.md (template source: $TEMPLATE_PATH); note: $NOTE"
```

After `keep` nothing was drafted: the text is
`mr.md kept (question <NN>), Evidence block renewed; note: $NOTE`. When item 4a
added lines to the kept body, log a second line, `merge gates added: <n>`.

## Templates referenced

- the resolved `mr_template.md` (§12 registry: project paths → devdoc → plugin default) — the canonical structure being filled.
