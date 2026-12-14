#!/usr/bin/env bats
# tests/suite-timing.bats — #1266: scripts/ci/suite-timing.sh, the observation-only
# timing tool (per-file profile, ranking, data file, setup cost, host facts, and the
# CI readers); #1268: its memory and leftover-process measurement (profile --mem,
# mem-run, memreport, memtable) and scripts/ci/_suite_timing_watch.py. "Stub" tests put a fake bats or gh first on PATH; "real" tests run the
# installed bats, so CI's older bats also exercises the TAP parsing.
# Fixtures: tests/fixtures/suite-timing/ (copied to $BATS_TEST_TMPDIR before use, so
# no test writes under the repo).
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'

setup_file() {
  ST="$PLUGIN_ROOT/scripts/ci/suite-timing.sh"
  FX="$PLUGIN_ROOT/tests/fixtures/suite-timing"
  # Shared nested runs (two profiles, a --mem profile and a --mem auto run) and one
  # setup-cost run, with small probes, side by side, keep this file near its wall
  # (about 21 s on a dev box since #1268's memory tests, from 10 s before;
  # suite-times.txt's 10.1 s row predates them); the tests below read their output.
  export SUITE_TIMING_PROBE_TESTS=3
  cp -R "$FX" "$BATS_FILE_TMPDIR/fx"
  # The two runs share nothing (different fixture files, output dirs and probe
  # names), so they run side by side.
  local f="$BATS_FILE_TMPDIR/fx" rc p1 p2 p3 p4
  # #1268: every leftover a fixture plants has an argv[0] starting with this token, so
  # teardown_file's backstop can end exactly those (it survives the profile's scrub).
  export ST_FX_TOKEN="st$$-$RANDOM"
  (cd "$f" && bash "$ST" profile "$BATS_FILE_TMPDIR/prof" pass.bats skip.bats fail.bats setupfile.bats) \
    >"$BATS_FILE_TMPDIR/prof.out" 2>"$BATS_FILE_TMPDIR/prof.err" &
  p1=$!
  (cd "$f" && bash "$ST" setup-cost toplevel.bats empty.bats failsetup.bats) \
    >"$BATS_FILE_TMPDIR/sc.out" 2>"$BATS_FILE_TMPDIR/sc.err" &
  p2=$!
  # #1268: one shared --mem profile (pss, so every host takes the same instrument);
  # every knob it depends on is set here, never inherited from a whole-run caller.
  (cd "$f" && unset SUITE_TIMING_CGROUP_DIR && SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=1 \
    bash "$ST" profile --mem pss "$BATS_FILE_TMPDIR/mprof" pass.bats holder.bats leak-reparent.bats leak-envi.bats) \
    >"$BATS_FILE_TMPDIR/mprof.out" 2>"$BATS_FILE_TMPDIR/mprof.err" &
  p3=$!
  # #1268: the host's own instrument (auto: cgroup on a box with a delegated memory
  # cgroup, else pss) on the 64 MiB holder; never stubbed, never skipped.
  (cd "$f" && unset SUITE_TIMING_CGROUP_DIR && SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=1 \
    bash "$ST" profile --mem auto "$BATS_FILE_TMPDIR/mauto" holder.bats) \
    >"$BATS_FILE_TMPDIR/mauto.out" 2>"$BATS_FILE_TMPDIR/mauto.err" &
  p4=$!
  rc=0; wait "$p1" || rc=$?
  echo "$rc" >"$BATS_FILE_TMPDIR/prof.rc"
  rc=0; wait "$p2" || rc=$?
  echo "$rc" >"$BATS_FILE_TMPDIR/sc.rc"
  rc=0; wait "$p3" || rc=$?
  echo "$rc" >"$BATS_FILE_TMPDIR/mprof.rc"
  rc=0; wait "$p4" || rc=$?
  echo "$rc" >"$BATS_FILE_TMPDIR/mauto.rc"
}

teardown_file() {
  # Backstop only: the watcher ends every planted leftover at its 1 s cap and each is
  # bounded by its own sleep 8. Anchored on argv[0], so it cannot match itself.
  pkill -KILL -f "^st-leak-$ST_FX_TOKEN-" || true
}

setup() {
  ST="$PLUGIN_ROOT/scripts/ci/suite-timing.sh"
  FX="$PLUGIN_ROOT/tests/fixtures/suite-timing"
  BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$BIN"
}

teardown() {
  [ -z "${SPIN_PID:-}" ] || kill "$SPIN_PID" 2>/dev/null || true
}

# row <base>: the rows.txt line for <base> from the shared profile.
row() { grep "^$1 " "$BATS_FILE_TMPDIR/prof/rows.txt"; }

# memrow <label> [<outdir>]: the mem.txt line for <label> (default: the shared --mem
# profile). Fields: label rc wall_ms mode peak_kb anon_kb cache_kb cache_end_kb
# scratch_kb pump_kb left samples self_kb.
memrow() { grep "^$1 " "${2:-$BATS_FILE_TMPDIR/mprof}/mem.txt"; }

