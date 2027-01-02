---
description: "Step 24: restore tree, commit devdoc and sync it with origin, clear active_issue."
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[project] [issue [--origin|--fork]]"
---

# /devagent:cleanup

A bare issue number is accepted where the issue goes: `42` names the issue whose id is a configured `dir_prefix` followed by `42`, and `--origin` or `--fork` right after it picks the source. Exit 15 means the number names more than one issue: when a person is present, ask which listed issue was meant and re-run with the full id; unattended, stop there and write no STUCK. Exit 14 means it names no issue.

Invokes `scripts/cleanup.sh` with the parsed arguments per spec §6.1.

The script honors all permission gates from `[project.<name>.permissions]`.
With `--auto`, the chaining layer suppresses the inter-step prompt but does
**not** suppress permission gates (spec §7.2).

## Precondition (#242, generalizes #231)

`cleanup.sh` refuses to complete while ANY closeout step — `mergemr`,
`updatewbs`, `impact`, or `lessonslearned` (each resolved by name) — is in a non-terminal
glyph (`[ ]`, `[~]`, `[!]`, `[?]`, `[P]`). The die names every offender at once.
Finish each step, or mark it `[-]` (skip) if genuinely empty — the per-step
skip is the escape hatch and stays auditable in the checklist.
`lessonslearned` is the highest-stakes gate (producer of the `[actionable]` →
`/devagent:reap` pipeline; an out-of-order close silently drops follow-ups — and
every entry must carry a tag in a `lessons-lint`-recognized shape, or reap and the
register never see it, #525);
updatewbs/impact are recoverable bookkeeping, but they are exactly the steps
skipped when "the code is merged, I'm done" (Issue-78/79/80). Steps absent
from the issue's checklist are not gated (research/docs-only/starter templates).

## Precondition (#594) — the lessons file lints clean

Right after the #242 check and BEFORE any side effect, `cleanup.sh` runs
`lessons-lint-corpus.sh <issue-dir>/lessonsLearned.md` and refuses a
file that does not lint clean, quoting the offenders. Step 23 writes that file
and this step commits it, so this is the one scripted point every new lessons
file passes through — the lint is enforced here, not merely available. The gate
is keyed on the FILE, not on the step's glyph:

- file present → linted, whatever the `lessonslearned` glyph says;
- `lessonslearned` `[x]` and no file → refused (a missing input is a failure,
  not a pass);
- `lessonslearned` `[-]`, or no such row in the checklist, and no file → no
  subject, cleanup proceeds.

A lint that could not RUN (the walker's rc 2) refuses too. Remedies, fix first:
give every entry a tag from the closed taxonomy `actionable reference norm
pattern` in a shape `templates/lessonsLearned_template.md` documents, check with
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/lessons-lint.sh" <issue-dir>/lessonsLearned.md`,
and re-run. Marking `lessonslearned` `[-]` with no file written is the reviewed
de-scoping: auditable in the checklist, and it leaves the issue out of the
`/devagent:reap` pipeline. A refusal leaves the tree exactly where it was.

## Precondition (#586/#611) — pothole-register promotions

`cleanup.sh` runs `promote-potholes.sh <project> <issue-dir> --check`
BEFORE the tree restore and refuses while a `lessonslearned:` log line CLAIMS
a register promotion (`… promoted to the potholes register`) that no register
layer carries — the check reads the UNION of the plugin seed and every
configured layer file (Retired sections included), so a pre-split citation in
the seed and a line that landed in the shared workflow layer both satisfy a
cleanup re-run. A pending `<issue-dir>/potholes-promotion.md` satisfies the
claim — it is the mechanism's own promise. The remedy is to stage the lines
(`promote-potholes.sh … --add --layer project|workflow "<section>" "- … (<citation>)."`)
or to reword the log line as a deferral/skip with its reason. A `--check` die
leaves the tree exactly where it was.

Immediately AFTER the tree restore, cleanup DRAINS that pending file with
`--apply`. Rails, in order, all evaluated before any register file is written (the lock directory and the target's parent directory are created during the rail phase; both are invisible to git while empty): the project's raw
`permissions.commit_devdoc` must be `true` (false → DEFER before any gate, so
`DA_YES=1` cannot stand in for the operator's flag); each staged layer's file
must be inside the git repo that holds `devdoc_dir` (containment — a workflow
file at the devDoc repo root is in-bounds for every project whose devdoc_dir
is inside that repo, a mistyped absolute path is not); that repo must not be
mid-merge; the target path must be clean and tracked-or-absent; a `mkdir`
lock `<file>.lock` beside the file must be free (a held lock is named in the
DEFER — `rmdir` a stale one from a killed run). Then, per layer: an absent
file is bootstrapped; then every op (`add`, `retire`, `amend`, #612) is
validated SEQUENTIALLY against a temp copy of every target file — hit counts,
the per-line rails re-run against the CURRENT config (single line, `- `
prefix, the multi-token citation grammar, and — workflow layer — the
project-name and `potholes_domain_nouns` rails, so a noun configured after
staging DEFERs the drain with the line quoted), the register FILE contract
(`potholes_file_check`, #613 — over the WHOLE temp copy, so a pre-existing
register-contract violation in the layer file DEFERs too, quoting
`<file>:<line>: <reason>` against the real path: fix that line by hand, then
re-run `--apply`) and the citation postcondition — and only then is each file
written: adds append at the END of their named section (a union-valid heading
the file lacks is added), a
retire rewrites its line as `- [<section>] <text> — mechanised by <mechanism>
(<tokens>).` under `## Retired (mechanised)` at the file's end, an amend
replaces its line in place. Two failure classes: a staging file `--apply`
cannot PARSE (a hand-edit — a block without `layer:`, an unknown `op:`, two
bullets in one block) is rc 1 and cleanup DIES, fix the file and re-run; a
failed VALIDATION is rc 3 with the op and line quoted and cleanup warns and
continues. Rolling the plugin back below #612 while an op-only (retire/amend)
staging file is pending stamps it `applied` with nothing written — the
pre-#612 parser sees no `- ` line — so re-stage or `mv` such a file aside
before a rollback. A zero-hit whose exact result is already present is
ALREADY APPLIED (a partial run converges on re-run); a STALE op names its two
closes, `promote-potholes.sh … --drop <op>` or `status: applied by-hand
<sha>`. The file is `git add`ed if new and committed with the operator's
identity (`-s`) as
`chore: promote pothole-register entries from #N`, scoped to that ONE path —
never through cleanup's own devdoc commit, which carries only the paths the
cleanup owns (#749, below). The staging file flips to `status: applied <sha>[,<sha>]`
(one sha per layer file committed). The drain pushes nothing; the devDoc sync at
the end of the same close carries its commits.

rc 3 is a DEFERRAL: cleanup warns, completes, and the file stays
`status: pending` — `promote-potholes.sh <project> --list-pending` lists the
backlog and `--apply` can be re-run by hand once the cause is fixed. Any
other non-zero rc dies AFTER the restore (tree on the base branch, step 24
unmarked, no devdoc commit; the failing layer is restored — a bootstrapped
file is removed outright — while an earlier layer's commit stands);
re-running cleanup is safe — `--check` passes on a pending file and
`--apply` is idempotent.

After the drain (applied, deferred or nothing staged), cleanup compares each private
register layer with its size ceiling, when one is set (#1359,
`docs/configuration.md`, "Templates"). For a layer above it, one warning says that a
curation is due and names `/devagent:curate`, the operator's command that drafts one
(#1360). That line is information for the operator: repeat it in your report, and do not
edit the register file in this session. A ceiling with an invalid value gets a warning that names its key. Neither
changes the close, and with no ceiling set nothing is printed.

## Precondition (#595) — the oneshot no-repo-diff boundary

On a **oneshot**-tier issue only — `cleanup.sh` reads the `Template:` header
itself, so every other tier pays one header read and never spawns the checker —
`${CLAUDE_PLUGIN_ROOT}/scripts/oneshot-zerodiff.sh <project> <issue>` runs
BEFORE the tree restore and refuses on two verdicts: `violated` (the tree
carries commits beyond `default_baseline`, and/or uncommitted paths) and
`indeterminate` (the tree is on another branch, the baseline does not resolve,
or the tree is unreadable — an unprovable invariant must not authorize
completion). The check measures whether the tree carries UNPUBLISHED CHANGE; it
cannot attribute that change to the issue, because the source tree is shared,
so the refusal lists what it found and asks the operator to judge. The routine
`indeterminate` is a shared tree left on a sibling issue's branch: check out
the base branch and re-run. The fix for `violated` is the escalation valve the
tier's own boundary paragraph names:
`revise.sh <project> <issue> --retier standard`, which appends the standard
rows and restarts the issue at draft (step 2). The escape seam is
`echo "<reason>" > <issue-dir>/.devagent-oneshot-ack`: that verdict
(`acknowledged`) completes, warns loudly, and leaves the reason in the issue dir
— a reviewed de-scoping, not a fix. The ack is per-issue and persistent: it is
only read on the oneshot path, so it silences every future revision of this
issue while it stays `oneshot` and is inert after a retier. An empty ack file
does not silence the check. Two documented limits: the measured tree is the
recorded `worktree_path` when one exists (the #571 contract every evidence
step shares), else `source_dir` — a linked worktree is `indeterminate` with a
remedy that names the tier, since the base branch cannot be checked out there;
and a checklist with no `Template:` header (pre-#537) reads as not-oneshot, so
the gate does not run — fail-open by decision, for backward compatibility.

## The tree restore refuses to overwrite an ignored file (#1075)

After the gates, when no worktree is recorded for the issue (next section),
cleanup checks out the base branch in `source_dir` with
`git checkout --no-overwrite-ignore`. The base branch is the last `/` segment
of `default_baseline`, for example `origin/master` → `master`. When the base
branch tracks a path that is an ignored, untracked file in the tree (for
example a `.env` that the issue stopped tracking and the operator recreated),
git refuses instead of overwriting it, even when the contents match, and names
the file. The close is not recorded: the tree stays where it was, the cleanup
row is not marked, and there is no devdoc commit and no state change.

The file is the operator's, and the step prints that rule after git's message
(git's own text says "move or remove them"): an agent must not move, delete or
overwrite it, but reports the path and stops. The operator moves it out of the
tree and re-runs `/devagent:cleanup`. The base branch tracks that path, so keep
the operator's copy elsewhere or under another name rather than putting it
back.

## An issue with a recorded worktree leaves `source_dir` alone (#944)

When `[context.<issue>].worktree_path` names a worktree, the issue's work was
never in `source_dir`, and another session may be using that tree. Cleanup then
does no checkout there, whether or not the worktree still exists. A path
that is `source_dir` itself counts as not recorded, so the base branch is
restored as above.

Cleanup never removes the worktree. It prints one warning with the branch
`source_dir` is on, the worktree's path, and what to do with it:

- git lists it, even if the directory is gone: the `git worktree remove` command
  to run. It has no `--force`, so git refuses while the tree holds unsaved work.
- it is a separate clone: delete the directory by hand once nothing in it is
  needed.
- git does not list it, or could not list the worktrees: check it by hand.

The log line names the path, because the close clears it from the state. A close
that fails keeps the record, so its re-run skips the checkout again. If the
state file cannot be read, cleanup stops before it changes anything.

Known limit: after a finished close the record is gone, so running cleanup
again on that issue checks out the base branch in `source_dir`.

## The devdoc commit (#749)

With `permissions.commit_devdoc = true`, cleanup commits ONLY the paths it
owns: the issue dir, plus `<devdoc_dir>/WBS.md` when it has changes (the WBS
reconcile's output, and a hand edit made since the last commit rides with
it). Both the `git add` and the `git commit` are pathspec-scoped, so another
issue's dir, a capture, a register layer file, or a path another session
staged is never carried — it stays exactly as it was. Read-only `git status`
calls run with `GIT_OPTIONAL_LOCKS=0`, so they never rewrite the index under
another session's commit. A `git status` that fails (a corrupt index, say)
leaves the close open: it is never read as "nothing to commit" (#1056). When
another git process holds the repository's `index.lock` for a moment, the add
and the commit are repeated for up to `DEVAGENT_DEVDOC_INDEX_WAIT_MS`
milliseconds (0-99999, default 3000, `0` = one attempt), after one
`waiting for …/index.lock` line; no other failure is repeated, and devagent
never removes an `index.lock`. A devDoc repository that is mid-merge
(`MERGE_HEAD` present) is refused by name: finish or abort the merge, then
re-run `/devagent:cleanup <project> <issue>`.

What cleanup does not own is REPORTED, never committed: before the commit it
prints one line counting the changed paths under `devdoc_dir` it left alone,
grouped into units (`Captures/<slug>/`, `<first directory>/`, or a top-level
file), naming the first five:
`cleanup: <N> unowned path(s) under <devdoc_dir> left uncommitted (not <issue>'s): …`.
Register layer files (the drain's to commit) and devagent's own `WBS.md`
lock and temp files are never listed, and with nothing unowned no line is
printed. The line is information unless a unit is stale: no file in it changed
in the last 7 days and it is not in flight (a capture without `filed.toml`, or
an issue dir with a `[context]` table, a parked entry, a `[pulled]` entry, or
the shared `active_issue`). Then it is a warning that names the stale units — commit or
remove them by hand. Cleanup never commits a capture: filing commits a filed
capture's folder and ship commits the issue folder first (#1055), so a stale
filed capture was edited after filing, filed with `commit_devdoc` off or with
no single owning project, filed before #1055, or its filing commit was skipped
(the filing printed a `devdoc commit … skipped` warning).

An issue pulled here and finished on another machine keeps its `[pulled]`
entry here, so its folder counts as in flight here, until cleanup runs here
or the entry is removed by hand. Cleanup is not a way to clear a stale record:
see `/devagent:launch`, "A stale record".

## Order, the repository lock, and a failed close (#749)

After the gates and the source-tree restore (or its skip, #944), cleanup runs in
this order:

- **The register drain** — under the devDoc repository lock (spec §3.3) when
  the staging file is pending, `commit_devdoc` is true and the devDoc is a git
  repository; the drain runs as a child that reuses cleanup's hold, so cleanup
  is the recorded holder of its layer commits. The lock is released after it.
- **The mark and the log line** — the cleanup row is marked done and logged
  (`tree restored; devdoc commit and state GC follow`, or, for an issue with a
  recorded worktree,
  `source tree not restored (recorded worktree <path>); devdoc commit and state GC follow`)
  BEFORE the commit, so the commit carries them.
- **The WBS reconcile** — unheld; `wbs update` takes the lock for its own
  write, after its tracker calls. The closing issue is still in the shared
  slot at this point, so cleanup passes `--skip-state-slot`: the auto-add
  candidate resolves as it always has at close (a pin still wins).
- **The devdoc commit and the state GC** — under the lock again: the
  register-layer lookup, the unowned report, the owned-path commit, then the
  state GC (the issue's context, displaced, parked and pulled entries in one
  transaction, #1155; the shared slot it owns). The lock
  is released before the devDoc sync.
- **The devDoc sync (#1148)** — with `commit_devdoc = true`, the devDoc in git
  and an `origin`: fetch, merge and push, with the network unlocked and one
  short hold of its own (below). The transcript archive then runs, unheld.
- **The efficiency review check (#1169)** — last, after the archive, unheld,
  whatever `commit_devdoc` is, with the id of the issue this close closed:
  `efficiency.sh <project> --due <issue>` (below).

No network call ever runs under the lock. With `commit_devdoc = false`, or a
devDoc outside git, cleanup takes no lock (the drain defers as before) and
runs the GC unheld.

A close that fails after the row is marked never reads as closed. A lock held
past `DEVAGENT_DEVDOC_LOCK_TIMEOUT` (its holder and the stale-lock remedy are
printed), a devDoc lock location that cannot be determined, a mid-merge
repository, a failing `git status`, a failing `git add`/`git commit` (another
writer's `index.lock` held past the bound above, a failing hook), or any other abort after the mark: the row goes back to `[~]`,
a `cleanup_open: NOT closed - <reason>` log line is appended, the issue's state
is kept (the GC runs only after the commit), and cleanup exits 1 with
`cleanup: <reason> - the cleanup step is left [~] …; fix the cause above and
re-run /devagent:cleanup <project> <issue>`. Under `--auto` that ends the
chain with the message last; the re-run picks the `[~]` row up. A failed close
is also not counted as completed by `/devagent:statusreport`. A failed
register drain is not such a close: it dies before the mark, as before. A
failed register-layer lookup no longer refuses the commit: it warns, the
commit still takes only the owned paths, and the unowned report may then list
a layer file.

One close can wait on the lock up to four times (hold 1, the reconcile's
write, hold 2, the devDoc sync's hold). All four share one deadline (spec
§3.3), so together they wait at most the bound. The bounded parts of a close
then stay inside a 120 s command timeout: 60 s of lock waits, 35 s of
devDoc sync (its 30 s default budget plus 5 s kill grace) and up to 12 s of
waits for `index.lock` (four at most, 3 s each: two register layers, the devdoc
commit and the sync's hold), which leaves 13 s for the WBS reconcile's tracker
calls; those are not bounded. A command
timeout that still kills a close after the mark (a forced kill skips the EXIT
trap) leaves the row `[x]` with nothing committed; re-run cleanup. The
efficiency review check comes after all of these and after the transcript
archive. It is bounded at 30 s where `timeout` exists and is not counted in
that sum: a command timeout that kills it leaves the close done, and only the
nudge is lost. When you run it yourself, give the Bash call a long timeout
(600000 ms).

## The devDoc sync (#1148)

When several machines commit to one devDoc repository and share it through its
`origin`, each must bring the others' commits in before it can push. At the end of every close with `commit_devdoc = true`, a devDoc in
git and an `origin`, cleanup syncs that repository with origin's branch of the
local branch's name (where `git push origin HEAD` went; `branch.<name>.merge`
is not read). It runs whether or not this close committed, so commits from
`statusreport.sh`, `promote-potholes.sh`, a hand commit or an earlier failed
sync go out too. With `commit_devdoc = false` or no `origin` nothing changes
and no network call runs. This is unrelated to `/devagent:sync`, which detects
merged MRs. Step 21 (`wbs update`) brings origin in first, without pushing, so the
reconcile edits origin's current `WBS.md`; cleanup's push then carries that
step's merge commit, if any (#1149, `commands/updatewbs.md`).

| Local branch compared with origin's | What the sync does |
|---|---|
| origin has no such branch | push HEAD as it is |
| the same | nothing (a lagging `origin/<branch>` ref catches up) |
| ahead only (merge commits included) | push HEAD as it is |
| behind only | fast-forward this machine; nothing to push |
| diverged | one merge commit of origin's branch into HEAD, authored and committed as `devagent <devagent@local>`, `devdoc: merge origin/<branch> into <branch> (<issue> cleanup)`; a `WBS.md`, `WBS-ownership.jsonl` or pothole register that git cannot merge as text is merged by entry first (#1365, below); move to it and push |

It merges, never rebases: devDoc records commit SHAs (`status: applied <sha>`),
and no existing commit is rewritten. The ask (`ls-remote`), the one-branch fetch
and the push run without the devDoc lock. One short hold covers the re-check,
the HEAD read, the merge (`merge-tree --write-tree` + `commit-tree`, so a
conflict is found before anything is written) and the move (`merge --ff-only
--no-autostash --no-overwrite-ignore`). The branch moves only from the HEAD the
sync read, and nothing local is lost whatever the git config: an edited,
staged, untracked or ignored file stays as it was.

**Merged by entry (#1365).** When the merge conflicts only in text, and only in
a project's `WBS.md`, its `WBS-ownership.jsonl` or a pothole register
(`templates/potholes.md`, at the top or under a project folder, when the
config names it as a layer), cleanup merges those files by entry instead of
refusing. It takes every such file changed on both sides, so a file git merged
cleanly is merged again by entry. The rules are fixed:

- A WBS row is one entry, keyed by its issue. A value only one side changed is
  taken. On a row both sides added, a group only one side holds is taken, and
  so is a value only one side holds when the rest of its group is equal (an
  `mr` beside equal `glyph` and `status_src`); a value both sides set
  differently follows the rules below or refuses.
- The status group is `glyph`, `status_src` and `mr`; it moves as a whole.
  The further-along glyph wins: `[x]` and `[-]` over `[~]` over `[ ]`.
  With equal glyphs, `status_src` decides: `tracker` > `checklist` > `mr` >
  absent.
- A real title beats the placeholder (the issue id), and the row stays under
  that side's epic.
- `depends_on` keeps what both sides kept, plus what either side added.
- A row moved, added or deleted on one side is placed by the sides' order.
  When both sides reordered one parent's rows, both sides' moves are kept if
  they moved different rows: a moved row goes right after the row it follows
  on the side that moved it, wherever that row ends up, so the result is the
  same on either machine. When both sides moved one row to different places,
  this machine's order is kept. Lines that both sides moved after the rows
  they each added there are written once, after the last of those rows; when
  those rows are not next to each other, when a side changed those lines, or
  when one side has them after two of its rows, it refuses.
- An ownership record changed on both sides takes the side that agrees with
  the merged row.
- Pothole entries added on either side are all kept, once each. An entry
  extended on both sides keeps both additions, with its citations last.

Anything else refuses as a conflict and changes nothing: another conflicted
file, two merge bases, a value no rule covers (`[x]` against `[-]`, two real
titles, two priorities, equal status with a different `mr`), an entry changed
on one side and deleted on the other, or a merged file that would add a parser
warning or a register violation. The refusal names the file, the entry and the
key, for example `merging origin/main conflicts in proj/WBS.md: Issue-1
priority: 'P1' here, 'P2' on origin/main (merge base: 'P3')`, and the remedy is
the hand merge, as before. A merger that runs past its 10-second bound on a
conflict refuses the same way, but its remedy is the next close, which tries
the merge by entry again. A file git merged cleanly whose entry merge refuses
keeps git's result, and the sync prints one info line naming the file and the
refusal.

A clean git merge is checked too: a `WBS.md` changed on both sides is merged
by entry, since git's text merge can leave a moved row twice. A file git merged
cleanly, here or beside a conflict, keeps git's result unless that result is
defective: read by the merger, it holds an issue on two rows, or rows, values
or parents other than the entry merge computed. So a clean merge that kept both
sides' moves stands. A file renamed or deleted on one side is left to git. If
the entry merge would refuse, the sync keeps git's result and prints one info
line naming the file and the refusal. If the merger fails, or runs past its
10-second bound, it keeps git's result and warns once (reason `entry-merge`),
naming the file and the exit code or the timeout; the merge still goes out.
Step 21 (`wbs update`) does this clean-merge check as well, but it refuses
every conflict as before. A merge commit whose tree the entry merge changed
has a second paragraph, `Merged by entry: <path>, <path>`.

**Refusals** name the reason and change nothing, with two exceptions. A push
refused or skipped after a merge leaves the merge commit on this machine for the
next close to push. And a commit that another process lands on the branch while
the move itself runs (a writer that does not take the devDoc lock) is refused as
"HEAD moved" but can leave origin's changes staged: the late commit is kept and
nothing local is lost, and the next close usually clears it, but if origin changes
one of those files first, that close names it as a file in the way. The refusals
are: a conflict (the paths; for a file merged by entry, the file, the entry and
the key no rule settles, #1365); files in the way of origin's changes (an edited
file, or a tracked file deleted without staging that origin still has: commit the
edits, or let the session that owns them close; an
untracked or ignored file: move it aside, since origin now tracks that path,
or let its session close); HEAD moved while the sync ran; a repository
mid-merge, -rebase, -cherry-pick or -revert (finish it, or let the session that
started it finish); a detached HEAD; no shared history with origin's branch;
another git process holding `index.lock` past `DEVAGENT_DEVDOC_INDEX_WAIT_MS`
(waited out first, before the move and at it, both within that one bound; the wait
spends no network budget, #1056); a failed fetch (git's exit code);
origin moved before or during the push (`fetch first`, `non-fast-forward`, or
another push winning origin's ref lock; never retried within the close); the
remote refused the push (its `remote:` lines quoted, control characters shown as
`?`); a git command that failed. **Skips** leave the next close to retry: a
busy devDoc lock (the wait is the rest of the close's shared lock deadline,
possibly one attempt), a lock location that cannot be determined, a spent time
budget, `timeout(1)` missing from PATH, or a temporary directory that could not
be created.
No remedy printed is destructive: none says to discard a file or to `add -f`.

On Windows a move can stop part-way when another program holds a file open,
and anywhere it can fail at its last step, the branch update, when another git
process holds the branch's ref lock (the index and tree have moved by then). The
sync undoes what the move wrote: it puts the index entries of the paths it
touched back to the old HEAD, then restores those paths from the index and
removes the ones it created, leaving alone a path whose staged content already
equalled origin's. The warning names a held path with git's own reason (for
example `WBS.md: Permission denied`); a path that could not be restored is named as
holding origin's content, not a local edit. When the only held file is one
origin deleted, git finishes the move: the sync still pushes and warns that the
file is now an untracked copy of the version in the old HEAD (nothing is lost;
delete it once access is fixed). A program that denies even reads can instead
make git see the held file as edited, when git must read it to trust it: the
sync then refuses before writing anything, naming that file as in the way (with
the "commit the edits" remedy, though nothing was edited); once the program
lets go, the next close goes through.

A failed or skipped sync prints ONE line:
`cleanup.sh: WARNING: devDoc sync <refused|skipped|finished> for <repo> (<branch>): <reason>. <N> commits not on origin/<branch>, … <next step>`
(`(detached HEAD)` and no count when HEAD has no branch). Cleanup still exits 0:
the issue is closed by then, and exit 1 means "not closed" to the re-run
contract. The lasting signal is `/devagent:status`'s not-pushed line for that
repository (spec §6.5).

The network calls share one budget, `DEVAGENT_DEVDOC_SYNC_SECS` (1-99999
seconds, default 30). Each call is bounded by what is left of it, measured
finer than whole seconds; lock waits do not spend it; no call starts with under
1 s left. A call that hits its bound gets 5 s more to exit, so allow the knob
plus 5 s (under bash older than 5 the clock is whole seconds and can overrun by
under 1 s). The same knob bounds step 21's sync (`commands/updatewbs.md`), as a
budget of its own.

## Transcript archive (#731)

When the global `[archive].transcripts_dir` is set, cleanup runs
`archive-transcripts.sh --if-configured` (in `scripts/`) beside the WBS reconcile: it
copies this machine's Claude Code transcripts (every session and everything
under its `subagents/`, workflow agents included) into
`<transcripts_dir>/<host_id>/<cwd-slug>/`, append-only, and prints one count
line (`new`, `grown`, `unchanged`, `diverged`, `excluded`; `unchanged` means the
content is unchanged, an mtime-only change included). It is non-fatal: a
refusal or a failed file prints `cleanup: transcript archive failed (non-fatal)`
and the close completes. With no `[archive]` table cleanup spawns nothing for
it. The first run over a large `~/.claude/projects` copies everything, so run
`scripts/archive-transcripts.sh` by hand once before relying on cleanup; later
runs cost one stat per unchanged file. The archive is as sensitive as
`~/.claude` (a transcript holds everything a session read): keep it on private
storage; a `transcripts_dir` inside a git work tree or inside
`~/.claude/projects` is refused. `cost-report --archive <transcripts_dir>` reads
it, every host partition at once, counting each API call once.

**Actuals rebuild (#735).** Inside the same `[archive]` gate, after the
archive run, cleanup checks the age of `<devagent_home>/actuals.json` (one
interpreter, no network). While it is a usable document, written by this
`actuals_version` and younger than `[archive].actuals_max_age_hours`
(default 24), cleanup says nothing. When it is older, missing or unusable,
or written by an older `actuals_version` (#1281), cleanup starts
`actuals.sh --if-stale` in the background, prints
`rebuilding actuals.json in the background (log:
<devagent_home>/actuals-rebuild.log)` and does not wait: a build makes one
milestones run per project (about a minute of tracker calls), longer than a
close may take. The background run is bounded (15 minutes where `timeout`
exists) and its pid is in `actuals-rebuild.pid`; a stale close that finds
it still running starts no second one (a pid file older than the bound is
ignored: its pid may have been reused). A refused `actuals_max_age_hours` or an
unreadable config prints `cleanup: actuals rebuild failed (non-fatal)` and the
close completes. A background build that fails says why in its log and
records its exit status in `actuals-rebuild.status`; the next close prints
`cleanup: the last actuals rebuild failed (exit N; log: …log.1)` (or `timed
out`) and keeps that log as `actuals-rebuild.log.1`, and a stale close starts
another. A build that wrote the file but lost a source the old file had (a
tracker outage: exit 4) is reported the same way at the next close, fresh or
not: `cleanup: the last actuals rebuild wrote actuals.json without a source the
file it replaced had (log: …log.1)`; that file stays until it ages out or
`/devagent:actuals` rebuilds it. Until a build succeeds the portfolio keeps reading the last
good file while it is under 7 days old, then reports it as unavailable
(`/devagent:actuals` runs a build by hand).

## Efficiency review due (#1169)

Last of all, cleanup runs `efficiency.sh <project> --due <issue>` (in
`scripts/`) with the id of the issue it closed, whatever `commit_devdoc` is.
It records the close in this host's list, the `[efficiency_closed_here]` table
of the project's state file in this host's devagent state directory, and drops
entries whose issue is no longer closed or was closed more than 30 days ago. It
then counts, for every configured project (only this one when a trust policy
is on this host), the listed issues that are still closed, were closed in the
last 30 days and are not covered by a closed efficiency review. A project is
due when that count reaches its `efficiency_review_every` (default 10; 0 turns
the line off, and closes are still recorded) or when one of those issues was
closed 21 or more days ago. For each project that is due it prints one line:

```
efficiency review due for <project>: <N> issue(s) closed on this host are not yet reviewed, the oldest <D> day(s) ago; run /devagent:efficiency <project>
```

with ` --last <N>` added when N is over ten, so the review window is at least
that wide. The review takes the newest uncovered closes with figures on this
host, from any host, so other hosts' closes can still push some of these out of
it. The key is set per project (`docs/configuration.md`). The line prints again
at every later close until a closed review covers those issues. An issue closed
here whose figures are only on another host stays counted until it is reviewed
there or is 30 days old: a review here cannot clear it. An issue id that is not
`Issue-N` or `Issue-Fork-N` (a JIRA key, another `dir_prefix`) is not recorded,
silently: no review can cover it. When nothing is due, the check prints no due
line and no warning of its own; the warning `/devagent:efficiency` gives for
another host's unreadable review file can still appear.

Each `efficiency review due for …` line (one per project that is due)
is information, not an instruction: repeat it word for word in your report,
and do not run the review for it. A warning from the check (a project it
could not count, a close it could not record, a trust refusal or try-later
from `efficiency.sh`) affects only the nudge: the close stands, and cleanup
is not re-run for it. When the check itself fails, cleanup prints
`cleanup: efficiency review check failed (exit N, non-fatal)`, or
`cleanup: efficiency review check timed out after 30 s (non-fatal)`, and
still exits 0.

!`bash "${CLAUDE_PLUGIN_ROOT}/scripts/cleanup.sh" $ARGUMENTS`
