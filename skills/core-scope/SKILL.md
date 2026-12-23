---
name: core-scope
description: "Step 4: evaluate whether an issue's implementation plan is correctly scoped before implementation"
when_to_use: After /devagent:draft has produced an imPlan.md and before /devagent:improve. Run as part of /devagent:scope.
user-invocable: false
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
---

# devagent-scope

Step 4 of the devAgent 25-step workflow. Walks the operator through
seven scope questions and appends the answers to `<issue-dir>/imPlan.md`
as a new `## Scope evaluation` section.

## Overview

A draft plan often over- or under-reaches. Seven structured questions
catch the common failure modes (scope creep, missing preconditions,
no success criterion) before any code is written. The answers become
part of the plan so reviewers see them too.

## Inputs

- `$PROJECT` — the project's name in `config.toml`.
- `$ISSUE_DIR` — absolute path to the issue directory. Its last component
  is the issue id, written `<issue>` below.
- `$NOTE` — free-form operator intent passed from the slash command.
- Reads: `<issue-dir>/issue.md`, `<issue-dir>/imPlan.md`.
- Writes: appends `## Scope evaluation` to `<issue-dir>/imPlan.md`; the size
  listing `<issue-dir>/analysis/<date>-size-listing.txt` (question 3); and, to
  hold, `<issue-dir>/analysis/<date>-scope-question-r<N>.md` (Split rules, 5).

Read the plan by its outline, not whole. Start with `grep -n '^#'
imPlan.md`, then read Goal, Approach, the acceptance-criteria map,
Preconditions, and each task's heading and opening lines. Task code
blocks and `## Potholes considered` answer none of the seven questions.
Whatever this session reads stays in context for every later step it runs,
and Issue-660's scope read all 150 KB of its plan.

## Checklist

Walk these seven questions, one section per question, answer in the
operator's voice. Do not invent answers — when uncertain, halt and
ask.

1. **In scope.** What exactly is this plan changing? List the
   concrete artifacts (files, functions, configs). Anything not on
   this list is out of scope by definition.
2. **Out of scope.** What is intentionally excluded from this plan?
   Cite the related work that *could* be done but isn't. Examples
   are stronger than abstractions.
