#!/usr/bin/env bash
# scripts/ci/suite-timing.sh — #1266: measure the bats suite's cost. It OBSERVES: no
# subcommand selects, skips or gates a test, and CI's verdict stays the exit code of
# each shard's one `bats` call. ci-weights only writes the table suite-shard.sh places
# files by (#1034); that table balances shards and never selects. Needs bats, gh, jq and git; reads no devagent
# config or state; takes every path, repo and run id as an argument.
#
# Usage: suite-timing.sh <subcommand> ...
#   profile [--mem auto|cgroup|pss] <outdir> <file>...
#       Each file in argv order, one at a time: `bats --tap --timing <file>` with every
#       DEVAGENT_* and BATS_* name removed and LC_ALL=LANG=C.UTF-8. Writes
#       <outdir>/<base>.tap and .err, one rows.txt line per file
#       ("<base> <rc> <wall_ms> <plan> <ok> <notok> <skip> <tests_ms>"), meta.txt
#       (date, git head and dirty of the files' tree, bats version, and host's
#       nproc/cpu/loadavg lines before and after; never the busiest sample) and
#       floor.txt ("<n> <wall_ms> <tests_ms>" for a control file of 20 empty
#       tests run the same way). Prints "done: <file> rc=<rc> <wall_s>s" per file.
#       rc 0 clean; 1 a file had rc != 0, no plan, or ran != plan (every file still
#       runs, data kept), or the floor control failed (no floor.txt); 2 usage, a missing file, two files of one basename;
#       3 <outdir> exists and is not empty.
#       --mem (#1268) also runs each file, and the floor control, under the watcher
#       (scripts/ci/_suite_timing_watch.py, see mem-run): <outdir>/mem.txt gets one
#       line per file, floor-mem.txt the floor's, leftovers.txt one line per process
#       a file left running, and meta.txt a "mem: mode=<m> interval_ms=<n>
#       leftover_secs=<n>" line. rows.txt and "done:" keep their grammar, but their
#       walls then include the watcher's start-up and leftover wait. rc 1 also when a
#       file got no mem line; 4 --mem cgroup without a delegated memory cgroup.
#   mem-run [--mem auto|cgroup|pss] [--series <file>] <outdir> <label> -- <command> [<arg>...]
#       Runs <command> (the caller's environment minus SUITE_TIMING_* names; stdin,
#       stdout and stderr passed through) under the watcher, which makes itself a
#       child subreaper, samples memory every SUITE_TIMING_SAMPLE_MS, and after the
#       command exits ends every process still alive under it (setsid and env -i ones
#       included) once SUITE_TIMING_LEFTOVER_SECS have passed: TERM, 1 s, KILL. Appends
#       to <outdir>/mem.txt ("<label> <rc> <wall_ms> <mode> <peak_kb> <anon_kb>
#       <cache_kb> <cache_end_kb> <scratch_kb> <pump_kb> <left> <samples> <self_kb>")
#       and leftovers.txt ("<label> <comm> <outlived_ms|>=<cap_ms>> <exited|killed>";
#       the command name only). peak: cgroup memory.peak, or pss the largest sampled
#       PSS sum of the tree; anon: the largest sampled anonymous memory; cache /
#       cache_end: the largest sampled and the final page cache (cgroup only); scratch:
#       the largest sampled bytes under the BATS_RUN_TMPDIRs its processes carry;
#       pump: the PSS of any _longrun_pump.py process; self: the watcher's own peak RSS.
#       --series appends "<t_ms> <tree_kb> <anon_kb> <file_kb> <pump_kb> <host_used_kb>
#       <host_cached_kb>" per sample. cgroup mode runs in the user scope
#       st-<label>-<pid> and, while the command runs, names its cgroup directory in
#       <outdir>/running.cgroup (the stop handle: write 1 to its cgroup.kill). --mem
#       auto (the default) takes cgroup when a probe scope has a readable memory.peak,
#       else pss, and says why. <label>: letters, digits, . _ / -, not starting with -.
#       Exits with the command's rc, or 1 when that was 0 but no mem line was written
#       (the watcher failed); before the command starts only: 2 usage, 3 the label
#       already has a line, 4 --mem cgroup without a delegated memory cgroup.
#   report <outdir>
#       A summary line, every file ranked by wall, the floor line, and the 30 slowest
#       tests. A --mem profile's report says its walls include the watcher. rc 0; 2 no
#       rows.
#   table <outdir> <subject>
#       The data file (see scripts/ci/suite-times.txt): a header naming <subject>, the
#       bats version and the host's nproc and cpu, then "<base> <wall_s> <tests_s>
#       <tests> <skips>" per file, sorted by basename. rc 0; 2 no rows, or a --mem
#       profile (its walls include the watcher).
#   memreport <outdir>
#       A summary line, every mem.txt line ranked by peak (MB), and every leftover.
#       rc 0; 2 no mem lines.
#   memtable <outdir> <subject>
#       The memory data file (see scripts/ci/suite-memory.txt): a header naming
#       <subject>, date, instrument and its blind spots, then "<base> <mode> <peak_mb>
#       <anon_mb> <cache_mb> <cache_end_mb> <scratch_mb> <left>" per line, sorted, and
#       a "# left:" line per leftover. rc 0; 2 no mem lines, or a mem/rows count that
#       differs.
#   setup-cost <file>...
#       Per file: a probe beside it (".suite-timing-probe.<stem>.<pid>.*", no .bats
#       suffix) holding the lines above its first @test, every setup/teardown/
#       setup_file/teardown_file function (a "note:" names one found below the first
#       @test), then 20 and then 40 empty tests; and a control with no preamble at the
#       same counts. setup ms per test = the probe's median --timing ms minus the
#       control's (setup()/teardown(); robust under load); outside ms per test = the
#       wall added per test beyond that (top-level code, re-sourced for every test;
#       as noisy as the box); once ms = the one-time remainder (setup_file, start-up
#       sourcing); estimate s = (setup + outside) x `bats --count <file>`.
#       rc 0; 1 a file with no @test or a failing probe (others still run); 2 usage.
#   host
#       "suite-timing: host nproc=|cpu=|loadavg=" lines, then up to ten
#       "suite-timing: host busiest=<%cpu> <command name>" rows ranked by CPU used over
#       a one-second sample (command names only, never arguments). rc 0 always (a
#       failed probe prints "unknown"), 2 on usage.
#   ci-shards -R <owner/repo> <run>...
#       <run> is <run-id> or <run-id>/<attempt> (^[0-9]+(/[1-9][0-9]{0,2})?$; a bare id
#       is the run's latest attempt) for ci-shards, ci-files and ci-weights alike. Each
#       attempt is read from gh api repos/<r>/actions/runs/<id>/attempts/<n> (a bare
#       id: runs/<id>, the latest attempt's run object), .../attempts/<n>/jobs and gh
#       run view <id> --attempt <n> --log. The shard count
#       K comes from the job names, "bats shard <k> of <K>". Per attempt, a Markdown row
#       | <id>/<n> | <sha7> | <files> | <K> | <s1> ... <sK> | <max> s (shard <k>) | <q> s |
#       of each shard's "Run bats shard" step seconds, the file count from the shards'
#       logs, and the queue: the largest started_at - created_at over the K shard jobs;
#       then the median of the per-attempt slowest shard. An attempt counts only when
#       jobs 1..K are each present once, all naming the same K, all concluded success,
#       each with a finished "Run bats shard" step that started at or after the
#       attempt's run_started_at (a re-run of failed jobs copies the others' old steps),
#       and its K is the first counted attempt's; others are named on stderr. rc 0;
#       1 a gh or jq failure, or a counted attempt's log lacks a shard's file-count
#       line; 2 usage; 3 no attempt counted.
#   ci-files -R <owner/repo> <run> <tree>
#       Per-file SUMMED TEST TIMES from a run whose shards ran `bats --timing`: each
#       shard's printed file list walked against its TAP by position, with per-file
#       test counts from `bats --count <tree>/<file>`. <tree> must be the commit the
#       run tested: the run's head_sha, or for a pull_request run a merge whose
#       parents are the base and head its checkout line names (GitHub's own:
#       `git fetch origin pull/<N>/merge`, then `git checkout --detach FETCH_HEAD`;
#       or `git merge --no-ff <head>` on a checkout of the base, since a branch that
#       already holds its base fast-forwards on a plain merge). The run's event picks
#       the rule, and its log must agree: a pull_request run checks out a merge, no
#       other run does. The shard table carries each shard's nproc and cpu (its last
#       "suite-timing: host" values, or `absent`), and `priced s`: its printed files
#       priced from <tree>/scripts/ci/suite-weights.txt, a file with no row at 15 s
#       (`absent` when the tree has no table). After it, two decimals each:
#         shard sums: max/min = <r>                                  raw summed test s
#         shard sums, cpu <model>: max/min = <r> over <n> shards     per model, n >= 2
#         priced: max/min = <r>                                      (or: priced: absent)
#       rc 0; 1 a gh failure, a log that disagrees with the event, job names that do
#       not make one set of shards 1..K, a shard whose counts do not sum to its plan, a
#       shard without timed lines, a printed file list that differs from
#       <tree>/tests/*.bats, or a malformed weights table; 2 usage; 3 wrong tree.
#   ci-weights -R <owner/repo> <run> <tree>
#       ci-files' checks and exits, then the weights file for scripts/ci/suite-shard.sh
#       on stdout: a header (source run, commit, date, the rule, the refresh recipe),
#       then "<basename> <summed test s rounded up, minimum 1>", sorted by basename
#       (LC_ALL=C).
#
# SUITE_TIMING_PROBE_TESTS (default 20) sets the empty-test count of the floor control
# and of setup-cost's smaller probe (the larger is twice it); the tool's own tests
# lower it to stay fast. SUITE_TIMING_SAMPLE_MS (10..10000, default 200) and
# SUITE_TIMING_LEFTOVER_SECS (0..60, default 30) set the watcher's sample interval and
# leftover cap; SUITE_TIMING_CGROUP_DIR, a test seam, skips the cgroup probe and makes
# the watcher read that directory's memory files. All are read only by this script.
#
# Limits: Linux bash only (not Git Bash: its process start is several times slower,
# so its times are another scale). `profile` is one file at a time, not the --jobs
# schedule. `report`'s "outside tests" column is wall minus the --timing sum: bats
# start-up, setup_file/teardown_file, and each test's process start and file
# re-sourcing; the floor line measures that cost for empty tests. --timing's per-test
# ms covers setup() and teardown() but not top-level code, which runs per test;
# `setup-cost` reports that part from wall slopes, separately. `setup-cost` ends a hook
# at its first column-0 "}", so a heredoc line in a hook body cuts it short; the probe
# then fails and its first failing line is printed. `host`'s busiest rows count only
# processes alive in both samples: a load of short-lived children (another bats run)
# shows in loadavg, not as rows. `ci-files` gives contended test time (two files share
# each runner), not file walls. A test name or skip reason holding " in <N>ms" misreads
# that test's time. Only a full re-run is a sample: a re-run of failed jobs copies the
# other shards' old steps, which ci-shards refuses to count. A raw max/min across CPU
# models measures the runners as much as the split; the per-model lines measure the
# split. The priced line is the table's own view of the membership: at the commit the
# run tested it is the sharder's load, so it reads near 1.00 by construction. Set
# against summed test s per shard, it shows a stale table.
# Memory (--mem, mem-run): memory.peak is a kernel high-water mark
# that includes page cache, kernel memory and the watcher itself; a cgroup is charged
# for a page by whoever first touches it, so cache depends on run order; anon, file,
# PSS and scratch are sampled (scratch at >= 1 s), so a shorter spike is missed; PSS
# undercounts pages shared with outside processes; the subreaper misses processes
# started outside the tree (a service manager, systemd-run, D-Bus) or under a nested
# subreaper; a nested systemd-run --user --scope moves its processes out of the outer
# scope; the scratch proxy sees only BATS_RUN_TMPDIR; a leftover is counted by its
# topmost process.

