# Changelog

All notable changes to devAgent are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

devAgent is released as tagged semver versions. `.claude-plugin/plugin.json`
carries the release `version` (the marketplace entry carries none — Claude
Code uses the plugin.json value when both are set, so a second copy can only
go stale). Each release is an annotated `devagent--v<version>` git tag created
with `claude plugin tag --push`, a dated section below, and a GitHub release
whose notes are that section. A marketplace install is pinned to the version
string and picks up the next release on `claude plugin update`. Until 1.0.0
the plugin was versioned by git commit SHA with no release cadence (#532,
ratified 2026-07-20 while the repository was private, re-taken at go-public);
the README's "Versioning & releases" section has the release procedure. A pull
request records its entry as a file in `changelog.d/` rather than editing
`## [Unreleased]` below (#1127); that README section says how, and each release
compiles the files into its dated section.

<!-- Editor note (#1002): a test reads this file. tests/lib/whats-new-check.py
     (run by tests/docs-site.bats) reads the "## [x.y.z]" section headings and
     dates, the "- **Added" / "- **Changed" bullet prefixes, and the issue
     numbers and keywords that docs-site/whats-new-sources.txt names, to tie
     each What's new item to the release that first added it. Rewording or
     reclassifying a released bullet can turn that test red. The checker reads
     only the dated sections here, never changelog.d/ or [Unreleased]; if
     released entries ever leave this file, the checker must follow. -->

## [Unreleased]

## [7.0.0] — 2027-01-02

A major release: some runs that passed or merged before now stop, and their
messages say what to do. `/devagent:mergemr` no longer merges a PR that is
behind the default branch (#1077). Preship fails an issue that owes an
operator check but has no merge gate for it (#911), and step 13's shellcheck
analyzer and preship refuse an analysis of the wrong tree (#689). A script run
from a linked worktree of one project while another project is active stops
with `SCOPE MISMATCH` (#658). To upgrade, update every machine that reads a
shared folder of disk issues together: an older plugin refuses an issue file
that holds the new `blocked_by` key (#1390). On a host with a trust policy,
add `claim = "<label>"` to the policy and create that label on the tracker
before the next pull, or every pull exits 9 (#719). `/devagent:ship` now needs
`timeout(1)`, and so do spike and branch when the baseline has a configured
remote (#1064, #843); on macOS, install GNU coreutils. Filing a capture now
passes the leak gate first, so a tracker your account does not own must be
listed in `auto_post_owners` (#968). Changed: the steps that write up finished
work hold their questions for the operator (#1340). Fixed: quality, redmr,
preship and the other model-run steps, and the shellcheck analyzer, work in
the issue's own worktree (#751, #689). Added: under a trust policy, pull
claims the issue on the tracker, so two workers never work the same one
(#719); merge gates hold a merge until an operator's check is met (#911);
step 13 also lints changed Python and shell scripts with no extension (#1066);
`/devagent:curate` drafts a smaller pothole register layer (#1360); and
`/devagent:devdoc-commit` commits the devDoc work nobody is editing (#1414).

- **Added: `/devagent:devdoc-commit` commits the devDoc work nobody is editing on this machine (#1414).** It lists every item with its age and what holds it, then commits each quiet one in a commit of its own; Claude may hold back one that looks unfinished, and says why. With your own `--hold <machine>:<item>` it commits the other quiet items at once, with no listing first. An item is quiet when nothing in it changed for 90 minutes: change that with `--quiet <minutes>` or `[defaults] devdoc_quiet_minutes`. Name an item with `--item <machine>:<item>` to commit it although it is held for being busy, large, or flagged for a key or a deletion. `scripts/devdoc-commit.sh --here --unattended` does the same from a scheduler, with no Claude session and no question. The exit status is 0 when it is done, 3 when something else was left, and 1 when the run failed. It never pushes.

- **Added: filing writes an issue's dependencies as native blocked-by links (#1390).** On GitHub and disk, `/devagent:file` links the new issue to each `Blocked by:` entry in the repo it files to. Entries it cannot link are filed as `Blocked by (not linked): …`, and `Not blocking:` lines move under `## Related`. Your `draft.md` is not changed.
  - On GitHub the account needs `TRIAGE` or above on the repo. With less, every entry stays as text and one line says why.
  - `filed.toml` records the state of each link under `[blocked_by]`. A link that fails never undoes the filing: retry it with `/devagent:file --links-only <slug>`. Filing the capture again names the links still to be written.
  - On GitLab, JIRA, a custom backend, and any host with a trust policy, every entry stays as text.

- **Changed (breaking): a disk issue file can hold a `blocked_by` key (#1390).** An older devagent refuses such a file, and its `issue-list` then fails for the whole folder. Update devagent on every machine that reads the folder before one of them files an issue with a dependency; to go back to an older version, remove the `blocked_by` lines first. A line of prose directly under a file's header that starts `blocked_by:` is now a fault: put a blank line above it.

- **Added: a script that commits the devDoc changes nobody is editing, on the machine where it runs (#1388).** `scripts/devdoc-commit-target.sh` groups the uncommitted changes into items (an issue folder, a capture, `WBS.md`, a pothole register) and makes one commit for each item no file of which was modified for the time you give. It holds back the rest and says why, in JSON records a program can read, and never pushes. It is made to be called by another program; the command that runs it is `/devagent:devdoc-commit` (#1414).

- **Added: devagent edits an issue's body without asking you first, and acts on your answer when an edit is held (#1374).** A step that has to correct a GitHub issue saves its body, edits a copy, has the change reviewed by a fresh subagent and sends it with `scripts/post.sh --kind edit-body`. `post.sh <project> <issue> --resume` now acts on your answer to a held edit as it does for a comment. It never writes over text that someone added after the step read the issue: such an edit is held again and you are asked. When an earlier attempt was never confirmed, that question says that the edit may already have been made. An edit whose stored copy of the old body is damaged is held with the new cause `base-damaged`. The new `scripts/post-draft.sh` writes the draft files, so that an unattended step is not stopped by a permission prompt, and tells a step that starts again whether its edit was already staged and where your answer to a declined one is. A step that wants to change acceptance criteria or scope still asks you before it does.

- **Fixed: the opt-in pre-push hook lints only the bats files a push changes (#1367).** It ran shellcheck over every tests/*.bats file on each push, which could take minutes. It now reads the changed files from the commits being pushed, and checks every file when it cannot tell what changed. CI still checks every file.

- **Changed: cleanup's devDoc sync merges `WBS.md`, ownership records and pothole registers by entry when only they conflict (#1365).** Before, any conflict in the devDoc merge refused and asked for a hand merge. Now, when the conflicted files are only a project's `WBS.md`, its `WBS-ownership.jsonl` or a pothole register, cleanup merges them row by row and entry by entry under fixed rules, and pushes. The further-along status wins (`[x]` and `[-]` over `[~]` over `[ ]`); with equal status, `status_src` decides (`tracker` > `checklist` > `mr` > absent), and `glyph`, `status_src` and `mr` move together. A real title beats the placeholder, on a row both sides added a value only one side holds is taken when the rest of its group agrees, rows both sides moved under one parent keep both sides' moves when they moved different rows, `depends_on` lists are joined, pothole entries added on both sides are all kept, and an ownership record follows its merged row. A value no rule covers, such as `[x]` against `[-]` or two priorities, still refuses, and the warning now names the file, the entry and the key. A clean git merge whose `WBS.md` changed on both sides is checked by entry too, at cleanup and at step 21: git's result is kept unless it holds an issue on two rows or rows the entry merge did not compute, and only then is it replaced, so a row moved on both sides is no longer left twice. When that check refuses, git's result is kept and one line says so. The merge commit then says `Merged by entry: <paths>`. Step 21 still refuses every conflict.

- **Fixed: a verified head now stays with its issue when you park it or pull another one (#1363).** The commit that a passing preship recorded, how it was recorded, and the commit a running preship is checking are now saved, restored and reset with their issue by park, pull, resume, switch and cleanup. Before, an issue that was verified and then parked could come back with another issue's commit; `/devagent:mergemr` then stopped at rule 11, named the wrong commit, and asked for a preship the issue had already passed. No wrong commit was merged. After the upgrade, an issue that an older version parked needs one new preship, and so does an issue that was active during the upgrade and already held another issue's commit. In a project that uses delta-mode preship, the first preship after a resume can now be a delta run.

- **Added: `/devagent:curate` drafts a smaller version of a pothole layer, and `/devagent:curate-apply` applies it (#1360).** The model proposes which entries of one private layer to merge, shorten or drop, towards the layer's ceiling or the numbers you give. A draft that loses a citation is refused. You read `draft.md`, then type the command it shows, with `--strike 2,5` to leave proposals out. The layer is changed and committed only then. A dropped lesson stays in the file, with its citations and the reason, where no reader loads it. Both commands are the operator's: the model cannot invoke them, and the apply refuses an unattended session.

- **Changed: cleanup and doctor name `/devagent:curate` when a pothole layer is over its ceiling (#1360).** An older devagent that shares a layer does not know the line of a dropped lesson: it defers its drain and says so until it is updated.

- **Added: a size ceiling for the pothole register's private layers (#1359).** Set `potholes_workflow_max_triggers` and `potholes_workflow_max_bytes` beside `potholes_workflow` for the shared layer, and `potholes_max_triggers` and `potholes_max_bytes` in `[project.<name>.paths]` for a project's own layer; each is optional. `/devagent:doctor` warns from 90% of a ceiling, and `/devagent:cleanup` says that a curation is due when a layer is above it. Nothing is refused: lessons are staged and applied as before. With no ceiling set, the one change is that doctor now shows each private layer's triggers and bytes. An invalid or misspelled ceiling key, or one in the wrong `paths` table, `[defaults]` or `[project.<name>]`, is a doctor FAIL.

- **Added: a pothole matcher agent, so the planner and the plan checker no longer carry the whole pothole register (#1358).** `/devagent:draft` and the first run of `/devagent:improve` now start `devagent:pothole-matcher`. It reads every page of the register and returns the entries that fit, and `pothole-pages.sh` checks its reply: a page left out or an entry that does not exist is refused. The plan and the report say so in one line, `Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>`. This needs no config and applies to every project: each draft and each first improve run starts one more agent, also where the register is small, and a new hook on Agent calls is always on. The hook refuses the planner and the plan checker every agent but the matcher and leaves every other caller alone. A failed match is tried once more; then improve stops with the reason, and a draft finishes with no matches listed. Where no agent can be started, the planner and the checker read the whole register themselves, as before. In the default permission mode Claude Code 2.1.358 asks you to approve the commands and file reads that follow the matcher's reply; auto mode does not ask. After the upgrade, restart running sessions: one started before it does not know the new agent.

- **Fixed: a plan check that read only part of the pothole register no longer passes as a full one (#1355).** The register is too large for one command result, so the plan checker often read part of it and said nothing. A separate agent now reads all of it (#1358), or, where no agent can be started, the checker and the planner are told how to; each writes one line that says how the register was checked, among them `Pothole register: read whole, <N> entries` and `Pothole register: not read whole: <reason>`. A first `/devagent:improve` report without that line is rejected. When the line says that the register was not read whole, improve stops before it records the run, and the next start runs a new first check; an unattended session leaves a STUCK with the reason. A plan drafted from a partial read marks its matches incomplete. Reports adopted before the upgrade still resume. After the upgrade, restart running sessions: one started before it still uses the old instructions, so a partial read may go unreported there, or its first improve report is rejected once, with a message that names the line.

- **Changed: `document`, `draftmr`, `impact` and `lessonslearned` hold their questions for the operator (#1340).** The steps that write up finished work now record a decision that only you can make as a question with options, as `draft` to `quality` have since #1339, so an unattended run no longer ends with the work done and not written up. `document` asks once about all the work that does not match the plan, and never about an unticked box. `draftmr` and `lessonslearned` save the old text beside the file before they replace it (new: `redraft.sh` `--file`). `impact` on an unmerged issue waits: it asks nothing, and `/devagent:sync` or a later run reopens the step. These steps no longer ask to be skipped: say so in the note.

- **Added: devagent acts on your answer to a comment it held (#1331).** When the leak gate refuses a tracker comment, `scripts/post.sh` asks you one question. `post.sh <project> <issue> --resume` now does what you answered, once: it sends the comment, closes it, or leaves the step to write it again. A comment whose send was cut short is never sent again unless you answer `resend`. improve, review and redmr run it when they start. The workflow's comments now all go through `post.sh`, each reviewed first by a fresh subagent with the new `redteam_post` template, and you are no longer asked before one is posted.

- **Fixed: a review or redmr round no longer names a commit its checker never read (#1315).** A commit made while review or redmr waits for an answer, or while its checker runs, is now read by a checker: the step moves the older report to `analysis/rejected/`, says so in the checklist's log, and runs a fresh check. An answer about the dropped report is not used again, so the same question can come again. An empty commit, or one that changes only the devdoc, drops nothing. The step makes this check through `scripts/redraft.sh --dispatching` and `--held`; `scripts/checklist-round.sh record`, run by hand, does not. `scripts/redraft.sh` now also ignores an exported `GIT_DIR` and its siblings in every mode, and the status report no longer counts a set-aside report as a lint reject.

- **Changed: `where`, `next` and the checklist commands start fewer processes (#1290).** The readers of a checklist, a STUCK file and a question record no longer start `awk` or `sed`. With one active issue, `/devagent:where` and `/devagent:next` go from 6 and 5 `awk` starts to none, which matters most under Git Bash, where each start is slow. There, the commands still load a checklist of 128 lines or more with `awk`, because Git Bash's bash reads a long file slowly. What they print is unchanged, except as listed here.
  - **Fixed:** the session-start report could name the wrong step for a question whose `Step:` line does not have exactly two words. It now names the step `/devagent:where` names.
  - A checklist that exists but cannot be read now gives one `checklist.sh: cannot read <path>` line instead of `awk`'s error.
  - `gawk`'s "Invalid multibyte data" warnings no longer appear.

- **Fixed: `/devagent:resume` and `/devagent:pull` no longer park or displace an active issue that is quarantined (#1280).** Both used to list the held issue as displaced work, and pull told you to resume it, which the quarantine guard then refused. They now refuse with exit 11 and name the held issue, as `/devagent:switch` already did. This is the first time pull exits 11: from pull it is always about the project's active issue, not the ticket, so a polling consumer must not skip the ticket (`commands/pull.md` has the action). Under a trust policy the refusal does what every guarded command's does: it writes the held issue's marker, puts a missing quarantine label back on the tracker and empties the active slot. Each such pull or resume there makes one more tracker read, for the active issue, and exits 10 if that issue cannot be read (11, with the slot kept, if it already has a marker), or 9 when its backend has no `events`. With no trust policy the tracker is never read, so the hold lasts until the issue's `QUARANTINE` file is gone. A session pinned with `DEVAGENT_ACTIVE_ISSUE` to the issue being pulled or resumed skips the check.

- **Fixed: a bare step command no longer acts on a quarantined issue that a finished cleanup left behind (#1277).** After `cleanup`, the project has no active issue but its state still names the last issue's folder. A bare `/devagent:stuck` or `/devagent:unstuck` there wrote into that folder even when the issue was quarantined, and so did a bare `/devagent:revise` when no other issue was in progress. Commands run with no issue in that state now exit 11 and name the held issue. The check reads the `QUARANTINE` file only, so a quarantine label that exists only on the tracker is not seen here. `/devagent:pull`, `/devagent:resume` and `/devagent:switch` still take you to another issue.

- **Added: a capture states its dependencies in a checked block (#1105).** The issue templates carry a `## Dependencies` block: `Blocked by:` with `none` or a list of issues, and an optional `Not blocking:` with a reason for each. `/devagent:capture` and `/devagent:scaffold` fill it, `/devagent:redissue` checks it, and `/devagent:file` refuses a block that is unfilled or malformed before it creates anything.
  - **An unfiled capture may need an edit.** One that already has other text under `## Dependencies` is refused until you correct it: put a bullet list's entries on the `Blocked by:` line, separated by commas. A draft from `/devagent:reap` or a template keeps the placeholder until you fill it. After the edit, run `/devagent:redissue` again.
  - **An unfiled issue capture with no block needs one before its next review.** `/devagent:file` itself only warns, but `/devagent:redissue` counts the missing block as Blocking, and a review with a Blocking finding holds the filing. A capture whose current review predates this change is still filed, with the warning. An epic needs no block.
  - **If your project has its own issue templates,** add the `## Dependencies` section to them.
  - **A project's own `redteam_issue` prompt gets neither new check.** Copy them from `templates/redteam_issue_shared.md` and `redteam_issue_standard.md` if you want them.
  - A `capture:<slug>` entry, for a sibling that is not filed yet, is refused until #1391. Name the sibling in prose.

- **Added: `/devagent:depends check <issue>` says whether an issue's recorded dependencies are satisfied (#1092).** It prints one tab-separated row per dependency (`satisfied`, `waiting` or `unknown`, with the reason), writes nothing, and exits 0 only when every row is `satisfied`, else 3. The answer is the one step 20 (`/devagent:mergemr`) uses before a merge, from the same code, so a tool that queues issues no longer needs its own copy of that rule. `commands/depends.md` lists every row, reason and exit code. `/devagent:mergemr` decides as before, with the one exception below.

- **Fixed: `/devagent:mergemr` no longer ends without a word when a recorded dependency is not a valid issue id (#1092).** `/devagent:depends` records any word, a URL included. The merge step then exited 1 with no message. It now waits and names the dependency.

- **Changed: a CI hold at step 19 exits `ci-hold` (17), not 1 (#1086).** `mergetoall`, and the `/devagent:next` that dispatched it, exit it while the MR's CI is pending, unreadable, or has reported no checks inside the grace period. Every other failure keeps its exit code (1 for red CI and for a branch that is not the MR head), and the message is the same, so a launcher that matches the text keeps working. The code is in the exit table in `commands/pull.md`.

- **Fixed: step 19 no longer merges the branch of an MR that was closed unmerged (#1086).** It squashed the rejected branch into `all_prs_branch` and printed no CI line. It now merges nothing, marks its row `[!]` with the reason in `STUCK`, and exits 1. If you reopen the PR, run `/devagent:unstuck` and re-run the step; to close out an abandoned one, run `/devagent:unstuck` and mark the step `[-]`.

- **Fixed: a phase break before step 19 or 20 prints the MR's CI line (#1086).** With `mergetoall` or `mergemr` in `phase_breaks`, the command that stopped there printed none. A merged or closed MR still prints none there, as at every other step. The line only reports, even under `ci_gate = "block"`. A misspelled `ci_gate` now stops such a break with exit 1, as it already did at every other step after ship.

- **Changed (breaking): step 20 no longer merges a PR that is behind the default branch (#1077).** Before, `/devagent:mergemr` merged on green checks even when another PR had landed since they ran, so it could merge a combination that nothing had tested. Such runs merged before; they now stop.
  - When the PR head does not contain the default branch's current tip, the step marks its row `[!]` at rule 14, before the CI verdict, and names the tip and how many commits the head lacks. Merge the base forward, run `rebaseline.sh`, run the suite and stamp the evidence, push, then run `/devagent:preship`, which clears the stop.
  - When several issues ship in parallel, a PR is often behind by the time it merges, and each stop costs that round. With `[project.<name>.merge_forward] verify = "ci"`, `preship-verified-head.sh forward` clears the stop too when it accepts the merge-forward: no suite run or preship then, and the head merges only on green CI. There is no setting to turn the check off.
  - When GitHub cannot be asked, or its answer is not understood, the step waits (`[?]`) and does not merge.
  - Two cases are not covered. A PR already handed to GitHub's auto-merge or a merge queue is left to GitHub. A base that moves in the moment between this check and the merge call is not seen; GitHub's "require branches to be up to date" rule closes that gap.
  - On a repository with a required merge queue, a PR that is behind stops before the step can put it in the queue.
  - The GitHub code backend has a new optional verb for the check, `mr-behind`. Other forges are unchanged, since the step never merges there.

- **Added: with `analyze = "shellcheck"`, step 13 also lints changed Python, checks bats files for SC2314, and covers shell scripts that have no extension (#1066).** The same rule holds for all of them: only a finding on a changed line, or in an untracked file, is NEW, and findings never fail the step.
  - Changed `*.py` files go through `flake8 --max-line-length=90`, together with the project's own flake8 settings. flake8 is optional and is looked up on PATH only. Without it the step still passes, and the artifact, the log line and the MR's Evidence block say that Python was not linted.
  - Changed `*.bats` files get a second pass for SC2314 (a bare `!` that cannot fail a test), which the analyzer's severity cutoff used to hide until CI failed on it.
  - A changed file with no extension is checked when its first line is a `#!` for `sh`, `bash` or `bats`.
  - A flake8 or SC2314 run that breaks is a failed scan: no counts are written, step 13 stays open, and the message says how to fix it.

- **Fixed: ship and mergetoall no longer wait for ever on a push or a code-backend call (#1064).** Each call has a time limit, in seconds: `DEVAGENT_SHIP_READ_SECS` (20) for each stacked-parent read, `DEVAGENT_SHIP_PUSH_SECS` (420) for each push with its pre-push hook, `DEVAGENT_SHIP_CREATE_SECS` (120) for opening the PR, and `DEVAGENT_MERGETOALL_PUSH_SECS` (420) for the opt-in `all_prs_auto_push` push. A message names the call that timed out; after a timed-out PR creation it also says that the PR may exist and how to check.

- **Changed: `/devagent:ship` needs `timeout(1)` and refuses without it (#1064).** macOS has none by default; install GNU coreutils. Ship's and mergetoall's pushes also no longer prompt for a credential, an ssh passphrase or a host key, even at a terminal: load the key or the credential helper first. Ctrl-C during one of these calls takes effect when the call returns: both scripts then exit 130, which stops a `/devagent:next --auto` chain, and a PR that was already opened is recorded first, however often Ctrl-C is pressed. For that, ship now records the PR before it fires the `on_ship` transition, not after.

- **Fixed: a failing git status or a briefly held index.lock no longer loses or fails a devDoc commit (#1056).** Every commit devagent makes in the devDoc repository now goes through one function.
  - A `git status` that fails, for example on a corrupt index, used to read as "nothing to commit": cleanup closed the issue with its folder uncommitted, and `/devagent:statusreport` moved its pin over an uncommitted report. Now cleanup leaves the close open and `statusreport` exits non-zero with the pin unchanged, each naming the failure. If the failure persists, every close stops there, `--auto` chains included, until the repository is repaired.
  - When another git process, such as an IDE, holds the repository's `index.lock` for a moment, cleanup, `statusreport`, the promotion of pothole entries, filing, ship, `/devagent:efficiency --close` and the devDoc sync now wait for it instead of failing or refusing. The wait is at most `DEVAGENT_DEVDOC_INDEX_WAIT_MS` milliseconds (default 3000, `0` for one attempt). Past it they fail as before, cleanup, `statusreport` and the promotion with a message that names the lock. No other failure is repeated, and devagent never removes an `index.lock`. The sync also no longer resets the index entries of a conflicted merge that another process has in progress.
  - A promotion that could not add a new register file left it behind, and the next promotion refused it as untracked. The file is now removed. On Windows, a register whose folder is configured in another letter case than the one on disk is now checked for uncommitted edits and committed; before, the check saw nothing and the commit failed. The file name itself must still match.

- **Changed: under a trust policy, two gaps in a custom backend now give a different exit code (#1048).** A backend with no `state-exists` verb stops `/devagent:pull` with exit 9 (the host needs fixing), not 10 (retry later). A backend whose `events` output holds no `created` record stops every guarded command with exit 10. The shipped GitHub backend has both.

- **Fixed: a tracker history with no `created` record no longer lets a quarantined issue run (#1048).** Under a trust policy, a backend whose `events` verb exited 0 but printed only malformed lines read as "not quarantined", and the step ran. A history with no `created` record now counts as a failed read: exit 10 (`(exit parse)`), or the quarantine refusal when the issue is already marked, with no change to the label or the marker. A read that holds a good `created` record and drops a malformed quarantine record is not caught yet.

- **Fixed: `/devagent:pull` names the right verb when it cannot check the quarantine label (#1048).** Under a trust policy, a backend with no `state-exists` verb (exit 2 or 78) was reported as `events ... could not run` with exit 10, so a poller retried for ever. It is now a host refusal, exit 9, that names `state-exists`. Any other failure of the check still exits 10 and names `state-exists` too.

- **Fixed: a release is honoured even when devagent could not re-apply the quarantine label first (#1048).** When a worker had removed the label and putting it back failed, the local marker forgot which quarantine it recorded. A trusted approver's later release was then refused once, and the label had to be removed a second time. The marker now keeps the outstanding quarantine.

- **Fixed: the quarantine message always comes first on stderr (#1048).** When the label write failed, its warning was printed above the fixed five-line message. It now follows it.

- **Fixed: a `QUARANTINE` directory in an issue's folder no longer collects a temp file on every command (#1048).** Under a trust policy, the marker file could not replace a directory of that name, so each guarded command dropped one more file into it. An empty directory, or one that holds only those files, is now replaced by the marker. Any other directory loses only those files and is named in a warning. The issue stays held in every case.

- **Fixed: a parked issue that a release brings back no longer reads as parked (#1048).** When a quarantined issue had been parked, `/devagent:pull` made it active again after its release but left its checklist row at `[P]`. The row now returns to `[~]` and the un-park is logged, as `/devagent:resume` does. If the changed text marks the issue STUCK, the row reads `[!]` instead.

- **Added: under Git Bash on Windows, what an unattended wrapped command leaves inside WSL is ended (#974).** Before, a process that a stopped or finished step had started through `wsl.exe` could run on in the distro.
  - A command run under `libexec/long-run.sh` in an unattended session, with a known project and issue, is now registered on Git Bash too. What it leaves in any running distro is ended when it exits, when the wrapper is told to stop, and when the wrapper is killed: a small detached process watches for that, because Claude Code's stop runs no trap there.
  - `watchdog.sh fire` does the same for a killed session and lists each run under `WSL parts:` in STUCK. It exits 4 when a process survived or a distro could not be scanned. It can now take about 45 s on Git Bash; the 60 s a launcher allows it still holds.
  - Each such command takes about 1.4 s longer than before. Attended sessions are not slowed.
  - The scan runs as root inside the distro and signals only processes that list the run's own token. The new key `watchdog_wsl_exclude` in `[defaults]` lists distros that are never scanned; `"*"` turns the scan off. A distro without `python3` belongs there: until it is listed, a run counts as survived while that distro is up.
  - `/devagent:doctor` checks the new key and warns about registered Git Bash runs whose wrapper is gone.
  - The command's native Windows processes are still not ended (#975).

- **Changed: a capture is filed only after the leak gate passes (#968).** `/devagent:file` and `/devagent:crrf` check the tracker's owner, the private-names denylist and the red-team review of the draft before they create the issue. A cause left standing exits `leak-held` with a remedy and creates nothing; the verdicts go to `Captures/<slug>/gate.log`.
  - **The tracker's owner.** The check applies also when you run `/devagent:crrf` yourself.
    A GitHub tracker your account owns passes; list any other owner in
    `auto_post_owners`. GitLab and JIRA trackers need an `auto_post_owners` entry,
    because devagent cannot ask those who the account is. On GitHub,
    when `whoami` fails, the filing is refused unless the owner is listed.
    A custom backend cannot be listed, so unattended filing there is not supported.
  - **The private-names denylist.** `~/.config/denylist.txt` by default,
    one name per line. With no denylist, `/devagent:crrf` cannot file, and
    `/devagent:file` needs `--yes`; an empty denylist blocks even `--yes`.
    A placeholder entry is enough if you have no name to hold back.
  - **The review.** `/devagent:redissue` stamps `redteam.md` with a hash of the
    draft it read, and an edit after that needs a new run (the epic's URL on the
    `Parent epic:` line is the one exception). A `redteam.md`
    written before this change needs a fresh `/devagent:redissue`.
  - **What `--yes` overrides.** A missing, stale or Blocking review, an owner that
    is not yours, and a machine with no denylist. Every other cause is final, and
    with a trust policy in scope every cause is final. In a session marked
    unattended every cause is final too.
  - **Disk projects.** A capture filed to the plugin's own disk folder skips the
    leak gate, because nothing leaves the machine. So
    an issue published from there later was never checked at filing.
  - **New commands.** `scripts/capture/stamp-review.sh` writes the review's hash line, and `post-gate.sh denylist-paths` prints the recorded and the current denylist path.

- **Added: `scripts/post.sh --kind edit-body` replaces a GitHub issue's body after the leak gate passes (#967).** Save the body with the new `github.sh issue-body <repo> <num>`, edit a copy, have it reviewed, and give the saved file as `--base`. The edit is held as `body-changed`, and nothing is written, when someone changed the issue in the meantime. A private name that the body already held does not block the edit; a line the edit adds is checked. A new body with no text is refused, because it would clear the issue. Under a trust policy that covers the repository both commands refuse.

- **Added: `/devagent:crrf --follow-up <slug>` files one recorded draft without asking, or holds it with one question (#928).** It red-teams the draft, revises it and files the text that got `Verdict: ship`, after at most three red-team runs. It asks you when there is no ship verdict by then, when a finding says the draft is a duplicate or should not exist, when the verdict is `split`, when the draft is an epic, when there is no tracker to file to, and when the filing is refused. You can grant one more run, let it go on, file it yourself or drop it. Everything it decides is read from the capture's folder by the new `scripts/capture/crrf-run.sh`, so a run that was cut off is taken up where it stopped, and no issue is filed twice. In a project that files to its fork first, with a code host that is not `local`, it never files upstream. No workflow step calls it yet: that comes with #1474 and #1475.

- **Added: `promote-potholes.sh <project> --check-curation` checks a hand edit of a pothole register layer (#912).** It compares the layer file with a committed version (`--base`, default `HEAD`; `--to`, default the working tree). It exits 1 and names each citation that was lost, each plugin seed entry whose copy in the layer was edited or deleted, and each break of the file format. It prints bullet counts per section before and after, and writes nothing. It needs git 2.30 or later.

- **Added: an operator's check that is still owed now holds the merge (#911).** Write it in the issue's `mr.md`, under `## Merge gates`, as `- open: <check>`. `mergemr` then waits `[?]` with `merge gate open: <check>`, whatever `merge_mr` says, until you change the line to `- met: <check> — <evidence>` or `- waived: <check> — <reason>`. When the step may merge, it first turns off an auto-merge armed on the PR. `draftmr` writes the open lines, also for a merge condition set in the plan or in your recorded answers, and carries existing lines forward. An agent never flips a line. Where `mergemr` tells you to merge by hand, the message names the open gate. If the PR is merged elsewhere while a gate is open, the log says so. A comment or code fence left open anywhere in `mr.md` also waits, with or without the section, because a gate below it could not be seen. A mention of a merge gate in prose does not hold the merge.

- **Changed (breaking): preship fails an issue that owes an operator check and has no merge gate for it (#911).** This applies to projects that never wrote a gate, and to an issue already shipped but not merged when preship runs on it again: add the line that the message names. An `mr.md` that already has a `## Merge gates` heading over free text now waits at `mergemr` as unreadable; rewrite each line in one of the three forms. A preship report without the new section 6 is still recorded as a pass. The check that decides whether `mr.md` mentions a merge gate, for `preship-verified-head.sh forward`, delta preship and rule 14's short remedy, now skips closed HTML comments and code fences, so a mention there no longer refuses them. A `## Merge gates` section does refuse them, even when every gate is met.

- **Fixed: the draft, spike, branch, ship and mergetoall steps no longer wait for ever on a git fetch (#843).** The fetch of the baseline or base branch has a time limit, `DEVAGENT_FETCH_TIMEOUT` seconds (30), so an unattended chain cannot hang there. A failed fetch now quotes git's own message, in the suite runner's freshness check and the devDoc sync line too, so a held ref lock or an old git no longer looks like a network failure. A credential prompt that git could not show reads as an authentication failure.

- **Changed: the spike and branch steps need `timeout(1)` when the baseline has a configured remote, and no longer prompt for a credential (#843).** Load the credential helper or the ssh key first. `DEVAGENT_FETCH_TIMEOUT` now covers the fetches of all five steps, and a value that is not a positive integer stops each one before its fetch; raise it if a healthy fetch needs more than 30 seconds. When the fetch fails and the clone already has the baseline ref, both steps still use the last-known commit, but now warn, with git's message and the commit used, unless the remote confirms that commit as current; the branch step also prints how to pick up newer commits, or, for a `.devagent-baseline` ref or a separate clone, how to compare.

- **Fixed: ship's dependency warning asks the forge, so a merged dependency no longer warns (#828).** Before, `/devagent:ship` warned about every recorded dependency, merged or not, and `--strict-deps` could never pass once an issue had one. Now ship is silent when each dependency is satisfied, by the same rule as the merge step and `/devagent:depends check`. Otherwise it names each dependency that is not satisfied, or that it could not read, with the reason, for example `Issue-3 (PR open)`.
  - A dependency closed as not planned still warns, as the merge step still waits for it.
  - On a code backend other than GitHub every recorded dependency warns, and `--strict-deps` stops ship, because dependencies are decided on GitHub only.
  - A dependency file that ship cannot read now warns, or stops ship under `--strict-deps`. Before, it passed as "no dependencies".
  - `DEVAGENT_MERGEMR_READ_SECS` (20 s) bounds each of these reads. An issue with no recorded dependency makes none.

- **Fixed: the model-run steps work in the issue's own tree, against its own baseline (#751).** Quality, redmr, preship, review, implement, document, draft and the dispatched checkers were told to work in `source_dir`, or to read the branch and the baseline from the top of the project's state file. For an issue worked in a worktree, or in a session pinned to one issue while another is active, that is another tree or another issue's baseline. Quality could find no change in a clean `source_dir` and skip itself. These runs passed before and stop now:
  - A step whose issue has a finished branch step and no recorded branch or baseline stops, and names the command that repairs it.
  - A step whose issue's recorded worktree is gone stops. It never falls back to `source_dir`.
  - Quality stops when git cannot read the baseline, or when the tree is on another branch. It read both as "no change" before.
  - Implement, quality, document, review, redmr and preship stop when the issue's branch row is there and not `[x]`, a hand-skipped `[-]` row included. Run `/devagent:branch`.

- **Added: `scripts/issue-context.sh <project> <Issue-N>` (#751).** It prints four lines for that issue, `tree=`, `branch=`, `baseline_sha=` and `pending_comments_file=`, and writes nothing. Before the branch step the branch and the baseline are empty, exit 0. Exit 1 means the issue or its tree could not be resolved, 2 is a usage error, and 3 means the branch step is done and a value is missing. `redraft.sh <project> <issue> --clear-comments` clears that issue's pending review comments and leaves every other issue's alone.

- **Added: under a trust policy, `pull` claims the issue on the tracker, so two workers never work the same one (#719).** Before, two workers pulling at the same time could both start.
  - Pull puts the policy's `claim` label on the issue, then reads the tracker's history back. It goes on only when that history shows this worker as the first to hold it. The loser exits 8 with nothing written.
  - Pull also exits 8, before it fetches anything, for an issue that another worker holds, that is closed, that is in one of the policy's `later_stages`, or that is assigned to another worker.
  - **Before the next pull on a host with a policy:** add `claim = "<label>"` to the policy and create that label on the tracker. Without them every pull exits 9. Do not reuse a label that the project maps to a stage, such as its `on_draft_start` label: pull refuses it.
  - **Every worker host on one queue needs the same** `worker_identities`, `trusted_approvers`, `claim` and `later_stages`. Until now a host did not have to list the other workers.
  - An issue already in work has no claim yet; its next pull makes one. If it is in one of the `later_stages`, a person must first move it out.
  - A claim label that a person put on, or a worker the host's policy does not list, refuses every other worker. If it is not another host's claim, remove it to free the issue. A trusted approver releases a stale claim the same way.
  - **A policy that loaded before can now be refused.** `claim` may not equal `quarantine`, `in_progress` or a name in `later_stages`, and may not hold a comma. Such a policy stops every command that reads it with exit 9, not only pull.
  - With the claim, pull also fires `on_draft_start` for an issue whose work has not begun, so the board shows that it did. `fork_only` skips that move, not the claim label.
  - GitHub only until #900. With no trust policy nothing changes.

- **Fixed: preship refuses an MR body that hides a suite run in which file modes were not exercised (#697).** When the newest suite record says `file_modes: no-op` (the suite ran where `chmod` does nothing), the MR's Evidence block must now carry that record's `platform:` line, whether or not the project declares `evidence_platforms`. Before, a block without the line passed, and so did an `mr.md` with no Evidence block at all. A run that did exercise file modes, and a tree with no suite, are judged as before.
  - Migration: paste the record's `platform:` line into the Evidence block, or let `scripts/evidence-stamp.sh` write it. When the record has no `platform:` line, first re-run `scripts/run-suite.sh` with this plugin's scripts.

- **Fixed: the shellcheck analyzer no longer loses findings to file names, locales or git settings (#695).** A name the locale could not print stopped shellcheck part-way, and the artifact still read as a complete scan; a name re-encoded by a Windows code page, or holding a quote, a backslash or a tab, lost its findings; and a user's colour, external-diff or hunk settings, `GIT_DIFF_OPTS` or a `-diff` attribute could make new findings count as old, or old ones as new. Every finding is now attributed to its file, or the step fails and the artifact says why: `output unreadable` or `output names a missing file`. An `-f` in `SHELLCHECK_OPTS` now stops the step; drop it. With `-a` there, a finding in a sourced file counts once for each spelling of its path, not once for each file that sources it.

- **Fixed: preship no longer passes a shellcheck scan that failed or was cut short (#692).** The newest `analysis/<date>-shellcheck.txt` now has to be a completed scan, with or without an `## Evidence` block in the MR body, and an older clean artifact does not stand in for it. Before, preship passed it, at most with a warning. To clear the refusal, re-run `/devagent:analyze`; or set `analyze = "none"` for a project that should not be analyzed, which turns the refusal into a warning (first remove that artifact's `analyzer:` line from the MR body). Step 14 stops on such an artifact too, and never quotes an older one's counts. A finding in a file whose name starts with `analyzer:` is no longer read as a version stamp.

- **Fixed: a failed re-run of step 13 no longer leaves the step marked done (#692).** When the analyzer fails, under the `shellcheck` or the `cmake` family, `/devagent:analyze` puts the step back to `[ ]` and logs one line; a step marked `[!]` stays that way for `/devagent:unstuck`. A shellcheck scan that dies part-way now leaves `shellcheck: aborted (<stage>)` in its artifact, and the error names that file. Ctrl-C still leaves the step's mark as it was, but preship refuses the unfinished artifact. An `analyze` key that is set but cannot be read, such as a table, now stops the step; before, it ran the `cmake` family.

- **Changed (breaking): step 13's shellcheck analyzer and preship refuse an analysis of the wrong tree (#689).** These runs passed before:
  - With no worktree recorded for the issue, running the analyzer from inside another checkout of the same project (a linked worktree or a second clone) stops with `TREE MISMATCH` and writes no artifact. Run it from the measured tree, or allow one call with `DEVAGENT_TREE_GUARD_OVERRIDE=1`.
  - The analyzer also stops when the recorded worktree is gone, or when git cannot name the tree's commit or branch.
  - Preship fails a stamped shellcheck artifact whose `branch:` is not the issue's recorded branch, a detached HEAD included, and one it cannot check because no branch is recorded. Deleting the `## Evidence` block does not avoid this. With no Evidence block it also fails when it cannot read the newest shellcheck artifact. Check out the issue's branch and re-run `/devagent:analyze`.
  - An artifact with none of the three lines, such as one an older version wrote, is not checked.

- **Fixed: the shellcheck analyzer measures the issue's own worktree (#689).** It read `source_dir` whatever tree the issue was worked in, so an issue in a worktree got `NEW findings: 0` from a checkout holding none of its changes. Its artifact header now names what it measured, in `head: <sha>  dirty: yes|no`, `tree: <path>` and `branch: <branch>` lines before `scope:`, and preship warns when that commit is no longer HEAD. An analysis that cannot enter the tree now reads `shellcheck: not run (cd into the measured tree failed)`, where it named `source_dir` before. The `cmake` analyzers still measure `source_dir` (#921).

- **Changed (breaking): a script run from a linked git worktree of one project while another project is active now stops with `SCOPE MISMATCH` (#658).** These runs passed before, with a warning that the scope could not be cross-checked, and acted on the other project. Pass the project, or move the pointer with `/devagent:use <project>`.
  - A worktree is recognised at any path, by the repository it shares with the project's `source_dir`. From a worktree of the active project the warning is gone, and the check no longer reads every configured project.
  - When git cannot answer for the worktree (its main repository is gone, or git refuses the directory as unsafe), the script still warns and goes on.
  - The check that refuses evidence from the wrong checkout (`TREE MISMATCH`) no longer follows an exported `GIT_DIR` or the other git variables that name a repository, nor `CDPATH`. Only the check changes: the scripts it protects still follow an exported `GIT_DIR` when they read the commit.
  - One case is weaker: when two configured projects are checkouts of one repository, a run from one project's `source_dir`, when that is a linked worktree, is now allowed silently while the other project is active. Before, it was refused. Nothing detects such a config.

## [6.0.0] — 2026-12-24

A major release: step 8 (`/devagent:branch`) no longer falls back to
`source_dir` when an issue has a recorded worktree (#944). To upgrade, look at
each open issue whose `worktree_path` is recorded: `branch` now refuses a
worktree that is gone, has uncommitted or untracked files, or is on another
branch, and refuses to cut the branch when no baseline resolves. Its message
prints what to do. An issue with no recorded worktree works as before. Update
every machine that shares an actuals file: a plugin older than this one reads
the new `actuals_version` 1.2 as unusable (#1343). Changed:
scope holds an oversized issue on a split question instead of halting (#1318);
the planning and build steps hold their questions for the operator (#1339);
preship's verified head is recorded only from a passing report (#1062); and on
Linux, what an unattended wrapped command leaves running is ended (#973).
Added: `/devagent:questions` answers every held question in one session
(#1334); a project can opt in to re-verifying only what changed since the last
passing preship (#1241); `scripts/post.sh` posts a tracker comment after the
leak gate (#927); and portfolio schemas 1.7 and 1.8 carry the actuals' sources
and hosts (#1272) and each issue's busy and waiting spans (#1343).

- **Added: the actuals document says when each issue was worked on and when it waited for the operator (#1343).** `actuals_version` is now 1.2 and the portfolio schema 1.8.
  - Each issue row's `time.spans` has two lists of start and end times in UTC, `busy` and `waiting`, and each span names its machine. A wait shorter than three minutes is left out. `commands/actuals.md` lists what starts and ends a wait and what leaves none.
  - A milestone row keeps `step` and `revision` when `milestones.sh` gives them, so a reader can tell which step finished.
  - `cost-report` prints what it printed before.
  - The portfolio still accepts a 1.0 or 1.1 actuals file. A plugin older than this one treats a 1.2 file as unusable until it is upgraded.

- **Changed: `draft`, `prune`, `tighten`, `implement` and `quality` hold their questions for the operator (#1339).** A decision that only you can make is now a recorded question with options, answered in the session or later with `/devagent:answer`, so an unattended run no longer ends on a question nobody sees. Something missing or broken stops the step with its repair, and in an unattended session leaves a STUCK file (new: `checklist-stuck.sh` `--unattended-only`). `quality` checks for uncommitted changes before anything else, can leave those files out, and commits its fixes by path. These steps no longer ask to be skipped: say so in the note.

- **Added: `/devagent:questions` answers every held operator question in one session (#1334).** It finds the held questions of every configured project, issues and captures, asks them one at a time, oldest first, and records each reply as `/devagent:answer` would; open notify-only questions come after the held ones. It can be run from a phone through Remote Control.
  - A question that is dismissed or skipped stays held. Nothing is resumed: the command names the `/devagent:resume` line of each parked issue it answered.
  - It is refused in an unattended session.
  - `scripts/questions.sh` is the read-only list behind it. It says `nothing is waiting` only when every project could be read; otherwise it names what could not be and exits 3. `questions.sh --show` prints one question.

- **Added: `preship-preflight.sh delta-check` checks the report of a preship re-run that verified only what changed (#1324).** It accepts the report, or refuses it, moves it to `analysis/rejected/<date>-preship-delta-refused<N>.md` and logs the reason. `/devagent:preship` calls it after a delta dispatch (#1241). `mode` now also leaves out an item whose test file is neither `.bats` nor `.py`, whose test has no name, or whose text holds the words "carried from" outside the exact carried form.

- **Changed: `statusreport`'s dispatch-lint reject count leaves out reports that `delta-check` refused (#1324).** They are archived in the same directory, but the lint had passed them.

- **Added: `preship-preflight.sh mode` decides whether a preship re-run may verify only what changed (#1323).** It prints `delta` or `full <reason>`, logs one line, and on `delta` writes `<issue-dir>/.preship-delta`. `/devagent:preship` calls it before the dispatch (#1241).

- **Added: `doctor` checks `[project.<name>.preship] delta` (#1322).** The key opts a project in to delta-mode preship re-verification (#1241). `doctor` prints `FAIL project.<name>.preship.delta` for a value that is not a TOML boolean (a quoted `"true"` included) and `OK` for a boolean; an absent key prints no line.

- **Changed: scope holds an oversized issue on a split question, in place of the 300-LOC / 1-day halt (#1318).** It holds when the plan's production lines are over 1,000, or production plus tests reach 1,500, and offers `split-by-hand` (with a proposed partition) or `keep-whole`, which waives the rule for the life of the issue. Over 7 agent hours only flags a split candidate. Docs lines never count. The thresholds are the config keys `split_r1_prod_lines`, `split_r2_code_lines` and `split_t1_hours`; `doctor` checks them, and a malformed line threshold holds the issue until it is fixed.

- **Changed: the test suite holds about half the memory (#1275).** For
  contributors: a passing bats test's scratch directory (`$BATS_TEST_TMPDIR`) is
  now removed as its `teardown_tmp_devagent_home` ends, instead of when the whole
  `bats --jobs` run exits. A failing test keeps its scratch, as does a run under
  `--no-tempdir-cleanup` and a test whose `PATH` reaches into it. A whole
  `run-suite.sh` run's peak fell from 1.59 to 0.80 GB on native Linux and from
  1.98 to 1.12 GB inside WSL, where the VM's working set as Windows sees it fell
  by about 0.8 GB; wall time is unchanged. No test drops or weakens an
  assertion. `suite-slot.bats` now checks and stops the two beat processes it used to
  leave running.
  `scripts/run-suite.sh` is unchanged, so other projects' suites are unaffected.
  The measurements are in `tests/README.md`, "Suite memory", under "Cuts (#1275)".

- **Added: the portfolio says which sources and hosts its actuals came from (#1272).** The portfolio schema is now 1.7.
  - The top-level `actuals` object carries `sources`: one row per distinct source, project and status (`ok` or `missing`) in the actuals file. A row's detail is not copied, and a row naming a project that is not configured is dropped.
  - It also carries `hosts`, the hosts with a transcript dir the build opened.
  - The producer checks both before it writes (invariant I19).
  - A reader of schema 1.3 to 1.6 ignores the new fields. Gantry can use them for its coverage line (mtibbits/gantry#25).
  - An actuals file whose `sources` or `inputs.hosts` is malformed is now `unusable`. `actuals.sh --if-stale` over a file with no `sources` rebuilds it instead of stopping with a traceback.

- **Fixed: ship pushes the issue branch from the issue's worktree, so for worktree issues pre-push hooks check the branch being shipped (#1251).** A branch that fails its pre-push hook now stops step 18 with nothing pushed, including under `--auto`: fix the branch, re-run the suite, the evidence stamp and preship, then re-run ship. A hook with untracked parts (from a hook manager) needs them installed in the worktree too.

- **Added: an opted-in project re-verifies a moved head by its delta from the verified head (#1241).** With `[project.<name>.preship] delta = true` (a TOML boolean, default `false`, per project with no `[defaults]` layer; `doctor` prints `FAIL project.<name>.preship.delta` for any other value), a `/devagent:preship` run on a head that moved after a passing preship (a fix push, a merge-forward) need not verify everything again. `preship-preflight.sh mode` decides and logs `mode delta (…)` or `mode full (<reason>)`: delta only when every condition in `scripts/lib/preship-delta.sh` holds, among them a `verified_head` that `record` recorded and the pin descends from, a verdict record (#1240) that is a pass of that head with the same `model:` stamp on unchanged inputs and a clean tree, and a change list that holds none of the files that decide, run or instruct a delta run; anything it cannot check is a full run. The verifier then reviews `git diff <base> <pin>` as new code and carries only the items `mode` listed from the last passing report, a criterion shown only by named suite tests (its `tests:` line) or a blocking finding with its `fix files:` line, when none of those files changed; it writes each as `carried from <sha40>` and an excerpt of the earlier entry, runs the carried tests again in one batched call, and re-runs every other item in full. `preship-preflight.sh delta-check` then judges that report by script: a carry it cannot confirm moves the report to `analysis/rejected/<date>-preship-delta-refused<N>.md` (statusreport does not count it as a dispatch-lint reject), logs `mode full (delta-check: <reason>)`, and the verifier is dispatched once more in full. An accepted run logs `delta carried <c>/<n> criteria, <f>/<m> findings` and is recorded as any other preship, so mergemr's gate is unchanged. After `preship-verified-head.sh forward` records a head, the next preship is a full run, and so is one whose bound report has no `tests:` or `fix files:` line to carry (`mode full (nothing to carry)`). In every run, opted in or not, the verifier now writes a criterion shown only by named suite tests as its heading, `PASS.` and its `tests:` line, with the command and its output in a block at the top of section 1. The key ships off: the config skeleton and `docs/configuration.md` carry the table commented out. Spec §3.2, §6.3, §7.5 and §14.4.

- **Fixed: preship's `verified_head`, the only commit `/devagent:mergemr` merges at, is now recorded only when that preship run left a passing report (#1062).** `preship-verified-head.sh record` used to take the session's word that preship had passed, so a session that ran it early or after a failed check got a head mergemr would merge. It now reads `preship.md` and refuses when the report is missing, is the one that was already there when the run began, or does not end with `Verdict: PASS`; a refusal changes nothing. It still cannot tell that the report lint or the delta check had refused the report: `/devagent:preship` stops on those itself. A preship that was under way during the upgrade is refused once with a message that says so; run it again.

- **Fixed: `cost-report.sh` charges an agent launched by another agent to the pair and step of its launcher, to any depth (#1053).** It used to go to `(no project)/(no issue)`, so past issues' subagent cost and `--time` figures can rise and `(no project)/(no issue)` shrinks when they are recomputed. Under `--time`, an agent's wait on an agent it launched is no longer busy time, so that work is counted once. Total tokens and calls do not change. The agents of a Workflow that a subagent launched still go to `(no project)/(no issue)`, and the subagent's wait on that Workflow still counts as busy time beside theirs.

- **Changed: `cost-report.sh` reads a typed bare issue number and `--project=NAME` (#1053).** `/devagent:resume devagent 700` now moves later calls to `devagent/Issue-700`, as the full id does, for every command that takes the issue right after the project, except `answer` and `launch`. `--project=NAME` reads as `--project NAME`, except in note text after the project or the issue. A bare number typed with no project moves later calls to `(no project)/Issue-N`, as a full id already does, until the next `dispatch:` header. A bare number that is the number of the project's issue in force keeps that issue, so `249` leaves `Issue-Fork-249` in force; after `--origin` it is `Issue-249`.

- **Added: on Linux, what an unattended wrapped command leaves behind is ended (#973).** Claude Code does not signal a process whose parent has already exited, so such processes used to stay after a stopped or finished step.
  - A command run under `libexec/long-run.sh` in an unattended session, with a known project and issue, now runs in its own session and is registered under the devagent state directory. What it leaves is ended when it exits, when the wrapper is told to stop, and, after the wrapper was killed outright, at the session's next wrapped command.
  - `long-run.sh` has a new option, `--issue <name>`. `run-suite.sh` passes it. A launcher that wants a session's own commands registered exports `DEVAGENT_ACTIVE_PROJECT` and `DEVAGENT_ACTIVE_ISSUE` to it.
  - `watchdog.sh fire` ends the killed session's registered runs for the issue and lists each in STUCK. It now exits 4 when a process survived or the sweep failed. A launcher already treats any exit but 0 as a stop.
  - A launcher that kills a session by process group no longer reaches a contained run that way: `fire` for the same project and issue ends it.
  - `/devagent:doctor` warns about registered runs whose wrapper is gone.
  - A process that clears its environment is not reached. Headless Chromium is one. Attended sessions, Git Bash and WSL runs behind a Windows session work as before.

- **Changed (breaking): step 8 works in the issue's recorded worktree and never falls back to `source_dir` (#944).** Before, `/devagent:branch` ignored a recorded `worktree_path`: it switched `source_dir`, or tried to create a second worktree.
  - With a worktree recorded, the step creates the issue branch in that tree, or keeps the issue branch already checked out there, whatever `use_worktree` says. It does not take over an issue branch that exists but is not recorded.
  - It now refuses, with nothing written or marked, a worktree that is gone, has uncommitted or untracked files, or is on another branch. It also refuses to cut the branch from `HEAD` when no baseline resolves. Such runs passed before.
  - A recorded path that is `source_dir` itself counts as not recorded.
  - Besides a linked worktree, a separate clone counts when its `origin` URL equals `source_dir`'s, or when the `origin` of either one is the other's path.
  - When there is a recorded branch, the expected branch is the recorded one, not the name computed from the title.
  - For the same reason, a detached worktree with a recorded branch is refused: a second branch would strand the first one's commits.
  - The refusal of a dead worktree prints only remedies that work in the state found, and so does the stale-path warning of `/devagent:resume`.

- **Changed: cleanup leaves `source_dir` alone for an issue with a recorded worktree (#944).** It no longer checks out the base branch there, where another session may be working. It prints the worktree's path and the command that removes it, and the closing log line names the path. An issue with no recorded worktree closes as before.

- **Added: `scripts/post.sh` posts a tracker comment after the leak gate (#927).** `post.sh <project> <issue> --kind comment --target <repo>#<n> --file <post> --review <record>` stages the text and its review record under `<issue-dir>/posts/`, sends it through the gated `post-comment` verb without asking, and prints `<NN> posted <url>`. The same text is not sent twice on its own: a posted, hand-posted or dropped post is reported `unchanged`, and a `.pending` marker left by a send whose result is unknown holds the post as `post-unconfirmed` instead of sending it again. Every hold becomes one operator question through `hold.sh`, with the options of its cause: an interactive session is asked (exit 3, `ASK:`), an unattended one holds on a question STUCK (exit `leak-held`). While a step has a live question, a new post is refused (`step-held`). No step uses `post.sh` yet: #1331 acts on its answers and writes the rule that steps post through it. Spec §3.5 and §9.1.

- **Fixed: `cost-report.sh` charges typed commands on a fork-tracker issue to `Issue-Fork-N` (#891).** A typed `Issue-Fork-N` moves the pair; `--fork` (after a pull's or another command's issue number) and the older `pull <p> fork N` key the fork id; a flagless pull takes the id from pull.sh's `pulled <id>` line. Recomputed figures for past issues can move from `Issue-N` to `Issue-Fork-N`.

- **Fixed: the commands devagent prints name the issue, not only the project (#884).** The `→ Run`, `CHAIN:`, Resume and re-check lines of `next`, the `CHAIN:` line of `revise`, the `CLOSEOUT:` line of `sync` and the question after a script step now read `/devagent:<step> <project> <issue>`, and `next` hands the issue to each script step it runs. A `pull`, `switch` or `resume` in another session no longer sends a running chain to that session's issue; a chain whose issue was parked stops and names `/devagent:resume`, unless its session is pinned to that issue. The preship command passes the issue to `preship-verified-head.sh`, so the head it records is that issue's. `draft`, `improve`, `review`, `redmr` and `preship` look up their model for that issue too. `next` takes an issue to drive, `/devagent:next [project] [issue [--origin|--fork]]`: a bare number that names no issue exits 14, one that names several exits 15, and any other extra word exits 2 (a note goes after `--`). `updatewbs` takes an issue too, and `wbs update` adds that issue in place of the active one. `commit <project> <issue>` no longer refuses an issue only because its branch step was skipped and no branch is recorded; an artifact-only issue still needs a recorded `baseline_sha` to be marked skipped, and an issue that is not the active one passes only when there is nothing to commit.

- **Fixed: `run-suite.sh` records the real pytest counts when a project's `addopts` or an inherited `PYTEST_ADDOPTS` already sets `-q` (#709).** The flags used to stack to `-qq`, where pytest prints no summary, and the artifact read `pytest: 0 passed, 0 failed, 0 errors`. Coloured output (`--color=yes`, `FORCE_COLOR`) hid the counts the same way and is now switched off for the run. The counts are read only from the summary line, so a failure message such as `expected 3 passed` is no longer counted as passes. A pytest run with no summary line that names a test outcome (`--co`, `-p no:terminal` or pytest-sugar's `--force-sugar` in `addopts`) now records `pytest: (error)`, which preship refuses, and run-suite's warning gives the remedy.

## [5.1.0] — 2026-12-20

A minor release: changed checks between implement and ship, and new options,
with no change that breaks an existing project's `config.toml`, devdoc layout
or command contract. Update every machine: a launch with no host reads a
machine still on 5.0.0 as too old to answer, and refuses a launch naming it
(#1155). Changed: review and redmr fix and re-check their blocking findings
in rounds before they ask the operator (#930), and run as one wave whose
joint fix pass makes one commit, one suite run and one Evidence stamp (#669);
`cost-report --project`/`--issue` reads fewer subagent transcripts; and
`commit_guard` starts no process on a Bash call that cannot be a commit.
Added: `/devagent:launch <project> <issue>` with no host starts the session
on the machine that has the issue, and launch refuses a machine the issue's
`platform` excludes; scope's size in four line bins and an hours range,
checked before it logs; and portfolio schema 1.6, which says why actuals are
unavailable. Fixed: a subagent `.meta.json` whose `toolUseId` is not a string
no longer stops a `cost-report` run.

- **Added: the portfolio says why actuals are unavailable in a field, and its message names neither the actuals file's path nor the devagent home (#1271).**
  Portfolio schema 1.6 adds `parse_report[].cause` to each `actuals_unavailable` entry:
  `missing`, `unreadable`, `unusable` or `stale`, set by the same check that picks the
  message. What an operator or a consumer can see:
  - The message no longer begins with the absolute path of `<devagent_home>/actuals.json`;
    it begins `actuals.json`, and an OS read error reads as the other file kinds' do
    (`PermissionError: Permission denied`). A detail may still quote the file's own
    content, such as a repeated `unassigned` row's `cwd`. The rest of the wording is
    unchanged here, but it is no longer a contract: read `cause`.
  - No other report kind carries `cause`, and a document whose actuals were read, or
    that was built without them (`--ready`), has none.
  - The producer's self-check adds I18: from schema 1.6 an `actuals_unavailable` entry
    carries `cause` and no other kind does.
  - A reader at schema 1.3 to 1.5 reads a 1.6 document and ignores `cause`; its checker
    exits 0 with its newer-minor note.
  - Gantry: its runtime match still works, but its fixture tool, equivalence tests and
    two docs need updating at its next devagent pin bump (mtibbits/gantry#260).

- **Added: `/devagent:launch` refuses a launch on a machine the issue's
  `platform` excludes (#1156).** Before any connection, launch reads the
  issue's `platform` key (#1146) from this machine's `WBS.md`. A machine whose
  `uname -s` is another platform, or none of `windows`, `linux` and `macos`, is
  refused (exit 7), and so is one too old to report its platform (exit 6), for
  a named host and for the holder chosen with no host alike; nothing starts.
  Two or more platforms (run it by hand), a malformed value, unreadable
  metadata on the issue's row, rows that disagree, or an unreadable `WBS.md`
  refuse with exit 2 before any machine is asked. No row naming the issue, no
  `WBS.md` or no `devdoc_dir` prints a warning on stdout and the launch goes on
  unchecked. Compatibility: the ask (new in this release, #1155) now carries
  `os`, the target's cleaned `uname -s`.

- **Added: `/devagent:launch <project> <issue>` with no host starts the session
  on the machine that has the issue (#1155).** Every machine is asked at once,
  read-only, whether its state names the issue (`active_issue`, `[parked]`,
  `[context]` or the new `[pulled]` table, which every pull now writes and
  cleanup removes) with its checklist still open. One machine has it: the
  session starts there, and any machine that gave no answer is named. Two or
  more have it, or none does: nothing starts, and each machine is listed with
  its entries (exit 7, or 6 when a machine that gave no answer may have it).
  A named host is still refused when another machine has the issue. A machine
  on devagent 5.0.0 reads as too old to answer, so a launch naming it refuses
  (exit 6) until devagent is updated there: update the other machines first.

- **Changed: `cost-report.sh --project`/`--issue` reads fewer subagent transcripts (#1084).**
  A subagent transcript is now read only when the report prints the (project, issue) pair
  it is charged to, or a pair that launched it in any session, or when a copy of it is read
  for that reason. The impact step's run gets faster by the share of subagent files of other
  pairs (about half on one 8 GB store, measured in the PR). Runs with neither flag, and
  `--overhead`, still read every file as before. Printed lines are unchanged, except:
  - an unreadable or truncated subagent file of an unprinted pair is no longer opened, so
    its `cost-report: skipped` or `truncated` line is gone (the impact step's undercount
    note and `efficiency.sh` see fewer), and a `--time` busy figure can drop, because the
    file now counts as present, so a wait on its launch is no longer main busy time;
  - in a filtered run, every session-file warning now prints before every subagent-file
    warning;
  - a figure can change when a message id is shared by two subagent files that are not
    copies of each other, or by a subagent file and the main file of a later session: the
    id goes to the other file. One real store had neither case across pairs.

- **Fixed: a subagent `.meta.json` whose `toolUseId` is not a string (#1084).** It is now
  treated as having no launch id; a list or object id stopped a `cost-report.sh` run with a
  `TypeError` once that file had usage to charge.

- **Changed: `commit_guard` starts no `python3` and no `grep` on a Bash call that cannot be
  a commit (#1073).** The hook now reads the raw input first and allows at once when the
  word `commit` appears nowhere in it.
  - An unsigned commit in scope now parses the hook input once, not twice, and its two
    matches are bash builtins, so it starts one `python3` and no `grep`.
  - A command that spells `commit` only through JSON escapes of its letters
    (`\u0063ommit`) is now allowed, an instance of the documented string-match gap.
  - Every other verdict is unchanged in the locales the differential covered (unset, C,
    POSIX, C.UTF-8, en_US.UTF-8). Under a named non-UTF-8 locale such as `LANG=en_US`,
    an unsigned commit with a non-ASCII argument that was allowed may now be denied.

- **Added: scope reports the size in four line bins and an hours range, checked before it logs (#937).** The scope step's structured line is now `- Estimate (scope): {est: <agent time>, tok: <tokens>, prod: <lines>, tests: <lines>, docs: <lines>, other: <lines>}`: production (source, scripts, executable prompt logic), tests (tests, fixtures, harnesses), docs (README, spec, notes, prose) and other (generated files, sample data, lock files). Scope writes a per-file listing to `analysis/<date>-size-listing.txt` and copies the bins from the new read-only `scripts/size-bins.sh total` (core `scripts/lib/size-bins.py`; also `classify` and `check`), which classes each path by the project's optional `<devdoc>/size-bins.toml` override, then shipped defaults; a malformed override is refused (exit 3), never replaced by the defaults, and doctor fails it. `est` and every bin must be measured (`tok` may still be `?`): before logging, scope runs the new `plan-estimate.sh --size-check`, which prints `size: prod:<P> tests:<T> docs:<D> other:<O> hours:<H>` (exit 0) or says what is missing (exit 1 or 3), and rewrites its line once before halting. The new read-only `scripts/estimate-source.sh` (core `scripts/lib/estimate-source.py`) reads one issue's `est` or `tok` from the plan, then the WBS leaf, then the newest on-scale estimates file, and answers unevaluated, never zero, when none carries it. The 300-LOC split threshold and the `size=X LOC` log field are unchanged (#1318 replaces them). Spec §13.7; docs/configuration.md "Size bins".

- **Changed: review and redmr fix and re-check their blocking findings in rounds before they ask (#930).** A review run with a blocking (Critical) finding, or a redmr run with a `[BLOCKING]` one, no longer stops the step: the session fixes each finding in a new signed-off commit and a fresh checker re-checks the fix range against the previous report, for three rounds plus the operator's grants, counted by `checklist-round.sh`. The operator is asked only at the cap or when the fixes made no change (grant three more rounds with `[grant: review +3]` or `[grant: redmr +3]`, override, or abort), and at once on a finding that needs an AC or scope change, one that overturns the approach, or a redmr finding tagged `[UNCLASSIFIED]`. The loop, its questions and their answers are `docs/fix-recheck-rounds.md`. A red final suite run at redmr is a round of its own. `dispatch-lint.sh --class review` now requires the `<B> blocking` count line (a `## Blocking` header or a Verdict line alone is rejected) and `--class redmr` the `## Summary` count line, equal to its tagged `###` finding headings; both take `--kind full|recheck` and, for a re-check, `--prev`, and check its `## Previous findings` ledger. Each run's report is adopted by `redraft.sh --adopt` as `analysis/<date>-review-run<N>.md` or `analysis/<date>-redmr-run<N>.md` (a legacy `-r<N>` file is ignored); `redraft.sh --tree` and `--ancestor <commit>` give the loop its tree and range, and `redraft.sh --retire <step>` archives the report an at-once hold left unrecorded when the operator aborts, so the next start checks the reworked code with a fresh run. Statusreport's `failed_redteam` now reads the last `redmr` entry that carries a blocking count, so the hold line does not hide an open BLOCKING finding. Preship reads each step's chain of runs since its last full run, highest last, through `preship-preflight.sh reports` (`preship_inputs_digest` leaves out a staged `*.candidate.md`), and lessons-learned reads every redmr run. The red-team agent tags a finding it cannot class `[UNCLASSIFIED]` and writes chain analysis in a section of its own. Spec §5.2, §6.3, §7.5 and §7.6.

- **Changed: review and redmr run as one wave, with one joint fix pass (#669).** While step 16 is pending, step 15's findings wait for it: review records its run, logs `wave: review run <r> waits for redmr` and marks itself done, with no commit, suite run or stamp (save R9 before a cap hold). Redmr asks `scripts/review-wave.sh <project> <Issue-N> next` and, at `triage`, fixes both reports in one joint pass: one signed-off commit, `mr.md` corrected, one suite run and stamp, a `claims-check.sh` run, then `review-wave.sh … pass`. A pass that committed always gets a fresh redmr re-check of its fix range, even when neither report tripped, counted against redmr's allowance (`hold cap` at it). Review's own re-check after a pass runs by re-opening step 15 (`review-wave.sh … reopen`). A checklist with no redmr row, or one whose review finished before this change, takes #930's rounds as written. The wave's Log lines sit under the reserved step name `wave`, which `checklist-log.sh` now refuses. `docs/fix-recheck-rounds.md` gains `## The wave` (W1-W4). Spec §5.2 and §6.3.

## [5.0.0] — 2026-12-15

A major release because one change to the command contract is breaking
(#1098): a step command now reads a leading number as the issue, so a note
that starts with a number needs `--` before it, as in
`/devagent:draft <p> -- 42 tests fail`. That entry is marked `Changed
(breaking)` below. An empty `suite_jobs` or `DEVAGENT_SUITE_JOBS` is now
refused too (#873): remove the key, or unset the variable. Also changed:
improve's ten-bug halt becomes fix-and-recheck rounds; a session starts
within the SessionStart hook's budget in Git Bash; a step command that
`next.sh` has just dispatched no longer repeats the quarantine check; and a
project can opt in to running its whole suite before ship only at draftmr and
at redmr's final pass. Added: `/devagent:launch <project> <issue> <host>`,
which starts a background session for an issue on a named machine;
`/devagent:answer`, which records the operator's answer to a question that
held an issue, so the issue can resume; notices and questions that do not
stop an issue, and extra rounds that only the operator can grant; bare issue
numbers wherever a command takes an issue; `/devagent:efficiency`, with a line
at cleanup when a review is due; busy time by step and kind in `cost-report
--time`, and each issue's busy time by kind and tokens by model in the actuals
document and portfolio schema 1.5; one full test suite per machine at a time;
a red run's bats output and the names of its failing tests; a suite run log
and a suite memory tool; and each preship run's verdict, recorded with the
head it read. Fixed: the quarantine guard checks the issue the step will act
on.

- **Added: the round counter for fix-and-recheck loops (#1297).** `scripts/checklist-round.sh <issue-dir> <scope> status` and `… record (--tripped | --clean) [--repo <dir>] [--subject <sha256>] [--note <text>]` count the checker runs of one scope (`improve`, `review`, `redmr` or `split`) in the checklist's `## Log`, with no model judgement. A run is one `record` call and a round is a run recorded `--tripped`. `record` appends one entry under the reserved step name `round` (`<scope> run <R>; <tripped|clean>; rounds <N>/<A>; subject <sha256>[; <note>][; unchanged][; head <commit>]`) through `log_append`, prints `run=R rounds=N allowance=A`, and exits 3 at the cap (the run tripped and N ≥ A) and 4 on no change (the run tripped and its subject is the scope's previous tripped subject; 4 wins over 3). `status` prints `run=R rounds=N allowance=A next_run=R+1 kind=full|recheck`, with ` prev_head=<commit>` before a review or redmr re-check, and writes nothing. The next run is a re-check only after a tripped run with no `redraft` or `revise` entry after it; N is recounted from the whole Log at every call, so a revision keeps the count; and the allowance is 3 plus the scope's grants, read through `question_grant_total`. The script computes the subject: for improve, the sha256 of `imPlan.md` with every CR, each `## Improvements` triage section and the blank lines that end at one removed, so appended triage is no change and a Task edit is one; for review and redmr, the sha256 of `git -C <repo> ls-tree -r -z --full-tree HEAD` with the records under the devdoc directory removed when the devdoc lives inside the source repository, so an empty commit and a devdoc-only commit are no change; split's caller passes `--subject`. A usage error exits 2 before anything is read; a missing or unreadable checklist, a checklist with no `## Log`, a damaged or out-of-sequence `round` entry of any scope, a failed grant read and a subject that cannot be computed exit 1 with nothing written. Both verbs run the trust and quarantine guards as `checklist-log.sh` does. `scripts/lib/round.sh` holds the line regexes and the one scan of the Log. Improve's loop calls the script (#929); the loops of #930 and #970 will. Spec §3.1 and §5.2.

- **Added: the actuals document carries busy time by kind and tokens by model (#1281).**
  Each issue row of `actuals.json` gains `time.kinds` (cost-report `--time`
  busy seconds per kind, split main session and subagents) and
  `tokens.by_model` (weighted tokens per model), at `actuals_version` 1.1;
  the portfolio copies both into each issue's `actuals` slot under portfolio
  schema 1.5. What an operator can see:
  - `/devagent:actuals` writes the two keys on issue rows; overhead and
    unassigned rows are unchanged. A file below 1.1 has neither key, which
    means not measured, never 0.
  - `actuals.sh --if-stale` (cleanup's rebuild) now also rebuilds a fresh
    file written by an older `actuals_version`, so the first close after an
    upgrade refreshes it.
  - A portfolio reader older than this release treats a 1.1 file as unusable
    (its actuals slots are null) until it is upgraded.

- **Changed: a session starts within the SessionStart hook's budget in Git Bash (#1279).** With `session_rehydrate` on, the hook ran `where.sh`, which started `python3` four times (twice when pinned) plus about fifty other processes, so on a loaded Windows laptop it took 3 to 7 seconds against a 5-second timeout. The hook now renders the same report itself, in `hooks/lib/rehydrate.sh`, with bash builtins and one `python3` start (`_toml.py where-read`, a new read-only verb that answers every config and state read the report needs in one call). Its output is `where.sh`'s, byte for byte. Any input it does not fully understand (a test devdoc override, a malformed pin, a file with a NUL or without a final newline, a non-ASCII step row, an unusual `questions` entry, and the other triggers its header lists) makes it run `where.sh` exactly as before (usually after its own `python3` read, so such an input costs one start more than it did), and nothing is kept between runs, so every change shows at the next session start. `tests/session-rehydrate-equiv.bats` compares the two on every case at run time. In Git Bash under the usual working load, against a copy of a 47 KB host config, the hook's median fell from 3276 to 631 ms (working, unpinned), 2573 to 479 ms (pinned) and 2891 to 692 ms (idle), and the worst of 40 hooks started four at a time from 7160 to 976 ms. On Linux it starts 1 `python3`, 5 forks and 4 programs where it started 4, 50 and 18. `where.sh` and every step command are unchanged; `tests/tools/session-bench.sh` measures the hook. In an unattended session, session start no longer moves the watchdog's `script` heartbeat (`where.sh` did, as every script sourcing `paths.sh` does); the session's first step command still does.

- **Added: one full test suite per machine at a time (#1278).** Set
  `[defaults] suite_slot_dir` and opt a project in with `[project.<name>]
  suite_slot = true`, and its `run-suite.sh` runs take a per-machine slot
  after their local refusals: a run that finds it held waits up to
  `[defaults] suite_slot_wait_secs` (default 7200), then refuses with SUITE
  SLOT BUSY having run and written nothing. Two environments on one machine,
  such as the laptop's Git Bash and WSL, share the slot by naming the same
  folder. `scripts/suite-slot.sh run [--project <p>] [--] <command> [<arg>…]`
  takes the same slot for any other heavy run, such as one bats file or the
  Git Bash tagged set, and returns the command's exit code. A holder that
  stops beating is broken after ten of the waiter's polls. On release the
  holder prints `suite slot: waited <w>s, held <h>s` and appends a line to
  `<suite_slot_dir>/slot.log`. With the keys unset nothing changes, and
  `/devagent:doctor` checks them. `docs/configuration.md`, "Suite slot", and
  `README.md`, "Running the test suite", have the setup.

- **Added: per-file memory and leftover-process measurement (#1268).** For
  contributors: `scripts/ci/suite-timing.sh profile --mem` records each bats
  file's peak and anonymous memory, the page cache charged to it and the bytes
  in its scratch directory, and names each process tree it left running (by its
  topmost process), with how long it outlived the file. `mem-run` does the same for any command, such as a
  whole `run-suite.sh` run or a pytest module, and `memreport` and `memtable`
  rank and record the results. On a box with a delegated memory cgroup the
  numbers come from the kernel's cgroup counters, elsewhere from sampled PSS;
  each instrument's blind spots are stated. The tool only observes: it changes
  no test, shard or gate, and ends leftovers only for its own measurement. The
  recipe is in `tests/README.md`, "Suite memory". Linux only.

- **Added: `scripts/suite-schedule.sh` and a suite run log (#1265).**
  `suite-schedule.sh <project> <Issue-N>` prints a project's effective
  `suite_schedule`: `every-commit` (the default) or `final-head`. An opt-in
  is ignored, with a logged reason, when the issue's tree has no bats or
  pytest suite or `mr_template` has no `## Evidence` block. `run-suite.sh` now
  appends one line per run it starts to `<issue-dir>/analysis/suite-runs.log`,
  on every project: start time, head, counts, outcome (`green`, `red` or
  `aborted`) and wall seconds. A failed append only warns.

- **Changed: steps 2-16 under `suite_schedule = "final-head"` (#1265).** A
  project that opts in runs its whole suite before ship only at draftmr and at
  redmr's final pass. Plans schedule no earlier whole-suite run, steps 9-11 and
  review fixes run only their affected tests (`docs/affected-tests.md`), and a
  red final run stops step 16 with its own log line. Projects that do not opt
  in are unchanged.

- **Added: each preship run records its verdict with the head it read (#1240).**
  A later run, and #1062's `record`, can now check what an earlier run decided
  and about which commit. What an operator can see:
  - `preship-verified-head.sh pin` also stores the tree state (`clean` or
    `dirty`), the baseline and a digest of the run's inputs (`issue.md`,
    `imPlan.md`, the review and redmr artifacts, `evidence/`, the required
    checks, the plugin version and the verifier's prompt).
  - A new `verdict` verb records `pass`, `fail` or `unknown` with the pinned
    head, the failed sections, the report's sha256, the model, the baseline and
    the tree. It records `unknown` when the report does not parse, names
    another head, HEAD has moved off the pin, or the inputs changed since `pin`; `verdict --unknown`
    records a lint double reject. `verdict-show` prints the record in eight
    lines, with `inputs match` or `inputs changed`.
  - `preship-preflight.sh supersede` moves an older `preship.md` to
    `analysis/<date>-<HHMMSS>-preship-superseded.md` once per run, before dispatch, so
    every earlier report stays reachable by its hash. It, and the evidence stop,
    now refuse to overwrite an existing destination.
  - The verifier writes a grammar one shared parser reads
    (`scripts/lib/preship-report.sh`): numbered `## <n>.` headings with a
    status after `: ` or ` — `, `### ` entries for criteria and findings with
    `tests:` and `fix files:` lines, and `Pinned head:` and `Tree at end:`
    lines above `Verdict:`.
  - `revise` clears the record; pull and cleanup reset it, and park and resume
    carry it. #1163 and #1164 add writers that must clear it too.

- **Changed: a step command that next.sh just dispatched no longer runs its own quarantine check (#1228).**
  When an in-process script step ran earlier in the same call, `next.sh`
  re-runs the trust and quarantine checks right before it prints a
  skill-backed dispatch line; the scope check is not repeated, because its
  inputs cannot change within a call. The first dispatch of a call already
  follows next.sh's entry check. A refusal exits 11 (quarantine) or 9/10
  (trust) with no dispatch, tier, `→ Run` or `CHAIN:` line, so the chain
  stops. The 17 skill-backed step commands skip `quarantine-check.sh` only
  when loaded, in the same turn and with no operator message or tool call
  since, straight from a matching `next.sh` dispatch line for their project,
  step and issue (a `libexec/long-run.sh`-wrapped `next.sh` call counts); the
  exact rule is in the commands' lead and FR-91. A typed command, an operator
  message or a line for another issue or step still runs the check. The
  remaining window, a tracker hold applied during the one turn that loads the
  command, is caught by the next `next.sh` call (accepted by #714's owner).

- **Added: cleanup says when an efficiency review is due (#1169).** At every close, cleanup (step 24) runs `efficiency.sh <project> --due <issue>` last, after the devDoc sync and the transcript archive, whatever `commit_devdoc` is. It records the closed issue in this host's list, the `[efficiency_closed_here]` table of the project's state file, and prints one line per project that is due: `efficiency review due for <project>: <N> issue(s) closed on this host are not yet reviewed, the oldest <D> day(s) ago; run /devagent:efficiency <project>`, with ` --last <N>` added when N is over ten. A project is due when its listed issues that are still closed, closed in the last 30 days and not covered by a closed review reach `[project.<name>].efficiency_review_every` (default 10; 0 turns the line off and still records closes) or include one closed 21 or more days ago. The list is per host: closes on another host are not counted here. Under a trust policy on this host only the closing project is counted. When nothing is due there is no due line and no warning of its own. The line is information: `/devagent:next` and `/devagent:cleanup` repeat it word for word and run nothing for it, and a failure of the check only warns; the close stands.

- **Added: `/devagent:efficiency` reviews where the workflow can get faster or cheaper, from the per-step figures of recently closed issues (#1168).** `/devagent:efficiency [project] [--last N]` (`scripts/efficiency.sh`, with its python in `scripts/lib/efficiency.py`) runs `cost-report --project <p> --time --json` once and writes `<devdoc>/EfficiencyReviews/<host>/<UTC date>.md`: a header (host, written time, the issues it covers, the previous review, `status: open`), a per-step table and totals by kind over the window, and four Findings questions. The window is the issues closed in the last 30 days that no closed review covers and that have figures on this host, newest first, at most `--last` (default 10); the rest are listed as not measured on this host and stay uncovered for the host that ran them. The hidden `core-efficiency` skill answers the questions from the figures alone, and `efficiency.sh <project> --close <file>` checks the answers, marks the review closed and, with `commit_devdoc = true`, commits that file alone under the devDoc lock; an exit trap reopens the review if the commit fails or the run is interrupted before the commit lands. Coverage is the closed reviews' headers in devDoc, shared by every host; each host has one open review at most. cost-report's documented no-calls exit (rc 1, `no calls attributed to project <p>`) counts as a host with no figures: nothing is written and the run exits 0. Per-step figures come from #1167's `steps` object; a cost-report object missing one of its keys is refused by name.

- **Added: `cost-report.sh --time` reports busy time per step and what it went on (#1167).**
  Each busy interval now has one kind: the model generating, a test suite, CI,
  a devagent script, git or gh, an agent, or other, tagged main session or
  subagent. Agent wall, agent busy and operator time are unchanged. What an
  operator can see:
  - The full report adds a second per-step table under each pair's cost table:
    `busy h`, `main model h`, `sub model h`, `tests h`, `ci h`, `devagent h`,
    `git h`, `agents h`, `other h` and `M/busy h` (tokens per busy hour, `-`
    under 0.05 h). A step with time but no API call gets a row.
  - `--summary --time` adds a `<pair> busy by kind: …` line after each time
    line.
  - `--json --time` adds `busy_by_kind_s` (seconds per kind, `main` and
    `subagents`) to each pair, and `steps` with each step's calls, tokens, busy
    seconds and seconds per kind. Without `--time` nothing changes.
  - The impact step records the new line as `- Workflow busy by kind: …`
    beside `- Workflow time`.
  - The kinds come from a heuristic over each call's command and description,
    stated in `cost-report.py`'s docstring: a command it does not know counts
    as `other`, never guessed.

- **Added: `/devagent:launch <project> <issue> <host>`, a pinned background
  session for an issue on a named machine (#1154).** It checks the three values
  against this machine's config and `[hosts]` before connecting, then, on the
  target, reads that machine's own config, state file and checklist to pick the
  first command (pull, resume or next), refuses when a session already sits in
  the project's tree there (one session per project per machine) or the issue
  is finished, and starts `claude --bg` in the project's folder with the
  project and issue pinned to that session alone. None of the launching
  session's identity reaches the new one. It prints the new session's id and
  how to attach to it; refusals exit 6, 7 or 8 and name the host, the problem
  and the remedy. The started session has Claude Code's background-session
  worktree guard turned off (`"worktree": {"bgIsolation": "none"}` in its
  `--settings`), so it works in the issue's own tree. Windows targets are
  refused for now.

- **Changed (breaking): a command's leading number is the issue, not the start of the note (#1098).**
  Every step command with an issue slot (31 command files and the `ship` skill,
  32 slots; the operator-only `answer` still takes the full id) reads its first word after the project as the issue when it is an
  issue token: all digits (`42`, a bare issue number), or a full issue id (a
  configured `dir_prefix` plus a rest that fits its backend: digits on GitHub,
  GitLab and disk; digits or a `KEY-N` key on JIRA; only digits on any other
  backend; or the `Issue-N` / `Issue-Fork-N` shape). Any other first word
  starts the note, as before. What an operator can see:
  - A note that starts with a number now needs `--`:
    `/devagent:draft <p> -- 42 tests fail`. Before, a leading `42` started the
    note. A measurement of 5,136 past invocations on two machines found no
    note that started with a number.
  - Three new exit codes, rows of the one exit registry: `14`
    (`issue-not-found`, the number names no issue; the ids tried are listed),
    `15` (`issue-ambiguous`, it names more than one; attended, ask which and
    re-run with the full id; unattended, stop and write no STUCK) and `16`
    (`issue-not-token`, emitted only by `issue-resolve.sh`: the token starts
    the note). Usage errors stay `2`.
  - `--origin` or `--fork` right after a bare number picks that source. After
    a full id, or with no number before it, it is a usage error (`2`); so is
    any other `--word` right after a bare number in the script-backed
    commands (`branch 42 --frok`); a lone `--` there is ignored, as after a
    full id.
  - `catchup` and `history` refuse an issue id outside `A-Za-z0-9 _ -`
    (`../x`) before reading anything, as `park` does.
  - `revise` refuses an unknown `--x` option and `history` any unknown
    option word (`-x` or `--x`), with exit 2, instead of taking it as the
    issue.

- **Added: bare issue numbers wherever a command takes an issue (#1098).**
  `resume 42`, `park 42`, `branch 42`, `/devagent:draft <p> 42` and every other
  covered command act exactly as with the full id. The number resolves to the
  one existing `<dir_prefix><number>` issue directory (for `resume` and
  `switch`, the one parked issue), before any quarantine check, so state,
  logs and branch names only ever hold full ids and a quarantined issue is
  refused for its number as for its id. `depends` and `milestones --issue`
  name the default source's issue when no directory exists, so an issue not
  yet pulled can be named. Model-driven step commands call the new
  `scripts/issue-resolve.sh <project> <token> [--origin|--fork]`; scripts use
  `scripts/lib/issue-resolve.sh`. A full id adds no `python3` start. The
  `checklist-*` commands (they take a path), `pull` (its own number form) and
  `answer` (operator-only, the full id) are unchanged.

- **Fixed: the quarantine guard checks the issue the step will act on (#1047).**
  `quarantine_guard` and `quarantine_guard_marker` now resolve through the
  shared issue resolver (`active_resolve_issue_try`, a new non-dying form of
  `active_resolve_issue_src`) instead of their own copy. What an operator can
  see:
  - An unmapped issue id (one with no tracker prefix, such as a local directory)
    is the issue checked, under its own key: `park <p> local-1` is refused when
    `local-1` is quarantined, and no longer refused because the active issue is.
    On a case-insensitive filesystem (Git Bash, macOS), an id that differs from
    a mapped one only in case (`issue-7`) and names its directory is checked as
    that issue, tracker included.
  - `revise` keeps refusing a quarantined issue that its resolver picked by
    scanning the devdoc (empty slot), now with one guard instead of two; the
    check reads the marker only, never the tracker, so a scan-guessed issue is
    still never acted on for a tracker read.
  - `sync` no longer checks the session pin when the project's shared slot is
    empty after cleanup, so a pinned quarantined issue no longer stops it.
  - `park` and `spike` refuse a malformed issue id such as `./Issue-7` before
    writing anything.

- **Added: notices, notify-only questions, capture questions and operator-only grants (#965).** `scripts/hold.sh` gains four forms beside the hold, and none of them stops an issue (no STUCK of the issue, no row mark, no park, no checklist log entry). `hold.sh <project> <issue> --notify-only --reason <text>` is a notice: unattended, or with `--no-ask`, it appends one `notify` line to the launcher notifications file, and in an interactive session it prints the text. `hold.sh <project> <issue> --notify-only --step <name> --reason <one line> --question-file <path>` asks a question the issue does not wait for: a record `questions/<NN>-<name>.md` marked `Blocking: no`, with one `notify` line when unattended and an ask in the session (exit 3) otherwise. `<name>` may be a step with no checklist row, such as `reap`, and `answer-for-step.sh … --notify-only` reads the answer at such a step. A step has one notify-only question at a time: until its answer is acted on, the same question re-asks its record and any other is refused (`refused (notify-pending)`), so no answer is passed over. `hold.sh <project> --capture <slug> --step <name> [--run r<N>] --reason <one line> --question-file <path>` asks about a capture draft, and `hold.sh <project> --capture <slug> --reason <text>` sends a notice about one. The question is the capture's own `STUCK` (an open record under its `questions/` when the session asks it), numbered within the capture. The operator answers it with `/devagent:answer <project> --capture <slug> [NN] [<option-id>] [--text-file <path>]` (`NN --finish` completes an answer that stopped part-way); the answer returns no row, writes no log entry and resumes nothing, and its `answered` line names the capture and ends `; no resume`. `/devagent:file` now refuses, with exit 3 and nothing created, a capture that has an operator question that is not done or a `STUCK` that is no readable question, and `/devagent:status` lists such captures under `Capture questions:`. A step reads a capture's answer with `answer-for-step.sh <project> --capture <slug> <step>` and, before the capture is filed, marks it acted on with `answer-for-step.sh <project> --capture <slug> --acted <NN>`, which appends one `Acted:` line to the record; that form is the door's one write, and it runs the trust entry check. An option tagged `[grant: <scope> +<N>]` (`improve`, `review`, `redmr`, `split` or `crrf`; `N` from 1 to 9; accepted only on its own question) grants more rounds to a capped loop when the operator chooses it: the answer writes `grant: <scope> +<N> (question <NN>)` once, to the checklist's `## Log` or, for `crrf`, to the capture's `grants.log`, and `question_grant_total` is the one reader. Nothing else writes a grant: `checklist-log.sh` now refuses the step names `grant` and `round` (`refused (reserved)`) and a step name or message that holds a line feed or a carriage return (`refused (line-break)`), both with exit 2 and nothing written, `log_append` writes a carriage return in a message as a space, and `preship-preflight.sh` drops every carriage return from what it logs. Spec §3.6, §5.2, §5.3, §6.5, §7.3 and §7.6.

- **Added: `/devagent:answer` records the operator's answer to an operator question and resumes the held issue (#964).** `/devagent:answer <project> <issue> [NN] [<option-id>] [--text-file <path>]` (`scripts/answer.sh`) answers a question STUCK left by a hold, or an open in-session record, in one `## Answer` block (`Option:`, `Text:`, `Answered:`, `By:`, then `Action:`, `Done:` and `Notified:`). Under the issue's question lock and in this order it appends the block, performs the chosen option's action once and records it, returns the held row to `[P]` (or `[~]` when the issue was not parked) and logs `answered question <NN> (<option>|text); resume|no resume`, moves the STUCK to `questions/<NN>-<step>.md`, appends `Done:`, appends one `answered` line to the launcher notifications file, and appends `Notified:`; for a parked issue it prints `/devagent:resume <project> <issue>`. Free text comes only from a file. A re-run of the same answer, or `--finish`, completes one that stopped part-way, and a different answer to an answered question is refused. Exits: 0 done, 2 refused, 3 could not run, 4 lock wait ran out, 5 unfinished (`--finish`), 1 the `answered` line was not appended (`--finish`). Only the operator answers: the command carries `disable-model-invocation: true`, `answer.sh` refuses in an unattended session, and a session records a reply the operator gave in it with `--in-session`. Spec §5.3, §7.3 and §7.6.

- **Changed: an interactive session may finish an unfinished answer (#964).** On `UNFINISHED ANSWER:`, an interactive session may now run `scripts/answer.sh` with the printed `Finish:` line's arguments (`<project> <issue> <NN> --finish`), which records nothing new; unattended, it still relays and stops. The hand remedies remain for a question dropped unanswered and for an answer `--finish` cannot complete.

- **Changed: improve's ten-bug halt becomes fix-and-recheck rounds (#929).** A run of `/devagent:improve` that finds more than ten bugs no longer halts. The session fixes the plan and the checker re-checks it, for three rounds plus the operator's grants, counted by `scripts/checklist-round.sh` (#1297). A re-check names the previous report and the plan it saw, and the checker reports each previous bug as resolved or open. Improve asks the operator only at the cap or when a fix changes nothing. That question offers `[grant: improve +3]`, a re-draft, prune with the open findings deferred, or abort. A finding that needs an AC or scope change is asked about at once. Reports are named `analysis/<date>-improve-run<R>.md`. `scripts/dispatch-lint.sh --class improve --kind full|recheck [--prev <report>]` checks the count line and the re-check ledger, inline reports included, and prints `bugs=<B>`. New `scripts/redraft.sh <project> <issue>` sends a tripped plan back to draft: it saves the plan, sets draft, scope and improve pending, and logs one entry under the new reserved step name `redraft`. Its `--save`, `--saved` and `--adopt` forms keep improve's saved copies and adopt its reports. The script is hold-guarded and runs the trust and quarantine checks. After a re-draft, draft overwrites the plan the re-draft saved without asking. Scope appends `## Scope evaluation (revision N)` without asking. Prune reads every `## Improvements` triage section. `checklist-log.sh` now refuses the step names `grant`, `round` and `redraft`. The review and MR red-team loops follow in #930. Spec §5.2, §6.3 and §7.6.

- **Fixed: run-suite refuses a suite_jobs it cannot record truthfully (#873).**
  The artifact's `bats_jobs:` line now always records the effective value. Each
  refusal fires before any suite runs:
  - A value above 9223372036854775807 (2^63-1), from `suite_jobs` or
    `DEVAGENT_SUITE_JOBS`, dies naming the value, its source and the bound. The
    bound keeps the artifact true; it is not a resource limit.
  - `DEVAGENT_SUITE_JOBS` set but empty dies; it is no longer read as unset.
  - A `suite_jobs` that is a table (a `[project.<name>.suite_jobs]` header, an inline
    table or a dotted key) or not a single value (an array of tables) dies by shape; a table is
    no longer read as an absent key.
  - `suite_jobs = ""` dies; it is no longer read as the default, 1.

  **Migration:** a script that exports DEVAGENT_SUITE_JOBS empty to mean "use the
  config" must unset it instead; a config holding suite_jobs = "" must remove the key.

- **Added: run-suite keeps a red run's bats output and names the failing tests (#857).**
  `run-suite.sh` writes bats' merged output to
  `<issue-dir>/analysis/<date>-suite.tap` as bats runs. A run with a failing
  bats test, or one that dies after bats starts, keeps the file, cut to its
  first 5 MB; a run in which no bats test fails removes it. The name is
  reserved for run-suite. A red run prints `run-suite: failing: <names>` on
  stderr: the first 10 names, then `+K more` and the file's path. The no-plan
  and truncated dies now quote the capture's exit status, the file's path and
  its last 15 lines. The suite-count artifact is unchanged. The file is raw
  output: do not paste it into `mr.md`.

## [4.0.0] — 2026-12-08

A major release because two trust-policy changes are breaking (#716, #717):
a trust policy must now name its `approval` and its `screen_model`, and a
policy that lacks either is refused at every entry. A project without a
trust policy is unaffected. Both entries are marked `Changed (breaking)`
below, with the keys to add. Also changed: devagent's most-run commands,
its guard hooks and the trust entry check start fewer processes and read
`config.toml` once; the three checking agents, draft's planner and step 15's
reviewer run tool-limited; CI runs the bats suite as fourteen cost-placed
shards and the Git Bash job as three; and commands refuse a held issue, with
portfolio schema 1.4 leaving held, stuck and parked issues out of `--ready`.
Added: `/devagent:launch --list`; estimates recorded at scope, copied onto the
WBS leaf at tighten and compared with the actuals at impact; a `platform` key
on WBS leaves; what waits on the operator in `where` and `status`; a suite
timing tool; `cost-report --since`; and the watchdog kill record. Fixed: STUCK
headers from every writer agree, a STUCK in an older revision block is seen,
and steps 8 and 24 neither overwrite ignored files nor cut a second branch on
a revision.

- **Added: a suite timing tool and per-test times in CI (#1266).** For
  contributors: `scripts/ci/suite-timing.sh` measures what the test suite costs
  per file, per test and per CI shard, and only observes. `profile` and `report`
  time each bats file alone, `setup-cost` splits each test's cost into setup and
  overhead, `host` prints CPU facts and load, `ci-shards` gives the shard walls
  of green CI runs, and `ci-files` gives one CI run's per-file summed test
  times. The CI bats shards now run with `--timing`, and a non-gating `Host
  facts` step logs each runner's CPU and load; shard names, membership and
  flags that decide scheduling are unchanged. A dated local baseline, the
  twenty slowest files, setup costs and the CI shard table are in
  `tests/README.md`, "Suite timing"; the full per-file table is
  `scripts/ci/suite-times.txt`. Linux only.

- **Added: `where` and `status` show what waits on the operator (#1244).** For the active issue and each parked one, `/devagent:where` and `/devagent:status` now list an issue held on a question as `held:` (the STUCK path, the mark of the held step's row, the reason and the answer line), each question record not yet answered as `open question:`, an answer that was started and not finished as `unfinished answer:` with the line that finishes it, and a record that cannot be read as `unreadable question:`. `where` no longer prints its `Run /devagent:next` hint for a held active issue, or when the current step has an unfinished or unreadable blocking record; with no question both commands print what they printed before. A question now has one state, `open`, `unfinished` or `done`, which `question_state` reads from its `## Answer` block, and `question_answer_value`, `question_list` and `answer_for_step` read a key of the block, an issue's questions and the answer a step has yet to act on. The new read-only `scripts/answer-for-step.sh <project> <issue> <step> [--blocking | --notify-only]` prints that answer as `<record path><TAB><option id | (none)>`, or nothing, and exits 0; exit 2 is a usage error (a step the issue's checklist does not name included) and exit 1 means it could not tell (an `Option:` value that is not an option id included). Once a step logs `acted on question <NN> (<option>)`, the answer is not returned again. `question_action_perform_held` performs an option's action for a caller that already holds the question lock. Until #964 adds the answer command, an answer exists only where one was written by hand. Spec §5.3, §6.5 and §7.6.

- **Changed: an unfinished answer is never asked again (#1244).** `scripts/hold.sh` refuses a step that has a blocking question record with a `## Answer` block and no `Done:` line (`unfinished`), or one it cannot read (`unreadable`), with exit 2 and nothing written. `/devagent:next` stops on the same record before it dispatches the step: it prints `UNFINISHED ANSWER: <path>` and a `Finish:` line (or `UNREADABLE QUESTION: <path>`), and exits 0 in an interactive session and `operator-question` in an unattended one. For a question STUCK that has an answer, `next` now prints `UNFINISHED ANSWER:` in place of `OPERATOR QUESTION:` and runs no hold; its exit is still `operator-question`. Only a line that is exactly `## Answer` now counts as an answer; a heading that merely starts with it, such as `## Answers`, no longer does. A notify-only record neither refuses nor stops. Until #964, the hand remedy is in `skills/next/references/operator-questions.md`. Spec §5.3 and §7.2.

- **Changed: the guard hooks exit from a stamp when their guard is off (#1234).** git-guard, active-pointer-guard, commit-guard and preship-dirty-tree now decide "off" from a per-guard-and-pin stamp under `state/hook-stamps/`, with builtins only, before parsing `config.toml` and before reading stdin; with a fresh stamp a disabled guard starts no process after bash. A stamp is trusted only while it is strictly newer than `config.toml` and `state/_active.toml`, names its guard and pin, and is under 600 s old, so an edit that enables a guard takes effect on the next call. A config put in place with an old mtime (or a clock step) can stay hidden for up to 600 s; `/devagent:doctor` now clears the stamps on every run, which forces a rebuild. `tests/tools/hook-bench.sh` times the hooks against a bare-bash floor.

- **Added: cost-report --since skips sessions written before the issue began (#1229).** `cost-report.sh --since <date-or-time>` does not read a session whose transcript and every file under its `subagents/` dir were last written more than one day (a fixed margin) before the anchor; a stat or listing error reads the session. It accepts a date, or `YYYY-MM-DDTHH:MM[:SS]` with `Z`, `±HH:MM` or no offset (read as UTC), with surrounding whitespace stripped; unlike `milestones.py`'s grammar it refuses offset hours past 23 or minutes past 59. One stderr line, `cost-report: since <anchor>: N session(s) not read`, counts them, apart from `cost-report: skipped`. A malformed value, `--since` without `--issue`, and `--since` with `--overhead` exit 2. The impact step (22) passes `issue.md`'s `- Created:` value and records `- Workflow cost window:` in `impact.md`; it uses only a header value of the anchor's form; with no such value, on the `disk` issue backend (whose Created can be a file's modification date), or when the `--since` run exits 2, it reads every session as before. Side effects: the `(no project)/<Issue-N>` pair can shrink; a project named only in a skipped file's dispatch headers and absent from `config.toml` is no longer known, so a command typed with it is charged to the pair in force, which can be the target pair; calls charged to `<Issue-N>` before its Created date minus one day (a fork #N pooled into the same pair, or a failed tokenless pull of #N, #1099) fall outside the window.

- **Changed: step 15's reviewer runs as a read-only, tool-limited agent (#1222).**
  `/devagent:review` now dispatches its reviewer as `devagent:branch-reviewer`
  (new `agents/branch-reviewer.md`) on the superpowers path, the fallback and the 5a
  re-dispatch, overriding `superpowers:requesting-code-review`'s `general-purpose` line.
  The agent carries the checkers' `tools:` allowlist and Write/Edit denial and pins no
  model or effort, so review keeps its tier-or-inherit dispatch. Side effect: the
  reviewer cannot use Write, PowerShell, MCP tools, Agent, Skill or Artifact, and writes
  probe scripts through a Bash heredoc instead.

- **Changed: draft's dispatched planner runs as a tool-limited agent (#1221).**
  Every step-2 planner dispatch now uses `subagent_type: devagent:plan-drafter`,
  a new agent in `agents/plan-drafter.md`, instead of `general-purpose`. Its
  `tools:` list is the checking agents' list plus Write and Edit, so planner
  calls no longer carry tool schemas such as Artifact, Agent and Skill. The
  agent pins no model and no effort: the contract's rc table still supplies
  the tier, and an operator-instructed dispatch still runs at the session
  model. A session that loaded its agents before the update rejects the
  agent type; the draft then stops (restart the session, or instruct "plan
  inline") rather than falling back to `general-purpose`. Side effects: the
  planner no longer gets PowerShell (on Windows; Bash remains), NotebookEdit,
  MCP tools, Agent, Skill or Artifact; its system prompt is now the agent's
  short pointer to the draft dispatch contract instead of `general-purpose`'s;
  and every session's agent listing gains one line for the new agent.

- **Changed: the three checking agents carry an explicit tool list (#1220).**
  `agents/plan-improver.md`, `agents/redteam-reviewer.md` and
  `agents/preship-verifier.md` now name a `tools:` allowlist: Bash, Read,
  Grep, Glob, ToolSearch, SubagentHandback, Monitor, TaskStop and WebFetch.
  The `disallowedTools: Write, Edit, NotebookEdit` line is kept, so a harness
  that ignores `tools:` still denies the write tools. Improve, redmr and
  preship checker calls no longer carry tool schemas the checkers never use.
  Side effects: those checkers no longer get PowerShell (on Windows; Bash
  remains), MCP tools, Agent, Skill, Artifact, or a tool the harness adds
  later unless it injects that tool regardless of `tools:` (as it does
  `advisor` and `DeferredToolPlaceholder` today). The
  `disallowed-tools-enforced` smoke rung now records each run's resolved
  tool list, payload and first-call context per host; its baseline holds
  the figures.

- **Changed: devagent's most-run commands start fewer processes (#1199).** Each config key read started `python3` once, and each library's self-location and each `plugin_root` call cost a subshell and a `dirname`. In Git Bash on Windows a fork costs 25 to 50 times what it costs on Linux, so these dominated a command's time. Now `config_is_project`, which most commands that name a project run first (`status.sh` does not), reads all of `config.toml` with one start of the new read-only `_toml.py dump`, and `config_get`, `config_get_project_field` and `config_list_projects` answer from that read for the rest of the run. Each answer first re-reads the file's text and is used only while the text is unchanged, so a value written during the run, from any shell or process, is read back. The plugin root is derived from `paths.sh`'s own path without a subshell (when it was reached by a canonical path), the libraries locate themselves without a subshell, and `checklist.sh` resolves a revision block in one `awk` run. On the counting bench's fixture (Linux strace, 2 and 10 projects, no trust policy), `next.sh`'s hand-off to a skill-backed step fell from 10 `python3` starts and 98 forks to 4 and 54; `checklist-advance.sh` from 22 forks to 13, `checklist-log.sh` 14 to 9, `checklist-mark.sh` 18 to 9 and `checklist-stuck.sh` 42 to 26, none starting `python3`. Output, exit codes and messages are unchanged, `plugin_root`'s output included, except: `config_is_project ''` on a config with a `[project.""]` table now returns 1 (it returned 0; every caller skips an empty name), and gawk's invalid-multibyte warning on a checklist row cites a different awk program line. `_toml.py get-each` and `get-many` now carry a value holding a line break or CR as an escaped `E` record instead of refusing the whole call, so `template.sh list` and the scope guard no longer warn "get-many failed (rc 3)" or "get-each failed (rc 3)" for such a value and read it in the batch; a value holding a NUL beside a line break is still refused. `tests/bench/command-starts.sh` counts each command's `python3` starts, forks (where a Linux `strace` exists) and programs.

- **Changed: the Git Bash CI job runs in shards behind one check (#1197).** For contributors: `.github/workflows/gitbash.yml` now splits the `gitbash`-tagged test files across Windows shard jobs, balanced by the per-file times in `scripts/ci/gitbash-times.txt`, sized so each shard fits its 30-minute limit again. The check name is still `Git Bash tagged files`: a gate job reports it, pending from the start of the run and green only when every shard succeeded. A tagged file with no row in the table still runs, weighted 60 s; the table's header says how to refresh it. To retry a red check, re-run failed jobs, not a single shard.

- **Added: `/devagent:launch --list`, every Claude session on every machine in
  one table (#1152).** It lists the interactive and background sessions on
  this machine and on each machine named in a new `[hosts.<name>]` table
  (`hostname`, optional `ssh`), asking every machine at once over one ssh call
  with host-key checking enforced, each bounded at 20 s. Background sessions
  that are blocked or failed are flagged and listed first, with the command to
  resume or remove them printed for the operator. `[launch] ssh_program` picks
  the ssh program (Windows OpenSSH is the Git Bash default). An invalid table
  is refused, one line per violation, before anything runs. `--watch [SECS]`
  redraws in a terminal only: the slash command prints the script to run.
  Nothing reads the new tables but this command, so no existing config
  changes behaviour.

- **Added: a `platform` key on WBS leaves records the operating system an issue must run on (#1146).** Write `{platform: windows}`, `linux` (any Linux, WSL included) or `macos` on a `WBS.md` row; a `[list]` of distinct values such as `[windows, linux]` means the issue needs a run on every platform listed and is done by hand, and an absent key means any platform can finish it. A child row does not inherit its parent's value. devagent acts on nothing: `meta` keeps the value as written and the portfolio publishes it there, for a reader such as a worker queue to use. `wbs show` prints `line N: platform '<v>' is not windows, linux or macos, or a [list] of distinct ones` once for any other value (`Linux` and `ubuntu` included: values match exactly); `wbs update` and `wbs order` print nothing. Compatibility: a row already carrying `platform` no longer lists it in `meta_unknown_keys`, the portfolio stops reporting it as `unknown_meta_key`, `wbs show` now warns on a malformed value, and a missing comma before `platform:` (`{h: 2 platform:linux}`) is now a `meta_unreadable` problem. The portfolio schema version is unchanged.

- **Fixed: a revision's step 8 checks out the issue's recorded branch instead of dying or cutting a second branch (#1076).** When a revision re-runs `branch` with no `worktree_path` recorded and `use_worktree` not `true`, `branch.sh` checks out `[context.<issue>].branch` when it exists locally: no new baseline, no rename after a changed title, `branch` and `baseline_sha` left as recorded, the active row marked and `branch: reused <branch> (recorded)` logged. A recorded branch missing locally makes the step die naming it, with the restore and set-to-`""` remedies, and creates nothing. Issues with a recorded worktree, and `use_worktree = true` projects, keep today's behaviour (#944).

- **Fixed: steps 8 and 24 refuse to overwrite an ignored file in the shared checkout (#1075).** `branch.sh` (the first run's `git checkout -b` and a revision's checkout of the recorded branch) and `cleanup.sh` (the checkout of the base branch) now pass `--no-overwrite-ignore`. When the commit being checked out tracks a path that is an ignored, untracked file in `source_dir`, such as a local `.env` or config, git used to overwrite it silently and the step exited 0. Now git refuses and names the file, the step adds a line saying the file is the operator's and must not be moved, deleted or overwritten by an agent, and the step exits non-zero (git's code) with its row unmarked and nothing recorded. The operator moves the file out of the tree and re-runs. The `use_worktree = true` path is unchanged. `mergetoall`'s checkouts and some printed `git checkout` remedies are not covered yet (devDoc capture `checkout-overwrite-ignore-remaining`).

- **Changed: filing commits the capture and ship commits the issue folder to devDoc (#1055).** With `commit_devdoc = true` and the devDoc in git, `/devagent:file` commits `Captures/<slug>/` (with its `filed.toml`) and step 18 (ship) commits the issue's devDoc folder, on the zero-diff skip too, each under the devDoc lock and pathspec-scoped to that folder alone, so nothing else is swept in. Both commits are best effort: a busy lock (10 s by default), an operation in progress, a detached HEAD or a failed commit prints one `devdoc commit of <dir> skipped` warning with the hand commit, and the step's exit is unchanged. Cleanup still commits the issue folder's later changes.

- **Changed: the trust entry check, a tracker transition and `/devagent:portfolio` read `config.toml` once (#1046).** Each read of a config key started `python3` once, so three paths grew with the number of configured projects. On the benchmark's fixture an in-scope `trust_entry_check` made 3N + 12 starts (51 at 13 projects), `trust_entry_check_devdoc` 4N + 13, one landed GitHub transition 8 (12 with an `issue_workflow`-only mapping) and `portfolio.sh` 5N + 5 before `portfolio.py`. Each path now primes the keys it reads with one batched start into a process-local memo in `config.sh` (`config_prime_each`, `config_prime_keys`, `config_prime_list_keys`), and `config_get_project_field`, `config_list_projects` and the new `config_list_keys` answer from it, falling to the per-key read on any miss: the trust check makes 3 starts (4 for the devdoc variant), a landed transition 3 (2 when gated) and `portfolio.sh` 3, whatever the project count. Two read-only verbs carry the batches: `_toml.py get-each` now takes several keys (one record per name and key; one key prints what it printed before), and the new `_toml.py list-keys-many` lists many tables across files; the trust check also forms its repo keys in one `trust_policy.py key-each`. Values, tilde expansion, the `<source_dir>-wt` forbid root, the `PORTFOLIO_*` exports and every verdict are unchanged, with one fail-closed exception: a source whose repo is literally `--host` is now refused `scope-unkeyable` where it read as out of scope. The memo is never exported, is keyed on `DA_HOME` and `HOME`, and stores nothing when its batch fails, which then warns once (except on an unreadable config) and reads per key as before. One stderr line changes: `portfolio.sh` no longer prints `_toml.py`'s "is a table, not a value" line for a table-valued path field (its `PORTFOLIO_*` exports are as before). `tests/bench/config-reads.sh` measures the starts and time of each path.

- **Changed: CI runs the bats suite as fourteen shards placed by cost, behind one
  required `bats shards` check (#1034).** `.github/workflows/test.yml` now picks
  each shard's files with `scripts/ci/suite-shard.sh` from
  `scripts/ci/suite-weights.txt`, each file's summed test seconds in one green
  master run: largest first, each onto the least-loaded shard. A new
  `tests/*.bats` file needs no table row; it weighs 15 s and its shard's log
  names it. `tests/mergemr.bats` is now four files, `tests/mergemr-rules.bats`,
  `-merge.bats`, `-checks.bats` and `-selfcert.bats`, sharing
  `tests/helpers/mergemr.bash`; every test moved unchanged. The new `bats shards`
  job (`scripts/ci/suite-gate.sh`) waits on every shard and replaces the four
  required checks `bats shard 1 of 4` to `bats shard 4 of 4`, so an open pull
  request needs a merge-forward onto the new master before its checks can
  report. `scripts/ci/suite-timing.sh` reads any shard count and
  `<run-id>/<attempt>`, skips attempts that copied a shard's old steps, adds a
  queue column to `ci-shards`, CPU and balance lines to `ci-files`, and a
  `ci-weights` subcommand that writes the table. See `tests/README.md`,
  "Ranking and choice (#1034)".

- **Added: `watchdog.sh fire` records a launcher's watchdog kill (#972).** devagent still kills nothing. After a launcher's watchdog kills a stalled unattended session, `bash scripts/watchdog.sh fire <project> <issue> --transcript <path> (--reason <text> | --reason-file <path>)` marks the killed step `[!]` with a `Kind: watchdog` STUCK, through `checklist-stuck.sh` and its trust and quarantine guards. The STUCK body names the session, what it was waiting on (an unanswered AskUserQuestion, or a permission prompt or a call that never returned) and any leftovers it found and left in place: index locks, temp files, staged devDoc changes, wrapped runs still writing. It appends one `stuck` line to the notifications file and prints that line's detail. Exit 0 means recorded, 5 nothing to write, 9-11 a guard refusal, 1 and 3 a failed step (the line is still attempted), 2 a wrong call. Every STUCK reader takes the new kind, `/devagent:unstuck` clears it, and reap skips it. `checklist-stuck.sh` gains `--kind` and `--body-file`, and its STUCK writer now replaces the file by rename and refuses a symlinked or non-regular STUCK. `status` now prints a STUCK's Reason verbatim; before, every ": " in it became a space. Spec §5.3 and §7.3 ("The kill record") have the formats, the exit table and the launcher's part.

- **Changed: commands refuse a held issue (#963).** While an issue's STUCK is
  an operator question (`Kind: question`, written by `hold.sh`), pull, switch,
  resume, revise (with or without `--retier`), unstuck, checklist-unstuck,
  stuck and checklist-stuck change nothing, print the STUCK path and its answer
  line, and exit `operator-question`, the exit `/devagent:next` already uses.
  Pull's trust and quarantine codes still win. stuck and checklist-stuck check
  and write under the issue's question lock when it has a `questions/`
  directory, so a hold in progress is never overwritten. sync leaves the held
  closeout row `[?]`, and reap no longer turns a question STUCK into a
  follow-up chore. Any other STUCK is handled as before. `_toml.py list-keys`
  now exits 2 on a file it cannot load and 3 on a named table that is not a
  table, and `list-tables` exits 2 on a file it cannot load, where both raised
  a traceback.

- **Changed: `--ready` leaves out held, stuck and parked issues; portfolio
  schema 1.4 (#963).** `/devagent:portfolio --ready` no longer offers a leaf
  whose issue has a STUCK file or is parked in devagent's state. The portfolio
  now reads each project's state file (never writing it): the document's
  IssueEntry carries `parked` and `stuck.kind`, a state file that cannot be
  read fails closed (`parked: null`, a `state_unreadable` report entry, and a
  `--ready` stderr line), and version rule 7 lets a minor bump add a
  condition to the ready rule; a reader at another minor takes `ready` as
  written.

- **Added: under a trust policy, pull renders trusted comments, hashes the
  statement of work and honours a trusted approver's release (#953).** In
  scope, pull reads the title, body and header with the new `issue-fields`
  verb instead of `fetch`, so a body that holds its own `---` rule is read
  whole, and takes its own `events`, `events --kinds` and `comment-records`
  read. `issue.md` renders the **trusted comments**: those by an account in
  `trusted_approvers`, never edited (or edited only by approvers, with full
  `edited-comment` coverage), and neither a `devagent-scope:` widening comment
  nor a signature statement comment. Every other comment is counted on one
  line, `<k> comments not rendered (untrusted, edited, widening or
  signature)`, which replaces `Comments not rendered under trust: N`. Trusted
  comments go through the `size` and `chars` checks like the body. The title,
  body and trusted comments form the statement of work, whose sha256 over a
  canonical JSON document (spec §8.2) is kept in `<issue-dir>/sow_hash`. A
  release of the quarantine label by a trusted approver now holds across
  pulls and hosts while that text is unchanged since the release (the human
  PASS): it waives the `steering` and `size` checks and the screen, never
  `chars` or `provenance`, and a released but unlisted `tier:*` value is
  still not applied. When an approved plan's text changes (the `draft` row is
  `[x]`), the next pull appends the change to `revisions/r<N>/comments.md`
  and opens a revision; when the work cannot be revised (a skipped draft,
  oneshot's implement under way) it marks the issue STUCK. With no policy in
  scope pull is unchanged. See `commands/pull.md` and spec §3.5, §8.2, §9.3.
  Operator notes: the first trusted pull of each issue writes its
  `sow_hash` and changes nothing else. Trusted comments are part of the
  statement of work, so an approver's comment posted after the approval
  fails #716's `unedited` rule: the next pull quarantines the issue, in work
  or not, until an approver approves again (by releasing that quarantine,
  or, before a pull has quarantined the issue, by removing and re-applying
  the approval label). The first pull that passes after the new approval
  opens a revision of a drafted plan. A comment after a release voids that
  release the same way; approvers should comment before approving. Adding or
  removing an approver can change the hash of issues in work that hold that
  account's comments. To clear the in-work STUCK, run
  `/devagent:unstuck`, then `/devagent:revise <project> --retier standard` or
  delete `sow_hash`. A failed `events --kinds` or `comment-records` read that
  pull still passes (only under `provenance = "optional"`, on #716's reporter
  fallback; a failed `events` read quarantines) renders no comment, honours
  no release and leaves an existing `sow_hash` alone; on the pull that
  scaffolds the issue it records the text that pull passed, so a comment
  read later revises the plan built without it. A body line shaped
  like the comments section or a `### @` comment heading prints and logs
  `trust: the issue body holds a heading shaped like the comments section or
  a trusted comment; it is the issue author's text, not a trusted comment
  (spec §9.3)`. A released issue
  that quarantines again prints why the release was not honoured:
  `trust: a release by a trusted approver is not honoured: <reason>`.

- **Added: the optional, read-only `issue-fields` issue-backend verb
  (#953).** `issue-fields <repo> <num>` prints one JSON object: the raw
  `title` and `body`, and the `state`, `author`, `labels`, `url` and
  `createdAt` values `fetch` prints in its header. GitHub implements it with
  one `gh issue view` call; `custom.sh` and `disk.sh` answer 78, and GitLab
  and JIRA wait for #900. Under a trust policy a backend without it is
  refused (exit 9); with trust off nothing calls it. See spec §9.1.

- **Changed: pull's exit 10 under trust also means a failed in-work release
  (#953).** When `revise.sh` or `stuck.sh` fails, or the change line or
  `sow_hash` cannot be written, after the text was promoted, pull exits 10
  with `sow_hash` unchanged; the retry is safe. A `sow_hash` that is not one
  line of 64 lowercase hex digits stops a trusted pull with exit 1 before
  anything is written.

- **Fixed: `/devagent:stuck` writes the same STUCK header as every other writer (#909).** It no longer fails with `last_good: unbound variable` (exit 1, nothing marked or written) when no earlier step is done. `stuck.sh` and `checklist-stuck.sh` now both write the header through `stuck_write` in `scripts/lib/checklist.sh`: `Last good:   <N> <name>`, or `Last good:   (none)` when there is none (the line is always present), and `Created:` in `date -Iseconds` form with its zone. Before, `stuck.sh` wrote `Last good:   step <N> <name>` and a zoneless `%Y-%m-%d %H:%M`; on a revised checklist it now walks as `checklist-stuck.sh` and `hold.sh` do, per step number with the active revision block first. `checklist-stuck.sh`'s output is unchanged. STUCK files already on disk are kept as written, and every reader still accepts both old forms.

- **Fixed: `next` and `where` see a STUCK `[!]` left in an older revision block (#880).** A regular `STUCK` file plus a `[!]` row in any revision block now stops `/devagent:next` (plain, `--auto` and `--through`) before it dispatches, naming the row's step, line, revision block and `/devagent:unstuck` (when the stuck row is the current step, the halt keeps its existing `step N (name)` text); this also covers a `[!]` in the active block that is not the current step. `/devagent:where` prints its `STUCK:` section for the same stall. `next` warns once, and dispatches as before, on the two shapes unstuck cannot clear: a `[!]` row with no regular `STUCK` file, and a `STUCK` file with no `[!]` row. `/devagent:revise` (and `--retier`) refuses over a stuck issue and changes nothing: a mergemr stop that was marked stuck (CI red, a forge block or requested changes) is `/devagent:unstuck`-ed first, then revised.

- **Changed: `/devagent:template list` reads the config once (#795).** `template.sh list` used to read `config.toml` twice per template key, one `python3` spawn each, plus four reads for the `potholes_workflow` row: 60 spawns on a real config, where one list took 31-35 s in Git Bash on Windows. It now makes one spawn, a new read-only `_toml.py get-many <file> <dotted>...` verb that prints one `0|1<TAB><key><TAB><value>` record per key, each value exactly what `get` prints, read through `config_get_many` (config.sh). `tests/bench/template-list.sh` measures it: on its fixture, 5 runs in Git Bash on an idle Windows 11 host, the median fell from 33.8 s (59 spawns) to 1.9 s (1 spawn). The list also parses its rows without `sed` and computes the devdoc and plugin directories once. Its stdout, stderr and exit codes are unchanged, the `ERROR` row included, except where `get-many` fails on a config it can read, for example on a value it cannot frame on one line (a line break in a batched value, or a TAB or line break in the project name) or a non-UTF-8 project name: there `config_get_many` warns once and falls back to the per-key reads. `template.sh show` and every other single-key caller keep their per-key reads.

- **Added: the tighten step copies the confirmed estimate onto the issue's WBS leaf (#754).** The new `scripts/wbs-estimate.sh confirm [project] [issue-id]`, which `/devagent:tighten` runs, writes the plan's `- Estimate (confirmed): {est: …, tok: …}` values onto the issue's `WBS.md` leaf, adding the leaf under `Unassigned` when none names the issue. Each written key gets a provenance key, `est_src` or `tok_src` (`confirmed` or `derived`; both are now recognized keys), and an entry in a new committed ownership record, `WBS-ownership.jsonl` beside `WBS.md`, which cleanup commits with it. Devagent replaces only a value it wrote and nobody has touched since: a hand-set or hand-edited value, or one with no provenance key, is operator-owned and kept, with one `kept` line. Resetting a value to `?w` hands the key back. Every edit changes only those keys' text on one line. Exit codes: 0 done, 1 not completed (nothing written, or a partial write its line names; logged as `skipped` with its re-run line; tighten proceeds), 2 usage, 3 the confirmed line is malformed (tighten stops until it is fixed). The Python write path, `write_estimates` in `scripts/lib/wbs-estimate.py`, is the interface the approval flow (#741) calls; it takes the devDoc lock duty from its caller.

- **Changed: `wbs update` reconciles estimate ownership on every run, and its auto-add carries the confirmed estimate (#754).** Every `wbs update` run (`--offline`, cleanup's call and an aborted tracker phase included) removes a stale `est_src`/`tok_src` whose value was edited by hand, reports a provenance key with no record entry, and keeps the record in step with the leaves; an unreadable record changes nothing and prints one line naming its remedy. A newly active issue it adds under `Unassigned` gets the plan's confirmed estimate with its provenance keys instead of `est: ?w` when there is one; an existing `?w` leaf is not filled. A record save that fails after `WBS.md` was written exits 4, and cleanup warns.

- **Added: plans record an estimate, and impact compares it with the actuals (#738).** The scope step now writes `- Estimate (scope): {est: <agent time>, tok: <tokens>}` under the plan's `### Size estimate` heading (`est` agent wall time in `h`, `d` or `w`; `tok` input-token equivalents in `k` or `M`; one value or a `low-high` range), and the tighten step always writes `- Estimate (confirmed): {…}` directly below it, changed or not. The new read-only `scripts/plan-estimate.sh [--json | --impact-line] <imPlan.md>` (core `scripts/lib/plan-estimate.py`) reads the last such line back: exit 0 present, 1 absent (no structured estimate, as every older plan reads), 3 unreadable (an estimate-shaped line that does not parse), 2 usage or unreadable file, 4 internal error. The impact step runs it and records one `- Estimate vs actual (interim): …` line in `impact.md` after the Workflow lines, with the estimate beside the agent wall time and input-token equivalents it just recorded, and computes no ratio. Spec §13.7 holds the contract; FR-114 is no longer planned except for copying the estimate onto the issue's WBS leaf.

- **Changed (breaking): under a trust policy, pull screens each ticket with one isolated, tool-less model call, and every policy names its `screen_model` (#717).**
  - In scope, after the floor and the provenance decision pass, pull runs
    one `claude -p` call on the policy's `screen_model` with no tools, no
    MCP servers or connectors, no CLAUDE.md, memory, hooks, plugins or
    settings of the operator's, no session file, a scrubbed environment and
    a fresh empty working directory (measured on Claude Code 2.1.334 by the
    `screen-iso-*` rungs in `evals/smoke`; re-measure on every upgrade).
    The ticket goes in on stdin between nonce-carrying delimiters; the reply
    must match a strict grammar of five questions. The screen can only add
    a quarantine: `screen` (the screener flagged a question) or
    `screen-failed` (no usable judgment: a grammar or nonce failure after
    one retry, a timeout, a budget overrun and the rest), both exit 6. Pull prints one
    fixed line and keeps `screen.md`; no model text or ticket byte reaches
    the session. A release by a trusted approver skips the screen for the
    unchanged text on any host. The floor and provenance stay the
    protection that holds. See `commands/pull.md` ("The screen") and spec
    §3.8 and §9.3.
  - Breaking: a trust policy with no `screen_model` is refused at every
    entry point (exit 9) and fails `/devagent:doctor`. Add
    `screen_model = "<model>"` (`"sonnet"` is the measured choice), or
    `screen_model = "off"` to run without the screen (pull then says so on
    every run). On every platform but Linux, with a Windows-side CLI under
    WSL, with anything in the managed-settings location, or with no
    `claude`, pull refuses (exit 9, `screen-host`) whenever a screen is
    needed and writes nothing to the ticket: set `screen_model = "off"` on
    such a host, or pull from a Linux one.

- **Changed (breaking): under a trust policy, pull checks each issue's provenance against the tracker's history, and every policy names its `approval` (#716).**
  - In scope, every pull now decides from the tracker's history alone, with
    no model, whether a trusted approver approved the statement of work it
    just read, and quarantines with the reason `provenance` when the history
    does not show it. The policy's key, now required,
    `approval = { kind = "label", id = "<tracker id>" }`, names the approving
    action by the tracker's own id, never its name: on GitHub a label's node
    id, read with `gh label list -R <repo> --json id,name`; elsewhere
    `kind = "status"` and a status id. Five rules are judged against the
    latest approval that still stands: `approval` (there is one, by an
    account in `trusted_approvers`, and nobody has since removed the label or
    moved the issue into a `revoking` status), `unedited` (the title, the
    body and the trusted comments are unchanged since it), `independence`
    (the approver neither created the issue nor edited its text; on by
    default, `approver_not_author = false` turns it off), `reporter` (the
    creator is in `trusted_reporters`; off by default,
    `require_trusted_reporter = true` turns it on) and `steering` (no
    `tier:*` label was applied after it). A tie counts against the approval,
    so apply steering labels before the approval label, not in the same
    action. A release of a quarantine by a trusted approver is an approval
    too, at its own time. Pull prints and logs the decision as one line,
    `trust: provenance` followed by the record, and a provenance quarantine's
    marker carries `detail: provenance <fail|unknown> <rule>[ <cause>]`.
    With no policy in scope pull is unchanged. See `commands/pull.md`
    ("Provenance") and spec §3.8 and §8.2.
  - Breaking: a trust policy with no `approval` is refused at every entry
    point (exit 9) and fails `/devagent:doctor`, so every host with a policy
    must add the key before it upgrades. A label approval takes exactly one
    scope and GitHub has no status ids, so a policy that lists a GitHub repo
    can list no other scope; a per-scope form is future work. A repo taken
    out of `scopes` to meet that is worked with no trust gate at all, so
    keep it off the host until then. An `approval` that holds a label name
    must take the label's id; on GitHub an id that does not start `LA_` is
    refused. Every policy's digest changes, because the new defaults enter
    it.
  - Breaking: in scope, an issue that no trusted approver approved as it now
    reads quarantines at its next pull, an issue already in work included.
    Have an approver apply the approval label first, or release the
    quarantine afterwards. Where the approvers also write the issues, set
    `approver_not_author = false`, or each issue needs a second approver.
  - Breaking: a comment by a trusted approver added or edited after the
    approval now quarantines the issue (`provenance fail unedited`), an
    issue in work included, until it is approved again or released; #953
    opened a revision instead. Comment before approving.
  - Breaking: a history that cannot be judged is `unknown`, and quarantines
    under the default `provenance = "required"`. That includes a failed
    post-fetch read, which #953 let pass. Under `provenance = "optional"` a
    failed `events --kinds` or `comment-records` read, or a kind the backend
    does not report in full, falls back to the reporter rule and passes only
    when the creator is in `trusted_reporters`; a failed `events` read
    quarantines in both modes. When the decision cannot be made at all, pull
    stops with exit 1 and nothing written.

- **Changed: the #572 scope guard's slow legs no longer scale with the number of configured projects (#664).** When `$PWD` is outside the resolved project's tree, the guard used to enumerate projects with one `python3` spawn per configured project (N+3 spawns undecidable, N+4 on a mismatch). The enumeration is now one spawn, a new read-only `_toml.py get-each <file> <table> <key>` verb that prints every project's value as `0|1<TAB><name><TAB><value>` records, read through `config_get_project_field_each` (config.sh), which falls back to the per-project reads when the verb fails; the guard now makes 3 spawns undecidable and 4 on a mismatch, whatever N is, on any config `get-each` can frame. On one it cannot (a project name holding a TAB, or a table path or value holding a line break), `config_get_project_field_each` warns once and falls back to the per-project reads. The guard also hands the `source_dir` its fast path read forward to the rest of the same script, so every later in-process `config_get_project_field <project> source_dir` for that project (born-red, record-scope, rederive, run-suite, preship-evidence, claims-check and evidence-stamp, directly or through `active_tree_resolve`) costs no spawn. The handed-forward value is a shell variable, never exported, keyed on the project, `DA_HOME` and `HOME`, and cleared each time the guard is entered. Verdicts and messages are unchanged, apart from that fallback warning. `tests/bench/scope-guard-bench.sh` measures spawns and time per leg; whichever of #658 / #661 lands second re-runs it.

## [3.5.0] — 2026-11-26

A minor release: new commands, new config and new trust checks, with no
change that breaks an existing project's `config.toml`, devdoc layout or
command contract. Added: `/devagent:actuals` and `/devagent:milestones`, and
portfolio schema 1.3 carries the actuals; required CI checks as acceptance
evidence at mergemr (`required_checks`); a hold on an operator question
(`scripts/hold.sh`), a no-progress watchdog for unattended sessions, and a
devDoc sync before step 21's WBS reconcile; under a trust policy, pull stages
the fetched ticket and quarantines it on a steering, size or
invisible-character check; a leak gate and a gated `post-comment` verb,
which nothing calls yet; and a `[prerequisites]` block in
`/devagent:doctor`. Changed: Git Bash is the supported Windows platform,
and a trust policy's
`allowed_steering` is now a closed set, so a policy that lists a value the
scaffold would not apply refuses until that entry is fixed. Fixed: the tree
guard's refusal names the right state key, and a pinned read of an empty
`worktree_path` beside a set top-level one warns.

- **Added: step 21 syncs devDoc with origin before the WBS reconcile (#1149).**
  `wbs.sh update` (step 21, and a hand-run `/devagent:wbs update`) first brings
  devDoc's `origin/<branch>` in through cleanup's sync in a new no-push mode, so
  the reconcile edits origin's current `WBS.md` and the close's push conflicts
  on adjacent leaves only when origin changes again before cleanup. It fast-forwards, or makes one `devagent` merge
  commit (`devdoc: merge origin/<branch> into <branch> (<issue> wbs update)`),
  and never pushes; that commit shows in `/devagent:status` until the next
  cleanup pushes it. The gate is cleanup's (`commit_devdoc = true`, the devDoc in
  git, an `origin`), and `--offline` or `DEVAGENT_WBS_OFFLINE=1` skips it. It
  makes one attempt at the devDoc lock, and the reconcile's write keeps its full
  bound. A sync that refuses or skips prints one line ending "This step uses this
  machine's copy; the next cleanup syncs again." and the update's exit is
  unchanged. Cleanup's own reconcile does not sync.

- **Added: required CI checks as acceptance evidence (#1097).** A project lists the CI checks it requires with `required_checks` (and, optionally, `required_checks_paths`) under `[project.<name>]`. With `merge_mr = true`, step 20 (mergemr) merges only when each is `success` at the verified head, turns forge auto-merge off while one is not, and stops on a self-certifying diff until the operator acknowledges it in `.devagent-selfcert-ack` (rule 21); under `merge_mr = false` its waiting line reports both. On a code backend that cannot report checks it stops `[!]` `CI NOT CHECKED` (rule 20) whatever `merge_mr` says. Preship's verifier records a criterion such a check meets as `deferred to CI at merge: <check>` after `scripts/preship-deferred.sh` checks its static half at the pinned head, and capture writes that criterion into a new issue's draft. `mr-checks` `pass` lines now end in the check's conclusion. See docs/configuration.md "Required CI checks".

- **Added: doctor reports missing prerequisites (#986).** `/devagent:doctor` prints a `[prerequisites]` block with four rows: `bash` 4.4 or later, `git`, a usable `python3` (3.11 or later, or 3.8-3.10 with `tomli`, probed without `-I` from an empty temporary directory so a user-site `tomli` counts) and `jq`. `jq` is FAIL only when something configured needs it (a GitHub, GitLab or Jira issue backend, a GitHub or GitLab code backend, or `git_guard` on), SKIP otherwise, and WARN when the config cannot be read. Each FAIL carries a one-line remedy; on Git Bash it names the Windows fix (`winget`), and a failing `python3` under `WindowsApps` is named as the probable Store alias. A `bash` or `python3` FAIL stops doctor with a stop line and exit 1 — a broken `python3` no longer shows up as `config is valid TOML — tomllib failed to parse`; a `git` or `jq` FAIL counts toward exit 1 while the per-project checks still run. With a trust policy on the host the trust block stays first, and a broken `python3` there still exits 9 before the block. doctor's status-0 tests now need `jq` on the test host. The doctor no-policy golden (`tests/fixtures/trust-golden/doctor.out`) was re-captured on purpose for the new block.

- **Changed: Git Bash is the supported Windows platform (#984).** README and
  the install page now say devAgent supports Linux, or Windows with Git Bash;
  WSL is for contributors to devAgent itself, and running Claude Code inside WSL
  counts as Linux. Native Windows needs Git for Windows for its Git Bash (Claude
  Code lists it as optional), and README names `CLAUDE_CODE_GIT_BASH_PATH` for a
  Git Bash that Claude Code cannot find. A suite that references file modes,
  devAgent's or your project's, still needs a WSL clone for suite evidence; the
  `gitbash`-tagged files still run on Windows CI.

- **Added: a leak gate and a gated comment verb for tracker posts (#966).** `scripts/issue/github.sh post-comment <repo> <num> --project <name> (--issue <issue-dir-name> | --capture <slug>) --file <post> --review <record>` posts a file as a new issue comment and prints its URL, and only after the leak gate, `scripts/lib/post-gate.sh`, passes inside the verb. The gate runs four checks in order (`permission`, `tracker`, `names`, `review`), prints one `post-gate: <check> pass` or `post-gate: <check> hold <cause>` line each on stderr, and fails closed: a hold exits the new registered code `leak-held` with nothing posted. Each check is also callable alone (`post-gate.sh check <name>`), and `post-gate.sh hash`, `record-denylist` and `denylist-status` serve the review record and the private-names list. Two new keys, read only from the top level of `config.toml`: `auto_post_owners` (trackers that pass without an owner lookup) and `[paths] denylist_path` (the private-names list, default `~/.config/denylist.txt`). `github.sh` also gains the read verb `repo-owner`. Nothing calls `post-comment` yet: `post.sh` (#927) makes the first post. A caller that reads the exit table should know the new row: `leak-held` means "held by the leak gate: read the cause token; do not retry until it is fixed". See spec §9.1, "Leak gate".

- **Added: hold an issue on an operator question (#962).**
  `scripts/hold.sh` is a step's one helper for a question the operator must
  decide. In an interactive session it writes the open record
  `questions/<NN>-<step>.md` and exits 3, and the session asks it with
  AskUserQuestion; in an unattended session (`DEVAGENT_UNATTENDED`), or with
  `--no-ask` after an ask that could not be shown or got no answer, it holds:
  a `Kind: question` STUCK, the step `[?]`, the issue parked, and one `hold`
  line in the notifications file. `/devagent:next` then exits
  `operator-question` (a new row in the trust exit table, read by id with
  `trust_exit_code`) until the answer is recorded, and prints `ASK:` for an
  open record. The format lives in `scripts/lib/question-actions.sh`.
  No step calls `hold.sh` yet: the holding steps (#926 to #931, #937, #938,
  #970, #971) start calling it once #963 (the STUCK-writer guards) and #964
  (the answer command) have landed.

- **Changed: `park.sh --reason` (#962).** `/devagent:park <project> [issue]
  --reason "<text>"` appends the reason to the park's log entry, which now
  also records the marked row and its earlier mark; an issue held on a
  question keeps its `[?]` row. `park.sh` now exits 2 with a usage line on a
  third positional argument or an unknown flag, where it ignored extras.

- **Added: a no-progress watchdog for unattended sessions (#932).**
  `scripts/watchdog.sh check <project> <issue> --transcript <path> [--since
  <ISO time>]` answers a launcher's one question about one session: `ok` (exit
  0), or `stalled no-progress limit=…s age=…s last=<source> at=<time>` (exit
  3) when neither the transcript, a subagent's transcript, a devagent script, a
  dispatch, a `watchdog.sh heartbeat` nor a wrapped command moved within the
  limit. Exit 1 means it could not tell and exit 2 a wrong call. It kills
  nothing and writes nothing; what to do about a stall is the launcher's.
  `DEVAGENT_WATCHDOG_TRANSCRIPT` can carry the path for a Windows launcher. In
  an unattended session (`DEVAGENT_UNATTENDED` set, a UUID in
  `CLAUDE_CODE_SESSION_ID`) every devagent script records its entry under
  `$(devagent_home)/state/watchdog/<session id>/`. When the launcher also sets
  `DEVAGENT_WATCHDOG_WRAP`, `next` prints one line after its `dispatch:` header
  telling the session to run long commands as
  `bash "<plugin_root>/libexec/long-run.sh" <command>`. **Launcher action:** set
  `DEVAGENT_WATCHDOG_WRAP` only after granting
  `Bash(bash "<plugin_root>/libexec/long-run.sh" *)`, which is the same as
  allowing every command; without that rule the wrapped form is denied. No
  devagent command or skill grants the wrapper, and it refuses to run when its
  path is spelled with a `.` or `..` segment (the skills' `scripts/*` grant
  matches `scripts/../libexec/…` as text). That wrapper passes the
  command's output, stdin and exit code through unchanged, counts the output as
  progress, and keeps a capped log per run under `state/watchdog/logs/`; old
  logs and session directories are removed after 14 days. `--silent <N>`,
  `<N>m` or `<N>s` on the wrapper or on `heartbeat` declares a silent window,
  refused above the operator's maximum. Four optional config keys, in seconds:
  `watchdog_no_progress_secs` (1200), `watchdog_telemetry_secs` (180),
  `watchdog_silent_max_secs` (3600, `[defaults]` only) and
  `analyze_silent_secs`; `/devagent:doctor` checks them and fails any
  `watchdog_` key it does not know (a misspelling, or a key a later release
  adds). `imPlan_template.md` gains a `## Declared silent windows`
  section. Attended sessions get no heartbeat directory and no wrapping line,
  but their wrapped runs still write logs (next entry). Spec
  §7.3 has the contract and `docs/configuration.md` the keys.

- **Changed: run-suite and the analyze legs run under the long-run wrapper (#932).**
  `run-suite.sh`'s bats and pytest captures and every leg of
  `analyze-sanitizers.sh` and `analyze-static.sh` now run through
  `libexec/long-run.sh`, attended or not. Artifacts, exit codes and the `timed
  out` text are unchanged; each run also leaves a log under
  `$(devagent_home)/state/watchdog/logs/` (`no-session.<run>…` in an attended
  session; directory `0700`, logs `0600`, since a log holds the command's whole
  output, even output the caller discards). A leg now returns when its output
  closes, not when its command exits: a build or test that leaves a child
  holding stdout or stderr keeps the leg open past `analyze_timeout`. The
  wrapper needs `python3`; without one that runs, the command
  runs unwrapped after one warning. An `analyze_silent_secs` above
  `watchdog_silent_max_secs` now stops step 13 before any leg runs.

- **Changed: a refusal in an unattended session may leave one file (#932).**
  A trust refusal (exit 9) or a quarantine refusal (exit 11) still writes no
  issue state, but in an unattended session the script's entry has already
  moved `state/watchdog/<session id>/script`. Nothing else is written, and
  nothing at all in an attended session.

- **Added: under a trust policy, pull quarantines pulled text that holds
  invisible or unassigned characters (#923).** The floor gains a third check,
  `chars`: a ticket whose title, body, labels, state or author holds a
  Bidi_Control or Default_Ignorable_Code_Point character, a format (Cf),
  unassigned (Cn) or surrogate (Cs) code point, a control character other than
  TAB, LF and CR, or invalid UTF-8 quarantines with `chars` (exit 6). The set
  is pinned to Unicode 16.0.0 from vendored UCD files (`scripts/lib/ucd/`),
  never from the running Python's `unicodedata`. The marker gains an optional
  line, `detail: <field> line <n> <U+XXXX|0xHH>[ (+N more)]`, naming the first
  hit; `quarantine_print` shows it after `Reason:`. Characters the policy's
  `allowed_chars` lists pass, in runs of at most two, and reach `issue.md` as
  `<U+XXXX>`. The render also writes a mixed-script record,
  `issue.md.mixed.json`, beside the staged file for the screen (#717); it is
  removed with the staged file. With no policy in scope pull is unchanged. See
  `commands/pull.md` and spec §3.3, §3.8, §9.3.
  Operator notes: a subdivision-flag emoji always quarantines (its Tags
  characters form a run longer than two), and so does an emoji sequence whose
  joiners and variation selectors `allowed_chars` does not list; a `chars`
  quarantine released without editing the text, removing the label or listing
  the character quarantines again on every pull, #953 included. A C0 control
  or DEL in the title or a header value stays #715's visible `<U+00HH>` and
  does not quarantine; in the body it does. Measured on 2026-11-23 (Python
  3.13, start-up included): rendering and scanning a 1 MB ticket takes under
  2 s, a body of lone CRs included; a ticket made of mixed-script words
  writes a record up to about sixteen times its size into the staging dir,
  removed with it when `size_cap` quarantines the ticket. A character
  assigned after Unicode 16.0 counts as unassigned and quarantines; list it in
  `allowed_chars` to let it through.

- **Fixed: tree-guard message names the right state home; divergent pinned worktree_path warns (#879).**
  The #571 tree guard's `TREE MISMATCH` refusal no longer says "set
  worktree_path in ~/.claude/devagent/state/<project>.toml". It names
  `[context.<issue>].worktree_path` in the real state file, with the issue id
  filled in. While that issue is the shared `active_issue`, it also names the
  top-level `worktree_path`, because the two must agree and a park re-snapshots
  the table from the top level. A pinned or arg'd `state_ctx_get … worktree_path`
  read now warns once on stderr when the table value is empty beside a non-empty
  top-level value for the shared issue. The returned value and exit code are
  unchanged: the table still wins (#240). ship, commit and oneshot-zerodiff now
  show that warning. `active_tree_resolve` callers do not: its read stays muted
  and skips the check. The check costs at most two extra state reads, and only
  when the pinned read comes back empty. That includes a table miss, where the
  reads repeat what the existing fallback already did.

- **Added: `/devagent:actuals` builds the per-issue actuals document, and the
  portfolio carries it (#735).** `scripts/actuals.sh [--archive DIR]
  [--project P] [--out PATH | --stdout] [--if-stale]` joins, per
  `(project, issue)`, cost-report's tokens (input-token equivalents, with raw
  per-model counts beside them), agent and operator time and sessions with
  milestones' dated events, into `<devagent_home>/actuals.json`: versioned
  (`actuals_version` 1.0), sorted, written owner-only, refused under a
  project's dirs or in a git work tree. Every source consulted is a `sources`
  row; a missing one never fails the build. The per-project milestones runs
  overlap (up to 6), so a 14-project build took about 64 s. Portfolio schema
  1.3 defines the per-issue `actuals` slot and adds optional project and
  top-level `actuals`; the producer copies the file's objects (null, with one
  `actuals_unavailable` entry per project, when the file is missing, unusable
  or more than 7 days old) and still only reads. Cleanup, inside its
  `[archive]` gate, rebuilds a stale file in the background without waiting.
  Changed: cost-report `--json` and `--overhead --json` objects gain `raw`.
  `portfolio.py build` now requires `PORTFOLIO_ACTUALS` and `build_document`
  a third argument. `portfolio.sh --out` now refuses a path inside any git
  work tree: the document carries session ids and working directories.
  Cleanup's next close reports a background rebuild that failed, timed out,
  or lost a source the old file had (`actuals.sh --if-stale` exit 4). Operator note: the new `[archive].actuals_max_age_hours`
  (default 24, at most 168) makes a pre-#735 plugin refuse the `[archive]`
  table, so set it only after every install reading that config is upgraded.

- **Added: `/devagent:milestones` prints each issue's dated milestones (#734).**
  `scripts/milestones.sh [project] [--issue <issue-id> | --all] [--json]`
  prints one row per event of each issue in scope: `opened` and `closed`
  from the tracker's `issue-list`, `mr_opened` and `mr_merged` (with the
  MR's URL and base branch) from the code host's `issue-mrs`, and
  `step_done`, `step_note`, `parked`, `resumed`, `revision_started` and
  `log` from the issue's `checklist.md` log, with the log's zone assumed
  from the checklist's `Created:` offset. Per-issue spans follow
  (opened to merged, opened to closed, first step to closed, time parked).
  The default scope is every checklist issue plus every open tracker
  issue; `--all` adds closed ones. A failed source prints one WARNING and a
  `missing:` line and never fails the run. It is read-only. Changed: the
  `issue-mrs` `mr` line gains an optional trailing `<url>`/`<base>` pair,
  which the GitHub and GitLab backends now print (GitHub asks for both in
  the same GraphQL query); 6-field lines still parse. Spec §13.5 has the
  contract.

- **Added: under a trust policy, pull stages the fetched ticket and gates it
  on a deterministic floor (#715).** In scope, pull fetches into
  `state/staging/` under devAgent's state directory, renders the candidate
  `issue.md` there with the comments reduced to a count
  (`Comments not rendered under trust: N`), and runs two checks on it before
  anything reads or prints it: `steering` (every `## Workflow flags` key line
  and every `tier:*` label must be listed in the policy's `allowed_steering`)
  and `size` (the candidate's bytes against `size_cap`). A failing check
  quarantines the ticket (exit 6) and writes nothing but the marker; a re-pull
  of an issue in work leaves its old `issue.md` untouched. On PASS the
  candidate becomes `issue.md`. Until then pull prints no ticket text, the
  backend's stderr included; a failed fetch, a layout defect or a missing
  verdict exits 1 with nothing written. With no policy in scope pull is
  unchanged. See `commands/pull.md` and spec §3.3, §9.3.
  Operator notes: an empty `allowed_steering` quarantines every ticket that
  carries a flags key or a `tier:*` label (22 of the 376 devagent tickets
  measured on 2026-11-20); this queue uses six entries, `tier: standard`,
  `research: required`, `spike: required`, `tier:check-fable`,
  `tier:impl-fable` and `tier:impl-sonnet`. The first trusted re-pull of an
  issue in work drops comment text from its `issue.md`, so scope amendments
  posted as comments stop reaching draft, scope and preship until #953. A
  released `steering` or `size` quarantine quarantines again on the next pull
  unless the ticket or the policy changed, also until #953.

- **Changed: GitHub `fetch` renders an issue title on one line (#715).**
  `scripts/issue/github.sh` turns a CR or LF in a title into a space, with or
  without a trust policy, so a title can no longer forge the `- Labels:`
  header line that pull reads steering from. A title that truly holds a line
  break now shows it as a space in `issue.md`.

- **Changed: trust policy `allowed_steering` is a closed set, and `size_cap`
  has a default (#715).** `allowed_steering` was a free-form list of strings
  with no consumer. Each entry must now be one exact steering value the
  scaffold would apply (`tier: <tier>`, `tier: <model>-checking`,
  `research: required`, `spike: required`, `implementation-model: <model>`,
  `checking-model: <model>`, or a `tier:impl-<model>`, `tier:check-<model>` or
  `tier:<model>-checking` label; spec §3.8), so one illegal entry now refuses
  every trust entry point (exit 9). Its default is `[]`. `size_cap` defaults to
  65536 bytes and refuses a value over 2147483647. Every policy's digest moves
  once, because both defaults now enter it; a policy that sets neither key
  loads unchanged.

## [3.4.0] — 2026-11-19

A minor release: a new command, new config and two fixes for unattended
runs, with no change that breaks an existing project's `config.toml`, devdoc
layout or command contract. Added: `/devagent:wbs exclude`, which writes a
`wbs-exclude` line in `WBS.md` for you; an optional `[capacity]` config that
`doctor` checks; a devDoc sync at cleanup, so with an `origin`,
`commit_devdoc` now also means fetch, merge and push, and
`/devagent:status` counts devDoc commits not yet on origin; and the launcher
contract (a notifications file and the `DEVAGENT_UNATTENDED` marker), which
no script writes to yet. Fixed: `/devagent:prune` no longer halts an
unattended run on a one-task plan, and `/devagent:implement` keeps the work
in the issue's recorded tree and leaves integrating the branch to ship and
mergemr.

- **Fixed: `/devagent:implement` keeps the work in the issue's recorded tree (#1153).**
  On `superpowers:executing-plans`, a switch to
  `subagent-driven-development` and the no-draft direct path, it now states
  devagent's worktree preference: work in place in the recorded tree
  (`worktree_path` when set, else `source_dir`) and create or enter no other
  worktree. It also leaves the issue branch's integration to ship and
  mergemr: no `finishing-a-development-branch`, and no merge, push, delete
  or pull request of that branch. On a checklist with no branch step (a
  one-shot), a push, merge or pull request that the issue names as the
  work is still done. Checked with superpowers 7.0.2 in three unattended
  runs, which kept the work on the issue branch in `source_dir`. The
  original failure is intermittent, and a control run on the old text did
  not reproduce it.
  The no-superpowers fallback is unchanged.

- **Added: cleanup syncs devDoc with origin and reports a failed sync (#1148).**
  At the end of every close with `commit_devdoc = true`, a devDoc in git and an
  `origin`, cleanup fetches origin's branch of the local branch's name, merges
  it in (one `devagent` merge commit when the two diverged; never a rebase),
  and pushes, carrying commits from `statusreport`, the pothole register and
  earlier failed pushes too. The network calls run unlocked under one budget,
  `DEVAGENT_DEVDOC_SYNC_SECS` (1-99999 s, default 30). A conflict, a file in
  the way or a busy lock changes nothing (a push refused or skipped after a
  merge keeps the merge commit locally for the next close to push), and each
  prints one `WARNING: devDoc sync …` line with the reason and the next step;
  cleanup still exits 0. A host without coreutils `timeout` skips the sync on
  every close. `/devagent:status` now prints
  `devDoc <repo>: <N> commits not on origin/<branch>, oldest <date>` for each
  devDoc repository with unpushed commits. With an origin, `commit_devdoc` now
  also means fetch, merge and push.

- **Fixed: `/devagent:prune` no longer halts on a one-task plan (#1078).**
  On a one-task plan with no `[defer]` item, nothing substantive out of
  scope, and no operator note (`$NOTE`), it logs
  `nothing to prune: one-task plan`, leaves an empty enhancements file for
  tighten, and marks the step `[-]`, so `next --auto` goes on to tighten.
  With a note, it still asks.

- **Added: a launcher notifications file and an unattended marker (#961).**
  `scripts/lib/notify.sh` is the one appender of
  `$(devagent_home)/state/notifications.jsonl`: `notify_append` writes one
  version-1 JSON line under a lock (10 s bound), `notify.sh --check` runs the
  same field checks without writing, and `notify.sh --rotate <new-name>`
  renames the file under the lock. `devagent_unattended` in
  `scripts/lib/paths.sh` reads the `DEVAGENT_UNATTENDED` marker a launcher
  sets; the test suite unsets it. No script writes a line yet: the writers
  arrive with #962, #964, #965, #966 and #972. Spec §7.3 has the contract.

- **Added: `/devagent:wbs exclude` writes a wbs-exclude line (#761).**
  `/devagent:wbs exclude [project] <issue-id>...` adds the ids to one
  `<!-- wbs-exclude: ... -->` line in `WBS.md`, so `wbs init --merge` and
  `wbs update` leave those issues out. It checks every id first, with no
  tracker call: a bad id, or a project with no source that has backend,
  repo and `dir_prefix`, exits 2 and writes nothing. Ids already listed,
  by the rule `wbs update` reads the lines with, are skipped. The line goes
  after the last exclusion line, with its indentation, or at the end, and
  is written under the devDoc lock only when the file gains that one line
  and a re-parse lists exactly the new ids. It never removes or re-glyphs
  a leaf.

- **Added: declare operator capacity in config, checked by doctor (#743).**
  A shared `[capacity]` table (operator hours, lane hours, the lane pool,
  and a weekly and per-window token budget in weighted input-token
  equivalents) and an optional `[project.<name>.capacity]` table (priority,
  lane cap, `paused`, deadline, reservations) declare what the operator can
  give devagent each week. `scripts/capacity.sh` resolves and validates them
  into a versioned JSON document and exits 3 with one
  `capacity: <where>: <rule>` line per violation. A bare `doctor` now ends
  with a `[capacity]` block: two lines when nothing is declared
  (`[capacity]` and `OK   capacity: not declared (forecasting off)`), a FAIL
  per violation, and a WARN per unknown key. `doctor <project>` is
  unchanged. devagent does not know the subscription's limits: the example
  values in the config skeleton and `docs/configuration.md` are examples.
  Dividing capacity and forecasting are planned (#744).

## [3.3.0] — 2026-11-18

A minor release: new features and one changed default, with no change that
breaks an existing project's `config.toml`, devdoc layout or command contract.
Added: changelog entry files (`changelog.d/` and `scripts/changelog.py`) and a
"What's new" page on the docs site. Changed: under the built-in
`phase_breaks` default, `--auto` no longer stops before updatewbs once the PR
is merged, so the close-out steps run in the mergemr session (an explicit
`phase_breaks` keeps its breaks). Fixed: `next --through` and `--auto` find
their chain target by name in the active revision block, and
`/devagent:portfolio` no longer aborts or hangs on a broken schema file,
over-long step numbers or non-regular checklist files. The install and
workflow ("How it works") pages were rewritten.

- **Added: changelog entry files (#1127).** A pull request records its
  changelog entry as `changelog.d/<issue>.md` (or `<slug>.md` for a change
  with no issue) instead of editing `## [Unreleased]` in `CHANGELOG.md`, so
  two open pull requests no longer conflict there. `python3
  scripts/changelog.py check` reports every problem in those files, `preview`
  prints the section a release would write, and `release <version> <date>`
  (with `--intro <file>` for the opening paragraph) compiles them into
  `CHANGELOG.md` and deletes the files it used; `release <version> --fold`
  adds an entry that merged after the release change was cut. A test that
  reads changelog entries reads them through `changelog_text`
  (`tests/lib/changelog-text.bash`), so its pin passes before and after the
  release that moves the entry.

- **Changed: the release steps (#1127).** README's "Versioning & releases"
  now has the release change run `python3 scripts/changelog.py release`
  instead of moving entries by hand, and tags only when `preview` on master
  prints just the `## [Unreleased]` heading. Entries already under
  `## [Unreleased]`, and any an older pull request still adds there, ship with
  the next release.

- **Fixed: portfolio input readers, exits and output rail (#1050).** A broken
  schema file, an over-long step number, or a FIFO or other non-regular
  `checklist.md`/`STUCK` no longer aborts or hangs a `/devagent:portfolio` run
  (a regular file too large to read, and a file swapped for a FIFO between the
  check and the read, still can). A schema file that cannot be read or linted
  (or whose major version differs) exits 3 with one
  `portfolio: self-check: schema:` line, not a traceback. A step number beyond
  the interpreter's integer-string limit, and a FIFO or other non-regular
  `checklist.md`/`STUCK` (never opened now), are per-issue
  `checklist_unreadable`/`stuck_unreadable` entries. An `issue:` value ending
  in `.` or matching an issue dir only case-insensitively is `issue_not_id` and
  its dir is not read; on case-insensitive or Win32 hosts such a value now
  reads `absent` with `issue_not_id` instead of reading the other dir. When the
  devdoc cannot be listed, a present issue dir is reported unreadable rather
  than read unverified. A known `key:value` with no space after a missing comma
  (`{issue: X est:1w}`) is `meta_unreadable`. Inline link bullets
  (`- [text](url)`) are no longer `near_miss_line`. `--out` under
  `<source_dir>-wt` (the default worktree root) is refused; portfolio and
  trust's forbid list now share one rule, `worktree_root_rule` in
  `scripts/lib/config.sh` (same trust output, no extra config reads).

- **Added: the "What's new" page (#1002).** `docs-site/whats-new.md` lists
  what devagent has gained since 1.0.0, each item linking the first release
  that has it, and states where it is heading as themes with no issue numbers or
  target dates, under the date the roadmap was last checked.
  `docs-site/whats-new-sources.txt` ties each item to its CHANGELOG bullet;
  `tests/lib/whats-new-check.py` checks the items against this file and
  `git tag`, the roadmap's wording, and its "last checked" date,
  which may not be older than the newest release. README's release steps gain
  the two-half re-check, and the suite now needs the release tags in the clone
  (`git fetch --tags`, or `upstream` in a fork).

- **Changed: the workflow page is now "How it works" (#1001).**
  `docs-site/workflow.md` opens with the idea (plan first, fresh eyes on the
  plan and the finished change, a written record), then the five phases read
  from `docs-site/phases.txt`. The step table's Phase column uses those phases,
  and a new Why column gives one sentence per step on why that gate exists. A
  new "When it stops" section covers waiting `[?]`, stuck `[!]`, phase breaks
  and `--through`; the numbering, merge and other-stop mechanics move to a
  closing Details section. README's step groups move to the same five phases.
  New checks hold the Phase and Why columns, the text before the table (no issue
  numbers or config keys), the stop section and its commands' argument hints,
  the phase bullets on the page and in README, and the built title and nav
  label. The 1.0 page's anchors `#numbering`, `#step-table` and
  `#checklist-glyphs` are gone; no in-repo link used them.

- **Changed: the install page (#999).** `docs-site/install.md` is now three
  short parts in 60 lines: prerequisites in plain words, the two install
  commands with the optional superpowers commands, and a three-line first run
  that sends setup to the Quickstart and ends on `/devagent:doctor <project>`.
  Contributor facts moved to `CONTRIBUTING.md` (the pytest-interpreter rule is
  new there), and the grant forms and version ranges stay on README, linked.
  README's Supported platforms paragraph is reordered, same facts, user claims
  first; the page copies that prefix word for word, by test. The install-page
  tests now check facts: every tool on the page is in README's Prerequisites,
  and the page shows no issue number. The shellcheck token floor is 13 (was
  14); the Claude Code token floor stays at 5, the measured count.

- **Changed: no phase break after a merged PR (#933).** The built-in
  `phase_breaks` default no longer breaks before updatewbs once the
  active revision's mergemr row is `[x]` (or `[-]` because ship was `[-]`), so
  `--auto` runs steps 21-24 (updatewbs, impact, lessonslearned, cleanup) in
  the mergemr session. A checklist with no mergemr row (older than #899), a
  mergemr not yet done, or an abandoned PR keeps the break. An explicit
  `phase_breaks` in a project or `[defaults]`, including a copied
  `"implement quality updatewbs"`, keeps the break as before; `""` and
  `--no-breaks` still disable all breaks. Cost: one session now carries its
  history through the close-out; #670 measured steps 21-24 of Issue-660 at
  5.0M input-token equivalents.

- **Fixed: `next --through` and `--auto` find the chain target by name in the
  active revision block (#1029).** The chain-target check took the target's
  number from its first row in the file and read that number's glyph in the
  active block. On a checklist whose older block numbers the target differently
  (an unmigrated block from before a renumber, then a revision), that number
  lands on another step. A done row stopped the chain early (`--auto` stopped
  before `cleanup`), and a pending one let it run past the target into `ship`
  and `mergemr`. Both the `--through` validation and the per-step check now
  read the target's own row in the active block, matching the name exactly
  rather than as a regex, so a hand-annotated row (`24. cleanup: note`) is now
  a valid target. A `--through` step that is only in an older revision block,
  such as `spike` on a revised checklist, is now refused: pick a step from the
  active revision, or, if that older row is still pending, run
  `/devagent:<step> <project>` directly. It used to stop or run on according to
  that older row. Under a bare `--auto` the refusal names `--auto`, not the
  `--through cleanup` it implies.

## [3.2.0] — 2026-11-17

A minor release: new options and features, with no change that breaks an
existing project's `config.toml`, devdoc layout or command contract. Added:
the local code backend, capture-time model-tier proposals, the WBS estimate
contract (`est` units and ranges, the `tok` key), and accepting a
merge-forward that leaves the branch diff unchanged. `/devagent:preship` now
runs an evidence and MR-claims preflight before the verifier, and the docs
site moved to the shared family template with a new landing page. `local` is
now a built-in code backend name, so a custom backend saved as
`scripts/code/local.sh` should be renamed.

- **Added: the WBS estimate contract (#737).** The template note and spec
  §13.1 now say what `est` measures: agent time, in `h`, `d` and `w` units of
  1, 8 and 40 agent hours. A new `tok` key holds the token estimate, in
  cost-report's input-token equivalents with a `k` or `M` suffix, and is a
  known key (no longer listed in `meta_unknown_keys`). Either key takes a
  `low-high` range with one trailing unit (`est: 2-4d`, `tok: 1-3M`). Each
  value falls in one class per key: absent, placeholder, time, non-time or
  unparseable for `est`, and absent, placeholder, tokens or unparseable for
  `tok`. `classify_estimate` in `scripts/lib/wbs-parser.py` is the one
  classifier. The portfolio now classifies through it, so a range reads
  `time` with two bounds instead of `unparseable`, and it reports an
  unparseable `tok` as `tok_unparseable`. The template's example estimate
  `0w` is now the placeholder `?w`.

- **Added: accept a merge-forward that leaves the branch diff unchanged (#1125).**
  A project that sets `[project.<name>.merge_forward] verify = "ci"` can re-record
  `verified_head` after a merge-forward with `scripts/preship-verified-head.sh
  forward <project>` instead of a full `/devagent:preship`. It accepts only git's
  own merge of the base (`git merge-tree`), plus keeping both sides of a conflict
  in a file listed in `append_only` (for example `CHANGELOG.md`), and refuses with
  a named condition otherwise. Step 20 merges such a head only on green CI, and
  rule 14 now names the conflicted paths, and this remedy when it applies.
  `/devagent:doctor` reports a bad table.

- **Changed: the landing page (#998).** The site's front page is now a
  hand-written `docs-site/index.html` in place of `index.md`: the promise,
  README's two install commands with copy buttons, a lesson-0 path for
  newcomers, the five-phase loop as a diagram with every step listed, why
  devAgent is different (with the requirement count, filled at build time),
  and the start-small and family strips, each item's "coming" or live state
  read from `live.txt`. The tab title is the page's promise and the nav label
  is "Home". `docs-site/phases.txt` records which checklist steps each phase
  holds. `live.txt` gains site-only keys for the strips, and its requirement
  count now uses `tests/test_own_requirements.py`'s rule. The landing page
  drops the slash-command count, so that sweep's floor is now 6 homes.

- **Changed: preship checks evidence and MR-body claims before the verifier
  (#1122).** `/devagent:preship` now runs a main-session preflight before the
  head pin. `scripts/preship-evidence.sh --attestable-exit` (a new opt-in
  flag: exit 4 when every failure is an attestation not supplied) stops the
  step `[!]` before any dispatch on any other failure, and moves an older
  `preship.md` aside. The new read-only `scripts/claims-check.sh <project>
  <Issue-N>` reports `mr.md` claims that differ from the branch (bats and
  pytest per-file counts, suite totals, commit and file counts, cited
  commits, the sign-off box), and the session may now edit `mr.md` before the
  verifier reads it: it corrects, names the commit, or leaves a line as
  written, and logs each, every call through the new
  `scripts/preship-preflight.sh`. Each pytest collection the check runs is
  bounded by `DEVAGENT_COLLECT_TIMEOUT` seconds (default 30). The verifier and
  its dispatch contract are unchanged. `log_append` now writes a message byte for byte: a backslash in a
  logged line is no longer an escape. `core-draft-mr` states the count forms and how to derive them;
  `run-suite.sh`'s child env list moved to `SUITE_CHILD_UNSET` in
  `scripts/lib/config.sh`; `scripts/lib/baseline.sh` gains the no-fetch
  `baseline_ref_name`.

- **Changed: the configuration and concurrency pages moved to `docs/` (#997).**
  `docs-site/configuration.md` and `docs-site/concurrency.md` are now
  `docs/configuration.md` and `docs/concurrency.md`, rendered by GitHub next to
  the spec. Their old site URLs (`configuration.html`, `concurrency.html`) are
  stubs linking there, and a short Reference page in the site's nav links them,
  the design spec and `docs/requirements.md`. `tests/docs-site.bats` now pins
  facts rather than page wording: its checks live in
  `tests/lib/docs-site-checks.bash`, every check has a mutation leg, and the page
  set is the index's own list.

- **Added: the local code backend (#1016).** `code_source.backend = "local"`
  ships without a forge: nothing is pushed and `push_mr` is not asked; ship
  prints its plan and records a local MR under the source repo's git dir,
  named by a `local:` reference. `mr-state` reads that record and branch
  ancestry, so a hand merge reads `merged`; `merge-mr` exits 78 until #1010.
  The branch step resolves a local `default_baseline` as a local branch,
  with no fetch, the CI line reads `CI not applicable: local code backend`,
  and under a trust policy a local project in scope refuses
  (`local-backend`, exit 9). Needs
  git 2.31 or newer. `local` is now a built-in code backend name, so a
  custom backend saved as `scripts/code/local.sh` is replaced; rename it.
  `bc_urlenc` joins `scripts/lib/backend-common.sh` (#793's encoder).

- **Added: capture-time model-tier proposals (#1101).** `/devagent:capture`
  now writes `Captures/<slug>/tiers.toml` for an issue draft whose body argues
  for a model tier other than the project's (keys `thinking`, `checking`,
  `reason_thinking`, `reason_checking`; an epic gets none), and
  `/devagent:crrf` runs that step on each promoted child. `file.sh` validates
  the file before the gate (an invalid one exits 3, nothing created) and
  turns only a departure from the project's class tier (`step_models.<class>`,
  else `default`; the project is the one that owns the devdoc) into a
  `tier:impl-<token>` / `tier:check-<token>` label, which the first pull
  writes into the per-issue marker. The gate plan lists the labels on a
  `labels:` line; after filing, one `file.sh: tier <class>=<token>: <outcome>`
  line per class goes to stderr (stdout is still the URL alone). github,
  gitlab and custom backends look each label up with `state-exists` first: a
  missing label is left off and reported, and
  github and gitlab print its create command (never run, #87); jira and disk
  take it unchecked. Until #1042, a missing GitHub label reads
  `label missing` when a similar label exists and `lookup failed` when none
  does; both leave it off. The crrf manifest gains a Tier proposal column.
  pull.sh and the backends are unchanged. Known gap: a labelled class's
  marker line overrides that class's `step_models.<N>` pins. The capture path
  refuses a multi-token value that `model_token_is_legal` still accepts
  (`"fable inherit"`); the source fix is #1117.

- **Added: the docs site is built on a shared family template (#996).**
  Four family files under `scripts/docs-site/static/`, all `family v1.0`,
  are what the devagent, Gantry and Journeyman sites copy byte for byte:
  `family.css` (the palette as separate light and dark sets, the type scale,
  the graph-paper grid), `family.js` (the animation setting: the first page
  view plays once, a footer control turns animations on or off,
  `prefers-reduced-motion` always wins; it exports `familyAnimationsOn()` and
  `familyPlayOnce(name)` under the storage key `mtibbits-family-v1`), and
  the `family-topbar.html` and `family-footer.html` partials. The build
  inserts the partials into every page as plain HTML and fills two
  build-time placeholders, `{{live:<key>|<label>}}` and `{{count:<key>}}`,
  from `docs-site/live.txt` (which family sites are live; Gantry and Learn
  show "coming"). An unknown or zero placeholder fails the build (exit 5); a
  malformed `live.txt` or a missing family file exits 4.

## [3.1.0] — 2026-11-14

A minor release: new options and features, with no change that breaks an
existing project's `config.toml`, devdoc layout or command contract. Added:
the disk issue backend, the `starter` checklist tier, the `P0` WBS
priority, cross-project `depends_on`, `cost-report --overhead`, and a Git Bash
CI job. One default moved: a `/devagent:pull` with no source flag now reads
`default_issue_source` (#1099). A project with both trackers configured that
pulls from its fork first should set `default_issue_source = "fork"` once.
The old positional `<project> origin|fork <N>` form still works.

- **Changed: `/devagent:pull <project> <issue-num> [--origin|--fork]` takes
  its source from config (#1099).** A flagless pull reads the new
  `[project.<p>] default_issue_source` (`"origin"` or `"fork"`), else the
  project's only configured issue source (its `backend` is set), else
  `origin`. `--origin`/`--fork` pick a source for one pull and may come
  anywhere after `<project>`. A bad key stops a flagless pull naming it, and
  `/devagent:doctor` reports the key: OK when valid, FAIL when bad, WARN when
  both sources are configured and it is unset. The positional
  `<project> origin|fork <N>` form is still accepted and unadvertised, so
  automation that sends it keeps working; only a source flag after its
  number is new (a usage error). Every successful
  pull now prints one stdout line, `pulled <id>` (a machine-read contract,
  `commands/pull.md`); the pull trust golden was re-captured for it
  (`tests/fixtures/trust-golden/pull.*`, only `pull.out` gained the line).
  `/devagent:file`'s documented default target and `/devagent:crrf`'s filing
  target follow the same rule. cost-report keys a new-form pull like the old
  form, and a tokenless pull now attributes, reversing #730's no-op; a
  positional pull with a trailing note now attributes too, as pull.sh always
  accepted it. Upgrade: a fork-first project with both trackers sets
  `default_issue_source = "fork"` once. `scripts/lib/issue-source.sh` holds
  the flag parse and the default, for #1098 to reuse.

- **Added: a Git Bash CI job for `gitbash`-tagged test files (#1096).**
  `.github/workflows/gitbash.yml` runs every bats file carrying the column-0
  line `# bats file_tags=gitbash` under real Git Bash on a pinned
  `windows-2025` runner, with bats 1.14.0 cloned at its release tag and
  checked against its commit. The check run is named
  `Git Bash tagged files`. `scripts/ci/gitbash-tagged.sh` selects the files
  (no `bats --filter-tags`), runs each in its own bats invocation and fails
  the job on a failed test, a skip without a reason, a file whose every
  test skipped, an empty tag list or a malformed tag line. README's
  "Running the test suite" documents the tag; the platform statements in
  README, CONTRIBUTING, the install page and QA-7 now say CI runs the
  tagged files on Windows.
- **Added: cost-report --overhead, unattributed cost as per-project overhead
  (#732, epic #729).** `cost-report.sh --overhead` places each
  `(no project)/(no issue)` call by the first rule that applies: the
  session's most recent hint (a typed `/devagent:<cmd>` naming a known
  project and no issue, or Bash `DEVAGENT_PROJECT=<project>`), else the
  project whose `source_dir`, `worktree_root` or `devdoc_dir` holds the
  record's cwd, else `(unassigned) <cwd>`. Lines read
  `<project>/(overhead): …; hint N, cwd N` and `(unassigned) <cwd>: …`, and
  sum to the `(no project)/(no issue)` total; `--json` adds rules and
  sources. Paths follow the spec's §8.1 containment rule (identity first,
  then only the drive letter ignores case), not the issue's broader
  "case-insensitively on Windows". Output without `--overhead` is unchanged.

- **Added: the `starter` checklist tier (#989).** `docs-only` plus
  implement: pull, draft, branch, implement, document, commit, draftmr,
  review, preship, ship, mergetoall (skipped unless `all_prs_branch` is
  set), mergemr and cleanup. Choose it per issue with `tier: starter` in
  `## Workflow flags` before the first pull; no config default changes. A
  later MR-feedback revise appends the standard-shaped revision block, as
  for every non-standard tier.
- **Fixed: implement and document no longer halt on a plan with no
  `## Definition of done` when the active revision block has no tighten
  row (#989).** Tighten writes that section, so on `docs-only`, `research`
  and `starter` issues the plan's tasks and the issue's acceptance
  criteria are the work statement; a tier with tighten (standard, perf)
  still halts.
- **Added: the disk issue backend (#1009, epic #1007).** With
  `backend = "disk"` and `repo = "<absolute folder>"` under
  `[project.<name>.issue_source]`, issues are `<N>.md` files in that folder
  (format: `docs/disk-issues.md`), with no account and no network. `disk`
  is now a built-in issue backend name, so a custom backend saved as
  `scripts/issue/disk.sh` is replaced; rename it. Under a trust policy a
  disk project is refused (exit 9).
- **Changed: `/devagent:file` reads its backend from config (#1009).** With no
  trust policy and `DEVAGENT_ISSUE_BACKEND` unset, `capture/file.sh` takes the
  backend from the project that owns `DEVAGENT_DEVDOC_DIR`, and fills in the
  repo and backend-dir variables the environment leaves unset. This holds for
  every backend, not only disk; an exported value still wins.
- **Added: `priority: P0`, one WBS priority above P1 (#889).** The scale is
  now P0 to P4, P0 the most urgent; a missing or malformed value still
  counts as P3. `wbs order` and `wbs update` sort a P0 sibling ahead of P1
  and pass it to the siblings it waits on, like any other priority; devagent
  gives P0 no other meaning. A `WBS.md` with no `P0` orders exactly as
  before. A `WBS.md` created from the old template keeps its note
  `priority (P1-P4)` (notes are kept byte-for-byte); edit it to
  `priority (P0-P4)` by hand.
- **Changed: the WBS priority warning names P0 (#889).** It now reads
  `line N: priority '<v>' is not P0, P1, P2, P3 or P4; ignored` (3.0.0 said
  `is not P1, P2, P3 or P4`). Not breaking: no command, flag or file format
  changes meaning; a script matching the old warning text must update.
- **Added: disk issue file format reader and writer (#1008, epic #1007).**
  `scripts/lib/disk-issue.py` is the one parser and writer for `<folder>/<N>.md`
  issue files: `parse`, `list`, `check`, `set` and `create`, with pinned JSON
  fields and exit codes. Writes are atomic, keep each file's line endings, BOM
  and mode, never edit a faulty file, and never overwrite on `create`.
  `docs/disk-issues.md` documents the format. No caller uses it yet.
- **Changed: the docs-site build checks an allowlist of what the site may load
  instead of banning substrings (#1030).** After link closure the build runs
  `scripts/docs-site/check-fetches.py` over every built file. Each file is
  scanned, counted as a listed binary type, or refused. A remote URL is refused
  in HTML and SVG attributes, inline and file JavaScript strings, and CSS
  strings and `url()` (the scanner's header lists its known blind spots). So are `<iframe>`,
  `<object>`, `<embed>`, scripts and handlers on surfaces with no CSP, and
  markup that the scanner and a browser parse differently. Every page and
  moved-page stub now carries the site's Content-Security-Policy `<meta>`, and
  the scan requires it. New exit codes: 7 (the built site breaks the fetch
  policy; one `check-fetches: <file>:<line>: <reason>` line each) and 8 (the
  scan did not complete). Exit 3 now also names a python3 that is missing,
  cannot run, is older than 3.8, or has an html.parser without the 2025
  security fixes (`DEVAGENT_PYTHON` names another interpreter).
- **Added: cross-project `depends_on` entries in `WBS.md` (#887).** A
  `depends_on` entry may name another configured project's issue as
  `<project>:<issue>`. `wbs order` and `wbs update` read a prefix equal to the
  project's own name as the bare id, and a foreign entry constrains nothing;
  every writer keeps foreign entries byte-for-byte. `wbs show` warns once on an
  entry that holds `:` but is not `<project>:<issue>`. `parse` gives each node
  an additive `depends_on` field (`{raw, scope, project, issue}` per entry),
  and the parser and the portfolio share one classifier (`split_dep`); the
  portfolio document is unchanged.
- **Changed: the docs-site build accepts hand-written pages, asset folders
  and moved-page stubs (#995; closes #840, #841).** A `docs-site/<name>.html`
  page gets the same template, nav and footer as a Markdown page, with its
  body inserted byte for byte; `docs-site/assets/` and
  `scripts/docs-site/static/` (or `--static`) are copied to the site; each
  `docs-site/moved.txt` line writes a stub that links an old page name to its
  new home. The link check now reads `src` and `srcset` too and refuses
  root-absolute and `..` paths. The nav is read from the index's own list
  outside code fences (#840), a missing awk exits 3 naming it, and the
  `test suite` workflow installs pandoc so `tests/build-docs-site.bats` runs
  there un-skipped (#841). The six 1.0 pages render unchanged.
- **Fixed: hook commands quote `${CLAUDE_PLUGIN_ROOT}` (#532).** An install
  path with a space no longer splits a hook command into several words, and
  `claude plugin validate --strict` passes again on Claude Code 2.1.321 and
  later, which warn on the unquoted form. (Also: the #703 and #704 "missing
  gh" tests now hide `gh` alone, so they run on Ubuntu.)

- **Added: WBS `thinking`/`checking` keys and the portfolio `models` field
  (#890).** A `WBS.md` node may carry `thinking` and `checking`, each one
  `model_token_allowlist` token, as the model its steps are planned to run
  on; `wbs show` warns once on any other value. The portfolio document
  (schema 1.2) publishes each leaf's planned model per class as the optional
  `projects[].nodes[].models`, falling back to the project's `step_models`
  class then `default`, and reports each bad value under the new `bad_model`
  kind. A 1.1 reader still reads a 1.2 document. devagent makes no workflow
  decision from the keys.

- **Changed: cleanup commits only the devDoc paths it owns (#749).** The
  devdoc commit carries the issue dir, plus `WBS.md` when it changed, and
  nothing else: another issue's dir, a capture, or a path another session
  staged is left exactly as it was (before, `git add -A` swept everything
  under `devdoc_dir` and the commit took anything already staged). Read-only
  `git status` calls on the devDoc repository run with `GIT_OPTIONAL_LOCKS=0`,
  and a mid-merge devDoc repository is refused by name.
- **Changed: cleanup reports what it does not own (#749).** Captures and
  other issues' dirs are no longer committed by a cleanup. Instead one line
  counts the unowned changed paths under `devdoc_dir`; it becomes a warning
  when a unit is older than 7 days and no session has it in flight.
- **Changed: devDoc writers serialise on one repository lock (#749).** The
  pothole drain (`promote-potholes.sh --apply`), `statusreport`, and
  `wbs update`/`order`/`init` take a lock in the devDoc repository's git
  common dir (outside git, `<devdoc_dir>/.devagent-wbs.lock`) around their
  writes, never around a tracker call. A lock held past
  `DEVAGENT_DEVDOC_LOCK_TIMEOUT` (default 60 s of elapsed time) names its
  holder and the stale-lock remedy; cleanup's three waits share one deadline
  (`DEVAGENT_DEVDOC_LOCK_DEADLINE`), so one close waits at most that long in
  total; `wbs` then exits 1 and `/devagent:updatewbs` marks its
  step stuck, and a standalone drain defers (rc 3). `statusreport` now exits
  non-zero when its commit fails and moves the pin only after a commit (or
  when none was needed).
- **Changed: cleanup holds the devDoc lock and never reads closed on a failed
  close (#749).** Cleanup takes the repository lock around the register drain
  and again around its devdoc commit and the state GC, which now runs AFTER
  the commit; the WBS reconcile and every tracker call run unheld, and the
  lock is released before the push. A lock timeout, a mid-merge repository or
  a failing `git add`/`git commit` after the row is marked returns the cleanup
  row to `[~]`, logs `cleanup_open: NOT closed - <reason>`, keeps the issue's
  state and exits 1 with the re-run command; statusreport does not count such
  a close as completed. A failed register-layer lookup no longer refuses the
  devdoc commit: it warns, and the commit still takes only the owned paths. `wbs-update.sh --skip-state-slot` (cleanup's call)
  keeps the close-time auto-add resolution unchanged.
- **Changed: `WBS.md` is replaced atomically (#749).** Every `WBS.md` write
  goes to a temp file beside it and then replaces it, so a killed write never
  leaves a half-written file; a symlink is written through and the file's
  mode kept. A replace refused because another program holds the file is
  retried for about 8 s; after that `wbs update`/`wbs init` exit 1 naming the
  file (nothing written), and cleanup warns that the leaf was not updated and
  still completes.

- **Added: devagent's own requirements file, docs/requirements.md (#915).**
  It states devagent's requirements in Gantry's format, in the `devagent`
  namespace, so planning tools can trace work to requirement IDs; it is
  guarded by `tests/test_own_requirements.py`.
- **Fixed: `commit_guard` fires in Windows sessions (#950).** The guard decided
  "cwd is inside `source_dir`" by a literal prefix test, so with `source_dir`
  written `c:/...` it never matched the cwd spellings a Windows session reports
  (`C:\...`, `c:\...`, `/c/...`) and unsigned commits passed. It now compares by
  directory identity and falls back to a normalized string compare when a path
  does not exist (spec 8.1, "Path containment"). **Behaviour change:** with
  `commit_guard` on and an issue active, an unsigned `git commit` in a
  `source_dir` session that passed before is now denied. That is every Windows
  session, and on any platform a `source_dir` written with a trailing slash, or
  in another letter case on a case-insensitive filesystem. Re-run with `-s`. To
  bypass the guard for one call, prefix the command with
  `DEVAGENT_COMMIT_GUARD_OVERRIDE=1`, as the deny message says; the prefix is
  now honoured, as `git_guard` already honours its own. When the
  directories exist, a cwd that reaches `source_dir` through a symbolic link is
  now in scope, and a cwd whose `..` segment leaves `source_dir`, or (on Linux)
  that sits under a symlinked subdirectory pointing outside it, no longer is.
  `commit_guard` off is unchanged.

## [3.0.0] — 2026-11-09

A major release because `wbs update` can now move lines (#803). Spec §13.1
promised that it changes only glyphs and the `status_src` and `mr` meta. Now
it sorts each parent's children by dependency, then priority, so the first
`wbs update` after upgrading can reorder a tracker-imported `WBS.md`. The entry
is marked `Changed (breaking)` below, with the preview command
(`/devagent:wbs order --dry-run`) and the opt-out (`order_on_update = false`).

- **Changed: `satisfies`, `objective` and `h` are known WBS keys (#888, epic #724).**
  They no longer appear in `meta_unknown_keys`, so the portfolio export stops
  reporting `objective` as `unknown_meta_key`; `meta` keeps every value as
  written. `wbs show` warns `line N: satisfies entry '<e>' is not
  <namespace>:<id>`, the same for `objective`, and `line N: h '<v>' is not an
  integer from 0 to 4`. Only newly initialized WBS files get the new template
  preamble; existing `WBS.md` preambles and L1/L2 `wbs_template` overrides are
  not rewritten.
- **Changed: `wbs show` warns about a malformed `priority` (#865).**
  `parse_text` records `line N: priority '<v>' is not P1, P2, P3 or P4; ignored`
  in each node's new `parse_warnings` list (also in `wbs-parser.py parse`
  JSON), and `wbs show` prints each once on stderr as `wbs show: line N: ...`;
  stdout is unchanged. `wbs update` and `wbs order` warn as before, once.
- **Added: ready WBS leaves across projects (#727, epic #724).**
  - A leaf is ready when it is pending, no ancestor is parked, stuck, blocked
    externally or skipped, and every effective dependency (its own
    `depends_on` plus every ancestor's) resolves to rows that are all done.
    A `<project>:<issue>` entry resolves in the named project; a bare
    `Issue-N` only in its own. An unresolved reference, a skipped target and
    a dependency cycle each block. A pending leaf under a done parent is
    still ready. `commands/portfolio.md` ("Ready leaves") is the rule.
  - The portfolio document now fills `nodes[].ready` and
    `depends_on[].resolved` (#725 left them null).
  - `/devagent:portfolio --ready` prints one `project<TAB>issue<TAB>est<TAB>text`
    line per ready leaf, in config then source order, as UTF-8 with LF line
    ends. It writes nothing, refuses `--out`, and names each project it could
    not read on stderr. A project filter for the view is a follow-up
    (#919).
  - Three report kinds: `dep_skipped`, `dep_cycle` and
    `parent_done_leaf_pending`.
  - Portfolio schema 1.1 adds the optional `projects[].nodes[].ready_via_parent_row`:
    true when a leaf's effective dependency resolves to a row with children,
    whose state is hand-set today. A 1.0 reader still reads a 1.1 document.
  - Invariant I16: the readiness fields are all null, or all equal a
    recomputation; the producer checks it before writing or printing.

- **Added: `cost-report --time`, agent time and operator time per issue
  (#733, epic #729).**
  - Each `(project, issue)` pair gains a time line after its cost line:
    `<project>/<issue> time: agent wall 2.41h, agent busy 3.87h, operator
    0.62h (41 operator events, 3 returns after absence, 2 by fallback)`.
    Agent wall time is the headline (the union of busy intervals); busy
    time sums them across parallel subagents; operator time is the latency
    of human messages, permission decisions and answers to AskUserQuestion
    or ExitPlanMode prompts in main sessions.
  - The rules: a tool wait counts as agent time up to `--tool-gap` (default
    60 min), any other interval up to `--idle-gap` (5), all or nothing; an
    interval ending in an operator event is operator time only; an
    operator event adds its latency up to `--attention-cap` (15), else
    counts a return after absence. The parameter flags need `--time`, and
    the output echoes them as `time rule: idle_gap 5m, tool_gap 60m,
    attention_cap 15m` (first line of `--summary`, third of the full
    report).
  - `--json --time` adds `agent_wall_s`, `agent_busy_s`, `operator_s`,
    `operator_events`, `returns_after_absence`, `fallback_events` and
    `time_rule` (`attention_cap_s`, `idle_gap_s`, `tool_gap_s`) to every
    pair object. Without `--time` the output is unchanged.
  - Time is read from the same records as cost (live dirs and
    `--archive`), and a record copied into several files counts once.
  - The impact step (22) now runs `--summary --time` and records
    `- Workflow time: <time line> (<rule line>)` beside the workflow cost.

- **Added: a durable transcript archive, and `cost-report --archive` (#731,
  epic #729).**
  - `scripts/archive-transcripts.sh` copies this machine's Claude Code
    transcripts (every session and everything under its `subagents/`,
    workflow agents included; never `tool-results/`) into
    `<transcripts_dir>/<host_id>/<cwd-slug>/<session>.jsonl.gz`, set by a new
    global `[archive]` table (`transcripts_dir`, `host_id`, `exclude`). It
    never deletes or rewrites: a grown transcript gets one more gzip member
    holding only the new bytes, and a truncated or rewritten one is kept and
    the source written beside it as `<session>.<sha6>.jsonl.gz`. A
    `manifest.jsonl` per host makes an unchanged file cost one stat. Archived
    files keep their source's mtime. `host_id` defaults to the hostname, with
    `-wsl` under WSL. It refuses (exit 2, nothing written) a missing or
    relative `transcripts_dir`, one inside a git work tree or inside
    `~/.claude/projects` (symlinks and junctions resolved), a bad `host_id`,
    and any unknown `[archive]` key.
  - Cleanup (step 24) runs it when `[archive].transcripts_dir` is set,
    non-fatal; with no `[archive]` table it spawns nothing.
  - doctor warns (warn-only) when `cleanupPeriodDays` is not set, 30 or less,
    or not a number, and when the archive's `last-run` stamp is missing or
    more than 7 days old.
  - `cost-report.sh --archive <dir>` reads every host and cwd partition
    (`.jsonl.gz`; a torn tail keeps the lines before it and warns); alone it
    reads no live dir. `--json` prints one object per (project, issue), with
    the `(host, cwd_slug, session)` sources it came from.
  - **Count changes, with or without `--archive`:** workflow agent transcripts
    (`subagents/workflows/<run>/agent-*.jsonl`) now count, charged to the
    `Workflow` call that launched them (on one developer machine, 162 transcripts and
    9,537 usage records were previously omitted); a message id found in two
    files counts once (one call on that machine was counted twice); and a
    session is counted by its `sessionId`, not its file name.

- **Fixed: `cost-report` charges cost to the `(project, issue)` pair and reads
  every transcript dir (#730, epic #729).**
  - Three sources set the pair, project and issue together: a `next.sh`
    `dispatch:` header, a typed `/devagent:pull <project> origin|fork <N>`, and
    a typed command naming a known project and an issue. A typed issue with no
    project keeps the pair only for the same issue; otherwise it is
    `(no project)/Issue-N`. A `pull` without `origin|fork` no longer moves the
    pair. Known projects are the `config.toml` names plus every dispatched name.
  - `--project P` reads every dir under `<CLAUDE_CONFIG_DIR or ~/.claude>/projects`
    and keeps only `P`; `--all-dirs` reads every dir unfiltered; `--transcripts`
    still wins. With `--project P --issue N`, the `(no project)/N` line follows
    on stdout, or goes to stderr as a `hint:` (exit 1) when `P/N` has no calls.
    A transcript file that cannot be read is skipped with a `cost-report:
    skipped <path> (<error>)` warning on stderr; the rest still report.
  - Transcripts stream: memory no longer grows with file size (a 512 MB
    transcript peaks far under 200 MB), and the issue-number pre-filter is gone.
  - **Line shape change:** `Issue-N: …` becomes `<project>/Issue-N: …`, and
    core-impact step 6 now passes `--project`. Existing `impact.md` lines keep
    the old shape; a reader must accept both, and an old-shape line's project
    is the devdoc that holds the file.
- **Added: `/devagent:portfolio`, one JSON document over every project's WBS
  (#726, epic #724).**
  - `scripts/portfolio.sh` and `scripts/lib/portfolio.py` write a schema v1.0
    document (#725) for every configured project, read from each project's own
    `devdoc_dir`, to `~/.claude/devagent/portfolio/portfolio.json` (0600; `--out`
    refused under any devdoc, source or worktree root).
  - `parse_report` drops nothing silently: issue-less leaves, unresolved local
    and cross-project `depends_on`, duplicate issues, unparseable estimates,
    unknown or unreadable metadata, near-miss node lines and parser warnings.
  - The document is written only when it passes the checker and the producer's
    invariants I1–I15. Exit 0 written, 1 config, 2 usage or path, 3 self-check.
  - Estimates use an interim classifier with provisional factors (h/d/w =
    1/8/40 working hours) until #737 lands.
  - `wbs-parser.py` gains an additive `diagnose_text`; its existing output is
    unchanged (a characterization golden pins it).
  - The command count is now 60; the `[1.0.0]` entry's count line was updated
    with it, as the derived-count guard requires (#899 precedent).
- **Added: the versioned portfolio JSON schema (#725, epic #724).**
  - `scripts/lib/portfolio-schema.json` (schema v1.0, a declared subset of JSON
    Schema 2020-12), `scripts/lib/portfolio-check.py` (a stdlib-only checker) and
    `docs/portfolio-schema.md` (the contract, version rules included). Spec §13.4.
  - `portfolio-check.py <document.json>` exits 0 valid, 1 invalid, 2 could not
    run, 3 unsupported major version.
  - Adopts #737's five `est` classes; only `time` counts as estimated.
  - A guard test fails a field removal, rename or type change without a major
    bump, against digest-pinned history snapshots.
  - No existing script or format changes.
- **Added: the trust policy baseline (#713, epic #711).**
  - `policy.toml` at a fixed system location (wins) or `$HOME/.config/devagent/trust/`
    (baseline): exact repo-key scopes, immutable worker and trusted ids, and a digest.
    Fail closed on any defect. Spec §3.8.
  - In scope, every entry point checks the worker's identity before any fetch or write
    (`whoami` not trusted and in `worker_identities`, `transition_issue` on, no bare repo
    under `GH_HOST`, required hardenings met) and refuses with exit 9, or 10 when a check
    could not run. The exit table is in `commands/pull.md`.
  - Gates under trust read the policy alone; `DA_YES`, `--yes`, env and config never
    open a policy-closed gate (§8.2). `capture/file.sh` gains exit 9.
  - `github.sh whoami` now exits 3 (definitive) or 75 (could not run) instead of 1.
  - `/devagent:doctor` reports the policy, `whoami` and the hardenings met.
  - With no policy on the host nothing changes.

- **Added: step 20, `/devagent:mergemr`, merges the PR after ship when `permissions.merge_mr = true` (#885).**
  - A script step between mergetoall (19) and updatewbs; updatewbs, impact,
    lessonslearned and cleanup move to 21-24 (25 numbered steps, 22 mandatory). It reads
    the PR ship recorded (`mr_url`) and decides at once, never polling: `[x]` merged,
    `[-]` ship was skipped, `[?]` waiting (`mergemr: waiting (<rule>): <reason>`, logged
    once per change), or `[!]` with `STUCK` reason `mergemr rule <N>: <text>`. Each rule
    and message is in `commands/mergemr.md`.
  - It merges only when `merge_mr` is exactly `true` (read directly, never a prompt, so
    `DA_YES=1` and a terminal cannot open it), only at the head the last passing preship
    recorded as `verified_head` (`merge-mr --match-head-commit`), and only after the
    issue's dependencies are merged or closed as completed, the PR is not a draft or
    stacked, CI is green (or absent, under `if-present`) and the forge reports it
    mergeable. A squash carries the PR's
    `Closes` lines and the distinct `Signed-off-by:`/`Co-authored-by:` lines of its
    commits. It fires `on_merge` once, sharing sync's merge marker
    (`scripts/lib/merge-marker.sh`). GitHub only: on other forges it reads `mr-state`
    and waits for a merge done by hand.
  - `/devagent:next` dispatches mergemr from its `[?]` row on every run; while the PR is
    open it prints `WAITING at step 20 (mergemr): the PR is not merged yet; state is on
    disk. Re-check later: /devagent:next <project>` and exits 0. cleanup refuses while
    mergemr is not `[x]` or `[-]`.
  - New config keys `merge_method` (`squash` default, `merge`, `rebase`) and
    `merge_checks` (`required` default, `if-present`), per project with a `[defaults]`
    fallback, validated on every run. Knobs `DEVAGENT_MERGEMR_READ_SECS` (20) and
    `DEVAGENT_MERGEMR_MERGE_SECS` (30).
  - New: optional code verb `mr-view` and `merge-mr --match-head-commit`, `--subject`,
    `--body` and `--disable-auto` (GitHub); optional issue verb `state-class` (GitHub);
    `scripts/preship-verified-head.sh pin|record`, which preship runs to record
    `preship_pin_head` and, on a pass, `verified_head` (a recorded pass also clears a
    mergemr rule 10, 11, 14 or 15 stop; `revise` clears both keys);
    `scripts/rebaseline.sh <project> <Issue-N>`, which moves `baseline_sha` forward after
    a merge-forward (`DEVAGENT_REBASELINE_FETCH_SECS`, 20); `checklist-stuck.sh --name
    <step-name>`. Every script that marks its own row now finds it by name.
  - doctor warns when `merge_mr` is set without `merge_to_all_prs`, and on a devdoc
    checklist or revision-block override that has a ship row but no mergemr row.
  - Upgrade notes:
    - `merge_mr = true` now merges PRs from `/devagent:next`. Check every project that
      sets it before upgrading. Nothing merges on upgrade alone: an un-migrated
      checklist has no mergemr row, and a migrated in-flight issue has no
      `verified_head`, so it stops at rule 10 until a post-upgrade preship records one.
    - A repo with no CI stops at `[!]` (rule 17) under the default `merge_checks =
      "required"`; set `merge_checks = "if-present"` for it to merge without CI.
    - `ci_gate = "off"` does not apply to mergemr: it always reads CI.
    - cleanup now waits for the merge. For a PR that stays open, park the issue
      (`/devagent:park`) or skip the row: `checklist-mark.sh --by-name <issue-dir>
      mergemr -`.
    - Renumber: run `scripts/migrate-checklist-numbering.sh --all` to add the mergemr
      row to in-flight checklists (`--reverse` undoes it; the old `--reverse`, which
      undid #558, is now `--reverse-558`). `step_models.<N>` overrides with N of 20 or
      more must shift by one by hand; the step-class map is unaffected.
    - `merge_mr` no longer gates mergetoall: set `merge_to_all_prs` to keep that gate.
    - A devdoc checklist override without a mergemr row gets no merge step and no
      closeout gate; add the row (doctor names the file).

- **Added: after ship, `/devagent:next` prints the MR's CI status, and `mergetoall` requires green CI (#782).**
  - From the call after ship until cleanup, every `next` invocation makes one bounded
    read (20 s) and prints one line before any `PHASE BREAK` (except the call that
    dispatches mergemr, #885, which prints its own `CI` line): `CI PASSED`, `CI PENDING`,
    `CI FAILED` (each failed check with its link, plus `[CONCLUSION]` when it is not a
    plain FAILURE), `CI NONE`, `CI UNKNOWN: <url>: <reason>` or `CI NOT CHECKED`. A
    merged MR prints nothing. Each new result writes one `ci:` log line. Nothing waits
    for CI, and the next skill tells the model never to re-run anything to wait.
  - `mergetoall` reads before it fetches or prompts: red marks row 19 `[!]` with the
    `CI FAILED:` line in `STUCK`; pending or unknown exits 1 with nothing marked; no
    checks holds for 120 s after devagent first sees that head, then merges. It also
    holds when the local issue branch is not the MR head CI checked (an unpushed
    commit). `DA_YES=1` does not bypass it.
  - New config key `ci_gate`: `report` (default), `block` (a pending CI also holds every
    post-ship step but mergemr with exit 0 and nothing marked; red marks it `[!]`) or
    `off` (no read). Any other value stops `next`. mergemr ignores `ci_gate` (#885).
  - New optional code-backend verb `mr-checks` (GitHub: one `gh pr view --json
    headRefOid,state,statusCheckRollup`), the shared `bounded_call` in
    `scripts/lib/upstream.sh`, `scripts/lib/ci.sh`, per-issue state keys `ci_seen_head`
    and `ci_seen_at`, and `checklist-stuck.sh --step <N> <name>` (mark row N, guarded
    by its name, instead of the current step).
- **Added: `scripts/evidence-stamp.sh` writes the MR Evidence block's suite:, files: and platform: lines from the suite-count artifact (#894).**
  - `evidence-stamp.sh <project> <Issue-N>` rebuilds `suite:` from the newest
    `analysis/<date>-suite-count.txt` (with the full 40-character head SHA), counts
    `files:` from `git diff --name-only <baseline_sha>..HEAD`, and copies the artifact's
    `platform:` line verbatim. A hand-copied short SHA failed preship three times.
  - It refuses, leaving `mr.md` byte-identical, when there is no artifact, the artifact's
    `head:` is not HEAD, it records `dirty: yes`, its `tree:` is another checkout, it has
    no well-formed `platform:` line, or it records `pytest: (error)`. Each refusal names
    the remedy: re-run `run-suite.sh`, then the stamper. It does not judge green.
  - An artifact whose `tree:` does not exist here (the WSL clone's, stamped from Windows)
    takes preship-evidence's `--attest-tree`, with the same grammar and validation.
  - Only the three column-0 lines inside `## Evidence` change, each keeping its own line
    ending (CRLF, LF, or none at EOF); a missing `files:` or `platform:` is inserted
    after `suite:`; a re-run with the same artifact is a byte-for-byte no-op.
  - `scripts/lib/evidence.sh` is the one home of the artifact pick, the line forms and
    the tree rung; the stamper and `preship-evidence.sh` both call it.
- **Changed: draftmr runs the stamper, review and redmr re-stamp after a commit, and the placeholders say <full head sha> (#894).**
  - core-draft-mr step 6 runs `evidence-stamp.sh` after run-suite instead of having the
    model retype the lines; `commands/review.md` item 6a and `commands/redmr.md` item 7a
    re-run `run-suite.sh` and then the stamper when the step committed. The preship
    verifier is told never to run the stamper.
  - preship-evidence's suite-line mismatch now names the stamper as the remedy (a CRLF
    line names #849 instead). A `git diff` that fails while counting `files:` is now
    reported as that failure instead of as a files mismatch against 0.
  - The `suite:` placeholders in the template, core-draft-mr, the preship verifier and the
    spec say `<full head sha>`.
  - Not breaking: a correct hand-filled block still passes.

- **Fixed: tracker transitions write the configured stage mapping (#710).**
  - `on_draft_start` (draft), `on_ship` (ship) and `on_merge` (sync) now write the state
    `[project.<p>.issue_workflow]` names: a label on GitHub and GitLab, a status on JIRA.
    Before, none of them read the config: GitHub skipped silently, GitLab sent an empty
    label, and JIRA exited 2. On GitHub and GitLab the transition also removes the other
    mapped stage labels the issue carries. An issue already in the target state is left
    alone. devagent never creates a label or status; GitLab is checked before any write.
  - The callers pass the project they resolved as `transition … --project <name>`; the
    backends no longer read an ambient `DEVAGENT_PROJECT` for a transition. Precedence:
    the per-stage env override (`DEVAGENT_GITHUB_LABEL_<STAGE>`,
    `DEVAGENT_GITLAB_LABELS_<STAGE>`, `DEVAGENT_JIRA_STAGE_<STAGE>`; process-global), then
    an optional `[project.<p>.github_labels]` / `gitlab_labels` table keyed by stage, then
    `issue_workflow`.
  - Changed: the backend `transition` verb takes a trailing `--project <name>`.
    A custom backend must now accept the trailing `--project <name>` (it may ignore it);
    one that refuses unknown arguments fails every transition, with a warning, until it
    is updated.
  - Changed: on_ship is gated by permissions.transition_issue (was ungated, #219/#344).
    `transition_issue = false` now skips every transition, an interactive ship's included;
    ship's plan line names the tracker repo and the state, or why it is skipped.
  - `state-list` and `issue-list` read the label `on_draft_start` maps to as the
    in-progress signal. The unreleased `github_labels.in_progress` /
    `gitlab_labels.in_progress` keys, their env names and GitHub's `in progress` default
    (#703) are gone, as are GitLab's `remove_others_in_namespace` key and
    `DEVAGENT_GITLAB_LABEL_NAMESPACE`.
  - A transition that did not land exits non-zero: 4 when the mapped label or status is
    missing (named in the message) or a GitLab/JIRA issue 404s, 3 on a GitLab/JIRA
    401/403, 1 otherwise (a GitHub label containing a comma, which gh would split, is
    refused with 1). The step
    warns with the exit code and carries on. A stage with no mapping is one warning and
    exit 0 on every backend; JIRA's exit 2 is now usage only.
  - Sync's log line says what happened — `merged → on_merge landed: "<state>" on <repo>`,
    or `… skipped: no issue tracker configured` — and it is the idempotence marker, so a
    transition that failed, was gated off or has no mapping writes none and is retried on
    the next sync. Old `merged → on_merge fired` lines still count; merged issues are not
    backfilled.
  - Under `fork_only = true` the upstream tracker is never transitioned: draft, ship and
    sync skip an upstream (`Issue-N`) issue's transition (sync logs `… skipped: fork_only
    (upstream tracker not targeted)` as its marker). An `Issue-Fork-N` issue's own fork
    tracker is now transitioned at ship too; ship skipped every issue under `fork_only`
    before. Before #710 nothing landed, so this keeps the documented promise.
  - New optional backend verb `state-exists <repo> <state>` (0 present, 4 absent).
    `/devagent:doctor` warns on label-table keys no transition reads, the retired keys and
    env names, spec §3.2's nested `issue_workflow.github_labels` table and any set
    per-stage override; with `transition_issue = true` it checks each mapped state on the
    tracker — a warning, never a failure, skipped when the tracker is unreachable.
  - Cost on `transition_issue = true` projects: doctor makes up to three label lookups per
    tracker; draft, ship and sync read the issue before writing; and these projects warn
    — `sync --all` on every run — until their labels exist on the tracker.
  - The GitLab group-label path (`include_ancestor_groups=true`) is unverified against a
    live GitLab instance; no configured project uses GitLab.
  - Not breaking: the stage names and DEVAGENT_* override names are unchanged; the
    one behavior that stops is a per-stage override with transition_issue = false
    writing at ship, an undocumented seam (the custom-backend `--project` contract is
    the Changed item above).

- **Fixed: `/devagent:next` hands step 3 (spike) to `/devagent:spike` instead of running the `spike.sh` helper (#812).**
  An issue flagged `spike: required` no longer halts an `--auto` chain with spike.sh's
  usage error. A new guard test (`tests/next-backing.bats`) pins every step-named script's
  dispatch backing to spec §6.3's Type column.

- **Changed (breaking): `wbs update` sorts each parent's children by dependency, then priority (#803).**
  - Within every non-root node, open siblings run in dependency order (`depends_on` naming
    a sibling's `issue`), then by the most urgent `priority: P1`-`P4` inherited from the
    siblings waiting on them (P3 when none), then by how many siblings wait on them, then
    by current position. `priority` is now a recognized meta key. Top-level nodes never
    move. Whole blocks move and every line keeps its bytes; a file with no `priority` and
    no dependency between siblings is byte-identical. Cleanup's `wbs update` runs it too.
  - Breaking: spec §13.1 promised that `wbs update` changes only glyphs and the
    `status_src` and `mr` meta. Now lines can move at the next cleanup. Tracker-imported
    files (`wbs init --from-tracker` / `--merge`) already carry `depends_on` from tracker
    blockers, so the first `wbs update` after upgrading can reorder them even without any
    `priority`.
  - Preview before upgrading: `/devagent:wbs order --dry-run` prints the moves as a diff
    and writes nothing. Opt out: `order_on_update = false` in `[project.<p>.wbs]`.
    `completed_last = true` puts finished siblings after the open ones (default: they
    keep their positions). An invalid value warns and skips ordering in `wbs update`; a
    misspelt key in that table warns.
  - New `/devagent:wbs order [--dry-run]` sorts on request (exit 2 on a usage error or an
    invalid config value, 1 on an unreadable file or a failed check).
  - An existing `WBS.md` keeps its old preamble text (the recognized-keys line and the
    "changes only that glyph" sentence); edit it by hand if you want it current.

- **Fixed: `wbs init` reuses a milestone node whose title starts with a quote, and imports a checkbox-only title as `(no title)` (#789).**
  - The WBS meta writer now quotes a value that starts with `"` or `'`. Any quoted value
    that holds a `"` is now written in `'…'`, so it reads back whole. A tracker milestone
    `'v1'` is written `{milestone: "'v1'"}`. Before, it was written `{milestone: 'v1'}`
    and read back as `v1`, so every `wbs init --merge`
    that added an issue with that milestone wrote another `'v1'` node, and
    `wbs show --milestone "'v1'"` found none. A line that `wbs update` has to regenerate
    (when its in-place `status_src`/`mr` edit cannot apply) now keeps a hand-written
    `"'v1'"` instead of turning it into `v1`.
  - A node written by an earlier unreleased build as `{milestone: 'v1'}` is not matched by
    the fix. Edit it to `{milestone: "'v1'"}`.
  - `wbs init` titles: `- [x]` becomes `(no title)` and `- [x]foo` becomes `foo` (were
    `x]` and `x]foo`).
  - Not breaking: no command, flag or file format changes meaning. A value that holds both
    quote characters still does not round-trip: it is written, and the read garbles it and
    the keys after it.
- **Changed: `wbs update` honours `wbs-exclude` lines; the WBS parser reads them (#780).**
  - `wbs update` no longer auto-adds an active issue that a `<!-- wbs-exclude: … -->` line
    names (by the shared id rule, so `Issue-PROJ-12` names a Jira project's `Issue-12`). It
    prints one `wbs update: <id> is listed in a wbs-exclude line (line N); not added. …` line
    instead, and no warning about exclusion lines. A leaf already in the file is still
    reconciled.
  - `wbs-parser.py parse` JSON gains `exclusions` (`[[line, id], ...]`) and
    `exclusion_warnings`.
  - **Behaviour change** (#707 is still unreleased): `wbs init --merge` exclusion warnings
    change from `wbs init --merge: <dest> line N: …` to `wbs init --merge: <dest>: line N: …`,
    the prefix its placement warnings already use.
  - `inserted_only` moved from `wbs-import.py` to `wbs-parser.py`, next to `render_document`,
    and both share one line-ending helper.
  - Not breaking: no flag or file format changes meaning.

- **Changed: the WBS document render refuses removed and moved nodes, and every `WBS.md` write goes through one helper (#764).**
  - `scripts/lib/wbs-parser.py` gains `render_document(tree, *, allow_removals=False)`. It raises
    `ValueError` for a node line the tree no longer holds (`line <n>: node '<text>' is not in the
    tree`) unless `allow_removals`, and for a node whose depth, parent or sibling order changed
    (`line <n>: node '<text>' moved; moving or reordering nodes is not supported`). Before, a
    filtered tree silently deleted lines and a move silently snapped back. `render_markdown` (unless
    given `allow_removals`, which it passes on) and `write_markdown` refuse removals;
    `write_markdown` prefixes the message with the path.
  - `wbs-parser.py render` of a JSON tree with a node removed now exits 1, naming the node,
    unless given `--allow-removals`; an unknown `--` flag exits 2 with the usage. The `parse`
    output is unchanged.
  - New `prepare_write(path, tree, check=None)` (the text a write would produce; writes
    nothing), `write_document(path, text, *, exclusive=False)` and `write_markdown(path, tree,
    check=None)`, whose `check(old, new)` can veto the write. `write_markdown` of a tree without
    `source_text` now raises; it used to write the v1 render.
  - `wbs update`, `wbs init`, `wbs init --force`, the fresh `--from-tracker` import and
    `--merge` now all write through `write_document` (#749 makes it atomic). No flag changed,
    and every existing refusal keeps its message and exit code.
  - Two `wbs init` improvements: a template that is not UTF-8 or cannot be read is refused,
    exit 1, with `wbs init: cannot read <template>: …` (where `sed` printed its own error and
    exited 2), and a project name containing `&`, `\` or `|` is substituted literally, where
    `sed` used to mangle it. Plain `wbs init` now needs `python3`.
  - Compatibility: a direct `scripts/lib/wbs-parser.py render` or `write_markdown` caller that
    removes nodes, moves nodes or passes a tree without `source_text` is affected.

- **Fixed: Jira comment paging fails closed, and both paging helpers stop a walk that does not end (#774).**
  - A 2xx Jira comment page that is not a JSON object with a `.comments` array (a login page,
    a proxy's error object) now exits `5` and names the page. Before, an HTML page repeated
    `startAt=0` until killed, and an error object printed `## Comments (0)` with exit 0.
  - The GitLab paging walks and the Jira comment walk stop at 1000 pages, or at a page
    byte-identical to an earlier page of the same walk, with exit `5`. A server that returns the
    same bytes for every `page` or `startAt` stops at page 2. `DEVAGENT_BC_MAX_PAGES` sets the cap
    (spec §9.1).
  - Affects GitLab `fetch`, `comment-list`, `state-list`, `issue-list` and the code backend's
    `mr-comments`, and Jira `fetch` and `comment-list`. A closeout's `wbs update` no longer
    hangs on a GitLab server that ignores `page`: it warns `tracker lookup failed for gitlab
    <repo> (exit 5: bc_gitlab_paginate: page 2 of <url> repeats page 1)`, changes no glyph and
    exits 0.
  - The README exit-code table gains the `5` row.
  - Not breaking: no new exit code. The walks that used to hang or under-report now exit `5`.
- **Fixed: `wbs init` and `wbs update` read a leaf's issue id by one rule (#792).**
  - The rule lives in `scripts/lib/wbs-tracker.py` (`leaf_for`, `parse_leaf`): `dir_prefix`es
    are tried longest first, and a rest of the wrong shape for the source's backend falls
    through to the next shorter `dir_prefix`.
  - Behaviour change in `wbs update`: a fall-through leaf such as `Issue-FOO-1` (a JIRA origin
    `Issue-` beside a GitHub fork `Issue-F`) now gets its tracker signal instead of none, and
    a leaf naming the active issue in key form (`Issue-PROJ-12` for `Issue-12`) counts as
    present, so no second leaf is added under `Unassigned`, also under `--offline`.
  - `wbs init --merge` now finds and excludes custom-backend and other non-numeric ids
    (`Issue-abc`, `Issue-T-3`) instead of warning that they are not issue ids.
  - `wbs init` warns once per run about a leaf two issues share (an origin `F1` under
    `Issue-` and a fork `1` under `Issue-F` are both `Issue-F1`), naming the issue it
    resolves to.
  - `--since` and `--epic` read a `<dir_prefix><id>` on a custom source.
  - Not breaking: no command, flag or file format is removed or changed in meaning.
- **Added: `wbs init --merge` adds missing tracker issues to an existing `WBS.md` (#707).**
  - `wbs init --merge` (implies `--from-tracker`; same range flags) inserts
    each tracker issue the file lacks under its parent's node, else at top level for an
    epic, else under its milestone's node, else under `Unparented` (or an existing
    `Unassigned`). Existing lines are untouched: the diff is inserted lines only (an
    unterminated last line gains the file's line ending when a line follows it), and a
    second run adds nothing.
  - A deliberately deleted issue stays out when an exclusion line names it:
    `<!-- wbs-exclude: Issue-12, Issue-40 -->`.
  - With no range flag (#797), `--merge` adds only the issues inside the range the file
    was seeded with (its `<!-- wbs-scope: <range> -->` line; none: `all`) that are
    numbered above the newest issue the file holds from the same source (a JIRA key
    compares only within its project); the closed-share threshold no longer applies to
    `--merge`. Above 50 such issues (cap 50) it prints the survey with a `merge` object
    (`new_since_newest`, `older_absent` and more), `WBS-INIT: choose-range`, and exits
    10, writing nothing. A duplicate, malformed or nothing-naming `wbs-scope` line exits
    2 naming its lines. The summary gains `; N older issues not added (pass --since <id>
    or --all)`, and `wbs-parser.py parse` JSON gains a `scopes` key. Known limit: the
    newest present issue is a high-water mark, so a newer issue added first puts older
    absent ones below it.
  - Behaviour change: `wbs init --from-tracker` on an existing `WBS.md` now names
    `--merge` in its refusal, and the `--force` refusal names `--merge` instead of #707.
  - Not breaking: no command, flag or file format is removed or changed in meaning.

- **Added: `wbs init --from-tracker` seeds `WBS.md` from tracker history (#706).**
  - `wbs init --from-tracker` builds a new `WBS.md` from every configured issue source's
    issues. Epics (and issues with children) become top-level nodes; children come from
    the native parent field or a `Parent epic:` body line outside a code fence; other
    issues go under one node per milestone, then `Unparented`. Glyphs follow the
    `wbs update` rule, so the tracker phase of an update straight after an import changes
    nothing (with a code backend set, the MR phase may still mark leaves that have linked MRs).
  - The closed share (closed plus not planned, all sources combined) decides the flow:
    below `[project.<p>.wbs] auto_import_below_pct` (default 20) everything is imported;
    at or above it, with no range flag, init prints a survey and `WBS-INIT: choose-range`,
    exits 10 and writes nothing, and `/devagent:wbs` asks how far back to go: `--all`,
    `--since <date|issue-id>`, `--open-only` or `--epic <issue-id>`. `--survey` prints the
    survey only. An existing `WBS.md` is refused; `--merge` adds to one (#707). The new
    file records its range as `<!-- wbs-scope: <range> -->` after its note line (#797).
  - New optional backend verb `issue-list <repo>` (github, gitlab, jira; the `custom` stub
    exits 78). GitHub needs gh 2.95 or later for native parents and dependencies and falls
    back to GraphQL on an older gh; a GitHub Enterprise server without those GraphQL fields
    is not supported. JIRA is Cloud only.
  - Behaviour change: `wbs init` now exits 2 on any unknown flag (it warned and ignored one).
  - Fixed: `wbs update` matches a leaf to the source with the longest `dir_prefix`, as
    spec §13.2 says; with `Issue-` and `Issue-Fork-` configured, fork leaves were
    `unmatched` and their glyphs never updated.
  - Behaviour change: the JIRA search behind `state-list` now fails (exit 5) on any
    `nextPageToken` seen before, not only a repeat of the last one, and at 1000 pages; in
    `wbs update` (and cleanup's run) that aborts the tracker phase with one warning.
  - Not breaking: no command, flag or file format is removed.

- **Changed: `wbs update` shows linked MR state on open issue leaves (#704).**
  - After the tracker phase, a leaf whose issue the tracker reports open takes `[~]`,
    `status_src: mr` and `mr: open`, `mr: draft` or `mr: merged` when an MR links the
    issue. `mr: merged` with the issue still open means merged, awaiting acceptance (an MR
    into a non-default base such as a stacked parent or `dev/all-prs`, auto-close off, or a
    reopened issue). A hand-set `[P]`, `[!]` or `[?]` keeps its glyph; only `mr` is
    written. `mr` is removed when no MR links the issue (or only closed-unmerged ones do)
    and when the issue closes; a leaf the MR phase set then takes the tracker or checklist
    result, or `[ ]` with `status_src` removed.
  - An MR links an issue when its title or description carries a closing-keyword
    reference (`Closes #N`, `Fixes owner/repo#N`), whatever its target branch; `Related:
    #N` and bare mentions do not. `#N` resolves against the MR's own repo, so a fork PR
    links the fork's `Issue-Fork-N` leaf.
  - New optional code-backend verb `issue-mrs <repo> <id>...` (github, gitlab; the
    `custom` stub exits 78). Each `mr` line also carries the MR's created and merged
    timestamps (#734 reads them).
  - Cost: GitHub ceil(N/50) GraphQL calls over the N open leaves, plus one per further page
    of a truncated timeline (50, not 100: a 100-issue batch measured 6.7-9.6 s against
    GitHub's ~10 s timeout); GitLab one call per open leaf. Cleanup's automatic run (step
    23) makes these calls too. Only a project with `code_source.backend` set runs the phase.
  - A failed MR lookup (rate limit, auth, network, malformed output) writes none of the MR
    phase's changes, prints one WARNING and exits 0; `--offline` skips it too. On GitLab,
    one issue with 100 or more related MRs (mentions count) fails the lookup this way for
    the whole project on every run, and MR-set leaves stay as they were, until paging past
    100 lands.
  - The `mr` meta key is now owned by `wbs update`: a hand-written `mr:` value is rewritten
    or removed.
  - Not breaking: no command, flag or file format is removed.

- **Changed: `wbs update` takes leaf status from the issue tracker (#703).**
  - An issue leaf's glyph now comes from the shared tracker's issue state first, and from
    the local `Issue-N/checklist.md` only where the tracker gives no signal. Closed as
    completed gives `[x]`; closed as not planned or duplicate gives `[-]`; in progress (the
    configured in-progress label, or JIRA's `In Progress` category) gives `[~]` but keeps
    a hand-set `[P]`, `[!]` or `[?]`; open falls through to the checklist rule. A leaf the
    tracker does not list keeps its glyph and is reported once.
  - Behavior change: with a tracker configured, an open issue whose checklist is all done
    now stays `[~]` until the issue is closed, so status report remaining-leaf counts and
    ETA rise for such issues.
  - Leaves gain a `status_src: tracker|checklist` meta key naming where the glyph came
    from. It is spliced into the line, so a reconciled line differs only in its glyph and
    that value. A `WBS.md` with issue leaves changes once on its first run, even with no
    tracker configured.
  - New optional backend verb `state-list <repo>` (github, gitlab, jira; the `custom`
    stub exits 78). A backend without it (exit 78 or 2), or whose CLI is not on PATH, falls
    back to local checklists.
  - Cost: one `state-list` per configured issue source per run, ceil(N/100) list pages
    (GitHub: one `gh issue list`). A failed lookup (rate limit, auth, network) or malformed
    output changes no glyph, prints one WARNING and exits 0.
  - `wbs update --offline`, or `DEVAGENT_WBS_OFFLINE=1` (cleanup's automatic run cannot
    take a flag), skips the tracker.
  - New JIRA key `[project.<p>.issue_workflow] not_planned_resolutions` (env
    `DEVAGENT_JIRA_NOT_PLANNED_RESOLUTIONS`, newline-separated). A JIRA leaf `Issue-N` is
    looked up as key `<project key>-N`.
  - Behaviour changes once a tracker source is configured: an all-done checklist gives
    `[~]` until the issue is closed; a leaf id that matches no `dir_prefix`, or fails the
    source's id grammar (such as `Task-5`), is no longer reconciled from its checklist; and
    a failed lookup skips the whole run's reconcile, checklists included.
  - Not breaking: no command, flag or file format is removed.

- **Fixed: `wbs update` keeps hand-written `WBS.md` content (#701).**
  - Edits are line-local. Prose, headings, comments, fenced blocks, meta formatting, line
    endings and a missing final newline are written back byte-for-byte; a state change
    rewrites only the leaf's glyph character (and, since #703, its `status_src` value), and
    an auto-added issue is inserted as whole
    lines in the file's line-ending style.
  - Node-shaped lines inside fenced code are no longer leaves, so status report counts can
    drop for a file that has them.
  - `wbs show` without a filter prints the file as written.
  - `wbs-parser.py parse` JSON gains a root `source_text` field, and `render` of it
    reproduces the file.
  - `WBS.md` is rewritten only when `wbs update` changes a glyph or auto-adds an issue.
- **Fixed: `wbs update` marks a finished revisioned issue `[x]` (#700).**
  - `[x]` is now decided by the active revision block only (the step rows after the last
    `## Revision` heading), matching `checklist_current_step`. Rows that only an earlier,
    abandoned revision carries no longer hold a leaf at `[~]`. Checklists with zero or one
    `## Revision` heading reconcile as before, except that step rows are now matched as
    `checklist_current_step` matches them: a tab-separated row or an unknown glyph such as
    `[X]` now counts, and a row with no name after the number, or a name not starting with
    a letter, no longer does (no real checklist has any of these).
  - Committed `WBS.md` files are not rewritten. Affected leaves flip at the next
    `wbs update`, including the automatic run in cleanup, so status report remaining-leaf
    counts and ETA drop for them.
  - `active_scan_recent_incomplete` is unchanged (separate follow-up).
  - Not breaking.

- **Fixed: `wbs update` no longer resets a leaf with no local checklist to `[ ]` (#702).**
  - A missing `Issue-N/checklist.md`, or one with no step rows, is now "no signal": the
    leaf keeps its glyph, hand-set glyphs included. Leaves with a checklist reconcile as
    before, and an auto-added active issue with no checklist is still written as `[ ]`.
  - Glyphs that earlier runs already reset are not restored; fix them by hand.
  - A present but stale local checklist still overrides the leaf (#703).
  - Staleness moves rather than closes: a leaf with no local checklist keeps its last-set
    glyph, so status report roll-ups and remaining-leaf counts shift (fewer false `[ ]`,
    but a frozen `[~]` still counts as remaining) until #703.
  - Not breaking.

- **Fixed: clang-format, iwyu, scan-build-18 and compiler rows no longer read clean or pass when the tool fails (#683).**
  - Each of the four rows now reads its tool's exit status. clang-format fails on exit 2
    or higher, or on any other nonzero exit that printed no diff hunk. iwyu fails on a
    nonzero exit that left a requested file without a verdict, and names the files
    (`not analyzed: ...`).
    scan-build-18 fails on any nonzero exit, which without `--status-bugs` is the build's.
    compiler fails on any nonzero build exit, even when the build printed diagnostics.
  - A failed row reads `error: <tool> exit=<rc>: <reason>`. A Status cell starts with
    `error:` exactly when the row's tool or leg did not complete, and each `--json` row
    gains `failed`, computed from that same cell.
  - A completed scan-build run's bug count now reads `FAIL: <n> bug(s) found ...`, not
    `error:`.
  - A failed compiler build without findings changes from `| - | - | error: build failed`
    to `| 0 | 0 | error: compiler exit=<rc>: build failed`.
  - An absent git-clang-format wrapper or formatter binary now reads `skipped`, instead of
    `clean`, so like any other absent tool it emits no `analyzer: clang-format` stamp.
  - cppcheck with nothing to analyze now reads `skipped (no compilable files in diff)`.
  - A skipped pool row's progress line now prints `<tool>: skipped (<reason>)`, not
    `done (0 total, 0 novel)`.
  - The new reasons are table-safe: control characters become spaces, the text is capped
    at 200 characters, and then `|` is escaped.
  - Not breaking: step 13's outcome and the python's exit status do not change.

- **Docs: the user homes name the shellcheck prerequisite (#678).** A project that sets
  `analyze = "shellcheck"` now learns before step 13 what that family needs.
  - README's Prerequisites, the install page's "You need:" list and the `analyze` comment
    in `templates/config.toml.skel` say that step 13 stops without `shellcheck` on PATH,
    and that devAgent is tested against `shellcheck` 0.9.0 or newer with nothing checking
    the version at run time. The `analyze` line of the configuration page names the
    PATH need and the tested version, and points to `commands/analyze.md`.
  - `commands/analyze.md` is the home of the detail: the missing-binary message, and
    the `analyzer:` line as the place an older or unknown version shows.
  - A new `tests/docs-site.bats` sweep pins every shellcheck version token in those homes
    and in the contributor homes to the one CONTRIBUTING.md names.
  - Not breaking (docs and one test).

- **Added: the MR body's Evidence block carries the analyzer stamps (#677).** A finding
  count in the MR can now be attributed to the toolchain that produced it.
  - Step 14 copies every counted `analyzer:` line of the newest step-13 artifacts
    (`analysis/<date>-<shellcheck|static|asan|ubsan|tsan>.txt`, matched by exact basename,
    the newest per name) into the `## Evidence` block whole, after `platform:`. Counted:
    each column-0 `analyzer:` line of the shellcheck and static artifacts, and line 2 of a
    sanitizer artifact if it starts `analyzer:`. The Testing section keeps finding counts
    only.
  - `scripts/preship-evidence.sh` FAILS an Evidence `analyzer:` line that no counted line
    backs, and one that stands twice. It WARNS, naming the line, about each counted line
    the block omits; the exit status and the PASS line are unchanged.
  - The warning reaches only the operator (preship.md is private), so an MR reader cannot
    tell an omitted stamp from no stamped artifact.
  - Not breaking: the fail arms fire only on a body carrying an `analyzer:` line; omission
    only warns.

- **Added: cmake-family artifacts name the tools that produced them (#676).**
  Versions can disagree on the same file, so a finding count is now attributable to a
  toolchain, as #657 did for shellcheck.
  - `<date>-static.txt` carries one `analyzer: <row> <version>` line per table row whose
    tool ran, in a block just above `## Static Analysis Summary` (on stderr under `--json`,
    so stdout stays pure JSON). A skipped or absent tool gets no line; a row that timed out
    or errored keeps its line.
  - Line 2 of each `<date>-{asan,ubsan,tsan}.txt` is `analyzer: <tag> <compiler identity>`.
  - Compiler stamps (`compiler`, `asan+ubsan`, `tsan`, and the sanitizer line 2) probe the
    compiler path plus `CMAKE_<LANG>_COMPILER_ARG1` that the build dir's CMake recorded, so a
    launcher like ccache stamps the real compiler; CMake's cached compiler version is never
    read.
  - An unreadable version is `(version unknown)`; every probe is time-bounded and never fails
    a row or a leg. A sanitizer artifact whose line 2 cannot be written is kept as written,
    with a warning.
  - The clang-format, iwyu and scan-build-18 stamps mirror how each wrapper picks its binary,
    and PATH-tool stamps on Windows follow Python's lookup, so those are inferred.
  - Policy: stamp, do not change what runs. No floor, no gate, no analysis command line,
    exit status, table status or existing message changes. Not breaking.
  - Artifacts written before this release carry no `analyzer:` line.

- **Fixed: step 13 stops when shellcheck itself fails, and option-shaped file names are scanned (#675).**
  `scripts/analyze-shellcheck.sh` used to discard the scan's exit status, so a scan that
  never ran read as 0 findings and step 13 was marked done.
  - The new failure: a scan whose shellcheck exits anything but 0 (clean) or 1 (findings),
    or whose `cd` into `source_dir` fails, now stops step 13. The artifact carries
    `shellcheck: exit=<rc>` (or `shellcheck: not run (cd into source_dir failed)`),
    shellcheck's output and its stderr, and no finding counts; the step stays unmarked and
    an `--auto` chain halts. Every completed scan records `shellcheck: exit=0` or
    `shellcheck: exit=1` under the header.
  - The remedy: fix what that stderr names (a bad `SHELLCHECK_OPTS`, an unreadable or
    vanished file, a missing binary) and re-run `/devagent:analyze`.
  - File names are passed after `--`, so a name like `-x.sh` or `--rcfile=rc.sh` is now
    scanned instead of being read as an option.

- **Added: the shellcheck analyzer's artifact names the shellcheck that produced it (#657).**
  `scripts/analyze-shellcheck.sh` writes one header line, `analyzer: shellcheck <version>`,
  between `baseline:` and `scope:`. The version is the token `shellcheck --version` prints
  after `version:`, with a Windows build's carriage return dropped. When no version can be
  read the line says `analyzer: shellcheck (version unknown)`; the run never stops over it.
  - Why: two shellcheck versions that both clear the project's floor disagree on
    pre-existing findings (#550), so a `NEW findings` count is now attributable to the
    binary that counted it.
  - Policy, recorded in the script header: the analyzer runs under the same floor as the
    test suite and the CI lint gate (CONTRIBUTING.md "What you need"). It is a floor, not a
    pin, and nothing enforces it at runtime: a mismatch is visible only in that line.

## [2.0.0] — 2026-10-02

A major release because two changes make an evidence run that passed on 1.0.0
refuse: `run-suite.sh` must now be told which issue it measures (#659), and it
refuses a measured tree that is detached or behind its origin (#660). Both are
marked `Changed (breaking)` below, with the remedy each refusal prints.

- **Changed: an `--auto`/`--through` chain now stops at phase breaks, so each phase starts
  in a fresh session.** Measured from this project's transcripts, one session per issue
  re-reads its whole history on every call: Issue-660's main context grew from 49K to 845K
  tokens over 386 calls, and waiting for the merge expired the cache, so the whole 749K was
  written again. Replaying the same calls with fresh sessions at implement, quality and
  updatewbs cuts that session's cost ~56%.
  - `scripts/next.sh` marks every `CHAIN:` line `--chained`. A continued chain stops before
    each step in `phase_breaks` and prints `PHASE BREAK` with a Resume command. The
    operator runs `/clear`, then the Resume command, which runs the boundary step and
    chains on. The default is `"implement quality updatewbs"`; set it per project or in
    `[defaults]`, `""` disables it, and `--no-breaks` skips it for one chain. A plain
    `/devagent:next` never breaks.
  - Behavior change for unattended runs: an `--auto` chain now also stops before implement
    and before quality. The stop before updatewbs falls at the merge wait, where the chain
    already paused. Set `phase_breaks = ""` to keep the old behavior.
  - `session_rehydrate` (#456, opt-in) pairs with this; `templates/config.toml.skel` now
    documents both keys.
- **Changed: the plan has a budget.** Every step from scope to preship re-reads
  `imPlan.md`. Issue-660's ran 160 KB, 100 KB of it task code, for a 1,379-line diff, and
  its `## Potholes considered` ran 22 KB. `/devagent:draft`'s Plan budget overrides
  writing-plans' complete-code rule: tasks name files, interfaces, tests and invariants,
  and carry code only where the exact text is the decision. Potholes considered lists
  matching triggers one line each and N/A ones as a single line of ids. next.sh warns when
  it reaches scope with a plan over 40 KB. core-scope reads the plan by its outline,
  core-tighten checks cited ranges instead of reading whole files, and `/devagent:quality`
  asks simplify's reviewers for one-line findings.
- **Added: `scripts/cost-report.sh` reports token cost per issue and per step** from the
  current directory's Claude Code transcripts, in input-token equivalents (cache read
  0.1, cache write 1.25 for 5-minute and 2 for 1-hour, output 5). Each call is charged to
  the step next.sh last dispatched, and each subagent to the step that launched it.
  `--summary` gives one line per issue, and the impact step (21) records that line in
  `impact.md`. Measured: #588 cost 6.9M; #660 cost 37.7M.
- **Added: every suite-count artifact records the platform it was produced on, and the
  operator who runs preship can declare which platforms count (#654).** `scripts/run-suite.sh`
  appends `platform: os=<uname -s> kernel=<uname -r> fs=<filesystem type of the measured
  tree> modes=posix|no-op`. The filesystem type is what tells the WSL clone (`ext4`) from a
  WSL `/mnt/c` checkout (`9p`); a kernel string cannot. `scripts/preship-evidence.sh` echoes
  the line at the end of its PASS line as `[platform=…]`.
  - The optional `[project.<name>] evidence_platforms = ["os=Linux fs=ext4 modes=posix"]`,
    in the config of whoever RUNS preship, makes an artifact from any other platform fail
    `PLATFORM UNATTESTED`, and one with no `platform:` line fail. The example pins
    `modes=posix`, because an entry ignores the keys it does not name; `modes=posix`
    means the chmod probe found no no-op, not proof that modes work. To accept one such
    artifact, the operator re-runs the check with the
    `--attest-platform 'head=<sha> platform=<line>'` the failure prints; the PASS line
    records it, and the preship verifier never passes it. A malformed declaration stops
    the check.
  - The MR body carries the platform. The `## Evidence` block of
    `templates/mr_template.md` gains a `platform:` line, which `/devagent:draftmr`
    copies from the artifact, and preship-evidence compares the two byte for byte (a
    mismatch names the exact line; exactly one such line may stand). With a
    declaration, an Evidence block without the line fails, acknowledged or not, and so
    does an `mr.md` with no Evidence block.
  - Not breaking: without a declaration, an existing `mr.md` and artifact see only the
    new artifact line and the PASS-line suffix (`[platform=undeclared: …]`, or
    `[platform=unstamped]` for an older artifact). An Evidence `platform:` line is
    checked only when one is present, which includes a new `mr.md`'s template
    placeholder (next bullet).
  - Migration, for every project whether it declares or not: an `mr.md` drafted from
    the new template must carry the artifact's `platform:` line, or drop the template's
    line. An unfilled placeholder fails preship, and so does a `platform:` line with no
    artifact line to match (for example, an artifact from a WSL clone still running
    pre-#654 scripts, which writes none). `/devagent:draftmr` from this release fills
    it.
  - The line is a claim the artifact makes: a hand-written artifact can carry any
    well-formed `platform:` line.
  - `scripts/lib/_toml.py get-list` refuses an array element holding a line break (rc 3);
    it used to print it as two elements. `potholes_domain_nouns` is read the same way.

- **Changed (breaking): run-suite refuses a stale or detached measured tree, and every
  suite-count artifact says which branch it measured (#660).** A second clone that had
  not been fetched could produce green evidence for an old commit. In #570 the WSL clone
  was parked on another issue's branch, nine days behind, and nothing refused.
  `scripts/run-suite.sh` now refuses before any suite runs, and writes nothing, in two
  cases:
  - the measured tree's HEAD is detached (`DETACHED HEAD`, naming the SHA);
  - after asking `origin` under a per-call bound of `DEVAGENT_FETCH_TIMEOUT` seconds (default 30),
    the HEAD does not contain `origin/<branch>` (`BEHIND ORIGIN`, naming both SHAs and
    the branch).

  This applies in every tree, including one that is its own config's `source_dir`. The
  artifact gains `branch:` and `upstream:` lines. `upstream:` is one of:
  - origin's tip;
  - `(no-origin)`, for a tree with no origin (not a degradation);
  - `(unreachable)`, when origin did not answer (failed or timed out);
  - `(unpushed)`, when origin has no such branch.

  `scripts/preship-evidence.sh` now fails when the artifact's `branch:` is not the
  issue's recorded branch. It reads `upstream:` as a second provenance rung, and its PASS
  line ends `[tree=…] [upstream=checked|no-origin|unpushed|attested: …]`.
  - A `(unpushed)` artifact produced in the very tree being shipped passes as
    `[upstream=unpushed]`. That is the normal first-round state, because the branch is
    first pushed at the ship step, after preship.
  - `(unreachable)`, and a `(unpushed)` artifact from another environment (the WSL
    clone seen from Windows), fail `UPSTREAM UNATTESTED` unless the caller passes a
    per-run `--attest-upstream 'head=<sha> upstream=<sha>|(unpushed)'`. The preship
    verifier now does that, after running `git ls-remote` where the artifact was
    produced. With origin persistently unreachable preship cannot pass, and neither
    can ship.
  - run-suite asks origin with one bounded `git ls-remote`, and fetches only when HEAD
    lacks origin's tip. That fetch writes exactly one ref, the measured tree's
    `refs/remotes/origin/<branch>`. It prunes nothing and writes no `FETCH_HEAD`, and a
    tree that is already fresh gets no write at all. It needs git 2.29 or later
    (`--no-write-fetch-head`).
  - A diverged measured tree refuses `BEHIND ORIGIN` too. Its printed remedy integrates
    origin's commits (`git merge --no-edit origin/<branch>`) and never discards this
    tree's own.

  **Migration:**
  - Run run-suite in the WSL clone with the issue's branch checked out:
    `git fetch origin && git checkout <branch>`, then `git merge --ff-only origin/<branch>`
    on later runs. A detached checkout now refuses.
  - Every suite-count artifact written before this change fails preship-evidence (no
    `branch:` line): re-run run-suite.
  - `timeout(1)` must be on PATH wherever run-suite measures a tree that has an origin.
  - Restart Claude Code sessions after updating: agent prompts load at session start.
  - Limitation: the check asks `origin`. A project that ships to a `source_remote` other
    than `origin` (fork-first) is warned by run-suite, and does not get the single-tree
    `(unpushed)` pass without an attestation.

  Like #659, this changes a documented contract, and the next release is already a MAJOR
  bump.

- **Changed (breaking): run-suite must be told which issue it is measuring
  (#659).** `scripts/run-suite.sh` took no issue argument (a second one was
  silently ignored). Unless `DEVAGENT_ACTIVE_ISSUE` was pinned, it chose the issue
  directory it writes into, and the tree it measures, from the project's SHARED
  state slots, which another session's pull moves. An evidence run meant for one
  issue could therefore land in another issue's `analysis/`, measured on that
  issue's tree, with no warning; #550's remediation run did exactly that. The issue
  now comes from the second positional argument (`run-suite.sh <project> <Issue-N>`)
  or the session's `DEVAGENT_ACTIVE_ISSUE` pin, and the argument wins when both are
  set. With neither, run-suite refuses with `ISSUE UNSTATED` before any suite runs
  and writes nothing. The refusal names the directory the shared slot would have
  chosen and prints the corrected command. The one resolved issue picks both the
  artifact's directory and the measured tree. An invalid issue id, or one with no
  issue directory, is refused before any suite runs. **Migration:** replace
  `run-suite.sh <project>` with `run-suite.sh <project> <Issue-N>`; a session that
  pins `DEVAGENT_ACTIVE_ISSUE` needs no change. This changes a documented command
  contract, so the next release must be a MAJOR version bump (README, "Cutting a
  release"). `.claude-plugin/plugin.json` is deliberately not bumped here: the bump
  happens when the release is cut. Every documented caller now passes the issue:
  the core-draft-mr skill, README, CONTRIBUTING, and the MR and PR templates. The
  preship verifier now passes the issue to `preship-evidence.sh` too, so the ship
  gate cannot check another issue's evidence.
  `scripts/preship-evidence.sh` keeps its arity. Its header now states its issue
  precedence (argument, then pin, then the shared `issue_dir` slot), and its
  missing-artifact message prints the run-suite command with the issue. Restart
  Claude Code sessions after updating: a live session keeps the old core-draft-mr
  text, whose command now meets `ISSUE UNSTATED`, and the refusal prints the command
  to run instead. `tests/run-suite.bats` gains 19 tests and rewrites "#571 AC5" to
  run the skill's command verbatim.

- **Changed: preship-evidence no longer passes an artifact whose checkout it
  cannot see (#655).** When the suite-count artifact's `tree:` names a path that
  does not exist where the check runs, `scripts/preship-evidence.sh` used to warn
  and pass on the `head:` comparison alone, so its tree check never ran there.
  That is the normal shape of the sanctioned two-environment flow: an artifact
  produced in a WSL clone and checked from Windows. It now fails with
  `TREE UNATTESTED` unless the caller passes a per-run
  `--attest-tree 'head=<sha> dirty=no path=<tree>'` stating what
  `git -C <tree> rev-parse HEAD` and `git -C <tree> status --porcelain` printed
  in the producing environment. The attestation must match the artifact's `head:`
  and `tree:` exactly, so a pasted value fails at the next commit. It is an
  argument rather than an environment variable, so there is nothing exported to
  leave set. The script checks only that the attestation is well-formed and bound
  to the artifact; that the caller really looked rests on the caller.
  `DEVAGENT_TREE_GUARD_OVERRIDE` does not silence the failure. A missing or empty
  value, a repeated `--attest-tree` or an unknown option is a usage error. The
  PASS line now ends with the tree check's verdict: `[tree=checked]`,
  `[tree=attested: …]` (the attestation, verbatim) or `[tree=unstamped]` (an
  artifact with no `tree:` line, which still skips the check). For the sanctioned
  flow, a WSL-produced artifact checked from Windows, the day-one path is the
  preship verifier: it runs the two git commands in WSL and passes the
  attestation. Any other pair of environments needs the same two commands run
  where the artifact was produced. Spec §7.5 and the README's WSL section describe
  the flow. Restart Claude Code sessions after updating: agent prompts load at
  session start, so a live session keeps the old verifier instructions and
  records FAIL on these checks. An `mr.md` without an `## Evidence` block still
  warns and exits 0. `tests/suite-tree-guard.bats` replaces the old
  warn-and-pass pin and gains thirteen tests.

- **Fixed: preship-evidence's no-Evidence `(error)` refusal no longer depends on
  whitespace (#601).** The refusal that runs above the #149 back-compat exit matched
  `pytest: (error)` exactly. An artifact that padded the line (`pytest:   (error)`)
  next to an mr.md with no `## Evidence` block therefore exited 0 with a warning,
  while the same artifact with an Evidence block was refused. The refusal now reads
  the pytest body with the main path's whitespace-tolerant parse. An unreadable
  artifact on that path now aborts with the read error instead of warning and exiting
  0, which fails closed as the main path already did. `run-suite.sh`
  always writes the exact form, so artifacts it produced were never affected. A
  trailing blank (`(error) `) remains an unparseable line, which the no-Evidence path
  deliberately lets through: a declared blind spot. #601's headline report, that a
  pytest-only project could not satisfy the Evidence check, was already fixed by #466
  (#605), which reconstructs the suite line per framework. `tests/preship-evidence.bats`
  gains five tests: padded `(none)` bodies and padded counts reconcile for each
  framework, a trailing blank after `(none)` fails loudly as unparseable (one per
  framework), and a padded `(error)` is refused with no Evidence block. Each is proven
  able to fail by a recorded mutation matrix.
- **`/devagent:comments` now captures code-review feedback on GitHub
  (#592).** `code/github.sh mr-comments` used to fetch only conversation
  comments, so a PR reviewed only with inline comments wrote
  `## Comments (0)`. It now adds review summaries (`### @user · date ·
  review: STATE`, skipping the empty `COMMENTED` containers GitHub creates
  for inline batches and `PENDING` drafts) and inline comments
  (`### @user · date · path:line`, via `gh api …/pulls/N/comments`) after
  the conversation comments. They sit under one `## Comments (N)` header
  that now counts every entry. The shape is recorded in spec §9.3.
  Conversation-only output is byte-identical (pinned by a golden generated
  from the old filter). A failed forge call now fails the fetch instead of
  writing a partial file. `DEVAGENT_MR_COMMENTS_SKIP_INLINE=1` fetches
  without inline comments and marks the gap in the output. An `mr_url`
  that is not a `…/pull/<n>` URL is now refused (exit 2). The gitlab and
  custom backends are unchanged, because the suffixes are optional for
  conformance.

- **The review step now tells its reviewer the report contract the lint
  enforces (#598).** `commands/review.md` gains a Report contract block that
  the main session appends to the dispatched reviewer's prompt on both paths
  (the `superpowers:requesting-code-review` path and the superpowers-absent
  fallback) and on step 5a's re-dispatch: the two artifact header lines,
  which the main session writes, and the verdict signals
  `dispatch-lint.sh --class review` accepts. An upstream reviewer that was
  never told the contract wrote to its own house style and failed the lint
  with "no verdict signal", costing a re-dispatch. Two tests in
  `tests/dispatch-lint.bats` derive the lint's signal set and pin that the
  block names exactly that set, once, and that all three dispatch sites
  route it into the prompt. Prompt and test only; `dispatch-lint.sh` is
  unchanged.
- **run-suite's chmod guard no longer blocks suites that never touch a file mode
  (#600).** Where `chmod` is a no-op (Windows noacl), `run-suite.sh` refused for any
  project whose tree carried a suite, so a pure-pytest project could never produce
  evidence on native Windows. It now scans the suite source (`tests/` plus a root
  `conftest.py`) for word-bounded file-mode tokens and refuses only on a hit (naming
  it) or when the scan cannot run; otherwise it proceeds, and a new trailing artifact
  line records `file_modes: posix`, `file_modes: no-op; no test file references a file
  mode (…)`, or `file_modes: (none)`. The scan is a proxy and the artifact says so; a
  mode dependency living only in the code under test, or in test-support code loaded
  from outside the scanned paths, is not seen. devAgent's own suite still refuses
  there, and a tree whose only pytest files are nested (`tests/unit/test_*.py`), which
  the old non-recursive trigger never gated, is now scanned too. On native Windows a `.venv/Scripts/` interpreter still needs
  `DEVAGENT_PYTEST_PYTHON` (#466).
- **The six auto-exec commands are now pinned, not merely described (#596).**
  `tests/skills-no-bang-exec.bats` gains a positive counterpart to #550's negative
  canary: the set of `commands/*.md` carrying a bang-exec line is asserted to be
  exactly {analyze, branch, cleanup, commit, mergetoall, sync}, one line each, at
  column 0, with a fixture self-test for the scan. Dropping one of those lines,
  and adding one to a seventh top-level command, now both redden. Still unpinned,
  as the test header states: the bang-exec grammar itself, fenced or indented
  lines, and commands in subdirectories of `commands/`. Test-only; each leg is
  proven able to fail by a recorded mutation matrix.
- **The onboarding site is live at https://mtibbits.github.io/devagent/ (#465).**
  Pages was enabled and `DOCS_SITE_DEPLOY` set on 2026-09-18; every docs push
  to `master` now deploys. `docs/pages-deployment.md` is corrected from the
  real transcript, README and the repository homepage carry the URL, and the
  install page gained the official-marketplace step and the `userConfig` note
  that a clean-machine install walkthrough (attached to #465) found missing.
- **`/devagent:cleanup` (step 23) now refuses a `lessonsLearned.md` that does
  not lint clean (#594).** Behavior change: before any side effect, cleanup
  runs the lessons lint over the issue's own file and stops with the offenders
  and a fix-first remedy. A file that is present is linted whatever the
  `lessonslearned` glyph says; `lessonslearned` `[x]` with no file is refused;
  marking the step `[-]` with no file written is the skip. New
  `scripts/lessons-lint-corpus.sh <root-dir | file>...` runs the lint over a set
  of files (exit 0 clean / 1 offenders / 2 could not answer — an empty subject
  set is never a pass).
- **`scripts/lessons-lint.sh` closes two false positives (#594).** A bracket
  that leads a heading (`### [tag] <claim>`) is read as that entry's tag
  (tolerated, not recommended — `/devagent:reap` does not read a heading
  bracket), and a `- [[wikilink]]` bullet is a link, never a tag. Its interface
  and exit codes are unchanged.
- **`scripts/capture/capture.sh` gains `--body-file` and `--on-collision
  suffix` (#597).** `--body-file <path>` writes that file's bytes as
  `draft.md` instead of rendering the template and exits **5** when the
  body's H1 is not `<title>` (`Epic: <title>` for `--type epic`), which is
  the invariant `file.sh` depends on. `--on-collision suffix` resolves an
  existing-slug collision with the #252 content-derived suffix (first six
  hex of the body's content hash) in one retry and prints the final slug.
  A content-identical (whitespace/case-insensitive) re-run is a no-op,
  announced by a `note:` line on stderr. It requires `--body-file` and
  cannot be combined with `--slug-suffix` or `--force`. Both flags are
  optional: without them, behavior is unchanged, including the exit-3
  collision signal and `--force`. The H1 extraction is now one
  shared helper (`scripts/capture/lib/draft.sh`) that `file.sh` also
  calls. `commands/crrf.md`'s promote loop is now a single invocation.
- **Changed: the evidence scripts now refuse when one checkout is a clone made
  from the other by path (#656).** `run-suite.sh` and `preship-evidence.sh`
  die with `TREE MISMATCH` and write no artifact when the current directory
  is in one checkout and `source_dir` is a clone made from it, or the
  reverse: for example a WSL session whose cwd is `/mnt/c/…` while
  `source_dir = ~/devagent-wsl`. Before, that pair passed silently, because
  the clone's `origin` is a path and the original's is a forge URL (or
  absent), so the URL comparison could not decide. The origin is now also
  read as a local path (plain, relative, or POSIX `file://`) and compared to
  the other checkout by identity. This applies only when no `worktree_path`
  is recorded for the issue; a recorded worktree is used as-is. The remedies
  are the ones the message already prints: re-run from the measured tree,
  record `worktree_path`, or set `DEVAGENT_TREE_GUARD_OVERRIDE=1` for one
  call. Other clone shapes still pass, among them ssh vs https, a clone of a
  clone, and a linked worktree of the original against the original's clone.
  Two separately configured projects now refuse each other when one repo's
  origin is the other's tree by path; the override covers that pair.

## [1.0.0] — 2026-09-18

First tagged release, cut at go-public (#463, #464). Everything in this section
had already shipped SHA-by-SHA to `master` before the tag existed.

- **The plugin carries a version: `plugin.json` `version: 1.0.0` (#532
  re-take).** Behavior change for every install from the GitHub marketplace,
  stated here because #532 required it never be claimed as "no change": until
  now `claude plugin update devagent@devagent` followed `master` commit by
  commit; from this release it resolves to the version string and only sees an
  update when that string changes, so a merge to `master` reaches installed
  users at the next release rather than immediately. A marketplace added from
  a local checkout loads it in place and is not pinned. Measured on Claude Code
  2.1.223: `claude plugin validate --strict` now passes (it was
  documented-red on the missing version), and `claude plugin tag --dry-run`
  resolves `devagent--v1.0.0`. `tests/test_plugin_versioning.py` inverts from
  "no version anywhere" to "semver in plugin.json, none in the marketplace
  entry, matching CHANGELOG section", and `tests/plugin-validate.bats` wires
  the strict gate plus the tag dry-run. README, the docs-site install page and
  SECURITY.md describe the release policy instead of SHA-tracking.

- **The onboarding site can be built and published (#465).**
  `scripts/build-docs-site.sh` renders the `docs-site/` pages to a static
  site with pandoc, straight from the tracked markdown — no rendered copy is
  committed. It rewrites page-to-page links, sends links that leave
  `docs-site/` to the forge, and fails the build on a link it cannot classify
  or that resolves to nothing, and refuses a pandoc older than 3.x. A new
  `publish docs site` workflow runs the builder's tests, builds, and can deploy
  to GitHub Pages by keyless OIDC. **Deploy is off** until the repository
  variable `DOCS_SITE_DEPLOY` is set to `true`, because GitHub Pages is not
  enabled on the repository yet and a deploy against a Pages-disabled repo
  fails; `docs/pages-deployment.md` has the switch-on steps. New optional test
  prerequisite: pandoc 3.x, for `tests/build-docs-site.bats` only.

- **The oneshot tier's no-repo-diff boundary is enforced mechanically (#595).**
  "An operational action, not a repo change" lived in prose in three documents
  and nothing caught a one-shot that quietly produced commits. The oneshot tier
  has no branch step, so no `baseline_sha` exists and `zero_diff_classify`
  answered `indeterminate` forever. What a branchless tier measures is now
  defined as **whether the source tree carries unpublished change** — on the
  base branch, no commits beyond `default_baseline`, no uncommitted paths —
  rather than whether the issue itself produced a diff, which a shared source
  tree cannot attribute. A new `scripts/oneshot-zerodiff.sh` owns the
  predicate: it calls the shared `zero_diff_classify` unchanged for the commits
  half, adds a `git status --porcelain` probe for the dirty half (a dirty-only
  tree classifies as `empty`), compares the checked-out branch to the base, and
  mints one exit code per verdict. `cleanup.sh` reads the tier itself and
  refuses before any side effect on `violated` or `indeterminate`, directing
  the operator to `revise.sh --retier standard`; every other tier pays one
  header read and never spawns the checker. A shared tree left on a sibling
  issue's branch is the routine `indeterminate`, with a one-line remedy; a
  recorded linked worktree is `indeterminate` with a remedy that names the
  tier. The refusal never asserts authorship.
  `echo "<reason>" > <issue-dir>/.devagent-oneshot-ack` is an auditable escape
  seam for trees git cannot measure.
  `commands/document.md`'s straggler instruction — which told a oneshot to
  commit and promised a step 12 that tier does not have — is carved out, and
  `commands/implement.md`'s "must produce no repo diff" is reframed to the
  decidable form; both key on the tier name, since the research tier omits
  step 12 too.

- **Untracked new source files enter the analyzer's changed-line scope (#591).**
  `static_analysis_diff.py` scoped from `git diff` alone, which lists TRACKED
  changes only — a brand-new file that had never been `git add`-ed produced no
  hunks, so every per-file tool skipped it and step 13 passed vacuously for exactly
  the file with the least review history. A new `get_untracked_ranges()` enumerates
  untracked, non-ignored candidates with
  `git ls-files --others --exclude-standard --full-name -z` (read-only — no
  `git add`, no `git add -N`, no temp commit) and gives each a whole-file
  `LineRange(1, <line count>)`, so cpplint, codespell, ruff, flake8, bandit, mypy
  and cmake-lint run on it and `filter_novel` counts every line as changed; markdown
  runs print one artifact-visible progress line,
  `Untracked files (whole-file scope): …` (stderr under `--json`, #119), and the
  summary labels now say "changed lines or untracked files". The compile-database
  tools (cppcheck, clang-tidy, iwyu, compiler warnings) and `git clang-format`
  cannot reach a file the build / index does not know and still report it clean —
  a documented limit. Candidates are limited to the suffixes the `run_*` filters
  already select on (`.cc .c .h .py .cmake CMakeLists.txt`) and exclude the
  analyzer's own `build_dir` / `-asan` / `-ubsan` / `-tsan` dirs and any root-level
  `build-*` dir — where `analyze-sanitizers.sh` builds regardless of the configured
  `build_dir` (#324/#351) — which a target project's `.gitignore` may not cover.
  Names are decoded as UTF-8 (never the locale's encoding), and a listed candidate
  that cannot be read is named on the same artifact-visible stream instead of
  vanishing. `scripts/analyze-shellcheck.sh` gets the same treatment for
  `*.sh` / `*.bats` / `*.bash` (both its `git diff` and its `git ls-files` run with
  `core.quotePath=false`, so a non-ASCII name — tracked or untracked — is not
  silently dropped), keyed on untrackedness so a tracked file
  whose only hunks are pure deletions keeps its empty range, with an
  `untracked (whole-file scope):` header line in its artifact. A `--files` run
  never widens beyond its pathspecs, `.gitignore`d files stay out, and a
  tracked-only tree's output is byte-identical to before.

- **run-suite.sh runs bats test files in parallel for a project that opts in
  (#593).** New `[project.<name>]` key `suite_jobs` (integer ≥ 1, default 1 =
  serial) passes `--jobs N --no-parallelize-within-files` to bats; tests inside
  one file still run in order, matching the file-granularity safety audit in
  Issue-593's analysis dir. `DEVAGENT_SUITE_JOBS` overrides it for one run and
  is scrubbed from both suite children (and unset per test by
  `tests/lib/hermetic-env.bash`), so a test that invokes the runner cannot
  inherit it. Scrubbed alongside it: `BATS_NUMBER_OF_PARALLEL_JOBS` and
  `BATS_NO_PARALLELIZE_ACROSS_FILES`, which bats reads from the environment, so
  an inherited value would make the new `bats_jobs:` line false in either
  direction; and `BATS_PARALLEL_BINARY_NAME`, which would otherwise let bats
  reach for a binary the probe below never checked. The value is validated
  before either suite runs; N > 1 first checks for GNU parallel by banner (bats
  1.10.0's own probe is miswired — an absent binary surfaced inside the TAP
  stream as a "truncated" suite) and dies naming the package and the
  `suite_jobs = 1` seam. The artifact gains a
  trailing `bats_jobs: <N> | (none)` line. Carriers: README "Running the test
  suite", `tests/README.md` "Parallel execution", the config skeleton,
  `docs-site/configuration.md`, the spec's run-suite section, and the
  core-draft-mr skill's artifact-read note.

- **The rederive prober compares the checkout to its baseline and resolves bare
  basenames (#590).** `scripts/rederive.sh` now opens its artifact with a
  `## Checkout vs baseline` line — `behind N, ahead M` against `default_baseline`
  after a best-effort fetch whose outcome (`ok` / `skipped` / `FAILED` / `n/a`)
  is stamped on the line. Pre-branch, `behind > 0` is a `✗ … STALE CHECKOUT`
  falsified premise whose remedy names the `merge --ff-only` to run (Issue-570
  ran draft through improve three commits behind its base with every file probe
  ✓); on the recorded issue branch (every revision re-runs draft) the same
  numbers print as an `ℹ` row — expected drift, not a premise. An unconfigured
  or unresolvable base prints an explicit `? behind-count undetermined` line,
  never a silent 0; a faulting `rev-parse`/`rev-list`/`ls-tree` dies loud. A
  `.devagent-baseline` marker is acknowledged by existence in the heading and
  never parsed (only `branch.sh` reads it). A backticked bare basename or path
  suffix (`SKILL.md`, `capture/capture.sh`) is matched against the HEAD tree by
  exact suffix at a `/` boundary: one hit → `✓ tok → path (resolved …)` and the
  resolved path feeds the since-log and the `file:line` drift check; several →
  a `~ … ambiguous` advisory row; none → the same `✗` as before (Issue-570's
  artifact carried six ✗ rows, zero real). Plumbing: `upstream_fetch` sets
  `UPSTREAM_FETCH_STATUS` (skipped|ok|failed) and runs its fetch with
  `GIT_TERMINAL_PROMPT=0`, so git's own credential prompt fails instead of
  hanging an unattended step (ship and mergetoall inherit that; an ssh prompt or
  a black-holed remote is not covered — a fetch timeout is a recorded
  follow-up). The prober measures the issue's recorded worktree when
  `use_worktree` put the branch there (#571's `active_tree_resolve`), else
  `source_dir`. Carriers:
  `commands/draft.md`, the imPlan template's Preconditions note, `core-scope`
  question 7, and the `commands/branch.md` override rules describe the new rows.
- **The checklist writers fail closed (#589).** `checklist_mark` refuses a
  name-less mark of a step number that is absent from the ACTIVE `## Revision`
  block but present in an older one — the write used to fall through the
  resolver's file-wide return and silently flip the older revision's row. The
  refusal names both remedies: pass the calling step's own name as the 4th
  argument, or mark by name with `checklist-mark.sh --by-name`. A number absent
  from every block still dies `not found`. `checklist_mark_by_name` now reads
  its row back after the write and dies, file byte-identical, when no row
  carries the requested glyph — it used to return 0 silently, so `sync.sh`'s
  closeout unblock had no signal when a flip never landed. Readers,
  name-passing callers, and legacy no-heading checklists are unchanged; the
  one operator-visible change is that `checklist-mark.sh <issue-dir> N <glyph>`
  after a `/devagent:revise` now exits 1 instead of flipping the old row.

- **The plugin seed `templates/potholes.md` is a curated public excerpt (#613).**
  The 340-bullet register moved into the private devDoc layers once, every line
  routed by its citation and recorded in `<devDoc>/templates/potholes-migration-ledger.tsv`
  (`kept | merged-into F<n> | retired <mechanism>`); the seed keeps ≤ 100
  bullets (≤ 25 per section), bare `(Issue-N)` devagent citations only, every
  section heading, and a line-1 `<!-- curated: ledger <sha> -->` marker that
  turns the gated rows of `tests/potholes-seed-canary.bats` live (private
  names, section cap, total cap, privacy sweep, file contract, headings). The
  register FILE contract is one lib predicate, `potholes_file_check`, which
  `promote-potholes.sh --apply` runs over the whole temp copy (a pre-existing
  violation in a layer file DEFERs the drain naming `<file>:<line>`), beside
  `potholes_line_sha1` and `potholes_seed_sweep`; `POTHOLES_ISSUE_RE` is
  tightened to `Issue-(Fork-)?[0-9]+`. `--retire`/`--amend` still refuse a seed
  line, now naming the devdoc body-twin the union read dedupes away (a register
  distributed from this seed has one per seed line — that twin is the op
  target) or, when no layer carries the lesson, the seed-curation PR path.
  `doctor` runs `potholes_file_check` over each present layer file (WARN naming
  `<file>:<line>`) so a pre-existing violation is a diagnostic, not a closeout
  DEFER. The canary's operator-handle sweep takes its words from the fork
  owners the live config declares, never from commit metadata. Public record
  of what the caps held out: 16 seed-eligible devagent lessons — by source line
  in `templates/potholes.md` at `2438f4d`: L23 (Issue-72), L41 (Issue-94), L44 (Issue-32), L65 (Issue-85), L101 (Issue-4), L105 (Issue-5), L106 (Issue-5), L107 (Issue-5), L151 (Issue-33), L78 (Issue-106), L197 (Issue-4), L198 (Issue-5), L199 (Issue-5), L200 (Issue-5), L266 (Issue-21), L309 (Issue-5) — remain in this
  repo's history and are candidates for the next seed-curation PR. The
  `Issue-(Fork-)?N` grammar means a tracker's `dir_prefix` must be `Issue-` or
  `Issue-Fork-` (stated in the config skeleton and spec §12).

- **unstuck/resume flip the row that carries `[!]`/`[P]`, wherever it sits
  (#587).** `scripts/unstuck.sh` and `scripts/resume.sh` scanned the checklist
  file-wide, carried out only the step NUMBER, and handed it to `checklist_mark`,
  which re-scopes a reused closeout number into the ACTIVE revision block — so a
  `[!]`/`[P]` left in an older block flipped the active block's twin (or
  regressed its `[x]` row to `[ ]`) while the real mark survived and STUCK was
  deleted anyway. The find-the-line / mark-that-line shape `checklist-unstuck.sh`
  gained in #558 now lives in `scripts/lib/checklist.sh`
  (`checklist_find_glyph_line`, `checklist_step_name_at_line`,
  `checklist_mark_line`) and all three entry points — `/devagent:unstuck`,
  `/devagent:resume`, `/devagent:checklist-unstuck` — ride it. `checklist_mark_line`
  is fail-closed (post-write verify), so STUCK is never removed over a row that
  did not flip. Both unstuck entry points stay; `next.sh`'s hint keeps naming
  `/devagent:unstuck`, now fixed.

- **Core-skill script calls no longer prompt mid-chain (#584).** The #548
  composite grant now sits on the 10 `core-*` skills whose bodies make a
  plugin-script call (census at `fea468e`: 13 calls; the four judgment-only
  core skills make none and stay grant-less), taking the Bash-grant carrier
  count from 57 to 67. Two body corrections rode along, both behavior-
  preserving: the seven `checklist-log.sh` invocations are emitted in the
  `bash "..."` form the literal-prefix matcher can match (the bare form never
  matched and also relied on an exec bit Git Bash cannot set), and the three
  fork skills' fallback `scripts/state.sh` instruction - a path that never
  existed - now names `scripts/where.sh`. The live ladder also showed the
  permission matcher refuses a backslash-continued (multi-line) command even
  when its first line prefix-matches, so every continuation-form script
  snippet in the tree (7 core skills, 8 step wrappers, 2 `capture.sh` sites)
  is now a single line. A hermetic probe ladder measured
  `allowed-tools` on a SKILL.md as additive (a per-skill auto-approve list, not
  a ceiling) and confirmed the grant reaches a `context: fork` skill's
  dispatched agent, so the bare pair ships with no per-file tool lists. The
  drift guard gains a body-call => grant implication canary with the subject
  set pinned by name and a mutation control that enters through the guard.

- **Draft's rc-2 (`inherit`) path is decided — stay inline, final, and pinned
  (#583).** `docs/draft-dispatch-contract.md` and `commands/draft.md` shipped
  the stay-inline choice as an open question (#561 review F1) and named
  dispatch-with-`model: inherit` as the alternative; no test pinned either
  reading. Ratified: `inherit` is the operator's escape from a project pin back
  to the class's default shape, and the thinking class's default is inline at
  the session model (the checking class dispatches on rc 2 only because its
  default shape is a fresh-context fork). No behavior changes; the one wording
  CORRECTION is §7.5, which said dispatch keys on a *non-empty* thinking tier — a
  config-table `inherit` is non-empty yet resolves rc 2 and never dispatched.
  `tests/dispatch-contract.bats` now executes the contract's own resolution
  snippet against fixtures for every exit code — the rc-0 case drives a KEYED
  `.devagent-step-models` marker through the wrapper idiom, the first mechanical
  consumption of the keyed form (#561 DoD-8) — and pins the draft snippet
  byte-equal to the checking-class one. The #561 class-map sweep guard
  (`tests/generic-templates.bats`) now checks per-class ASSIGNMENT rather than
  the union: a home whose numbers sit under the wrong key — within three lines
  of an `implementation-model` / class-name anchor — fails, where the old union
  check passed a swap; a restatement farther from any anchor is still
  unattributed (the test states that limit; `UNATTR` reporting is the follow-up).

- **The `## Workflow flags` scanner is fence-aware, and its silent losses now
  warn on every pull (#582).** A fenced code block in an issue body — the
  natural way to DOCUMENT the grammar — parsed as live config: a fenced
  `## Workflow flags` heading opened a block whose keys steered the pull, and a
  fence opened inside a live block was scanned as more keys. Both awk machines
  (`flags_get`, `flags_validate`) now toggle fence state on a line whose first
  non-blank characters are three backticks, close any open block there, and
  skip fenced lines before the heading, block-close and key rules see them; the
  pair sits below the HTML-comment pair so a fence marker inside an `<!-- -->`
  span never toggles.
  Three losses that were silent are now named by `flags_validate`, non-fatally
  (warn-and-ignore, forward-compat): the #553 close — a mis-cased or indented
  first key still ends the block, but the closing line is named, which
  supersedes that entry's warn-less trade-off; an inline `<!--` on a key line
  warns naming the dropped key (the key is still dropped: the bare-value
  grammar is unchanged); and the fix's own two new close shapes warn too — a
  fence opened inside a live block (before or after its first key), and an
  unbalanced fence that swallowed a flags heading (a bare closing fence inside a
  comment span opened within a fence, an opening fence whose info string holds a
  comment, or an opening fence hidden by a comment begun mid-line on prose — each
  divergence is latched, so a later balanced example cannot disarm the warn, and
  a block parsed after it is flagged as possibly a documented example) — so the
  fence rule cannot itself introduce a silent loss. The one diagnostic that
  echoes a body line (the Rule C close) prints it quoted, printable ASCII only
  and bounded, since it is remote content. `flags_get` stays silent by
  design: `pull.sh` calls it five times per pull. `pull.sh` now runs
  `flags_validate` on EVERY pull, immediately after the fetched body lands,
  instead of only at first scaffold, so a key edited onto the body after
  scaffold is validated on the next re-pull (it stays inert — scaffold-only
  keys are scaffold-only by design). **No corpus body changes meaning:** over
  the 477 issue bodies in the local devdoc, old and new `flags_get` agree on
  every one of the five keys, and the new `flags_validate` emits zero warnings;
  by design, a body whose keys sat inside a fence, or after a fence inside a
  live block, now loses them — with a warning. Three documented residuals: the
  rule toggles on any line starting with three backticks (a four-backtick
  inline span, a code span at line start, an indented code-block line), and a
  live block below such a line is reported by the END warn rather than lost
  silently (a documented example below it is scanned live, with no diagnostic);
  the `^## Comments (` exit rule stays fence-blind; a literal `<!--` on a fenced
  line still opens a comment span. See spec §6.3.

- **Chain hops carry their scope; the dispatch output names it (#578).**
  `next.sh` resolved the project once but emitted both of its model-facing
  commands without it, so every hop of an `--auto`/`--through` chain
  re-resolved global state at FIRE time — a concurrent session that moved the
  pointer (or a pointer left stale) silently redirected the rest of the chain
  to another project. Both emissions now carry the resolved project
  (`→ Run /devagent:<name> <project>` and
  `CHAIN: /devagent:next <project> --auto`). `scripts/revise.sh` — which starts a
  chain of its own — carries the same fix, narrowed to the `/devagent:next`
  default so a custom `DEVAGENT_CHAIN_CMD` is still emitted verbatim. The dispatch
  line names
  `<project>/<issue>` so a misresolution is visible in the transcript instead
  of surfacing later as a confusing prerequisite failure. This restores on the
  skill-backed path an invariant the script-backed path already held (it has
  always passed `"$project"`).

  Two deliberate behavior changes come with it, neither a side effect:

  1. **Chain hops no longer refresh the global pointer.** Hops now resolve from
     `arg`, and per #282 only pointer/fallback-resolved runs refresh it. A
     *fresh* bare `/devagent:next` is unchanged and still resolves from — and
     refreshes — the pointer.
  2. **Chain hops are no longer covered by the #572 wrong-scope guard.**
     `active_guard_scope` returns immediately when the scope came from `arg`,
     treating an explicit scope as a per-invocation assertion, so hops are now
     exempt. Note this also removes coverage from env-pinned hops, which the
     guard deliberately does NOT exempt today ("an inherited pin is
     contamination, not an assertion"); and a chain whose FIRST resolution came
     from `pointer` or `env` re-emits that value as an `arg` on every later hop,
     laundering a non-asserted source into an asserted one for the chain's
     remainder. The bound on that laundering is CONDITIONAL, not absolute: hop 1 is
     still guard-checked, but `active_guard_scope` is tri-state — it dies on a
     genuine `SCOPE MISMATCH` only when `$PWD` is decidable, and when `$PWD` is
     under no configured `source_dir` it allows with a single warning. In that
     undecidable case hop 1 clears nothing, and the chain launders an unverified
     value into a guard-exempt `arg` for every remaining hop. This is not
     hypothetical: `Issue-578/analysis/2026-08-12-bornred.txt` captured exactly that
     branch firing. `scripts/revise.sh`'s twin emitter — the entry point to a
     whole revision pass, and the remaining pointer-first way into this path — is
     fixed in the same change, so no shipped emitter now hands the model a
     scope-free continuation. Accepted because a chain's scope is correct by
     construction and
     the new dispatch identification keeps it visible; restoring guard coverage
     via a distinct `chain` resolution source is recorded as a follow-up.

- **The suite environment is documented and enforced (#565).**
  `scripts/run-suite.sh` refuses to write an evidence artifact from a filesystem
  where `chmod` is a no-op, and pins a UTF-8 locale for its bats run. Without
  one, bats walks `@test` names byte-wise when encoding them into function
  names; on Git Bash/MSYS that silently skips every name containing a non-ASCII
  character (124 such names across 48 files at this commit) while still
  printing a full `1..N` plan. On glibc the byte is hex-escaped and the test
  still registers, so the skip is an MSYS property — the pin removes the
  dependence on that difference either way. CI pins the same locale,
  `tests/locale-registration.bats` makes a bare locale-empty `bats tests/` fail
  loudly and asserts both platform branches, and README gains
  "Running the test suite".

### Fixed — 2026-08-07
- **Evidence runs now measure the checkout the issue's work lives in, or
  refuse (#571).** `run-suite.sh` used to `cd` into the configured
  `source_dir` regardless of where it was invoked, so a suite run from a git
  worktree or second clone silently produced a green artifact about the wrong
  tree (observed in Issue-553) — a failure #572's scope guard cannot see,
  because it fires even when the project resolves correctly. Both evidence
  scripts now resolve `state.worktree_path`-else-`source_dir`
  (`active_tree_resolve`) and refuse with `TREE MISMATCH` when invoked from
  another checkout of the *same* project (a linked worktree, else an
  equal-`origin` clone; remote-less and differing-origin shapes fail open by
  documented decision — note this fires even for an explicitly-scoped
  invocation, unlike the scope guard). A mid-run HEAD move also refuses, and
  the suite-count artifact carries a canonical `tree:` stamp that
  `preship-evidence.sh` cross-checks (a stamp naming a tree absent in the
  checking environment warns and falls back to the head comparison —
  cross-environment evidence stays shippable). Per-call escape:
  `DEVAGENT_TREE_GUARD_OVERRIDE=1` (truth-valued). Spec §7.5.
- **Unscoped scripts no longer silently act on the global pointer's project
  (#572).** The 14 write-, verify- or transition-capable resolving scripts
  (triage: `docs/resolver-scope-triage.md`, sweep-tested) now refuse a bare
  invocation when `$PWD` demonstrably belongs to a DIFFERENT configured
  project than the one the pointer/env resolved — dying with a message naming
  both projects, both active issues, and the resolution source. An explicit
  scope (positional or `--project`) is never questioned; an undecidable cwd
  allows with a warning naming the resolved project and source; the per-call
  escape is `DEVAGENT_SCOPE_GUARD_OVERRIDE=1` (truth-valued). `next.sh` guards
  before its pointer refresh, so a mismatched bare chain neither dispatches
  nor moves the pointer. `checklist-init.sh` gains `--project`; the four
  workflow docs that invoked these scripts bare now pass the scope. Spec §7.5.

### Fixed — 2026-08-06
- **Workflow-script calls now auto-approve on Claude Code ≥ 2.1.223 (#548).**
  All 57 `allowed-tools` grants (54 commands + 3 skills) moved to the
  probe-verified quoted two-token form
  `Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)`.
  Two measured facts drove the form: (1) `${CLAUDE_PLUGIN_ROOT}` now substitutes
  inside `allowed-tools` (#533's 2.1.211 negative flipped — measured, not
  documented upstream); (2) matching is a literal prefix match, so the grant
  must carry the same QUOTED shape the command bodies emit — the old unquoted
  form never matched, and the issue's proposed `${CLAUDE_SKILL_DIR}` target
  never substitutes for command files at all (it would have broken all 54).
  Live-verified end-to-end against the real plugin (stream-json, hermetic
  settings); re-asked on every CC upgrade by the new filled
  `plugin-root-grant-automatch` smoke rung. Both permission-caveat docs homes
  rewritten to the positive; verified-against re-stamped to 2.1.223. Evidence:
  Issue-548 `decision-skill-dir-probe.md`.

### Fixed — 2026-08-04
- **An EMPTY `## Workflow flags` heading no longer leaves the block open
  (#553).** The block ended at the next `#` heading, or at a blank line once at
  least one key had been seen. That `seen` gate exists because terminating on
  the FIRST blank silently dropped every flag in the markdown-conventional
  heading/blank/keys form (#535 redmr). The residual: with an EMPTY heading no
  key has been seen at the blank either, so the block stayed open across prose
  and a later col-1 `key: value` prose line parsed as a live flag. Since #561's
  `implementation-model`/`checking-model` keys are die-class, that had stopped
  being a spurious warning and become a hard `pull.sh` failure — reproduced by
  this issue's own body, whose fenced EXAMPLE made a real scaffold warn. The
  block now also ends, while no key has been seen, at the first non-blank line
  that is not a col-1 key. **No currently-valid body changes meaning:** the rule
  fires only inside the no-key-yet window, so any block whose first in-block
  non-blank line is a key parses bit-for-bit as before. The one trade-off, and
  it is warn-LESS: a block that opens with a MALFORMED key line — mis-cased
  (`Tier:`), indented, or a list item — now closes there and silently drops the
  legitimate keys below it, where before those keys were read. No fixture
  carries that shape; a warn-on-close follow-up is recorded on the issue. See
  spec §6.3. Both rules the issue
  proposed were falsified by execution first — one never fires on the
  reproducer, the other reintroduces the #535 regression — because the two
  shapes share their first three lines and no rule keyed on a blank can
  separate them. One line per state machine, in `flags_get` and
  `flags_validate` alike, with an anti-drift guard asserting it lands in both.

### Fixed — 2026-08-01
- **The mandatory/optional step-split claim is reconciled and now guarded
  (#566).** The "Current capabilities" line still carried the pre-#562 split —
  a mandatory count one higher than today's, naming only two optional steps —
  and now matches spec §6.3, the README, and `docs-site/workflow.md`. The #558
  entry below drops its incidental step-split count, and the docs site drops a
  redundant word-form count — two places where the number carried no weight for
  a reader. The remaining homes keep the number, because a reader of the README
  or the site wants it in front of them; they stay correct by being swept rather
  than by being removed. `tests/checklist-numbering.bats` now sweeps every prose
  home of the claim across the tracked tree — subject set
  derived from the predicate, expected value derived from
  `templates/checklist-standard.md` — so the next optionality change reddens
  instead of drifting silently.

### Added — 2026-07-31
- **`/devagent:crrf` — autonomous capture → red-team → revise → file (#559).**
  An orchestration alias over the existing verbs: invoking it IS the
  operator's bounded autonomy grant (topic declared first; the capture
  skill's multi-epic confirmation answered in advance; scaffolded children
  promoted to their own captures; at most two revise cycles per draft;
  premise-level red-team findings halt before filing; the `push_mr` gate
  delegated to `file.sh` exit 4, never `--yes`; every run ends with a
  kept/discarded manifest). Pinned by `tests/crrf.bats`; the behavioral half
  is baselined by three `crrf-*` eval cases.

### Added — 2026-07-29
- **Per-issue model steering for both step classes, plus a `tier:` compat
  shim (#561).** Two new `## Workflow flags` keys, orthogonal to `tier:`
  (which remains the checklist-template selector):

  | Key | Class | Steps |
  |---|---|---|
  | `implementation-model: <token>` | *thinking* | 2 draft · 9 implement · 10 quality · 11 document · 14 draftmr |
  | `checking-model: <token>` | *checking* | 5 improve · 15 review · 16 redmr · 17 preship |

  Legal tokens: `sonnet opus haiku fable inherit`, validated fail-closed before
  any file write. Both resolve into the per-issue `.devagent-step-models`
  marker at first scaffold, whose format now accepts keyed
  `checking:` / `thinking:` lines in addition to the legacy bare token.

  **Enforcement differs by step and the key names under-promise it:**
  `checking-model` is fully enforced (all four checking steps dispatch and
  consume the tier as their Agent-tool `model:` override), while
  `implementation-model` is enforced for **draft only** and **advisory** for
  9/10/11/14 — those run inline and a session cannot swap its own model, so
  the tier appears only as the `next`/`catchup` hint.

- **`tier: <model>-checking` no longer breaks `pull`.** That form is a model
  annotation from a convention predating #537's claim on the `tier:` key
  (koopman-gnn), and #537 made those bodies die pre-path — blocking the pull
  of already-drafted issues (observed: koopman-gnn#106). `pull.sh` now warns,
  leaves the template on the project default chain, and reads it as
  `checking-model: <model>`. The shim is **permanent grammar and warns
  always** — the warning is the migration nudge, and a removal date would
  orphan capture drafts that are not yet filed. Any other unknown `tier:`
  value still dies listing the legal tier names.

- **Forge labels now steer models (#561).** Both backends already fetched the
  label set and rendered it into `issue.md`'s `- Labels:` line; nothing
  consumed it, so a label-only project got no steering at all (observed:
  factorAI#85 ran every checking step at the config floor despite a
  `tier:check-fable` label). Recognized at first scaffold:
  `tier:impl-<model>` (thinking), `tier:check-<model>` and
  `tier:<model>-checking` (checking). Read once from the `- Labels:` HEADER
  line, so a `- Labels:` line in the body or a tracker comment never steers.

  Per-class precedence: body key > body `tier:` shim > label > the
  `step_models` config chain. Fail-closed: an illegal model token dies, and
  two labels steering one class to different models die naming both — even
  when a body key would have won that class. Never-die: an unrecognized
  `tier:*` label warns and is ignored, a non-`tier:` label is silent.

  **Upgrading:** nothing to do. A body with no new keys and no recognized
  steering labels resolves byte-identically to before (verified by a
  two-checkout capture-diff over all 24 steps × 3 marker states), and legacy
  bare-token markers keep their exact semantics. If your project stamps
  `tier:*` labels, note they now take effect at first pull; later label edits
  never retro-edit an existing marker, and hand-editing the marker remains
  the post-scaffold path.

### Fixed — 2026-07-29
- **Draft dispatch no longer treats a bad per-issue marker as "stay inline"
  (#561).** The step-2 tier was resolved with `$(… || true)`, mapping rc 1
  (bad/unreadable marker) to the same empty string as rc 3 (nothing
  configured). Since #561 makes the marker's structural faults apply to the
  thinking class, rc 1 became reachable at step 2 — so a broken keyed marker
  would have silently disabled dispatch at the one place
  `implementation-model` is enforced. `docs/draft-dispatch-contract.md` and
  `commands/draft.md` now read the exit code, and **rc 1 stops**.

### Changed — 2026-07-29
- **Step 19 (`mergetoall`) is now optional and off by default.** Checklist
  templates (standard, perf, docs-only) and revision blocks scaffold the row
  pre-marked `[-]` (skipped); configuring the per-project `all_prs_branch`
  flips it back to `[ ]` pending at scaffold time (pull, revise, and
  `--retier` all apply the same filter). mergetoall now counts among the
  optional steps.

  **Upgrading:** if you rely on step 19 without `all_prs_branch` set (e.g.
  invoking `/devagent:mergetoall` manually), set `all_prs_branch` in
  `[project.<name>]` — otherwise new checklists and revision blocks ship the
  row skipped and `/devagent:next --auto` sails past it. Checklists
  scaffolded before this release are untouched: a pending row 19 stays
  pending, and `mergetoall.sh`'s runtime auto-skip still covers the
  unconfigured and zero-diff cases at dispatch. A manual per-issue opt-in
  (`checklist-mark.sh --by-name mergetoall` back to pending) does NOT survive
  `/devagent:revise` — the new revision block re-applies the config-derived
  glyph, matching research/spike semantics.

### Changed — 2026-07-26 (#558)
- **Workflow steps are renumbered to execution order.** Checklist numbers are
  now POSITIONS, not permanent IDs: the standard template reads `0 pull` …
  `23 cleanup` top-to-bottom. Old `21 preship` is now `17`, optional old
  `22 research` is now `1`, and old `23 spike` is now `3`. The workflow is
  described as **24-step** throughout (24 numbered step commands). Execution
  order is unchanged — dispatch is by step NAME and file order was always the
  authority.

  **Upgrading with work in flight — run the migrator first.** A checklist
  scaffolded before this release carries the old numbers. The seven script
  **self-marks** now **hard-stop** on it rather than marking the wrong row
  (`checklist_mark` refuses when the number's row name does not match the
  calling step), and command-doc handoffs mark by NAME, which is
  scheme-proof. Callers outside those two classes (e.g. `unstuck.sh`'s
  file-wide `[!]` scan) are NOT guarded (fixed in #587, which marks the
  located row by line); migration is still recommended before resuming:

  ```bash
  bash "${CLAUDE_PLUGIN_ROOT}/scripts/migrate-checklist-numbering.sh" --dry-run --all
  bash "${CLAUDE_PLUGIN_ROOT}/scripts/migrate-checklist-numbering.sh" --all
  ```

  It is keyed by step NAME (correct on old, a no-op on current, safe on a
  mixed file), idempotent, and reversible with `--reverse` if you roll #558
  back. `--all` covers projects present in `config.toml`; pass any other issue
  directory explicitly. Completed checklists are skipped by design.
  `/devagent:revise` remains an alternative — it opens a fresh, correctly
  numbered revision block — but the migrator is the direct remedy the
  hard-stop message names.

  Without migrating, the older symptom also applies: `[project.<name>.step_models]` tier
  resolution is keyed to the step NUMBER read from the checklist, so an
  old-numbered checklist resolves the WRONG model class: old `3 improve`,
  `13 review` and `21 preship` fall back to the default tier, and old
  `14 redmr` resolves as *thinking*. Run `/devagent:revise` to regenerate the
  checklist's revision block with current numbering before relying on a tier
  override. Steps that can be invoked outside a revision block (`research`,
  `spike`) now read and mark by NAME (`checklist-mark.sh --by-name`), so a
  checklist holding both schemes cannot be mis-marked.

  Numeric per-step keys in `[project.<name>.step_models]` (e.g.
  `"13" = "opus"`) must be remapped by hand; the class keys (`thinking` /
  `checking` / `default`) are unaffected.

### Added — 2026-07-25 (#461)
- `docs-site/`: six audience-facing onboarding pages (what is devAgent,
  install, quickstart, workflow reference, configuration, multi-project &
  concurrency) plus a content-drift policy, guarded by `tests/docs-site.bats`
  (line-1 derive headers, both-sides token pins with README, a step table
  derived from `templates/checklist-standard.md`, command-arity pins).
  Static markdown only — Pages deployment is the #404 sibling child.

### Changed — 2026-07-25 (#541)
- superpowers demoted from declared dependency to recommended plugin: the
  manifest carries no `dependencies` key (measured at CC 2.1.211: dependencies
  never auto-install and an unresolved one silently disables the whole plugin);
  draft / implement / review gain built-in fallbacks + a one-line install
  nudge, and `/devagent:doctor` WARNs when the plugin is absent or disabled.
  Pre-#541 installs sit at `✘ failed to load` under the old cached manifest:
  run `claude plugin update devagent@devagent` once to heal (measured —
  the update alone flips the plugin to `✔ enabled`, superpowers still absent).

Current capabilities as of this release:

### Core
- **69 slash commands** driving a fixed **25-step issue workflow** (22 mandatory,
  plus the optional research step 1, spike step 3, and mergetoall step 19),
  with all state preserved on disk so you can switch issues — or hand one to a
  fresh session — without losing context.
- `next`/`capture`/`ship` converted from commands to user-invocable skills with
  `references/`; `next` thinned 5,764 → 2,209 chars whole-file (operative body
  5,565 → 1,916, pinned under 2,000 by #439's size canary).
- Backends: **GitHub and GitLab** (issue tracker + code forge) and **JIRA** (issue tracker only).
- Subsystems: capture + issue red-team, revision, WBS, status reports, and an
  auth subsystem (PAT / SSH-key lifecycle).

### Plugin conformance & distribution readiness
- `.claude-plugin/plugin.json` manifest with no hard dependencies — `superpowers`
  is recommended, not declared (#541; the pre-#541 manifest declared it).
- SHA-versioned marketplace entry (no pinned `version`) so `/plugin update`
  works without uninstall + reinstall.
- Every command routes its scripts through `${CLAUDE_PLUGIN_ROOT}` (works from a
  marketplace install), enforced by a CI canary.
- `allowed-tools` scoped past a blanket `Bash` grant, on commands and skills
  alike.
- Invocation control: the 14 internal `core-*` skills are hidden from the `/`
  menu (`user-invocable: false`), and `auth`/`init`/`use` are operator-timed
  (`disable-model-invocation: true`).
- `argument-hint` autocomplete grammar on every command.
- Packaging: LICENSE (MIT), this CHANGELOG, and a README install section.