# stub_systemd_run [<rc>]: a fake systemd-run that logs its argv and execs the words
# after "--" (or exits <rc> when one is given).
stub_systemd_run() {
  SDLOG="$BATS_TEST_TMPDIR/systemd-run.argv"
  export SDLOG ST_SD_RC="${1:-}"
  cat >"$BIN/systemd-run" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$SDLOG"
[ -z "$ST_SD_RC" ] || exit "$ST_SD_RC"
while [ $# -gt 0 ] && [ "$1" != -- ]; do shift; done
shift
exec "$@"
EOF
  chmod +x "$BIN/systemd-run"
}

# stub_gh: a fake gh serving $GHD/{run,jobs,log}-<id>[-<attempt>].* and logging its
# argv: an attempt's file when there is one, else the run's.
stub_gh() {
  GHD="$BATS_TEST_TMPDIR/gh"
  mkdir -p "$GHD"
  cp "$FX"/gh/* "$GHD/"
  export GHD
  cat >"$BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GHD/argv.log"
[ -z "${ST_GH_FAIL:-}" ] || { echo "gh: simulated failure" >&2; exit 1; }
# pick <kind> <id> <attempt> <ext>: the attempt's fixture, else the run's.
pick() { if [ -n "$3" ] && [ -f "$GHD/$1-$2-$3.$4" ]; then cat "$GHD/$1-$2-$3.$4"; else cat "$GHD/$1-$2.$4"; fi; }
case "$1" in
  api)
    p="${2#repos/*/*/actions/runs/}"; id="${p%%/*}"; att=""
    case "$p" in */attempts/*) att="${p#*/attempts/}"; att="${att%%/*}" ;; esac
    case "$2" in
      */jobs\?*) pick jobs "$id" "$att" json ;;
      */actions/runs/*) pick run "$id" "$att" json ;;
      *) exit 1 ;;
    esac ;;
  run)
    att=""; prev=""
    for a in "$@"; do [ "$prev" = --attempt ] && att="$a"; prev="$a"; done
    pick log "$3" "$att" txt ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$BIN/gh"
}

# runobj <file> <head> <event> [<attempt>]: a run object at $GHD/<file>.json, started
# before every fixture step.
runobj() {
  printf '{"run_attempt":%s,"run_started_at":"2026-12-01T03:59:50Z","head_sha":"%s","event":"%s"}\n' \
    "${4:-1}" "$2" "$3" >"$GHD/$1.json"
}

# mktree: a git repo with tests/{a,b,c,d,e}.bats holding 2,1,3,1,2 tests.
mktree() {
  TREE="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$TREE/tests"
  local n f i
  for f in a:2 b:1 c:3 d:1 e:2; do
    n="${f#*:}"; f="${f%%:*}"
    for ((i = 1; i <= n; i++)); do printf '@test "%s %d" { true; }\n' "$f" "$i"; done >"$TREE/tests/$f.bats"
  done
  git -C "$TREE" init -q
  git -C "$TREE" add -A
  git -C "$TREE" -c user.name=t -c user.email=t@t commit -qm tree
}

@test "profile: one row per file in argv order, with bats's counts" {
  [ "$(cat "$BATS_FILE_TMPDIR/prof.rc")" -eq 1 ]
  run cut -d' ' -f1 "$BATS_FILE_TMPDIR/prof/rows.txt"
  [ "$output" = "$(printf '%s\n' pass.bats skip.bats fail.bats setupfile.bats)" ]
  run awk 'NF != 8' "$BATS_FILE_TMPDIR/prof/rows.txt"
  [ -z "$output" ]
  read -r _ rc _ plan ok notok skip _ < <(row pass.bats)
  [ "$rc/$plan/$ok/$notok/$skip" = "0/2/2/0/0" ]
  read -r _ rc _ plan ok notok skip _ < <(row skip.bats)
  [ "$rc/$plan/$ok/$notok/$skip" = "0/3/3/0/2" ]
  read -r _ rc _ plan ok notok skip _ < <(row fail.bats)
  [ "$rc" -ne 0 ]
  [ "$notok" -eq 1 ]
  run grep -o '^done: [a-z]*\.bats rc=[0-9]*' "$BATS_FILE_TMPDIR/prof.out"
  [ "${lines[0]}" = "done: pass.bats rc=0" ]
  [ "${lines[1]}" = "done: skip.bats rc=0" ]
  [[ "${lines[2]}" == "done: fail.bats rc="[1-9]* ]]
  [ "${lines[3]}" = "done: setupfile.bats rc=0" ]
}

@test "profile: a file's wall includes setup_file" {
  read -r _ _ wall _ _ _ _ tests < <(row setupfile.bats)
  [ $((wall - tests)) -ge 250 ]
}

@test "profile: records meta and an empty-file floor" {
  run grep -c '^host-before suite-timing: host nproc=' "$BATS_FILE_TMPDIR/prof/meta.txt"
  [ "$output" = 1 ]
  grep -q '^host-after suite-timing: host nproc=' "$BATS_FILE_TMPDIR/prof/meta.txt"
  grep -q '^bats: Bats ' "$BATS_FILE_TMPDIR/prof/meta.txt"
  run cat "$BATS_FILE_TMPDIR/prof/floor.txt"
  [[ "$output" =~ ^3\ [0-9]+\ [0-9]+$ ]]
}

@test "profile: a file short of its plan, or a failed floor control, is reported" {
  cat >"$BIN/bats" <<'EOF'
#!/usr/bin/env bash
case "$*" in *--version*) echo "Bats 0.0.0"; exit 0 ;; esac
printf '1..3\nok 1 a in 1ms\nok 2 b in 1ms\n'
EOF
  chmod +x "$BIN/bats"
  printf '@test "x" { true; }\n' >"$BATS_TEST_TMPDIR/short.bats"
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" profile "$BATS_TEST_TMPDIR/o" "$BATS_TEST_TMPDIR/short.bats"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *short.bats*"plan 3 ran 2"* ]]
  cat >"$BIN/bats" <<'EOF'
#!/usr/bin/env bash
case "$*" in *--version*) echo "Bats 0.0.0"; exit 0 ;; *floor-control*) exit 1 ;; esac
printf '1..1\nok 1 a in 1ms\n'
EOF
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" profile "$BATS_TEST_TMPDIR/o2" "$BATS_TEST_TMPDIR/short.bats"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"floor control failed"* ]]
  [ -s "$BATS_TEST_TMPDIR/o2/rows.txt" ]
  [ ! -e "$BATS_TEST_TMPDIR/o2/floor.txt" ]
}

@test "profile: the child sees no DEVAGENT_ or BATS_ name and a UTF-8 locale" {
  cat >"$BIN/bats" <<'EOF'
#!/usr/bin/env bash
case "$*" in *--version*) echo "Bats 0.0.0"; exit 0 ;; esac
env >"$ENVDUMP"
printf '1..1\nok 1 a in 1ms\n'
EOF
  chmod +x "$BIN/bats"
  printf '@test "x" { true; }\n' >"$BATS_TEST_TMPDIR/e.bats"
  ENVDUMP="$BATS_TEST_TMPDIR/env.txt" DEVAGENT_X=1 BATS_Y=1 LC_ALL=C LANG=C PATH="$BIN:$PATH" \
    run bash "$ST" profile "$BATS_TEST_TMPDIR/o" "$BATS_TEST_TMPDIR/e.bats"
  [ "$status" -eq 0 ]
  grep -q '^ENVDUMP=' "$BATS_TEST_TMPDIR/env.txt"   # positive control: the dump is the child's env
  run grep -E '^(DEVAGENT_X|BATS_Y)=' "$BATS_TEST_TMPDIR/env.txt"
  [ "$status" -eq 1 ]
  grep -qx 'LC_ALL=C.UTF-8' "$BATS_TEST_TMPDIR/env.txt"
  grep -qx 'LANG=C.UTF-8' "$BATS_TEST_TMPDIR/env.txt"
}

@test "profile: refuses a used outdir and bad arguments" {
  local f="$BATS_FILE_TMPDIR/fx/pass.bats"
  mkdir -p "$BATS_TEST_TMPDIR/used" "$BATS_TEST_TMPDIR/two"
  touch "$BATS_TEST_TMPDIR/used/x"
  run bash "$ST" profile "$BATS_TEST_TMPDIR/used" "$f"
  [ "$status" -eq 3 ]
  run bash "$ST" profile "$BATS_TEST_TMPDIR/o1"
  [ "$status" -eq 2 ]
  run bash "$ST" profile --jobs 2 "$BATS_TEST_TMPDIR/o2" "$f"
  [ "$status" -eq 2 ]
  run bash "$ST" profile "$BATS_TEST_TMPDIR/o3" "$BATS_TEST_TMPDIR/missing.bats"
  [ "$status" -eq 2 ]
  cp "$f" "$BATS_TEST_TMPDIR/two/pass.bats"
  run bash "$ST" profile "$BATS_TEST_TMPDIR/o4" "$f" "$BATS_TEST_TMPDIR/two/pass.bats"
  [ "$status" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/o4" ]
  run bash "$ST" profile --mem bogus "$BATS_TEST_TMPDIR/o5" "$f"
  [ "$status" -eq 2 ]
  run bash "$ST" profile --mem
  [ "$status" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/o5" ]
}

@test "report: ranks by wall and lists the slowest tests" {
  local o="$BATS_TEST_TMPDIR/r" i
  mkdir -p "$o"
  printf '%s\n' 'b.bats 0 4000 2 2 0 1 1179' 'z.bats 0 12000 31 31 0 0 3100' \
    'a.bats 0 4000 1 1 0 0 900' 'c.bats 1 1000 3 2 1 0 300' >"$o/rows.txt"
  printf '%s\n' '1..2' 'ok 1 b first in 1000ms' 'ok 2 b in 179ms # skip why' >"$o/b.bats.tap"
  printf '%s\n' '1..1' 'ok 1 pipe | name in 900ms' >"$o/a.bats.tap"
  printf '%s\n' '1..3' 'ok 1 c1 in 100ms' 'ok 2 c2 in 100ms' 'not ok 3 c # skip in name in 100ms' >"$o/c.bats.tap"
  { echo '1..31'; for i in $(seq 1 31); do echo "ok $i z$i in 100ms"; done; } >"$o/z.bats.tap"
  run bash "$ST" report "$o"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "suite-timing report: files=4 plan=37 ok=36 notok=1 skip=1 wall=21.0s tests=5.5s" ]
  run bash -c "bash '$ST' report '$o' | grep '^| [a-z]*\.bats |'"
  [ "${lines[0]}" = "| z.bats | 12.0 | 3.1 | 8.9 | 31 | 0 |" ]
  [ "${lines[1]}" = "| a.bats | 4.0 | 0.9 | 3.1 | 1 | 0 |" ]
  [ "${lines[2]}" = "| b.bats | 4.0 | 1.2 | 2.8 | 2 | 1 |" ]
  [ "${lines[3]}" = "| c.bats | 1.0 | 0.3 | 0.7 | 3 | 0 |" ]
  run bash -c "bash '$ST' report '$o' | grep -E '^\| [0-9]+ \|'"
  [ "${#lines[@]}" -eq 30 ]
  [ "${lines[0]}" = "| 1000 | b.bats | b first |" ]
  [ "${lines[1]}" = '| 900 | a.bats | pipe \| name |' ]
  [ "${lines[2]}" = "| 179 | b.bats | b |" ]
  [ "${lines[3]}" = "| 100 | c.bats | c1 |" ]
  [ "${lines[5]}" = "| 100 | c.bats | c # skip in name |" ]
  [ "${lines[6]}" = "| 100 | z.bats | z1 |" ]
}

@test "report: no rows is a usage error" {
  mkdir -p "$BATS_TEST_TMPDIR/none"
  run bash "$ST" report "$BATS_TEST_TMPDIR/none"
  [ "$status" -eq 2 ]
  touch "$BATS_TEST_TMPDIR/none/rows.txt"
  run bash "$ST" report "$BATS_TEST_TMPDIR/none"
  [ "$status" -eq 2 ]
}

@test "report: prints the measured floor" {
  run bash "$ST" report "$BATS_FILE_TMPDIR/prof"
  [ "$status" -eq 0 ]
  [[ "$output" == *"floor: an empty file of 3 empty tests: wall="*"s, tests="*"s"* ]]
}

@test "mem profile: a reparented leftover is found, named by command only, timed and ended" {
  local m="$BATS_FILE_TMPDIR/mprof"
  grep -q 'st-leak-' "$FX/leak-reparent.bats"   # positive control: the fixture does plant st-leak- names
  run grep '^leak-reparent\.bats ' "$m/leftovers.txt"
  [ "${#lines[@]}" -eq 2 ]
  run grep -E '^leak-reparent\.bats sleep [0-9]+ exited$' "$m/leftovers.txt"
  [ "${#lines[@]}" -eq 1 ]
  local ms="${lines[0]#leak-reparent.bats sleep }"
  [ "${ms% exited}" -lt 1000 ]
  run grep -cx 'leak-reparent\.bats sleep >=1000 killed' "$m/leftovers.txt"
  [ "$output" = 1 ]
  local -a rw
  read -r -a rw < <(memrow leak-reparent.bats)
  [ "${rw[10]}" -eq 2 ]
  run grep -l 'st-leak' "$m/leftovers.txt" "$m/mem.txt"
  [ "$status" -eq 1 ]
}

@test "mem profile: a cleared-environment setsid leftover is found" {
  run grep -cx 'leak-envi\.bats sleep >=1000 killed' "$BATS_FILE_TMPDIR/mprof/leftovers.txt"
  [ "$output" = 1 ]
  local -a rw
  read -r -a rw < <(memrow leak-envi.bats)
  [ "${rw[10]}" -eq 1 ]
}

@test "mem profile: no planted leftover outlives the profile" {
  run grep -c . "$BATS_FILE_TMPDIR/mprof/leftovers.txt"
  [ "$output" -ge 3 ]   # positive control: the profile did see the planted leftovers
  run pgrep -f "^st-leak-$ST_FX_TOKEN-"
  [ "$status" -eq 1 ]
}

@test "mem profile: a file holding 64 MiB peaks within tolerance" {
  local -a h pr
  read -r -a h < <(memrow holder.bats)
  read -r -a pr < <(memrow pass.bats)
  [ "${h[3]}" = pss ]
  [ "${h[4]}" -ge 65536 ]
  [ "${h[4]}" -lt 131072 ]
  [ "${h[5]}" -ge 65536 ]
  local d=$((h[4] - pr[4]))
  [ "$d" -ge 61440 ]
  [ "$d" -le 98304 ]
  [ "${h[8]}" -ge 8192 ]
  [ "${pr[8]}" = - ] || [ "${pr[8]}" -lt 8192 ]   # "-": never sampled (scratch is read at >= 1 s)
}

@test "mem profile: a clean file leaves nothing and every line names its instrument" {
  local m="$BATS_FILE_TMPDIR/mprof"
  local -a rw
  read -r -a rw < <(memrow pass.bats)
  [ "${rw[10]}" -eq 0 ]
  run awk 'NF != 13 || $4 != "pss" || $12 < 1 || $13 <= 0' "$m/mem.txt"
  [ -z "$output" ]
  run grep -c . "$m/mem.txt"
  [ "$output" -eq 4 ]
  grep -qx 'mem: mode=pss interval_ms=50 leftover_secs=1' "$m/meta.txt"
  run awk 'NF == 13' "$m/floor-mem.txt"
  [ "${#lines[@]}" -eq 1 ]
}

@test "mem profile: rows.txt keeps its grammar, and a profile without --mem writes no mem files" {
  local m="$BATS_FILE_TMPDIR/mprof" p="$BATS_FILE_TMPDIR/prof"
  run awk 'NF != 8' "$m/rows.txt"
  [ -z "$output" ]
  run cut -d' ' -f1 "$m/rows.txt"
  [ "$output" = "$(printf '%s\n' pass.bats holder.bats leak-reparent.bats leak-envi.bats)" ]
  [ -s "$m/mem.txt" ]   # positive control: a --mem profile does write them
  [ ! -e "$p/mem.txt" ]
  [ ! -e "$p/leftovers.txt" ]
  [ ! -e "$p/floor-mem.txt" ]
  run grep -c '^mem:' "$p/meta.txt"
  [ "$output" = 0 ]
}

@test "mem profile --mem auto: the host's instrument sees the 64 MiB holder" {
  [ "$(cat "$BATS_FILE_TMPDIR/mauto.rc")" -eq 0 ]
  local -a h
  read -r -a h < <(memrow holder.bats "$BATS_FILE_TMPDIR/mauto")
  [ "${h[4]}" -ge 65536 ]
  case "${h[3]}" in
    pss) [ "${h[4]}" -lt 131072 ] ;;
    cgroup) [ "${h[4]}" -lt 163840 ] ;;   # memory.peak also holds the watcher and page cache
    *) false ;;
  esac
}

@test "mem profile --mem auto: takes cgroup exactly when the host's unstubbed probe succeeds" {
  local -a h
  read -r -a h < <(memrow holder.bats "$BATS_FILE_TMPDIR/mauto")
  if timeout 10 systemd-run --user --scope --quiet --collect -p MemoryAccounting=yes -- \
      python3 -I -B "$PLUGIN_ROOT/scripts/ci/_suite_timing_watch.py" --probe </dev/null >/dev/null 2>&1; then
    [ "${h[3]}" = cgroup ]
  else
    [ "${h[3]}" = pss ]
    grep -q '^mem: fallback pss (cgroup probe failed' "$BATS_FILE_TMPDIR/mauto/meta.txt"
  fi
}

@test "mem profile --mem cgroup: reads memory.peak and memory.stat from the cgroup" {
  stub_systemd_run
  cp -R "$FX/cgroup" "$BATS_TEST_TMPDIR/cg"
  local o="$BATS_TEST_TMPDIR/o"
  SUITE_TIMING_CGROUP_DIR="$BATS_TEST_TMPDIR/cg" SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=1 \
    PATH="$BIN:$PATH" run bash "$ST" profile --mem cgroup "$o" "$BATS_FILE_TMPDIR/fx/pass.bats"
  [ "$status" -eq 0 ]
  local -a rw
  read -r -a rw < <(memrow pass.bats "$o")
  [ "${rw[*]:3:5}" = "cgroup 102400 71680 20480 20480" ]
  grep -q -- '--user --scope' "$SDLOG"   # positive control: the run went through systemd-run
  # mem-run publishes the scope's cgroup as its stop handle while the command runs.
  SUITE_TIMING_CGROUP_DIR="$BATS_TEST_TMPDIR/cg" SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=1 \
    PATH="$BIN:$PATH" run bash "$ST" mem-run --mem cgroup "$o/m" lbl -- cat "$o/m/running.cgroup"
  [ "$status" -eq 0 ]
  [ "$output" = "$BATS_TEST_TMPDIR/cg" ]
  [ ! -e "$o/m/running.cgroup" ]
}

@test "mem profile: --mem auto falls back to pss and says why; --mem cgroup refuses" {
  stub_systemd_run 1
  local f="$BATS_FILE_TMPDIR/fx/pass.bats"
  SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=1 PATH="$BIN:$PATH" \
    run bash -c "unset SUITE_TIMING_CGROUP_DIR; bash '$ST' profile --mem auto '$BATS_TEST_TMPDIR/a' '$f'"
  [ "$status" -eq 0 ]
  grep -q '^mem: fallback pss (cgroup probe failed' "$BATS_TEST_TMPDIR/a/meta.txt"
  run awk '$4 != "pss"' "$BATS_TEST_TMPDIR/a/mem.txt"
  [ -z "$output" ]
  [ -s "$BATS_TEST_TMPDIR/a/mem.txt" ]
  PATH="$BIN:$PATH" run --separate-stderr \
    bash -c "unset SUITE_TIMING_CGROUP_DIR; bash '$ST' profile --mem cgroup '$BATS_TEST_TMPDIR/c' '$f'"
  [ "$status" -eq 4 ]
  [[ "$stderr" == *"no delegated memory cgroup"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/c/rows.txt" ]
}

@test "mem profile: a file without a mem line is named and fails the profile" {
  # A python3 that runs the command but never writes a record (a crashed watcher).
  cat >"$BIN/python3" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ] && [ "$1" != -- ]; do shift; done
shift
exec "$@"
EOF
  chmod +x "$BIN/python3"
  SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=1 PATH="$BIN:$PATH" run --separate-stderr \
    bash "$ST" profile --mem pss "$BATS_TEST_TMPDIR/o" "$BATS_FILE_TMPDIR/fx/pass.bats"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"pass.bats: no mem line"* ]]
  [ -s "$BATS_TEST_TMPDIR/o/rows.txt" ]   # positive control: the file itself ran
}

@test "mem-run: passes the environment and output through, records rc, wall and leftovers" {
  local o="$BATS_TEST_TMPDIR/o"
  # shellcheck disable=SC2016  # the bash -c program expands its own variables
  DEVAGENT_X=1 SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=1 run bash "$ST" mem-run --mem pss "$o" lbl -- \
    bash -c 'echo "x=$DEVAGENT_X s=${SUITE_TIMING_SAMPLE_MS:-unset}"; (exec -a "st-leak-$ST_FX_TOKEN-m" sleep 8 </dev/null >/dev/null 2>&1 3>&- &); exit 3'
  [ "$status" -eq 3 ]
  [ "$output" = "x=1 s=unset" ]
  local -a rw
  read -r -a rw < <(memrow lbl "$o")
  [ "${rw[1]}" -eq 3 ]
  [ "${rw[2]}" -ge 0 ]
  [ "${rw[3]}" = pss ]
  [ "$(cat "$o/leftovers.txt")" = "lbl sleep >=1000 killed" ]
}

@test "mem-run: --series samples on the interval; a duplicate label and bad grammar are refused" {
  local o="$BATS_TEST_TMPDIR/o" s="$BATS_TEST_TMPDIR/s.txt"
  SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=1 run bash "$ST" mem-run --mem pss --series "$s" "$o" lbl -- sleep 0.5
  [ "$status" -eq 0 ]
  [[ "$(head -n 1 "$s")" == "# series lbl mode=pss interval_ms=50"* ]]
  run awk 'NR > 1 && NF == 7' "$s"
  [ "${#lines[@]}" -ge 3 ]
  run awk 'NR > 1 { if (NR > 2 && $1 <= last) bad = 1; last = $1 } END { exit bad }' "$s"
  [ "$status" -eq 0 ]
  SUITE_TIMING_SAMPLE_MS=50 run bash "$ST" mem-run --mem pss "$o" lbl -- true
  [ "$status" -eq 3 ]
  run bash "$ST" mem-run --mem bogus "$o" l2 -- true
  [ "$status" -eq 2 ]
  run bash "$ST" mem-run --mem pss "$o" l3 true
  [ "$status" -eq 2 ]
  run bash "$ST" mem-run --mem pss "$o" "" -- true
  [ "$status" -eq 2 ]
  run grep -cE '^(l2|l3) ' "$o/mem.txt"
  [ "$output" = 0 ]
}

@test "mem-run: a watcher that writes no mem line turns the command's rc 0 into 1, and says so" {
  # A fake python3 stands in for a failed watcher: it runs the command after "--"
  # and writes nothing.
  cat >"$BIN/python3" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ] && [ "$1" != -- ]; do shift; done
shift
"$@"
EOF
  chmod +x "$BIN/python3"
  local o="$BATS_TEST_TMPDIR/o"
  PATH="$BIN:$PATH" run bash "$ST" mem-run --mem pss "$o" ok -- true
  [ "$status" -eq 1 ]
  [[ "$output" == *"no mem line for ok in $o/mem.txt (the watcher failed)"* ]]
  PATH="$BIN:$PATH" run bash "$ST" mem-run --mem pss "$o" bad -- sh -c 'exit 5'
  [ "$status" -eq 5 ]   # a failing command keeps its own rc
  [[ "$output" == *"no mem line for bad"* ]]
  run bash "$ST" mem-run --mem pss "$o" real -- true   # positive control: the real watcher
  [ "$status" -eq 0 ]
  grep -q '^real 0 ' "$o/mem.txt"
}

@test "mem-run: a long-run pump process is reported in its own field" {
  local o="$BATS_TEST_TMPDIR/o" d="$BATS_TEST_TMPDIR/x"
  mkdir -p "$d"
  printf 'import time\nb = bytearray(b"\\x01") * (16 << 20)\ntime.sleep(0.5)\n' >"$d/_longrun_pump.py"
  SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=1 run bash "$ST" mem-run --mem pss "$o" pump -- python3 "$d/_longrun_pump.py"
  [ "$status" -eq 0 ]
  SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=1 run bash "$ST" mem-run --mem pss "$o" plain -- sleep 0.3
  [ "$status" -eq 0 ]
  local -a rw
  read -r -a rw < <(memrow pump "$o")
  [ "${rw[9]}" -ge 16384 ]
  read -r -a rw < <(memrow plain "$o")
  [ "${rw[9]}" = - ]
}

@test "watcher: a command that exits before its pid is recorded is still reaped" {
  # The parent is held 0.3 s right after fork, so the child's SIGCHLD is pending before
  # the watcher knows the command's pid. A watcher that drops that status never ends.
  cat >"$BATS_TEST_TMPDIR/slowfork.py" <<'EOF'
import os, sys, time
sys.path.insert(0, sys.argv[1])
import _suite_timing_watch as w
real_fork = os.fork
def slow_fork():
    pid = real_fork()
    if pid:
        time.sleep(0.3)
    return pid
os.fork = slow_fork
sys.exit(w.main(sys.argv[2:]))
EOF
  local r="$BATS_TEST_TMPDIR/rec.txt"
  run timeout -k 2 10 python3 -I -B "$BATS_TEST_TMPDIR/slowfork.py" "$PLUGIN_ROOT/scripts/ci" \
    --record "$r" --label fast --mode pss --interval-ms 50 --leftover-secs 0 -- bash -c 'exit 5'
  [ "$status" -eq 5 ]
  [ "$(cut -d' ' -f1-2 "$r")" = "fast 5" ]
}

@test "watcher: a slow scratch walk stalls neither sampling nor the leftover deadline" {
  # A mem-run inside a suite inherits the whole run's BATS_RUN_TMPDIR, which can take
  # seconds to walk. The walk here takes 4 s: the 0.6 s command must still be sampled
  # on the interval, and its 3 s leftover found alive and killed at the 1 s cap.
  cat >"$BATS_TEST_TMPDIR/slowwalk.py" <<'PY'
import sys, time
sys.path.insert(0, sys.argv[1])
import _suite_timing_watch as w
def slow_walk(path):
    time.sleep(4)
    return 0
w.tree_bytes = slow_walk
sys.exit(w.main(sys.argv[2:]))
PY
  local r="$BATS_TEST_TMPDIR/rec.txt" s="$BATS_TEST_TMPDIR/s.txt" l="$BATS_TEST_TMPDIR/left.txt"
  # shellcheck disable=SC2016  # the bash -c program expands its own variables
  run timeout -k 2 30 env BATS_RUN_TMPDIR="$BATS_TEST_TMPDIR" python3 -I -B "$BATS_TEST_TMPDIR/slowwalk.py" \
    "$PLUGIN_ROOT/scripts/ci" --record "$r" --label slow --mode pss --interval-ms 50 --leftover-secs 1 \
    --leftovers "$l" --series "$s" -- \
    bash -c '(exec -a "st-leak-$ST_FX_TOKEN-w" sleep 3 </dev/null >/dev/null 2>&1 &); sleep 0.6'
  [ "$status" -eq 0 ]
  run awk 'NR > 1 && $1 < 600' "$s"
  [ "${#lines[@]}" -ge 4 ]
  [ "$(cat "$l")" = "slow sleep >=1000 killed" ]
}

# #1302: the forced-empty seam. fe_fixture writes a command script that records its
# own pid (it survives exec), holds <mib> MiB and sleeps; forced_empty_watch runs the
# real watcher with the first read of each /proc/<pid>/<cmdline|environ> forced to b""
# and logs every such read as forced, read or empty.
fe_python() { py="$(readlink -f "$(command -v python3)")"; }

# fe_fixture <script-name> <hold-mib> <sleep-secs>
fe_fixture() {
  D="$BATS_TEST_TMPDIR/fx"
  mkdir -p "$D"
  cat >"$D/$1" <<'PY'
import os, sys, time
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "pid"), "w") as f:
    f.write("%d\n" % os.getpid())
b = bytearray(b"\x01") * (MIB << 20)
time.sleep(SECS)
PY
  sed -i -e "s/MIB/$2/" -e "s/SECS/$3/" "$D/$1"
}

# forced_empty_watch <cmdline|environ> <label> <scratch-dir> <cmd...>: sets R, L, pid.
forced_empty_watch() {
  R="$BATS_TEST_TMPDIR/rec.txt" L="$BATS_TEST_TMPDIR/reads.log"
  mkdir -p "$3"
  fe_python
  cat >"$BATS_TEST_TMPDIR/emptyfirst.py" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import _suite_timing_watch as w
real_read = w.read_bytes
suffix = sys.argv[2]
forced = set()
log = open(sys.argv[3], "a")
def first_read_empty(path):
    if not (path.startswith("/proc/") and path.endswith(suffix)):
        return real_read(path)
    if path not in forced:
        forced.add(path)
        data, what = b"", "forced"
    else:
        data = real_read(path)
        what = "read" if data else "empty"
    log.write("%s %s\n" % (path, what))
    log.flush()
    return data
w.read_bytes = first_read_empty
sys.exit(w.main(sys.argv[4:]))
PY
  run timeout -k 2 20 env BATS_RUN_TMPDIR="$3" "$py" -I -B "$BATS_TEST_TMPDIR/emptyfirst.py" \
    "$PLUGIN_ROOT/scripts/ci" "/$1" "$L" --record "$R" --label "$2" --mode pss --interval-ms 50 \
    --leftover-secs 1 -- "${@:4}"
  pid="$(cat "$D/pid")"
}

@test "watcher: a pump whose first cmdline read is empty is still counted" {
  fe_fixture _longrun_pump.py 16 0.5
  forced_empty_watch cmdline direct "$BATS_TEST_TMPDIR/none" python3 "$D/_longrun_pump.py"
  [ "$status" -eq 0 ]
  [ "$(grep -cx "/proc/$pid/cmdline forced" "$L")" = 1 ]   # the seam hit the pump itself
  local -a rw
  read -r -a rw <"$R"
  [ "${rw[0]}" = direct ]
  [ "${rw[9]}" != - ]
  [ "${rw[9]}" -ge 16384 ]
  [ "$(grep -cx "/proc/$pid/cmdline read" "$L")" = 1 ]   # a decided verdict is cached
}

@test "watcher: a pump started by bash exec is still counted when its first cmdline read is empty" {
  fe_fixture _longrun_pump.py 16 0.5
  # shellcheck disable=SC2016  # $0 is the bash -c program's own
  forced_empty_watch cmdline bash "$BATS_TEST_TMPDIR/none" bash -c 'exec python3 "$0"' "$D/_longrun_pump.py"
  [ "$status" -eq 0 ]
  [ "$(grep -cx "/proc/$pid/cmdline forced" "$L")" = 1 ]
  local -a rw
  read -r -a rw <"$R"
  [ "${rw[0]}" = bash ]
  [ "${rw[9]}" != - ]
  [ "${rw[9]}" -ge 16384 ]
  [ "$(grep -cx "/proc/$pid/cmdline read" "$L")" = 1 ]
}

@test "watcher: a python that is not the pump stays uncounted when its first cmdline read is empty" {
  # The name ends in _longrun_pump.py but not in /_longrun_pump.py.
  fe_fixture not_longrun_pump.py 16 0.5
  forced_empty_watch cmdline direct "$BATS_TEST_TMPDIR/none" python3 "$D/not_longrun_pump.py"
  [ "$status" -eq 0 ]
  [ "$(grep -cx "/proc/$pid/cmdline forced" "$L")" = 1 ]
  local -a rw
  read -r -a rw <"$R"
  [ "${rw[4]}" -ge 16384 ]   # positive control: sampled while it held 16 MiB
  [ "${rw[9]}" = - ]
  [ "$(grep -cx "/proc/$pid/cmdline read" "$L")" = 1 ]   # "not the pump" is cached once decided
}

@test "watcher: a process whose first environ read is empty still has its scratch dir counted" {
  # env_seen is keyed on (pid, starttime, comm): the watcher and its command run under
  # one resolved interpreter, so the child has the same comm before and after its exec
  # (a shim python3, pyenv style, would change it per phase). System python assumed.
  mkdir -p "$BATS_TEST_TMPDIR/sd"
  head -c 1048576 /dev/zero >"$BATS_TEST_TMPDIR/sd/f"
  fe_fixture hold.py 0 0.6
  fe_python
  forced_empty_watch environ env "$BATS_TEST_TMPDIR/sd" "$py" "$D/hold.py"
  [ "$status" -eq 0 ]
  [ "$(grep -cx "/proc/$pid/environ forced" "$L")" = 1 ]   # the seam hit the command itself
  local -a rw
  read -r -a rw <"$R"
  [ "${rw[0]}" = env ]
  [ "${rw[8]}" != - ]
  [ "${rw[8]}" -ge 1024 ]
  [ "$(grep -cx "/proc/$pid/environ read" "$L")" = 1 ]   # a decided read stays cached
}

@test "mem knobs: SUITE_TIMING_SAMPLE_MS must be an integer 10..10000" {
  local v
  for v in 9 10001 abc 05x; do
    SUITE_TIMING_SAMPLE_MS="$v" run bash "$ST" mem-run --mem pss "$BATS_TEST_TMPDIR/o" "l$RANDOM" -- true
    [ "$status" -eq 2 ]
  done
  SUITE_TIMING_SAMPLE_MS=7 run bash "$ST" profile --mem pss "$BATS_TEST_TMPDIR/p" "$BATS_FILE_TMPDIR/fx/pass.bats"
  [ "$status" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/o/mem.txt" ]
  SUITE_TIMING_SAMPLE_MS=10 SUITE_TIMING_LEFTOVER_SECS=0 run bash "$ST" mem-run --mem pss "$BATS_TEST_TMPDIR/o" ok -- true
  [ "$status" -eq 0 ]   # positive control: the bound itself is accepted
}

@test "mem knobs: SUITE_TIMING_LEFTOVER_SECS must be an integer 0..60" {
  local v
  for v in -1 61 1.5 x; do
    SUITE_TIMING_LEFTOVER_SECS="$v" run bash "$ST" mem-run --mem pss "$BATS_TEST_TMPDIR/o" "l$RANDOM" -- true
    [ "$status" -eq 2 ]
  done
  [ ! -e "$BATS_TEST_TMPDIR/o/mem.txt" ]
  SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=60 run bash "$ST" mem-run --mem pss "$BATS_TEST_TMPDIR/o" ok -- true
  [ "$status" -eq 0 ]
}

@test "mem options: --mem=<v> and --mem <v> are one option; an empty value is refused" {
  SUITE_TIMING_SAMPLE_MS=50 SUITE_TIMING_LEFTOVER_SECS=0 run bash "$ST" mem-run --mem=pss "$BATS_TEST_TMPDIR/o" a -- true
  [ "$status" -eq 0 ]
  [ "$(cut -d' ' -f4 "$BATS_TEST_TMPDIR/o/mem.txt")" = pss ]
  run bash "$ST" mem-run --mem= "$BATS_TEST_TMPDIR/o" b -- true
  [ "$status" -eq 2 ]
  run bash "$ST" mem-run --mem "" "$BATS_TEST_TMPDIR/o" c -- true
  [ "$status" -eq 2 ]
  run bash "$ST" profile --mem= "$BATS_TEST_TMPDIR/p" "$BATS_FILE_TMPDIR/fx/pass.bats"
  [ "$status" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/p" ]
}

@test "mem options: an empty --series is refused" {
  run bash "$ST" mem-run --mem pss --series "" "$BATS_TEST_TMPDIR/o" a -- true
  [ "$status" -eq 2 ]
  run bash "$ST" mem-run --mem pss --series= "$BATS_TEST_TMPDIR/o" a -- true
  [ "$status" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/o/mem.txt" ]
}

@test "mem options: an option after <outdir> is refused" {
  run bash "$ST" profile "$BATS_TEST_TMPDIR/p" --mem pss "$BATS_FILE_TMPDIR/fx/pass.bats"
  [ "$status" -eq 2 ]
  run bash "$ST" mem-run "$BATS_TEST_TMPDIR/o" --mem pss a -- true
  [ "$status" -eq 2 ]
  run bash "$ST" mem-run "$BATS_TEST_TMPDIR/o" a --mem pss -- true
  [ "$status" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/p" ]
  [ ! -e "$BATS_TEST_TMPDIR/o/mem.txt" ]
}

@test "memreport: ranks by peak and lists every leftover" {
  local o="$BATS_TEST_TMPDIR/m"
  mkdir -p "$o"
  printf '%s\n' 'a.bats 0 4000 cgroup 102400 71680 20480 1024 2048 - 1 20 12000' \
    'b.bats 1 2000 cgroup 204800 150000 - - - - 0 10 12000' \
    'c.bats 0 1000 cgroup 51200 40960 10240 0 - 16384 0 5 12000' >"$o/mem.txt"
  printf '%s\n' 'a.bats sleep >=30000 killed' 'a.bats bash 260 exited' >"$o/leftovers.txt"
  run bash "$ST" memreport "$o"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "suite-memory report: lines=3 mode=cgroup peak_max=200.0MB leftovers=2 in 1 labels" ]
  run bash -c "bash '$ST' memreport '$o' | grep -E '^\| [a-c]\.bats \| cgroup'"
  [ "${lines[0]}" = "| b.bats | cgroup | 200.0 | 146.5 | - | - | - | - | 0 | 2.0 |" ]
  [ "${lines[1]}" = "| a.bats | cgroup | 100.0 | 70.0 | 20.0 | 1.0 | 2.0 | - | 1 | 4.0 |" ]
  [ "${lines[2]}" = "| c.bats | cgroup | 50.0 | 40.0 | 10.0 | 0.0 | - | 16.0 | 0 | 1.0 |" ]
  run bash -c "bash '$ST' memreport '$o' | grep -E '^\| a\.bats \| (sleep|bash) '"
  [ "${lines[0]}" = "| a.bats | sleep | >=30.0 | killed |" ]
  [ "${lines[1]}" = "| a.bats | bash | 0.3 | exited |" ]
  rm "$o/mem.txt"
  run bash "$ST" memreport "$o"
  [ "$status" -eq 2 ]
}

@test "memreport: runs over the real shared profile; report flags a --mem profile's walls" {
  run bash "$ST" memreport "$BATS_FILE_TMPDIR/mprof"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "suite-memory report: lines=4 mode=pss peak_max="*"MB leftovers=3 in 2 labels" ]]
  run bash -c "bash '$ST' memreport '$BATS_FILE_TMPDIR/mprof' | grep -E '^\| [a-z-]+\.bats \| pss'"
  [[ "${lines[0]}" == "| holder.bats | pss |"* ]]
  [ "${#lines[@]}" -eq 4 ]
  run bash "$ST" report "$BATS_FILE_TMPDIR/mprof"
  [ "$status" -eq 0 ]
  [[ "${lines[1]}" == *"walls include the --mem watcher"* ]]
  run bash "$ST" report "$BATS_FILE_TMPDIR/prof"
  [[ "$output" != *"--mem watcher"* ]]   # control: a plain profile's report is unchanged
}

@test "memtable: header carries subject, date, instrument and blind spots; rows sorted; leftovers as comments" {
  local o="$BATS_TEST_TMPDIR/t"
  mkdir -p "$o"
  printf '%s\n' 'date: 2026-12-06T00:00:00Z' 'bats: Bats 1.13.0' \
    'host-before suite-timing: host nproc=8' 'host-before suite-timing: host cpu=Fixture CPU' \
    'host-before suite-timing: host busiest=12.0 bash' 'mem: mode=cgroup interval_ms=200 leftover_secs=30' >"$o/meta.txt"
  grep -q 'busiest=' "$o/meta.txt"   # positive control: meta carries a process row
  printf '%s\n' 'b.bats 0 2000 cgroup 204800 150000 2048 1024 - - 0 10 12000' \
    '_a.bats 0 1000 cgroup 51200 40960 10240 0 4096 - 1 5 12000' >"$o/mem.txt"
  printf '%s\n' 'b.bats 0 2000 1 1 0 0 10' '_a.bats 0 1000 1 1 0 0 10' >"$o/rows.txt"
  printf '%s\n' 'a.bats sleep >=30000 killed' >"$o/leftovers.txt"
  run bash "$ST" memtable "$o" "master abc1234 plus the #1268 tool at def5678"
  [ "$status" -eq 0 ]
  [[ "$output" == *"scripts/ci/suite-memory.txt — #1268"* ]]
  [[ "$output" == *"# Subject: master abc1234 plus the #1268 tool at def5678"* ]]
  [[ "$output" == *"# Source: 2026-12-06T00:00:00Z"* ]]
  [[ "$output" == *"mode=cgroup interval_ms=200"* ]]
  [[ "$output" == *"nproc=8"* ]]
  [[ "$output" == *"memory.peak is a kernel high-water mark"* ]]
  [[ "$output" != *busiest=* ]]
  [[ "$output" == *"# left: a.bats sleep 30.0 killed"* ]]
  run bash -c "bash '$ST' memtable '$o' s | grep -v '^#'"
  [ "${lines[0]}" = "_a.bats cgroup 50.0 40.0 10.0 0.0 4.0 1" ]
  [ "${lines[1]}" = "b.bats cgroup 200.0 146.5 2.0 1.0 - 0" ]
  [ "${#lines[@]}" -eq 2 ]
  echo 'c.bats 0 1000 1 1 0 0 10' >>"$o/rows.txt"
  run --separate-stderr bash "$ST" memtable "$o" s
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"2 mem lines for 3 rows"* ]]
}

@test "table: refuses a --mem profile" {
  local o="$BATS_TEST_TMPDIR/t"
  mkdir -p "$o"
  printf '%s\n' 'a.bats 0 4000 2 2 0 1 1179' >"$o/rows.txt"
  printf '%s\n' 'date: 2026-12-03T00:00:00Z' 'mem: mode=pss interval_ms=200 leftover_secs=30' >"$o/meta.txt"
  run --separate-stderr bash "$ST" table "$o" s
  [ "$status" -eq 2 ]
  [ "$stderr" = "suite-timing: $o is a --mem profile (its walls include the watcher); refresh suite-times.txt from a profile without --mem" ]
  [ -z "$output" ]
}

@test "table: header carries the subject and host, never a process row; rows sorted" {
  local o="$BATS_TEST_TMPDIR/t"
  mkdir -p "$o"
  printf '%s\n' 'a.bats 0 4000 2 2 0 1 1179' '_toml.bats 0 1260 3 3 0 0 300' >"$o/rows.txt"
  printf '%s\n' 'date: 2026-12-03T00:00:00Z' 'bats: Bats 1.13.0' \
    'host-before suite-timing: host nproc=8' 'host-before suite-timing: host cpu=Fixture CPU' \
    'host-before suite-timing: host busiest=12.0 bash' >"$o/meta.txt"
  grep -q 'busiest=' "$o/meta.txt"   # positive control: meta carries a process row
  run bash "$ST" table "$o" "master abc1234 plus the #1266 tool"
  [ "$status" -eq 0 ]
  [[ "$output" == *"# Subject: master abc1234 plus the #1266 tool"* ]]
  [[ "$output" == *"nproc=8"* ]]
  [[ "$output" == *"cpu=Fixture CPU"* ]]
  [[ "$output" != *busiest=* ]]
  run bash -c "bash '$ST' table '$o' s | grep -v '^#'"
  [ "${lines[0]}" = "_toml.bats 1.3 0.3 3 0" ]
  [ "${lines[1]}" = "a.bats 4.0 1.2 2 1" ]
  [ "${#lines[@]}" -eq 2 ]
}

@test "setup-cost: real setup, lifted from below the first @test, is measured; no probe is left" {
  grep -qx '| file | setup ms per test | outside ms per test | tests | estimate s | once ms |' "$BATS_FILE_TMPDIR/sc.out"
  run grep -E '^\| toplevel\.bats \|' "$BATS_FILE_TMPDIR/sc.out"
  [ "$status" -eq 0 ]
  local per out tests est once
  IFS='|' read -r _ _ per out tests est once _ <<<"$output"
  [ "${per// /}" -ge 50 ]          # the lifted setup() sleeps 100 ms; --timing medians resist steady load
  [[ "${out// /}" =~ ^-?[0-9]+$ ]] # wall-based: as noisy as the box, so only its shape is pinned
  [[ "${once// /}" =~ ^-?[0-9]+$ ]]
  [[ "${est// /}" =~ ^-?[0-9]+\.[0-9]$ ]]
  [ "${tests// /}" -eq 2 ]
  grep -qx 'note: toplevel.bats: setup() is defined below the first @test (line 5); lifted into the probe' \
    "$BATS_FILE_TMPDIR/sc.err"
  run find "$BATS_FILE_TMPDIR/fx" -name '.suite-timing-probe.*'
  [ -z "$output" ]
}

@test "setup-cost: no @test, or a failing preamble, is reported and cleaned up" {
  [ "$(cat "$BATS_FILE_TMPDIR/sc.rc")" -eq 1 ]
  grep -q 'empty.bats: no @test' "$BATS_FILE_TMPDIR/sc.err"
  grep -q 'failsetup.bats: probe run failed: not ok 1 suite-timing probe 1' "$BATS_FILE_TMPDIR/sc.err"
  run grep -E '^\| (empty|failsetup)\.bats \|' "$BATS_FILE_TMPDIR/sc.out"
  [ "$status" -eq 1 ]
}

@test "setup-cost: the probe is suffix-less beside the file and removed on exit" {
  cat >"$BIN/bats" <<'EOF'
#!/usr/bin/env bash
case "$*" in *--version*) echo "Bats 0.0.0"; exit 0 ;; *--count*) echo 3; exit 0 ;; esac
for a; do :; done
printf '%s\n' "$a" >>"$PROBELOG"
n=$(grep -c '^@test' "$a")
echo "1..$n"; for ((i = 1; i <= n; i++)); do echo "ok $i t in 1ms"; done
EOF
  chmod +x "$BIN/bats"
  mkdir -p "$BATS_TEST_TMPDIR/d"
  printf 'setup() { :; }\n@test "x" { true; }\n' >"$BATS_TEST_TMPDIR/d/x.bats"
  PROBELOG="$BATS_TEST_TMPDIR/probes" PATH="$BIN:$PATH" run bash "$ST" setup-cost "$BATS_TEST_TMPDIR/d/x.bats"
  [ "$status" -eq 0 ]
  [[ "$output" =~ \|\ x\.bats\ \|\ 0\ \|\ -?[0-9]+\ \|\ 3\ \| ]]
  run cat "$BATS_TEST_TMPDIR/probes"
  [ "${#lines[@]}" -ge 2 ]
  local p
  for p in "${lines[@]}"; do
    [ "$(dirname "$p")" = "$BATS_TEST_TMPDIR/d" ]
    [[ "$(basename "$p")" == .suite-timing-probe.x.* ]]
    [[ "$p" != *.bats ]]
  done
  run find "$BATS_TEST_TMPDIR/d" -name '.suite-timing-probe.*'
  [ -z "$output" ]
}

@test "host: core count, cpu, load, and command names only" {
  timeout 5 bash -c 'while :; do :; done' "st-marker-$$" 3>&- &
  SPIN_PID=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do ps -eo args= | grep -q "st-marker-$$" && break; sleep 0.1; done
  ps -eo args= | grep -q "st-marker-$$"   # positive control: the marker is in the args
  run bash "$ST" host
  [ "$status" -eq 0 ]
  [[ "$output" == *"suite-timing: host nproc=$(nproc)"* ]]
  [[ "$output" =~ suite-timing:\ host\ cpu=[^[:space:]] ]]
  [[ "$output" =~ suite-timing:\ host\ loadavg=[0-9.]+\ [0-9.]+\ [0-9.]+ ]]
  [[ "$output" != *st-marker* ]]
  local n; n="$(grep -c '^suite-timing: host busiest=[0-9.]* [^ ]' <<<"$output")"
  [ "$n" -ge 1 ]
  [ "$n" -le 10 ]
}

@test "ci-shards: the shard count comes from the job names" {
  stub_gh
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-shards -R o/r 301
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "| run | commit | files | shards | shard s | slowest | queue |" ]
  # files 3 + 2 + 1; steps 10/20/30 s; queue max(3, 7, 5) s, from created_at/started_at
  [ "${lines[2]}" = "| 301/1 | 3333333 | 6 | 3 | 10 20 30 | 30 s (shard 3) | 7 s |" ]
  [[ "$output" == *"median of the slowest shard over 1 green runs: 30 s"* ]]
}

@test "ci-shards: a row per green run and the median of the slowest shard" {
  stub_gh
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-shards -R o/r 101 102 103
  [ "$status" -eq 0 ]
  [ "${lines[2]}" = "| 101/1 | 1111111 | 288 | 4 | 600 701 650 680 | 701 s (shard 2) | 14 s |" ]
  [ "${lines[3]}" = "| 102/1 | 2222222 | 289 | 4 | 500 560 990 610 | 990 s (shard 3) | 14 s |" ]
  [[ "$output" == *"median of the slowest shard over 2 green runs: 846 s"* ]]
  [[ "$stderr" == *"ci-shards: 103/1 not counted (bats shard 3 of 4 concluded failure)"* ]]
  grep -q 'repos/o/r/actions/runs/101/attempts/1/jobs' "$GHD/argv.log"
  grep -q -- '-R o/r --attempt 1 --log' "$GHD/argv.log"
}

@test "ci-shards: <run>/<attempt> reads that attempt; a bare id reads the latest" {
  stub_gh
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-shards -R o/r 401
  [ "$status" -eq 0 ]
  [ "${lines[2]}" = "| 401/2 | 4444444 | 5 | 4 | 41 61 46 36 | 61 s (shard 2) | 4 s |" ]
  grep -qx 'api repos/o/r/actions/runs/401' "$GHD/argv.log"
  grep -q 'runs/401/attempts/2/jobs' "$GHD/argv.log"
  : >"$GHD/argv.log"
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-shards -R o/r 401/1
  [ "$status" -eq 0 ]
  [ "${lines[2]}" = "| 401/1 | 4444444 | 5 | 4 | 40 50 45 35 | 50 s (shard 2) | 2 s |" ]
  run grep -cx 'api repos/o/r/actions/runs/401' "$GHD/argv.log"
  [ "$output" = 0 ]   # an attempt given is read, not looked up
  grep -q 'runs/401/attempts/1/jobs' "$GHD/argv.log"
  grep -q -- 'run view 401 -R o/r --attempt 1 --log' "$GHD/argv.log"
}

@test "ci-shards: an attempt that copied a shard is not counted" {
  stub_gh
  # Attempt 2 of run 402 re-ran failed jobs: shard 3 carries attempt 1's step, which
  # started before attempt 2's run_started_at.
  jq '(.jobs[] | select(.name == "bats shard 3 of 4") | .steps[] | select(.name == "Run bats shard")).started_at = "2026-12-02T05:00:20Z"' \
    "$GHD/jobs-401-2.json" >"$GHD/jobs-402-2.json"
  cp "$GHD/run-401.json" "$GHD/run-402.json"
  cp "$GHD/run-401-2.json" "$GHD/run-402-2.json"
  cp "$GHD/log-401-2.txt" "$GHD/log-402-2.txt"
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-shards -R o/r 402
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"ci-shards: 402/2 not counted (bats shard 3 of 4 did not run in this attempt)"* ]]
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-shards -R o/r 402 401/1
  [ "$status" -eq 0 ]
  [[ "$output" == *"| 401/1 |"* && "$output" != *"| 402/2 |"* ]]
}

@test "ci-shards: fails closed" {
  stub_gh
  ST_GH_FAIL=1 PATH="$BIN:$PATH" run bash "$ST" ci-shards -R o/r 101
  [ "$status" -eq 1 ]
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-shards -R o/r 101 104
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"104"*"shard 2"* ]]
  PATH="$BIN:$PATH" run bash "$ST" ci-shards -R o/r 103
  [ "$status" -eq 3 ]
  # mk <id> <jq program>: run <id>, run 101 with its jobs changed by <jq program>.
  mk() {
    jq "$2" "$GHD/jobs-101.json" >"$GHD/jobs-$1.json"
    cp "$GHD/log-101.txt" "$GHD/log-$1.txt"
    cp "$GHD/run-101.json" "$GHD/run-$1.json"
  }
  mk 105 '(.jobs[] | select(.name == "bats shard 1 of 4") | .steps[] | select(.name == "Run bats shard")).completed_at = null'
  mk 106 '(.jobs[] | select(.name == "bats shard 4 of 4")).name = "bats shard 4 of 5"'
  mk 107 'del(.jobs[] | select(.name == "bats shard 2 of 4"))'
  mk 108 '.jobs += [.jobs[] | select(.name == "bats shard 1 of 4")]'
  mk 109 '.jobs += [.jobs[] | select(.name == "bats shard 1 of 4") | .name = "bats shard 5 of 4"]'
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-shards -R o/r 105 106 107 108 109 101 301
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"105/1 not counted (bats shard 1 of 4 has no finished Run bats shard step)"* ]]
  [[ "$stderr" == *"106/1 not counted (job names disagree on the shard count)"* ]]
  [[ "$stderr" == *"107/1 not counted (no bats shard 2 of 4)"* ]]
  [[ "$stderr" == *"108/1 not counted (bats shard 1 of 4 appears twice)"* ]]
  [[ "$stderr" == *"109/1 not counted (bats shard 5 of 4 is outside 1..4)"* ]]
  [[ "$stderr" == *"301/1 not counted (3 shards, not 4 as the first counted run)"* ]]
  [ "$(grep -c '^| [0-9]*/[0-9]* |' <<<"$output")" -eq 1 ]
  [[ "$output" == *"| 101/1 |"* ]]
  PATH="$BIN:$PATH" run bash "$ST" ci-shards 101
  [ "$status" -eq 2 ]
}

