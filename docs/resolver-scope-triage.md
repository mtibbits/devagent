# Resolver-scope triage (#572)

The 27 scripts that resolve the active project — the 26 call sites of
`active_resolve_project` plus `next.sh`, which calls
`active_resolve_project_src` directly — classified PROTECTED (a wrong scope
writes, verifies, or transitions against the wrong project; the site calls
`active_guard_scope`) or EXEMPT (read-only and self-identifying; no guard).
Line anchors are at the pre-change baseline `86efe8c`, except the `rederive.sh`
row, re-anchored after #590 moved its guard, and the `evidence-stamp.sh`,
`quarantine-check.sh` and `claims-check.sh` rows, added by #894, #714 and #1122 at
their own commits, the `wbs-exclude.sh` row, added by #761 at its own commit,
the `milestones.sh` row, added by #734 at its own commit, the
`wbs-estimate.sh` row, added by #754 at its own commit, and the
`issue-resolve.sh` row, added by #1098 at its own commit, and the
`efficiency.sh` row, added by #1168 at its own commit.

Derivation (the sweep test `tests/resolver-scope-triage.bats` re-runs this and
diffs it against the rows below):

```bash
grep -rln 'active_resolve_project' scripts/ \
  | grep -v '^scripts/lib/active.sh$' | grep -v '^scripts/wbs.sh$'   # 27 files
```

Excluded non-members: `scripts/lib/active.sh` (defines the resolver) and
`scripts/wbs.sh` (comment-only match at `:5`; a pure dispatcher that `exec`s
`wbs-init.sh` / `wbs-update.sh` / `wbs-order.sh` / `wbs-exclude.sh` / `wbs-show.sh`,
all listed).

