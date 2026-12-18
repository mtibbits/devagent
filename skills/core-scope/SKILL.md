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

- `$ISSUE_DIR` — absolute path to the issue directory.
- `$NOTE` — free-form operator intent passed from the slash command.
- Reads: `<issue-dir>/issue.md`, `<issue-dir>/imPlan.md`.
- Writes: appends `## Scope evaluation` to `<issue-dir>/imPlan.md`, and the
  size listing `<issue-dir>/analysis/<date>-size-listing.txt` (question 3).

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
   work. If size > 1 day or > 300 LOC, halt and ask whether the
   issue should be split.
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
   - `est` is not the "hours of work" figure above, and it is not an input
     to the split threshold.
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
   - Before logging, check the line:
     `bash "${CLAUDE_PLUGIN_ROOT}/scripts/plan-estimate.sh" --size-check "$ISSUE_DIR/imPlan.md"`.
     Exit 0 prints `size: prod:<P> tests:<T> docs:<D> other:<O> hours:<H>`:
     log. Exit 1 (no structured estimate) or 3 (`size incomplete: …` or a
     block problem, naming what is wrong) → rewrite this run's line (earlier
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

## Halt and ask if

- `<issue-dir>/imPlan.md` does not exist (no plan to evaluate).
A plan that already has a `## Scope evaluation` section is no halt: append
`## Scope evaluation (revision N)` with no prompt, N being the number of
headings starting `## Scope evaluation` already in the plan plus one, so it
cannot collide. The new evaluation carries its own `### Size estimate` and
estimate line, and earlier estimate lines are never edited.
- Size estimate exceeds 1 day / 300 LOC — propose splitting the issue.
- `--size-check` still fails after one rewrite: show its line and ask.
- More than 3 ambiguities surface — propose a clarifying comment on
  the upstream issue before continuing.

## Skipping policy

Never auto-skip. If the plan is empty or the issue is purely
docs/chore and the questions don't apply, surface that explicitly:
"This step doesn't apply because the plan is a one-line typo fix
— mark scope step as `[-]` skipped?" Require operator confirmation.

## Logging

After completion:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" scope "Scope evaluation appended; N ambiguities, M preconditions, size=X LOC; note: $NOTE"
```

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