@test "ci-files: sums timed test lines per file by position, with nproc and cpu" {
  stub_gh
  mktree
  runobj run-201 "$(git -C "$TREE" rev-parse HEAD)" push
  PATH="$BIN:$PATH" run bash "$ST" ci-files -R o/r 201 "$TREE"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "ci-files: run 201/1 "*"per-file SUMMED TEST TIMES from --timing (not file walls"* ]]
  [[ "$output" == *"| shard | nproc | cpu | files | tests | summed test s | priced s | step s |"* ]]
  [[ "$output" == *"| 1 | 4 | Fixture CPU | 2 | 4 | 0.2 | absent | 31 |"* ]]
  [[ "$output" == *"| 4 | absent | absent | 1 | 1 | 0.0 | absent | 44 |"* ]]
  [[ "$output" == *"| tests/c.bats | 3 | 3 | 0.6 |"* ]]
  [[ "$output" == *"| tests/a.bats | 1 | 2 | 0.2 |"* ]]
  [[ "$output" == *"| tests/e.bats | 1 | 2 | 0.0 |"* ]]
  local -a order
  mapfile -t order < <(grep '^| tests/' <<<"$output" | cut -d'|' -f2)
  [ "${order[0]}" = " tests/c.bats " ]
  [ "${order[1]}" = " tests/a.bats " ]
}

