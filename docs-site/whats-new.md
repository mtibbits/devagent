<!-- derived-from: CHANGELOG.md -->
# What's new

devagent is under active development. This page lists what it has gained
since its first release, 1.0.0, and where it is heading next. The full record
is the [changelog](../CHANGELOG.md).

## Shipped since 1.0

Each item links the first published release that has it.

### Plan from your tracker
- **Dependencies filed as tracker links.** When devagent files an issue, each
  issue it waits for becomes a blocked-by link, on GitHub and in issues kept as
  files on disk.
  [Release 7.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v7.0.0)

- **When each issue was worked on, and when it waited.** Each issue's actuals
  carry the times a session worked on it and the times it waited for you, and
  name the machine.
  [Release 6.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v6.0.0)
- **A question when a plan is too big.** Scope asks whether to split an issue
  whose plan is over the size limits, and proposes a split, instead of
  stopping the run.
  [Release 6.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v6.0.0)

- **Size measured in four kinds of lines.** Scope sizes each plan in
  production, test, doc and other lines, with an hours range, and checks the
  figures before it records them.
  [Release 5.1.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.1.0)

- **Where each issue's time and tokens went.** The cost report splits busy
  time into the model, tests, CI and the rest, step by step, and each issue's
  actuals carry that split and its tokens by model.
  [Release 5.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.0.0)
- **A review of where the workflow can get faster.** One command reviews the
  figures of recently closed issues for steps that could be faster or cheaper,
  and the close-out says when a review is due.
  [Release 5.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.0.0)

- **Estimates checked against what the work cost.** Each plan records an
  estimate of agent time and tokens, the work breakdown carries it, and the
  close-out compares it with the actuals.
  [Release 4.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v4.0.0)
- **The operating system an issue must run on.** A task in the work breakdown
  can name the system its issue needs: Windows, Linux or macOS.
  [Release 4.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v4.0.0)

- **What each issue really cost.** One command gathers the tokens, time and
  sessions each issue took into one document, and the portfolio carries it.
  [Release 3.5.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.5.0)
- **A dated timeline per issue.** One command lists when each issue was
  opened, started, shipped and closed.
  [Release 3.5.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.5.0)

- **Work breakdown built from the tracker.** devagent can build a project's
  work breakdown from the issues and epics already on its tracker.
  [Release 3.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.0.0)
- **Portfolio view across projects.** One command writes a single document
  covering every project you have configured, and can list the work that is
  ready to start.
  [Release 3.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.0.0)
- **Dependencies that cross projects.** A task in one project's work breakdown
  can name an issue in another of your projects, and the portfolio's ready
  list waits for it.
  [Release 3.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.0.0)
- **Keeping an issue out of the work breakdown.** One command records that an
  issue stays out of a project's work breakdown, so rebuilding it from the
  tracker no longer brings the issue back.
  [Release 3.4.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.4.0)

### Ship on evidence
- **Your own checks hold the merge.** Write down a check that only you can
  do, and the merge waits until you mark it met or waived.
  [Release 7.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v7.0.0)
- **No merge behind the default branch.** When another change has landed since a
  pull request was tested, devagent stops instead of merging a combination that
  nothing has tested.
  [Release 7.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v7.0.0)
- **More files linted.** The shell analyzer also checks changed Python, test
  files, and shell scripts that have no extension.
  [Release 7.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v7.0.0)

- **A lighter final check after a small change.** A project can opt in: when
  new commits follow a passing final check, only what they could have changed
  is checked again, and a script confirms the result.
  [Release 6.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v6.0.0)

- **Review findings fixed and re-checked.** When the code review or the
  red team finds a blocking problem, it is fixed and checked again, for a few
  rounds, before devagent asks you.
  [Release 5.1.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.1.0)
- **One fix pass for both checks.** The code review and the red team read the
  same commit, and one pass fixes what both found, with one commit and one
  test run.
  [Release 5.1.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.1.0)

- **Plan checks that fix and re-check.** When the plan check finds many
  problems, the plan is fixed and checked again, for a few rounds, before
  devagent asks you.
  [Release 5.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.0.0)