set -uo pipefail

TIME_RE='^(ok|not ok) [0-9]+ (.*) in ([0-9]+)ms( # skip( .*)?)?$'
PROBE_TESTS="${SUITE_TIMING_PROBE_TESTS:-20}"
[[ $PROBE_TESTS =~ ^[1-9][0-9]*$ ]] || { echo "suite-timing: SUITE_TIMING_PROBE_TESTS must be a positive integer" >&2; exit 2; }

WATCH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_suite_timing_watch.py"
WATCH_CMD=()

say() { printf 'suite-timing: %s\n' "$*" >&2; }
usage() {
  [ $# -eq 0 ] || say "$*"
  sed -n '/^# Usage:/,/^# Limits:/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2
  exit 2
}
no_flags() { local a; for a; do case "$a" in --*) usage "unknown option: $a" ;; esac; done; }

# child_env: set CHILD_ENV to the profile's hermetic `env` arguments. Every DEVAGENT_*
# and BATS_* name is removed, and so is any */libexec/bats-core PATH entry (a calling
# bats run puts its internal `bats` there, which needs the BATS_ROOT just removed;
# without it the child finds the public launcher).
child_env() {
  local v d keep=()
  CHILD_ENV=()
  for v in $(compgen -e); do
    case "$v" in DEVAGENT_*|BATS_*) CHILD_ENV+=(-u "$v") ;; esac
  done
  local IFS=:
  for d in $PATH; do
    case "$d" in */libexec/bats-core) ;; *) keep+=("$d") ;; esac
  done
  CHILD_ENV+=(PATH="${keep[*]}" LC_ALL=C.UTF-8 LANG=C.UTF-8)
}

# run_bats <out> <err> <bats args>...: bats under child_env, stdin closed, and under
# the watcher when WATCH_CMD is set (profile --mem).
run_bats() {
  local out="$1" err="$2"; shift 2
  child_env
  env "${CHILD_ENV[@]}" "${WATCH_CMD[@]+"${WATCH_CMD[@]}"}" bats "$@" </dev/null >"$out" 2>"$err"
}

# count_files <tree> <list> <out>: "<file> <bats --count>" per listed file (paths
# relative to <tree>), counted in parallel under child_env; rc 1 if any count fails.
count_files() {
  child_env
  # shellcheck disable=SC2016  # the bash -c program expands its own $1, not ours
  (cd "$1" && xargs -r -P "$(nproc 2>/dev/null || echo 2)" -n 1 \
     env "${CHILD_ENV[@]}" bash -c 'c="$(bats --count "$1" </dev/null 2>/dev/null)" && printf "%s %s\n" "$1" "$c"' _ \
     <"$2") >"$3" || return 1
}

now_ms() { local t="${EPOCHREALTIME/[.,]/}"; echo $((t / 1000)); }

# timed_bats <tap> <err> <file>: run <file> the profile's way; echo its wall ms and
# return bats' rc.
timed_bats() {
  local t0 rc
  t0="$(now_ms)"
  run_bats "$1" "$2" --tap --timing "$3"; rc=$?
  echo $(($(now_ms) - t0))
  return "$rc"
}

# tap_times <tap>: "<ms>\t<ok|notok|skip>\t<name>" per timed TAP line.
tap_times() {
  local line st
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ $line =~ $TIME_RE ]] || continue
    if [ -n "${BASH_REMATCH[4]}" ] && [ "${BASH_REMATCH[1]}" = ok ]; then st=skip
    elif [ "${BASH_REMATCH[1]}" = ok ]; then st=ok
    else st=notok
    fi
    printf '%s\t%s\t%s\n' "${BASH_REMATCH[3]}" "$st" "${BASH_REMATCH[2]}"
  done <"$1"
}

# median: the median of the numbers on stdin (an even count takes the mean of the
# middle two, rounded up); rc 1 on no input.
median() {
  sort -n | awk '{ v[NR] = $1 }
    END { if (!NR) exit 1; if (NR % 2) print v[(NR + 1) / 2]; else { m = (v[NR / 2] + v[NR / 2 + 1]) / 2; print (m == int(m) ? m : int(m) + 1) } }'
}

# tap_counts <tap>: "<plan> <ok> <notok> <skip> <tests_ms>" (plan 0 when absent).
tap_counts() {
  local plan=0 ok=0 notok=0 skip=0 ms=0 line
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ $line =~ ^1\.\.([0-9]+)$ ]] && plan="${BASH_REMATCH[1]}"
    case "$line" in "ok "*) ok=$((ok + 1)) ;; "not ok "*) notok=$((notok + 1)) ;; esac
    if [[ $line =~ $TIME_RE ]]; then
      ms=$((ms + BASH_REMATCH[3]))
      [ "${BASH_REMATCH[1]}" = ok ] && [ -n "${BASH_REMATCH[4]}" ] && skip=$((skip + 1))
    fi
  done <"$1"
  echo "$plan $ok $notok $skip $ms"
}

secs() { awk -v m="$1" 'BEGIN { printf "%.1f", m / 1000 }'; }

# ---------------------------------------------------------------- host
host_facts() {
  local n cpu load
  n="$(nproc 2>/dev/null)" || n=unknown
  cpu="$(grep -m1 '^model name' /proc/cpuinfo 2>/dev/null | sed 's/^[^:]*: *//')"
  [ -n "$cpu" ] || cpu=unknown
  load="$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)"
  [ -n "$load" ] || load=unknown
  echo "suite-timing: host nproc=${n:-unknown}"
  echo "suite-timing: host cpu=$cpu"
  echo "suite-timing: host loadavg=$load"
}