@test "ci-files: <run>/<attempt> reads that attempt's jobs and log" {
  stub_gh
  mktree
  local head; head="$(git -C "$TREE" rev-parse HEAD)"
  runobj run-401-1 "$head" push 1
  runobj run-401-2 "$head" push 2
  PATH="$BIN:$PATH" run bash "$ST" ci-files -R o/r 401/1 "$TREE"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "ci-files: run 401/1 "* ]]
  [[ "$output" == *"| 2 | 4 | Model A | 1 | 1 | 2.0 | absent | 50 |"* ]]
  grep -q 'runs/401/attempts/1/jobs' "$GHD/argv.log"
  grep -q -- '--attempt 1 --log' "$GHD/argv.log"
  PATH="$BIN:$PATH" run bash "$ST" ci-files -R o/r 401/2 "$TREE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"| 2 | 4 | Model A | 1 | 1 | 4.0 | absent | 61 |"* ]]
  grep -q -- '--attempt 2 --log' "$GHD/argv.log"
}

@test "ci-files: the shard table carries cpu and priced s, and the three balance lines" {
  stub_gh
  mktree
  mkdir -p "$TREE/scripts/ci"
  printf '# weights\na.bats 5\nb.bats 9\nc.bats 4\nd.bats 3\n' >"$TREE/scripts/ci/suite-weights.txt"
  git -C "$TREE" add -A && git -C "$TREE" -c user.name=t -c user.email=t@t commit -qm weights
  runobj run-401-1 "$(git -C "$TREE" rev-parse HEAD)" push 1
  PATH="$BIN:$PATH" run bash "$ST" ci-files -R o/r 401/1 "$TREE"
  [ "$status" -eq 0 ]
  # priced: shard 1 = a 5 + e (no row) 15; the cpu column is each shard's host line.
  [[ "$output" == *"| 1 | 4 | Model A | 2 | 4 | 3.0 | 20 | 40 |"* ]]
  [[ "$output" == *"| 2 | 4 | Model A | 1 | 1 | 2.0 | 9 | 50 |"* ]]
  [[ "$output" == *"| 3 | 4 | Model B | 1 | 3 | 3.0 | 4 | 45 |"* ]]
  [[ "$output" == *"| 4 | 4 | absent | 1 | 1 | 2.5 | 3 | 35 |"* ]]
  # raw 3000/2000 ms; Model A's two shards 3000/2000; Model B has one shard, no line;
  # priced 20/3.
  [[ "$output" == *$'\nshard sums: max/min = 1.50\n'* ]]
  [[ "$output" == *$'\nshard sums, cpu Model A: max/min = 1.50 over 2 shards\n'* ]]
  [[ "$output" != *"cpu Model B"* ]]
  [[ "$output" == *$'\npriced: max/min = 6.67\n'* ]]
  git -C "$TREE" rm -q scripts/ci/suite-weights.txt
  git -C "$TREE" -c user.name=t -c user.email=t@t commit -qm none
  runobj run-401-1 "$(git -C "$TREE" rev-parse HEAD)" push 1
  PATH="$BIN:$PATH" run bash "$ST" ci-files -R o/r 401/1 "$TREE"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\npriced: absent\n'* ]]
  [[ "$output" == *"| 1 | 4 | Model A | 2 | 4 | 3.0 | absent | 40 |"* ]]
}

