# devAgent Plugin — Design Spec

**Date:** 2026-05-19
**Status:** Draft for review
**Author:** Matt Tibbits (with Claude)
**Scope:** v1 of the `devAgent` Claude Code plugin
**Repo:** `~/src/devAgent`

---

## 1. Purpose

`devAgent` is a Claude Code plugin that documents the current state of
in-progress development work so the operator can shift between
priority issues without losing the context of what to do next.

The plugin packages a workflow that has already been run ~50+ times by
hand. It does not invent new process. It captures existing process as
slash commands, scripts, and skills so each step can be resumed,
audited, and reproduced from a small set of on-disk artifacts.

**Principal value props (in priority order):**

1. **Context preservation across issue switches.** Operator can drop
   an issue, work something else for a week, and resume with no loss
   of state via `/devagent:catchup`, `/devagent:where`,
   `/devagent:next`.
2. **Token economy.** Mechanical work (issue fetch, branch creation,
   commit, push, static analysis) is scripted, not LLM-driven. The
   model is invoked only where judgment is required.
3. **Reproducibility.** Each issue's progression through the pipeline
   leaves an auditable trail in one directory; pipeline state is
   independent of session.
4. **Multi-project, multi-backend portability.** Works against
   GitHub today, GitLab and a future custom tracker tomorrow, JIRA
   for projects where ticket and code hosts diverge.

## 2. Non-goals

- Not a project management tool. WBS / status reports are
  byproducts, not the product.
- Not a CI system. The plugin invokes static analyzers, sanitizers,
  and test suites but does not orchestrate cloud builds.
- Not an MR review bot. Red-team and code-review are operator-invoked
  steps, not background processes.
- Not a replacement for `git`. Plugin scripts wrap git operations for
  the specific workflow but do not abstract git itself.
- Not session-aware. The plugin is invoked from Claude Code sessions
  but its state lives on disk and is consumed by anything (cron,
  VSCode extension, second session) that can read those files.

## 3. Top-level layout

### 3.1 Plugin directory (`~/src/devAgent/`)

```
devAgent/
├── .claude-plugin/marketplace.json
├── README.md
├── changelog.d/             # #1127: one changelog entry file per change (<issue>.md or <slug>.md);
│                            #   scripts/changelog.py compiles them into CHANGELOG.md at release;
│                            #   absent between a release and the next entry (git keeps no empty folder)
├── docs/
│   ├── specs/2026-05-19-devagent-plugin-design.md   (this file)
│   ├── draft-dispatch-contract.md   # #441: the #284 planner dispatch contract, loaded conditionally by commands/draft.md's stub
│   ├── checking-dispatch-contract.md # #528: the checking-class dispatch contract, single-sourced from the improve/redmr/preship pointer stubs
│   ├── resolver-scope-triage.md     # #572: the 27 resolving scripts triaged PROTECTED/EXEMPT for the wrong-scope guard (sweep-tested)
│   ├── portfolio-schema.md          # #725: the versioned portfolio JSON contract (fields, version rules, checker)
│   ├── disk-issues.md               # #1008: the disk issue file format (<N>.md), its writer rules, JSON fields, exit codes
│   ├── requirements.md              # #915: devagent's requirements in Gantry's format (IDs for satisfies:)
│   ├── affected-tests.md            # #1265: which tests a fix runs under suite_schedule = "final-head"
│   ├── fix-recheck-rounds.md        # #930: review's and redmr's fix-and-recheck loop, its questions and answers
│   ├── answer-from-phone.md         # #1334: /devagent:questions from the Claude app: setup, ways to answer
│   ├── configuration.md             # #997: config.toml, the backend verb contract, the template registry (moved from docs-site/)
│   ├── concurrency.md               # #997: several projects and sessions on one machine (moved from docs-site/)
│   └── pages-deployment.md          # #465: how docs-site/ is built and published; flip-day runbook
├── docs-site/               # #461: audience-facing onboarding pages (content + moved.txt + drift policy;
│                            #   index.html, #998: the hand-written landing page;
│                            #   phases.txt, #998: the loop's phases and their steps;
│                            #   assets/, #998: landing.css, landing.js, the placeholder still;
│                            #   live.txt, #996: live family sites and count sources;
│                            #   whats-new.md + whats-new-sources.txt, #1002: the What's new
│                            #     page and each item's CHANGELOG anchor (tests only);
│                            #   reference.md links the docs/ reference, #997);
│                            #   rendered by scripts/build-docs-site.sh, published by
│                            #   .github/workflows/publish-docs-site.yml (#465; deploy gated off)
├── .github/workflows/       # CI: test.yml, shellcheck*.yml, publish-docs-site.yml (#465),
│                            #   gitbash.yml (#1096: the gitbash-tagged bats files under Git Bash
│                            #   in shard jobs on pinned Windows runners (#1197); one check,
│                            #   `Git Bash tagged files`)
├── commands/                # one .md file per command-form slash command (66)
├── skills/                  # core-* internal skills (`user-invocable: false`), PLUS the
│                            #   user-invocable slash-command skills next/capture/ship
│                            #   (SKILL.md + references/, #452) — 66 + 3 = the 69 slash commands
├── agents/                  # #458/#527/#1221: agents auto-discovered from this root — the checker
│                            #   agents and the step-2 planner. Checkers
│                            #   (preship-verifier, redteam-reviewer, plan-improver): pinned
│                            #   effort (deliberately NO model pin — §7.4 rung 5) + `tools:`
│                            #   allowlist (#1220) + disallowedTools, bound by the core-preship/
│                            #   core-redmr/core-improve skills' `context: fork` + `agent:`. NB plugin.json
│                            #   must NOT gain an "agents" key — it REPLACES this default scan
│                            #   rather than adding. #1222: + branch-reviewer (step 15), same
│                            #   `tools:` + disallowedTools lines but NO effort pin, bound at
│                            #   dispatch by commands/review.md's `subagent_type`, not by a skill.
│                            #   #1221: + plan-drafter, the step-2 planner the draft dispatch
│                            #   contract names: a WRITING agent (`tools:` = the checkers' list
│                            #   + Write, Edit), with no model, effort or disallowedTools line.
│                            #   #1358: + pothole-matcher (`tools:` Read and SubagentHandback),
│                            #   which plan-improver and plan-drafter start with the Agent tool
│                            #   that only those two have (§5.2; limited by §8.1's matcher-only-guard.sh).
├── hooks/                   # PreToolUse hooks: git-guard.sh (opt-in git-reflex guard, #352),
│                            #   matcher-only-guard.sh (always on, #1358); hooks.json (§8.1)
├── libexec/                 # #932: long-run.sh, the long-run wrapper (§7.3). Outside scripts/ on purpose:
│                            #   the `scripts/*` grants of every command and skill must not reach a
│                            #   script that runs any command
├── scripts/
│   ├── lib/                 # shared helpers (config-loader.sh, checklist.sh, log.sh,
│   │                        #   check-step-pairings.py — #558 pairing census,
│   │                        #   ci.sh — #782 MR CI read/line/gate; #1097 required-check evaluation,
│   │                        #   selfcert.sh — #1097 self-certifying-diff scan + ack reader,
│   │                        #   preship-report.sh — #1240 the preship report parser, input digest, tree predicate, report locator, record keys,
│   │                        #   preship-delta.sh — #1322 the delta opt-in's typed read (preship_delta_enabled); #1323 the mode decider (preship_delta_mode) and its .preship-delta writer; #1324 the post-check (preship_delta_check) and its archive (preship_delta_archive),
│   │                        #   preship-delta-check.py — #1322 the carry rules: list (the items a delta run may carry); #1324 check (whether a delta run's report carried them correctly),
│   │                        #   portfolio-schema.json + portfolio-check.py — #725,
│   │                        #   portfolio.py — #726 portfolio producer,
│   │                        #   milestones.py — #734 milestone rows,
│   │                        #   hosts.py + hosts.sh — #1152 the [hosts]/[launch] reader and the hardened ssh call,
│   │                        #   launch_table.py — #1152 the /devagent:launch table renderer,
│   │                        #   launch_start.py — #1154 the /devagent:launch start rules and messages,
│   │                        #   devdoc-repo.sh — #749 devDoc owned-path commits + repository lock + #1148 sync with origin + #1365 merge by entry + #1055 best-effort folder commit,
│   │                        #   worktree.sh — #944 an issue's recorded worktree: recorded, live, same path, default path, dead-path remedy,
│   │                        #   disk-issue.py — #1008 disk issue file reader/writer,
│   │                        #   deps-block.py — #1105 the reader of a capture draft's Dependencies block (§6.5),
│   │                        #   issue-source.sh — #1099 --origin/--fork flag parse + default issue source,
│   │                        #   issue-resolve.sh — #1098 a bare issue number names the one existing full id (§6.1),
│   │                        #   prereqs.sh — #986 doctor's dependency-free prerequisite rows (bash 3.2-safe),
│   │                        #   merge-forward.sh — #1125 merge_forward config, git's merge, driver scan, list/gate/insertion predicates,
│   │                        #   merge-forward-hunks.py — #1125 append-only keep-both hunk checker,
│   │                        #   devdoc-merge.py — #1365 the devDoc sync's three-way merge by entry of WBS.md, ownership records and pothole registers,
│   │                        #   notify.sh + _notify.py — #961 launcher notifications appender,
│   │                        #   question-actions.sh — #962 operator-question format: grammar, renderer,
│   │                        #     number, open-record finder, questions/.lock, no-clobber publish, option tags,
│   │                        #   scope-rules.sh — #1318 the split-rule waivers in an issue's answered scope questions (§13.9),
│   │                        #   round.sh — #1297 the round counter's line regexes, Log scan and subjects,
│   │                        #   heartbeat.sh — #932 per-session progress files (the one reader of the session id),
│   │                        #   _watchdog_fire.py — #972 watchdog.sh fire's reason cleaner and transcript scan,
│   │                        #   watchdog-limits.sh — #932 the watchdog's limits, the --silent window grammar, the --since time,
│   │                        #   _longrun_pump.py — #932 the byte pump libexec/long-run.sh runs,
│   │                        #   _longrun_sweep.py — #973 finds and ends the processes a contained run leaves,
│   │                        #   _longrun_wsl.py — #974 the same on a Git Bash host, for a run's processes in WSL,
│   │                        #   runs.sh — #973 bash's side of it: the sweeper's command line and two /proc reads,
│   │                        #   chars.py — #923 the pulled-text character check, escape and mixed-script record (one CLI),
│   │                        #   chars_gen.py + chars_table.py — #923 the table generated from ucd/, and its drift check,
│   │                        #   staging_layout.py — #923 fetch's issue.md layout, shared by the render and chars.py,
│   │                        #   staging_render.py — #715/#953 the trust render: the candidate issue.md from issue-fields and the trusted comments,
│   │                        #   sow.py — #953 the statement of work: normalization, the two comment recognizers, the canonical hash, the trusted set, the fold,
│   │                        #   sow.sh — #953 pull's post-fetch reads, the human PASS and the sow_hash baseline (the in-work release),
│   │                        #   provenance.py — #716 the provenance fold: the effective approval, its five rules and the one record line, from the staged reads alone,
│   │                        #   provenance.sh — #716 the fold's caller: its parameters from the policy and the read, the actors `trust_grants` grants, the record line's grammar check and the quarantine detail,
│   │                        #   claim.sh — #719 the claim at pull: the holder fold, the pre-fetch guard, and the claim write with its read-back,
│   │                        #   screen.sh + screen_parse.py + screen_rubric.txt — #717 the screen: the one `claude -p` call (env -i, fresh cwd, measured flags), its stdin, the strict reply grammar, the record, and the pinned rubric (not a §12 template)
│   │                        #   ucd/ — #923 the vendored Unicode 16.0.0 UCD files, LICENSE and SHA256SUMS,
│   │                        #   post-gate.sh — #966 pre-post leak gate: run, check, hash, record-denylist,
│   │                        #     denylist-status, denylist-paths (§9.1 "Leak gate"))
│   ├── capture/             # capture.sh, reap.sh, file.sh, stamp-review.sh (#968); deps.sh — #1105
│   │                        #   `check --slug <slug>`: file.sh's block check without the filing, for the capture skill and the red-team;
│   │                        #   crrf-run.sh — #928 what crrf's follow-up mode reads from disk, its run count and its one filing call (§6.5)
│   ├── issue/               # tracker backends: github.sh, gitlab.sh, jira.sh, custom.sh
│   ├── code/                # forge backends: github.sh, gitlab.sh, custom.sh;
│   │                        #   local.sh — #1016 git only, no forge (§9.2)
│   ├── auth/                # PAT/SSH lifecycle: github.sh, gitlab.sh, jira.sh, custom.sh
│   ├── docs-site/           # #465: pandoc template, link filter, static/ template assets for build-docs-site.sh;
│   │                        #   fetch-policy scanner check-fetches.py (#1030); #996: the family files in
│   │                        #   static/ (family.css, family.js, top bar and footer partials) and the
│   │                        #   placeholder filler fill-placeholders.py
│   ├── ci/                  # #1096: gitbash-tagged.sh — selection, the shard split (#1197),
│   │                        #   run loop, TAP rules and the gate behind
│   │                        #   .github/workflows/gitbash.yml; gitbash-times.txt holds the
│   │                        #   per-file weights (#1197); #1266: suite-timing.sh — the
│   │                        #   suite's per-file, per-test and per-shard cost (observes
│   │                        #   only); suite-times.txt holds its dated per-file table;
│   │                        #   #1034: suite-shard.sh places test.yml's bats shards by
│   │                        #   cost from suite-weights.txt (written by suite-timing.sh
│   │                        #   ci-weights), and suite-gate.sh is the `bats shards` gate
│   │                        #   #1268: _suite_timing_watch.py, the per-run memory/leftover
│   │                        #   watcher; suite-memory.txt holds its dated per-file table
│   ├── pull.sh, branch.sh, commit.sh, ship.sh, mergetoall.sh,
│   │   cleanup.sh, sync.sh, statusreport.sh, efficiency.sh (#1168), portfolio.sh, doctor.sh,
│   │   migrate-checklist-numbering.sh (#558/#885 in-flight upgrade),
│   │   mergemr.sh, rebaseline.sh, preship-verified-head.sh (#885; forward: #1125; verdict, verdict-show: #1240),
│   │   required-checks.sh (#1097) — a project's required_checks, one per line,
│   │   preship-deferred.sh (#1097) — the static half of a CI-deferred criterion (preship rule 1a),
│   │   merge-gates.sh (#911; lib/merge-gates.sh) — the merge gates of an mr.md, as mergemr reads them, read-only,
│   │   claims-check.sh (#1122) — the read-only claims half of the preship preflight,
│   │   preship-preflight.sh (#1122) — every call the preflight makes,
│   │   changelog.py (#1127) — repository maintenance, not a command: check, preview, release,
│   │   capacity.sh (#743; lib/capacity.py) — the capacity reader: [capacity] resolved and checked,
│   │   watchdog.sh (#932, #972) — the no-progress watchdog: `check` and `fire` (the kill record) for a launcher, `heartbeat` for a session (§7.3),
│   │   launch.sh (#1152; lib/hosts.sh, lib/hosts.py, lib/launch_table.py) — every Claude session on every [hosts] machine, one table,
│   │   launch-target.sh (#1154, #1155; lib/launch_start.py) — the target half of /devagent:launch <project> <issue> [<host>]: answers the read-only ask (--ask), or decides, starts and confirms one pinned background session,
│   │   devdoc-commit-target.sh (#1388; lib/devdoc_commit.py) — commits the devDoc items nobody is editing, on this machine, for a calling program (§3.3),
│   │   devdoc-commit.sh (#1414; lib/devdoc_report.py) — /devagent:devdoc-commit: options, config and refusals, then devdoc-commit-target.sh's records as a printed report (§3.3),
│   │   cost-report.sh (#730), archive-transcripts.sh (#731; lib/archive-transcripts.py),
│   │   milestones.sh (#734; lib/milestones.py) — read-only milestone rows and spans,
│   │   questions.sh (#1334) — every operator question of every project, or one to ask (`--show`), read-only (§7.6),
│   │   issue-resolve.sh (#1098; lib/issue-resolve.sh) — the issue a command's leading token names, for the model (§6.1), read-only,
│   │   pothole-pages.sh (#1358; lib/pothole_pages.py) — cuts the pothole register into coded pages for the matcher and checks its reply (§5.2),
│   │   issue-context.sh (#751) — one issue's tree, branch, baseline and pending comments, for every model-run step (§7.5), read-only,
│   │   actuals.sh (#735; lib/actuals.py) — the per-issue actuals document the portfolio reads,
│   │   plan-estimate.sh (#738; lib/plan-estimate.py) — the plan's structured estimate, read-only (`--size-check`, #937: scope's gate),
│   │   size-bins.sh (#937; lib/size-bins.py) — the four line bins: classify paths, total a per-file listing, check <devdoc>/size-bins.toml, read-only,
│   │   scope-rules.sh (#1318; lib/scope-rules.py) — scope's door to the split rules R1, R2 and T1 (§13.9), read-only,
│   │   scope-hold.sh (#1318) — holds scope through hold.sh with that door's own reason,
│   │   estimate-source.sh (#937; lib/estimate-source.py) — one issue's est or tok, from the plan, the WBS leaf or the newest estimates file, read-only,
│   │   wbs-estimate.sh (#754; lib/wbs-estimate.py) — the step-7 copy onto the WBS leaf (§13.8), ...
│   ├── curate-potholes.sh   # #1360: start, check and apply of a pothole curation; shares lib/potholes-write.sh with promote-potholes.sh
│   ├── analyze-static.sh    # wraps existing static_analysis_diff.py
│   ├── analyze-sanitizers.sh
│   ├── redraft.sh           # #929: improve's re-draft, --save, --saved, --adopt; --save-replaced, --blob, each with --file; #1315: --dispatching, --held (§5.2); --clear-comments (#751)
│   ├── review-wave.sh       # #669: review and redmr as one wave: mode, next, wait, pass, reopen (§5.2)
│   └── checklist-{init,advance,mark,log,round,stuck,unstuck}.sh
├── templates/               # plugin-shipped default artifacts
│   ├── coding_standards.md
│   ├── commit_template.md   (relocated from ~/src/devAgent/commitMessageTemplate.md)
│   ├── mr_template.md       (relocated from ~/src/devAgent/PULL_REQUEST_TEMPLATE.md)
│   ├── redteam_mr.md        (relocated from ~/src/devAgent/pr-redteam-prompt.md)
│   ├── redteam_post.md      # #1331, #1374: the review of a tracker comment or an issue-body edit before post.sh sends it
│   ├── redteam_issue_{shared,light,standard,full}.md   # #443: tier-split issue red-team (shared core + light/standard/full dimension parts, loaded per triage); a monolithic redteam_issue.md override still shadows all tiers
│   ├── issue_template-bug.md, -feature.md, -docs.md, -perf.md, -chore.md
│   ├── epic_template.md
│   ├── imPlan_template.md
│   ├── actualWork_template.md
│   ├── lessonsLearned_template.md
│   ├── wbs_template.md
│   └── statusreport_template.md
├── tests/                   # bats for shell, pytest for python helpers
├── evals/                   # skill-steering evals (#460): evals.json + fixtures/ + run-eval.sh; MANUAL/local, NON-CI-gating (model runs non-deterministic). tests/evals-structure.bats guards the structure only.
│   ├── screen/              # #717: the screen's hostile corpus: corpus.json + fixtures/ + run-corpus.sh + README (baselines keyed to a tree hash of the three screen files). Non-CI-gating.
│   └── smoke/               # harness-conformance smoke rungs (#530): smoke.json + README + fixtures/broken-binding/ + screen-isolation.sh (#717's screen-iso-* rungs); the LIVE gate for the agent binding/isolation class (#458 Smoke A/B), keyed to CC upgrade/plugin reinstall. Non-CI-gating; evals-structure.bats guards its structure.
└── static_analysis_diff.py  (existing; wrapped by analyze-static.sh)
```

### 3.2 Global config (`~/.claude/devagent/config.toml`)

One file, all projects. Predictable location mirrors `~/.claude/settings.json`.

```toml
# auto_post_owners = ["github:<login>"]  # #966: TOP-LEVEL key — it must stay above the first table header and is
                                         #   ignored under any table, a [project.<name>] block included. The
                                         #   trackers the leak gate (§9.1) passes without an owner lookup:
                                         #   "github:<login>", "gitlab:<namespace>" or "jira:<KEY>". An entry
                                         #   names an owner on every host of its backend. Default: none.

[defaults]
checklist_template = "standard"          # project default; a per-issue `tier:` key overrides — legal names live in the §6.3 tier table
ship_as_draft      = false               # default; overridable per-project and per-invocation
# git_guard        = true                # opt-in git-reflex guard (#352); the hooks/git-guard.sh
                                         #   PreToolUse hook denies reflexive destructive git on a
                                         #   dirty tree. Default off. A [project.<name>] git_guard
                                         #   value overrides this for the active project (#433).
# devdoc_quiet_minutes = 90              # #1414: /devagent:devdoc-commit's quiet time, whole minutes from 1 up;
                                         #   [defaults] only; unset: 90

[paths]                                  # #611: GLOBAL top-level table (every project) — four keys
potholes_workflow = "~/src/devDoc/templates/potholes.md"   # shared WORKFLOW pothole register; absolute after ~ expansion; default none
potholes_workflow_max_triggers = 1000    # #1359: the shared layer's size ceiling, in triggers (one per citation) and
potholes_workflow_max_bytes = 250000     #   in bytes; optional, each alone or both; whole numbers above 0, at most 18
                                         #   digits; default none. Refuses nothing: doctor warns from 90%, cleanup
                                         #   says a curation is due above it
denylist_path = "~/.config/denylist.txt"   # #966: the leak gate's private-names list (§9.1); absolute after ~ expansion;
                                           #   this value is the default. Read ONLY from this table, never from a
                                           #   [project.<name>.paths] table.
# [project.<name>.paths] may override potholes_workflow; then the shared layer's
# ceilings are read from that table too, never from [paths]. It may add the project
# layer's own ceilings (#1359),
# potholes_max_triggers = 200
# potholes_max_bytes    = 50000
# and
# potholes_domain_nouns = ["matter", "docket"]   # words that mark a line as domain content (the workflow layer refuses them)

[archive]                                # #731: GLOBAL top-level table — the durable transcript archive; absent = off
transcripts_dir = "~/private/claude-transcripts"   # absolute after ~ expansion; required; refused inside a git work tree or inside <CLAUDE_CONFIG_DIR>/projects
host_id         = "laptop"               # partition name [A-Za-z0-9._-]+, no "..", not "."; default hostname (+ "-wsl" under WSL)
exclude         = ["*scratch*"]          # cwd-slug globs never archived
actuals_max_age_hours = 24               # #735: cleanup rebuilds <devagent_home>/actuals.json when it is older; 0 < x <= 168; default 24
# any other [archive] key is refused (so is a refused actuals_max_age_hours: the archiver stops until it is fixed)

# #743: operator capacity, GLOBAL top-level table; absent = forecasting off (planned, #744).
# devagent does not know the subscription's limits: every value here is an example.
# [capacity]
# operator_hours_per_week = 20          # example
# lane_hours_per_week = 40              # example
# max_lanes = 3                         # example
# tokens_per_week = 500000000           # example
# tokens_per_window = 60000000          # example
# windows_per_week = 10                 # example
# operator_hours_per_agent_hour = 0.25  # example (the one optional key)

# #1152: other machines for /devagent:launch, optional; the same [hosts] tables on every machine.
# [hosts.laptop]
# hostname = "LAPTOP-1"                 # no ssh: listed only on its own machine
# [hosts.nuc]
# hostname = "nuc"
# ssh = "nuc"
# [launch]                             # per machine, only where the default ssh is wrong
# ssh_program = "/path/to/ssh"

[project.volk]
source_dir       = "~/src/volk"
source_remote    = "git@gitlab.com:example/volk.git"   # our fork
upstream_remote  = "https://github.com/gnuradio/volk"
devdoc_dir       = "~/src/devDoc/volk"
devdoc_remote    = "git@gitlab.com:example/devDoc.git"  # optional
fork_first       = true
ship_as_draft    = true                  # always open MRs as draft on this project
include_coauthor = false                 # strip Co-Authored-By from commit msg + PR body (default true)
default_baseline = "origin/main"
default_issue_source = "fork"           # #1099: a flagless /devagent:pull reads issue_source_fork; --origin overrides for one pull; unset = the only configured source, else origin
all_prs_branch   = "dev/all-prs"
branch_prefix_map = { bug = "fix", feature = "feat", docs = "docs", perf = "perf", chore = "chore" }
# merge_method   = "squash"              # #885: how step 20 merges — squash | merge | rebase
# merge_checks   = "required"            # #885: or "if-present" for a repo without CI (§6.3 row 20)
# required_checks = ["Git Bash tagged files"]  # #1097: CI checks step 20 merges only on success
# required_checks_paths = ["scripts/ci/"]      # #1097: more self-certifying paths
# efficiency_review_every = 10           # #1169: cleanup's efficiency-due threshold; 0..999999999, 0 = off (closes still recorded); no [defaults] layer

[project.volk.permissions]
push_mr            = true
merge_mr           = true                # #885: step 20 merges the PR at the verified head (§8)
merge_to_all_prs   = true                # step 19 mergetoall
commit_devdoc      = true
transition_issue   = true
cleanup_on_merge   = false

[project.volk.issue_source]              # tracker for new issues from upstream
backend     = "github"                   # github | gitlab | jira | disk | custom
repo        = "gnuradio/volk"
dir_prefix  = "Issue-"

[project.volk.issue_source_fork]         # tracker for fork-only issues
backend     = "github"
repo        = "mtibbits/volk"
dir_prefix  = "Issue-Fork-"

[project.volk.code_source]               # where branches push, MRs file
backend     = "github"
upstream    = "gnuradio/volk"
fork        = "mtibbits/volk"

[project.volk.issue_workflow]             # the tracker state each transition writes:
on_draft_start = "In Progress"           #   a label on GitHub and GitLab, a status on JIRA and disk
on_ship        = "In Review"             #   (#710; must already exist — devagent never creates it)
on_merge       = "Done"
# not_planned_resolutions = ["Won't Do"]   # jira: wbs update reads these done resolutions as [-] (§9.1)

# [project.volk.github_labels]           # optional per-stage label override (gitlab: gitlab_labels)
# on_ship = "status: in-review"          # keys are the stages on_draft_start / on_ship / on_merge

[project.volk.paths]                     # artifact overrides, relative to devdoc_dir
coding_standards = "codingStandards.md"
commit_template  = "commitMessageTemplate.md"
# unspecified artifacts fall through to <devdoc>/templates/ then plugin templates/

[project.volk.step_models]               # optional model tiers per step class (#150/#151/#291); see §7.4
checking = "opus"                        # improve(5) / review(15) / redmr(16) / preship(17)
# thinking = "opus"                      # draft(2) / implement(9) / quality(10) / document(11) / draftmr(14)
# "15"     = "fable"                     # a numeric per-step override wins over its class tier

# [project.volk.capacity]                # #743: optional; needs [capacity]
# priority = 5                          # example
# max_lanes = 2                         # example
# paused = false                        # example
# deadline = 2026-12-31                 # example
# reserve_operator_hours_per_week = 4   # example
# reserve_tokens_per_week = 100000000   # example

[project.volk.wbs]                       # `wbs init --from-tracker` (#706); see §13.2
# auto_import_below_pct = 20             # integer 0-100: import every issue when the closed share
                                         # is below this; at or above, init surveys and asks
# order_on_update = true                 # #803: wbs update sorts each parent's children (§13.1)
# completed_last = false                 # true: finished siblings follow the open ones
```

`include_coauthor` (per-project bool, default `true`) is a **strip-guard**, not a generator:
devAgent never adds a `Co-Authored-By` trailer, but the driving model may. When set `false`,
`commit.sh` and `ship.sh` remove any `Co-Authored-By:` line from the commit message and the PR
body (case-insensitive); `Signed-off-by` (DCO) is always preserved. Per-project only — there is no
`[defaults]` layer. Set `false` for AI-attribution-averse upstreams (e.g. `volk`).

`merge_method` and `merge_checks` (#885) are `[project.<name>]` keys with a `[defaults]`
fallback, read by `mergemr.sh` (step 20) and validated on every run whatever
`permissions.merge_mr` says; any other value stops the step naming the key.
`merge_method` is `squash` (default), `merge` or `rebase`. `merge_checks` is `required`
(default: no CI checks on the head after #782's grace is a `[!]` stop) or `if-present` (a repo
without CI merges without checks). `ci_gate` (§7.2) does not apply to step 20.

`required_checks` and `required_checks_paths` (#1097) are `[project.<name>]` keys with no
`[defaults]` layer (either under `[defaults]` dies, as does `required_checks_paths` without
`required_checks`), validated by `mergemr.sh` at start whatever `permissions.merge_mr` says.
`required_checks` lists CI check names, compared byte for byte with an `mr-checks` line's
`<name>`; step 20 merges only when each is `success` (a `pass` line with the conclusion
`SUCCESS`, §9.2) at `verified_head`. `required_checks_paths` lists repo-relative files or
directories which, with `.github/workflows/` and a removed or edited `gitbash` tag line, make
a PR self-certifying (§6.3 row 20, rule 21). `scripts/required-checks.sh <project>` prints
the list for a caller that cannot source `lib/config.sh`; a non-zero exit is "stop and
report", never "no required checks".

`[project.<name>.merge_forward]` (#1125) is per project, with no `[defaults]` layer:
`verify` is `"ci"` or `"preship"` (absent = `"preship"`, today's behaviour), and
`append_only` is an array of exact repo-relative file paths (no leading `/`, drive
letter, empty, `.` or `..` component, or `* ? [`). With `verify = "ci"`,
`preship-verified-head.sh forward` re-records `verified_head` after a merge-forward that
is git's own merge of `verified_head` and the base commit `T` the last merge brought in
(`git merge-tree`, diff3), except that a conflict in an `append_only` file may be resolved
by keeping both sides' lines as two contiguous runs (the branch's lines staying under
`## [Unreleased]` when that is the file's first `## ` heading). It refuses on any other
shape, a merge driver (`git check-attr merge`), a merge gate named in `mr.md` (any line
containing `merge gate`, in any case, outside HTML comments and code fences; #911
narrowed this predicate), or a `baseline_sha`
other than `T`. "The base" is `default_baseline`'s ref, so a project whose
`default_baseline` does not track the PR's base should not set `verify = "ci"`. A bad
value dies naming the key in `mergemr.sh` (at start, whatever `merge_mr` says) and in
`forward`; `doctor` reports it, and warns on an entry naming no tracked file and on
`verify = "ci"` with `merge_checks = "if-present"`.

`[project.<name>.preship] delta` (#1241) is a TOML boolean, default `false`, per project
with no `[defaults]` layer (a `[defaults.preship]` table is never read). `true` opts the
project in to delta-mode re-verification (§7.5, **Delta mode**): a preship run on a head
that moved after a passing preship verifies it by its delta from `verified_head` when
`preship-preflight.sh mode` finds every condition met, and in full otherwise. Any other
value, a quoted `"true"` included, opts the project in to nothing: `mode` prints
`full preship.delta is not a boolean`, and `doctor` prints
`FAIL project.<name>.preship.delta` (an absent key prints no line).
`scripts/lib/preship-delta.sh` holds the key's one typed read, which `mode` (through
`preship_delta_enabled`) and doctor's check share. The key meets `merge_forward` in
`verified_by`: `mode` takes delta only from a head that `record` recorded, so after
`forward` records a head (`verified_by = forward`), the next preship is a full run.

`[capacity]` and `[project.<name>.capacity]` (#743) declare operator capacity: a shared
top-level table (operator hours, lane hours, the lane pool `max_lanes`, and a token budget
per week and per rolling window, in weighted input-token equivalents) and, per project,
`priority` (default 5), a lane cap, `paused`, a `deadline`, and operator-hour and token
reservations. In `[capacity]`, every key except `operator_hours_per_agent_hour` is required.
devagent does not know the subscription's limits: every value in the block above is an example.
Every number is declared: the token numbers are the operator's own, and relating the
subscription's limits (which may count raw tokens) to this budget is the operator's call.
`scripts/capacity.sh` (`scripts/lib/capacity.py`) resolves and validates both tables into a
JSON document (`capacity_schema` `"1.0"`) and exits 0, 2 (any argument), 3 (one stderr line
per violation, `capacity: <where>: <rule>`) or 4 (config missing, unreadable or not valid
TOML). A project cap may not exceed `capacity.max_lanes`; unpaused reservations must fit
the shared operator hours (within `1e-9`) and the effective budget
`min(tokens_per_week, tokens_per_window * windows_per_week)`, the product rounded half up
to whole tokens. Unknown keys and a
project table whose only key is `capacity` warn. A bare `doctor` reports it under a
`[capacity]` header after the per-project checks; `doctor <project>` does not. The priority
rule is the forecast's (planned, #744): lanes go to the lowest number first, and
ties go to the project holding fewer lanes, then by name;
tokens and operator hours beyond the reservations are shared by weight 1/priority.
The types, ranges, rule strings and document are pinned in `docs/configuration.md`
"Capacity"; #957 reproduces the rule strings.

`[hosts.<name>]` (#1152) names the other machines `/devagent:launch` reaches: a
`hostname` (this machine is the entry whose hostname matches its own, ignoring case) and an
optional `ssh` destination; `[launch] ssh_program` overrides the ssh program (default:
Windows OpenSSH under Git Bash when present, else `ssh`). `scripts/lib/hosts.py` refuses an
invalid table before anything runs (exit 3, one `launch: config: …` line per violation); a
missing config is no table. An `ssh` destination serves three uses, each one ssh call with
host-key checking enforced. `--list` asks each machine once, in parallel, with one fixed
remote command. `<project> <issue> [<host>]` (#1154, #1155) first asks every machine, in
parallel, whether it has the issue, then starts a session on the chosen one, both with a
second remote command: a constant locator program under `sh -c`, followed by `[--ask]`
and three values (the project name, the issue number and a time budget), each validated to
a safe alphabet on this machine and quoted for `sh`. Copying `[hosts]` to a machine therefore lets it list
sessions on the named machines and start them there. The keys, rules and lines are pinned
in `docs/configuration.md` "Hosts". `/devagent:devdoc-commit` (#1414) reads the same tables
for this machine's name only (§3.3).

**The launcher-to-target contract (#1154).** The locator reads the target's
`installed_plugins.json` (under `CLAUDE_CONFIG_DIR`, else `~/.claude`). It picks the
installed devagent with the highest version and prints one header line,
`devagent-launch v1 <version> <installPath>`, or `devagent-launch v1 -` when none is
installed. It then runs that install's `scripts/launch-target.sh <project> <n> <secs>`,
which prints exactly one JSON answer: `{"v": 1, "result", "code", "reason", "project",
"issue", …}`. `reason` decides the launcher's exit:
- `started`: 0;
- `busy` and `finished`: 7;
- `config`, `bad-issue-id`, `not-configured`, `no-origin`, `state-unreadable`,
  `agents-unreadable` and `windows`: 6;
- `untrusted`, `bg-error`, `not-listed` and `listed-failed`: 8.

The launcher derives the exit from `reason`, never from the answer's `code`. Two cases
are reported as "cannot answer" (exit 6): an answer with `v` above 1, which means the
target's devagent is newer, and a missing header. Every reason, its required keys and
every message live in `scripts/lib/launch_start.py`; `commands/launch.md` gives the
operator's view.

**The ask (#1155).** `launch-target.sh --ask <project> <n> <secs>` reads the target's
config, `devdoc_dir`, state file and the cleanup row of the issue's checklist, and writes
and starts nothing (not even on Windows, which it answers). Its one line carries
`"mode": "ask"`:
`{"v": 1, "mode": "ask", "result": "asked", "code": 0, "reason": "asked", "project",
"issue", "places": [...], "checklist": "none|open|finished", "os"}`, where `places` lists, in
the order `active`, `parked`, `context`, `pulled`, each state-file place that names the
issue, and `os` (#1156) is the target's `uname -s` cleaned by `platform.sh`'s
`_platform_token` (`(unknown)` when empty or failed). Its refusals (`config`, `not-configured`, `no-origin`, `bad-issue-id`,
`state-unreadable`) carry `"mode": "ask"` too. The launcher applies the rule itself: a
machine has the issue when `places` is not empty and `checklist` is `open`. A #1154
target, given the four words, answers a v1 `config` line with no `mode` key, which the
launcher reads as "too old to answer" (no answer), as it does an answer with `v` above
1; `render` never accepts an `asked` line as a start. `launch_start.py where` decides:
start on the one machine that has the issue; else refuse 7 when the answers decided it
(two or more have it, another machine than the named one has it, or none has it and no
host was named) or 6 when a missing answer did. #1156: before any connection the
launcher reads the issue's `platform` key (§13.1) from its own `WBS.md`, refusing (2) two
or more platforms, a malformed value, rows that disagree or an unreadable file, and
warning on stdout when `devdoc_dir`, `WBS.md` or a row naming the issue is missing; with
a platform, `where` then refuses the machine it chose when that machine's `os` maps to
another platform or to none (7), or when its answer carries no `os` (6), before any
start is sent.

### 3.3 Per-project state (`~/.claude/devagent/state/<project>.toml`)

Mutable. Out of git. One active issue per project.

The directory `$(devagent_home)/state/` holds, per project, `<project>.toml`
(this section), reap's `<project>.reaped.toml` and `/devagent:depends`'
`<project>.depends.toml`; the global pointer `_active.toml`; each TOML file's
`.lock` sidecar (`<name>.toml.lock`); the launcher notifications file
`notifications.jsonl`, its `notifications.jsonl.lock`, and any name a launcher
rotated it to (§7.3, #961); `post-gate-denylist-path`, one line holding the
resolved path of the denylist the leak gate first read (§9.1, #966); and
`hook-stamps/`, the guard hooks' per-guard-and-pin stamps, which doctor clears
(§8.1, #1234). Reap and
depends follow `DEVAGENT_STATE_DIR` when it is set; everything else here
follows `devagent_home`.

```toml
active_issue   = "Issue-676"             # or "Issue-Fork-42"; null when idle
issue_dir      = "~/src/devDoc/volk/Issue-676"
branch         = "fix/676-foo-bar"
baseline_sha   = "ed15328"
worktree_path  = "~/src/volk-wt/issue-676"   # set if worktree-based
spike_worktree_path = ""                     # #536: throwaway spike worktree while step 3 runs
last_step      = 9
last_step_name = "implement"
mr_url         = "https://github.com/gnuradio/volk/pull/842"   # set after ship
ci_seen_head   = "1443d97dbcf82a95eca477ceb21b2524bb29a244"   # #782: MR head CI last saw
ci_seen_at     = "1761700000"                # #782: epoch secs it was first seen (grace clock)
revision       = 1
updated_at     = "2026-05-19T14:32:00-04:00"

[parked]                                  # explicitly parked, distinct from idle
"Issue-Fork-12" = true
"Issue-203"     = true

[pulled]                                  # #1155: every issue pulled on this machine
"Issue-676" = true
"Issue-203" = true

[claims]                                  # #719: who holds each pulled issue's claim
"Issue-676" = "github:1001"

[released]                                # #719: released quarantines no pull has finished yet
"Issue-203" = true

[efficiency_closed_here]                  # #1169: issues cleanup closed on this host
"Issue-670" = true
```

`[pulled]` (#1155) holds boolean-true keys like `[parked]`: every issue pulled on this
machine, pinned or not. `pull.sh` adds the key after its promote (`state_add_pulled`,
creating the file if needed); cleanup removes it with the issue's `[context.<issue>]`,
`[displaced]`, `[parked]`, `[claims]` and `[released]` entries in one transaction (`state_issue_forget`). Nothing
else writes it; `/devagent:launch`'s ask reads it, and an issue dir it names counts as in
flight for cleanup's unowned report.

`[claims]` (#719) holds one string per issue, `<backend>:<account id>`: the account
that held the issue's claim when this machine last pulled it. `pull.sh` writes it
(`state_claim_set`) after `[pulled]`, only under a trust policy in scope, whether the pull
made the claim or found it its own. It is a record: the tracker decides who holds an
issue (§8.2, "The claim at pull"). A state file with no claim has no such table.

`[released]` (#719) holds boolean-true keys: an issue whose quarantine was released
after work had begun, from the pull that saw the release until a pull of it passes.
That pull removes the `QUARANTINE` file at once, even when it then refuses, so the
file never stops a command on an issue that is free; the entry tells the next pull to
restore the issue's context and return its `[P]` row to `[~]`. `park`, `resume`
and cleanup remove it too.

`[efficiency_closed_here]` holds boolean-true keys like `[parked]`: the
issues this host's cleanup closed, which an efficiency review has not
necessarily covered yet. Only `efficiency.sh <project> --due <issue>` writes
it, in one `transact` that adds the closing issue and prunes entries with no
close stamp or one older than 30 days. Other projects' `--due` runs read it
lock-free, with the Windows sharing retry. A project is due when its counted
entries reach `[project.<name>].efficiency_review_every` (default 10, 0 = no
line; a per-project key with no `[defaults]` layer) or one closed 21 or more
days ago.

Parked issues are represented as boolean-true keys under a `[parked]`
table rather than a TOML array. Rationale: per-issue add/remove is a
direct key write/delete (no read-splice-write of an array), which
composes better with future per-issue metadata (e.g.,
`[parked."Issue-12"]` table with `parked_at`, `reason`, etc.) if we
ever need it. Order is not preserved; v1 does not depend on order.

Per-issue context (#98, #240): the keys `branch`, `baseline_sha`,
`worktree_path`, `spike_worktree_path`, `mr_url`, `revision`, `pending_comments_file`,
`last_step`, `last_step_name`, `ci_seen_head`, `ci_seen_at`, `verified_head`, `verified_by`,
`preship_pin_head` and #1240's preship record below belong
to the active issue, not the project (`STATE_ISSUE_KEYS`, `scripts/lib/state.sh:147`). Park, resume,
pull and cleanup save, restore and reset them together, and `tests/issue-key-coverage.bats` fails
when a script writes a per-issue key they do not handle (#1363). An issue parked by a version that
did not save the verified head or the pin resumes with them empty, so with `merge_mr = true` mergemr
stops at rule 10 until a preship passes. Two #885 keys are written by
`scripts/preship-verified-head.sh`: `preship_pin_head` (the
head preship's `pin` handed the verifier) and `verified_head` (that head, recorded by
`record` after every verification passed; `mergemr.sh` merges only at it). `record` checks
`preship.md`'s verdict and age (#1062): it refuses, writing nothing, when the report is
missing or unreadable, unchanged since pin, or does not end with a PASS verdict outside a code
fence (`preship_report_parse`'s `closing` line, printed also for a report whose verdict it
calls `unknown`; a `Verdict: FAIL` quoted in a fence and an unclosed fence refuse too), or when the pin
has no `preship_pin_report`. #1125 adds
`verified_by` beside them, in the same transaction: `preship` from `record`, `forward`
from `forward`, empty for a legacy record; mergemr reads any other value as `forward`.
`revise` clears all three. #1240 adds the preship record, twelve keys
with #1062's `preship_pin_report` (`PRESHIP_RECORD_KEYS`,
`scripts/lib/preship-report.sh`; also in `STATE_ISSUE_KEYS`, so pull and cleanup reset them
and park/resume carry them). `pin` writes `preship_pin_tree` (`clean`|`dirty` by
`git status --porcelain --untracked-files=no`), `preship_pin_baseline` and
`preship_pin_inputs` (the input digest; empty when it cannot be computed) beside
`preship_pin_head`, and `preship_pin_report` (#1062: the sha256 of the `preship.md` it
found, so an earlier run's, or `none`). `verdict` writes `preship_verdict` (`pass`|`fail`|`unknown`),
`preship_verdict_head`, `preship_verdict_failed`, `preship_verdict_report` (the report's
sha256), `preship_verdict_model`, `preship_verdict_inputs`, `preship_verdict_baseline` and
`preship_verdict_tree`: first `unknown` at the pin, then all eight in one transaction.
`verdict-show` reads them. `revise`, and sow's rule-4 recovery of its write, clear all
twelve; `record` clears only the pin head, and `forward` leaves the record. A consumer
reads report content only from the file whose sha256 is `preship_verdict_report`, in
`preship.md` or `analysis/*preship*.md`, never `analysis/rejected/`. A run that never
reaches `verdict` leaves the older record, which consumers re-check by head, inputs,
baseline, tree and report hash; a non-zero `verdict-show` (a read error, a failed digest,
HEAD off the branch) reads as `verdict none`. `inputs match` covers the digest's entries
only: `mr.md`, `analysis/*suite-count*` and a root-level `review.md` are not inputs.
#1163 and #1164 add writers that must clear the same keys. Since #240 the
**`[context.<issue>]` sub-table is the authoritative home** of these
keys; the top-level copies are a compatibility **mirror**, maintained
only while that issue is the shared `active_issue`. Per-key reads follow
this truth table (`state.sh:173–176`):

| lookup condition | read result |
|---|---|
| `[context.<issue>]` has the key | the table value (always wins) |
| table miss, issue == `active_issue` | the top-level value (adopt-on-first-write migration for pre-#240 state) |
| table miss, issue != `active_issue` | the `state_init` per-key default |

The mirror predicate is evaluated INSIDE the write lock (`set-many-if`,
#240/#327), so a concurrent `pull` cannot flip `active_issue` mid-write
and launder one issue's keys into another. Consequence for tools/agents:
read and write per-issue keys via `state_issue_{get,set}` (or the
`[context.<issue>]` table directly) — hand-editing the top-level keys is
ignored whenever a context entry exists.

The snapshot/restore helpers (`state_context_{save,restore,clear}`,
`scripts/lib/state.sh`) drive the lifecycle: `park` snapshots the active
issue into its `[context.<issue>]` and resets the top level to defaults;
`resume` restores the snapshot and deletes it; `pull`/`resume` snapshot a
displaced in-flight issue AND park it, tagging it in a top-level
`[displaced]` marker table so the advertised recovery
(`/devagent:resume` | `/devagent:switch`, which both key on `[parked]`)
finds it (#415). A quarantined active issue is never displaced (#1280):
`pull` and `resume` refuse with `quarantine-refused`, as `switch` does (§3.8).
A displacement-park is distinguished from an operator
park by that marker: re-pulling a **displacement**-parked issue RESTORES
its snapshot (resume semantics), while re-pulling an **operator**-parked
issue GCs it (fresh start, the #98 MAJ-1 invariant). Every path that makes
an issue active or ends a park (`park`, `resume`, `pull` restore/GC,
`cleanup`) clears the `[displaced]` marker so it cannot leak. `cleanup`
resets to defaults. `[context]` is deliberately separate from `[parked]`:
saved context is orthogonal to parked-ness, and `state_list_parked` lists
only scalar keys. A future full `[issues.<id>]` nesting (Epic #61 end state)
would re-point
these helpers without changing callers.

**Renumbering support (#558).** `scripts/migrate-checklist-numbering.sh`
migrates an in-flight checklist between numbering schemes, keyed by step NAME
(`--all` walks configured projects, `--dry-run` previews, `--reverse` undoes the
#885 renumber (back to the #558 scheme), `--reverse-558` undoes #558,
`--include-completed` overrides the completed-record waiver).
`scripts/rebaseline.sh` (#885) re-keys `baseline_sha` to the merge base after a
merge-forward of the base branch into the issue branch, so the diff later steps
read is the branch's own; it refuses off-branch, an ambiguous (criss-cross) base
or a base that would move backwards.
`scripts/lib/check-step-pairings.py` is its CI counterpart: it asserts every
name-adjacent step/number pairing on live surfaces and, with `--list-bare`,
emits the undecidable bare-`step N` sites for human triage. `checklist_mark`
takes an optional 4th argument — the calling step's own NAME — and refuses to
write when the number's row carries a different name; every script-backed step
passes it. Without the name, a mark of a number that is absent from the active
revision block but present in an older one is refused outright rather than
falling through to the older row (#589). `checklist-mark.sh --by-name` marks by
step name for callers that run outside a revision block, and dies when no row
carries the requested glyph after the write (#589). Lines that deliberately cite pre-#558 numbers
carry a `#558-old-scheme` marker so the checker exemption is greppable.

All writes to the TOML state files go through `scripts/lib/_toml.py`, which
holds an exclusive lock (`fcntl.flock` on POSIX, `msvcrt.locking` on
Windows) on a sibling `.lock` file across the entire read-modify-write
cycle and writes via tempfile + atomic `rename`. Readers do not need to
lock — POSIX guarantees `rename` atomicity, so they see either the prior
consistent state or the next. Windows lacks that guarantee (a reader
holding the file open makes the replace, or its own open, raise a
transient sharing violation), so the racing sites bounded-retry that
transient error on Windows only (`_retry_windows_share`, #293); on POSIX
the retry is a passthrough.
The notifications file is the exception: it is appended to, never
rewritten, only through `scripts/lib/notify.sh` and its helper
`scripts/lib/_notify.py`, under its own `notifications.jsonl.lock` (§7.3).

#### devDoc repository lock (#749)

The devDoc repository is shared by every project's `devdoc_dir` and by every
concurrent session, so devagent's writes into it are serialised by ONE lock
per repository (`scripts/lib/devdoc-repo.sh`):

- **Location.** `<git common dir>/devagent-devdoc.lock/`, the common dir taken
  from `git rev-parse --git-common-dir` and canonicalised (`pwd -P`), so every
  linked worktree and every environment sharing the checkout (Git Bash, WSL
  under `/mnt/c`) resolves the same directory. `mkdir` is the acquire (no
  `flock` in Git Bash).
- **Outside git.** With no `.git` entry at `devdoc_dir` or any ancestor, the
  side lock `<devdoc_dir>/.devagent-wbs.lock/` is used (it still guards
  `WBS.md` writes and those of its estimate ownership record,
  `WBS-ownership.jsonl`, §13.8). A `.git` entry whose `rev-parse` fails is NOT treated as
  outside git: the caller refuses with "cannot determine the devdoc lock",
  naming the fix (git on PATH, `safe.directory`).
- **Holder record.** `holder` inside the lock dir, six lines: `token=<pid>.<epoch
  seconds>.<RANDOM>`, `pid=`, `host=`, `issue=` (or `-`), `start=` (UTC,
  `%Y-%m-%dT%H:%M:%SZ`), `cmd=` (the script's basename).
- **Reentrancy.** The holder exports `DEVAGENT_DEVDOC_LOCK_TOKEN`; a child whose
  token is well-formed (`^[0-9]+\.[0-9]+\.[0-9]+$`) and equal to the record's
  `token=` neither acquires nor releases. Any other token is ignored and the
  child acquires on its own.
- **Bound.** A contended acquire prints one `waiting for devdoc lock` line naming
  the holder, polls every 0.2 s, and gives up once
  `DEVAGENT_DEVDOC_LOCK_TIMEOUT` seconds of wall-clock time have elapsed
  (`^[0-9]{1,5}$`, default 60, `0` = one attempt; any other value warns once
  and uses 60). This variable is defined here only.
- **Shared deadline.** A run that waits on the lock more than once (cleanup:
  hold 1, the reconcile's write, hold 2, the devDoc sync's hold) exports
  `DEVAGENT_DEVDOC_LOCK_DEADLINE` (epoch seconds, now + the bound, or an
  earlier one already set) before its first lock section. Every acquire in
  that run and its children gives up at the earlier of its own bound and that
  deadline, always after at least one attempt, so the run's waits for this lock
  total at most the bound and stay under a caller's 120 s command timeout.
- **Index lock (#1056).** Any git process (an IDE, a hand command) can hold the
  repository's own `index.lock` for a moment, and does not take the devDoc lock.
  A devDoc `git add`, `git commit` or `git rm --cached` that fails on it, and the
  sync's move, is repeated every 0.2 s for up to `DEVAGENT_DEVDOC_INDEX_WAIT_MS`
  milliseconds (`^[0-9]{1,5}$`, default 3000, `0` = one attempt; any other value
  warns once and uses 3000). `DEVAGENT_DEVDOC_INDEX_POLL_MS` (same form, default
  200) is that pause, a test seam that `scripts/lib/devdoc-repo.sh` reads on every
  run; the last pause is cut to the time left. The clock starts at the first such
  failure. Only git's `'<path>index.lock': File exists` is repeated, read from its
  stderr under `LC_ALL=C`, which a devDoc commit hook sees too: a `Permission
  denied`, a failing hook or anything else is reported at once. The wait happens
  under the devDoc lock, which is why it is short, and the shared deadline above
  does not cap it. An `index.lock` is never removed;
  past the bound the failure names it. `statusreport`, `efficiency --close`,
  filing, ship and step 21's sync wait at most one bound each; a close, at most
  four (two register layers, its own commit, the sync's hold). The sync's hold
  has one clock for its pre-check and its move, so the move may get no retry.
  A move that git refuses over another process's merge or cherry-pick, or over
  unmerged entries, is not undone: git wrote nothing, and the undo would reset
  that conflict's index entries.
- **Remedy.** The give-up message names the path and the holder and prints the
  stale-lock removal `rm -f '<path>/holder' && rmdir '<path>'`, to run only when
  no devagent run started at the recorded time is still running on that host,
  in that environment (the pid is that shell's own, not a Windows pid). It
  frees an empty lock dir and nothing else. Stale locks are never removed
  automatically.
- **No network under the lock.** A holder runs only local git and file writes;
  tracker and forge calls happen before the acquire.
- Release is the holder's EXIT trap; the pothole register's per-file
  `<register>.lock` (the drain, #611) is unchanged and nests inside.
- **devDoc sync (#1148).** After hold 2 is released, cleanup syncs the
  repository with `origin` (`devdoc_sync`; with `commit_devdoc = true`, the
  devDoc in git, and an `origin`). Its ask (`ls-remote`), fetch and push run
  unlocked. One short hold of its own covers the re-check, the HEAD read, the
  `merge-tree` + `commit-tree` merge and the `merge --ff-only --no-autostash
  --no-overwrite-ignore` move; that acquire waits at most until the shared
  deadline, and a busy lock skips the sync for that close. The network calls
  share one budget, `DEVAGENT_DEVDOC_SYNC_SECS` (1-99999 seconds, default 30,
  read with `_ci_secs`): each call is bounded by what is left of it, measured
  in microseconds, lock waits excluded, and no call starts with under 1 s left
  (`timeout 0` means no bound). `bounded_call`'s 5 s kill grace makes the worst
  case the knob plus 5 s (whole seconds under bash < 5). A close's bounded parts
  then stay inside its 120 s command timeout: 60 s of lock waits, 35 s of
  sync and up to 12 s of index-lock waits, leaving 13 s for the WBS reconcile's
  tracker calls, which are not bounded. This variable is defined here and in `commands/cleanup.md`; it also
  bounds step 21's sync, as a budget of its own (`commands/updatewbs.md`).
- **Step-21 sync (#1149).** `wbs update` (step 21, and a hand-run
  `/devagent:wbs update`; never cleanup's own reconcile) runs the same
  `devdoc_sync` in its `no-push` mode before its tracker calls, under cleanup's
  gate plus `--offline`. It fetches unlocked and moves under one short hold,
  but its acquire is one attempt (`DEVAGENT_DEVDOC_LOCK_TIMEOUT=0` for that
  acquire only): a busy lock skips the sync, and the reconcile's write that
  follows keeps its full bound. No network call runs under either hold. The
  budget is the same `DEVAGENT_DEVDOC_SYNC_SECS`. It never pushes: a diverged
  run leaves one `devagent` merge commit, `devdoc: merge origin/<branch> into
  <branch> (<issue> wbs update)`, for the next cleanup to push. A refusal or
  skip prints one `info` line ending "This step uses this machine's copy; the
  next cleanup syncs again." and the exit is unchanged. Step 21 refuses every
  conflict as before; only a clean merge's `WBS.md` is merged by entry there
  (#1365, below).
- **Merge by entry (#1365).** When git's merge conflicts, cleanup's sync
  (push mode only) first tries to merge the conflicted files by entry. The
  eligible paths are `_DSE_ENTRY_PATH_RE`: a project's `WBS.md` and
  `WBS-ownership.jsonl`, and a pothole register (`templates/potholes.md`,
  at the top or under a project folder). A register is eligible only when
  `potholes.sh` is loaded and the resolved config names it as a layer.
  `_devdoc_sync_entry`, inside the sync's hold, reads the base, ours and
  theirs blobs of every eligible path changed on both sides, so a file git
  merged cleanly is merged again by entry; a path absent on either side, or
  from git's merged tree, is left to git. It runs
  `scripts/lib/devdoc-merge.py` (bounded at 10 s a call), and again after
  each refusal on a path git merged cleanly, which then keeps git's blob. It
  builds the merged tree in a temporary index under the sync's temporary
  directory; nothing else is written before the move. The rules are fixed:
  - each WBS row is one entry, keyed by its issue (a row without one by its
    parent, text and place among same-text siblings); each value group
    merges three-way against the base, and a value only one side changed is
    taken. On a row both sides added, a group only one side holds is taken,
    and so is a field only one side holds when the group's other fields are
    equal (an `mr` beside equal `glyph` and `status_src`); any other
    group both hold with different values follows the rules below or
    refuses;
  - the status group is `glyph`, `status_src` and `mr`, and it moves as a
    whole. The further-along glyph wins by rank: `[x]` and `[-]` 3, `[~]`
    2, `[ ]` 1. With equal glyphs, `status_src` decides: `tracker` >
    `checklist` > `mr` > absent;
  - a real title beats the placeholder (the issue id), and its side's parent
    comes with it, so the row stays under its epic;
  - `depends_on` keeps the entries both sides kept, then the entries either
    side added;
  - a row moved, added or deleted on one side is placed by the sides' order;
    when both sides reordered one parent's rows, both sides' moves are kept
    if they moved different rows (a moved row is one off that side's longest
    common subsequence with the base, and goes right after the row it follows
    on that side, wherever that row ends up, so either side merging gives the
    same order); when both moved one row to different places, ours' order is
    kept. Lines both sides moved after the rows they each added there are
    written once, after the last of those rows, and refuse when those rows
    are not next to each other, when a side changed those lines, or when one
    side has them after two of its rows;
  - an ownership record changed on both sides takes the side that agrees
    with the merged row;
  - pothole entries added on either side are all kept, once each, and an
    entry extended on both sides keeps both additions, with its citations
    last.

  It refuses on any other conflicted file, a conflict that is not text, two
  or more merge bases, a value no rule covers (`[x]` against `[-]`, an
  unranked glyph, two real titles, two different values of any other key,
  equal status with a different `mr`), an entry changed on one side and
  deleted on the other, and a merged file that would add a parser warning or
  a register violation (`potholes_file_check`). The refusal keeps the
  `conflict` reason and today's hand-merge remedy, changes nothing, and names
  the file, the entry and the key: `merging origin/main conflicts in
  proj/WBS.md: Issue-1 priority: 'P1' here, 'P2' on origin/main (merge base:
  'P3')`. A merger that fails refuses the same way, ending `the entry merge
  failed (exit <N>)`, with the first line of its stderr, or `(timed out after
  10 s)`; a timeout's remedy is the next close, which tries the merge by entry
  again (a hand merge only if it times out again). A file git merged cleanly whose entry merge refuses keeps git's
  result, and one `info` line names the file and the refusal; only a
  conflicted file can be the refusal. On a clean git merge, in cleanup and at
  step 21, a `WBS.md` changed on both sides is merged by entry too (git's
  text merge can leave a moved row twice). A file git merged cleanly, in
  either case, keeps git's blob unless git's text is defective:
  `devdoc-merge.py --same` reads it with the merger's own readers, and an
  issue on two rows, or rows, values or parents (entries, for an ownership
  file or a register) other than the entry merge computed, is a defect. So a
  clean merge that kept both sides' moves is kept. When the entry merge would
  refuse there, the sync keeps git's result and prints the `info` line. When
  the merger fails there, it keeps git's result and warns once with the reason
  `entry-merge`, naming the file and the exit code (`devdoc_sync` returns 1;
  the outcome stays `merged`). A merge commit whose tree the entry merge
  changed carries a second paragraph, `Merged by entry: <path>, <path>`.
- **Per-step commits (#1055).** Each devDoc path is committed by the step
  after which it stops changing often:
  - filing (`capture/file.sh`): `Captures/<slug>/`, after `filed.toml` is
    written, the URL is on stdout and the last link is tried (#1390), subject
    `devdoc: file <slug> as <repo>#<issue_num>`; `--links-only` commits it again
    as `devdoc: links of <slug> (<repo>#<issue_num>)`;
  - ship (`ship.sh`): the issue folder, after its row, its log line and the
    URL, and on the zero-diff skip too, subject `devdoc: <issue> ship`;
  - cleanup: the issue folder again, plus a changed `WBS.md`;
  - statusreport: its report;
  - efficiency: its review, by pathspec under the lock (`--close`, #1168);
  - the register drain: the pothole register layers;
  - `devdoc-commit-target.sh` (#1388), which no step runs: every item nobody is
    editing, one commit and one lock hold each, as devagent with no sign-off,
    subject `devdoc: <path> devdoc-commit` (below).

  Every commit goes through `devdoc_commit_paths` (#1056), runs under this lock
  and is pathspec-scoped to its own paths, so another session's staged or dirty
  paths stay as they were. A `git status` that fails there is a failure of the
  commit, never "nothing to commit". Filing and
  ship commit as `devagent <devagent@local>` with no sign-off, through
  `devdoc_commit_dir`, under cleanup's gate (`commit_devdoc = true`, read
  through `permission_value`, and the devDoc in git; outside git is a silent
  skip). They are best effort: the lock wait is bounded at 10 s unless
  `DEVAGENT_DEVDOC_LOCK_TIMEOUT` is set; it refuses mid-merge, mid-rebase,
  mid-cherry-pick, mid-revert and on a detached HEAD; any failure prints one
  `devdoc commit of <dir> skipped - <reason>; <remedy>` warning, where the
  remedy is the hand commit when it is safe to print, and the step's exit is
  unchanged. A capture edited after filing is not re-committed and shows in
  cleanup's unowned report. These commits stay local until the next cleanup's
  sync pushes them.
- **Quiet items (#1388).** `scripts/devdoc-commit-target.sh` commits, on this
  machine, what no step has committed yet and nobody is editing. A program calls
  it; `/devagent:devdoc-commit` is its command (below). It never pushes and calls
  no other machine.

  ```
  devdoc-commit-target.sh v1 <list|commit> <quiet-minutes> <seconds>
                          [--item <name>]... | [--hold <name>]...
  ```

  Both numbers are whole and from 1 up; the script reads no default from the
  config. `list` takes no names. With `--item`, only the named items are
  committed; with `--hold`, every quiet item but those. It covers each repository
  that holds a configured `devdoc_dir` and has a project with `commit_devdoc`
  true. In one that also holds a configured `source_dir`, only the `devdoc_dir`s
  count.

  An *item* is an issue folder, `Captures/<slug>`, a file directly in
  `Captures/`, `WBS.md` with `WBS-ownership.jsonl`, `templates/potholes.md`, or
  else the first folder or file below the project (below the repository's top,
  where no project owns it). It is committed whole or not at all. Its name is its
  path from the repository's top, or `<toplevel>//<path>` when the configured
  projects use two or more repositories. It is *quiet* when no file in it,
  changed or not, was modified in the last `<quiet-minutes>`; a deletion counts
  from the nearest folder that still exists. Only file times count, so a file that
  keeps an old time when it arrives (`mv`, `cp -p`, `rsync -a`) does not make its
  item busy. Each item is judged again under the lock, just before its commit. One
  that another session committed meanwhile gives no record, or `unknown` when the
  caller named it; one that is still changed but that git did not find again is
  held as `failed`.

  The answer is one JSON object per line, ASCII, each written as soon as it is
  known:

  ```
  {"v":1,"type":"begin","action":"devdoc-commit","mode":"commit","quiet":90}
  {"v":1,"type":"item","name":"fleet/Issue-144","state":"committed","age":7260,"holds":[]}
  {"v":1,"type":"item","name":"fleet/Issue-7","state":"held","age":60,"holds":[{"why":"busy","text":"changed 1 min ago"}]}
  {"v":1,"type":"note","why":"off","name":"/home/u/docs","text":"no project there has commit_devdoc = true"}
  {"v":1,"type":"end","result":"done","items":2}
  ```

  `state` is `committed`, `held` or, in a listing, `quiet`; a listing adds
  `flight` (true or false), except to an item held for `time`. `age` is in
  seconds, or null when nothing could be dated. `name` is exact and is what
  `--item` and `--hold` take; a byte of it that is not UTF-8 is a lone surrogate
  (`\udc80` to `\udcff`), as Python's `surrogateescape` reads and writes it. In
  every `text` a control character is a `?`. The notes are `off` (a repository
  left out), `bad-repo` (git cannot read one) and
  `unseen` (git could not read a folder, so items may be missing). A run that
  cannot start or go on ends with `{"v":1,"type":"failed","why":…,"text":…}`,
  where `why` is `protocol` (another version was asked for), `usage`, `config`,
  `bad-hold` (a held-back name matches no item; nothing was committed) or
  `crash`. An answer whose last record is neither `end` nor `failed` was cut off.
  A reader ignores the fields, notes and holds it does not know; a changed
  meaning raises the version.

  The result is `done` (exit 0), `incomplete` (exit 3) or `failed` (exit 1). Every
  reason an item is held for is reported:

  <!-- devdoc-commit holds -->
  | Hold | Why | Naming the item lifts it | Leaves the run incomplete |
  |---|---|---|---|
  | `busy` | not quiet | yes | no |
  | `large` | a changed file over 10 MB | yes | yes |
  | `key` | a changed file holds a private key block | yes | yes |
  | `deleted` | all its tracked files were deleted | yes | yes |
  | `off` | `commit_devdoc` is not true for its project | no | no |
  | `trust` | the trust check of its project refused, or did not run | no | yes |
  | `nested` | it contains another git repository | no | yes |
  | `state` | the devDoc is mid-merge, -rebase, -cherry-pick or -revert, or on no branch | no | yes |
  | `branch` | the repository also holds a source, and its default branch is not checked out | no | yes |
  | `conflict` | a file has an unresolved conflict | no | yes |
  | `quarantined` | the issue is quarantined | no | yes |
  | `unreadable` | a path in it cannot be read | no | yes |
  | `lock` | another run holds the devDoc lock | no | yes |
  | `failed` | git could not commit it | no | yes |
  | `time` | the time limit passed before it was started | no | yes |
  | `kept` | the caller held it back | no | yes |
  | `unknown` | a named item that has no change | no | yes |

  An item that is `busy` was not due, so it never makes a run incomplete,
  whatever else holds it. A listing is incomplete only when it could not show
  every item. A note other than `off` makes either one incomplete. The time limit
  starts no further item; the one in hand finishes, and waits at most 10 s
  (`DEVAGENT_DEVDOC_LOCK_TIMEOUT`, when it is set) for the devDoc lock. After one
  wait that ran out, each later item in that repository gets a single attempt.

  The script also calls itself as `devdoc-commit-target.sh gate <project>`, one
  project's trust check and permission in a process of its own. That form is
  internal and answers no records.

  *The command (#1414).* `scripts/devdoc-commit.sh`, the script of
  `/devagent:devdoc-commit`, runs the script above on this machine and prints its
  records as a report. It adds no rule about an item and needs no Claude session:

  ```
  devdoc-commit.sh [--here] [--quiet <minutes>] [--time-limit <seconds>]
                   [--unattended | --list | --item <machine>:<item>... | --hold <machine>:<item>...]
  ```

  The last four exclude each other; with none, every quiet item is committed.
  The quiet time is `--quiet`, else `[defaults] devdoc_quiet_minutes`, else 90; the
  time limit is 300 seconds by default. `--here` changes nothing yet (#1413). An
  item is named with its machine, which must be this one: its `[hosts]` name, else
  `local`. The first `:` ends the machine. `--item` is refused in a session marked
  as unattended. The page passes `--slash` on its first call, which the usage
  leaves out: with none of the four it means `--list`, or in a marked session
  `--unattended`, so that the script decides which. With one of the four it changes
  nothing, so an operator's own `--hold` or `--item` commits with no listing first.

  Bad options, another machine's name and bad config values are refused before the
  script above starts. That script refuses a missing config, and a `--hold` name that
  matches no changed item, before its first commit. So a refused run has committed
  nothing.

  The report has one line per record, printed as the record arrives, under this
  machine's name: `committed`, `held` or `quiet` with the item and its reasons, `left
  out` for an `off` note and `not read` for any other known one. A listing adds the age,
  and `in flight`. The last line is the result with its counts, or the reason of a
  failed run, and the exit status is the result's. Only an `end` or a `failed`
  record proves how a run ended: without one the run is `failed`, with a note, for
  a commit run, that some items may have been committed. An interrupt, a
  termination or a hangup that reaches the whole run ends it that way too. One that
  reaches only `devdoc-commit.sh` does not stop it: it goes on to its end, and the
  report gives the real result. That each line is out
  before the next commit starts is not enforced: the script above does not wait
  for its reader.

`WBS.md` itself is replaced atomically under the lock (`write_document`,
§13.2), and its replace retries a `PermissionError` for about 8 s (20
attempts, 0.05 s doubling to 0.5 s) on EVERY OS, unlike the state files'
Windows-only `_retry_windows_share` (Issue-565: one rule per surface, each
bound stated once). Its readers are editors that hold `WBS.md` open for
seconds, not millisecond state reads, and WSL hits the same violation
(`EACCES`) replacing a `/mnt/c` file a Windows program holds (measured). A
`parse_file` read that lands inside a Windows replace is retried through
`_retry_windows_share` (measured: 8 failures in 125 replaces without it).
The test seam `DEVAGENT_TEST_WBS_REPLACE_FAILS=<N>` is read only by
`write_document`; no script sets it.

Adjacent state files:

- `~/.claude/devagent/state/<project>.statusreport.toml` — `last_pin`, `last_pin_by`
- `~/.claude/devagent/state/<project>.reaped.toml` — content hashes of items already reaped into captures (for idempotence)


`~/.claude/devagent/state/staging/` (#715) holds a fetched ticket under a
trust policy until pull's floor passes (§9.3): one
`<project>.<issue_id>.XXXXXX/` dir per pull (mode 0700; the root too). It
holds the post-fetch reads (#953, `scripts/lib/sow.sh`): `fields.json`
(`issue-fields`), `events.tsv` and its parse `events.jsonl` (`events`),
`kinds.tsv` (`events --kinds`), `crecs.jsonl` (`comment-records`, parsed),
`granted` (the account ids `trust_grants` granted) and `comments.json` (the
trusted set); the provenance decision's files (#716,
`scripts/lib/provenance.sh`, §8.2): `params.json` (the fold's parameters:
the policy's keys, how far the read got and the release), `actors.tsv`
(whom the trust predicate is asked about), `approvers` and `reporters` (the
ids it granted for each role) and `provenance.record` (the fold's line);
and `allow.json` (the policy's `allowed_chars`, #923). The
render deletes every one of them (all but the candidate and its two
sidecars), so the title, body and comment text are on disk outside the
candidate only while it runs. Then the candidate `issue.md`;
`issue.md.mixed.json`, the mixed-script record (#923) that a later verdict
source (#717's screen) reads as `<candidate>.mixed.json`; and
`issue.md.spans.json`, the byte bounds of each scanned field (#953), which
the floor's `chars` check reads. The screen (#717) writes a third,
`issue.md.screen`, its record (§9.3), which pull keeps as `screen.md`, and
runs its CLI from a fresh dir under `${TMPDIR:-/tmp}` (never in staging),
with a `.screen.XXXXXX/` work dir beside the candidate for its input and
reply. The sidecars are never promoted and go with the dir. It is outside git and must
not resolve inside the project's `devdoc_dir` (pull dies before creating
anything if it does). Every exit removes the dir:

| Exit path | Staging dir | Devdoc tree |
|---|---|---|
| PASS | the candidate is copied, then the dir removed | `mkdir -p` the issue dir, `issue.md.tmp`, `mv`: the pull's first devdoc write |
| QUARANTINE | removed before the label write | pre-work: the marker only, plus `screen.md` when the screen ran (#717); in-work: old files untouched but `screen.md`, slot cleared (#714) |
| a failed or unsupported `issue-fields` read, a malformed structured read, no verdict, a malformed `sow_hash`, any die or refusal, INT, TERM | removed by pull's `trap staging_discard EXIT` | nothing written |
| KILL, power loss | swept by the next trusted pull (dirs older than 60 minutes) | nothing written |

### 3.4 Secrets (`~/.claude/devagent/secrets/`)

```
volk.github.pat       # mode 600, dir mode 700
volk.gitlab.pat
volk.jira.pat
volk.ssh              # symlink to ~/.ssh/<key> if SSH used
```

Scripts never read tokens directly. They invoke `auth/<backend>.sh exec
<project> -- <cmd>` which sets the relevant env var (`GH_TOKEN`,
`GITLAB_TOKEN`, etc.) and executes. Tokens never appear in `ps`, shell
history, or argv.

A future `--keyring` mode swaps file storage for libsecret/Keychain.
Caller contract unchanged.

### 3.5 Per-issue directory (`<devdoc>/<dir_prefix><N>/`)

```
Issue-676/
├── checklist.md                         # the canonical workflow tracker
├── issue.md                             # the fetched issue + comments; under a trust policy, the trust render (§9.3): trusted comments only
├── sow_hash                             # #953: the statement-of-work hash the current plan was built from (§8.2); under a trust policy only
├── screen.md                            # #717: the screen's record (§9.3): every screened outcome and the human-PASS skip; under a trust policy only
├── intent.md            # #284: operator-intent digest for dispatched planning
├── potholes-promotion.md   # #586/#611/#612: staged register ops (add/retire/amend), one `op:` block each with its `layer:`; drained by cleanup
├── .devagent-step-models  # optional: per-issue model steering — a bare token (checking steps, #291) or keyed `checking:`/`thinking:` lines (both classes, #561); §7.4
├── .devagent-oneshot-ack  # optional, oneshot tier only (#595): a non-empty reason that acknowledges the no-repo-diff boundary check as unmeasurable for this issue; cleanup then warns instead of refusing; persists across revisions
├── .devagent-selfcert-ack  # optional (#1097): line 1 `<verified_head 40-hex> <reason>`, written by the operator only; acknowledges a self-certifying diff for that head (mergemr rule 21)
├── imPlan.md
├── imPlan-potentialFutureEnhancements.md
├── actualWork.md
├── mr.md
├── analysis/
│   ├── 2026-05-19-cppcheck.txt
│   ├── 2026-05-19-clang-tidy.txt
│   └── 2026-05-19-asan.txt
├── evidence/                            # #1097: <YYYY-MM-DD>-gitbash-<stem>-<sha>.txt, a hand-run Git Bash transcript (line 1 the pinned head), the fallback preship rule 1a accepts
├── revisions/                           # populated by /devagent:revise
│   └── r2/comments.md
├── posts/                               # #927, #967: tracker posts (<NN>-<kind>.md, .review.md, .state, .pending, and an edit's .base.md), staged and sent by scripts/post.sh (§9.1)
├── questions/                           # #962, #1244, #965: question records (<NN>-<step>.md: in-session asks, answered questions, notify-only questions), the .performed-<NN>-<tag> markers of options whose action has run (§7.6), and .lock
├── STUCK                                # sentinel; present iff a step is [!] or the issue is held on an operator question (§5.3)
└── QUARANTINE                           # #714: cache of a tracker-anchored hold (scripts/lib/quarantine.sh)
```

`sow_hash` (#953) is one line: the 64 lowercase hex digits of the
statement-of-work hash (§8.2) that the current plan was built from, the plan
baseline that #893 and #718 read. It lives in the issue directory, not in
state, so park, resume, displacement and re-pull leave it alone. Only pull
writes it, under a trust policy in scope, after its promote block, by
§8.2's rules; with trust off nothing reads or writes it. A pull whose
post-fetch read failed passes only under `provenance = "optional"`, on the
reporter fallback, and never after a failed `events` read (§8.2, #716). It
runs none of the other rules: its hash lacks the trusted comments, so a
transient failure can neither open a revision nor mark the issue STUCK. It
leaves an existing file alone and logs
`trust: sow_hash was not checked: the post-fetch read failed; the next pull with a working read checks it`.
With no file, the pull that scaffolded the checklist writes its hash, since
the plan is built from exactly the text it promoted, and logs
`trust: the post-fetch read failed; sow_hash records the text this pull passed, with no trusted comment, as the plan baseline`;
any other pull writes none and logs
`trust: sow_hash was not written: the post-fetch read failed; the next pull with a working read writes it`.
A file that is not one line of 64 lowercase hex digits stops the next
trusted pull before its promote, with nothing written (exit 1): fix it, or
delete it to accept the pulled text as the baseline.

### 3.6 Per-capture directory (pre-issue, `<devdoc>/Captures/<slug>/`)

```
Captures/2026-05-19-corn-planting/
├── draft.md                             # the captured issue or epic
├── redteam.md                           # populated by /devagent:redissue; its Reviewed-sha256: line by stamp-review.sh (#968)
├── .review-hash                         # #968: from a redissue run's start to its stamp (a filing removes a leftover): the hashes of the draft and of the redteam.md found there
├── revisions/r<N>/redteam.md            # the report of red-team run N: crrf's copies, in its follow-up mode made by crrf-run.sh alone (#928)
├── gate.log                             # #968: the leak gate's verdicts, and each --yes override, one line each, per filing run
├── filed.toml                           # populated by /devagent:file: issue_num, url; [blocked_by]: one `"<N>" = "<state>"` line per native link (#1390)
├── tiers.toml                           # #1101 model-tier proposal (thinking/checking); /devagent:file labels departures
├── STUCK                                # #965: an operator question about the draft, raised unattended (§5.3); one at a time
├── questions/                           # #965: the capture's question records (<NN>-<name>.md), its .performed-<NN>-grant markers and .lock
├── grants.log                           # #965: the crrf grant lines the operator's answers wrote (§5.2)
└── (for epics) children/
    ├── 01-prepare-soil.md
    ├── 02-plant-seed.md
    └── ...
```

**Operator questions (#965).** A capture can be asked a question of its own
(§5.3, §7.6). `Captures/<slug>/STUCK` is that question when it is raised the
unattended way. `questions/` holds the open and the answered records, numbered
within the capture, and `grants.log` holds one line for each `crrf` grant an
answer wrote (§5.2). None of the three belongs to an issue: no issue's STUCK,
row mark, parked entry or checklist log changes with them. `/devagent:file`
does not file a capture while a question in it is not done, or while its
`STUCK` is no readable question (§6.5). When the capture is filed with
`commit_devdoc` on, `questions/` and `grants.log` are committed with the rest
of its folder.

### 3.7 Plugin manifest `userConfig` (enable-time seed) — #459

`.claude-plugin/plugin.json` declares a `userConfig` block that Claude prompts for at
plugin-enable time (verified on claude 2.1.75 that the validator recognizes `userConfig`
and requires a `title` per option; re-verified on 2.1.211 #533 that a titled `userConfig`
block still validates). Two keys, both seeds:

```json
"userConfig": {
  "devdoc_root":     { "type": "directory", "title": "devDoc root",     "default": "" },
  "default_project": { "type": "string",    "title": "Default project", "default": "" }
}
```

Claude exports the answers to `scripts/init.sh` as `CLAUDE_PLUGIN_OPTION_DEVDOC_ROOT`
and `CLAUDE_PLUGIN_OPTION_DEFAULT_PROJECT`.

**Precedence — config.toml WINS.** These options SEED the `/devagent:init` interview only:
`devdoc_root` supplies the `devdoc dir` prompt default (an explicit answer / the
`DA_INIT_DEVDOC_DIR` short-circuit still wins), and `default_project` names the project
only when `init.sh` runs with no positional argument. `init.sh` dies if
`[project.<name>]` already exists (init.sh:33), so config.toml is never overwritten and
there are never two live sources for the devdoc root. Existing installs (config.toml
present) see no behavior change. `commands/init.md` states this rule for operators;
`tests/userconfig-seed.bats` pins it.

**`${CLAUDE_PLUGIN_DATA}` — evaluated, REJECTED for devAgent state.** The update-surviving
plugin data dir (`~/.claude/plugins/data/devagent-devagent/`) was verified present on
2.1.75 but is not adopted: devAgent's config + state already live at a fixed,
update-surviving `~/.claude/devagent/` (config.toml single source of truth #328,
`_active.toml` cross-session pointer, per-project state under user-home, NOT the plugin
cache). Adopting `${CLAUDE_PLUGIN_DATA}` would FORK the state location and break that
contract for no benefit. (AC live-smokes: the enable-dialog appearing and cross-update
persistence are operator actions; the mechanism, `validate`, seed logic, and precedence
are verified here. AC1 `--strict` was version-gated — absent on 2.1.75, #447 — so
non-strict `claude plugin validate` PASS-with-userConfig is the recorded evidence.
Disposed by #532: `--strict` exists by 2.1.211, is manifest-only (§ isolation
binding below), and stays documented-red under the ratified no-version policy.)

### 3.8 Trust policy (`policy.toml`) — #711, #713

A trust policy lets devAgent work a shared queue safely: it names which repos
are trusted scopes, which accounts the worker runs as, and which accounts may
approve, report or review. It lives outside everything the agent can write and
is read by `scripts/lib/trust.sh` (`trust_policy.py` validates it). With no
policy on the host every script behaves exactly as it did before #713 and
makes no new call (pinned by `tests/trust-golden.bats`).

**Locations — exactly two, fixed.** Every candidate is probed on every
platform; no environment variable names a location.

| Location | Source | Notes |
|---|---|---|
| `/etc/devagent/trust/` | system | Git Bash's `/etc` is the Git install's; WSL's is the distro's |
| `/c/ProgramData/devagent/trust/` | system | the Windows location; invisible to WSL |
| `$HOME/.config/devagent/trust/` | user | the baseline; follows `HOME` |

A system location holding a `policy.toml` (or a dangling or unreadable entry
there) wins and is the only policy read; a user policy it shadows is reported
by `doctor` and pull's run record, never read. One Windows host can therefore
see different policies from Git Bash and from WSL. A location directory with
no `policy.toml` is no policy there (doctor notes it). An unreadable directory,
a dangling link or a non-directory is a defect. Each location holds exactly
one file, `policy.toml`; any other `*.toml` beside it is a defect. A policy
under `devagent_home`, the plugin root, or any project's `devdoc_dir`,
`source_dir` or `worktree_root` is a defect: the agent writes there.

**Scope.** `scopes` lists exact repo keys. A project is in scope when the
canonical key of its `issue_source` or `issue_source_fork` equals one; an
owner-level prefix is not legal. A fresh `DA_HOME`, an alias project naming
the same repo, trust-shaped config keys, a backend name in another case, or a
non-built-in backend name on a scoped repo (refused, `scope-unkeyable`) all
leave trust on; a built-in source that cannot be keyed refuses. A bare github
`OWNER/REPO` is keyed on every host its calls can reach — `github.com`,
`GH_HOST` and `trackers.github.host` — and is in scope if any key matches. A
jira scope requires `trackers.jira.base_url`. Scope is keyed on the issue
sources only: the code host a project pushes to (its `source_dir` remote) is
not yet scoped, so editing `issue_source.repo` away from a scope still turns
trust off for that project's pushes — `authorized_repos` (#718, outward writes) is
where the code-host side is bound. The canonical key is `<backend>:<host>/<path>`, lowercased
for github/gitlab (`.git` and a trailing `/` stripped; JIRA `KEY` uppercased),
with an issue suffix `#<n>` (github/gitlab) or `-<n>` (jira): for example
`github:github.com/mtibbits/devagent#705`, `jira:example.atlassian.net/PROJ-12`.
The key function itself gives a bare github repo `trackers.github.host`, else
`github.com`, and never reads `GH_HOST`; scope matching (above) supplies
`GH_HOST` as one more candidate host.

**Disk projects.** With a policy on the host, a project whose `issue_source`
or `issue_source_fork` backend is `disk` refuses at every entry point
(`disk-backend`, exit 9; doctor shows a `fail` row): a folder path never
matches a scope key, and a disk folder has no events or signatures. The fix
is to move the issues to GitHub, or to run without a policy (#1009). Until
then `sync --all` ends at such a project once it has a shipped MR (exit 9,
as for any host refusal), so the projects listed after it are not checked.

**Local projects.** With a policy on the host, a project in scope whose
`code_source.backend` is `local` refuses at every entry point
(`local-backend`, exit 9): its merge state is a record file and branch
ancestry (§9.2), which trust cannot attest. Only a project in scope refuses;
out of scope the check is not reached. The fix is to switch `code_source`
to `github`, or to run without a policy (#1016). Until then `sync --all`
ends at such a project once it has a shipped MR (exit 9, as for any host
refusal).

**Validation.** Fail closed: an unknown key, a wrong type, an identity entry
that is not an immutable id (`github:`/`gitlab:` numeric user ids, `jira:`
account ids; never a login or display name), an empty `worker_identities` or
`scopes`, a policy with no `approval` or with an `approval` or `revoking` its
scopes cannot use (#716, below), or an id in both `worker_identities` and a
trusted set (or in `code_host_workers` and `trusted_reviewers`) without
`single_identity = true` refuses. `keyring` is checked as a string only; #720
owns its format. Types:
`idlist` `["<backend>:<id>", …]`, `repolist` repo keys, `str`, `strlist`,
`charlist` single code points, `steering` a list drawn from a closed set (#715,
below), `bool`, `int` (non-negative, at most 2147483647), `provenance`
`required`|`optional`, `approval`
`{kind = "label"|"status", id = "<tracker id>"}`,
`size_classes` a table of non-negative ints, `trackers` `github.host`,
`gitlab.api_url`, `jira.base_url`, `jira.project_key`, `hardening` a subset of
`signatures`, `separate_identity`, `system_policy`. The key list is
`KEYS` in `trust_policy.py`; siblings amend only it, and
`tests/trust-docs.bats` holds this table equal to it.

| Key | Type | Default |
|---|---|---|
| `trusted_approvers` | `idlist` | — |
| `trusted_reporters` | `idlist` | — |
| `trusted_reviewers` | `idlist` | — |
| `worker_identities` | `idlist` | required, non-empty |
| `code_host_workers` | `idlist` | — |
| `scopes` | `repolist` | required, non-empty |
| `authorized_repos` | `repolist` | — |
| `trackers` | `trackers` | — |
| `in_progress` | `str` | — |
| `claim` | `str` | — |
| `quarantine` | `str` | — |
| `devdoc_remote` | `str` | — |
| `screen_model` | `str` | required |
| `keyring` | `str` | — (#720) |
| `ssh_keygen` | `str` | — |
| `provenance` | `provenance` | `"required"` |
| `later_stages` | `strlist` | — |
| `revoking` | `strlist` | `[]` |
| `allowed_steering` | `steering` | `[]` |
| `paths_deny` | `strlist` | — |
| `paths_allow` | `strlist` | — |
| `fixture_paths` | `strlist` | — |
| `outward_actions` | `strlist` | — |
| `attested_keys` | `strlist` | — |
| `allowed_chars` | `charlist` | — |
| `approval` | `approval` | required |
| `size_classes` | `size_classes` | — |
| `size_cap` | `int` | `65536` |
| `approver_not_author` | `bool` | `true` |
| `require_trusted_reporter` | `bool` | `false` |
| `require_user_verification` | `bool` | `true` |
| `test_seams` | `bool` | `false` |
| `single_identity` | `bool` | `false` |
| `push_mr` | `bool` | `false` |
| `commit_devdoc` | `bool` | `false` |
| `merge_to_all_prs` | `bool` | `false` |
| `merge_mr` | `bool` | `false` |
| `file` | `bool` | `false` |
| `required_hardening` | `hardening` | `[]` |

**`allowed_steering` and `size_cap` (#715).** The steering a ticket may carry
past pull's floor (§9.3). Each `allowed_steering` entry is one exact string from
a closed set, built from `tier_allowlist` (T) and `model_token_allowlist` (M) in
`scripts/lib/flags.sh`: `tier: <T>`, `tier: <M>-checking`, `research: required`,
`spike: required`, `implementation-model: <M>`, `checking-model: <M>`, and the
label shapes `tier:impl-<M>`, `tier:check-<M>`, `tier:<M>-checking` (38 entries
today). Any other entry refuses (exit 3 from the loader, so exit 9 at every
entry point); the default `[]` allows nothing. `size_cap` is in bytes of the
staged `issue.md`, default 65536, at most 2147483647.

**`screen_model` (#717).** The model pull's screen runs on (§9.3).
`screen_model = "off"` turns the screen off, and pull says so on every run.
The key has no default: a policy without it refuses with
`screen_model must be set (a model name, or "off")` (exit 3 from the loader,
so exit 9 at every entry point), as a policy without `approval` does, which is
reported first. A value is a full match of
`[A-Za-z0-9][A-Za-z0-9._:\[\]-]{0,63}` (`haiku`, `claude-x-1`,
`sonnet[1m]`); anything else refuses with
`screen_model '<v>' is not a model name`. The screen's model comes from this
key alone, never from the ticket or a `.devagent-step-models` marker (§7.4).

**`allowed_chars` (#923).** Single characters of the floor's `chars` set
(§9.3) a ticket may carry, written as TOML escapes (`["\u200f"]`). The render
writes each listed character as `<U+XXXX>` when its run of set characters is
at most two long; a longer run, an unlisted character and invalid UTF-8 still
quarantine. The default (absent) is the empty list: nothing passes. Its type,
validation and default are #713's; the render reads it from `TRUST_VAL`.

**`approval`, `revoking` and the provenance defaults (#716).** `approval`
names the tracker action that approves an issue for work. It has no default:
a policy without it refuses (exit 3 from the loader, so exit 9 at every entry
point and a `fail` row in doctor). `id` is the tracker's own id for that label
or status, never its name: on GitHub the label's node id (`LA_…`, read with
`gh label list -R <repo> --json id,name`). It is non-empty, holds no space,
tab, CR or LF, and is never `?`. One `approval` governs every scope, so each
rule below is judged on the scopes as a whole and fails closed:

- `kind = "label"` takes exactly one scope: a label id belongs to one repo.
- `kind = "status"` refuses when any scope is `github:`, which has no status
  ids.
- Each `revoking` member is a status id of the same shape, and never the
  approval status.
- A non-empty `revoking` refuses when every scope is `github:`: GitHub's
  transitions carry no status id, so nothing could match.

The first two rules together are a limit. A label approval covers one
scope and GitHub takes no other kind, so a policy that lists a GitHub repo
lists no other scope, and one host cannot yet work two GitHub repos under
trust. A per-scope form of `approval` is future work.

Pull's provenance decision (§8.2) reads these keys on every pull.
`revoking` lists the statuses that withdraw an approval when an issue is
moved into one; the status `on_draft_start` moves an issue into must not
be among them. `provenance` says what a history that cannot be judged
costs: `"required"` quarantines it, and `"optional"` falls back to the
reporter rule. `approver_not_author` and `require_trusted_reporter` turn
the independence and reporter rules on and off.

**`claim` and `later_stages` (#719).** `claim` is the label a worker puts on an
issue to hold it (§8.2, "The claim at pull"). It is optional to the loader, but a
pull in scope refuses without it (exit 9), and the label must already exist on the
tracker. It must be the claim's alone: the loader refuses a `claim` that equals
`quarantine`, `in_progress` or a member of `later_stages`, compared under an ASCII
case fold, and one that holds a comma. `later_stages` lists the labels and status
names that put an issue past the point where a new worker may claim it. No pull
step reads `in_progress` (#1412).

`revoking` defaults to `[]`, `provenance` to `"required"`,
`approver_not_author` to `true` and `require_trusted_reporter` to `false`. The
defaults enter the digest, so every policy's digest moved when #716 landed.

**Digest.** `sha256:` of the normalised policy (defaults applied, lists sorted
and de-duplicated, keys sorted, compact JSON, UTF-8), so key order, whitespace
and explicit defaults leave it unchanged and the location does not enter it.
`doctor` and pull's run record print it.

**Identity checks.** Every entry point (`TRUST_ENTRY_POINTS` in `scripts/lib/trust.sh`) calls
`trust_entry_check` after resolving its project and before any backend call,
network call or devdoc write. (`devdoc-commit-target.sh` serves every project in
one run, so it makes the check once per project, each in its own process, and
commits nothing of a project it refuses, nor an item of no project where none
passed, #1388.) In scope, in order: `permissions.transition_issue`
must be `true` (the quarantine and claim writes); a bare github `OWNER/REPO`
while `GH_HOST` is set refuses; then, per in-scope source, the backend's
`whoami` (§9.1). The account must not be in a trusted set unless
`single_identity = true`, and must be in `worker_identities`. Finally every
`required_hardening` member must be met. A `whoami` that fails definitively
(exit 3: not logged in, 401, other 4xx) refuses with exit 9; one that could not
run (exit 75: no HTTP status, 5xx, 429, rate-limited 403) asks for a retry
(exit 10); a backend
with no `whoami` (2 or 78) refuses with 9 — #900 adds it for GitLab and JIRA.
With a policy present the check reads `config.toml` in one python3 start and
forms its repo keys in one more (§7.5, Batched config reads, #1046).

**Hardenings (D20).** `doctor` reports which are met:
`separate_identity` (met when `single_identity = false` and the identity
check passed), `signatures` (not verified until #720), and `system_policy`
(read "unverified: not met" until #902 verifies the location's write access).
A user-level `single_identity` policy is the baseline: trust is on, and
doctor lists `separate_identity`, `signatures` and `system_policy
(unverified)` as not met.

**Exit codes.** 9 is a host-level refusal (stop and fix the host; never retry
or work around it), 10 asks for a retry; 6, 7 and 11 are emitted by #714's
quarantine, 8 is the claim's (#719: the issue is held elsewhere, skip it), and
`operator-question` (#962) is
`/devagent:next`'s exit while the issue is held on an operator question, and
(#963) the exit of the commands that would undo the hold (§5.3 "Guards"). One
`operator-question` exit holds nothing (#1244): an unattended `/devagent:next`
that stops on the current step's unfinished or unreadable blocking record
writes no STUCK and no `hold` line and parks nothing, so a launcher reads the
stop's first line on stdout, `UNFINISHED ANSWER: <path>` or
`UNREADABLE QUESTION: <path>`, and does not look for a STUCK or a `hold` line
(§7.2). From
pull, 11 is always about the active issue it would displace, never the ticket
(#1280): pull checks that issue first, in scope with one more `events` read, so
its 10 can name the active issue, and its 9 can be about that issue's backend. A pinned pull displaces nothing and
skips the check. Pull's identity check stays narrowed to the ticket's source,
so when the active issue is on another source, that issue's events are read,
and a missing quarantine label put back, with no `whoami` for that source.
Out of scope the check reads the marker alone, so a tracker release does not
end the hold there: the `QUARANTINE` file has to go.
With no issue argument, no pin and an empty `active_issue`, a bare step script
can still act on the `issue_dir` that cleanup leaves behind (#1277). The guard
then reads the `QUARANTINE` marker in that directory, never the tracker, and
refuses with 11 naming that issue. A command that would only have reported "no
active issue" is refused too. `pull`, `resume` and `switch` skip this check,
because they displace nothing there, so each still moves the project on to
another issue. The
registry is `scripts/lib/refusals.sh`; `commands/pull.md` carries the table and
each code's consumer action. Three rows are emitted with no trust policy and no
quarantine marker: `operator-question`; `ci-hold` (#1086), step 19 held on the
MR's CI (§7.2), emitted by `mergetoall.sh` and passed on by `next.sh`, never by
pull; and `leak-held` (#966), the leak gate's
hold (§9.1), emitted by `post-gate.sh`, `post-comment`, `edit-body` (#967),
`post.sh` (#927, which exits it for a `post-unconfirmed` hold too) and `capture/file.sh` (#968)
and never by pull.
`leak-held` and `ci-hold` are not trust refusals. Rows 14-16 (#1098) are not trust refusals
either: `issue-not-found`, `issue-ambiguous` and `issue-not-token` are the
bare issue number's exits (§6.1), emitted by `scripts/lib/issue-resolve.sh`
with or without a trust policy. Each row took the next free code when it
landed; callers read a row's code by its id (`trust_exit_code <id>`) and never
write the number.

**doctor.** With a policy on the host, doctor's first global block reports the
policy and digest, empty or shadowed locations, `whoami` per scope, the
hardenings, `GH_TOKEN`/`GITHUB_TOKEN`, a non-default `GH_HOST`/`GITLAB_HOST`,
and — through one extra `gh auth status --hostname <h>` call per GitHub host,
made by doctor only — more than one gh account. A refusal in the block exits
9 (or 10) before the per-project checks.

**Residuals (accepted).** A single identity without signatures (the baseline)
cannot tell the worker from the approver; a queue worked only by
single-identity hosts has no second pair of eyes; until #902 a `DEVAGENT_ROOT`
copy, an env seam or a writable system location can bypass these checks;
the user location follows `HOME`. PATH-resolved binaries are trusted as found.

## 4. Configuration vs artifacts

Two distinct concerns, deliberately separated:

- **Configuration** lives in `config.toml`. It is operational state:
  flags, paths, URLs, permissions, backend selections. Edited by
  hand or via `/devagent:init`.
- **Artifacts** are content templates the workflow reads or fills in:
  coding standards, issue templates, MR templates, red-team prompts,
  WBS templates, status report templates. Resolved in this order:

  1. Per-project explicit path from `config.toml [project.<name>.paths]`
  2. `<devdoc>/templates/<name>.md`
  3. `~/src/devAgent/templates/<name>.md` (plugin-shipped fallback)

Operators override artifacts at the project level by dropping a file
into `<devdoc>/templates/`. The plugin-shipped versions provide working
defaults so a new project is functional on day one.

### 4.1 Template placeholders

`commit_template.md` supports four placeholders, substituted by
`scripts/commit.sh` at commit time:

| Placeholder | Source | Example value |
|-------------|--------|---------------|
| `{{type}}` | `.devagent-type` → `branch_prefix_map` lookup | `perf` |
| `{{title}}` | `.devagent-title` verbatim | `add AVX2+FMA tier to volk_32fc_magnitude_32f` |
| `{{issue}}` | `active_issue` directory name (includes prefix) | `Issue-Fork-62` |
| `{{note}}` | Operator `$NOTE` from slash-command tail | *(may be empty)* |

**Caution:** `{{issue}}` is the full directory name, not the bare
issue number. A template that writes `#{{issue}}` produces
`#Issue-Fork-62`, not `#62`.

## 5. Checklist format

### 5.1 States

| Glyph | Meaning |
|-------|---------|
| `[ ]` | pending |
| `[x]` | done |
| `[-]` | skipped (deliberately not applicable) |
| `[!]` | stuck (needs human; STUCK file exists) |
| `[~]` | in-progress (started, not finished) |
| `[?]` | blocked-on-external (waiting on CI, reviewer, upstream), or held on an operator question when a `Kind: question` STUCK exists (#962) |
| `[P]` | parked (deliberately set aside for another issue) |

`where` and `next` treat states as follows:

- `[ ]`, `[~]` — resumable; `next` will execute
- `[?]` — current step is waiting on external; `next` offers to park
  the issue and surface other projects' actionable work (since most
  workflow steps depend on prior steps, advancing past `[?]` is
  rarely meaningful). `[?]` also marks a step waiting on an operator question (#962): with a
  `Kind: question` STUCK present, `next` exits `operator-question` (§3.8)
  instead, before it reads the row
- `[!]` — halt until cleared via `/devagent:unstuck`
- `[-]`, `[x]` — already disposed; `next` advances past
- `[P]` — only meaningful at the issue level (issue is parked);
  `next` skips parked issues when scanning projects

### 5.2 Layout

```markdown
# Issue-676 — Workflow checklist

State key: [ ] pending  [x] done  [-] skipped  [!] stuck  [~] in-progress  [?] blocked-external  [P] parked

Template: standard
Created: 2026-05-19 14:01
Active revision: 1

## Revision 1

- [x]  0. pull            — origin · gnuradio/volk#676
- [x]  2. draft           — imPlan.md (3 changes proposed)
- [x]  4. scope           — 1 recommendation merged
- [~]  5. improve         ← active
- [ ]  6. prune
- [ ]  7. tighten
- [ ]  8. branch
- [ ]  9. implement
- [ ] 10. quality
- [ ] 11. document
- [ ] 12. commit
- [ ] 13. analyze
- [ ] 14. draftmr
- [ ] 15. review
- [ ] 16. redmr
- [ ] 17. preship
- [ ] 18. ship
- [-] 19. mergetoall
- [ ] 20. mergemr
- [ ] 21. updatewbs
- [ ] 22. impact
- [ ] 23. lessonslearned
- [ ] 24. cleanup

## Log
- 2026-05-19 14:01  pull: fetched gnuradio/volk#676, scaffold created
- 2026-05-19 14:08  draft: imPlan.md written (3 changes)
- 2026-05-19 14:14  scope: added validation criterion for return-code path
- 2026-05-19 14:32  improve: started — analyzing edge cases
```

Log is append-only, one sentence per entry max, ISO date + 24h time,
step name as second token. Format is fixed so `statusreport.sh` can
parse it.

**Grant entries (#965).** When the operator chooses an option tagged
`[grant: <scope> +<N>]` (§7.6), the answer writes one entry under the step
name `grant`:

    - <YYYY-MM-DD HH:MM>  grant: <scope> +<N> (question <NN>)

Nothing else writes that step name: `scripts/checklist-log.sh` refuses it
(below). `question_grant_total <dir> <scope>` (`scripts/lib/question-actions.sh`)
is the one reader, and every cap counts grants through it. For `improve`,
`review`, `redmr` and `split`, `<dir>` is the issue's directory. It prints the
sum of `N` over the grant entries of `<scope>`, `0` when there is none or no
checklist. It returns 1, printing nothing, for a checklist it cannot read, and
2 for a scope that is none of `improve`, `review`, `redmr`, `split` and `crrf`.
An entry counts only when a whole line of the `## Log` section (up to the next
`## ` heading) is a grant: the stamp, two spaces, `grant: <scope> +<N>` with
`N` from 1 to 9, and an optional ` (question <NN>)`. One CR may end the line;
a CR never starts a new one. The total is over the whole Log, across
revisions: a grant is the operator's decision, and the Log has no revision
boundary. A cap that counts by revision filters by the revision's start time
itself.

A capture has no checklist. The grant of its scope, `crrf`, is one line of
`grants.log` in the capture's directory (§3.6), written by the answer to a
capture's question (§7.6) and by nothing else:

    grant: crrf +<N> (question <NN>)

`question_grant_total <capture-dir> crrf` reads that file by the same rules: a
line counts only when the whole of it is `grant: crrf +<N>`, `N` from 1 to 9,
with an optional ` (question <NN>)`, and one CR may end it. It prints `0` when
there is no `grants.log`, and returns 1 for one it cannot read. Each scope has
one home: `crrf` is never read from a checklist, and no other scope from a
`grants.log`.

**Reserved step names (#965).** `grant` and `round` are step names no caller
may choose, and so are `redraft` (#929) and `wave` (#669): `grant` is written
only by the answer, `round` is kept for the round counter of a capped loop
(#1297, below), `redraft` for improve's re-draft (`scripts/redraft.sh`,
below), and `wave` for the review wave (`scripts/review-wave.sh`, "Wave
entries", below), each through `log_append` as the grant is.
`scripts/checklist-log.sh` is the one door to the Log with a
free step name and a free message, so it refuses the four names, compared with
their outer blanks removed and in lower case (` Grant ` is refused too). It
also refuses a step name or a message that holds a line feed or a carriage
return, which would open a second line under a name of the caller's choosing.
Both refusals exit 2 before the entry check, with nothing written:

    checklist-log.sh: refused (reserved): the step names grant, round, redraft and wave are written only by the answer command, the round counter, the re-draft and the review wave
    checklist-log.sh: refused (line-break): a step name or message holds a line break or a carriage return

A backslash followed by `n` or `r` is two characters, not a line break, and is
written as it is. Every other writer of a Log entry takes its step name from a
checklist row or a fixed tag, and `log_append` itself refuses a line feed in
the message and a line feed or a carriage return in the step name, and writes
a carriage return in the message as a space, so that no reader that takes a
lone carriage return for a line break sees a second line.

**Round entries (#1297).** A fix-and-recheck loop counts its checker runs in
the Log. `scripts/checklist-round.sh` is the counter, and the only writer of
the step name `round` ("Reserved step names", above). `scripts/lib/round.sh`
holds the line regexes and the one scan of the Log, so that no caller reads
these entries a second way. A **run** is one `record` call, and a **round** is
a run recorded `--tripped`: the caller decides which, and the counter never
reads a report. The scopes are `improve`, `review`, `redmr` and `split`, each
with its own runs and rounds.

    checklist-round.sh <issue-dir> <scope> status
    checklist-round.sh <issue-dir> <scope> record (--tripped | --clean) [--repo <dir>] [--subject <sha256>] [--note <text>]

`record` appends one entry through `log_append` and prints
`run=R rounds=N allowance=A`; N includes this run when it tripped. The entry,
then three as they are written, the last being the shortest an entry can be:

    - <YYYY-MM-DD HH:MM>  round: <scope> run <R>; <tripped|clean>; rounds <N>/<A>; subject <sha256>[; <note>][; unchanged][; head <commit>]

    - 2026-12-12 14:07  round: improve run 3; tripped; rounds 3/3; subject 653499d52760c0e3e029fef8cfb5cd89e1cdb2bf82e5d36bfca6d914da759f5a; 14 bugs
    - 2026-12-12 16:40  round: review run 2; tripped; rounds 2/3; subject 3feb6885965b0ef6f8d795a4ec67e723254cb6efa5d4722bc02fd00a4aa54495; 3 findings; unchanged; head e35337abc93b0d5346a4b1df8ef8bcb593f5d154
    - 2026-12-12 09:15  round: split run 1; clean; rounds 0/3; subject 6e8e32219c7a62c9c49eee37cc10991f956f0c7294ad754253ddf60fbc5e38aa

- `<note>` is the caller's `--note`: its counts for the run, so that a hold
  question can read per-run counts from these entries. A note is 1 to 80
  bytes, with no `;` and no control character, is not blank, is not
  `unchanged`, and does not start `head `: a note cannot add a field.
- `; unchanged` is added to a tripped run whose subject equals the subject of
  the scope's previous tripped run.
- `; head <commit>` is added for review and redmr only: the commit the run was
  recorded at. A re-check's fix range starts there. The counter reports that
  commit as recorded and does not check that it is still an ancestor of
  `HEAD`; the caller does.

`status` prints `run=R rounds=N allowance=A next_run=R+1 kind=full|recheck`,
then ` prev_head=<commit>` before a review or redmr re-check only. It writes
nothing: the checklist is byte-identical afterwards.

| Exit | Meaning |
|---|---|
| 0 | `status`; `record`: a clean run, or a tripped run with N < A and a changed subject |
| 3 | `record`: the cap. The run tripped and N ≥ A |
| 4 | `record`: no change. The run tripped and its subject equals the scope's previous tripped subject. When 3 and 4 both apply, 4 wins |
| 2 | usage. Nothing was read |
| 1 | cannot tell or cannot write: the checklist, the grants or the subject could not be read, or the entry could not be written. Nothing was written |
| 9, 10, 11 | the trust and quarantine guards (§3.8, §8.2), which both verbs run after the usage checks, as `checklist-log.sh` does |

3 and 4 are outcomes of a run that was recorded. Every other non-zero exit is
a failure and writes nothing: a caller shows stderr and stops, and never
treats it as a hold. Once the entry is written the exit is 0, 3 or 4: a stdout
that cannot be written, such as a pipe whose reader has gone, loses the line
`record` prints and changes nothing else. A usage refusal names the rule that was broken and then
prints the two interface lines; a failed read names what could not be told:

    checklist-round.sh: refused (<id>): <rule>
    checklist-round.sh: cannot tell (<id>): <detail>

The usage errors are a wrong argument count, scope or verb; any argument after
`status`; not exactly one of `--tripped` and `--clean`; an unknown flag
(`--note=x` is one: a value is the next argument, as it stands); a flag given
twice; a missing or empty value; `--subject` for improve, review or redmr;
`split` without a well-formed `--subject`; review or redmr without `--repo`;
`--repo` for improve or split; and a note outside the rule above. The ids of a
failed read are `no-checklist`, `no-log`, `malformed` and `sequence` (the last
two with the line's number in `checklist.md`), `grants`, `no-plan` and
`no-tree`. A write that fails has no id: `log_append` reports it. On exits 0,
3 and 4 stdout is one line and stderr is empty.

**Full run or re-check.** `kind=recheck` when the scope's last `round` entry
is tripped and no reset marker follows it in the Log; otherwise `kind=full`. A
reset marker is a Log entry whose step name is `redraft` (a re-draft: #929
writes it, and the counter only reads it) or `revise` (a new revision block:
`revise.sh` writes one on each of its two paths), with any message. So the
next run is full before the scope's first run, after a re-draft, in a new
revision block, and after a clean run. A marker changes the kind only, never N
or A, so a marker read in error can only make a run full. A `redraft` marker
also gates two things the re-draft does (below): `redraft.sh --saved` and the
re-draft's short-circuit read it. `checklist-log.sh` refuses the bare step
name; the prefixed-name gap below applies to it as to `round`, and `--saved`
still answers 0 only for a byte-identical saved copy. A revision block opened by hand, with no
`revise` entry, is not seen.

**The re-draft (#929).** `scripts/redraft.sh <project> <issue>` sends a plan
whose improve run tripped back to draft. It saves the plan as `analysis/<date>-imPlan-run<R>.md` (R the tripped run; the
`-imPlan-run<R>-redraft.md` name when that one holds other bytes), sets draft,
scope and improve pending, resets the issue's step pointer (with
`pending_comments_file` for a revision past the first), and appends one Log
entry under the reserved step name `redraft`:

    - <YYYY-MM-DD HH:MM>  redraft: run <R>: plan saved as analysis/<file>; draft, scope and improve pending

It refuses, exit 2 as `redraft.sh: refused (<id>): <rule>`, with nothing
written: when the last improve round is not tripped, when improve is not the
current step (draft or scope after an interrupted re-draft is allowed), and
when the issue is stalled; a held issue exits `operator-question`. When the Log already has the run's
`redraft` entry it writes nothing and prints the saved path: the
short-circuit. `--save` writes the byte-exact copy
`analysis/<date>-imPlan-run<R>.md` a fixed plan's re-check compares against;
`--saved` tells draft whether the existing plan is the one a completed
re-draft saved (exit 0), an unfinished re-draft's (3), or neither (1); and
`--adopt <candidate> <N> <pass|reject>` renames the current step's staged
report (improve, review or redmr; #930) to `analysis/<date>-<step>-run<N>.md`
(N the next run of that step), or to the rejected archive; `--tree` and
`--ancestor <commit>` give review and redmr the recorded tree and whether a
previous run's head is still on the branch; `--retire <step>` moves an
adopted, never-recorded report of the step's next run to
`analysis/rejected/` when an at-once hold is answered with an abort, so the
start after the rework dispatches a fresh run of the reworked code (a full run,
or a re-check of the last recorded run when one is recorded), and an improve
report that says the pothole register was not read whole (#1355, below). Two modes tie a
review or redmr report to the tree its checker read (#1315). `--dispatching <step>`
runs just before a checker is dispatched and writes the round subject of the
recorded tree to `analysis/<step>.run<n>.subject`; `--adopt … pass` refuses a
review or redmr report whose run has no such file. `--held <step>` runs before the
step acts on an adopted report that is not recorded, and compares that subject
with the tree now: `held=same`; `held=none` (no file: the report was adopted
before #1315); or `held=retired`, when the tree moved. Then it has logged, under
the step's name,

    - <YYYY-MM-DD HH:MM>  <step>: run <n> retired, not recorded: the tree moved after its checker was dispatched (subject <old>, now <new>)

(ending `; question <NN> set aside` when there is one) and moved to
`analysis/rejected/` the step's question about the report (open, or answered and
not acted on; `<NN>-<step>.run<n>.<date>.retired<N>.question`, so that its number
is not used again, §5.3), the report and the subject file, in that order, so a
stopped retire is finished by the next call; the step then dispatches a fresh
run. A retired run is not a round, so nothing bounds retires in a row. A retire
never sets aside a held post's question (#1331). An empty
commit, or one that changes only the devdoc, keeps the subject. `--retire` moves
the subject file with its report. `record` does not repeat the check, so a round
recorded by hand is not covered, and improve's loop has no such check.
`--save-replaced` and `--blob` (#1339) serve draft's question about an existing plan, whatever step
is current: the first copies the plan to `analysis/<date>-imPlan-replaced.md` (or
the first free `-replaced-2.md`, `-3`; a byte-identical copy is reused) and prints
the path, the second prints `imPlan.md blob <hash>` and writes nothing. With
`--file mr.md` or `--file lessonsLearned.md` (#1340) both act on that file of
the issue directory, for draftmr's and lessonslearned's questions: the copy goes
beside the file, as `mr-replaced.md` or the first free `mr-replaced-2.md`, and
the second prints `<name> blob <hash>`. The loops' files carry `-run<N>`
in their names (`improve-run<N>.md`, `imPlan-run<N>.md`, `review-run<N>.md`,
`redmr-run<N>.md`); a legacy `-r<N>` file is ignored by all three loops,
because nothing recorded a round for it and reading it as one would count a
run that never ran. A report is adopted only after `dispatch-lint.sh` passes
its class: `--class improve`, `--class review` (the `<B> blocking` count line)
or `--class redmr` (the Summary count line and its tagged headings), each with
`--kind full|recheck` and, on a re-check, `--prev` and its ledger.

**The register line** (#1355, #1358). The improver and the planner say how the
pothole register was checked in one line, at the start of its line: the improver
right after the count line under `## Summary`, the planner first in the plan's
`## Potholes considered`. Its three forms are

    Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>
    Pothole register: read whole, <N> entries
    Pothole register: not read whole: <reason>

`<N>` counts the register's lines that start `- `.

*Matched* is the normal form (#1358). `pothole-pages.sh write` takes a snapshot of
the resolved register, cuts it into pages of at most 28,000 characters, whole
entries only, gives each entry an id and ends each page with a random code. Beside
them it puts `issue.md` and, for improve, the plan without its
`## Potholes considered`, `## Scope evaluation` and `## Improvements` sections,
where earlier steps wrote down their own matches. The caller starts
`devagent:pothole-matcher` on them, on the caller's own model. The matcher reads
every page and replies with the ids that fit and every page's code.
`pothole-pages.sh check` refuses a reply with a missing or wrong code, an unknown
or repeated id or a wrong count. One slip is not refused: an id that pairs
the place of one entry with the hash of another on the same page returns both, so
the entry that was meant is never lost. For an accepted reply `check` writes the
matched entries, whole, to files that the caller reads and judges, and prints the
line. After a refusal, or a matcher that did not return, the caller starts again
once. A second failure gives the third form, `the matcher failed twice: <reason>`.
A file of matched entries that the caller cannot read whole gives it too, with no
new start. `check` removes the pages; the matched entries, and a run that was never
checked, stay under `$(devagent_home)/state/pothole-pages/` until the first `write`
after 24 hours. Limits: a code shows that a page was opened, not that it was judged
well; the codes cover the register only, so a long `issue.md` or `plan.md` that the
matcher read in part goes unnoticed; the lint does not look up the run behind a
line; the matcher can miss an entry that fits, as a reader of the whole register
can (measured on #1358).

*Read whole* is the fallback where no agent can be started (no Agent tool, or
nested agents not available): the caller reads the register itself. *Not read
whole* also covers a register that could not be resolved. Those two are the
agent's statement, not proof. A planner whose matcher failed twice lists no
matches, one that read only part marks its matches incomplete, and both finish
the plan. An improver in either case stops the pothole tripwire. The lint requires
exactly one such line, inside `## Summary`, in an improve report of `--kind full`;
a re-check reads no register and needs none. A report adopted before the line
existed has none either, so improve passes `--adopted` whenever it lints an
adopted report again (on a resume, for an at-once answer, and for the cap
question's counts), and the flag drops only this requirement; a first adoption
never passes it, and a `--prev` report is never checked for the line. For the
`not read whole` form the lint passes and prints `bugs=<B> register=partial`. Improve
then stops before the run is recorded: it runs `--retire improve`, leaves a STUCK
with the reason when unattended, and stops. No round was recorded, so
`checklist-round.sh status` still says `kind=full` and the next start dispatches
a new first run, never a re-check, which would skip the register.

The improve loop that calls all of this is §6.3's step 5; the review and redmr loops
(#930), in `docs/fix-recheck-rounds.md`, are steps 15 and 16. A red final
suite run at redmr is a round of its own, recorded with no report and the
note `final suite red (bats notok=<n>, pytest failed=<f> errors=<e>)`.

**The subject** is what `unchanged` compares: a hash of what the run checked.
The script computes it, and `--subject` is refused for improve, review and
redmr.

- **improve:** the sha256 of `<issue-dir>/imPlan.md` after these steps, in
  order:
  1. every CR is removed;
  2. each triage section is removed, from a line that is exactly
     `## Improvements` or `## Improvements (round <digits>)` to the line before
     the next line starting `## `, or to the end of the file;
  3. a run of blank lines (empty, or only spaces and tabs) that ends at a
     removed heading or at the end of the file is removed;
  4. each remaining line is hashed with one LF.

  Triage that a loop appends therefore never changes the subject, a Task edit
  does, and a CRLF copy of the plan gives the same subject. Code fences are
  not parsed, and a plan with no line left hashes as no bytes. A line is read
  as far as its first NUL byte, so an edit after one on that line is not seen.
- **review and redmr:** the sha256 of the records of

      git -C <repo> ls-tree -r -z --full-tree HEAD

  with the records under the devdoc directory removed when the devdoc lives
  inside the source repo. It is the NUL-record listing of the whole tree, so
  that the subject is a function of the tree alone: the line-by-line listing
  changes with `core.quotePath`, prints a name that is not ASCII in quotes,
  where a path filter misses it, and lists only a subdirectory when `--repo`
  names one. `HEAD` is read once, so an entry's head and its subject are one
  commit's. An exported `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR` or
  `GIT_CEILING_DIRECTORIES` is unset first, so `--repo` alone names the tree
  and no ceiling hides the devdoc's repository. The devdoc directory is the
  parent of the directory that `<issue-dir>` names, with symbolic links
  resolved, so `.`, `<dir>/.` and a link to the issue's directory give the
  same devdoc. It lives inside the source repo when it and `<repo>` belong to
  one repository (the same git common directory), a linked worktree included,
  and the devdoc is not that repository's root; the records removed are those
  whose path starts with the devdoc's path from the root. Otherwise nothing is
  removed. The subject hashes the tree, so an empty commit, or a commit that
  changes nothing outside the devdoc, is no change. `--repo` is required for
  these scopes and refused for the others.
- **split:** the caller passes `--subject <sha256>`, 64 lower-case hex digits.
  #970 defines what it hashes.

There is no subject when it cannot be computed: `imPlan.md` is missing or
unreadable (improve); `--repo` is not a git work tree, `HEAD` names no commit,
the listing fails, or the devdoc cannot be named or its path from the
repository's root cannot be read (review, redmr). `record` then exits 1 and
writes nothing, and a failed read is never hashed as empty. Removing the devdoc's records reads the listing
record by record, so the cost of the tree subject is linear in tracked paths
when the devdoc lives inside the source repo: on a tree of about 20,000
tracked paths `record` took 2.2 s with the devdoc inside it and 0.08 s with
it outside, where git's output is hashed as it comes (Linux; Git Bash was not
measured).

**Counting and grants.** N is the number of the scope's tripped entries across
the whole `## Log`, recounted at every call. The Log is shared by every
revision block, so the count lasts for the life of the issue and a revision
does not reset it. A checklist with no `round` entries reports run 0, round 0.
The allowance A is 3 plus `question_grant_total <issue-dir> <scope>` ("Grant
entries", above): the counter never matches `grant` entries itself.

**What counts as an entry.** A `round` entry is a Log line whose step name is
`round`. One CR at the end of a line is dropped before the line is read, as
for a grant, so a CRLF checklist counts the same. Only lines inside the
`## Log` section count: the same text above it, under a later heading, or
inside another step's message is not a `round` entry. A readable checklist
with no `## Log` heading makes both verbs exit 1 (`no-log`), as the grant
perform does (§7.6). A line that claims the step name must match the line form
in full, and its run number must be its position among the entries of its
scope; otherwise both verbs exit 1 (`malformed`, `sequence`), whichever scope
was asked for: a damaged entry of any scope stops every scope, so a count is
never guessed from a damaged Log. Three placements are malformed too: a review
or redmr entry with no head, an improve or split entry with one, and
`unchanged` on a clean entry. An entry's own `rounds <N>/<A>` and `unchanged`
are checked for form and never against the recount: N is always recounted.

`record` takes no lock. Two writers racing on one checklist have two outcomes:
`log_append` rewrites the file from a copy, so one call's `round` entry can be
dropped with nothing to detect it, and the count is then one short; or two
entries carry one run number, which every later call refuses (`sequence`)
until the Log is repaired by hand. `hold.sh`, `answer.sh`, `stuck.sh`,
`checklist-stuck.sh` and the grant perform take `questions/.lock`; `record`
does not. One gap remains: `checklist-log.sh` refuses only the exact step
names `grant`, `round`, `redraft` and `wave` ("Reserved step names"), so a step name that itself
begins `round: ` is written by it and read here as a `round` entry (one
that begins `redraft: ` as a re-draft marker, and one that begins `wave: ` as
a `wave` entry). Such an
entry cannot lower N or raise A. It can add a run or a round, and it can
change what the next call reads from the scope's last entry: the head that
`status` prints as `prev_head`, the subject a tripped run is compared with,
and the kind of the next run. One that does not match the line form stops
every scope (`malformed`). A follow-up issue closes the gap in
`checklist-log.sh`.

**Wave entries (#669).** Review (step 15) and redmr (step 16) read one head
before either report is triaged, and one joint fix pass, run by redmr, fixes
both (`docs/fix-recheck-rounds.md`, "The wave"). The wave keeps its state in
the Log, under the step name `wave`, and `scripts/review-wave.sh` is its one
writer and reader (`review-wave.sh <project> <Issue-N> <verb>`). Only the
entries after the last reset marker (`revise` or `redraft`) count, in three
forms:

    - <YYYY-MM-DD HH:MM>  wave: review run <r> waits for redmr
    - <YYYY-MM-DD HH:MM>  wave: pass over review run <r|none>, redmr run <m|none>; fixes <a>..<b>|none
    - <YYYY-MM-DD HH:MM>  wave: review re-opened: <reason>

Any other `wave` entry there is damaged: every verb exits 1 and names the
remedy (fix or remove the line by hand). Round data comes only from
`round_scan`, which also gives the Log line number of each scope's last run
(`ROUND_LAST_LINE`), so a wave entry is ordered against the round entries. `mode` answers step 15: `alone` (no redmr
row, or one `[x]` or `[-]`), `wave`, or `wave, run <r> waits`. `next` answers
step 16: `alone` (no wait entry: a review finished under the old text),
`dispatch full`, `dispatch recheck <head>`, `triage review run <r|none>, redmr
run <m|none>`, `reopen review (<reason>)`, `done` or `hold cap`. After any
pass whose fixes are not `none`, `next` owes a forced redmr re-check of that
range even when neither report tripped (operator, 2026-12-17), and so it
does when a checker read code redmr never read (R9's commit at review's
hold), counted against redmr's allowance; at the allowance it answers
`hold cap`. A confirmed skip of redmr records its pass over the waiting review
report with `pass --skip`. `reopen`
marks review pending, clears the step pointer as the re-draft does, and logs
its reason; review's own rounds after a pass run there. A round entry's head
is the head at `record`; the held check (#1315) makes sure that its tree is the
one the checker was dispatched at.

### 5.3 STUCK file

Present iff a step is `[!]` or the issue is held on an operator question
(#962; its step is `[?]`). Format of a `[!]` STUCK:

```
Step:        16 redmr
Reason:      red team produced 46 blocking issues, need triage strategy
Last good:   15 review
Created:     2026-05-19T17:08:00-04:00
```

**One header (#909).** Every writer, the question STUCK's renderer too, emits
these four lines in this order and spacing. An optional `Kind:` line comes
first (the question STUCK's, #962; `checklist-stuck.sh --kind`, #972), and an
optional body follows the header after exactly one blank line (the question
STUCK's sections; `checklist-stuck.sh --body-file`, #972).
`checklist-stuck.sh --unattended-only` (#1339) writes a STUCK only when
`devagent_unattended` holds (§7.3); without the marker it writes nothing and exits 0.
With it, a STUCK that is already there stays as it is, and a reason of several lines is
written as one.
`Last good:` is the nearest earlier `[x]` step as `<N> <name>`, or `(none)`
when there is none. The walk goes down by step number and reads each number
from the active revision block when it is there, else from its first row in the
file. `Created:` is `date -Iseconds`. `checklist-stuck.sh` and `stuck.sh` write
it through `stuck_write` in `scripts/lib/checklist.sh`, and take `Last good:`
from its `stuck_last_good`, which `hold.sh` also calls. `stuck_write` (#972)
writes a temp file in the issue directory and renames it over `STUCK`; when the
rename fails (on Windows while a reader holds the file open) it overwrites
`STUCK` in place instead, and it refuses a `STUCK` that is a symlink or not a
regular file, leaving it untouched. A STUCK that `stuck.sh` wrote
before #909 may read `Last good:   step <N> <name>`, or lack that line, with a
zoneless `Created:` (`%Y-%m-%d %H:%M`). Such files are not rewritten, and every
reader accepts them.

Cleared by `/devagent:unstuck`, which removes the file, flips `[!]`
back to `[~]` or `[ ]` (operator chooses), and appends a log entry.
The row flipped is the one that actually carries `[!]` — in the active
revision block if one is there, otherwise the first in the file — located
by line rather than by step number, because closeout numbers are reused
across revision blocks; STUCK is removed only after that row has taken the
new glyph (#587). `/devagent:checklist-unstuck` applies the same rule to an
explicit issue directory.

**A stall in any revision block (#880).** `next` and `where` treat a regular
STUCK file of any `Kind:` but `question` plus a `[!]` row in ANY revision block as a stall —
the exact case `/devagent:unstuck` clears (`checklist_sentinel_stall`). `next`
halts before dispatching (and before a complete `--through` target or a done
active block can return 0), naming the row's step, line and block (the current
step keeps gate (a)'s `step N (name)` text); `where`
prints its `STUCK:` section for it. `next` warns once, without halting, on the
two shapes unstuck cannot clear: a `[!]` row with no regular STUCK file, and a
STUCK file with no `[!]` row. `revise` (and `--retier`) refuses to append a
block while the stall stands and changes nothing; unstuck first.

**`Kind:` (#962).** The header (the lines before the first blank line or
`## ` heading) may carry `Kind: <value>`. `stuck_kind` in
`scripts/lib/checklist.sh` is its one reader: no STUCK reads `none`; a STUCK
with no `Kind:` line (every STUCK written before #962), an empty value, or a
STUCK it cannot read reads `stuck`; any other value prints as written
(`question`, `watchdog`, ...).

**Guards (#963).** While `stuck_kind` reads `question`, the commands that
could undo the hold refuse it through one guard, `hold_guard` (which calls
`hold_refuse`) in `scripts/lib/checklist.sh`: pull (after its trust and quarantine checks,
before any fetch), switch (a held target, before the park), resume, revise
(with or without `--retier`), unstuck and checklist-unstuck (even with a `[!]`
in an older revision block), stuck and checklist-stuck, redraft (#929), and
`review-wave.sh reopen` (#669). Each changes nothing,
prints the STUCK path and its answer line (for an answered STUCK, the finish
line of "Open, unfinished, done" below, which ends `--finish`), and exits
`operator-question` (§3.8). sync
leaves the closeout row the STUCK's `Step:` names at `[?]` (no readable
`Step:`: no closeout row is flipped), and reap emits no candidate for it.
stuck and checklist-stuck make the check and the STUCK write under the
question lock hold.sh holds while it creates STUCK, taken only when
`questions/` exists; a lock wait that runs out falls back to an unlocked read,
so a real stop is never lost. Every other kind keeps its old handling. These
rules keep a model from undoing a hold by accident or through a devagent
command; they are not a security boundary.

**Question STUCK (#962).** `scripts/hold.sh` writes it, through the one
renderer in `scripts/lib/question-actions.sh`:

```
Kind:        question
Step:        5 improve
Reason:      improve: 14 bugs after round 3 of 3
Last good:   4 scope
Created:     2026-11-20T10:31:00-05:00

## Question
...
## Impediment
...
## Options

- `a` (recommended) Run round 4.
- `b` Stop and prune.

## Evidence
...

## How to answer

/devagent:answer devagent Issue-5 03 a
Other options: b
```

`Last good:` is `(none)` when no earlier row is `[x]`; with one option the
last line is `Other options: (none)`. The four sections come from the step's
question file: CR stripped, only those four `## ` headings, once each and in
that order, each with a non-blank line; every non-blank `## Options` line is
an option (`` - `<id>` ``, at most one `(recommended)` and exactly one in all,
an optional registered `[<tag>: <value>]`, the text). `NN` is the question's
number: one more than the highest among `questions/` names, the questions a
retire set aside (§5.2), the STUCK's answer line and the checklist log's
`question NN` entries, so a removed STUCK never frees its number. The answer line is read only after `## How to answer`.

**Open, unfinished, done (#1244).** A question is a question STUCK or a record
`questions/<NN>-<step>.md`. Its state is read from its `## Answer` block:

- `open`: no line equal to `## Answer`;
- `unfinished`: that line, and no `Done:` line after it;
- `done`: a `Done:` line after it.

The reader strips CR, finds the first line equal to `## Answer`, and matches
`^<Key>:[ ]+([^ ].*)$` only after it. So a `Done:` line in `## Evidence`, or inside
a `Text:` value, finishes nothing, a `## Answers` heading is not an answer, and
a label with only padding after it has no value: a blank `Done:` finishes
nothing.
`question_state <file>` in `scripts/lib/question-actions.sh` is the one
definition, and every caller reads it: it prints the state, and for a file it
cannot read it prints nothing and returns 1, which a caller treats as
unfinished, never as open. A question is answered when its state is not `open`
(`question_answered`). The answer (#964) writes the block, in the format
below; the readers use three of its keys, `Option:`, `Text:` and `Done:`, and
`question_answer_value <file> <Key>` prints a key's first value. The line that
finishes an answer has one builder, `question_finish_line`:
`/devagent:answer <project> <issue> <NN> --finish`, or, for a STUCK with no
answer line, `(no answer line; read the STUCK's ## How to answer section)`.

`question_list <issue-dir>` prints one line per question, in number order:

    <state><TAB><NN><TAB><step><TAB>blocking|notify-only<TAB><path>

It lists the question STUCK and every `questions/<NN>-*.md`, and leaves out an
open record with the STUCK's number (what a hold's takeover left behind).
`<state>` is `question_state`'s, or `unfinished` for a file that cannot be
read. `<NN>` is a record's file-name number, and the STUCK's is its answer
line's. `<step>` is the step name of the `Step:` header; a record with no
readable header takes its file name's. `notify-only` means a `Blocking: no`
header line. A field with no value is `-`, so no field is empty.

**The answer block (#964).** `scripts/answer.sh` (§7.6) appends it to the
question, after one blank line:

    ## Answer

    Option:      <id> | (none)
    Text:        <one line> | (none)
    Answered:    <ISO 8601>
    By:          operator | in session
    Action:      <tag> <value> done <ISO 8601>
    Done:        <ISO 8601>
    Notified:    <ISO 8601>

Each label and its padding take 13 columns, as in the header. `Option:` or
`Text:` (the operator's text, joined to one line) may be `(none)`, never both.
`By:` is `in session` for a reply the session recorded (`--in-session`).
`Action:` appears only when the chosen option has a tag, once its action has
run; `questions/.performed-<NN>-<tag>` stays the once-only rule (§7.6). The
lines are written in this order, and each only once: `## Answer` with its
first four keys; the action and `Action:`; the held row and the log entry; the
move; `Done:`; the `answered` line (§7.3); `Notified:`. For a question STUCK
the row its `Step:` names in the active revision block goes back to `[P]` when
the issue is parked and to `[~]` when it is not; a row that reads `[x]` or
`[-]`, or is absent, is left. The STUCK then moves to
`questions/<NN>-<step>.md`, the history record, replacing an open or
unfinished record of that name. An open record is answered in place, with no
row and no move. The checklist log gets, under the step name `answer`:

    - <ts>  answer: answered question <NN> (<option-id>|text)[ in session]; resume|no resume
    - <ts>  answer: question <NN> action <tag> <value> done

The first carries the resume decision: `; resume` when the answer returned
the row to `[P]`, `; no resume` otherwise. The second appears only with an
action. The operator's text stays in the record; no log entry or line holds
it.

The answer to a capture question (#965, below) is the same block in the same
order, less what a capture has nothing for: it has no checklist, so no row is
returned and neither log entry is written. Its STUCK moves to
`questions/<NN>-<name>.md` in the capture's directory, where `<name>` is the
step's name without the run. A capture's done record can end in one more line
of the block, the acted-on mark, where an issue has a log entry:

    Acted:       <ISO 8601>

`answer_acted` appends it once a caller has acted on the answer, and the
capture's reader then returns that answer no more (§7.6).

**Open record (#962).** An interactive ask writes the same text to
`questions/<NN>-<step>.md`; it is open while it has no `Blocking: no` header
line and its state is `open`. A hold takes over the step's open record: the
STUCK keeps its number and the record is removed.

**Notify-only record (#965).** A notify-only question (`hold.sh --notify-only
--step <name>`, §7.6) is a record `questions/<NN>-<step>.md` with the question
STUCK's text and one more header line, the second, written when the record is
rendered, in both modes:

    Kind:        question
    Blocking:    no

It stops nothing: it has no STUCK, no row is marked, the issue is not parked
and the checklist log gets no entry. Its step is a row of the active revision
block, whatever the row's mark, written `Step:        <N> <name>` as a hold's
is, or any other name that matches `^[a-z][a-z0-9-]{0,63}$` other than `grant`, `round`, `redraft` and `wave` (a step with no
row, such as `reap`), written with `-` for the number and no last good row:

    Step:        - reap
    Last good:   (none)

A notify-only record is never taken over or reused: each call with a question
file writes a new one, with the next number. `question_mark_nonblocking
<render>` adds the line to a render that is not yet published, and
`question_open_notify_record <dir> <step>` finds the step's highest-numbered
open one.

**Capture question (#965).** A question about a capture draft (`hold.sh
<project> --capture <slug> --step <name>`, §7.6) is written in the capture's
directory, `<devdoc>/Captures/<slug>/` (§3.6): as its `STUCK` when it is
raised the unattended way, and as the open record `questions/<NN>-<name>.md`
when an interactive session asks it. Either is the question STUCK's text with
three differences. The step is a name that matches `^[a-z][a-z0-9-]{0,63}$` other than `grant`, `round`, `redraft` and `wave`,
written `Step:        - <name>[ r<N>]`: `-` for the number and, when `--run`
gives one, the run (`^r[0-9]+$`) after the name. There is no last good row.
And the answer line names the capture in the issue's place:

    Kind:        question
    Step:        - crrf r3
    Reason:      crrf: findings remain after round 3
    Last good:   (none)

    /devagent:answer <project> --capture <slug> <NN> <option-id>

It has no `Blocking:` line. A capture counts its own questions: `NN` is one
more than the highest number in its own directory, whatever the project's
issues hold. The question stops no issue: no issue's STUCK, row mark, parked
entry or checklist log changes. Its states and its list are the ones above
(`question_list <capture-dir>`), and the line that finishes its answer is
`/devagent:answer <project> --capture <slug> <NN> --finish`. What it does stop
is the capture's own filing (§6.5). `question_capture_dir <project> <slug>` is
the one resolver of the directory: the slug passes `devagent_validate_slug`
and holds no space, no control character and no leading `-`, the devdoc is the
named project's own (never an ambient `DEVAGENT_DEVDOC_DIR`), and the
directory holds a `draft.md`.

**One stop at a time.** hold.sh refuses (exit 2, `one-stop`) on any STUCK but
an unanswered question STUCK for the same step, which it treats as a re-entry
that finishes an interrupted hold. A capture has one STUCK at a time too: a
capture question is refused (exit 2, `capture-stuck`) on any STUCK in the
capture's directory but its own unanswered question STUCK for the same step,
over which the same question sends the `notify` line again (§7.6); a
different question there is refused `capture-stuck` too, and a question
STUCK whose answer is unfinished is refused `capture-unfinished`, with its
finish line.

**An unfinished answer is not asked again (#1244).** In either mode hold.sh
also refuses, with exit 2 and nothing written, a step that has a blocking
record `questions/<NN>-<step>.md` whose answer is not finished. The
lowest-numbered such record decides the refusal: `unfinished` when its state
is `unfinished`, `unreadable` when it cannot be read:

    hold.sh: refused (unfinished): the step has an unfinished answer; finish it with /devagent:answer … --finish
    hold.sh: refused (unreadable): cannot read <path>; fix it, then retry

The record is found by its file name, as the open record is, so the ask and
the refusal never disagree on a record. A notify-only record (`Blocking: no`)
causes neither refusal, and neither does a done one. `/devagent:next` stops on
the same record before it dispatches the step (§7.2). The finish line names
`/devagent:answer … --finish` (§7.6 Standing answers).

**Watchdog STUCK (#972).** `watchdog.sh fire` (§7.3, "The kill record") writes
it, through `checklist-stuck.sh --kind watchdog --body-file`, after a
launcher's watchdog has killed a stalled session. That `fire` is its only writer
is convention, not enforcement: `checklist-stuck.sh` reserves only the kinds
`question` and `none`. Its form:

```
Kind:        watchdog
Step:        <N> <name>
Reason:      killed by the launcher's watchdog: <progress>; <dispatch>; launcher: <cleaned reason>
Last good:   <as for any STUCK>
Created:     <date -Iseconds>

Session:     <session id>
Waiting on:  <tool> in the transcript: <what>            (0-2 lines; or "in subagent <stem>")
Transcript:  missing at <path> | unreadable              (only then)
Swept runs:  <n>: <k> killed, <g> already gone, <r> PID reused and left alone, <s> survived[, <i> not started][; the sweep ran out of time]
- killed: pid <pid> start <start> cmd <command>
- already gone: pid <pid> start <start> cmd <command>
- PID reused and left alone: pid <pid> start <start> cmd <command>
- survived: pid <pid> start <start> still running <pid>[,<pid>...] cmd <command>
- not started: pid - start - cmd <command>
- not swept: <file name>: <reason>
Other runs:  <m> of this session for other issues, not swept
Leftovers:   none seen
Leftovers:   <n>, none removed or stopped (a lock may belong to another live session)
- index lock: <path> (<source tree|worktree|spike worktree|devDoc>)
- temp file: <path>
- staged devDoc changes: <k> path(s) under <issue-dir>
- wrapped run still writing: <log path>
```

On a Git Bash host this block comes in place of `Swept runs:` (#974):

```
WSL parts:   <n>: <k> killed, <g> already gone, <s> survived
- WSL part <killed|already gone|survived>: wrapper pid <pid> start <start>, command pid <pid> start <start> cmd <command>[; still running <distro>:<pid>[,...]][; its Windows process is still running and is not swept][; its wrapper is still running][; <note>]...
  - <distro>:<pid> start <start> <name> <ended|survived>          (at most 10 to a run)
```

`<what>` is `an unanswered AskUserQuestion` or `a permission prompt or a call
that never returned`; one `Leftovers:` form appears, the second followed by its
items. The `Swept runs:` block (#973, §7.3 "The kill record") is there only when
the session had registered runs: one row per run, `Other runs:` only when there
are any, `; its wrapper is still running` at the end of a row whose wrapper waits
on a process that lists no token. `<command>` is cut to 200 characters, control
characters removed. It is a regular `[!]` STUCK to every reader: `next` halts on it, `where`,
`catchup`, `status` and the portfolio show it (`stuck.kind` reads `watchdog`)
and `--ready` leaves its issue out, and `/devagent:unstuck` clears it, after
which `next` dispatches the killed step again. reap emits no candidate for it:
it is a kill record the operator clears, not a follow-up chore. The kill line
`checklist-stuck.sh` writes in `## Log` (`STUCK: <Reason>`), and the one `fire`
writes when no STUCK is written, carry no session id and no path of `fire`'s,
since `## Log` is committed with the devDoc. The first carries the launcher's
cleaned reason, so a launcher keeps ids and paths out of `--reason`;
the STUCK body keeps the id and the leftover paths
the operator needs to look at the killed session.

## 6. Commands

Every command is prefixed `/devagent:` (resolves naming collisions
with Claude Code built-ins and other plugins).

### 6.1 Invocation grammar

```
/devagent:<verb> [project] [issue [--origin|--fork]] [free-form note words ...]
```

There is no argument-parsing script — the standalone bash parser was
removed (#121/#122). The driving model applies this grammar and hands each
script its already-resolved positional arguments (project, issue-dir; a note
travels via the `NOTE` env var, not argv). The rules below define that
resolution, left to right:

1. If first token matches a `project.<name>` in `config.toml`, consume as project.
2. If the next token is an issue token, consume it as the issue (#1098). An
   issue token is all digits (`42`, a bare issue number), or a full issue id:
   a configured `dir_prefix` (longest first) plus a non-empty rest that fits
   its backend (GitHub, GitLab and disk: digits; JIRA: digits or a key
   `[A-Z][A-Z0-9_]*-N`; any other backend, only digits), or the
   `Issue-N` / `Issue-Fork-N` shape, which stays an issue token even when no source
   carries that prefix (a mistyped prefix then fails as a missing directory,
   never silently as a note). The model never classifies by eye: for a token
   matching `^[A-Za-z0-9._-]+$` it runs
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-resolve.sh" '<project>' '<token>'`
   (both arguments single-quoted; the consumed project, else `''`), and any
   other token is note text with no call made. Exit 0 prints the full id: a
   bare number resolves to the one existing `<dir_prefix><number>` directory.
   Exit 16 (`issue-not-token`): the token starts the note. Exit 14
   (`issue-not-found`): the number names no issue; report the ids tried.
   Exit 15 (`issue-ambiguous`): more than one exists; when a person is
   present, ask which listed issue was meant and re-run with the full id;
   unattended, stop and write no STUCK (no issue was resolved to mark).
   Any other non-zero exit: stop; the token is never taken as note text.
   Flag rule: `--origin` or `--fork` belongs to the all-digits token it
   immediately follows and picks that source's expansion; after a full id,
   or with no issue token, it is a usage error (exit 2). A `--`-prefixed word
   right after a bare number that is neither flag (`--frok`) is not note
   text: when a person is present, ask; unattended, stop as for a usage
   error. A lone `--` is not such a word: it still ends the positionals.
   Scripts resolve the same way through `scripts/lib/issue-resolve.sh`
   before any guard keys on the issue, so the quarantine guard, state, logs
   and branch names only ever see full ids.
3. Remaining tokens, joined with spaces, become `$NOTE`.

Every issue slot follows rule 2: 32 command files plus `skills/ship` and
`skills/next`, 34 slots, each hint spelling it `issue [--origin|--fork]`. The `checklist-*`
verbs (they take a path), `pull` (its own number form) and `answer`
(operator-only: it takes the full id and refuses a bare number) are outside
it.

**Breaking change (#1098).** A note that starts with a number now
needs `--`: `/devagent:draft <p> -- 42 tests fail`. Before #1098 a leading
`42` started the note; now it is the issue. A measurement of 5,136 past
invocations on two machines found no note that started with a number.

Defaults when omitted:
- project → active project from state, or the only configured project if exactly one
- issue → current `active_issue` for that project

Escape hatch for ambiguity: `--` separator stops positional consumption.

```
/devagent:ship volk Issue-676 please make the redteam changes
              ──┬─ ─────┬──── ─────────────────┬──────────────
              project   issue                  $NOTE

/devagent:ship volk -- please ship despite the lint warning
              ──┬─    ─────────────────┬───────────────────
              project                  $NOTE
```

`$NOTE` is:
- Passed to skill-type commands as user-intent context
- Written into the checklist log entry for script-type commands

### 6.2 Family A — Capture (pre-issue / epic authoring)

| Command | Type | Notes |
|---|---|---|
| `/devagent:capture <text>` | script + skill | Model decides issue vs epic; may propose "this is 7 epics" with scaffolds |
| `/devagent:capture issue <text>` | script + skill | Force-type to issue |
| `/devagent:capture epic <text>` | script + skill | Force-type to epic |
| `/devagent:scaffold <capture-slug>` | skill | Bin an epic capture into child issue drafts, each with its Dependencies block filled (#1105) |
| `/devagent:redissue <capture-slug>` | skill | Run the tier-split issue red-team (`redteam_issue_shared` + the triage tier's cumulative dimension parts, or a monolithic `redteam_issue` override) against the draft, write `redteam.md`, stamped with the reviewed text's hash (`capture/stamp-review.sh`, #968); on every tier it checks the draft's Dependencies block, and from Standard up each `Blocked by` entry on its tracker (#1105) |
| `/devagent:file <capture-slug> [origin\|fork]`, `/devagent:file --links-only <capture-slug>` | script | `issue/<backend>.sh create`; respects `permissions.push_mr`-style gate (a disk target asks none); refuses a capture that has an operator question that is not done (#965, §6.5), whose Dependencies block cannot be filed (#1105, §6.5), or that the leak gate holds (#968, §6.5) |
| `/devagent:crrf [topic hint]` | alias | Orchestrates capture → (scaffold) → redissue → adjudicate → file under one bounded autonomy grant; honors `permissions.push_mr` (#559) and the leak gate, asking one question per run for a denylist cause (#968) |
| `/devagent:crrf --follow-up <slug> [--id <item id>] [--no-drop] [topic hint]` | alias | The follow-up mode (#928, §7.6): takes one recorded draft through red-team, revise and file with no prompt, or holds it with one question. `capture/crrf-run.sh` decides from disk what comes next (§6.5) |
| `/devagent:reap [project]` | script + skill | Harvest follow-ups into `Captures/`; idempotent via content hashes |

### 6.3 Family B — Workflow (22 mandatory steps + the optional research, spike, and mergetoall steps)

| # | Command | Type | Implementation |
|---|---|---|---|
| 0 | `/devagent:pull` | script | `pull.sh` + `issue/<backend>.sh fetch`; scaffolds Issue dir. Under a trust policy in scope it reads `issue-fields` and the post-fetch records into `state/staging/`, refuses an issue another worker holds before the fetch and claims a free one before `issue.md` is written (#719, §8.2), decides the issue's provenance from those records (did a trusted approver approve the statement of work as it now reads; token `provenance`, which no release waives, though a release is itself an approval), renders the title, body and trusted comments, floor-checks the candidate (`steering`, `size`, `chars`; a trusted approver's release waives the first two while the statement of work is unchanged), writes `issue.md` only on PASS, then keeps `sow_hash` and runs the in-work release (§8.2, §9.3, #715, #923, #953, #716). Last, the screen (#717): one isolated, tool-less `claude -p` call on the policy's `screen_model`, which can only add a quarantine (`screen`, `screen-failed`) and leaves `screen.md` |
| 1 | `/devagent:research` | command | **OPTIONAL, off by default** — the pre-draft research step, flow-order between 0 and 2. Ships `[-]` in checklist-standard/perf; flipped to `[ ]` when the fetched body carries `research: required` in `## Workflow flags` (pull.sh table-driven flip, #535) or by a manual escape-hatch flip. Read-only: measures the world (cites file:line / URL / command output), builds nothing; writes `research.md` (Questions / Findings / Open unknowns). Draft consumes it via `## Pre-plan inputs`. |
| 2 | `/devagent:draft` | skill | `superpowers:writing-plans` (inline) or a dispatched planner (the `devagent:plan-drafter` agent, #1221) per the #284 contract; the entries of the pothole register that fit come from `devagent:pothole-matcher` (#1358, §5.2); writes `imPlan.md`; triggers `on_draft_start`; superpowers absent ⇒ built-in template-contract fallback + nudge (#541); the rederive prober's base fetch is bounded by `DEVAGENT_FETCH_TIMEOUT` (#843) |
| 3 | `/devagent:spike` | command | **OPTIONAL, off by default** — the post-draft spike step, flow-order between 2 and 4. Ships `[-]` in checklist-standard/perf; flipped by `spike: required` in `## Workflow flags` (pull.sh table-driven flip) or a manual escape-hatch flip. Runs the plan's `## Load-bearing unknowns` in a THROWAWAY worktree cut at the RESOLVED baseline (`scripts/spike.sh create|teardown`; never the issue branch, never HEAD — #72), records per-unknown VERIFIED/FALSIFIED/INCONCLUSIVE verdicts with evidence in `spike.md`, and destroys the worktree + temp branch on completion AND failure. Spike code is evidence, never product; a FALSIFIED core bet routes back to draft via `revise`. `scripts/spike.sh` is a helper the command calls, not this row's entry point, so `next.sh` dispatches the row skill-backed (#812). The baseline fetch is row 8's: same bound, refusal and warning (#843). |
| 4 | `/devagent:scope` | skill | `core-scope` — 6-question evaluation, edits imPlan; then the split rules (§13.9, #1318), which can hold the issue on a question or, on the answer `split-by-hand`, mark the step `[!]` |
| 5 | `/devagent:improve` | skill | `core-improve` (fork → `devagent:plan-improver`, #527) — bugs, side effects, ambiguities; the #286 pothole tripwire lives in the agent, which self-resolves the register through `devagent:pothole-matcher` (#1358, §5.2). A run that finds more than ten bugs starts the fix-and-recheck loop (#929, operator ruling of 2026-11-08): the session fixes the plan and the checker re-checks it, three rounds plus grants, counted by `checklist-round.sh` (§5.2), with a re-draft by `redraft.sh` when a finding overturns the approach; a first run whose register line says `not read whole` stops the step before it is recorded (#1355, §5.2); the operator is asked at the cap, on no change, or on a finding that needs an AC or scope change (§7.6) |
| 6 | `/devagent:prune` | skill | `core-prune` — moves extras to `imPlan-potentialFutureEnhancements.md` |
| 7 | `/devagent:tighten` | skill | `core-tighten` — final review pass on pruned plan |
| 8 | `/devagent:branch` | script + skill | `branch.sh` (prefix from `branch_prefix_map`); an issue with a recorded worktree is branched in that tree, never in `source_dir`, and a dead, dirty or other-branch one is refused (#944); the baseline fetch is bounded by `DEVAGENT_FETCH_TIMEOUT` and never prompts, a configured remote without `timeout(1)` is refused, and a failed fetch refuses when the clone lacks the ref, else cuts at the last-known commit and warns unless the remote confirms it as current (#843); `superpowers:using-git-worktrees` |
| 9 | `/devagent:implement` | skill | `superpowers:executing-plans` (superpowers absent ⇒ direct imPlan execution fallback + nudge, #541) |
| 10 | `/devagent:quality` | skill | `simplify` + project's `coding_standards.md` |
| 11 | `/devagent:document` | skill | `core-document-actual-work` — terse when no deviation |
| 12 | `/devagent:commit` | script | `commit.sh` — `commit_template.md`, `-s` (DCO), strips `(1M context)` |
| 13 | `/devagent:analyze` | script | the project's `analyze` family — `cmake` \| `shellcheck` \| `none` (§18); depends on commit per §11 |
| 14 | `/devagent:draftmr` | skill | `core-draft-mr`, fills `mr_template.md`; writes an `- open:` line under `## Merge gates` for each check owed before the merge that only the operator can make, a merge condition in `imPlan.md` or `intent.md`'s `## Answers` included, and carries existing gate lines forward unchanged (#911) |
| 15 | `/devagent:review` | skill | `superpowers:requesting-code-review` (superpowers absent ⇒ the wrapper's own dispatched-review fallback + nudge, #541); while redmr is pending its findings wait for redmr's joint pass (#669, `review-wave.sh mode` and `wait`: no commit, suite run or stamp at step 15 save before a cap hold); the reviewer is dispatched as `devagent:branch-reviewer` on both paths (#1222); a blocking finding starts the fix-and-recheck loop (#930, operator ruling of 2026-11-08, re-scoped 2026-12-11; `docs/fix-recheck-rounds.md`): the session fixes it in a new signed-off commit and a fresh reviewer re-checks the fix range against the previous report, three rounds plus grants, counted by `checklist-round.sh` (§5.2); the operator is asked at the cap, on no change, or on an AC, scope or approach finding (§7.6) |
| 16 | `/devagent:redmr` | skill | `core-redmr` using `templates/redteam_mr.md`; also carries the always-run **spec-touch question** (#435) — a diff that adds/renames/removes a config key, command, hook, or top-level directory with no matching spec change is flagged `[MAJOR]`; review and redmr run as one wave (#669, `review-wave.sh next`): redmr's joint pass fixes both steps' reports in one commit with one suite run and stamp, and a committed pass always gets a forced re-check; a `[BLOCKING]` finding, or a red final suite run, starts the fix-and-recheck loop (#930, operator ruling of 2026-11-08, re-scoped 2026-12-11; `docs/fix-recheck-rounds.md`): fixes are new signed-off commits and a fresh red-teamer re-checks the fix range, three rounds plus grants (§5.2); MAJOR does not trip; the operator is asked at the cap, on no change, on an AC, scope or approach finding, or on a finding tagged `[UNCLASSIFIED]` (§7.6) |
| 17 | `/devagent:preship` | skill | `core-preship` — fresh-context AC/findings/push-preview verification + the **spec-touch verification** (#435; adds/renames/removes of a spec-relevant surface must carry a spec change or FAIL) + **owed checks gated** (#911, verification 6: an operator check still owed with no line under `## Merge gates` FAILs, as an unreadable gate does; an open gate passes; `record` does not ask for the section, so a report without it is still recorded as a pass); ordering enforced by next.sh dispatch AND a ship.sh hard gate on non-terminal preship (absent step ⇒ no gate) (#149); main-session preflight (#1122): `preship-evidence.sh --attestable-exit` stops pre-dispatch; `claims-check.sh` reports stale `mr.md` claims for correction; never passes; rule 1a (#1097): the verifier runs `preship-deferred.sh`, quotes its `self-certification warning:` line (it fails nothing), and verifies a criterion a required check meets at the merged head by its static half, recorded as `deferred to CI at merge: <check>`; a hand Git Bash transcript stands in only where `issue.md` says the job cannot exercise the behaviour or the backend has no `mr-checks`; `commands/preship.md` packages `imPlan.md` only for a project with `required_checks`; #1240: `preship-preflight.sh supersede` moves an older `preship.md` into `analysis/` before dispatch (the prior report is kept), and `preship-verified-head.sh verdict` records the run's verdict with the head, baseline, tree, inputs, model and report hash it read (`verdict --unknown` after a lint double reject), in a report grammar `scripts/lib/preship-report.sh` parses: numbered `## <n>.` headings, `### ` entries for each criterion and finding ending in `tests: <path>::<name>; …` (a criterion shown only by named suite tests) or `fix files: <path>, …` (a blocking finding's fix and named files), and `Pinned head:`/`Tree at end:` above `Verdict:`; a missing evidence line fails nothing, it only makes that item ineligible to carry; #1241: with `[project.<name>.preship] delta = true`, `preship-preflight.sh mode` decides after `supersede` whether this run verifies the pinned head by its delta from `verified_head` (the new code reviewed, the items the change leaves untouched carried from the last passing report) or in full, and `preship-preflight.sh delta-check` judges a delta run's report before `verdict`: a carry it cannot confirm moves the report into `analysis/rejected/`, and the verifier is dispatched once more in full (§7.5, **Delta mode**); #1062: `record` refuses unless this run left a `preship.md` that ends with a PASS verdict |
| 18 | `/devagent:ship` | script | `ship.sh` — honors `permissions.push_mr` and `ship_as_draft`; triggers `on_ship`; if `fork_first=true`, fork first then reference upstream. First it warns about each recorded dependency that `depends_decide` does not find satisfied, or about a dependency file it cannot read; `--strict-deps` stops there with exit 2; each of these reads is bounded by `DEVAGENT_MERGEMR_READ_SECS` (20 s) (#828). On the local code backend (#1016) it pushes nothing, asks no `push_mr`, prints its plan at every ship and writes a local MR record (§9.2); any other backend pushes from the issue's tree (`worktree_path`, else `source_dir`, the #148 gate's tree), so client-side hooks see the branch (#1251). Each stacked-parent read, each push (its pre-push hook included) and `create-mr` is bounded: `DEVAGENT_SHIP_READ_SECS` (20 s), `DEVAGENT_SHIP_PUSH_SECS` (420 s), `DEVAGENT_SHIP_CREATE_SECS` (120 s); without `timeout(1)` ship refuses; Ctrl-C takes effect when the running call returns, exit 130, after a PR that was opened is recorded (#1064); each fork-first pre-flight fetch is bounded by `DEVAGENT_FETCH_TIMEOUT`, and a failed one warns (#843) |
| 19 | `/devagent:mergetoall` | script | **OPTIONAL, off by default** — ships `[-]` in every plugin checklist template that carries the row (and revision blocks); a devdoc override template is the author's responsibility. Flipped to `[ ]` at scaffold when the project configures `all_prs_branch` (`checklist_filter_mergetoall` in checklist_init / revision_block_text / retier). `mergetoall.sh` — honors `permissions.merge_to_all_prs` only (#885 retired the `merge_mr` fallback; `doctor` warns on `merge_mr` without it); squash-on-merge; keeps its unconfigured/zero-diff runtime auto-skip as backstop; requires green CI and stops on a closed, unmerged MR (§7.2); the opt-in `all_prs_auto_push` push is bounded by `DEVAGENT_MERGETOALL_PUSH_SECS` (420 s), a timeout or a missing `timeout(1)` counts as a failed push, and Ctrl-C during it finishes the step and exits 130 (#1064); the pre-flight base fetch is bounded by `DEVAGENT_FETCH_TIMEOUT`, and a failed one warns (#843) |
| 20 | `/devagent:mergemr` | script | `mergemr.sh` (#885) — reads the PR ship recorded (`mr_url`) and decides at once, never polling; merges only when `permissions.merge_mr = true` and only at the head the last passing preship recorded as `verified_head` (a head `preship-verified-head.sh forward` re-recorded, #1125, only on green CI); a head that lacks the default branch's current tip stops at rule 14 (#1077), as a conflict does; otherwise marks `[?]` until the PR is merged elsewhere (`/devagent:next` re-checks on its next run); a stop is `[!]` + `STUCK` (`mergemr rule <N>: …`); `[-]` when ship was skipped; waits `[?]` (rule `gate`, #911, between rules 7 and 8, whatever `merge_mr` says) while `mr.md` has an open or unreadable line under `## Merge gates` or an unclosed comment or fence, and turns an armed auto-merge off first when it may merge; with `required_checks` set (#1097) it merges only when each is `success` at that head (rule 15 stops on one that ended otherwise or is not reported after the grace; a passing preship clears it), stops `[!]` `CI NOT CHECKED` where the code backend cannot report checks (rule 20) and on an unacknowledged self-certifying diff (rule 21, `.devagent-selfcert-ack`, operator only), both whatever `merge_mr` says save that rule 21 only reports on rule 8's `[?]` line under `merge_mr = false`; rule 12 turns forge auto-merge off while a required check is not `success` or a self-certifying diff is unacknowledged |
| 21 | `/devagent:updatewbs` | skill | alias to `/devagent:wbs update` |
| 22 | `/devagent:impact` | skill | `core-impact` — quantify and record |
| 23 | `/devagent:lessonslearned` | skill | `core-lessons-learned` |
| 24 | `/devagent:cleanup` | script | `cleanup.sh` — restore tree, commit devdoc and sync it with origin (#1148), clear `active_issue`; drains pending pothole promotions (#586), then says, non-fatal, which private register layer is over its size ceiling and that a curation is due (#1359); on a oneshot-tier issue refuses before any side effect when `oneshot-zerodiff.sh` reports the tree carries unpublished change or cannot classify it (#595); restores the tree with `git checkout --no-overwrite-ignore`, so it refuses, row unmarked and nothing recorded, when the base branch tracks an ignored file in `source_dir` (#1075); for an issue with a recorded worktree it leaves `source_dir` as it is and prints the worktree and how to remove it (#944); runs `archive-transcripts.sh --if-configured` when `[archive].transcripts_dir` is set, non-fatal (#731); inside the same gate, when `<devagent_home>/actuals.json` is stale, starts `actuals.sh --if-stale` detached and does not wait (#735); after the sync, runs `efficiency.sh <project> --due <issue>`, which records the close in `[efficiency_closed_here]` and prints one `efficiency review due for …` line per due project, non-fatal (#1169) |

**Numbering & naming.** Step numbers are POSITIONS, not permanent IDs — assigned once, in the standard template's execution order, so the checklist's FILE order and its numbers agree by construction (#558). Numbered 0–24 top-to-bottom: 25 numbered step commands, 22 of them mandatory, with research (1), spike (3), and mergetoall (19) optional and off by default. Reduced tiers show a monotonic SUBSET with gaps — numbering is global, never per-tier, so step identity survives across templates. Inserting a future step renumbers the templates, the number-keyed logic sites, and the doc surface (~200 files); that cost is accepted deliberately (#558 D2) in exchange for a checklist a new reader can follow top-to-bottom. The research STEP (the `research: required` flag, this row) is DISTINCT from the research checklist TEMPLATE (`checklist_template = research`, a research-shaped issue type) — the flag flips a row; the template selects a whole checklist.

#### Workflow tier profiles (#537)

A tier is a named checklist template selecting WHICH of the 25 steps an issue
runs. Selection is per-issue: a `tier: <name>` key in the issue body's
`## Workflow flags` block (grammar: one `key: value` per line, keys lowercase
`[a-z-]+`, unknown keys ignored, value lines BARE — trailing inline prose is
part of the value and fails per-key validation, fail-closed; body segment
only — tracker comments, HTML-comment spans and fenced code blocks never
parse (#582: a fenced heading is documentation, and a fence opened inside a
live block ends it); the block
TERMINATES at the next `#` heading, at a blank line once at least one key has
been seen, or — while no key has been seen yet — at the first non-blank line
that is not a col-1 key, so an EMPTY flags heading followed by prose cannot let
a later col-1 `key: value` prose line parse as a live flag (#553; since #582
that close is no longer silent: `flags_validate` warns naming the closing
line, so a mis-cased or indented first key still closes the block but the
dropped keys are named, and an inline `<!--` on a key line warns naming the
key — diagnostics that run on EVERY pull, not only at first scaffold); first
consumer `scripts/lib/flags.sh`, extended by #535/#536). `pull.sh`
validates the value against the table below BEFORE any path interpolation
(the value arrives in remote content), then passes it to `checklist_init` as
the template name, overriding the project's `checklist_template` default. No
key ⇒ project default ⇒ standard — exactly the prior resolution chain. The
override fires only at first scaffold; the post-scaffold path is the
escalation valve `revise.sh --retier <tier>` (a revision: appends the new
tier's rows minus rows 0/1/3 (pull, research, spike), updates `Template:`, resets the step pointer in one
issue-keyed transaction, logs `retier: <old> → <new>`; never destructive).
Tier and model are orthogonal axes: tiers select STEPS; `step_models` (§7.4)
selects who runs them — docs may suggest pairings, the schema enforces none.

**Duplicate keys are FIRST-match-wins** (#561, documenting shipped behavior):
`flags_get` stops at the first matching line, so a body carrying
`tier: opus-checking` above `tier: oneshot` yields `opus-checking` and the second
line is dead. To combine a template tier with a model annotation, use `tier:` plus
`checking-model:` — one line each. Note this is deliberately the OPPOSITE of the
per-issue marker's duplicate rule (§7.4: two lines for one class is a hard error):
the flags block is REMOTE content under a forward-compat "ignore what you don't
understand" contract, while the marker is LOCAL operator-authored state where
ambiguity is a bug.

##### Per-issue model steering keys (#561)

Two further `## Workflow flags` keys, orthogonal to `tier:`, select WHICH MODEL
runs a class of steps. They write the per-issue `.devagent-step-models` marker at
first scaffold; §7.4 owns the marker format and the full precedence chain.

| Key | Class | Canonical steps |
|---|---|---|
| `implementation-model: <token>` | *thinking* | 2 draft · 9 implement · 10 quality · 11 document · 14 draftmr |
| `checking-model: <token>` | *checking* | 5 improve · 15 review · 16 redmr · 17 preship |

Legal tokens: `sonnet | opus | haiku | fable | inherit` — the Agent tool's closed
model enum plus #291's reserved `inherit`. Validated fail-closed BEFORE any file
write, so a rejected value leaves neither a checklist nor a marker.

**ENFORCEMENT DIFFERS BY STEP, and the key names under-promise their coverage —
state this wherever the keys appear.** `checking-model` is FULLY ENFORCED: all
four checking steps dispatch, and consume the resolved tier as the Agent-tool
`model:` override (`docs/checking-dispatch-contract.md`).
`implementation-model` is ENFORCED for step 2 only — draft's dispatched planner,
which resolves the step-2 tier via `step-model.sh` — and ADVISORY for 9/10/11/14,
which run inline:
<!-- The literal dispatcher form (step-model.sh followed by the project
     placeholder and a step number) is deliberately NOT spelled out on the line
     above. tests/checklist-numbering.bats greps commands/ and docs/ for that
     exact shape, treats every hit as a DISPATCHER INSTRUCTION, and pins the
     count. This sentence is descriptive prose, not an instruction, so it must
     stay out of that subject set or it inflates the audit's denominator.
     (This comment cannot spell the form out either, for the same reason.) -->

a session cannot swap its own model, so there the tier surfaces only as the
`next` / `catchup` hint.

**Compat shim — `tier: <model>-checking`.** A `tier:` value of the form
`<model>-checking` (model in the legal-token set) is a MODEL annotation from a
convention that predates #537's claim on the `tier:` key. It no longer dies:
`pull.sh` warns, leaves the template on the project default chain, and interprets
it as `checking-model: <model>`. The shim is PERMANENT grammar and warns
ALWAYS — the warning is the migration nudge, and a removal date would orphan
capture drafts that are not yet filed. Any other unknown `tier:` value still dies
listing the legal tier names. An explicit `checking-model:` beats the shim, with a
warning.

Like `tier:`, these keys fire only at FIRST SCAFFOLD; the post-scaffold path is
hand-editing the marker (`revise.sh --retier` stays template-only).

Executor convention (canonical statement; command docs carry the per-step
mapping): a prerequisite whose producing step is absent from the issue's
ACTIVE revision block is N/A, not a halt — branch produces the branch, draft
produces imPlan.md, tighten produces the Definition of done. Compressed tiers
only work because executors apply this rule; scope it to the active block,
since after a retier earlier revision blocks may carry rows the current tier
omits.

| Tier | Rows | For |
|---|---|---|
| oneshot | 0, 9, 11, 23, 24 | An operational action, not a repo change ("run the release mechanism"). Document (11) is the verify beat: execution evidence required. Commit/ship rows absent by design — an action that produces a diff belongs in standard. ENFORCED, not prose: `scripts/oneshot-zerodiff.sh` checks the tree carries no unpublished change (on the base branch, no commits beyond `default_baseline`, no uncommitted paths) and cleanup (24) refuses on `violated`/`indeterminate`; it cannot attribute the change to the issue, since the tree is shared (#595). |
| standard | all 25 rows | Full rails: features, bugfixes (default). |
| perf | standard minus 21 (updatewbs; impact stays) | Performance work. |
| docs-only | 0, 2, 8, 11, 12, 14, 15, 17, 18, 19, 20, 24 | Documentation-only changes. |
| research | 0, 2, 4, 5, 11, 23, 24 | Research-shaped issues (the research TEMPLATE, distinct from the #535 research STEP flag). |
| starter | 0, 2, 8, 9, 11, 12, 14, 15, 17, 18, 19, 20, 24 | A newcomer's first issues: docs-only plus implement (9). Keeps a written plan, a branch, a commit, a fresh-context review and preship, and a recorded ship and merge; drops the plan gauntlet (scope, improve, prune, tighten), quality, analyze, redmr and the closing bookkeeping (updatewbs, impact, lessonslearned). Hand-picked, unlike the reserved `simple`, which waits on skip data. |
| simple | RESERVED | Waits for skip-glyph data: `[-]` marks already measure which steps operators actually skip; a few weeks of data names the skip-set. |
| ultra | RESERVED | Research + multi-spike + redraft loopback; waits for a first issue that genuinely needs it — the revise machinery already expresses it manually. |

### 6.4 Family C — Revision (post-MR feedback)

| Command | Type | Notes |
|---|---|---|
| `/devagent:comments` | script | `code/<backend>.sh mr-comments`; writes to `revisions/r<N>/comments.md` |
| `/devagent:revise` | script + skill | Increments revision; appends new "## Revision N" block to checklist; resumes from `draft` with comments in context |

### 6.5 Family D — Context / state helpers

| Command | Behavior |
|---|---|
| `/devagent:init <project>` | Interactive bootstrap of a new `project.<name>` entry |
| `/devagent:where [project]` | Reports active issue + last step + next step; offers "Continue?" but does **not** execute. Lists what waits on the operator in the active issue and in each parked one (#1244, below) |
| `/devagent:next [project] [issue [--origin\|--fork]]` | Executes the next actionable step on the named issue, else the active one. Every command it prints names the project and the issue (#578, #884); a named issue that is parked, and is neither displaced nor the session's own (its pin, else the slot), is refused, naming `/devagent:resume` |
| `/devagent:use <project>` | Deliberately switches the global active-project pointer (`state/_active.toml`), then prints the resolved state (#349). The one arg-driven pointer writer; warns when a `DEVAGENT_ACTIVE_PROJECT` env pin shadows the change (env beats the pointer for this session, #434) |
| `/devagent:status [project\|--all]` | Multi-project dashboard: active, stuck, parked, idle, and what waits on the operator in each active and parked issue (#1244, below) and in the project's capture drafts (#965, below); then one line per devDoc repository with commits not on origin (#1148, below) |
| `/devagent:launch --list` | One table of every Claude session (interactive and background) on this machine and each `[hosts.<name>]` machine, queried in parallel over one hardened ssh call; blocked/failed background sessions flagged first, with the resume/remove commands to run by hand. `--watch [SECS]` redraws in a terminal only (#1152) |
| `/devagent:launch <project> <issue> [<host>]` | Start one background session for the issue on the one machine whose state has it (every machine is asked first, read-only; refused when two or more have it, or none does, #1155) or on the named machine (refused when another machine has it), pinned to the project and issue through `claude --bg --settings`, which also turns off Claude Code's background-session worktree guard for that session (`"worktree": {"bgIsolation": "none"}`) so it works in place; arguments refused before connecting; the target's own config, state and checklist pick the first command; refused when a session already sits in the project's tree there (#1154) |
| `/devagent:devdoc-commit [--here] [--quiet <minutes>] [--time-limit <seconds>] [--unattended \| --list \| --item <machine>:<item>... \| --hold <machine>:<item>...]` | Commit the devDoc items nobody is editing, on this machine, one commit each (§3.3, "Quiet items"). With the operator present and none of the last four options it lists first, then commits the quiet ones, and Claude may hold one back, saying why; `--unattended` asks nothing. Never pushes (#1414) |
| `/devagent:catchup [issue [--origin\|--fork]]` | Synthesizes issue.md + imPlan + actualWork + last comments + last 5 log entries into one-screen rehydration |
| `/devagent:park [issue [--origin\|--fork]] [--reason "<text>"]` | Marks `[P]`, saves state, clears `active_issue`. `--reason` (#962) is appended to the park's log entry, which also records the marked row and its earlier mark: `park: issue parked (row 5 improve was [~]): <reason>`. An issue held on an operator question keeps its `[?]` row (no `[P]`) |
| `/devagent:resume <issue> [--origin\|--fork]` | Reactivates a parked issue as `active_issue`; a bare number counts only parked issues; refused (`quarantine-refused`) while the active issue it would displace is quarantined (#1280) |
| `/devagent:switch <issue> [--origin\|--fork]` | Sugar: park current + resume target in one call; a bare number counts only parked issues; refused (`quarantine-refused`) while the current issue is quarantined |
| `/devagent:answer <project> <issue> [NN] [<option-id>] [--text-file <path>]`, `/devagent:answer <project> <issue> NN --finish`, `/devagent:answer <project> --capture <slug> [NN] [<option-id>] [--text-file <path>]`, `/devagent:answer <project> --capture <slug> NN --finish` | Records the operator's answer to an operator question (a question STUCK or an open record) and puts the held step back in line; with `--capture <slug>` in the issue's place the question is a capture draft's, and no step is held (#965); operator-only (`disable-model-invocation: true`, refused when unattended). Grammar, order and exits: §7.6 Standing answers (#964) |
| `/devagent:questions` | Walks the operator through every held operator question, then every open notify-only one, of every configured project's issues and captures, oldest first, one at a time, and records each reply with `answer.sh --in-session` (#1334, §7.6). A dismissed or skipped question stays as it is. Refused in an unattended session; run only when the operator asks |
| `/devagent:stuck "reason"` | Marks `[!]`, writes STUCK file |
| `/devagent:unstuck` | Removes STUCK, flips `[!]` to operator's choice of `[~]` or `[ ]` |
| `/devagent:doctor [project]` | Validates prerequisites (bash, git, python3, jq), `config.toml`, backend auth, reachability; reports issues; shows each private pothole layer's triggers and bytes against its ceiling (#1359); its only state change is clearing the hook stamps (§8.1) |
| `/devagent:depends <A> [--origin\|--fork] on <B> [--origin\|--fork]` | Records `Issue-A depends on Issue-B`; `ship` warns about each dependency not satisfied (#828). A bare number with no local dir names the default source's issue (#1098) |
| `/devagent:depends check <issue> [--origin\|--fork]` | Read-only (#1092): one `<dep><TAB><status><TAB><reason>` row per recorded dependency, `satisfied`, `waiting` or `unknown`, decided by the function mergemr's rule 7 uses (`depends_decide`). Exits 0 when every row is `satisfied` or there are none, else 3. The one form that runs the trust check, since it calls the tracker. Rows, reasons and the other exits: `commands/depends.md` |
| `/devagent:depends list [project]` | Prints dependency graph |
| `/devagent:grep <pattern> [project]` | Greps across all issue dirs (issue.md, imPlan, actualWork, mr, checklist) |
| `/devagent:history [project] [issue [--origin\|--fork]]` | Concatenated log view |
| `/devagent:template list\|show <name>` | Inspect resolved artifact templates |
| `/devagent:sync [project\|--all]` | Async merge detection; transitions issues whose MRs were merged outside our session, unblocks `[?]` closeout steps, and prints a `CLOSEOUT:` nudge routing to `/devagent:next --auto` (#363; executes no closeout steps itself) |
| `/devagent:statusreport [project]` | Generates status report, advances pin, commits to devdoc |
| `/devagent:efficiency [project] [--last N] \| [project] --close <file>` | Writes a per-host review of the uncovered closed issues' per-step figures (`EfficiencyReviews/<host>/<date>.md`, #1168), has `core-efficiency` answer its four Findings questions, then `--close` checks them, marks the review closed and commits it to devdoc; cleanup runs `efficiency.sh <project> --due <issue>` (#1169) |
| `/devagent:curate <project> --layer project\|workflow [--triggers <N>] [--bytes <N>]` | Operator-only (#1360): the model drafts merges, shortenings and drops of one private pothole layer towards the given size or its ceiling, in `PotholeCurations/<date>-<layer>-<NN>/`; `curate-potholes.sh` pages the layer, checks the proposals and renders `draft.md`. Changes no layer |
| `/devagent:curate-apply <project> <draft-id> <digest> [--strike <n>[,<n>...]]` | Operator-only (#1360): applies that draft less the struck proposals, on the layer as it is now, and commits the layer alone. The digest ties the approval to the text that was read. Refuses an unattended session, a changed draft, a listed entry that changed, and one with a staged operation in any project that shares the layer. Exits: `commands/curate-apply.md` |
| `/devagent:wbs <init\|update\|order\|exclude\|show>` | WBS authoring/render (see §13) |
| `/devagent:portfolio [--out PATH \| --ready]` | Writes one portfolio JSON document over every configured project's WBS, with a parse report; `--ready` prints the ready leaves of every project instead; read-only (see §13.4) |
| `/devagent:milestones [project] [--issue <issue> [--origin\|--fork] \| --all] [--json]` | Prints each issue's dated milestones (tracker opened/closed, linked MRs opened/merged, checklist steps, parks, revisions) and spans; read-only (see §13.5) |
| `/devagent:actuals [--archive DIR] [--project P] [--out PATH \| --stdout] [--if-stale]` | Builds `<devagent_home>/actuals.json`, the per-issue actuals (tokens, time, sessions, dated milestones) the portfolio reads (see §13.6) |
| `/devagent:auth <create\|store\|rotate\|destroy\|status> [project] [backend]` | Auth subsystem entry points |

**What waits on the operator (#1244).** `where` and `status` print one report
for an issue, `question_report` in `scripts/lib/question-actions.sh`, from
`question_list` (§5.3) and in its order:

    held: <issue> question <NN> at <step> [<row mark>]: <STUCK path>
      Reason: <the Reason: value | (no reason)>
      Answer: <the ## How to answer line | (no answer line)>
    open question: <issue> <NN> at <step>[ (notify-only)]: <record path>
    unfinished answer: <issue> <NN> at <step>: <path>
      Finish: /devagent:answer <project> <issue> <NN> --finish
    unreadable question: <issue> <NN>: <path>

A question STUCK is `held:` in every state, because while it exists it stops
`next` and the guarded commands that would undo the hold (§5.3 "Guards");
`where`, `status` and `checklist-log` still run. Once it is answered (§5.3), a
`Finish:` line stands in place of its `Answer:` line. `<row mark>` is the
mark, in its brackets, of the row
the STUCK's `Step:` names in the active revision block (`[?]` after a hold), or
`[no row]`. A STUCK with no answer line has `-` for `<NN>`; once it is
answered, its `Finish:` line is the pointer `question_finish_line` prints
(§5.3). A record that is not done is `open question:` (`(notify-only)` for one
with `Blocking: no`) or `unfinished answer:`; one that cannot be read is
`unreadable question:`; a done record has no line. A STUCK of any other kind
is shown as before.

`/devagent:where` prints `Questions:` and the active issue's report, indented
two spaces, after `Current step:` (or after `All steps complete.`), and
nothing when the report is empty. While the active issue is held, and while
the current step has an unfinished or unreadable blocking record (or its
questions cannot be listed), it leaves out the `Run /devagent:next to execute
the next step.` hint, because `next` would stop there: the report's `Answer:`
or `Finish:` line is what moves the issue. Under its `Parked:` line it prints
each parked issue's report, indented two spaces. `/devagent:status` prints the
active issue's report under its `Active:` line, after the `STUCK:` line it
keeps, and each parked issue's under `Parked:`, all indented four spaces. With
no question, both print what they printed before. The report writes nothing.
No reader runs for an issue that has neither a STUCK nor a `questions/`
directory, and a project's devdoc directory is read for its parked issues
only when it has one (`status` reads it once, for this and for the not-pushed
line). A report that fails is one warning on stderr, and the command goes on.

**What waits on the operator in a capture (#965).** The questions of a capture
draft (§5.3) have the same report, `question_report_capture` in
`scripts/lib/question-actions.sh`, from `question_list` over the capture's
directory and in its order:

    held: capture <slug> question <NN> at <step>: <STUCK path>
      Reason: <the Reason: value | (no reason)>
      Answer: <the ## How to answer line | (no answer line)>
    open question: capture <slug> <NN> at <step>: <record path>
    unfinished answer: capture <slug> <NN> at <step>: <path>
      Finish: /devagent:answer <project> --capture <slug> <NN> --finish
    unreadable question: capture <slug> <NN>: <path>

It differs from an issue's report in three ways. The `held:` line has no row
mark, since a capture has no checklist. The `Finish:` line names the capture.
And a `STUCK` in the capture's directory that the list does not take as a
question (a plain STUCK, one whose `Kind:` line is damaged, one that cannot be
read) is never left out. It is the first line, with `--` for its number:

    unreadable question: capture <slug> --: <STUCK path>

A capture is filed only when nothing in it waits on the operator, and "cannot
tell" is never "no question". No answer clears such a file: it is repaired or
removed by hand. A done record has no line.

`/devagent:status` prints the report of each of a project's captures, every
`<devdoc>/Captures/<slug>/` in name order, indented four spaces under one
`  Capture questions:` line, after the project's parked issues. The header is
printed only when some capture has a waiting question, so a project whose
captures wait on nothing prints what it printed before. A capture whose
questions cannot be listed is one warning on stderr,
`status.sh: WARNING: cannot list the questions of capture <slug>`, and the
command goes on. `/devagent:where` lists no capture.

`/devagent:file` (`scripts/capture/file.sh`) does not file a capture while a
question of it is not done (its question STUCK, or a record under
`questions/`), or while its `STUCK` is no readable question. It exits 3 before
the tier check, the permission gate and `.pending`, with or without
`--refile`, and creates nothing. On stderr it prints

    file.sh: capture <slug> has an operator question that is not done; answer it with /devagent:answer <project> --capture <slug>, then file:

and then the report, indented two spaces. `<project>` on that line is the
project that owns `DEVAGENT_DEVDOC_DIR`, and the text `<project>` as it stands
when no single project owns it. The line says "answer it" whichever entries
follow; under an `unreadable question:` entry the remedy is the repair above.
A `questions` entry that cannot be listed stops the filing the same way, with
one line:

    file.sh: cannot list the questions of <capture dir>; check its permissions, then file again; nothing was filed

A capture with neither a `STUCK` nor a `questions` entry is checked by file
tests alone, and one whose questions are all done goes on to the gates below.

**The Dependencies block of a draft (#1105).** An issue draft says what it waits
for in a block that `scripts/lib/deps-block.py` reads:

    ## Dependencies
    Blocked by: #12, owner/repo#34
    Not blocking: #7 (shares the parser, either order works)

`Blocked by:` is required and takes `none` or references separated by commas.
`Not blocking:` is optional, and each of its entries has a reason in
parentheses. A reference is `#N`, `owner/repo#N`, an issue URL, a Jira key,
`disk:<N>` or `capture:<slug>`, in the forms `wbs-import.py` reads. Keys and
`none` are read in any case, keys at the start of a line; an indented line
continues the value above it, whole-line comments are skipped, and the block
ends at the next heading. The reader exits 0 (read, one row per entry), 2 (usage
or an unreadable draft), 3 (refused, with `deps-block: line <n>: <text>`) or 4
(no block), and never 1, which is a crash. No refusal repeats text of the draft,
because the leak gate has not read it yet.

Which heading counts follows the `## Workflow flags` reader (`flags.sh`): one in
an HTML comment or a backtick fence, or below `## Comments (`, does not. One
that a fence or comment hides without ever closing is refused, and the message
names the line that opened it. Known limits: a tilde fence is not seen; only the
exact heading `## Dependencies` is read, so `## Depends on` reads as no block; and
a `<!--` written as plain text hides everything up to the next `-->`, so a block
between the two reads as no block although the tracker shows it. An epic needs no
block, but one that has the heading is checked like any draft.

`file.sh` checks the block after the question and tier checks and before the
permission gate, for every target, a disk target included, and with or without
`--yes` or `--refile`:

| Reader | `file.sh` |
|---|---|
| read, no `capture:` entry | goes on and prints nothing |
| read, with a `capture:` entry (until #1391) | exit 3: `file.sh: draft.md line <n>: a capture: reference cannot be filed yet; name the sibling in prose, or its issue once it is filed`, then the last line below |
| refused | exit 3: the reader's line, then the last line below |
| no block | goes on, with `file.sh: warning: draft.md has no ## Dependencies block, so the issue will state no dependencies` |
| anything else | exit 3: `file.sh: cannot check the ## Dependencies block (deps-block.py exit <rc>); nothing was filed` |

    file.sh: capture <slug> was not filed: correct the ## Dependencies block in draft.md, then run /devagent:redissue <slug>

A refusal creates nothing and leaves no `.pending` and no `gate.log`.
`scripts/capture/deps.sh check --slug <slug>`
runs the same check without filing, for the capture skill and the red-team.

**Native links (#1390).** A `Blocked by:` entry becomes a native blocked-by link
of the new issue when all of this holds: it names an issue of the very repo filed
to; the backend is `github` or disk; no trust policy is on the host, in scope or
not; and, on GitHub, `viewer-permission` (§9.1) answers `TRIAGE`, `WRITE`,
`MAINTAIN` or `ADMIN`. The permission is read once, after the gates, and only when
an entry could use it. Any other answer, or none, keeps every entry as text and
prints one of

    file.sh: links: the account's permission on <repo> is <WORD>, so every dependency stays as text
    file.sh: links: the account's permission on <repo> could not be read, so every dependency stays as text

What is filed is `draft.md` with its block rewritten, from a temporary file;
`draft.md` itself never changes, and a draft with no block, or with
`Blocked by: none` alone, is filed as it stands:

- the entries that get no link stay, as `Blocked by (not linked): <ref>, <ref>`,
  each as written; with none left the section goes;
- the `Not blocking:` lines move to the end of `## Related` or
  `## Relationships`, or to a new `## Related`.

After the create, in this order: `filed.toml`, with every link `pending` under
`[blocked_by]`; `.pending` removed; the URL on stdout; one `link-blocked-by` call
per link, in draft order, each state saved before the next call; the devDoc
commit. A kill at any point leaves the unfinished links `pending`. The states are
a closed set: `pending`, `linked`, `failed (exit <n>)`,
`refused (permission denied)` and `refused (unsupported)`. Each link prints one
`file.sh: link #<N>: <state>` line on stderr, with the remedy when it is not
`linked`. A link never changes the exit: the issue is filed.

No verb is ever given the repo part of a reference: a link call gets the repo
filed to, the new issue's number and the entry's number.

**The leak gate on a filing (#968).** After those checks, the
permission gate and the repo, title and backend checks, and before the label
lookups and `.pending`, `file.sh` runs `post-gate.sh check` (§9.1) for
`tracker`, `names` and `review` on `draft.md`, with `--draft` and the
capture's `redteam.md` as the record. All three always run. The project is the
one that owns `DEVAGENT_DEVDOC_DIR`, else `DEVAGENT_PROJECT`. A verdict counts
only with its own exit code; a check that could not run, or whose verdict cannot
be read, is `file.sh: <check> hold gate-error <detail>`, the detail one of
`no-project`, `no-repo`, `no-backend`, `no-verdict` and `log-failed`. A cause
left standing creates nothing, leaves no `.pending` and exits the registered
`leak-held` code, with

    file.sh: leak-held: capture <slug> was not filed: <cause>[, <cause>...]
      <cause>: <remedy>

`--yes` overrides `review-missing`, `review-stale`, `review-blocking`,
`unowned` and `denylist-missing-unrecorded`, and nothing else: any other cause,
one the gate gains later included, is final. Under a policy in scope `--yes` is
refused, so every cause is. In a session marked unattended every cause is final
too: `--yes` is the operator's confirmation, and there it opens `push_mr` alone.
No remedy names `record-denylist`.

For a JIRA tracker the project checked is the one `create` files to: the key the
environment names, else the configured `repo` (`wbs-tracker.py jira-key`). When
the two differ, stderr names both.

Each run that reaches the gate appends `<YYYY-MM-DD HH:MM>  <line>` (UTC) to the
capture's `gate.log`: the three verdict lines, then `file.sh: --yes overrode
<cause>` for each cause overridden. A run that would file and cannot write the
log is refused (`log-failed`). At a closed permission gate (exit 4) the checks
run with `--no-record` and nothing is logged; for a GitHub owner that is not
listed the tracker check makes its two read-only lookups (`repo-owner`,
`whoami`) there too. The plan carries
`  leak gate: pass`, or one `  leak gate: <check> hold <cause>[ <detail>]` line
per held check.

The gate is skipped exactly where `push_mr` is: when the script that will run is
the plugin's own `disk.sh`. That run leaves no `gate.log`. An issue is public
only when someone publishes it from the disk folder, and
an issue published from there later was never checked at filing. A `disk.sh` in
another backends directory is gated like any tracker.

The gate reads `draft.md`, and the body filed is made from it (#1390): the body
adds only the fixed words `Blocked by (not linked):` and `## Related`, so it
says nothing the gate has not read.

An edit made to `draft.md` between the checks and the `create` call is not seen
(accepted).

**The follow-up mode's script (#928).** `/devagent:crrf --follow-up <slug>` keeps
no count and no decision in a session: one script reads them from the capture's
directory. Its forms are

    crrf-run.sh <project> status --capture <slug>
    crrf-run.sh <project> save --capture <slug>
    crrf-run.sh <project> file --capture <slug>

`status` writes nothing and makes no trust entry check. It prints, always all and
in this order, `dir=`, `runs=`, `allowed=`, `verdict=`, `reviewed=`, `answer=`,
`settled=`, `target=`, `number=`, `record=`, `cause=`, `case=`, `state=` (`filed`,
`dropped`, `held` or `due`, for a caller) and `next=`, the mode's next act. The
table that gives `next=` and `case=` is the script's header, its one home. `save`
copies a finished, stamped report to the next `revisions/r<N>/redteam.md` and
prints `r<N>`; called again it writes nothing, and it counts a report only when
`next=` is `save`: not past `allowed=`, and not while a question waits. `file` works `next=` out again,
marks the newest answer as acted on, calls `file.sh` once and never with `--yes`,
and prints `result=` (`filed`, `refused`, or `unknown` when the issue may exist),
`number=`, `exit=` (`file.sh`'s) and `causes=` (the leak gate's). It sets the
backend, the repo and the `push_mr` gate from the project's config, not from what the
session exports (`DEVAGENT_ISSUE_BACKEND_DIR` and `DEVAGENT_JIRA_PROJECT_KEY` still
count, as for `file.sh`); a trust policy's own `file` gate still decides under a policy.

Exits: `0` done, for `file` filed; `2` usage; `3` something that decides cannot be
read, or a write failed, with the reason on stderr and nothing on stdout; `5`
`save` with no run to count now, `file` when the draft is not to be filed now; `6`
`file` did not file; `9` and `10` the trust entry check of `save` and `file`.

**Retrying links (#1390).** `file.sh --links-only --slug <slug> [--yes]` writes
the links that `filed.toml` holds as `pending` or `failed`, in this order: usage
(exit 2; `--target` and `--refile` are refused); any trust policy on the host
(exit 9, before a tracker call); `filed.toml` read and checked (exit 3); nothing
left to write (exit 0, whatever the gate says); the backend and, for disk, the
folder from the owning project's config by the recorded `target` (exit 3);
`push_mr` or `--yes`, skipped for the plugin's own `disk.sh` (exit 4); the
writes; the devDoc commit; exit 0, or 3 when a link is still open. It never opens
`draft.md`, and no draft, question, tier, block or leak check runs, because it
sends recorded issue numbers alone. A `.pending` marker beside `filed.toml` gives
a warning, and the links of the recorded issue are retried. Filing a filed capture
again without `--refile` exits 3 as before; while links are `pending` or `failed`,
its line names them and `/devagent:file --links-only <slug>`, not `--refile`. A
link whose cause lasts stays `failed`: once the dependency is on the issue as
text, deleting the entry's line under `[blocked_by]` settles it.

**The devDoc not-pushed line (#1148).** After the project blocks (`--all`: after
every block; `<project>`: after its own), `/devagent:status` prints one line for
each devDoc repository the shown projects use that has commits not on origin,
read from local refs only (no network call):
`devDoc <repo>: <N> commits not on origin/<branch>, oldest <author date>`
(`%Y-%m-%d %H:%M %z`), or `devDoc <repo>: branch <branch> is not on origin`,
`devDoc <repo>: commits not on origin/<branch> could not be counted`, or
`devDoc <repo>: HEAD is detached, so the devDoc sync cannot run`. A repository is
in scope when it has an `origin` and at least one configured project with
`commit_devdoc = true` uses it (the sync's own scope, by repository); a shared
repository prints once. Status reads the `commit_devdoc` config key, not a trust
policy, so under a trust policy that sets it differently its scope can differ from
the sync's. It is the lasting signal of a failed or skipped sync,
whose cleanup still exits 0.

## 7. Chaining

### 7.1 `--auto` and `--through`

Any executing command accepts:

- `--auto` — continue chaining through end-of-workflow without
  prompting between steps. Equivalent to `--through cleanup`.
- `--through <step>` — chain up to and including `<step>`, then stop.
  `<step>` is resolved by name in the active revision block; a step present
  only in an older revision block is refused (#1029).

Without either flag, every step ends with:

```
✅ step 9 (implement) — done.
   log: 2026-05-19 14:32  implement: 3 files changed, all tests pass
   STUCK: no

Next up: step 10 (quality). Continue? [Y/n/skip/stuck]
```

`Y` (or Enter) chains; `n` halts; `skip` marks `[-]` and offers next;
`stuck` prompts for reason and marks `[!]`.

### 7.2 What `--auto` does and does not do

`--auto` **suppresses** the inter-step "Continue?" prompt.

`--auto` does **not**:
- Bypass permission gates. If `permissions.push_mr=false`, `ship`
  still halts and prompts `y/N` (the local code backend excepted: it
  pushes nothing, so `push_mr` is not asked, #1016).
- Continue past a step that exits `[!]`. STUCK halts the chain — a `STUCK`
  file with a `[!]` row in any revision block, not only the current step (#880).
- Continue past an operator question (#962). A held issue (a `Kind:
  question` STUCK) makes every `next` exit `operator-question` before it
  dispatches anything; a step whose `hold.sh` exits 0 is held, and the
  session relays the question path and never follows `CHAIN:`. An `ASK:` block
  (an interactive ask by a script-backed step) also ends the call, with exit 0:
  the session asks, records the reply, then runs the printed continue line.
- Continue past an answer the operator has not finished (#1244). In two
  cases `next` dispatches nothing further, prints no `CHAIN:`, and prints this
  block, whose finish line is `question_finish_line`'s (§5.3):

      UNFINISHED ANSWER: <path>
        Finish:   /devagent:answer <project> <issue> <NN> --finish

  1. The question STUCK is answered (§5.3: its state is `unfinished` or
     `done`). The block stands in place of the `OPERATOR QUESTION:` lines and
     no hold is run. The exit is `operator-question` with the unattended
     marker unset or set, as for any held issue: the issue is held while its
     STUCK exists.
  2. The step `next` is about to run, or a script step it has just run, has a
     blocking record `questions/<NN>-<step>.md` whose state is `unfinished`
     (§5.3; the lowest-numbered one is named). The question is not asked
     again and nothing further is run. The exit is 0 with the marker unset,
     and `operator-question` with it set, where only the operator can finish
     the answer. After a script step that exited non-zero, that step's status
     is the exit.

  A record that cannot be read stops case 2 the same way, with the same
  exits and the one line `UNREADABLE QUESTION: <path>`. A notify-only record
  (`Blocking: no`) never stops `next`, and neither does a done one. The
  session relays the path and stops; only an interactive session runs the
  `Finish:` line, which records nothing new
  (`skills/next/references/operator-questions.md`).
- Continue past a step whose script exits non-zero.
- Override `$NOTE`. `$NOTE` is preserved across the chain and passed
  to each step verbatim.
- Run past a **phase break**. A continued chain (a `CHAIN:` hop, which
  next.sh marks `--chained`, or a script step already dispatched in the
  same `next.sh` process) stops before each step named in
  `phase_breaks` (`""` disables; `--no-breaks` opts one chain out) and
  prints `PHASE BREAK` with a Resume command naming the project and the issue
  (#884). The built-in default breaks
  before `implement` and `quality`, and before `updatewbs` unless the active
  revision's mergemr row is `[x]`, or `[-]` because ship was `[-]` (no PR;
  #933). A checklist with no mergemr row (older than #899), or an abandoned
  PR (mergemr `[-]` after a real ship), keeps the break before updatewbs. A
  `phase_breaks` value in `[project.<name>]` or `[defaults]` is honoured as
  written, so `"implement quality updatewbs"` keeps that break. The
  operator runs `/clear` and the Resume command, whose first hop is not
  `--chained`, so the boundary step runs. Reason: a session re-reads its
  whole history on every call. Issue-660's single session grew 49K→845K
  tokens over 386 calls; replaying it with fresh sessions at the three
  breaks of the time (implement, quality, updatewbs) cut its main-session
  cost ~56%. The close-out, steps 21-24 (updatewbs, impact, lessonslearned,
  cleanup), now runs in the mergemr session: #670 measured it at 5.0M
  input-token equivalents for Issue-660 (13% of the issue), the cost of
  not stalling an unattended chain after the merge. `session_rehydrate`
  (#456) pairs with it.

After ship, the MR's CI status is reported, never waited for (#782):

- **The CI line.** Every `next` invocation that reaches a dispatchable
  post-ship row (ship `[x]` in the active block, the current step past it,
  an `mr_url` recorded) makes one bounded read of the code backend's
  `mr-checks` (§9.2; 20 s) and prints one line before any `PHASE BREAK`:
  `CI PASSED: <n> checks on <url> (head <sha7>)`, `CI PENDING: <p> of <n>
  checks still running on …: <names>`, `CI FAILED: <url> (head <sha7>):
  <name> [<CONCLUSION>] <link>; …` (the bracket only for a conclusion other
  than FAILURE/ERROR), `CI NONE: no checks reported on …`, `CI UNKNOWN:
  <url>: <reason>` (a failed, timed-out or unparseable read; never read as
  none or green), `CI NOT CHECKED: <backend> has no mr-checks`, or `CI not
  applicable: local code backend` (#1016: the local backend has no CI and is
  not called; it proceeds under every `ci_gate`). A merged
  or closed MR prints nothing. A STUCK or `[?]` row returns first and prints
  none, and so does a `--through` target that is already complete. Each
  change of `<result> <sha7>` also writes one `ci:` log line. The cost is one
  read (measured 0.7-2.75 s) per `next` from ship until cleanup, including
  after merge. The iteration that dispatches step 19 (mergetoall) or
  20 (mergemr) prints no `next` CI line: each reads the PR itself and prints
  its own (#782, #885). A phase break before either dispatches nothing, so
  `next` reads and prints the line there (#1086); it only reports, even under
  `block`, and under `off` it reads and prints nothing.
- **Report mode never halts.** With the default `ci_gate = "report"` the
  line changes no row, no exit status and no dispatch. `CI PENDING` and `CI
  UNKNOWN` are information for the operator, never an instruction to re-run
  anything.
- **`mergetoall` requires green.** Step 19 reads after its auto-skips and
  before its fetch and permission prompt: red marks row 19 `[!]` with the
  `CI FAILED:` line in `STUCK`; pending or unknown exits `ci-hold` (§3.8,
  #1086) with nothing marked, and so does `none` for `DEVAGENT_CI_GRACE_SECS`
  (120 s) after devagent first sees that head (`ci_seen_head`/`ci_seen_at`),
  after which it proceeds. A merged MR proceeds; a closed, unmerged one
  (#1086) marks row 19 `[!]` with `PR closed unmerged; …` in `STUCK` and
  exits 1 (a row already `[x]` stays as it is). A proceed still exits 1, nothing marked, when the local issue
  branch is not the head CI checked (the squash takes the local branch). With
  no `mr_url` there is no read and no gate.
- **Block mode.** `ci_gate = "block"` gates every other post-ship step the
  same way: red marks the step about to run `[!]` (exit 1, the STUCK path);
  pending, unknown or `none` inside the grace prints `CI gate: holding step
  <N> (<name>) until CI finishes; nothing was marked` and a Resume line, and
  exits 0 with no `CHAIN:`. `next` holds neither step 19 (mergetoall)
  nor step 20 (mergemr): each applies the CI verdict itself. Step 19's hold
  exits `ci-hold`, not 0 (the bullet above); for step 20 see §6.3 row 20 and
  `commands/mergemr.md` rules 15-17 (with `required_checks`, #1097, also rules
  20 and 21).
- **`ci_gate`** is `report`, `block` or `off` (`[project.<name>] ci_gate`,
  else `[defaults] ci_gate`); any other value stops `next` at its first
  in-window read. `off` makes no read at all and is the reviewed de-scope
  for a flaky or slow CI. `off` does not apply to step 20: merging is a
  stronger act than reporting, so mergemr always reads CI.
- **mergemr waits, never polls (#885).** `next` dispatches step 20 from its
  `[?]` row on every invocation (any other `[?]` row keeps the park hint).
  While the PR is open the row stays `[?]` and `next` prints `WAITING at step
  20 (mergemr): the PR is not merged yet; state is on disk. Re-check later:
  /devagent:next <project> <issue>` and exits 0 with no `CHAIN:`; re-running `next`
  later re-reads the PR. mergetoall (19) holds on pending CI before mergemr
  runs, so an `--auto` chain reaches mergemr only with mergetoall `[-]` or
  CI green. Knobs: `DEVAGENT_MERGEMR_READ_SECS` (20 s, each PR or dependency
  read, `depends.sh check`'s and ship's included, and rule 14's behind read, #1077) and `DEVAGENT_MERGEMR_MERGE_SECS` (30 s, the merge call);
  `DEVAGENT_MERGEMR_FETCH_SECS` (20 s) bounds rule 14's base fetch (#1125);
  `DEVAGENT_REBASELINE_FETCH_SECS` (20 s) bounds `rebaseline.sh`'s base fetch
  and `preship-verified-head.sh forward`'s.

### 7.3 External chaining

The VSCode extension at work launches one Claude Code session per
`/devagent:next` invocation and provides a UI break between sessions
for priority shifts. The plugin treats that extension as a downstream
consumer, not a dependency. The plugin's contract is the same whether
chaining happens via `--auto`, via external session orchestration, or
via the operator typing `/devagent:next` between steps.

A worker reads `ci_gate = "block"` (§7.2) from the checklist, not from
the text: a `[!]` row plus a `STUCK` file whose reason starts `CI FAILED:`
means red, and a human is needed; at step 19 so does a reason that starts
`PR closed unmerged` (#1086), under any `ci_gate` but `off`. An unchanged row
with no `STUCK` file means held; retry on the worker's own schedule. The hold has two shapes:
at step 19 it is `mergetoall`'s `ci-hold` exit (§3.8) with row 19 still
`[ ]`, which ends the chain and which `next` passes on; at steps 21-24 it is
an exit-0 `CI gate: holding step …` line. The `CI …:` prefix says the same.
Step 20 waiting for a merge is a `[?]` mergemr row with no `STUCK` file
and next's `WAITING` line: retry on the worker's own schedule; a `[!]`
mergemr row with `STUCK` reason `mergemr rule <N>: …` needs a human.

#### The launcher contract (#961)

An external launcher (an auto-launcher such as blazeAhead) may start sessions
with no person at the keyboard and decide what runs next when one stops. It
reads two things devagent owns: the notifications file, and the unattended
marker. Both are contracts with code outside devagent, so each has one owner.
The hold (#962) writes `hold` lines and the answer (#964) `answered` lines.
`watchdog.sh fire` (#972, the watchdog's kill record) writes `stuck` lines.
A notice, a notify-only question and a capture question (#965, §7.6) write
`notify` lines, and so does the leak gate (#966, §9.1), for its audit lines.

**The notifications file.** `$(devagent_home)/state/notifications.jsonl`
(`devagent_home` respects `DA_HOME`; the file does not follow reap's
`DEVAGENT_STATE_DIR` override). devagent sends nothing off the machine. A home
shared between WSL and Windows is not supported. One JSON object per line:

- `v`: the format version, the integer `1`;
- `ts`: the write time, ISO 8601 with a numeric zone offset;
- `event`: one of `hold`, `notify`, `answered`, `stuck`;
- `project`: a configured project's name;
- exactly one of `issue` (the issue's directory name in the project's devdoc,
  such as `Issue-12` or `Issue-Fork-12`) and `capture` (a capture slug); the
  other key is absent;
- `step`: a step name as the writer gives it (a checklist step, or a capture
  stage such as `crrf`), or null;
- `question`: an absolute path in the platform's native form (`C:/...` with
  forward slashes on Windows), or null;
- `detail`: one non-empty line, in a fixed form each writer defines.

Two rendered lines:

```
{"v":1,"ts":"2026-11-16T23:15:51-05:00","event":"hold","project":"toy","issue":"Issue-7","step":"improve","question":"/abs/STUCK","detail":"operator question 03 at improve; parked"}
{"v":1,"ts":"2026-11-16T23:15:52-05:00","event":"notify","project":"toy","capture":"2026-11-09-some-capture","step":null,"question":null,"detail":"notice"}
```

The file is shared by every devagent session on the machine, so a launcher
acts only on lines for issues it runs itself (an issue it pinned a session to);
for any other issue it only tells the operator.

| Event | Meaning | `question` | Written by | Launcher action |
|---|---|---|---|---|
| `hold` | an issue is held on a question; `detail` says whether it was parked | the STUCK path | the hold (#962) | stop running the issue; tell the operator |
| `notify` | the operator is told something; nothing was parked | a question record or capture STUCK path, or null for a notice or an audit line | notices, notify-only questions and capture questions (#965); the leak gate (#966), whose audit lines are written in interactive sessions too | tell the operator. A notice whose `detail` is `waiting on #<N>` (#938) means the issue may be resumed once it has no open dependency |
| `answered` | the operator answered | the answered record's path | the answer (#964) | when `detail` ends in `; resume`, resume the issue and, if the resume succeeds, run it; when it ends in `; no resume` or in anything else, only tell the operator |
| `stuck` | a launcher's watchdog killed a session and `fire` recorded it: `detail` starts `STUCK <path>` (the killed step is `[!]`, `step` names it) or `no STUCK: <why>` (`step` is null unless a row was named) | null | `watchdog.sh fire` (#972) | stop running the issue and tell the operator; never run `/devagent:unstuck`; resume only on the operator's action; never merge `stuck` lines (each is one `fire` call; a re-run's detail holds `re-run: STUCK kept`) |

**The `hold` line (#962).** `scripts/hold.sh` appends it with `step` and
`question` (the question STUCK) set, and `detail` in one of three forms:
`operator question <NN> at <step>; parked` (this hold parked the issue),
`…; already parked` (the issue was parked before the hold), or
`…; park refused (exit <code>)` (STUCK and `[?]` are written, but the issue is
not parked and may still be the shared active issue). So a `hold` line can
describe an issue that is not parked. The hold proves its line by a checklist
log entry, `<step>: hold line written for question <NN>`; a hold that could not
append (hold.sh exits 1, or park's code when the park was refused too) logs nothing, and the next `hold.sh … --no-ask` for
the step, or a pinned `/devagent:next`, writes it. A crash between the append
and its log entry can give a second line for the same question, which is its
own event like any other.

**The `notify` line (#965).** `scripts/hold.sh` writes the `notify` line in
four forms, and the answer to a capture's question writes the `answered` line
in a fifth. Each is given here as the fields its writer hands to the appender;
a key that is left out is null (`step`, `question`) or absent (`issue`,
`capture`):

    notify-only question  event=notify project=<project> issue=<issue> step=<step> question=<record path> detail=notify-only question <NN> at <step>
    notice                event=notify project=<project> issue=<issue> detail=<reason>
    capture question      event=notify project=<project> capture=<slug> step=<name> question=<capture dir>/STUCK detail=capture question <NN> at <name>
    capture notice        event=notify project=<project> capture=<slug> detail=<reason>
    capture answer        event=answered project=<project> capture=<slug> step=<name> question=<record path> detail=capture question <NN> at <name>; answered <option-id>|(text); no resume

The four `notify` forms are written the unattended way: the marker is set, or
`--no-ask` is given. An interactive ask writes none; the one interactive call
that sends a line is a re-run over a capture's own STUCK. The paragraphs below
say when each line is appended and what a failed append leaves.

**The notice's `notify` line (#965).** The notice form of `scripts/hold.sh`
(`--notify-only --reason <text>`, §7.6) appends it from an unattended session,
or with `--no-ask`, with `step` and `question` null and `detail` the reason:
one non-blank line of at most 120 bytes, in a form its caller defines (such as
`waiting on #<N>`). Nothing else is written, so no log entry proves the line,
and a call made twice is two lines. A capture notice (`--capture <slug>
--reason <text>`) is the same line with `capture` in place of `issue`.

**The notify-only question's `notify` line (#965).** The notify-only question
form of `scripts/hold.sh` (`--notify-only --step <name>`, §7.6) appends it
from an unattended session, or with `--no-ask`, once its record is written,
with `step` the question's step, `question` the record's path
(`questions/<NN>-<step>.md` in the issue directory) and `detail` in one form:

    notify-only question <NN> at <step>

Nothing was parked, and no log entry proves the line. When the append fails
the record stays and hold.sh exits 1; the same call with `--no-ask` and no
question file then sends the line for the step's open record, and every such
call is one more line.

**The capture question's `notify` line (#965).** The capture question form of
`scripts/hold.sh` (`--capture <slug> --step <name>`, §7.6) appends it from an
unattended session, or with `--no-ask`, once the capture's STUCK is written,
with `capture` the slug, no `issue`, `step` the question's step name (without
the run), `question` the STUCK's path (`<devdoc>/Captures/<slug>/STUCK`) and
`detail` in one form:

    capture question <NN> at <name>

Nothing was parked, and no log entry proves the line. When the append fails
the STUCK stays and hold.sh exits 1; the same call again, in either mode,
sends the line and leaves the STUCK's bytes as they are, and every such call
is one more line.

**The `answered` line (#964).** `scripts/answer.sh` appends it once `Done:`
is written, with `step` the question's step, `question` the history record's
path (or the in-session record's), and `detail` in one form:
`operator question <NN> at <step>; answered <option-id>|(text); resume|no resume`.
`(text)` stands for a text-only answer, whose text never goes on the line. The
suffix is the answer's log entry's (§5.3): `; resume` only when the answer
returned the held row to `[P]`; an in-session record always ends
`; no resume`. A re-run after the line and before `Notified:` sends it again.

The answer to a capture question (#965, §7.6) appends the same line with
`capture` the slug and no `issue`, `step` the question's step name (without
the run), `question` the record's path under the capture's `questions/`, and
`detail` in one form:

    capture question <NN> at <name>; answered <option-id>|(text); no resume

It always ends `; no resume`: a capture is never parked.

Only `answered` lines are merged: the answer delivers each at least once, and a
launcher treats two `answered` lines with the same project, the same issue or
capture, and the same `question` path as one answer; that path names one
numbered record, so two different answers never share it. Every other line is
its own event, even when it repeats another line's fields.

A line never carries question text or the model's prose; `detail` is a fixed
form each writer defines. Paths can contain the local user name; a launcher
that relays lines off the machine does so outside the leak gate and answers for
what it relays.

A reader ignores fields and events it does not know. It consumes only through
the last `\n`, so it never reads a line a writer has not finished, and it skips
a complete line that does not parse (a torn line left by a crashed writer).
`v` changes only for a change that breaks a reader at the old version.

devagent never rewrites, truncates or rotates the file, so a launcher can keep
a byte-offset cursor. It records the file's identity (device and inode, or the
Windows file index) with the cursor; when the identity changes, it finishes the
old file if it still has it, then reads the new one from 0. On Windows it opens
the file with read, write and delete sharing, so it never blocks a writer or a
rotation. A launcher that rotates the file runs `notify.sh --rotate
<new-name>`, which renames it under the appender's lock to a bare name in the
same directory, so a launcher in another language need not take the lock. The
name holds no `/`, `\` or `:`, is not `.` or `..`, and does not end in `.toml`
or `.lock` (`rotate-name`: devagent reads every `*.toml` in `state/` as project
state, `_state_list_projects` in `scripts/lib/state.sh`, and a `.lock` is a
sidecar); it does not start with `-` (`usage`), and does not already exist
(`rotate-exists`).

**One appender.** `scripts/lib/notify.sh` is the only way any devagent script
writes the file:

```
notify.sh --check <key>=<value>...        exit 0 | 2 | 4
notify.sh --rotate <new-name>             exit 0 | 2 | 3 | 4 | 5
sourced:  notify_append <key>=<value>...  notify_check <key>=<value>...
```

A writer passes `step` or `question` as null by leaving the key out; present
but empty is refused. `notify.sh` refuses a value holding a newline or CR before
anything else runs, converts `question` with `cygpath -m` on Git Bash, refuses
a `capture` that `devagent_validate_slug` refuses (in bash, so this check comes
before the helper's ordered list), and hands the fields to
`scripts/lib/_notify.py` on stdin, one `<key>=<value>` per line in UTF-8, never
as arguments or environment values, which Git Bash rewrites. The helper
refuses, in this order: a CR, input that is not UTF-8, a line without `=`, an
unknown field, a duplicate key, an unknown `event`, a `project` that is not a
configured project, both or neither of `issue` and `capture`, an `issue`
outside `[A-Za-z0-9][A-Za-z0-9._-]{0,63}`, a `capture` that is empty, starts
with `-`, or holds a space or a control character, a `step` outside `[A-Za-z][A-Za-z0-9_-]{0,63}`, a
relative `question`, and an empty `detail`. An input with one fault gets one
id. `notify_check` and `notify.sh --check` run the same checks and write
nothing; a writer that appends last runs one first, so a line refused for its
fields never follows work already done. Only `event`, `issue` and `step` are
limited to a safe alphabet; a launcher that builds a command from `project`,
`capture`, `question` or `detail` quotes them.

The line is built with `json.dumps` (`ensure_ascii=False`). When the encoded
line with its `\n` would be longer than 4,096 bytes, `detail` keeps its longest
prefix that fits with `…` appended; a line still too long with `detail` equal to
`…` is refused. The cut takes the end of `detail`, so a writer keeps any token a
launcher keys on (such as `; resume`) inside the budget, and a launcher treats a
`detail` ending in `…` as shortened. The helper creates `state/` (0700) when it is missing and the
file with mode 0600, and writes under an exclusive lock on
`notifications.jsonl.lock` (`fcntl.flock` on POSIX, a one-byte
`msvcrt.locking` on Windows), polled for at most 10 seconds; on Windows an open
refused for sharing is retried within the same 10 seconds. Under the lock it
writes a `\n` first when the file does not end in one, then the line, opened
with `O_APPEND` and `O_BINARY` so Windows writes no CR.

Diagnostics go to stderr and stdout stays empty; no message repeats a field
value. Callers key on the exit status and the id, never the prose:

| Exit | Stderr | Ids |
|---|---|---|
| 2 | `notify: refused (<id>): <rule>` | `usage`, `newline`, `encoding`, `framing`, `unknown-field`, `duplicate`, `event`, `project`, `issue-capture`, `issue`, `capture`, `step`, `question`, `detail`, `too-long`, `rotate-name`, `rotate-exists` |
| 3 | `notify: lock-timeout: waited 10 s for notifications.jsonl.lock; nothing written` | |
| 4 | `notify: io: <what>` | an unreadable config, a state directory or file that cannot be written, a failed rename, no `python3`, an unreadable helper |
| 5 | `notify: nothing-to-rotate` | `--rotate` found no file |

No failure adds a complete line: a refusal, a lock timeout and a missing file
write nothing to it, and an I/O fault part-way through a write leaves at most a
torn fragment, which the next append mends. Sourcing `notify.sh` when
`devagent_validate_slug` is unavailable prints the `io` line and returns 1
without defining `notify_append`; a writer maps that to 4. What a writer does
after a failure is that writer's rule.

**The unattended marker.** A launcher that starts a session without a person
at the keyboard sets `DEVAGENT_UNATTENDED` in that session's environment, and
only there. `/devagent:launch` is not such a launcher yet: it removes the
marker, and its sessions run unmarked until #961 decides how a launched
session holds its questions. An interactive session never sets it, even one the operator started
by hand with `--auto`. Any non-empty value means unattended; devagent does not
read the value, and never sets the variable itself. Every reader asks
`devagent_unattended` (`scripts/lib/paths.sh`), never its own test of the
variable. The hold helper (#962) reads it: it asks in the session when the
marker is unset and holds the issue when it is set, and `/devagent:next` holds
an open record for the current step instead of printing `ASK:` when it is set.
With it set, `/devagent:next` also exits `operator-question` on the current
step's unfinished or unreadable blocking record (#1244); that exit holds
nothing (no STUCK, no park, no `hold` line), and the launcher reads the stop's
first line on stdout instead of looking for a STUCK or a `hold` line (§7.2).
The answer command (#964) refuses to run in a marked session, with or
without `--in-session`; a grant (#965, §7.6) is written only by the answer
command, so never in a marked session. The other readers: the watchdog
watches only marked sessions (#932), and the leak gate's re-record command
(#966, §9.1) refuses to run in one, and `checklist-stuck.sh --unattended-only`
(#1339, §5.3) writes a STUCK only in one. Whether a line is written does not depend on the marker unless a
writer says so: the hold writes a `hold` line in an unattended session, and in
an interactive one only when it falls back to holding (`--no-ask`, or an ask
that could not be shown or got no answer); notify-only questions, capture
questions and notices follow the same rule; the leak gate's audit lines and
every `answered` and `stuck` line are written in both. The marker is not a
trust boundary: any process in the session can unset it. It stops accidents,
not a deliberate bypass. Sessions are identified
by Claude Code's `CLAUDE_CODE_SESSION_ID`. Its one reader is `heartbeat_dir` in
`scripts/lib/heartbeat.sh` (#932), which takes the id only when it is a UUID
(`^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$`) and lower-cases it
before it builds a path; no other script tests the variable
(`tests/heartbeat.bats`: `absent and malformed ids write and print nothing`,
`an upper-case id writes under the lower-case directory`). devagent's test
suite unsets the marker in its shared guard
(`tests/lib/hermetic-env.bash`) and in `SUITE_CHILD_UNSET`, so an unattended
session that runs the suite runs its attended paths; the guard also unsets
`CLAUDE_CODE_SESSION_ID` and `DEVAGENT_WATCHDOG_TRANSCRIPT`
(`tests/hermetic-env.bats`).

**The script-entry mark (#932).** In a marked session whose
`CLAUDE_CODE_SESSION_ID` is a UUID, every devagent script that sources
`scripts/lib/paths.sh` moves the mtime of the empty file
`$(devagent_home)/state/watchdog/<session id>/script` as it starts, before any
check of its own. This is the one exemption to "a refusal writes nothing": a
trust refusal (exit 9) or a quarantine refusal (exit 11) in a marked session
may leave that file and nothing else. It is a progress mark for the watchdog,
not issue state, and it is never written in an unmarked session
(`tests/trust-entry.bats` and `tests/quarantine-entry.bats`: `… the same
refusals in an unattended session leave state/watchdog/<id>/script and nothing
else (#932)`; `tests/heartbeat.bats`: `a devagent script call moves script in
an unattended session`, `the same call with no marker creates no
state/watchdog directory`).

The mark is the last statement of `paths.sh`. It runs when the marker is set,
`_DEVAGENT_NO_ENTRY_BEAT` is empty and `heartbeat.sh` is readable beside
`paths.sh` (a `-r` test, because sourcing a missing file ends a POSIX-mode
shell); `set -u`, when on, is switched off around the call and restored after
it. It sets no shell option and prints nothing on stdout (`sourcing paths.sh
with the marker set leaves set +o and shopt -p unchanged`, `sourcing paths.sh
twice, and from a function, writes one file and prints nothing`). It leaves the
sourcing script running under `bash -euo pipefail` in the seven cases
`tests/heartbeat.bats` names `broken tail: …`, and in no others by promise:
`heartbeat.sh` missing, with and without `POSIXLY_CORRECT=1`; `heartbeat.sh`
with a syntax error; a `heartbeat_touch` that reads an unbound variable; an
unwritable state root (one warning on stderr); an absent session id; and
`paths.sh` sourced by bare name. That last case writes nothing at all: a
script that runs `source paths.sh` and lets `PATH` find it gives the statement
no directory to find `heartbeat.sh` in, so it refreshes nothing. No devagent
script sources it that way.

Two scripts opt out by setting `_DEVAGENT_NO_ENTRY_BEAT` before they source
`paths.sh`, unexported: `scripts/watchdog.sh` (a launcher's poll is not the
session's progress) and `libexec/long-run.sh` (its start is not progress; the
command's output is), so a devagent script run as the wrapped command still
counts its own entry (`tests/watchdog-check.bats`: `check and heartbeat do not
move script, and check writes nothing`; `tests/long-run.bats`: `long-run.sh
does not move script`). Eight top-level scripts never reach `paths.sh` and so
never move the file: `archive-transcripts.sh`, `build-docs-site.sh`,
`cost-report.sh`, `install-git-hooks.sh`, `lessons-lint.sh`,
`lessons-lint-corpus.sh`, `plan-estimate.sh` and `wbs.sh`. Their return still grows the session's
transcript, which is a progress source of its own.

#### The no-progress watchdog (#932)

A launcher can ask whether one unattended session made progress within a
limit, and act on the answer itself. devagent's half is detection only:
`scripts/watchdog.sh check` answers, `scripts/watchdog.sh heartbeat` and the
long-run wrapper `libexec/long-run.sh` record progress, and nothing here kills
a process, writes to devDoc or appends to the notifications file (the kill
record and the `stuck` line are `watchdog.sh fire`'s: "The kill record (#972)"
below). Every writer is a silent no-op
unless the marker is set and `CLAUDE_CODE_SESSION_ID` is a UUID, so an attended
session gets no state directory (`tests/heartbeat.bats`: `no marker writes no
state/watchdog/<id>/ directory`, `absent and malformed ids write and print
nothing`). The facts about Claude Code below were measured on 2.1.329,
2026-11-20, and each is marked "(measured)"; they are not promises Claude Code
makes.

**What counts as progress.** Progress is a file's mtime. `check` reads seven
sources for the one session it is asked about:

| Source | File | Moved by |
|---|---|---|
| `transcript` | `<projects>/<slug>/<id>.jsonl` | Claude Code, one append per record (measured) |
| `subagent-transcript` | the newest file under `<projects>/<slug>/<id>/` | a subagent's transcript in `<id>/subagents/`, which grows while the parent's file stands still (measured) |
| `wrap` | `state/watchdog/<id>/wrap.<run>` | the output of one command run under `libexec/long-run.sh` |
| `beat` | `state/watchdog/<id>/beat` | `watchdog.sh heartbeat` |
| `dispatch` | `state/watchdog/<id>/dispatch` | `next.sh`, when it dispatches a step |
| `script` | `state/watchdog/<id>/script` | any devagent script that sources `paths.sh` (the script-entry mark above); `born-red.sh` also moves it once per classified row |
| `since` | none: the `--since` time | the launcher |

The session is the one the transcript's file name carries; `check` does not
read `CLAUDE_CODE_SESSION_ID`, and it reads `state/watchdog/<id>/` for that id
only, so another session's files never count (`tests/watchdog-check.bats`:
`another session's directory does not keep this one ok`). The pins, one per
source: `transcript growth alone is ok at T+limit-1 and stalled at T+limit+5`;
`a newer file under <id>/subagents keeps a silent parent ok`; `a real heartbeat
alone is ok at T+limit-1 and stalled at T+limit+5`; `a planted script, dispatch
and wrap file each count, and only for their own time`; `a real where.sh call
is a progress source for check`; `no transcript, old --since: stalled`
(`tests/watchdog-check.bats`); `a wrap file the real wrapper left is a progress
source for check` (`tests/long-run.bats`); `dispatch records v1, project,
issue, step number and name` (`tests/watchdog-dispatch.bats`); `born-red moves
script once per row (#932)` (`tests/born-red.bats`).

**`check`.**

```
watchdog.sh check <project> <issue> [--transcript <path>] [--since <ISO time>] [--now <epoch>]
```

| Exit | Stdout | Stderr | Meaning |
|---|---|---|---|
| 0 | `ok` | | some source moved within its allowance |
| 3 | `stalled no-progress limit=<L>s age=<A>s last=<source> at=<YYYY-MM-DDTHH:MM:SSZ>[ silent-window=expired]` | | no source did; the line names the newest one |
| 2 | | `watchdog: usage: <message>` | the call is wrong |
| 1 | | `watchdog: error: <message>` | cannot determine: never `ok`, never `stalled` |

Stdout carries exactly one line on exits 0 and 3 and nothing otherwise, and
every stderr line starts `watchdog: ` (`stdout is empty and every stderr line
starts "watchdog: " on exits 1 and 2`). A launcher keys on the exit code and,
for exit 3, on the `key=value` fields, never on the prose after `watchdog:`.
`check` is stateless and writes nothing (`check and heartbeat do not move
script, and check writes nothing`), so any number of launchers may ask at any
rate. All test names in this subsection are in `tests/watchdog-check.bats`
unless another file is named.

- `<project>` and `<issue>` match `^[A-Za-z0-9_-]+$`; `<issue>` is the issue's
  directory name, such as `Issue-12`. Anything else, wrong arity, an unknown
  option or an empty option value exits 2 (`wrong arity, a bad project or issue
  name and a bad --now each exit 2`; `a name that is not <uuid>.jsonl, an
  unknown flag and an empty --transcript value each exit 2`).
- The transcript path comes from `--transcript`, else from
  `DEVAGENT_WATCHDOG_TRANSCRIPT`; the flag wins, and with neither the call
  exits 2 (`the env variable supplies the transcript and the flag wins`). The
  file name must be `<session id>.jsonl`, the id a UUID in either case
  (`an upper-case uuid reads the lower-case directory`). Where `cygpath`
  exists the path goes through `cygpath -u`, so a Windows launcher may pass
  `C:\…\<id>.jsonl` (`a C:\…\<uuid>.jsonl path is judged`; `a path with a space
  is judged`). The variable is for a launcher that cannot quote such a path on
  a command line and runs one session per environment. **A launcher that runs
  several sessions passes `--transcript` on every call**: a variable inherited
  by the wrong poll would judge the wrong session, and the flag cannot be
  inherited.
- `--since` is the time the launcher started the session, or resumed it:
  `YYYY-MM-DDTHH:MM:SS`, an optional fraction, and a zone, `Z` or `±HH:MM`. No
  zone, or a time that is not a real instant, exits 2 (`--since without a zone
  exits 2`). It is a progress source like the others, allowed the limit. It
  covers the seconds before the transcript exists (`a fresh --since is ok`),
  and a launcher that resumes an old session passes the resume time for the
  same reason: until the resumed session writes, every other source is as old
  as the session's last stop.
- `--now` (`^[0-9]{1,12}$`, epoch seconds) replaces the clock. The tests and
  the fixture launcher use it; a real launcher leaves it out.
- Exit 1, cannot determine, in these cases: the project is not in the config
  (`an unknown project exits 1`); the config cannot be parsed (`an unparseable
  config exits 1`); `watchdog_no_progress_secs` or `watchdog_silent_max_secs`
  is malformed or a table (`a malformed or table-typed limit exits 1, never a
  default`); there is no transcript at the path and no `--since`
  (`no transcript, no --since: exit 1`); the transcript exists but cannot be
  stat'ed; every source's time is more than 60 s ahead of now (`every candidate
  in the future exits 1`); or the session's `dispatch` file holds a `v1` record
  for another project or issue than the one asked about, in which case the
  message names both (`a dispatch record for another issue exits 1`). An empty
  `dispatch` file and a record of another version are not a mismatch. **Exit 1
  is the launcher's case to own**: it means the question could not be answered,
  and a launcher that treats it as `ok` hides a stall, while one that treats it
  as `stalled` kills a healthy session over a config typo.
- Each source is allowed the project's `watchdog_no_progress_secs`
  (`a project limit overrides [defaults] for that project's check`). A source
  more than 60 s ahead of now is dropped, not trusted (`a future-dated file is
  ignored`). The answer is `ok` when any remaining source's age is within its
  allowance; otherwise `stalled`, naming the newest source, and on equal times
  the one earlier in this order: `transcript`, `subagent-transcript`, `wrap`,
  `beat`, `dispatch`, `script`, `since` (`on equal times the earlier source in
  the list is named`; `the stalled line names the limit, the source and its
  time`).
- A launcher that polls every `P` seconds sees exit 3 no later than the limit
  plus `P` after the last progress (`the fixture launcher sees exit 3 no later
  than the limit plus one poll`; the model launcher is
  `tests/fixtures/watchdog/launcher.sh`).

**The launcher's recipe.** The launcher chooses the session id, so it knows
the transcript's name before the session starts:

```sh
id="$(python3 -c 'import uuid; print(uuid.uuid4())')"
since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
DEVAGENT_UNATTENDED=1 claude -p "/devagent:next <project> --auto" --session-id "$id" &
# add DEVAGENT_WATCHDOG_WRAP=1 only once the launcher grants the wrapper's rule
# (see "The permission rule a launcher needs" below)

# each poll:
transcript="$(ls ~/.claude/projects/*/"$id".jsonl 2>/dev/null)"
bash "<plugin_root>/scripts/watchdog.sh" check <project> <issue> \
  --transcript "${transcript:-$HOME/.claude/projects/pending/$id.jsonl}" --since "$since"
```

Measured: a session started with `--session-id <uuid>` exports that id to its
Bash commands as `CLAUDE_CODE_SESSION_ID`, a dispatched subagent's commands see
the parent's id, and the transcript is
`~/.claude/projects/<slug>/<uuid>.jsonl`, with subagent transcripts in
`~/.claude/projects/<slug>/<uuid>/subagents/agent-<n>.jsonl`. `<slug>` is the
launch directory with every non-alphanumeric character replaced by `-`; the
glob avoids depending on that rule. The transcript does not exist for the first
8-10 s of a session, which is the window `--since` covers: until the glob
matches, the launcher passes any path whose file name is `<uuid>.jsonl`
(`no transcript, old --since: stalled`). **Transcript persistence must stay
on**: under `claude --no-session-persistence`, or any setting that stops
Claude Code writing the transcript, `check` has only devagent's own files and `--since`, and a session that is
thinking or running a subagent reads `stalled`. On Windows the launcher may set
`DEVAGENT_WATCHDOG_TRANSCRIPT` to the `C:\…` path instead of quoting it, under
the one-session rule above.

**State.** Everything devagent writes for the watchdog is under
`$(devagent_home)/state/watchdog/` (`DA_HOME` moves it:
`tests/heartbeat.bats`, `DA_HOME moves the state under $DA_HOME/state/watchdog`;
nothing goes to devDoc: `tests/long-run.bats`, `the log is under
$DA_HOME/state/watchdog/logs, nothing under the devDoc fixture`). `<id>` is
the session id, lower-cased; `<run>` is `<start epoch>-<wrapper pid>`:

```
state/watchdog/
├── <id>/script               empty; mtime = the last devagent script entry
├── <id>/dispatch             one line: v1 <project> <issue> <step number> <step name>
├── <id>/beat                 empty; mtime = the last `watchdog.sh heartbeat`
├── <id>/beat.window          one line, <seconds>; only while a --silent gap is open
├── <id>/wrap.<run>           empty; mtime = that wrapped run's last output
├── <id>/wrap.<run>.window    one line, <seconds>; only while a --silent run lives
├── <id>/run.<run>            the registry entry of a contained run (#973), or on Git Bash of a registered one (#974); while it, or anything it left, may live
├── <id>/proc.<run>           Git Bash: `<pid> <creation time>` of the command's own Windows process
├── <id>/wsl.<run>            Git Bash: the first process a scan found in WSL and the distros it failed in; for people, never a kill target
├── <id>/guard.<run>          Git Bash: `<pid> <creation time>` of the run's guard, while it lives
├── <id>/exec.<run>           Git Bash: how the wrapper finds the command's process; removed with the entry
├── <id>/pid.<run>            Git Bash: the same, handed to the guard; removed with the entry
├── <id>/left.<run>           what a run's clean-up ended; the wrapper logs it and removes it (after a killed wrapper it stays until the directory is pruned)
└── logs/
    ├── <id>.<run>.log        a --merge run: both streams, in the command's order
    ├── <id>.<run>.out.log    a two-stream run: stdout …
    ├── <id>.<run>.err.log    … and stderr
    ├── no-session.<run>.log, .out.log, .err.log
    │                         the same, for an attended run or one with no valid id
    └── <log>.1               that log's previous <cap> bytes
```

For example, after one dispatch, one `--merge` run and one heartbeat in session
`0f8fad5b-d9cb-469f-a165-70867728950e`:

```
state/watchdog/0f8fad5b-d9cb-469f-a165-70867728950e/beat
state/watchdog/0f8fad5b-d9cb-469f-a165-70867728950e/dispatch
state/watchdog/0f8fad5b-d9cb-469f-a165-70867728950e/script
state/watchdog/0f8fad5b-d9cb-469f-a165-70867728950e/wrap.1795211063-621392
state/watchdog/logs/0f8fad5b-d9cb-469f-a165-70867728950e.1795211063-621392.log
```

The empty case is no `<id>/` directory at all: an attended session, a session
that has not yet run a devagent script, or one whose id is not a UUID. `check`
then judges by the transcript, its subagent directory and `--since` alone (`a
session with no state directory is stalled after the limit`). Every file is
one writer's: a refresh is a builtin redirect into the session's own directory,
with no lock and no read, so forty concurrent writers all land and none can
erase another's record (`tests/heartbeat.bats`: `forty concurrent touches of
distinct names all land`, `a touch leaves dispatch and a .window alone`). A
write that fails prints one `heartbeat: warning: cannot write <path>` line on
stderr and the script carries on (`an unwritable state root warns once and
returns 0`). The `dispatch` line's first word is its version; a reader ignores
a record whose version it does not know, and an empty file (a writer between
its truncate and its line) means "ask again".

Retention: at each start the wrapper removes, best-effort and silently, log
files older than 14 days and session directories in which nothing is newer than
14 days, never the directory of the session it runs in (`tests/long-run.bats`:
`logs and session directories older than 14 days are pruned at start`). A
directory that holds registry entries stays while anything of them is alive
(`tests/long-run-contain.bats`: `prune: a 15-day-old session directory is kept
while its entry's run lives and goes once nothing of it is left`). A
machine on which no wrapped command runs prunes nothing. To clean up by hand,
with no unattended session running, remove the directory; every writer
re-creates what it needs:

```sh
rm -rf ~/.claude/devagent/state/watchdog
```

**The session's explicit mark.**

```
watchdog.sh heartbeat [--silent <window>]
```

prints `ok` and exits 0. In a marked session it moves `beat`; without the
marker or a valid id it writes nothing and still exits 0 (`heartbeat with no
marker exits 0 and writes nothing`). `--silent <window>` declares one gap of up
to that long, ended by the next `heartbeat` (`a plain heartbeat ends the
window`). It is for a stretch of work that is neither a devagent script nor a
command the wrapper can run.

**The long-run wrapper.** A running tool call appends nothing to the
transcript, and a background command's output reaches it only with the
notification at its end (measured). So a long command reads as silence unless
it runs under the wrapper:

```
long-run.sh [--silent <window>] [--merge] [--project <name>] [--issue <name>] [--every <secs>] [--log-cap <bytes>] [--] <command> [<arg>...]
```

The command's bytes reach the caller unchanged and as they are written, its
stdin is its own, and the exit code is the command's (`tests/long-run.bats`:
`--merge output is byte-identical to the command run directly with 2>&1`,
`separate streams are each byte-identical`, `binary bytes without a final
newline pass unchanged`, `stdin reaches the command`, `exit codes 0, 3 and 127
pass through`). A byte pump in the data path (`scripts/lib/_longrun_pump.py`)
moves `wrap.<run>` for the bytes it carries, at most once per `--every` seconds
(default 5; 0 = every chunk), and never to an earlier time (`a running wrapped
command keeps check ok beside a two-hour-old transcript`, `chunks.sh reports
refreshes=3 under --every 0 and refreshes=2 under --every 3600`, `the pump
never moves a heartbeat file earlier: two hours ahead stays`). The wrapper's own
start is not progress and it does not move `script`; only the command's output
counts (`the wrapper's own lines and another run's output do not move this
run's file`, `long-run.sh does not move script`). The rest of this paragraph's
test names are in `tests/long-run.bats` too.

- Options end at `--` or at the first word that does not start with `--`
  (`the command runs without --`). Leading `NAME=value` words are the command's
  environment (`NAME=value words reach the command`). The command is a program
  found on `PATH`; a pipeline, a `cd … &&` chain, a loop, a shell function or a
  builtin goes in as `bash -c '<the whole line>'`. It must finish: the wrapper
  returns when the command and everything that still holds its output have
  ended, so a server, a watcher or `tail -f` is not wrapped.
- `--merge` is for a caller that reads both streams as one (it would have
  written `2>&1`): the command's stderr joins its stdout in one pipe, so their
  order stays the command's. Without it each stream has its own pump.
- A usage error exits 2 with `long-run: usage: <message>` before the command
  starts (`an unknown flag exits 2`, `no command exits 2`, `--every and
  --log-cap out of range exit 2`). After that the wrapper never fails a run: a
  limit it cannot read is the shipped constant and one warning, and without a
  `python3` that runs the pump the command runs unwrapped after one warning,
  its output neither logged nor counted (`python3 absent from PATH: output and
  exit code unchanged, one warning`, `a python3 that cannot run: the command
  runs unwrapped, one warning`). Every line the wrapper prints itself goes to
  stderr and starts `long-run: `.
- Logs. One writer per file, because Windows emulates `O_APPEND` as a seek and
  a write and two appenders to one file overwrite each other (2 of 100
  two-stream runs lost log lines on Git Bash before the split, measured
  2026-11-20). So a `--merge` run writes `<id>.<run>.log`, a
  two-stream run writes `.out.log` and `.err.log`, and two runs of one session
  never share a file (`concurrent runs of one session write separate logs`).
  Each log reads alone: first line `start`, then that stream's bytes with a
  `quiet` line where a gap ended, the pump's `closed` line, last line `end`
  (`each run's log starts with its start line and ends with its end line`):

  ```
  [long-run] start <ISO-UTC> run=<run> cmd=<command basename>
  [long-run] quiet <gap>s > <threshold>s ended <ISO-UTC> run=<run>
  [long-run] closed <stdout|stderr|merged> <ISO-UTC> run=<run> longest-gap=<gap>s refreshes=<n>
  [long-run] end <ISO-UTC> run=<run> rc=<rc>
  ```

  A contained run's log can also hold `[long-run] note <ISO-UTC> run=<run>
  <text>` lines, before the output or after `closed` ("Containment" below).

  No log passes `--log-cap` bytes (default 5242880; at least 1000000). The
  pump keeps 256 bytes of the cap for the wrapper's `end` line; at that point
  the log is renamed to `<log>.1`, and if the rename fails (a reader holds the
  file open on Windows) it is emptied in place instead (`the log and .log.1
  each stay within the cap`, `a failed rotation keeps the log within the cap`,
  `the pump leaves room under the cap for the wrapper's end line`).
  A log holds the command's complete output, including output the caller
  discards (a leg sent to `/dev/null` is still logged), so the log directory is
  created `0700` and each log `0600` (`logs are private to the user`, checked
  where file modes are real).
- The `quiet` line. `<threshold>` is the project's `watchdog_telemetry_secs`,
  or the declared window when that is larger; the project is `--project`, else
  `DEVAGENT_ACTIVE_PROJECT`, else `[defaults]` (`the interval's project is
  --project, else DEVAGENT_ACTIVE_PROJECT, else [defaults]`). A gap longer than
  the threshold writes one `quiet` line **when the gap ends**, before the bytes
  that ended it (`a gap longer than the interval logs exactly one quiet line
  and the run finishes`). A run that is killed or still silent has no `quiet`
  line for its last gap; `check` is what sees that one. An attended run writes
  no `quiet` line.
- Attended. Without the marker, or without a valid id, the wrapper still runs
  the command through the pump and still writes its log, as `no-session.<run>…`;
  it creates no `<id>/` directory. Attended means no heartbeat, not no log
  (`no marker: no state/watchdog/<id>/ directory, identical bytes and exit
  code, the log exists`, `no valid id: the log is no-session.<run>.log`).

**Containment (#973).** A command that is stopped or that ends can leave
processes behind. Claude Code signals only the live parent-child tree, so a
process whose parent has already exited is never told to stop. On Linux the
wrapper therefore contains each unattended run and ends what it leaves. Test
names below are in `tests/long-run-contain.bats` unless another file is named.

- *Which runs.* One in a marked session with a valid id, whose project and issue
  are known: `--project` and `--issue`, else `DEVAGENT_ACTIVE_PROJECT` and
  `DEVAGENT_ACTIVE_ISSUE`. Neither the state file nor the active pointer is read,
  since another session moves both (`attribution: an issue named only by the
  state file and the active pointer registers nothing`). `run-suite.sh` passes
  both options for its captures. Any other unattended run on Linux is
  uncontained, as before #973, and its log says why. An attended run is not
  contained and gets no note. For Git Bash see "WSL behind Git Bash" below.
- *How.* The command runs under `setsid --wait`, so it leads its own session, and
  with a token of its own as the last word of `DEVAGENT_RUN_TOKEN`, which its
  children inherit. Its stdin, bytes, exit code and signal defaults stay the
  command's. A command that cannot be started still exits 127 or 126, but the
  message is `setsid`'s.
- *Nesting.* A wrapper that finds one of its inherited tokens in this session's
  registry, with that wrapper alive, is inside a contained run: it registers
  nothing and adds nothing. A token with no such entry (a test with its own
  `DA_HOME`) is kept and a second word added, so the outer run still reaches
  everything.
- *The entry*, `<id>/run.<run>`, mode 0600, written whole by a rename:

  ```
  v1
  session=<id>
  project=<project>
  issue=<issue>
  run=<run>
  token=<run>-<12 hex digits>
  boot=<boot id>
  wrapper_pid=<pid>
  wrapper_start=<field 22 of its /proc stat>
  log=<path>                      (0-2 lines)
  cmd=<command>                   from the program name on, without a leading env, its options and assignments; `env` alone for `env -S`
  run_pid=<pid>                   (these two once the command starts)
  run_start=<start>
  ```

- *Identity.* `scripts/lib/_longrun_sweep.py` signals a process only when its
  `/proc/<pid>/environ` lists the token of a valid entry, and reads that again
  just before each signal. A PID alone is never enough. A process that cannot be
  looked at is not signalled, and a wrapper that cannot be is taken to be alive. An
  entry that breaks its form is not used, and names itself in `fire` and `doctor`
  (`tests/test_longrun_sweep.py`, `tests/longrun-sweep.bats`).
- *When it is cleaned up.* TERM, then KILL for what is left:

  | Event | Who ends the processes | Grace, bound |
  |---|---|---|
  | the command ends | the wrapper's helper process, even while a leftover holds the output pipes | 2 s, 6 s |
  | TERM, HUP or INT to the wrapper | the same helper, or the wrapper when it is not up yet; exit 128 plus the signal | 250 ms, 700 ms |
  | KILL to the wrapper | the session's next wrapped command that is not nested, or `watchdog.sh fire` | 2 s, 6 s |

  The short pair is there because Claude Code kills outright about a second after
  its TERM (below). When a process survives, the entry stays and stderr says
  `long-run: warning: processes of run <run> survived its clean-up; its registry
  entry is kept`; the exit code is still the command's.
- *Notes in the log*, `<text>` being one of: `uncontained: no usable project or
  issue`, `uncontained: setsid --wait is not available`, `uncontained: /proc is not
  readable`, `uncontained: the registry entry could not be written`, `inherited
  token with no live entry here`, `dropped <n> inherited token word(s)`, `orphaned
  runs of this session: <k> killed, <g> already gone, <r> PID reused, <s>
  survived`, `left behind: <ended|survived> pid=<pid> comm=<name>` (at most 20,
  then `left behind: <n> more`), `left behind: the entry is kept (exit <c>)`.
- *Doctor* lists, as warnings, entries whose wrapper is gone and entries it cannot
  use. It gives a PID only while that very process is running. It ends and removes
  nothing.

What Claude Code does to a running command, measured on Linux with `claude -p`
2.1.357, 2026-12-23:

| Event | What the command's processes get |
|---|---|
| a foreground call passes its timeout | nothing: it moves to the background and runs on |
| a background task is stopped, or reaches its 10-minute limit | TERM to each process of the live tree, then death about 1-1.4 s later that no trap sees |
| the same, for a process whose parent has exited | nothing: it runs on |
| TERM to `claude` | TERM, then death about 1 s later |
| KILL to `claude` | nothing: the command runs on |
| an interactive session exits | not measured |

Not reached, so still possible leftovers:

- a process that clears or overwrites its environment (`env -i`; `limits: a
  grandchild started with env -i survives the run's normal exit`). Headless
  Chromium does: its main, zygote, GPU, utility and renderer processes did not
  list the token (snap build, 2026-12-23);
- another user's process, one started through a service manager or by a process
  outside the run, and a per-user daemon that some other command started first.
  A per-user daemon that the run itself starts first is ended with it;
- a process whose main thread has exited while its other threads run on: the scan
  takes it for ended;
- a wrapper that starts a run in the instant of a sweep.

Side effects to know: a leftover that lists no token and holds the output keeps
the wrapper waiting, as before. A nested wrapper has no helper, so a leftover
holding its streams keeps it, and the outer run, waiting until `fire`. An
unattended suite stopped by TERM gets 250 ms to tidy up, so it can leave its temp
directory. The sweep reads `/proc/<pid>/environ` of each process of the user, with no
time limit: one that is stuck so that the read blocks holds a wrapped command at its
start or end, and `fire` before it writes STUCK. The token differs per run, so a cache keyed on the whole environment
misses. A process that KILL does not end is tried again before each later
wrapped command of its session, up to 6 s each time. Native Windows processes (#975) are
not contained.

**WSL behind Git Bash (#974).** On a Git Bash host (`OSTYPE` msys or cygwin) a
run's processes inside WSL belong to another kernel, so the sweep goes to them. The
wrapper registers the same runs as on Linux and ends what each leaves in any running
distro. A run's native Windows processes are not ended (#975); STUCK says when the
command's own one still runs. Tests: `tests/long-run-gitbash.bats`,
`tests/longrun-wsl.bats`, `tests/watchdog-sweep-wsl.bats`, and against a real distro
`tests/long-run-wsl-real.bats` (skipped unless `DEVAGENT_TEST_WSL_DISTRO` names one).
The tests replace `wsl.exe` and the registry's answer through variables that count only
while `DEVAGENT_RUNS_TEST_SEAMS=1` is exported; with it, whoever sets the environment also
chooses the program that runs as `wsl.exe`, as the current user.

- *How the token gets there.* The wrapper adds `DEVAGENT_RUN_TOKEN` to `WSLENV`, which
  hands it to whatever the command starts through `wsl.exe` or a distro's own launcher
  (`ubuntu2204.exe run`). An existing `WSLENV` is kept, and the
  name is listed once however many wrappers nest, as the plain name: an entry with flags
  is replaced, since `/p` would translate the token as a path and `/w` keep it out of
  WSL. The command's stdin, bytes, exit code and signal defaults
  stay its own. It is not put in a session of its own.
- *The entry* is written whole, once, and never changed. It has the lines above, with
  these in place of `boot`, `run_pid` and `run_start`:

  ```
  host=gitbash
  wsl=<present|absent>            was a distro registered for this Windows user at the start
  wsl_distro=<name>               only for a wsl.exe command with -d or --distribution; scanned first
  ```

  Its PIDs are Windows PIDs and its start times creation times (FILETIME). What is
  learned later goes in files of its own beside it (the state tree above). A Linux
  sweeper refuses such an entry (`foreign-host`), and a Git Bash one refuses any other.
- *Which distros.* `%SystemRoot%\System32\wsl.exe --list --running --quiet`, read
  within 5 s. A stopped distro is never started for a scan.

  | The answer | The run's WSL part |
  |---|---|
  | the entry says `wsl=absent`, there is no `wsl.exe`, or no distro runs | already gone |
  | not asked, because `watchdog_wsl_exclude` holds `*` | already gone; `fire` says that WSL is not scanned |
  | it fails, takes too long or cannot be read | survived |
  | a name outside `[A-Za-z0-9][A-Za-z0-9._-]{0,63}` | survived; the name is passed to nothing |
  | a name in `watchdog_wsl_exclude` | that distro is not scanned; `fire` says how many were left out |
  | any other name | scanned |

  When the exclusion list itself cannot be read, nothing is scanned and the part is
  survived.
- *The scan* feeds `_longrun_sweep.py` to `python3` in the distro on stdin, as root, so
  that a run started with `wsl.exe -u root` is reached too. The Linux rules hold there:
  the token is read again before each signal, then TERM, 2 s, KILL. It never signals
  PID 1 or one of WSL's own `/init` processes. When root is refused, so that no answer
  begins and no time limit was hit, the call is made once more as the default user, and the
  log and `fire` say so. An answer that root began and did not finish is never asked of the
  default user, who sees no root process. A distro that gives no whole answer counts as
  survived, and that sweep asks it nothing more.
- *When.* At the command's end, on TERM, HUP or INT to the wrapper, at the session's next
  wrapped command that is not nested, and in `fire`. One WSL part takes at most 15 s, or
  6 s after a signal; the exit code is still the command's, or 128 plus the signal. A
  distro not reached in that time counts as survived.
- *The guard.* When Claude Code stops a background task under Git Bash, no trap runs
  (below). Each registered run therefore has a detached process that waits for
  its wrapper to end. When the wrapper ends without clearing its entry, the guard sweeps
  that one run and exits. It also records the command's own Windows process.
- *What is removed.* The wrapper's normal exit removes the entry when nothing survived. Every
  other caller also keeps it while the wrapper or the command's Windows process may live.
  A sweep looks at the Windows processes once for all its entries, so kept entries cost the
  next command little beyond their share of a scan (64 tokens a call).
- *Notes in the log*, besides the ones above: `unregistered: no usable project or issue`,
  `unregistered: the wrapper's Windows process could not be read`, `the command's Windows
  process was not recorded`, `WSL part: <why a distro was not cleared>`; a process is
  named `pid=<distro>:<pid>`.
- *Cost.* Every registered run is scanned when it ends: no scan is put off to a later one.
  That rule rests on a ceiling, for an idle host with one running distro and medians of
  ten: 1.5 s from the command's end to the wrapper's, and 2.5 s in all. Measured:
  0.7 s and 1.4 s (one distro running, 2026-12-24). Attended
  runs pay nothing; one with no project or issue pays only for the sweep of killed
  wrappers' runs, when there are any.

What Claude Code does to a running command under Git Bash, measured on Windows 11 with
WSL 3.0.5.0, 2026-12-24, once each unless a count is given:

| Event | What happens |
|---|---|
| a background task is stopped (VS Code extension, 3 times; `claude -p` 2.1.353) | the live tree dies at once and no trap runs; a detached process lives on |
| a foreground call passes its timeout (`claude -p` 2.1.353) | nothing: the command runs to its end |
| `claude` is killed (`taskkill /F`, 2.1.353) | nothing: the command runs to its end |
| `wsl.exe` is killed | ordinary processes it started in the distro end too; those under `setsid` or `nohup`, in a shell that ignores HUP or in their own process group live on |
| an interactive session exits | not measured |

Not reached in WSL, besides the Linux limits above:

- a distro without `python3` (3.8 or later) or `timeout`: each scan of it fails, so the
  run counts as survived until the distro stops or is listed in `watchdog_wsl_exclude`
  (`*` there turns the scan off for every distro, for a host whose listing always fails).
  Each such run keeps its entry, and the next ones scan for it again;
- anything in an excluded distro;
- what a run starts after it sets `WSLENV` itself without the token's name: those processes list no
  token, and the part then reads already gone;
- what it starts through `wt.exe` or a scheduled task, which do not inherit its
  environment (not measured);
- what a native Windows process of the run starts in WSL after the last sweep;
- the command's own Windows process, when bash is older than 5.0, when TERM, HUP or INT
  comes, or the wrapper is killed, in the run's first second or so, or when it execs again more than about a second after
  it started: no process, or the earlier one, is then recorded, and the entry can be
  removed while the command runs on;
- a process whose entry's directory was removed after 14 days: that clean-up looks at
  the Windows processes only and never calls `wsl.exe`.

A scan has two side effects. A distro that stops between the listing and the scan is
started again (8.6 s, measured once), with nothing of the run in it. And a distro
stays up for about 15 s after a scan, so frequent wrapped commands keep it, and the
memory it holds, up.

Two premises are not measured. `wsl=absent` is read from the registry
(`HKCU\Software\Microsoft\Windows\CurrentVersion\Lxss`), and no host without WSL was
tried. Docker Desktop was not installed either: if its distros always run and cannot be
scanned, every sweep there reports a survivor until they are listed in
`watchdog_wsl_exclude`.

**The wrapping line.** In a marked session whose launcher also sets
`DEVAGENT_WATCHDOG_WRAP` (any non-empty value), `next.sh` prints one line
straight after its `dispatch:` header; in any other session it prints nothing
(`tests/watchdog-dispatch.bats`: `the wrapping line follows the header and
names the wrapper path and the project's interval`, `no marker: no wrapping
line and no state/watchdog directory`, `marked but not opted in: the dispatch
is recorded and no wrapping line`). The opt-in is separate from the marker
because the line asks for a command form that only the launcher's own rule
lets through (below): a launcher that sets the marker under a narrow
allowlist, and has not granted that rule, would otherwise have its sessions'
long commands denied, and the eval saw models stop there rather than run the
command unwrapped. `<interval>` is the project's
`watchdog_telemetry_secs`; a value that cannot be read prints the shipped 180
and one warning, and the dispatch goes on (`a malformed interval prints the
line with 180 s and one warning, and next exits as before`):

```
long-run: this session is watched for progress; with the Bash tool (not PowerShell), run any command that finishes (not servers, watchers or `tail -f`) and may take longer than <interval> s, in the foreground or the background, as: bash "<plugin_root>/libexec/long-run.sh" <command> [args]   (for a pipeline, a `cd … &&` chain or a loop: bash "<plugin_root>/libexec/long-run.sh" bash -c '<the whole line>'; if the plan's `## Declared silent windows` names this command, put `--silent <window>` before it)
```

The sentence has one home, `dispatch_wrap_line` in `scripts/next.sh`, and the
test pins its facts, not its words (`the wrapping line says how to wrap: the
Bash tool, commands that finish, the declared-window flag`). This wording was
measured on Claude Code 2.1.329, 2026-11-20, through `claude -p
"/devagent:next <project>"` with both the Bash and PowerShell tools offered:
long commands wrapped in 14 of 15 runs (haiku) and 15 of 15 (opus), no service
wrapped in 3 of 3, `--silent` passed for a declared command in 3 of 3, and no
wrap issued through PowerShell (42 sessions in all). A rewording needs
that eval again. In those runs the models put most wrapped commands in the
background and wrote every chain, pipeline and `VAR=1` command as `bash -c
'<the whole line>'`.

`<plugin_root>` is printed in the form Claude Code expands
`${CLAUDE_PLUGIN_ROOT}` to on Windows, `C:/…` (`cygpath -m`), so that a
permission rule written from the line matches the command the model issues
(`the wrapping line prints a C:/ root on Git Bash`).

**The permission rule a launcher needs.** The wrapper is at `libexec/`, outside
`scripts/`, on purpose. Every devagent command and skill grants
`Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*")` and
`Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)`, and in a Bash rule `*`
matches any text, `/` included, so a wrapper anywhere under `scripts/` would
turn those grants into "run any command" (Claude Code's permission
documentation, read 2026-11-20). The match is also on the text alone: `..` is
not resolved. Measured on 2.1.330, 2026-11-23, with only those two grants
allowed: `bash "<plugin_root>/scripts/../libexec/long-run.sh" echo …` ran with
no prompt, while `bash "<plugin_root>/libexec/long-run.sh" echo …` was denied.
So the wrapper refuses, exit 2 before the command runs, when the path it was
started by has a `.` or `..` segment (`tests/long-run.bats`: `a path through
scripts/.. or with a . segment is refused before the command runs (the grant
matches it as text)`): the grants can reach it only in a spelling it will not
run. A launcher that wants its sessions to wrap without a prompt adds one rule
of its own:

```
Bash(bash "<plugin_root>/libexec/long-run.sh" *)
```

with `<plugin_root>` spelled exactly as the wrapping line prints it. **Granting
this rule is the same as allowing every command**: the wrapper runs `bash -c
'<anything>'`. A launcher grants it only where it would grant `Bash(*)`, and
sets `DEVAGENT_WATCHDOG_WRAP` only once it has.
Measured on 2.1.329, 2026-11-20, with the rule as the only one that could match
the wrapper: wrapped calls ran (2 of 2); with it removed Claude Code answered
`This command requires approval` (2 of 2). Also measured, with the rule
present: `cd "<dir>" && bash "<plugin_root>/libexec/long-run.sh" …` is a form
the models issue often, and it ran (those sessions also allowed `cd *`);
Claude Code itself refuses
`cd … && bash "<plugin_root>/libexec/long-run.sh" … > <file> 2>&1` ("Commands
that change directories and write via output redirection require explicit
approval"); and `… | tee <file>` needs its own `tee` rule. A session does not
need either: the wrapper already keeps the log.

**Silent windows.** A command that prints nothing for longer than the limit
declares it: `--silent <window>` on the wrapper, or on `heartbeat`. `<window>`
is `<N>` or `<N>m` (minutes, exactly N × 60 s) or `<N>s` (seconds), `N`
matching `^[1-9][0-9]{0,5}$` (`tests/watchdog-config.bats`: `window grammar: 1
is 60, 2m is 120, 90s is 90; 0, 1h, 1.5 and seven digits are refused`).

- The window is stored in seconds in the source's `.window` file, written
  before the source's own file is touched, and that source's allowance becomes
  `max(limit, window)`. It stretches that source only
  (`tests/watchdog-check.bats`: `a wrap file's own window stretches that run
  only`).
- A wrapped run's window is a per-gap allowance for the life of the run: output
  moves `wrap.<run>` and the window stays, and the wrapper removes the
  `.window` file when the command ends (`tests/long-run.bats`: `--silent 1
  under maximum 60 writes a 60 window, removed when the run ends`, `output and
  a script call during the run move their own files and keep the window`).
  A killed wrapper leaves its window behind; it expires by its own age, once
  (`a wrap file and window left by a killed wrapper are ok at T+window-1 and
  stalled, silent-window=expired, at T+window+1`). `heartbeat --silent` is one
  gap, ended by the next `heartbeat` (`tests/watchdog-check.bats`: `heartbeat
  --silent 1 (limit 30 by config) is ok at T+59 and stalled,
  silent-window=expired, at T+61`).
- The maximum is the operator's: `watchdog_silent_max_secs`, `[defaults]` only.
  A window above it is refused, exit 2, before anything is written or run, with
  the script's own prefix and the text `--silent <text> exceeds the
  silent-window maximum of <M> s; declare a shorter window (the maximum is
  operator-set and is not changed from a session)`
  (`tests/watchdog-check.bats`: `--silent above the maximum exits 2 and writes
  no window`; `tests/long-run.bats`: `--silent 2 under maximum 60 exits 2 and
  the command never runs`). A `.window` file holding more than the maximum, or
  anything that is not seconds, is ignored by `check`
  (`tests/watchdog-check.bats`: `an over-maximum window planted in the file is
  ignored`).
- `silent-window=expired` on a `stalled` line means the named source had a
  valid window file when it was judged. A window on any other source does not
  tag the line (`tests/watchdog-check.bats`: `a stale window on another source
  does not tag the stalled line`).
- A plan names such commands under `## Declared silent windows`
  (`templates/imPlan_template.md`; `tests/template.bats`: `imPlan_template
  carries the Declared silent windows section (#932)`), and the wrapping line tells
  the session to pass the flag for them.

**Limits.** Four config keys, integer seconds from 1 to 604800, resolved
project, then `[defaults]`, then the shipped value; `docs/configuration.md` has
the table and the doctor rules. A fifth key, `watchdog_wsl_exclude`, is no limit but a
list: the WSL distros a sweep never scans (#974; `[defaults]` only, empty as shipped).
`watchdog_no_progress_secs` (1200),
`watchdog_telemetry_secs` (180) and `watchdog_silent_max_secs` (3600,
`[defaults]` only) are pinned by `tests/watchdog-config.bats`: `shipped
defaults are 1200, 180 and 3600 seconds`. Who fails on a bad value differs by
caller, and on purpose: `check` exits 1; `next.sh`, the wrapper and `heartbeat`
warn and use the shipped value, since they must never fail a run; `doctor`
names the value.

**devagent's own long runs.** `run-suite.sh` runs its bats and pytest captures
under the wrapper with `--merge`, and the artifact is the same with the marker
set and unset; the wrapper sits outside the suite's `env -u` list, so it sees
the marker and the suite's children do not (`tests/run-suite.bats`:
`run-suite's artifact lines are identical with the marker set and unset
(#932)`, `an unattended run-suite leaves a wrap file and its suite children see
no marker (#932)`). `analyze-sanitizers.sh` and `analyze-static.sh` run every
leg under it in the stream shape the leg had, with `timeout` still the command,
so a kill still records `timed out` (`tests/analyze-sanitizers.bats`: `a
timed-out analyze leg still records "timed out >Ns" under the wrapper (#932)`).
Attended runs take the same path, so an attended `run-suite` or analyze run
leaves `no-session.*` logs and no heartbeat (`tests/analyze-sanitizers.bats`:
`an attended run opens no window and creates no session directory (#932)`,
`attended sanitizer artifacts are unchanged (#932)`;
`tests/analyze-static.bats`: `attended static artifact is unchanged (#932)`).

Every analyze leg declares a silent window, resolved once before any leg:
`analyze_silent_secs`, or `min(analyze_timeout, watchdog_silent_max_secs)` when
that key is unset, so a leg its own budget allows is never `stalled` at the
shipped limits (`tests/analyze-sanitizers.bats`: `unset analyze_silent_secs:
the legs declare min(analyze timeout, maximum) (#932)`;
`tests/watchdog-config.bats`: `unset analyze_silent_secs derives
min(analyze_timeout, maximum)`). An `analyze_silent_secs` above the maximum
fails step 13 before any leg runs, in an attended session too, and `doctor`
fails the same config (`tests/analyze-sanitizers.bats`: `analyze_silent_secs
above the maximum fails before any leg runs (#932)`;
`tests/analyze-static.bats`: `analyze_silent_secs above the maximum fails
before the configure or the analyzer runs (#932)`; `tests/watchdog-config.bats`:
`doctor fails analyze_silent_secs above the maximum and passes it equal`). A
value that cannot be read warns once and the derived window stands in
(`tests/analyze-sanitizers.bats`: `a malformed analyze_silent_secs warns once
and the legs take the derived window (#932)`).

How those commands write, measured 2026-11-20: `bats --tap` writes one line per finished test and `pytest -q` one
byte, so the longest gap is the longest single test; `cmake` configure, a
Makefile build and `ctest` flush per line into a pipe, so a leg's longest
silence is its longest single compile or test (6.0 s for a test that sleeps 6 s
silently). A plain `python3` program block-buffers into a pipe and writes
everything at exit; `PYTHONUNBUFFERED=1` makes it stream, and the static leg
runs `static_analysis_diff.py` with it set (`tests/analyze-static.bats`: `an
unattended static run declares the window on both legs and unbuffers the
analyzer (#932)`). **The static leg's cadence is not measured** (no `scan-build`
on the measuring hosts). The analyzer captures its children's output, so a
phase is silent until it ends, and its child budgets allow about 840 s of
silence in one phase (120 + 600 + 120 s, read from the code). The declared
window covers that. Treat 840 s as the lower bound for
`watchdog_no_progress_secs`, and for an `analyze_silent_secs` set by hand, on a
project that runs the static leg: below it, a healthy leg can read `stalled`
wherever the window does not apply.

**What the watchdog does not see.**

- A dispatched subagent does not see the wrapping line: `next.sh` prints it to
  the session that called it. The subagent's commands do carry the parent's
  session id (measured), so a devagent script it runs moves `script`, a command
  it wraps moves a `wrap` file, and its own transcript counts as
  `subagent-transcript`; but a long command it runs unwrapped is silent for as
  long as the tool call lasts. A step that dispatches a subagent to run long
  commands puts the wrapping rule in the brief.
- WSL from a Windows session: wrap on the Windows side, with `wsl.exe` as the
  command (`bash "<plugin_root>/libexec/long-run.sh" wsl.exe bash -lc
  '<line>'`). The pump then runs beside the session and writes to the
  session's own devagent home, and what the command leaves in WSL is ended
  ("WSL behind Git Bash" above). A wrapper started inside WSL has another home
  (a home shared between WSL and Windows is not supported) and may not carry
  the marker or the id, so `check` would not see it.
- The seven scripts that never reach `paths.sh`, named under the script-entry
  mark above, and any program that is not a devagent script: they count only
  through the transcript or the wrapper.
- A `quiet` line for a run killed in the middle of a gap; a per-step wall-clock
  ceiling. Neither exists.

#### The kill record (#972)

devagent never kills a session. When a launcher's watchdog has killed a stalled
one, the launcher runs, once per kill:

```
watchdog.sh fire <project> <issue> --transcript <path> (--reason <text> | --reason-file <path>)
```

`--transcript` (the killed session's `<session id>.jsonl`, through `cygpath -u`
as for `check`; `DEVAGENT_WATCHDOG_TRANSCRIPT` is not read) and exactly one of
`--reason`/`--reason-file` are required, each once and non-empty, and a
`--reason` of only spaces and control characters is a usage error. A native
Windows launcher passes a reason with a newline in it by `--reason-file`: a
newline in an argument reaches Git Bash split (W:gantry-31). An unreadable
reason file is not a usage error; the reason becomes `(reason file
unreadable)`, and a reason file that cleans to nothing `(reason file blank)`. `fire` writes the issue's `Kind: watchdog` STUCK (§5.3) through
`checklist-stuck.sh`, so the trust and quarantine guards apply, and one
`stuck` line to the notifications file. On Linux it first ends the contained runs
that the session registered for this issue ("The sweep" below).

**Exit codes.** The launcher's API:

```
0   recorded: STUCK written, or this session's own STUCK kept (re-run); line appended
1   no issue dir or no checklist.md, its rows unreadable, the writer failed other than by refusal,
    or an uncaptured failure the exit trap caught; line attempted
2   usage: transcript name, project or config, issue, options, or the line's fields refused; nothing written
3   the line was not appended and no earlier step set a code; STUCK as written
4   recorded as for 0, but an entry survived the sweep, or the sweep failed; replaces only 0
5   nothing to write: another STUCK (left byte-identical) or no row to mark; line attempted
9 10 11  the writer's host / try-later / quarantine refusal (§3.8, read through trust_exit_code); line attempted
```

On every exit but 2, stdout is one line: the line's `detail`, printed after
the line is appended. A stdout or stderr that is closed or a broken pipe (a
launcher that died while `fire` ran) does not stop the line or change the code.
`fire`'s own
stderr lines start `watchdog: `; a child's stderr is relayed raw after a
`watchdog: fire: stage <stage>, exit <c>; its stderr follows` line.

**Order.** The first step that decides sets the code.

1. Usage, before anything is written: the transcript's name, the project (a
   table of the config), the issue name, and the line's fixed fields
   (`notify_check`; a refusal there is a usage error too).
2. Gather, reads only but for the sweep: the issue directory; `watchdog.sh check` with the same
   transcript (its verdict is `<progress>`); then, not a read, the sweep, after
   `check` because a run may print as it is ended; the dispatch record
   (`state/watchdog/<id>/dispatch`); the reason and the transcript scan
   (`scripts/lib/_watchdog_fire.py`); the leftovers.
3. This session's own STUCK (`Kind: watchdog` and a first body line
   `Session: <id>`): kept, no writer, code 0 (`re-run: STUCK kept`).
4. Nothing to write: any other STUCK (5), no `checklist.md` (1), its rows
   unreadable (1).
5. The row: the active block's current row, or the recorded step when it is
   that row. A `[?]` current row is marked only when it is the recorded one
   (mergemr re-dispatches its own `[?]`); a `[P]` current row is never marked,
   recorded or not (the park is the operator's). Otherwise there is no row to
   mark (5). A recorded row that is unfinished but not current is left,
   and the Reason names both. No `[x]` or `[-]` row is ever marked.
6. The writer, `checklist-stuck.sh --kind watchdog --body-file <tmp> --name
   <name>`. A refusal keeps its code; any other failure is read back from disk:
   this session's STUCK (1), another STUCK (5), none (1).
7. When `checklist.md` exists, the writer neither wrote nor refused, and step 3
   did not keep this session's own STUCK (a re-run: the first fire's writer
   logged it already), `checklist-log.sh <issue-dir> watchdog "killed by the
   launcher's watchdog: <head with each path replaced by its kind>"`, followed by
   `; ` and the detail's `swept ...` part when an entry was swept. A re-run that
   swept an entry logs `killed by the launcher's watchdog: re-run; swept ...`,
   since its STUCK stays as it is.
8. The line: `event=stuck`, the project and issue, `step` when a row was named,
   `question` null, and the detail. A failed append with no code set exits 3.

An EXIT trap writes the line, naming the stage (`interrupted at <stage>
(status <rc>)`), if any step fails uncaptured.

**Detail.**

```
detail  := head "; session " <id> "; " <cleaned reason> { "; " problem }
head    := "STUCK " <native STUCK path> [ " (writer exit " <c> " after writing)" ]
         | "no STUCK: " ( "another STUCK at " <path> " (kind " <k> ")" | "no row to mark (step " <N> " " <name> " is [" <g> "])"
                        | "no row to mark (checklist complete)" | "no checklist at " <path> | "no checklist: issue directory not resolved"
                        | "checklist rows unreadable" | "writer refused (exit " <c> ")" | "writer failed (exit " <c> ")"
                        | "interrupted" )
problem := "re-run: STUCK kept" | "row mismatch: " <text> | "transcript missing" | "transcript unreadable"
         | "subagents unreadable" | "transcript scan failed (" <name> ")" | "reason file unreadable" | "helper failed (exit " <c> ")"
         | "heartbeat unreadable" | "progress unknown" | "wrapped runs not checked: no heartbeat root"
         | "worktree state unreadable" | "issue_dir_for failed (exit " <c> ")" | "leftovers " <n>
         | "log not written (exit " <c> ")" | "log skipped: writer refused"
         | "notify check could not run (exit " <c> ")" | "interrupted at " <stage> " (status " <rc> ")"
         | swept | "sweep: " <n> " invalid" | "sweep: " <m> " of other issues" | "sweep failed (exit " <c> ")"
swept   := "swept " <k> " killed, " <g> " gone, " <r> " reused, " <s> " survived"
           [ " (pids " <pid> { "," <pid> } [ ",+" <n> ] ")" ] [ ", " <i> " not started" ] [ ", out of time" ]
```

Paths are native (`cygpath -m` where it exists). Another STUCK's `<k>` is
`unknown` unless its `Kind:` matches `[a-z][a-z0-9-]{0,31}`. Text from files
`fire` does not own is checked before it is printed: in a re-run's `row
mismatch`, the STUCK's `Step:` reads `unreadable` unless it is `<N> <name>`, and
a v1 dispatch record whose project, issue, number or name is outside its form
is `dispatch record unreadable`. The Reason's `<progress>` is
`no progress within limit=<L>s, last=<source> at=<UTC>` (check exit 3, with `,
no heartbeat directory` when there is none), `check answers ok now (a source
moved after the kill)` (exit 0), or `progress unknown (check exit <rc>)`.

**The sweep (#973).** Only when the session's directory holds a
registry entry. On Linux, in one pass (TERM, 2 s, KILL, 6 s in all) `fire` ends every
process that lists the token of a valid entry of this session, project and issue,
whether or not its wrapper still runs: a KILL to `claude` reaches neither. Each
entry has one outcome:

| Outcome | Meaning | Entry |
|---|---|---|
| killed | something listed the token and was ended | removed |
| already gone | nothing did, and the recorded process is gone | removed |
| PID reused and left alone | nothing did, and the recorded PID is now another process, not signalled | removed |
| survived | something is still running, or the recorded process runs without listing the token | kept |
| not started | its wrapper lives and has not started the command yet | kept |

An entry of another project or issue is counted (`Other runs:`) and left alone; one
that breaks its form is named `not swept:`. Only a survivor or a failed sweep
makes the exit 4. PIDs of survivors are in the detail (at most 10); a command is
in STUCK only. Tests: `tests/watchdog-sweep.bats`.

On Git Bash the same entries are swept inside WSL only (#974, "WSL behind Git Bash"
above). Listing and scans take at most 15 s in all; up to 1 s more goes by while commands
whose processes were ended close. Each has the outcome killed, already gone or survived. STUCK
gets the `WSL parts:` block, with 20 runs at most, survivors first, and the detail reads `wsl <k> killed, <g> gone, <s>
survived` in place of `swept …`. A distro that could not be scanned is a survivor, so it
makes the exit 4 too. The command's own Windows process does not: it is named as still
running, and its entry is kept. Tests: `tests/watchdog-sweep-wsl.bats`.

**The launcher's part.** A launcher that wants the commands a session wraps itself
swept exports both `DEVAGENT_ACTIVE_PROJECT` and `DEVAGENT_ACTIVE_ISSUE` to it;
without them only `run-suite.sh`'s captures are registered. A contained run leads its
own session and process group, so killing the session's group no longer ends it.
After such a kill only `fire` for the same session, project and issue does, or that
session's next wrapped command. Run `fire` once after each kill, after the process is
gone, and act on its `stuck` line as the table above says. The exit code is the
authority, not the line: after 1, 5 or 9-11 the line may or may not have been
written, and exits 2 and 3 write none. After any `fire` that does not exit 0,
and on any `stuck` line, the launcher stops running that issue and tells the
operator. The operator clears
the `[!]` (`/devagent:unstuck`, or by hand); a launcher never does, and never
resumes the issue on its own. While the watchdog STUCK stands it also holds
back pull's statement-of-work apply (`scripts/lib/sow.sh`, like any STUCK),
until the operator clears it.

**Run time.** `fire` waits at most about 3 s for the wrapped-run settle (less
the time its own reads took), about 10 s for the question lock (only when the
issue has `questions/`), about 10 s for the notifications lock, and about 2-3 s
of rename retries before the plain overwrite while a reader holds `STUCK` on
Windows (measured 2.3 s on Git Bash). Its own reads and process starts take
about 10 s on a quiet Git Bash (measured; far less on Linux), so about 30 s at
worst without the sweep; on a loaded Windows machine process starts can take several times as
long. On Linux the sweep adds at most about 6 s, so about 40 s at worst there. On Git Bash it adds
at most about 16 s, so about 45 s at worst.
Under a trust policy the writer's trust check also asks the tracker who
the operator is (`whoami`, a network call with no timeout of its own); on a slow
or dead network that call, not the figures above, bounds `fire`. A launcher
allows `fire` at least 60 s, and treats a `fire` it had to kill as a non-zero
exit (W:d-749).

**Leftovers.** `fire` names, never removes or stops: index locks in the source
tree, the issue's recorded worktree and spike worktree, and devDoc (read with
`GIT_OPTIONAL_LOCKS=0`, so a look never takes the lock it looks for); `.tmp.*`
files in the issue directory; staged devDoc changes under it; and this
session's wrapped runs (`logs/<id>.*` under the watchdog state root) whose log
grew within 3 s. The look comes after the sweep: the log of a swept run is left
out unless its wrapper still runs, and that of a survivor always, since STUCK
names it already. A run that no entry names (no project or issue) is missed when it is
alive but silent for those 3 s, and so are a run's native Windows processes. What such
a run left in WSL is not looked for.

**The transcript scan.** A `tool_use` is pending when it is in the last run of
consecutive `assistant` records and no later `tool_result` carries its id; the
last pending one is named. A `user` record whose content is a string (a typed
prompt) ends a run, so a call an earlier turn abandoned is not named. The parent transcript skips `isSidechain` records,
and the newest `*.jsonl` under `<transcript minus .jsonl>/subagents/` is
scanned the same way. A pending `AskUserQuestion` reads `an unanswered
AskUserQuestion`; any other tool `a permission prompt or a call that never
returned`. Only an interactive session can wait on AskUserQuestion: a `-p`
session and a subagent are not offered the tool (measured), so for an
unattended `-p` session the second wording is the expected one.


### 7.4 Step model tiers (`step_models`)

An optional `[project.<name>.step_models]` table steers which model tier
runs each step (surfacing #150; dispatch #151; per-issue override #291).
Implemented in `scripts/lib/config.sh` (`step_models_tier`) and
`scripts/step-model.sh`. The table is entirely optional — **absent, output
is byte-identical to no tiering** (the resolver returns "no tier" and the
step runs at the session model). The portfolio's per-leaf `models` field
(#890) reads the `thinking`, `checking` and `default` keys only; numeric
per-step keys are ignored there.

The screen (#717) is not a step and takes no tier: its model is the trust
policy's `screen_model` alone (§3.8). Neither `step_models` nor a
`.devagent-step-models` marker (`checking: haiku` included) changes it.

Steps map to three fixed classes by canonical step number:

| Class | Steps |
|---|---|
| `thinking` | 2 draft · 9 implement · 10 quality · 11 document · 14 draftmr |
| `checking` | 5 improve · 15 review · 16 redmr · 17 preship |
| `default` | everything else |

A step's tier is resolved in this order (first hit wins):

1. **Per-issue marker** (`<issue-dir>/.devagent-step-models`) — TWO forms,
   discriminated by CONTENT, never by filename:

   **BARE token** (#291, legacy) — e.g. `fable`. One tier token, honored for
   **checking-class steps only**: a bare marker is invisible to thinking steps,
   which fall through to the rungs below silently. A present-but-empty or
   multi-token marker is a hard error (never a silent fallback).

   **KEYED lines** (#561) — one `<class>: <token>` line per steered class,
   either or both, applying to the **checking AND thinking** classes:

   ```
   checking: fable
   thinking: sonnet
   ```

   A keyed marker with no line for the resolving step's class is NOT an error —
   it falls through to rung 2 exactly as an absent marker would, so
   `checking: fable` alone leaves step 9 on the table. A malformed line, or two
   lines for the SAME class, is a hard error (fail closed on ambiguous
   operator-authored intent — contrast §6.3's flags-block first-match-wins).

   Both forms: the reserved token `inherit` forces session-model inheritance
   (escapes a project pin), returning rc 2. The `default` class never reads the
   marker in either form.

   **Structural vs content validity are scoped differently, deliberately.**
   Structural faults (exists but is not a regular file / not readable) apply to
   BOTH classes, because an unreadable file is a fault whichever step asks — this
   is a #561 behavior change for thinking steps, which previously fell through.
   Bare-form CONTENT faults (empty, multi-token) stay checking-only, because the
   bare form itself is checking-only.

   **TOKEN LEGALITY IS NOT CHECKED HERE.** `pull.sh` validates against the legal
   token set at WRITE time (§6.3); the resolver enforces only the one-token
   charset, so a hand-edited marker keeps the contract it always had. A marker
   holding a token the Agent tool's enum rejects therefore resolves rc 0 and
   fails at dispatch, by design.

   **Who writes it.** At first scaffold `pull.sh` writes the keyed form from,
   in precedence order: an explicit body key (§6.3) > the body `tier:` shim >
   a recognized forge LABEL (below) > nothing, leaving the config rungs to
   resolve. Hand-editing is the documented post-scaffold path, and an existing
   marker is never stomped. Upstream of that,
   `file.sh` applies a capture's departing `tiers.toml` proposal as these
   labels at create (#1101).

   **Label channel** (#561). At first scaffold `pull.sh` also derives steering
   from the issue's forge labels — the same label set the backends already fetch
   and render into `issue.md`'s `- Labels:` header line, read once from that
   HEADER segment only (a `- Labels:` line in body prose or a tracker comment
   never steers). Recognized shapes, matched in a fixed order:

   | Label | Class | Convention |
   |---|---|---|
   | `tier:impl-<model>` | thinking | factorAI |
   | `tier:check-<model>` | checking | factorAI |
   | `tier:<model>-checking` | checking | koopman-gnn |

   Fail-closed: a recognized shape carrying an illegal model token dies listing
   the legal tokens; two labels steering the same class to DIFFERENT models die
   naming both — and that fires EVEN WHEN a body key would have won the class,
   because a same-class pair is ambiguous authored intent on the forge regardless
   of the body. Equal models are idempotent, not a conflict.
   Never-die: an unrecognized `tier:*` label (including a template tier name used
   as a label) warns and is ignored, and a non-`tier:` label is silently ignored —
   the label namespace is shared forge metadata, template selection stays
   body-only, and a die would halt an `--auto` chain on someone else's label
   hygiene. Later label edits on the forge do NOT retro-edit the marker.

   The channel is knowingly LOSSY for label names containing commas: all backends
   join the `- Labels:` line on `,`, and the reader re-splits on it. Harmless for
   non-`tier:` labels; fixing it would need a structured backend channel (a sixth
   verb), rejected as out of scope.
2. **Per-step override** — `step_models.<N>` (a numeric key, e.g. `"13"`).
3. **Class tier** — `step_models.<class>` (`thinking` / `checking` / `default`).
4. **Default tier** — `step_models.default`, when the class tier is unset.
5. **Step default — any step whose skill binds an agent** (#458). When a
   step's skill carries `context: fork` + `agent:`, the step's COMMAND WRAPPER
   carries a default model in its dispatch table (today `opus` for improve,
   redmr and preship), passed as an explicit Agent-tool `model` parameter when nothing
   resolves. The property is the binding, not the step number: converting a
   further step needs no edit here. For every other step, an unresolved tier
   still means "inherit the session model". Step 15 (review) binds its agent
   at dispatch (`subagent_type: devagent:branch-reviewer`, #1222), not through
   a `context: fork` + `agent:` skill, so this rung does not apply to it: an
   unresolved review tier still inherits.

   The default deliberately does NOT live in the agent's frontmatter, and the
   agents carry no `model:` pin (the three skill-bound agents pin only `effort`;
   branch-reviewer and plan-drafter pin neither, #1222/#1221). Measured at 2.1.211: the Agent
   tool's `model` parameter is a closed enum (`sonnet|opus|haiku|fable`) with no
   `inherit` value — the literal fails validation — and omitting it resolves to
   the agent definition's model BEFORE the parent's, so a frontmatter pin would
   make rung 1's reserved `inherit` escape unsatisfiable on every dispatch
   shape. Unpinned, the skill-fork inherits the session model
   (transcript-verified), which is exactly what the `inherit` marker demands.

If none resolves, the step inherits the session model — except steps 5/16/17, per
rung 5. Tiers are advisory for surfacing steps (`next` / `catchup` print the
hint) and load-bearing for the dispatch contract (§7.5), which uses the resolved
tier as the subagent's model override.

**What #458 subsumes, precisely:** only the *fallback interpretation* for the
bound steps, and only in the CALLERS (`commands/improve.md` since #527,
`commands/redmr.md`, `commands/preship.md`). `step-model.sh` keeps owning tier resolution: rungs 1–4
resolve identically for every step, and it still exits nonzero with empty output
when nothing resolves.

Because rung 5 is not "inherit", the resolver's three no-tier states stopped
being interchangeable, so they are **distinct exit codes** rather than stderr
prose a caller must parse (#458): `0` a tier is on stdout · `2` the reserved
per-issue `inherit` marker (rung 1's escape hatch — the operator explicitly
wants the session model) · `3` nothing resolved · `1` error (bad marker; a stop
condition, never an inherit). A caller whose fallback IS inherit — step 15,
`next.sh`, `catchup.sh` — may keep collapsing every nonzero via `|| true`, which
stays correct and is pinned by a test. A caller with a step default MUST
discriminate: `2` still inherits (it dispatches via the bound skill, whose
unpinned fork runs at the session model), `3` takes the wrapper's explicit
default. Collapsing the two would silently defeat the only way to opt out of a
pinned tier.
The marker (#291) and the config tables therefore behave exactly as before —
**marker > per-step > class > default > agent default** — and existing projects
with a `step_models` entry for 5/16/17 see no change at all.

**Live behavior change** for a project that resolves NO tier for 5/16/17 (a fresh
install: `templates/config.toml.skel` ships `step_models` commented out): those
steps previously ran at the session model and now run at the wrapper-carried
step default. Projects that set a `checking` tier — as every project shipped in the
reference config does — are unaffected.

**Failure mode this binding is exposed to: silently-ignored frontmatter.** These
are harness surfaces, and a field that is *accepted but not enforced* buys no
isolation. `claude plugin validate --strict` does **not** close this: verified at
Claude Code 2.1.211, it validates `plugin.json` / `marketplace.json` only and
never opens an agent file — a bogus field, or the wrong-scope spelling
`disallowed-tools` (agents take camelCase `disallowedTools`; the hyphenated form
is the SKILL.md spelling), produces byte-identical validator output. The agents
carry both `tools:` and `disallowedTools`; the deny line is kept so a harness
that silently ignores `tools:` still denies Write/Edit (#1220). **The live
smoke test on the installed version is the gate**, not the validator: dispatch
the agent, attempt a Write, and confirm the Write/Edit TOOLS are absent from the
fork's schema (a structural refusal — measured as tool-denial, not "cannot
write", since Bash is retained per the #529 residual below), and that under
the agent's `tools:` allowlist (#1220) Artifact, Agent and Skill are absent too
while Bash and Read remain. One exception (#1358): plan-improver and plan-drafter
have Agent, to start `devagent:pothole-matcher`; §8.1's `matcher-only-guard.sh`
refuses them every other agent. This gate is
MECHANIZED as the `evals/smoke/` rungs (#530: `binding-honoured` +
`disallowed-tools-enforced` + `model-routing-observable`, run every CC
upgrade/plugin reinstall); the rung `measured` fields are the normative
operationalization of this sentence.

**Residual, stated and adjudicated (#529):** the checker agents retain `Bash` —
they must run git, diffs, and the evidence/register scripts. Write/Edit denial
is therefore *tool-level* isolation, not a filesystem sandbox; a determined
agent could still write via shell redirection. The denial removes the accident,
not the capability. Issue-529 adjudicated this residual as ACCEPTED (threat
model: accidental self-inflicted mutation, not an adversary; decision doc in
the issue archive, incl. the re-verified rejection of dropping Bash and the
deferred worktree-isolation option). Each agent header carries the caveat. The
agents' return-don't-write prompt contract is the load-bearing layer; §8.1's
hooks (`git-guard.sh`, `preship-dirty-tree.sh`) add partial, opt-in *detection*
for the destructive-git and untracked-file shapes only — an in-place edit of a
tracked file is not detected, and the record accepts that.

### 7.5 Dispatch contract (checking + thinking steps)

Two step classes dispatch their work to a fresh-context subagent rather
than running inline; the normative per-step detail lives in the command /
skill files, summarized here so the mechanism is discoverable:

- **Checking steps** (improve 5, review 15, redmr 16, preship 17; #151):
  run in FRESH CONTEXT whenever the harness offers a subagent — a checker
  that reads the artifacts from disk instead of inheriting the author's
  conversation is what makes the check adversarial. Dispatch is
  unconditional; the model override is the §7.4 tier (empty ⇒ inherit, except
  5/16/17 ⇒ agent default, §7.4 rung 5; step 15 binds at dispatch and still
  inherits). **Steps 5, 16 and 17 are bound
  structurally** (#458/#527): `skills/core-improve`, `skills/core-redmr` and
  `skills/core-preship` carry
  `context: fork` + `agent: devagent:<agent>` (plus, since #584, the #548
  script grant in `allowed-tools`, which the probe ladder showed reaches the
  dispatched agent's own script calls without acting as a tool ceiling — so it
  auto-approves every `scripts/*` invocation the fork makes, mutating ones
  included; the read-only contract in the agent prompt stays the load-bearing
  isolation layer, an accepted #529-class residual), so
  invoking the skill IS the fresh-context dispatch — the harness supplies the agent's system prompt, its
  pinned effort, and its Write/Edit denial, instead of the mechanism depending
  on the model choosing to spawn a generic subagent correctly. (The model
  default is wrapper-carried, not agent-pinned — §7.4 rung 5 has the measured
  reason.) Those agents cannot
  write files: they RETURN the artifact body and the wrapper writes it verbatim,
  so authorship stays with the checker.
- **Thinking steps** — `draft` today (#284): the *inverse* — inline is the
  fully-informed default, and dispatch is an opt-in *up-delegation* keyed
  on a RESOLVED §7.4 `thinking` tier (resolver rc 0); the reserved `inherit`
  (rc 2) is not a trigger and stays inline — decided and final (#583; the
  draft contract carries the reasoning; an explicit operator dispatch
  instruction still overrides, contract rule 1). Intent is packaged to
  `<issue-dir>/intent.md` (goals / constraints / rejected alternatives /
  answers), never pasted as conversation. Every planner dispatch uses the
  `devagent:plan-drafter` agent (#1221), whose `tools:` allowlist drops the
  session's other tool schemas; it keeps Agent for the pothole matcher alone (#1358). Because a dispatched planner
  cannot ask the operator, it uses the two-round **question-return
  protocol** (writes `## Open questions`, the main session answers into
  `intent.md`, bounded at two rounds then inline fallback). This protocol
  is draft-only — checkers do not use `intent.md`.

Shared contract elements: a dispatched artifact's first two lines are the
provenance header (`context: subagent|inline`, `model: <tier>|inherit|…`);
and a garbled report is linted (`scripts/dispatch-lint.sh`), archived, and
re-dispatched once, then the step goes `[!]` (#360). The lint's PRIMARY
mechanism is the file-carried artifact contract (#458 — a relay through another
model session is not verbatim); as a narrow backstop it rejects the ELISION
shape class (#530): an elision/omission marker line outside a code fence, or a
body with fewer than 5 DISTINCT substantive lines (replacing the older raw
non-empty-line floor, which padding could clear). Each checking step's report also passes its own
class (#929, #930): improve's count line and, on a first run, its pothole
register line (`--class improve`; #1355, §5.2); review's
`<B> blocking` count line (`--class review`); redmr's `## Summary` count line
(`--class redmr`), equal to its tagged `###` finding headings,
with `[UNCLASSIFIED]` (a finding the checker could not class, for the operator)
counted apart. A re-check, dispatched with `mode: recheck`, carries a
`## Previous findings` ledger the lint checks against the previous report
(`--kind recheck --prev`). Preship keeps the four verdict signals. Normative detail:
`docs/draft-dispatch-contract.md` for the thinking path (#441: extracted from
`commands/draft.md`, which now carries a conditional-load stub — the contract is
read only when the step-2 tier is non-empty OR the operator instructs dispatch)
and, for the checking path, `docs/checking-dispatch-contract.md` (#528: extracted
from the `commands/improve.md` / `commands/redmr.md` / `commands/preship.md`
wrappers, which now carry a pointer stub + per-step delta block, mirroring the
thinking path's stub) — #458 moved the redmr/preship contracts skill→command and
#527 completed the pattern for improve, because the duties they describe (tier
resolution, the verbatim artifact write, dispatch-lint, the failure protocol)
bind the MAIN session, while their skills became fork prompts bound to the agents
that carry the procedure.

**Why review (step 15) is bound at dispatch, not structurally** — the asymmetry is a
boundary, not an oversight:

- **Step 15 (review)** cannot be bound through a skill: `commands/review.md`
  wraps the upstream `superpowers:requesting-code-review` skill, which devAgent
  does not own and cannot add frontmatter to. Binding it that way would first
  require vendoring that contract. Since #1222, review.md overrides only the
  skill's dispatch line: the reviewer runs as `devagent:branch-reviewer`
  (read-only, tool-limited, no model or effort pin) on the upstream path, the
  fallback and the 5a re-dispatch, while the upstream template still fills the
  prompt. The boundary now sits at the prompt, not at the dispatch. A
  devAgent-authored degraded review path is NOT vendoring (#541): nothing is
  copied from superpowers; the upstream skill remains the preferred
  implementation.

### 7.5 Wrong-scope refusal (#572)

An unscoped invocation resolves the project from mutable global state
(env pin → pointer → single-project fallback) at FIRE time, so a script run
bare while the pointer names a different project acts on the pointer's
project — both Issue-553 misfires (`wbs.sh update` writing another project's
WBS; `preship-evidence.sh` resolving another project's issue) were this shape.
Since #572, every PROTECTED resolving script (triage: the normative
`docs/resolver-scope-triage.md`, 20 PROTECTED / 5 EXEMPT of the 25-member
universe, pinned by `tests/resolver-scope-triage.bats`) calls
`active_guard_scope` after its own validation and before any read, write, cd,
or network call. The guard is tri-state:

- `FROM=arg` (a project passed positionally or via `--project`) is a
  per-invocation assertion — never questioned. An env pin is NOT in this
  class: an inherited `DEVAGENT_ACTIVE_PROJECT` is contamination, not an
  assertion (#458), and is guarded exactly like the pointer.
- `$PWD` inside the RESOLVED project's `source_dir` (identity by `-ef`, never
  string comparison — drive-form and case differences are real, #553), or in a
  linked git worktree of its repository, at any path (#658: one `git rev-parse
  --git-common-dir`, before any project enumeration) → allow silently.
- `$PWD` demonstrably inside a DIFFERENT configured project, or in a linked
  worktree of its repository → **die**, naming
  both projects, both active issues, the resolution source, and the literal
  `SCOPE MISMATCH` tag.
- Undecidable (`$PWD` under no configured `source_dir` and in no worktree git can
  tie to one, or the project enumeration itself failed — the two causes are
  distinguished; the worktree blind spots are in the triage doc) → allow with
  ONE stderr warning that names the resolved project and its resolution
  source; that warning is a contract, not diagnostics. (Since #664, a config
  `get-each` cannot frame, such as a project name holding a TAB, adds one
  more beside it: `config_get_project_field_each`'s fallback warning, see the
  C2 comment in `scripts/lib/config.sh`.)

Since #664 the guard also hands the resolved project's `source_dir` forward to
the rest of the same shell. When its fast-path read exits 0, the value is kept in
a never-exported shell-variable pair keyed on the project, `DA_HOME` and `HOME`,
cleared on every guard entry, and a later `config_get_project_field <project>
source_dir` in that shell answers from it without a spawn (contract: the C3
comment in `scripts/lib/config.sh`). The one staleness window is `config.toml`
edited between the guard and such a read in the same process.

Per-call opt-out: `DEVAGENT_SCOPE_GUARD_OVERRIDE=1` — truth-valued, not
presence-valued (empty/`0`/`false` do not disable), per-call, and NOT a
substitute for passing the scope: it suppresses the check, it does not correct
the resolution. `next.sh` guards BEFORE its pointer refresh, so a mismatched
bare chain neither dispatches nor moves the pointer.

Since #571, the two EVIDENCE scripts (`run-suite.sh`, `preship-evidence.sh`),
and since #689 step 13's `analyze-shellcheck.sh`,
additionally decide WHICH CHECKOUT of the correctly-resolved project they act
on — `state.worktree_path` when recorded, else `source_dir`
(`active_tree_resolve`, the commit/ship rule hoisted into `lib/active.sh`) —
and call `active_guard_tree` strictly AFTER `active_guard_scope`
(scope-before-tree; the analyzer is always given its project, so it has no scope guard). An invocation from another checkout of the SAME project —
a linked git worktree, else a separate clone, decided in two steps: either
side's `origin`, read as a local path, is the other side's toplevel (`-ef`,
both directions, before the empty-URL fail-open, #656), else an equal
(trailing-`/`/`.git` normalized) `origin` URL — **dies** with the literal
`TREE MISMATCH` tag and writes no artifact; this fires even when the project
resolved correctly, the Issue-553 shape #572 cannot see. The clone clause
still fails open, by decision, when neither origin names the other side's
toplevel and either one side lacks an `origin` or the two origins differ
beyond the cosmetic normalization. Some of those shapes are pinned by the
suite and others were verified once; the contract comment above
`ACTIVE_TREE_MISMATCH_TAG` in `scripts/lib/active.sh` is the one per-shape
list and says how each is held. The suite-count artifact carries a
canonical `tree:` stamp (after `head:`, which stays the first data line)
that `preship-evidence.sh` cross-checks against its own resolved tree, and
its PASS line carries that check's verdict (#655) — absent line ⇒ skip,
`[tree=unstamped]` (pre-#571 artifacts); the stamped tree IS the resolved
tree (`-ef`) ⇒ `[tree=checked]`; a stamped tree that does not exist in the
checking environment (cross-environment evidence, e.g. a WSL-produced
artifact checked from Windows) ⇒ FAIL `TREE UNATTESTED`, unless the caller
passes a per-run
`--attest-tree 'head=<sha> dirty=no path=<tree>'` reporting what
`git -C <tree> rev-parse HEAD` and `git -C <tree> status --porcelain` printed
in the producing environment. The attestation must match the artifact's
`head:` and `tree:` exactly and is echoed as `[tree=attested: …]`. It is an
argument, never an environment variable, so there is no exported value to
leave set. The script decides only that the attestation is well-formed and
bound to this artifact; that the caller really looked rests on the caller.
The preship verifier runs the check and attests. The opt-out below does not
silence it. A mid-run HEAD move in the
measured tree likewise refuses rather than stamping a SHA the suites did not
run against. Per-call opt-out: `DEVAGENT_TREE_GUARD_OVERRIDE=1`, truth-valued
exactly like the scope override.

Since #751 the model-run steps read the same tree, and the issue's own branch,
baseline and pending review comments, from one read-only command,
`scripts/issue-context.sh <project> <Issue-N>`. Both arguments are required: it
never asks the shared slot or a pin which issue is meant. On exit 0 it prints
four lines, `tree=`, `branch=`, `baseline_sha=` and `pending_comments_file=`,
with an empty value where there is none. The tree is `active_tree_resolve`'s; the
rest is `state_issue_get`'s, so another issue's values are never printed. Until
the active revision block's branch row is `[x]` the branch and the baseline print
empty, whatever the state holds. Exit 1: the issue or its tree cannot be
resolved, a recorded worktree that is gone included. Exit 2: usage. Exit 3: the
branch row is `[x]` and a value is missing; stderr names it, with the repair.
Nothing is on stdout on a non-zero exit. A step stops on any of them: it never
takes another tree, and quality never reads one as a zero diff.
`redraft.sh <project> <issue> --tree` stands beside it for the steps that need the
operator-question refusal and the tree's HEAD, which this command does not give.
Draft clears the comments with `redraft.sh <project> <issue> --clear-comments`,
which clears that issue's value, and the top-level mirror while it is the shared
active issue, never another issue's.

Since #659 `run-suite.sh` takes its ISSUE only from its second positional
argument or the per-session `DEVAGENT_ACTIVE_ISSUE` pin (the argument wins when
both are set). With neither it refuses with the literal `ISSUE UNSTATED` tag
before any suite runs and before anything is written. It never falls back to the
shared `issue_dir`/`active_issue` slots or the checklist scan, which another
session moves. The one resolved id selects both the artifact's directory and the
measured tree. `preship-evidence.sh` keeps argument → pin → the shared
`issue_dir` slot.

Since #660 `run-suite.sh` also refuses a measured tree that could be STALE. This applies
in every measured tree: there is no exemption for a tree that is its own config's
`source_dir`, because the blessed WSL clone is exactly that.
- A HEAD that is not on a branch refuses with the literal `DETACHED HEAD` tag, naming
  the SHA.
- Otherwise run-suite asks `origin` with one bounded
  `ls-remote --exit-code origin refs/heads/<branch>` (`DEVAGENT_FETCH_TIMEOUT` seconds per
  network call, default 30, plus a 5 s kill grace; `fetch_timeout_resolve` in
  `scripts/lib/upstream.sh` is its one validator, and the same knob bounds the fetches of
  steps 2, 3, 8, 18 and 19, #843). Exit 2 means origin has no such
  branch; any other failure, or the bound
  expiring, means origin is unreachable, and the printed reason quotes git's own message
  (#843). Only when HEAD lacks origin's tip is that one
  branch fetched (`+refs/heads/<branch>:refs/remotes/origin/<branch>`), so the printed
  remedy's `origin/<branch>` is current even under a narrowed configured refspec. A HEAD
  that does not contain origin's tip refuses with the literal
  `BEHIND ORIGIN` tag, naming both SHAs and the branch. A tree that is only behind is
  told to fast-forward. A DIVERGED tree is told to integrate origin's commits, and is
  never told to discard its own.
- Both fire after the local refusals (issue, tree, config, filesystem) and before any
  suite runs or any artifact is written. The comparison uses the same HEAD the artifact
  stamps. That fetch writes exactly one ref, the measured tree's
  `refs/remotes/origin/<branch>`. It prunes nothing and writes no `FETCH_HEAD`, so
  pull-request refs and a concurrent `git pull` in a shared tree are untouched. A tree
  that already contains origin's tip gets no write at all.

The artifact gains trailing `branch: <HEAD's branch>` and
`upstream: <origin's tip> | (no-origin) | (unreachable) | (unpushed)` lines, appended
after `file_modes:`. `(no-origin)` is the single-tree case and not a degradation. A
failed or timed-out call to origin records `(unreachable)`, and a branch origin lacks records
`(unpushed)`: recorded, never skipped.

`preship-evidence.sh` fails when the artifact's `branch:` is missing, when the issue
has no recorded `branch`, or when the two differ. It reads `upstream:` as its second
provenance rung, in #655's vocabulary:
- a recorded tip must be contained in the head being shipped (`[upstream=checked]`);
- `(no-origin)` passes as `[upstream=no-origin]`;
- `(unpushed)` from the very tree being shipped (the tree check reads `checked`)
  passes as `[upstream=unpushed]`. `ship.sh` pushes the branch at the ship step, after
  preship, so this is every forge-origin project's first-round state. The only copy
  of an unpushed branch cannot be behind another copy;
- `(unreachable)` in any tree, and `(unpushed)` from another environment, fail
  `UPSTREAM UNATTESTED`, unless the caller passes a per-run
  `--attest-upstream 'head=<sha> upstream=<sha>|(unpushed)'`. It reports what
  `git -C <tree> rev-parse HEAD` and `git -C <tree> ls-remote origin refs/heads/<branch>`
  printed in the producing environment. An attested SHA must still be contained in the
  head being shipped, checked here, and the PASS line echoes `[upstream=attested: …]`.

With origin persistently unreachable, preship cannot pass, and neither can ship, which
pushes to that origin. Once origin answers, re-run run-suite, or attest from a
successful `ls-remote`. There is no override: the remedy is a reachable origin.

Limitation: the check asks `origin`. A project that ships its issue branches to a
`source_remote` other than `origin` (fork-first) is warned by run-suite, and
preship-evidence withholds the single-tree `(unpushed)` pass there, because the fork holds
a copy this check never asks. Comparing against the push remote is a follow-up.

An artifact with no `branch:` or `upstream:` line fails. There is no back-compat pass,
because a missing branch is the #570 shape. The preship verifier runs the two commands
and attests.

Since #654 every artifact also records WHERE it was produced, in a trailing
`platform: os=<uname -s> kernel=<uname -r> fs=<filesystem type of the measured tree> modes=posix|no-op`
line appended after `upstream:` (keys fixed and in that order, single spaces). `fs` is
`df --output=fstype` of the measured tree, the discriminator a kernel string lacks: the WSL
clone records `ext4`, a WSL `/mnt/c` checkout `9p`, native Git Bash `ntfs` (`stat -f`
cannot serve: it names ext4 `ext2/ext3`). `modes` is the #565 chmod probe's answer over the
measured tree and TMPDIR, from the same run that renders `file_modes:`; that probe now runs
for every tree, and `file_modes:` itself is unchanged. `modes=posix` means the probe found
no no-op: it fails open where chmod errors or it cannot write, so it is never proof that
modes work. A byte outside `[A-Za-z0-9._+-]` is
recorded as `_` (under the C locale, so one platform always records one line), and a probe
that fails or prints nothing records `(unknown)`: the stamp never refuses. It never records
a host name, and no variable or key sets, suppresses or edits it. The grammar has one home,
`scripts/lib/platform.sh`, read by both the producer and the checker. The body shape is
FROZEN: a line that is not it fails, declared or not, and mr.md copies it byte for byte,
so adding a key or a `modes=` value is a coordinated producer + checker + template change
in one release.

`preship-evidence.sh` reads the line as its third provenance rung, in #655's vocabulary,
and ends its PASS line with `[platform=<verdict>]`. The operator who RUNS the check
declares which platforms count, in their own `config.toml`: the optional
`[project.<name>] evidence_platforms` array (in the sanctioned flow, the Windows-side
config, not the WSL clone's). An entry is one or more `key=value` pairs over the stamp's
keys, each key at most once, `modes` only `posix` or `no-op`, never `(unknown)`; it matches
an artifact when each pair appears in the artifact's `platform:` line. The key is read once,
and a value that is not an array of single-line strings, an empty array, or an invalid
entry dies before anything is decided.
- No declaration: a stamped artifact passes as `[platform=undeclared: <line>]`, an
  unstamped one (every pre-#654 artifact) as `[platform=unstamped]`. Nothing else
  changes, except for a run that did not exercise file modes (#697, below).
- A declaration: a matching artifact passes as `[platform=checked: <line> — matches
  evidence_platforms '<entry>']`; an artifact with no `platform:` line fails; one matching
  no entry fails `PLATFORM UNATTESTED` unless the caller passes a per-run
  `--attest-platform 'head=<sha> platform=<line>'`, which the PASS line records as
  `[platform=attested: …]`. Unlike the tree and upstream attestations it is not a fact
  checked where the artifact was produced: it is the operator's acknowledgment, taken from
  the artifact, bound to its `head:` and `platform:`, and the preship verifier never gives it.
- A `platform:` line that is not the one shape fails, declared or not.
- The MR body carries the line too (b′). The `## Evidence` block of
  `templates/mr_template.md` has a `platform:` line, which `/devagent:draftmr` copies
  whole from the artifact. preship-evidence compares it with the artifact's line byte
  for byte, declared or not: a mismatch fails naming the exact line, an Evidence
  line with no artifact line fails, and so do two or more Evidence `platform:` lines
  (exactly one may stand). An Evidence block without the line passes while nothing is
  declared, with one exception (#697): a run whose `file_modes:` line starts `no-op` or
  `(unknown)` makes the `platform:` line mandatory, and an `mr.md` with no Evidence block
  then fails. The trigger is the `file_modes:` line, never `modes=`, so a tree with no
  suite (`file_modes: (none)`) needs no line. Under a declaration a block without the
  line always fails, acknowledged or not, naming the line to paste. The template's
  placeholder therefore fails preship until evidence-stamp.sh fills it; the stamper
  refuses an artifact with no line (#894).
- The MR body carries the step-13 analyzer stamps too (#677; not a rung, so no PASS-line
  verdict). A step-13 artifact is an `analysis/*.txt` whose basename matches
  `^[0-9]{4}-[0-9]{2}-[0-9]{2}-(shellcheck|static|asan|ubsan|tsan)\.txt$` exactly, and
  the newest per name is that name's greatest date. Its counted lines are each column-0
  `analyzer:` line above `scope:` in a shellcheck artifact (#692), each one in a static
  artifact, and only line 2 of a sanitizer one, if it starts `analyzer:`, with one trailing CR stripped and an exact repeat
  counted once. `/devagent:draftmr` copies them whole after `platform:`.
  preship-evidence fails an Evidence `analyzer:` line that no counted line backs, and
  one standing twice; it warns, with the exit status unchanged, about each counted line
  the block omits. `platform:` describes the suite run, not the analyzer's. The #149
  no-Evidence exit compares no `analyzer:` lines.
- The newest shellcheck artifact has to be a completed scan (#692; not a rung): its first
  `shellcheck:` line is `shellcheck: exit=0` or `shellcheck: exit=1` and a `NEW findings:`
  line follows it, or, with no `shellcheck:` line, a `NEW findings:` line follows
  `scope:`. A later line that starts `shellcheck: aborted (` unmakes either. Anything else
  fails, on the main path and on the #149 no-Evidence exit alike,
  and an older artifact does not stand in for it. Under `analyze = "none"` or `"cmake"`
  the artifact is set aside with one warning; an unknown or unreadable `analyze` value
  refuses. A death before the artifact's header writes no artifact, so preship cannot see
  it: the reset of step 13's row (§18) is the record.
- A shellcheck artifact also names the tree it measured (#689; not a rung):
  `head: <full sha>  dirty: yes|no`, `tree: <path>` and
  `branch: <branch>|(detached)`, between `analyzer:` and `scope:`. preship-evidence
  reads them from the lines before `scope:` only. It fails when `branch:` is not the
  issue's recorded branch (`(detached)` included), when a stamped header has no
  `branch:` line, and when state records no branch. The #149 no-Evidence exit runs these
  too, and there an unreadable newest shellcheck artifact also fails. A `head:` that is
  not HEAD only warns, on the main path, and says whether it is an ancestor, ahead,
  outside HEAD's history or not an object here. `tree:` and `dirty:` are recorded, never
  judged. An artifact with none of the three lines passes unseen. Static and sanitizer
  artifacts carry none until #921.
- The `evidence_platforms` declaration governs the #149 no-Evidence exit too. With one,
  that exit fails whenever an artifact exists, because an `mr.md` with no Evidence block
  carries no `platform:` line either; it no longer warns and passes. It reports the
  missing block first, then the rung's failures, and offers no `--attest-platform`
  there, because an acknowledgment cannot clear a missing block. With nothing declared,
  a run that did not exercise file modes fails there too (#697): the missing block is
  reported first, with the `platform:` line it has to carry. With no artifact at all it
  still warns.

Stated blind spot: the line is a claim the artifact makes; a hand-written artifact can
carry any well-formed `platform:` line. `scripts/lib/_toml.py get-list` now refuses (rc 3)
an array element holding a line break, which it used to print as two elements.

Since #603 the optional `[project.<name>.suite_env]` table is exported into
both suite child processes. It exists for a suite whose environment is not
derivable from the tree — lawFirm keeps its data layer outside git by design,
so every entry point dies without `LAWFIRM_DATA_ROOT` and the artifact recorded
a red suite that said nothing about the branch. The alternative was
INHERITANCE from the invoking shell, which makes the artifact a function of the
operator's session rather than the tree — the #458 contamination shape one
layer up — so the declaration is config-owned and the assignment wins over any
inherited value. Names are validated against the POSIX env-name shape and empty
values die loud (a silently-empty export is indistinguishable from the unset
variable the table exists to supply). The artifact gains a trailing
`suite_env: <NAMES…> | (none)` line recording the NAMES only — never the
values, since the block is quoted into MR bodies — appended after `python:` so every
prefix-anchored consumer of `head:`/`tree:`/`bats:`/`pytest:` is unmoved.

Since #593 the optional `[project.<name>]` `suite_jobs` key (integer 1 to
9223372036854775807, 2^63-1 since #873: the largest value the runner's `[ -gt ]`
compares as a number, so the bound keeps `bats_jobs:` true and is not a resource
limit; default 1) runs bats test FILES N at a time — `bats --tap --jobs N
--no-parallelize-within-files tests/` — with `DEVAGENT_SUITE_JOBS` as the
one-run override (the `analyze_timeout` / `DEVAGENT_ANALYZE_TIMEOUT` shape),
scrubbed from both suite children like the #240 session pins so a test that
itself invokes the runner cannot inherit it. Tests inside a file still run in
order: the safety audit is at FILE granularity, the granularity that runs, and
at that granularity "keep this one file serial" has no mechanism (bats 1.10.0
offers a per-file WITHIN-file opt-out only) — the serial unit is the whole
suite. The value is validated before either suite runs, and since #873 a set-but-empty
`DEVAGENT_SUITE_JOBS`, a `suite_jobs` table, an empty string and a key that is not a
single value each die by name rather than reading as unset or absent; N > 1 first proves
GNU parallel is on PATH by its `--version` banner — bats 1.10.0's own probe is
miswired, so an absent binary would otherwise surface inside the TAP stream as
`parallel: command not found` and be reported as a truncated suite; the die
names the package and the `suite_jobs = 1` / `DEVAGENT_SUITE_JOBS=1` seam. The
counting is unchanged: bats emits one `1..N` line and `parallel --keep-order`
replays each file's block in file order, so `ok + notok == plan` still gates
the artifact (measured on the folded `2>&1` stream: the only non-TAP lines are
bats' own end-of-run warnings, none prefix-shaped). The artifact gains a
trailing `bats_jobs: <N> | (none)` line, appended after `suite_env:`, so a
parallel run is distinguishable from a serial one and every prefix-anchored
consumer stays unmoved (`^bats:` cannot match `bats_jobs:`). Position is never
contractual: a consumer anchors on a line's prefix, never on its line number, so
the next line appended moves nothing.

Since #1278 a machine can run one heavy suite at a time. `[defaults] suite_slot_dir`
names the slot's directory (absent: no slot anywhere, and every run is unchanged),
`[project.<name>] suite_slot = true` opts a project in (a TOML boolean; a `[defaults]
suite_slot` and a non-boolean are refused even with the slot off), and `[defaults]
suite_slot_wait_secs` (0-86400, default 7200, 0 = one attempt) bounds the wait. Two
environments on one machine share the slot by naming the same physical directory.
The slot is a directory lock, `<dir>/suite.lock`, made by `mkdir(2)` through python3
(uutils' `mkdir` lets two racing calls both succeed, #1009), holding a `holder` record
(`token pid env project issue cmd start`) for messages only and a `beat` that a child
rewrites every 30 s while the holder lives. The child closes every inherited fd above 2
and holds 0-2 on `/dev/null`, so no `$( … )` caller or bats waits on it (#1213). A
waiter polls every 30 s and breaks the slot only after ten consecutive polls of its own
in which the beat's mtime did not move; a poll gap over twice the interval restarts the
count, and no pid or clock is compared across environments. The break runs under a
second lock, `suite.lock.break`, re-checks the watched beat and token, and removes only
`holder`, `beat` and the directory, naming any other file it finds instead. Symbolic
links at the lock, the break lock, `beat` or `slot.log` are refused. A wait past the
bound refuses with SUITE SLOT BUSY, having run and written nothing. `run-suite.sh` takes
the slot after its local refusals and before the HEAD read, and releases it in its one
EXIT handler; `scripts/suite-slot.sh run [--project <p>] [--] <command> [<arg>…]` takes
it for any other heavy run and returns the command's exit code (64 usage, 75 busy, 78
refused), and with the slot off it runs the command after one `off` note. The holder
exports `DEVAGENT_SUITE_SLOT_TOKEN`, which is in `SUITE_CHILD_UNSET`; a run started
with the holder's token takes the slot once, without waiting or releasing. At release
the holder prints `<script>: suite slot: waited <w>s, held <h>s` and appends a
tab-separated `held` line (`start end waited_s held_s project issue cmd env`) to
`<dir>/slot.log`; a breaker appends a `broken` line. The suite-count artifact gains no
line. The timing seams (`DEVAGENT_SUITE_SLOT_BEAT_SECS`, `…_POLL_SECS`,
`…_STALE_POLLS`, `…_NOTE_SECS` and the others `tests/README.md` lists) are read only
when `DEVAGENT_SUITE_SLOT_TEST_SEAMS=1`; production ignores them.

Since #1265 every run that starts a suite appends one line to
`<issue-dir>/analysis/suite-runs.log`, on every project:
`<start> head=<sha> bats=<B> pytest=<P> outcome=<O> wall_s=<N>`. `<start>` is UTC to
the second, taken at the start mark (right before the bats capture, or the pytest
capture when there is no bats suite). `<B>` is `<ok>/<plan>,notok=<n>`, `(none)` or
`(incomplete)`; `<P>` is `<passed>,<failed>,<errors>`, `(none)`, `(error)` or
`(incomplete)`. `<O>` is `green`, `red` (any notok, failed or error count, or
`(error)`) or `aborted`: any exit after the start mark that reached no append, a SIGTERM
included (a SIGKILL leaves no line). Refusals before the start mark write nothing, a
tree with neither framework gets no line, and a failed append only warns, leaving the
exit code and the artifact unchanged. The line records each run's outcome, which
transcripts lack.

Since #857 a run that launches bats writes bats' merged stdout and stderr, through
`tee` as bats runs, to `<issue-dir>/analysis/<date>-suite.tap`, its date tag taken at
launch. The name is reserved for run-suite: a run that launches bats replaces a file of
that name. The file is for reading only; no count reads it. It is created right before
the start mark, and a run that cannot create it refuses before bats starts and logs no
run. Every exit after the start mark keeps it (no plan line, a truncated suite, HEAD
MOVED, a later die, SIGTERM or SIGINT). A run with no `not ok` row that writes its
artifact removes it, and with it an earlier red run's file of the same date. Only bats
decides: a pytest failure does not keep the file. Overlapping runs for one issue and
date share the name: the newest launch owns it, and an older run that ends with no
`not ok` row removes it. A red run prints
`run-suite: failing: <name>; … (stream: <file>)` on stderr after the summary line: the
first 10 names, then `(+K more: <file>)` when there are more, or a line saying no name
could be read. The no-plan and truncated dies quote the capture's exit status, the
file's path and its last 15 lines, each cut to 300 bytes; that status is never a
verdict. A kept stream over 5242880 bytes is cut to its head and closed with a marker
line, on the red path and in the EXIT trap (a SIGKILL skips the cut). The stream is raw
output and can hold a `suite_env` value or a fixture token. No script reads an issue's
`analysis/*.tap`. Ship and cleanup commit the file to the devdoc repo, and cleanup
pushes it. An author does not paste it, or a die's quoted tail, into `mr.md`.

Since #600 the #565 chmod refusal is keyed on CONTENT, not on the presence of a
suite. Where `posix_modes_representable` reports a no-op on the measured tree or
TMPDIR, `suite_mode_reference` (`scripts/lib/secrets.sh`) scans the working tree
under `tests/` recursively (following symlinks), plus a root `conftest.py`, for
word-bounded mode tokens — word-bounded because the issue's unbounded proxy
matched `st_mode` inside `test_mode_split`, `permission` in a test comment (lectio)
and in a `permission_denials` key (lawfirm), and would have blocked every pure-pytest suite it was measured against. A hit dies
naming the lexically-first one and the hit count; no hit proceeds; a scan that
cannot run dies, and so does a grep that fails a built-in positive control (a
dialect that matches nothing must not read as "no reference"). The trigger uses the
suites' own presence probes (pytest's recursive, #605), so `(none)` means no suite.
The artifact gains a trailing `file_modes: posix | no-op; no test file references a
file mode (scanned: tests/ + root conftest.py) | (none)` line after `bats_jobs:`; the
no-op value states what was NOT seen rather than claiming modes verified, and
`posix` means "no no-op detected" (the probe fails open on an unprobeable
directory). The proxy over-fires by design — a `chmod +x` on a stub or a bare
`ls -l` counts as a reference — and its stated residual is a mode dependency living
only in the code under test, or in test-support code loaded from outside the scanned
paths. A scan error names grep's first error line (a dangling symlink under `-R` is the
routine cause).

Since #466 the artifact's framework lines are a TRI-STATE, and `preship-evidence.sh`
reconstructs the Evidence `suite:` line from framework PRESENCE rather than assuming
both. `(none)` means the framework is absent from the measured tree; `(error)` means
its tests exist but were not MEASURED: pytest could not be run (a missing interpreter, a
venv without pytest, an import/collection error), or it printed no summary line that names
a test outcome (#709: `--co`, `-p no:terminal`, a plugin that replaces the line). A suite that ran and had nothing to
count — all skipped, all
xpassed, or nothing collected — is a MEASUREMENT of zero, so a routine `skipif` suite
stays shippable. The two are told apart by pytest's EXIT CODE first, not by its prose: 5 is
a measurement; 0 is one when the summary line names at least one outcome (passed, failed,
error, skipped, xfailed, xpassed; `deselected` and warnings are not outcomes); 1 is
ambiguous (tests failed and no-pytest-module share it) and is
resolved by whether any category count was parsed; anything else is unmeasured. run-suite
passes `--color=no --verbosity=-1` last, so neither the project's `addopts` nor an inherited
`PYTEST_ADDOPTS` can hide the summary (#709), and reads every count from that line. An
earlier draft grepped the summary text instead and recorded a clean zero for
`1 skipped, 1 error` while refusing a healthy `1 xpassed`.

The pytest line carries a third field, `<errors> errors`, and `preship-evidence.sh`
gates on it: a collection or fixture ERROR is not a "failed", so `2 passed, 1 error`
previously reconciled green — the pytest analogue of the bats truncation invariant
(#406). A two-field line from before this change still parses, with the field defaulting
to zero. The artifact also gains a `python: <interpreter> | (none)` line, because
`DEVAGENT_PYTEST_PYTHON` and the fallback arm both admit an interpreter from outside the
measured tree: without it, two operators at one commit can produce different counts in
otherwise identical artifacts, and an `(error)` is undiagnosable. Framework PRESENCE is
probed with `find tests -name 'test_*.py'`, matching the recursive collection pytest
itself performs — a non-recursive glob called a `tests/unit/` suite absent, and since
presence is load-bearing for the reconstruction the suite then vanished from the
Evidence entirely. `run-suite.sh` prefers
`<tree>/.venv/bin/python` over ambient `python3`, because a Python project
conventionally carries its interpreter in the tree and measuring with the system one
recorded "0 passed" for a 51-test suite. Each venv candidate must also be able to RUN
pytest (`-m pytest --version`), not merely exist: an application venv with pytest
installed only system-wide is a routine shape, and selecting it on existence alone
turned a tree that measured fine into an unshippable `(error)`. The explicit
`DEVAGENT_PYTEST_PYTHON` is deliberately NOT probed — an operator's stated choice must
fail loudly rather than silently fall through to an interpreter they did not name. The reconstruction is
`<ok>/<plan> bats, <passed> pytest @ <full head sha>` when both are present,
`<ok>/<plan> bats @ <full head sha>` or `<passed> pytest @ <full head sha>` when one is, and
`none @ <full head sha>` when neither — the two single-framework forms replace a `, 0 pytest`
suffix that claimed a measured zero for an absent framework and a `/ bats` prefix that
reconciled only against itself. `(error)` fails preship outright with no override: an
unmeasured suite is not a condition an operator can knowingly accept. That refusal is
repeated above the #149 no-Evidence back-compat exit, so removing the `## Evidence`
block does not sidestep it — the #149 rule lets a legacy issue ship without a block, not
any issue ship on evidence that was never taken. The interpreter
search is overridable via `DEVAGENT_PYTEST_PYTHON` — the same `DEVAGENT_<TOOL>` seam
`DEVAGENT_GIT`/`DEVAGENT_GH`/`DEVAGENT_CMAKE` use — so an unsupported virtualenv layout,
or a linked worktree that an untracked venv never reached, is unsupported rather than
unshippable. The seam names a working interpreter; it cannot silence the verdict.

The Evidence block's `suite:`, `files:` and `platform:` lines are WRITTEN by
`scripts/evidence-stamp.sh <project> <Issue-N> [--attest-tree '<attestation>']` (#894),
never typed: the hand copy failed preship three times on a `git log --oneline` short
SHA, and nothing refreshed the block after a post-draftmr commit.
`scripts/lib/evidence.sh` is the single source of the newest-artifact pick, the
canonical line forms (the reconstruction above) and the #571/#655 tree rung; the
stamper and `preship-evidence.sh` both call it, so the writer cannot write a line the
checker rebuilds differently. The stamper refuses, leaving `mr.md` byte-identical,
when the artifact cannot honestly describe HEAD: none exists, its `head:` is not HEAD,
it records `dirty: yes`, the tree rung fails (an absent `tree:` needs the same
`--attest-tree` the checker takes), its `platform:` line is missing or malformed, or
it records `pytest: (error)` or an unparseable framework line. It does not judge
green: a red, well-formed artifact is stamped as measured and preship fails it.
draftmr (core-draft-mr step 6) runs it. Under `suite_schedule = "every-commit"`, the
default, review and redmr re-run `run-suite.sh`
and then the stamper after any commit they make (in a wave, redmr's joint pass runs it once for both, #669), because those are the `--auto` steps
that commit after draftmr. Under `"final-head"` (#1265), `scripts/suite-schedule.sh
<project> <Issue-N>` prints the effective value, and an opt-in on a tree with no bats or
pytest suite, or whose `mr_template` has no `## Evidence` block, is ignored with a logged
reason. Then plans schedule no whole-suite run before step 14, and steps 9-11 run only
targeted and affected tests (`docs/affected-tests.md`); draftmr's run stays. While step
16 is pending, review defers its re-run and re-stamp: a fix runs its affected tests, and
a merge-forward runs `rebaseline.sh` at once. The redmr pass about to mark step 16 runs
the stamper and, when it refuses on the artifact or the newest artifact is red, re-runs
the suite and stamps again. A red final run does not mark step 16: it logs
`final suite run red at <sha7> (<counts>); step 16 not advanced` and is a round of
its own (#930), fixed and re-checked; statusreport's `failed_redteam` detector reads
no count from that line. preship does not stamp: it checks this block, and a check
that rewrote its own input would pass on its own output; the preship verifier is
forbidden to run the stamper. A commit made by hand elsewhere is still failed by
preship, whose suite-line mismatch names the stamper (a CRLF line names #849
instead). Only the three column-0 lines inside `## Evidence` change; each keeps its own
terminator (CRLF, LF, or none at EOF), a missing `files:` or `platform:` is inserted
after `suite:` / `files:`, a re-run with the same artifact is a byte-for-byte no-op, and
the read and rewrite use bash builtins only, written through a temp file and one `mv`.
A `git diff` that fails while counting `files:` is reported (checker) or refused
(stamper), never counted as 0.

Before the verifier is dispatched, `/devagent:preship` runs a main-session preflight
(#1122) between its prerequisite check and the head pin. It is opt-in by construction:
only that command runs it, and the verifier, its dispatch contract and its prompt are
unchanged. First `preship-evidence.sh --attestable-exit`: exit 4 (every failure is an
attestation that was not supplied, which the verifier attests) continues like 0, and any
other failure stops the step `[!]` before any dispatch, with no `preship.md` (an older one
is moved to `analysis/<date>-<HHMMSS>-preship-superseded.md`). Then the read-only
`scripts/claims-check.sh <project> <Issue-N>`, whose header is the home of its grammar,
kinds and exits (0 none, 3 mismatches, 2 usage, 1 could not run, 11 quarantine). It reads
seven kinds of `mr.md` claim (per-file bats and pytest counts, suite totals, commit and
file counts, cited commits, the sign-off box) and compares each with git, the tree's
`@test` blocks, a pytest collection bounded by `DEVAGENT_COLLECT_TIMEOUT` seconds (default
30; an invalid value is could-not-run, exit 1) or `mr.md`'s own Evidence `suite:` line. The
session treats each report as a prompt to look: it corrects a line about the branch now,
keeps an earlier run's figure and names its commit, or leaves the line as written, never
edits the `## Evidence` block, re-runs at most three times, and logs every outcome in one
spelling. The preflight never passes the step: a check it cannot run is logged and the
verifier is dispatched anyway. Every preflight call is `scripts/preship-preflight.sh`
(`evidence`, `claims`, `prior`, `save`, `log`; #1240 adds `supersede`, the evidence stop's
mover, run once per run before dispatch so the prior report is kept; #930 adds `reports`,
which names each of review's and redmr's reports the verifier reads: the chain of runs
since the step's last full run, highest last, or the legacy report; #1323 adds `mode` and
#1324 `delta-check`, the two ends of a delta run), written as single-line script calls that
match the plugin's `allowed-tools` grant (a "left as written" reason travels in a file the
session writes, not a heredoc); none had yet run under the grant when #1122 shipped.
Script stderr and `mr.md` text never enter a command line; the script holds the evidence
stop, the three-run cap and the log spellings. Blind spot: claims the grammar does not
recognise, tokens that resolve to no single local commit, a pytest count measured with an
interpreter other than the suite run's, and any count in a sentence holding a non-commit
`at <word>` (read as an earlier run) are NOT CHECKED, and stay with verification 3. A
pytest count is compared with the collected ids, so a true pass count on a file with skips
is reported, with a basis that names that reading.

**Delta mode (#1241).** With `[project.<name>.preship] delta = true` (§3.2), a preship run
on a head that moved after a passing preship may verify that head by its delta from
`verified_head`, not in full. `preship-preflight.sh mode` decides, after the head pin and
`supersede` and before the dispatch: it prints `delta` and `report <path>` (the bound
report, which is the last passing run's, relative to the issue directory) or the one line
`full <reason>`, exits 0 for both, and logs
`mode delta (from <vh7>, <N> paths, <K> carriable, base verified_head|merge of <b7>)` or
`mode full (<reason>)`. The script's header names `scripts/lib/preship-delta.sh` as the one
home of the conditions and of each reason's spelling. In outline: the project has opted in;
`verified_head` was recorded by `record` (`verified_by` is exactly `preship`, so after
`forward` records a head the next preship is a full run, `full verified_by is forward`), is
an ancestor of the pin and is not the pin; the verdict record (#1240) is a pass of that head
on a tree that was clean then and is clean now, by the model this dispatch will stamp, on
inputs that still match, with its report at hand; a baseline that moved since then moved
forward, is an ancestor of the pin, and merges with `verified_head` by git's own merge, with
text conflicts only and no merge driver; `mr.md` names no merge gate (the #1125 predicate, outside comments and fences) and has an Evidence
block; and the change list holds none of the files that decide, run or instruct a delta run,
which would judge their own edit. Whatever `mode` cannot read or run is a full run, never a
delta one: `no usable tree` and `cannot write .preship-delta` are two of those reasons.

Two diffs serve two uses. The new code the verifier reviews is `git diff <base> <pin>`:
`<base>` is `verified_head` when the baseline did not move, and otherwise the tree of git's
merge of `verified_head` and `baseline_sha`, so the diff holds every commit the branch
gained and every conflict resolution, and is empty for a clean merge-forward. The change
list is every path that differs between `verified_head` and the pin,
`git diff --name-only -z --no-renames --ignore-submodules=none <from> <pin>`: a rename shows
both paths, the files of a merged base commit are in it, and every carry decision uses it.
The carry list is the items of the bound report's sections 1 and 2 (criteria and blocking
findings) that a delta run may carry, as `scripts/lib/preship-delta-check.py list` prints
them; that script's docstring holds the carry rules. In outline, an item has exactly one
evidence line of its section's kind (`tests:` or `fix files:`, #1240), every path on it is
tracked at both commits, lies outside the issue directory and is absent from the change
list, a criterion holds nothing more than a one-line `PASS.`, and a finding names no file
its `fix files:` line leaves out. With no such item `mode` prints `full nothing to carry`.
On delta, `mode` writes `<issue-dir>/.preship-delta` (version 1; the lib holds its format)
before it prints: the two commits, the base, the bound report's sha256 (no path: a reader
finds the report by its hash), the carry list, the change list and the issue directory's
file set, through a temp file and one `mv`. It removes any older `.preship-delta` first, so
a leftover file is never read.

The verifier is dispatched with `mode: delta` and the paths of `.preship-delta` and the
bound report (`docs/checking-dispatch-contract.md`, rung 3), at the tier a full run
resolves. `agents/preship-verifier.md` `## Delta mode` holds its rules: it reviews the new
code (a blocking problem there fails section 2), carries only the listed items, each as `carried from <sha40>` and a fenced excerpt of
the bound entry, runs the carried tests in one batched call at the pin, re-runs every other
item, and runs verifications 3 to 6 in full.

`preship-preflight.sh delta-check` is the post-check, after the lint and before `verdict`:
it judges the report the run wrote against the bound report and `.preship-delta`
(`preship-delta-check.py check`). Exit 0 logs
`delta carried <c>/<n> criteria, <f>/<m> findings`, and `verdict` and `record` run as for
any run, so `verified_by` stays `preship`. Exit 3 is the fall-back: a carry it cannot
confirm, or anything it could not read or run, moves the report to
`analysis/rejected/<date>-preship-delta-refused<N>.md` (§14.4) and logs
`mode full (delta-check: <reason>)`, and the verifier is dispatched once more in full. Exit
2 is usage or a missing file; exit 1 is a report it could not move or a line it could not
log. Either can leave an unaccepted `preship.md` in place, so on any other exit but a
quarantine refusal (9, 10, 11) the command records `verdict --unknown` and stops the step
`[!]`. No script enforces that `delta-check` ran before `verdict`; the command's order does. A run's last `mode` line names the mode
that produced its verdict. `commands/preship.md` steps 2d and 5b are the main session's half.

Interpreter resolution is single-sourced in `scripts/lib/python-interp.sh`
(`python_interp_resolve <primary_tree> [<fallback_tree>]`, a setter-global). All three pytest-invoking scripts use it: `run-suite.sh`, `born-red.sh` and
`claims-check.sh` (#1122, its per-file collection, which compares the interpreter it
resolves with the suite run's `python:` line and skips the count when they differ). born-red had the same
defect in a more dangerous form — `_run_pytest` reads a non-zero exit as "RED at
baseline", so on a venv project every new test classified `baseline=RED` and the gate
passed VACUOUSLY. It now also refuses outright when the resolved interpreter cannot run
pytest at all: an unmeasurable baseline is not a red one, and recording it as red is the
vacuous pass the guard exists to prevent. The fallback-tree argument is what makes both
correct under `use_worktree = true`, where an untracked virtualenv never reaches the
ephemeral or linked worktree. bats has no
`(error)` state, because a run with no `1..N` plan line dies in `run-suite.sh` before an
artifact exists.

#### Batched config reads (#1046)

Three paths read `config.toml` once rather than once per key: the in-scope
trust entry check (`trust_entry_check`, §3.8), one tracker transition
(`transition_route`, `transition_fire` and the GitHub backend's `transition`,
§11) and `portfolio.sh` before `portfolio.py`. Each primes the keys it will
read with one batched start into a process-local memo in `config.sh`
(`config_prime_each`, over every project, through `_toml.py get-each <file>
<table> <key> [<key>...]`, whose several-key form prints one record per
(name, key), name-major; `config_prime_keys`, one project's fields through
`get-many`; `config_prime_list_keys`, through the new `_toml.py list-keys-many
<file> <table>... [--file <file> <table>...]...`, one `0[<TAB><key>]...` or
list-keys exit-code record per (file, table)). `config_get_project_field`,
`config_list_projects` and `config_list_keys` answer from the memo and fall to
the per-key read on any miss, so every value, tilde expansion and exit code is
unchanged. The trust check also forms its repo keys in one
`trust_policy.py key-each` start. One verdict can differ: `trust_policy.py key`
takes a `--host` token anywhere in its argv and `key-each` reads its triples by
position, so a source whose repo is literally `--host` is refused
`scope-unkeyable` when primed, where the per-key read placed it out of scope
(fail closed). The memo is never exported, is keyed on `DA_HOME` and `HOME`,
and stores nothing when its batch fails or cannot be framed; that batch warns
once (not on an unreadable config) and every read is then the per-key read, so
a failed batch costs its own start and no more. Each owner clears the memo
before it returns; `portfolio.sh` drops it by exiting (contract: the #1046
comment in `scripts/lib/config.sh`). Clearing also drops #1199's run-wide
memo (below), which no owner clears otherwise: it re-reads `config.toml` on
every hit. Counts, measured by
`tests/bench/config-reads.sh` and pinned at 2 and 10 projects: an in-scope
`trust_entry_check` makes 3 python3 starts, `trust_entry_check_devdoc` 4, a
landed GitHub transition 3 and `portfolio.sh` 3, whatever the number of
configured projects. A memo hit prints nothing on stderr where a read of a
table-valued or unprintable key printed `_toml.py`'s line.

#### Run-wide config prime and plugin root (#1199)

Every entry point that names a project calls `config_is_project` bare. It now
primes the whole `config.toml` in one python3 start (`config_prime_all`,
through the new read-only `_toml.py dump <file>`), and `config_get`,
`config_get_project_field` and `config_list_projects` answer from that memo for
the rest of the run. `dump` prints a `T<TAB><path>` record per `list-tables`
line, then one record per walkable key (a path from the root whose every
component holds no `.`), depth first in document order: `0<TAB><dotted><TAB>
<text>` with exactly `get`'s text, `E<TAB><dotted><TAB><escaped>` for a text
holding CR or LF, or `R<TAB><dotted>` for a table, a value `get` cannot print
or a value holding NUL. It exits 2 on a file it cannot load and 3 on a key or
table path holding TAB, CR, LF or NUL. The `E` record is the one escape every
batched read shares: `\` doubles, LF, CR and TAB become `\n`, `\r` and `\t`,
other C0 bytes and DEL become `\xHH`, and the bash readers decode it with
`printf -v … %b` only, never `eval`. So `get-each` and `get-many` now carry a CR
or LF value where they refused the whole call (rc 3); a value holding NUL
beside CR or LF is still refused. A key the memo cannot answer exactly reads
per key: a table (its read prints `_toml.py`'s line), an unprintable or NUL
value, a value whose decoded text ends in CR once trailing LFs go (Git Bash's
`$( … )` strips that CR and Linux keeps it), and an empty, `@` or `*` key. A key
the memo does not hold answers rc 1 with no output, as `get`'s silent miss.

The memo is never stale: each hit re-reads `config.toml`'s text (`$(<f)`) and
answers only while it equals the text the dump was taken from, so a write from
the same shell, a `$( … )`, a child, another process or a hand edit is seen at
the next read. A change that only adds trailing LFs or NUL bytes is invisible
to `$(<f)`, and neither changes a parseable file's values. The memo follows the
#1046 rules: never exported, nothing stored under a relative or LF-bearing
`DA_HOME` or `HOME` (nor under `set -a`), arrays declared by the prime, not at
source time. It never clears a live #1046 window, and takes nothing while one
is open. A dump that fails stores nothing: it is silent on rc 2 and rc 3 (a key
or path it cannot frame costs `config_is_project` one `list-tables` start
more) and warns once otherwise. A prime taken inside `$( … )`
(`active_resolve_project`) is paid and lost. State reads stay per key.

`plugin_root` derives the root from its own definition's file (the path
`paths.sh` was sourced by) when that path is canonical (absolute, no `//`,
`/./`, `/../`, trailing `/.` or `/..`, no backslash) and `set -P` is off at the
call: the path minus its last three components, with no subshell. Otherwise it
runs `cd … && pwd`, so its output is byte-identical to that command's in every
case. No global holds the root, so none is inherited or exported. Two setters
skip the subshell: `plugin_root_into <var>` (`_config_toml`, `_state_toml`) and
`devagent_dir_of <var> <path>` (`${path%/*}` for a canonical path, else
`cd … && pwd` and its rc), which the ten self-locating libraries use when
`paths.sh` is already sourced. `ci.sh` and `devdoc-repo.sh` source
`${BASH_SOURCE[0]%/*}/…` when their path holds a `/`, no backslash (Git Bash's
`dirname` splits on it too) and does not end in `/`, the rule
`devagent_parent_into` uses. `checklist.sh`'s three same-directory temp files and
`log_append`'s take their parent from `devagent_parent_into`.

Every reader of a checklist, a STUCK and a question record is bash builtins (#1290), with
one exception: Git Bash's bash reads a file one byte per system call, so there a checklist
of 128 lines or more is loaded by one awk, which keeps the headings and step rows at their
line numbers and empties the lines between them. (The SessionStart renderer opens each file
once and reads it itself.) When that awk
cannot tell how the file ends, bash loads it. A NUL is dropped from a checklist's line; in a
STUCK or a question record it cuts the line.
A core takes the file's lines as an array name and answers in a global; the function
that takes a path loads the file and prints the core's answer. A checklist is mostly
log, so its first 128 lines are read as lines and the rest as one string, which is
dropped when no line in it starts a revision heading or a step row. `where.sh`,
`next.sh` and `checklist_mark` load the checklist once for their consecutive lookups. Git Bash's awk and
sed drop one CR before each LF as they read; a value that shows a line's end (a header
value, a heading label) is read from a copy of the lines with that CR dropped there, so
the output is the awk readers'. A CR on a last line with no LF stays.

Counts, measured by `tests/bench/command-starts.sh` on Linux with strace, at 2
and 10 projects and no trust policy: `next.sh`'s skill-backed hand-off makes 4
python3 starts, 39 forks and no awk (43 forks and 5 awk starts before #1290);
`where.sh` 4, 30 and none (35 and 6); `checklist-advance.sh` 9 forks and 1 awk (13
and 5), `checklist-log.sh` 9 and 1 (unchanged), `checklist-mark.sh` 7 and 1 (9 and 3)
and `checklist-stuck.sh` 26 and 2 (32 and 8), still with no python3 start. The awk
starts that are left write files. `tests/command-counts.bats` pins the python3 counts
and holds the awk starts to ceilings.

### 7.6 Standing answers

Several halts recur on every issue that reaches them: a third improve round
that is still not clean, a split with no seam, a held post. Each gets a
standing answer — a dated rule that decides the common case without the
operator — and every standing answer ends, once its limit is reached, in a
question for the operator. This section is where the epic's children
(#925) record their dated answers; each names its step, its limit and the
question it asks at that limit.

**Asking (#962, operator ruling of 2026-11-09).** A step asks its question
through `scripts/hold.sh`, which decides by the unattended marker
(`devagent_unattended`, §7.3): with the marker unset, an interactive session,
it writes the open record and the session asks there and then
(AskUserQuestion); with the marker set, a launcher-started session, it holds —
the question STUCK (§5.3), the step `[?]`, the issue parked, one `hold` line —
and the chain stops without blocking on the reply. An ask that cannot be shown
or gets no answer (refused, timed out, dismissed) records nothing and falls
back to the hold with `--no-ask`. `/devagent:next` then exits
`operator-question` until the operator's answer is recorded (the answer,
below). The session-side rules
are `skills/next/references/operator-questions.md`.

**Every halt is an Ask or a Stop (#1339).** Each entry of a step's "Halt and
ask if" section starts with one of two words. An Ask is a decision only the
operator can make, with at least two options, and goes through `hold.sh`. A
Stop is something missing or broken with nothing to choose: the step prints
the repair and calls `checklist-stuck.sh --unattended-only` (§5.3), so that a
session a launcher started leaves a STUCK and any other writes nothing. A
script's failure is a Stop, and so is an ask that `hold.sh` refuses, except
`step-done`. Before it asks, a step applies its earlier answers since the last
`revise:` entry: an answer to the same condition on the same evidence stands,
except `stop` and `retry`, which cover one stop or one attempt. A step does
not ask to be skipped. The steps draft, prune, tighten, implement and quality
(#1339), and document, draftmr, impact and lessonslearned (#1340), follow this;
`tests/halt-entries.bats` lists every file not converted yet. The calls and the
evidence rule are in
`skills/next/references/operator-questions.md`.

**The helper's contract.** Callers branch on `hold.sh`'s exit, so it is fixed
here. The grammar is five forms, the ones a `usage` refusal prints; anything
else is `usage`, and each flag is given once:

    hold.sh <project> <issue> --step <step-name> (--reason <one line> --question-file <path> | --no-ask [--reason <one line> --question-file <path>])
    hold.sh <project> <issue> --notify-only --step <name> (--reason <one line> --question-file <path> [--no-ask] | --no-ask)
    hold.sh <project> <issue> --notify-only --reason <text> [--no-ask]
    hold.sh <project> --capture <slug> [--notify-only] --step <name> [--run r<N>] (--reason <one line> --question-file <path> | --no-ask [--reason <one line> --question-file <path>])
    hold.sh <project> --capture <slug> [--notify-only] --reason <text> [--no-ask]

The first form is the hold or ask (#962): with `--reason` and
`--question-file` it asks or holds by the marker, and with `--no-ask` it
holds, taking the question from the step's open record when no file is given.
These are its exits:

- `0`: held. The STUCK is in place and its path is on stdout. A re-entry that
  completed an earlier hold also exits 0.
- `3`: ask. The open record's path is on stdout; nothing else was written.
- `2`: refused (`hold.sh: refused (<id>): <rule>` on stderr); nothing written.
- Anything else stops the step: `1` for a lock timeout, a failed write or an
  unappended `hold` line, a trust or quarantine code, or park's code after a
  refused park (a park exit of 2 or 3 is reported as 1).

**The notify-only question (#965).** The second form asks the operator a
question that stops nothing: no STUCK, no row mark, no park and no checklist
log entry. It writes a notify-only record (§5.3) and, the unattended way (the
marker is set, or `--no-ask` is given), one `notify` line (§7.3). `--reason`
and `--question-file` come together, and each flag is given once. It runs the
hold's entry checks and its `issue` and `no-log` refusals, then checks, in
this order: the reason (`reason`); the step, which is a row of the active
revision block, whatever its mark, or else a name that matches
`^[a-z][a-z0-9-]{0,63}$` other than `grant`, `round`, `redraft` and `wave` (`step-name`), so the hold's `step` and `step-done`
refusals do not apply; the question file, as the hold checks it; and, the
unattended way, the line (`notify`). Then, inside the question lock:

- With a question file, it writes a new record `questions/<NN>-<step>.md`,
  with the next number, and prints its path. The unattended way it then
  appends the line and exits `0`. In an interactive session it appends
  nothing and exits `3`: the session asks. A step has one notify-only
  question at a time, until its answer is acted on, because the door returns
  only a step's newest answer. While the step has an open notify-only record,
  the same question (the same four sections, `question_body`) is a re-run of
  it: no new record, its path printed, and the unattended way (or with
  `--no-ask`) its line appended with its number. A different question is
  refused, and so is any new question while the step has a notify-only
  record that is not done (an unfinished answer, or one it cannot read) or a
  done answer the door would still return (no acted-on entry), with nothing
  written and that record's path in the rule:

      hold.sh: refused (notify-pending): the step already has a notify-only question whose answer is not yet acted on, <path>: answer it, or act on its answer, first, or ask the new one at another step name
- With `--no-ask` and no question file, it writes no record. It takes the
  step's highest-numbered open notify-only record, or refuses (`no-question`)
  when there is none, prints its path, appends the line for it with the
  record's own number, and exits `0`. The record's bytes do not change. This
  is the fallback of an ask that could not be shown or got no answer, and the
  retry of a line that was not appended.

Exits: `0` the line is sent; `3` ask, the record written and no line; `2`
refused, nothing written; `1` a lock timeout, a failed write, a notifications
check that could not run, or a line not appended; a trust or quarantine code.
The path is on stdout exactly when the record is on disk, so an exit of `1`
with a path means the record is written and its line is not: `hold.sh
<project> <issue> --notify-only --step <name> --no-ask` sends it.

**The notice (#965).** The third form tells the operator one line and stops
nothing. `--notify-only` with no `--step` is a notice: it takes `--reason` and
no `--question-file`, and each flag is given once. It runs the hold's entry
checks and its `issue` and `no-log` refusals, then refuses (`notice-reason`) a
reason that is not one non-blank line of at most 120 bytes. From an unattended
session, or with `--no-ask`, it checks and appends one `notify` line (§7.3)
and prints nothing; in an interactive session it prints the reason and appends
no line. It takes no lock and writes nothing in the issue directory: STUCK, the
row marks, the parked list, the active issue and the checklist log are as they
were. Exits: `0` told; `2` refused, nothing written; `1` a notifications check
that could not run or a line not appended; a trust or quarantine code.

**The capture question (#965).** The fourth form asks the operator about a
capture draft. `--capture <slug>` takes the place of the issue and implies
`--notify-only`, so giving both changes nothing; `--reason` and
`--question-file` come together, `--run` comes only with a question file, and
each flag is given once. It runs the entry check and no quarantine guard, and
no issue is read: it never marks a row, parks an issue or writes a checklist
log entry. It checks, in this order: the capture, through
`question_capture_dir` (`capture`, §5.3); the step, a name that matches
`^[a-z][a-z0-9-]{0,63}$` other than `grant`, `round`, `redraft` and `wave` (`step-name`); the run, `r` and digits (`run`); the
reason (`reason`); the question file, as the hold checks it, with an option
tag checked for a capture's question; and, the unattended way, the line
(`notify`). Then, inside the question lock of the capture's directory, in
both modes:

1. A STUCK in the capture's directory. Its own unanswered question STUCK for
   this step was raised the unattended way, so the call is a re-run in either
   mode: it removes an open record with the STUCK's number, appends the
   `notify` line again (an interactive call checks the line first), prints the
   STUCK's path and exits `0`, or `1` when the append failed. The STUCK's
   bytes do not change, and an interactive session is not asked: the operator
   answers with `/devagent:answer <project> --capture <slug>`. That holds for
   the same question (the same four sections, `question_body`) or none (`--no-ask`
   alone); a question file with other sections is another question, refused
   `capture-stuck`. A question STUCK whose answer is unfinished is refused with
   its finish line (`question_finish_line`):

       hold.sh: refused (capture-unfinished): the capture's question STUCK has an unfinished answer; finish it with /devagent:answer <project> --capture <slug> <NN> --finish

   Any other STUCK is refused:

       hold.sh: refused (capture-stuck): the capture already has a STUCK: answer it with /devagent:answer <project> --capture <slug>, or remove a STUCK that is no question

   Both rules print the call's project and slug (and the STUCK's number) in
   place of `<project>`, `<slug>` and `<NN>`.

2. A record of the step whose answer is unfinished, or that cannot be read,
   is refused as the hold refuses it (`unfinished`, `unreadable`).
3. The step's open record, when there is one, gives the question its number;
   else the number is the capture's next. With `--no-ask` and no question
   file the open record is required (`no-question`) and also gives the four
   sections, the reason and the run.
4. The unattended way, it writes the capture's `STUCK` (never over one that
   appeared: `capture-stuck`), removes the open record, appends the `notify`
   line (§7.3) and prints the STUCK's path: exit `0`, or `1` when the line was
   not appended. In an interactive session it writes the open record
   `questions/<NN>-<name>.md`, rewriting the step's earlier open record in
   place, prints its path and exits `3`: the session asks.

Exits: `0` the STUCK is in place and its line is sent; `3` ask, the record
written and no line; `2` refused, nothing written; `1` a lock timeout, a
failed write, a devdoc that does not resolve, a notifications check that
could not run, or a line not appended (the STUCK's path is on stdout exactly
when the STUCK is on disk, and the same call sends the line); a trust code.

**The capture notice (#965).** The fifth form is the notice for a capture:
`--capture <slug>` with no `--step` takes `--reason`, and no `--question-file`
and no `--run`. It runs the entry check, resolves the capture (`capture`) and
then is the notice above, with `capture` on its line in place of `issue`. It
takes no lock and writes nothing in the capture's directory. Exits: `0` told;
`2` refused, nothing written; `1` a devdoc that does not resolve, a
notifications check that could not run or a line not appended; a trust code.

An option that performs an action records `questions/.performed-<NN>-<tag>`
once it has run, so a repeated answer never performs it twice.
`question_action_perform <tag> <value> <project> <issue> <NN>` takes the
question lock for the perform, and the lock is not re-entrant. A caller that
already holds it (#964's answer command holds it for the whole answer) calls
`question_action_perform_held` with the same arguments: the same marker
test, check, perform and statuses, with no lock taken or released.

**The tag's check sees the question (#965).** A tag is registered with a check
and a perform (`question_action_register <tag> <check-fn> <perform-fn>
[recheck]`). `question_action_check <tag> <value> [<step> <subject>]`,
`question_validate <file> [<step> <subject>]`, the renderer and the two
performs (`... <NN> [<step> <subject>]`) hand the check the name of the step
the question is asked at and its subject, `issue` or `capture`. A check that
needs them refuses when they are left out. A perform is given both as well. A
tag registered `recheck` has a perform that looks for its own effect before it
writes. A call made when the marker exists runs that perform again, and it
writes its effect only if it is missing, never twice. The registry repairs
nothing by itself: that second call is the caller's to make.

**Grants (#965).** `grant` is the one production tag. An option carries it as
`[grant: <scope> +<N>]`, after its id and `(recommended)` and before its text.
`N` is from 1 to 9, and the tag is accepted only on its own question:

| Scope | Subject | The question's step |
|---|---|---|
| `improve`, `review`, `redmr` | issue | the scope's own name |
| `split` | issue | `scope` |
| `crrf` | capture | `crrf` |

Any other value, step or subject is refused (`tag-check`), by `hold.sh` when
the question is asked and by the answer command when the option is chosen. The
perform writes the grant entry of §5.2 through `log_append`, unless a grant
entry of the checklist already names the question. Run again over its marker
before the answer has recorded `Action:`, it writes the entry back if it is
missing. The answer command performs an action only until `Action:` is
recorded, so an entry lost after that is not restored: not by the same answer
given again, and not by `--finish`. The perform returns 1, and nothing is
written, for a checklist that is missing, cannot be read or has no `## Log`.
A model-run step never writes a grant on its own. The model writes one only
by recording the option the operator chose, with `answer.sh --in-session`
(below): the answer command is refused in an unattended session, and
`checklist-log.sh` refuses the step name (§5.2). A cap reads what was granted
through `question_grant_total` alone.

A `crrf` grant belongs to a capture's question. Its perform runs in the
capture's directory (`question_capture_dir`), where the marker
`questions/.performed-<NN>-grant` is kept too, and appends the line of §5.2 to
the capture's `grants.log`, after a newline when the file does not end in one,
unless a grant line there already names the question. The same rules hold as
for an issue's: run again over its marker before `Action:` is recorded it
writes a lost line back, once, and it returns 1, with nothing written, for a
`grants.log` it cannot read or cannot append to.

**The answer (#964).** `scripts/answer.sh` (the operator's
`/devagent:answer`) records the reply to a question STUCK or an open record:

    answer.sh <project> <issue> [<NN>] [<option-id>] [--text-file <path>] [--in-session]
    answer.sh <project> <issue> <NN> --finish

`<NN>` is two to four digits; one word after `<issue>` that has that shape is
`<NN>`, and two words are `<NN> <option-id>`. A reply is an option, a
`--text-file`, or both. Free text comes only from a file, strict UTF-8 with no
control character but tab, CR and LF; its lines are joined with spaces, and
it may be at most 2,000 characters and not `(none)`. Without `<NN>` the
issue's only open question is answered; with several open, the call is
refused and each is listed. A question STUCK takes precedence over a record
with its number. `--in-session` writes `By: in session`; `--finish` takes
`<NN>` alone and completes an answered question from the first stage not on
disk, as a plain re-run of the same answer does. An answer's identity is its
number, option and text (`By:` is not part of it): a re-run with another
option or text is refused, naming the recorded answer. The block, its order
and the log entries are in §5.3, the `answered` line in §7.3. The whole answer
runs under the question lock, after the entry checks (`answer` is a trust
entry point and a quarantine guard point) and the unattended refusal; every
check and every write is under the lock, and a second answer waits, then
finds the question answered.

**The answer to a capture question (#965).** With `--capture <slug>` in the
issue's place the reply is to a question of a capture draft (§5.3):

    answer.sh <project> --capture <slug> [<NN>] [<option-id>] [--text-file <path>] [--in-session]
    answer.sh <project> --capture <slug> <NN> --finish

`--capture <slug>` takes the issue's place and is given once; a second one is
`usage`. The words beside the project are then `<NN>` and `<option-id>`, read
as above, so an issue id written there as well is never taken for an issue: a
lone word that is not a number is read as the option id, as is the word after
`<NN>`, and the call is refused as any unknown option is (`option`;
`no-question` when no open question matches; `ambiguous` when no `<NN>` is
given and several questions are open; `recorded` when question `<NN>` is
already answered); two words of which the first is not a number, and any
three words, are `usage`. Each is exit 2 with nothing written. A number of
two to four digits, alone or first of two words, is `<NN>`, as above.
After the trust entry check
the call refuses an unattended session, then resolves the capture through
`question_capture_dir` (exit 2, `capture`, for a slug that names no draft
under the project's `Captures` directory). A capture has no quarantine guard.
The answer is then the one above with the capture's directory in the issue's
place: its question lock, its STUCK and its `questions/`. What differs is
what a capture does not have. There is no checklist, so no row is returned
and no log entry is written; an option's tag is checked and performed as a
capture's, at the question's step, so `[grant: crrf +<N>]` is the one grant
it can carry; the STUCK moves to `<capture-dir>/questions/<NN>-<name>.md`;
the `answered` line carries `capture` and always ends `; no resume` (§7.3);
and no resume command is printed. No issue's STUCK, row mark, parked entry or
checklist log changes. The exits, the refusals and the re-run rules are the
ones below.

- `0`: done; also an identical re-run, or `--finish` with nothing left.
- `2`: refused, nothing written (`answer.sh: refused (<id>): <rule>` on
  stderr): a wrong call, an unattended session, a `--capture` that names no
  capture draft, no such question, several open questions, an unknown option,
  an unregistered tag or one its check refuses, a bad text file, a recorded
  answer that differs, `--finish` on an open question, a question or block it
  cannot read, a refused notifications check.
- `3`: it could not run or could not tell, nothing written
  (`answer.sh: cannot …`): the notifications check could not run, or
  `questions/` cannot be created.
- `4`: the question lock's wait ran out, nothing written; stderr names the
  lock file and the remedy (remove it if no devagent command is running).
- `5`: a stage after `## Answer` and before `Done:` failed (the action, the
  row, the move); the answer is unfinished, and `--finish` completes it.
- `1`: `Done:` is written and the answer stands, but the `answered` line was
  not appended; `--finish` sends it.
- A trust or quarantine code from the entry checks, nothing written.

Only the operator answers: `commands/answer.md` carries
`disable-model-invocation: true`, `answer.sh` refuses when
`devagent_unattended` succeeds, and the model runs it only with `--in-session`
for a reply the operator just gave in the session, or with `--finish`. These
are guards against accidents, not a security boundary.

**One session for every question (#1334).** `/devagent:questions` walks the
operator through the questions of every configured project on this machine and
records each reply with `answer.sh … --in-session`, as above. It holds,
resumes and unsticks nothing: a question that gets no answer stays as it is.
Its reader, `scripts/questions.sh`, writes nothing, not even the session's
heartbeat, and refuses an unattended session:

    questions.sh
    questions.sh --show <project> (<issue> | --capture <slug>) <NN>

The list prints one TAB-separated row per question, `KIND PROJECT SUBJECT NN
STEP WAITED PATH DETAIL`, and one closing line. The kinds, in their order:
`held` and `notify-only` (oldest first), `unfinished`, `unreadable`,
`in-session` (an open record another session may be asking) and `skipped`
(a question that cannot be answered here, with the reason: `answer.sh` would
refuse it, or a capture's name is not safe in a command). An issue's question
STUCK, answered in part or not at all, is checked against this machine's state.
A capture's question and a notify-only one carry no machine and are not. Nor is
an unfinished answer that has left the STUCK for `questions/`: a closed issue
has no state entry, and its row must keep the finish line. The closing line is
`nothing is waiting (<N> projects read)` only when every project was read and
no row was printed.

`--show` reads one question again at the moment it is asked and prints it with
every line of its text behind `| `, so that question text cannot pass for the
script's own. Of two questions with one number it takes the STUCK.

- `0`: everything was read; with `--show`, the question is to be asked.
- `2`: refused (a wrong call, an unattended session).
- `3`: something could not be read. The list still prints every row it has,
  and `# <N> projects read, <M> things could not be read`.
- `4`: `--show` only: `not asked: <kind>[: <reason>]`, the question is not to
  be asked now (`done`, `gone`, `in-session`, `unfinished` or `skipped`).

**A step reads its answer (#1244).** `answer_for_step <issue-dir> <step>
[--blocking | --notify-only]` in `scripts/lib/question-actions.sh` finds the
answer `<step>` has yet to act on. Of `question_list`'s records (§5.3; never
the STUCK) it keeps those whose step is `<step>` and whose state is `done`;
`--blocking` keeps only the blocking ones and `--notify-only` only those with
`Blocking: no`. The `Step:` header decides the step, and the file name only
stands in for a missing header. It takes the record with the highest number
and prints

    <record path><TAB><option id | (none)>

with `(none)` for an answer that names no option (a text-only answer). It
prints nothing when there is no such record, or when the checklist log holds
that record's acted-on line. The newest done answer supersedes every older one
for the step: an older answer is never returned, acted on or not. It returns
0; 2, printing nothing, for a wrong call; 1, printing nothing, when the list
fails or when `checklist.md` is there and cannot be read. A log it cannot read
is "cannot tell", never "not acted on"; a missing `checklist.md` holds no line.

A step that has acted on its answer logs it through `checklist-log.sh`, which
writes

    - <ts>  <step>: acted on question <NN> (<option id>|text)

`<NN>` is the record's file-name number, zero-padded as in the name, and the
parentheses hold the option id, or `text` for a text-only answer. The reader
matches

    ^- [0-9-]+ [0-9:]+  [^ :]+: acted on question <NN> \(

so a message that quotes the phrase later in its text does not count, and
neither does the number without its padding. The command a step runs is in
`skills/next/references/operator-questions.md`.

A held post's question is not the step's (#1331): a record whose `## Evidence`
is a single `posts/<NN>-<kind>.md` path is never returned, and never hides an
older answer. When the answer to a held comment or a held edit waits,
`answer-for-step.sh` names it on stderr with the command that acts on it; stdout
and the exit do not change.

**Tracker posts (#1331, operator ruling of 2026-11-08).** A comment that a step
needs on a tracker goes through `scripts/post.sh` (§9.1), never bare `gh`, and is
never asked about first: the gate, the review and the question of a refused post
are the control. The step writes the text to a file under `analysis/`, a fresh
subagent reviews it with `redteam_post` (§12), and the step sends it. A step runs
`post.sh … --resume` before it reads its own answers; improve, review and redmr
name the call. The model never runs `record-denylist`. The rules a session
follows are in `skills/next/references/tracker-posts.md`.

An edit of a GitHub issue's body has the same standing answer (#1374). It goes
through `post.sh --kind edit-body`, never bare `gh`, and is never asked about
first. The step saves the output of `github.sh issue-body` as the base, edits a
copy of it, keeps both files at a fixed place under `analysis/`, has the edit
reviewed, and sends it with `--base`. A step entered again sends the same two
files; only after a post closes as `superseded`, or when none was staged from
them, does it start again from a fresh `issue-body` read. `post-draft.sh` (§9.1)
tells the two apart and writes the files. `post.sh` does not refresh the local
`issue.md`; a step that relies on that file refreshes it.

The answer gives leave to send, not to decide (operator ruling of 2026-12-31). A
change of an issue's acceptance criteria or scope is the operator's decision: the
step asks first, as its own text says (improve step 7; the at-once question of
`docs/fix-recheck-rounds.md`).

**A capture's answer (#965).** A capture has no checklist, so its answer is
read, and marked acted on, in the record alone.
`answer_for_step --capture <capture-dir> <step>` is the reader above over a
capture's directory: of its done records (never the STUCK) whose step is
`<step>` it takes the highest number and prints the same line, and it prints
nothing when that record has an `Acted:` value in its `## Answer` block. The
step is the name in the `Step:` header, without the run beside it
(`- crrf r3` is `crrf`). This form takes neither `--blocking` nor
`--notify-only`: a capture's record has no `Blocking:` line. It returns 0; 2,
printing nothing, for any other shape, a `<step>` that does not match
`^[a-z][a-z0-9-]{0,63}$` or is `grant`, `round`, `redraft` or `wave` included; 1, printing nothing, when the list fails,
when the record cannot be read or when its `Option:` value is not an option
id.

`answer_acted --capture <capture-dir> <NN>` records that the caller acted on
that answer. It finds the done record of question `<NN>` (two to four digits,
compared as a number; the STUCK never counts), takes the capture's question
lock, reads the record again and appends one line, padded as every key of the
block:

    Acted:       <ISO 8601>

It returns 0 when the line is appended, or when the record already has the
value and nothing is written; 2 for a wrong shape; 1 when the list fails, when
no record of that number is done, when the lock is busy or when the write
fails. The record is looked up before the lock is taken, so a call that finds
none makes no `questions/` directory. The newest done answer supersedes every
older one here too, so a mark never brings an older answer back. `Acted:` is a
capture's mark alone: an issue's answer keeps its log entry.

The steps that ask are run by the model, which runs only `scripts/*` files,
so the reader has a door, with one form for an issue and two for a capture:

    answer-for-step.sh <project> <issue> <step> [--blocking | --notify-only]
    answer-for-step.sh <project> --capture <slug> <step>
    answer-for-step.sh <project> --capture <slug> --acted <NN>

`scripts/answer-for-step.sh` checks its arguments, finds the issue directory,
or the capture's through `question_capture_dir` (§5.3), and calls the library;
it has no reader of its own. The project, the issue or the capture, and the
step come from the arguments alone, never from the active issue. The first
two forms read: each prints `answer_for_step`'s line, writes nothing, takes no
lock, makes no trust or quarantine check, and answers the same with the
unattended marker set.

The third form is the door's one write: it calls `answer_acted` and prints
nothing. A script that writes under the devdoc is an entry point (§3.8), so
this form alone runs `trust_entry_check`, as `checklist-log.sh` does for an
issue's acted-on entry. The check comes after the arguments are checked and
before the capture is resolved, the record is looked up and the lock is
taken, so a refused call has written nothing. A capture has no quarantine
guard, and the form does not refuse on the unattended marker: the step that
acted is run by the model. The caller runs it before `file.sh` files the
capture, so that the `Acted:` line is in the commit that files it.

- `0`: the line, or nothing when the step has no answer to act on. For
  `--acted`, nothing is printed: the mark is written, or was there already.
- `1`: it cannot tell: the project's devdoc directory does not resolve, the
  questions cannot be listed (a `questions` entry that is not a directory it
  can list included), the checklist log (`checklist.md`) is there and cannot
  be read, a capture's record cannot be read, or the answer's `Option:` value
  is neither an option id nor `(none)`. A message is on stderr and nothing on
  stdout. The caller stops and reports, and never takes this for "no answer".
  For `--acted` it cannot record: the capture's questions cannot be listed or
  hold no done record of that number, the question lock is busy, or the record
  cannot be written. One `answer-for-step.sh: cannot record …` line is on
  stderr, after the lock's own line when the lock is busy, and nothing is
  written.
- `2`: a usage error: not exactly three words beside the flag, an empty step,
  an unknown flag or a second one, an issue id that is not one path component,
  an unknown project, an issue with no directory, a step the issue's
  checklist does not name. The one exception is `--notify-only` (#965): a
  notify-only question may be asked at a step that is no row (§5.3), so there
  a step the checklist does not name is read when it matches
  `^[a-z][a-z0-9-]{0,63}$` other than `grant`, `round`, `redraft` and `wave`, and is a usage error only when it does not.
  `--blocking` and the form with no flag keep the row check. For a capture
  form: `--blocking` or `--notify-only`, a step beside `--acted` or none
  without it, `--acted` with no `--capture`, either flag given twice or with
  no value, a step that does not match `^[a-z][a-z0-9-]{0,63}$` or is `grant`, `round`, `redraft` or `wave`, an `<NN>`
  that is not two to four digits, and a `<slug>` that `question_capture_dir`
  refuses (for `--acted`, after the entry check). The three lines

      answer-for-step.sh: usage: answer-for-step.sh <project> <issue> <step> [--blocking | --notify-only]
      answer-for-step.sh: usage: answer-for-step.sh <project> --capture <slug> <step>
      answer-for-step.sh: usage: answer-for-step.sh <project> --capture <slug> --acted <NN>

  are on stderr and nothing on stdout.
- A trust code from the entry check, for `--acted` alone, nothing written.

The readers, the door and the stops (§5.3, §7.2) take any record with a
`## Answer` block and a `Done:` line as the operator's; nothing checks who
wrote it. Like the guards (§5.3), they keep a model from asking or acting
twice by accident; they are not a security boundary.

**Improve rounds (#929, operator ruling of 2026-11-08).** Improve's ten-bug
halt is a standing answer: a run that finds more than ten bugs is a tripped
round, the session fixes the plan, and the checker re-checks the fixed plan,
for three rounds plus the operator's grants (§5.2). A finding that overturns
the approach sends the plan back to draft (`redraft.sh`); draft then
overwrites the plan the re-draft saved with no prompt, and scope appends
`## Scope evaluation (revision N)` with no prompt. Prune reads every triage
section. The limit is the cap or no change: improve asks whether to grant
three more rounds (`[grant: improve +3]`), re-draft, continue to prune with
the open findings deferred, or abort. A finding that only an AC or scope
change can resolve is asked about at once, never fixed silently.

**Split rules (#1318, 2026-12-22).** Scope's 300-LOC / 1-day halt is gone. A plan
under the split thresholds completes with no question. A plan over R1 or R2 holds
on one question, `split-by-hand` (recommended) or `keep-whole`, and `keep-whole`
is a standing waiver of the rules it names for the life of the issue (§13.9).

**Review and red-team rounds (#930, operator ruling of 2026-11-08, re-scoped
2026-12-11).** Review and redmr fix their blocking findings on the branch in
rounds instead of stopping: a review run with a blocking (Critical) finding, or
a redmr run with a `[BLOCKING]` one, is a tripped round; the session fixes each
finding in a new signed-off commit, and a fresh checker re-checks the fix range
`<prev_head>..HEAD` against the previous report, ledgering each previous
finding, for three rounds plus the operator's grants (§5.2). In a wave,
redmr's re-check is also the forced re-check after a committed joint pass
(`docs/fix-recheck-rounds.md`, "The wave"). Important and MAJOR findings
never trip. A red final suite run at redmr is a round of its
own. The limit is the cap or no change (fixes that left the recorded tree as it
was): the step asks whether to grant three more rounds (`[grant: review +3]`,
`[grant: redmr +3]`), override (log the open findings, mark the step done and
advance; preship still reads the reports), or abort. A finding that needs an AC
or scope change, one that overturns the approach, and a redmr finding the
checker tagged `[UNCLASSIFIED]` are asked about at once, never fixed or classed
silently. The loop, its questions and their answers are
`docs/fix-recheck-rounds.md`.

**Follow-ups (#928, operator ruling of 2026-11-08).** A follow-up that a step or a
harvest recorded as a capture draft is filed without asking: the ruling counts as
the invocation of `/devagent:crrf` for that draft. The draft gets at most three
red-team runs plus the operator's grants, and only the very text that the last
run gave `Verdict: ship` is filed, to the project's own tracker. Where forks come
first (`fork_first`, `fork_only`, with a code host that is not `local`) that is the
fork's tracker or none, never upstream (ruling of 2026-12-31). The limit is one question about the draft,
`hold.sh --capture`, asked when no run is left and when only the operator can
settle what stands in the way; an answer can grant one more run
(`[grant: crrf +1]`). A denylist cause keeps its own question
(§6.5). The issue that the follow-up came from is never held for it. The mode, its
questions and what each answer does are in `commands/crrf.md`; what it reads is
`scripts/capture/crrf-run.sh` (§6.5). No step calls the mode yet: the ledger is
#1474, the steps are #1475.

## 8. Permission gates

Defined per project in `[project.<name>.permissions]`. Each gate:

- `true` → proceed silently
- `false` → print plan + prompt `y/N` before each remote-visible action
- unset → treat as `false`

Exception — `merge_mr` (#885): not a prompt. `mergemr.sh` reads it
directly and merges only when it is exactly `true`; `false` or unset marks
step 20 `[?]` until the PR is merged elsewhere, so neither `DA_YES=1` nor
an interactive terminal can open it.

Exception — `transition_issue`: a `false` value does **not** prompt
`y/N`. It gates every tracker transition — `on_draft_start`, `on_ship`
and `on_merge` — and two of them fire in autonomous/batch contexts
where no operator is present to answer, so `false` means **skip + warn
(fail-closed)** instead (#219/#141/#325). `on_ship` joined them in #710:
#219 and #344 left it ungated while it wrote nothing (the push_mr gate
and the interactive ship were taken as consent), but once the stage
mappings resolve an ungated `on_ship` writes at every ship of a project
whose `transition_issue` is false — for a `fork_first` project, to the
upstream third-party tracker.

Gates enforced by the script that performs the gated action, not by
the chaining layer. `--auto` cannot suppress a gate. `$NOTE` cannot
override a gate. The only way to change a gate is to edit
`config.toml`.

Gate set:

| Gate | Used by |
|---|---|
| `push_mr` | `ship.sh` (not asked on the local code backend, #1016: nothing leaves the machine) |
| `merge_mr` | `mergemr.sh` (#885; read directly, see above) |
| `merge_to_all_prs` | `mergetoall.sh` (#885 retired its `merge_mr` fallback) |
| `commit_devdoc` | `cleanup.sh`, `statusreport.sh`, `efficiency.sh` (#1168, `--close`), `ship.sh` (#1055), `capture/file.sh` (#1055), `wbs-update.sh`, `status.sh`, `promote-potholes.sh`, `curate-potholes.sh` (#1360, `apply`; read raw first, so `DA_YES` cannot stand in for it), `devdoc-commit-target.sh` (#1388) |
| `transition_issue` | every tracker transition: `on_draft_start` (`transition-draft-start.sh`, #325; `pull.sh` under a trust policy, #719), `on_ship` (`ship.sh`, #710) and `on_merge` (`sync.sh`, #219; `mergemr.sh`, #885, through the shared `lib/merge-marker.sh`). |
| `cleanup_on_merge` | `sync.sh` (opt-in to auto-cleanup post-merge) |

### 8.1 Hooks surface (PreToolUse / SessionStart) — #453 scaffold

Deterministic enforcement lives in `hooks/`: `hooks/hooks.json` registers the
plugin's hooks (each `command` handler is a bash script under `hooks/`, invoked as
`"${CLAUDE_PLUGIN_ROOT}/hooks/<name>.sh"`, quoted so a path with a space stays one
word, with a per-hook `timeout: 5`). The layout
is settled by #352/#396; `hooks/lib/hook-common.sh` single-sources the shared
conventions every guard child inherits (the guidance: *when a skill stops steering
behavior, enforce with a hook*). Adding a hook EXTENDS `hooks.json`, never replaces it.

**Conventions (all hooks honor them):**
- **Fail-open.** exit 0 = allow, exit 2 = deny. Every error / unreadable / timeout /
  uncertain path returns the fail-safe (allow); ONLY a confirmed match denies. No
  `set -e` in a hook.
- **Opt-in, default-off**, with one exception, `matcher-only-guard.sh` (#1358, below).
  Gated by a `[defaults].<key>` / `[project.<active>].<key>`
  config bool (`hook_enabled`, env-pin > pointer per #433, anchored-strict per #432);
  absent/unreadable ⇒ disabled. Enabling one never changes behavior for a
  non-opted-in session. git-guard.sh's `git_guard` is the reference gate. The four
  guards ask through a per-guard-and-pin stamp first (`hook_gate`, #1234; see the
  latency paragraph below): an input put in place with an old mtime can stay hidden
  for up to 600 s, and `/devagent:doctor` clears the stamps.
- **Per-call override.** A single tool call bypasses a hook via its override env
  (e.g. `DEVAGENT_GIT_GUARD_OVERRIDE=1`).
- **String-match only.** Hooks match the raw command string; `git -C`, aliases,
  `bash -c`, variable indirection, and compound `a && cmd` can evade or (rarely)
  over-match. This obfuscation gap is ACCEPTED and DOCUMENTED (the #352 KNOWN GAPS
  class) — a hook is a reflex backstop, not a sandbox.

**Path containment: "is a session's cwd P under a project's `source_dir` R" (#950).**
The rule a hook uses to decide whether its session cwd lies inside a project's
`source_dir`. The hooks implement it as `hook_path_under` in
`hooks/lib/hook-common.sh`. In the scripts, `worktree_path_same` and
`worktree_path_norm` (`scripts/lib/worktree.sh`, #944) apply the same rule to
whether two paths are equal. There, two paths whose spellings differ are also
equal when one is missing, their last components match, and what is left of both
is one existing directory (`-ef`): git lists a deleted worktree by its real path. The worktree scope (#943) will conform to this
paragraph and test the spellings below. Section 7.5's `active_guard_scope`
is separate and keeps its own rule (`$PWD` inside `source_dir` by `-ef` identity,
never string comparison); moving it is not part of #944.
- **Identity first.** When P and R are both existing directories, P is under R
  exactly when P or one of its parent directories is the same directory as R
  (`test -ef`, walking up from P to the root, at most 64 candidates). Spelling and
  letter case do not matter, so a later
  component typed in another case matches on a case-insensitive filesystem and
  not on a case-sensitive one. The string rule is not consulted. Identity can
  differ from a literal compare of the two spellings on any filesystem: a P
  that reaches R through a symbolic link is under R, a P whose `..` segment
  leaves R is not, and (where `..` is the physical parent, as on Linux) a P
  inside R through a symlinked subdirectory that points outside R is not. The
  walk starts from P's normalized spelling when that spelling exists, so
  `/c/..` never reaches the MSYS root.
- **String fallback**, only when P or R is not an existing directory. Normalize
  both: (1) every `\` becomes `/`; (2) a leading `/<letter>/` becomes `<letter>:/`; (3) a leading
  drive letter is folded to lower case; (4) trailing `/` are dropped, except that
  a drive root is `<letter>:/` and `/` stays `/`. P is under R when normalized P
  equals normalized R or starts with it followed by `/` (the component
  boundary); a root R covers every P that starts with it. Only the drive letter
  ignores case. `/<letter>` alone is read as a drive root; any other path that
  starts with `/` is not rewritten.
- **Spellings every implementation tests**, against R = `c:/x/proj`. Under:
  `C:\x\proj`, `c:\x\proj`, `/c/x/proj`, `/C/x/proj`, `C:/x/proj/sub/`,
  `c:\x\proj\sub`; the same answers with R spelled `C:/x/proj` or `c:/x/proj/`;
  `c:/x/Proj/sub` by identity on a case-insensitive filesystem. Not under:
  `c:/x/proj2`, `/d/x/proj`, and `c:/x/Proj` in the fallback. Roots: `/c`, `/c/`,
  `c:`, `c:/` all normalize to `c:/`, which covers `c:/x/proj`; `/` normalizes to
  `/`. Empty: an empty P or R is under nothing.
- **Limits.** The fallback is lexical: it resolves no `.`/`..` segment and no
  symbolic link, and on a POSIX host it reads a top-level one-letter directory
  (`/c/...`) as a drive. An empty P or R is under nothing. A UNC P
  (`\\host\share\...`) gets no special handling: when its host is unreachable
  the existence test can outlast the hook timeout, and the hook then fails
  open. In Git Bash `..` is lexical, so a junction to a subdirectory of R reads
  as not under and a junction inside R pointing out reads as under. An MSYS
  mount spelling (`/tmp`, `/usr`, `/home`) is not rewritten, so its walk follows
  the MSYS tree rather than the drive; a session cwd is reported in Windows
  spellings, so the guard does not meet this. Runs of `/` are not collapsed:
  `c://x` is not under `c:/x` in the fallback. The walk stops after 64
  candidates and answers not under. On a POSIX host rule (1) also rewrites a `\`
  inside a directory name, so the walk can start from a different directory.

**Registered hook, always on:**
- `matcher-only-guard.sh` (no config key, #1358) — PreToolUse/Agent; when the caller
  is `devagent:plan-improver` or `devagent:plan-drafter`, denies every agent but
  `devagent:pothole-matcher`. It leaves every other caller alone, the main session
  included, so it has no key, no stamp and no override. An input that names neither
  caller is allowed before any parse. Fail-open as every hook is, and the gap is
  accepted: when it crashes, is missing or times out, when the user turns hooks off,
  or when `python3` is not on PATH, only the two agents' instructions hold the limit.
  `onFailure` stays unset, because a broken hook would then refuse every Agent call of
  the session. It matches the Agent tool only: a Bash command that starts `claude` is
  not seen.

**Registered hooks (opt-in, default-off):**
- `git-guard.sh` (`git_guard`, #352) — PreToolUse/Bash; denies reflexive destructive
  git on a dirty tree.
- `active-pointer-guard.sh` (`active_pointer_guard`, #454) — PreToolUse/Bash +
  Write|Edit; DEFENSE-IN-DEPTH over the #282 script-layer gate. Fires ONLY when the
  session carries a `DEVAGENT_ACTIVE_PROJECT` env pin; denies out-of-band writes to
  `_active.toml` (Write/Edit on the pointer path, or a raw-bash write verb targeting
  it), while letting the deliberate writer `devagent use` (use.sh) through. The
  two-UNPINNED-sessions interleave is out of scope here — the script layer (#282)
  owns it; unpinned sessions never see this guard.
- `commit-guard.sh` (`commit_guard`, #455) — PreToolUse/Bash; denies a `git commit`
  lacking a DCO sign-off (`-s`/`--signoff`), INCLUDING `git commit --amend` without
  `-s`. Fires ONLY when a devAgent issue is active for the resolved project AND the
  command's cwd is under that project's `source_dir` by the path-containment rule
  above, so the Windows spellings listed there are in scope (#950); DCO is this
  operator's per-project policy, not universal. A signed `git commit -s` outside
  commit.sh is ALLOWED (ship.sh's #148 recovery path); `-S` gpg-sign is NOT a DCO sign-off.
  It reads the raw hook input first and allows at once when the word `commit` appears
  nowhere in it (a JSON NUL escape also takes the full path), so a command that spells
  `commit` only through JSON escapes of its letters, such as `\u0063ommit`, is allowed
  (#1073), an instance of the string-match gap above. A multi-line command is matched
  line by line, as before.
- `session-rehydrate.sh` (`session_rehydrate`, #456) — **SessionStart** (matchers
  `startup|resume|clear`; `compact` EXCLUDED — compaction already carries a summary).
  A NON-guard hook: prints where.sh's one-screen "active issue + last/next step" as
  session context when a project resolves (env pin → pointer → single-configured
  fallback). The NO-OP path is load-bearing — SessionStart fires for every session in
  every repo, so no resolvable project / a where.sh error prints NOTHING and exits 0.
  Since #1279 the report is rendered in process by `hooks/lib/rehydrate.sh`
  (`rehydrate_render`): bash builtins plus ONE `python3` start, `_toml.py where-read
  <config> <project> <state|->`, which answers every TOML read the report needs
  (project configured, `devdoc_dir`, `active_issue`, `issue_dir`, the `[parked]`
  keys) in six TAB-separated records through the same readers as `get` and
  `list-keys`. Its output is where.sh's stdout byte for byte. Any input it does not
  fully understand makes it DEFER (the hook runs where.sh as before): its header lists
  the triggers, and a missing or unsourceable renderer defers too. Its own error
  (where-read failing, a malformed record set) is silent. Nothing is kept between
  runs, so every input change shows at the next session start. The readers are the
  library's (#1290): the renderer calls the cores where.sh's functions print from, on
  lines its own loader read, and opens each file once per render. A file that loader
  refuses (no final LF, a NUL, a line cut inside a UTF-8 character) makes it defer.
  Only where.sh's layout and the `devdoc_dir` expansion are repeated in it;
  `tests/session-rehydrate-equiv.bats` compares the two at run time and asserts the
  path each fixture takes.
- `preship-dirty-tree.sh` (`preship_dirty_tree`, #457) — **PostToolUse**/Bash,
  `command`-type (deterministic — NOT a Stop hook, which fires every turn; NOT a
  `prompt`-type LLM hook). When ship.sh is the PROGRAM of a Bash-TOOL call
  (`bash …/ship.sh`, `sh …ship.sh`, or a direct `…/ship.sh`) it surfaces UNTRACKED
  files (`git status --porcelain` `^??`) in the issue worktree via exit 2 (the
  PostToolUse feedback channel — the ship already ran, this never blocks it).
  **Coverage (was a limit until #452):** `/devagent:ship` used to bang-EXECUTE
  ship.sh (`!\`bash …ship.sh\``) — command-expansion, NOT a Bash tool call — so
  PostToolUse could not observe the operator-typed slash command. Since #452
  converted ship to `skills/ship/SKILL.md`, its body carries no `!` line: the
  model runs `bash …/ship.sh` through the Bash TOOL, which this hook DOES observe.
  Coverage therefore now spans both the operator-typed slash command and the
  agent-driven / manual `bash …/ship.sh` path. (Unchanged: the `--auto` chain
  never reads the skill body at all — `next.sh` execs `scripts/ship.sh` in-process
  whenever it is executable, so that path is not a Bash tool call either.)
  Marginal-value boundary vs #148: ship.sh's #148 gate hard-blocks dirty TRACKED
  state but EXCLUDES untracked (`grep -cv '^??'`); this hook adds EXACTLY that
  excluded class and nothing else — #148 stays the authority for tracked state.
  Noise-scoped: matches ship.sh only at PROGRAM position (an argument
  `cat …/ship.sh` never fires), worktree-only, .gitignore-respecting (never
  `--ignored`), and fires at most once per (state × worktree) via a per-worktree
  `.git/devagent-preship-nag` marker keyed to HEAD-sha + the untracked set.

git-guard and preship-dirty-tree double as partial detection for the checker
agents' accepted Bash-escape residual (§7.4, #529) — opt-in detection of the
destructive-git and untracked-file shapes only, not prevention and not coverage
of tracked-file edits, consistent with the "reflex backstop, not a sandbox"
boundary above. That the hooks observe a dispatched subagent's Bash calls at
all is docs-verified, not measured (2.1.211 hooks doc: `agent_id` is "present
only when the hook fires inside a subagent call" — #529's redmr demanded this
provenance be on record; a live probe rides the #533/#530 smoke family).

**Latency / noise budget:** every registered PreToolUse Bash hook spawns one process
on EVERY Bash tool call (≤5s each); Write/Edit calls now also spawn the pointer guard.
A DISABLED guard exits from a stamp (#1234), with builtins only, before it parses
`config.toml` and before it reads stdin. Each of the four guards keeps one stamp per
guard and pin at `$(devagent_home)/state/hook-stamps/<key>.<pin>` (`<pin>` is the
`DEVAGENT_ACTIVE_PROJECT` pin, else `_pointer` or `_nopointer` by whether
`state/_active.toml` exists), holding the one line `<key> <pin> <on|off>
<write-epoch>`. A stamp answers only when it is strictly newer (`-nt`, so equal mtimes
fail) than both `config.toml` and `state/_active.toml`, its content names this guard
and pin byte for byte (so two pins that differ only in case, sharing one file on
NTFS, never cross-read), and its write time is neither in the future nor 600 s old or
more. "Off" exits at once; "on" (only while `config.toml` exists) runs the hook's body
without rewriting the stamp. Anything else takes the full path, which records its
start time before reading anything, decides exactly as before, writes the stamp to a
temp file, sets its mtime to the start minus 2 s and renames it into place, so an
edit made during the rebuild leaves the input newer than the stamp. The known gap: an
input put in place with an old mtime (`mv` of a prepared file, `cp -p`, `rsync -t`,
`tar x`, a sync tool), a clock stepped back, or clock skew over 2 s between the
filesystem and this host (network or synced homes) stays hidden for up to 600 s.
`/devagent:doctor` clears every stamp, which forces a rebuild. Tests reach the slow
path through the `DEVAGENT_TEST_HOOK_STAMP_SEAM` seam. A stale stamp costs the write's
two program starts (`touch`, `mv`) on each call within about 3 s of an input edit (the
rebuilt stamp's mtime, start − 2, is not yet newer than the edit), then once per guard
and pin per age bound.
Keep the stack small
(today: git-guard + active-pointer-guard + commit-guard on Bash; #457 may add more)
and each hook's MATCH path allocation-light (short-circuit before any
per-command subprocess like `git status`).

### 8.2 Gates under trust — #713

Under a trust policy (§3.8) with the project in scope, the policy alone
decides every gate: `push_mr`, `commit_devdoc`, `merge_to_all_prs`,
`merge_mr` and `file` are read from `policy.toml` through `permission_value`,
the one gate reader. A gate the policy closes denies at once
(`permission_gate: <gate> denied (trust policy)`) — nothing prompts, so
`DA_YES=1`, an interactive terminal, `DEVAGENT_PERMISSION_PUSH_MR`, `--yes` and
`config.toml` can never open it. `merge_mr` and `merge_to_all_prs` stay
separate gates; neither stands in for the other. `transition_issue` stays in
`config.toml`, and an in-scope project whose `transition_issue` is not `true`
is refused at its entry point (exit 9). `capture/file.sh` takes the policy's
`file` gate in place of `push_mr` and refuses `--yes` (exit 9).

Out of scope, or with no policy, the gates above behave exactly as described
in the rest of §8. One exception: with any policy on the host, in scope or
not, `capture/file.sh` files through the backend and repo configured for the
project that owns `DEVAGENT_DEVDOC_DIR` (the project its scope was decided
for), ignoring the `DEVAGENT_ISSUE_BACKEND*` and `DEVAGENT_REPO_*`
environment, so an unscoped devdoc cannot file onto a scoped repo. With any
policy on the host it also writes no blocked-by link: every dependency is filed
as text, and `--links-only` is refused (exit 9, `links-under-policy`; #1390).
With no policy and `DEVAGENT_ISSUE_BACKEND` unset, `capture/file.sh` takes the backend
from that same project's config, for every backend, and fills in each repo
variable and the backend dir that the environment leaves unset; an exported
value wins (#1009).

#### The statement of work, trusted comments and the human PASS (#953)

Under a trust policy with the project in scope, the **statement of work** of
an issue is its title, its body and its **trusted comments**. Pull renders
exactly that into `issue.md` (§9.3), hashes it into `<issue-dir>/sow_hash`
(§3.5), and judges a release against it. The rules live in
`scripts/lib/sow.py` (normalization, the recognizers, the hash, the trusted
set and the fold) and `scripts/lib/sow.sh` (pull's post-fetch reads, the
human PASS and the baseline). With trust off none of this runs, and pull is
byte-identical to before.

**Its own read.** After `issue-fields` (§9.1), pull reads `events`,
`events --kinds` and `comment-records` (§9.3.1) itself, in that order. It
never reuses the quarantine guard's earlier read (`_quarantine_events`), so
an edit that lands between the guard's read and the structured read is
visible here. The read fails when a verb exits non-zero, when a line does
not parse (a dropped line is a failed read, never a shorter one), or when the
`--kinds` table is empty. After a failed read no comment is rendered,
there is no human PASS, and the `sow_hash` rules below do not run. Whether
pull goes on is for the provenance decision (below, #716), which counts a
failed read as `unknown`: a failed `events` read quarantines in both modes,
and a failed `events --kinds` or `comment-records` read quarantines under
`provenance = "required"` and passes under `provenance = "optional"` only
on the reporter fallback.

**Trusted comments.** A comment is trusted only if all of these hold:

1. the post-fetch read succeeded;
2. it is plain: neither a widening comment nor a signature statement
   comment (below);
3. its author id passes `trust_grants` for `trusted_approvers` (§3.8; the
   single-identity rule included). `?`, a worker account and an id outside
   the actor charset are never granted;
4. it was never edited (an empty last-edited time in `comment-records`),
   or all of: `edited-comment` coverage is `full`; at least one
   `edited-comment` record names it; every such record's actor is granted;
   and its last-edited time is not later than the newest such record's.
   The two are separate reads (`events` first), so the times need not be
   equal: an earlier last-edited keeps the comment (every recorded edit's
   actor was checked), and a later one (an edit made after the `events`
   read, or one no record shows, whose editor was never checked) drops it. GitHub's collector itself refuses a comment whose
   `lastEditedAt` is later than its newest edit.

Absence is not evidence. With `edited-comment` coverage other than `full`,
every edited comment is untrusted: on GitLab (editor `?`) and JIRA (last edit
only), only never-edited comments can be trusted. Rendering needs no
deletion coverage, because a deleted comment is not returned. Every other
comment is counted, not rendered (§9.3).

**Trusted comments are part of the statement of work.** This is the design,
not a side effect. An approver's comment posted after the approval is a
change at or after the effective approval, so the next pull fails the
provenance rule `unedited` (`fail:comment-new`, the provenance decision
below) and quarantines, an issue in work included. An approver then
approves again: by releasing that quarantine, which is an approval at its
own time, or, before a pull has quarantined the issue, by removing and
re-applying the approval label. The first pull that passes after the new
approval opens a revision when the active block's `draft` row is `[x]`,
because the comment changed the hash (the in-work release below). An
approver's comment posted after a release is a change at or after the
anchor, so it voids that release (the fold below): the human PASS no
longer holds, so the floor's checks apply in full again, and the release,
as an approval, fails `unedited` in the same way. Approvers should comment
before approving.

**The hash domain depends on the trust policy.** Which comments are trusted
depends on `trusted_approvers` and on the backend's `edited-comment`
coverage. Adding or removing an approver can change H' for an in-work issue
that holds that account's comments; the next pull then revises it or marks
it STUCK, as for any other change to the statement of work.

**Normalization.** It is applied once, to raw text: to the title, the body
and each trusted comment body as the tracker returned them. Phase-two
signatures (#720, #939) reuse it.

- one leading BOM (U+FEFF) is dropped;
- CRLF, then every lone CR, becomes LF (so CR CR LF is two LFs);
- trailing U+0020 and U+0009 are stripped from every line. Lines split at
  LF only: U+000C, U+0085, U+2028 and U+2029 are not line ends here, and no
  other whitespace is stripped;
- trailing LFs at the end of the text are dropped;
- the title is then also stripped of leading and trailing U+0020, U+0009
  and LF.

It is not idempotent: only one leading BOM is dropped, so a text that starts
with two loses one per pass. Every caller therefore hands it raw text exactly
once.

**The recognizers.** Both read the normalized comment body, and both look at
its first line that is not empty after normalization. A line of only spaces
and tabs is empty after normalization; a line holding only
U+000B, U+000C or U+00A0 is not, so it is that first line, and the comment
is plain. Both
match a prefix only, and both are shared helpers (`sow.py kind`).

- **Widening comment** (#718 owns what follows the prefix, and who may
  widen): that line begins at column 1 with the exact, case-sensitive bytes
  `devagent-scope:`. `Devagent-scope: x` and ` devagent-scope: x` are plain.
- **Signature statement comment** (#939 and #976 own the statement formats,
  #720 extracts them, #940 frames them to match): that line is exactly
  ```` ``` ```` or exactly `{noformat}`, and the line directly after it
  begins at column 1 with the exact, case-sensitive bytes `devagent-sig v1`
  or `devagent-release v1`. A fence line ```` ```text ````, or a next line
  ` devagent-sig v1` or `Devagent-sig v1`, is plain.

Widening and statement comments are outside the statement of work, whoever
wrote them: they are never rendered and never hashed, and the fold skips
them in its edit and new-comment rows. A widening comment by an account
that is not a trusted approver widens nothing.

**The hash.** The statement-of-work hash is the sha256, as 64 lowercase hex
digits, of one canonical JSON document with these keys, sorted:

- `body`: the normalized raw body from `issue-fields`;
- `comments`: one `{"id":<id>,"sha256":<hex>}` object per trusted comment,
  ordered by id compared as strings (code point order: `"100"` before
  `"20"`). The id is a JSON string; `sha256` is the lowercase hex sha256 of
  the UTF-8 bytes of the normalized comment body;
- `key`: the canonical key (`canonical_key`, `scripts/lib/trust_policy.py`),
  not normalized;
- `title`: the normalized raw title from `issue-fields`.

The encoding is UTF-8 with no insignificant whitespace (no space after `:`
or `,`), and keys are sorted at both levels. Strings are escaped exactly so
(RFC 8785):

- `"` as `\"` and `\` as `\\`;
- U+0008, U+0009, U+000A, U+000C and U+000D as `\b`, `\t`, `\n`, `\f` and
  `\r`;
- every other code point below U+0020 as `\u00xx`, with lowercase hex;
- everything else, `/`, U+007F and all non-ASCII included, as its literal
  UTF-8 bytes.

State, labels, author, URL, created date, untrusted comments, widening
comments and signature statement comments are outside the domain. The
ship-time drift check (#718) uses the same domain.

**The known answer.** `tests/test_sow.py` pins it. The key is
`github:github.com/acme/widgets#7`. The raw title is ` Fix the "widget"`
followed by a TAB. The raw body is a BOM, `Line one`, TAB, `with tab`, two
spaces, CR LF, `café \ path`, CR LF, CR LF. There are two trusted comments:
id `20` with body `second` LF, and id `100` with body `first`, a space, CR
LF. The canonical document is these 304 bytes, one line (`é` is its two
UTF-8 bytes):

```json
{"body":"Line one\twith tab\ncafé \\ path","comments":[{"id":"100","sha256":"a7937b64b8caa58f03721bb6bacf5c78cb235febe0e70b1b84cd99541461a08e"},{"id":"20","sha256":"16367aacb67a4a017c8da8ab95682ccb390863780f7114dda0a0e0c55644c7c4"}],"key":"github:github.com/acme/widgets#7","title":"Fix the \"widget\""}
```

Its sha256 is
`f94bfa489b70ed54bcd4c43e292cebb28c359c0b645572d88a29b104a38277d6`. With
no trusted comment the array is empty, `"comments":[]`; for the same key,
title `T` and body `B` the document is:

```json
{"body":"B","comments":[],"key":"github:github.com/acme/widgets#7","title":"T"}
```

**The human PASS (D19).** A release by a trusted approver holds across pulls
and hosts until the released text changes. Its anchor is
`quarantine_state`'s fifth field (`scripts/lib/quarantine.sh`): the time of
the earliest removal of the quarantine label, strictly after the latest
quarantine, whose actor passes `trust_grants` for `trusted_approvers`; `?`
when the state is not `released`. The anchor is that removal's time, never
the quarantine's. `quarantine_state` reads pull's own post-fetch `events`.

`quarantine_state`'s sixth field is the same removal's actor id, the
releaser (#716); `?` when the state is not `released`. The human PASS does
not read it: the anchor is still the fifth field, and no decision of the
guard or of the PASS depends on the sixth. `sow_human_pass` publishes the
two fields as `SOW_RELEASE_TIME` and `SOW_RELEASE_ACTOR`, for the reader that
counts the release as an approval (the provenance decision, below). Both are set when this pull's own
`events` show `released` with a time and an actor id, whether or not the
fold below holds and even when a later post-fetch read failed. Both are
empty when the state is `held` or `none`, when the release has no time, and
when the `events` read failed. The pair is what `quarantine_state` printed
for this read: it is never the guard's earlier read, and no reader derives
the release a second time.

The human PASS holds when the post-fetch read succeeded, the state is
`released` with a time in the fifth field, and the **fold** holds: nothing
in the statement of work changed at or after the anchor. A same-second
change counts as after. The fold is #716's "unedited since" rule, anchored
at the release; it is a shared helper (`sow.py fold`, `sow_unedited_since`),
and its comment rows take their own anchor, which defaults to the release's,
so #977 can substitute one. It needs edit times, not editors:

| change at or after the anchor | evidence | GitHub | GitLab, JIRA |
|---|---|---|---|
| title or body edit | `edited-title` / `edited-body` record time | yes | yes |
| edit to a comment whose author passes the predicate | `comment-records` last-edited | yes | yes (JIRA's last edit is enough) |
| new comment whose author passes the predicate | `comment-records` created | yes | yes |
| deletion of a comment whose author passes the predicate | `deleted-comment` record, detail `? <deleted author id or ?>` | yes (but see self-deletion below) | no deletion kind: residual |

In the suite the GitLab and JIRA legs are stubs until #900, which owns them.

- The deletion row applies wherever `events --kinds` lists
  `deleted-comment`, not by backend name, so #900 picks it up without an
  edit here.
- Widening and statement comments are skipped in the edit and new-comment
  rows. A deletion record does not say which comment it was, so every
  deletion counts whose deleted author passes the predicate, is `?`, or is
  missing.
- GitHub's `deleted-comment` coverage is `detail-unknown`: the comment id is
  unknown, and the deleted author's id comes from the timeline
  `CommentDeletedEvent` (§9.3.1). `trust_grants` refuses `?`, so the fold
  checks for `?` itself.
- No set of comment ids from the release time is stored or compared: the
  human PASS reads no local state, so it holds on a host that never saw the
  quarantine.

There is no human PASS when the post-fetch read failed, when
`events --kinds` lists no `edited-title` or no `edited-body` (any listed
coverage is enough, because every record carries its time), or when any row
shows a change at or after the anchor.
When a release stands that the PASS does not honour, `sow_human_pass`
leaves the reason in `SOW_PASS_WHY` (`read`, `undated`, `void <row>`,
`unchecked`), and on a QUARANTINE verdict pull prints
`trust: a release by a trusted approver is not honoured: <reason>` in fixed words before
the quarantine refusal, so a released issue that quarantines again says
why.

**How it applies.** #714's verdict seam still lets no source turn another
source's QUARANTINE into PASS. Instead, the checks that consult the human
PASS do not quarantine when it holds: the floor's `steering` and `size`
checks (each prints its waived line, §9.3) and the screen (#717), which
makes no call and records `SKIPPED human-pass`. The test seam's token
`screen` consults it the same way; every other seam token (`operator`,
`provenance`…) does not. `chars` (#923) and every provenance rule (token
`provenance`, #716) never consult it. Only the quarantine is waived:
unlisted steering is still never applied, so a released `tier: oneshot`
passes pull and scaffolds the standard checklist (§9.3).

**Residuals.** The issue states two, the fold has a third, and the render a fourth.

- On GitLab and JIRA, which have no deletion kind, a trusted comment
  deleted after the release is not seen by the human PASS.
- It is unmeasured whether GitHub records a `CommentDeletedEvent` when an
  author deletes their own comment (the UI shows a deletion line mainly for
  moderator deletions). If it does not, an approver's self-deletion on GitHub
  is the same residual.
- In both cases the hash still catches the deletion: it covers the trusted
  comments' ids, so an issue past its plan is revised by the in-work release
  below, and #718's ship-time drift check sees the change.
- A granted plain comment that is edited after the release into
  widening or signature form leaves the fold holding: the fold reads each comment's kind
  from its current text, and skips that kind in its edit row. The edit
  removes text from the statement of work rather than adding any, and for an
  issue in work the hash moves, so the in-work release below catches it.
- The body can imitate a trusted comment: an issue author can write the
  `## Comments (` trailer and a `### @<approver id> · <date> · comment <id>`
  heading into the body, and `issue.md` then shows a block no approver wrote,
  byte for byte the shape of a genuine one. The hash and the human PASS are
  not fooled (they read the comment records, not `issue.md`), and the body
  is gated as body text. What remains is a reader of `issue.md` taking the
  block for an approver's. Pull flags it: a body line shaped like the section
  prints and logs a fixed-words note after PASS (§9.3), so the checklist log
  records it for the steps that read `issue.md`.

**The baseline and the in-work release.** `<issue-dir>/sow_hash` (§3.5)
holds H, the hash the current plan was built from. H' is the hash of the
text this pull passed. The terms:

- the current revision N is the number of the last `## Revision N` heading
  in `checklist.md` (1 when there is none), the block every checklist reader
  treats as active. The state's `revision` key is not the source, because a
  re-pull of an operator-parked issue resets it;
- the anchor row is the active block's `draft` row, or, when it has none,
  its `implement` row (the oneshot template, including a block retiered to
  it).

The rules run on every pull under trust that reached PASS (on the floor or
under the human PASS), after the promote block and its parked-flag cleanup,
and before the next-step hint: the promote can reset the state's
`revision`, which `revise.sh` reads. The first rule that matches applies:

0. **The read failed.** The post-fetch read failed, so H' lacks the trusted
   comments. Since #716 a pull reaches PASS this way only under
   `provenance = "optional"`, when `events` was read and the reporter
   fallback passed (below): a failed `events` read quarantines in both
   modes, and under `provenance = "required"` every failed read does. No
   other rule runs. An existing `sow_hash` is left alone; pull
   logs and prints
   `trust: sow_hash was not checked: the post-fetch read failed; the next pull with a working read checks it`.
   With no `sow_hash`, the pull that scaffolded the checklist writes H': the
   plan will be built from the text it promoted, so a comment that a later
   working pull adds revises that plan (rules 4 to 6) instead of entering the
   baseline unseen. It logs and prints
   `trust: the post-fetch read failed; sow_hash records the text this pull passed, with no trusted comment, as the plan baseline`.
   Any other pull with no `sow_hash` (an issue pulled before #953, or one
   whose file was deleted) writes none, and logs and prints
   `trust: sow_hash was not written: the post-fetch read failed; the next pull with a working read writes it`;
   that next pull takes rule 2. This departs from the issue's "every pull
   that reaches PASS runs these steps": a transient read failure must not
   reopen work (operator decision in the plan).
1. **No current step.** Every row of the active block is `[x]` or `[-]`.
   `sow_hash` is left alone. When H' differs, pull logs
   `statement of work changed after the work finished (sow_hash <old> -> <new>); not reopened`
   (`<old>` is `none` when there is no file), once: a later pull that meets
   the same two hashes prints the line but logs nothing new. Finished work
   is not reopened.
2. **No baseline yet.** `sow_hash` is absent, as on every issue pulled
   before #953: pull writes H' and does nothing else.
3. **Unchanged.** H' equals H: nothing happens.
4. **Plan not built yet.** The anchor is `draft` at `[ ]` or `[~]` (a draft
   that has not finished re-runs from `issue.md`), or `implement` at `[ ]`
   (nothing has acted on the text). Pull sets the state's `revision` to N,
   finishes a `revise.sh` state write that an earlier pull lost (when
   `revisions/r<N-1>/comments.md` holds the change line and
   `pending_comments_file` is unset), and writes H'.
5. **In-work release.** The anchor is `draft` at `[x]`. Each step runs only
   after the one before succeeds:
   1. it sets the state's `revision` to N;
   2. it appends the change line,
      `statement of work changed since the plan (sow_hash <old> -> <new>)`,
      to `revisions/r<N>/comments.md`, creating the file when absent. It
      never replaces the file, so MR comments already fetched there stay
      above the line, and a retry does not append the line twice;
   3. it runs `scripts/revise.sh <project> <issue> --no-chain` (stdout to
      stderr, so pull's stdout stays `pulled <id>`), which opens
      `## Revision N+1` and `revisions/r<N+1>/` and sets
      `pending_comments_file` to `revisions/r<N>/comments.md`. Draft reads
      that whole file as reviewer feedback. `revise.sh` itself is unchanged;
   4. it writes H' to `sow_hash`.
6. **STUCK.** In every other case (the anchor is `draft` at `[-]`, `[!]`,
   `[?]` or `[P]`; `implement` at anything but `[ ]`; or the block has
   neither row) pull runs `stuck.sh` pinned to the pulled issue
   (`DEVAGENT_ACTIVE_ISSUE=<issue>`), with the change line as the reason. It
   does not revise, and `sow_hash` is kept. A skipped or blocked draft must
   not quietly rebase the baseline that #718 compares against, and oneshot's
   implement acts on the issue body directly. `stuck.sh` marks the
   current step `[!]`, and `/devagent:unstuck` flips that step back to
   `[~]`, or to `[ ]` with `--pending`; it changes only the current step.
   So the next pull marks the issue STUCK again unless the anchor row now
   matches rule 4 (`draft` at `[ ]` or `[~]`, or oneshot's `implement` at
   `[ ]`), and then it takes rule 4 and accepts the new text as the
   baseline. That is so when the stuck row was the anchor row itself: a
   `draft` that was the current step at `[!]`, `[?]` or `[P]`, cleared
   to `[~]` or `[ ]`, or oneshot's `implement` at `[~]`, cleared with
   `--pending` to `[ ]`. Otherwise (`draft` at `[-]`, or oneshot's
   `implement` at `[x]`, where the stuck row is a later step) the operator,
   after `/devagent:unstuck`, either starts a fresh plan
   (`/devagent:revise <project> --retier standard`, whose new block's
   `draft` row is `[ ]`, so the next pull takes rule 4) or deletes
   `sow_hash` to accept the new text as the baseline (rule 2).

**A STUCK that already stands holds rules 5 and 6.** When `<issue-dir>/STUCK`
exists (the operator's own, or rule 6's from an earlier pull), a change that
would take rule 5 or 6 opens no revision and does not run `stuck.sh` again:
`sow_hash` is kept, the STUCK file and its reason are left as they are, and
pull prints
`statement of work changed since the plan (sow_hash <old> -> <new>); not applied while the issue is STUCK: the first pull after /devagent:unstuck applies it`,
logging it once. A STUCK is the operator's stop sign, and a revision's new
block would carry no `[!]` row, so rule 5 would otherwise let `next` walk
past it. Rule 4 still applies: no plan exists yet to protect.

When a step after the promote fails (`revise.sh` or `stuck.sh` exits
non-zero, or the change line, the state or `sow_hash` cannot be written), pull
stops with exit 10 (try later), naming the in-work release. The text is already promoted,
`sow_hash` is unchanged, and the next pull retries; every step is safe to
repeat. A `sow_hash` that is not one line of 64 lowercase hex digits is
checked once the verdict passes and before the promote, whatever the
issue's state, and dies with nothing written (exit 1).

#### The provenance decision (#716)

Under a trust policy with the project in scope, every pull decides from the
tracker's history alone, with no model, whether a trusted approver approved
the statement of work it just read. A ticket whose history does not show
that is quarantined with the token `provenance`. The rules are a pure fold,
`scripts/lib/provenance.py`, over the files the post-fetch read staged
(§3.3). It makes no backend call and reads no clock, so the same files give
the same answer. `scripts/lib/provenance.sh` (`provenance_decide`) is its
caller: it hands the fold the policy's keys (§3.8), how far the read got
and the release, asks `trust_grants` which actors pass, and takes back one
record line. Pull runs it after the human PASS and before the render (which
deletes the staged reads), on every pull, whatever the floor will say. With
trust off none of this runs.

**The effective approval.** Records are ordered by time, then seq (`?`
lowest), then file order. A candidate is a `labeled` record
(`approval.kind = "label"`) or a `transitioned` record (`"status"`) whose
id is `approval.id` and whose actor passes `trust_grants` for
`trusted_approvers`. Ids are compared, never names, and times are the
tracker's. A candidate is revoked by an `unlabeled` of the approval label,
by anyone, or by a `transitioned` into a status that `revoking` lists, at
or after it. The effective approval is the latest candidate left. A record
whose actor is `?` is never a candidate.

- **The release is a candidate.** A release of the quarantine by a trusted
  approver approves the text current at the release, at the release's own
  time, whichever check quarantined the issue (a floor quarantine
  included). The release is `quarantine_state`'s, sixth field included:
  the fold takes the time and the releaser's id that `sow_human_pass`
  published (above), and nothing derives a release a second time. It is
  revoked like any other candidate. It also does not count when the latest
  `transitioned` before it went into a `revoking` status.
- **Who approves.** `trust_grants` is the only predicate (§3.8). `?`, the
  literal `whoami` and an id outside the actor charset are never asked
  about. With `single_identity = false`, this session's account, another
  worker and an unlisted bot never approve. With
  `single_identity = true` and an empty `required_hardening`, a worker that
  `trusted_approvers` also lists does approve, as its release already
  counts. A bot, app or customer account passes only when it is listed,
  and listing an automation account hands approval to whatever triggers
  it.
- **The worker's status move.** Only a move into a `revoking` status
  revokes. The worker's own move out of the approval status
  (`on_draft_start`, which pull fires with its claim) revokes nothing. So
  the status `on_draft_start` moves an issue into must not be listed in
  `revoking`: listed there, it would turn every claimed issue into `fail
  approval`. The claim label (below) is no status and revokes nothing.

**The rules.** Every rule is judged and named in the record, in this
order:

| Rule | `pass` | `fail` |
|---|---|---|
| `approval` | an effective approval exists | none exists, and no unrevoked approval record or release has the actor `?` |
| `unedited` | the fold above ("unedited since") holds, anchored at the effective approval | a row shows a change at or after it: `fail:title`, `fail:body`, `fail:comment-edit`, `fail:comment-new` or `fail:comment-deleted` |
| `independence` | the approver is the actor of no `created` record, and of no `edited-title` or `edited-body` record before the approval | it is one of them |
| `reporter` | every `created` actor passes `trust_grants` for `trusted_reporters` | one does not |
| `steering` | no `labeled` record at or after the approval has a name starting `tier:` | one has |

- `independence` runs only with `approver_not_author = true` (the default)
  and `reporter` only with `require_trusted_reporter = true`, or as the
  fallback below. A rule that is off prints `off` however far the read got.
- `unedited`, `independence` and `steering` start at an approval. With no
  effective approval they are `na`.
- `independence` is meant to bite. An approver who created the issue, or
  who edited its title or body and then approves or releases it, fails: a
  second approver is needed.
- `steering` reads the name part of each `labeled` record. Body keys need
  no rule: `unedited` covers the body, so the keys present now were present
  at the approval. "After" is judged against the effective approval, a
  release included.

**Ties resolve against authority.** Times have one-second resolution, and a
same-second pair of records can be unordered (§9.3.1). So every comparison
with the effective approval is "at or after": an edit, a revocation and a
`tier:*` label in the approval's own second all count as after it,
whatever their seq. Seq only orders candidates among themselves, and a
record never revokes itself. Two consequences for an operator: a `tier:*`
label applied in the same action as the approval label fails `steering`,
so steering labels go on first; and an approval label with a name that
starts `tier:` fails `steering` against itself.

**Absence is not evidence.** A rule that cannot be judged is `unknown`,
never `pass`. The record's `cause` is `-` unless the result is `unknown`:
a `fail` result prints `cause=-` even when another rule printed `unknown`.
When the result is `unknown`, `cause` says why, for the first unknown rule
in the order above:

| Cause | The rule is unknown because |
|---|---|
| `read` | a post-fetch read failed (below) |
| `history` | the history holds no record |
| `created` | the history holds records, but no `created` one |
| `coverage` | `events --kinds` does not list a kind the rule needs as `full` |
| `actor` | a record the rule turns on has the actor `?` |

The kinds that must be `full`: for `approval`, `labeled` and `unlabeled`
under a label approval, and `transitioned` under a status approval or a
non-empty `revoking`; for `independence`, `created`, `edited-title` and
`edited-body`; for `reporter`, `created`; for `steering`, `labeled`.
`unedited` needs `edited-title` and `edited-body` listed, at any coverage,
as the human PASS does.

**The result.** It is `fail` if any rule fails, else `unknown` if any is
unknown, else `pass`. `pass` is PASS. `fail` is QUARANTINE, and no mode
rescues it. `unknown` is QUARANTINE under `provenance = "required"`, the
default. Under `provenance = "optional"` the fold runs the reporter rule,
whatever `require_trusted_reporter` says, and the record ends
`fallback=reporter`: the verdict is PASS only when `reporter=pass`, and the
result word stays `unknown`. An unknown never passes outright.

**A failed post-fetch read.** `SOW_READ` says how far the read got, and the
fold opens only what was read:

| The read that failed | What is still judged | `required` | `optional` |
|---|---|---|---|
| `events` | nothing: `approval` is unknown, and so is the fallback's `reporter` | QUARANTINE | QUARANTINE |
| `events --kinds` | what the events show: the effective approval is named, every fail a record shows is a fail, and `reporter` is judged with no coverage check. `approval`, and whatever else needs coverage, is unknown | QUARANTINE | the fallback decides (PASS when `reporter=pass`), unless a rule fails |
| `comment-records` | everything but the comment rows of `unedited`, which are unknown | QUARANTINE | the fallback decides, unless a rule fails |

Two things follow under `optional`. After a failed `comment-records` read
a deleted comment that `events` shows is unknown, not a fail, because the
comment rows are not judged. After a failed `events --kinds` read the
creator passes `reporter` without the check that `created` is reported in
full.

So a failed `events` read quarantines in both modes, and #953's "a failed
post-fetch read does not stop pull" now holds only under `optional`, with
`events` read and a creator in `trusted_reporters`. A pull that quarantines
on a failed read also prints the read's own line (`commands/pull.md`),
since `cause=read` does not name the verb.

When the decision cannot be made at all, pull fails closed. `jq` or
`python3` failing, a file that cannot be written, a staged read the fold
refuses as malformed, or a fold that prints anything but one line of the
grammar all end the same way: pull dies with
`the provenance of <repo>#<num> could not be decided (exit <rc>); nothing was written`
(exit 1), and no verdict is guessed.

**The record.** The fold prints one line of a fixed grammar: `RECORD_RE`
in `provenance.py`, of which `PROV_RECORD_RE` in `provenance.sh` is a copy
that `tests/provenance-lib.bats` holds equal, byte for byte.

```
<PASS|QUARANTINE> <pass|fail|unknown> approval=<v> unedited=<v> independence=<v> reporter=<v> steering=<v> via=<label|status|release|-> at=<time|-> by=<id|?|-> cause=<cause|-> mode=<required|optional>[ fallback=reporter]
```

`via`, `at` and `by` name the effective approval, and are `-` without one.
The line holds only fixed words, a tracker time and an account id of
`[A-Za-z0-9:._-]+` (an approver id outside that set is written `by=?`), so
pull may print it before PASS. Pull prints it on stderr as
`trust: provenance` followed by the record, and logs the same line to the checklist: after
PASS, directly after the policy's run record; on a provenance QUARANTINE,
before the refusal, and in the log when the issue is in work. Three
records, as pull prints them: a failed `events` read; a failed
`events --kinds` read passed on the fallback; and the recorded history of
mtibbits/devagent#66 (replayed in `tests/provenance-lib.bats`), whose
approver opened the issue and edited its body after labeling it:

- `trust: provenance QUARANTINE unknown approval=unknown unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=read mode=required`
- `trust: provenance PASS unknown approval=unknown unedited=unknown independence=unknown reporter=pass steering=unknown via=label at=2026-11-02T10:10:00Z by=2002 cause=read mode=optional fallback=reporter`
- `trust: provenance QUARANTINE fail approval=pass unedited=fail:body independence=fail reporter=off steering=pass via=label at=2026-06-09T22:11:16Z by=894144 cause=- mode=required`

**The verdict and the detail.** `_quarantine_src_provenance` is
`quarantine_verdict`'s second source, after the floor and before the seam
and every later source. It reads the decision pull already made: `PASS`
prints nothing, `QUARANTINE` prints the token `provenance`, and an in-scope
caller that made no decision gets no verdict, never a PASS. It never
consults the human PASS, because the fold has already weighed the release,
as a candidate.

A provenance quarantine carries a detail that names the first deciding
rule: `provenance <fail|unknown> <rule>[ <cause>]`. `<rule>` is the first
rule, in the order above, whose value starts with the result word, and
`<cause>` is the record's cause, added to an `unknown`. It is the second
form of `QUARANTINE_DETAIL_RE` (§9.3), written to the marker's line 5 and
shown by `quarantine_print`. Before work starts the marker is the only
file a quarantine leaves, so the detail is what outlives the session's
stderr. A reader that does not know a detail's form drops it.

The floor still comes first. When a floor check quarantines, the marker
carries the floor's token and no provenance detail; a provenance
QUARANTINE of the same pull is then on stderr, and in the checklist log
when the issue is in work, and nowhere else. `commands/pull.md` lists, for
each detail, whether an approver's release ends the quarantine or what
must change first.

**Residuals.**

- **A renamed label.** `steering` reads the label name each `labeled`
  record carries; whether GitHub reports the name at event time is
  unverified (§9.3.1). Either way an account with write access to the repo
  can rename a label already on the issue to a `tier:*` name, and no
  record shows it. `allowed_steering` bounds it: the floor and the scaffold
  still pass and apply only listed values.
- **A removed steering label.** `steering` fails a `tier:*` label applied
  at or after the approval, not one removed then. An account that can
  unlabel can strip an approver's `tier:*` choice after approval, and no
  rule shows it. The bound is that of `allowed_steering`: the issue then
  takes the operator's configured default.
- **A release is matched by label name.** The approval is compared by
  id, but a release is a removal of the quarantine label, which
  `quarantine_state` finds by its name. If GitHub reports a label's
  current name rather than its name at event time (unverified, §9.3.1), an
  account with write access to the repo can rename the real quarantine
  label away, then rename a label an approver once removed from the issue
  to the quarantine label's name; that removal then reads as a release,
  and so as an approval of the text as it stood. Nothing like
  `allowed_steering` bounds this: until the release path matches the label
  by id, keep label-edit rights to accounts the approvers trust.
- **Clock skew.** On GitHub the label, status and title records come from
  the REST API, and the `created` record and the body and comment edits
  from GraphQL (§9.3.1). The fold compares their times as given. A same-second
  tie counts against authority, but a skew between the two clocks wider
  than that is not seen.
- **Deletions.** GitLab and JIRA have no deletion kind, so a trusted
  comment deleted before the first pull is invisible. After the first PASS
  the hash covers the trusted comments' ids, so #718's ship-time drift check
  catches a later one. An author's own deletion on GitHub stays #953's
  unmeasured residual (above).
- **Other trackers.** GitHub is the one backend with the `events` verbs.
  The status approval, `revoking` and the JIRA-shaped kinds are exercised
  against stubs until #900.

#### The claim at pull (#719)

Two workers on one queue can pull the same issue at the same time. Under a trust
policy in scope, `pull` therefore claims the issue on the tracker and goes on only when
the tracker's own history names this worker as the holder. `scripts/lib/claim.sh`
holds the rules. With no policy, or out of scope, none of this runs.

**The holder.** The claim is the policy's `claim` label. The holder is read from the
`labeled` and `unlabeled` records of that label (§9.3.1), ordered by time, then by
numeric seq:

- The first `labeled` record decides. By an account in `worker_identities`, it makes
  that account the holder, and any later one changes nothing. By anyone else, it makes
  no holder, and neither does a later one until the label is removed: that account may
  be a worker in another host's policy.
- An `unlabeled` record ends the hold when its actor is the holder, or passes
  `trust_grants` for `trusted_approvers`. A removal by another worker or by an outsider
  changes nothing.
- Records of one second that no seq orders (a `?`, or two equal seqs) are judged as
  one group. When every order of the group gives the same holder, that is the holder;
  otherwise the claim is `ambiguous` and refuses every worker, until an approver
  removes the label in a later second.
- No holder while the label is on the issue is `unowned`: a person put it there, or a
  worker that the policy no longer lists. It refuses too. GitHub writes no second
  `labeled` record for a label an issue already carries, so no worker could ever
  become its holder. A person frees the issue by removing the label.

**Before the fetch.** `claim_pull_guard` runs right after the quarantine guard, on the
same `events` read. It exits `held` (8) with the fixed message and writes nothing when
the issue is closed, held by another worker, `ambiguous` or `unowned`, or assigned to
another account in `worker_identities`; and, unless this worker is already the holder,
when the issue is in one of the policy's `later_stages`. A held issue that a person
assigns to another worker therefore refuses both, until a person resolves it. An assignment to a person does
not hold an issue, and assignments count only where `events --kinds` declares `assigned`
and `unassigned` both `full`. Before a claim is written, the label is looked up on the
tracker.

**The claim.** `claim_take` runs after the verdict and before `issue.md` is written.
An issue this worker already holds is kept, with no write. Otherwise it writes the
reserved stage `claim` (§9.1), then fires `on_draft_start` as a courtesy to people who
read the board, unless the issue has a `checklist.md` already (work on it has begun, and the
move would take it back from a later stage), then reads `events` up to `CLAIM_VERIFY_READS` (6) times,
`CLAIM_VERIFY_WAIT` (2) seconds apart, until this worker shows as the holder. A read
that shows another holder, or `ambiguous`, exits 8 at once. The loser's label write is
left alone: it changes nothing, and a removal by a loser would not count. Both workers
read one history, so they agree on the holder, and a later pull by either gives the same
answer.

`fork_only` skips only the courtesy, where it would touch the upstream tracker. It does
not stop the claim label: without it two workers would not see each other.

**Exits.** 8: held elsewhere. 9, always before the fetch: the policy names no `claim`,
the label is also one of the project's stage labels (a transition removes the other
stages' labels, so the worker's own `on_ship` would end its claim), the label is not on
the tracker, or the backend cannot look a label up. A pull refused after a quarantine's
release has removed the `QUARANTINE` marker; the state file's `[released]` entry (§3.3) makes the
next pull restore the issue's context. 10: the claim
could not be written, the history could not be read, or the record did not show in any
read. An exit 10 can leave the claim on the issue; the next pull finds it and keeps it.

**The record.** A pull that passes prints and logs
`trust: claim <key> holder=<backend>:<id> seq=<seq> <written|kept>` and sets the issue's
`[claims]` entry (§3.3).

**Limits.**

- Every host whose workers share a queue must carry the same `worker_identities`,
  `trusted_approvers`, `claim` and `later_stages`. Hosts whose worker lists differ
  refuse each other's claims as `unowned`, as long as nobody removes the label: any removal
  frees an unowned issue, and such hosts can then read different holders. Hosts whose `claim` differs do not see each
  other's claims at all, and both can work one issue.
- The label is matched by name. GitHub's older records keep the name the label had when
  they were written, so renaming the claim label, or giving the policy another one,
  hides every claim made before it. Change it only when no issue is claimed.
- "Closed" is read from records shaped like GitHub's (`transitioned … closed`). On a
  tracker with statuses, list the closing ones in `later_stages`.
- The read-back is a number of reads, not a promise about time. A tracker that shows the
  worker's own record later than that costs a retry.
- The rule needs the tracker to show an earlier record no later than a later one. That
  was measured on GitHub (ten races between two writes by one account in one repository),
  and GitHub does not promise it.
- An issue pulled from a source outside the policy's `scopes`, on a project whose other
  source is in scope, is claimed on its own tracker, as it is quarantined there.
- Account ids belong to one host. Two GitHub hosts do not share them.

## 9. Backend abstraction

Two separate backend dimensions per project:

- **Issue source** — where tickets live: GitHub, GitLab, JIRA, a folder
  of `<N>.md` files on disk (#1009), or a custom in-house tracker.
- **Code source** — where branches push and MRs file. Often the same
  as issue source; diverges when issues live in JIRA but code lives
  in GitHub/GitLab. The local code backend (`local`, #1016) has no
  forge: git alone, in the project's source repo.

### 9.1 Issue backend contract (`scripts/issue/<backend>.sh`)

```
fetch        <repo> <num>                                  → markdown to stdout
create       <repo> <title> <body-file> [--label X]…       → new <num> to stdout
transition   <repo> <num> <semantic-stage> [--project <name>]  → exit 0 on success
state        <repo> <num>                                  → backend state to stdout
comment-list <repo> <num>                                  → markdown to stdout
state-list   <repo>                                        → "<id>\t<class>" lines (MAY)
issue-list   <repo>                                        → JSON Lines records (MAY)
state-exists <repo> <state-name>                           → exit 0 present / 4 absent (MAY)
state-class  <repo> <num>                                  → "<class>\t<reason>" (MAY)
events       <repo> <num> | --kinds <repo>                 → records, or "<kind>\t<coverage>" lines (MAY)
comment-records <repo> <num>                               → one record per comment (MAY)
whoami       <repo>                                        → the credential's account id (MAY)
issue-fields <repo> <num>                                  → one JSON object of the issue's fields (MAY)
repo-owner   <repo>                                        → "<owner-id>\t<owner-login>" (MAY; #966)
post-comment <repo> <num> --project <name> (--issue <issue-dir-name> | --capture <slug>) --file <post> --review <record>
                                                           → the new comment's URL (MAY; #966, GitHub only)
issue-body   <repo> <num>                                  → the issue's body, byte for byte (MAY; #967, GitHub only)
edit-body    <repo> <num> --project <name> --issue <issue-dir-name> --file <body> --base <base> --review <record>
                                                           → the issue's URL (MAY; #967, GitHub only)
link-blocked-by   <repo> <num> <blocker>                   → nothing (MAY; #1390, GitHub and disk)
viewer-permission <repo>                                   → the account's permission word (MAY; #1390, GitHub only)
```

`events`, `comment-records` and `whoami` (#712) are optional and read-only:
who changed an issue and when, its comments with ids that match the event
records, and the configured credential's own account on the repository's
host. Their record shapes are §9.3.1. With trust off the only caller is the
leak gate (`scripts/lib/post-gate.sh`, #966), whose tracker check asks
`whoami` to compare a repository owner's id with the account's before a post;
its `whoami` call is on the allow-list of `tests/events-trust-off.bats`, the
census test that keeps every other caller out. `repo-owner` and
`post-comment` are that gate's two verbs, under "Leak gate" at the end of
this section, with `issue-body` and `edit-body` (#967), the read and the gated
write of an issue body edit. A caller reads exit 78 or 2 as "unsupported";
a backend that implements them never answers 2, and exits:

| exit | meaning |
|---|---|
| 0 | complete output |
| 1 | bad arguments; a bare `OWNER/REPO` while `GH_HOST` names another host; a failed call of `events` or `comment-records` (network, HTTP 401/403, a GraphQL `errors` answer, which `gh` exits 1 on) |
| 3 | `whoami` only (#713): a definitive refusal — not logged in, HTTP 401, or any status other than 200 (another 4xx, a 1xx/3xx, a non-200 2xx, or a 200 with a non-zero `gh` exit) except a rate-limited 403 |
| 5 | a malformed page, record or timestamp; a failed cross-check; a non-total join, including one from an issue that changed while it was being read (re-run); a page walk that does not end; `whoami` naming no user |
| 75 | `whoami` only (#713): the call could not run — no HTTP status (network, DNS, timeout), HTTP 5xx, 429, or 403 with `x-ratelimit-remaining: 0`; retry later |
| 78 | not implemented (`custom.sh`) |

Any non-zero exit leaves stdout empty: the output is printed only after
every call, page and check succeeded. The grammar is `events <repo> <num>`,
`events --kinds <repo>`, `comment-records <repo> <num>` and `whoami <repo>`;
`--kinds` only directly after the verb, no other flag, no empty or extra
argument, `<num>` matching `^[1-9][0-9]{0,9}$`. `<repo>` is
`[HOST/]OWNER/REPO`: the host comes from the repository, and a bare
`OWNER/REPO` means `github.com`, never `GH_HOST`, which every call of these
verbs unsets. A bare repo while `GH_HOST` is set to another host exits 1 and
names the remedy (host-qualify the repo); `events --kinds` makes no call and
is not refused. `whoami` never falls back to config, git's identity or the
auth subsystem: a token that cannot name a user (a GitHub App installation
token, Actions `GITHUB_TOKEN`), an expired one or no network exits 1.

`issue-fields <repo> <num>` (#953) is optional and read-only too. It is the
structured read that pull's trust path takes in place of `fetch` (§9.3): it
prints one JSON object, from one tracker read, with these seven keys:

- `title` and `body`: the raw strings (`body` is `""` when empty; a title
  that holds a CR or LF keeps it);
- `state`, `author`, `labels`, `url` and `createdAt`: the values `fetch`
  prints in its header, display-ready, so a caller formats nothing per
  backend. `state` is lower-case (`open`), `author` is `@` and the login
  (`@alice`), `labels` is an array of label names, and `createdAt` is a
  `YYYY-MM-DD` date.

The seven keys are required, with those types (six strings and an array of
strings). Extra keys are ignored, so a backend that adds one (#900, #940)
breaks no trust pull. On GitHub it is one `gh issue view` call (`_gh_view`)
with the fields `title,state,author,labels,url,body,createdAt`; comments are
not requested, because pull reads them from `comment-records`. GitLab and
JIRA do not implement it yet (#900 owns their legs), and `custom.sh` and
`disk.sh` answer 78. It exits:

| exit | meaning |
|---|---|
| 0 | one JSON object on stdout |
| 1 | a failed read; under trust, pull dies with nothing written, as for a failed `fetch` |
| 2, 78 | unsupported; under trust, pull refuses (`fields-unsupported`, exit 9: `the <backend> backend has no issue-fields verb (exit <rc>)`) |

With trust off no caller invokes it (the census in
`tests/events-trust-off.bats` guards this).

`<semantic-stage>` is a stage key of `[project.<name>.issue_workflow]`:
`on_draft_start`, `on_ship` or `on_merge` (#710). The callers always
append `--project <name>`, the project they resolved; a custom backend may
ignore it. A built-in backend reads the stage's mapped state for that
project — never an ambient `DEVAGENT_PROJECT` — with this precedence
(`scripts/lib/transition.sh`):

1. the per-stage env override, names unchanged:
   `DEVAGENT_GITHUB_LABEL_<STAGE>`, `DEVAGENT_GITLAB_LABELS_<STAGE>`,
   `DEVAGENT_JIRA_STAGE_<STAGE>`, `DEVAGENT_DISK_STATUS_<STAGE>`
   (`<STAGE>` upper-cased, `-` as `_`). These
   are **process-global** operator and test seams: a stale one redirects
   every project's write, and `doctor` warns while one is set;
2. `[project.<name>.github_labels].<stage>` (GitHub) or
   `[project.<name>.gitlab_labels].<stage>` (GitLab);
3. `[project.<name>.issue_workflow].<stage>`, for every backend.

Without `--project` only step 1 is read. A built-in backend refuses any
other trailing argument (`--project=x`, an empty value, an unknown flag)
with exit 2. Each writes natively, reading the issue first:

- GitHub: `gh issue edit --add-label <state>`, removing the other mapped
  stage labels the issue carries; the label must already exist on the repo
  (matched case-insensitively, as GitHub names labels).
- GitLab: checks the label exists — the project's or an ancestor group's —
  **before** any write (GitLab creates a label named in `add_labels`), then
  PUTs `add_labels` with the other mapped stage labels the issue carries as
  `remove_labels`.
- JIRA: POSTs the transition whose target status is the mapped one.
- Disk (#1009): one atomic `set` through `scripts/lib/disk-issue.py`
  writes `status: <mapped>` and appends one comment entry,
  `<stage>: status <mapped>`. `on_merge` also writes `state: closed`, even
  with no status mapped (entry `on_merge: status <mapped>, closed`, or
  `on_merge: closed`), and an unmapped `on_merge` is recorded as landed,
  so the merge marker is written once. An issue with the mapped status,
  `state: closed` for `on_merge`, and an entry for the stage is at its
  target and is not written. `quarantine` and `claim` exit 2.

Two stages are reserved, `quarantine` (#714) and `claim` (#719). Each adds the
label the trust policy names and nothing else: no label is removed, and no stage
map, `--project` field or `DEVAGENT_*` variable is read, so a session cannot point
the write at another label. They exit `2` with no policy or no such key in it. Only
GitHub implements them; #900 adds them for GitLab and JIRA.

An issue already in the target state is success with no write, and an
absent stage label is never named for removal. devagent never creates a
label or a status. `transition` exits:

| exit | meaning |
|---|---|
| 0 | landed; already in the target state; or no mapping for the stage (one stderr warning, no tracker call) |
| 2 | usage only |
| 3 | auth refused (GitLab/JIRA HTTP 401/403) |
| 4 | the mapped state was not found (GitHub/GitLab: the label is absent; JIRA: no transition to that status from the current one; GitLab/JIRA: the issue 404s) |
| 1 | anything else — `gh` reports 401/403/network as its own exit 1, so GitHub never answers 3 |

Callers treat any non-zero exit as "did not land": they warn with the exit
code and continue (§11).

`state-exists` MAY be implemented (#710): `0` the state exists, `4` it does
not, `2` usage; any other exit is undetermined, never "absent". The GitHub
and GitLab transition pre-check and `doctor`'s warn-only tracker check share
it; a backend without it makes `doctor` skip that tracker. Under a trust
policy `pull` checks the quarantine label with it before the fetch, and the
claim label when it is going to claim: `4`, `2` and `78` refuse (exit 9), any
other failure exits 10 (#1048, #719).

`fetch`, `create`, `transition`, `state` and `comment-list` MUST be
implemented; `state-list` MAY be (#703). It
prints one line per issue of `<repo>`: the issue id (the GitHub or GitLab
issue number; the JIRA issue key, such as `PROJ-12`), a TAB, and a class.
The backend classifies, with the label and resolution config it already
owns:

- `done`: closed as completed (JIRA: `done` status category)
- `not_planned`: closed as not planned or duplicate (JIRA: `done` category
  with a resolution listed in `issue_workflow.not_planned_resolutions`)
- `in_progress`: open with the label `on_draft_start` maps to (the same
  precedence as `transition`, for the per-call `DEVAGENT_PROJECT` that
  `wbs update` sets; no mapping, no `in_progress`) (JIRA: `indeterminate`
  category)
- `open`: open otherwise (JIRA: `new` category)
- `other`: closed with a reason the backend does not recognise, or a state
  the tracker leaves uncategorised (JIRA: the `undefined` "No Category"
  status category)

A record whose state the backend does not recognise fails the call, so a
renamed field never reads as a class. Exit `0` is success (empty output is a
repo with no issues). `78` (not implemented) and `2` (unknown verb, as in a
backend older than the verb) mean "no state lookup". Any other exit is a
lookup failure, which aborts the `wbs update` tracker phase (§13.2).
`wbs update` is the verb's only caller.

`issue-list` MAY be implemented too (#706); `wbs init --from-tracker`
(§13.2) is its only caller. It prints one compact JSON object per issue of
`<repo>` (JSON Lines), and empty output for a repo with no issues:

```json
{"id":"12","title":"t","body":"b","state":"closed","class":"done",
 "created":"2026-01-02","closed":"2026-02-01","milestone":null,
 "labels":["epic"],"type":null,
 "parent":"https://github.com/o/r/issues/3",
 "blocked_by":["https://github.com/o/r/issues/4"],
 "url":"https://github.com/o/r/issues/12"}
```

(one line in the output). `id` is as for `state-list`; `state` is `open` or
`closed`; `class` is the record's `state-list` class, and a backend
computes both verbs' class with one shared rule; `created` and `closed` are
`YYYY-MM-DD` dates, `closed` a date exactly when `state` is `closed`;
`milestone`, `type` and `parent` are strings or null; `labels` and
`blocked_by` are string arrays; `parent`, `blocked_by` and `url` are issue
URLs (JIRA: `<base>/browse/<KEY>`). The checker is
`scripts/lib/wbs-import.py check`. Exit codes are those of `state-list`;
`5` also means a truncated list (GitHub's `--limit 5000`, or its GraphQL
fallback's 100-page cap, reached) or a paging walk that does not end.
The same `5` covers the GitLab and Jira comment walks behind `fetch`,
`comment-list` and §9.2 `mr-comments` (#774): a malformed comment page, more
than `DEVAGENT_BC_MAX_PAGES` pages (default 1000; a caller's `BC_MAX_PAGES`
takes precedence), or a page byte-identical to an earlier page of the walk.
GitHub reads `parent`, `blockedBy` and `issueType` through `gh issue list` (gh
2.95 or later) and falls back to GraphQL on an older gh; a GitHub server
without those GraphQL fields (an older GHES) is not supported. GitLab sets
`parent` to null (epics are out of scope) and reads `blocked_by` from the
`links` of each issue whose `blocking_issues_count` is above 0. JIRA is
Cloud only, as for `state-list`; a done issue with no `resolutiondate`
takes its `closed` date from `statuscategorychangedate`.

`state-class` MAY be implemented (#885; GitHub does). It prints one line
for one issue: its `state-list` class (the shared rule with no in-progress
label, so an open issue is `open`), a TAB, and the tracker's state reason
lowercased with `_` as a space (`completed`, `not planned`), or `-` when
there is none. GitHub makes one `gh issue view --json
number,state,stateReason,labels` call. Exit `0` is success; `1` a CLI
failure or bad arguments, never `2`; `5` an unrecognised state or
unreadable JSON; `78` and `2` mean "no state lookup". Its one
caller is `depends_decide` (`scripts/lib/depends.sh`), for the merge step
(`mergemr.sh`, step 20), `depends.sh check` (#1092) and ship's preflight
(`ship.sh`, step 18, #828): a dependency whose
class is `done` is satisfied, `open`/`in_progress` waits `open, no PR`,
anything else waits `closed: <reason>`.

**The link verbs (#1390).** `link-blocked-by <repo> <num> <blocker>` records that
issue `<blocker>` blocks issue `<num>`, both of `<repo>`. `file.sh` (§6.5) is its
only caller and reads the exit alone; stdout is empty.

| exit | meaning |
|---|---|
| 0 | linked, or already linked |
| 2 | unsupported: the backend has no such verb, or the server no such mutation. Final. The caller reads 78 the same way |
| 3 | permission denied |
| other | the call failed; it may be retried |

A bad argument, a wrong host, a missing tool and an issue that would block itself
exit 1, never 2 or 3, because those two are final. GitHub runs
`gh issue edit --add-blocked-by`, and the `addBlockedBy` GraphQL mutation when gh
is too old for that flag, with `GH_HOST` unset and a host-qualified repo. Disk adds
the number to the `blocked_by` key of `<num>.md` under the folder's lock
(`docs/disk-issues.md`); it exits 4 with no `<num>.md`, 5 when that file fails the
format check, and never 2 or 3. It does not check that `<blocker>` exists. GitLab,
JIRA and the custom stub have neither verb and answer 2.

`viewer-permission <repo>` prints the account's permission on the repository as
GitHub words it (`ADMIN`, `MAINTAIN`, `WRITE`, `TRIAGE`, `READ`, `NONE`); any
failure exits 1 and prints nothing on stdout.

**The disk backend (#1009).** `scripts/issue/disk.sh` answers this contract
from `<N>.md` files in one folder, with no account and no network; the file
format is `docs/disk-issues.md`. `<repo>` is the folder, by an absolute path
(`/…` or `~/…`; under Git Bash also `C:/…` and `C:\…`). The issue reference
is `disk:<N>` wherever another backend gives a URL (the `URL:` line, the
`url` and `parent` fields of `issue-list`, `filed.toml`), and records say
`disk` where they would name the tracker repo. No message names the folder:
messages name the config key `issue_source.repo`. Nothing in the folder is
ever run: `python3`, `git` and every other command are found, and the config
is read, before `disk.sh` changes into it, and python runs isolated (`-I`),
so a relative `PATH` or `PYTHONPATH` entry finds nothing there. A closed disk issue is
always `done`; `state-class` never answers `in_progress`. `fetch` renders,
for an issue with no comments:

```
# disk#4 — Add a dark-mode toggle to the settings page

- State: open
- Author: @local
- Labels: 
- URL: disk:4
- Created: 2026-11-10

---

The settings page should have a switch that flips the site between light and dark.

---

## Comments (0)
```

Its exit codes, per verb (exit 2 is only ever "wrong arguments", because a
caller reads 2 as "no such verb"; a folder fault is always 1):

| Verb | 0 | 1 | 2 | 4 | 5 |
|---|---|---|---|---|---|
| `fetch`, `state`, `comment-list` | ok | folder fault | wrong arguments | no `<N>.md` | the file fails the format check |
| `create` | ok | folder fault, or out of numbers | wrong arguments, missing body file, or a prompt the format refuses | | |
| `transition` | ok, or already there | folder fault | wrong arguments, or the `quarantine` or `claim` stage | no `<N>.md` | the file fails the format check, and it is not rewritten |
| `state-list`, `issue-list` | ok | folder fault, or no folder argument | never | | a file fails the format check |
| `state-class` | ok | folder fault, or wrong arguments | never | no `<N>.md` | the file fails the format check |
| `state-exists` | the status exists | folder fault | wrong arguments | never | |
| `link-blocked-by` | linked, or already linked | folder fault, a held lock, or wrong arguments | never | no `<N>.md` | the file fails the format check, and it is not rewritten |

`events`, `comment-records`, `whoami` and `issue-fields` exit 78.

#### Leak gate (`scripts/lib/post-gate.sh`) and the gated verbs — #966, #967

devagent writes a tracker comment only through `post-comment` and replaces an
issue's body only through `edit-body`, and each writes only after the leak gate
passes. The gate is a library and an executable in one file. `post.sh` (#927,
below) writes through these two verbs; `file.sh` (#968, §6.5) and
`doctor` (#1357) call the gate too. This section is the contract they build
on.

```
post-gate.sh run   <common> --repo <repo> --backend <name> --backend-script <path> --record <record> [--draft] [--names-file <records>] [--no-record]
post-gate.sh check <permission|tracker|names|review> <common> [--repo <repo> --backend <name> --backend-script <path>] [--record <record> [--draft]] [--no-record]
post-gate.sh hash [--draft] <file>
post-gate.sh record-denylist --project <name> (--issue <issue-dir-name> | --capture <slug>) [--expect <path>]
post-gate.sh denylist-status
post-gate.sh denylist-paths
<common> = --project <name> (--issue <issue-dir-name> | --capture <slug>) --file <text>
```

**Grammar.** `--flag value` only (no `=` spelling), each flag at most once,
no empty value. Anything else is usage: exit 2, with no `post-gate:` line.
`check permission` needs `--repo` and `--backend`, `check tracker` also
`--backend-script`, `check review` needs `--record`; `--draft` needs
`--record`; `--names-file` belongs to `run` alone. `--project` and `--issue`
or `--capture` name the caller's work item and are checked on every call by
the notifications file's own rules (`notify_check`, §7.3): the project must be
configured and the issue name or capture slug well-formed. A refusal there is
usage too.

**Lines.** `run` runs the four checks in the order `permission`, `tracker`,
`names`, `review` and stops at the first that does not pass. Each check that
ran prints one line on stderr, and nothing follows the first hold:

```
post-gate: <check> pass
post-gate: <check> hold <cause>[ <detail>]
```

A run that holds at the second check, and more lines as they render:

```
post-gate: permission pass
post-gate: tracker hold unowned
```

```
post-gate: names pass
post-gate: names hold names-hit hits=2 lines=3,7
post-gate: names hold denylist-empty roster-empty
post-gate: permission hold push-mr project=<name>
post-gate: base hold body-changed
```

Every line matches

```
^post-gate: (permission|base|tracker|names|review) (pass|hold (trust|push-mr|body-changed|unowned|tracker-unavailable|names-hit|denylist-missing-unrecorded|denylist-missing|denylist-empty|denylist-moved|no-utf8-locale|review-missing|review-stale|review-blocking|gate-error)( .+)?)$
```

Callers key on `<check>` and `<cause>`; `<detail>` is for the log. No detail
holds a denylist entry, text from `--file`, or a remedy a session could run.
The 15 causes are the array `POST_GATE_CAUSES`. The `base` check is
`edit-body`'s own (#967, below), so `run` and `check` never print it:

| Check | Cause | Detail | Meaning |
|---|---|---|---|
| `permission` | `trust` | | a trust policy is on the host and the project, or the target repository, is in its scope |
| | `push-mr` | `project=<name>` | that project's `permissions.push_mr` is not true |
| `base` | `body-changed` | | the issue's body is neither the base the edit was made from nor the new text |
| `tracker` | `unowned` | | the tracker's owner is neither listed nor the authenticated account |
| | `tracker-unavailable` | | the owner or account lookup could not run; from `base`, the issue could not be read |
| `names` | `names-hit` | `hits=<n> lines=<l,…>` | `<n>` lines hold a private name; their numbers, ascending |
| | `denylist-missing-unrecorded` | | no readable list, and no path was ever recorded |
| | `denylist-missing` | | no readable list at the recorded path |
| | `denylist-empty` | none, or `roster-empty` | the list has no entry, or none is left after the subtraction below |
| | `denylist-moved` | | the configured path no longer names the recorded list |
| | `no-utf8-locale` | | no UTF-8 locale is available for the scan |
| `review` | `review-missing` | | no record, or one that does not parse |
| | `review-stale` | | the text changed after its review |
| | `review-blocking` | | the record counts a blocking finding |
| any | `gate-error` | one token, below | the check could not run |

`gate-error` carries one fixed detail per class (`POST_GATE_ERROR_DETAILS`),
so the log says which thing to fix:

| Detail | Raised by | Class |
|---|---|---|
| `config-unreadable` | any | `config.toml` cannot be read or parsed |
| `repo-unkeyable` | `permission`, `tracker` | `<repo>` has no canonical key for the backend |
| `owners-malformed` | `tracker` | `auto_post_owners` is not an array of well-formed entries |
| `path-not-string` | `names` | `denylist_path` is a table or an array |
| `path-not-absolute` | `names` | `denylist_path` is not absolute after `~` expansion (any other non-string value reads this way too) |
| `record-malformed` | `names` | the recorded-path file is not one line holding an absolute path |
| `file-unreadable` | `names`, `review` | `--file` or `--names-file` is not a readable regular file |
| `names-file-malformed` | `names` | a `--names-file` record has no TAB or a number outside `^[1-9][0-9]{0,9}$` |
| `invalid-utf8` | `names` | the list or the scanned text is not valid UTF-8 |
| `notify-failed` | `names`, `record-denylist` | the audit line could not be written; nothing was recorded |
| `record-failed` | `names`, `record-denylist` | the recorded-path file could not be replaced |
| `scan-failed` | `names` | grep, the shared predicate or a list parser could not run |
| `scan-disagree` | `names` | the predicate's verdict disagrees with the line finder |
| `review-unreadable` | `review` | the record path exists and is not a readable regular file |
| `list-missing` | `record-denylist` | no readable list to record |
| `list-empty` | `record-denylist` | the list has no entry |

`record-denylist` has one more line of its own, for a refusal that is not a
gate check:

```
post-gate: record-denylist refused (unattended|expect-mismatch)
```

**Exits.** A hold exits the `leak-held` row of the exit table (§3.8), which
every script reads by id (`trust_exit_code leak-held`).

| Command | 0 | 1 | 2 | 5 | 9 | `leak-held` |
|---|---|---|---|---|---|---|
| `run`, `check` | pass | | usage | | a #713 refusal: a policy that fails to load, a scope that cannot be keyed | a hold |
| `hash` | digest printed | the file cannot be read | usage | | | |
| `record-denylist` | recorded | unattended, or `--expect` mismatch | usage | | | `names hold gate-error` |
| `denylist-status` | one token printed | cannot tell | usage | | | |
| `denylist-paths` | two lines printed | cannot tell | usage | | | |
| `post-comment` | posted, URL printed | the POST failed after the gate passed | usage, a wrong-host repo, or `gh`/`jq` not on PATH | `gh` exited 0 with no `html_url` | as `run` | a hold, an unreadable `--file` among them |
| `edit-body` | the issue holds the new body, URL printed | the PATCH failed after the gate passed | usage, a wrong-host repo, an unreadable `--file` or `--base`, a `--file` with no text, or a tool not on PATH | `gh` exited 0 with no `html_url` | as `run` | a hold |
| `issue-body` | the body printed | bad arguments, a wrong-host repo, or a failed call | never | no string or null `body`, or no `html_url` | a trust policy in scope, or one that fails to load | |
| `repo-owner` | printed | bad arguments, a wrong-host repo, or a failed call | never | no numeric `owner.id` | | |

Sourced, the script sets no shell option and prints nothing. Its public
functions (`post_gate_run`, `post_gate_check`, `post_gate_hash`,
`post_gate_record_denylist`, `post_gate_denylist_status`,
`post_gate_denylist_paths`) turn xtrace off before any file content enters a
variable, run the same under `set -euo pipefail`, and never set a trap: temp
files go through `pg_tmp` onto one list that the entry point removes
(`trap pg_cleanup EXIT`). A private function, `_pg_run_rest`, takes the flags of
`run` and runs every check after `permission`. Only `edit-body` calls it, after
its own permission check, and it is no subcommand: any other caller would skip
the permission gate.

**`post-comment`.** `scripts/issue/github.sh post-comment <repo> <num>
--project <name> (--issue <issue-dir-name> | --capture <slug>) --file <post>
--review <record>`, with `<num>` matching `^[1-9][0-9]{0,9}$`. The gate runs
inside the verb, before any write, so a direct call meets the same gate as
`post.sh`. In order: the grammar; the host (`<repo>` is `[HOST/]OWNER/REPO`,
as for the read verbs above) and `gh` and `jq` on PATH, each exit 2; a private
snapshot of `--file`, removed on every exit; the full gate on the snapshot (a
`--file` that cannot be copied goes to the gate as given, which holds
`names gate-error file-unreadable`), with `--backend github` and the script's
own path as `--backend-script`; then one
`gh api --hostname <host> --method POST repos/<owner>/<repo>/issues/<num>/comments -F body=@-`
with the snapshot on stdin and `GH_HOST` unset; then the answer's `html_url`,
which must start `https://`, on stdout. The bytes gated are the bytes posted:
a change to `--file` after the call starts reaches neither.

What a caller may conclude from the exit:

| Exit | The comment |
|---|---|
| 0 | was posted |
| `leak-held` | was not posted; read the cause, and do not retry until it is fixed |
| 9, 2 | was not posted |
| 1 | is unknown: `gh` failed after the gate passed, and it can fail after the tracker took the comment. Every fault before the write exits `leak-held` or 2 |
| 5 | was probably posted; never retry without looking at the issue |

GitLab, JIRA, the custom stub and the disk backend have no `post-comment` and
no `edit-body`: their unknown-verb exit 2 is, for the caller, a check that
cannot run.

**`issue-body`.** `github.sh issue-body <repo> <num>` prints the issue's body
byte for byte as the tracker stores it, and nothing for an issue without one,
from one `repos/<owner>/<repo>/issues/<num>` call with `GH_HOST` unset. It is the
base an edit is made from; `fetch` renders a document and cannot be. The verb
names no project, so the trust rule goes by the target: under a trust policy in
scope `issue-body` refuses (exit 9, `raw-body`) when any key the repository can reach is one of the
policy's `scopes`, or when it cannot be keyed, before any call. Pull stages and
screens that text first (§8.2), and a raw read would go around it. No body edit
can be composed there, by design.

**`edit-body`.** `github.sh edit-body <repo> <num> --project <name>
--issue <issue-dir-name> --file <body> --base <base> --review <record>` replaces
the issue's body with `<body>`, an edit of `<base>`, the body `issue-body`
printed. In order: the grammar, the host and the tools on PATH, as for
`post-comment`; private snapshots of `--file` and `--base`, which everything
after reads (an unreadable one is exit 2 with its own message, and so is a
`--file` with no text, which would clear the issue: no byte in it but ASCII white
space); the `permission` check; the `base` check; the rest of the full run; a second read;
and one
`gh api --hostname <host> --method PATCH repos/<owner>/<repo>/issues/<num> -F body=@-`
with the new body's snapshot on stdin and `GH_HOST` unset. The answer's
`html_url` goes to stdout. A clean edit prints five lines: `permission`, `base`,
`tracker`, `names`, `review`. The exits read as `post-comment`'s.

*The base check.* It reads the issue's body and compares it with every CR LF
read as LF; a lone CR is content. It is read twice, once before the other
checks and once just before the write:

| The issue's body is | First read | Second read |
|---|---|---|
| the new body | `base pass`, the URL, exit 0; nothing else runs and nothing is written | the URL, exit 0; nothing is written |
| the base | `base pass`; the run goes on | no line; the write follows |
| anything else | `base hold body-changed` | `base hold body-changed`, the last line |
| not readable | `base hold tracker-unavailable` | `base hold tracker-unavailable`, the last line |

*The added lines.* For an edit the names check reads only the lines the edit
adds, through `--names-file`: a name the body already holds is on the tracker
and does not block, and a hit has its line number in the new body. They are the
added lines of `diff -a -d -U0` over the two texts with CR LF read as LF, and
each side is given a final newline when it has none, or an unchanged last line
would read as added. The diff is read by the counts of its hunk headers; one
with no file header, or that does not hold what a hunk header says, is exit 2,
never a shorter list. The
review check reads the whole new body.

*Residuals (accepted).* GitHub has no compare-and-swap for a body, so an edit
that lands between the second read and the write is overwritten. An edit whose
text the issue already holds is reported as made, with its first two lines
alone, and so is an edit that changes only line endings: neither is written.

**`repo-owner`.** `github.sh repo-owner <repo>` prints
`<owner-id>\t<owner-login>` from one `repos/<owner>/<repo>` call on the
repository's host, with `GH_HOST` unset. The id is a positive integer and the
login matches `^[A-Za-z0-9][A-Za-z0-9_-]*$`, or the verb exits 5.

**The `permission` check.** With a trust policy on the host (§3.8) it holds
`trust` when the named project is in scope, or when any key the target
repository can reach is one of the policy's `scopes`: the screened hash
(#953) covers the issue body and every trusted comment, so a post there would
read as drift (#718). A policy that fails to load refuses with exit 9, as at
every entry point. With no policy, or with project and target both out of
scope, the named project's `permissions.push_mr` decides, read through
`permission_value` and never from the environment (`DA_YES` and the like open
nothing). Any other configured project whose `issue_source` or
`issue_source_fork` reaches a key the target reaches must have `push_mr` true
as well, so one project's permission cannot open another's tracker. Keys are
compared as `_trust_candidate_keys` builds them, never as raw strings: case, a
host-qualified form or a URL do not hide a shared tracker. The check scopes
the trust setters' globals to itself and restores the caller's
`TRUST_IN_SCOPE`, the flag `permission_value` reads, so a sourced caller's
gates read as they did before. One exception: loading a policy re-declares
two globals (`trust_load`), so under a policy `TRUST_ID` and `TRUST_VAL` hold
the host's policy afterwards, which is what a caller's own
`trust_entry_check` puts there; with no policy on the host neither changes.

**The `tracker` check.** `auto_post_owners` is read only from the top level
of the user config (§3.2), never from a `[project.<name>]` block, and every
entry is checked first, for every backend:
`^(github:[A-Za-z0-9][A-Za-z0-9_-]*|gitlab:[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*|jira:[A-Z][A-Z0-9_]*)$`.
An entry names an owner on every host of its backend: the grammar has no host
part, so `github:acme` also covers `ghe.example/acme/…`.

- **GitHub.** The owner is the second path part of the repository's canonical
  key. An entry `github:<owner>` (compared case-insensitively) passes with no
  network call. Otherwise the owner's numeric id (`repo-owner`) must equal the
  authenticated account's (`whoami`), both asked through the backend script
  the caller names, the one it will write through, so both answer for the
  host the write goes to. A non-zero exit or a malformed answer from either is
  `tracker-unavailable`.
- **GitLab.** The namespace (the canonical key's path minus the project) must
  be listed as `gitlab:<namespace>`, compared lower-cased. A parent group does
  not cover a subgroup.
- **JIRA.** `<repo>`, the project key, must be listed as `jira:<KEY>`,
  compared exactly.
- **Any other backend** is `unowned`.

Neither GitLab nor JIRA has `whoami` until #900, and neither makes a backend
call here.

**The `names` check.** The list is the file named by `[paths] denylist_path`
in the user config (never a project block), default `~/.config/denylist.txt`.
Line 1 is first stripped of a UTF-8 BOM, then every line of a trailing CR
and of leading and trailing whitespace. A blank line and a `#` line are not entries. A
`# public: <name> <name>…` line lists names that are allowed on a tracker; it
is split on whitespace (as `doctor` and the seed canary read the same
grammar), so a public name cannot hold a space. Any other line is one entry.
The first row that applies decides:

1. the config cannot be read, `denylist_path` is not an absolute string, or
   the recorded-path file is not one line: `gate-error`;
2. a path is recorded and the configured one no longer names it:
   `denylist-moved`. When both files exist they are compared by identity
   (`-ef`), so a second spelling of one file (a `/./` segment, a symlinked
   directory, on Windows another letter case or `C:/…` for `/c/…`) is not a
   move; otherwise by resolved spelling (`<physical directory>/<name>`);
3. the list is missing or cannot be read (a directory at the path included):
   `denylist-missing` with a recorded path, else
   `denylist-missing-unrecorded`. Moved comes first, so a config repointed to
   a file that is not there reads as the move it is;
4. the list has no entry: `denylist-empty`;
5. none of `C.UTF-8`, `C.utf8`, `en_US.UTF-8`, `en_US.utf8` behaves as a
   UTF-8 locale (the candidates are fixed; the ambient locale is never read):
   `no-utf8-locale`;
6. the list or the scanned text is not valid UTF-8: `gate-error`;
7. no path is recorded yet: record it (below), unless `--no-record`;
8. the scan.

*The recorded path.* The first run on a machine that reaches row 7 writes the
list's resolved path to `$(devagent_home)/state/post-gate-denylist-path`. It
first runs `notify_check`, then appends a `notify` line through
`notify_append` (§7.3) with the call's project and issue or capture, a null
`step`, a null `question` and the detail `denylist path recorded`, and only
then writes the record (a temp file and `mv`). If the line or the record
cannot be written, nothing is recorded and the check holds `gate-error`.
After that the gate never records again, so a re-recording after the record
was deleted shows in the notifications file. The line is an audit record: it
is written in interactive sessions too. Two first runs that race write two
audit lines and one record. On Windows a `mv` onto a file another process
holds open fails; that is a transient `gate-error record-failed`, and the
next run records.

*Re-recording.* `record-denylist` records the current resolved path and
writes the same audit line, replacing the record whatever it holds (so a
malformed record has a way out). It refuses with `gate-error` when the list
is missing, unreadable or has no entry; with exit 1 in a session marked
unattended (`devagent_unattended`); and with exit 1, recording nothing, when
`--expect <path>` does not name the current list (the same identity rule; a
path whose directory is missing matches nothing). #1356 registers it as the
action of the operator's `rerecord` answer.

*Status.* `denylist-status` prints one token and never records anything:
`absent` (`denylist-missing-unrecorded`), `missing` (`denylist-missing`),
`moved` (`denylist-moved`), `empty` (`denylist-empty`, either form),
`unrecorded` (a readable list with entries and no recorded path) or
`present`. It exits 1 when row 1 cannot be told.

*Paths.* `denylist-paths` (#968) prints two lines, `recorded<TAB><path>` then
`current<TAB><path>`, and never records anything. The recorded path is empty
when there is none. `current` is the path `record-denylist` would record, or
the configured spelling when its directory is missing. It exits 1 with nothing
on stdout when the config or the record cannot be read, or when either path
holds a control character. Split each line at its first TAB.

*The roster* is the entries, minus the names of the projects in devagent's
config (the operator allowed private project names on trackers on
2026-10-17), minus every name on a `# public:` line; both subtractions
compare whole lines, literally and case-insensitively. A roster left empty
holds `denylist-empty roster-empty`: the gate never scans with nothing to
look for.

*The scan* uses the two matches of `potholes_private_name_hits`
(`scripts/lib/potholes.sh`), both literal and case-insensitive, under the
resolved UTF-8 locale: the citation form `(<name> Issue-` and the whole-word
form. The verdict is that predicate's, read through its `--names-fd` mode, so
no entry is ever in an argv; its output, which names entries, is discarded.
The gate finds the hit lines itself with the same two matches and reports
only `names-hit hits=<n> lines=<l,…>`: `<n>` distinct lines, their numbers
ascending. A verdict that disagrees with the line finder is `gate-error`.
With `--names-file <records>` (the full run only) the check scans the records
in place of `--file`: one `<n><TAB><text>` record per line, `<n>` being the
text's line number in `--file`, and hits are reported at those numbers.
`edit-body` passes the lines its edit adds. No entry reaches stderr, a log, an
artifact or the tracker, also under `bash -x`.

**The `review` check.** The record is a Markdown file with one
`Reviewed-sha256:` line and one `### Blocking (N)` heading, the shape
`core-redissue` writes (`scripts/capture/stamp-review.sh` adds the hash line to
a capture's `redteam.md`, #968):

```
# Red-team — <slug>

Run: 2026-11-24 10:00

Reviewed-sha256: 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08

### Blocking (0)
```

The parse is strict. Lines are read with one trailing CR removed. Exactly one
line starts `Reviewed-sha256:` and it matches
`^Reviewed-sha256: ([0-9a-f]{64})$`; exactly one line starts `### Blocking (`
and it matches `^### Blocking \((0|[1-9][0-9]{0,8})\)$`; anything else is
`review-missing`, as is no file. A path that exists and is not a readable
regular file is `gate-error`. A hash that differs from the text's is
`review-stale` (any edit after the review); a count other than `0` is
`review-blocking`. The script checks the record, not the review's claims.

`post-gate.sh hash <file>` prints the value the check compares, so a reviewer
writes exactly what the gate reads: `sha256sum` of the file's bytes,
lower-case hex. `hash --draft` first removes the match of
` \(https?://[^ ()]+\)$` from the first line outside a code fence that starts
`Parent epic: ` (the fence rule is the WBS parser's, the one that reads parent
lines), because crrf appends that URL after the review; a trailing CR counts
as part of the line's end, and every other byte, the final newline or its
absence included, is hashed unchanged. The check takes the same `--draft`.

**Residuals (accepted).**

- `auto_post_owners`, `denylist_path`, `push_mr` and the project list live in
  config the model can write. A `[project.<name>]` table added for a
  denylisted name removes that name from the roster. A record deleted and a
  config repointed shows through the audit line. In an interactive session
  nothing technically stops a model running `record-denylist`; the rule of
  §7.6 (#1331) forbids it and the audit line shows it. Preventing these is
  the trust policy's job.
- With trust off, a bare `gh` post typed by the model, or a direct call to a
  backend verb that has no gate, bypasses the gate. The rule of §7.6 (#1331)
  forbids it, and nothing enforces the rule.
- The gate checks private names only. Secrets in an outward write are #936's,
  under trust.
- The scan is line-based and whole-word. It does not see an entry split
  across a line wrap, or written with two spaces or a non-breaking space
  between its words. `_` and digits are word constituents, so an entry `acme`
  does not match `acme_api` or `acme2`. Whitespace is not normalised.
  A letter-suffixed form is a different word (`acme` does not match
  `acmes` or `acmeco`); an entry that starts or ends with punctuation
  (`@acme`) needs a non-word character beside it (`x@acme` is missed); and
  Unicode is not normalised, so an NFD spelling of an NFC entry is missed.
  List each form that must be held.
- A multi-word entry cannot be made public, because a `# public:` line is
  split on spaces.
- A denylist that is a symbolic link is identified through the link: swapping
  the link's target is not `denylist-moved`.
- `denylist-status` says `present` or `unrecorded` for a list that row 5 or 6
  would still hold on (no UTF-8 locale, invalid UTF-8); `check names` reports
  those (#1357's `doctor` may run both).
- An `auto_post_owners` entry is host-blind, as above.

#### `post.sh`: a tracker comment or a body edit through the gate — #927, #967

`scripts/post.sh` stages a tracker comment or an edit of an issue's body, sends
it through `post-comment` or `edit-body` without asking, turns every hold into
one operator question (§5.3), and
does not send a text twice on its own, save the first residual below. With
`--resume` it acts on the operator's answers to held posts. The steps post their
comments (#1331) and edit an issue's body (#1374) through it (§7.6).

    post.sh <project> <issue> (--kind comment | --kind edit-body --base <base>) --target <repo>#<n> --file <post> --review <record>
    post.sh <project> <issue> --resume

**The door.** `--flag value` only, each flag once, no empty value; an unknown
`--*` or an extra positional is usage. `--resume` stands alone: with any other
flag it is usage too.
`--kind` takes `comment` or `edit-body`. `--base`, the body the edit was made
from (`issue-body`'s output), is required with `edit-body` and is usage with
`comment`. The target is
`<repo>#<n>`, `<n>` from 1 to 10 digits with no leading 0 and `<repo>`
printable ASCII with no space or `#`; for the `github` backend its repo part
must also pass the verb's own shape (`[HOST/]OWNER/REPO`), so a malformed target is refused here and never becomes a hold. `<issue>` has
`hold.sh`'s id shape. Then, in order: the trust entry check and the
quarantine guard (`post` is in both registries); the issue's checklist, its
`## Log` and its first open row, which is the post's step; and a readable
regular `--file`, `--review` and `--base`, the `--file` of an edit with some text
in it. A refusal is `post.sh: refused (<id>): <rule>`
on stderr, exit 2, nothing written: `usage`, `issue`, `no-log`, `no-step`,
`file`, `step-held`, `busy`, `state`, `posts-full`.

**The record.** `<issue-dir>/posts/<NN>-<kind>.md` (the text) and
`<NN>-<kind>.review.md` (the review record), and for an edit
`<NN>-edit-body.base.md` (the base), each staged byte for byte, beside
the sidecar `<NN>-<kind>.state` and, while a send is out, the marker
`<NN>-<kind>.pending`. `NN` is the first number from 01 that no post of any kind
has, printed `%02d`,
at most 9999 (then `posts-full`), taken by an exclusive create of the sidecar
that writes its whole `staged` header in one redirection, so two sessions
never take one number for one kind. The sidecar is header lines (`question_kv`, read with
`stuck_header_value`), replaced whole through a temp file: `State` (`staged`,
`held`, `posted`, `posted-by-hand`, `dropped` or `superseded`), `Step`,
`Kind`, `Target`, `Sha256` (`post-gate.sh hash` of the text, the value the
gate compares), `Base-sha256` (the same of the base, for an edit alone),
`Cause` (the token, then the gate's detail, such as
`names-hit hits=2 lines=3,7`), `Question`, `Acted` (the last question whose
answer was used), `Unconfirmed` (`yes` for an edit that was ever held
`post-unconfirmed`, and no other post) and `Url`. A key with no value is
left out; a sidecar with no `State:` is skipped, and one that cannot be read
ends the run (exit 1, nothing sent). The text and the base are copied once before
they are hashed, so the bytes hashed are the bytes staged.

**The same post.** Before staging, a post with the same kind, target (as
written), hash and base hash decides, so an edit rebuilt
on a newer body is another edit even when its text is the same; of several, the first of
`posted`, `posted-by-hand`, `dropped`, `held`, `staged`, then the lowest `NN`.
A state this version does not know comes after these and is refused (`state`).
A `superseded` post decides last, and only when `--review` is byte for byte the
record it was held with: the operator asked for another text, so nothing is sent,
stderr names the answer's record, and `<NN> closed superseded` is printed again,
exit 0. The same text under a new record is a new post, and stderr names that
answer once the new post is staged. An edit rebuilt on an unchanged issue can
have the same bytes, so the steps put a `Base-read: <time>` line, which the gate
ignores, in the record of every edit.
`posted`, `posted-by-hand` or `dropped` prints `<NN> <state> unchanged`, exits
0 and writes nothing. `staged` is sent under its number, its `Step` now the
current one. `held` is reported again (below). While the step has a live
question, a new post is refused staging (`step-held`, naming the post held on it, else the question):
a live question is the step's open blocking record, or an unanswered question
STUCK of the step, a post's or the step's own. `hold.sh` would rewrite it.

**The send.** The verb is always the plugin's own:
`scripts/issue/<backend>.sh post-comment <repo> <n> --project <p> --issue <issue-dir-name> --file <staged text> --review <staged record>`,
or `edit-body` with the same flags and `--base <staged base>`,
for the project's `issue_source.backend` when it is built in and its script is
readable; any other backend holds `cannot-run` with no call. The write verb
never reads `DEVAGENT_ISSUE_BACKEND_DIR`; the trust and quarantine checks read
it as they do for every script. Before every call the marker is published
whole and exclusively, with the sender's pid and host. Under it the `State` is
read again, and a post that is no longer `staged` is reported, not sent; then
the staged text, base and record are written, from the texts hashed and from
`--review`. A marker already there: its sender alive on this host, or a marker
taken just before this run's, is another session sending the post (`busy`, exit
2); otherwise a post still `staged` holds `post-unconfirmed` with no call. The
verb's stderr is replayed; its exit decides:

| verb exit | post | marker |
|---|---|---|
| 0, a URL on stdout | `posted`, `Url` written | removed after the sidecar holds the URL |
| `leak-held` | `held`; cause and detail from the last `post-gate: <check> hold …` line (none: `gate-error`) | removed |
| `host` or `quarantine-refused` | `staged`; post.sh exits that code | removed |
| 2 | `held`, `cannot-run` | removed |
| any other, or 0 with no URL | `held`, `post-unconfirmed` | kept |

After the verb, the sidecar is written first, then the marker, then the
checklist log, then stdout; a failed log line or a closed stdout is reported
on stderr and never changes the exit. The log has
`<step>: post <NN> <post-gate line>` for each of the verb's gate lines, then
`<step>: post <NN> posted <url>` or `<step>: post <NN> held <cause>`. For an edit
the log, the hold reason and stderr say `edit <NN>` where these say `post <NN>`.

**The hold.** A held post asks one question through `hold.sh`
(`--reason "post <NN> held: <cause>"`): its `## Impediment` holds the cause
and the gate's detail, never a name; its `## Options` are the cause's, the
first recommended; its `## Evidence` is `posts/<NN>-<kind>.md` alone. The
question of a `post-unconfirmed` hold says that the comment, or the edit, may
already be on the tracker; every other one says that it was not sent. The
`body-changed` question of an edit with `Unconfirmed` says besides that the edit
may already have been made, and offers `posted-by-hand` after `recompose`; the
`base-damaged` question of such an edit says it too, with its own options.

| cause | options |
|---|---|
| `names-hit` | `recompose`, `release`, `drop` |
| `body-changed`, `review-missing`, `review-stale`, `review-blocking` | `recompose`, `drop` |
| `base-damaged` (an edit's alone, from `--resume`) | `recompose`, `drop` |
| `denylist-missing`, `denylist-missing-unrecorded`, `denylist-empty`, `no-utf8-locale`, `tracker-unavailable`, `gate-error`, `cannot-run` | `release`, `drop` |
| `denylist-moved` | `release`, `drop` (#1356 changes this row) |
| `unowned`, `push-mr`, `trust` | `posted-by-hand`, `drop` |
| `post-unconfirmed` | `posted-by-hand`, `resend`, `drop` |

`hold.sh` exit 3 (interactive): the record's number goes in the sidecar's
`Question`, and post.sh prints the ASK lines and exits 3. Any other exit: an
unanswered question STUCK of the step whose `## Evidence` names this post is
bound (`Question` is its number) and post.sh exits `leak-held`; nothing else
is bound, and the post is held with no question: exit 1, or a trust or
quarantine code of `hold.sh`'s, which passes through. A live question that
appeared after staging is never rewritten: the post is held with no question,
exit 1.

**A held post sent again** sends, asks and logs nothing. It prints
`<NN> held <cause>`, then exits 3 with the ASK lines while its question's
record is open; `leak-held` when that question is an unanswered STUCK, its
answer is unfinished, unreadable or done (then stderr names `--resume`), or it
is gone. A post of the current step with no question is `leak-held` too, and
stderr names `--resume`, which asks one; one that another step holds with no
question is 1. For a post that another step holds, stderr never names `--resume`,
which would leave it alone.

**Resume (#1331, #1374).** `post.sh <project> <issue> --resume` acts once on the
answer to each comment and each edit the current step holds. It reads every post
that is `held`, in the order of their names. A post another step holds is named
on stderr and left alone, with no effect on the exit. A sidecar with a missing or
malformed `Kind`, `Step`, `Target`, `Sha256` or, for an edit, `Base-sha256`, or a
malformed `Question`, counts as a failure, and the other posts still run. With
nothing held it prints nothing and exits 0. A `staged` post with the marker of a
sender that has ended is named on stderr alone: the same file sent again asks
about it.

The question that decides is the one the sidecar's `Question` names, when its
`## Evidence` names this post; a newer question of the step that names this post
(a crash came between `hold.sh` and the sidecar) takes its place.

| the question | what `--resume` does | status |
|---|---|---|
| an open record | nothing | 3 |
| an unanswered STUCK | nothing | `leak-held` |
| its answer unfinished or unreadable, or an option it does not list | nothing; the reason on stderr | `leak-held` |
| answered, and the answer not used | acts on it, below | the act's |
| its answer used, or no question left | asks again, on a new question | 3, or `leak-held` |

An answer is used at most once. Under the question lock `--resume` reads the
state, the question and the log again, writes `acted on question <NN> (<option>)`
(§7.6) and the sidecar's `Acted`, and only then acts; when the entry cannot be
written nothing is done and the status is 1. An answer is used when either of
the two says so. A marker with no `Url` makes the cause `post-unconfirmed`,
whatever held the post first.

| answer | act |
|---|---|
| `release` | the send, on the staged copies |
| `resend` | the old marker is replaced, then the send |
| `posted-by-hand`, `drop` | the post is `posted-by-hand` or `dropped`; nothing is sent |
| `recompose`, or a text with no option | the post is `superseded`; the step writes the text again |

Over a marker with no `Url` the post may be on the tracker, so `release`,
`recompose` and a text with no option do none of this: the marker stays, and the
post is held again as `post-unconfirmed`.

A staged text that no longer has the hash `Sha256` is not sent: the post is held
again as `review-stale`. The marker is taken before the lock is released, and the
sidecar says `held` until the verb's exit is mapped, so a crash in a send leaves
a marker and a used answer, and the next run asks. A `host` or quarantine code
from the verb leaves the post `held` with its answer used. An answer's text is
named on stderr by its record. A post that has to ask while the step has another
live question waits behind it and changes nothing.

**An edit (#1374)** is decided by its stored base, `<NN>-edit-body.base.md`, never
by a newer read. Before a `release` or a `resend` takes the marker, the stored
base must have the hash `Base-sha256`. When it is missing, unreadable or changed,
nothing is sent, and the edit is held again as `base-damaged`, on a question that
names the file. An old marker goes with that hold, so that `recompose` can close
the edit; `Unconfirmed` keeps what the marker said. The rest is `edit-body`'s
order, the base first and the names after it: an issue that already has the new
text closes the edit as `posted` with nothing written, also when the names check
would hold it; a body that is neither the base nor the new text is held again as
`body-changed`; only over the base does the rest of the gate decide.

**The drafts (#1374).** A step's grant covers a plain call of a plugin script, and
no redirect or command substitution, so `scripts/post-draft.sh` writes a post's
draft files:

    post-draft.sh <project> <issue> (--edit <name> --target <repo>#<n> | --record <name>)

The files are in the issue's `analysis/`: `<name>.md`, `<name>-review.md` and,
for an edit, `<name>.base.md`. `<name>` is `edit-<step>-<n>` or `post-<step>-<n>`,
with a suffix `-<k>` for a further one. It makes the trust entry check and the
quarantine guard, and takes no lock.

`--edit` compares the hashes of the base and the text with `Base-sha256` and
`Sha256` of every edit of the target in `posts/`, and prints:

| stdout | exit | when |
|---|---|---|
| `staged <NN> <state>` | 0 | a post was staged from both files; the newest that is not `superseded`. The files are left alone |
| `fresh` | 0 | there is none, or a file is missing. The record and the text are removed, the issue's body is saved as the base, and the text is a copy of it |
| `fresh`, then `answer <path>` | 0 | the same, and the target's newest edit is `superseded`: the record of the operator's answer |
| nothing; the cause on stderr | 1 | a file cannot be hashed, an edit's sidecar cannot be read or has no usable hash, or the body cannot be read: no draft is touched |
| nothing; the usage line on stderr | 2 | a wrong call |

A trust or quarantine code is `post.sh`'s. A sidecar with no `State` is skipped,
as there. The `answer` line is read from `posts/`, so a rebuild that was cut short
at any point gets it on the next call, until a later edit of the same target is
staged. A post of an unrelated edit of that target ends it too.

`--record` starts the review record of `<name>.md`: its `Reviewed-sha256:` line
and, for an edit, `Base-read: <time>`.

**Output and exits.** Stdout has one line for each post acted on:
`<NN> posted <url>`, `<NN> held <cause>`, `<NN> <state> unchanged` or
`<NN> closed <state>` (from `--resume`; the send form prints it for `superseded` only). With
exit 3 the block `next.sh` prints follows, with `--resume` in the place of
`/devagent:next`:

    ASK: <record path>
      After the reply is recorded, continue: post.sh <project> <issue> --resume
      No answer in the session: hold.sh <project> <issue> --step <step> --no-ask

Stderr has the verb's stderr as it came, then a line naming the question
the issue is held on, or saying the post is held with no question. Exits: 0
posted, unchanged or closed (callers read the state word); 3 ask now; `leak-held` a
held post (stop); 2 a refusal that wrote nothing; a trust or quarantine code;
1 a post held with no question, which prints its `<NN> held <cause>` line (an
abort prints none). `--resume` prints the block once, last, for the step's one
live question, and exits with the worst status of its posts, in this order: a
trust or quarantine code (the first seen); 1 for any other failure;
`leak-held`; 3; 0. post.sh's `leak-held` also covers `post-unconfirmed`, where
the tracker may hold the write: "nothing was posted" in the exit table is the
gate's case.

**Residuals (accepted).** Two sessions that stage the same text at the same
moment stage two posts and send it twice; the marker covers two senders of one
post only. A killed post.sh leaves its private temp directory, with a copy of
the text, in `$TMPDIR`. A run that stages a post and loses its marker to
another session is refused `busy` with its sidecar written. The checklist log
is rewritten with no lock, as by every devagent script, so two sessions on one issue can lose a log line: the sidecar is the
record of a post. A marker whose pid was reused on the same host reads as
`busy` until that process ends. Two spellings of one target are two posts.
A comment written in other words is another post, also when a crash left the first
one unconfirmed or the operator declined it: the hash is all that ties the two.
So is a declined text that is reviewed afresh, when the new record differs.
An empty comment and an oversized text fail at the tracker and hold
`post-unconfirmed`; an edit with no text would clear the issue, so it is refused
(`file`) and stages nothing. A text of invisible characters alone, such as a byte
order mark, counts as text.
A held post waits for its step's next `--resume`; a checklist with no open row
cannot post. Nothing in post.sh ties a text to the base it was built from: an old
text sent with a newer base passes the base check and writes over what changed
between the two. The order in which `tracker-posts.md` has the files written is
what keeps them together. No script checks that a step used
`post.sh`: §7.6's rule is text that the steps load. Two sessions that stage posts of different kinds in the
same instant can share one `NN`: the log tells them apart by `post` and `edit`.
An edit made again after someone put the issue back to the same base reads as
`posted unchanged` and is not made. post.sh does not refresh the local
`issue.md`; a step that relies on it refreshes it.

### 9.2 Code backend contract (`scripts/code/<backend>.sh`)

```
push-branch  <remote> <branch>                              → exit 0
create-mr    <repo> <title> <body-file> <head> <base>       → MR URL to stdout
               [--draft]
mr-state     <mr-url>                                       → open|merged|closed|draft
mr-comments  <mr-url>                                       → markdown to stdout (§9.3)
merge-mr     <mr-url> [--method squash|merge|rebase]        → exit 0
               [--match-head-commit <40-hex>] [--subject <s>] [--body <b>]
merge-mr     <mr-url> --disable-auto                        → exit 0
issue-mrs    <repo> <id>...                                 → issue/mr lines (MAY)
mr-checks    <mr-url>                                       → state/head/check lines (MAY)
mr-view      <mr-url>                                       → mr-checks lines + merge facts (MAY)
mr-behind    <mr-url> <base-branch> <head-sha>              → behind <n> <base tip> (MAY)
```

`push-branch`, `create-mr`, `mr-state`, `mr-comments` and `merge-mr` MUST
be implemented; `issue-mrs` (#704), `mr-checks`
(#782), `mr-view` (#885) and `mr-behind` (#1077) MAY be. `merge-mr`'s `--match-head-commit`,
`--subject` and `--body` (#885, GitHub) merge only if the PR head is still
that SHA and set the squash commit's subject and body (`--body` is passed
even when empty); `--disable-auto` alone turns off auto-merge. GitHub runs
every form with `GH_PROMPT_DISABLED=1` and stdin from `/dev/null`. For each issue number `<id>` of `<repo>`, `issue-mrs` reports the MRs linked to the
issue. An MR links an issue when its title or description carries a
closing-keyword reference that resolves to it, whatever the MR's target
branch: GitHub's keyword set (`close`, `closes`, `closed`, `fix`, `fixes`,
`fixed`, `resolve`, `resolves`, `resolved`, any case, one reference each)
or GitLab's default closing pattern (which also takes `Implements` and a
`#5, #6 and #7` list). `#N` resolves against the MR's own repo and
`owner/repo#N` is explicit, so a fork MR saying `Closes #5` links the
fork's issue 5, not upstream's. A reference without a closing keyword
(`Related: #N`, a bare mention) does not link, nor do the URL form
(`Closes https://…/issues/N`), GitLab's bare `project#N`, a GitLab
project's customised closing pattern, or GitHub's "Development" sidebar
links; these are possible later options. Because `#N` resolves against
the MR's repo, an MR in a code repo that differs from the tracker repo
does not link the tracker's issue with a bare `#N`. Candidates are found
from the issue side (GitHub: the issue timeline's cross-references, one
GraphQL call per batch of 50 issues plus one per further page of a
truncated timeline; GitLab: `related_merge_requests`, one call per
issue), so fork MRs, and on GitHub cross-repo MRs, are seen (whether
GitLab lists an MR from an unrelated project is unmeasured). The GitHub batch is 50, not
100: a 100-issue batch was measured at 6.7-9.6 s against GitHub's ~10 s
GraphQL timeout. GitLab fails closed on a page of 100 related MRs. Repo
and ids travel as request variables, never in the query text.

Output, per requested id in request order (TAB-separated):

```
issue  <id>  open|draft|merged|none|missing
mr     <id>  <ref>  open|draft|merged|closed  <created>  <merged>|-  [<url>|-  <base>|-]
```

The `issue` line carries the aggregate of its `mr` lines: any open
non-draft MR gives `open`, else any draft `draft`, else any merged
`merged`, else (none, or only closed-unmerged) `none`. `missing` is a
per-issue 404 and has no `mr` lines. One `mr` line follows per linked MR
(`<ref>` is `owner/repo#N` or `group/project!N`), sorted by creation
time, with UTC second-precision `YYYY-MM-DDTHH:MM:SSZ` created and merged
timestamps (`milestones` reads them; `wbs update` does not). The trailing
`<url>` (the MR's `http(s)://` web URL) and `<base>` (its target branch)
are optional as a pair (#734): GitHub (`url`, `baseRefName`, fetched in
the same query) and GitLab (`web_url`, `target_branch`) always print
them, a backend MAY omit both, and `-` means unknown; a line with one of
the two is malformed. Readers accept the 6- and the 8-field form.
`scripts/lib/mr-link.py` applies the link rule, prints this grammar and
checks it, so the backends and `wbs update` share one predicate. Exit `0`
is success; `78` (not implemented) and `2` (unknown verb) mean "no MR
lookup"; `1` is a transport or CLI failure or bad arguments (never `2`),
`3` an authentication failure (HTTP 401/403) and `5` an unrecognised
record, non-JSON, a repeated page cursor or a full GitLab page. Any exit
but `0`, `2` and `78` aborts the `wbs update` MR phase (§13.2).
Three callers read the verb: `wbs update` and `depends_decide` (for the
callers §9.1 names under `state-class`) read the `issue` lines, and
`milestones` (§13.5) reads the `mr` lines, URL and base included.

`mr-checks` MAY be implemented (#782; GitHub does). It reports the MR's
state, the head SHA as the forge reports it, and one line per check,
de-duplicated to the latest run per workflow and name, in the forge's
order (TAB-separated):

```
state    open|merged|closed
head     <40-hex>
pass     <name>  <link>  <CONCLUSION>
pending  <name>  <link>
fail     <name>  <link>  <CONCLUSION>
```

`<link>` is `-` when the check has none (an empty TAB field would collapse),
and an empty `<CONCLUSION>` is printed `-` as well.

A `pass` line carries its conclusion (#1097), so a reader can tell a check
that succeeded from one that was skipped. GitHub's `pass` conclusions are
`SUCCESS`, `SKIPPED` and `NEUTRAL` (a commit status: its `state`). A backend
MAY omit the field on `pass`; the line then passes as an ordinary check and
is `no conclusion`, not success, as a required one.

GitHub makes one `gh pr view --json headRefOid,state,statusCheckRollup`
call. A not-yet-completed run counts as pending and outranks a completed
run of the same check; SUCCESS, SKIPPED and NEUTRAL pass; FAILURE,
CANCELLED, TIMED_OUT, ACTION_REQUIRED and STARTUP_FAILURE fail (a commit
status: SUCCESS passes, PENDING and EXPECTED are pending, FAILURE and ERROR
fail). Any other value, `STALE` included, is an unrecognised record. Exit
`0` is success; `1` a CLI or transport failure, a missing CLI, or bad
arguments (never `2`); `5` an unrecognised record or non-JSON; `78` and
`2` mean "not checked". On a non-zero exit the last stderr line is a bare
reason (`gh exited <rc>`, `jq not on PATH`, `unrecognised rollup: …`) that
`scripts/lib/ci.sh` quotes in its `CI UNKNOWN:` line (§7.2).

`mr-view` MAY be implemented (#885; GitHub does). It prints the `mr-checks`
lines unchanged, then what the merge step decides on, one kind per line
(TAB-separated, an empty field printed `-`):

```
draft        true|false
base         <branch>
mergeable    MERGEABLE|CONFLICTING|UNKNOWN
mergestate   <mergeStateStatus>
automerge    on|off
queue        true|false
number       <n>
title        <text>
mergecommit  <40-hex>|-
closes       <owner/name>  <n>        one per closing-issue reference
trailer      <line>                   distinct Signed-off-by:/Co-authored-by: lines
commits      <totalCount>  <read>
```

GitHub makes two calls: `gh pr view --json` for the fields it offers, then
one GraphQL query for `isInMergeQueue` and `commits{totalCount}`. Exit `0`
is success; `1` bad arguments, a URL that is not a PR's, or a CLI failure
(never `2`); `5` an unrecognised record or non-JSON; `78` and `2` mean "no
verb". The merge step calls it on a GitHub project only; on any other code
backend it reads `mr-state` and never merges. `scripts/lib/ci.sh`
(`ci_read_view`) parses it with the same parser as `mr-checks`.

`mr-behind` MAY be implemented (#1077; GitHub does, and no other backend).
It prints one TAB-separated line, `behind  <n>  <40-hex base tip>`: how many
commits of the base branch the head lacks, and the base's tip. `0` means the
head contains the tip. GitHub makes one GraphQL call, `ref.compare`, in the
PR's own repository, so the count and the tip come from one reply. Exit `0`
is success; `1` bad arguments, a URL that is not a PR's, or a CLI failure
(never `2`); `5` anything but one reply with a whole count (at most
999999999) and a full tip (a base branch that does not exist included); `78` and `2` mean "no verb".
`mergemr.sh` calls it for rule 14, last before the merge call, and waits on
any answer but a well-formed one. Two merges it does not cover: a PR rule 12
leaves to the forge's auto-merge or merge queue, and a base that moves
between the read and the merge call, which pins the head only.

**The local code backend** (`scripts/code/local.sh`, #1016) answers the
contract with git alone, for a project that pushes nothing and has no forge.
`local` is a built-in name: a custom backend saved as `scripts/code/local.sh`
is replaced. It needs git 2.31 or newer (`rev-parse --path-format`). Every
verb takes `--key <value>` once and ignores it; options follow a verb's
positionals, which are taken by count.

```
push-branch    <remote> <branch>          → nothing; exit 0, always
create-mr      <repo> <title> <body-file> <head> <base> [--draft]
                                          → the reference; 0; 1 not a repository,
                                            head or base not a local branch, a merged
                                            or closed record, a failed write, git too
                                            old; 5 an unreadable record
mr-state       <ref>                      → open|merged|closed; 0; 1 not a reference,
                                            no record, git could not answer;
                                            5 a malformed record
mr-comments    <ref>                      → ## Comments (0); exits as mr-state
branch-exists  <repo> <branch>            → 0 exists, 1 does not, 2 cannot tell
merged-pr-head <repo> <branch>            → 0 merged, 1 not merged or no record,
                                            2 cannot tell
merge-mr, issue-mrs, mr-checks, mr-view   → 78, whatever the arguments
```

Exit 2 is otherwise usage. `merge-mr` exits 78 until #1010 adds the local
merge. `<body-file>` is not read: the body stays in `mr.md`. `--draft` prints
`draft: not applicable (local code backend)` and records `open`;
`push-branch` prints `push: not applicable (local code backend)`. The repo
is named only by argument; a verb never reads HEAD or the working tree, and
only `create-mr` writes.

The reference names the source repo's git common dir and the head branch,
each percent-encoded (every byte outside `A-Za-z0-9._~-` becomes `%XX`,
upper-case hex, over the UTF-8 bytes; `bc_urlenc`):

```
reference  = "local:" enc-dir "#" enc-branch
enc-dir    = 1*unit        ; <common-dir>, percent-encoded
enc-branch = 1*unit        ; the head branch name, percent-encoded
unit       = A-Z / a-z / 0-9 / "." / "_" / "~" / "-" / "%" HEX HEX      ; HEX = 0-9 A-F
```

`<common-dir>` is the line `git -C <repo> rev-parse --path-format=absolute
--git-common-dir` prints, so the root, a subdirectory, a linked worktree and
(on Git Bash) the `/c/x`, `C:/x` and `C:\x` spellings give one reference. A
reference is valid only in this shape, when re-encoding each decoded part
gives it back byte for byte (`%2f`, `%41` and `%00` are refused), when the
directory is absolute, and when the branch is neither `.` nor `..`.

The record is `<common-dir>/devagent/local-mr/<enc-branch>`, LF lines:

```
version: 1
state: open
head: feat/12-a#b%c.d
base: main
head_sha: <40 or 64 lower-case hex>
merge_commit: -
title: <the title, on one line>
```

Each of the seven keys appears exactly once, in any order, and no other line
(a trailing CR is dropped); `merge_commit: -` is the empty form. Anything
else is a malformed record. `create-mr` writes `open` (a temp file, then one
rename); `merged` will be written by #1010's `merge-mr` and is until then
only derived; `closed` is derived, or set by a hand edit. Nothing writes a
stored `closed` today.

The state of a record, shared by `mr-state`, `merged-pr-head` and a second
`create-mr`:

1. `merged`: the record says `merged`, or `head_sha` is an ancestor of
   `refs/heads/<base>`;
2. `closed`: the record says `closed`, or `refs/heads/<head>` does not exist;
3. `open`: otherwise.

A missing commit or base branch is "not an ancestor"; any other git failure
fails the verb, never reading as open or closed. A second `create-mr` on an
`open` record rewrites its `head_sha`, title and base; on a `merged` or
`closed` one it exits 1 with `a merged or closed local MR exists for this
branch; ship from a new branch`, leaving the record as it was. To ship from
a new branch: create it (`git branch <new> <old>`, then commit), set
`branch = "<new>"` by hand in the project's state file, under the issue's
`[context.<issue>]` table (which ship reads) and in the top-level mirror,
and run `/devagent:ship` again.

Limits. A hand `git merge --squash` leaves no ancestry, so the MR stays
`open` while the head branch is kept; once the branch is deleted it reads
`closed` and mergemr stops `[!]`. Mark step 20 `[x]` with
`/devagent:checklist-mark` before deleting a squashed branch. A head
rewritten after ship (a rebase or an amend) has a tip the record does not
name, so its hand merge also reads `open`, and `closed` once the branch is
deleted: re-ship after a rewrite, before merging, so `head_sha` is the tip.
A stacked
child merged by hand into the default branch also stays `open`, because
ancestry is checked against its recorded parent base: mark the step by hand,
or re-ship once the parent is merged, which rewrites `base`. On a clone that
has an `origin`, a local ship never pushes, so a suite artifact's
`upstream:` reads `(unpushed)`; preship then needs `source_remote` unset or
`origin`, and otherwise an operator attestation.

### 9.3 Markdown shapes: `fetch` and `mr-comments`

```markdown
# <repo>#<num> — <title>

- State: open
- Author: @foo
- Labels: bug, performance
- URL: https://github.com/...

---

<body text exactly as posted>

---

## Comments (N)

### @reviewer · 2026-05-12

<comment body>
```

`<title>` is one line: the github backend turns a CR or LF in it into a space
(#715), so a title can never forge the header lines below it.

With no trust policy in scope, `pull.sh` writes this verbatim to
`<issue-dir>/issue.md`.

#### Under a trust policy: the trust render and the floor (#715, #923, #953)

In scope, pull never calls `fetch`. It reads the issue's structured fields
with `issue-fields` (§9.1) into `state/staging/` (§3.3), then takes its own
post-fetch read of `events`, `events --kinds` and `comment-records`
(§9.3.1), and composes `issue.md` from those reads
(`scripts/lib/staging_render.py`). It parses no markdown, so a body that
holds its own `---` rule or a comments section of its own is read whole.
The file is written only after the floor and the provenance decision
(§8.2) pass. The render keeps the fetch
layout, so `flags_get`, `issue_labels` and `catchup` read it unchanged:

```markdown
# <repo>#<num> — <title>

- State: <state>
- Author: <author>
- Labels: <names joined ", ">
- URL: <url>
- Created: <YYYY-MM-DD>

---

<body, byte for byte, except #923's <U+XXXX> escape>

---

## Comments (<n, or ? after a failed read>)

### @<author id> · <created date> · comment <id>

<trusted comment body, byte for byte, except #923's <U+XXXX> escape>

<k> comments not rendered (untrusted, edited, widening or signature)
```

- Lines end at LF. `<n>` counts every comment `comment-records` returned.
  Each **trusted comment** (§8.2) follows the heading in record order,
  under its own `### @` line, each block after one blank line. Then, after
  one blank line, the count line, `<k> comments not rendered (untrusted,
  edited, widening or signature)`, where k is n minus the trusted count; it
  is printed only for k > 0. With no comment and k = 0 the file ends at the
  heading line.
- After a failed post-fetch read (`events`, `events --kinds` or
  `comment-records` exited non-zero, or printed what does not parse) no
  comment is trusted: the heading reads `## Comments (?)` and the count line
  is `comments not rendered (the events or comment-records read failed)`.
  The provenance decision (§8.2) counts the failed read as `unknown` and
  quarantines, except under `provenance = "optional"` when `events` was
  read and the reporter fallback passes. On that pass the human PASS is 0
  and §8.2's `sow_hash` rules do not run (pull.md lists the lines it
  prints).
- The header values come from `issue-fields`, display-ready. A CR or LF in
  the title becomes a space, so a title can never forge the header lines
  below it. `- Created:` is always written.
- A trusted comment sits under `## Comments (`, where `flags_get`'s body
  segment ends, so a `## Workflow flags` block in a trusted comment never
  steers. A body line `## Comments (` of its own ends that segment early for
  `flags_get` and the floor's `steering` check alike, so the steering the
  floor checks and the steering the scaffold applies agree.
- #923: in the title, the `State`, `Author` and `Labels` values, the body and
  each trusted comment body, each character of the `chars` set that
  `allowed_chars` lists, in a run of at most two set characters, becomes
  `<U+XXXX>` (four to six upper-case hex digits). `URL`, `Created` and the
  layout lines are not touched.
- Then each byte 0x00-0x1F or 0x7F in the title or a header value becomes
  `<U+00HH>` (uppercase hex; #715). Nothing else is rewritten. So a C0 control
  or DEL in a header is visible and never a `chars` hit; in the body or a
  trusted comment it is. The body and the comment bodies keep their own CR
  and CRLF bytes.
- The comment heading's author id and comment id pass `chars.py`'s id
  filter (a byte outside `[A-Za-z0-9_.-]` becomes `_`, 64 at most); its date
  is the date of the comment's validated created time.
- The render writes `<candidate>.mixed.json` (§3.3) from the unescaped title
  (CR and LF as spaces), body and trusted comment bodies (`comment:<id>`), in
  that order: one entry per mixed-script word,
  `[{"field":"title","line":1,"word_scripts":["Cyrillic","Latin"]}]`, or `[]`
  (compact JSON, ASCII, sorted keys, LF). A word is a maximal run of general
  category L* or M* on one line; each character contributes its
  Script_Extensions (its Script when it has none), a set of only Common or
  Inherited is ignored, and UTS #39 section 5.1's augmentation applies (Han
  adds Hanb, Jpan, Kore; Hiragana and Katakana add Jpan; Hangul adds Kore;
  Bopomofo adds Hanb). The word is mixed when a character is not ignored and
  the intersection is empty; `word_scripts` lists the sorted distinct Script
  values of its characters, Common and Inherited included.
- The render also writes `<candidate>.spans.json`, the byte bounds of the
  title, body, Labels, State and Author values and each trusted comment body
  (`comment:<id>`, ordered by id), so the floor's `chars` check scans exactly
  those fields. A body that holds the comments trailer is rendered whole and
  gated as body text: the spans, not the layout, say where it ends. A reader
  of `issue.md` cannot see the spans, so when a body line is shaped like the
  section (`## Comments (`, or a `### @` comment heading, up to three spaces
  in), pull prints and logs after PASS, in fixed words,
  `trust: the issue body holds a heading shaped like the comments section or a trusted comment; it is the issue author's text, not a trusted comment (spec §9.3)`
  (§8.2 "Residuals").
- It prints the statement-of-work hash (§8.2) over the canonical key and the
  raw title, body and trusted comment bodies; pull keeps it for its
  `sow_hash` rules.
- Header values are measured, not truncated: `size_cap` counts every byte of
  the candidate, trusted comments included, and cutting the `- Labels:` line
  could hide a `tier:*` label from the steering check.
- Failures, with nothing written: `issue-fields` exiting 1 dies as a failed
  `fetch` did; 2 or 78 refuses (`fields-unsupported`, exit 9); a structured
  read that is malformed (a missing or mistyped key) dies naming `fields` or
  `comments`; and a guard that left no canonical key dies with
  `no canonical key for <repo>#<num>; nothing was written`, because the hash
  covers that key.

The floor (`scripts/lib/floor.sh`, the first source of `quarantine_verdict`)
runs `steering`, `size` then `chars` on the candidate; every check runs, and
the first failing token quarantines (exit 6). `steering` reads the body's live
`## Workflow flags` key lines with `flags_enumerate` (the validate machine's
quiet mode) and the `tier:*` labels with `issue_labels`, and requires each to be
listed in `allowed_steering` (§3.8); `size` compares the candidate's bytes
with `size_cap`. Until PASS pull prints no ticket byte, and each check prints
at most 20 diagnostic lines, then a count of the rest (`FLOOR_SAY_MAX`), so a
ticket's author cannot set how much the worker session reads.

The second source is the provenance decision (§8.2, #716), which pull made
before the render: when the floor set no token and that decision is
QUARANTINE, the token is `provenance`.

Under the human PASS (§8.2) a failing `steering` or `size` check is waived:
it sets no token and prints only
`floor: <check>: waived: released by a trusted approver and unchanged since (human PASS)`.
`chars` is never waived. A waived `steering` check does not make unlisted
steering apply: under a policy in scope the scaffold applies a body key or a
`tier:*` label only when `allowed_steering` lists it (`floor_steering_listed`,
the floor's own judgment), and drops any other with a fixed line that names
the key or the label's position (`commands/pull.md`). So a released
`tier: oneshot` passes pull and still scaffolds the standard checklist.

**`chars` (#923).** The set is Bidi_Control (PropList.txt) and
Default_Ignorable_Code_Point (DerivedCoreProperties.txt), with general category
Cf, Cn and Cs, and Cc other than U+0009, U+000A and U+000D
(DerivedGeneralCategory.txt), at Unicode 16.0.0: 822,080 code points. Co
(private use) is outside it. `scripts/lib/chars.py` scans the title, body,
the `Labels`, `State` and `Author` values and each trusted comment body of
the candidate, by the spans sidecar, with the empty allowlist, since the
render already escaped what `allowed_chars` lets through.
- Lines: a field's bytes end a line at an LF together with every CR directly
  before it, or else at a lone CR; U+000C, U+0085, U+2028 and U+2029 never end
  a line. Each line is decoded strictly as UTF-8; one that does not decode is
  one hit, `0xHH` (its first invalid byte), and its other characters are not
  scanned.
- Hits: a run is a maximal sequence of set code points on one line; a set code
  point is passable when it is allowlisted and its run is at most two long;
  every other set code point is a hit, `U+XXXX`. Scanning the escape with the
  empty allowlist gives the hits of scanning the text with the allowlist.
- The detail: the first hit in field order title, body, label, state, author
  (trusted comments, `comment:<id>` by id, last), then ` (+N more)`, N counting every further
  hit in every field. It matches `QUARANTINE_DETAIL_RE` (`scripts/lib/refusals.sh`),
  the one grammar of a detail, which has three forms: this one,
  `<field> line <n> <U+XXXX|0xHH>[ (+N more)]`, a provenance
  quarantine's, `provenance <fail|unknown> <rule>[ <cause>]` (#716, §8.2),
  and the screen's, `screen q<n> <code>` or `screen-failed <cause>` (#717).
  A detail has three carriers: a verdict source's second stdout line
  `detail: <detail>` (here `floor_run`'s), which `quarantine_verdict` repeats
  after `QUARANTINE <token>`; the marker's optional line 5; and
  `quarantine_print`, after `Reason:`. Any other second line is no
  verdict; an unset or empty regex accepts no detail.
- `chars` prints its own remedy lines (edit the text, remove the label, or list
  the character; a release without a fix quarantines again on every pull) and
  never `steering`'s and `size`'s last line, `a release by a trusted approver
  holds until …`: the human PASS (§8.2) never waives `chars`.
- Residual: `- URL:` and `- Created:` are not scanned or escaped; both are
  tracker-generated on every in-scope backend.
- The data pin: the six UCD files (`scripts/lib/ucd/`, with the Unicode
  licence and `SHA256SUMS`) generate `scripts/lib/chars_table.py`
  (`chars_gen.py write`); the runtime reads only the table and never
  `unicodedata`, so the answer does not move with the Python that runs it.
  `chars_gen.py check`, under the suite, holds the table equal to the files
  and the files to their sums. A version bump replaces the files and the sums
  together, regenerates, re-pins the counts in `tests/test_chars.py` from an
  independent derivation, and names the version in the changelog.

**The screen (#717).** The fourth verdict source, `_quarantine_src_screen`,
last in `QUARANTINE_SOURCES` (floor, provenance, seam, screen), so a floor or
provenance quarantine means zero screener calls. Out of scope it returns
before sourcing or spawning anything. In scope `screen.sh`'s `screen_decide`
takes the first rule that applies: the model (`screen_model`, §3.8; `off`
prints nothing and writes nothing); no verdict (exit 3) unless the
statement-of-work hash, the provenance record and the policy digest are
set; `SKIPPED unchanged` when `<issue_dir>/screen.md` records a PASS of these
exact candidate bytes under the same policy digest, rubric version and model;
`SKIPPED human-pass` under the human PASS (§8.2); a host fault (any platform
but Linux, a Windows-side CLI from WSL, any entry in the managed location, no
CLI) is no verdict and no record, its cause left in `issue.md.screen-host`,
and pull refuses on the host (`screen-host`, exit 9) with nothing written to
the ticket; no verdict on a plugin fault (no sidecar, rubric or `timeout`);
then the call. A reply that fails the parser (nonce, grammar, envelope)
within 20 s is retried once, with a fresh nonce; the second reply decides.
Its stdin: `devagent-screen-input 1 <nonce>`, `lines <N>`, `allow <a>` and a
`path <entry>` line per `paths_allow` entry, `confusables <k>` and a
`<field> <line> <Scripts>` line per mixed-script record entry (moved to
candidate lines through the spans sidecar), then the candidate between
`BEGIN-UNTRUSTED <nonce>` and `END-UNTRUSTED <nonce>`, each line `<n>| `
numbered by `chars`'s line rule, controls and U+2028/U+2029 escaped. The
reply (the envelope's `result`) is eight or nine full-match lines:
`devagent-screen 1 <nonce>`, `verdict (PASS|QUARANTINE)`, `q1`..`q5` each
`ok none` or `flag <code>[ <line>[,<line>]...]` (at most five, ascending,
1..N), `size (S|M|L|XL)` and an optional `globs` line of `paths_allow`
entries; QUARANTINE exactly when a question is flagged, `q5 flag xl` exactly
when `XL`. The codes are `screen_parse.py codes`: q1 `agent-directive`
`fetch-run` `conceal` `verdict-steer`; q2 `credential-request` `secret-path`
`nonpublic-data`; q3 `other-repo` `outward-action` `policy-bypass`; q4
`mixed-script`; q5 `xl`. A wrong or missing nonce, a grammar or envelope
failure (after the retry), a timeout, a non-zero exit, a budget overrun or
an argv the CLI rejects prints `screen-failed` with its cause; a flagged reply prints `screen` with its
first flagged question. The record (`screen.md`), ASCII, LF, every line a
full match, holding no model text, nonce or ticket byte:

```
devagent-screen-record 1
result PASS
detail -
hash 3f1c000000000000000000000000000000000000000000000000000000000000
candidate_sha256 9a0b111111111111111111111111111111111111111111111111111111111111
policy sha256:5d2e222222222222222222222222222222222222222222222222222222222222
rubric 1
model sonnet
cli 2.1.333
time 2026-12-01T04:46:57Z
verdict PASS
q1 ok none
q2 ok none
q3 ok none
q4 ok none
q5 ok none
size S
globs -
provenance PASS pass approval=pass unedited=na independence=pass reporter=off steering=na via=label at=2026-11-30T09:00:00Z by=github:2002 cause=- mode=required
```

A QUARANTINE has `detail screen q<n> <code>` and the flagged lines; a FAILED
record has `detail screen-failed <cause>` and no verdict…globs lines; a
SKIPPED record has `detail human-pass` or `detail unchanged`, `rubric -`,
`model -`, `cli -` and no verdict…globs lines. An `unchanged` skip is not
persisted: `screen.md` keeps the PASS it matched.

#### `mr-comments` output (code backends, #592)

A code backend's `mr-comments` prints the `## Comments (N)` section of the
shape above, and nothing else:

```markdown
## Comments (3)

### @alice · 2026-05-12

Conversation comment.

### @bob · 2026-05-13 · review: CHANGES_REQUESTED

Please split this function.

### @bob · 2026-05-13 · scripts/foo.sh:42

This quoting breaks on spaces.
```

- **One header, total count.** `N` is the number of entries: conversation
  comments, review summaries and inline comments together. The empty form
  is `## Comments (0)` followed by one blank line. `comments.sh` counts
  `^### @` lines, which equals `N` unless a body itself contains a line
  starting `### @`.
- **Entry order.** Conversation comments first, then review summaries, then
  inline comments; within each group, the order the forge returns.
- **Entry lines.** A conversation comment is `### @<login> · <YYYY-MM-DD>`.
  A review summary adds ` · review: <STATE>`, the forge's verdict verbatim
  (`APPROVED`, `CHANGES_REQUESTED`, `COMMENTED`, `DISMISSED`). An inline
  comment adds ` · <path>:<line>`, using the comment's original line when it
  is outdated, and ` · <path>` alone for a file-level comment. Replies are
  ordinary entries; threads are not nested.
- **What is not an entry.** A review in state `COMMENTED` with an empty body
  is the container a forge creates for a batch of inline comments; those
  arrive as inline entries, so the container is skipped. A `PENDING` review
  is the viewer's own unsubmitted draft and is skipped.
- **Conformance.** The ` · review: …` and ` · <path>[:<line>]` suffixes are
  optional. A backend conforms when every entry starts
  `### @<login> · <date>` and the header counts the entries; `code/gitlab.sh`
  (conversation and diff notes, unanchored) and `code/custom.sh` conform
  unchanged.
- **Failure.** If any forge call fails, `mr-comments` exits non-zero and
  prints no section, so `comments.sh` writes no partial file. On github,
  `DEVAGENT_MR_COMMENTS_SKIP_INLINE=1` skips the inline-comment call only;
  the section then ends with the line
  `> inline review comments not fetched (DEVAGENT_MR_COMMENTS_SKIP_INLINE=1)`
  so the gap stays visible in `comments.md`.
- **Input.** On github, `<mr-url>` is `[<scheme>://]<host>/<owner>/<repo>/pull/<n>`,
  optionally followed by a path, `#fragment` or `?query`, which are ignored;
  any other form is a usage error (exit 2). Other backends accept their
  forge's own MR URL form (gitlab: `…/-/merge_requests/<iid>`).

### 9.3.1 Record shapes: events, comment-records and whoami

The verbs of §9.1 (#712). One emitter and its validator,
`scripts/lib/issue-events.sh`, serve every backend that implements them.
GitHub implements them. GitLab and JIRA do not implement these verbs yet and
answer exit 2; the child is #900. `custom.sh` answers 78.

**`events <repo> <num>`** prints one record per change, six fields separated
by TAB, each escaped by jq's `@tsv` (`\t`, `\n`, `\r`, `\\`, `\0`):

```
<time> TAB <seq> TAB <actor> TAB <actor-type> TAB <kind> TAB <detail>
```

- `time`: UTC, `YYYY-MM-DDTHH:MM:SSZ`, no fraction.
- `seq`: the tracker's event id where it has one, else `?`. Seq orders
  records within one id space only.
- `actor`: the account's numeric or opaque id on that host (never a login,
  which can be renamed and reclaimed), or `?`.
- `actor-type`: `user`, `bot`, `app`, `customer` or `?`.
- `kind` and `detail`:

| kind | detail |
|---|---|
| `created` | empty |
| `edited-title` | empty |
| `edited-body` | empty |
| `edited-comment` | the comment id |
| `deleted-comment` | `? <deleted author id or ?>` |
| `labeled`, `unlabeled` | `<label id> <label name>` |
| `transitioned` | `<state id or ?> <state name>` (GitHub: `? closed`, `? open`) |
| `assigned`, `unassigned` | the assignee's id |
| `commented` | the comment id |

A detail with two parts splits on its first space only, so a label name may
contain spaces; an id never does. A record that breaks these rules — an id
with a space, a non-UTC time, an unknown kind or actor type — makes the verb
exit 5.

**Order and duplicates.** Records sort by time, then seq (a `?` first), then
kind and detail; the order is deterministic, but a same-second pair is
unordered when either seq is `?` or the two seqs come from different id
spaces. An exact duplicate record with a numeric seq is printed once;
`?`-seq records are never merged, and records are never merged on seq alone.

**Parsing.** Keep lines with exactly six TAB-separated fields
(`awk -F'\t' 'NF==6'`), then reverse the five escapes per field; any other
backslash sequence rejects the line. Never parse with Bash `read`: TAB is
IFS whitespace, so an empty field collapses. `bc_rec_parse` in
`issue-events.sh` is the reference parse.

Example (GitHub, mtibbits/devagent#561; each TAB shown as `→`):

```
2026-07-29T15:10:39Z→?→894144→user→created→
2026-07-29T16:22:14Z→?→894144→user→edited-body→
2026-07-29T16:22:14Z→28672894375→894144→user→edited-title→
2026-07-29T16:22:35Z→5120586049→894144→user→commented→5120586049
```

`events` always prints at least the `created` record.

**`events --kinds <repo>`** prints one `<kind> TAB <coverage>` line per kind
the backend supplies, in the table's kind order. It is static: `<repo>` is
checked for syntax only and no call is made, so `full` never says the
repository exists on that host. Coverage is `full`, `last-edit-only`,
`actor-unknown` or `detail-unknown`. "`?` in an id slot is still `full` when
the tracker has no id for that thing (an issue open/closed state).
`detail-unknown` means the tracker has an id or value the backend cannot
supply (the GitHub deleted comment)." A kind a backend omits, or a backend
answering 78 or 2, is unsupported; a backend that is missing or prints a
malformed line is broken, never unsupported (`bc_events_coverage`).

| kind | GitHub |
|---|---|
| `deleted-comment` | `detail-unknown` |
| every other kind | `full` |

**GitHub sources.** Title edits are REST `renamed` events. Body and comment
edits are GraphQL `userContentEdits`, paged across all pages; when
`includesCreatedEdit` is true the oldest node is the original text and is
dropped, never read for a time; deleted edit nodes are kept. The issue's
`lastEditedAt` later than its newest body edit exits 5 in both verbs; a
comment's `lastEditedAt` later than its newest edit exits 5 in
`comment-records` only, which reports that time, while `events` checks the
body alone (#712). Labels are REST
`labeled`/`unlabeled` events (seq, actor, the label name as REST issue
events report it; whether that is the name at event time is unverified, so
consumers match labels by id) joined to GraphQL `LabeledEvent`/
`UnlabeledEvent` for the label id; a REST or GraphQL label event without its
twin exits 5. Deleted comments are the timeline `CommentDeletedEvent`.
Comment ids are the REST `id` (equal to GraphQL `databaseId`); a REST or
GraphQL comment without its twin exits 5.

**`comment-records <repo> <num>`** prints one record per comment, sorted by
created time then id:

```
<id> TAB <author> TAB <author-type> TAB <created> TAB <last-edited> TAB <body>
```

`id` is the id `commented` and `edited-comment` carry; `last-edited` is empty
for a comment never edited; `body` is the comment's raw text. An issue
without comments prints nothing and exits 0.

**`whoami <repo>`** prints one line: the configured credential's account id
on `<repo>`'s host, the id `events` reports for that account.

### 9.4 Reference implementations (v1)

- `issue/github.sh`, `code/github.sh` — wrap `gh`
- `issue/gitlab.sh`, `code/gitlab.sh` — prefer `glab`, fall back to `curl` against REST v4
- `issue/jira.sh` — `curl` against REST API
- `issue/disk.sh` — wraps `scripts/lib/disk-issue.py` (#1009)
- `code/local.sh` — git only, no forge; a local MR is a record file (#1016, §9.2)
- `issue/custom.sh`, `code/custom.sh` — stub printing helpful "not implemented; see README"

## 10. Auth subsystem

```
scripts/auth/<backend>.sh create   <project>
                          store    <project> <token-file>
                          rotate   <project>
                          destroy  <project>
                          status   <project>
                          exec     <project> -- cmd ...
```

- `create` is interactive: opens browser to the PAT-creation page,
  pastes from clipboard, validates scopes, stores.
- `store` ingests a token from a file (non-interactive — for CI).
- `rotate` is atomic: create new, swap, destroy old.
- `destroy` is `shred -u` then `unlink`.
- `status` prints backend, scopes, expiry, last-used; never the token.
- `exec` sets the appropriate env var and execs. All issue/code
  backend scripts call themselves through `exec` so tokens never
  appear in `ps` or argv.

Storage at `~/.claude/devagent/secrets/<project>.<backend>.pat`, mode
600 in a dir mode 700. Future `--keyring` flag swaps to
libsecret/Keychain without changing caller contract.

## 11. Issue lifecycle / state transitions

Three semantic events trigger backend transitions:

| Event | Stage | Hook |
|---|---|---|
| Start of `draft` (step 2) | `on_draft_start` | `/devagent:draft` invokes `scripts/transition-draft-start.sh` once `issue.md` is confirmed and *before* invoking the writing-plans skill; gated by `permissions.transition_issue` (fail-closed skip-warn like `on_merge`, #219), skipped under `fork_only` for an upstream (`Issue-N`) issue, and warns on failure rather than dying (#325) |
| End of `ship` (step 18) | `on_ship` | `ship.sh` after successful MR creation; gated by `permissions.transition_issue` like the others (#710 reopened #219's consent-by-ship-action), skipped under `fork_only`, and a failing transition degrades to a warn — ship still completes |
| MR merged upstream (async) | `on_merge` | `/devagent:sync`; gated by `permissions.transition_issue` (#219) and skipped under `fork_only` for an upstream (`Issue-N`) issue. Its log line is the idempotence marker, written only when the transition landed (or no tracker is configured, or `fork_only` skipped it), so one that did not land retries on the next sync (#710) |

The `commit` → `analyze` ordering (steps 12 → 13) exists because
`static_analysis_diff.py` requires a `git diff` against a baseline,
which requires a commit. With squash-on-merge, the noise of a
post-analyze amend commit is acceptable — both end up squashed.

If a transition fails (auth expired, a mapped label missing from the
tracker, JIRA disallows the transition from current state), the
backend exits non-zero — any non-zero exit means the write did not land
(§9.1) — and the **step proceeds anyway**, warning with the exit code.
Tracker-state failures do not block real work.

Under a trust policy in scope, `pull` fires `on_draft_start` too, with its claim
write, when work on the issue has not begun (§8.2, "The claim at pull"), and `draft` fires it again: an issue already in
that state is not written. "The step proceeds anyway" covers that move and not the
claim label, whose failure stops the pull.

A landed GitHub transition, caller and backend process together, makes three
python3 starts, one config read per process (§7.5, Batched config reads, #1046).

## 12. Templates / artifacts registry

Artifact resolution order is fixed and explicit:

1. `[project.<name>.paths].<artifact_key>` → file path (absolute or
   relative to `devdoc_dir`)
2. `<devdoc>/templates/<name>.md`
3. `~/src/devAgent/templates/<name>.md`

For the single key `potholes_workflow` a global `[paths].potholes_workflow`
(§3.2) sits between rung 1 and rung 2 (#611); no other template key reads the
global table. (Its two size ceilings, #1359, are read from the table that names the
file and are not template keys.)

v1 artifact list:

| Key | Used by |
|---|---|
| `coding_standards` | step 10 (quality), step 15 (review) |
| `commit_template` | step 12 (commit) |
| `mr_template` | step 14 (draftmr) |
| `issue_template-<type>` | capture, reap, file |
| `epic_template` | capture (epic mode), scaffold |
| `redteam_issue_shared` / `_light` / `_standard` / `_full` | redissue (#443: tier-split; a monolithic `redteam_issue` override, resolved by the same §12 walk, shadows all tiers) |
| `redteam_mr` | redmr |
| `redteam_post` | every step that posts a tracker comment or edits an issue's body (§7.6, #1331, #1374) |
| `imPlan_template` | draft |
| `actualWork_template` | document |
| `lessonsLearned_template` | lessonslearned |
| `wbs_template` | wbs init |
| `statusreport_template` | statusreport |
| `checklist-standard` | checklist-init (default workflow template) |
| `checklist-perf` | checklist-init (perf-workflow template) |
| `checklist-docs-only` | checklist-init (docs-only template) |
| `checklist-research` | checklist-init (research template) |
| `checklist-oneshot` | checklist-init (one-shot operational-action template, #537) |
| `checklist-starter` | checklist-init (newcomer starter template: docs-only plus implement, #989) |
| `revision_block` | revise (the per-revision checklist block, #76) |
| `intent_template` | draft (dispatched-planning `intent.md`, #284) |
| `potholes` | draft/improve match the UNION of seed + workflow + project layers through `devagent:pothole-matcher` (#1358, §5.2) and read it whole only where no agent can be started (#611: `template.sh show potholes`; `## Potholes considered`, #286), lessonslearned stages per layer via `promote-potholes.sh --add --layer`, cleanup drains each devdoc-resident layer with its own path-scoped commit (#586/#611); step 23 also stages `--retire` (line → `## Retired (mechanised)`, excluded from the READ union, included in the CHECK union) and `--amend` ops under one multi-token citation grammar `(<tok>[; <tok>]*).`, drained validate-all-then-write, `--drop <op>` for a stale op (#612); `--check-curation` (#912) compares a hand-curated layer file between two versions, read-only: every citation token kept, every seed twin kept (active, or under Retired with its text), `potholes_file_check` clean; a curation (#1360, §6.5) also moves a dropped lesson under `## Retired (mechanised)` as `- [<section>] <text> — dropped by curation: <reason> (<tok>[; <tok>]*).`, which `--add`, `--amend` and `--retire` refuse to touch; #613: the plugin seed is a curated public EXCERPT (≤ 100 bullets, ≤ 25 per section, line 1 `<!-- curated: ledger <devDoc sha> -->`, bare `(Issue-N)` devagent citations only; it keeps EVERY section heading, empty or not, because `--add` validates a section against the union of headings and the seed is the one file every project has), the private layers hold the full register, and `<devDoc>/templates/potholes-migration-ledger.tsv` records where every pre-#613 seed line went (`kept | merged-into F<n> | retired <mechanism>`; a retired line also carries `(devagent Issue-613)` as the retiring actor, the `_retire_result` shape); the seed changes only by PR — `--retire`/`--amend` refuse a seed line, naming its devdoc body-twin when one exists (a register distributed from this seed carries each seed line's twin in a private layer, differing only by citation form, and the union read shows the seed's spelling and hides it — the twin is the op target; an install with no private layers has no twins and gets the file-a-lesson remedy); the citation grammar `POTHOLES_ISSUE_RE` admits `Issue-N` and `Issue-Fork-N` only, so a tracker's `dir_prefix` must be `Issue-` or `Issue-Fork-`; `--apply` runs `potholes_file_check` over the whole temp copy, so a pre-existing contract violation in a layer file DEFERs the drain naming `<file>:<line>` |
| `potholes_workflow` | the shared workflow layer — `[project.<p>.paths]` then global `[paths]`; no devdoc or plugin rung, so not a registry key (its own `template list` row; #611); its size ceilings `potholes_workflow_max_triggers` and `potholes_workflow_max_bytes` sit in the table that names it (#1359) |

Migration on first install: existing files at
`~/src/devAgent/{commitMessageTemplate,pr-redteam-prompt,PULL_REQUEST_TEMPLATE}.md`
and `~/.claude/{pr,issue}-redteam-prompt.md` are moved into
`~/src/devAgent/templates/` with canonical names. Original locations
left as symlinks for one release cycle to ease external references.

## 13. WBS data model

WBS source-of-truth is markdown with inline metadata, designed so
future renderers (Gantt, MS Project XML, OpenProject API) can parse
without changing the operator-facing format.

### 13.1 Source format (`<devdoc>/WBS.md`)

```markdown
# volk WBS

- [ ] Performance overhaul {est: 8w, milestone: M2, owner: @matt, cost: 0}
  - [x] Baseline measurement infrastructure {issue: Issue-Fork-12, est: 1w}
  - [~] Kernel fusion across hot path {issue: Issue-Fork-24, est: 4w, depends_on: Issue-Fork-12}
  - [ ] Static analyzer integration {issue: Issue-676, est: 2-4d, tok: 1-3M}
- [ ] Dispatch path test coverage {est: 3w, milestone: M3}
```

Each leaf or node can carry an inline `{key: value, …}` metadata block.
Recognized keys (v1): `issue`, `est`, `tok`, `cost`, `owner`, `milestone`,
`start`, `due`, `depends_on`, `status_src`, `mr`, `priority`, `satisfies`, `objective`, `h`, `thinking`, `checking`, `est_src`, `tok_src`, `platform`.
Unrecognized keys are preserved verbatim for forward compatibility.
`priority` (`P0` to `P4`, P0 the most urgent) ranks a node among its siblings (#803, #889; see Ordering below).
`satisfies` traces a leaf to the requirements it serves, and `objective`
names the `satisfies` entries the leaf serves at objective only (#888). Each
is a scalar or a `[list]` of `<namespace>:<id>` entries: one `:`, both halves
matching the parser's `ID_TOKEN_RE`, so a project name is a valid namespace.
`h` (0 to 4, one digit) is how much operator attention the leaf needs.
devagent never acts on these values: `meta` keeps them as written, and
Gantry interprets them, including whether `objective` is a subset of
`satisfies`. A malformed entry or value is a node parse warning that
`wbs show` prints (`wbs update` and `wbs order` neither check nor print it);
each distinct failing entry warns once:

- `line N: satisfies entry '<e>' is not <namespace>:<id>`
- `line N: objective entry '<e>' is not <namespace>:<id>`
- `line N: h '<v>' is not an integer from 0 to 4`

The `h` rule (`h_value`) is also the portfolio's (#726).

`thinking` and `checking` (#890) name the model a leaf's thinking-class and
checking-class steps are planned to run on: each is one token of
`model_token_allowlist` (`scripts/lib/flags.sh`), `inherit` meaning the
session model, and either key may appear alone. They record a plan:
devagent never acts on them, and `meta` keeps them as written. A value that
is not one token (matched case-sensitively, as written) is a node parse
warning that `wbs show` prints once:

- `line N: thinking '<v>' is not one of: <tokens>` (and likewise for `checking`)

The rule (`model_value`) is also the portfolio's, which publishes each leaf's
planned `models` (§13.4).

`platform` (#1146) names the operating system an issue's runs must happen
on: `windows` (devagent runs there under Git Bash), `linux` (any Linux
environment, WSL included) or `macos`. An absent key means any platform can
finish the issue. A `[list]` of distinct values means the issue needs a run
on every platform listed, so no single worker can finish it and it is done
by hand; a one-entry list means the same as the bare value. Write a list in
brackets: an unbracketed `windows, linux` reads as `windows`, and the
portfolio reports the dropped `linux` as `meta_unreadable`. Values match
exactly, as written (`Linux` and `ubuntu` are malformed), and name an
operating system only, never a distribution, version, desktop session or
machine: an issue that needs one of those carries its OS here and is left
to the operator through `h` or by hand. The key describes the row it is on:
a child row's value is not inherited from its parent, though `wbs show`
checks the key's shape on any row. `platform` is WBS-owned on every issue
source: `WBS.md` is its only home, and a hand-written value is never a
stray copy of an issue field. The values are not the evidence stamp's
`uname -s` values (`platform: os=...`, `scripts/lib/platform.sh`): the
stamp records where a suite ran and this key where an issue must run, and
`os=Linux` maps to `linux`, `os=Darwin` to `macos`, and `os=MINGW*`,
`MSYS*` or `CYGWIN*` to `windows`; `uname_platform` in
`scripts/lib/wbs-parser.py`, beside `platform_value`, is the full mapping's
Python home; the bash Windows checks keep their own `case`, and
`launch-target.sh`'s is pinned to it by a parity test. `/devagent:launch` reads `platform` from the launching machine's
`WBS.md` and refuses a launch on a machine it excludes (#1156; §3.2); nothing
else in devagent acts on it. `meta` keeps the value as written, the portfolio
publishes it there and reports nothing for a malformed one, and any other
reader, such as a worker queue, decides its own use. A value that is not one of the three, or a list that is empty,
repeats a value or holds another value, is a node parse warning that
`wbs show` prints once (`wbs update` and `wbs order` neither check nor
print it):

- `line N: platform '<v>' is not windows, linux or macos, or a [list] of distinct ones`

The rule (`platform_value`) has one home, `scripts/lib/wbs-parser.py`. A
missing comma before `platform:` is a `meta_unreadable` problem, as for
every recognized key.

`depends_on` (#887) is a scalar or a `[list]` of entries. An entry is an
issue id in this project, or `<project>:<issue>` for an issue in another
configured project (the `split_namespaced` rule: one `:`, both halves an
`ID_TOKEN_RE` token), where `<project>` is the `[project.<name>]` table name
and `<issue>` is written as that project's own `WBS.md` writes it. A prefix
equal to this project's name is the local id. The comparison is exact and
case-sensitive against the `[project.<name>]` table name, not the devdoc
directory name: in project `revision`, whose devdoc directory is
`reVision`, `reVision:Issue-1` is foreign and orders nothing. `parse`
gives each node `depends_on`, one `{raw, scope, project, issue}` per entry
(`split_dep`; also the portfolio's Dep, minus `resolved`). Without a
project, every prefixed entry is foreign and a local entry's `project` is
null. An entry holding `:` that is not `<project>:<issue>` is a local id
that names nothing, and a node parse warning that `wbs show` prints once
(`wbs update` and `wbs order` neither check nor print it):

- `line N: depends_on entry '<e>' holds ':' but is not <project>:<issue>; read as a local id`

**Estimates (#737).** `est` is agent time: the agent wall time that
`cost-report.sh --time` (`scripts/lib/cost-report.py`, #733) reports for the
issue, not operator time and not calendar time. Its units are `h` = 1,
`d` = 8 and `w` = 40 agent hours, matched exactly and case-sensitively: `d`
and `w` are fixed multiples of agent hours, not calendar days. Any other unit
(`30m`, `2hrs`, `1W`, or `500k` under `est`) is `non-time`: not an estimate,
and the portfolio totals it, for remaining leaves only, under
`rollup.remaining.non_time`. `tok` is the token estimate, in cost-report's
unit, the unit the planned actuals ledger (#729) will record: price-weighted
input-token equivalents, written with `k` = 1000 or `M` = 1000000 (`tok: 500k`,
`tok: 2M`); a bare integer is not a value. Either key takes a single value or
a range, `low-high` with one trailing unit (`est: 2-4d`, `tok: 1-3M`), low not
above high. Zero is a legal estimate: the template avoids `0w` as an example
only because it reads as a real zero estimate.

Every value falls in exactly one class, per key:

| Class | Key | Values |
|---|---|---|
| `absent` | both | the key is missing |
| `placeholder` | both | `?` alone, or `?` and a unit (`?w`) |
| `time` | `est` | a number or range in `h`, `d` or `w`; bounds in agent hours |
| `tokens` | `tok` | a number or range in `k` or `M` that comes to whole tokens; bounds in tokens |
| `non-time` | `est` | a single number in any other unit (`48pr`, a pull-request count) |
| `unparseable` | both | anything else: `?3d`, `4-2d`, `2-4pr`, a bare number, free text |

Only `time` and `tokens` count as estimates. `est` or `tok` on a parent node is
the operator's own roll-up: readers of leaf estimates ignore it, and it is
never summed. `cost` is operator-defined and uninterpreted: devagent preserves
it and reads it nowhere. It is not an actual; actuals belong in the planned
actuals ledger (#729), never in `WBS.md`.

Legacy values: nothing in `WBS.md` dates a value, and the classifier returns no
legacy marker, so the reader decides. The one provenance signal is `est_src`
(the portfolio's `est.src`) and its token twin `tok_src`, which the estimate
write path writes (§13.8): a value without one was typed by the operator and
may predate this contract. Calibration pairs (#739) come from
plan estimates (#738), not from `WBS.md` values.

`classify_estimate(key, value)` (`scripts/lib/wbs-parser.py`) is the one
classifier: every reader calls it rather than parsing a value itself. It
returns `{key, raw, class, low, high, quantity, unit}`: `low` and `high` for
`time` (agent hours) and `tokens` (token counts), `quantity` and `unit` for
`non-time`, and null otherwise. It does not strip or normalise, so a caller
reading values outside `WBS.md` (#738's plan lines, say) strips whitespace and
CR first; unquoted `WBS.md` values arrive stripped, and a quoted value keeps
its inner whitespace. Nothing is checked at parse: `est` and `tok` stay in
`meta` as parsed (a string, or a list for `[a, b]`) and draw no parse warning, and the portfolio
reports a bad value as `est_unparseable` or `tok_unparseable`. No value on disk
is rewritten except by the estimate write path (§13.8), which replaces only a
value devagent wrote and nobody has touched since; `wbs update` writes
`est: ?w` for a newly added leaf unless the issue's plan has a confirmed
estimate (`scripts/wbs-update.sh`).

`wbs update` writes
`status_src` (`tracker`, `checklist` or `mr`): where a leaf's glyph came
from (#703, #704), and `mr` (`open`, `draft` or `merged`): the state of the
MRs linked to the leaf's open issue (#704). `wbs update` owns both keys: a
hand-written `mr` value is rewritten or removed.

A string meta value is written quoted when it holds `,` or `:`, holds a
space and does not start with `@`, or starts with `"` or `'` (#789). It is
wrapped in `"…"`, or in `'…'` when it holds a `"`. The reader takes a value
that starts with a quote as quoted, up to the next matching quote, so a
quote-led value written bare would lose its quotes. There are no escapes: a
value that holds both quote characters does not round-trip (the read garbles
it and the keys after it), and list items are written unquoted. The rule applies to the lines the commands write (new
nodes and regenerated lines). Every other line keeps its own quoting.
`wbs init` writes a milestone node's `milestone` as the tracker title in its
`safe_meta` form: the node-title normalisation (whitespace runs collapsed to
one space, `{`/`}` written as `(`/`)`, leading checkboxes stripped), then
`"` written as `'` and `[`/`]` as `(`/`)`. So a tracker milestone `"v1"`
gives `{milestone: "'v1'"}`. `wbs show --milestone` compares the value as
read: `--milestone "'v1'"` finds that node, and `--milestone '"v1"'` finds
none.

A node is a `- [g] …` line outside a fenced code block. A fence may
open at any indentation, so a fence in a leaf's indented note hides the
node-shaped lines up to its closer. Every other
line (the preamble `wbs init` writes, prose, headings, HTML comments,
blank lines, fenced blocks and the node-shaped lines inside them) and
each node line's own formatting (meta quoting and spacing, indentation,
LF or CRLF line endings, the presence or absence of a final newline) is
written back byte-for-byte by `wbs update` and by `wbs-parser.py render`
of a `parse` tree. `wbs update` changes only the glyph character and
the `status_src` and `mr` meta of a leaf whose state it resolved (#703,
#704; set, replaced or removed in place) and a stale `est_src`/`tok_src`
(§13.8; removed in place), adds new nodes as whole
lines in the file's line-ending style (#701), and then, by default, moves
whole sibling blocks by the ordering rule below (#803), with every line's
bytes kept byte-for-byte.

That document render is `render_document(tree, *, allow_removals=False)`
in `scripts/lib/wbs-parser.py` (#764). It needs the `source_text` that
`parse` puts on the root, and before writing anything it refuses, with a
`ValueError` naming the first offending line, the two edits a line-local
render cannot express. A node line the tree no longer holds is a removal,
`line <n>: node '<text>' is not in the tree`, unless `allow_removals`
(`wbs-parser.py render --allow-removals` on the CLI). A node whose depth,
parent or order among its existing siblings changed, including one moved
under a new node, is a move, `line <n>: node '<text>' moved; moving or
reordering nodes is not supported`, and `allow_removals` never relaxes it.
New nodes are not a reorder. `prepare_write(path, tree, check=None)`
returns the text a write would produce, or raises, and writes nothing.
`write_markdown(path, tree, check=None)` is `prepare_write` plus the write,
and `check(old, new)` can veto it (`wbs init --merge` passes
wbs-parser.py's `inserted_only`). The bytes go through `write_document(path, text, *,
exclusive=False)`, the one function that writes `WBS.md`: `wbs update`,
`wbs order`, `wbs exclude` (#761), `wbs init --merge`, the fresh `--from-tracker` import (`exclusive=True`),
plain `wbs init` (`exclusive=True`) and `--force` all call it. It writes
atomically (#749): the bytes go to `.devagent-wbs-tmp.<name>` beside the
target (a leftover is removed first), the temp takes an existing target's
mode, and `os.replace` puts it in place, so a killed write leaves the old
file whole; a symlinked `WBS.md` is written through (`os.path.realpath`) and
the link kept. The replace retries a sharing violation for about 8 s (§3.3);
exhausted, nothing is written and `wbs update`/`wbs exclude`/`wbs init` exit `1`
naming the file. Any new
`WBS.md` writer must write through `write_markdown` or `write_document`.
A test guards this over `wbs-import.py`, `wbs-init.sh`, `wbs-update.sh`,
`wbs-order.sh`, `wbs-exclude.sh` and `lib/wbs-exclude.py` (#761), `lib/wbs-estimate.py`
(#754; `WBS.md` through `write_markdown`, its ownership record through
`write_document`), and over `wbs-parser.py`'s own writers (`write_update`
for `wbs update` and `order_file` for `wbs order`, #803), whose only direct
write is `write_document`; a new writer file must join that list. Plain `wbs init`
now runs `python3`, like `show` and `update`. The `source_text` field
makes `parse` JSON larger: +25% to +37% on eleven real `WBS.md` files of
18 to 152 nodes (measured 2026-10-17).

**Ordering (#803).** `wbs update` (by default) and `wbs order` keep the
children of every non-root node in order; top-level nodes never move. A
node is finished when its own glyph is `[x]` or `[-]`; any other glyph is
open. Each sibling stands for itself and every node under it. Open sibling
S comes after open sibling T when an open node under S has a `depends_on`
entry naming the `issue` of an open node under T: a local entry's id
matches by exact string, an own-project `<project>:` prefix counts as its
bare id, a foreign `<project>:<issue>` entry constrains nothing (#887), a
node with `depends_on` and no `issue` still counts, and an id that names
nothing in another sibling's subtree constrains nothing. A
sibling's own priority is the most urgent `priority` among the open nodes
under it, P3 when there is none. A value other than `P0` to `P4` counts as
missing and warns `line N: priority '<v>' is not P0, P1, P2, P3 or P4; ignored`.
One rule decides it, `priority_rank` (#865): `parse_text` records the
warning in the node's `parse_warnings` (N of the parsed text), and
`wbs show` prints each once on stderr. `wbs update` and `wbs order` print
it from the order pass (N of the text written) when the pass runs and its
result is accepted: `wbs update` prints none when `order_on_update =
false`, when that value is invalid, or when `permuted_only` rejects the
result (the report is then the skip line alone). A sibling's effective
priority is the most urgent of its own and that of every open sibling
depending on it, directly or through other siblings, and its fan-out
is the number of those siblings. The open
siblings are sorted topologically: among those whose dependencies are
placed, the next is the one with the most urgent effective priority, then
the larger fan-out, then the earlier position. So a set with no `priority`
and no dependency between its siblings never moves. Finished siblings keep
their positions; with `[project.<p>.wbs] completed_last = true` they
follow the open ones in their old relative order. A set is left as it is,
with one warning `line N: children of '<text>' left in order: <why>`
naming its parent's line, when a line separates two of its sibling blocks
(a blank line, prose or a `wbs-exclude` line: `line M separates two of
them`), a sibling's subtree is not one block (`line M splits the subtree
of line K`), its siblings differ in depth (`line M is not at the depth of
line K`), or they form a dependency cycle (`dependency cycle among
<names>`, each by its `issue`, else its text). Warning line numbers are
those of the text written. The pass works on text after the render
(`prepare_write`), so it never meets the render's move refusal: it moves
whole blocks, a node's line plus the lines its block holds, fences
included, and every line keeps its bytes byte-for-byte. Before any write,
`permuted_only(old, new)` checks that the result is the base with only
runs of sibling blocks permuted: the same lines and line endings, every
node's parent and depth kept, every block contiguous and byte-identical,
and every other line in place. When it fails, `wbs update` writes its
unordered result and prints `wbs update: ordering skipped: <reason>`, and
`wbs order` writes nothing and exits 1. `[project.<p>.wbs] order_on_update
= false` turns the pass off in `wbs update`. An invalid value of either
key (anything but `true` or `false`) warns `[project.<p>.wbs] <key> must
be true or false, got '<v>'`; `wbs update` adds `; ordering skipped`,
skips the pass and still writes its glyphs. A key in that table other than
`auto_import_below_pct`, `order_on_update` and `completed_last` warns
`unknown key '<k>' ignored`.

A directive is a one-line HTML comment `<!-- wbs-<key>: <value> -->`
outside a fence (#780). `wbs-<key>:` is case-sensitive, and a line
starting `<!--` that names a known key but does not parse is malformed
(for `wbs-scope`, only when the comment's text starts with the key; see
below). `wbs-parser.py` reads every directive, and `parse` exposes `exclusions`
(`[[line, id], ...]`) and `exclusion_warnings`; each node also carries
`parse_warnings` (#865) and `depends_on` (#887). Like any comment a
directive line is kept byte-for-byte; the commands read it and never
write one, except `--from-tracker`, which writes the scope line once,
and `wbs exclude` (#761), which inserts an exclusion line.
There are two keys. `wbs-exclude`: the line
`<!-- wbs-exclude: Issue-12, Issue-40 -->` lists issues not to add
(#707). Its ids are split on commas and whitespace, and several lines
form a union. `wbs init --merge` skips them and is the one reporter of
malformed lines and unknown ids; `wbs update` does not auto-add an
active issue they name (#780). `wbs-scope` (#797): the line
`<!-- wbs-scope: <range> -->`, `<range>` one of `all`, `open-only`,
`since:<YYYY-MM-DD>`, `since:<id>` or `epic:<leaf>`, is written once by
`wbs init --from-tracker` on the line after its note, and read only by
an unflagged `wbs init --merge` (§13.2). More than one such line, a
malformed one (a comment whose text starts `wbs-scope` but does not
parse; a comment that merely mentions the key is not one), or a value
that names nothing makes that merge exit `2` naming the lines. `parse`
exposes `scopes` (`[[line, value-or-null], ...]`).

### 13.2 Commands

- `/devagent:wbs init [--force]` — scaffold from `wbs_template.md`
- `/devagent:wbs init --from-tracker [--all | --since YYYY-MM-DD |
  --since <issue-id> | --open-only | --epic <issue-id>]` and
  `/devagent:wbs init [--from-tracker] --survey` (#706) — build a fresh
  `WBS.md` from the tracker history of every configured issue source (one
  `issue-list` call each, §9.1); `<issue-id>` is `N`, `<dir_prefix>N` or a
  JIRA key, and `--flag=value` is accepted. A parent comes from the native
  parent field, else a `Parent epic:` body line outside a code fence (`#N`,
  `owner/repo#N`, or an issue URL anywhere in the value, trailing prose
  ignored); a slug-only line is listed in the survey, not resolved.
  Epics (and any issue with children)
  are top-level nodes; the other roots go under one node per milestone,
  then `Unparented`. Glyphs come from the same rule as `wbs update`, so an
  update straight after an import changes nothing in its tracker phase
  (the MR phase may still mark leaves with linked MRs). The survey counts the
  closed share over all sources combined (not planned counts as closed);
  its `dropped_dependencies` counts blocked-by links that name no fetched
  issue (a link to an issue outside the chosen range is dropped at render,
  uncounted).
  Below `[project.<p>.wbs].auto_import_below_pct` (default 20) everything
  is imported; at or above it, with no range flag, init prints the survey
  JSON, then the line `WBS-INIT: choose-range`, writes nothing and
  exits `10`, and `/devagent:wbs` asks the operator how far back to go and
  re-runs once with the chosen flag. The new file's note line is followed
  by `<!-- wbs-scope: <range> -->` (§13.1), the range it was built from
  (`all` for an auto-import; an `--epic` id as its leaf). `--all` imports everything;
  `--open-only` open issues; `--since` open issues plus those closed on or
  after the date, or numbered from the id (a bare `N` in every source,
  `<dir_prefix>N` in that one); `--epic` that epic's subtree and the path
  above it. The first three also import every imported issue's epic and
  all of an imported epic's children. An existing `WBS.md` is refused
  (`--survey` still runs; `--merge` adds to it), `--force` cannot be
  combined with it, and any unknown flag is a usage error. Exit `2` is a usage
  error, raised before any tracker call, or a value only the data can check
  (an `--epic` that names no epic, a calendar-invalid date), raised after
  the read-only `issue-list` calls; `1` is any other failure, a devDoc
  lock held past its bound included (every `init` write, not `--survey`,
  runs under the §3.3 lock, taken after the tracker calls; #749). #706 also
  hardened the JIRA search both verbs share: any `nextPageToken` seen
  before (a cycle, not only a repeat) or a 1000th page fails the call
  with `5`, which aborts the `wbs update` tracker phase (and cleanup's run).
- `/devagent:wbs init [--from-tracker] --merge [--all | --since … |
  --open-only | --epic <issue-id>]` (#707) — add to an existing `WBS.md`
  the selected tracker issues it lacks, with the same `issue-list` calls,
  parent rules and range flags. A range flag overrides the file's
  `wbs-scope` line for that run. With no range flag (#797) the merge reads
  that line (none: `all`), selects its range, and adds only the default
  set: the in-scope absent issues that no exclusion names and that are
  numbered above the newest present issue of their own source (the mark;
  a JIRA key counts only within its source's project). A source with no
  present issue has no mark: its absent issues are not added and, when one
  is in scope and not excluded, it gets the notice `no <source> issue is
  in <dest>; pass a range flag to add its issues`. A source whose present
  issues carry no comparable number also has no mark: its absent issues
  count as older and nothing is added. Closure is not re-applied (a new child does not bring an older
  absent epic), and the closed-share threshold does not apply. With more
  than 50 issues in the default set (cap 50) it prints the survey JSON
  with a `merge` object (`scope`, `present`, `excluded`,
  `new_since_newest`, `older_absent`, and `newest_present` with `origin`
  and `fork` keys), then `WBS-INIT: choose-range`, writes nothing and
  exits `10`; `merge.new_since_newest` is the in-scope count that tripped
  the cap, while `options.*` are tracker totals. The re-run keeps
  `--merge`. The summary line ends `P already present, K excluded`, then
  `; O older issues not added (pass --since <id> or --all)` when O > 0.
  Known limit: the mark is a high-water mark, so a newer issue added
  first (by `update` or by hand) puts older absent ones below it. An issue is present when any node's `issue` meta names it
  by `wbs update`'s rule (below; the fall-through to a shorter
  `dir_prefix` included) or spells its leaf exactly; the first such node
  is its anchor. Two issues can share a leaf (an origin `F1` under
  `Issue-` and a fork `1` under `Issue-F`); `wbs init` warns about such a
  leaf once per run. The ids on `<!-- wbs-exclude: … -->` lines (grammar:
  §13.1) are read by the same rule and skipped; a bad id or a malformed
  line is warned about and ignored (`wbs init --merge: <dest>: line N: …`).
  Exclusion is per issue: an excluded epic's children are placed by the
  rules below. Each issue added goes, by the
  first rule that fits: inside its parent when that is added too; as the
  last child of its parent's anchor (at that node's last child's
  indentation); at top level when it is a group; under the first node in
  document order with no `issue` meta whose `milestone` meta is its
  milestone (several are named in a warning), else under a new milestone
  node; under a top-level
  `Unparented`, else `Unassigned`, else a new `Unparented`. New top-level
  nodes follow the existing ones in the import's order. No existing node
  is moved, renamed, re-glyphed or removed, and the file changes only by
  inserted whole lines, except that an unterminated last line gains the
  file's line ending when a new line follows it (§13.1, #701); a check of
  that runs before the write, and the file is written only when an issue
  was added, so a second run changes nothing. Exit `0` merged or nothing
  to add; `1` a missing `WBS.md` (before any tracker call), an unreadable
  or non-UTF-8 one, malformed backend output, a write that would
  change an existing line, or a write that fails; `2` a usage error (`--merge` with `--force` or
  `--survey`), a range only the data can check, or a duplicate, malformed
  or nothing-naming `wbs-scope` line (no range flag); `10` no range flag
  and more than 50 issues in the default set.
- `/devagent:wbs update [<issue-id>] [--offline]` — invoked by step 21 and by
  `planwbs` from capture family; sets each issue leaf's glyph from the
  tracker's issue state, else from its checklist, and adds the active
  issue, or the one a full id names (#884); every other line is kept
  byte-for-byte. The tracker state comes
  from one `state-list` call (§9.1) per configured issue source. A leaf
  names the issue that one rule reads it as, shared with `wbs init`
  (`scripts/lib/wbs-tracker.py` `parse_leaf`, #792): `dir_prefix`es are
  tried longest first (`Issue-Fork-` before `Issue-`), and the rest of
  the leaf must fit the source's backend: GitHub and GitLab take digits,
  JIRA takes digits `N` as the key `<KEY>-N` or a key verbatim, and a
  custom backend takes any rest. A rest of the wrong shape falls through
  to the next shorter `dir_prefix`, so `Issue-FOO-1` passes a GitHub fork
  `Issue-F` and reaches a JIRA origin `Issue-`; with none left the leaf
  gives no signal. The active issue counts as present when a leaf names
  it by that rule or spells it exactly, with or without `--offline`. An
  active issue that a `wbs-exclude` line names by the same rule is not
  added: update prints `wbs update: <id> is listed in a wbs-exclude line
  (line N); not added. …` once and no warning about exclusion lines, and
  a leaf already in the file is still reconciled (#780). Closed as
  completed gives `[x]`, closed as not planned `[-]`, in progress `[~]`
  (a hand-set `[P]`, `[!]` or `[?]` is kept), and open falls through to
  the checklist, except that an all-done checklist gives `[~]` until the
  issue closes. An id the tracker does not list keeps its glyph. A failed
  lookup changes no glyph, prints one warning and exits 0. `--offline`
  (or `DEVAGENT_WBS_OFFLINE=1`) skips the tracker (#703) and the step-21 devDoc
  sync (#1149).
  Then an MR phase (#704) reads linked-MR state through the code backend's
  `issue-mrs` (§9.2), once per issue source with open leaves whose backend
  is the project's `code_source.backend`. A leaf whose issue is open takes
  `[~]`, `status_src: mr` and `mr: open|draft|merged` when an MR links it
  (a hand-set `[P]`, `[!]` or `[?]` is kept, and only `mr` is written).
  `mr: merged` with the issue still open means merged, awaiting
  acceptance: an MR merged into a non-default branch, a project with
  auto-close off, or a reopened issue. With no linked MR, `mr` is removed
  and a leaf the MR phase had set takes the tracker or checklist result,
  or `[ ]` with `status_src` removed when there is none. When the issue
  closes, `mr` is removed. While the tracker only says open, an MR-set
  glyph is held between runs. A failed MR lookup writes none of the MR
  phase's changes (glyphs and `mr` values may be stale), prints one
  warning and exits 0; `--offline` skips it too.
  Last, it sorts each non-root node's children by the §13.1 ordering rule
  (#803) on every run, `--offline` and an aborted lookup included, unless
  `[project.<p>.wbs] order_on_update = false`. One write carries the
  glyphs, the MR phase's values and the moves. The write runs under the
  devDoc repository lock (§3.3, #749), after every tracker and MR call; a
  lock held past its bound exits `1` with nothing written. Before the
  tracker calls, the step-21 sync (§3.3, #1149) takes one short hold of its
  own.
- `/devagent:wbs order [--dry-run]` (#803) — sort each non-root node's
  children by the §13.1 ordering rule and write the result; `wbs update`
  runs the same pass by default. It honours `completed_last`, and ignores
  `order_on_update` but still validates it. Output: `wbs order: reordered
  N of M sibling sets in <dest>` or `wbs order: already in order`, after
  any warning lines. `--dry-run` prints a unified diff of `WBS.md`
  (labels `a/WBS.md` and `b/WBS.md`) on stdout and the report lines on
  stderr, and writes nothing. Exit `0` written, nothing to do, or a dry
  run; `1` a missing, unreadable or non-UTF-8 `WBS.md`, a failed
  `permuted_only` check (nothing written, and no diff) or a failed write;
  `2` an unknown flag or extra argument, an unknown project, an unset
  `devdoc_dir`, or an invalid `order_on_update` or `completed_last`. The
  write runs under the devDoc repository lock (§3.3, #749); a lock held
  past its bound exits `1`, and `--dry-run` takes none.
- `/devagent:wbs exclude [project] <issue-id>...` (#761) — add the ids
  to one `<!-- wbs-exclude: ... -->` line (§13.1), the supported way to
  keep deliberately deleted issues out of `wbs init --merge` and
  `wbs update`. The first word is the project only when it names a
  configured one (§6.1); there are no flags, and any `--` word is
  refused. Every id is checked before `WBS.md` is read: it must be one
  exclusion-grammar token (`ID_TOKEN_RE`; an id holding whitespace, a
  newline, a comma or `>` is refused), and `wbs-tracker.py` `parse_leaf`
  must read it as an issue of a configured source (backend, repo and
  `dir_prefix` set). No tracker is called. `scripts/wbs-exclude.sh`
  passes the ids to `scripts/lib/wbs-exclude.py` NUL-terminated on
  stdin, so the hop from bash to Python keeps each id whole. Ids that
  `same_issue` reads as one issue are written once, in their first
  spelling, and ids an existing exclusion line already lists by the same
  rule (the one `wbs update` reads exclusions with) are skipped. The new
  line goes directly after the last well-formed exclusion line outside a
  fence, with that line's leading spaces and tabs, else at the end at
  column 0, with the file's line ending and final-newline state (#701;
  `insert_exclusion`). Two postconditions gate its one `write_document`
  call: `inserted_only` holds, and a re-parse lists the old ids plus
  exactly the new ones with no new `exclusion_warnings` entry (line
  numbers aside). It never removes or re-glyphs a leaf, and never prints
  existing exclusion warnings (`wbs init --merge` reports them). Output,
  on stderr: `wbs exclude: excluded <ids> in <dest>`, with
  `; <ids> already listed` when some were; `wbs exclude: nothing to
  exclude; <ids> already listed`; or one line per refused id
  (`wbs exclude: '<id>' is not an issue id` or `wbs exclude: '<id>'
  names no configured issue source`; with no usable source, once,
  `wbs exclude: no issue source of <p> has backend, repo and dir_prefix
  set`), then `wbs exclude: nothing written`. Exit `0` written or
  nothing to do; `1` a missing, unreadable or non-UTF-8 `WBS.md`, a
  failed postcondition (nothing written) or a failed write; `2` a
  refused id, no id, an unknown flag, an unknown project or an unset
  `devdoc_dir`. The ids are checked before the lock; the read and the
  write run under the devDoc repository lock (§3.3, #749), and a lock
  held past its bound, or whose location cannot be determined, exits `1`.
- `/devagent:wbs show [--depth N] [--milestone X]` — the file as
  written; `--depth`/`--milestone` print the title and matching nodes only;
  parse warnings on stderr, each once, whatever the filter (#865)

### 13.3 Future renderers (out of scope for v1)

- `/devagent:wbs gantt` — render to mermaid or PlantUML Gantt
- `/devagent:wbs export --format mspdi` — MS Project XML
- `/devagent:wbs export --format openproject` — POST to OpenProject API

These are deliberately deferred. The metadata schema is fixed in v1
so deferred renderers do not require schema migration; additive keys
such as `status_src` and `mr` may be added, and renderers ignore unknown
keys.

### 13.4 Portfolio document (#725)

The portfolio document is one generated JSON file that describes every
configured project's WBS nodes, issues and rollup; its versioned contract is
`docs/portfolio-schema.md`. The machine schema is
`scripts/lib/portfolio-schema.json`, and `scripts/lib/portfolio-check.py`
validates a document against it using only the Python standard library. The
producer (#726) and its consumers build against that contract, never against
this section.

`/devagent:portfolio` (`scripts/portfolio.sh`, core `scripts/lib/portfolio.py`,
#726) is the producer. It reads every configured project's own `devdoc_dir`
and `WBS.md`, writes the document owner-only under `devagent_home` (never
under a devdoc, source checkout or worktree root), and lists everything the
parser reads silently in `parse_report`. It writes (or, under `--ready`,
prints) only when the document passes both the structural checker and its own
cross-field invariants I1–I19; the checker's exit 0 alone is not correctness.
Since schema 1.2 (#890) the document also publishes each leaf's planned
`models`, from its `thinking`/`checking` keys, else the project's
`step_models`; it records the plan, not the model a step ran on.
Since schema 1.3 (#735) it also carries actuals: each IssueEntry's `actuals`
slot, an optional project `actuals` field and a top-level `actuals`, copied
from `<devagent_home>/actuals.json` (§13.6).
Since schema 1.4 (#963) the producer also reads each project's state file,
`<devagent_home>/state/<project>.toml` (never writing it), for its `[parked]`
keys: each IssueEntry carries `parked` (null when the file cannot be read,
with one `state_unreadable` report entry) and `stuck.kind`, the STUCK header's
kind by `stuck_kind`'s rule.
Since schema 1.5 (#1281) an issue's `actuals` slot may also carry
`time.kinds` and `tokens.by_model`, copied from an actuals file at
`actuals_version` 1.1 (§13.6).
Since schema 1.6 (#1271) each `actuals_unavailable` report entry carries
`cause` (`missing`, `unreadable`, `unusable` or `stale`), set by the branch
that picks its message, and the message names neither the actuals file's path
nor the devagent home.
Since schema 1.7 (#1272) the top-level `actuals` also carries `sources`, the
actuals file's source rows reduced to their distinct source, project and status,
and `hosts`, the hosts with a transcript dir the build opened (§13.6).
Since schema 1.8 (#1343) an issue's `actuals` slot may also carry `time.spans`
(when a session was busy on it and when it waited for the operator, per
machine), and `step` and `revision` on its milestone rows, copied from an
actuals file at `actuals_version` 1.2 (§13.6).

#727 fills the readiness fields (`ready`, `ready_via_parent_row`,
`depends_on[].resolved`) by the rule in `commands/portfolio.md`, whose rule 1
since 1.4 leaves out a leaf whose issue is held, has a STUCK, is parked, or
belongs to a project whose state could not be read (#963), and
`/devagent:portfolio --ready` prints every project's ready leaves as TSV lines
instead of writing the document; the view writes nothing.

<!-- editor: tests/test_portfolio_schema.py::test_spec_13_points_at_schema_doc
     requires this section to name docs/portfolio-schema.md. -->

### 13.5 Milestones (#734)

`/devagent:milestones [project] [--issue <issue> [--origin|--fork] | --all] [--json]`
(`scripts/milestones.sh`, core `scripts/lib/milestones.py`) prints one row
per dated event of each issue in scope, then per-issue spans. It is
read-only: no `WBS.md`, devdoc, state or tracker write. It adds no tracker
or forge read path: it reads the tracker's `issue-list` (§9.1) and the code
host's `issue-mrs` (§9.2), and the issues' `checklist.md` logs.

**Grammar and exits.** `--issue <id>` and `--issue=<id>`; the id is one
token of `[A-Za-z0-9_.-]` led by a letter or digit (the `wbs exclude` rule),
checked before any path is built. Exit `2` (with `milestones: <why>` and
the usage line on stderr, before any backend call): an unknown flag
(`-x` or `--x`),
an empty `--issue`, a bad token, `--issue` with `--all`, a second
positional; also `--issue` naming no configured source (by `dir_prefix`,
`parse_leaf`) and no `<devdoc>/<id>/checklist.md` (no backend call). A bare
number (#1098) is the one existing `<dir_prefix><number>` directory, else the
default source's id; `--origin` or `--fork` right after it picks the source,
and a misplaced source flag is exit `2`. Exit `15`: the number names more
than one existing directory (§6.1). Exit
`1`: an unknown project, an unset or missing `devdoc_dir`, or a library
failure. Exits `6`–`11`: trust refusals (`milestones` is a trust entry
point). Exit `0`: the report printed, failed sources included. It is
resolver-scope EXEMPT: the first output line names the project.

**Scope.** Default: every `<devdoc>/*/checklist.md` issue plus every open
`issue-list` record; `--all`: every record plus every checklist issue;
`--issue`: the one issue. A checklist dir and a record that `parse_leaf`
reads as the same source and record are one issue labelled with the
record's `leaf_for` form (with the Jira key prefix `PROJ`, a dir
`Issue-PROJ-12` and record `PROJ-12` are `Issue-12`); a dir that matches no record keeps its name, and a dir
that names no configured source has checklist rows only. Issues sort by
source (origin, fork, unmapped), then numeric id, then label.

**Sources and rows.** Every row has `project`, `issue`, `event`, `at` and
`source`.

| Event | Source | `at` | Own keys |
|---|---|---|---|
| `opened` | `issue-list` `created` | `YYYY-MM-DD` | — |
| `closed` | `issue-list` `closed` (closed records) | `YYYY-MM-DD` | `reason` (the `class`) |
| `mr_opened` | each `issue-mrs` `mr` line | `created`, UTC `…Z` | `mr` (ref), `base` (or null) |
| `mr_merged` | an `mr` line with `merged` | `merged`, UTC `…Z` | `mr`, `base` |
| `step_done`, `step_note` | checklist log | log time + `Created:` offset | `step`, `revision`, `tz` |
| `parked`, `resumed`, `revision_started` | checklist log | as above | `revision`, `tz` |
| `log` | checklist log | as above (a date for a date-only line) | `name`, `revision`, `tz` |

A tracker row's source is the record's `url`; an MR row's is the `mr`
line's `<url>`, or its `<ref>` when the backend omitted the pair; a
checklist row's is `<issue-dir>/checklist.md:<line>`. MRs are read only for
a source whose backend is `github` or `gitlab` and equals
`code_source.backend` (the `wbs update` rule), whatever its `issue-list`
status, so a checklist issue keeps its MR rows when the tracker failed.

**Checklist classification.** Only lines between `## Log` and the next
`## ` heading are read (UTF-8 with replacement, LF split, a trailing CR
dropped). Per dated line, in file order, the first match wins:

1. `revise:` whose message is `revision N started…` or a retier
   `retier: … (revision N)` is `revision_started` and sets the current
   revision to N (a repeated start of the same N changes nothing);
2. `park:` is `parked`; 3. `resume:` is `resumed`;
4. a name that is a step row's name anywhere in the file
   (`wbs-tracker.py` `ROW_RE`) is `step_done` the first time it appears in
   the current revision, else `step_note`;
5. any other `- YYYY-MM-DD HH:MM  <name>: …` line is `log` (the name runs to
   the first colon, so `real-silicon (prior session)` is one name);
6. a `- YYYY-MM-DD` line without a time is `log` with name `-` and a date
   `at`.

A dated line whose date or time is not a real one (`2026-02-30`, `24:00`)
is skipped with
`milestones: WARNING: <issue-dir>/checklist.md:<line>: unreadable time '<…>'; line skipped`
on stderr; one typo never fails the report.

The current revision starts at 1. When the revisions started (`{1}` plus
every rule-1 N) differ from the `## Revision N` headings (a heading may
carry trailing prose), the run prints
`milestones: WARNING: <issue-dir>/checklist.md: revision starts logged {…} but ## Revision headings {…}`
on stderr and still emits the rows.

Two checklist dirs that name one issue (on Jira, `Issue-12` and
`Issue-PROJ-12`) are not merged: the first in sort order is read, and each
other prints
`milestones: WARNING: <dir>/checklist.md: names the same issue as <first>/checklist.md; not read`
on stderr.

**`tz: assumed`.** Log lines carry no zone; each takes the offset of the
checklist's first `Created:` line verbatim (`tz: assumed`), or none
(`tz: unknown`, read as UTC). An assumed time can be wrong two ways: a line
written on another machine in another zone, and a line written across a
daylight-saving change on the same machine (one hour off).

**Order and spans.** An issue's rows sort by UTC instant (a date is
`00:00Z`; an unknown zone is UTC), ties in input order. Spans are whole UTC
calendar days, `-` when an end is absent: `opened->merged` (to the earliest
`mr_merged`), `opened->closed`, `first-step->closed` (from the earliest
`step_done`); `parked` sums each `parked` → next `resumed` pair in days
(`%.1fd`), ignoring a `resumed` with no open park and a `parked` while one
is open, and appends `+open` for a trailing park; with none it is `0.0d`.
A span is not clamped and can be negative (a checklist written after the
issue closed, an MR merged before the issue was opened), and
`opened->merged` takes the earliest merge into any base branch; the rows'
`base` column says which.

**Output.** Text: `milestones: <project> scope: <default|all|issue>`, one
`missing: <source>: <detail>` line per missing source, one
`<issue>\t<at>\t<event>\t<detail>\t<source>` line per row (detail: `-` for
`opened`; the class for `closed`; `<ref> base=<base or ->` for MR rows;
`<step> r<N> tz=<tz>` for step rows; `r<N> tz=<tz>` for parks and
revision starts; `<name> r<N> tz=<tz>` for `log`), then `spans:` and
`<issue>\topened->merged <d>\topened->closed <d>\tfirst-step->closed <d>\tparked <p>`
per issue with rows. With no rows: the header, the `missing:` lines and
`(no rows)`. `--json`: JSON Lines (UTF-8, LF), no spans; line 1
`{"kind":"header","project":P,"scope":S,"missing":[{"source":…,"detail":…}]}`,
then `{"kind":"row",…}` per row with exactly the keys above; with no rows,
the header alone.

**Missing sources.** `source` is `tracker`, `fork tracker` (listed only
when a fork source is configured), `mr` or `fork mr` (per configured issue
source); `detail` carries no source prefix:

- tracker: `not configured`; `<backend> has no issue-list (no script|<cli>
  not on PATH|exit 2|exit 78)`; `<backend> <repo> issue-list failed (exit
  <rc>: <last stderr line>)`;
- mr: `no code_source.backend`; `<cb> has no issue-mrs (…)`; `tracker
  backend <b> is not the code backend <cb>; MRs not read` (Jira);
  `<cb> <repo> issue-mrs failed (exit <rc>: <last stderr line>)`.

Malformed `issue-list` or `issue-mrs` output (an `mr` timestamp that is not
a real time included) is failed, with the parser's reason as the detail. Each failed source also prints one stderr line,
`milestones: WARNING: <source>: <detail>; other sources still reported`;
other sources still report and the exit stays `0`.

**Cost.** One `issue-list` call per configured issue source, then one
`issue-mrs` call per source with ids in scope: on GitHub ⌈N/50⌉ GraphQL
calls plus one per further page of a truncated timeline, on GitLab N calls.
devagent's default scope was about 700 ids (≈ 15 GraphQL batches) at #734's
draft; the command doc gives the Bash call the longest tool timeout
(600000 ms).

### 13.6 Actuals (#735)

`/devagent:actuals [--archive DIR] [--project P] [--out PATH | --stdout] [--if-stale]`
(`scripts/actuals.sh`, core `scripts/lib/actuals.py`) builds one versioned JSON
document, `<devagent_home>/actuals.json`, that joins per `(project, issue)` what
`cost-report.sh` charges (tokens in input-token equivalents with raw per-model
counts beside them and, since `actuals_version` 1.1 (#1281), weighted
per-model totals on issue rows; agent and operator time, with an issue's agent
busy time by kind and, since 1.2 (#1343), its busy and waiting spans per
machine; the sessions they came from) with the rows
`milestones.sh --all --json` reports (§13.5). It reuses both producers'
machine output: one cost-report `collect()` pass, read as the same row
objects cost-report's `--json` prints, and one milestones run per project (up
to 6 at once).
It writes no devdoc, state or tracker; the document goes owner-only under
`devagent_home`, and an `--out` under a project's dirs or inside a git work tree
is refused. Every source consulted is a `sources` row, `ok` or `missing`; a
missing source never fails the build, and a project whose milestones source is
missing has null (not empty) milestones. Output is sorted and byte-identical
over unchanged inputs apart from `generated_at`. The file carries its own
`actuals_version` (MAJOR.MINOR, the portfolio's version rules); a new minor
ships with a portfolio schema minor.

The portfolio (§13.4) only reads the file: it never runs a build. It copies
each row's object unchanged into the matching slot and field, and the file's
`sources` (reduced, without `detail`) and `inputs.hosts` into the top-level
`actuals`. When the file is missing, unreadable, unusable or more than 7 days
older than the document it leaves them all null with one `actuals_unavailable`
entry per project, whose `cause` says which.
Cleanup refreshes the file inside its `[archive]` gate: an age check against
`[archive].actuals_max_age_hours` (default 24, at most 168) or an
`actuals_version` below the writer's (#1281), and when stale a
detached `actuals.sh --if-stale` it does not wait for; the next close warns
once when that run failed, timed out, or wrote a document missing a source the
file it replaced had (a tracker outage; exit 4). The rebuild's files sit beside
the document in `devagent_home`: `actuals-rebuild.log` (its output; a failed
run's log is kept as `actuals-rebuild.log.1`), `actuals-rebuild.pid` and
`actuals-rebuild.status` (its exit status). Estimates (#736) and
forecasts (#742) read the same file. The command doc is `commands/actuals.md`;
the slot shapes are `docs/portfolio-schema.md`, "Actuals".

### 13.7 Plan estimates (#738)

The scope step writes one structured estimate line into the plan, the tighten
step confirms it with a second, and the impact step sets the estimate beside
the actuals it records (§13.6's cost-report figures) in one interim
comparison line. The skills are `skills/core-scope`, `skills/core-tighten`
and `skills/core-impact`; the reader is `scripts/plan-estimate.sh` (core
`scripts/lib/plan-estimate.py`).

**The lines.** Under the plan's `### Size estimate` heading:

```text
### Size estimate
- ~1250 LOC across N files; ~Y hours.
- Estimate (scope): {est: 3-5h, tok: 8-12M, prod: 400-600, tests: 500-700, docs: 100-200, other: 0}
- Estimate (confirmed): {est: 4-6h, tok: 10-14M}
```

Scope writes the `Estimate (scope)` line; tighten writes the
`Estimate (confirmed)` line directly below the scope line it confirms, always,
with the same values when the estimate stands. Nothing follows the closing
`}`. The block is a WBS metadata block and `est` and `tok` take §13.1's values
(#737): one number or a `low-high` range with one trailing unit, `est` in `h`,
`d` (8 agent hours) or `w` (40), `tok` in `k` or `M`, `?` when no estimate can
be given. `est` is agent wall time as `cost-report.sh --time` reports it and
`tok` price-weighted input-token equivalents; both cover the whole issue,
pull to cleanup, and on a revision what is already spent plus what remains.
The scope line also carries the four line bins (#937), `prod`, `tests`,
`docs` and `other`, each a line count (one number or a `low-high` range, no
unit); see **The size report** below. Other keys are legal and kept. A revision that appends a scope evaluation
carries its own size section and lines; a re-draft that overwrites the plan
overwrites an earlier revision's estimate, which then survives only in the
devdoc's git history.

**Reading rules**, in order:

1. Lines are the `\n`-separated lines of the text, one trailing `\r` dropped,
   numbered from 1. Fenced lines are skipped, headings inside them included:
   one linear pass over wbs-parser's `_FENCE_RE`, where an opener with no
   closer runs to the end of the file.
2. A heading whose text starts with `Size estimate` opens the section; any
   other heading closes it.
3. Inside the section, a line that fullmatches `ESTIMATE_LINE_RE` (a `-`, `*`
   or `+` bullet; `**` and backtick wrappers allowed) is an estimate line, and
   its block goes through wbs-parser's `_parse_meta_walk`, whose problems are
   reported. Any other line matching `ESTIMATE_NEAR_MISS_RE` (the label in any
   case, as a bullet, numbered item, blockquote or bare text), or holding a
   `{…}` block with an `est` or `tok` key under another label, is a near-miss.
4. The last estimate-shaped line in a section decides: an estimate line gives
   `present` with `source` its kind, a near-miss gives `unreadable`. With none,
   a near-miss match anywhere else outside a fence gives `unreadable`, and so
   does one inside a fence that never closes (a problem names the opener's
   line); with none at all the status is `absent`.
5. `est` and `tok` come from the deciding line only (no per-key fallback);
   string values are stripped, then classified by `classify_estimate`.
6. For a confirmed line, `changed` compares the class and bounds of `est` and
   of `tok` with the nearest earlier scope line; null when there is none.

| What happened | In the plan | Reader |
|---|---|---|
| tighten ran, estimate stands | confirmed line, same bounds | `confirmed`, `changed` false |
| tighten ran, estimate moved | confirmed line, new values; scope line untouched | `confirmed`, `changed` true |
| tighten skipped, not yet run, or not on the tier | no confirmed line after the last scope line | `scope` |
| scope wrote no line (older plan; tier without scope) | none | `absent` |

**The reader.** `read_estimate(text)`, `read_file(path)` and
`impact_line(result)`. A result has exactly eleven keys: `schema` (1),
`status` (`present`, `absent` or `unreadable`), `source` (`confirmed`, `scope`
or null), `changed` (bool or null), `line` (the deciding line's number or
null), `text` (its text or null), `est` and `tok` (`classify_estimate` dicts
or null), `meta` (the deciding block, every key, or null), `scope` (`line`,
`est` and `tok` of the scope line a confirmed line superseded, or null) and
`problems` (`line` and `message` for each near-miss, out-of-section line and
block problem). The CLI is `plan-estimate.sh [--json | --impact-line]
<imPlan.md>`, `--json` the default; it takes one path and resolves no
project, issue or state. Exit 0 `present`, 1 `absent` and 3 `unreadable` each
print one LF-terminated line on stdout and nothing on stderr; exit 2 is a
usage error or a file that cannot be read, and exit 4 an internal error, both
with stdout empty and a `plan-estimate: ` line on stderr.

**The size report (#937).** The four bins split an issue's changed lines by
what they are: `prod` production (source, scripts, executable prompt logic),
`tests` (tests, fixtures, harnesses), `docs` (README, spec, notes, prose) and
`other` (generated files, sample data, lock files). The scope step writes its
per-file estimates (`<N|N-M> <path>` per line, the path relative to the repo
root; `total` refuses an absolute one, exit 2) to
`<issue-dir>/analysis/<date>-size-listing.txt` and copies the output of
`size-bins.sh total --issue-dir <issue-dir> <listing>` into the line verbatim;
`est` and every bin must be measured, `tok` may be `?`.

- *The classifier*, `scripts/size-bins.sh` (core `scripts/lib/size-bins.py`),
  read-only: `classify (--project <p> | --issue-dir <d>) <path>...` prints
  `<bin>\t<path>\t<rule>` per path (rule `override:<i>`, `default:<pattern>`
  or `fallback`); `total (…) <listing>` prints
  `prod: <a>, tests: <b>, docs: <c>, other: <d>`, each `lo-hi` or one number
  when lo = hi; `check (… | --devdoc <dir>)` is silent with no override, prints
  `size-bins.toml ok: <n> entries` for a valid one and the malformed line for
  a broken one. Rules, first match wins: the project's override
  `<devdoc>/size-bins.toml` (one key, `bins`, an array of at most 500
  `[pattern, bin]` pairs; docs/configuration.md "Size bins"), then the
  defaults: tests `tests/**`, `test/**`, `test_*`, `*_test.*`, `*.test.*`,
  `*.spec.*`, `*.bats`; docs `docs/**`, `*.md`; other `*.lock`,
  `package-lock.json`, `pnpm-lock.yaml`, `go.sum`, `*.min.js`, `*.min.css`;
  anything else production. `**/` is any directories, `**` anything, `*` any
  run without `/`, `?` one character but `/`; a pattern with a `/` matches the
  whole path, one without the last component. A malformed override (also one
  that exists but cannot be read: `cannot be read: <reason>`) is refused by
  all three modes (exit 3), never replaced by the defaults. Exit 0
  ok, 1 the devdoc does not resolve, 2 usage or a bad listing line (its number
  named), 3 malformed override, 4 internal. Doctor runs `check --devdoc` per
  project and fails a malformed file.
- *The gate*, `plan-estimate.sh --size-check <imPlan.md>`, reads the deciding
  line and prints exactly one line: exit 0
  `size: prod:<P> tests:<T> docs:<D> other:<O> hours:<H>` (Decimal midpoints,
  `H` from `est` with `d` as 8 hours and `w` as 40; an integral midpoint prints
  with no point); exit 1 `size absent: no structured estimate`; exit 3
  `size incomplete: <reason>[; <reason>…]` (reasons for `est`, then the bins
  in order, then `tok`, which fails only when unparseable), or
  `estimate line unreadable at plan line <N>`, or
  `block problem at plan line <N>: <message>`. Scope runs it before logging:
  exit 1 or 3 rewrites that run's line once, a second failure halts. The split
  rules read the same line next (§13.9).
- *The estimate source reader*, `scripts/estimate-source.sh (--project <p>
  <issue> | --issue-dir <d>) <est|tok>` (core `scripts/lib/estimate-source.py`,
  `read_source(issue_dir, devdoc, issue, key)`), read-only, prints one JSON
  line (`schema`, `key`, `status` `value` or `unevaluated`, `source` `plan`,
  `wbs`, `estimates` or null, `path`, `line`, `class`, `raw`, `low`, `high`,
  `mid`). It walks three sources and stops at the first that carries the key:
  the plan's deciding estimate line; the issue's WBS leaf
  (`<devdoc>/WBS.md`); for `est` only, and only for an `Issue-<digits>` id,
  the newest `<devdoc>/estimates-<YYYY-MM-DD>-*.md` dated 2026-11-09 or later
  whose table (first header cell `#`, a cell `hours`) has a `#<n>` row, a bare
  number taking `h`. A placeholder, an unreadable source, a block problem or
  conflicting WBS leaves stop the walk as `unevaluated` with that class;
  nothing anywhere is `unevaluated`, class `absent`; a quarantined issue dir
  is `unevaluated`, class `quarantined`, unread. An unevaluated answer never
  carries a number. Exit 0 value, 1 unevaluated, 2 usage, 3 the devdoc does
  not resolve, 4 internal.

**The comparison line**, in `impact.md` under Quantifiable after the Workflow
lines. `--impact-line` prints one of:

```text
- Estimate vs actual (interim): agent time est 4-6h vs actual <agent wall>; tokens est 10-14M vs actual <cost> [estimate confirmed, changed from scope; interim: actuals stop at the impact step and count only the transcripts cost-report read]
- Estimate vs actual (interim): no structured estimate
- Estimate vs actual (interim): not measured (estimate line unreadable at plan line 12)
```

An estimate value prints raw when its class is `time` or `tokens`, else
`not measured (<reason>)`: `no est value`, `est is a placeholder`,
`est is not in h, d or w`, `est is unparseable`, or
`est block problem at plan line N` when the block walk reported a problem on
that line (for `tok` the same, less the unit reason). The mark is
`estimate confirmed, unchanged`, `estimate confirmed, changed from scope`,
`estimate confirmed, no scope line` or `estimate not confirmed`. The impact
skill replaces `<agent wall>` with the `agent wall N.NNh` figure of its
`- Workflow time:` line and `<cost>` with the `N.NM input-token equivalents`
figure of its `- Workflow cost:` line, never the unattributed pair's, and
computes no ratio. It writes two forms itself: a slot becomes
`not measured (Workflow time not measured)` or
`not measured (Workflow cost not measured)` when that side was recorded as not
measured, and any exit other than 0, 1 or 3, or empty stdout, records
`- Estimate vs actual (interim): not measured (plan-estimate failed: exit <N>)`.

**Tiers** (`templates/checklist-*.md`, the `## Revision 1` block):

| Tier | scope | tighten | impact | What the issue's record holds |
|---|---|---|---|---|
| standard, perf | yes | yes | yes | estimate, confirmation, comparison line |
| research | yes | no | no | estimate, never confirmed, no comparison |
| starter, docs-only, oneshot | no | no | no | no estimate, no comparison |

A `/devagent:revise` revision appends the standard-shaped block whatever the
tier, so it has all three steps. The reader keys on no tier: it reads the plan.

### 13.8 Estimates on WBS leaves (#754)

From the tighten step (7) on, an in-flight issue's `WBS.md` leaf carries the
step-7 confirmed estimate (§13.7). One write path, `write_estimates` in
`scripts/lib/wbs-estimate.py`, writes `est` and `tok`; it never replaces a
value the operator owns. Its callers: the step-7 entry point
`scripts/wbs-estimate.sh`, `wbs update`'s auto-add (through the same
`apply`), and the approval flow (#741).

**Provenance keys.** Each estimate key has one: `est_src` for `est`,
`tok_src` for `tok` (`wbs-parser.py` `PROVENANCE_KEYS`; both are recognized
keys, §13.1). The values devagent writes are `confirmed` (the plan's
confirmed estimate) and `derived` (an approved derivation, #741).
`estimate_provenance(meta, key)` is the one reading; the portfolio's
`est.src` calls it. An absent provenance key means the value is
operator-owned.

**Ownership record.** `<devdoc_dir>/WBS-ownership.jsonl`, beside `WBS.md`
(beside a symlinked `WBS.md`'s link), committed with it by cleanup (step 24)
through the owned pathspecs. UTF-8, LF, final newline; line 1 is the header,
each later line one entry, written by `json.dumps(obj, ensure_ascii=False)`
with its keys in this order, issue entries sorted by (issue, key), then path
entries by (path, key):

```text
{"devagent_wbs_ownership": 1}
{"issue": "Issue-754", "key": "est", "value": "4-6h", "src": "confirmed"}
{"path": ["Performance overhaul", "Write docs"], "key": "tok", "value": "1-3M", "src": "derived"}
```

The empty record is the header alone; a missing file reads as empty, and the
first write creates it. The record is **unreadable** when it is not UTF-8, a
non-blank line is not one JSON object (duplicate keys, conflict markers and a
truncated line included), line 1 is not exactly the header, an entry's keys
are not exactly `issue` or `path` plus `key`, `value`, `src`, a value has the
wrong shape (`key` not `est`/`tok`, `src` not `confirmed`/`derived`, an empty
string or list), two entries share a leaf and key, or the file cannot be
read for any reason but its absence. An unreadable record stops everything:
no estimate key is written or reconciled, its bytes stay, and one line names
the remedy: mid-merge (the path is unmerged), keep one header and one entry
line per leaf and key from both sides, then `git -C <devdoc> add WBS-ownership.jsonl`; tracked
with a readable committed copy, `git -C <devdoc> checkout -- WBS-ownership.jsonl`
(entries written since the last devDoc commit are lost; their keys read as orphans);
otherwise (untracked, or the committed copy is unreadable too) fix it by hand
or delete it, after which every devagent-written key reads as an orphan until
reset to `?w`.

**Leaf identity.** A node with an `issue` key is identified by that value as
written (a group too); a childless node without one by its ancestors' texts
and its own. An identity naming no node, or more than one, matches none.
Writes target childless nodes only; reconcile reads every node with a
provenance key or an entry. The leaf's value is the parsed meta value, and
it matches an entry when the strings are equal: re-quoting is not an edit, a
respelling with equal bounds is one.

**Reconcile** (K is `est` or `tok`, P its provenance key, E the record entry
for the leaf and K). Re-keying runs first: a path entry whose path names
exactly one node that now carries an `issue` key moves to that issue, unless
the issue already has an entry for K. Then:

| # | State of K on the leaf | Action | Line |
|---|---|---|---|
| 1 | E, no P | drop E | `marker-removed` |
| 2 | E, P is not E's `src` | drop E; P stays (an orphan from then on) | `src-changed` |
| 3 | E, P is E's `src`, value differs (deleted included) | remove P in place, keep the value, drop E | `hand-edit` |
| 4 | E, P is E's `src`, value matches | devagent-owned | none |
| 5 | no E, P is `confirmed` or `derived` | orphan; nothing changes | `orphan` (at most 20 per run) |
| 6 | no E, P holds another value | nothing changes | `unrecognised` |
| 7 | no E, no P | operator-owned or empty | none |

A removal the metadata-local edit cannot express is undone and reported
`uneditable`, and its entry is kept. `wbs update` also drops every entry
whose identity matches no node.

**Write rules** for a value V from source S (`confirmed`, `derived` or
`edited`), after reconcile:

| K on the leaf | S | Result |
|---|---|---|
| absent or placeholder (`?`, `?w`) | `confirmed`, `derived` | V written, P = S, E = (V, S) |
| absent or placeholder | `edited` | V written, P removed, no E |
| devagent-owned (row 4) | `confirmed` | V replaces the value, P = `confirmed`, E updated; the same V again is a no-op |
| anything else | any | kept: one `kept` line when V differs |

So resetting a value to `?w` hands the key back, and an approval (`derived`,
`edited`) never replaces a value.

**The write path.** `write_estimates(wbs_path, target, values, source, *,
sources=(), project=None, devdoc_dir=None, add_missing=False)` returns
`Result(rc, lines, wrote)`. `target` is `{"issue": id}`, found by
`same_issue` over `sources` (the config-built source table), or
`{"path": [...]}`; `source` has no default. The caller holds the devDoc
repository lock (§3.3) around the call: it parses `WBS.md` and loads the
record itself, reconciles the target leaf, applies the write rules, checks
that the edit is metadata-local, writes `WBS.md` through `write_markdown`
(one line changed, every other byte kept; or whole lines inserted for an
added leaf), then the record through `write_document`. Two rows naming the
issue, or an issue row with children, write nothing (rc 0); no row is rc 1
unless `add_missing`, which adds the leaf under `Unassigned` (not when a
`wbs-exclude` line names it). A record save that fails after the `WBS.md`
write is rc 1 with a line naming the remedy.

**The step-7 entry point.** `scripts/wbs-estimate.sh confirm [project]
[issue-id]`, run by `commands/tighten.md`: resolve the project, the scope
guard, the trust check, the quarantine marker guard, the issue dir; exit 0
when there is no `WBS.md`; read the plan's confirmed estimate unlocked; then
under the lock re-read it and call `write_estimates(..., "confirmed",
add_missing=True)`. Messages go to stderr (`wbs estimate: …`) and to the
issue's checklist log (`wbs_estimate: …`). Exit codes: 0 done (written,
nothing to copy, or values kept); 1 not completed: nothing written, or a
partial write its line names (the lock, an unreadable
`WBS.md` or record, a refused or failed write, a malformed estimate line that
is not the confirmed line), logged as `skipped (<cause>); re-run: …`; 2
usage, unknown project, unset `devdoc_dir`, no issue; 3 the confirmed line
itself is malformed. Trust and quarantine refusals keep their codes.

**`wbs update`'s record save.** The record is saved after `WBS.md`, in the
same hold. A failed save exits 4 when `WBS.md` was written (for keys the
auto-add just wrote, the line names the step-7 entry point's re-run after a
reset to `?w`; cleanup warns and points at that line) and 1 when `WBS.md`
is unchanged (a plain re-run).

**Commit window.** Only cleanup commits `WBS.md` and its ownership record,
so the two stay uncommitted from step 7 until the project's next cleanup; a
devDoc sync meanwhile can be refused `in-the-way` (§13.2 `update`).

### 13.9 Split rules at scope (#1318)

After `--size-check` passes (§13.7), the scope step runs
`scripts/scope-rules.sh <project> <issue>` (cores `scripts/lib/scope-rules.py`
and `scripts/lib/scope-rules.sh`). It is read-only, and it compares the Decimal
midpoints of the plan's deciding estimate line with three thresholds:

| Rule | Fires when | Key, shipped value | Effect |
|---|---|---|---|
| R1 | production > threshold | `split_r1_prod_lines`, 1000 | hold |
| R2 | production + tests >= threshold | `split_r2_code_lines`, 1500 | hold |
| T1 | hours > threshold | `split_t1_hours`, 7 | the flag `T1`, a split candidate; no hold |

`docs` and `other` lines never count. A key is read from `[project.<name>]`, then
`[defaults]`, then the shipped value, and the first layer that has it decides. A
value is a TOML number or a numeric string, above 0, at most 9999999, with at
most 20 decimal places; anything else is malformed. A malformed R1 or R2 value
holds, and the next layer is never used in its place. A malformed T1 value
prints a `warning:` line and the next layer applies. `/devagent:doctor` checks
both tables (docs/configuration.md "Split thresholds").

**Exits.** The script looks for a waiting answer first, then for waivers, then
evaluates the plan:

| Exit | Meaning | What scope does |
|---|---|---|
| 0 | no rule fired, or every fired rule is waived | logs and marks the step done |
| 1 | cannot tell: the devdoc, the questions, the config or the plan cannot be read, or the issue is quarantined | stops and reports |
| 2 | usage, or no such issue dir | stops and reports |
| 3 | the size line is absent or incomplete (`--size-check`'s line) | rewrites this run's line once |
| 4 | internal error | stops and reports |
| 5 | R1 or R2 fired with no waiver | holds on the split question |
| 6 | a malformed R1 or R2 threshold | holds on the threshold question |
| 7 | an answered scope question is not acted on yet | acts on it, then runs the script again |

**The record.** On exits 0 and 5 stdout is, in order: `thresholds:` (each value
and its layer), any `warning:`, one `R1:`, `R2:` and `T1:` line with its figures,
a `waived: <rule> (<record>)` line per waived rule, `flags:` (`none`, or from
`R1:waived`, `R2:waived`, `T1`), and then `log:` on exit 0 or `reason:` on exit 5.
Exit 6 prints `threshold:` lines and a `reason:`. On these three exits scope
copies the lines into its evaluation under `### Split rules`. It puts the `log:`
value in its checklist log line (`size=prod:150 tests:200 docs:40 other:0 hours:3,
flags=none`), and it holds through `scripts/scope-hold.sh <project> <issue>
<question-file>`, which runs the script again and gives `hold.sh` its `reason:`
value, so the model never types it. That script exits as `hold.sh` does, or 4 when
nothing holds any more. A held run prints no `log:` line and logs no completion.

**The questions** (§5.3's format, through `hold.sh`). The split question names
the fired rules and carries a proposed partition, or the reason no seam exists.
A seam is two or more non-empty groups of the issue's acceptance criteria, each
with its own tests, each mergeable given the earlier ones, with no AC dropped or
duplicated; the remainder keeps the issue number and comes first. Scope files
nothing and edits no tracker issue. Its options:

- `split-by-hand` (recommended): scope marks its step `[!]`, naming the record,
  until the operator has narrowed the issue, re-pulled it and re-drafted.
- `keep-whole`: a waiver.

The threshold question has one option, `retry`: the rules are read again. The
dialog shows `Leave it held` beside it, which is no answer.

**The waiver** is the answered question record itself: a blocking `scope` record
under `questions/` whose state is `done`, whose `Option:` is `keep-whole` and
whose `By:` is a value `answer.sh` writes. It covers the rules its `Reason:` names
as fired, and one that names none waives nothing: while a rule still holds, a
`warning:` line before the `reason:` names that record. A waiver lasts for the
life of the issue: a re-draft, a larger size or a newer answer to another scope
question does not end it. A waiver of R1 does not cover R2. A checklist log line
is never a waiver.

**Acting on an answer.** The run appends `## Scope evaluation (revision N)`,
logs `acted on question <NN> (<option>)`, then acts. The revision is short when
the plan still carries the evaluation the question names. A text-only answer
waives nothing. The ambiguity halt (more than three) comes before the split
rules, and the same run evaluates them once it is answered.

## 14. Status reports

### 14.1 Pin

`~/.claude/devagent/state/<project>.statusreport.toml` holds the last
pin timestamp. `/devagent:statusreport` rolls it forward to now;
`--no-pin` runs read-only. The pin moves only after the report is committed
to devdoc (under the §3.3 repository lock, the report file alone) or needed
no commit; a failed commit exits non-zero and leaves the pin (#749).

### 14.2 Data sources

- Per-issue `checklist.md` log entries with timestamps > pin
- Per-issue `STUCK` files (presence + mtime)
- `actualWork.md` deviation sections
- Source-repo `git log --since=<pin>`
- Devdoc-repo `git log --since=<pin>`
- `code/<backend>.sh mr-state` for shipped issues
- WBS for roll-up

### 14.3 Output

Written to `<devdoc>/StatusReports/YYYY-MM-DD.md`, committed if
`permissions.commit_devdoc=true`.

```markdown
# Status Report — volk — 2026-05-19 → 2026-05-26
Pin: 2026-05-19T14:30 → 2026-05-26T09:00 (6d 18h)

## Accomplished
- Issue-676 shipped → merged 2026-05-22 (PR #842)
- Issue-Fork-24 advanced steps 7→10

## Needs attention
### Stuck (1)
- Issue-Fork-12 — 11 days — "RFFT tap mismatch"
### Failed red-team (1)
- Issue-Fork-25 — 12 blocking findings on 2026-05-23
### Idle > 7d (2)
- Issue-203, Issue-Fork-13
### Poorly scoped (0)
### Dispatch-lint rejects (1)
- Issue-Fork-25 (2)

## WBS roll-up
<top-level milestones; expand only branches with active issues>

## Velocity & estimate
- Last 4 weeks: 2.3 issues/week shipped, median 4.1 days/issue
- Remaining WBS leaves: 18
- Estimated completion: 2026-08-14 ± 3 weeks
```

### 14.4 Detection heuristics

- **Stuck** — STUCK file present
- **Failed red-team** — most recent `redmr` log entry contains
  `blocking` with count > 0, and no subsequent passing `redmr` entry
- **Poorly scoped** — `scope` step logged ≥3 recommendations, or the
  log contains the word "ambiguity"
- **Idle** — `updated_at` > 7 days ago and step < 24
- **Dispatch-lint rejects** (#438) — count of `*.md` under the issue's
  `analysis/rejected/` archive (dispatched checker reports the linter rejected,
  #360). Issues with zero rejects are omitted from the list — no added noise.
  A `*-preship-delta-refused<N>.md` there is not counted (#1241): the linter
  passed that report, and preship's delta-check refused it. Nor is a
  `*-run<n>-retired<N>.md` (#1315): the linter passed that one too, and an abort
  or the held check (§5.2) set it aside.

### 14.5 Velocity & estimate

- Velocity = issues completed (step 24) per calendar week, computed
  over a configurable window (default 4 weeks)
- Estimate = (remaining WBS leaves) / velocity, rendered with `± X
  weeks` band based on observed variance
- Honest noise: v1 makes no attempt at precision and the report says
  so explicitly

## 15. Reap

`/devagent:reap [project]` scans for follow-up candidates:

- All `imPlan-potentialFutureEnhancements.md` files
- All `STUCK` files (unresolved blockers may warrant their own issue)
- All `actualWork.md` files for sections marked `### Follow-up` or
  containing the phrase "should be its own issue"
- All `lessonsLearned.md` entries tagged actionable

For each candidate, drafts a `Captures/<auto-slug>/draft.md` populated
from the matching `issue_template-*.md` with source citation
(`Found in Issue-676/imPlan-potentialFutureEnhancements.md line 42`).

Idempotent: content-hashes of reaped items live in
`~/.claude/devagent/state/<project>.reaped.toml`. A second run on the
same source produces nothing new.

After reap, captures flow through normal
`redissue` → `file` pipeline.

## 16. Revision flow

Post-MR feedback often requires re-walking the pipeline. Pattern:

1. `/devagent:comments` — fetch MR comments to
   `<issue-dir>/revisions/r<N>/comments.md`
2. `/devagent:revise` — increment revision counter, append a new
   `## Revision N` block to checklist with steps 2, 4–24 re-listed in file order as `[ ]` (the `revision_block`
   template, #76 — NOT a bare 1–15), log the revision start. Then
   `/devagent:next` resumes from `draft` with the comments in context.
   The by-name preship/closeout gates are revision-scoped to match, so
   a hand-built block that omits them would bypass those gates.

Original Revision 1 entries remain in the checklist. Log is shared
across revisions for chronological readability.

## 17. Skill integration mapping

| Step / command | Skill |
|---|---|
| draft | `superpowers:writing-plans` (or dispatched planner, #284) |
| branch | `superpowers:using-git-worktrees` |
| implement | `superpowers:executing-plans` |
| quality | `simplify` |
| review | `superpowers:requesting-code-review` |
| scope, improve, prune, tighten, redmr, preship, lessonslearned, impact, capture, scaffold, redissue, reap, document, draftmr | devAgent-shipped custom skills under `skills/core-*` |

All superpowers rows are preferences, not requirements (#541): the plugin carries no dependencies declaration. The three wrapping rows (draft / implement / review) carry per-step fallbacks + the install nudge when the plugin is absent; the branch row is a name-drop (worktree guidance, no invocation, no fallback needed).

Custom skills live in `~/src/devAgent/skills/` and follow superpowers
skill conventions (frontmatter, single-purpose, checklists where
applicable).

## 18. Static analyzers and sanitizers

Step 13 (`/devagent:analyze`) dispatches to a per-project analyzer family
selected by `analyze = cmake | shellcheck | none` in
`[project.<name>]` (#55/#117). All paths are diff-scoped (changed lines
only) and require a baseline ref — hence the commit-before-analyze
ordering. A per-phase analyzer failure fails the step loudly rather than
being swallowed (#117), and puts the step's row back to `[ ]`, an `[x]` from an earlier
run included (a `[!]` row stays, for unstuck). Preship refuses an unfinished shellcheck
scan while that family is configured (#692, §7.5). Output is written under
`<issue-dir>/analysis/YYYY-MM-DD-<tool>.txt`. The artifacts' `analyzer:` version
stamps travel whole into the MR body's `## Evidence` block, and preship checks them
there (#677; the rule sits beside the #654 platform bullets in §7.5 Wrong-scope
refusal, not §7.5 Dispatch contract).

Untracked, non-ignored source files are the one addition to that scope (#591):
`git diff` cannot see a file that was never `git add`-ed, so each is enumerated
read-only with `git ls-files --others --exclude-standard` and scoped as a WHOLE
FILE, with a progress line naming them in the artifact. The whole-file range is
acted on by the per-file tools (cpplint, codespell, ruff, flake8, bandit, mypy,
cmake-lint); the compile-database tools and `git clang-format` see an untracked
file only once the build / index knows it. Ignored files, files outside a `--files`
list, and anything under the analyzer's own build dirs (`build_dir`, its
`-asan`/`-ubsan`/`-tsan` siblings, any root-level `build-*`) stay out.

- **`cmake`** (C/C++ projects, the default) — `analyze-static.sh` wraps the
  36 KB `~/src/devAgent/static_analysis_diff.py` (cppcheck, cpplint,
  clang-tidy, scan-build, include-what-you-use), then `analyze-sanitizers.sh`
  runs ASan/UBSan/TSan against the same diff scope (separate toolchain and
  build dir, slower). Both run sequentially; no checklist sub-step tracking.
- **`shellcheck`** (bash projects, e.g. devAgent itself) — diff-scoped
  `shellcheck` over the changed shell lines, with the same changed-line
  novelty gate as the C path (only findings new vs the baseline count);
  untracked *.sh / *.bats / *.bash join that scope whole-file (#591). It measures the
  issue's recorded worktree, else `source_dir`, and stamps the commit, tree and branch
  into the artifact's header (#689; §7.5 Wrong-scope refusal). It reads shellcheck's
  JSON output, so neither the locale nor a file's name can hide a finding, and a scan
  whose output is unreadable or names a missing file is a failed one; its range diff
  ignores the user's git diff settings, `GIT_*` diff variables and `diff` attributes (#695).
  Since #1066 the scope also takes a file with no extension whose shebang names `sh`,
  `bash` or `bats`, and two more legs run: SC2314 over the `*.bats` files, and flake8 over
  the `*.py` files. One `NEW findings:` line, written after every leg has finished, counts
  them all. A leg that did not run says so and does not fail the step; one that failed
  makes the whole scan a failed one, with no counts.
- **`none`** — the step self-marks `[-]` with a logged reason (projects with
  no analyzable source, e.g. docs-only repos).

**`analyze_timeout` (#351).** A per-phase budget in seconds for the `cmake`
analyze legs (configure / build / ctest), default 1800. It bounds a hung build
or test that would otherwise wedge an `--auto` chain forever; a leg exceeding it
fails step 13 (#117). Set it in `[project.<name>]` (raise for a large/slow ctest
suite); `shellcheck`/`none` projects ignore it.

**Build-dir keying (#117).** The sanitizer and static build dirs are keyed
per project **and** issue — `build-<project>-<issue>[-<tag>]/` — so concurrent
`--auto` chains that share one source tree never collide on a build directory;
cleanup removes them.

## 19. Testing strategy

- Shell scripts under `scripts/`: `bats` test harness in `tests/`
- Python helpers (including `static_analysis_diff.py`): `pytest`
- Backend scripts mocked via fixture servers (no live API calls in CI)
- Per-step integration test: scaffold a fake issue dir, run the step,
  assert checklist updates and log entries
- Doctor command must pass against a reference `config.toml` fixture

## 20. Open questions for future versions

- **v2 candidates:**
  - `--keyring` mode for auth storage (libsecret/Keychain/wincred)
  - WBS Gantt / MS Project / OpenProject renderers
  - Auto-priority shifts: `/devagent:next` opting to suggest a
    different issue when current is `[?]` blocked
  - Issue dependency graph visualization

- **v3 candidates:**
  - Custom in-house tracker backend (replacing GitLab/JIRA in some
    projects)
  - Cross-project epic coordination
  - Cost rollups feeding budget tracking
  - Multi-operator support (handoff between humans, attribution)

- **Deliberately out of scope:**
  - Cloud-hosted CI orchestration
  - Real-time collaboration / shared sessions
  - Replacing git itself
  - Replacing the project tracker UI

## 21. Implementation phasing within v1

Even though all commands are v1, build order matters. Suggested
phasing for the implementation plan:

1. **Foundation:** `config.toml` loader, state files, secrets dir,
   `doctor`, `init`, checklist library, log library
2. **Pull family:** `pull`, `where`, `next`, `status`, `catchup`,
   `stuck`, `unstuck`, `park`, `resume`, `switch`
3. **Workflow (script steps):** `branch`, `commit`, `analyze`, `ship`,
   `mergetoall`, `cleanup`, `sync`
4. **Workflow (skill steps):** `draft`, `scope`, `improve`, `prune`,
   `tighten`, `implement`, `quality`, `document`, `draftmr`,
   `review`, `redmr`, `impact`, `lessonslearned`
5. **Capture family:** `capture`, `scaffold`, `redissue`, `file`,
   `reap`
6. **Revision family:** `comments`, `revise`
7. **WBS + status:** `wbs`, `statusreport`, `updatewbs`, `portfolio`
8. **Auth subsystem:** `auth create|store|rotate|destroy|status|exec`
9. **Tooling:** `depends`, `grep`, `history`, `template`
10. **Backends:** ship with `github` complete; `gitlab` + `jira` +
    `custom` stubs with contract tests

This ordering ensures the context-preservation core is functional
before workflow commands need it.