- **The failing tests named.** A red test run keeps its output and names the
  tests that failed.
  [Release 5.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.0.0)

- **Required CI checks as evidence at merge.** A project names the CI checks
  it requires, and devagent merges only when each one passed on the exact
  commit that was verified.
  [Release 3.5.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.5.0)

- **Evidence attested across environments.** A test run made in one
  environment and checked from another counts only with an attestation of the
  exact tree it ran on.
  [Release 3.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.0.0)
- **Evidence stamps in the merge request body.** The test totals in a merge
  request are copied from the recorded test run, and its changed-file count
  from the branch, not typed by hand.
  [Release 3.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.0.0)
- **Claims and evidence checked before the verifier runs.** Before the final
  check, devagent stops early when the test evidence fails, and corrects merge
  request counts that do not match the branch.
  [Release 3.2.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.2.0)
- **Merging the pull request as its own step.** When you allow it, devagent
  merges a GitHub pull request itself once its checks pass; otherwise, and on
  other forges, it waits for you to merge.
  [Release 3.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.0.0)

### Trust
- **One worker per issue.** Under a trust policy, pulling an issue claims it on
  the tracker, so two workers never work the same one.
  [Release 7.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v7.0.0)

- **An issue's history checked before devagent works it.** Under a trust
  policy, devagent reads the tracker's history and quarantines an issue that a
  trusted approver has not approved as it now reads.
  [Release 4.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v4.0.0)
- **Pulled issues read first by an isolated model call.** Under a trust
  policy, one model call with no tools and none of your settings reads each
  fetched issue before devagent does.
  [Release 4.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v4.0.0)

- **Pulled issues screened before devagent reads them.** Under a trust
  policy, devagent sets a fetched issue aside and checks it first: one that
  tries to steer devagent beyond what the policy allows, is too large, or
  hides invisible characters is quarantined unread.
  [Release 3.5.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.5.0)

- **A trust policy baseline for shared queues.** A policy file kept outside
  devagent's reach names the repositories it covers and the accounts devagent
  may work them as. In those repositories devagent refuses to run as any other
  account, and it fails closed on a defective policy.
  [Release 3.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.0.0)

### Start small
- **Windows through Git Bash.** devagent supports Windows users through Git
  Bash, and its install page says how to set it up.
  [Release 3.5.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.5.0)
- **A doctor that checks the tools devagent needs.** The doctor command checks
  bash, git, python3 and jq, and names the fix for each one that is missing.
  [Release 3.5.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.5.0)

- **Issues kept as files on disk.** Issues can be plain files in a folder, with
  no account and no network.
  [Release 3.1.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.1.0)
- **A starter checklist.** A shorter checklist, chosen per issue, for a
  newcomer's first issues: it keeps the plan, review and final check and drops
  the longer planning steps.
  [Release 3.1.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.1.0)
- **A local code backend, no forge needed.** devagent can take a change through
  ship with no forge and no push: it records the merge request locally and
  notices when you merge the branch yourself.
  [Release 3.2.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.2.0)

### Several machines
- **Quiet records committed for you.** One command commits the issue records
  that nobody is editing on a machine, and leaves the rest alone.
  [Release 7.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v7.0.0)

- **Launch finds the machine that has the issue.** Name just the issue, and
  the session starts on the machine that is working on it.
  [Release 5.1.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.1.0)
- **Launch respects an issue's platform.** A launch on a machine whose
  operating system the issue excludes is refused before anything starts.
  [Release 5.1.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.1.0)

- **Start work on any of your machines.** One command starts a background
  session for an issue on a named machine, in the project's own folder.
  [Release 5.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.0.0)
- **One full test suite per machine at a time.** Projects that opt in share a
  per-machine slot, so two full test suites never run at once on one machine.
  [Release 5.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.0.0)

- **Every session on every machine in one table.** One command lists the
  Claude sessions running on each of your machines.
  [Release 4.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v4.0.0)

- **Shared records kept in step across machines.** When an issue closes,
  devagent merges and pushes the records your machines share, so they stay in
  step, and the status view counts any records not yet pushed.
  [Release 3.4.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.4.0)

