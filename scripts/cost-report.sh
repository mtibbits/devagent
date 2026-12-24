#!/usr/bin/env bash
# scripts/cost-report.sh — token cost per (project, issue) and per workflow step,
# read from this machine's Claude Code session transcripts (every dir with
# --project, --all-dirs or --overhead; else this directory's) and, with
# --archive, from a scripts/archive-transcripts.sh archive (.jsonl.gz, every
# host partition). --transcripts overrides the every-dir read.
#   cost-report.sh [--project P] [--issue Issue-N|Issue-Fork-N] [--summary | --json] [--all-dirs]
#                  [--transcripts <dir>]... [--archive <dir>] [--overhead]
#                  [--time [--idle-gap MIN] [--tool-gap MIN] [--attention-cap MIN]]
#                  [--since <date-or-time>]
# --archive alone reads only the archive; --all-dirs, --project, --overhead or
# --transcripts add the live dirs. One API call is counted once across every
# file read.
# With --project or --issue (and no --overhead), a subagent transcript charged
# to and launched under only pairs the report will not print is not read, except in a
# report that prints (no project)/(no issue) (#1053).
# --json prints one JSON object per (project, issue) with its transcript sources
# and, under "raw", its unweighted token counts per model and class (#735).
# --time adds a time line per pair: agent wall time (the headline: the union of
# busy intervals), agent busy time (their sum over parallel transcripts) and
# operator time with its event counts. A tool wait counts up to --tool-gap
# (default 60), any other interval up to --idle-gap (5), all or nothing; an
# operator event adds its latency up to --attention-cap (15), else counts a
# return after absence. The rule line echoes the three values.
# --time also splits busy time per step and by kind (model, tests, ci,
# devagent, git, agents, other; a heuristic, #1167): the full report adds a
# per-step time table under each cost table, --summary a
# `<pair> busy by kind: …` line after each time line, and --json the keys
# busy_by_kind_s and steps.
# --overhead reports the (no project)/(no issue) calls as per-project overhead,
# each call placed by the first rule that applies: (1) hint — the most recent
# earlier typed /devagent:<cmd> naming a known project and no issue, or Bash
# DEVAGENT_PROJECT=<known project>, in the same session (a hint never changes a
# pair, and lasts until the next hint); (2) cwd — the record's cwd lies under a
# project's source_dir, worktree_root (default <source_dir>-wt) or devdoc_dir,
# longest match, per the spec's path-containment rule; (3) else
# (unassigned) <cwd>. Lines: `<project>/(overhead): <summary>; hint N, cwd N`
# (calls each rule placed), then `(unassigned) <cwd>: <summary>`. Calls and
# totals add up to the (no project)/(no issue) line; session counts can
# overlap across lines. --overhead reads every dir and refuses --issue and
# --time; --project P prints only P's line.
# --since <date-or-time> (#1229) does not read a session whose file and every
# file under its subagents dir were last written more than one day (a fixed
# margin) before the anchor. A date is 00:00 UTC and a time with no offset is
# UTC. One stderr line counts them: `cost-report: since <anchor>: N session(s)
# not read`. It needs --issue and refuses --overhead. The <project>/<Issue-N>
# pair keeps its calls when nothing charged to it predates the window; the
# (no project)/<Issue-N> pair, and projects named only in an unread file's
# dispatch headers (not in config.toml), can shrink, and a command typed with
# such a project is charged to the pair in force, which can be the target pair.
# The impact step (22) records `--project <project> --issue <Issue-N> --summary --time --since <created>`
# in impact.md, so a workflow change can be judged against what an issue
# actually cost.
set -euo pipefail
exec python3 "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/cost-report.py" "$@"