@test "ci-files: a repeated weights row is refused, as suite-shard.sh refuses it" {
  stub_gh
  mktree
  mkdir -p "$TREE/scripts/ci"
  printf 'a.bats 5\nb.bats 9\na.bats 7\n' >"$TREE/scripts/ci/suite-weights.txt"
  git -C "$TREE" add -A && git -C "$TREE" -c user.name=t -c user.email=t@t commit -qm weights
  runobj run-401-1 "$(git -C "$TREE" rev-parse HEAD)" push 1
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-files -R o/r 401/1 "$TREE"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"suite-weights.txt line 3 repeats a.bats"* ]]
}

@test "ci-weights: <run>/<attempt> reads that attempt" {
  stub_gh
  mktree
  local head; head="$(git -C "$TREE" rev-parse HEAD)"
  runobj run-401-1 "$head" push 1
  runobj run-401-2 "$head" push 2
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-weights -R o/r 401/1 "$TREE"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\nb.bats 2\n'* ]]
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-weights -R o/r 401/2 "$TREE"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\nb.bats 4\n'* ]]
}

@test "ci-weights: seconds round up, minimum 1, rows sorted, header names the run" {
  stub_gh
  mktree
  local head; head="$(git -C "$TREE" rev-parse HEAD)"
  runobj run-201 "$head" push
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-weights -R o/r 201 "$TREE"
  [ "$status" -eq 0 ]
  # 201: a 160 ms, b 20, c 600, d 40, e 10: each rounds up to the minimum, 1.
  [ "$(grep -v '^#' <<<"$output")" = "$(printf '%s\n' 'a.bats 1' 'b.bats 1' 'c.bats 1' 'd.bats 1' 'e.bats 1')" ]
  [[ "$output" == *"# Source: run 201/1 of o/r at ${head:0:7}, started 2026-12-01."* ]]
  [[ "$output" == *"ci-weights -R o/r <run-id> <tree>"* ]]
  # 401/1: a 2000 ms, b 2000, c 3000, d 2500 (rounds up to 3), e 1000.
  runobj run-401-1 "$head" push 1
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-weights -R o/r 401/1 "$TREE"
  [ "$status" -eq 0 ]
  [ "$(grep -v '^#' <<<"$output")" = "$(printf '%s\n' 'a.bats 2' 'b.bats 2' 'c.bats 3' 'd.bats 3' 'e.bats 1')" ]
}

