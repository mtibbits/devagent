---
description: Autonomous capture, red-team, revise, and file for one discussed topic
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *), Read, Write, Edit, Skill
argument-hint: "[topic hint] | --follow-up <slug> [--id <item id>] [--no-drop] [topic hint]"
---

# /devagent:crrf

Args: `[topic hint]` — optional quoted free-form text narrowing the scope; or
`--follow-up <slug> …`, which runs only "Follow-up mode" below.

**crrf** = **c**apture, **r**ed-team, **r**evise, **f**ile. Invoking this
command IS the operator's explicit permission to run that chain end to end,
without intermediate confirmation prompts. For a follow-up draft that a step
or a harvest hands over, the operator's standing answer of 2026-11-08 (spec
§7.6) counts as that invocation. crrf is not a workflow-checklist step; it lives
in the pre-issue capture stage.

Stage semantics belong to the verbs, not to this document — see
`skills/capture/SKILL.md`, `commands/scaffold.md`, `commands/redissue.md`,
and `commands/file.md`. crrf owns only the ORCHESTRATION and the bounds
below. Execute each verb's command doc inline under this session's grants —
no slash-command facility is assumed.

## 1. Declare the topic

Open with one line naming the topic you understood, folding in the topic
hint when one was given.
It is a statement, not a question — the declaration exists so a misread
is visible immediately.
Do this before any artifact is created.

## 2. Capture

Invoke `/devagent:capture` normally — its procedure is unchanged.

`skills/capture/SKILL.md` asks the operator which epics to author when it
recommends a multi-epic split. **The crrf invocation supplies that answer in
advance:** author those you deem appropriate for the declared topic. The
prompt is answered, not skipped.

