# Fix-and-recheck rounds: review and redmr

This page is the one home of the loop that review (step 15) and redmr (step 16)
run when their checker reports a tripping finding (#930). `commands/review.md`
and `commands/redmr.md` point here and name their deltas; neither copies the
loop. The counter, its `round:` and `grant:` lines, the run kinds and the exits
of `record` are spec §5.2's ("Round entries"); holds, answers and grants follow
`skills/next/references/operator-questions.md`. This page repeats neither.

The session fixes each tripping finding on the issue branch, commits, re-stamps
the evidence, and has a fresh checker **re-check** the fixes. It asks the
operator only at the cap (three tripped runs, plus grants), after a round that
changed nothing, or at once for a finding the session may not decide.

<!-- Editor note (#930): tests/review-rounds-docs.bats checks every scripts call
     on this page against its script's usage (flags and arity), and validates
     each question block with question_validate. Edit them together. -->

## Names

- `<step>` is `review` or `redmr`; `<Step>` is `Review` or `Redmr`.
- The adopted report of run n is `analysis/<date>-<step>-run<n>.md`. Its staging
  copy is `analysis/<date>-<step>-run<next_run>.candidate.md`. A legacy
  `-<step>-r<N>.md` or unsuffixed `-<step>.md` report is never one of the
  loop's runs; preship and lessons-learned still read them.
- `<run>` is `status`'s `run`, the last recorded run, until R8; from R8 on it is
  the `run=` that `record` printed.
- `<tree>` is the `tree=` value that
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --tree` prints:
  the issue's recorded worktree, else the project's `source_dir`. It is the
  `--repo` of every `record`, so a fix committed in a worktree moves the subject.
- A **tripping finding** is one `<TRIPS>` counts.
- An **acted-on entry** is one of the step's own questions. An entry whose
  record's `## Evidence` is a single `posts/<NN>-<kind>.md` path is a held
  post's (`post.sh` writes it), and R4, R5, R7 and R8 pass it over.
- The **subject file** `analysis/<step>.run<n>.subject` holds the round subject
  (spec §5.2) of `<tree>` when run n's checker was dispatched (#1315).
- The **held check** asks whether the tree has moved since:
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --held <step>`.
  On `held=same` go on. On `held=none` go on too: the report was adopted before
  #1315 and has no subject file (this case may be dropped once no issue held
  across the upgrade remains). On `held=retired` the script has logged the
  **retire entry** and moved the report, and the step's question about it, to
  `analysis/rejected/`: record nothing, apply no answer about that report, and
  go to R3 for a fresh run (in a wave, `mode` or `next` then names its kind).
  Any other exit prints stderr and stops. A retired run is not a round, so the
  cap does not count it: a tree that keeps moving gets a fresh run each time.

## The deltas

Each step names these; the loop below uses them.

| Delta | What the step names |
|---|---|
| `<STEP>` | its step name |
| `<TRIPS>` | the count that trips a run |
| `<NOTE-FORM>` | the `--note` of its round line |
| `<USUAL-LINE>` | its usual log line, wording unchanged |
| `<DISPATCH>` | how it dispatches a full run and a re-check |
| `<FIX-ITEMS>` | its commit and re-stamp items |
| `<CLEAN-ITEMS>` | what runs after a clean run, before the Completion handoff |
| `<AT-ONCE>` | its at-once causes beyond the two below |
| `<WAVE>` | how it enters and shares the loop in a wave (## The wave) |

## The loop

**R1 Current step.** `<step>` must be the active revision block's first row not
marked `[x]` or `[-]`. If it is not, halt before any dispatch and say which row
is.

**R2 Answer first.**
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/post.sh" <project> <issue> --resume`, for
a comment this step has held; first write again each post it reports
`closed superseded`. Then exit 0 goes on, any other as
`skills/next/references/tracker-posts.md` says. Then
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> <step> --blocking`.
Exit 1 or 2: print stderr and stop. Given a line, run R3's `status` first, then
act on the answer (## Answers). Which question it answers is read from its
record (`Step:` and the question's cause), never from the files on disk: an
abort that retired its report is still that question's abort.

**R3 Status.** `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-round.sh" "$ISSUE_DIR" <step> status`
prints `run`, `rounds`, `allowance`, `next_run`, `kind` and, before a re-check,
`prev_head`. Non-zero: print stderr and stop.

**R4 Resume from disk**, the first case that applies. When the last recorded
run has no `<USUAL-LINE>` after its round line, write that line first. A red
final run (redmr item 7b) has no report and owes none: its red line comes
before its round line.

1. The adopted report of `next_run` exists: it was adopted and never recorded
   (an at-once hold still open or answered to go on, or an interrupted run).
   First the held check,
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --held <step>`.
   Unless it retired the report, no dispatch: lint it as in R6, then go to R7.
   An abort retires that report
   (## Answers), so the start after the rework dispatches the kind `status`
   names: a full run when no run of the step is recorded, else a re-check of
   the last recorded run, whose fix range holds the whole rework.
2. `kind` is `recheck`, and the last round line ends `; unchanged` with no
   acted-on entry after it, or `rounds` is not below `allowance`: never
   dispatch. Finish R9, then hold (R10's exit-3 or exit-4 route). A red final
   run's `; unchanged` that redmr item 7b handles as exit 0 is not this case:
   go to 3.
3. `kind` is `recheck` otherwise: check each tripping finding of run `<run>`'s
   report against `<prev_head>..HEAD` and the working tree, and fix and commit
   what is still missing (R9), once. Then R5, even when nothing was left to
   commit (`record` then returns 4). R5's ancestry rule applies to `<prev_head>`.

**R5 Dispatch** the kind `status` named, by `<DISPATCH>`. First run
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --ancestor <prev_head>`
for a re-check. Exit 1 means git cannot read `<prev_head>` in `<tree>` (a
pruned object, or a run recorded in another clone): go on as on `ancestor=no`,
and the prompt says why. Exit 2 prints stderr and stops. A re-check prompt adds, as paths
and a range, with no findings pasted:

- the previous report: the newest adopted report of a run at or below `<run>`;
- the fix range `<prev_head>..HEAD`, and the merge commits in it, each judged by
  its diff against its first parent (what came in from the base is not the fix);
- the line `mode: recheck`;
- every answered at-once record `questions/<NN>-<step>.md` about a recorded
  report since the last full run: one whose acted-on entry R7 read for that
  report. A record whose acted-on entry is followed by an abort's or a retire
  entry before the step's next round line is never handed over, to this re-check
  or a later one.

On `ancestor=no` (a rebase or reset moved the base) the range is
`<baseline_sha>..HEAD`, the ledger is still owed, and the prompt says why.

Last, for a full run and for a re-check, and just before the checker starts
(an inline one too), keep the subject of the tree it will read:
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --dispatching <step>`.
Non-zero: print stderr and stop, with no dispatch.

**R6 Adopt.** Write the body verbatim to
`analysis/<date>-<step>-run<next_run>.candidate.md` under the two header lines,
and lint it in the context it ran in, dispatched or inline:
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/dispatch-lint.sh" <candidate> <subagent|inline> --class <step> --kind <kind>`,
plus `--prev <previous report>` for a re-check.

- Exit 0: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --adopt <candidate> <next_run> pass`,
  then the held check, since a commit may have landed while the checker ran:
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --held <step>`.
- Exit 1: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --adopt <candidate> <next_run> reject`,
  then `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --dispatching <step>`
  again, then one re-dispatch whose nudge names the rule the lint printed (an
  inline
  report is rewritten once against that rule). A second reject marks the step
  `[!]` with the reason.
- Exit 2: stop and show stderr. No archive, no re-dispatch, no `[!]`.

A reject, its re-dispatch, a crashed attempt and a dispatch that failed before
rung 5's retry are not runs (spec §5.2): they record nothing. Never rewrite
the checker's findings in place. `redraft.sh` exit 0 continues (after the held
check, as its answer says); any other exit prints stderr and stops.

**R7 At once**, before any `record`. Hold now, one question per finding, on the
first cause that applies:

1. a finding that only a change to the acceptance criteria or the scope can
   resolve;
2. a finding that overturns the approach of the implementation;
3. `<AT-ONCE>`.

Causes 1 and 2 apply to every finding the step would fix: a tripping finding,
and a redmr MAJOR. A review Important, or a redmr MINOR or INFO, finding of
that kind is tagged and named in `<USUAL-LINE>`'s note, and never holds. Skip a
finding an acted-on entry already names. After each answer R7 runs again.
The acted-on entries R7 and R8 read are those after the step's last round line
and after its last abort's entry or its last retire entry, whichever is later:
those answers were about a report that was retired, and never apply to the fresh
run. When the fresh run raises the same finding, ask it again.

**R8 Record**, before any fix, so the round line's head is a commit whose tree
the checker read. For a run with a report the held check makes sure of that, not
`record`: `record` does not read the subject file, so a step that skips the held
check records the moved head with no error. B (and M, for redmr) are the lint's
counts, less the findings
at-once answers resolved, plus the ones they classed: the totals of the
acted-on entries R7 reads.
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-round.sh" "$ISSUE_DIR" <step> record --tripped --repo <tree> --note "<NOTE-FORM>"`
when `<TRIPS>` is above zero, else the same with `--clean`. Its exits are spec
§5.2's: 0 recorded, 3 the cap, 4 no change. Exits 0, 3 and 4 continue; any
other exit prints stderr and stops, and is never a hold. Then write
`<USUAL-LINE>` with the recorded numbers.

**R9 Fix** every tripping finding, and what the step fixes today, then
`<FIX-ITEMS>`: a new signed-off commit, then the re-stamp. Under `final-head`
the re-stamp stays deferred as the step's item says, also before a hold. A
finding about the MR body is fixed in `mr.md`: no commit, and the subject does
not move, so a next run that still trips makes `record` return 4.

**R10 Route.**

- Clean: fix what the step fixes today (its findings that did not trip) as R9
  does, with `<FIX-ITEMS>` when that made a commit; then `<CLEAN-ITEMS>`, then
  the Completion handoff.
- Tripped, exit 0: R9, then R3.
- Exit 3 or 4: R9, then hold with the cap question, and stop.

## The questions

Hold with
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> <issue> --step <step> --reason "<one line>" --question-file <path>`,
as `operator-questions.md` says, and stop after the hold.

**The cap question.** The lead is `The fixes for the previous round made no change.`
after exit 4, and `<Step> has used its allowed rounds.` after exit 3. After a
red final suite run (redmr) the lead is `The final suite run is red at <sha7>.`,
whatever the exit. The per-run counts are the notes of the `round:` lines, not
from the report files. `## Evidence` lists every run's report, one path per
line, run 1 to run <R>, each under its own date; a red final run is listed by
its suite-count artifact's path.

    ## Question

    <lead> <Step> run <R> still found blocking findings. Grant three more rounds, override and advance, or abort?

    ## Impediment

    Per run, from the round lines: run 1: <note>; run <R>: <note>.
    Fixes: <sha7 subject>, one per line, and each mr.md edit; or none.
    Open findings: one line each.

    ## Options

    - `a` (recommended) [grant: <step> +3] Grant three more rounds: the checker re-checks the fixed HEAD.
    - `b` Override: log the open findings, mark <step> done and advance. Preship still checks the reports.
    - `c` Abort <step>.

    ## Evidence

    analysis/<date>-<step>-run1.md
    analysis/<date>-<step>-run<R>.md

**The wave's cap question.** At W3's `hold cap` no run tripped: the last
committed pass is what no checker has read. Its lead names the passes, and
option `b` says what an override gives up. `<n>` is the count of committed
passes since the last reset, and `<a>..<b>` the newest one's fix range. Its
answers are the cap question's (## Answers).

    ## Question

    The joint passes have committed <n> times; the last pass <a>..<b> has had no re-check. Grant three more rounds, override and advance, or abort?

    ## Impediment

    Per pass, from the wave lines: the fix range of each committed pass, one per line.
    Open findings: one line each, or none.

    ## Options

    - `a` (recommended) [grant: redmr +3] Grant three more rounds: redmr re-checks <a>..<b>.
    - `b` Override: advance with the last pass's commit never re-checked, and mark redmr done. Preship still checks the reports.
    - `c` Abort redmr.

    ## Evidence

    analysis/<date>-redmr-run1.md
    analysis/<date>-redmr-run<R>.md

The at-once questions carry no grant tag, and each names one finding: its
heading, or its P or N id.

**At once: AC or scope.** The question states the exact change; option `a`
approves that text.

    ## Question

    <Step> run <R> found a finding that only this change to the acceptance criteria or the scope can resolve: <the exact change>. Apply it?

    ## Impediment

    <the finding, and why no fix within the criteria resolves it>

    ## Options

    - `a` (recommended) Apply the stated change and continue.
    - `b` Abort <step>.

    ## Evidence

    analysis/<date>-<step>-run<R>.md

**At once: approach.**

    ## Question

    <Step> run <R> found a finding that overturns the approach of the implementation: <the finding>. Keep the approach, or abort so the plan is revised first?

    ## Impediment

    <the finding, and the approach it overturns>

    ## Options

    - `a` Keep the approach: the finding does not count, and <step> continues.
    - `b` (recommended) Abort <step>; the plan is revised first.

    ## Evidence

    analysis/<date>-<step>-run<R>.md

**At once: unclassified (redmr).** One question per `[UNCLASSIFIED]` finding.
BLOCKING is recommended because it is the class that gets a fix and a re-check.

    ## Question

    <Step> run <R> carries a finding the checker could not classify: <heading>. Class it BLOCKING, MAJOR or MINOR?

    ## Impediment

    <the finding>. BLOCKING is recommended: it is the class that gets a fix and a re-check.

    ## Options

    - `a` (recommended) BLOCKING.
    - `b` MAJOR.
    - `c` MINOR.
    - `d` Abort <step>.

    ## Evidence

    analysis/<date>-<step>-run<R>.md

## Answers

Each answer's action runs first; then log the acted-on entry
(`operator-questions.md`, "Reading the answer"), so a repeated start redoes
nothing. The three at-once answers (AC or scope `a`, approach `a`,
unclassified `a` to `c`) are the exception: log their entry first, then run the
held check, then R7, then R8, since R7 skips the findings an entry names and R8
takes its totals from those entries. The check is
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --held <step>`.
On `held=retired` nothing more of the answer is applied: go to R3, and an AC or
scope change it approved is not written to `mr.md` or `imPlan.md`. A question
still open when its report is retired goes with it, and its number is not used
again, so a later answer to it is refused. Read the option letter by the question it answers: the record's
`Step:` and its cause.

- Cap `a`: nothing to do, since the answer wrote the grant; go to R3.
- Cap `b`: for redmr, run item 7b's measurement and stamp first, recording no
  round from it. When 7b is red, do not mark the step: write 7b's red line,
  record the run as a red final run (redmr's deltas), and the loop goes on.
  Otherwise write `<USUAL-LINE>` with
  `note: overridden by operator answer <NN>: <open findings>`, mark the step
  `[x]` and go to the Completion handoff.
- Cap `c`, and every abort: first retire the report the hold left adopted and
  unrecorded,
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --retire <step>`
  (it prints each report it moved to `analysis/rejected/`, and nothing after a
  cap, where the run is recorded), then
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-stuck.sh" --name <step> "$ISSUE_DIR" "operator aborted at <step> run <R>"`,
  then stop. Without the retire, a rework that left the tree as it was (a change
  of the plan only) would leave the old report standing as `next_run`'s (R4.1).
- AC or scope `a`: the held check, then R7, then R8 on the held report, with no
  dispatch; after
  `record`, write the stated change into `mr.md`'s Summary ("operator-approved
  change to the acceptance criteria, answer <NN>") and into `imPlan.md`. You
  never edit issue.md or the tracker; they stay the operator's.
- Approach `a`: the finding does not count. The entry, the held check, then R7,
  then R8 on the held report.
- Unclassified `a`, `b` or `c`: the finding takes that class. The entry, the
  held check, then R7, then R8 on the held report, with no second dispatch.
- A text answer (`(none)`): log the acted-on entry with `text`, then hold
  again with a question that quotes the text. It grants nothing and overrides
  nothing.

The acted-on entry names the finding and ends with the totals after the answer:
`resolved B=<b>` or `classed B=<b>` for review; `resolved B=<b> M=<m>` or
`classed B=<b> M=<m>` for redmr. Every redmr acted-on entry, cap and text answers included, ends `; <B> blocking open`, B the BLOCKING findings still open
after the answer, so `failed_redteam`, which reads the last `redmr:` entry
that carries a count, reads the open count. Entries without one, such as
hold.sh's hold line, do not hide it.
Apart from that suffix no entry spells a count before the word blocking. An
override's usual line keeps B, so `failed_redteam` reads True for an issue
advanced over open BLOCKING findings.

You never grant yourself rounds, never write a `round:` or `grant:` line, and
never record an option the operator did not choose.

## The wave

Since #669, review (step 15) and redmr (step 16) read one head before either
report is triaged, and one joint fix pass fixes both, with one commit, one
suite run and one stamp. R1 to R10 still run for each report; the wave
changes only how the two steps enter and share them. `scripts/review-wave.sh`
is the only writer and reader of the `wave:` Log lines, and each answer below
is one of its printed lines. A checklist with no redmr row, or one marked
`[x]` or `[-]`, runs R1 to R10 as written (`mode: alone`), and so does a step
16 whose review finished before this section existed (`next: alone`).

In a wave, every route out of R8 goes to W1's routing for review, or back to
W3 for redmr, whatever led there: R4.1's resume, an at-once answer, or redmr
item 7b's red final run. R10's routes apply as written only under
`mode: alone` or `next: alone`.

A retire (#1315) never reaches R8. It goes to R3, then to W1's `mode` or W3's
`next`, whose answer replaces the kind `status` names. For redmr that can be
`reopen review (HEAD moved after review run <r>)`: review reads the moved tree
before redmr does.

**W1 Mode (review).** After R4.1 and R4.2,
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/review-wave.sh" <project> <Issue-N> mode`.
`mode: alone`: R4.3 as written, and on. `mode: wave`: R4.3 checks and does not
fix; then R5 to R8. At R8's exit 3 or 4, run R9 (fix, commit, re-stamp) and
then the cap hold (R10), as for a step alone, so an override advances over
fixed code. Otherwise go to W2: the findings wait for the joint pass.
`mode: wave, run <r> waits`: run `<r>` is already recorded at HEAD; no
dispatch; go to W2.

**W2 Wait (review).**
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/review-wave.sh" <project> <Issue-N> wait`,
then mark review `[x]` and take the Completion handoff. Review makes no commit,
suite run or stamp here, and runs none of its fix items. `next.sh --through review` stops
here by design, with review's findings open until redmr's joint pass.

**W3 Next (redmr).** After R4.1 and R4.2,
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/review-wave.sh" <project> <Issue-N> next`
replaces R3's kind and `prev_head`, and R4.3. Its answers:

- `alone`: R3 and R4.3 as written, and on.
- `dispatch full` or `dispatch recheck <prev_head>`: R5 to R8 with that kind
  and range (R5's ancestry rule applies), then W3 again. A red final run
  (redmr item 7b) is recorded as a run too.
- `triage review run <r|none>, redmr run <m|none>`: W4.
- `reopen review (<reason>)`:
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/review-wave.sh" <project> <Issue-N> reopen`.
  It marks review pending and logs why. Redmr is not marked; take the
  Completion handoff, whose `CHAIN:` goes to review, which re-checks its own
  report by R3 to R8 and waits again (W2).
- `done`: `<CLEAN-ITEMS>`, then the claims check of W4, then mark the step.
- `hold cap`: the committed passes have used redmr's allowance. Hold with
  the wave's cap question (## The questions), and stop. A grant raises the
  allowance.

**W4 The joint pass (redmr).** Read the reports `triage` named together, and
look for a shared cause first: one fix may close findings of both. After a red
final run (item 7b) the suite-count artifact is the findings. Fix every
tripping finding of each report, and what each step fixes today; a finding
about the MR body is fixed in `mr.md`; a deferral is named by its finding's
title. Make one signed-off commit for the whole pass (a merge-forward stays
its own commit). Correct `mr.md`: every claim the commit changed. Then
`<FIX-ITEMS>`' re-stamp once: redmr item 7a, or deferred as review item 6b
says under final-head. Then
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/claims-check.sh" <project> <Issue-N>`,
after the stamp under every-commit and after 7b under final-head. On exit 3,
correct in `mr.md` each MISMATCH the pass caused; on exit 1, show its stderr
and go on; on exit 2, 9, 10 or 11, stop. Then
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/review-wave.sh" <project> <Issue-N> pass`.
Then, when R8 exited 3 or 4 for the run triaged, the cap hold (R10); else W3.

**The forced re-check (operator, 2026-12-17).** In a wave redmr no longer
reads review's fixes, and R10's clean route fixes what nothing re-reads. So
every committed pass gets a fresh redmr re-check of its fix range, even when
neither report tripped: `next` answers `dispatch recheck <redmr's head>`
after a pass whose fixes are not `none`. Redmr runs it (it reads the head
after both reports' fixes), and review's own rounds after a pass run by
re-opening step 15, as improve's re-draft re-opens step 2. The same re-check is owed when a checker read code redmr
never read, such as R9's commit at review's cap hold after a pass that fixed
nothing. Each forced
re-check counts as a round under redmr's allowance: once the committed passes
since the last reset reach it, `next` answers `hold cap`. A round line's head
is the head at `record`; the held check (#1315) makes sure that its tree is the
one the checker was dispatched at.