@test "ci-files: an attempt that is not green is shown, with a note" {
  stub_gh
  mktree
  jq '(.jobs[] | select(.name == "bats shard 2 of 4")).conclusion = "failure"' \
    "$GHD/jobs-201.json" >"$GHD/jobs-206.json"
  cp "$GHD/log-201.txt" "$GHD/log-206.txt"
  runobj run-206 "$(git -C "$TREE" rev-parse HEAD)" push
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-files -R o/r 206 "$TREE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"| tests/c.bats | 3 | 3 | 0.6 |"* ]]
  [[ "$stderr" == *"ci-files: run 206/1 is not a sample (bats shard 2 of 4 concluded failure); shown as read"* ]]
}

@test "the weights grammar and default match suite-shard.sh's" {
  local sh="$PLUGIN_ROOT/scripts/ci/suite-shard.sh" a b
  a="$(sed -n "s/^row_re='\(.*\)'\$/\1/p" "$sh")"
  b="$(sed -n "s/^WEIGHTS_ROW_RE='\(.*\)'\$/\1/p" "$ST")"
  [ -n "$a" ] && [ "$a" = "$b" ]
  a="$(sed -n 's/^DEFAULT_SECS=\([0-9]*\)$/\1/p' "$sh")"
  b="$(sed -n 's/^UNLISTED_SECS=\([0-9]*\) .*/\1/p' "$ST")"
  [ -n "$a" ] && [ "$a" = "$b" ]
}