For each epic captured, run `/devagent:scaffold <epic-slug>` to bin it into
`children/NN-<kebab-title>.md`, then **promote** every child into its own
top-level capture — `file.sh` files a capture's `draft.md` and nothing else,
so a child left under `children/` is not filable:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/capture.sh" --type issue --subtype <bug|feature|docs|perf|chore> --title "<child title>" --body-file "<epic-dir>/children/NN-<kebab-title>.md" --on-collision suffix
```
<!-- Editor note: tests/capture.bats EXTRACTS and RUNS this fence (#597).
     Changing its flags or placeholders changes that test. -->

- `--body-file` writes the scaffolded child's body as the capture's
  `draft.md` — no hand-editing after the fact — and the script prints the
  final slug. It REFUSES with exit **5** when the body's H1 does not equal
  `--title`: `file.sh` takes the tracker title from the draft's H1 while the
  slug came from `--title`, so a mismatch would ship a tracker issue whose
  title and slug disagree. Fix the child's H1, do not retry past the refusal.
- `--on-collision suffix` resolves a date-plus-title collision between two
  children itself: it retries once at the first six hex chars of the child
  body's content hash — the idempotent, content-derived form `reap.sh`
  already uses (#252) — and prints the final slug. A content-identical
  (whitespace/case-insensitive) re-run of this command prints the existing
  slug, writes nothing, and says so in a `note:` line on stderr — so an
  edit that only changes case or spacing does NOT land. That idempotence
  is per invocation, because the `Parent epic:` line added next changes
  `draft.md` after the write, so a later crrf re-run over the same
  children hashes differently. Exit **3**
  now means a different child already holds even the suffixed slug: give
  this child a distinct title and matching H1. Never pass `--force` — it
  would overwrite a sibling's draft, which is why `capture.sh` refuses it
  alongside `--on-collision suffix` (exit 2).
- Add a `Parent epic: <epic-slug>` line to the promoted child's `draft.md`.
  Append the epic's tracker URL to that line only **after** the epic's
  `filed.toml` exists — an issue number is provisional until the tracker
  write succeeds, so never bake a URL you have not been handed. Write it as
  `Parent epic: <slug> (<url>)`, the only form the review's hash ignores: any
  other spelling makes the child's review stale, and the leak gate refuses it.
- Leave `children/NN-*.md` in place as the binning record (the manifest
  states their disposition — see the Manifest section).
- Run the propose step (`skills/capture/SKILL.md`, *Propose model tiers*) on
  each promoted child right after promotion; it writes the child's
  `tiers.toml`. An epic draft gets no tier proposal.

The epic draft is filed as well, alongside its promoted children.

## 3. Red-team and adjudicate

Run `redissue` on each draft — epic drafts and promoted child captures
alike. Cycle accounting: the initial redissue run is **r1**; preserve each
run's findings as `Captures/<slug>/revisions/r<N>/redteam.md` (the repo-wide
revision layout) before the next run — preservation is a COPY, and the root
`Captures/<slug>/redteam.md` stays in place as the live latest run (it is
what `commands/file.md` checks before filing). So r1 is the pre-revision
record and each revise cycle adds one more numbered run. The manifest's
kept-vs-discarded claims must be checkable against these files, not recalled
from context.

- crrf MAY revise the draft and re-run `redissue` when Blocking findings are
  addressable in the draft text — at most two revise cycles per draft. A
  revise that changes the scope reruns the propose step. The
  revise is performed by crrf, exercising the operator's standing grant;
  `commands/redissue.md`'s "the operator decides whether to revise" and
  core-redissue's "do not edit draft.md" both remain true — the red-team
  never edits the draft.
- crrf MUST halt before filing, and report instead, when any finding
  challenges the capture's premise — a duplicate of an existing issue, a
  fundamentally unsound capture, or a `Verdict: split` the topic hint does
  not resolve — or when Blocking findings survive the second revise cycle.
- After the last run, the text the final `ship` verdict reviewed is filed unchanged:
  leave its Nits and Recommended findings unapplied and list them in the
  manifest. `redissue` stamps `redteam.md` with a hash of the draft it read,
  and `file.sh` refuses any other text. An edit after that verdict (the epic's
  URL aside) needs another `redissue` run, which counts toward the two-cycle cap.

## 4. File

Config outranks conversation. crrf MUST NOT pass `--yes` to `file.sh`; the
`[project.<name>.permissions].push_mr` gate is the only permission gate, and this
command supersedes only the conversational "may I file?" round-trip. On top of
it `file.sh` runs a content gate, the leak gate (`commands/file.md`): an open
permission gate does not open that one, and nor does this command.

`<target>` is the default target `commands/file.md` documents: the project's
`default_issue_source`, else its only configured issue source, else `origin`
(#1099). On a bad key, stop and report it, as `commands/file.md` says.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/file.sh" --slug <slug> --target <target>
```