| script | class | reason | `config_is_project` |
|---|---|---|---|
| `born-red.sh` | PROTECTED | creates worktrees at another project's `baseline_sha` and writes the gate artifact `commit.sh` reads — a wrong scope greens or FLAGs the wrong issue | validates (`:40`) |
| `checklist-init.sh` | PROTECTED | resolved project selects the per-project checklist template (§12 registry, `:38-39`); a wrong scope writes another project's template into the named issue dir | no-validation |
| `claims-check.sh` | PROTECTED | print-only verdict about another project's `mr.md` (#1122): reports its stale claims for the preship preflight to correct, after running git and a pytest collection in that project's resolved tree | validates (`:114`) |
| `comments.sh` | PROTECTED | writes `<issue-dir>/revisions/r<N>/comments.md` and appends a `## Log` line in the resolved project | no-validation |
| `depends.sh` | PROTECTED | `depends_add` records into another project's dependency graph; the read-only `list` and `check` forms share the same resolution site (`check` alone validates the name) | no-validation |
| `efficiency.sh` | PROTECTED | writes `EfficiencyReviews/<host>/<date>.md` into another project's devdoc from that project's cost-report figures (#1168); `--close` marks it closed and commits it there | validates (`:72`) |
| `evidence-stamp.sh` | PROTECTED | rewrites the `## Evidence` block of another project's `mr.md` from that project's suite-count artifact (#894) — the write side of `preship-evidence.sh`'s verdict | validates (`:94`) |
| `grep.sh` | EXEMPT | read-only search; every output line is prefixed with the issue-dir path, so a wrong scope is self-identifying and leaves no record | no-validation |
| `history.sh` | EXEMPT | read-only chronological print with the same self-identifying path prefix | no-validation |
| `issue-resolve.sh` | EXEMPT | read-only (#1098): prints the full id a bare issue number names for the project it resolved, the same walk `quarantine-check.sh` runs, so the guard and the step agree; it writes nothing and the step that acts on the id runs its own scope guard | validates (`:54`) |
| `milestones.sh` | EXEMPT | read-only report (#734); the first output line names the project (`milestones: <project> scope: …`), so a wrong scope is self-identifying, and it writes no file | validates (`:99`) |
| `next.sh` | PROTECTED | dispatches and execs write-capable step scripts against the resolved project and refreshes the global pointer; largest blast radius of the set. An issue argument (#884) picks the issue, not the project, so the guard still runs | validates (`:53`) |
| `preship-evidence.sh` | PROTECTED | emits a PASS/FAIL verdict about another project's MR — the print-only PROTECTED site (#572's second observed misfire) | validates (`:36`) |
| `quarantine-check.sh` | PROTECTED | the first action of every skill-backed step command (#714), except one loaded straight from a matching `next.sh` dispatch, which re-runs the trust and quarantine checks just before printing it (#1228); in trust scope it re-applies the quarantine label on the tracker, writes the issue's `QUARANTINE` marker and clears the shared slot — a wrong scope does that to another project's issue, or stops the step on it | validates (`:32`) |
| `record-scope.sh` | PROTECTED | writes `.devagent-scope` into another project's issue dir, driving `commit_autostage` | validates (`:29`) |
| `rederive.sh` | PROTECTED | writes `analysis/<date>-rederive.txt` into another project's issue dir and runs a best-effort `git fetch` in its `source_dir` (#590) | validates (`:34`) |
| `revise.sh` | PROTECTED | appends a revision block to another project's `checklist.md` and mutates its state | no-validation |
| `run-suite.sh` | PROTECTED | `cd`s into another project's resolved tree (`worktree_path` else `source_dir`, #571), runs its suite and writes the canonical evidence artifact | validates (`:38`) |
| `statusreport.sh` | PROTECTED | writes `StatusReports/<date>.md`, then `git add` + `git commit -s` in another project's devdoc repo and pins its state | validates (`:46`) |
| `template.sh` | EXEMPT | read-only resolver/printer; the `# === template <key> (layer=<L>) ===` banner names the resolved file, so a wrong scope is self-identifying — and it is the workflow's hottest script, called with `--project` at five sites | no-validation |
| `transition-draft-start.sh` | PROTECTED | the only OFF-MACHINE effect: fires a real `on_draft_start` tracker transition for `transition_issue = true` projects | no-validation |
| `wbs-estimate.sh` | PROTECTED | writes the confirmed estimate onto another project's `WBS.md` leaf and its ownership record `WBS-ownership.jsonl` (#754; step 7), and logs to that issue's checklist | validates (`:65`) |
| `wbs-exclude.sh` | PROTECTED | inserts a `wbs-exclude` line into another project's committed `WBS.md` (#761) | validates (`:82`) |
| `wbs-init.sh` | PROTECTED | scaffolds `<devdoc>/WBS.md` in another project | validates (`:36`) |
| `wbs-order.sh` | PROTECTED | reorders another project's committed `WBS.md` (#803; the same write as `wbs-update.sh`'s order pass) | validates (`:67`) |
| `wbs-show.sh` | EXEMPT | read-only render of another project's WBS; no write, no verdict | validates (`:39`) |
| `wbs-update.sh` | PROTECTED | rewrites another project's committed `WBS.md` (#572's first observed misfire) | validates (`:53`) |

Counts: **21 PROTECTED, 5 EXEMPT; 18 validate, 8 no-validation.** The eight
non-validating sites are `checklist-init`, `comments`, `depends`, `grep`,
`history`, `revise`, `template`, `transition-draft-start`. Four of those eight
are PROTECTED (`checklist-init`, `comments`, `revise`,
`transition-draft-start`) — follow-up candidates for adding validation, out of
scope for #572 (AC1 records the status only).

## Blind spot (register: Issue-558)

This table classifies **sites**, not forms: `depends.sh` and `next.sh` each
carry both a read-only and a write-capable form behind one resolution site, so
the table protects the site at its worst form. A future read-only subcommand
added to a PROTECTED script inherits the guard; that is the safe direction.
The guard itself cannot decide a scope when `$PWD` is under no configured
`source_dir` — that branch allows with a warning naming the resolved project
and its resolution source (see `active_guard_scope` in `scripts/lib/active.sh`).
Its fast path also cannot see NESTED configured source_dirs: cwd inside an
inner project satisfies the resolved outer project's ancestor walk and is
allowed. No configured projects nest today; the fast path's header says to
drop it if they ever do. A git WORKTREE of a project (`branch.sh`'s
`<source_dir>-wt` convention) is likewise outside every configured
`source_dir`, so invocations from inside one land on the warned UNDECIDABLE
branch — a known workflow-internal shape. The SCOPE question stays undecidable
there (#572's domain, unchanged); the TREE question now has an answer:
`active_guard_tree` (#571, `scripts/lib/active.sh`) refuses an evidence run
invoked from a linked worktree — or an equal-`origin` clone — of the tree it
would measure, via exactly the `git rev-parse --git-common-dir` derivation the
earlier follow-up candidate here named.
