# devAgent

devAgent is a Claude Code plugin that runs development work through a fixed,
auditable issue workflow and keeps all of its state on disk — so you can switch
between issues, or hand one to a fresh session, without losing context. It
provides **69 slash commands** driving a **25-step workflow** (22 mandatory steps + 3 optional), works against
GitHub, GitLab, and JIRA issue trackers and GitHub and GitLab code forges (JIRA
is tracker-only; pair it with either forge), and layers capture + issue red-team,
revision, WBS, and status-report subsystems on top of the core loop.

See `docs/specs/2026-05-19-devagent-plugin-design.md` for the design spec and
`docs/plans/` for the incremental build history. The configuration and
multi-project reference is `docs/configuration.md` and `docs/concurrency.md`.
New to devAgent? Start with the onboarding site at
https://mtibbits.github.io/devagent/ (source: `docs-site/`, beginning at
`docs-site/index.html`).

## Install

devAgent is a Claude Code plugin. Add its marketplace, then install the plugin:

```sh
# 1. Add the marketplace (the devagent repo)
claude plugin marketplace add mtibbits/devagent

# 2. Install the plugin
claude plugin install devagent@devagent
```

The install reports two `userConfig` options not yet set (`devdoc_root`,
`default_project`); they only seed the `/devagent:init` interview and can be
left unset.

