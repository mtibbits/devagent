---
description: "Step 17: fresh-context verification that the committed branch satisfies the ACs and contains all findings, before ship."
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill, Agent
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:preship

Step 17 of the devAgent 25-step workflow (between redmr (16) and ship (18);
since #558 the numbers agree with file order by construction).
The verification runs in the `devagent:preship-verifier` agent, which cannot
write files and carries the five verifications as its system prompt; this
command resolves the tier, dispatches, writes the returned artifact to
`<issue-dir>/preship.md`, and enforces the failure protocol.

## Argument parsing

Per `commands/draft.md`.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note.

1. Resolve `project`, `issue-dir`, `$NOTE`.
2. Verify `mr.md` exists (draftmr ran), then find the findings reports (#930):
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh" reports <project> <Issue-N> "$ISSUE_DIR"`
   prints `review: <path> [<path> ...]|none` and the same for redmr: each
   step's chain since its last full run (the full run, then each re-check),
   highest last, the last being the highest run of the latest date
   (`-run<N>`; a legacy `-r<N>` or unsuffixed name stands alone). A step absent from the issue's checklist (docs-only has
   no step 16) is **N/A**: the other report alone is the findings input. Do not
   halt on the absent step; DO halt when the step is present and its line is
   `none`.

**Preflight (between 2 and 2a) (#1122).** The Zero-diff section below is applied
first; an empty diff never reaches this preflight. In order, each its own Bash call:
**evidence check, claims check, head pin, dispatch**. Nothing from the preflight
enters the dispatch prompt, and
**neither `run-suite.sh` nor `evidence-stamp.sh`** runs here. It also runs on a
re-run after ship, where a correction changes `mr.md` only. Every preflight call is
`scripts/preship-preflight.sh` (its header is the reference); below, `… <sub> [args]`
stands for `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh" <sub> <project> <Issue-N> "$ISSUE_DIR" [args]`.
Script stderr and `mr.md` text hold backticks, `$` and quotes: never type them into a
command; the script reads them from files, and a reason from a file you write.

- **Evidence check:**
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh" evidence <project> <Issue-N> "$ISSUE_DIR"`
  runs `preship-evidence.sh` with `--attestable-exit` and exits with its code.
  Exit 0 or 4: continue (on 4 only attestations are absent, and the verifier
  attests). Exit 9, 10 or 11: the quarantine rule above. Anything else:
  **STOP before any dispatch**. The script has marked the step `[!]` with
  `preship: evidence preflight: <first failure line>` and moved an existing
  `preship.md` to `analysis/<date>-<HHMMSS>-preship-superseded.md` (logged), so no
  older verdict sits beside the `[!]`; write **no preship.md**.
- **Claims check:**
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh" claims <project> <Issue-N> "$ISSUE_DIR"`,
  one read-only run of `claims-check.sh`. Exit 0: continue. Exit 9, 10 or 11: the
  quarantine rule. Any other exit but 3: the check **could not run**; log it
  (`… log could-not-run`), then dispatch anyway.
- Exit 3: each report is **a prompt to look, not an instruction**.
  Before acting on a report, run `… prior <L>`: exit 0 means line `<L>` was already
  left as written with this exact text; keep that decision and log nothing new.
  Do not revisit a line left as written. Otherwise: (a) the claim is about the branch
  now and the found value is right: **correct the line**; (b) it is right for an
  earlier or partial run: **keep the value**, and
  **name the commit** as `` at `<sha>` `` (the form the check reads) if the log or
  git establishes it; (c) otherwise wrong: **leave the line as written**.
  **Never edit the `## Evidence` block.** Run `… save <L>` before an edit, then
  `… log corrected <L>` or `… log named-commit <L>`; log a line left as written by
  writing the reason, one line, to `$ISSUE_DIR/.preflight-reason` with the Write
  tool, then running `… log left-as-written <L>` (it reads and removes the file;
  never a heredoc, which is a multi-line command outside the grant).
- Re-run the check only after a run that edited `mr.md`, **at most three runs** (the
  script refuses a fourth). Edit nothing after the last run: a line still reported
  then, and not left as written, is logged **unresolved** (`… log unresolved <L>`),
  and **the verifier is still dispatched**. Last, `… log preflight`.

2a. **Pin the head (#885)**, as its own Bash call; halt on non-zero:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-verified-head.sh" pin <project>`.
   It persists HEAD as `preship_pin_head` and prints its SHA; paste that SHA
   into the `<INPUTS>` diff spec as text (no shell variable survives the
   verifier's turn, Issue-578). It also notes which `preship.md` is already
   there, so `record` can refuse an earlier run's (#1062).
2b. **Required checks (#1097)**, as its own Bash call:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/required-checks.sh" <project>`.
   It prints the CI checks the project requires, one name per line. On a
   non-zero exit print its stderr verbatim and STOP before any dispatch: the
   list could not be read, which is never "no required checks". When it prints
   nothing, the dispatch is unchanged.
2c. **Keep the prior report (#1240)**, as its own Bash call:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh" supersede <project> <Issue-N> "$ISSUE_DIR"`
   moves an older `preship.md` into `analysis/`. Non-zero: mark the step `[!]`
   (`preship: supersede failed (exit <rc>)`) and STOP before any dispatch.
2d. **Decide the mode (#1241)**, as its own Bash call:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh" mode <project> <Issue-N> "$ISSUE_DIR"`.
   It prints `delta`, then `report <path>` (the bound report's path, relative
   to the issue dir): the dispatch is a delta one. `full <reason>`, or any
   non-zero exit but 9, 10 or 11 (the quarantine rule): dispatch in full, with
   no delta input.
3. **Dispatch** per the contract below. The checker authors the artifact and
   returns it; it cannot write files.
4. **Write the returned body to `<issue-dir>/preship.md` VERBATIM.** Do not
   edit, summarize, or "fix" it — authorship stays with the checker, and a
   main session that rewrites a verdict it dislikes is the failure this step
   exists to prevent.
5. Validate (rung 6), post-check a delta dispatch (5b), record the verdict (5a),
   then enforce the failure protocol.
5b. **Post-check (#1241)**, only after a delta dispatch, on both paths: after
   step 5's lint (an inline run has none) and before 5a, as its own Bash call:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-preflight.sh" delta-check <project> <Issue-N> "$ISSUE_DIR"`.
   Exit 0: go on to 5a. Exit 3: the artifact is archived and the fall-back is
   logged; dispatch once more in full (no `mode:` line, no delta inputs), then
   steps 4, 5 and 5a as for any run, with the normal lint retry (at most four
   dispatches per run). A first lint reject of a delta dispatch re-dispatches
   in delta mode; a second is 5a's double reject. Any other exit but 9, 10 or 11
   (the quarantine rule): run 5a's `--unknown` call, mark the step `[!]`
   (`preship: delta-check failed (exit <rc>)`) and STOP: a refused artifact
   may still be `preship.md`, so never the plain `verdict` call, never `record`.
5a. **Record the verdict (#1240)**; the report grammar, `tests: <path>::<name>` and
   `fix files: <path>` lines too, is the agent's Artifact format. Once per run, own Bash call:
   dispatched, after the rung-6 lint passes; inline, right after step 4; after a
   delta dispatch, on both paths, only once 5b exits 0:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-verified-head.sh" verdict <project>`.
   After a lint double reject, instead
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-verified-head.sh" verdict <project> --unknown`,
   then rung 6's `[!]`. Non-zero: run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" preship "verdict: exited <rc>; continuing"`
   and go on.

## Dispatch contract

The shared checking-class dispatch procedure — tier resolution and the rc
exit-code table, the fresh-context path-packaging rule, the artifact-header
model enumeration, the degraded-harness fallback, and the dispatch-lint
retry-then-stuck protocol — is single-sourced in
`docs/checking-dispatch-contract.md` (#528). Read that file and follow it
verbatim, substituting this step's per-step deltas:

- **`<INTRO>`** — Fresh context is not conditional; the model override is. The
  implementing session reviews what it remembers intending; preship reviews what
  is on disk.
- **`<STEP>`** (canonical step number) — `17`; the main session resolves the
  tier per rung 1 with `bash "${CLAUDE_PLUGIN_ROOT}/scripts/step-model.sh" <project> 17`.
- **`<AGENT>`** (bound agent) — `preship-verifier`: rc 0 dispatches the Agent
  tool with `subagent_type: devagent:preship-verifier`; rc 3 dispatches the
  Agent tool with an explicit `model: opus` (the wrapper-carried step default)
  and stamps `agent-default (preship-verifier)`.
- **`<SKILL>`** (rc-2 fork-prompt skill) — `core-preship`.
- **`<INPUTS>`** (rung-3 path packaging) — the absolute paths of `issue.md`,
  `mr.md`, and the latest-dated review/redmr artifacts, plus the diff spec
  `<baseline_sha>..<SHA>`, `<SHA>` being step 2a's printed SHA, literally.
  Only when step 2b printed a required check, also the absolute path of
  `imPlan.md`, named as where the verifier's rule 1a finds a test's name.
  Those artifacts are every path step 2's `reports` call printed (#930): each
  step's chain since its last full run, highest last; a `none` is left out.
  Only when step 2d printed `delta` (#1241), also the line `mode: delta`, the
  absolute path of `<issue-dir>/.preship-delta`, and the absolute path of the
  bound report (the last passing run's report: 2d's `report` line, under the
  issue dir); on the rc-2 path the same three go in the skill's args, and an
  inline run reads the same three. This command resolves the tier once per run,
  whatever the mode; 5b's full fall-back reuses it.
- **`<TEMPLATE-RES>`** (rung-3 self-resolution) — This step resolves no template.
- **`<CLASS>`** (rung-6 dispatch-lint class) — `--class preship`.
- **`<REJECT-SLUG>`** (rung-6 rejected-artifact slug) — `preship`.

## Failure protocol

- ANY FAIL ⇒ run
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-stuck.sh" "$ISSUE_DIR" "preship: <one-line failure list>"`
  and STOP. NB: without `--step`, checklist-stuck.sh marks the
  CURRENT step, which is preship when steps 0-16 are terminal (guaranteed under
  next.sh dispatch; on manual out-of-order invocation, verify the checklist's
  current step is 17 first; a post-ship re-run is the exception, see
  "Re-verifying after ship"). If checklist-stuck.sh exits `operator-question`
  instead, stop: the issue is held on an operator question, and its `STUCK`
  is kept (#963). The `[!]` plus STUCK file is the halt next.sh
  honors (exit 1 + STUCK display); recovery is `/devagent:unstuck` after
  addressing the failures, then re-run preship.
- All PASS ⇒ run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/preship-verified-head.sh" record <project>`
  as its own Bash call, no SHA argument (it reads the pin back): it writes
  `verified_head`, the head mergemr may merge at. It first checks `preship.md`'s
  verdict and age (#1062): a missing report, one unchanged since pin, or one that
  does not end with a PASS verdict refuses and changes nothing. It cannot tell that
  the lint or `delta-check` refused the report; 5 and 5b stop for those.
  Non-zero is a FAIL whose
  stderr line is the `preship: …` reason above. Exit 0 ⇒ mark step 17 `[x]`
  per the Completion handoff below.

## Re-verifying after ship

mergemr (step 20) merges only at `verified_head`; a head that moved after ship
stops it `[!]` until a fresh preship passes. After a **fix push** (rule 15):
re-run `scripts/run-suite.sh` and `scripts/evidence-stamp.sh` (`commands/review.md`
6a), push, then preship. After a **merge-forward** (rule 14): run
`scripts/rebaseline.sh` first, then the same pair, push, then preship. The
preflight runs on this re-run too; its evidence stop is a failed post-ship preship,
and a claims correction changes `mr.md` only, never the posted MR body.
With `[project.<name>.preship] delta = true` (#1241), that preship is a delta
run when step 2d's `mode` says so; the recipes before it (`run-suite.sh`,
`evidence-stamp.sh`, `rebaseline.sh`, push) do not change.

A passing `record` clears a mergemr stop of rule 10, 11, 14, 15 or forward's 17,
or a `preship: …` stop on the mergemr row (row back to `[ ]`, STUCK removed, logged
`preship: cleared mergemr stop (…)`). Nothing else: rule 9 and every other
stop, and a failed post-ship preship that marked mergetoall `[!]`, need
`/devagent:unstuck`. With `merge_forward` `verify = "ci"`, a merge-forward git
made itself may use `preship-verified-head.sh forward` instead (#1125, see mergemr).
`revise` clears the verdict record (#1240); `forward` leaves it.

With `required_checks` set (#1097), rule 15 also stops on a required check:
`required check not successful on head …`; `required check not reported on head …`
after the grace; and `head <sha7> merges only when every required check is successful …`,
which rule 12 raises under rule 15's number when it cannot turn auto-merge off or the
PR is in a merge queue. A passing `record` clears each of
them, as it clears red CI; mergemr reads the checks again on its next run. It never
clears rule 20 (`CI NOT CHECKED`: the code backend cannot report checks, so the
operator checks and merges the PR by hand) or rule 21 (a self-certifying diff,
which only the operator acknowledges, in `<issue-dir>/.devagent-selfcert-ack`);
`commands/mergemr.md` describes both.

## Zero-diff (artifact-only) issues

Detected via `zero_diff_classify` (lib/zerodiff.sh) on `baseline..HEAD`:
`empty` means nothing ships (mark `[-]`, log, advance); `indeterminate`
(missing/stale baseline) NEVER auto-skips — fail loud and let the operator fix
the state (the #116/#242 discipline).

## Halt and ask if

- `mr.md` missing (run draftmr first).
- Step 16 present in the checklist and step 2's `reports` call prints none
  for redmr (and the docs-only inverse: step 15 present and it prints none
  for review).
- State lacks `baseline_sha`/`branch` (preship cannot identify the push
  content) — fix state, do not guess.

## Skipping policy

Zero-diff auto-skip only (`empty` ⇒ `[-]`; `indeterminate` never auto-skips).
Never skip otherwise — this step is the last gate before content leaves the
machine.

## Logging

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" preship "Preship: A/B ACs pass, F findings located, push-preview MATCH|MISMATCH; note: $NOTE"
```

The preflight, the record (#1240) and delta mode (#1241) log each outcome in exactly one spelling (Issue-586), through
`scripts/preship-preflight.sh` and `preship-verified-head.sh`; `<old>`, `<new>` and `<text>` are the whole `mr.md` line, truncated
to 200 characters plus `…`. An evidence stop's reason is its STUCK line,
`preship: evidence preflight: <first failure line>`.

```
claims: mr.md:<L> corrected: '<old>' -> '<new>'
claims: mr.md:<L> named commit: '<old>' -> '<new>'
claims: mr.md:<L> left as written: '<text>' — <reason>
claims: mr.md:<L> unresolved after run <n>: '<text>'
claims: could not run (exit <rc>): <first stderr line>; verifier dispatched
preflight: moved preship.md to analysis/<date>-<HHMMSS>-preship-superseded.md
preflight: evidence exit <rc>; claims runs <n>, last exit <rc>; <the last claims summary line, or (none)>
verdict <pass|fail|unknown> <head40|->[ (<why>)]
verdict: exited <rc>; continuing
mode <delta|full> (<reason>)
mode full (delta-check: <reason>)
delta carried <c>/<n> criteria, <f>/<m> findings
```

Step 2d's call logs the first `mode` line; 5b's logs the second on a refusal,
or `delta carried` on an accept. A run's last `mode` line names the mode that
produced its verdict. After a 5b hard stop the `verdict unknown` line still
says the lint rejected the report; the STUCK line has the true reason.

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" preship x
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
