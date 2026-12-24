---
name: core-impact
description: "Step 22: measure and record the real-world impact of a merged change before lessons-learned"
when_to_use: After /devagent:updatewbs (step 21) and before /devagent:lessonslearned (step 23). Run as part of /devagent:impact.
user-invocable: false
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
---

# devagent-impact

Step 22 of the devAgent 25-step workflow. Captures the *measurable*
outcome of a shipped change so future status reports, velocity
estimates, and lessons-learned have ground truth to refer to.

## Overview

A merged MR is not the same as impact. Impact is the answer to "what
changed in the world because this shipped?" — runtime improvement,
LOC reduction, bug fix verified in production, user complaint
silenced, etc. The skill writes `<issue-dir>/impact.md` with two
sections: **Quantifiable** (numbers) and **Qualitative** (when
numbers are not available or honest).

## Inputs

- `$ISSUE_DIR`, `$NOTE`, and `<project>`: the project whose devdoc holds
  `$ISSUE_DIR` (the one the `dispatch:` header names).
- Reads:
  - `<issue-dir>/issue.md` (labels indicate the impact dimension to
    measure — `performance` → benchmarks; `bug` → reproducer fixed;
    `docs` → operator-facing clarity).
  - `<issue-dir>/actualWork.md`.
  - `<issue-dir>/imPlan.md`, through `scripts/plan-estimate.sh` only
    (item 7; #738).
  - Pre/post evidence the operator points to (benchmark CSV, plot
    PNG from the project's evidence-plot script, etc.) — via `$NOTE`.
  - This step's answered question records, through `answer-for-step.sh`.
- Writes: `<issue-dir>/impact.md`.

## Checklist

Settle the questions before you write: read the labels (item 1), look for the
evidence the note names and in `<issue-dir>/analysis/`, set the note's figures
beside it, and write nothing until every question is answered. The questions,
their options and what each answer does are in `commands/impact.md`,
`## Questions`; the calls are in `skills/next/references/operator-questions.md`.
First run
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> impact --blocking`.
Exit 1 or 2 is a Stop (`## Halt and ask if`). A line is an answer to act on.
"No measurements" comes first, then "The note contradicts the evidence". An
answered record created since the log's last `revise:` entry still stands on
the same evidence ("Answers that stand" in the reference); a stop does not
stand. A run with no `$NOTE` takes the note from the `Note:` line of this
step's newest finished record created since that `revise:` entry; with no
`Note:` line there, there is no note, and older records are not read. You word
the second question's Evidence line: while the figure is the same, copy it from
the finished record. Log the acted-on entry when the answer is applied, before
`impact.md` is written. No answer lets this step claim something untrue.

1. **Read the issue labels.** Determine the impact dimension:
   - `performance` → speed-up percent, throughput delta.
   - `bug` → reproducer fixed; severity (crash/wrong-answer/cosmetic).
   - `docs` → operator-facing improvement (be honest: usually
     qualitative).
   - `chore`/`refactor` → LOC delta, maintainability score; usually
     qualitative.
2. **Quantifiable section.** For each measurable dimension, record:
   - Baseline number (with units, source, date).
   - Post-change number (same units, source, date).
   - Delta (absolute and percent).
   - Statistical context if available (N runs, std-dev, CI).
   - **Never invent numbers.** If a measurement was not run, say so
     explicitly: "Quantifiable measurement not run because <reason>;
     see Qualitative section."
3. **Qualitative section.** For impact that resists numbers:
   - What changed in user-visible behavior?
   - What complaint or follow-up issue does this close?
   - What downstream pattern does this enable / unblock?
4. **Evidence references.** Link or path-cite every artifact backing
   a quantifiable claim. If `$NOTE` includes a path to a plot PNG,
   embed the reference.
5. **Honesty check.** Re-read every quantifiable claim. If you cannot
   point to evidence, move it to Qualitative or strike it.
6. **Workflow cost.** Record what the issue itself cost, so a change to
   the workflow can be judged against the bill:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/cost-report.sh" --project <project> --issue <Issue-N> --summary --time --since <created>
   ```

   `<created>` is the value after `- Created: ` on the header line of
   `issue.md` (above its first `---`), as written (for example `2026-11-25`),
   used only when it has the form `YYYY-MM-DD`, optionally followed by
   `THH:MM` or `THH:MM:SS` and then `Z` or `±HH:MM`: nothing charged to the
   issue can come before the tracker filed it, so cost-report reads only
   sessions last written from one day before it (#1229). With no such line,
   an empty value or any other value, drop `--since <created>` and run the
   rest. Drop it too when the project's issue backend is `disk`, which can
   date Created from a file's last change, so its date is no lower bound. When the `--since` run exits
   with 2, for any reason, run the command once more without
   `--since <created>` and use that run's lines; only a failure of that
   second run is `not measured`. Record the window under Quantifiable, after
   the last `- Workflow busy by kind` line (the unattributed one when it is printed)
   and before item 7's line, as one of:

   - `- Workflow cost window: --since <created> (N session(s) not read)`,
     N from the stderr line `cost-report: since <created>: N session(s) not read`;
     this form also applies when the `--since` run exits 1;
   - `- Workflow cost window: every session (issue.md has no Created date)`,
     also for a value of any other form;
   - `- Workflow cost window: every session (disk backend)`;
   - `- Workflow cost window: every session (--since run exited 2: <last stderr line>)`.

   The `since` line is not an undercount: it is never a `cost-report: skipped`
   line and never earns the undercount suffix below. Calls charged to
   `<Issue-N>` before its Created date minus one day (a fork issue #N pooled
   into the same pair by a typed bare number without `--fork` or by a flagless
   pull whose result has no `pulled` line, or a failed tokenless pull of #N
   before it existed, #1099) fall outside the window.

   It reads every Claude Code transcript directory on this machine, so run
   it from any directory. Pick its lines by label, not position: the rule
   line starts `time rule: `; `<project>/<Issue-N>: …` is the
   cost line, `<project>/<Issue-N> time: …` the time line and
   `<project>/<Issue-N> busy by kind: …` the busy by kind line;
   `(no project)/<Issue-N>: …`, `(no project)/<Issue-N> time: …` and
   `(no project)/<Issue-N> busy by kind: …` are the
   unattributed pair's. Add the cost line under Quantifiable as
   `- Workflow cost: <line>`, the time line, with the rule line in
   parentheses, as `- Workflow time: <time line> (<rule line>)`, and right
   after it the busy by kind line as `- Workflow busy by kind: <line>`. When the
   unattributed pair is printed, also record its lines as
   `- Workflow cost (unattributed to a project, may include other projects' work): <line>`,
   `- Workflow time (unattributed to a project, may include other projects' work): <time line> (<rule line>)`
   and
   `- Workflow busy by kind (unattributed to a project, may include other projects' work): <line>`:
   those calls named the issue but no project, so another project's
   `<Issue-N>` may be in them; with `--since`, that pair leaves out sessions
   last written before the window. Agent wall time is the headline: busy time
   adds parallel subagents, operator time is your attention, and the counts
   say how many events it rests on. Busy by kind splits busy time by what each
   interval was (the model, the test suite, CI, devagent's scripts, git and gh,
   agents, or other); it is a heuristic, and cost-report.py's docstring states
   its rules. It counts only sessions on this machine; if
   the issue also ran elsewhere, say so. If stderr has `cost-report: skipped`
   lines, a transcript could not be read and the figure may be low: append
   `(N transcript file(s) skipped; undercount)` to each recorded line and
   quote the warnings. Exit 1 means no calls were
   attributed to `<project>/<Issue-N>`: record `- Workflow cost: not
   measured (<reason>)`, `- Workflow time: not measured (<reason>)` and
   `- Workflow busy by kind: not measured (<reason>)`,
   quoting the `cost-report: hint:` line from stderr when there is one. Any
   other nonzero exit is also `not measured` for all three, with stderr as the
   reason. Per-issue cost excludes overhead: calls made outside any issue
   (captures, crrf, reap, WBS and status work, planning), which
   `cost-report.sh --overhead --project <project> --summary` reports per
   project.
7. **Estimate vs actual.** Set the plan's estimate beside the actuals
   item 6 just recorded (#738). Do not open `imPlan.md`; run the reader:

   <!-- tests/skill_core_impact.bats executes the plan-estimate command line below; keep it on one line. -->
   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/plan-estimate.sh" --impact-line "$ISSUE_DIR/imPlan.md"
   ```

   Exit 0, 1 or 3 prints one line. Record it under Quantifiable, after the
   Workflow lines. It is one of:

   - exit 0, the plan's estimate with two slots:
     `- Estimate vs actual (interim): agent time est 4-6h vs actual <agent wall>; tokens est 10-14M vs actual <cost> [estimate confirmed, changed from scope; interim: actuals stop at the impact step and count only the transcripts cost-report read]`
   - exit 1, the plan has no estimate line:
     `- Estimate vs actual (interim): no structured estimate`
   - exit 3, an estimate line the reader cannot read:
     `- Estimate vs actual (interim): not measured (<reason>)`

   Fill the two slots from item 6's project-attributed lines only, never
   the unattributed pair: `<agent wall>` becomes the `agent wall N.NNh`
   figure of the `- Workflow time:` line, and `<cost>` the
   `N.NM input-token equivalents` figure of the `- Workflow cost:` line.
   Where item 6 recorded a side as `not measured (…)`, its slot becomes the
   fixed `not measured (Workflow time not measured)` or
   `not measured (Workflow cost not measured)`, never item 6's reason text.
   Record a line without slots as printed. Change nothing else in the line,
   and compute no ratio. Any other exit, or an empty stdout, records
   `- Estimate vs actual (interim): not measured (plan-estimate failed: exit <N>)`.

## Output format

```markdown
# Issue-NNNN — Impact

## Quantifiable
- Throughput on the target board: 1.84 GB/s → 2.31 GB/s (+25.5%, N=30, σ=0.04)
  evidence: evidence-plot output at
  <issue-dir>/evidence/<date>-<host>.png
- Build time: unchanged.
- Workflow cost: <project>/Issue-NNNN: 12.4M input-token equivalents over 3 session(s),
  214 calls, peak context 290K (main 8.1M, subagents 4.3M)
- Workflow time: <project>/Issue-NNNN time: agent wall 2.41h, agent busy 3.87h,
  operator 0.62h (41 operator events, 3 returns after absence, 2 by fallback)
  (time rule: idle_gap 5m, tool_gap 60m, attention_cap 15m)
- Workflow busy by kind: <project>/Issue-NNNN busy by kind: model 1.20h (main 0.50h, subagents 0.70h), tests 1.40h, ci 0.30h, devagent 0.20h, git 0.10h, agents 0.30h, other 0.37h
- Workflow cost window: --since 2026-11-25 (412 session(s) not read)
- Estimate vs actual (interim): agent time est 4-6h vs actual agent wall 2.41h;
  tokens est 10-14M vs actual 12.4M input-token equivalents [estimate confirmed,
  changed from scope; interim: actuals stop at the impact step and count only
  the transcripts cost-report read]

## Qualitative
- Unblocks fusion of post-processing stages (separate issue).
- Pattern documented for future stage-pair fusions.
```

The comparison line is the filled form above, or, as the reader printed it,
`- Estimate vs actual (interim): no structured estimate` or
`- Estimate vs actual (interim): not measured (<reason>)`.

## Halt and ask if

- Stop: an item stops on a script's exit; its stderr is the reason. Stop as
  operator-questions.md says.
- Ask: the issue labels suggest performance impact but no benchmark evidence
  is supplied via `$NOTE` and none is discoverable in
  `<issue-dir>/analysis/` ("No measurements", `commands/impact.md`).
- Ask: the operator's $NOTE includes numbers that contradict observable
  evidence ("The note contradicts the evidence", `commands/impact.md`).
  Never copy the note over the evidence.

## Skipping policy

Never auto-skip. This step does not ask to be skipped, in either mode: it
runs. The operator skips it by saying so in the note; then mark it `[-]` and
log the note. A change with genuinely no measurable impact (pure chore) is
not skipped for that — qualitative
notes still have value for lessons-learned.

## Logging

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" impact "impact.md written: Q quantifiable claims, L qualitative notes; note: $NOTE"
```

## Templates referenced

- None directly. References the project's evidence-plot outputs when
  performance evidence exists.
