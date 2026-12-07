# tests/ layout

## Discovery

`bats tests/` discovers only top-level `tests/*.bats` files — it does
**not** recurse. Library tests therefore use the flat naming
convention `tests/lib_<topic>.bats` (e.g. `tests/lib_depends.bats`).
Anything under `tests/lib/` is for sourcing (helpers, the fixture
server, etc.), not direct discovery.
`tests/bench/` holds hand-run benchmarks and is not discovered.

## Helpers

The plugin grew across 10 plans, each of which introduced its own
bats helper for project/fixture setup. They overlap heavily but were
not consolidated during plan execution. Current state:

| Helper                              | Origin   | Primary callers                           |
|-------------------------------------|----------|-------------------------------------------|
| `tests/lib/bats-helpers.bash`       | Plan 1   | `checklist-*`, `catchup`, etc.            |
| `tests/helpers/common.bash`         | Plan 3   | `analyze*`, `branch`, `ship`, `cleanup`   |
| `tests/helpers.bash`                | Plan 5   | capture-family                            |
| `tests/helpers/auth_setup.bash`     | Plan 8   | `auth_*`                                  |
| `tests/helpers/fixtures.bash`       | Plan 6   | `revision_*`                              |
| `tests/lib/_helpers.bash`           | Plan 9   | `lib_depends`, `lib_history`, `lib_template_resolve` |
| `tests/lib/fixture-server.sh`       | Plan 10  | `issue-gitlab`, `code-gitlab`, `issue-jira`, `backend-*` |
| `tests/lib/contract-helpers.bash`   | Plan 10  | `backend-{github,gitlab,jira}`            |

A future polish pass could fold these into a single
`tests/lib/devagent-test.bash` with composable setup functions
(`setup_project`, `setup_secrets_env`, `setup_fixture_http`, etc.).
Risk: touches every test file. Reward: small. Deferred.

## Backend contract suite

The single CI gate for backend conformance is
`bats tests/backend-contract.bats`. It shells out to
`tests/backend-{github,gitlab,jira,custom}.bats` so failures are
attributed to the right backend.

`backend-github.bats` currently skips because the github backend uses
the `gh` CLI exclusively (no REST path). See the comment at the top
of that file for what would need to change to make it run.

## Parallel execution

When a project sets `suite_jobs = N` (N > 1) in its `config.toml`,
`scripts/run-suite.sh` runs this suite with `bats --jobs N
--no-parallelize-within-files` (#593): test FILES run N at a time, the tests
inside one file still run in order. Every `.bats` file must therefore be
hermetic at file granularity — the rules the Issue-593 audit verified and that
a new file inherits:

- HOME and the devagent state dir come from a setup layer (`helpers/common`,
  `lib/bats-helpers` + `setup_tmp_devagent_home`, `helpers/auth_setup`,
  `helpers/fixtures`, `lib/_helpers`, `helpers.bash`), never the real
  `~/.claude/devagent`.
- Fixtures live under `$BATS_TEST_TMPDIR` or a `mktemp` path; never create a
  fixed path such as `/tmp/<name>` (passing one as a config VALUE is fine).
- Nothing writes into the plugin tree (`$PLUGIN_ROOT`, `$BATS_TEST_DIRNAME/..`).
- Git identity is per-repo under tmp; `lib/hermetic-env.bash` nulls the global
  config, TZ and locale, and unsets the session pins, `DEVAGENT_SUITE_JOBS`,
  `DEVAGENT_FETCH_TIMEOUT`, `DEVAGENT_COLLECT_TIMEOUT`, `DEVAGENT_BC_MAX_PAGES`,
  `BC_MAX_PAGES`, `DEVAGENT_DEVDOC_LOCK_DEADLINE`, `DEVAGENT_DEVDOC_SYNC_SECS`,
  `DEVAGENT_LAUNCH_QUERY_SECS`, the launcher's `DEVAGENT_UNATTENDED` marker, and
  the watchdog's `CLAUDE_CODE_SESSION_ID` and `DEVAGENT_WATCHDOG_TRANSCRIPT` (those
  three on every source, so a test that needs one sets it after its fixtures). It also
  unsets `CLAUDE_CONFIG_DIR` and `DA_HOME`, but only the first time a shell
  sources it (`_DEVAGENT_HERMETIC_HOMES`), so a harness that re-sources it
  inside a test keeps the `DA_HOME` its `setup()` exported.
