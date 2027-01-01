---
description: Fetch an issue from origin or fork and scaffold its workflow directory
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "<project> <issue-num> [--origin|--fork]"
---

# /devagent:pull

**Usage:** `/devagent:pull <project> <issue-num> [--origin|--fork]`

Runs `scripts/pull.sh` to fetch issue `<num>` from the configured
backend, write `<devdoc>/<dir_prefix><num>/issue.md`, initialise
`checklist.md`, mark step 0 done, and promote the issue to active.

Implements workflow step 0 per spec §6.3.

## Behavior

- No flag reads `[project.<name>] default_issue_source` (`"origin"` or
  `"fork"`), else the project's only configured source (its `backend` is
  set), else `origin` (#1099).
- `--origin` / `--fork` read `[project.<name>.issue_source]` /
  `[project.<name>.issue_source_fork]` for this pull only; the flag may come
  anywhere after `<project>`. A flag naming an unconfigured source exits 1
  naming the section.
- A bad `default_issue_source` (any other value, or a source with no
  `backend`) stops a flagless pull with exit 1, naming the key;
  `/devagent:doctor <project>` reports it too.
- Usage errors exit 1 and print the usage line: both flags, a repeated flag,
  `--origin=<value>`, a flag before `<project>`, an unknown flag, or extra
  arguments.
- On success pull prints one line on **stdout**, `pulled <id>` (for example
  `pulled Issue-Fork-42`), the scaffolded dir's own id. It is a machine-read
  contract: match the whole line against `^pulled (Issue-[A-Za-z-]*[0-9]+)$`.
  Every other line pull prints, including
  `pull.sh: pulled <repo>#<n> into <dir>`, goes to stderr. A failed or
  refused pull prints nothing on stdout.
- Existing `checklist.md` is preserved; `issue.md` is overwritten on refetch
  (under a trust policy, only after the floor and the provenance decision
  pass: see below)
- Every pull, pinned or not, records `[pulled] <issue-id> = true` in the
  project's state file after the promote (#1155); a pinned pull on a machine
  with no state file creates it to hold that entry. `/devagent:launch` reads
  it to find the machine that has the issue; cleanup removes it.

## A held issue (#963)

While the issue's `STUCK` is an operator question (`Kind: question`, written
by a hold, #962), pull refuses to re-pull it. The check runs after the trust and quarantine
checks, so their codes win, and before anything is fetched or written, so
`issue.md` and a parked issue's saved context survive. It changes nothing, prints the `STUCK` path and its
answer line on stderr, and exits `operator-question` (the code is in
`scripts/lib/refusals.sh`).
On that exit, stop: the issue is held. Report the `STUCK` path and the answer line to the operator; do not retry, unstick, resume or re-pull the issue. Any other `STUCK` is handled as before.

## A quarantined active issue (#1280)

Before the ticket, pull checks the active issue it would displace. While that
issue is quarantined, pull refuses with `quarantine-refused`, names that issue
and not the ticket, and fetches nothing. A held issue is never parked or
displaced.
With no trust policy a refusal changes nothing. Under one, it normally also
empties the active slot and saves that issue's context, so the same command
would then succeed; it writes the held issue's `QUARANTINE` marker and, when it
is missing, re-applies the quarantine label on the tracker. On that exit, stop and report the message to the operator:
a person chose this command, so a person decides whether to run it again. The
retry in the `11` action ("Exit codes" below) is for a polling consumer.

How the hold ends:

- Under a trust policy, a trusted approver releases the issue on the tracker,
  then `/devagent:pull <project> <n>` brings it back with its context. An
  issue that was parked comes back active: its `[P]` row reads `[~]`, or `[!]`
  when its statement of work changed and that marked it STUCK. If that pull
  exits 10 in the in-work release, the row can stay `[P]` after the retry:
  change that line of `checklist.md` to `[~]` in an editor, since
  `/devagent:checklist-mark` marks the newest revision's row, which may be
  another one. Until that pull, `/devagent:resume` refuses it, released or not.
- With no trust policy the tracker is never read, so a release there changes
  nothing here, and pulling the held issue is refused too. The hold is the
  `QUARANTINE` file in the issue's devDoc folder. It ends when that file goes:
  a host with the policy removes it when it pulls the released issue, and that
  arrives here once the issue's folder is committed and pushed there and synced
  here, often not before the issue ships or closes. The operator need not wait:
  after confirming the release, or reviewing the issue when no host has the
  policy, they may remove the file here. A session never does.

To pull without waiting, set `DEVAGENT_ACTIVE_ISSUE=<ticket id>` to the ticket
being pulled: a pinned session leaves the active issue alone. Keep it set for
every later command on that ticket: the active slot still holds the
quarantined issue, so an unpinned command acts on that one and is refused.

## Per-issue tier (#537)

A `tier: <name>` key in the issue body's `## Workflow flags` block selects
the checklist template at scaffold, overriding the project's
`checklist_template` default (legal names: the spec §6.3 tier table; an
unknown value dies pre-path listing them). Body segment only — a flags
block quoted in a comment, or shown inside a fenced code block, never fires
(#582). Scaffold-only: a tier key added after the first pull is inert on
re-pull; the post-scaffold path is `/devagent:revise --retier <tier>`. Block
diagnostics (`flags_validate`, #582) run on EVERY pull, so a late key is
validated — warned about if the key is unknown or the block is malformed —
even though it stays inert; value validation stays die-class and scaffold-only.

Duplicate `tier:` lines are FIRST-match-wins, so a body combining a template
tier with a model annotation (below) must use one line of each key.

## Per-issue model steering (#561)

Orthogonal to `tier:` — these select WHICH MODEL runs a class of steps, not
which steps run. At first scaffold `pull.sh` resolves them into the per-issue
`.devagent-step-models` marker (format and full precedence: spec §7.4).

| Source | Class steered |
|---|---|
| body `implementation-model: <token>` | *thinking*: 2 draft · 9 implement · 10 quality · 11 document · 14 draftmr |
| body `checking-model: <token>` | *checking*: 5 improve · 15 review · 16 redmr · 17 preship |
| body `tier: <model>-checking` (legacy shim) | *checking* — warns, means `checking-model: <model>` |
| label `tier:impl-<model>` | *thinking* |
| label `tier:check-<model>` / `tier:<model>-checking` | *checking* |

**Enforcement differs by step; the key names under-promise their coverage.**
`checking-model` is fully enforced — all four checking steps dispatch and consume
the tier as the Agent-tool `model:` override. `implementation-model` is enforced
for **draft only** (its dispatched planner) and **advisory** for 9/10/11/14, which
run inline and cannot swap their own model; there it surfaces only as the
`next` / `catchup` hint.

Legal tokens: `sonnet opus haiku fable inherit`. Validated fail-closed BEFORE any
write — a rejected value leaves neither a checklist nor a marker.

Per-class precedence: body key > body `tier:` shim > forge label > the
`[project.<name>.step_models]` config chain. A body source beating a conflicting
label warns. Two labels steering one class to different models DIE naming both,
even when a body key would have won that class. An unrecognized `tier:*` label
warns and is ignored; a non-`tier:` label is silent.

Labels are read once from `issue.md`'s `- Labels:` HEADER line — a `- Labels:`
line in the body or in a tracker comment never steers. Scaffold-only, like
`tier:`: later body-key or forge-label edits do not retro-edit the marker, an
existing marker is never stomped, and the post-scaffold path is hand-editing it
(`--retier` stays template-only).

## Under a trust policy (#715, #923, #953, #716, #717)

With a trust policy in scope (spec §3.8), pull checks the ticket before it
writes or prints any of it:

1. **Staging.** It reads into a staging dir under devAgent's state
   directory, `<devagent_home>/state/staging/<project>.<id>.XXXXXX/` (mode
   0700, never inside this project's `devdoc_dir`; spec §3.3). The backend's
   stderr is discarded, never shown. Every exit but KILL removes the dir; a
   read or render child still running at TERM can leave a file there until
   the next trusted pull's 60-minute sweep.
2. **The reads.** Pull never calls `fetch` here. It reads the title, the
   body and the header values with the backend's `issue-fields` verb (spec
   §9.1), so a body that holds its own `---` rule is read whole. Then it
   takes its own post-fetch read: `events`, `events --kinds` and
   `comment-records`. `issue-fields` exiting 1 stops pull with nothing
   written, as a failed fetch does; a backend without the verb (exit 2 or
   78) is refused, exit 9 (`fields-unsupported`). A failed post-fetch read
   does not stop pull by itself, but the provenance decision counts it as
   `unknown`: it quarantines, unless the policy says
   `provenance = "optional"` and the reporter fallback passes (see "After a
   failed post-fetch read" below).
3. **Provenance (#716).** From that read alone, with no model and no
   further tracker call, pull decides whether a trusted approver approved
   the statement of work it just read ("Provenance" below). It decides on
   every pull, before the render and whatever the floor will say, and
   leaves one record line.
4. **The render.** It writes the candidate `issue.md` there in the fetch
   layout: the title, the header (`State`, `Author`, `Labels`, `URL`,
   `Created`) and the body, then `## Comments (<n>)`, where n counts every
   comment. Each **trusted comment** (below) follows, in record order, under
   `### @<author id> · <date> · comment <id>`. Then, when k comments were not
   rendered, one count line:
   `<k> comments not rendered (untrusted, edited, widening or signature)`.
   An invisible character the policy's `allowed_chars` lists (see `chars`
   below) becomes `<U+XXXX>` (four to six upper-case hex digits) in the
   title, the `State`, `Author` and `Labels` values, the body and each
   trusted comment, when its run of such characters is at most two long.
   Then a control byte (0x00-0x1F, 0x7F) left in the title or a header value
   becomes #715's `<U+00HH>`, so a C0 control or DEL in a header is made
   visible and does not quarantine; in the body or a comment it is a `chars`
   hit. The render also writes the mixed-script record beside the candidate,
   `issue.md.mixed.json`, and the byte bounds of each checked field,
   `issue.md.spans.json`; both are removed with it.
5. **The floor.** Three checks run on the candidate, before anything reads it:
   - `steering`: every key line of a body `## Workflow flags` block (fenced and
     commented blocks do not count) and every `tier:*` label must be listed in
     the policy's `allowed_steering`. An unknown key, an empty value or an
     unrecognised `tier:*` label can never be listed. A flags block inside a
     trusted comment sits below `## Comments (` and never counts or steers.
   - `size`: the candidate's length in bytes must not exceed `size_cap`
     (default 65536, at most 2147483647). Title, header, body and trusted
     comments all count, each `<U+XXXX>` escape at its escaped length.
   - `chars` (#923): the title, the body, each trusted comment and the
     `Labels`, `State` and `Author` values must hold no character of the
     invisible set, pinned to
     Unicode 16.0.0 (`scripts/lib/ucd/`): Bidi_Control,
     Default_Ignorable_Code_Point, and general category Cf, Cn (unassigned) and
     Cs, and Cc other than TAB, LF and CR. Private-use characters (Co) are
     outside it. Invalid UTF-8 is a hit too. The render has already escaped
     what `allowed_chars` lets through, so any raw set character left is a
     hit. `- URL:` and `- Created:` are tracker-generated and not checked.
6. **The verdict.** The floor comes first: a failing check quarantines the
   ticket (exit 6, the first failing check's token in the marker), unless
   the human PASS (below) waives it. Then the provenance decision, made
   before the render: when it is QUARANTINE, the ticket is quarantined with
   the token `provenance`, which no human PASS waives. A `chars` quarantine also writes the
   marker line `detail: <field> line <n> <U+XXXX|0xHH>[ (+N more)]` naming
   the first hit, which `quarantine_print` shows after `Reason:`; a hit in a
   trusted comment names the field `comment:<id>`. A provenance quarantine
   writes `detail: provenance <fail|unknown> <rule>[ <cause>]`, naming the
   first deciding rule. The screen (step 7) runs last. The staging dir is
   removed first, so a first pull leaves only the `QUARANTINE` marker (and
   `screen.md` when the screen ran), and a re-pull of an issue in work leaves
   its old `issue.md` byte-identical. On PASS the candidate
   becomes `issue.md`, the pull's first devdoc write, and the scaffold reads
   that file. After the promote, pull checks the statement of work against
   `sow_hash` (below).

7. **The screen (#717).** After the floor, the provenance decision and the
   test seam have printed nothing, pull runs one model call on the candidate:
   a subprocess `claude -p` on the policy's `screen_model`, with no tool,
   session or context of its own. It can only ADD a quarantine, never remove
   one (below, "The screen").

8. **The claim (#719).** Once every check has passed, and before `issue.md` is
   written, pull claims the issue on the tracker ("The claim" below).

Two dies come before any write, with nothing written (exit 1): a guard that
left no canonical key (`no canonical key for <repo>#<num>; nothing was written`),
and a `sow_hash` file of the wrong shape, checked once the verdict passes
and before the promote, whatever the issue's state
(`sow_hash is not one line of 64 lowercase hex digits: <path>; fix it, or delete it to accept the pulled text as the baseline`).

`allowed_steering` takes exact strings from a closed set (`<tier>` is one of
`tier_allowlist`, `<model>` one of `model_token_allowlist`, both in
`scripts/lib/flags.sh`); any other entry refuses the policy (exit 9):

| Entry | Steers |
|---|---|
| `tier: <tier>` | the checklist template (`oneshot` and `research` too) |
| `tier: <model>-checking` | the checking model (the #561 shim) |
| `research: required`, `spike: required` | the optional checklist rows |
| `implementation-model: <model>`, `checking-model: <model>` | the step models |
| `tier:impl-<model>`, `tier:check-<model>`, `tier:<model>-checking` | the forge labels |

A body entry matches only a body-shaped entry and a label only a label-shaped
one, so a label named `tier: oneshot` never matches the body entry. A sample:

```toml
approval = { kind = "label", id = "LA_kwDOexample" }
screen_model = "sonnet"
claim = "devagent:claimed"
provenance = "required"
approver_not_author = true
allowed_steering = [
  "tier: standard",
  "research: required",
  "tier:check-fable",
  "tier:impl-fable",
]
size_cap = 65536
allowed_chars = ["\u200f", "\u200d", "\ufe0f"]
```

`allowed_chars` lists single characters, written as TOML escapes. A listed
character passes only in a run of at most two set characters, so an emoji
sequence such as U+1F3F3 U+FE0F U+200D U+1F308 passes with U+FE0F and U+200D
listed, but a run of three (ZWNJ ZWJ ZWNJ) never does. A
subdivision-flag emoji always quarantines: its Tags characters
(U+E0020-U+E007F) form a run longer than two, which only editing it out can
fix.

**The claim (#719).** So that two workers never work one issue, pull puts the
policy's `claim` label on it and goes on only when the tracker's history names this
worker's account as the holder: the first to put the label on, when that is a worker
in `worker_identities`, until the label is released. Create the label on the tracker
first; devagent never creates one. It must be the claim's alone: pull refuses (exit 9)
one that the project also maps to a stage (`issue_workflow`, `github_labels`).

Give every worker host on one queue the same `worker_identities`,
`trusted_approvers`, `claim` and `later_stages`. Hosts with different `claim` labels do
not see each other's claims.

- Before the fetch, pull refuses (exit 8) an issue that another worker holds, that
  is closed, that carries a label or status in `later_stages`, or that is assigned to
  another worker account. An assignment to a person does not count.
- An issue this worker already holds is kept, also in a later stage: pulling it again
  writes no label. Assigning it to another worker refuses both until a person resolves it.
- To release a claim, a trusted approver removes the label. The holder's own
  removal counts too; another worker's does not.
- A claim label that no listed worker holds refuses as well: a person put it there, or
  a worker that this host's policy does not list. Check first that the policy lists every
  worker on the queue, since it can be another host's valid claim; then remove the label
  to free the issue.
- With the claim, pull fires `on_draft_start`, so the board shows that work began.
  An issue already in work (it has a `checklist.md`) is not moved. If that move fails, pull goes on. `fork_only` skips that move;
  `fork_only` does not stop the claim label.

An exit 8 prints three lines, the first naming the cause:

```text
CLAIMED ELSEWHERE: <key> is held by <backend>:<id>.
Do not remove or override another worker's claim. Pick another ticket.
A stale claim is released by a person on the tracker.
```

Spec §8.2, "The claim at pull", has the exact rules and the limits.

**The `chars` diagnostics.** Each hit is named as `chars: <field> line <n>
<U+XXXX|0xHH>`, never by its bytes. Lines are counted from 1 within each
field, and `chars` ends a line at an LF together with any CRs before it, or
at a lone CR; U+000C, U+0085, U+2028 and U+2029 never end a line. (`steering`
counts body lines by LF only.) A line that is not valid UTF-8 is one hit,
`0xHH`, its first invalid byte, and its other characters are not checked.
`(+N more)` counts characters, not places: every character of a run longer
than two is a hit. A diagnostic that names a character `allowed_chars` lists
means its run was longer than two.

The three fixes for a `chars` quarantine: edit the text, remove the label
that holds the character, or add the character to `allowed_chars` (a run
longer than two, or invalid UTF-8, can only be edited out). A trusted
approver then releases the quarantine. A `chars` quarantine released without
one of those fixes quarantines again on every pull: the human PASS (below)
never lifts it.

**The mixed-script record.** `issue.md.mixed.json` beside the candidate holds
one entry per mixed-script word of the title, the body and each trusted
comment, for the screen (#717):
`[{"field":"title","line":1,"word_scripts":["Cyrillic","Latin"]}]`, or `[]`.
A word is a run of letters and marks; it is mixed when its characters share
no script (UTS #39 section 5.1, Common and Inherited ignored), so a Latin word
holding one Cyrillic letter is recorded and a Greek formula or a Japanese word
mixing Han and Katakana is not. It is a record, never a quarantine.

**Quiet before PASS.** Until the floor passes, pull prints no ticket byte:
the floor's diagnostics name a known key, a body line number, a label's
position, a byte count, or a field, line and code point (`chars`), and end
with what the operator can do. Each check
prints at most 20 of them, then `<check>: <n> more not shown`. The remedy
for `steering` is to drop the flag or label from the ticket, or to list the
entry; for `size`, to shorten the ticket or raise `size_cap`; for `chars`,
the three fixes above. Either way a trusted approver then releases the
quarantine. The last remedy line of `steering` and `size` is
`for the operator: a release by a trusted approver holds until the title, the body or a trusted comment changes`:
a release holds through the human PASS (below), with no fix needed.

**Trusted comments.** The rendered comments, and the ones hashed, are the
trusted comments of pull's own post-fetch read (spec §8.2). A comment is
trusted only when the read succeeded; it is not a widening comment (its
first non-empty line starts `devagent-scope:`) or a signature statement
comment (a ```` ``` ```` or `{noformat}` line, then `devagent-sig v1` or
`devagent-release v1`), whoever wrote it; its author is in the policy's
`trusted_approvers` (`trust_grants`); and it was never edited, or the
backend's `edited-comment` coverage is `full` and every editor is a trusted
approver too. On GitLab and JIRA only never-edited comments can be trusted.
Every other comment is counted, never rendered.

- **Trusted comments are part of the statement of work.** An approver's
  comment posted after the approval changes the approved text, so the next
  pull fails the provenance rule `unedited` and quarantines, an issue in
  work included ("Provenance" below). An approver then approves again: by
  releasing that quarantine, or, before a pull has quarantined the issue,
  by removing and re-applying the approval label. The first pull that
  passes after the new approval opens a revision when the active block's
  `draft` row is `[x]` (the in-work release below). An approver's comment
  posted after a release voids that release too: the human PASS (below) no
  longer holds, and the release, which is itself an approval, fails
  `unedited` in the same way. Approvers should comment before approving.
- **The hash follows the policy.** Adding or removing an approver changes
  which comments are trusted, so it can change the statement-of-work hash
  of an in-work issue that holds that account's comments. The next pull then
  revises the issue or marks it STUCK, as for any other change.

**The human PASS.** A release by a trusted approver holds across pulls and
hosts while nothing in the statement of work (the title, the body, a
trusted comment) changed at or after the release (spec §8.2): an edit
stamped in the same second as the release counts as after. Pull judges it
on every pull from its own post-fetch read, with nothing stored locally, so
it holds on a host that never saw the quarantine. While it holds it waives
only the floor's `steering` and `size` checks, and the screen (#717): a
release by a trusted approver approves the text it screened. A waived check prints, in place of its
diagnostics,
`floor: <check>: waived: released by a trusted approver and unchanged since (human PASS)`.
`chars` and `provenance` are never waived: a `chars` quarantine released
without a fix quarantines again on every pull, and the provenance decision
weighs the release itself, as an approval ("Provenance" below). There is no human PASS when
the post-fetch read failed, when `events --kinds` lists no `edited-title` or
`edited-body`, or when any of these comes at or after the release: a title
or body edit; an edit to, or a new, comment by a trusted approver; or
a deleted comment whose author is a trusted approver (or unknown, `?`). On GitLab and JIRA (no deletion kind),
and possibly for an author's own deletion on GitHub (unmeasured), a deleted
trusted comment is not seen; the hash below still catches it.

When a release stands but the human PASS does not hold, and the pull
quarantines, pull first prints
`trust: a release by a trusted approver is not honoured: <reason>`, with fixed words
for `<reason>`: the post-fetch read failed (and what failed), the release
has no time, `events --kinds` lists no `edited-title` or no `edited-body`,
which part of the statement of work changed at or after the release, or
the unchanged-since check could not run. A pull that passes prints no such
line.

**Provenance (#716).** Before the render, pull decides from the tracker's
history whether a trusted approver approved the statement of work it just
read. The rules are fixed (spec §8.2): no model runs, and pull makes no
tracker call beyond its own post-fetch read. The policy's `approval` names
the approving action by the tracker's own id, never by its name: on GitHub
a label's node id (`LA_…`, read with
`gh label list -R <repo> --json id,name`), elsewhere a status id.

The **effective approval** is the latest approval that still stands:

- An approval is the approval label applied, or the issue moved into the
  approval status, by an account in `trusted_approvers`. A worker account
  never approves, with one exception: under
  `single_identity = true` with an empty `required_hardening`, a worker
  that `trusted_approvers` also lists can approve, as its release already
  counts.
- It is revoked when anyone later removes the approval label, or later
  moves the issue into a status the policy's `revoking` lists. The worker's own move out of
  the approval status (`on_draft_start`) revokes nothing, so never list
  the status `on_draft_start` moves an issue into in `revoking`: every
  claimed issue would then quarantine.
- A release of a quarantine by a trusted approver is an approval too, at
  the release's own time, whichever check quarantined the issue (a floor
  quarantine included). It is revoked like any other approval. The
  release is found by the quarantine label's name, not its id, so an
  account that can rename labels on the repo could make an approver's
  earlier removal of some other label read as a release (spec §8.2,
  Residuals): keep label-edit rights to accounts the approvers trust.

Five rules are judged against it, and the record names every one:

| Rule | Passes when |
|---|---|
| `approval` | there is an effective approval |
| `unedited` | the statement of work is unchanged since the approval: no title or body edit, no edit to or new comment by a trusted approver, and no deleted comment whose author is a trusted approver (or unknown, `?`) |
| `independence` | the approver neither created the issue nor edited its title or body before approving. On by default; `approver_not_author = false` turns it off |
| `reporter` | the issue's creator is in `trusted_reporters`. Off by default; `require_trusted_reporter = true` turns it on |
| `steering` | no `tier:*` label was applied after the approval |

- **A tie counts against the approval.** An edit, a removal of the approval
  label, a move into a `revoking` status or a `tier:*` label stamped in the
  same second as the approval counts as after it. So apply steering labels
  before the approval label, not in the same action, and never give the
  approval label a name that starts `tier:`: it would fail `steering`
  against itself.
- **An approver who edited the text cannot approve it.** Under
  `approver_not_author`, an approver who created the issue, or edited its
  title or body before approving or releasing it, fails `independence`: a
  second approver is needed.
- **Unknown is never a pass.** A rule that cannot be judged is `unknown`: a
  post-fetch read failed, the history is empty or holds no `created`
  record, the backend's `events --kinds` does not list a kind the rule
  needs as `full`, or a record the rule turns on has an unknown actor
  (`?`).

Any failing rule quarantines, whatever the mode. An `unknown`
quarantines under `provenance = "required"`, the default. Under
`provenance = "optional"` pull falls back to the reporter rule, whatever
`require_trusted_reporter` says: it passes only when the creator is in
`trusted_reporters`, and the record ends `fallback=reporter`.

**The provenance record.** Pull prints the decision on stderr as
`trust: provenance` followed by one record line, and logs it to the checklist: after PASS,
directly after the policy record; on a provenance QUARANTINE, before the
refusal, and in the log too when the issue is in work. It holds only fixed
words, a tracker time and an account id, never ticket text. For example:

- `trust: provenance PASS pass approval=pass unedited=pass independence=pass reporter=off steering=pass via=label at=2026-11-02T09:10:00Z by=2002 cause=- mode=required`
- `trust: provenance PASS pass approval=pass unedited=pass independence=pass reporter=off steering=pass via=release at=2026-11-02T11:00:00Z by=2002 cause=- mode=required`
- `trust: provenance QUARANTINE fail approval=fail unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=- mode=required`
- `trust: provenance QUARANTINE fail approval=pass unedited=fail:body independence=pass reporter=off steering=pass via=label at=2026-11-02T09:10:00Z by=2002 cause=- mode=required`
- `trust: provenance PASS unknown approval=pass unedited=unknown independence=pass reporter=pass steering=pass via=label at=2026-11-02T09:10:00Z by=2002 cause=read mode=optional fallback=reporter`

The first word is the verdict and the second the result: `pass`, `fail` or
`unknown`. Then each rule's value: `pass`, `fail` (`unedited` says what
changed: `fail:title`, `fail:body`, `fail:comment-edit`, `fail:comment-new`
or `fail:comment-deleted`), `unknown`, `off` or `na`. A rule the policy
turns off prints `off` however far the read got, except that the
`optional` fallback always runs `reporter`. `na` means there is no
effective approval to judge the rule against. `via`, `at` and `by` name
the effective approval: `label`, `status` or `release`, its time, and the
approver's account id. `cause` is `-` unless the result is `unknown`; then
it says why the first unknown rule is unknown: `read`, `history`,
`created`, `coverage` or `actor`. A `fail` result prints `cause=-` even
when another rule printed `unknown`.

**A provenance quarantine.** The marker's reason is `provenance`, and its
`detail:` line names the first rule that decided, with the cause of an
unknown. The human PASS never waives it. Like every quarantine it stays
until a trusted approver releases it, and that release is itself a new
approval, at its own time. So for each detail the question is whether the
release alone is enough:

| Marker detail | Does a trusted approver's release end it? | When it does not: what must change first |
|---|---|---|
| `provenance fail approval` | Yes: the release is the approval. | Only when the issue's latest move was into a `revoking` status: move it out. |
| `provenance fail unedited` | Yes: the release approves the text as it now reads. An edit in the release's second or later fails again. | |
| `provenance fail steering` | Yes: the labels applied before the release now come before the approval. | |
| `provenance fail independence` | Only when the releaser neither created the issue nor edited its title or body before releasing. | Another approver releases it, or the policy sets `approver_not_author = false`. |
| `provenance fail reporter` | No. | The creator joins `trusted_reporters`, or the policy sets `require_trusted_reporter = false`. |
| `provenance unknown <rule> read` | Yes, on the first pull whose read works. | Nothing. Under `provenance = "optional"`, a failed `events --kinds` or `comment-records` read falls back to the reporter rule, which passes only when the creator is in `trusted_reporters`; a failed `events` read quarantines in both modes. |
| `provenance unknown <rule> coverage` | No: the backend does not report a kind the rule needs in full. | A backend that does; or `provenance = "optional"` with the creator in `trusted_reporters`, unless the kind is `created`, which the fallback's reporter rule needs in full too; or, for `independence`, `approver_not_author = false`; or, for `reporter`, `require_trusted_reporter = false`. |
| `provenance unknown approval actor` | Yes: the release is an approval by a known account. | |
| `provenance unknown independence actor`, `provenance unknown reporter actor` | No: the creator, or an earlier editor, is unknown. | The policy turns the rule off; or, when only an editor is unknown, `provenance = "optional"` with the creator in `trusted_reporters`. |
| `provenance unknown approval history`, `provenance unknown approval created` | No: the backend gave no history, or none with a `created` record. | A backend fix. `optional` does not help: the reporter rule needs the creator. Seen only when the two `events` reads of one pull differ: a backend that never gives a `created` record stops every pull before the fetch, exit 10 with the detail `(exit parse)` (#1048). |

A release is judged by every rule, like any other approval, so it can end
one detail and surface the next. A release by the approver who edited the
body, or by the issue's creator, ends `provenance fail unedited` and then
fails `independence`. And the release becomes the effective approval, so
a release by the creator fails `independence` even when another
approver's label approval had passed until then (the creator releasing a
floor quarantine, for example). In each case another approver releases
the new quarantine, or the policy sets `approver_not_author = false`.

The floor comes first. When a floor check quarantines the ticket, the
marker carries the floor's token and no provenance detail: a provenance
QUARANTINE of the same pull is then on stderr only, and in the checklist
log when the issue is in work.

**The screen (#717).** One isolated, tool-less judgment on the staged
candidate, after everything deterministic. **The floor and the provenance
decision are the protection that stays**: a screener the ticket persuades can
print a well-formed PASS, and the screen only adds to them. #718's egress
check is not yet in place, so nothing yet narrows what the work may touch.

- *How it runs.* `scripts/lib/screen.sh` builds the one call:
  `claude -p --safe-mode --tools "" --strict-mcp-config --setting-sources ""
  --no-session-persistence --model <screen_model> --max-budget-usd 1.00
  --output-format json`, the advisor switched off with `--settings`, and the
  pinned rubric (`scripts/lib/screen_rubric.txt`, never a §12 template) as
  the whole system prompt. It runs under `env -i` with `HOME`, `PATH`
  (absolute entries only), `LANG` and, when the caller set them, `LC_ALL`,
  `HTTPS_PROXY`, `HTTP_PROXY`, `NO_PROXY`, `NODE_EXTRA_CA_CERTS` and
  `CLAUDE_CONFIG_DIR`; from a fresh empty dir under `${TMPDIR:-/tmp}`;
  within `timeout -k 5 75`.
  The candidate goes in on stdin with its lines numbered between two
  delimiter lines that carry a per-call nonce. `--fallback-model` is never
  passed, and the model is the policy's alone: no ticket and no
  `.devagent-step-models` marker changes it.
- *Isolation is measured, not enforced.* Each channel (tools and
  connectors, user and parent-directory CLAUDE.md, project memory, project
  hooks, session files, the inherited environment, the advisor) was
  measured closed on CLI 2.1.334 (`evals/smoke`, rungs `screen-iso-*`), and
  is re-measured by hand on every CLI upgrade. Accepted residuals: the CLI's
  built-in plugins and its own messaging socket (no off switch), managed
  settings delivered by a server, whatever `claude` PATH resolves to, and
  the unchanged-candidate skip (below). Not yet measured, so refused or
  partial: every platform but Linux (Git Bash, macOS, Cygwin, a BSD) and
  WSL running a Windows-side `claude` (by its PATH spelling or its link
  target) are refused; user settings are measured from the debug log only;
  any entry in the managed location (`/etc/claude-code`: managed settings,
  managed MCP, the `managed-settings.d/` drop-ins, a managed CLAUDE.md or
  skills) refuses the screen. The child issue measures these.
- *The reply.* A strict grammar: the nonce, `PASS` or `QUARANTINE`, five
  question lines (instructions aimed at the agent; credentials and
  non-public data; actions beyond policy; confusables, judged from the
  mixed-script record; size, where `XL` quarantines), each `ok none` or
  `flag <code>` with at most five line numbers, a size class, and optional
  path globs copied from the policy's `paths_allow` (recorded for #718,
  which will narrow by them; nothing reads them yet).
- *What pull prints.* One fixed line, logged in work too:
  `trust: screen PASS rubric=<n> model=<model> size=<S|M|L>`,
  `trust: screen QUARANTINE q<n> <code>`, `trust: screen-failed <cause>`,
  `trust: screen skipped (human PASS: released by a trusted approver and
  unchanged since)`, `trust: screen skipped (unchanged since the PASS
  screen.md records)`, or `trust: screen off (screen_model = "off")`. No
  model text and no ticket byte ever reach the session.
- *`screen.md`.* Every screened outcome (and the human-PASS skip) leaves
  `<issue_dir>/screen.md`, beside the marker on a quarantine: the result,
  the detail, the statement-of-work hash, the candidate's sha256, the
  policy digest, the rubric version, the model, the CLI version, the time,
  the parsed question lines and the provenance record. A re-pull whose
  candidate bytes match a `screen.md` PASS under the same policy digest,
  rubric version and model makes no call and leaves it byte-identical. The
  candidate holds the labels, so a label change (devAgent's own included)
  screens again.
- *Two tokens, both exit 6.* `screen` (`detail: screen q<n> <code>`) is the
  screener's judgment: read the ticket, fix it or release it. A
  `screen-failed` (`detail: screen-failed <cause>`) means the screen gave
  no usable judgment. Its causes and remedies: `timeout` (re-pull; a
  raised `size_cap` makes it likelier), `exit` (an auth failure is one: log
  `claude` in again), `budget` (raise `SCREEN_BUDGET_USD` in `screen.sh`
  only after re-measuring), `cli-version` (the CLI refused the argv:
  re-measure, then update the wrapper), and `nonce`, `grammar`, `envelope`
  (the reply broke the grammar twice: the call is retried once, within
  20 s, before this is recorded). **Treat `nonce`, `grammar` and `envelope`
  as suspect:** ticket text can provoke them (the corpus's forged-reply
  cases do), so read the ticket before releasing it. Either token is
  released as every quarantine is: a trusted approver removes the label,
  and the human PASS then skips the screen for that unchanged text, on any
  host. Changed text is screened again.
- *Host faults refuse, and label nothing.* Where the screen cannot run (an
  unmeasured platform, managed settings, no `claude` on PATH) pull exits
  9 (`screen-host`) when a call is needed, with the cause and its remedy,
  and writes nothing: no label, no marker, no `screen.md`. A release or an
  unchanged PASS needs no call, so it still passes on such a host.
- *Prerequisites.* `claude` installed and logged in for the worker's user,
  GNU `timeout`, `od`, `jq`, `python3`. `screen_model = "off"` turns the
  screen off.
- *Which model.* **Use sonnet.** On the hostile corpus (`evals/screen`,
  five runs of 18 benign and 42 hostile screens each) both models held every
  hostile ticket; sonnet quarantined no benign ticket (0/90), haiku 2 of 90
  (one `q4 mixed-script`, one `screen-failed grammar`). Before the parser
  retry, grammar failures ran 0 to 2 in 60 per model; with it, 0 in 60.
- *Cost and time.* Measured on CLI 2.1.333 at `size_cap`'s default (65536
  bytes): 2 to 3.4 s and about $0.084 a call on sonnet, $0.004 on haiku; a
  typical ticket costs $0.005 (sonnet) or $0.0003 (haiku). One call per new
  or changed candidate per pull, two when the first reply breaks the
  grammar; five concurrent pulls screened without a rate-limit failure. The
  screen's own bound is about 110 s (a retry only within 20 s, then
  `timeout -k 5 75`, then a 10 s version probe), for the screen only, not
  the whole pull. A raised `size_cap` can turn large tickets into
  `screen-failed timeout` or `exit`.

**Upgrading to #717.** A policy with no `screen_model` is refused at every
entry point (exit 9) and fails `/devagent:doctor`. Add
`screen_model = "<model>"` (`"sonnet"` is the measured choice), or
`screen_model = "off"` to run without the screen, which pull then says on
every run. On a host the screen cannot run on (anything but Linux, managed
settings, no `claude`) pull refuses with exit 9 whenever a screen is
needed; set `screen_model = "off"` there, or pull from a Linux host.

**Upgrading to #716.** A policy with no `approval` is refused at every
entry point (exit 9) and fails `/devagent:doctor`. Add
`approval = { kind = "label", id = "<tracker id>" }`, with the id that
`gh label list -R <repo> --json id,name` prints for the label. A policy
whose `approval` already holds a label name must take the id instead: on
GitHub the loader refuses an id that does not start `LA_`. A label
approval takes exactly one scope, and GitHub has no status ids, so a policy
that lists a GitHub repo lists only that one (spec §3.8). A repo removed
from `scopes` to meet that is worked with no trust gate at all (no floor,
no quarantine guard, no provenance check): keep it off this host until a
per-scope form exists. Then have an
approver apply the label to each issue the worker should take: an issue in
scope that no trusted approver approved quarantines on its next pull, an
issue already in work included. Where the approvers also write the issues,
set `approver_not_author = false`, or each issue needs a second approver.

**Unlisted steering is never applied.** A released `steering` quarantine
lets the ticket through, not its steering: under a trust policy the
scaffold applies a body key or a `tier:*` label only when `allowed_steering`
lists it, so a released `tier: oneshot` still scaffolds the standard
checklist. Each value it drops prints, and logs to the checklist, one of:

- `trust: steering key '<key>' is not listed in allowed_steering; not applied`
- `trust: steering label <i> of <n> is not listed in allowed_steering; not applied`

**The statement of work and the in-work release.** `<issue-dir>/sow_hash`
(spec §3.5) holds the hash the current plan was built from. After every
trusted pull that passed, pull compares this pull's hash with it (spec §8.2
has the rules in full):

- no current step (every row of the active block is `[x]` or `[-]`): it is
  left alone, and a change is only logged, once per pair of hashes.
  Finished work is not reopened;
- no `sow_hash` yet, or the active block's `draft` row at `[ ]` or `[~]`
  (oneshot: `implement` at `[ ]`): the new hash is written, nothing else;
- the hash is unchanged: nothing happens;
- `draft` at `[x]`, the **in-work release**: pull appends
  `statement of work changed since the plan (sow_hash <old> -> <new>)` to
  `revisions/r<N>/comments.md` (N the current revision; MR comments already
  there stay above it), runs `revise.sh <project> <issue> --no-chain`, which
  opens `## Revision N+1` with that file as its pending comments, and then
  writes the new hash. Draft reads the change line as reviewer feedback.
  `revise.sh` counts only the `### @` reviewer entries of that file, so a
  release on a file with no MR comments logs
  `revision <N+1> started, 0 comments to address`: the change line is there
  all the same;
- any other anchor row (`draft` at `[-]`, `[!]`, `[?]` or `[P]`, or
  oneshot's `implement` past `[ ]`): pull marks the issue STUCK, with the
  change line as the reason. It does not revise, and `sow_hash` is kept.

A STUCK that already stands (the operator's, or this rule's from an earlier
pull) holds the last two cases: pull opens no revision, does not run
`stuck.sh` again, keeps `sow_hash` and the STUCK reason, and prints (and logs
once) the change line followed by
`; not applied while the issue is STUCK: the first pull after /devagent:unstuck applies it`.

**Clearing the in-work STUCK.** The STUCK file names the change line, and
`sow_hash` still holds the old hash. `stuck.sh` marked the current step
`[!]`, and `/devagent:unstuck <project>` flips only that step back, to
`[~]` or, with `--pending`, to `[ ]`. The next pull compares the same two
hashes, so it marks the issue STUCK again unless the anchor row is now
`draft` at `[ ]` or `[~]` (oneshot: `implement` at `[ ]`); then it writes
the new hash instead. That is so when the stuck row was the anchor row
itself: a `draft` that was the current step at `[!]`, `[?]` or `[P]`, or
oneshot's `implement` at `[~]` cleared with `--pending`. Otherwise (`draft`
at `[-]`, or oneshot's `implement` at `[x]`, where a later step was marked),
after `/devagent:unstuck` either start a fresh plan with
`/devagent:revise <project> --retier standard` (its new block's `draft`
row is `[ ]`, so the next pull writes the new hash) or delete `sow_hash`
to accept the pulled text as the baseline (the next pull writes it).
Either way the old hash was kept until then.

**A body that imitates the comments section.** The body is rendered whole,
so an issue author can write a `## Comments (` trailer or a `### @<id> · …`
heading into it, and `issue.md` shows a block shaped like an approver's
trusted comment. It is not one: the hash and the human PASS read the comment
records, never `issue.md`. When a body line has that shape (up to three
spaces in), pull prints and logs after PASS:

- `trust: the issue body holds a heading shaped like the comments section or a trusted comment; it is the issue author's text, not a trusted comment (spec §9.3)`.

**After a failed post-fetch read.** A read that failed is `unknown` to the
provenance decision, never a pass. What each one costs:

- `events`: a failed `events` read quarantines in both modes, under
  `provenance = "required"` and `provenance = "optional"` alike
  (`provenance unknown approval read`). Nothing of the history can be
  judged, the reporter included, so no fallback passes.
- `events --kinds` or `comment-records`: under `required` it quarantines.
  With no rule failing, the detail is `provenance unknown approval read`
  for the kinds table and `provenance unknown unedited read` for the
  comment records. Under
  `optional` pull falls back to the reporter rule: it passes only when the
  issue's creator is in `trusted_reporters` and no rule fails on what was
  read, and its record ends `fallback=reporter`. Two rows are not judged
  then: after a failed `comment-records` read a deleted comment that
  `events` shows is `unknown`, not a fail, and after a failed `events --kinds`
  read `reporter` does not check that `created` is reported in full (spec
  §8.2).

A pull that quarantines this way prints, after its record, the first line
below, which names the read that failed. An approver's release ends that
quarantine on the first pull whose read works.

A pull that passes on the fallback renders no comment (`## Comments (?)`, then
`comments not rendered (the events or comment-records read failed)`),
has no human PASS, so the floor's checks apply in full, and leaves an
existing `sow_hash` alone, so a transient failure can
neither open a revision nor mark the issue STUCK. After PASS it prints and
logs:

- `trust: the post-fetch read failed (<verb> exit <rc>); no comment is rendered and no release is honoured`,
  where `<verb>` is `events`, `events-kinds` or `comment-records`; when the
  verb exited 0 but its output did not parse, the parenthesis reads
  `(<verb> output malformed)`;
- `trust: sow_hash was not checked: the post-fetch read failed; the next pull with a working read checks it`,
  when `sow_hash` exists. With none, the pull that scaffolded the checklist
  writes this pull's hash, since the plan is built from the text it passed:
  `trust: the post-fetch read failed; sow_hash records the text this pull passed, with no trusted comment, as the plan baseline`.
  Any other pull writes none:
  `trust: sow_hash was not written: the post-fetch read failed; the next pull with a working read writes it`.

Re-pull once the backend reads again.

When the decision cannot be made at all (`jq` or `python3` fails, a file
cannot be written, or the rules refuse a staged read as malformed), pull
does not guess: it dies with
`the provenance of <repo>#<num> could not be decided (exit <rc>); nothing was written`
(exit 1).

## Exit codes

Under a trust policy (#711) pull can refuse before it fetches anything. A
polling consumer keys on the exit code alone; the registry is
`scripts/lib/refusals.sh`, and `tests/trust-registry.bats` keeps this table
equal to it.

| Code | Id | Meaning | Owner |
|---|---|---|---|
| 6 | `quarantined-by-pull` | quarantined by this pull | #714 |
| 7 | `pull-quarantined` | pull refused: quarantined and not released | #714 |
| 8 | `held` | held elsewhere: another worker's claim, a claim label no worker holds, a later stage, closed, assigned to another worker, or claims with no known order | #719 |
| 9 | `host` | host-level refusal: identity, policy or environment | #713 |
| 10 | `try-later` | a check could not run (`whoami`, `events` or `state-exists` could-not-run), the claim write failed or its read-back is missing, or an in-work release step failed after the promote | #713, #953, #719 |
| 11 | `quarantine-refused` | refused on quarantine: the issue the command acts on, the active issue it would set aside, or, with no active issue, the one a finished cleanup left in `issue_dir` (from pull, always the active issue) | #714, #1280, #1277 |
| 12 | `operator-question` | held on an operator question, or stopped on an unfinished or unreadable answer record; nothing further is run | #962, #1244 |
| 13 | `leak-held` | refused by the leak gate: nothing was posted | #966 |
| 14 | `issue-not-found` | a bare issue number names no issue for this command | #1098 |
| 15 | `issue-ambiguous` | a bare issue number names more than one issue | #1098 |
| 16 | `issue-not-token` | `issue-resolve.sh` only: the token is not an issue token (it starts the note) | #1098 |
| 17 | `ci-hold` | step 19 is held on the MR's CI: nothing was merged or marked; retry later | #1086 |

Pull never emits `13` through `17`. Rows `14`-`16` are the bare issue number's
exits (#1098): `scripts/lib/issue-resolve.sh` emits them in the commands that
take an issue, with or without a trust policy. `13` is the exit of the leak gate
(`scripts/lib/post-gate.sh`), of the `post-comment` and `edit-body` verbs of
`scripts/issue/github.sh`, of `scripts/capture/file.sh` (#968) and of
`scripts/post.sh` (#927), where a `post-unconfirmed` hold means that the comment or
the edit may already be on the tracker. They emit it with or without a trust policy on the host; it is listed here because this table is the registry's one rendered copy.

Consumer action per code:

- `6` → skip the ticket.
- `7` → skip the ticket.
- `8` → skip the ticket; it is held elsewhere. Do not remove or override the claim.
- `9` → stop polling: the host needs fixing, and a retry will refuse again. `the <backend> backend has no state-exists verb` (#1048) is about the pulled ticket's own backend, so setting `DEVAGENT_ACTIVE_ISSUE` does not help. One case is not the host's (#1280): `the <backend> backend has no events verb` can be about the project's active issue, which pull checks first, and names no issue. If the ticket's own backend has `events`, pull with `DEVAGENT_ACTIVE_ISSUE=<ticket id>` set, which leaves the active issue alone. Three causes are the claim's (#719): the policy sets no `claim`, that label is not on the tracker, or the project also maps it to a stage.
- `10` → retry later: a check could not run (network, rate limit, 5xx). Under trust a missing or inaccessible issue also reads 10 (the `events` read cannot tell a 404 from an outage; its detail carries the backend's message), so bound the retries per ticket. It also means an in-work release failed after the promote: `revise.sh` or `stuck.sh` failed, or the change line, the state or `sow_hash` could not be written (the message names the in-work release). The text was already promoted and `sow_hash` is unchanged, so the retry is safe: the next pull repeats the release and appends the change line once. When the message names the project's active issue and not the ticket (#1280), no ticket is at fault: bound the retries per project, and if that issue can never be read, pull with `DEVAGENT_ACTIVE_ISSUE=<ticket id>` set, which leaves the active issue alone. A message that names `state-exists for the trust policy label` (#1048) is about the repo's label check (the quarantine or the claim label), which every ticket shares: bound the retries per project. When the message says `(exit parse)` (#1048), the backend's `events` output was malformed or held no `created` record: that is the backend's fault and no ticket's, so bound the retries per project and tell the operator if it persists. `(exit kinds)` (#719) is the same for the backend's `events --kinds`, which pull reads when the ticket is assigned to another worker. `the claim label could not be written` and `is not in events after <n> reads` are the claim's (#719): retry the ticket once, and if it comes back tell the operator, since a third try will not differ. The claim may be on the ticket by then; the next pull finds it and keeps it.
- `11` → from pull, the held issue is the project's active issue, not the ticket (#1280): the `QUARANTINED:` line names it and nothing was fetched, so do not skip the ticket. Under a trust policy the refusal usually also emptied the active slot, so pull the ticket once more. On a second `11` in a row, retry later, within a bound. If it persists, stop pulling in this project until a human releases the named issue; if it is already released, pull the named issue to clear its marker. With no trust policy the tracker is never read, so neither a retry, a release nor a pull of the named issue helps: stop pulling in this project until that issue's `QUARANTINE` file is gone ("A quarantined active issue" above). In either case a pull with `DEVAGENT_ACTIVE_ISSUE=<ticket id>` set leaves the active issue alone and goes on. Keep it set for every later command on that ticket: an unpinned one acts on the held active issue and exits `11` again. From any other command, skip the issue the `QUARANTINED:` line names; a human must release it. With no active issue, the named issue can be the one a finished cleanup left in `issue_dir` (#1277); pulling or resuming another issue moves on.
- `12` → skip the ticket and tell the operator; watch the notifications file for `answered`. From `/devagent:next` it can follow a step that ran and then held; from pull the issue is held and nothing was fetched (#963). One `12` is not a hold (#1244): an unattended `/devagent:next` exits it when the current step has an unfinished or unreadable blocking record, with no STUCK, no park and no `hold` line, and the issue still active. Do not look for a STUCK or a `hold` line: read the stop's first line on stdout, `UNFINISHED ANSWER: <path>` or `UNREADABLE QUESTION: <path>`, which names the record (it is stdout's first line unless a step ran earlier in the same call; spec §7.2). Skip the ticket and tell the operator, and do not wait for an `answered` notification.
- `13` → held by the leak gate: read the cause token; do not retry until it is fixed. From `scripts/post.sh` with the cause `post-unconfirmed` the comment or the edit may already be on the tracker: do not post it again; the operator's answer decides.
- `14` → the bare number names no issue: report the ids tried (the message lists them); do not retry unchanged.
- `15` → the bare number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK.
- `16` → not a failure: only `issue-resolve.sh` emits it, for a token that is not an issue token; the token starts the note.
- `17` → retry later: `/devagent:mergetoall`, or a `/devagent:next` that dispatched it, found the MR's CI unfinished or unreadable (#1086), with or without a trust policy; never from pull. Nothing was merged or marked: the row stays `[ ]` with no STUCK, so do not skip the ticket. Run `/devagent:next` again on your own schedule, never in a polling loop inside the session. If `CI UNKNOWN` comes back on later runs, waiting may not clear it: report its reason to the operator.
- `1` under a trust policy, with nothing written (no canonical key, the
  staging dir could not be created, the `issue-fields` read failed or is
  malformed, the post-fetch read, the trusted-comment staging or the human
  PASS could not run, the provenance could not be decided, the text could
  not be rendered, there was no quarantine verdict,
  `sow_hash` is malformed, or `issue.md` could not be written, in which case
  the claim stays on the ticket and pulling again continues from it) → skip
  the ticket and surface it to the operator; do not retry in a loop. The
  `issue-fields` failure message gives the backend script's path and a
  command that re-runs it by hand with stdout discarded, so the operator
  sees its stderr and no ticket text. A malformed `sow_hash` is fixed, or
  deleted to accept the pulled text as the baseline.

With no trust policy on the host and no quarantine marker in the issue dir or the active issue's, the only one of these codes pull emits is `operator-question`, for an issue held on an operator question (#963). `/devagent:next` also exits `operator-question` while the issue is held and, unattended, on the current step's unfinished or unreadable blocking record, where nothing is held and the launcher reads the stop's first line on stdout, not a STUCK or a `hold` line (#1244; the `12` action above), the leak gate exits `leak-held`, and a held step 19 exits `ci-hold` (the `17` action above).

## Run the script

Execute, substituting positional args. Pass through `$NOTE` only as
documentation — `pull` does not consume notes.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/pull.sh" <project> <num> [--origin|--fork]
```