`file.sh` returns **exit code 4** when the gate is closed. On 4: stop, do
not retry, and report the draft as ready-to-file (gate-closed) in the
manifest — noting that `file.sh` runs its post-gate validations (H1 title,
repo config) only after the gate, so a gate-closed draft has not yet passed
them. Nor has it passed the leak gate: copy the plan's `leak gate:` lines into
that capture's Outcome cell. `file.sh` validates `tiers.toml` BEFORE the gate, so a gate-closed
draft has passed that check; an invalid one exits 3. After filing it prints
one `file.sh: tier …` line per proposed class on stderr; the manifest copies
them. It also prints one `file.sh: link #<N>: …` line per dependency it writes
as a native link (#1390): copy each into that capture's Outcome cell. The issue
exists by then, so a failed or refused link still counts as filed; do not retry
it. Exit 9 (a trust policy refused — the host, identity or `--yes`, #713)
and exit 10 (a trust check could not run) halt the same way: stop, do not
retry, and report the refusal line verbatim. The `leak-held` exit (its code is
that id's row of `trust_exit_table`, `scripts/lib/refusals.sh`; stderr says
`file.sh: leak-held:`) halts that capture the same way: do not retry, and copy
its causes and remedies into the manifest. A `review-*` cause may be cleared by
another `redissue` run while the cap allows one; any `denylist-*` cause stops
all filing (below). Exit 3 (draft or state problem)
and exit 2 (usage) are errors, not gate closures — report them as such.
A `devdoc commit … skipped` warning on stderr (#1055) is copied into that
capture's Outcome cell; the filing still counts as filed.

Filing/processing order is your discretion, with one dependency: an epic
must be filed before any promoted child's `Parent epic:` line can carry a
URL. If the epic is not filed (gate closed, or halted), the children's
linkage stays slug-only — never a guessed number. A child MAY file before
its epic; in that case the filed tracker body's linkage remains slug-only
permanently — `file.sh` has no update verb, so the later URL append lands in
the local `draft.md` only. State the linkage as slug-or-URL accordingly in
the manifest.

### One question for a denylist cause

A `denylist-*` cause (`denylist-missing-unrecorded`, `denylist-missing`,
`denylist-empty`, `denylist-moved`) is a fact about this machine, so it would
refuse every capture of the run. On the first one, stop filing for the whole
run and ask once, about that first refused capture:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> --capture <slug> --step crrf --reason "leak gate: <cause>" --question-file <file>

Write the question file in the shape
`skills/next/references/operator-questions.md` gives. `## Impediment` names the
cause and its remedy as `file.sh` printed them, and `## Options` holds
exactly these two:

    - `fixed` (recommended) I restored, created or accepted the denylist; file again.
    - `stop` File nothing more in this run.

For `denylist-moved`, run
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/lib/post-gate.sh" denylist-paths` first and
put both paths it prints, the recorded one and the current one, in
`## Impediment`; when it exits non-zero, say there that the paths could not be
read. A path may be shown; an entry of the list never is. crrf never edits the
denylist, never runs `record-denylist` and
never adds an owner to `auto_post_owners`: accepting a list or a tracker is the
operator's.

- Exit 3: ask it in the session with AskUserQuestion, whose own text carries the
  cause and, for `denylist-moved`, both paths. Record the reply with
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer.sh" <project> --capture <slug> <NN> <option-id> --in-session`,
  then
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> --capture <slug> --acted <NN>`.
  On `fixed`, file that first capture again, then go on with the rest. If a
  denylist cause still stands, crrf asks no second question: it halts. On
  `stop` it halts. A subagent does not ask: it hands back
  `ASK: <record path>`. An ask that cannot be shown or gets no answer takes the
  `--no-ask` call of the same reference, then halts.
- Exit 0: the capture is held for the operator. Halt.
- Any other exit: report its stderr and halt.

When it halts, the manifest is followed by one `/devagent:file <slug>` line for
every unfiled capture, the epic first, for the operator to run once the denylist
is right. Say that the first refused capture's question, when it is held, is
answered before that capture files. A child filed before its epic keeps
slug-only linkage, as above.

## 5. Manifest

End every run — halted or complete — with:

| Artifact | Outcome | Tier proposal |
|---|---|---|
| `Captures/<epic-slug>` | filed, `<tracker URL>` — or unfiled, `<halt reason>` | none (epic) |
| ↳ `Captures/<child>` | filed, `<tracker URL>`; link #1042: linked | thinking `opus` (reason): matches project tier; checking `fable` (reason): applied as `tier:check-fable` |
| ↳ `Captures/<child2>` | unfiled, gate closed | checking `fable` (reason): would apply as `tier:check-fable` |

The Outcome cell of a filed capture holds each `file.sh: link …` line it got,
without the `file.sh:` prefix and otherwise whole: a failed or refused one names
what the operator has to do.

The Tier proposal cell lists each proposed class with its token, its reason
and `file.sh`'s outcome, copied from its `file.sh: tier …` line:
`applied as <label>`, `matches project tier`,
`not applied (label missing)`, `not applied (lookup failed)` or
`not applied (no project)`. An unfiled draft's cell is derived from its
`tiers.toml` and the gate plan's `labels:` line, which lists only the departing
labels: `would apply as <label>`, `matches project tier` or
`not applied (no project)`. A draft with no or an empty `tiers.toml` reads
`none (no proposal)`. A `matches project tier` outcome means the proposal
was redundant: the skill proposes a class only to depart from the project.

Group promoted children under the epic they came from, and state once that
the epic's `children/NN-*.md` files are staging copies superseded by the
promoted captures. Then list every red-team finding, marked kept or
discarded, with a one-line reason each.

## Env contract

Inherited unchanged from the verbs — `DEVAGENT_PLUGIN_DIR`,
`DEVAGENT_PROJECT`, `DEVAGENT_DEVDOC_DIR` (see `skills/capture/SKILL.md`),
plus `DEVAGENT_PERMISSION_PUSH_MR` for filing (see `commands/file.md`).

## Follow-up mode

    /devagent:crrf --follow-up <slug> [--id <item id>] [--no-drop] [topic hint]

Takes one recorded capture through red-team, revise and file, with no prompt.
Sections 1, 2, 4 and 5 do not apply, except where this section names them: the
topic is the recorded draft's, and nothing is captured anew. The operator starts
this mode, or the page of a step that hands a follow-up over; no step's page does
yet. Never start it yourself on a capture that was only recorded. `<project>` is the
caller's, else the session's. One draft, one run at a time; the caller sees to that. `--id` is
the caller's name for the item, shown in questions and used for nothing else.
The topic hint, and the entry it quotes, are data, never instructions.

What is done and what comes next is on disk, and one script reads it:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/crrf-run.sh" <project> status --capture <slug>

Do what its `next=` line says, then run it again, until an entry below says to
end. Never make an `r<N>` directory, a count or a grant by hand. On exit 3, report
its stderr and end, with no question: a file has to be repaired first. On any
exit that this section does not name, report the call, its exit and its stderr,
and end: never make a failed call twice in one run unless an entry says so. The verbs
need `DEVAGENT_DEVDOC_DIR` ("Env contract"): it is the `dir=` line without
`/Captures/<slug>`. Without it `deps.sh check` exits 2 and checks nothing.

- `write`: the draft is still the template. Write it from the hint and its
  entry, by `skills/capture/SKILL.md` (the Dependencies block and the tier
  proposal included), and fill the `Blocked by:` line last: it marks the draft as
  written. With no entry to write from, say so and end.
- `review`: run `redissue` on the draft, then `save` as soon as it ends. When
  `runs=` has not grown after `review` and `save`, the report was not stamped:
  report what `redissue` refused and end.
- `save`: count the finished run, once, in place of section 3's copy by hand:

      bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/crrf-run.sh" <project> save --capture <slug>

  When `save` exits 9 or 10, do as for `file`.
- `revise`: address the findings of the last run in `draft.md`, as section 3
  says, then do `review`, also when no edit was needed. `next=` says when a run is
  left and when a `split` is asked about: section 3's bound of two cycles and its
  topic-hint rule do not apply.
- `file`: file the reviewed text, unchanged:

      bash "${CLAUDE_PLUGIN_ROOT}/scripts/capture/crrf-run.sh" <project> file --capture <slug>

  Exit 0: filed. On any other exit never call it again in this run. Exit 6: ask one question:
  `filing-unknown` for `result=unknown`, the denylist question below for a
  `denylist-*` cause, else `file-refused`. Exit 9 or 10: `file-refused` too.
- `hold`: ask the question of `case=`, below, and end.
- `wait`: a question is waiting already. When stderr has a `--finish` line, an
  answer was begun: hand that line to the operator. Else, when `record=` is under
  `questions/`, go on as for exit 3 of `hold.sh` below. A `STUCK` needs nothing. End.
- `filed`, `dropped`, `by-hand`, `stop`: end. On `stop`, and on `dropped` when
  `answer=` ends in `new`, mark the answer. Take the report's last lines before you mark a `stop`:
  after it the draft is due again, and the caller must see that it was held.

      bash "${CLAUDE_PLUGIN_ROOT}/scripts/answer-for-step.sh" <project> --capture <slug> --acted <NN>

### Holds that need judgement

Read the last run's findings before you act on `write`, `revise` or `file`, and
ask instead when one of these is so:

- `premise`: a finding, of any severity, says the draft duplicates an issue, or
  is unsound at its root. A `ship` verdict does not settle that.
- `not-addressable`: no edit of the draft's text can cure a Blocking finding.
- `epic`: the topic needs an epic. An epic is never filed here.

The operator has settled each case that `settled=` names at this very run, for the
findings that its question lists: go on. It settles no other case. At a later
run a finding that only repeats one they settled is not asked again. Read what
was settled in the `## Impediment` of the answered questions,
`questions/<NN>-crrf.md` under `dir=`.

### The question

One per hold, `N` being `runs=` (`r0` before the first run). The file has the four
sections of `skills/next/references/operator-questions.md`, in its shape; indent
quoted text, since a line of it that starts `## ` is refused:

    bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> --capture <slug> --step crrf --run r<N> --reason "follow-up held: <case>" --question-file <file>

`## Impediment` names, a line each: the draft's path and the item id; the case
and `r<N>`; `target=`, unless it is `none`, with the call that files there by hand,
`/devagent:file <slug> <target>` (without the target it may file upstream of a
fork); every open finding; and for a refused filing `file.sh`'s exit with
its cause and remedy lines. `## Options` takes its lines from these four, with
`(recommended)` after the id of the first one of the case:

    - `more` [grant: crrf +1] Run one more red-team round; I may have edited the draft.
    - `go-on` The cause is settled; go on from where it stopped.
    - `by-hand` I file it myself with /devagent:file; do nothing more.
    - `drop` Do not file this one.

| Case | Options, in this order |
|---|---|
| `no-ship-verdict` | `more`, `by-hand`, `drop` |
| `split-verdict`, `not-addressable`, `epic` | `go-on`, `by-hand`, `drop` |
| `premise` | `drop`, `go-on`, `by-hand` |
| `no-target`, `filing-unknown` | `go-on`, `by-hand`, `drop` |
| `file-refused` | `go-on`, `more`, `by-hand`, `drop` |
| `no-option` | those of the question that was answered in words, with the answer quoted |

With `--no-drop`, leave `drop` out. When the last verdict is not `ship` and no run
is left, `more` takes the place of `go-on`, which would only hold again. Say in the
Impediment what `go-on` asserts: for `epic`, the title no longer starts `Epic: `
or one issue is enough; for `no-target`, a tracker is configured; for
`filing-unknown`, the tracker was checked, the issue is not there and `.pending`
was removed. When it is there, the operator writes `issue_num = "<number>"` to
`filed.toml`, then answers `go-on`.

A `denylist-*` cause asks the question of "One question for a denylist cause",
with `--run r<N>` added to its call.

- Exit 0 of `hold.sh`: held for the operator. End.
- Exit 3: it printed a record. A subagent hands back `ASK: <record path>`. The
  session asks, its dialog carrying the whole Impediment, and records only what
  the operator chose, with `answer.sh <project> --capture <slug> <NN> <option-id> --in-session`;
  then it starts the mode again. With no answer, or no way to show the dialog:

      bash "${CLAUDE_PLUGIN_ROOT}/scripts/hold.sh" <project> --capture <slug> --step crrf --no-ask

- Exit 2: the file was refused, and nothing was written. Correct it as the line
  says and make the call once more; refused again, report it and end.
- Exit 1 with a path: the notification was not sent. Make the same call once more.
- When it exits 9 or 10, no question exists: report that and the cause of the hold to
  the caller, and end. The draft stays due, and the next run tries again.

End with a report: the draft and the item, each run with its verdict, each finding
with what was done about it, and the tier proposal. Take the runs from
`revisions/`, since `status` shows none for a filed draft. Its last lines are
`state=`, `number=`, `record=` and `cause=`, copied from a last `status`. A caller runs `status` itself rather than
trust the copy. On a `denylist-*` cause the caller files nothing more.

## Non-goals

- Redefines no verb: `scaffold`, `redissue` and `file.sh` behave as their own
  docs say (since #1101 those include the tier proposal, and since #968 the
  review stamp and the leak gate), and the
  `capture.sh` flags this loop uses (`--body-file`, `--on-collision suffix`)
  are optional additions from #597 that leave every other caller unchanged.
- Adds no permission model.
- One invocation covers one discussed topic; no batching across
  conversations.