@test "ci-weights: refuses an attempt that is not green" {
  stub_gh
  mktree
  jq '(.jobs[] | select(.name == "bats shard 2 of 4")).conclusion = "failure"' \
    "$GHD/jobs-201.json" >"$GHD/jobs-205.json"
  cp "$GHD/log-201.txt" "$GHD/log-205.txt"
  runobj run-205 "$(git -C "$TREE" rev-parse HEAD)" push
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-weights -R o/r 205 "$TREE"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"run 205/1 is not a green attempt: bats shard 2 of 4 concluded failure"* ]]
}

@test "ci-weights: suite-shard.sh accepts its output" {
  stub_gh
  mktree
  runobj run-401-1 "$(git -C "$TREE" rev-parse HEAD)" push 1
  PATH="$BIN:$PATH" bash "$ST" ci-weights -R o/r 401/1 "$TREE" >"$BATS_TEST_TMPDIR/w.txt"
  local -a files
  mapfile -t files < <(cd "$TREE" && find tests -maxdepth 1 -name '*.bats' | LC_ALL=C sort)
  local s1 s2
  s1="$(cd "$TREE" && "$PLUGIN_ROOT/scripts/ci/suite-shard.sh" 1 2 "$BATS_TEST_TMPDIR/w.txt" "${files[@]}" 2>/dev/null)"
  s2="$(cd "$TREE" && "$PLUGIN_ROOT/scripts/ci/suite-shard.sh" 2 2 "$BATS_TEST_TMPDIR/w.txt" "${files[@]}" 2>/dev/null)"
  [ -n "$s1" ] && [ -n "$s2" ]
  [ "$(printf '%s\n%s\n' "$s1" "$s2" | LC_ALL=C sort)" = "$(printf '%s\n' "${files[@]}")" ]
}

