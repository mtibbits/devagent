---
description: Surface latent bugs, side effects, ambiguities in the active issue's plan.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill, Agent, SendMessage
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:improve

Step 5 of the 25-step devAgent workflow. The check runs in the
`devagent:plan-improver` agent, which cannot write files and carries the
checking procedure (three finding categories + the #286 pothole tripwire) as
its system prompt; it reads the plan cold and resolves the pothole register
itself (§12 registry: project paths → devdoc → plugin default). This command
dispatches, adopts the report as `analysis/<date>-improve-run<R>.md`,
records the run (spec §5.2 "Round entries") and triages it. While a run finds
more than ten bugs the session fixes the plan and the checker re-checks it, in
counted rounds (the 2026-11-08 ruling, spec §6.3); the operator is asked only
at the cap, on no change, or on a finding that needs an AC or scope change.

## Argument parsing

Per `commands/draft.md`. In short: optional `project`, optional issue
(a leading all-digits token or full issue id (rule 2: resolved with `issue-resolve.sh`)), remainder = `$NOTE`; `--` halts positional consumption.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project> <issue>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note. After a matching dispatch the token is already the full id: act on it without that call.

Questions, holds, answers and grants follow
`skills/next/references/operator-questions.md`; this command does not repeat
them. `<run>` below is `status`'s `run`, the last recorded run, until step 8;
from step 8 on it is the `run=` that `record` printed.

1. Resolve `project`, `issue-dir`, `$NOTE`. Verify `imPlan.md` exists and has a
   `## Scope evaluation` section; if not, halt and tell the operator to run
   scope first. Verify improve is the current step: the active revision
   block's first row not marked `[x]` or `[-]`. If not (an improve row already
   done, or an earlier row pending), halt and say which, before any dispatch.
2. **Answer first.** Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/post.sh" <project> <issue> --resume`,
   for a comment this step has held; first write again each post it reports
   `closed superseded`. Then exit 0 goes on, any other as
   `skills/next/references/tracker-posts.md` says. Then
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> improve --blocking`.
   Exit 1 or 2: print stderr and stop. A line: run step 3's `status` first, then
   act on it (## Answers) and log the acted-on entry by the reference's
   template. It is an at-once answer when an adopted report of `next_run` is on
   disk (step 4's second case), and otherwise the cap question's.
3. **Status.** `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-round.sh" "$ISSUE_DIR" improve status`
   gives `run`, `rounds`, `allowance`, `next_run` and `kind`. Non-zero: print stderr
   and stop. When `kind` is `recheck` and `rounds` is not below `allowance` (no
   grant has raised it), do not dispatch: when no triage section cites run
   `<run>`'s report, go to 9 first; then take 10's exit-3 route.
4. **Resume from disk**, the first that applies:
   - The last round line is clean, no `revise:` or `redraft:` entry follows it,
     and a triage section cites its run's report: go to the Completion handoff
     (clean). No dispatch.
   - `analysis/*-improve-run<next_run>.md` exists (never a `.candidate.md`; a
     legacy `-improve-r<N>.md` is not one): an adopted report never recorded
     (an at-once hold, or an interrupted run). No dispatch: lint it as in 6
     with `--adopted` added; `register=partial` goes to the partial-read stop
     (## Halt and ask if), otherwise go to 7.
   - `kind` is `recheck` and no triage section cites run `<run>`'s report (a
     stop between record and triage): go to 9, reading the outcome from that
     run's round line and `status` (`; unchanged`: no change; `rounds` not below
     `allowance`: the cap).
   - `kind` is `recheck`, a triage section cites run `<run>`'s report, and there
     is no saved copy of run `<run>`, or the Tasks are byte-identical to it:
     resume at 10's rewrite, once. A rewrite that leaves the Tasks
     byte-identical to the saved copy goes on to 5 and dispatches the re-check,
     so `record` returns 4 (no change).