**Recommended — superpowers.** When the
[`superpowers`](https://github.com/anthropics/claude-plugins-official)
plugin is installed, devAgent's implement and review steps — and draft on
its inline (non-dispatched) path — use its skills. When it is absent, those
steps fall back to compact built-in paths and print a one-line install
nudge; devAgent itself always loads either way, and `/devagent:doctor`
warns when the plugin is missing or disabled (#541: recommended, never
hard-required; plugin dependencies do not auto-install, so these are
separate, optional commands):

```sh
# Not configured on a fresh install (measured on 2.1.260; not version-specific)
claude plugin marketplace add anthropics/claude-plugins-official
claude plugin install superpowers@claude-plugins-official
```

Installs from before #541: run `claude plugin update devagent@devagent`
once — the old manifest declared superpowers as a hard dependency, and a
cached copy of it keeps devAgent disabled until updated.

**Updates.** Releases are tagged semver versions (`.claude-plugin/plugin.json`
carries the `version`), so `claude plugin update devagent@devagent` picks up the
next release without an uninstall + reinstall. Merges to `master` between
releases do not reach an installed plugin; see
[Versioning & releases](#versioning--releases).

**Prerequisites.** The workflow scripts need `bash` ≥ 4.4 (the resolver libs use
namerefs), `python3` ≥ 3.11 (or 3.8–3.10 plus `tomli`), `jq`, and `git`. Where
`run-suite.sh` measures a tree that has an `origin`, it also needs coreutils `timeout`
on PATH and `git` ≥ 2.29, for its bounded freshness check (#660). Cleanup's devDoc
sync needs `timeout` too: without it every close skips the sync (`no-timeout`) and the
devDoc is no longer pushed (#1148); step 21's sync before the WBS reconcile skips
the same way (#1149). `/devagent:ship` refuses to run without `timeout`, on every code
backend, and `/devagent:mergetoall` skips its opt-in `all_prs_auto_push` push with a
warning (#1064). The spike and branch steps refuse without `timeout` when the baseline's
remote is configured, and draft and mergetoall then count their base-branch fetch as
failed (#843). `DEVAGENT_FETCH_TIMEOUT` (seconds per fetch, default 30) bounds the fetches
of all these steps, ship's fork-first check included, and none of them prompts: load the
credential helper or the ssh key first. A healthy fetch that needs longer than the limit
fails on every run until you raise it. On Windows, `/usr/bin` must come before `System32`
on PATH, whose `timeout.exe` is another program. A project with
`analyze = "shellcheck"` also needs `shellcheck` on PATH (step 13 stops without it);
devAgent is tested against `shellcheck` 0.9.0 or newer, and nothing checks the version
at run time — `commands/analyze.md` says where it is recorded. `flake8` is optional there:
without it on PATH, step 13 records that the changed Python was not linted. The backend and auth
scripts additionally call `gh` (GitHub), `glab` or `curl` (GitLab), or `curl` (JIRA),
as appropriate for your backend.
`/devagent:doctor` checks `bash`, `git`, `python3` and `jq` and prints a remedy for
each one it finds missing (or, for `bash` and `python3`, too old) (#986). `jq` is needed by the GitHub, GitLab and
Jira issue backends, the GitHub and GitLab code backends, the `git_guard` hook and a
trust policy's `trackers` key; a project on the disk, local or custom backends with
`git_guard` off runs without it.
On native Windows: Git for Windows. Claude Code's
[setup page](https://code.claude.com/docs/en/setup) lists it as optional, but
devAgent needs the Git Bash it provides. If Claude Code cannot find Git Bash, set
`CLAUDE_CODE_GIT_BASH_PATH` to the path of its `bash.exe` (for example
`C:\Program Files\Git\bin\bash.exe`) in the `env` block of Claude Code's
`settings.json`.

<!-- tests/docs-site.bats: docs-site/install.md copies this paragraph through "counts as Linux." word for word (check_platform_sentence); keep each PLATFORM_CLAIMS token on one line -->
**Supported platforms.** Linux, or Windows with Git Bash.
WSL is for contributors to devAgent itself. macOS is untested.
Running Claude Code inside WSL counts as Linux.
With Git for Windows installed, Claude Code's Bash tool runs in Git Bash, and
devAgent's commands use that tool. Supported means Windows defects get fixed;
the known ones are tracked in the epic
[Support Windows users through Git Bash](https://github.com/mtibbits/devagent/issues/983).
Git Bash's default `noacl` mounts make `chmod` a no-op, so a suite that mentions
file modes at all (devAgent's own, or your project's, even a `chmod +x` on a test
stub) cannot produce suite evidence in Git Bash: run that step in a WSL clone on
a Linux filesystem, not under `/mnt/c` (see
[Running the test suite](#running-the-test-suite)). macOS should work with
Homebrew bash and GNU coreutils, sed and findutils, with their `gnubin`
directories first on PATH (the scripts use, for example, `stat -c`, `sed -i`,
`find -printf` and `readlink -f`).
CI runs the full suite on Linux, and runs the `gitbash`-tagged test files under
Git Bash on Windows.

**Claude Code version.** Developed and verified against Claude Code **2.1.223**;
earlier versions are untested. Workflow-script calls auto-approve: as of 2.1.223,
`${CLAUDE_PLUGIN_ROOT}` substitutes inside `allowed-tools`, and devAgent ships the
probe-verified quoted grant form
`Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)`
that matches the quoted script invocations the command bodies emit (#548 decision doc). Since #584 the same grant sits on every `core-*` skill whose body makes a script call, so an `--auto` chain does not stall on a step-internal call either (the four judgment-only core skills make none and carry no grant).
On older Claude Code (measured at 2.1.211 in #533, where the substitution does not fire;
older versions are untested but assumed the same, and the exact landing version between
2.1.211 and 2.1.223 is unmeasured, so intermediate versions may or may not prompt)
every workflow script call prompts; approve-and-remember there, or upgrade. The model can
occasionally retype a command in a form that misses the literal prefix match (e.g. a
different drive-letter case) — that falls back to a one-off prompt, never to a wider
grant. Never widen to bare `Bash`.

## The 25-step workflow

Every issue gets a `checklist.md` that tracks its progress through these steps.
Run them one at a time with `/devagent:next` (which advances to the next
unmarked step), or invoke any step command directly. Steps are numbered 0–24 in
execution order — 25 numbered steps, 22 of them mandatory; the optional steps
are off by default: `1 research` and `3 spike` opt in per issue via the
`## Workflow flags` block, and `19 mergetoall` opts in per project by
configuring `all_prs_branch`. A normal issue's checklist reads top-to-bottom
with those rows pre-marked `[-]` (skipped):

- **Plan** — `0 pull` · `1 research` _(optional, flagged)_ · `2 draft` · `3 spike` _(optional, flagged)_ · `4 scope` · `5 improve` · `6 prune` · `7 tighten`
- **Build** — `8 branch` · `9 implement` · `10 quality` · `11 document` · `12 commit` · `13 analyze`
- **Verify** — `14 draftmr` · `15 review` · `16 redmr` · `17 preship`
- **Ship** — `18 ship` · `19 mergetoall` _(optional, `all_prs_branch`)_ · `20 mergemr`
- **Learn** — `21 updatewbs` · `22 impact` · `23 lessonslearned` · `24 cleanup`

The phases are the site's, from `docs-site/phases.txt`; a test holds these
bullets to that file.

`20 mergemr` merges the PR only when the project sets `permissions.merge_mr =
true`, and only at the head the last passing `preship` verified; otherwise it
marks its row `[?]` until the PR is merged elsewhere. When it would merge, it
stops if that head does not contain the default branch's current tip, since
its checks ran on an older base: merge the base forward and verify again. It also
waits `[?]` while `mr.md` has an open line under `## Merge gates`, a check only the
operator can make and mark `met` or `waived`. `/devagent:next`
re-checks a `[?]` mergemr row on every run and, while the PR is open, prints a
`WAITING` line and stops; nothing polls, and cleanup waits for the row
(`/devagent:mergemr` lists the escapes).

`/devagent:comments` fetches reviewer feedback, then `/devagent:revise` opens a
new revision pass that re-runs from `draft` — the revision's first pending step
(`revise` refuses until `comments` has run; it does not fetch them itself); `/devagent:where` and `/devagent:catchup` rehydrate an issue's state at
any point.

## Commands

All commands live under the `/devagent:` namespace.

### Project setup
| Command | Purpose |
|---------|---------|
| `init` | Interactive bootstrap of a new project under `~/.claude/devagent/` |
| `doctor` | Validate config, state, paths, and template resolution |
| `auth` | Manage PAT / SSH-key lifecycle for a project's tracker and forge backends |
| `template` | Inspect resolved artifact templates (list / show) |

### Issue navigation & state
| Command | Purpose |
|---------|---------|
| `pull` | Fetch an issue (origin or fork) and scaffold its workflow directory |
| `where` / `catchup` | Show / one-screen-rehydrate the active issue's state |
| `status` | Multi-project dashboard of active issues, STUCK, and parked |
| `launch` | One table of every Claude session on this machine and the `[hosts]` machines, waiting ones first (`--list`; `--watch [SECS]` in a terminal), or start a pinned background session for an issue on the machine that has it, or on a named one, unless the issue's WBS `platform` excludes it (`<project> <issue> [<host>]`) |
| `devdoc-commit` | Commit the devDoc work nobody is editing on this machine, one commit for each item: lists first, then commits the quiet items and says what was held back and why (`--unattended` for a scheduler) |
| `history` / `grep` | Chronological log / search across per-issue artifacts |
| `depends` | Record or list issue dependencies, or check whether an issue's are satisfied (`check <issue>`, read-only) |
| `park` / `resume` / `switch` | Park, reactivate, or swap the active issue in one step; `park --reason "<text>"` logs why |
| `answer` | Record the operator's answer to an operator question and put the held step back in line (`--finish` completes one that stopped part-way); operator-only |
| `questions` | Answer every held operator question of every project in one session, one at a time, oldest first, from the terminal or a phone; run only when the operator asks |
| `use` | Deliberately switch the active project (the one arg-driven pointer writer) |
| `sync` | Async merge detection — fires `on_merge` for issues merged outside this session |
| `stuck` / `unstuck` | Mark the current step stuck (with a reason) / clear it and resume |

### Capture → issue
| Command | Purpose |
|---------|---------|
| `capture` | Draft a pre-issue or epic capture under `<devdoc>/Captures/<slug>/` |
| `redissue` | Run the issue red-team prompt against a capture draft |
| `scaffold` | Bin an epic capture into child issue drafts |
| `file` | File a capture draft as a tracker issue (origin or fork) |
| `crrf` | Autonomous capture → red-team → revise → file for one discussed topic; with `--follow-up <slug>`, red-team → revise → file for one recorded draft, with at most three red-team runs |
| `reap` | Harvest follow-up candidates from completed work into a capture draft |

### WBS & reporting
| Command | Purpose |
|---------|---------|
| `wbs` | Work-breakdown-structure authoring and rendering (`init` / `update` / `order` / `exclude` / `show`) |
| `statusreport` | Generate a per-project status report and advance the report pin |
| `efficiency` | Write, answer and close a per-host review of recently closed issues' per-step figures, recording in devDoc which issues are covered |
| `portfolio` | Write one portfolio JSON document over every configured project's WBS, with a parse report, or list every project's ready leaves with `--ready` (read-only) |
| `milestones` | Print each issue's dated milestones (opened, MRs, steps, parks, closed) and spans from the tracker, linked MRs and checklists (read-only) |
| `actuals` | Build the per-issue actuals document (tokens, time, sessions and dated milestones per issue) that the portfolio reads |
| `curate` | Draft a smaller version of one private pothole layer (merge, shorten, drop) for the operator to approve; operator-only, and it changes no layer |
| `curate-apply` | Apply a checked curation draft, less the proposals struck with `--strike`, and commit the layer; operator-only |

### Checklist primitives
Low-level building blocks the workflow commands use; you rarely call them
directly. `checklist-init`, `checklist-mark`, `checklist-advance`,
`checklist-log`, `checklist-stuck`, `checklist-unstuck`. Four scripts with no
slash command sit beside them: `scripts/checklist-round.sh`, the round counter
of the fix-and-recheck loops (#1297); `scripts/redraft.sh`, improve's
re-draft and its saved copies (#929), which also adopts improve's, review's
and redmr's run reports (#930); `scripts/review-wave.sh`, which says how
review and redmr share one review wave (#669); and `scripts/issue-context.sh`,
which prints one issue's tree, branch, baseline and pending review comments
(#751).

> The 25 numbered step commands above (22 mandatory + the optional `1 research`,
> `3 spike`, and `19 mergetoall` steps), plus `next` / `revise` / `comments`, together with the tables in this
> section, are the full set of 69 slash commands (66 commands + 3 user-invocable
> skills — `next`, `capture`, `ship`; #452).

## The pothole matcher

`/devagent:draft` and `/devagent:improve` check a plan against the pothole register,
the list of lessons from finished issues. A separate agent,
`devagent:pothole-matcher`, reads the whole register and returns the entries that
fit, so the planner and the plan checker carry only those (#1358). Each plan and
each first improve report says so in one line,
`Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>`.
There is nothing to configure.

- **Permission prompts.** In the default permission mode a newer Claude Code than
  the version this README names asks you to approve the commands and the file reads
  that the planner or the checker makes after the matcher has replied. When a refused
  reply makes them start the matcher a second time, it asks about that matcher's page
  reads too, one for each page. Approve them, or use auto mode, which does not ask;
  `claude -p` does not either. When you decline the read of a matched-entries file,
  improve stops, and a draft lists no matches; that read is not tried again.
- **What stays on disk.** The matched entries stay in
  `~/.claude/devagent/state/pothole-pages/` for 24 hours; the next run after that
  removes them. The register's pages and the copies of the issue and the plan go
  when the reply is checked, or the same way when it never is.
- **Cost.** One more agent for each draft and each first improve run, on the model
  of the agent that starts it. With a small register that saves little.
- **When it fails.** The match is tried twice, except after a declined read. Then
  improve stops with the reason, and a draft finishes with no matches listed and
  says so. Where no agent can be
  started, the planner or the checker reads the whole register itself.
- **One hook is always on.** It refuses the planner and the checker every other
  agent and does nothing for any other caller.

## Concurrent sessions

Two sessions on DIFFERENT projects are safe as of #282 — pin each session via
`"env": { "DEVAGENT_ACTIVE_PROJECT": "<project>" }` in that directory's Claude
Code `settings.local.json`; the shared pointer is only written when actually
consulted. Same-project sessions are isolated per issue as of #240/#303 — each
issue's state lives under `[context.<issue>]`, so keys can't launder between
issues; the only residual is the last-writer-wins pick of the shared
`active_issue` scalar, which a per-session `DEVAGENT_ACTIVE_ISSUE` pin avoids.

To switch the active project deliberately (rather than via the per-session env
pin), run `/devagent:use <project>` — the one arg-driven writer of the shared
pointer; hand-editing `_active.toml` is the fallback.
Details: `skills/next/references/concurrency.md`.

## Launchers and unattended sessions

An external launcher that starts a session with no person at the keyboard sets
`DEVAGENT_UNATTENDED` (any non-empty value) in that session's environment, and
only there; scripts ask `devagent_unattended` (`scripts/lib/paths.sh`), never
the variable. devagent never sets it, and it is not a trust boundary.

What a launcher reads is `$(devagent_home)/state/notifications.jsonl`, one JSON
object per line, appended only through `scripts/lib/notify.sh`. devagent never
rewrites, truncates or rotates it, so a byte-offset cursor stays valid. A
launcher that wants to rotate it runs:

```sh
bash scripts/lib/notify.sh --rotate <new-name>
```

which renames it under the appender's lock. The line format, the events, the
exit codes and the reader rules are the launcher contract in spec §7.3.

**Operator questions (#962).** A step that needs the operator calls
`scripts/hold.sh`. With the marker unset it writes an open question record and
the session asks it; with the marker set it holds the issue — a question
STUCK, the step `[?]`, the issue parked, one `hold` line — and
`/devagent:next` then exits `operator-question` (see `commands/pull.md`'s exit
table) until the answer is recorded. Rules for the session:
`skills/next/references/operator-questions.md`. While an issue is held, the
commands that could undo the hold (pull, switch, resume, revise, unstuck,
checklist-unstuck, stuck, checklist-stuck, redraft, `review-wave.sh reopen`)
refuse it with the same exit, sync
leaves its held row `[?]`, reap skips it, and `/devagent:portfolio --ready`
leaves it out (#963). The operator answers with `/devagent:answer <project> <issue> [NN] [<option-id>] [--text-file <path>]`:
it records the reply in the question's `## Answer` block, performs the chosen
option's action, returns the held row (`[P]` for a parked issue), moves the
STUCK into the issue's `questions/` history, appends one `answered` line for
a launcher, and prints `/devagent:resume <project> <issue>` for an operator
who runs no launcher. `--finish` completes an answer that stopped part-way.
Only the operator answers: the model cannot invoke the command, it refuses in
an unattended session, and the session records a reply the operator gave in
it with `--in-session`. `hold.sh` can also tell or ask without stopping the
issue (#965): `--notify-only --reason <text>` is a notice, one line for the
operator, and `--notify-only --step <name>` asks a question the issue does
not wait for, kept as a `questions/` record marked `Blocking: no`; unattended,
each appends one `notify` line for a launcher. With `--capture <slug>` in the
issue's place it asks about a capture draft, or sends a notice about one: the
question is the capture's own `STUCK` (an open record when the session asks
it), the operator answers with
`/devagent:answer <project> --capture <slug> [NN] [<option-id>]`, and
`/devagent:file` does not file the capture until the question is done. An
option tagged `[grant: <scope> +<N>]` grants more rounds to a capped loop when
the operator chooses it — improve's cap question offers `[grant: improve +3]`
(#929), and review's and redmr's offer `[grant: review +3]` and
`[grant: redmr +3]`: both steps fix and re-check their blocking findings
before they ask (#930, `docs/fix-recheck-rounds.md`) — only the answer writes the grant line, `checklist-log` refuses the
step names `grant`, `round`, `redraft` and `wave`, `scripts/checklist-round.sh` is the
only writer of `round` lines, `scripts/redraft.sh` of `redraft` lines, and
`scripts/review-wave.sh` of `wave` lines (#669).

**Answer everything in one session (#1334).** `/devagent:questions` finds the
held questions of every configured project on this machine, issues and
captures, asks them one at a time, oldest first, and records each reply. It
also works from a phone: [Answer held questions from your phone](docs/answer-from-phone.md).

**What waits on the operator (#1244).** `/devagent:where` and
`/devagent:status` list it for the active issue and for each parked one:
`held:` for an issue held on a question (its STUCK path, the reason and the
answer line), `open question:` for a question record not yet answered, and
`unfinished answer:` for an answer that was started and not finished. An
unfinished answer is never asked again: `hold.sh` refuses the step
(`unfinished`), and `/devagent:next` stops with `UNFINISHED ANSWER:` and the
line that finishes it. A step reads the answer it has yet to act on with

```sh
bash scripts/answer-for-step.sh <project> <issue> <step> [--blocking | --notify-only]
bash scripts/answer-for-step.sh <project> --capture <slug> <step>
```

which prints the record's path and the chosen option, or nothing, and writes
nothing; exit 1 means it could not tell (for example, the questions cannot be
listed or the checklist log cannot be read), and exit 2 a wrong call. The
second form reads the answer to a question about a capture draft (#965). A
capture has no checklist to log in, so the step that acted on such an answer
records it, before the capture is filed, with

```sh
bash scripts/answer-for-step.sh <project> --capture <slug> --acted <NN>
```

which appends one `Acted:` line to the question's record, so that the answer
is not returned again. The hand remedies, for a question dropped unanswered or
an answer `--finish` cannot complete, are in
`skills/next/references/operator-questions.md`.

A launcher can also ask whether a session it started is still making progress
(#932):

```sh
bash scripts/watchdog.sh check <project> <issue> --transcript <path> --since <launch time>
```

prints `ok` (exit 0) or one `stalled no-progress …` line (exit 3); exit 1 means
it could not tell, and exit 2 a wrong call. `check` and `heartbeat` kill and
write nothing; `fire` (below) writes the STUCK and the `stuck` line. In an
unattended session whose launcher also sets
`DEVAGENT_WATCHDOG_WRAP`, `next` tells the session to run long commands under
`libexec/long-run.sh`, so that their output counts as progress. Granting that
wrapper a permission rule is the same as allowing every command, which is why
no devagent command or skill grants it, and a launcher sets
`DEVAGENT_WATCHDOG_WRAP` only once it has granted it. The limits are four optional config
keys (`docs/configuration.md`, "Watchdog limits"); the progress sources, the
transcript recipe, the state layout and the permission rule are in spec §7.3,
"The no-progress watchdog".

On Linux, an unattended command run under that wrapper also has what it leaves
behind ended with it: when it exits, when it is told to stop and, had the wrapper
been killed outright, at the session's next wrapped command or at `fire` (#973). A
process that clears its environment, headless Chromium for one, is not reached.
Under Git Bash on Windows the same holds for what the command leaves inside WSL (#974);
its native Windows processes are not ended yet (#975). The rules and the other limits are
in spec §7.3, "Containment (#973)".

devagent never kills a session. When the launcher's own watchdog has killed a stalled
session, the launcher records the kill with (#972)

```sh
bash scripts/watchdog.sh fire <project> <issue> --transcript <path> --reason <text>
```

which marks the killed step `[!]` with a `Kind: watchdog` STUCK (naming the
session, what it was waiting on, the wrapped runs it ended and any leftovers it
did not remove), appends one `stuck` line to the notifications file and prints
that line's detail. Exit 0 means it recorded the kill; 4 that it did but a
process survived the sweep, or the sweep failed; 5 means there was nothing to
write (another STUCK, or no row to mark), 9-11 that the trust or quarantine guard
refused, 1 and 3 that a step failed (each still attempts the line), and 2 a wrong
call. A Windows launcher passes a multi-line reason with `--reason-file`. The
operator clears the STUCK with `/devagent:unstuck`; the launcher never does. The
exit table, the order and the formats are in spec §7.3, "The kill record (#972)".

## Posting to a tracker: the leak gate

devagent writes a tracker comment only through
`scripts/issue/github.sh post-comment`, and replaces an issue's body only
through `scripts/issue/github.sh edit-body`. Each verb writes only after the
leak gate (`scripts/lib/post-gate.sh`) passes inside it. The gate runs four
checks in order and stops at the first that does not pass: `permission` (the
project's `push_mr`, and under a trust policy a hold on anything in scope),
`tracker` (the tracker's owner is the authenticated account, or is listed in
`auto_post_owners`), `names` (no line of the post holds a name from the
operator's private list), and `review` (a red-team record whose
`Reviewed-sha256:` line matches the exact text and whose `### Blocking (N)`
count is 0). A body edit is also compared with the issue: it holds
`body-changed`, and writes nothing, when the body is no longer the one the edit
was made from, and its `names` check reads only the lines the edit adds. Each
check prints `post-gate: <check> pass` or
`post-gate: <check> hold <cause>` on stderr, and a hold exits the registered
`leak-held` code with nothing posted. It fails closed: a check that cannot
run holds.

Two keys, read only from the top level of `~/.claude/devagent/config.toml`
and never from a `[project.<name>]` block, configure it:

```toml
auto_post_owners = ["github:<login>"]   # above the first table; also gitlab:<namespace>, jira:<KEY>

[paths]
denylist_path = "~/.config/denylist.txt"   # the default
```

The private list holds one name per line (`#` comments; a
`# public: <name> <name>` line lists names that may appear). The gate records
the list's path the first time it reads it, and holds if the path later
changes until the operator re-records it with
`post-gate.sh record-denylist`. No entry of the list is ever printed, logged
or put in a command line. `post-gate.sh hash <file>` prints the value a review
record must carry. The full contract (the grammar, every cause token, the
exits and the accepted residuals) is spec §9.1, "Leak gate".

The workflow's steps comment on a tracker, and edit the body of a GitHub issue,
without asking you first (#1331, #1374). Each text is written to a file,
reviewed by a fresh subagent and sent with `scripts/post.sh`, which runs the
gate. An edit is written only over the body it was made from: when someone
changed the issue in the meantime, it is held. A change of acceptance criteria or
scope is still your decision, and a step asks you before it makes one. When the
gate refuses a text, nothing is posted and you get one question about it, with
the choices that fit the cause, such as `release`, `recompose` or `drop`. The step then runs
`post.sh <project> <issue> --resume`, which acts on your answer once. When a send
was cut short the question says that the comment or the edit may already be on
the tracker, and only your `resend` sends it again.

### Filing a capture

`/devagent:file` and `/devagent:crrf` run the last three checks on a capture's
draft before they create the issue (#968). A cause left standing refuses the
filing with the `leak-held` code: nothing is created, and each cause prints its
remedy. Every run that reaches the gate appends its verdicts to `Captures/<slug>/gate.log`, and at a
closed `push_mr` gate the printed plan lists the causes.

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

Before those checks, `/devagent:file` reads the draft's `## Dependencies` block and refuses one
that still holds the template's placeholder or is malformed; a draft with no block is filed with a
warning (#1105).

On GitHub and disk, each `Blocked by:` entry in the repo you file to becomes a native blocked-by link
of the new issue (#1390). The others are filed as text, `Blocked by (not linked):`, and your
`draft.md` is not changed. On GitHub the account needs `TRIAGE` or above; with less, and on any host
with a trust policy, every entry stays as text. A link that fails leaves the issue filed, and until it
is written the dependency is recorded only in the capture's `filed.toml`: write what is left with
`/devagent:file --links-only <slug>`.

## Trust policy

On a shared queue, a trust policy (`policy.toml`, #711) names the trusted
repo scopes, the accounts the worker runs as, and the accounts that may
approve, report or review. It lives at a fixed location outside anything the
agent writes — `/etc/devagent/trust/` or `/c/ProgramData/devagent/trust/`
(system, wins) or `$HOME/.config/devagent/trust/` (user, the baseline). In
scope, every entry point checks the worker's identity before it fetches or
writes, and the policy alone decides the permission gates. Every policy
names its `approval`: the label or status, by the tracker's own id, that a
trusted approver applies to approve an issue for work (#716). Pull then
checks each issue's provenance against the tracker's history, and
quarantines one that no trusted approver approved as it now reads
(`commands/pull.md`). Every policy also names its `screen_model` (or
`"off"`): after those deterministic checks pass, pull screens the ticket with
one isolated, tool-less `claude -p` call on that model, which can only add a
quarantine (#717). Last, pull puts the policy's `claim` label on the issue and
goes on only when the tracker's history shows this worker as the first to hold
it, so two workers never work one issue (#719). The deterministic checks stay the protection that holds: a
screener the ticket persuades can still answer PASS. A refusal exits 8
(held by another worker), 9 (fix the host) or 10 (retry later). With no policy nothing changes.
`/devagent:doctor` reports the policy, its digest and which hardenings are met.
Spec §3.8 (policy) and §8.2 (gates under trust, the provenance decision).

## Auth subsystem

The auth subsystem manages personal access tokens (PATs) and SSH
keypairs for each project's tracker and forge backends.

### Storage

- `~/.claude/devagent/secrets/<project>.<backend>.pat` (mode 600)
- `~/.claude/devagent/secrets/<project>.ssh` (symlink to `~/.ssh/<key>`)
- Containing directory mode 700

v1 ships file-based storage only. A future `--keyring` mode will swap
in libsecret (Linux), Keychain (macOS), or wincred (Windows) without
changing the caller contract; see `scripts/lib/secrets.sh` for the
abstraction seam.

### Slash command

`/devagent:auth <verb> [project] [backend] [args...]` dispatches to
`scripts/auth/<backend>.sh`. See `commands/auth.md`.

### Verb contract

Every backend script supports:

| Verb     | Purpose                                                          |
|----------|------------------------------------------------------------------|
| create   | Interactive: open browser to PAT page, paste, validate, store    |
| store    | Non-interactive ingest: read token from a file                   |
| rotate   | Atomic: create new, swap into place, destroy old                 |
| destroy  | `shred -u` then `unlink`                                         |
| status   | Print presence, file mode/size/mtime, scopes when known (never the token) |
| exec     | Set the env var (`GH_TOKEN` / `GITLAB_TOKEN` / `JIRA_TOKEN`)     |
|          | and exec the trailing command. Token never on argv.              |

For SSH (`scripts/auth/ssh.sh`), `store` and `exec` are not exposed
(SSH keys are presented to children via `ssh-agent` or `~/.ssh/config`,
not env vars), but `create`, `destroy`, `rotate`, and `status` work
identically.

### Implementing a custom auth backend

`scripts/auth/custom.sh` ships as a stub that exits 64 for every verb
except `status`. To implement a custom backend, copy that file and
fill in each verb following the contract above. The verb dispatch and
argument parsing are provided by `scripts/lib/auth_common.sh`; the
storage layer is `scripts/lib/secrets.sh`. Both are stable v1 APIs.

### Doctor integration

`/devagent:doctor` calls `scripts/lib/doctor_auth.sh check <project>
<backend>...` and reports OK / WARN / SKIP / MISSING / ERROR per backend
plus the secrets-dir mode. The script never prints the token value
and always exits 0; doctor aggregates statuses across hooks.

### Security tests

`tests/auth_security.bats` pins these invariants:

- token file mode is exactly 600
- secrets directory mode is exactly 700 (auto-repaired on every write)
- `exec` never puts the token on argv (verified via `ps -wwo args=`)
- `destroy` leaves no on-disk traces of the token

Do not write code that bypasses `scripts/lib/secrets.sh` for read or
write; direct file I/O against the secrets directory is a contract
violation and will break the future `--keyring` migration.

## Custom backends

devAgent supports four issue backends out of the box: `github`,
`gitlab`, `jira`, and a `custom` stub. The `custom` backend is a
starting point for implementing a tracker that devAgent does not ship
(in-house Jira-likes, Redmine, Bugzilla, ServiceNow, etc.).

To add a new backend:

1. Copy `scripts/issue/custom.sh` to `scripts/issue/<yourname>.sh` and
   replace each `bc_die_not_implemented` call with a real
   implementation. Same for `scripts/code/custom.sh` if you also host
   code.
2. Set `backend = "<yourname>"` under `[project.<project>.issue_source]`
   (and optionally `[project.<project>.code_source]`) in
   `~/.claude/devagent/config.toml`.
3. Confirm contract compliance by running the contract suite against
   your backend. The harness is parametrized in
   `tests/backend-<name>.bats`. Write a `tests/backend-<yourname>.bats`
   modeled on `tests/backend-gitlab.bats` plus fixtures under
   `tests/fixtures/<yourname>/`. Then:

   ```
   LC_ALL=C.UTF-8 bats tests/backend-<yourname>.bats
   ```

   (The locale pin matters for any direct `bats` invocation — see
   [Running the test suite](#running-the-test-suite).)

   All tests must pass before the dispatcher (`pull.sh`, `ship.sh`,
   etc.) will work reliably with your backend.

### Contract summary

Every issue backend MUST implement `fetch`, `create`, `transition`, `state`
and `comment-list`, and MAY implement `state-list`, `issue-list`,
`state-exists`, `state-class`, `events`, `comment-records`, `whoami` and `issue-fields`,
filing's `link-blocked-by` and `viewer-permission`, and the leak gate's `repo-owner`, `post-comment`, `issue-body` and `edit-body` (spec §9.1):

| Verb           | Args                                            | Output / exit       |
|----------------|-------------------------------------------------|---------------------|
| `fetch`        | `<repo> <num>`                                  | markdown to stdout  |
| `create`       | `<repo> <title> <body-file> [--label X]…`       | new num to stdout   |
| `transition`   | `<repo> <num> <semantic-stage> [--project <name>]` | exit 0 landed, already there or no mapping; non-zero = did not land (the callers always append `--project`; a custom backend must accept it and may ignore it) |
| `state`        | `<repo> <num>`                                  | backend state       |
| `comment-list` | `<repo> <num>`                                  | markdown to stdout  |
| `state-list`   | `<repo>`                                        | `<id>\t<class>` lines (optional; read by `wbs update`; absent = exit 78, or 2 for an unknown verb) |
| `issue-list`   | `<repo>`                                        | one JSON record per issue (optional; read by `wbs init --from-tracker` and `--merge`; absent = exit 78, or 2) |
| `state-exists` | `<repo> <state-name>`                           | exit 0 present, 4 absent, else undetermined (optional; read by `doctor`, and by `pull` under a trust policy, which refuses with exit 9 without it; absent = exit 78, or 2) |
| `state-class`  | `<repo> <num>`                                  | one `<class>\t<reason>` line (optional; read by `mergemr`, `ship` and `depends check` for a dependency; absent = exit 78, or 2) |
| `events`       | `<repo> <num>`, or `--kinds <repo>`             | one six-field record per change, or one `<kind>\t<coverage>` line per kind (optional; read under a trust policy by the quarantine guard and `pull`, which exit 10 when no record is a `created` one; absent = exit 78, or 2; spec §9.3.1) |
| `comment-records` | `<repo> <num>`                               | one six-field record per comment (optional; read by `pull` under a trust policy; absent = exit 78, or 2) |
| `whoami`       | `<repo>`                                        | the credential's account id on the repo's host (optional; read by every trust entry point under a trust policy, and by the leak gate with trust off; absent = exit 78, or 2) |
| `issue-fields` | `<repo> <num>`                                  | one JSON object: the raw title and body, and the header's state, author, labels, URL and created date (optional; read by `pull` under a trust policy in place of `fetch`; 1 = a failed read; absent = exit 78, or 2) |
| `link-blocked-by` | `<repo> <num> <blocker>`                     | exit 0 once `<blocker>` blocks `<num>`, 3 permission denied, 2 or 78 unsupported, else failed (optional; GitHub and disk; called by `/devagent:file`, which never asks a custom backend) |
| `viewer-permission` | `<repo>`                                   | the account's permission in GitHub's words, such as `WRITE` (optional; GitHub only; read by `/devagent:file` before it links; absent = exit 2) |
| `repo-owner`   | `<repo>`                                        | `<owner-id>\t<owner-login>` from one repository call (optional; read by the leak gate's tracker check; GitHub only; absent = exit 78, or 2) |
| `post-comment` | `<repo> <num> --project <name> (--issue <issue-dir-name> \| --capture <slug>) --file <post> --review <record>` | the new comment's URL, after the leak gate passes inside the verb (optional; GitHub only; a hold exits the `leak-held` code; the other backends answer 2) |
| `issue-body`   | `<repo> <num>`                                  | the issue's body, byte for byte, the base of a body edit (optional; GitHub only; exit 9 under a trust policy in scope; the other backends answer 2) |
| `edit-body`    | `<repo> <num> --project <name> --issue <issue-dir-name> --file <body> --base <base> --review <record>` | the issue's URL, once its body is the new text: the leak gate passes inside the verb, and the body is still `<base>` (optional; GitHub only; a hold exits the `leak-held` code; the other backends answer 2) |

Every code backend MUST implement `push-branch`, `create-mr`, `mr-state`,
`mr-comments` and `merge-mr`, and MAY implement `issue-mrs`, `mr-checks`,
`mr-view` and `mr-behind` (spec §9.2):

| Verb          | Args                                                          | Output / exit          |
|---------------|---------------------------------------------------------------|------------------------|
| `push-branch` | `<remote> <branch>`                                           | exit 0                 |
| `create-mr`   | `<repo> <title> <body-file> <head> <base> [--draft]`          | MR URL to stdout       |
| `mr-state`    | `<mr-url>`                                                    | `open|merged|closed|draft` |
| `mr-comments` | `<mr-url>`                                                    | markdown to stdout     |
| `merge-mr`    | `<mr-url> [--method squash|merge|rebase] [--match-head-commit <sha>] [--subject <s>] [--body <b>]`, or `<mr-url> --disable-auto` | exit 0 |
| `issue-mrs`   | `<repo> <id>...`                                              | `issue`/`mr` lines per id (optional; read by `wbs update`, `milestones`, `mergemr`, `ship` and `depends check`; absent = exit 78, or 2 for an unknown verb) |
| `mr-checks`   | `<mr-url>`                                                    | `state`, `head` and one line per CI check, a `pass` line ending in its conclusion (optional; read by `next` and `mergetoall`, #782; conclusion #1097) |
| `mr-view`     | `<mr-url>`                                                    | the `mr-checks` lines plus the merge facts (optional; read by `mergemr`, #885) |
| `mr-behind`   | `<mr-url> <base-branch> <head-sha>`                           | `behind`, how many base commits the head lacks, and the base's tip (optional; GitHub only; read by `mergemr`, #1077) |

Exit-code conventions across all backends:

| Code | Meaning                                          |
|------|--------------------------------------------------|
| 0    | success                                          |
| 1    | generic failure                                  |
| 2    | usage error (bad/missing args, unknown verb) — and only that: a `transition` with no stage mapping exits 0 with a warning |
| 3    | auth failure (HTTP 401/403); the github issue backend goes through `gh`, which reports 401/403 as its own exit 1, so it answers 1 |
| 4    | not found (HTTP 404); for `transition`, the mapped label or status is not on the tracker (devagent never creates it) |
| 5    | malformed, truncated or non-ending response (a 2xx page that is not the expected JSON, a list cut at a backend's limit, or a paging walk that does not end) |
| 78   | not implemented (EX_CONFIG; reserved for stubs)  |

The markdown shapes produced by `fetch`, `comment-list` and `mr-comments`
are fixed across backends (spec §9.3) — downstream code is backend-agnostic.
`mr-comments` entries may add an optional ` · review: <STATE>` or
` · <path>:<line>` suffix; the github backend includes review summaries and
inline code comments this way.

## Running the test suite

This section is contributor setup for devAgent's own test suite. One of its
requirements also applies to your project's suite: a suite that references file
modes needs a filesystem where `chmod` works, because `scripts/run-suite.sh` is
the evidence runner the workflow uses for every project.

The canonical runner is `scripts/run-suite.sh`, which runs bats and pytest with
the hermetic environment baked in and writes the provenance artifact
`<issue-dir>/analysis/<date>-suite-count.txt` that `preship-evidence.sh` reads. It also
appends one line per run it starts to `<issue-dir>/analysis/suite-runs.log`: start time,
head, counts, outcome (`green`, `red` or `aborted`) and wall seconds (#1265):

```sh
bash "$CLAUDE_PLUGIN_ROOT/scripts/run-suite.sh" <project> <Issue-N>
```

A run whose bats suite has a failing test, or that dies after bats starts, keeps
bats' raw output as `<issue-dir>/analysis/<date>-suite.tap`, cut to its first 5 MB,
and a red run names the first ten failing tests on stderr. A run in which no bats
test fails removes the file, and the name is reserved for run-suite (#857). The file
is raw output and can hold a value a test prints: do not paste it, or the lines a
bats die quotes from it, into `mr.md`.

`$CLAUDE_PLUGIN_ROOT` is set inside a Claude Code session; in a plain shell use
the path to your clone. The runner needs `<project>` configured in devAgent and
the issue whose directory receives the artifact: pass it as `<Issue-N>`, or pin
`DEVAGENT_ACTIVE_ISSUE` for the session (the argument wins when both are set).
With neither it refuses with `ISSUE UNSTATED` and writes nothing, rather than take
the issue from shared state another session can move (#659). It also refuses,
writing nothing, a checkout that is not on a branch (`DETACHED HEAD`). It refuses a
checkout that does not contain its origin's tip of that branch, asked under a
per-call bound of `DEVAGENT_FETCH_TIMEOUT` seconds (see [Prerequisites](#install)) (`BEHIND ORIGIN`). The
artifact records the `branch:` it measured and what `origin` said (`upstream:`)
(#660). It also records where it ran, in a `platform:` line: the OS (`uname -s`), the
kernel release (`uname -r`), the measured tree's filesystem type, and whether the
`chmod` probe found `chmod` to be a no-op there (#654). With only a
clone, run `LC_ALL=C.UTF-8 bats tests/` and `python3 -m pytest tests/` directly
— see `CONTRIBUTING.md`.

The suite has three environmental requirements. `run-suite.sh` enforces the first two
by refusing to write an artifact at all, rather than producing one it cannot stand
behind — the first only for a suite that references file modes, as this repo's does
(#600, below). The third it RECORDS, and `preship-evidence.sh` refuses on the recorded value.
A minimal container running these tests must provide all three. A fourth fact is
recorded but not required: the platform the suite ran on (`platform:`, #654), which
`preship-evidence.sh` refuses on when the checking config declares
`evidence_platforms`, or, declared or not, when the run did not exercise file modes
and the MR leaves the line out (#697; both below).

**A POSIX filesystem where `chmod` actually changes the mode.**
`tests/auth_security.bats` and its siblings pin 0700/0600 modes on the secrets
store; on a mount where `chmod` is a no-op those tests can never pass, and the
run tells you nothing about your branch. `run-suite.sh` probes this
behaviourally. Where `chmod` is a no-op it then scans the suite source — `tests/`
recursively, plus a root `conftest.py` — for file-mode tokens (`chmod`, `umask`,
`st_mode`, `os.access`, `stat -c`, `ls -l`, `PermissionError`, `0o600`-style literals
and similar). A hit refuses and names the first one; this repo's own suite always
hits, so everything below about WSL applies to it unchanged. For another project's
suite with no hit, `run-suite.sh` proceeds and records
`file_modes: no-op; no test file references a file mode (scanned: tests/ + root conftest.py)`
in the artifact, so a reader can tell that run from a `file_modes: posix` one. (`posix`
means the probe found `chmod` effective; the probe fails open on a directory it cannot
probe at all, so read it as "no no-op detected".) The scan is a proxy (#600): it cannot
see a mode dependency that lives only in the code under test or in test-support code
loaded from outside the scanned paths, and a suite that merely
`chmod +x`es a stub counts as a reference — over-refusing is the safe direction. A scan
that cannot run refuses. On native Windows a `.venv/Scripts/` interpreter still needs
`DEVAGENT_PYTEST_PYTHON` (the pytest requirement below).

On Windows that means **a WSL clone on a native Linux filesystem (ext4) — not a
checkout under `/mnt/c`, and not native Git Bash**, whose default `/etc/fstab`
mounts are `noacl`. Give the WSL clone its own `~/.claude/devagent/config.toml`
with a WSL `source_dir`; the devdoc tree can stay shared via `/mnt/c`. Git Bash
is the supported Windows environment for users, and is fine for individual
scripts (a preship check there attests the WSL tree, below), but not for the
full suite; the `gitbash`-tagged files run on Windows CI. That `noacl` limit is a property of the mount, not a defect to repair. Run the suite in the WSL clone on the
issue's branch, never a detached SHA: `git fetch origin && git checkout <branch>`
the first time, and `git merge --ff-only origin/<branch>` after that.

A preship run from the Windows checkout cannot see the WSL tree that the
suite-count artifact's `tree:` line names, so `preship-evidence.sh` fails
`TREE UNATTESTED` until that tree is checked in WSL
(`git -C <tree> rev-parse HEAD` and `git -C <tree> status --porcelain`) and
the check re-runs with `--attest-tree 'head=<sha> dirty=no path=<tree>'`. The
preship verifier does both itself (#655). Likewise, such a cross-environment
artifact whose `upstream:` is `(unreachable)` or `(unpushed)` fails
`UPSTREAM UNATTESTED` until
`git -C <tree> ls-remote origin refs/heads/<branch>` is run there. The check then
re-runs with `--attest-upstream 'head=<sha> upstream=<sha>|(unpushed)'`, and the
verifier does that too. In a single tree, `(unreachable)` needs the same step.
`(unpushed)`, the normal state before ship pushes the branch, passes as
`[upstream=unpushed]` (#660). With origin persistently unreachable, preship cannot
pass, and neither can ship, which pushes to it.

Before it dispatches the verifier, `/devagent:preship` runs a main-session preflight
(#1122). `preship-evidence.sh --attestable-exit` exits 4 when the only failures are the
attestations above, which the verifier supplies, so the step continues; any other
failure stops it `[!]` before dispatch. `scripts/claims-check.sh` then reports `mr.md`
claims that differ from the branch (test counts, suite totals, commit and file counts,
cited commits), and the session corrects or logs each. Each pytest collection it runs is
bounded by `DEVAGENT_COLLECT_TIMEOUT` seconds (default 30).

**Declaring which platforms count (optional, #654).** `preship-evidence.sh` echoes
the artifact's `platform:` line at the end of its PASS line as `[platform=…]`:
`os=Linux … fs=ext4 modes=posix` from the WSL clone; `fs=9p` from a `/mnt/c`
checkout; `fs=ntfs` under Git Bash. A kernel release cannot tell the WSL clone from
a `/mnt/c` checkout, but the filesystem type can. To make evidence from anywhere
else fail instead of passing, the operator who RUNS preship declares the accepted
platforms in THEIR `config.toml`. In the sanctioned flow that is the Windows-side
config, not the WSL clone's:

<!-- tests/suite-platform.bats runs the evidence_platforms line below as written -->
```toml
[project.devagent]
evidence_platforms = ["os=Linux fs=ext4 modes=posix"]
```

An entry matches when each of its `key=value` pairs appears in the artifact's
`platform:` line. The keys are `os`, `kernel`, `fs` and `modes`. The example pins
`modes=posix` as well: an entry ignores the keys it does not name, so
`os=Linux fs=ext4` alone would still accept an ext4 clone whose TMPDIR sits on a
mount where `chmod` is a no-op (its artifact says `modes=no-op`). `modes=posix`
means the chmod probe found no no-op. The probe fails open where `chmod` errors or
it cannot write, so `posix` is not proof that modes work.

The MR body carries the platform too. `/devagent:draftmr` copies the artifact's
`platform:` line into `mr.md`'s `## Evidence` block, and preship compares the two
byte for byte, declared or not. A mismatch fails and names the exact line, and so
does an Evidence `platform:` line with no artifact line behind it, or a second
`platform:` line. The stamper below replaces the template's placeholder, and refuses
an artifact that has no `platform:` line: left as it is, the placeholder fails
preship even when nothing is declared.

**Writing the Evidence block (#894).** The `suite:`, `files:` and `platform:` lines
are written by a script, never by hand:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/evidence-stamp.sh" <project> <Issue-N>
```

`suite:` is rebuilt from the newest suite-count artifact, `files:` is the
`git diff --name-only <baseline_sha>..HEAD` count, and `platform:` is the artifact's
own line. The stamper and preship build these lines from the same functions
(`scripts/lib/evidence.sh`), so they cannot disagree. The `suite:` line ends in the
full 40-character head SHA (the placeholders say `<full head sha>`): preship compares
it byte for byte, and a short SHA, the `git log --oneline` form, fails. The stamper
refuses, leaving `mr.md` unchanged, when there is no artifact, when the artifact's
`head:` is not HEAD (a commit came after the suite ran), when it records
`dirty: yes`, when its `tree:` is another local checkout, when it has no well-formed
`platform:` line, or when it records `pytest: (error)`. Each refusal prints the
remedy: re-run `run-suite.sh` in the tree being shipped, then the stamper. An
artifact produced in the WSL clone and stamped from Windows needs
`--attest-tree 'head=<full sha> dirty=no path=<tree>'`, exactly as preship does.
draftmr runs the stamper. Under the default `suite_schedule = "every-commit"`, review
and redmr re-run `run-suite.sh` and then the stamper after any commit they make, so the
block always names HEAD. A project that sets `suite_schedule = "final-head"` (#1265)
defers that to one final run at redmr, before preship; `docs/affected-tests.md` says
which tests each fix runs meanwhile. Only those three
lines change, and each keeps its own line ending. A CRLF block keeps its CRs, but it
passes preship on GNU userlands only once #849 lands.

The Evidence block also carries the analyzer stamps (#677). `/devagent:draftmr` copies
every counted `analyzer:` line of the newest step-13 artifacts (the newest
`analysis/<date>-<shellcheck|static|asan|ubsan|tsan>.txt` per name) into the block
whole, after `platform:`. Counted means each column-0 `analyzer:` line above `scope:` in a
shellcheck artifact, each one in a static artifact, and only line 2 of a sanitizer
artifact, if it starts `analyzer:`.
Preship fails an Evidence `analyzer:` line that no counted line backs, and one that
stands twice. It warns, naming the line, about a counted line the block leaves out, and
that warning never changes the exit status. The `platform:` line describes the suite run
only; the analyzer's environment is not recorded. The warning reaches only the operator
(preship.md is private), so an MR reader cannot tell an omitted stamp from no stamped
artifact.

A shellcheck artifact's header also names the commit, tree and branch it measured
(#689). Preship fails one taken on another branch or on a detached HEAD, whether or not
the MR has an Evidence block, and only warns when its commit is no longer HEAD.

Preship also fails, with or without an Evidence block, when the newest shellcheck
artifact is not a completed scan, because the scan failed or was cut short (#692). An
older clean artifact does not stand in for it. Re-run `/devagent:analyze`; a failed run
puts step 13 back to `[ ]`. When the project's `analyze` family is `none` or `cmake`, such
an artifact is only a leftover, and preship sets it aside with a warning.

With an `evidence_platforms` declaration, the platform check fails:
- an artifact from an undeclared platform (`PLATFORM UNATTESTED`);
- an artifact with no `platform:` line;
- an `mr.md` whose Evidence block lacks the artifact's `platform:` line, even when
  the platform was acknowledged, and an `mr.md` with no Evidence block at all once a
  suite-count artifact exists (with no artifact, the platform check leaves the #149
  warning as it is).

A malformed declaration stops the check before anything is decided. The
`PLATFORM UNATTESTED` failure prints three remedies:
- re-run the suite on a declared platform;
- add the platform to the declaration;
- acknowledge this one artifact with the `--attest-platform '…'` it prints.

The third is the operator's decision, never the preship verifier's, and the PASS
line records it. Without a declaration no platform is refused: it is only echoed,
and an Evidence block without a `platform:` line passes, with one exception
(#697): a run whose `file_modes:` line starts `no-op` or `(unknown)` makes the
`platform:` line mandatory, and an `mr.md` with no Evidence block then fails. The
line is a claim the artifact makes: a hand-written artifact can carry any
well-formed `platform:` line.

**A UTF-8 locale.** Many `@test` names in this repo carry non-ASCII characters
(em dash, `§`, `⇒`). bats encodes each name into a shell function name in a
child process, walking it one unit at a time; without a UTF-8 locale it walks
BYTES instead of characters.

What happens next is platform-dependent, and it is why the locale is pinned
rather than left to the invoking shell:

- On **Git Bash / MSYS**, a leading byte such as `0xe2` is classified as
  `[[:alnum:]]` in the C locale, so it is copied into the function name RAW.
  The resulting name is never defined, and bats prints `unknown test name` and
  **skips** the test while still counting it in the `1..N` plan — the run looks
  complete and is quietly thinner.
- On **glibc** (Linux, WSL, CI) the same byte is not `[[:alnum:]]`, so it is
  hex-escaped consistently on both sides and the test still registers. The
  silent skip does not occur there.

`run-suite.sh` and CI both pin a UTF-8 locale, so neither depends on that
difference. If you invoke `bats` directly, pin it yourself:

```sh
LC_ALL=C.UTF-8 bats tests/some-file.bats
```

`tests/locale-registration.bats` fails loudly if the bats process running it
has no UTF-8 locale, so a bare `bats tests/` reports the condition rather than
hiding it — and it asserts both platform branches above, so it is not vacuous
on either.

CI (`.github/workflows/test.yml`) runs the bats files as fourteen shards, placed
by cost from `scripts/ci/suite-weights.txt` and gated by the one `bats shards`
check (a new file needs no row: it weighs 15 s), each with
`bats --timing --jobs 2 --no-parallelize-within-files`: files in a shard run
concurrently, tests within a file serially (`tests/README.md`, "Suite timing",
says how to read the per-test times it logs). A test may therefore not depend on
another file's side effects, on the order files run in, or on a fixed path
outside its own `$DEVAGENT_TMP`; `run-suite.sh` is serial unless the project
opts in to `suite_jobs > 1` ("Parallel bats" below), so a test that passes under
a serial `run-suite.sh` and fails in CI is usually sharing state across files.

**A pytest-capable interpreter for a tree that has `tests/test_*.py`.**
`run-suite.sh` prefers `<tree>/.venv/bin/python` when it exists and falls back to
ambient `python3` — a Python project conventionally carries its interpreter inside the
tree, and measuring with the system one recorded `0 passed` for a 51-test suite. If
neither can RUN pytest, the artifact records `pytest: (error)` rather than a zero count,
and `preship-evidence.sh` refuses it — including when the `## Evidence` block is absent,
so the refusal cannot be sidestepped by deleting it. An unmeasured suite must not ship
as a green (#466).

A suite that RAN and had nothing to count is a different thing and stays shippable: all
tests skipped, or nothing collected, records a truthful `pytest: 0 passed, 0 failed`.
`(error)` means *not measured*, never *ran and found nothing*: pytest could not run, or it
printed no summary line that names a test outcome, as with `--co`, `-p no:terminal` or
pytest-sugar's `--force-sugar` in the project's `addopts` (#709). For the second case, set
`PYTEST_ADDOPTS = "-o addopts="` in `[project.<name>.suite_env]`: it drops the project's
`addopts` for the evidence run. It drops all of them, so restate after it any flag that
selects tests (`-m`, `--ignore`).
Only the `.venv/` spelling is searched, so for any other layout — `venv/`,
`.venv/Scripts/`, conda, uv, pyenv, or a linked worktree, where an untracked virtualenv
never travels — point `DEVAGENT_PYTEST_PYTHON` at the interpreter instead:

```sh
DEVAGENT_PYTEST_PYTHON=/path/to/python bash scripts/run-suite.sh <project> <Issue-N>
```

That names a working interpreter; it does not silence the `(error)` verdict, so the
fail-closed property is unweakened. `born-red.sh` resolves the interpreter the same way
(both go through `scripts/lib/python-interp.sh`) and refuses when it cannot run pytest
at all — an unmeasurable baseline is not a red one.

**pandoc, for one file (optional).** `tests/build-docs-site.bats` renders
`docs-site/` and needs `pandoc` 3.x. Where pandoc is absent locally its
rendering tests skip with a reason (the input-refusal tests still run). pandoc
is a contributor tool for this one file; the plugin itself never calls it. In
CI the file runs un-skipped: the `test suite` workflow installs pandoc and runs
it, and `.github/workflows/publish-docs-site.yml` installs pandoc, runs the
file, and additionally fails if anything in it skips;
`docs/pages-deployment.md` has the local build command.

**The release tags, for one test (required).** `tests/docs-site.bats` checks
that every item on the What's new page links a release tag that exists, by
reading `git tag` in the checkout. A clone without the `devagent--v*` tags, or
with tags older than the newest release (a `--depth 1` clone, or one fetched
per branch), fails that test with `git tag is empty` or `not in git tag`; fetch
them from devagent's repository first (`git fetch --tags`, or
`git fetch --tags upstream` in a fork, whose own tags lag). `run-suite.sh`
neither enforces nor records this. CI checks out with `fetch-depth: 0`, which a
test in the same file pins.

**Parallel bats (optional).** `suite_jobs = N` in `[project.<name>]` runs bats test
FILES N at a time (`bats --jobs N --no-parallelize-within-files`; the tests inside a
file still run in order), which cut this repo's bats leg from ~9 minutes to well under
half of that at four jobs. It needs GNU parallel on PATH (the `parallel` package —
Debian's moreutils `parallel` is a different program); with `suite_jobs > 1` and no
GNU parallel, `run-suite.sh` dies loud naming the remedy rather than letting bats
report a truncated run — so a second clone of a project that has opted in (a WSL
clone with its own `config.toml`, say) needs the package too, or `suite_jobs = 1` in
that clone's config. `DEVAGENT_SUITE_JOBS=1` forces one serial run (the A/B seam; it
is never inherited by the suite itself), and the artifact's `bats_jobs:` line records
the effective value. `N` runs from 1 to 9223372036854775807 (2^63-1): the bound keeps
`bats_jobs:` true and is not a resource limit. `DEVAGENT_SUITE_JOBS` set but empty is
refused: unset it to use the config, or give an integer. A `suite_jobs` that is a
table, an empty string or not a single value is refused too (#873). Opt a project in
only after auditing its suite at file granularity (shared HOME, `/tmp`, ports, git
state — `tests/README.md` "Parallel execution" has the rules for this repo); a test
that fails only under `suite_jobs > 1` is a hermeticity defect in that test, never a
reason to go back to serial. Invoking bats directly:

```sh
LC_ALL=C.UTF-8 bats --jobs 4 --no-parallelize-within-files tests/
```

**One full suite per machine (optional, #1278).** Two suites at once can use up a
laptop's memory, and then neither finishes. The suite slot lets one heavy run hold the
machine at a time: set `[defaults] suite_slot_dir` and `[project.<name>] suite_slot =
true` (`docs/configuration.md`, "Suite slot", has the keys, `suite_slot_wait_secs` and
the refusals). `run-suite.sh` then takes the slot for an opted-in project after its local
refusals, and a run that finds it held waits, then runs. On release it prints
`run-suite.sh: suite slot: waited <w>s, held <h>s` and appends a `held` line to
`<suite_slot_dir>/slot.log`. A machine with two environments shares one slot by naming
the same Windows folder in both configs: the laptop's Git Bash config sets
`suite_slot_dir = "C:/Users/you/suite-slot"`, the WSL clone's config sets
`suite_slot_dir = "/mnt/c/Users/you/suite-slot"`, and each sets `suite_slot = true`
under `[project.devagent]`. A run that is not `run-suite.sh`, such as one bats file or
the Git Bash tagged set, takes the slot through `scripts/suite-slot.sh run [--project
<p>] [--] <command> [<arg>…]`, which returns the command's exit code (64 on a usage
error, 75 when the wait gave up with SUITE SLOT BUSY, 78 when it refuses an unknown
project, a bad config value or a symbolic link).
For a project that is not opted in, or with no `suite_slot_dir`, it runs the command
without the slot and prints one `suite slot: off (<reason>)` note:

```sh
LC_ALL=C.UTF-8 bash scripts/suite-slot.sh run --project devagent -- bats tests/<file>.bats
LC_ALL=C.UTF-8 bash scripts/suite-slot.sh run --project devagent -- scripts/ci/gitbash-tagged.sh run <outdir> <file>…
```

The holder exports `DEVAGENT_SUITE_SLOT_TOKEN`, and a `run-suite.sh` or wrapper started
inside it with that token neither waits nor releases: the slot is taken once. So lanes
that share one clone can hold the slot across the checkout and the suite, and no other
lane moves the branch under the run:

```sh
bash scripts/suite-slot.sh run --project devagent -- bash -c 'git checkout <branch> && scripts/run-suite.sh devagent <Issue-N>'
```

The slot's timing seams (`DEVAGENT_SUITE_SLOT_*_SECS` and the rest, listed in
`tests/README.md`) are for tests: the slot reads them only when
`DEVAGENT_SUITE_SLOT_TEST_SEAMS=1` is also set, and ignores them otherwise.

**The `gitbash` tag (#1096).** A test file that also runs under Git Bash on Windows
carries the literal column-0 line `# bats file_tags=gitbash`, directly after its
shebang; other tags may sit before or after `gitbash` on that line, comma-separated.
The `Git Bash tagged files` check in `.github/workflows/gitbash.yml` passes only when
every tagged file passed, across the workflow's shard jobs (`Git Bash shard <i> of <K>`)
on pinned Windows runners, one bats invocation per file; the files are split by their
recorded times in `scripts/ci/gitbash-times.txt`. To retry a red check, re-run failed
jobs: re-running a single shard leaves `Git Bash tagged files` at its old verdict
(mergemr still sees the shard's own red check, but a branch-protection rule that
requires only `Git Bash tagged files` does not), so after one, re-run the gate job too. Tagging a file that runs for minutes should add its row
there (the recipe is in its header); a missing row only weighs the file at 60 s, so a
well-formed refresh changes the balance, never which files run (a malformed row fails
every shard). Add the tag when a test
exercises behaviour that differs under Git Bash (drive-letter paths, MSYS path
rewriting, a native Windows `python3`, CRLF), and only when the whole file passes in
that check. A tagged file keeps skipping, each with a reason, the tests that cannot run
there: POSIX file modes (the `is_git_bash` pattern in `tests/backend-disk.bats`), real
symlinks, or a tool the runner lacks. The check fails on a skip without a reason, on a
file whose every test skipped, and on any other spelling of `gitbash` on a `file_tags`
comment line (an indented line, `#bats`, a different case, `gitbash2`), so such a
misspelling cannot silently drop a file from the run. A red check with no failing file
has other causes: one is a shard with no files (the tagged list dropped below the shard
count); others are a malformed `gitbash-times.txt` row, a shard that never started or
ran past its bound, and a setup step that failed. On Linux the line is inert: `test.yml`
passes no `--filter-tags`.

### Writing a new test file

Every test file must be hermetic: one stray `export DEVAGENT_ACTIVE_ISSUE=…` in a
developer's shell must not change a verdict. `tests/lib/hermetic-env.bash` is the
single home for that — it unsets the #240 session pins, a launcher's
`DEVAGENT_UNATTENDED` marker, and the watchdog's `CLAUDE_CODE_SESSION_ID`,
`DEVAGENT_WATCHDOG_TRANSCRIPT` and `DEVAGENT_WATCHDOG_WRAP`, and neutralizes a hostile global gitconfig, `TZ`, and
locale. How a file gets it depends on its shape:

- A file that `load`s a setup layer (`load 'lib/bats-helpers'`, `load 'helpers/fixtures'`)
  inherits the guard from that layer. Nothing to do.
- A **bare-setup** file — one that `load`s nothing — must source it directly, at file
  scope, in column 0:

  ```sh
  . "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"
  ```

  At file scope, not inside a test body: `tests/lib_setup_layers.bats` anchors its
  check to column 0, because a line indented inside `if false; then … fi` would
  otherwise read as guarded.

`tests/lib_setup_layers.bats` enforces both arms and fails naming the file and the
line to add. A file that genuinely must vary what the guard pins — today only
`tests/locale-registration.bats`, which varies `LC_ALL` on purpose — goes in that
file's `HERMETIC_EXEMPT` array as `name|reason`, with the reason machine-checked. The
list is capped at two: a third entry refuses, because a growing exemption list is a
backlog wearing the costume of a decision.

A test that shells out to the `claude` CLI takes a live dependency on the developer's
machine. `tests/doctor-hermetic.bats` enforces that any file invoking `scripts/doctor.sh`
loads `tests/lib/doctor-harness.bash`, which PATH-shadows `claude` with a deterministic
stub; loading the harness installs the stub, so the two cannot drift apart.

## Git hooks (opt-in)

CI gates `tests/*.bats` against shellcheck **SC2314** — "In bats, `!` does
not cause a test failure", a vacuous negative assertion (`! grep -q x foo`)
that `bats` silently passes. Workflow step 13 reports one on a changed line
(`analyze = "shellcheck"`) but never fails on it. The failure only shows up in
GitHub Actions, *after* a push.

To catch it in the dev loop instead, enable the tracked pre-push hook:

```sh
scripts/install-git-hooks.sh   # sets core.hooksPath -> .githooks
```

`.githooks/pre-push` runs the same SC2314 check locally before every push
(SC2314-specific, like the CI gate — it ignores the other findings the gate
tolerates). It checks the `tests/*.bats` files changed by the commits being
pushed, as committed, for every ref in the push, so a push that changes no bats
file checks none. When it cannot tell what a push changes (the remote's commit
is not in your clone, say), it checks every bats file. Run by hand with no
arguments, `.githooks/pre-push` checks every bats file in the working tree. A
wrapper that calls the hook must forward git's stdin to it, or the hook sees a
push of nothing and checks nothing. It is **opt-in**: a fresh clone runs no
hooks until you run the installer. Requires `shellcheck >= 0.9.0`; on every
push, whatever it changes, the hook fails loudly (never silently passes) if
shellcheck is missing or too old.

`/devagent:ship` pushes from the issue's tree: its worktree when one is
recorded, else `source_dir`. So for a worktree issue, or a `source_dir` with the
branch checked out, the hook checks the branch being shipped. `core.hooksPath`
is relative, so the hook that runs is that branch's own `.githooks/pre-push`; a
branch without that file runs no hook, and nothing says so. A failing hook stops
ship with nothing pushed, including under `--auto`. The fix moves the branch past
the commit preship verified, so re-verify before shipping: fix the branch, re-run
`run-suite.sh`, `evidence-stamp.sh` and `/devagent:preship`, then re-run ship. To
skip the hook for one ship, unset `core.hooksPath` and re-run
`scripts/install-git-hooks.sh` afterwards (every worktree of the clone shares the
setting).

In a project whose hook has untracked parts (generated by a hook manager), a
linked worktree lacks them, so ship's push there can be rejected for unrelated
reasons or run no hook: install the hook manager in the worktree. This has not
been measured against any hook manager; this repo uses none. In a linked worktree
git also exports `GIT_DIR` to the hook, so a hook that runs git in other
repositories (a test suite with git fixtures, say) must unset it first, or those
commands act on the issue branch.

- Bypass once, for a manual push: `git push --no-verify` (it cannot reach
  `/devagent:ship`'s push)
- Disable: `git config --unset core.hooksPath`

CI (`.github/workflows/shellcheck.yml`) remains the authoritative, enforcing
gate: it reads every `tests/*.bats` file on every pull request, so it also
catches a finding in a file the push did not touch. The hook is a faster local
mirror, not a replacement.

## Versioning & releases

**Policy (re-taken at go-public 2026-09-18, #532): tagged semver releases.**
`.claude-plugin/plugin.json` carries the release `version`; the marketplace
entry deliberately carries none — Claude Code uses the plugin.json value
without warning when both are set, so a second copy can only go stale. Until
1.0.0 the plugin was versioned by git commit SHA (the #532 branch (a) policy,
ratified 2026-07-20 while the repository was private); that decision named the
go-public flip as its revisit trigger, and its branch (b) is now in force. The
decision doc in devDoc `Issue-532/decision-plugin-versioning.md` records both
takes with the measured evidence.

What a version pins: a marketplace install resolves to the `version` string
and only sees an update when that string changes. Merging to `master` no
longer reaches installed users by itself — a release does. A marketplace added
from a local checkout (`claude plugin marketplace add <path>`) loads that
checkout in place and is not pinned.

**Changelog entries (#1127).** A pull request records its changelog entry as
a file, `changelog.d/<issue>.md`, instead of editing `## [Unreleased]` in
`CHANGELOG.md`, so two open pull requests never edit the same lines. A change
with no issue uses `changelog.d/<slug>.md`; the slug starts with a lowercase
letter and uses only lowercase letters, digits and single hyphens. The file
holds one or more entries in the format and kinds `CHANGELOG.md` already uses:
each entry's first line starts `- **<Kind>: ` or `- **<Kind> (<qualifier>): `,
as in `- **Changed (breaking): `, and entries are separated by a blank line.
One issue has one file; a later pull request for the same issue edits it.
Entries still under `## [Unreleased]` ship with the next release as well.
`python3 scripts/changelog.py check` reports every problem in `changelog.d/`,
naming the file.

Cutting a release, all on a clean `master`:

1. Bump `version` in `.claude-plugin/plugin.json`. Patch for fixes; minor for
   added commands, steps or options; major for a change that breaks an
   existing project's `config.toml`, devdoc layout or command contract.
2. Run `python3 scripts/changelog.py release <version> <date>`. It writes the
   `## [<version>] — <date>` section above the newest one from every entry
   file (issue numbers from highest to lowest, then slugs) and any entries
   still under `## [Unreleased]`, then deletes the files it used. A dated
   section opens with a prose paragraph: write it to a file and run
   `python3 scripts/changelog.py release <version> <date> --intro <file>`
   instead, or add the paragraph by hand in the same change. `release`
   compiles every file on disk in `changelog.d/`, so run it on a clean
   `master` (`git status --short changelog.d` prints nothing): `check` reports
   a file that is not an entry (a bad name or a non-`.md` file), but it cannot
   see that a valid entry file is untracked. `tests/test_plugin_versioning.py`
   fails until the section for the manifest version exists. In the same change,
   re-derive the What's new page's roadmap from the open epics and set its
   "last checked" date to today: `tests/docs-site.bats` fails while that date
   is older than the newest release.
3. Merge that change. Tag only when `python3 scripts/changelog.py preview` on
   the updated `master` exits 0 and prints only the `## [Unreleased]` heading:
   an entry file merged while the release change was open would otherwise be
   in the tagged code but missing from its notes. If it prints entries, add
   them with `python3 scripts/changelog.py release <version> --fold` in a new
   change (they join the newest section, which keeps its date), or cut a new
   version. Then run `claude plugin tag --push`. It validates the
   plugin, checks that plugin.json and the marketplace entry agree, refuses a
   dirty tree or an existing tag, and pushes the annotated
   `devagent--v<version>` tag — the name Claude Code's dependency resolver
   reads when another plugin declares a version constraint on devAgent.
4. Publish the GitHub release on that tag with the CHANGELOG section as its
   notes: `gh release create devagent--v<version> --title "devagent <version>"
   --notes-file <section>`.
5. Re-check the What's new page (`docs-site/whats-new.md`; the rule is in
   `docs-site/README.md`): add the release's new features, each linked to the
   tag just pushed, with a line in `docs-site/whats-new-sources.txt`.

Guards: `tests/test_plugin_versioning.py` (CI) requires a semver `version` in
plugin.json, none in the marketplace entry, and a matching CHANGELOG section.
`tests/test_changelog.py` (CI) runs `python3 scripts/changelog.py check` on the
repository, so a malformed entry file fails the pull request that adds it.
`tests/plugin-validate.bats` (local-only — CI has no claude CLI) runs
`claude plugin validate --strict` (rc=0 once the version landed, measured on
2.1.223; it was documented-red on the missing version before) and
`claude plugin tag --dry-run`.
