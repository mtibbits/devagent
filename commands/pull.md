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
  (under a trust policy, only after the floor passes: see below)

## A held issue (#963)

While the issue's `STUCK` is an operator question (`Kind: question`, written
by a hold, #962), pull refuses to re-pull it. The check runs after the trust and quarantine
checks, so their codes win, and before anything is fetched or written, so
`issue.md` and a parked issue's saved context survive. It changes nothing, prints the `STUCK` path and its
answer line on stderr, and exits `operator-question` (the code is in
`scripts/lib/refusals.sh`).
On that exit, stop: the issue is held. Report the `STUCK` path and the answer line to the operator; do not retry, unstick, resume or re-pull the issue. Any other `STUCK` is handled as before.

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

## Under a trust policy (#715, #923, #953)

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
   does not stop pull (see below).
3. **The render.** It writes the candidate `issue.md` there in the fetch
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
4. **The floor.** Three checks run on the candidate, before anything reads it:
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
5. **The verdict.** A failing check quarantines the ticket (exit 6, the first
   failing check's token in the marker), unless the human PASS (below)
   waives it. A `chars` quarantine also writes the
   marker line `detail: <field> line <n> <U+XXXX|0xHH>[ (+N more)]` naming
   the first hit, which `quarantine_print` shows after `Reason:`; a hit in a
   trusted comment names the field `comment:<id>`. The staging dir is removed first, so
   a first pull leaves only the `QUARANTINE` marker, and a re-pull of an issue
   in work leaves its old `issue.md` byte-identical. On PASS the candidate
   becomes `issue.md`, the pull's first devdoc write, and the scaffold reads
   that file. After the promote, pull checks the statement of work against
   `sow_hash` (below).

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
  comment posted after the active block's `draft` row is `[x]` opens a
  revision on the next re-pull (the in-work release below), and one posted
  after a release voids that release, so the next pull's checks apply in
  full again. Approvers should comment before releasing.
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
only the floor's `steering` and `size` checks, and the screen (the test
seam's `screen` token until #717). A waived check prints, in place of its
diagnostics,
`floor: <check>: waived: released by a trusted approver and unchanged since (human PASS)`.
`chars` and `provenance` are never waived: a `chars` quarantine released
without a fix quarantines again on every pull. There is no human PASS when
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

**After a failed post-fetch read.** When `events`, `events --kinds` or
`comment-records` fails, pull still passes or quarantines the title and
body, but renders no comment (`## Comments (?)`, then
`comments not rendered (the events or comment-records read failed)`),
honours no release, and leaves an existing `sow_hash` alone, so a transient failure can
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

## Exit codes

Under a trust policy (#711) pull can refuse before it fetches anything. A
polling consumer keys on the exit code alone; the registry is
`scripts/lib/refusals.sh`, and `tests/trust-registry.bats` keeps this table
equal to it.

| Code | Id | Meaning | Owner |
|---|---|---|---|
| 6 | `quarantined-by-pull` | quarantined by this pull | #714 |
| 7 | `pull-quarantined` | pull refused: quarantined and not released | #714 |
| 8 | `held` | held elsewhere — reserved until #719 | #719 |
| 9 | `host` | host-level refusal: identity, policy or environment | #713 |
| 10 | `try-later` | a check could not run (`whoami` or `events` could-not-run), or an in-work release step failed after the promote | #713, #953 |
| 11 | `quarantine-refused` | refused on quarantine, every entry point but pull | #714 |
| 12 | `operator-question` | held on an operator question; nothing further is run | #962 |
| 13 | `leak-held` | refused by the leak gate: nothing was posted | #966 |

Pull never emits `13`. It is the exit of the leak gate
(`scripts/lib/post-gate.sh`) and of the `post-comment` verb of
`scripts/issue/github.sh`, which emit it with or without a trust policy on the
host; it is listed here because this table is the registry's one rendered copy.

Consumer action per code:

- `6` → skip the ticket.
- `7` → skip the ticket.
- `8` → reserved; will mean "skip the ticket".
- `9` → stop polling: the host needs fixing, and a retry will refuse again.
- `10` → retry later: a check could not run (network, rate limit, 5xx). Under trust a missing or inaccessible issue also reads 10 (the `events` read cannot tell a 404 from an outage; its detail carries the backend's message), so bound the retries per ticket. It also means an in-work release failed after the promote: `revise.sh` or `stuck.sh` failed, or the change line, the state or `sow_hash` could not be written (the message names the in-work release). The text was already promoted and `sow_hash` is unchanged, so the retry is safe: the next pull repeats the release and appends the change line once.
- `11` → skip the ticket; a human must release it.
- `12` → skip the ticket and tell the operator; watch the notifications file for `answered`. From `/devagent:next` it can follow a step that ran and then held; from pull the issue is held and nothing was fetched (#963).
- `13` → held by the leak gate: read the cause token; do not retry until it is fixed.
- `1` under a trust policy, with nothing written (no canonical key, the
  staging dir could not be created, the `issue-fields` read failed or is
  malformed, the post-fetch read, the trusted-comment staging or the human
  PASS could not run, the text could not be rendered, there was no quarantine verdict,
  `sow_hash` is malformed, or `issue.md` could not be written) → skip
  the ticket and surface it to the operator; do not retry in a loop. The
  `issue-fields` failure message gives the backend script's path and a
  command that re-runs it by hand with stdout discarded, so the operator
  sees its stderr and no ticket text. A malformed `sow_hash` is fixed, or
  deleted to accept the pulled text as the baseline.

With no trust policy on the host and no quarantine marker in the issue dir, the only one of these codes pull emits is `operator-question`, for an issue held on an operator question (#963). `/devagent:next` also exits `operator-question` while the issue is held, and the leak gate exits `leak-held`.

## Run the script

Execute, substituting positional args. Pass through `$NOTE` only as
documentation — `pull` does not consume notes.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/pull.sh" <project> <num> [--origin|--fork]
```