5. **Dispatch** the kind `status` named, per the contract below. A re-check adds
   two paths, the previous run's report `analysis/*-improve-run<run>.md` and its
   saved plan `analysis/*-imPlan-run<run>.md`, and the line `mode: recheck`;
   with no saved plan on disk, stop and report. When a first run's checker stops
   with no report, send it one message, `The matcher did not return.` (#1358). A
   second stop with no report is a crash.
6. **Adopt.** Write the body verbatim to
   `analysis/<date>-improve-run<next_run>.candidate.md` (create `analysis/` if
   missing). Lint it in the context it ran in:
   `dispatch-lint.sh <candidate> <subagent|inline> --class improve --kind <kind>`,
   plus `--prev <previous report>` for a re-check. Then
   `redraft.sh <project> <issue> --adopt <candidate> <next_run> pass` on lint
   exit 0 (it prints `bugs=<B>`, plus `register=partial` when the report says that
   the register was not read whole), or `reject` on exit 1. After the adoption
   `register=partial` goes to the partial-read stop (## Halt and ask if), never
   to 7. A first adoption never passes `--adopted`. Lint exit 2 is a stop:
   show stderr; no archive, no re-dispatch, no `[!]`. A reject follows rung 6,
   its nudge naming the rule the lint rejected and, for a missing register line,
   telling the checker to do the register step first, as
   `agents/plan-improver.md` rule 2 says; an inline report is rewritten once
   against that rule, after the same step, and a second reject marks `[!]`. A
   reject, a crash and a failed tier dispatch before its retry record nothing.
   Never rewrite the checker's findings in place.
7. **At once.** A finding that only an AC or scope change can resolve: hold now
   with the at-once question about those findings, and stop. No `record`.
8. **Record**, before any plan edit: B is the lint's `bugs=` less K, the findings
   an at-once answer resolved (its acted-on line's `resolved <K>`; else 0).
   Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-round.sh" "$ISSUE_DIR" improve record --tripped --note "<B> bugs"`
   when B is over ten, else the same with `--clean`. Its exits are spec §5.2's:
   0 recorded, 3 the cap, 4 no change (it wins over the cap); 0, 3 and 4
   continue; any other exit prints stderr and stops, and is never a hold.
9. **Triage**: tag each finding `[merge]`, `[defer]` or `[dismiss]` (the main
   session's judgment, not the checker's) and append the section to `imPlan.md`
   citing the report: `## Improvements` for run 1 when the plan has none,
   else `## Improvements (round <run>)` (a revised plan that already has a
   bare `## Improvements` included):

   ```markdown
   ## Improvements (round 2)

   (triaged from analysis/2026-05-19-improve-run2.md — context: subagent)

   ### Bugs
   - [merge] Task 2: the bound must be sizeof(dst) - 1, nul-terminated.
   ```

   with `### Unintended side effects` and `### Ambiguities` after it the same way.

   Then log the counts:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" improve "Improvements appended (run <run>); B bugs, S side-effects, A ambiguities; note: $NOTE"
   ```

10. **Route.**
    - Clean: the Completion handoff.
    - Tripped, exit 0, every finding local: `redraft.sh <project> <issue> --save`
      (a byte-exact copy of the plan run `<run>` saw), rewrite the affected
      Tasks, re-tag each applied `[merge]` entry `[merged]`, and go to 3.
    - Tripped, exit 0, a finding overturns the approach (the checker's
      return-to-draft hint is evidence; the judgement is yours):
      `redraft.sh <project> <issue>`, then the re-draft handoff.
    - Exit 3 or 4: `redraft.sh <project> <issue> --save` unless a saved copy of run `<run>` is already on disk
      (a resumed hold: once the Tasks differ, a second `--save` refuses with
      `saved-differs`), rewrite the Tasks for the local findings unless they
      already differ from that copy (never re-draft here), re-tag each applied
      `[merge]` entry `[merged]`, write the question's "Still open", then hold
      with the cap question and stop.

    Every `redraft.sh` call: exit 0 continues; 2 (any refusal id),
    `operator-question`, 1 and a guard code print stderr and stop.

## Questions

Hold with `hold.sh <project> <issue> --step improve` as the reference says.

**The cap and no-change question** (ids fixed; `(recommended)` goes on `a`
when every open finding is local, on `b` when one overturns the approach). The
lead is `The fixes for the previous round made no change.` after exit 4 and
`Improve has used its allowed rounds.` after exit 3. "Bugs per run" comes from
each run's report through the lint's `bugs=`, with `--adopted`, not from round-line notes;
"Still open" lists the bugs the hold-time rewrite did not address. `## Evidence`
lists every run's report, one path per line, run 1 to run `<R>`, each under its
own date (the F8 glob `analysis/*-improve-run<run>.md` finds it).

    ## Question

    <lead> Improve run <R> still has <B> bugs. Grant more rounds, re-draft, prune with the rest deferred, or abort?

    ## Impediment

    Bugs per run: <B1>, <B2>, <B3>. Fixes applied: <the Tasks rewritten>. Still open: <the bugs>.

    ## Options

    - `a` (recommended) [grant: improve +3] Grant three more rounds: improve re-checks the fixed plan.
    - `b` [grant: improve +3] Re-draft, with three more rounds.
    - `c` Continue to prune with the open findings deferred.
    - `d` Abort improve.

    ## Evidence

    analysis/<date>-improve-run1.md
    …
    analysis/<date>-improve-run<R>.md

**The at-once question** (no grant tags; a text answer is followed as written):

    ## Question

    Improve run <R> found <K> bugs that only an AC or scope change can resolve. Apply the stated change?

    ## Impediment

    <the findings, and the AC or scope change each needs>

    ## Options

    - `a` (recommended) Apply the stated AC or scope change and continue.
    - `b` Abort improve.

    ## Evidence

    analysis/<date>-improve-run<R>.md

## Answers

Each answer's first action; the acted-on entry
(`skills/next/references/operator-questions.md`, "Reading the answer") is
logged after the action succeeds, so a repeated start redoes nothing:

- `a`: nothing to do (the answer wrote the grant); continue at 3.
- `b`: `redraft.sh <project> <issue>`; on exit 0 log the entry, then the
  re-draft handoff. Any other exit stops with no entry.
- `c`: in the latest triage section re-tag the "Still open" `[merge]` entries
  `[defer]`, log `deferred <K> open findings to prune (question <NN>): <heading>`,
  log the entry, then the clean handoff (on a tier with no prune after improve,
  say "continue to the next step").
- `d`: `checklist-stuck.sh --name improve "$ISSUE_DIR" "operator aborted at improve run <R>"`,
  log the entry, stop. A start that finds improve `[!]` with that STUCK and no
  entry logs the entry and stops, with no second `checklist-stuck.sh`.
- An at-once answer (an adopted report of `next_run` is on disk): `a` logs the
  entry ending `resolved <K>`, K the held findings the answer resolves, lints
  the adopted report again as in 6 with `--adopted` for 8's `bugs=`, and
  continues at 8, recording before the answer's plan edits; `b` is `d`.
- A text answer is followed as written and grants nothing.

You never grant yourself rounds, never write a `grant:` or `round:` line,
and never record an option the operator did not choose.

## Dispatch contract

The shared checking-class dispatch procedure — tier resolution and the rc
exit-code table, the fresh-context path-packaging rule, the artifact-header
model enumeration, the degraded-harness fallback, and the dispatch-lint
retry-then-stuck protocol — is single-sourced in
`docs/checking-dispatch-contract.md` (#528). Read that file and follow it
verbatim, substituting this step's per-step deltas:

- **`<INTRO>`** — Fresh context is what makes the check real; the model override
  is conditional. The `core-improve` skill invoked below is a fork prompt bound
  to the agent — invoking it IS the fresh-context dispatch.
- **`<STEP>`** (canonical step number) — `5`; the main session resolves the
  tier per rung 1 with `bash "${CLAUDE_PLUGIN_ROOT}/scripts/step-model.sh" <project> 5 "$ISSUE_DIR"`.
- **`<AGENT>`** (bound agent) — `plan-improver`: rc 0 dispatches the Agent tool
  with `subagent_type: devagent:plan-improver`; rc 3 dispatches the Agent tool
  with an explicit `model: opus` (the wrapper-carried step default) and stamps
  `agent-default (plan-improver)`.
- **`<SKILL>`** (rc-2 fork-prompt skill) — `core-improve`.
- **`<INPUTS>`** (rung-3 path packaging) — the absolute paths of `issue.md` and
  `imPlan.md` (including its `## Scope evaluation` AND its `## Load-bearing unknowns`
  section), `checklist.md` (the spike tripwire GATES on the spike row's glyph, so the checker
  must be able to read it — #536 redmr), plus `spike.md` when it exists (#536). The unknowns + spike verdicts are
  packaged EXPLICITLY because the step-5 checklist carries a tripwire over them, and a
  checklist item the checker never RECEIVES is a dead tripwire (#286). A re-check adds the previous run's report and its saved plan (step 5), as paths.
- **`<TEMPLATE-RES>`** (rung-3 self-resolution) — the checker resolves the
  pothole register itself (#286: self-resolution is what makes the tripwire
  un-droppable): it starts `devagent:pothole-matcher` and judges the entries
  that come back (#1358), or, when it can start no agent, reads all of it. It
  writes the register line (`agents/plan-improver.md` rule 2); so does an
  inline run.
- **`<CLASS>`** (rung-6 dispatch-lint class) — `--class improve --kind <kind>`
  (and `--prev` for a re-check; `--adopted` only for a report adopted earlier), in the context the report ran in: improve's
  inline reports are linted too (step 6).
- **`<REJECT-SLUG>`** (rung-6 rejected-artifact slug) — `improve`.

## Halt and ask if

- Plan lacks `## Scope evaluation` (run scope first).
- The checker reports a halt condition (unlocatable source, or, in a resumed
  report with no register line, a register that could not be resolved) —
  resolve it with the operator, then re-dispatch or run inline.
- Stop: the lint printed `register=partial` for a report just adopted (step 6)
  or resumed (step 4): the pothole register was not read whole, or the matcher
  failed twice. Do this before
  7 and 8: record nothing, triage nothing, mark nothing yourself, and never
  follow `CHAIN:`. First run `redraft.sh <project> <issue> --retire improve`, so that
  the next start dispatches a new first run and never a re-check. Then print
  the report's reason and the path that call printed, run this line (no
  backtick, `$`, `"` or `\` in the reason), and stop:

      bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-stuck.sh" --unattended-only --name improve "$ISSUE_DIR" "the pothole register was not read whole (<reason>): clear the cause, see <retired path>; then /devagent:unstuck <project>"

  When `--retire` exits non-zero, run that line with this reason and stop:
  `the pothole register was not read whole (<reason>), and its report could not
  be retired (<stderr>): clear both causes; then /devagent:unstuck <project>`.
  The report stays adopted and the next start halts here again. A trust or
  quarantine code, or `operator-question`, is only relayed.

## Skipping policy

Never auto-skip. If the plan is trivially mechanical (e.g., a single typo
fix), surface the skip request rather than silently advancing:
"No improvements found; mark step `[-]` skipped?"

## Completion handoff

By how the loop ended:

- **Clean:** (and answer `c`) **mark this step done** — `next.sh` keys off the
  checklist mark (not the log), so without it an `--auto`/`--through` chain
  re-dispatches this same step forever:

  ```bash
  bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" improve x
  ```

  This step marks itself BY NAME, not by number — the row's number differs
  between a pre-#558 checklist and a current one, and the name does not.
  Use `-` instead of `x` if the step was skipped.
- **Re-draft** (route or answer `b`, `redraft.sh` exit 0): no mark; draft is the
  first pending row. Under a chain follow `CHAIN:`; otherwise ask to continue
  to `/devagent:draft`.
- **Holds, abort and the partial-read stop**: no mark, stop, never follow `CHAIN:`.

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
