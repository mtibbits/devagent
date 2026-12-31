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
  `DEVAGENT_DEVDOC_INDEX_WAIT_MS`, `DEVAGENT_DEVDOC_INDEX_POLL_MS`,
  `DEVAGENT_LAUNCH_QUERY_SECS`, ship's and mergetoall's `DEVAGENT_SHIP_READ_SECS`,
  `DEVAGENT_SHIP_PUSH_SECS`, `DEVAGENT_SHIP_CREATE_SECS` and
  `DEVAGENT_MERGETOALL_PUSH_SECS`, the launcher's `DEVAGENT_UNATTENDED` marker, and
  the watchdog's `CLAUDE_CODE_SESSION_ID` and `DEVAGENT_WATCHDOG_TRANSCRIPT` (those
  three on every source, so a test that needs one sets it after its fixtures). On
  every source it also unsets the suite slot's (#1278) reentrancy token
  `DEVAGENT_SUITE_SLOT_TOKEN` and its test seams, which the slot reads only under
  `DEVAGENT_SUITE_SLOT_TEST_SEAMS=1`: `DEVAGENT_SUITE_SLOT_TEST_SEAMS`,
  `DEVAGENT_SUITE_SLOT_BEAT_SECS`, `DEVAGENT_SUITE_SLOT_POLL_SECS`,
  `DEVAGENT_SUITE_SLOT_STALE_POLLS`, `DEVAGENT_SUITE_SLOT_NOTE_SECS`,
  `DEVAGENT_SUITE_SLOT_TOUCH_SECS`, `DEVAGENT_SUITE_SLOT_GAP_SECS`,
  `DEVAGENT_SUITE_SLOT_CLOCK_SKEW`, `DEVAGENT_SUITE_SLOT_TRACE`,
  `DEVAGENT_SUITE_SLOT_RECHECK_GATE` and `DEVAGENT_SUITE_SLOT_MKDIR_GATE`. The same
  goes for the wrapped runs' test seams (#973): `DEVAGENT_RUNS_TEST_SEAMS`,
  `DEVAGENT_RUNS_GRACE_MS`, `DEVAGENT_RUNS_BOUND_MS` and
  `DEVAGENT_RUNS_KILL_FAILS`, and for those of the WSL sweep (#974):
  `DEVAGENT_RUNS_WSL_STUB`, `DEVAGENT_RUNS_LXSS`, `DEVAGENT_RUNS_HOST`,
  `DEVAGENT_RUNS_WSL_BOUND_MS`, `DEVAGENT_RUNS_PID_WAIT_MS` and
  `DEVAGENT_RUNS_GUARD_IDLE`. An inherited `WSLENV` is unset too. On Git Bash it then
  exports `DEVAGENT_RUNS_TEST_SEAMS=1` and `DEVAGENT_RUNS_LXSS=absent`, so no test
  reaches the developer's own distros; only `long-run-wsl-real.bats` does, and only the
  one `DEVAGENT_TEST_WSL_DISTRO` names. It keeps `DEVAGENT_RUN_TOKEN`, which ties a test's
  processes to the wrapped run the suite is part of: a test asserts on its last
  word, or removes it for a command that must not have it. It also
  unsets `CLAUDE_CONFIG_DIR` and `DA_HOME`, but only the first time a shell
  sources it (`_DEVAGENT_HERMETIC_HOMES`), so a harness that re-sources it
  inside a test keeps the `DA_HOME` its `setup()` exported.
- Network fixtures use `lib/fixture-server.sh`, which picks a free port from the
  OS. The probe→bind window between picking the port and the server process
  binding it is a known residual (unobserved so far); a `server did not come up`
  failure under `suite_jobs > 1` is the shape to suspect.
- A nested `bats` inside a test stays serial (bats does not export its job count).
- A test stops every harness process it starts (a probe, a holder, a fixture
  server) in its own teardown, after its assertions, by PID or by a process group
  it created. A product-started process that the product should have ended gets a
  failing assertion or a filed bug, never a silent kill (#1275).
- `teardown_tmp_devagent_home` removes the `$BATS_TEST_TMPDIR` of a test whose
  body passed, a skipped test's too (#1275). It keeps the dir when the body
  failed, under `--no-tempdir-cleanup`, when removing `DA_HOME` failed, and when
  `PATH` reaches into it (a stub dir there: bats still runs commands after the
  teardown). A teardown reads nothing under it after that call, and a later test
  never reads an earlier test's. State shared across tests goes in
  `$BATS_FILE_TMPDIR`. A test whose cwd is its scratch is released too, on Git
  Bash as on Linux (`tests/fixtures/scratch-release/release.bats`, t4).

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

# 2. The whole suite as devagent runs it, at 6 jobs, timed. The run writes the
#    issue's <date>-suite-count.txt and replaces that day's kept <date>-suite.tap
#    (#857) and appends to its suite-runs.log (#1293): copy the issue's existing
#    *-suite-count.txt and *-suite.tap files and suite-runs.log aside first, and
#    put them back afterwards.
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

## Suite memory

`scripts/ci/suite-timing.sh` also measures what this suite costs in memory, and
which tests leave processes running (#1268). It only observes: it changes no test,
no shard and no gate, and it ends a leftover process only to finish its own
measurement. Linux only.

- `profile --mem auto|cgroup|pss` runs each file, one at a time, under a watcher
  (`scripts/ci/_suite_timing_watch.py`) and writes one `mem.txt` line per file,
  plus `leftovers.txt`.
- `mem-run` does the same for any one command: a whole `run-suite.sh` run, the
  pytest leg, or a single module.
- `memreport` ranks the lines by peak; `memtable` writes the data file,
  `scripts/ci/suite-memory.txt`.

The watcher makes itself a child subreaper, so a process a test leaves behind is
reparented to it even after `setsid` or `env -i`. No environment marker is needed,
and none would find an `env -i` process. When the command exits, the watcher gives
its leftovers one shared deadline, `SUITE_TIMING_LEFTOVER_SECS` (default 30) after
the command's exit, then ends those still alive (TERM, 1 s, KILL). For each leftover
it records the command name (never its arguments), how long it outlived the command,
and whether it exited or was ended.

### Instruments

- **cgroup** (`systemd-run --user --scope`, unprivileged, on a box whose user
  manager delegates the `memory` controller): `peak` is the scope's
  `memory.peak`; `anon` and `cache` are the largest sampled `memory.stat` `anon`
  and `file`; `cache left` is `file` after the leftovers are ended.
- **pss** (the fallback, and what CI gets): `peak` and `anon` are the largest
  sampled sums of the process tree's `smaps_rollup` PSS and anonymous memory.
  There is no page-cache figure.
- **Both:** `scratch` is the largest sampled size of the `BATS_RUN_TMPDIR`s the
  run's processes carry, a proxy for the page cache a file's own writes cause;
  `pump` is the PSS of any `_longrun_pump.py` process. `--series` writes every
  sample with the host's used and cached memory.

`--mem auto` takes cgroup when a probe scope can read `memory.peak`, and
otherwise falls back to pss and says why in `meta.txt`.

Blind spots, one per line (the same points head `suite-memory.txt`, from
`blind_spots` in `scripts/ci/suite-timing.sh`):

- `memory.peak` is a kernel high-water mark that includes page cache, kernel
  memory and the watcher itself. Never add it to `cache`.
- A cgroup is charged for a page by the process that first touches it. Page
  cache that an earlier file, or another process, already filled is not charged
  again, so `cache` depends on run order.
- `anon`, `file`, PSS and `scratch` are sampled every `interval_ms` (`scratch` at
  1 s or more), so a spike shorter than that is missed.
- PSS splits shared pages among the processes that share them, so the tree
  undercounts pages shared with outside processes. RSS and the Windows working
  set count shared pages once per process.
- The subreaper misses a process started outside the tree (by a service
  manager, `systemd-run` or D-Bus activation) and one under a nested subreaper.
- A nested `systemd-run --user --scope` inside an observed run (this suite's
  own `--mem auto` test is one) moves its processes out of the outer scope.
- The scratch proxy sees only `BATS_RUN_TMPDIR`, summed over every distinct one
  seen, nested runs included.
- A leftover is counted by its topmost process; its children are ended with it
  but not counted.

### Recipe: native Linux

On a quiet box only: no other session loading it, a 1-minute load under 1.0,
and no `bats` or `pytest` among `host`'s busiest rows. Record `host` before and
after. `<out>` is a new, empty directory outside the tree.

`run-suite.sh` always writes `<date>-suite-count.txt` into the analysis
directory of the issue it is given; no environment variable stops that. A
measurement run's file can replace that day's real evidence, so copy the
issue's existing `*-suite-count.txt` files aside before step 3, and afterwards
move the new ones into `<out>` and put the saved ones back. The same goes for a
kept bats stream (#857): a measurement run replaces that day's
`<date>-suite.tap`, removes it when no bats test fails and leaves its own when
one does, so save and restore the issue's `*-suite.tap` files beside its
`*-suite-count.txt` files.

```bash
scripts/ci/suite-timing.sh host

# 1. Per-file profile, cgroup instrument, 200 ms samples.
SUITE_TIMING_SAMPLE_MS=200 scripts/ci/suite-timing.sh profile --mem cgroup <out>/mprof \
  $(find tests -maxdepth 1 -name '*.bats' | LC_ALL=C sort)
scripts/ci/suite-timing.sh memreport <out>/mprof > <out>/report.md
scripts/ci/suite-timing.sh memtable <out>/mprof "master <sha7> plus <what else>" > scripts/ci/suite-memory.txt

# 2. pytest, one module at a time. This is a different shape from run-suite's
#    single pytest leg: take the leg's own peak from step 3's series. The env
#    list and locale are run-suite's; use its interpreter (.venv/bin/python
#    when the tree has one, else python3).
py=python3; [ -x .venv/bin/python ] && py=.venv/bin/python
for m in $(find tests -name 'test_*.py' | LC_ALL=C sort); do
  scripts/ci/suite-timing.sh mem-run --mem cgroup <out>/py "$m" -- \
    env -u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_ACTIVE_ISSUE -u DEVAGENT_SUITE_JOBS \
      -u DEVAGENT_FETCH_TIMEOUT -u DEVAGENT_COLLECT_TIMEOUT -u DEVAGENT_UNATTENDED \
      -u DEVAGENT_SUITE_SLOT_TOKEN \
      LC_ALL=C.UTF-8 LANG=C.UTF-8 "$py" -m pytest -q -p no:cacheprovider "$m"
done
scripts/ci/suite-timing.sh memreport <out>/py

# 3. Whole runs at 3 and then 6 jobs, sampled once a second (the issue's
#    *-suite-count.txt and *-suite.tap files and suite-runs.log set aside first,
#    as above).
for n in 3 6; do
  SUITE_TIMING_SAMPLE_MS=1000 scripts/ci/suite-timing.sh mem-run --mem cgroup \
    --series <out>/j$n.series <out>/runs native-j$n -- \
    env DEVAGENT_SUITE_JOBS=$n bash scripts/run-suite.sh devagent <Issue-N>
done
scripts/ci/suite-timing.sh memreport <out>/runs

scripts/ci/suite-timing.sh host
```

The memory per worker is the slope between these two single runs,
(j6 − j3) / 3, taken twice:

- over the whole run, from `memreport`'s `peak` and `anon`;
- over the bats leg alone, from the `--series` files (so step 3 needs them): the
  leg is every sample before the largest one-step fall of the `file` column
  (bats removing its run dir as it exits), and its `peak` and `anon` are that
  span's largest `tree` and `anon`. (Until #1275 the rule was "up to the last
  sample whose `file` is above 500 MB", which selects nothing once a passing
  test's scratch is released at its teardown. The new rule holds only while that
  last removal is the largest single fall: 313 MB or more in every #1275 run, but
  less if more scratch is released earlier. Check it on the series first.) The
  pytest leg, which does not take `DEVAGENT_SUITE_JOBS`, holds the whole run's
  `anon` peak, so the bats-leg slope is the one that measures a worker.

Report both, with the noise: how far the jobs-invariant pytest leg moved
between the two runs.

To time the watcher's own overhead, profile a sample of files (every 15th of the
sorted list) without `--mem` and then with it, after a warm-up pass, alternating
the order, and compare the per-file walls and the floor.

### Recipe: WSL and Git Bash on a Windows laptop

These runs belong in the operator's own terminal (or a Claude Code session
started with `CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP=1`), because a
background suite in an idle session is stopped when Windows runs low on memory.
Every run follows the same contract:

- **Gate before booting WSL:** `wsl.exe --list --running` shows no running
  distribution, and no Windows process has `bats` in its command line.
- **Same VM state for every reading:** `wsl.exe --shutdown`, then boot with a
  keepalive client (`wsl.exe -e sleep <n>`), then let it settle for 120 s.
- **Gate at launch:** no `run-suite` or `bats-exec` process inside WSL, and at
  least 4.0 GB of Windows free memory (`Win32_OperatingSystem.FreePhysicalMemory`),
  read at the launch itself. Record the free memory before the boot as well.
- **Floor:** if Windows free memory drops below 1.5 GB during a run, stop it.
  Write `1` to the `cgroup.kill` file of the directory named in
  `<out>/running.cgroup` (WSL), or end the recorded root's process tree
  (Git Bash). Record the run as stopped; never relaunch it unattended.
- **Windows sampler,** every 2 s: free memory and `vmmemWSL`'s working set and
  private bytes.

```powershell
# Idle reading (three times, from the same VM state): vmmemWSL and free memory, then
# Linux MemAvailable and Cached.
Get-Process vmmemWSL | Select-Object WorkingSet64, PrivateMemorySize64
(Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory
wsl.exe -e cat /proc/meminfo
```

```bash
# WSL suite run (twice), inside WSL in a worktree of the branch under test, with
# fd 7 closed (wsl.exe leaks it) and the run detached from the launching shell.
# run-suite writes the issue's <date>-suite-count.txt, replaces that day's kept
# <date>-suite.tap and appends to suite-runs.log: set the existing ones aside
# first, as in the native recipe.
exec 7<&-
setsid env SUITE_TIMING_SAMPLE_MS=1000 scripts/ci/suite-timing.sh mem-run --mem cgroup \
  --series <out>/wsl.series <out>/runs wsl-j3 -- \
  env DEVAGENT_SUITE_JOBS=3 bash scripts/run-suite.sh devagent <Issue-N>
```

```bash
# Git Bash: the tagged set, with a UTF-8 locale, sampled from PowerShell by the
# root bash.exe's descendant tree (Win32_Process ParentProcessId and CreationDate).
export LANG=C.UTF-8 LC_ALL=C.UTF-8
bash scripts/ci/gitbash-tagged.sh run --jobs 2 <out> $(bash scripts/ci/gitbash-tagged.sh select tests)
```

The WSL suite's share is the run's peak `vmmemWSL` working set minus the median
idle working set, in GB, on the Windows side. The spread is the largest share
minus the smallest. If the spread is more than a third of the mean share, a
one-third change in the suite's memory cannot be resolved by these readings, and
the record says so.

### Results (2026-12-07 to 2026-12-08, at ac7e763)

Subject: master 7a847c8 plus the #1268 tool at ac7e763. Native runs: native
Linux, i7-6770HQ, nproc 8, MemTotal 15.0 GB. Laptop runs: a 16 GB Windows laptop, WSL2
with `memory=4GB`. Every run below has a dated record in the issue's analysis
directory (commit, free memory at launch, wall, rc). MB and GB here are
binary (MiB, GiB).

**Whole runs.**

| run | rc | wall | peak | anon | cache | scratch | pump | left |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| native, jobs 3 | 0 | 2541 s | 1262.9 MB | 247.4 MB | 1008.7 MB | 805.5 MB | 15.9 MB | 0 |
| native, jobs 6 | 0 | 1745 s | 1270.3 MB | 294.4 MB | 986.1 MB | 805.8 MB | 34.7 MB | 0 |

`pump` is the PSS of `long-run.sh`'s byte pump (`_longrun_pump.py`), part of
the run and included in `peak`.

Both: bats 6234/6234, pytest 3512 passed. The run's `anon` peak falls in the
pytest leg (the samples after the bats leg's page cache is released), which
does not take `DEVAGENT_SUITE_JOBS`. So the memory per worker is the slope of
the bats leg alone, from the 1 s series:

- bats leg, jobs 3 → 6: sampled tree peak 1247.3 → 1256.8 MB, `anon`
  151.8 → 248.5 MB.
- **Memory per worker, (j6 − j3) / 3: about 32 MB of anonymous memory and
  3 MB of peak over the bats leg** (whole run: 15.7 MB `anon`, 2.5 MB peak).
  The peak is page cache (about 1 GB, 0.8 GB of it the tests' own scratch
  directories), and the workers share it.
- **Noise:** this is one pair of runs. The pytest leg, which does not change
  with jobs, moved 47 MB in `anon` between them (247.4 → 294.4 MB), about half
  the bats leg's 96.7 MB difference. By the one-third rule used for WSL below,
  the per-worker figure is not resolved: the two slopes, 15.7 and 32 MB of
  anonymous memory, bound it, and another pair of runs is needed to settle it.
- Going from 3 to 6 jobs cuts the wall by 31% (2541 → 1745 s).
- The host's used memory peaked at 6.50 GB (j3) and 6.56 GB (j6) of 15.0 GB.

**WSL, jobs 3** (two runs, same VM state, keepalive held):

| run | rc | wall | peak `vmmemWSL` WS | share | free at launch | min free |
|---|--:|--:|--:|--:|--:|--:|
| 1 | 0 | 3993 s | 2796 MB | 1.02 GB | 4.54 GB | 3603 MB |
| 2 | 0 | 4006 s | 2263 MB | 0.50 GB | 5.86 GB | 4197 MB |

Median idle working set: 1747 MB (three settled readings, 1730-1768 MB).
**Share 0.76 GB mean, spread 0.52 GB; walls 3993-4006 s, spread 13 s.** The
spread is more than a third of the mean, so a one-third change in the WSL
suite's share cannot be resolved by these readings. Inside Linux the same two
runs repeat: tree peak 1.62 GB both times, `file` 1.32 GB both times, `anon`
233 / 304 MB, the byte pump 17.6 / 11.8 MB. The spread comes from the Windows
side's working set.

**Git Bash, tagged set, jobs 2:** wall 6973 s; the run's process tree peaked at
376 MB working set and 233 MB private bytes, with up to 39 processes; Windows
free memory went from 5729 MB to a minimum of 4453 MB. 31 of 32 files passed;
the one failure is `devdoc-sync.bats`'s known Git Bash wall-clock flake (#1210),
outside this change.

**Top 20 files by peak** (native, cgroup, one file at a time):

| file | peak MB | anon MB | cache MB | scratch MB |
|---|--:|--:|--:|--:|
| lib_active.bats | 243.6 | 196.3 | 1.6 | 0.3 |
| plugin-validate.bats | 178.7 | 151.2 | 1.4 | 0.0 |
| sow-release.bats | 168.6 | 34.6 | 122.9 | 110.9 |
| question-state.bats | 152.2 | 27.5 | 114.8 | 103.7 |
| preship-preflight.bats | 143.8 | 24.6 | 108.5 | 99.2 |
| suite-timing.bats | 125.5 | 112.5 | 8.3 | 16.1 |
| next.bats | 117.4 | 29.2 | 78.4 | 70.1 |
| disk-issue.bats | 116.9 | 24.4 | 33.5 | 24.1 |
| _toml.bats | 105.4 | 24.2 | 0.5 | 0.0 |
| watchdog-dispatch.bats | 85.5 | 24.3 | 54.5 | 49.5 |
| hold-guards.bats | 81.0 | 32.6 | 48.4 | 43.5 |
| portfolio.bats | 77.9 | 59.6 | 2.2 | 0.6 |
| doctor-capacity.bats | 74.3 | 33.3 | 34.3 | 27.3 |
| watchdog-fire.bats | 72.0 | 38.2 | 29.2 | 20.1 |
| doctor-prereqs.bats | 65.9 | 30.0 | 0.4 | 0.0 |
| backend-contract.bats | 62.9 | 52.1 | 8.0 | 5.3 |
| floor-pull.bats | 61.9 | 27.5 | 25.6 | 22.3 |
| next-hold.bats | 60.4 | 30.8 | 30.3 | 27.3 |
| lib_question.bats | 58.7 | 46.9 | 0.4 | 0.0 |
| backend-github.bats | 57.2 | 22.1 | 4.4 | 3.6 |

All 296 files are in `scripts/ci/suite-memory.txt`.

**Files that leave a process running: none.** No file of the 296 left a
process, and neither whole native run did.

**Page cache:** summed over the 296 files, `cache` is 999.7 MB and `cache
left` is 2.0 MB (top: plugin-validate.bats 1.4 MB, actuals.bats 0.4 MB); the
scratch proxy sums to 779.8 MB (top: sow-release.bats 110.9 MB,
question-state.bats 103.7 MB, preship-preflight.bats 99.2 MB). The files' page
cache is their own scratch writes, and it is released when each file's bats
process ends. In a whole run (one `bats --jobs N` over every file) it was held
until bats exited, so the run held every test's scratch at once; #1275 releases
a passing test's scratch at its teardown (see Cuts).

**pytest:** the leg in a whole run peaked at 292.7 MB (jobs 3) and 317.2 MB
(jobs 6), `anon` 247.4 / 294.4 MB. Heaviest modules run alone:
test_chars.py 292.9 MB, test_cost_report.py 95.6 MB, test_portfolio.py
95.4 MB, test_actuals.py 81.6 MB, test_archive_transcripts.py 78.2 MB.

**Overhead:** with `--mem cgroup` at 200 ms, the median per-file wall rises by
66 ms (20 files, two alternated pairs after a warm-up), and the floor control's
wall is unchanged (766 / 765 ms and 763 / 763 ms). The watcher's own memory
peaks at 17.4 MB (`self_kb` 17824).

**Instruments, as used:** native cgroup at 200 ms (profile) and 1000 ms (whole
runs); WSL cgroup at 1000 ms; the Windows sampler at 2 s, its own working set
peaking at 115-148 MB. Their blind spots are listed above.

### Cuts (#1275)

Measured at master 8f51cc9 (B) and at B plus #1275 (1eeb84e); records under the
issue's `analysis/`. The per-file tables are
`scripts/ci/suite-memory-1275-base.txt` and `scripts/ci/suite-memory-1275-after.txt`
(`profile --mem cgroup`, 200 ms, skullforge); `scripts/ci/suite-memory.txt` stays
#1268's table at ac7e763, which Results above cites. Their header is `memtable`'s
own. The after table's `scratch` under-reads: it is sampled at 1 s or slower, and a
released test's scratch can come and go between samples.

**What the numbers said, and what was cut:**

| Hypothesis | Verdict | Deciding number |
|---|---|---|
| Page cache from test scratch | **Cut** | B's whole-run peak was page cache (j3: 1339.5 of 1622.8 MB); bats removes `$BATS_TEST_TMPDIR` only when the whole run exits, so a run held every test's scratch (1087.7 MB). |
| Workers | Ruled out | The bats-leg peak is flat from 3 to 6 jobs at B (1614.2 / 1613.3 MB); about 12.5 MB per added worker after the cut. |
| Leaked processes | Two found, fixed | At B, `suite-slot.bats` left two orphaned beat children (`sleep 30`); each test now stops its own after its assertions. None left at the head. |
| Heavy files (anon) | Ruled out | Heavy by design (`lib_active.bats`, `plugin-validate.bats`, `suite-timing.bats`); the bats leg's `anon` stays about 100-220 MB. |
| pytest | Ruled out | The pytest leg is never the run's peak, before or after (native after: 287 vs 780 MB). `test_chars.py` alone is ~290 MB of one derivation. |

**The cut:** `teardown_tmp_devagent_home` (117 test files called it at 8f51cc9) releases the
test's scratch as its teardown ends (Parallel execution states when it keeps it).
No test drops or weakens an assertion, and two `suite-slot.bats` tests gain a
liveness check; nothing in `scripts/run-suite.sh` changes, so other projects' suites
are unaffected.

**Native (skullforge, cgroup, whole `run-suite.sh` runs):**

| run | peak MB | page cache MB | scratch MB | wall s |
|---|--:|--:|--:|--:|
| B, 3 jobs | 1622.8 | 1339.5 | 1087.7 | 2994 |
| B, 6 jobs | 1624.1 | 1320.8 | 1086.9 | 2079 |
| after, 3 jobs | 797.7 | 559.3 | 419.3 | 2564 |
| after, 6 jobs | 834.5 | 564.5 | 413.4 | 1660 |

Mean peak 1623.5 → 816.1 MB (0.50 of B). Walls are context only: the after side
ran beside other sessions' suites. Per file, covered scratch fell 909.2 → 396.1 MB;
most of what remains is in files whose stubs sit on `PATH` inside the scratch
(`sow-release.bats` 119.4 MB, kept by design).

**WSL on a Windows laptop (jobs 3, one campaign interleaved B, after, B, after, one
controlled host state):**

| run | inside-Linux tree peak MB | `vmmemWSL` peak MB | share MB | wall s |
|---|--:|--:|--:|--:|
| B1 | 2021.9 | 3299 | 1519 | 3139 |
| B2 | 2029.3 | 3195 | 1415 | 3125 |
| after 1 | 1121.2 | 2431 | 651 | 3129 |
| after 2 | 1163.4 | 2458 | 678 | 3150 |

Linux: mean tree peak 2025.6 → 1142.3 MB (0.56 of B; target ≤ 2/3). Windows: the
share (peak minus the 1780 MB idle VM) fell 1467 → 665 MB in means, more than the
spread S = 520 MB, so the fall is shown. A probe first confirmed that a lower Linux
peak lowers `vmmemWSL`: 800 MB of files kept vs deleted moved the peak by 746 MB.
Median wall 3132 → 3140 s (+0.2%). B1 is the second of two B1 runs, both voided by a
bug in the campaign's runner; the first (1990.8 MB tree, 1368 MB share) gives the same
verdicts.

**Git Bash (the tagged set, 47 files, jobs 2):** wall 7253 → 6986 s; the run's
peak working set 334 → 371 MB. Reported with no target: each tagged file is its own
bats process, which already freed its run dir when it ended.

**Not built: a leftover gate.** CI workflow changes were out of scope, CI's shards
run no subreaper or cgroup, a gate in `run-suite.sh` would change every project's
runner, and `profile --mem` finds leftovers on demand. Revisit if a leftover appears.

**Job count:** a wall-time choice. A worker costs about 3-13 MB of peak, so there is
no job-count table by free memory.
