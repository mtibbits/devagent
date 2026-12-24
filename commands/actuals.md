---
description: Build the per-issue actuals document (tokens, time, sessions and dated milestones per issue) that the portfolio reads
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*"), Bash(bash "${CLAUDE_PLUGIN_ROOT}/scripts/*" *)
argument-hint: "[--archive DIR] [--project P] [--out PATH | --stdout] [--if-stale]"
---

# /devagent:actuals

**Usage:** `/devagent:actuals [--archive DIR] [--project P] [--out PATH | --stdout] [--if-stale]`

Builds one JSON document (#735) that joins, per `(project, issue)`, what
`cost-report.sh` charges (tokens, agent and operator time, the sessions they
came from) with the dated events `milestones.sh` reports. By default it writes
`<devagent_home>/actuals.json` (`~/.claude/devagent/actuals.json`), which
`/devagent:portfolio` copies into each issue's `actuals` slot, each project's
`actuals` field and the document's top-level `actuals`
(`docs/portfolio-schema.md`, "Actuals"). Estimates (#736) and forecasts (#742)
read the same file, so nothing parses report text.

## Run the script

Run it with the longest Bash tool timeout (600000 ms): it reads every
transcript and runs one `milestones.sh <project> --all --json` per project.

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/actuals.sh" $ARGUMENTS
```

The written form prints one line, `actuals: wrote <path> (<i> issues, <p>
projects, <m> missing sources)`; relay it. With `--stdout`, redirect stdout
to a new temporary file (`>"$(mktemp)"`, or a file in your scratch directory)
and do not page the document into the conversation: it lists every issue's
sessions and milestones. Name the file and offer to read one issue's row.
Relay any `actuals: WARNING:` line (a project's milestones run failed; its
rows are missing and the document says so). Exits `1` and `2`: print stderr
and stop.

## Options

- **`--archive DIR`** reads only that `scripts/archive-transcripts.sh` archive
  (`<DIR>/<host>/<cwd-slug>/<session>.jsonl.gz`), every host in it, and no
  live transcript. Without it: every live transcript dir under
  `${CLAUDE_CONFIG_DIR:-~/.claude}/projects`, plus `[archive].transcripts_dir`
  when it is configured and accepted. One API call is counted once however
  many copies are read; this host's own archive partition is skipped for a
  cwd dir whose files are all still live.
- **`--project P`** keeps P's issue rows and overhead and drops the
  unassigned rows. It needs `--out` or `--stdout`: the default file stays the
  all-projects document the portfolio reads (the portfolio treats a
  one-project document as unusable).
- **`--out PATH`** writes there instead. Refused, exit 2 and nothing written:
  a path under any configured project's `devdoc_dir`, `source_dir` or
  worktree root (cleanup commits and pushes devdoc dirs), and a path inside a
  git work tree.
- **`--stdout`** prints the document instead of writing it.
- **`--if-stale`** is cleanup's call: it does nothing (exit 0, no output, no
  milestones call) while `<devagent_home>/actuals.json` is a usable document
  written by this `actuals_version` and younger than
  `[archive].actuals_max_age_hours` (default 24), and rebuilds it otherwise:
  missing, unreadable, not an actuals document, a one-project document, dated
  in the future, or written by an older `actuals_version` (#1281). It takes
  no `--out`, `--stdout` or `--project`.

Flags take `--flag value` or `--flag=value`. An empty value, an unknown flag
or a positional argument is a usage error.

## The document

Keys are sorted at every level and rows are sorted (issues by project and
issue, projects by project, unassigned by cwd, sources by source, project and
detail); sessions and milestones keep their producers' order. Two runs over
unchanged inputs differ only in `generated_at`. UTF-8, LF, 2-space indent.

```json
{
  "actuals_version": "1.2",
  "generated_at": "2026-11-23T06:20:00Z",
  "inputs": {"archive": "/home/me/private/claude-transcripts", "hosts": ["laptop", "local"], "project": null},
  "issues": [
    {"project": "alpha", "issue": "Issue-4", "actuals": {
      "milestones": [{"at": "2026-11-01T14:02:11Z", "event": "opened", "source": "https://github.com/acme/alpha/issues/4"},
                     {"at": "2026-11-02T09:15-05:00", "event": "step_done", "revision": 1,
                      "source": "Issue-4/checklist.md:31", "step": "draft"}],
      "sessions": [{"cwd_slug": "-work-alpha", "host": "laptop", "session": "0b7c2f1e-…"}],
      "time": {"agent_busy_s": 5400.0, "agent_wall_s": 4980.5, "fallback_events": 0,
               "operator_events": 12, "operator_s": 610.0, "returns_after_absence": 2,
               "kinds": {"agents": {"main": 0.0, "subagents": 0.0}, "ci": {"main": 0.0, "subagents": 0.0},
                         "devagent": {"main": 300.0, "subagents": 0.0}, "git": {"main": 100.0, "subagents": 0.0},
                         "model": {"main": 3000.0, "subagents": 900.0}, "other": {"main": 500.0, "subagents": 0.0},
                         "tests": {"main": 600.0, "subagents": 0.0}},
               "spans": {"busy": [{"host": "laptop", "start": "2026-11-02T12:36:20Z", "end": "2026-11-02T13:50:42Z"},
                                  {"host": "laptop", "start": "2026-11-02T14:06:05Z", "end": "2026-11-02T14:14:43Z"}],
                         "waiting": [{"host": "laptop", "start": "2026-11-02T13:50:42Z", "end": "2026-11-02T14:06:05Z"}]}},
      "tokens": {"main": 1700000.0, "subagents": 329120.0, "total": 2029120.0,
                 "by_model": {"claude-opus-5-5": 2029120.0},
                 "raw": [{"cache_read": 15800000, "cache_write_1h": 120000, "cache_write_5m": 0,
                          "input": 3120, "model": "claude-opus-5-5", "output": 41200}]}}}
  ],
  "projects": [{"project": "alpha", "actuals": {"overhead": {
    "rules": {"cwd": 14, "hint": 3}, "sessions": ["…"], "tokens": {"…": "…"}}}}],
  "unassigned": [{"cwd": "/home/me", "sessions": ["…"], "tokens": {"…": "…"}}],
  "sources": [{"source": "archive", "project": null, "status": "ok", "detail": "/home/me/private/claude-transcripts"}],
  "time_rule": {"attention_cap_s": 900.0, "idle_gap_s": 300.0, "tool_gap_s": 3600.0, "waiting_min_s": 180.0}
}
```

- **`tokens`** are cost-report's input-token equivalents (input 1, cache read
  0.1, cache write 1.25 for 5m or 2 for 1h, output 5): `total` = `main` +
  `subagents` is the headline. **`raw`** holds the unweighted counts per
  `message.model`, main and subagent calls together; weighted, they sum to
  `total` to rounding. A call with no model is `(unknown)`; a model whose
  counts are all zero has no entry.
- **`tokens.by_model`** (issue rows only, since 1.1, #1281): each `raw` row's
  model to that row's weighted total, rounded to 2 decimals; the values sum to
  `total` to rounding. One set of weights serves every model, so a model's
  share is a share of weighted tokens, not of cost. Overhead and unassigned
  rows have no `by_model`.
- **`time`** is cost-report's `--time` figures in seconds, under `time_rule`.
- **`time.kinds`** (issue rows only, since 1.1, #1281): cost-report's
  `--time` busy seconds per kind (`busy_by_kind_s`, #1167), as kind →
  `{"main": s, "subagents": s}`, values unchanged. Every kind cost-report
  defines is present (0 when none) and together they sum to `agent_busy_s` to
  rounding. The kind set follows cost-report's `KINDS` and is open: a reader
  ignores a kind it does not know, and adding a kind needs no schema change and
  no `actuals_version` minor. The `devagent`/`other` split is
  version-dependent: `devagent` is matched against the running plugin's
  `scripts/` tree, so rebuilding over old transcripts after a script is renamed
  or removed moves its waits to `other`.
- **`time.spans`** (issue rows only, since 1.2, #1343): when the issue was
  worked on and when it waited for the operator. Two lists of
  `{host, start, end}`, in UTC, sorted by start, end and host. The spans of
  several sessions on one machine are joined, so within one kind one host's
  spans do not overlap. Both ends are cut to the whole second: neighbours can
  touch, and a span under a second can have equal ends.
  - `busy`: a session, main or subagent, was working on the issue, by
    `time_rule`. With every session on one host, the lengths sum to
    `agent_wall_s`, within a second per span.
  - `waiting`: a main session had ended its turn, asked a question or shown a
    permission prompt, and the operator had not yet replied. It ends at the
    operator's next input, by the operator events `--time` counts; an
    interrupt is one. Nights count. A wait shorter than three minutes
    (`time_rule.waiting_min_s`) is left out.
  - Where a wait starts: at the record that ended the turn or asked the
    question, or at the operator's last input if that is later. A tool's
    permission prompt is not dated in the transcript, so its wait starts at
    the record before the answer, and it includes the tool's own run. A
    question can be open while another call still runs, so a waiting span can
    overlap a busy one.
  - What leaves no wait, so that the time can be missing from both lists:
    - a turn nobody answered later in the same transcript (it cannot say
      whether the session still waited or had been left, for example at a
      phase break continued in a new session);
    - the time after a typed command that no turn answers, such as
      `/compact`: the wait ends at the command, and a night after it is not
      recorded;
    - a message typed after an interrupt or an API error;
    - a gap that ends in an automated message (a task notification, a
      hand-back, a peer message), and a message typed after one that the
      session had not answered yet;
    - a tool prompt that was denied, or approved with "don't ask again", and
      any prompt from a subagent's tool: those gaps count as busy, up to
      `time_rule`'s limits.
  - A wait belongs to the issue in force when it starts. A session left open
    after its issue finished adds waiting to that issue until the operator
    types again; a reader that wants only the time before the finish cuts it
    there.
  - `host` is the archive partition. A live transcript's span carries this
    machine's `host_id` (from `[archive]`, else the archiver's default host
    name), not the `local` of `sessions[].host`, so a machine's live and
    archived sessions have one name. A session found under two hosts is named
    by the copy read first.
- **Absent means not measured.** A file below `actuals_version` 1.1 has no
  `kinds` or `by_model`, and one below 1.2 no `spans`, `step` or `revision`; a
  reader treats their absence as not measured, never as 0. A 1.2 issue row in
  which nothing was timed has no `spans` either. One with measured time and no
  wait has `"waiting": []`.
- **`sessions`** name where each figure came from: the archive host (`local`
  for a live dir), the transcript dir and the session id.
- **`milestones`** are milestones.sh's rows in its order: `at`, `event` and
  `source`, and since 1.2 (#1343) `step` (on `step_done` and `step_note`) and
  `revision` (on every checklist event) where it gives them. Its `name`,
  `reason` and `mr` are not kept: a log line's name can be free text.

Empty forms. An issue with milestones but no transcript calls has
`"sessions": [], "time": null, "tokens": null` (so no `kinds`, `spans` or
`by_model` either). An issue with calls but no
milestones has `"milestones": []`. **`"milestones": null` means the project's
milestones run failed outright** (it exited non-zero or printed no whole JSON
Lines): not known, which is not the same as no events. A run that completed
with one of its own sources missing (a tracker outage: a header `missing`
entry) still gives arrays of the events it did read, checklist rows only for
example; the `sources` rows say which source was missing. A project with no
overhead has `"overhead": null`. With no transcript and no milestones at all,
the document still writes, with empty lists and `missing` source rows.

**Keys.** Rows are keyed `(project, issue)` as written. Calls cost-report
charges to `(no project)/(no issue)` are not an issue row: they appear once,
as a project's `overhead` (placed by a session hint or the working directory)
or as an `unassigned` row per working directory. A pair whose project is
`(no project)`, or a project that is not configured, stays under that name;
the portfolio has no slot for it and ignores the row. Known gaps include:
a fork issue reached only by a typed bare number with no `--fork`, or by a
flagless pull whose result has no `pulled` line, is charged to `Issue-N` until
the next dispatch header cost-report reads; a pull with no typed command moves
nothing until then; and Jira-style keys (`ABC-123`) are kept as each producer
writes them, with no cross-producer reconciliation.

## Sources

`sources` has one row per source consulted, `ok` or `missing`, with a detail:

<!-- editor: tests/test_portfolio.py::test_doc_lists_every_source_label checks the
     first column between these markers. -->
<!-- actuals-sources:start -->
| Source | Rows |
|---|---|
| `archive` | The archive read (`ok`, its dir) or why none was (`missing`: no `[archive].transcripts_dir`, a refused `[archive]` table, an unreadable dir). |
| `live` | The live transcript root, without `--archive` only. |
| `transcript` | One `missing` row per transcript file skipped or truncated, and per unreadable archive host dir; the rest is still read. |
| `milestones` | One per project: `ok`, or `missing` as `exit <N>: <last stderr line>` (or `output is not whole JSON Lines`). Each stderr line of a successful run adds an `ok` row with that line. |
| `tracker`, `fork tracker`, `mr`, `fork mr` | milestones.sh's own `missing` header entries, detail verbatim, per project. |
<!-- actuals-sources:end -->

A missing source is a row, never a failure.

The portfolio document carries these rows without their detail, one per distinct
`source`, `project` and `status`, and `inputs.hosts` beside them. A row that
names a project not in that document is dropped
([`docs/portfolio-schema.md`](../docs/portfolio-schema.md), "Actuals").

## Exit status

| Exit | Meaning |
|---|---|
| `0` | Written, printed, or skipped as fresh (`--if-stale`). |
| `1` | The config is missing or invalid, or `--project` names an unknown project. |
| `2` | A usage error, `--archive` not a directory, a refused or unwritable output, or a refused `[archive].actuals_max_age_hours`. Nothing is written. |
| `4` | `--if-stale` only: written, but a source the replaced file had is now missing (a tracker outage, say). One `actuals: WARNING:` line names them; cleanup reports it at the next close. |

## Privacy

The document lists project names, session ids, transcript dir names, working
directories and machine names: the archive's host names, and since 1.2 this
machine's own on each span of a live session. With the spans it also shows
when the operator was working and when they were away. Spans and milestone rows
hold no text from a session. It is written owner-only (file `0600`, new dirs `0700`),
atomically, and never under a project's dirs or inside a git work tree. Do
not commit it or paste it into an issue; quote figures instead.

## Cost and the cleanup rebuild

A build reads every transcript once (one cost-report pass, time and overhead
included) and runs one `milestones.sh --all --json` per project, up to 6 at
once, each making one tracker `issue-list` call per configured source and its
MR lookups. Measured at #735 on one host with 14 projects: the transcript pass
took about 10 s over 895 MB in 24 dirs, and a whole build about 64 s, bounded
by the largest project's own milestones run (devagent, about 10,000 rows).

Cleanup (step 24) checks the file's age inside its `[archive]` gate, after
the archive run, and when it is stale starts `actuals.sh --if-stale` in the
background without waiting (`commands/cleanup.md`, "Actuals rebuild"); a host
without an `[archive]` table builds actuals on demand only.
`[archive].actuals_max_age_hours` (`0 < x <= 168`, default 24) sets the age;
168 is the portfolio's 7-day stale line. **A plugin older than #735 refuses an
`[archive]` table that sets this key** (it stops archiving, with a warning):
set it only after every install that reads the config is upgraded.

## Versions

`actuals_version` is the file's own MAJOR.MINOR, under the version rules of
`docs/portfolio-schema.md`. The portfolio reads minors up to its own (`1.2`);
a newer minor, or another major, makes the file unusable until the plugin is
upgraded. A new `actuals_version` minor ships with a portfolio schema minor:
`1.1` (#1281, `time.kinds` and `tokens.by_model`) with schema 1.5, and `1.2`
(#1343, `time.spans`, and `step` and `revision` on milestone rows) with schema
1.8.

A plugin at an older minor treats a newer file as unusable, and `--if-stale`
rebuilds a file below its own minor however fresh. So two installs on
different releases that share one `devagent_home` each rebuild the other's
file on every close: accepted, since that deployment is rare; upgrade both.
