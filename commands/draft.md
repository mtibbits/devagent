---
description: Draft an implementation plan for the active issue.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill, Agent, SendMessage
argument-hint: "[project] [issue [--origin|--fork]] [free-form note...]"
---

# /devagent:draft

Drafts `<issue-dir>/imPlan.md` for the active issue — inline via the
upstream `superpowers:writing-plans` skill, or via a dispatched planner
when a step-2 tier is configured (Dispatch contract, #284). Step 2 of the 25-step
devAgent workflow (spec §6.3).

## Argument parsing (spec §6.1)

This command receives positional arguments left-to-right:

1. If the first token matches a `project.<name>` from
   `~/.claude/devagent/config.toml`, consume it as the project.
2. The next token is the issue when it is an issue token (#1098):
   all digits (`42`), or a full issue id (a configured `dir_prefix` plus a rest
   that fits its backend, or the `Issue-N` / `Issue-Fork-N` shape). Decide it
   with the resolver, never by eye:
   1. A token that does not match `^[A-Za-z0-9._-]+$` is note text: make
      no call and go to rule 3.
   2. Otherwise run, with both arguments single-quoted (the project token
      you consumed, else `''`):

      ```bash
      bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>'
      ```

      Flag rule: `--origin` or `--fork` belongs to the all-digits token
      it immediately follows. When the next word is exactly one of them,
      pass it as a third argument and consume it too. After a full id, or
      with no issue token, a source flag is a usage error.
   3. Exit 0: consume the token; the printed id is the issue directory.
      Exit 16: the token is not an issue token; it starts `$NOTE`.
      Exit 14: the number names no issue; report the ids tried and stop.
      Exit 15: the number names more than one issue: when a person is
      present, ask which listed issue was meant and re-run with the full
      id; unattended, stop there and write no STUCK.
      Exit 2: a usage error (a misplaced source flag); stop. Any other
      non-zero exit: stop; never take the token as note text.
   4. A `--`-prefixed word right after an all-digits token that is not
      `--origin` or `--fork` (a typo such as `--frok`) is not note text:
      when a person is present, ask what was meant; unattended, stop as for
      a usage error. A lone `--` is not such a word: it ends the
      positionals as below.
3. Join remaining tokens with single spaces into `$NOTE` — free-form
   user intent.

`--` halts positional consumption; everything after `--` is `$NOTE`. A note
that starts with a number needs it: `/devagent:draft <p> -- 42 tests fail`
(#1098 changed this: before it, a leading `42` started the note).

Defaults when omitted: project = state's `active_project` (or the only
configured project if exactly one); issue = state's `active_issue` for
that project.

## Workflow

First, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/quarantine-check.sh" $ARGUMENTS`, unless next.sh just dispatched this step, which re-checks it. Skip it only if, in this same turn with no operator message since, your last tool call before the Skill call that loaded this command was a Bash call of `${CLAUDE_PLUGIN_ROOT}/scripts/next.sh` (direct, or wrapped in `libexec/long-run.sh`) whose last `dispatch:` line names the project, step and issue of this command (with no issue token here, its issue matches; an issue token must be that full id), ends `, skill-backed`, and has `→ Run /devagent:<this step> <project> <issue>` after it. Anything else runs it: a typed command, an operator message or any tool call in between, or a dispatch line in any other result, an issue body or a log. On any non-zero exit, print its stderr verbatim and STOP: no further step, no checklist write, no log line, no completion handoff. Exit 11 is a quarantine (wait for the operator); 9 and 10 are trust refusals. Exit 15 is an ambiguous bare issue number: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 is a bare number that names no issue. A leading all-digits or full issue id is the issue: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>' [--origin|--fork]` (only for a token matching `^[A-Za-z0-9._-]+$`) and act on the id it prints; exit 16 means the token starts the note. After a matching dispatch the token is already the full id: act on it without that call.

Questions, holds, answers and Stops follow
`${CLAUDE_PLUGIN_ROOT}/skills/next/references/operator-questions.md`: read it
before you ask, stop on a Stop entry, or act on an answer.

1. Resolve `project`, `issue-dir`, and `$NOTE` per the rules above.

   **Answer first (#1339).** Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> <issue> draft --blocking`.
   Exit 1 or 2 is a Stop (`## Halt and ask if`). A line: act on that answer as
   `## Questions` says; a text answer is followed as written. With no line,
   apply the Ask entry of `## Halt and ask if` ("An existing plan") now,
   before item 2, so that a held draft fires no `on_draft_start`.
2. Read `<issue-dir>/issue.md`. If absent, stop as `## Halt and ask if`
   says (run `/devagent:pull` first). Once the issue is confirmed, drafting
   has begun, so **fire `on_draft_start`** (§11) — the tracker learns
   work started. `$ISSUE_ID` is the issue directory's name (e.g. `Issue-42`):
   the id `issue-resolve.sh` printed when an issue was given, else the active
   issue. Pass it to each helper below, so a draft of a named issue never acts
   on the active one (#1098):

   ```bash
   rc=0; bash "${CLAUDE_PLUGIN_ROOT}/scripts/transition-draft-start.sh" "$project" "$ISSUE_ID" || rc=$?
   ```

   Best-effort and gated: the helper fires the backend `transition`
   for `on_draft_start` only when `permissions.transition_issue = true`
   (fail-closed skip-warn otherwise, mirroring sync's `on_merge`, #219),
   and a transition failure warns rather than dies, so drafting proceeds
   regardless of tracker state. **Except exit 9, 10 or 11** (a trust policy
   refused the host or identity, or a trust check could not run, #713; the
   issue is quarantined, #714): stop, do not draft, do not retry, and report
   the refusal verbatim.
   Any other non-zero exit is absorbed and drafting proceeds.

   **Pre-plan inputs — re-derive the issue's named inputs at HEAD (#361).**
   Then run the rederive prober and let its artifact inform the plan:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/rederive.sh" "$project" "$ISSUE_ID"
   ```

   It writes `<issue-dir>/analysis/<date>-rederive.txt`: first whether HEAD
   itself is current — `behind N, ahead M` against `default_baseline` after a
   best-effort, time-limited fetch whose outcome is stamped on the line (#590: Issue-570
   planned three commits behind its base with every file probe ✓). Pre-branch,
   `behind > 0` prints as `✗ … STALE CHECKOUT`; on the recorded issue branch
   (every revision re-runs this step) the same numbers print as an `ℹ` row —
   expected drift, not a premise. Then per named file exists-at-HEAD ✓/✗ (a bare
   basename or path suffix matching exactly one tracked path is ✓ with the
   resolved path shown; several matches print a `~` ambiguous row, which is
   advisory, not a premise), cited-line drift, and commits that landed touching
   those files since the tracker filing date. ADVISORY — but **every ✗ is a
   falsified premise**: a STALE CHECKOUT means every ✓ was checked against the
   wrong tree — run the `merge --ff-only` command the row names on the base
   branch and re-run this prober, or state the delta — and the plan's
   `## Preconditions` MUST dispose of each ✗ row (correct the record + route
   the decision back per the #284 question-return path, or state an explicit
   plan delta). A `? behind-count undetermined` line names why (no
   `default_baseline`, or a ref that does not resolve) — dispose of it too. A
   `.devagent-baseline` marker is acknowledged in the heading by existence only;
   the count is still against `default_baseline`. A "0 named inputs found" line
   means derive inputs by hand. (This `## Pre-plan inputs` block is the shared home
   for premise-freshness checks; #286's pothole register appends here.)
   When the issue carries a CI-deferred Git Bash criterion (#1097: a required
   check is green at the merged head), the plan names the tagged test file and the
   test, so the preship verifier's rule 1a can find them when `issue.md` does not.

   **Declare the plan's bets — `## Load-bearing unknowns` (#536).** Fill the plan's
   `## Load-bearing unknowns` section: one entry per assumption the plan's SHAPE depends on,
   each naming (a) the assumption, (b) WHY it is load-bearing — what breaks if it is false —
   and (c) the CHEAPEST probe that would falsify it. Use the `U<N> (Task <M>)` back-reference
   so a later step can tell which task rides which bet. `(none)` is legal and common; declaring
   is cheap either way. On a `spike: required` issue these entries are what step 3 (spike) executes.

   **Research findings — read `research.md` if present (#535).** If the optional
   research step (1) ran, `<issue-dir>/research.md` exists. Read it: the plan's
   `## Preconditions` and design choices CITE its `## Findings` rather than
   re-deriving them, and each `## Open unknowns` entry MUST be disposed of — designed
   around, or carried forward explicitly (never silently dropped).

   **Pothole register — consider known potholes before drafting (#286).**
   Resolve item 4's tier first. When a planner will be dispatched, go straight
   to item 3: the contract's rule 8 gives this to the planner. If the draft
   later falls back to inline, do this first and write the line for your own
   check. Otherwise find the entries that fit through `devagent:pothole-matcher`
   (#1358).

   Do not read the register yourself. Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/pothole-pages.sh" write <project> <Issue-N> --for draft`
   on its own. Start one agent with the Agent tool:
   `subagent_type: devagent:pothole-matcher`, the text after `prompt=` as its
   prompt, no `model`, and `run_in_background: false` when the tool offers it.
   Its reply may arrive later as a notification: until it has arrived, run
   nothing and end your turn. If anything else wakes you first (a notice that it
   stopped, a message that it did not return), that is a failure.

   After the reply run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/pothole-pages.sh" check <run> '<line>'`,
   where `<line>` is the last line of the reply that starts with `matched ` or
   `FAILED `, copied as it stands but for any `'`, or nothing when there is
   none. On exit 0, Read every `read=` file whole, judge those entries, and copy
   the text after `line=` as the register line. If one of them cannot be read
   whole, do not start again: write
   `Pothole register: not read whole: a match file could not be read` instead,
   use no entry from the others, and go on as after a second failure. On any
   other exit, or after such a failure, start again from `write`, once. After a
   second failure write
   `Pothole register: not read whole: the matcher failed twice: <reason>`, with
   the refusal ids or `did not return` as the reason, and use no entry from
   either reply. After a second failure list no matches and finish the plan.
   When `write` itself fails, do not run it again: write the `not read whole`
   form with its message as the reason, list no matches and finish the plan.

   When no agent can be started, because you have no Agent tool or the call says
   that this agent type or nesting is not available, read the whole register
   yourself, as follows, and write the `read whole` form:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/template.sh" --project <project> show potholes
   ```

   Read all of it. Run the command above on its own. When its output is too
   large for a command result, the result shows only a preview and names the
   file that holds the whole output: read that file with the Read tool and
   `allow_large: true`. If that is refused or comes back short, read consecutive
   pages with `offset` and `limit`, each starting at the line after the last
   one, to the final line. Never cut lines short, sample the file, or search it
   instead of reading it. `<N>` is what `grep -c '^- ' <that file>` prints, or,
   when the result showed all of it, the number of its lines that start `- `. If
   you could not read all of it, write the `not read whole` form with the
   reason, head the list of matches `Matches (incomplete):`, and finish the
   plan. The output is the UNION of the register's layers (#611: the plugin seed
   + the shared workflow register + this project's own register, `# layer:`
   markers when more than one is present; a `## ` heading may appear
   once per layer — treat every copy as ONE section).

   The register is a curated list of `[pattern]` lessons keyed by DOMAIN
   TRIGGER, each citing its source (`(Issue-N)`, or `(<project> Issue-N)` in the
   shared layer). Judge which triggers MATCH this issue's change, then emit a
   `## Potholes considered` section in the plan (the `imPlan_template` carries
   the skeleton) listing: (a) each MATCHING trigger, one line: trigger → the
   mitigation the plan adopts → the task that carries it, and (b) after a whole
   read of your own, the triggers reviewed and deemed N/A as ONE line of their
   source ids. After a match list no N/A ids: the register line stands for them.
   Do not restate register entries (Issue-660's section ran 22 KB). The section
   starts with one line, at the start of its line, in one of three forms
   (#1355):
   `Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>`,
   `Pothole register: read whole, <N> entries` or
   `Pothole register: not read whole: <reason>`. The improve step's own check is
   the backstop.
   ADVISORY to the plan — enforcement is the improve-step tripwire
   (core-improve): a trigger that matches but is absent from, or wrongly N/A in,
   `## Potholes considered` is a finding. Cost: one matcher run, its entries + a
   short section.
3. **Check for pending review comments (Phase 6 revision flow).**
   Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`
   (`<Issue-N>` is `$ISSUE_ID`). A non-zero exit is a Stop (`## Halt and ask
   if`): with no answer, comments may be pending. When its
   `pending_comments_file=` line is not empty and the file exists, read it and include its content as additional user-intent
   context alongside `$NOTE`, framed as "Reviewer feedback from the
   previous revision that the new plan must address:". Likewise, while
   a `redraft:` Log entry follows improve's last `round:` entry (improve's
   re-draft, in every draft round, not only the first), read the report of
   the run that `redraft:` line names,
   `analysis/<date>-improve-run<R>.md`, framed as "Improve findings the new
   plan must resolve:", inline or dispatched.
4. **Resolve the step-2 tier first** (see the conditionally-loaded
   Dispatch contract stub below — READ the referenced contract file
   when either load condition holds): a non-empty tier — or an explicit
   operator instruction — means DISPATCH a planner (the
   `devagent:plan-drafter` agent) per that contract instead of drafting inline.
   Otherwise invoke the `superpowers:writing-plans` skill. Pass `$NOTE` (plus
   the pending-comments block if any) as additional user-intent
   context describing what the operator wants emphasised in the plan.

   **Plan budget — pass this to the planner, inline or dispatched.** It
   overrides writing-plans' complete-code rule. Scope, improve, prune,
   tighten, implement, document, the MR draft, redmr and preship each re-read the
   plan, and Issue-660's ran 160 KB (100 KB of it task code) for a
   1,379-line diff. A task names its exact files, the interfaces it adds or
   changes, each test by name with the assertion it makes, its ordering and
   its invariants. It carries code only where the exact text IS the decision:
   a regex, a message string, an output format, a flag grammar. The
   implementer writes the bodies once, at step 9. Target ≤ 40 KB; a plan
   that needs more is usually two issues. next.sh warns at scope when the
   plan is over.

   **Suite schedule (#1265).** Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/suite-schedule.sh" <project> <Issue-N>`
   for this issue. On a non-zero exit, print its stderr and STOP. When its stderr
   is not empty (an ignored opt-in), log it verbatim with
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" draft "<stderr line>"`.
   When it prints `final-head`, add this exact sentence to the Plan budget you pass:
   `suite_schedule is final-head: name each task's targeted tests, schedule no whole-suite run before step 14, and meet any pothole entry's whole-suite request with draftmr's and redmr's final runs.`
   Affected tests are defined in `docs/affected-tests.md`. A dispatched planner gets this block too:
   draft-dispatch contract rule 2 carries "the draft command's Plan budget".

   **Fallback (superpowers absent):** if that Skill invocation errors
   (`Unknown skill: superpowers:writing-plans` — the measured absence
   symptom, #541), draft the plan yourself directly against the resolved
   `imPlan_template.md`'s section contract (§12 registry: project paths →
   devdoc → plugin default — the same resolution every other consumer of
   that template uses): every template
   section present, tasks bite-sized with exact files and runnable test
   commands, code only per the Plan budget above,
   tests-before-implementation ordering; write
   the plan to `<issue-dir>/imPlan.md` (item 5's save-path rule applies
   to this fallback too). Then print the nudge line verbatim and
   continue — never stall on the missing plugin:
   `recommended: claude plugin install superpowers@claude-plugins-official`
5. The skill writes the plan to `<issue-dir>/imPlan.md` (NOT to
   `docs/plans/`, despite the wrapped skill's default).
   Override its save path explicitly when invoking it.
6. **Write issue-classification marker files.** After saving `imPlan.md`,
   write two files into `<issue-dir>` that `branch.sh` (step 8) and
   `commit.sh` (step 12) consume:

   a. Read `~/.claude/devagent/config.toml` with the Read tool and
      extract the `branch_prefix_map` keys from the active project's
      section — e.g. `bug`, `feature`, `docs`, `perf`, `chore`.
      These are the only legal values.
   b. Based on the issue body and the plan just written, select the
      single best-matching type key. If genuinely ambiguous, prefer
      `feature` for new capabilities, `bug` for defect fixes, `perf`
      for performance work, `chore` for maintenance.
   c. Extract a short descriptive title (3–6 words) from the issue —
      typically the H1 with boilerplate stripped.
   d. Write the files:

      ```bash
      printf '%s' "<type>" > "<issue-dir>/.devagent-type"
      printf '%s' "<title>" > "<issue-dir>/.devagent-title"
      ```

   If `.devagent-type` or `.devagent-title` already exist (e.g. on a
   revision re-draft), overwrite them — the classification from the
   current draft supersedes any prior value.

   These files are consumed by `scripts/branch.sh` to compute the
   branch name (`<prefix>/<num>-<slugified-title>`) and by
   `scripts/commit.sh` for the commit-message prefix. The type
   **must** be a key present in `branch_prefix_map` or `branch.sh`
   will die at runtime.
7. Clear the issue's pending comments after the plan is written:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --clear-comments`,
   so subsequent steps in the same revision don't re-surface
   the comments. (The original `revisions/r<N>/comments.md` file is
   left in place — it's the durable record.) A non-zero exit is a Stop
   (`## Halt and ask if`).
8. On completion, append a log entry:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-log.sh" "$ISSUE_DIR" draft "imPlan.md written ($N steps); note: $NOTE"
   ```

   Where `$N` is the number of top-level tasks in the plan.

## Dispatch contract (#284) — loaded conditionally

The full #284 dispatch contract (when-to-dispatch, intent packaging to disk, the
ask-don't-guess question-return protocol, the provenance-header grammar, and the
finalization rules) lives in `${CLAUDE_PLUGIN_ROOT}/docs/draft-dispatch-contract.md`.
It is **loaded only when dispatch can fire** — before drafting, READ that file and
follow it verbatim if EITHER condition holds:

1. the step-2 tier resolves — `bash "${CLAUDE_PLUGIN_ROOT}/scripts/step-model.sh"
   <project> 2 "$ISSUE_DIR"` exits **0** (a tier resolved), OR
2. the operator explicitly instructs dispatch ("dispatch the draft") — this fires
   even when nothing resolves (the `model: inherit` provenance case), so the
   trigger is BOTH conditions, not tier-alone.

**Read the exit code; do not resolve with `|| true`** (#561). That idiom mapped
rc 1 (a bad/unreadable per-issue marker) to the same empty string as rc 3
(nothing configured), so a broken marker silently disabled dispatch instead of
stopping. **rc 1 ⇒ STOP** and fix or remove the marker.

**rc 2 (the reserved `inherit`) stays INLINE** — decided and final (#583): it is
not a dispatch trigger (condition 1 above never fires on it; an explicit operator
dispatch instruction, condition 2, still does). The contract file carries the full
rc table and the reasoning.

Otherwise (nothing resolved AND no operator dispatch instruction) drafting is INLINE via
`superpowers:writing-plans` — skip the contract entirely (it is conditionally-dead
on dispatch-disabled projects; #441 moved it out of the common load path).

## Questions

Ask with `hold.sh <project> <issue> --step draft` as the reference says.

**An existing plan**

    ## Question

    imPlan.md already holds a plan. Overwrite it, keep it, or stop?

    ## Impediment

    Draft writes imPlan.md, and the plan there is not a saved re-draft. <its title and task count>
    Note: <the note, when there is one>

    ## Options

    - `overwrite` (recommended) Save it as analysis/<date>-imPlan-replaced.md, then draft a new plan.
    - `keep` Use the plan that is there and finish draft.
    - `stop` Mark draft stuck and leave the plan as it is.

    ## Evidence

    - imPlan.md blob <hash>

The Evidence line is the output of
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --blob`,
copied as printed. `overwrite` and `keep` stand while it is the same now, so a
session that ends between the save and the new plan does not ask again.
`keep` stands only under the same `Note:` line too: a later note that asks for
a new plan is asked about.

- `overwrite`: run
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --save-replaced`,
  which prints the copy's path. Any other exit than 0 is a Stop (`## Halt and
  ask if`): never overwrite an unsaved plan. Log the acted-on entry, then go on
  from item 2.
- `keep`: the plan stays as it is. Of item 2 run only
  `transition-draft-start.sh`, with its exit rule (no prober, and no edit to
  the plan); skip items 3 to 5; do items 6, 7 and 8, with the log text
  `imPlan.md kept (question <NN>); note: $NOTE`. Log the acted-on entry, then
  follow the Completion handoff.
- `stop`: as the reference says.

## Halt and ask if

- Stop: `<issue-dir>/issue.md` does not exist: run `/devagent:pull`. Stop as
  operator-questions.md says.
- Ask: `<issue-dir>/imPlan.md` already exists and is non-empty. First run
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/redraft.sh" <project> <issue> --saved`.
  Exit 0 (improve's completed re-draft saved this very plan): overwrite it with
  no prompt. Exit 3 (an unfinished re-draft): run `redraft.sh <project> <issue>`,
  then `--saved` again. Exit 1 in a revision block after the first (the last
  `## Revision N` of `checklist.md` has N over 1): the plan is the earlier
  revision's, so save it as `overwrite` does, with `--save-replaced`, and
  overwrite it with no question. Exit 1 in the first block, or with no such
  heading: ask "An existing plan" (`## Questions`). (Exception: an
  in-progress dispatch round sequence — Dispatch contract rule 4.)
- Stop: a Workflow item, or `redraft.sh` in the entry above (`--saved` on any
  exit but 0, 1 and 3, any other call on any exit but 0), stops on a script's
  exit; its stderr is the reason. A trust or quarantine code is the first
  paragraph's, not this entry's. Stop as operator-questions.md says.
- Stop: the active project cannot be inferred and `config.toml` has multiple
  projects: name the project. Stop as operator-questions.md says.

## Skipping policy

Never auto-skip. This step does not ask to be skipped, in either mode: it
runs. The operator skips it by saying so in the note; then mark it `[-]` and
log the note.

## Completion handoff

First, **mark this step done** — `next.sh` keys off the checklist mark
(not the log), so without it an `--auto`/`--through` chain re-dispatches
this same step forever:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/checklist-mark.sh" --by-name "$ISSUE_DIR" draft x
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