@test "ci-files: refuses the wrong tree, a plan mismatch, a log without --timing, a membership gap" {
  stub_gh
  mktree
  local head; head="$(git -C "$TREE" rev-parse HEAD)"
  runobj run-201 0000000000000000000000000000000000000000 push
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-files -R o/r 201 "$TREE"
  [ "$status" -eq 3 ]
  [[ "$stderr" == *0000000000000000000000000000000000000000* && "$stderr" == *"$head"* ]]
  local id
  for id in 202 203; do
    cp "$GHD/jobs-201.json" "$GHD/jobs-$id.json"
    runobj run-$id "$head" push
    PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-files -R o/r "$id" "$TREE"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    case "$id" in
      202) [[ "$stderr" == *"file counts sum to 1, its plan is 2"* ]] ;;
      203) [[ "$stderr" == *"has no timed TAP line"* ]] ;;
    esac
  done
  runobj run-201 "$head" pull_request
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-files -R o/r 201 "$TREE"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"run 201/1 is a pull_request run, but its log has no"* ]]
  printf '@test "f" { true; }\n' >"$TREE/tests/f.bats"
  git -C "$TREE" add -A && git -C "$TREE" -c user.name=t -c user.email=t@t commit -qm f
  runobj run-201 "$(git -C "$TREE" rev-parse HEAD)" push
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-files -R o/r 201 "$TREE"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"tests/f.bats"* ]]
}

@test "ci-files: a pull_request run is counted against a merge of head into base" {
  stub_gh
  mktree
  local base head
  git -C "$TREE" checkout -qb side
  git -C "$TREE" -c user.name=t -c user.email=t@t commit -q --allow-empty -m side
  head="$(git -C "$TREE" rev-parse HEAD)"
  git -C "$TREE" checkout -q -
  git -C "$TREE" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base2
  base="$(git -C "$TREE" rev-parse HEAD)"
  git -C "$TREE" -c user.name=t -c user.email=t@t merge -q --no-ff -m m side
  cp "$GHD/jobs-201.json" "$GHD/jobs-204.json"
  sed -i "s/HEADSHA/$head/; s/BASESHA/$base/" "$GHD/log-204.txt"
  runobj run-204 "$head" pull_request
  PATH="$BIN:$PATH" run bash "$ST" ci-files -R o/r 204 "$TREE"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == *"merge of ${head:0:7} into ${base:0:7}"* ]]
  git -C "$TREE" checkout -q side
  PATH="$BIN:$PATH" run --separate-stderr bash "$ST" ci-files -R o/r 204 "$TREE"
  [ "$status" -eq 3 ]
  # The refusal names the two trees it accepts (a branch that already holds its
  # base fast-forwards on a plain merge, leaving no second parent).
  [[ "$stderr" == *"git fetch origin pull/<N>/merge"* ]]
  [[ "$stderr" == *"git merge --no-ff ${head:0:7}"* ]]
}

@test "the script is committed executable" {
  run git -C "$PLUGIN_ROOT" ls-files -s scripts/ci/suite-timing.sh
  [[ "$output" == 100755\ * ]]
}

@test "usage: a malformed run argument exits 2" {
  local a sub
  for a in 12/0 12/ a/1 12/1/2 12/1000; do
    for sub in ci-shards ci-files ci-weights; do
      if [ "$sub" = ci-shards ]; then run --separate-stderr bash "$ST" "$sub" -R o/r "$a"
      else run --separate-stderr bash "$ST" "$sub" -R o/r "$a" "$BATS_TEST_TMPDIR"; fi
      [ "$status" -eq 2 ] || { echo "$sub $a: rc $status"; return 1; }
      [[ "$stderr" == *"not a <run-id> or <run-id>/<attempt>: $a"* ]] || { echo "$sub $a: [$stderr]"; return 1; }
    done
  done
}

@test "usage: no subcommand or an unknown one exits 2" {
  run bash "$ST"
  [ "$status" -eq 2 ]
  run bash "$ST" frobnicate
  [ "$status" -eq 2 ]
  run bash "$ST" report --bogus
  [ "$status" -eq 2 ]
}