- Network fixtures use `lib/fixture-server.sh`, which picks a free port from the
  OS. The probe→bind window between picking the port and the server process
  binding it is a known residual (unobserved so far); a `server did not come up`
  failure under `suite_jobs > 1` is the shape to suspect.
- A nested `bats` inside a test stays serial (bats does not export its job count).

A test that passes serially and fails only under `suite_jobs > 1` is a
hermeticity defect in that test; fix the test, do not set `suite_jobs = 1`.

## Suite timing

`scripts/ci/suite-timing.sh` (#1266) measures what this suite costs and where the
time goes: per file, per test, per CI shard. It only observes. It changes no test
and no gate; only `ci-weights` writes the table the CI shard placement reads, a table
that balances shards and never selects. It runs on Linux only (it reads `/proc` and
bash's `EPOCHREALTIME`). Its subcommands are `profile` and `report` (one bats
process per file, one file at a time), `table` (the data file),
`setup-cost` (what each test pays before and around its body), `host` (CPU
facts and load), `ci-shards` (shard walls and queue time of green CI runs, at any
shard count), `ci-files` (per-file summed test times of one CI run, from the
`--timing` lines the CI shards log, with each shard's CPU and balance) and
`ci-weights` (the same read, written as `scripts/ci/suite-weights.txt`). A run is
`<run-id>` (its latest attempt) or `<run-id>/<attempt>`; only a full re-run is a
sample, since a re-run of failed jobs copies the other shards' old steps. Each
subcommand's usage is in the script's header.

Numbers taken on a loaded box are not a baseline. Run the local recipe only when
no other session is loading the machine, and record `host` before and after.

### Recipe

Run from the repo root. `<out>` is a new, empty directory outside the tree;
`<Issue-N>` names the issue the run belongs to.

```bash
# 1. Host facts before.
scripts/ci/suite-timing.sh host

# 2. The whole suite as devagent runs it, at 6 jobs, timed.
s=$(date +%s); env DEVAGENT_SUITE_JOBS=6 bash scripts/run-suite.sh devagent <Issue-N>; rc=$?
echo "wall=$(( $(date +%s) - s ))s rc=$rc"

# 3. Per-file profile: one bats process per file, one file at a time.
scripts/ci/suite-timing.sh profile <out>/profile $(find tests -maxdepth 1 -name '*.bats' | LC_ALL=C sort)
scripts/ci/suite-timing.sh report <out>/profile > <out>/report.md

# 4. Setup cost of the ten files with the largest wall (the first ten rows of report.md).
scripts/ci/suite-timing.sh setup-cost <file>...

# 5. pytest, timed on its own.
s=$(date +%s); python3 -m pytest tests/ -q -p no:cacheprovider; echo "wall=$(( $(date +%s) - s ))s"

# 6. Host facts after; then the data file.
scripts/ci/suite-timing.sh host
scripts/ci/suite-timing.sh table <out>/profile "master <sha7> plus <what else>" > scripts/ci/suite-times.txt
```

CI, from existing runs (no push needed):

```bash
gh run list -R mtibbits/devagent --workflow "test suite" --branch master --status success \
  -L 20 --json databaseId,headSha
scripts/ci/suite-timing.sh ci-shards -R mtibbits/devagent <run-id>...
# Per-file summed test times of one run whose shards ran --timing, counted in a
# tree checked out at that run's commit. For a pull_request run that commit is
# GitHub's merge of the PR into its base: git fetch origin pull/<N>/merge, then
# git checkout --detach FETCH_HEAD (or git merge --no-ff <head> on the base).
scripts/ci/suite-timing.sh ci-files -R mtibbits/devagent <run-id>[/<attempt>] <tree>
# The CI weights table, from any green master run, <tree> at its head (#1034):
scripts/ci/suite-timing.sh ci-weights -R mtibbits/devagent <run-id> <tree> > scripts/ci/suite-weights.txt
```

### Local baseline, 2026-12-04

- Subject: master 4ba6695 plus the #1266 tool at e9c419b. Later edits confined
  to the tool, its tests and fixtures, the workflow or docs do not affect other
  files' walls.
- Box: `nproc` 8, Intel(R) Core(TM) i7-6770HQ CPU @ 2.60GHz, ext4; bats
  1.13.0. 1-minute load 0.57 before and 1.02 after; the after reading is the
  run's own serial cells.
- `run-suite.sh` at 6 jobs (`DEVAGENT_SUITE_JOBS=6`): wall 1650 s, rc 0. The
  wall includes run-suite's bounded `ls-remote` of origin and its pytest leg.
  bats plan 6066, ok 6066, not ok 0; pytest 3511 passed.
- pytest timed on its own: 56 s, 3511 passed, 13 skipped.
- Per-file profile, one file at a time: the walls sum to 6720.2 s, of which
  6337.2 s is inside tests; 78 tests skipped. Its floor, an empty file of 20
  empty tests, takes 0.8 s.

### 20 slowest files

A dated snapshot: the first 20 rows of `report`'s file table for the baseline
above. All 293 files are in `scripts/ci/suite-times.txt`. "outside tests s" is
the file's wall minus its tests: bats start-up, `setup_file`/`teardown_file`,
and each test's process start and file re-sourcing.

| file | wall s | tests s | outside tests s | tests | skips |
|---|--:|--:|--:|--:|--:|
| mergemr.bats | 707.2 | 691.0 | 16.2 | 191 | 0 |
| doctor-prereqs.bats | 225.5 | 223.7 | 1.8 | 24 | 0 |
| doctor.bats | 208.3 | 205.1 | 3.3 | 50 | 0 |
| cleanup.bats | 206.3 | 198.6 | 7.7 | 96 | 1 |
| preship-deferred-parse.bats | 152.5 | 151.1 | 1.4 | 24 | 0 |
| sow-release.bats | 132.9 | 131.5 | 1.4 | 20 | 0 |
| next.bats | 130.2 | 123.9 | 6.3 | 98 | 0 |
| merge-forward.bats | 130.0 | 127.0 | 3.1 | 58 | 0 |
| human-pass.bats | 126.2 | 125.0 | 1.2 | 19 | 0 |
| pull.bats | 118.3 | 113.2 | 5.1 | 86 | 0 |
| preship-evidence.bats | 114.9 | 110.0 | 4.9 | 79 | 0 |
| ship.bats | 104.8 | 101.9 | 2.9 | 49 | 0 |
| provenance-pull.bats | 98.8 | 97.5 | 1.3 | 20 | 0 |
| backend-contract.bats | 96.1 | 95.5 | 0.6 | 11 | 0 |
| wbs.bats | 96.1 | 87.7 | 8.4 | 107 | 0 |
| claims-check.bats | 95.2 | 90.1 | 5.0 | 80 | 0 |
| doctor-capacity.bats | 93.7 | 92.4 | 1.3 | 17 | 0 |
| floor-pull.bats | 84.4 | 83.0 | 1.4 | 21 | 0 |
| suite-platform.bats | 82.1 | 79.3 | 2.8 | 46 | 0 |
| trusted-comments-pull.bats | 74.3 | 73.0 | 1.3 | 21 | 0 |

### Setup cost

`setup-cost` over the ten files above with the largest wall, same box and
subject. "setup ms per test" is the median per-test time a file's `setup` and
`teardown` add (a probe file with the hooks against a control without them);
"outside ms per test" is the remaining per-test cost outside the test body;
"estimate s" is (setup + outside) × tests, what that per-test cost adds up to
across the file; "once ms" is the one-time remainder. The two wall-based
columns are as noisy as the box: a negative "once ms" (down to about -1.1 s
here) is noise, and the same noise sits in that row's "outside" column with
the opposite sign, spread over its tests, so a small "outside" figure on a
row with a large negative "once ms" is not signal.

| file | setup ms per test | outside ms per test | tests | estimate s | once ms |
|---|--:|--:|--:|--:|--:|
| mergemr.bats | 299 | 21 | 191 | 61.1 | 14 |
| doctor-prereqs.bats | 613 | 45 | 24 | 15.8 | -408 |
| doctor.bats | 612 | 30 | 50 | 32.1 | 249 |
| cleanup.bats | 190 | 29 | 96 | 21.0 | 146 |
| preship-deferred-parse.bats | 70 | 55 | 24 | 3.0 | -1089 |
| sow-release.bats | 101 | 16 | 20 | 2.3 | 280 |
| next.bats | 39 | 34 | 98 | 7.2 | -293 |
| merge-forward.bats | 246 | 8 | 58 | 14.7 | 277 |
| human-pass.bats | 67 | 9 | 19 | 1.4 | 302 |
| pull.bats | 34 | -1 | 86 | 2.9 | 302 |

### CI

The bats shards' walls on the nine latest green `master` runs at or before
4ba6695 (`ci-shards`, read 2026-12-03). The rows span different shard
memberships, since each added file moves every file after it one shard on, so
they are not like for like.

| run | commit | files | shard 1 s | shard 2 s | shard 3 s | shard 4 s | slowest |
|---|---|--:|--:|--:|--:|--:|---|
| 47221352364 | 4ba6695 | 292 | 783 | 633 | 855 | 304 | 855 s (shard 3) |
| 47033179901 | 151a00b | 288 | 523 | 656 | 577 | 626 | 656 s (shard 2) |
| 47020861968 | e6d7900 | 288 | 634 | 661 | 491 | 657 | 661 s (shard 2) |
| 46890192228 | 1206ac2 | 284 | 623 | 927 | 461 | 987 | 987 s (shard 4) |
| 46889942334 | 8312739 | 284 | 434 | 995 | 493 | 934 | 995 s (shard 2) |
| 46806257229 | 3fb93c4 | 282 | 544 | 742 | 382 | 781 | 781 s (shard 4) |
| 46801071125 | afe66ad | 282 | 643 | 1114 | 535 | 562 | 1114 s (shard 2) |
| 46792283951 | 4e9d020 | 282 | 738 | 754 | 365 | 607 | 754 s (shard 2) |
| 46783218141 | c4a1387 | 280 | 418 | 625 | 566 | 845 | 845 s (shard 4) |

median of the slowest shard over 9 green runs: 845 s

### Ranking and choice (#1034)

#1034 sets out to cut CI's slowest bats shard; this records what the numbers above
ranked and predicted, and what was chosen. No fourteen-shard run is measured here yet. Its local runs used the recipe's steps 1, 2 and the first line of 6, at 6
jobs, on the box of the 2026-12-04 baseline.

| Shape | Sum | Balanced share | Largest files (none is above the share) |
|---|--:|--:|---|
| Local, 6 jobs (`suite-times.txt`, `4ba6695`, 293 files, file walls) | 6720 s | 1120 s a worker | `mergemr` 707 s (0.63 of a share), `doctor-prereqs` 226, `doctor` 208, `cleanup` 206 |
| CI, 4 shards of 2 jobs (run 47478423089, `7a847c8`, 296 files, summed test s) | 4182 s | 1046 s a shard, 523 s a worker | `mergemr` 483 s (0.92 of a worker's share), `doctor` 143, `cleanup` 131 |

- Setup is not the cost: setup plus per-test overhead is 161.5 s of the ten largest
  files' 2137 s of wall (7.6%; `doctor.bats` is highest at 15%).
- Locally, six workers cannot beat 6720 / 6 = 1120 s, and the measured 1650 s is about
  70 s of serial test gathering, 56 s of pytest and a bats leg 1.31x the uncontended
  schedule on the baseline box (4 cores, 8 threads). The floor at 6 jobs is near 1600 s; file order
  could buy 3%.
- In CI, `mergemr.bats` ran its 483 s of tests in one stream, so the shard that held
  it could not finish under about 490 s in any shape.

Predicted CI slowest shard (a list schedule at 2 jobs on run 47478423089's per-file
times, plus 0.27 s a file of gathering; median = fast runner x 1.45, to 1.5 at twelve
shards and more):

| Shape | Fast runner | Median |
|---|--:|--:|
| Position split, 4 shards (before #1034) | 629 s | 808 s measured (latest nine runs), 820 s (latest 30) |
| By cost, 4 shards, `mergemr` split | 547 s | about 770 s |
| By cost, 8 / 10 shards, split | 277 / 222 s | about 400 / 325 s |
| By cost, 12 shards, split | 186 s | about 270 to 280 s |
| **By cost, 14 shards, split** | **160 s** | **about 235 s** |

Chosen: split `mergemr.bats` into four files along its section headings (the same 191
test names); place files by cost with `scripts/ci/suite-shard.sh` from
`scripts/ci/suite-weights.txt` (run 47478423089's position split had shard sums of
max/min 1.47; the table's own fourteen-shard loads are 313 to 314 s, and a new file no
longer shifts the heavy ones); fourteen shards of 2 jobs (twelve's margin is
spent by growth: the suite grew 3.5% in two days); one required `bats shards` gate
(`scripts/ci/suite-gate.sh`), so a later count needs no ruleset edit. Not chosen:
cheaper per-test setup (at most 7.6% of the largest files), longest-first order in
`run-suite.sh` (at most 3.7% of the local bats leg, for a change to every project's
runner), `--jobs` above 2 in CI (no run at more jobs exists; each file runs slower at
4 jobs), within-file parallelism (not re-measured on the 4-vCPU runner).

Runners differ. Over the 30 latest green runs the same shard at the same file count
varies by up to 1.55x between runs (84 samples; 26% are at least 1.3x their fastest).
In two instrumented runs of one file list, the one slow shard (808 s against 561 s,
1.44x) ran on an AMD EPYC 7763, the other seven on an Intel Xeon 6975P-C. So a run's
raw shard sums measure the runners as much as the split: `ci-files` grades balance
within one CPU model. Its `priced:` line is the table's own view of the membership: at
the commit the run tested it is the sharder's load, near 1.00 by construction, so it
grades nothing; set against each shard's summed seconds it shows a stale table.
One run's ranking holds for another: the fourteen-shard placement priced with PR run
47476879727's per-file seconds spreads 1.29 max/min, 1.04 once that run's one EPYC
shard is scaled to the Xeon class.

The table is `ci-weights` on master run 47478423089, with `mergemr.bats` replaced by
four rows summed from that run's per-test times by part; the table's header holds both
commands. Refresh it from any green master run and replace the whole file. A file with
no row weighs 15 s and its shard's log names it, so nothing reddens for a missing row.
Refresh it, in its own pull request, when a master run's shard logs name more than five
`unlisted` files, or when `ci-shards` puts the median slowest shard of recent green
master runs above 300 s.

The local target is revised, the one allowed revision: from "at most 900 s" to "the
after-run is at most 1.05 x the before-run, same box, base and job count", reported as
no regression beyond the measured band (one pair supports no finer verdict). 900 s
would take about 45% less work per test, and the only work-cutting candidate is worth
under 8%; the local wall is a follow-up issue.

The before-run, 2026-12-06: `7a847c8`, the baseline box (`nproc` 8, i7-6770HQ), 6
jobs, wall 1660 s, rc 0; bats 6209 of 6209, pytest 3512 passed. The after-run, taken at
the pull request's final head, is in its description; the measured after-tables are a
follow-up for this section.
