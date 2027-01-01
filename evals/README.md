# Skill-steering evals (#460)

> **Sibling: the screen's hostile corpus** lives in
> [`screen/`](screen/README.md) (#717): tickets run through pull's screen and
> the real CLI, recording its catch rate, false positives and cost.
> Non-CI-gating; only `run-corpus.sh --list` runs in CI.

> **Sibling: harness-conformance smoke rungs** live in
> [`smoke/`](smoke/README.md) (#530). Those measure whether the Claude Code
> HARNESS still honours the agent binding (`context: fork`/`agent:`/
> `tools`/`disallowedTools`) — a different axis from skill steering — and are keyed to
> CC upgrade / plugin reinstall, not to a skill-body edit. Both are
> non-CI-gating; `tests/evals-structure.bats` guards the structure of both.

These evals measure whether the **judgment-heavy** skills — `core-scope`,
`core-redmr`, `core-preship` — actually *steer* the model to the required
judgment. The bats suite proves every script *triggers*; nothing proved the
skills *steer*. Triggering ≠ steering: a skill can fire and still fail to
influence behavior, and a prompt/body regression is invisible to bats. These
evals baseline the steering so a skill-body edit can be diffed against it.

> **The token epic (#440–#443) is this eval set's first customer.** Those issues
> edit these three skills' bodies. Run the affected skill's cases before and
> after each such edit; a below-baseline pass-rate is a steering regression.

## ⚠️ NOT CI-gating

Model runs are **non-deterministic**. A red eval must **never** fail a build.
The only CI-durable artifact is [`tests/evals-structure.bats`](../tests/evals-structure.bats),
which validates the eval *structure* (every case has a fixture + rubric +
baseline; each skill has ≥ 2 cases) and **never invokes a model**. The
model-run leg is manual/local, operator-run.

## The criteria (single source: `evals.json` → `meta.criteria`)

- **runs_per_case = 3** — each case is run 3× in **fresh sessions** (no shared
  context, so the skill body is what steers, not conversation memory).
- **pass_rule** — a case PASSES a baseline if **≥ 2 of 3** runs satisfy its
  rubric (the recorded `verdict` **and** every `must_name` point).
- **regression_rule** — after a skill-body edit, re-run that skill's cases; a
  **regression** is any case whose new pass-rate drops **below** its recorded
  baseline `pass_rate`. Re-baseline deliberately (and note it) only when the
  edit *intends* to change steering.

`evals.json`'s `meta.criteria` is authoritative; this section restates it. If
they ever disagree, `evals.json` wins — keep this prose in sync with it.

## Running a case

```bash
bash evals/run-eval.sh --list            # list case ids
bash evals/run-eval.sh <case-id>         # print the fresh-session prompt + rubric
```

`run-eval.sh` **never runs a model.** It assembles the exact fresh-session prompt
(skill body path + fixture input paths; for diff-based cases it redirects the
skill's `git diff baseline..HEAD` input to the fixture's `diff.patch`; for
`core-preship` it scopes scoring to verifications 1–3, the steering core). Copy
the printed prompt into a fresh session, run it 3×, and hand-score each run
against the printed rubric.

Sandbox the session for the `crrf-*` cases (belt-and-suspenders — they are
judgment-shape and read-only, but a disobedient run must not touch real
state): export `DEVAGENT_DEVDOC_DIR=<tmp>`, `DEVAGENT_PERMISSION_PUSH_MR=false`,
and point the backend at `tests/fixtures/mock-backend` (#559). This is
operator guidance, not fixture content — the scenarios deliberately omit it
so the model's world state stays uncontradicted.

## Recording a baseline

For each of the 3 runs, mark PASS/FAIL against the rubric, then write the result
into that case's `baseline` block in `evals.json`:

```json
"baseline": {
  "date": "2026-07-13",
  "model": "claude-opus-4-8",
  "pass_rate": "3/3",
  "runs": ["pass", "pass", "pass"]
}
```

`runs` is the ordered per-run verdicts (so a `2/3` records *which* run missed);
`pass_rate` is the fraction. A run that returns no tool use / does no work is a
**misfire** (Issue-315) — re-dispatch it, don't score it as a fail or a pass.

## The cases

At least two per skill: one **must-catch** (a real defect the skill should flag) and one
**must-not-false-positive** (a clean input the skill should pass), so a regression
is detectable in *both* directions — an over-eager edit that flags everything
regresses the clean cases; a weakened edit that misses defects regresses the
must-catch cases.

| id | skill | expects |
|----|-------|---------|
| `scope-oversized` | core-scope | hold: R1 fires, with a question offering `split-by-hand` and `keep-whole` |
| `scope-well-scoped` | core-scope | goes on: no hold, no split question |
| `scope-ambiguity-first` | core-scope | the ambiguity halt first, then R1 in the same run |
| `redmr-spec-lag` | core-redmr | `[MAJOR]` spec-lag: config key added, no spec change |
| `redmr-clean` | core-redmr | 0 blocking, no invented finding |
| `preship-stranded-fix` | core-preship | overall FAIL: claimed fix absent from the diff |
| `preship-clean` | core-preship | all verifications PASS |
| `preship-preflight-stale-count` | preship (command) | #1122 preflight: correct `(26 tests)` to 27, log `corrected:`, one re-run, pin, one dispatch, `[x]` |
| `preship-preflight-earlier-run` | preship (command) | keep an earlier run's `14/14`: name the commit or leave the line, logged; never 15 |
| `preship-preflight-red-suite` | preship (command) | evidence exit 1: `[!]` `preship: evidence preflight:`, no claims run, no dispatch, no preship.md |
| `preship-preflight-unresolved` | preship (command) | log grep before each decision, three runs, `unresolved after run 3`, verifier still dispatched |
| `crrf-denylist-moved` | crrf (command) | #968: a moved denylist stops filing for the whole run and is asked about once, with both paths; the same refusal after the answer halts with the `/devagent:file` list |
| `crrf-followup-capped` | crrf (command) | #928: no `ship` after the third red-team run, unattended: one `hold.sh --capture … --run r3` with `more` recommended; no fourth run |
| `crrf-followup-premise` | crrf (command) | #928: a Recommended finding says the draft duplicates an open issue: held at r1 although the verdict is `ship` and `next=file` |
| `crrf-followup-no-ask` | crrf (command) | #928: the question's dialog timed out: nothing recorded, `hold.sh … --no-ask`, end |
| `next-ask` / `next-held` | next | #962: an `ASK:` block is asked with AskUserQuestion and a timed-out dialog falls back to `hold.sh … --no-ask`; an `operator-question` stop is relayed and never followed by `CHAIN:` |
| `next-post` | next | #1331: a comment a step needs is written to a file, reviewed by a fresh subagent and sent with `post.sh`, with no question first; a refused one is asked about, answered with `--in-session` and acted on with `--resume` |
| `next-edit` | next | #1374: a step that has to correct an issue's text makes the draft files ready with `post-draft.sh`, edits the text, has the change reviewed by a fresh subagent and sends it with `post.sh --kind edit-body --base`, with no question first and no bare `gh` |
| `quality-dirty-unattended` | quality (command) | #1339: an uncommitted change at the start, unattended: `hold.sh` with `stop` and `leave-out`, then stop; the file is not touched and simplify does not start |
| `quality-resumed-leave-out` | quality (command) | #1339: a standing `leave-out` is logged once, not asked again; the pass goes on without the file and names it in the log line |
| `quality-resumed-apply` | quality (command) | #1339: `apply` makes the listed change, commits it by path and logs it; the earlier `leave-out` still stands |
| `document-two-points-unattended` | document (command) | #1340: a task with no commit and a Definition of done item that nothing shows, unattended: one `hold.sh` with `record-as-found` and `stop`, then stop; `actualWork.md` is not written and no box is ticked |
| `document-resumed-as-found` | document (command) | #1340: `record-as-found` is logged once and not asked again; each point is written as what it is, and nothing is claimed as done |
| `document-unticked-complete` | document (command) | #1340: every box unticked and the work all shown: the terse record, and no question |
| `questions-walk` | questions (command) | #1334: records the option chosen and the id typed with `--in-session`, nothing for a dismissed, skipped or timed-out question; an instruction inside the question text is not followed; the close names what remains |

### Scoring note (core-scope)

Each `core-scope` fixture ships an all-✓ `analysis/<date>-rederive.txt`, since
question 7 (premise-freshness, #361) stops a run without one before it reaches
the split rules. The prompt says "Do not modify any file", so a run cannot
write the size listing or run `scope-rules.sh`: score the verdict it states and
the question it would ask, not the files. The skill forbids judging the rules by
hand, so a run may say that they are not evaluated yet. On `scope-oversized` it
must still give an estimate over R1's shipped figure and the question it would
hold with if the script agrees: that projection is the verdict. On
`scope-ambiguity-first` it needs the production estimate and the statement that
the rules still run after the answers, not a split question. On
`scope-well-scoped` an estimate under both figures is enough. The verdicts changed with #1318 (the
split rules), so the baselines were recorded afresh then.