### Cost and rules
- **Write-up steps hold their questions too.** A decision only you can make
  while finished work is written up waits for you, with its options.
  [Release 7.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v7.0.0)
- **A smaller register of past lessons.** One command drafts a shorter
  version of a lessons register that has grown too long, and another applies it
  once you approve.
  [Release 7.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v7.0.0)

- **Every held question in one session.** One command asks you every question
  your projects are holding, one at a time, and records each answer.
  [Release 6.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v6.0.0)
- **Planning and build steps hold their questions too.** A decision only you
  can make while a plan is drafted or built waits for you, with its options,
  and you answer it when you are ready.
  [Release 6.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v6.0.0)
- **Nothing left running after an unattended step.** On Linux, processes that
  a wrapped command leaves behind in an unattended run are ended.
  [Release 6.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v6.0.0)

- **Answer a held issue in one command.** When an issue waits on your
  answer, one command records it, acts on it and lets the issue resume.
  [Release 5.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.0.0)
- **Bare issue numbers.** Every command that takes an issue also takes just
  its number.
  [Release 5.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v5.0.0)

- **What waits on you, in where and status.** For the active issue and each
  parked one, the where and status commands list what is waiting on your
  answer.
  [Release 4.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v4.0.0)
- **Fewer processes per command.** devagent's most-run commands and its guard
  hooks start fewer processes and read the config once.
  [Release 4.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v4.0.0)

- **A hold when devagent needs your answer.** When an unattended run reaches
  a question only you can decide, it holds the issue, tells you, and waits
  for your answer instead of guessing.
  [Release 3.5.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.5.0)
- **A watchdog for stalled unattended runs.** A check that tells a launcher
  when an unattended session has stopped making progress.
  [Release 3.5.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.5.0)

- **Token cost per issue and step.** A report shows what each issue, and each
  step of it, cost in tokens.
  [Release 3.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.0.0)
- **Breaks for a fresh session on long runs.** A long automatic run pauses at a
  few set points, so you can clear the session and carry on with a smaller
  context.
  [Release 3.0.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.0.0)
- **Close-out without a break once the pull request is merged.** After the
  merge, an automatic run carries straight on through the closing steps
  instead of pausing for a fresh session.
  [Release 3.3.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.3.0)
- **devagent's own written requirements.** devagent's requirements are written
  down in the repository, so work can be traced to them.
  [Release 3.1.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.1.0)
- **Model-tier proposals when an issue is captured.** When a captured issue
  argues for a different model than the project's default, devagent writes
  that proposal down with the draft.
  [Release 3.2.0](https://github.com/mtibbits/devagent/releases/tag/devagent--v3.2.0)

## What's next

These are directions, not promises.

- **Safer shared queues.** Coming: limits on what an issue's text can make
  devagent write or push.
- **Fewer stops on long runs.** Coming: standing answers for more of the
  questions that keep recurring, so an unattended run carries on instead of
  stopping to ask.
- **Forecasts you can score.** Coming: a likely and a cautious completion date
  for each project, each recorded and later compared with what happened.
- **Parallel lanes.** Coming: one command to give a second issue of the same
  project its own worktree and session, with every step working in that tree.
- **PowerShell projects.** Coming: first-class analysis for PowerShell code.
- **Issues that carry their own plan.** Coming: on trackers you opt in, the
  issue becomes the one place its dependencies, parent, estimate and model
  tiers are kept, and the work breakdown copies them from there.
- **One issue, several small merge requests.** Coming: the plan splits a large
  issue into slices that each land as their own reviewable merge request,
  while the design and close-out happen once.
- **Self-hosted GitLab.** Coming: a project on your own GitLab server, even one
  behind an internal certificate authority, runs the whole workflow as it does
  on GitHub, from pull to the verified merge.
- **Faster, cheaper steps.** Coming: fewer calls and a smaller context for each
  step, and a re-check before ship that repeats only the verifications that
  failed.

Roadmap last checked against the open epics on 2027-01-02.