# proc_ticks: "<pid> <utime+stime> <comm>" for every readable /proc/<pid>/stat.
proc_ticks() {
  local f line comm rest
  for f in /proc/[0-9]*/stat; do
    { IFS= read -r line <"$f"; } 2>/dev/null || continue
    comm="${line#*(}"; comm="${comm%)*}"
    rest="${line##*) }"
    # rest starts at field 3 (state); utime and stime are fields 14 and 15.
    # shellcheck disable=SC2086  # split on purpose: the stat fields are space-separated
    set -- $rest
    [ $# -ge 13 ] || continue
    f="${f#/proc/}"
    printf '%s %s %s\n' "${f%/stat}" "$((${12} + ${13}))" "${comm// /_}"
  done
}

host_busiest() {
  local hz a b t0 t1 rows
  hz="$(getconf CLK_TCK 2>/dev/null)" || hz=100
  t0="$(now_ms)"; a="$(proc_ticks)"
  sleep 1
  t1="$(now_ms)"; b="$(proc_ticks)"
  rows="$(awk -v hz="$hz" -v el="$((t1 - t0))" '
    NR == FNR { t[$1] = $2; next }
    ($1 in t) && $2 > t[$1] { printf "%.1f %s\n", ($2 - t[$1]) * 100000 / hz / el, $3 }
  ' <(printf '%s\n' "$a") <(printf '%s\n' "$b") | sort -k1,1nr -k2,2 | head -n 10)"
  local -a r
  mapfile -t r <<<"${rows:-unknown}"
  printf 'suite-timing: host busiest=%s\n' "${r[@]}"
}

cmd_host() {
  [ $# -eq 0 ] || usage "host takes no arguments"
  host_facts
  host_busiest
  return 0
}

# ---------------------------------------------------------------- memory (#1268)
MEM="" SERIES="" OPTS_REST=()

# parse_opts <series-allowed> <args>...: the leading --mem/--series options (either
# "--opt <v>" or "--opt=<v>"; an empty value is refused) into MEM and SERIES, the rest
# into OPTS_REST. Any other --* before the operands is a usage error.
parse_opts() {
  local allow="$1"; shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --mem) [ $# -ge 2 ] || usage "--mem needs a value"; MEM="$2"; shift 2
        [ -n "$MEM" ] || usage "--mem needs a value" ;;
      --mem=*) MEM="${1#--mem=}"; shift; [ -n "$MEM" ] || usage "--mem needs a value" ;;
      --series) [ "$allow" = 1 ] || usage "unknown option: $1"
        [ $# -ge 2 ] || usage "--series needs a file"; SERIES="$2"; shift 2
        [ -n "$SERIES" ] || usage "--series needs a file" ;;
      --series=*) [ "$allow" = 1 ] || usage "unknown option: $1"
        SERIES="${1#--series=}"; shift; [ -n "$SERIES" ] || usage "--series needs a file" ;;
      --*) usage "unknown option: $1" ;;
      *) break ;;
    esac
  done
  OPTS_REST=("$@")
  case "$MEM" in ""|auto|cgroup|pss) ;; *) usage "--mem must be auto, cgroup or pss" ;; esac
}

