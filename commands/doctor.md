---
description: Validate config, state, paths, and template resolution.
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[project]"
---

Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/doctor.sh" [project]`. With no argument, doctor runs against
every project in `~/.claude/devagent/config.toml` and reports each one.
With a project argument, only that project is checked.

doctor checks structural concerns (config parses; required project fields
present; source_dir/devdoc_dir exist; state file mode 600; secrets dir mode
700; checklist template resolves; and — #541, global phase — whether the
recommended `superpowers` plugin is installed and enabled, WARN + install
hint when it is absent or disabled — deliberately silent when the CLI is
missing or errors, an undetermined state, not an absence claim) and, via
the auth doctor hook, auth-secret presence and reachability.

doctor also clears the hook stamps (`state/hook-stamps/`, #1234), so every guard
hook's next call re-reads `config.toml`: run it after putting a config in place
with an old mtime.

Forward arguments verbatim.

With a trust policy on the host (spec §3.8, #713), doctor's first global
block reports it: the policy's location and digest, an empty or shadowed
location, the worker account (`whoami`) per scope, the hardenings met and not
met (`system_policy` reads unverified until #902), a set `GH_TOKEN` or
`GITHUB_TOKEN`, a non-default `GH_HOST`/`GITLAB_HOST`, and more than one gh
account (one `gh auth status --hostname <h>` call per GitHub host, doctor
only). A host-level refusal there exits 9 (or 10) before the per-project
checks. With no policy the block is absent.

The `[prerequisites]` block (#986) reports the base toolchain: `bash` 4.4 or
later, `git`, a usable `python3` (3.11 or later, or 3.8-3.10 with `tomli`) and
`jq`. It is the first global block, or comes right after the trust block when a
policy is on the host. The `python3` probe runs without `-I` and from an empty
temporary directory, the way devagent's scripts run it, so a user-site `tomli`
counts. `jq` is FAIL when it is missing and a project needs it (a GitHub, GitLab
or Jira issue backend, a GitHub or GitLab code backend, or `git_guard` on), SKIP
when nothing configured needs it, and WARN when the config cannot be read to
tell. Each FAIL carries a one-line remedy; on Git Bash (`uname -s`) it names the
Windows fix, and a failing `python3` under `WindowsApps` is named as the
probable Store alias. A `bash` or `python3` FAIL stops doctor with a stop line
and exit 1, because the remaining checks cannot run; a `git` or `jq` FAIL counts
toward exit 1 but the per-project checks still run. With a policy on the host
and a broken `python3`, the trust block refuses first (exit 9) and the
`[prerequisites]` block does not print.

Two global #731 checks, both warn-only: `claude transcript retention` when
`cleanupPeriodDays` in `${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json` is not
set, 30 or less, or not a number (Claude Code deletes transcripts older than
that; set it above 30, e.g. 99999), and `transcript archive` when
`[archive].transcripts_dir` is set but `<transcripts_dir>/<host_id>/last-run`
is missing or more than 7 days old, or the `[archive]` table is refused. Both
read only; neither writes the archive.

Per project, the tracker-mapping check (#710, warn-only) flags `github_labels`/`gitlab_labels` keys no transition reads, the retired keys and a nested `issue_workflow.<backend>_labels` table. With `transition_issue = true` it also asks the tracker (`state-exists`, up to three calls per tracker, so a network call) whether each mapped label or status exists, and skips when the tracker is unreachable or unauthenticated. One global check warns while a process-global per-stage override (`DEVAGENT_GITHUB_LABEL_<STAGE>` and its GitLab/JIRA kin) or a retired env name is set.

Per project, `default_issue_source` (#1099): OK when set to `"origin"` or `"fork"` naming a source whose `backend` is set; FAIL on any other value, a source with no `backend`, or an unreadable config (the same resolver a flagless `/devagent:pull` dies through); WARN when both `issue_source` and `issue_source_fork` are configured and the key is unset; silent otherwise.

Per project, two #885 checks (warn-only): `permissions.merge_mr` set without `permissions.merge_to_all_prs` (merge_mr now approves merging the PR at step 20, mergemr, and no longer gates mergetoall), and a devdoc override of a `checklist-*.md` or `revision_block.md` template that has a `ship` row but no `mergemr` row (the merge step would not run or gate closeout).

Per project, `potholes register size (<workflow|project> layer)` (#1359) shows what the readers load from each private register layer, in triggers (one per citation) and bytes: `triggers 87 of 100, bytes 27438`. OK below 90% of a ceiling or with none set (`(no ceiling)`), WARN from 90% (`plan a curation`) and above it (`a curation is due`), FAIL when the file cannot be read or measured; an absent layer has no row. The ceiling keys, `potholes_workflow_max_triggers` and `potholes_workflow_max_bytes` in the table that names the shared file and `potholes_max_triggers` and `potholes_max_bytes` in `[project.<name>.paths]`, print only a FAIL: a value that is not a whole number above 0, a misspelled key, or one in the wrong one of `[paths]`, `[project.<name>.paths]`, `[defaults]` and `[project.<name>]` (the last two never hold a ceiling). A curation is an operator's edit of the layer file, outside any issue; `/devagent:curate` drafts one for the operator to approve (#1360), and the row above its ceiling names it.

Per project, `potholes_workflow register: <path|not configured|absent>` names the shared workflow register the project resolves (FAIL on a relative path or unreadable config). One global #611 row, WARN only: `seed carries no private project name` runs the
private-project-name predicate over the shipped `templates/potholes.md` for
every non-public project key in the LIVE config (the suite canary skips until
the seed is curated; doctor is ungated; an unreadable seed, or a missing seed/fixture, is a FAIL — the check never silently skips). A key
absent from the suite fixture `tests/fixtures/private-project-names.txt` is
reported as INFO only — that fixture must never be the first disclosure of a
private name into the public repo, so new projects are checked live, not added.

With no argument, after the per-project checks, doctor prints a `[capacity]`
block (#743). It runs `scripts/capacity.sh`, which resolves the `[capacity]`
and `[project.<name>.capacity]` tables, and prints one of:
`OK   capacity: not declared (forecasting off)` (no `[capacity]` table);
`OK   capacity: <H> operator h/week, pool of <L> lanes, <T> weighted tokens/week (<binding>)`;
one `FAIL` row per violation (`capacity: <where>: <rule>`, reader exit 3);
or `FAIL capacity: reader failed (exit <N>)` for any other outcome (exit 4 is a
config that is missing, unreadable or not valid TOML), so a fault never reads
as "not declared". Each reader warning (an unknown key, a project table whose
only key is `capacity`) is a WARN row that adds no error. With a project
argument the block is not printed. The keys, rules and document are in
`docs/configuration.md` "Capacity".