3. **Size.** Rough estimate: lines of code, files touched, hours of
   work. The split rules below decide on this size.
   Then record the issue's estimate as one structured line, directly
   below that prose line under `### Size estimate` (#738, #937):
   `- Estimate (scope): {est: <agent time>, tok: <tokens>, prod: <lines>, tests: <lines>, docs: <lines>, other: <lines>}`.
   - It covers the whole issue, pull to cleanup; on a revision, what is
     already spent plus what remains.
   - `est` is agent wall time, the `agent wall` figure `cost-report.sh
     --time` reports, in `h`, `d` (8 agent hours) or `w` (40 agent hours).
   - `tok` is price-weighted input-token equivalents, the unit
     `cost-report.sh` counts in, in `k` or `M`.
   - Each takes one value or a `low-high` range with one trailing unit:
     `est: 3-5h`, `est: 2d`, `tok: 8-12M`, `tok: 500k`. Write `tok: ?` when no
     token estimate can be given, and give the reason in the prose line.
     `est` and every bin must be measured: `?` there fails the check below.
   - `est` is not the "hours of work" figure above. It is the hours the
     split rule T1 reads.
   - A closed issue of similar size is the reference: its `impact.md`
     records `- Workflow cost:` and `- Workflow time:` lines (and, since
     #1167, `- Workflow busy by kind:`).
   - The four line bins split the issue's changed lines by what they are:
     `prod` production (source, scripts, executable prompt logic), `tests`
     (tests, fixtures, harnesses), `docs` (README, spec, notes, prose) and
     `other` (generated files, sample data, lock files). Each is a line count,
     one number or a `low-high` range, with no unit.
   - Fill them from per-file line estimates, never by hand. Write one line per
     file, `<N|N-M> <path>`, the path relative to the repo root (an absolute
     path, as a plan's Files lines often give, is refused), with the Write tool to
     `$ISSUE_DIR/analysis/<date>-size-listing.txt` (no `mktemp`, heredoc or
     bare shell write), then run once
     `bash "${CLAUDE_PLUGIN_ROOT}/scripts/size-bins.sh" total --issue-dir "$ISSUE_DIR" "$ISSUE_DIR/analysis/<date>-size-listing.txt"`.
     It classes each path by the project's `<devdoc>/size-bins.toml` override,
     then the shipped defaults, and prints
     `prod: <a>, tests: <b>, docs: <c>, other: <d>`: copy that output into the
     line verbatim. `XXX` in the prose line is the sum of the four bins'
     midpoints, `other` included, rounded to an integer.
   - Exit map for `size-bins.sh total`: exit 0 → use its output; exit 3
     (malformed override) → stop and report its message, never class the
     paths by hand; exit 2 naming a listing line (a bad line or an absolute
     path) → fix that line in this run's listing and run it once more, then
     stop and report if it fails again; exit 1 (the devdoc does not resolve),
     exit 2 (usage) and exit 4 (internal) → stop and report.
   - Then check the line:
     `bash "${CLAUDE_PLUGIN_ROOT}/scripts/plan-estimate.sh" --size-check "$ISSUE_DIR/imPlan.md"`.
     Exit 0 prints `size: prod:<P> tests:<T> docs:<D> other:<O> hours:<H>`:
     the line is ready; go on with question 4 (Split rules, step 3 reads the
     line later). Exit 1 (no structured estimate) or 3 (`size incomplete: …` or
     a block problem, naming what is wrong) → rewrite this run's line (earlier
     lines are never edited) and run it once more. Exit 2 or 4 → stop and
     report.
   - The label is exactly `Estimate (scope)`, and nothing follows the
     closing `}`. The impact step reads this line back through
     `scripts/plan-estimate.sh`; any other form reads as unreadable.
4. **Ambiguity.** What in the issue or plan is unclear and would
   require a judgment call? List each ambiguity and how this plan
   resolves it (or marks it as "ask the maintainer").
5. **Preconditions.** What must already be true for this plan to
   make sense? (Tests pass on main; baseline benchmark recorded;
   upstream PR #X merged; etc.) Each precondition gets a checkbox.
6. **Success criteria.** How will the operator know this plan
   succeeded? Concrete pass/fail tests. "Works on my machine" is
   not an answer.
7. **Premise freshness (#361).** Is the rederive artifact
   (`<issue-dir>/analysis/<date>-rederive.txt`, written by the draft step)
   present, and are all its `✗` rows disposed of in the plan's
   `## Preconditions` — both named inputs absent at HEAD and a
   `✗ … STALE CHECKOUT` line (#590: a pre-branch checkout behind
   `default_baseline` — the plan must say the base was fast-forwarded and the
   prober re-run, or state the delta)? A `? behind-count undetermined` line is
   disposed of by naming why. If the artifact is **absent**, do NOT silently
   pass — mark this step `[!]` with reason "no rederive artifact" (the
   chain-safe halt `next.sh` honors; run `/devagent:draft`'s rederive, then
   re-scope). If a `✗` is unaddressed, that is an unresolved ambiguity. `ℹ`
   (issue-branch drift on a revision) and `~` (ambiguous-name) rows are
   informational and need no disposal.

## Output format (append to imPlan.md)

```markdown
## Scope evaluation

### In scope
- ...

### Out of scope
- ... (deferred to imPlan-potentialFutureEnhancements.md if non-trivial)

### Size estimate
- ~XXX LOC across N files; ~Y hours.
- Estimate (scope): {est: <agent time>, tok: <tokens>, prod: <lines>, tests: <lines>, docs: <lines>, other: <lines>}

### Ambiguities
- ...

### Preconditions
- [ ] ...

### Success criteria
- [ ] ...
```

## Split rules

The thresholds are config keys (`docs/configuration.md`, "Split thresholds"). The
figures here are the shipped defaults; the script prints the ones in force:

- R1: production over 1,000 lines (`split_r1_prod_lines`). Holds.
- R2: production plus tests at 1,500 lines or more (`split_r2_code_lines`). Holds.
- T1: over 7 agent hours (`split_t1_hours`). Flags a split candidate; it never holds.

`scope-rules.sh` evaluates them; never judge them by hand. Questions, holds and
answers follow `skills/next/references/operator-questions.md`.

1. **Answer first**, before the seven questions. Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" "$PROJECT" <issue> scope --blocking`.
   Exit 1 or 2: print stderr and stop. Nothing printed: walk the seven
   questions. A line: append `## Scope evaluation (revision N)` (the short
   revision below, when it applies), log
   `acted on question <NN> (<option>)` with `checklist-log.sh`, then act:
   - `keep-whole` or `retry`: go on to 3.
   - `split-by-hand`: run
     `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-stuck.sh" --name scope "$ISSUE_DIR" "split by hand (questions/<NN>-scope.md)"`
     and stop.
   - `(none)`, a text answer: log it as `(text)` and go on to 3. It waives
     nothing; if 3 holds again, quote it in the new question's `## Evidence`.
2. Question 7's `[!]` stops the run here. **Ambiguity halt**, when it applies:
   raise it now, before the split rules. State the production and the test lines
   the plan's figures give so far, each as its own total, so the operator sees
   the size the answers may change. Once it is answered in the session, the same
   run goes on to 3. Scope never completes without step 3.
3. After `--size-check` passes, run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/scope-rules.sh" "$PROJECT" <issue>`.
   On exit 0, 5 or 6, append its output lines, verbatim, to this run's
   evaluation as `### Split rules`.
4. Act on its exit:
   - 0 → log (Logging, below) and mark the step done.
   - 3 → as `--size-check`'s exits 1 and 3 above.
   - 5 → R1 or R2 fired. Add the proposed partition, or `No seam: <why>`, to
     `### Split rules`, then hold with the split question.
   - 6 → a threshold is malformed. Hold with the threshold question.
   - 7 → an answer waits: go back to 1. On a second 7 for the same record, stop
     and report: its acted-on line does not match.
   - 1, 2, 4 → stop and report its stderr; never complete.
   - any other exit → the same.
5. **Hold.** When the scope row is `[x]` or `[-]` (a re-scope), first run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" scope '~'`,
   since `hold.sh` refuses a done row. Write the question with the Write tool to
   `$ISSUE_DIR/analysis/<date>-scope-question-r<N>.md`, N being this
   evaluation's revision number (1 for the first). No line of it starts with
   `## ` except the four headings; put a heading it cites in backticks. Then run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/scope-hold.sh" "$PROJECT" <issue> <path>`,
   which calls `hold.sh` with the script's own reason. A waiver is read back from
   that text, so never call `hold.sh` with a reason you typed:
   - Exit 0: held. Stop: no mark, no completion log line, no `CHAIN:`.
   - Exit 3: ask the record's question, record the reply with
     `answer.sh … --in-session`, then act on it as in 1, in this same run.
   - Exit 2 naming `heading`, `section` or `option`: correct the file once and
     run it again.
   - Exit 4: nothing holds now. Go back to 3; on a second 4, stop and report.
   - Any other exit, or a second 2: relay stderr and stop.

**Seam.** A seam is two or more non-empty groups of the issue's acceptance
criteria, each with its own tests, each mergeable and verifiable given the
earlier ones, with no AC dropped or duplicated. The remainder keeps the issue
number and comes first. The partition lists each group's title and ACs, the seam
statement and the order. With no such grouping, write `No seam: <why>`. Scope
files nothing and edits no tracker issue.

**The split question.** Fill the angle brackets and keep the option lines as they are:

    ## Question

    Production or production plus tests is over a split rule. Split <issue>?

    ## Impediment

    <the value after `reason: `, unchanged>. Size: <the four bins and the hours>.
    <any `warning:` line that names a record>
    <the partition, remainder first, or the no-seam reason>

    ## Options

    - `split-by-hand` (recommended) Split it by hand: narrow the issue on the tracker, re-pull it and re-draft; scope marks step 4 [!] until then.
    - `keep-whole` Keep it whole: scope records a waiver of the rules this question names, for the life of the issue, and completes.

    ## Evidence

    imPlan.md, `## Scope evaluation (revision <N>)`

**The threshold question.** Its one option is shown with `Leave it held` beside
it, as the reference's one-option rule says:

    ## Question

    A split threshold in config.toml is malformed, so scope cannot evaluate <issue>. Is it fixed?

    ## Impediment

    <the threshold: lines>

    ## Options

    - `retry` (recommended) The threshold is fixed in config.toml: read it again and evaluate the rules.

    ## Evidence

    imPlan.md, `## Scope evaluation (revision <N>)`

For the first evaluation, both cite `## Scope evaluation`.

**The short revision.** Use it when the plan still carries the evaluation that the
question's `## Evidence` names; otherwise (a re-draft since) walk all seven
questions. Step 3 adds its last section, and its completion log line repeats
that evaluation's ambiguity and precondition counts:

    ## Scope evaluation (revision N)

    Acts on question <NN> (`<option>`). The plan is unchanged since `<heading>`, whose other sections stand.

    ### Size estimate
    - <that evaluation's prose line>
    - <that evaluation's Estimate (scope) line, verbatim>

    ### Split rules
    <the scope-rules.sh lines>

For `split-by-hand` it is the heading and two sentences: "Acts on question <NN>
(`split-by-hand`)." and "Step 4 is marked [!]; the rules were not evaluated."

## Halt and ask if

- `<issue-dir>/imPlan.md` does not exist (no plan to evaluate).
A plan that already has a `## Scope evaluation` section is no halt: append
`## Scope evaluation (revision N)` with no prompt, N being the number of
headings starting `## Scope evaluation` already in the plan plus one, so it
cannot collide. The new evaluation carries its own `### Size estimate` and
estimate line, except a `split-by-hand` revision, and earlier estimate lines are
never edited.
- R1 or R2 fires with no waiver: hold with the split question (Split rules, 5).
- An R1 or R2 threshold is malformed: hold with the threshold question.
- `--size-check` still fails after one rewrite: show its line and ask.
- More than 3 ambiguities surface — propose a clarifying comment on
  the upstream issue before continuing. Raised before the split rules.

## Skipping policy

Never auto-skip. If the plan is empty or the issue is purely
docs/chore and the questions don't apply, surface that explicitly:
"This step doesn't apply because the plan is a one-line typo fix
— mark scope step as `[-]` skipped?" Require operator confirmation.

## Logging

After completion, which is only when `scope-rules.sh` exited 0:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" scope "Scope evaluation appended; N ambiguities, M preconditions, <the log: value>; note: $NOTE"
```

`<the log: value>` is what follows `log: ` in the `scope-rules.sh` output, for example
`size=prod:150 tests:200 docs:40 other:0 hours:3, flags=none`.

The format above is contract: `statusreport.sh` (via
`scripts/lib/statusreport-detect.py:poorly_scoped`) parses the `scope:` entry for an
integer followed by the `ambiguit` stem (so both `1 ambiguity` and the plural
`N ambiguities` match) and flags the issue as poorly scoped when that count is **> 3** —
the same "More than 3 ambiguities" threshold as the halt-and-ask rule above. Keep the count
adjacent to the word `ambiguit…` so the detector stays in sync.

## Templates referenced

- the resolved `imPlan_template.md` (§12 registry: project paths → devdoc → plugin default) (canonical section ordering
  if the plan needs restructuring; this step appends a `## Scope evaluation`
  section, which the template does not define).