# mem_knobs: SAMPLE_MS and LEFT_SECS from SUITE_TIMING_SAMPLE_MS (10..10000, default
# 200) and SUITE_TIMING_LEFTOVER_SECS (0..60, default 30); anything else is rc 2.
mem_knobs() {
  SAMPLE_MS="${SUITE_TIMING_SAMPLE_MS:-200}"
  LEFT_SECS="${SUITE_TIMING_LEFTOVER_SECS:-30}"
  if ! [[ $SAMPLE_MS =~ ^[0-9]{1,5}$ ]] || [ $((10#$SAMPLE_MS)) -lt 10 ] || [ $((10#$SAMPLE_MS)) -gt 10000 ]; then
    usage "SUITE_TIMING_SAMPLE_MS must be an integer 10..10000"
  fi
  if ! [[ $LEFT_SECS =~ ^[0-9]{1,2}$ ]] || [ $((10#$LEFT_SECS)) -gt 60 ]; then
    usage "SUITE_TIMING_LEFTOVER_SECS must be an integer 0..60"
  fi
  SAMPLE_MS=$((10#$SAMPLE_MS)) LEFT_SECS=$((10#$LEFT_SECS))
}

# resolve_mode: MODE (cgroup|pss) from MEM, once per invocation. cgroup and auto probe
# for a delegated memory cgroup in a user scope (skipped when the SUITE_TIMING_CGROUP_DIR
# test seam is set); auto falls back to pss and says why in MODE_NOTE; cgroup refuses,
# rc 4.
resolve_mode() {
  MODE_NOTE=""
  if [ "$MEM" = pss ]; then MODE=pss; return 0; fi
  if [ -n "${SUITE_TIMING_CGROUP_DIR:-}" ]; then MODE=cgroup; return 0; fi
  local err rc why
  # Bounded: a wedged user manager must not hang the profile.
  err="$(timeout 10 systemd-run --user --scope --quiet --collect -p MemoryAccounting=yes -- \
    python3 -I -B "$WATCH" --probe 2>&1 </dev/null)"; rc=$?
  if [ "$rc" -eq 0 ]; then MODE=cgroup; return 0; fi
  why="${err%%$'\n'*}"
  [ "$rc" -ne 124 ] || why="timed out after 10 s"
  [ -n "$why" ] || why="rc $rc"
  if [ "$MEM" = cgroup ]; then say "--mem cgroup: no delegated memory cgroup ($why)"; exit 4; fi
  MODE=pss
  MODE_NOTE="mem: fallback pss (cgroup probe failed: $why)"
  say "$MODE_NOTE"
}

# watch_cmd <label> <record> <leftovers> [<series>]: WATCH_CMD = the words that run a
# command under the watcher (in cgroup mode inside its own user scope, unit
# st-<label>-<pid>, named in UNIT).
watch_cmd() {
  WATCH_CMD=()
  UNIT=""
  if [ "$MODE" = cgroup ]; then
    UNIT="st-$(printf '%s' "$1" | tr -c 'A-Za-z0-9_-' '_')-$$"
    WATCH_CMD+=(systemd-run --user --scope --quiet --collect -p MemoryAccounting=yes "--unit=$UNIT" --)
  fi
  WATCH_CMD+=(python3 -I -B "$WATCH" --record "$2" --label "$1" --mode "$MODE"
    --interval-ms "$SAMPLE_MS" --leftover-secs "$LEFT_SECS" --leftovers "$3")
  [ -z "${4:-}" ] || WATCH_CMD+=(--series "$4")
  if [ "$MODE" = cgroup ] && [ -n "${SUITE_TIMING_CGROUP_DIR:-}" ]; then
    WATCH_CMD+=(--cgroup-dir "$SUITE_TIMING_CGROUP_DIR")
  fi
  WATCH_CMD+=(--)
}

# has_label <file> <label>: rc 0 when <file> has a line for <label>.
has_label() { [ -f "$1" ] && awk -v l="$2" '$1 == l { f = 1 } END { exit !f }' "$1"; }

cmd_mem_run() {
  parse_opts 1 "$@"
  set -- "${OPTS_REST[@]+"${OPTS_REST[@]}"}"
  [ $# -ge 4 ] && [ "$3" = -- ] || usage "mem-run needs <outdir> <label> -- <command> [<arg>...]"
  local out="$1" label="$2"
  shift 3
  [[ $label =~ ^[A-Za-z0-9._/][A-Za-z0-9._/-]*$ ]] || usage "bad label: '$label' (letters, digits, . _ / -)"
  [ -n "$MEM" ] || MEM=auto
  mem_knobs
  if has_label "$out/mem.txt" "$label"; then say "$out/mem.txt already has a line for $label"; exit 3; fi
  resolve_mode
  mkdir -p "$out" || exit 2
  touch "$out/mem.txt" "$out/leftovers.txt"
  watch_cmd "$label" "$out/mem.txt" "$out/leftovers.txt" "$SERIES"
  # The command sees the caller's environment minus this script's own knobs.
  local v unset=()
  for v in $(compgen -e); do
    case "$v" in SUITE_TIMING_*) unset+=(-u "$v") ;; esac
  done
  local poller=""
  if [ "$MODE" = cgroup ]; then
    if [ -n "${SUITE_TIMING_CGROUP_DIR:-}" ]; then
      printf '%s\n' "$SUITE_TIMING_CGROUP_DIR" >"$out/running.cgroup"
    else
      (
        for _ in $(seq 1 100); do
          cg="$(systemctl --user show -p ControlGroup --value "$UNIT.scope" 2>/dev/null)"
          if [ -n "$cg" ]; then printf '%s\n' "/sys/fs/cgroup$cg" >"$out/running.cgroup"; exit 0; fi
          sleep 0.1
        done
      ) &
      poller=$!
    fi
  fi
  local rc
  env "${unset[@]+"${unset[@]}"}" "${WATCH_CMD[@]}" "$@"; rc=$?
  if [ -n "$poller" ]; then kill "$poller" 2>/dev/null; wait "$poller" 2>/dev/null; fi
  rm -f "$out/running.cgroup"
  if ! has_label "$out/mem.txt" "$label"; then
    say "no mem line for $label in $out/mem.txt (the watcher failed)"
    [ "$rc" -ne 0 ] || rc=1
  fi
  return "$rc"
}

# ---------------------------------------------------------------- profile
cmd_profile() {
  parse_opts 0 "$@"
  set -- "${OPTS_REST[@]+"${OPTS_REST[@]}"}"
  no_flags "$@"
  [ $# -ge 2 ] || usage "profile needs <outdir> and at least one file"
  local out="$1" f b; shift
  local -A seen=()
  for f; do
    [ -f "$f" ] || usage "no such file: $f"
    b="$(basename "$f")"
    [ -z "${seen[$b]:-}" ] || usage "two files share the basename $b"
    seen[$b]=1
  done
  if [ -d "$out" ] && [ -n "$(ls -A "$out")" ]; then
    say "$out exists and is not empty"; exit 3
  fi
  if [ -n "$MEM" ]; then mem_knobs; resolve_mode; fi
  mkdir -p "$out" || exit 2
  local dir; dir="$(cd "$(dirname "$1")" && pwd)"
  {
    echo "date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "head: $(git -C "$dir" rev-parse HEAD 2>/dev/null || echo none)"
    echo "dirty: $([ -n "$(git -C "$dir" status --porcelain 2>/dev/null)" ] && echo yes || echo no)"
    echo "bats: $(bats --version 2>/dev/null || echo unknown)"
    host_facts | sed 's/^/host-before /'
    if [ -n "$MEM" ]; then
      echo "mem: mode=$MODE interval_ms=$SAMPLE_MS leftover_secs=$LEFT_SECS"
      [ -z "$MODE_NOTE" ] || echo "$MODE_NOTE"
    fi
  } >"$out/meta.txt"
  local rc=0 frc wall plan ok notok skip ms
  : >"$out/rows.txt"
  if [ -n "$MEM" ]; then : >"$out/mem.txt"; : >"$out/leftovers.txt"; fi
  for f; do
    b="$(basename "$f")"
    [ -z "$MEM" ] || watch_cmd "$b" "$out/mem.txt" "$out/leftovers.txt"
    wall="$(timed_bats "$out/$b.tap" "$out/$b.err" "$f")"; frc=$?
    if [ -n "$MEM" ] && ! has_label "$out/mem.txt" "$b"; then say "$f: no mem line"; rc=1; fi
    read -r plan ok notok skip ms < <(tap_counts "$out/$b.tap")
    echo "$b $frc $wall $plan $ok $notok $skip $ms" >>"$out/rows.txt"
    echo "done: $f rc=$frc $(secs "$wall")s"
    if [ "$frc" -ne 0 ]; then rc=1; fi
    if [ "$plan" -eq 0 ]; then say "$f: no plan line"; rc=1
    elif [ $((ok + notok)) -ne "$plan" ]; then say "$f: plan $plan ran $((ok + notok))"; rc=1
    fi
  done
  # The floor: an empty file of $PROBE_TESTS empty tests, run the same way.
  local fl="$out/.floor"; mkdir -p "$fl"
  empty_tests "$PROBE_TESTS" >"$fl/floor-control.bats"
  [ -z "$MEM" ] || watch_cmd floor-control.bats "$out/floor-mem.txt" "$out/leftovers.txt"
  wall="$(timed_bats "$fl/floor.tap" "$fl/floor.err" "$fl/floor-control.bats")"; frc=$?
  WATCH_CMD=()
  read -r plan ok notok skip ms < <(tap_counts "$fl/floor.tap")
  if [ "$frc" -eq 0 ] && [ "$plan" -gt 0 ] && [ $((ok + notok)) -eq "$plan" ]; then
    echo "$PROBE_TESTS $wall $ms" >"$out/floor.txt"
  else
    say "floor control failed (rc=$frc, plan $plan ran $((ok + notok))); no floor.txt"; rc=1
  fi
  host_facts | sed 's/^/host-after /' >>"$out/meta.txt"
  return "$rc"
}

empty_tests() {
  local i
  for ((i = 1; i <= $1; i++)); do printf '@test "suite-timing probe %d" { :; }\n' "$i"; done
}

# ---------------------------------------------------------------- report
need_rows() {
  [ -s "$1/rows.txt" ] || { say "no rows in $1/rows.txt"; exit 2; }
}

cmd_report() {
  no_flags "$@"
  [ $# -eq 1 ] || usage "report needs <outdir>"
  local out="$1"
  need_rows "$out"
  awk '{ p += $4; k += $5; f += $6; s += $7; w += $3; t += $8; n++ }
    END { printf "suite-timing report: files=%d plan=%d ok=%d notok=%d skip=%d wall=%.1fs tests=%.1fs\n", n, p, k, f, s, w / 1000, t / 1000 }' "$out/rows.txt"
  if is_mem_profile "$out"; then
    echo "note: a --mem profile: walls include the --mem watcher's start-up and leftover wait"
  fi
  echo
  echo "outside tests = wall - tests: bats start-up, setup_file/teardown_file, and each test's process start and file re-sourcing."
  echo
  echo "| file | wall s | tests s | outside tests s | tests | skips |"
  echo "|---|--:|--:|--:|--:|--:|"
  LC_ALL=C sort -k3,3nr -k1,1 "$out/rows.txt" \
    | awk '{ printf "| %s | %.1f | %.1f | %.1f | %d | %d |\n", $1, $3 / 1000, $8 / 1000, ($3 - $8) / 1000, $4, $7 }'
  if [ -s "$out/floor.txt" ]; then
    local n w t
    read -r n w t <"$out/floor.txt"
    echo
    printf '%s%s\n' "floor: an empty file of $n empty tests: wall=$(secs "$w")s, tests=$(secs "$t")s" \
      " (bats start-up and per-test process cost; part of every file's outside-tests time)"
  fi
  echo
  echo "| test ms | file | test |"
  echo "|--:|---|---|"
  local b i ms name
  {
    while read -r b _; do
      i=0
      [ -f "$out/$b.tap" ] || continue
      while IFS=$'\t' read -r ms _ name; do
        i=$((i + 1))
        printf '%s\t%s\t%s\t%s\n' "$ms" "$b" "$i" "${name//|/\\|}"
      done < <(tap_times "$out/$b.tap")
    done <"$out/rows.txt"
  } | LC_ALL=C sort -t $'\t' -k1,1nr -k2,2 -k3,3n | head -n 30 \
    | awk -F'\t' '{ printf "| %s | %s | %s |\n", $1, $2, $4 }'
  return 0
}

# ---------------------------------------------------------------- table
# read_meta <meta.txt>: set the caller's date, batsv, nproc and cpu from a profile's
# meta.txt (each empty when absent).
read_meta() {
  date="$(sed -n 's/^date: //p' "$1" 2>/dev/null | head -n 1)"
  batsv="$(sed -n 's/^bats: //p' "$1" 2>/dev/null | head -n 1)"
  nproc="$(grep -m1 -o 'suite-timing: host nproc=.*' "$1" 2>/dev/null)"
  cpu="$(grep -m1 -o 'suite-timing: host cpu=.*' "$1" 2>/dev/null)"
}

cmd_table() {
  no_flags "$@"
  [ $# -eq 2 ] || usage "table needs <outdir> and <subject>"
  local out="$1" subject="$2"
  need_rows "$out"
  if is_mem_profile "$out"; then
    say "$out is a --mem profile (its walls include the watcher); refresh suite-times.txt from a profile without --mem"
    exit 2
  fi
  local date batsv nproc cpu
  read_meta "$out/meta.txt"
  cat <<EOF
# scripts/ci/suite-times.txt — #1266: per-file cost of the bats suite, one bats
# process per file, one file at a time, on one host. A MEASUREMENT RECORD: nothing
# reads this file to select or weight tests.
#
# Rows: "<basename> <wall_s> <tests_s> <tests> <skips>". wall_s is the file's whole
# bats process (start-up, setup_file/teardown_file, every test); tests_s is the sum
# of its --timing per-test times; tests is its plan; skips its skipped tests.
#
# Source: ${date:-unknown}, \`scripts/ci/suite-timing.sh profile\`, one
# \`bats --tap --timing\` process per file, one file at a time.
# Subject: $subject
# bats: ${batsv:-unknown}
# ${nproc:-suite-timing: host nproc=unknown}
# ${cpu:-suite-timing: host cpu=unknown}
#
# Refresh, on a quiet box (no other session loading it), from the repo root:
#   scripts/ci/suite-timing.sh profile <outdir> \$(find tests -maxdepth 1 -name '*.bats' | LC_ALL=C sort)
#   scripts/ci/suite-timing.sh table <outdir> "master <sha7> plus <what else>" > scripts/ci/suite-times.txt
# Replace the whole file; never merge rows from two runs.
EOF
  LC_ALL=C sort -k1,1 "$out/rows.txt" \
    | awk '{ printf "%s %.1f %.1f %d %d\n", $1, $3 / 1000, $8 / 1000, $4, $7 }'
}

# ---------------------------------------------------------------- memreport / memtable
is_mem_profile() { grep -q '^mem:' "$1/meta.txt" 2>/dev/null; }

need_mem() {
  [ -s "$1/mem.txt" ] || { say "no mem lines in $1/mem.txt"; exit 2; }
}

# blind_spots: each instrument's blind spots, one line each (also in the header above
# and in tests/README.md "Suite memory").
blind_spots() {
  cat <<'EOF'
memory.peak is a kernel high-water mark that includes page cache, kernel memory and the watcher itself; never add it to cache.
A cgroup is charged for a page by the process that first touches it: page cache an earlier file (or another process) already filled is not charged again, so cache depends on run order.
anon, file, PSS and scratch are sampled every interval_ms (scratch at >= 1 s), so a spike shorter than that is missed.
PSS splits shared pages among sharers, so the tree undercounts pages shared with outside processes; RSS and the Windows working set count shared pages once per process.
The subreaper misses a process started outside the tree (by a service manager, systemd-run, D-Bus activation) and one under a nested subreaper.
A nested systemd-run --user --scope inside an observed run (tests/suite-timing.bats's own --mem auto test) moves its processes out of the outer scope.
The scratch proxy sees only BATS_RUN_TMPDIR (summed over every distinct one seen, nested runs included).
A leftover is counted by its topmost process; its children are ended with it but not counted.
EOF
}

# mb: KiB to MB with one decimal; "-" stays "-".
MB_AWK='function mb(v) { return v == "-" ? "-" : sprintf("%.1f", v / 1024) }'

cmd_memreport() {
  no_flags "$@"
  [ $# -eq 1 ] || usage "memreport needs <outdir>"
  local out="$1"
  need_mem "$out"
  local lf="$out/leftovers.txt"
  [ -f "$lf" ] || lf=/dev/null
  awk -v lf="$lf" "$MB_AWK"'
    { n++; m[$4] = 1; if ($5 != "-" && $5 + 0 > pk) pk = $5 }
    END {
      while ((getline l < lf) > 0) { split(l, a, " "); left++; if (!(a[1] in seen)) { seen[a[1]] = 1; labels++ } }
      mode = ""; for (k in m) mode = (mode == "" ? k : "mixed")
      printf "suite-memory report: lines=%d mode=%s peak_max=%sMB leftovers=%d in %d labels\n", n, mode, mb(pk + 0), left, labels
    }' "$out/mem.txt"
  echo
  echo "| label | mode | peak MB | anon MB | cache MB | cache left MB | scratch MB | pump MB | left | wall s |"
  echo "|---|---|--:|--:|--:|--:|--:|--:|--:|--:|"
  awk '{ print ($5 == "-" ? -1 : $5) "\t" $0 }' "$out/mem.txt" | LC_ALL=C sort -t $'\t' -k1,1nr -k2,2 | cut -f2- \
    | awk "$MB_AWK"'{ printf "| %s | %s | %s | %s | %s | %s | %s | %s | %s | %.1f |\n", $1, $4, mb($5), mb($6), mb($7), mb($8), mb($9), mb($10), $11, $3 / 1000 }'
  echo
  echo "| label | leftover | outlived s | ended |"
  echo "|---|---|--:|---|"
  [ ! -s "$out/leftovers.txt" ] || LC_ALL=C sort -s -k1,1 "$out/leftovers.txt" \
    | awk '{ o = $3; ge = sub(/^>=/, "", o); printf "| %s | %s | %s%.1f | %s |\n", $1, $2, (ge ? ">=" : ""), o / 1000, $4 }'
  return 0
}

cmd_memtable() {
  no_flags "$@"
  [ $# -eq 2 ] || usage "memtable needs <outdir> and <subject>"
  local out="$1" subject="$2"
  need_mem "$out"
  local n r
  n="$(grep -c . "$out/mem.txt")"
  if [ -f "$out/rows.txt" ]; then
    r="$(grep -c . "$out/rows.txt")"
    [ "$n" -eq "$r" ] || { say "$out: $n mem lines for $r rows (a file has no mem line); no table"; exit 2; }
  fi
  local date batsv nproc cpu mode
  read_meta "$out/meta.txt"
  mode="$(grep -m1 -o '^mem: mode=[a-z]* interval_ms=[0-9]*' "$out/meta.txt" 2>/dev/null)"
  cat <<EOF
# scripts/ci/suite-memory.txt — #1268: per-file memory of the bats suite, one bats
# process per file, one file at a time, on one host, under
# \`scripts/ci/suite-timing.sh profile --mem\`. A MEASUREMENT RECORD: nothing reads this
# file to select, weight or gate tests.
#
# Rows: "<basename> <mode> <peak_mb> <anon_mb> <cache_mb> <cache_end_mb> <scratch_mb>
# <left>". peak: the file's high-water mark (cgroup: memory.peak; pss: the largest
# sampled PSS sum of its process tree); anon: the largest sampled anonymous memory;
# cache / cache_end: the largest sampled and the final page cache charged to it
# (cgroup only, else "-"); scratch: the largest sampled bytes under its
# BATS_RUN_TMPDIR ("-" when never sampled); left: processes it left running. MB = MiB.
# "# left:" lines name each leftover by command, with seconds outlived and how it ended.
#
# Source: ${date:-unknown}, ${mode:-mem: mode=unknown}
# Subject: $subject
# bats: ${batsv:-unknown}
# ${nproc:-suite-timing: host nproc=unknown}
# ${cpu:-suite-timing: host cpu=unknown}
#
# Blind spots:
EOF
  blind_spots | sed 's/^/#   /'
  cat <<'EOF'
#
# Refresh, on a quiet box (no other session loading it), from the repo root:
#   scripts/ci/suite-timing.sh profile --mem cgroup <outdir> $(find tests -maxdepth 1 -name '*.bats' | LC_ALL=C sort)
#   scripts/ci/suite-timing.sh memtable <outdir> "master <sha7> plus <what else>" > scripts/ci/suite-memory.txt
# Replace the whole file; never merge rows from two runs.
EOF
  LC_ALL=C sort -k1,1 "$out/mem.txt" \
    | awk "$MB_AWK"'{ printf "%s %s %s %s %s %s %s %s\n", $1, $4, mb($5), mb($6), mb($7), mb($8), mb($9), $11 }'
  [ ! -s "$out/leftovers.txt" ] || LC_ALL=C sort -s -k1,1 "$out/leftovers.txt" \
    | awk '{ o = $3; sub(/^>=/, "", o); printf "# left: %s %s %.1f %s\n", $1, $2, o / 1000, $4 }'
}

# ---------------------------------------------------------------- setup-cost
PROBES=()
cleanup_probes() { local p; for p in "${PROBES[@]+"${PROBES[@]}"}"; do rm -rf "$p"; done; }

# probe_run <file> <tmpdir>: run one probe the profile's way; echo "<wall_ms>
# <median per-test ms>" (an even count takes the mean of the middle two, rounded up).
probe_run() {
  local wall med
  wall="$(timed_bats "$2/probe.tap" "$2/probe.err" "$1")" || return 1
  med="$(tap_times "$2/probe.tap" | awk -F'\t' '$2 == "ok" { print $1 }' | median)" || return 1
  echo "$wall $med"
}

# probe_failure <tmpdir>: the failed probe's first "not ok" line and its first
# diagnostic past the location lines, from its TAP or its stderr (where bats reports a
# probe that does not parse), else its first stderr line.
probe_failure() {
  local s
  s="$(awk '/^not ok / && !n { n = 1; l = $0; next }
    n == 1 && /^# ./ && !/^# \((in test file|from function)/ { sub(/^#[ \t]*/, ""); print l " / " $0; n = 2; exit }
    END { if (n == 1) print l }' "$1/probe.tap" "$1/probe.err" 2>/dev/null)"
  [ -n "$s" ] || s="$(grep -m1 . "$1/probe.err" 2>/dev/null)"
  printf '%s' "${s:-no failing TAP line and no stderr}"
}

# hooks <mode> <file> <first-test-line>: the setup/teardown/setup_file/teardown_file
# definitions of <file> (each to its first column-0 "}", or one line when it closes
# on its own line). mode lift prints them and notes on stderr each one defined below
# the first @test; mode strip prints the file's first <first-test-line - 1> lines
# without them.
hooks() {
  awk -v mode="$1" -v first="$3" -v file="$(basename "$2")" '
    function is_start(l) {
      return l ~ /^(setup|teardown|setup_file|teardown_file)[ \t]*\(\)/ \
        || l ~ /^function[ \t]+(setup|teardown|setup_file|teardown_file)([ \t(]|$)/
    }
    mode == "strip" && NR >= first { exit }
    !inf && is_start($0) {
      inf = 1
      nm = $0; sub(/^function[ \t]+/, "", nm); sub(/[ \t(].*/, "", nm)
      if (mode == "lift" && NR > first)
        printf "note: %s: %s() is defined below the first @test (line %d); lifted into the probe\n", file, nm, NR > "/dev/stderr"
      if ($0 ~ /\}[ \t;]*$/) { if (mode == "lift") print; inf = 0; next }
    }
    inf { if (mode == "lift") print; if ($0 ~ /^\}/) inf = 0; next }
    mode == "strip" { print }
  ' "$2"
}

cmd_setup_cost() {
  no_flags "$@"
  [ $# -ge 1 ] || usage "setup-cost needs at least one file"
  local f
  for f; do [ -f "$f" ] || usage "no such file: $f"; done
  trap cleanup_probes EXIT
  trap 'cleanup_probes; exit 130' INT
  trap 'cleanup_probes; exit 143' TERM
  local rc=0 tmp dir base stem first count per out once est kind m p w ok
  tmp="$(mktemp -d)" || exit 2
  PROBES+=("$tmp")
  echo "| file | setup ms per test | outside ms per test | tests | estimate s | once ms |"
  echo "|---|--:|--:|--:|--:|--:|"
  for f; do
    base="$(basename "$f")"; stem="${base%.bats}"
    dir="$(cd "$(dirname "$f")" && pwd)"
    first="$(grep -n -m1 -E '^[[:space:]]*@test[[:space:]]' "$f" | cut -d: -f1)"
    if [ -z "$first" ]; then say "$base: no @test"; rc=1; continue; fi
    hooks strip "$f" "$first" >"$tmp/pre"
    hooks lift "$f" "$first" >"$tmp/hooks" 2>"$tmp/notes"
    cat "$tmp/notes" >&2
    local -a walls=() meds=()
    ok=1
    for kind in probe control; do
      for m in "$PROBE_TESTS" $((2 * PROBE_TESTS)); do
        p="$dir/.suite-timing-probe.$stem.$$.$kind$m"
        PROBES+=("$p")
        if [ "$kind" = probe ]; then
          { cat "$tmp/pre" "$tmp/hooks"; empty_tests "$m"; } >"$p"
        else
          empty_tests "$m" >"$p"
        fi
        w="$(probe_run "$p" "$tmp")" || ok=0
        rm -f "$p"
        [ "$ok" -eq 1 ] || break 2
        walls+=("${w% *}"); meds+=("${w#* }")
      done
    done
    if [ "$ok" -ne 1 ]; then say "$base: probe run failed: $(probe_failure "$tmp")"; rc=1; continue; fi
    count="$(run_bats "$tmp/count" "$tmp/count.err" --count "$f" && cat "$tmp/count")"
    [[ $count =~ ^[0-9]+$ ]] || { say "$base: bats --count failed"; rc=1; continue; }
    # setup: the 40-test medians of --timing (probe - control), which covers
    # setup()/teardown() inside each test's own span and is robust to load. outside:
    # the wall slope difference beyond that (top-level code re-sourced per test);
    # once: the one-time remainder. Both wall-based columns are as noisy as the box.
    read -r per out once est < <(awk -v p20="${walls[0]}" -v p40="${walls[1]}" -v c20="${walls[2]}" \
        -v c40="${walls[3]}" -v pm="${meds[1]}" -v cm="${meds[3]}" -v n="$PROBE_TESTS" -v cnt="$count" '
      function r(x) { return x < 0 ? -int(-x + 0.5) : int(x + 0.5) }
      BEGIN {
        ps = (p40 - p20) / n; cs = (c40 - c20) / n; per = pm - cm; out = ps - cs - per
        once = (p20 - ps * n) - (c20 - cs * n)
        printf "%d %d %d %.1f\n", per, r(out), r(once), (per + out) * cnt / 1000
      }')
    echo "| $base | $per | $out | $count | $est | $once |"
  done
  return "$rc"
}

# ---------------------------------------------------------------- CI readers
REPO=""
RUN_RE='^([0-9]+)(/([1-9][0-9]{0,2}))?$'
WEIGHTS_ROW_RE='^([A-Za-z0-9_][A-Za-z0-9._-]*\.bats) (0|[1-9][0-9]{0,4})$'
UNLISTED_SECS=15   # scripts/ci/suite-shard.sh's DEFAULT_SECS: a file with no row
parse_repo() {
  ARGS=()
  while [ $# -gt 0 ]; do
    case "$1" in
      -R) [ $# -ge 2 ] || usage "-R needs <owner/repo>"; REPO="$2"; shift 2 ;;
      --*|-?*) usage "unknown option: $1" ;;
      *) ARGS+=("$1"); shift ;;
    esac
  done
  [[ $REPO =~ ^[^/[:space:]]+/[^/[:space:]]+$ ]] || usage "needs -R <owner/repo>"
}
run_arg() { [[ $1 =~ $RUN_RE ]] || usage "not a <run-id> or <run-id>/<attempt>: $1"; }

# fetch_run <run>[/<attempt>] <tmp>: that attempt's run object (run.json), jobs
# (jobs.json) and log (log.txt) into <tmp>; a bare id reads the run's latest attempt
# (its run object is that attempt's, with its run_attempt). Sets RUN_LABEL to
# <id>/<attempt>.
fetch_run() {
  local id att
  run_arg "$1"
  id="${BASH_REMATCH[1]}" att="${BASH_REMATCH[3]}"
  if [ -z "$att" ]; then
    gh api "repos/$REPO/actions/runs/$id" >"$2/run.json" || { say "gh api failed for run $id"; exit 1; }
    att="$(jq -r '.run_attempt // empty' "$2/run.json" 2>/dev/null)"
    [[ $att =~ ^[1-9][0-9]{0,2}$ ]] || { say "run $id: no run_attempt in its run object"; exit 1; }
    RUN_LABEL="$id/$att"
  else
    RUN_LABEL="$id/$att"
    gh api "repos/$REPO/actions/runs/$id/attempts/$att" >"$2/run.json" \
      || { say "gh api failed for run $RUN_LABEL"; exit 1; }
  fi
  jq -e '.run_started_at | strings' "$2/run.json" >/dev/null 2>&1 \
    || { say "run $RUN_LABEL: no run_started_at in its run object"; exit 1; }
  gh api "repos/$REPO/actions/runs/$id/attempts/$att/jobs?per_page=100" >"$2/jobs.json" \
    || { say "gh api failed for run $RUN_LABEL's jobs"; exit 1; }
  jq -e '.jobs | arrays' "$2/jobs.json" >/dev/null 2>&1 || { say "run $RUN_LABEL: jobs response is not JSON"; exit 1; }
  gh run view "$id" -R "$REPO" --attempt "$att" --log >"$2/log.txt" \
    || { say "gh run view --log failed for run $RUN_LABEL"; exit 1; }
}

# shard_steps <tmp>: per "bats shard <k> of <K>" job of jobs.json, one line
#   <k> <K> <conclusion> <step_s|none> <fresh|copied> <queue_s|none> <head_sha>
# step_s: the one "Run bats shard" step's seconds, if it finished. copied: that step
# started before the attempt's run_started_at (a re-run of failed jobs copies the
# other jobs' old steps). queue_s: the job's started_at - created_at, never negative.
shard_steps() {
  jq -r --slurpfile run "$1/run.json" '($run[0].run_started_at | fromdateiso8601) as $rs
    | .jobs[] | select(.name | test("^bats shard [0-9]{1,3} of [0-9]{1,3}$"))
    | (.name | capture("shard (?<k>[0-9]+) of (?<n>[0-9]+)")) as $m
    | ((.steps // []) | map(select(.name == "Run bats shard"))) as $s
    | (($s | length) == 1 and ($s[0].started_at | type) == "string") as $began
    | [ ($m.k | tonumber | tostring), ($m.n | tonumber | tostring), (.conclusion // "none"),
        (if $began and ($s[0].completed_at | type) == "string"
         then (($s[0].completed_at | fromdateiso8601) - ($s[0].started_at | fromdateiso8601) | tostring)
         else "none" end),
        (if $began and ($s[0].started_at | fromdateiso8601) < $rs then "copied" else "fresh" end),
        (if (.created_at | type) == "string" and (.started_at | type) == "string"
         then ((.started_at | fromdateiso8601) - (.created_at | fromdateiso8601)
               | if . < 0 then 0 else . end | tostring)
         else "none" end),
        (.head_sha // "none") ] | join(" ")' "$1/jobs.json"
}

# read_shards <tmp>: the attempt's shard jobs into SK (the shard count), ST/QU (k ->
# step s / queue s) and SHA; NAMES_WHY is set when the job names do not make one set
# 1..K, and WHY to the first reason the attempt is not a sample (NAMES_WHY included).
read_shards() {
  local steps k n concl step copy q sha
  steps="$(shard_steps "$1")" || { say "run $RUN_LABEL: jq failed"; exit 1; }
  SK="" SHA="" WHY="" NAMES_WHY=""
  declare -gA ST=() QU=() CO=() CP=()
  while read -r k n concl step copy q sha; do
    [ -n "$k" ] || continue
    if [ -z "$SK" ]; then SK="$n"; elif [ "$n" != "$SK" ]; then NAMES_WHY="job names disagree on the shard count"; fi
    [ "$k" -ge 1 ] && [ "$k" -le "$n" ] || NAMES_WHY="${NAMES_WHY:-bats shard $k of $n is outside 1..$n}"
    [ -z "${CO[$k]+x}" ] || NAMES_WHY="${NAMES_WHY:-bats shard $k of $n appears twice}"
    CO[$k]="$concl" ST[$k]="$step" CP[$k]="$copy" QU[$k]="$q"; SHA="$sha"
  done <<<"$steps"
  [ -n "$SK" ] || NAMES_WHY="no bats shard job"
  if [ -z "$NAMES_WHY" ]; then
    for ((k = 1; k <= SK; k++)); do
      [ -n "${CO[$k]+x}" ] || { NAMES_WHY="no bats shard $k of $SK"; break; }
    done
  fi
  WHY="$NAMES_WHY"
  [ -z "$WHY" ] || return 0
  for ((k = 1; k <= SK; k++)); do
    [ "${CO[$k]}" = success ] || { WHY="bats shard $k of $SK concluded ${CO[$k]}"; return 0; }
    [ "${ST[$k]}" != none ] || { WHY="bats shard $k of $SK has no finished Run bats shard step"; return 0; }
    [ "${CP[$k]}" = fresh ] || { WHY="bats shard $k of $SK did not run in this attempt"; return 0; }
  done
}

# split_log <tmp> <K>: the text column of shard k's lines into <tmp>/s<k>.txt, k = 1..K,
# in one pass. A line of another shard count is not shard k's.
LOG_RE=$'^bats shard ([0-9]{1,3}) of ([0-9]{1,3})\t[^\t]*\t(\xef\xbb\xbf)?[0-9TZ:.-]+ (.*)$'
split_log() {
  local line k fd
  local -a fds=()
  for ((k = 1; k <= $2; k++)); do exec {fd}>"$1/s$k.txt"; fds[k]="$fd"; done
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ $line =~ $LOG_RE ]] || continue
    k=$((10#${BASH_REMATCH[1]}))
    [ "$((10#${BASH_REMATCH[2]}))" -eq "$2" ] && [ "$k" -ge 1 ] && [ "$k" -le "$2" ] \
      && printf '%s\n' "${BASH_REMATCH[4]}" >&"${fds[k]}"
  done <"$1/log.txt"
  for ((k = 1; k <= $2; k++)); do fd="${fds[k]}"; exec {fd}>&-; done
}

# make_tmp: a temp dir in TMPD, removed on exit.
make_tmp() {
  TMPD="$(mktemp -d)" || exit 1
  trap 'rm -rf "$TMPD"' EXIT
}

# ratio <n>...: max/min of the numbers, two decimals ("n/a" when the min is 0).
ratio() { printf '%s\n' "$@" | awk 'NR == 1 || $1 > M { M = $1 } NR == 1 || $1 < m { m = $1 }
  END { if (m > 0) printf "%.2f", M / m; else printf "n/a" }'; }

cmd_ci_shards() {
  parse_repo "$@"
  [ "${#ARGS[@]}" -ge 1 ] || usage "ci-shards needs at least one run id"
  local a
  for a in "${ARGS[@]}"; do run_arg "$a"; done
  make_tmp
  local tmp="$TMPD" rows=() slow=() k0="" k n sum max maxk q qmax ss
  for a in "${ARGS[@]}"; do
    fetch_run "$a" "$tmp"
    read_shards "$tmp"
    [ -z "$WHY" ] || { say "ci-shards: $RUN_LABEL not counted ($WHY)"; continue; }
    if [ -n "$k0" ] && [ "$SK" -ne "$k0" ]; then
      say "ci-shards: $RUN_LABEL not counted ($SK shards, not $k0 as the first counted run)"; continue
    fi
    split_log "$tmp" "$SK"
    sum=0 max=-1 maxk=0 qmax=0 ss=""
    for ((k = 1; k <= SK; k++)); do
      n="$(sed -n "s|^shard $k/$SK: \([0-9][0-9]*\) files\$|\1|p" "$tmp/s$k.txt" | head -n 1)"
      [ -n "$n" ] || { say "run $RUN_LABEL: shard $k's log has no 'shard $k/$SK: <n> files' line"; exit 1; }
      sum=$((sum + n)); ss+="${ss:+ }${ST[$k]}"
      if [ "${ST[$k]}" -gt "$max" ]; then max="${ST[$k]}"; maxk="$k"; fi
      q="${QU[$k]}"
      if [ "$q" = none ] || [ "$qmax" = none ]; then qmax=none; elif [ "$q" -gt "$qmax" ]; then qmax="$q"; fi
    done
    [ -n "$k0" ] || k0="$SK"
    [ "$qmax" = none ] || qmax="$qmax s"
    rows+=("| $RUN_LABEL | ${SHA:0:7} | $sum | $SK | $ss | $max s (shard $maxk) | $qmax |")
    slow+=("$max")
  done
  [ "${#rows[@]}" -gt 0 ] || { say "no run counted"; exit 3; }
  echo "| run | commit | files | shards | shard s | slowest | queue |"
  echo "|---|---|--:|--:|---|---|--:|"
  printf '%s\n' "${rows[@]}"
  echo
  local med
  med="$(printf '%s\n' "${slow[@]}" | median)"
  echo "median of the slowest shard over ${#slow[@]} green runs: $med s"
}

# ci_files_read <sub> <args>...: ci-files' and ci-weights' shared read. Checks the tree,
# then fills SROWS (the shard table's rows), FROWS ("<ms>|<file>|<shard>|<tests>"),
# BALANCE (the balance lines) and WHAT, RUN_LABEL, RUN_DATE.
ci_files_read() {
  local sub="$1"; shift
  parse_repo "$@"
  [ "${#ARGS[@]}" -eq 2 ] || usage "$sub needs <run-id>[/<attempt>] <tree>"
  local arg="${ARGS[0]}" tree="${ARGS[1]}"
  run_arg "$arg"
  [ -d "$tree/tests" ] || usage "no tests/ in $tree"
  make_tmp
  local tmp="$TMPD"
  fetch_run "$arg" "$tmp"
  local head event
  head="$(jq -r '.head_sha // empty' "$tmp/run.json")" || { say "run $RUN_LABEL: jq failed"; exit 1; }
  event="$(jq -r '.event // "unknown"' "$tmp/run.json")"
  RUN_DATE="$(jq -r '.run_started_at[0:10]' "$tmp/run.json")"
  [ -n "$head" ] || { say "run $RUN_LABEL: no head_sha"; exit 1; }
  local mline mh mb
  mline="$(grep -m1 -oE 'HEAD is now at [0-9a-f]+ Merge [0-9a-f]{40} into [0-9a-f]{40}' "$tmp/log.txt")"
  if [ "$event" = pull_request ] && [ -z "$mline" ]; then
    say "run $RUN_LABEL is a pull_request run, but its log has no 'HEAD is now at <sha> Merge <head> into <base>' line"
    exit 1
  elif [ "$event" != pull_request ] && [ -n "$mline" ]; then
    say "run $RUN_LABEL is a $event run, but its log checks out a pull_request merge"; exit 1
  fi
  local th; th="$(git -C "$tree" rev-parse HEAD 2>/dev/null)" || { say "$tree is not a git tree"; exit 1; }
  if [ -n "$mline" ]; then
    read -r _ _ _ _ _ _ mh _ mb <<<"$mline"
    local p1 p2
    p1="$(git -C "$tree" rev-parse -q --verify 'HEAD^1' 2>/dev/null)"
    p2="$(git -C "$tree" rev-parse -q --verify 'HEAD^2' 2>/dev/null)"
    if [ "$p1" != "$mb" ] || [ "$p2" != "$mh" ]; then
      say "tree $th is not a merge of $mh into $mb (the run tested that merge);" \
        "check out GitHub's merge (git fetch origin pull/<N>/merge && git checkout --detach FETCH_HEAD)" \
        "or, on a checkout of ${mb:0:7}, git merge --no-ff ${mh:0:7}"
      exit 3
    fi
    WHAT="${head:0:7} (pull_request merge of ${mh:0:7} into ${mb:0:7})"
  else
    [ "$th" = "$head" ] || { say "tree HEAD $th is not run $RUN_LABEL's head $head"; exit 3; }
    WHAT="${head:0:7}"
  fi
  read_shards "$tmp"
  [ -z "$NAMES_WHY" ] || { say "run $RUN_LABEL: $NAMES_WHY"; exit 1; }
  local k K="$SK"
  # Membership: the union of the printed lists must be the tree's tests/*.bats.
  split_log "$tmp" "$K"
  for ((k = 1; k <= K; k++)); do
    grep -q "^shard $k/$K: [0-9]* files$" "$tmp/s$k.txt" || { say "run $RUN_LABEL: shard $k has no file list"; exit 1; }
    sed -n "/^shard $k\/$K: [0-9]* files\$/,/^[^ ]/p" "$tmp/s$k.txt" | sed -n 's/^  \(tests\/.*\.bats\)$/\1/p' >"$tmp/f$k.txt"
  done
  for ((k = 1; k <= K; k++)); do cat "$tmp/f$k.txt"; done | LC_ALL=C sort >"$tmp/printed.txt"
  (cd "$tree" && find tests -maxdepth 1 -name '*.bats' | LC_ALL=C sort) >"$tmp/tree.txt"
  local gap
  gap="$(LC_ALL=C comm -3 "$tmp/printed.txt" "$tmp/tree.txt" | head -n 1 | sed 's/^\t//')"
  if [ -n "$gap" ]; then
    say "run $RUN_LABEL: the printed shard lists and $tree/tests/*.bats differ, first at $gap"; exit 1
  fi
  count_files "$tree" "$tmp/printed.txt" "$tmp/counts.txt" || { say "bats --count failed in $tree"; exit 1; }
  local -A cnt=() wt=()
  local cf cc line wf="$tree/scripts/ci/suite-weights.txt" ln=0 table=""
  while read -r cf cc; do cnt[$cf]="$cc"; done <"$tmp/counts.txt"
  if [ -f "$wf" ]; then
    table=1
    while IFS= read -r line || [ -n "$line" ]; do
      ln=$((ln + 1)); line="${line%$'\r'}"
      [ -z "$line" ] || [[ $line == '#'* ]] && continue
      [[ $line =~ $WEIGHTS_ROW_RE ]] || { say "$wf line $ln is not a weights row: $line"; exit 1; }
      [ -z "${wt[${BASH_REMATCH[1]}]+x}" ] || { say "$wf line $ln repeats ${BASH_REMATCH[1]}"; exit 1; }
      wt[${BASH_REMATCH[1]}]="${BASH_REMATCH[2]}"
    done <"$wf"
  fi
  SROWS=() FROWS=() BALANCE=()
  local f c plan timed np cpu sum i j b
  local -a ms raw=() priced=()
  local -A bycpu=()
  for ((k = 1; k <= K; k++)); do
    plan="$(sed -n 's/^1\.\.\([0-9][0-9]*\)$/\1/p' "$tmp/s$k.txt" | head -n 1)"
    np="$(sed -n 's/^suite-timing: host nproc=//p' "$tmp/s$k.txt" | tail -n 1)"
    cpu="$(sed -n 's/^suite-timing: host cpu=//p' "$tmp/s$k.txt" | tail -n 1)"
    mapfile -t ms < <(tap_times "$tmp/s$k.txt" | cut -f1)
    timed="${#ms[@]}"
    [ "$timed" -gt 0 ] || { say "run $RUN_LABEL: shard $k has no timed TAP line (did it run bats --timing?)"; exit 1; }
    local total=0 fn=0 tms=0 pr=0
    i=0
    while IFS= read -r f; do
      c="${cnt[$f]:-}"
      [[ $c =~ ^[0-9]+$ ]] || { say "bats --count failed on $tree/$f"; exit 1; }
      sum=0
      for ((j = i; j < i + c && j < timed; j++)); do sum=$((sum + ms[j])); done
      i=$((i + c)); total=$((total + c)); fn=$((fn + 1)); tms=$((tms + sum))
      b="${f##*/}"; pr=$((pr + ${wt[$b]:-$UNLISTED_SECS}))
      FROWS+=("$sum|$f|$k|$c")
    done <"$tmp/f$k.txt"
    [ "$total" -eq "${plan:-0}" ] || { say "run $RUN_LABEL: shard $k's file counts sum to $total, its plan is ${plan:-absent}"; exit 1; }
    [ "$timed" -eq "$total" ] || { say "run $RUN_LABEL: shard $k has $timed timed lines for $total tests"; exit 1; }
    raw+=("$tms"); priced+=("$pr")
    [ -z "$cpu" ] || bycpu[$cpu]+="$tms "
    [ -n "$table" ] || pr=absent
    SROWS+=("| $k | ${np:-absent} | ${cpu:-absent} | $fn | $total | $(secs "$tms") | $pr | ${ST[$k]:-none} |")
  done
  BALANCE+=("shard sums: max/min = $(ratio "${raw[@]}")")
  local model
  local -a v
  while IFS= read -r model; do
    [ -n "$model" ] || continue
    read -ra v <<<"${bycpu[$model]}"
    [ "${#v[@]}" -ge 2 ] && BALANCE+=("shard sums, cpu $model: max/min = $(ratio "${v[@]}") over ${#v[@]} shards")
  done < <(printf '%s\n' "${!bycpu[@]}" | LC_ALL=C sort)
  if [ -n "$table" ]; then BALANCE+=("priced: max/min = $(ratio "${priced[@]}")"); else BALANCE+=("priced: absent"); fi
}

cmd_ci_files() {
  ci_files_read ci-files "$@"
  [ -z "$WHY" ] || say "ci-files: run $RUN_LABEL is not a sample ($WHY); shown as read"
  echo "ci-files: run $RUN_LABEL $WHAT: per-file SUMMED TEST TIMES from --timing (not file walls; two files share each runner)"
  echo
  echo "| shard | nproc | cpu | files | tests | summed test s | priced s | step s |"
  echo "|--:|--:|---|--:|--:|--:|--:|--:|"
  printf '%s\n' "${SROWS[@]}"
  echo
  printf '%s\n' "${BALANCE[@]}"
  echo
  echo "| file | shard | tests | summed test s |"
  echo "|---|--:|--:|--:|"
  printf '%s\n' "${FROWS[@]}" | LC_ALL=C sort -t'|' -k1,1nr -k2,2 \
    | awk -F'|' '{ printf "| %s | %s | %s | %.1f |\n", $2, $3, $4, $1 / 1000 }'
}

cmd_ci_weights() {
  ci_files_read ci-weights "$@"
  [ -z "$WHY" ] || { say "run $RUN_LABEL is not a green attempt: $WHY"; exit 1; }
  cat <<EOF
# scripts/ci/suite-weights.txt — #1034: what each bats file costs on a CI shard, read by
# scripts/ci/suite-shard.sh to place the files of test.yml's bats shards. A row is
# "<basename> <seconds>": the file's summed test seconds (bats --timing) in one green
# run, rounded up, minimum 1. A weight only balances the shards; it never selects. A
# file with no row weighs ${UNLISTED_SECS} s and its shard's log names it; a row with no file is
# ignored.
# Source: run $RUN_LABEL of $REPO at $WHAT, started $RUN_DATE.
# Refresh: on any green master run, with <tree> a checkout of its head,
#   scripts/ci/suite-timing.sh ci-weights -R $REPO <run-id> <tree> > scripts/ci/suite-weights.txt
# and replace this whole file.
EOF
  printf '%s\n' "${FROWS[@]}" | awk -F'|' '{ n = $2; sub(/.*\//, "", n); s = int(($1 + 999) / 1000); if (s < 1) s = 1; print n " " s }' \
    | LC_ALL=C sort -k1,1
}

# ---------------------------------------------------------------- main
[ $# -ge 1 ] || usage
sub="$1"; shift
case "$sub" in
  profile) cmd_profile "$@" ;;
  mem-run) cmd_mem_run "$@" ;;
  memreport) cmd_memreport "$@" ;;
  memtable) cmd_memtable "$@" ;;
  report) cmd_report "$@" ;;
  table) cmd_table "$@" ;;
  setup-cost) cmd_setup_cost "$@" ;;
  host) cmd_host "$@" ;;
  ci-shards) cmd_ci_shards "$@" ;;
  ci-files) cmd_ci_files "$@" ;;
  ci-weights) cmd_ci_weights "$@" ;;
  -h|--help) usage ;;
  *) usage "unknown subcommand: $sub" ;;
esac
