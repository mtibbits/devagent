#!/usr/bin/env bats
# tests/suite-slot-break.bats — #1278 Task 3: the stale break under
# suite.lock.break, the break lock's own staleness, the suspend (clock gap and
# skew) legs, the symlink refusals and the bounded removal, through the real
# entry point, scripts/suite-slot.sh run.
#
# A dead holder is a hand-made suite.lock whose beat never moves; a live one
# has a background loop rewriting its beat every 0.3 s. The timing seams run
# at POLL 1, STALE 3, BEAT 1, GAP 5; each time bound is one-sided and prints
# its measured margin (# margin: on fd 3). Poll numbers come from the trace
# seam, so the window legs count polls, not seconds.
#
# Every background process a leg starts is recorded (kill.pids, *.pid, the
# trace's beat-child lines) and killed in teardown.

bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'

TS='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
T=$'\t'
HELD_RE="^held$T$TS$T$TS$T(0|[1-9][0-9]*)$T(0|[1-9][0-9]*)($T[^$T]+){4}\$"
BROKEN_RE="^broken$T($TS|-)$T$TS$T-$T-($T[^$T]+){5}\$"
FIX_TOKEN=4242.1700000000.7
FIX_REC="fixproj/Issue-9 (fixture cmd, FixtureEnv, since 2026-12-14T00:00:00Z, token $FIX_TOKEN)"

setup() {
  setup_tmp_devagent_home
  SLOT="$BATS_TEST_TMPDIR/slot"
  LOCK="$SLOT/suite.lock"
  LOG="$SLOT/slot.log"
  TRACE="$BATS_TEST_TMPDIR/trace"
  KILL="$BATS_TEST_TMPDIR/kill.pids"
  MARK="$BATS_TEST_TMPDIR/ran"
  GATE="$BATS_TEST_TMPDIR/gate"
  WRAP="$PLUGIN_ROOT/scripts/suite-slot.sh"
  mkdir -p "$SLOT" "$DA_HOME/src"
  export DEVAGENT_SUITE_SLOT_TEST_SEAMS=1 DEVAGENT_SUITE_SLOT_POLL_SECS=1 \
    DEVAGENT_SUITE_SLOT_BEAT_SECS=1 DEVAGENT_SUITE_SLOT_STALE_POLLS=3 \
    DEVAGENT_SUITE_SLOT_GAP_SECS=5 DEVAGENT_SUITE_SLOT_NOTE_SECS=300 \
    DEVAGENT_SUITE_SLOT_TOUCH_SECS=60 DEVAGENT_SUITE_SLOT_TRACE="$TRACE"
  unset DEVAGENT_SUITE_SLOT_CLOCK_SKEW DEVAGENT_SUITE_SLOT_RECHECK_GATE \
    DEVAGENT_SUITE_SLOT_MKDIR_GATE DEVAGENT_SUITE_SLOT_TOKEN \
    DEVAGENT_ACTIVE_PROJECT DEVAGENT_ACTIVE_ISSUE DEVAGENT_UNATTENDED \
    CLAUDE_CODE_SESSION_ID
  cfg
}

teardown() {
  local p f
  for f in "$KILL" "$BATS_TEST_TMPDIR"/*.pid; do
    [ -f "$f" ] || continue
    while read -r p; do [ -z "$p" ] || kill -9 "$p" 2>/dev/null || true; done < "$f"
  done
  for f in "$TRACE" "$BATS_TEST_TMPDIR"/*.trace; do
    [ -f "$f" ] || continue
    for p in $(sed -n 's/^beat-child //p' "$f"); do kill -9 "$p" 2>/dev/null || true; done
  done
  teardown_tmp_devagent_home
  true
}

# cfg [<wait secs>] — volk opts in to the slot at $SLOT; the wait defaults to
# 60 s, not 7200.
cfg() {
  local waitline=""
  waitline="suite_slot_wait_secs = ${1:-60}"   # finite: a regression fails, never waits 7200 s
  cat > "$DA_HOME/config.toml" <<TOML
[defaults]
suite_slot_dir = "$SLOT"
$waitline

[project.volk]
source_dir = "$DA_HOME/src"
suite_slot = true
TOML
}

now_ms() { local t="${EPOCHREALTIME//[.,]/}"; NOW_MS=$(( t / 1000 )); }

# wait_for <secs> <command...> — poll every 0.1 s until <command> succeeds.
wait_for() {
  local end=$(( EPOCHSECONDS + $1 )); shift
  until "$@"; do
    [ "$EPOCHSECONDS" -lt "$end" ] || return 1
    sleep 0.1
  done
}

alive() {
  local s=""
  kill -0 "$1" 2>/dev/null || return 1
  if [ -r "/proc/$1/stat" ]; then read -r s < "/proc/$1/stat" || true; fi
  s="${s##*) }"
  [ "${s%% *}" != Z ]
}

# bwait <secs> <pid> — wait for the background <pid> and return its exit
# status, but SIGKILL it past <secs>: a regression then fails red (137 and a
# note on stderr) in bounded time instead of hanging the file.
bwait() {
  local end=$(( EPOCHSECONDS + $1 )) rc=0
  while alive "$2"; do
    if [ "$EPOCHSECONDS" -ge "$end" ]; then
      echo "bwait: pid $2 still running after $1 s; SIGKILLed" >&2
      kill -9 "$2" 2>/dev/null || true
      break
    fi
    sleep 0.1
  done
  wait "$2" || rc=$?
  return "$rc"
}

kind_lines() { local n=0; [ ! -f "$LOG" ] || n="$(grep -c "^$1$T" "$LOG")" || true; echo "$n"; }
beat_pid() { sed -n 's/^beat-child //p' "$TRACE" 2>/dev/null | tail -n 1; }
env_field() { printf '%s' "$(uname -s)${WSL_DISTRO_NAME:+/$WSL_DISTRO_NAME}"; }
# poll_at <trace line> — the number of the poll that traced <line>
poll_at() { awk -v w="$1" '/^poll /{p=$2} $0==w{print p; exit}' "$TRACE" 2>/dev/null; }
# poll_after <trace line> — the number of the first poll traced after <line>
poll_after() { awk -v w="$1" '$0==w{f=1; next} f && /^poll /{print $2; exit}' "$TRACE" 2>/dev/null; }
traced() { grep -qx "$1" "$TRACE" 2>/dev/null; }
no_break_lock() { [ ! -e "$LOCK.break" ] && [ ! -L "$LOCK.break" ]; }

# stale_fixture [nobeat|empty] — a dead holder: the fixture record and a beat
# written once (nobeat: no beat file; empty: an empty suite.lock).
stale_fixture() {
  mkdir "$LOCK"
  [ "${1:-}" != empty ] || return 0
  printf 'token=%s\npid=4242\nenv=FixtureEnv\nproject=fixproj\nissue=Issue-9\ncmd=fixture cmd\nstart=2026-12-14T00:00:00Z\n' \
    "$FIX_TOKEN" > "$LOCK/holder"
  [ "${1:-}" = nobeat ] || printf '0\n' > "$LOCK/beat"
}
# live_fixture — the fixture record, its beat rewritten every 0.3 s (LOOP_PID).
live_fixture() {
  stale_fixture
  ( while :; do printf x > "$LOCK/beat"; sleep 0.3; done ) </dev/null >/dev/null 2>&1 3>&- &
  LOOP_PID=$!
  echo "$LOOP_PID" >> "$KILL"
}
# free_live_after <secs> — release the live fixture from the background.
free_live_after() {
  ( sleep "$1"; kill "$LOOP_PID" 2>/dev/null; sleep 0.2
    rm -f "$LOCK/holder" "$LOCK/beat"; rmdir "$LOCK" ) </dev/null >/dev/null 2>&1 3>&- &
  echo "$!" >> "$KILL"
}

# bgw <tag> <wrapper args...> — the wrapper in the background, its stdout and
# stderr to <tag>.out/<tag>.err, fd 3 closed; WPID its pid.
bgw() {
  local tag="$1"; shift
  "$WRAP" "$@" </dev/null >"$BATS_TEST_TMPDIR/$tag.out" 2>"$BATS_TEST_TMPDIR/$tag.err" 3>&- &
  WPID=$!
  echo "$WPID" >> "$KILL"
}

# ---- the stale break ----

@test "stale: a holder with no beat is broken after STALE_POLLS polls" {
  local f
  stale_fixture nobeat
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ -e "$MARK" ]
  grep -qxF "suite-slot.sh: suite slot: broke a stale slot held by $FIX_REC: its beat did not move for 3 polls" <<< "$stderr" \
    || { echo "$stderr"; return 1; }
  [ "$(kind_lines broken)" -eq 1 ]
  [ "$(kind_lines held)" -eq 1 ]
  [ "$(grep -c '' "$LOG")" -eq 2 ]
  [[ "$(sed -n 1p "$LOG")" =~ $BROKEN_RE ]] || { cat "$LOG"; return 1; }
  [[ "$(sed -n 2p "$LOG")" =~ $HELD_RE ]]
  IFS="$T" read -r -a f < "$LOG"
  [ "${#f[@]}" -eq 10 ]
  [ "${f[1]}" = 2026-12-14T00:00:00Z ]
  [ "${f[3]}" = - ]
  [ "${f[4]}" = - ]
  [ "${f[5]}" = fixproj ]
  [ "${f[6]}" = Issue-9 ]
  [ "${f[7]}" = "fixture cmd" ]
  [ "${f[8]}" = FixtureEnv ]
  [ "${f[9]}" = "$(env_field)" ]
  [ "$(poll_at 'break done')" -ge 4 ]
  [ ! -e "$LOCK" ]
  no_break_lock
}

@test "stale: an empty suite.lock (no holder, no beat) is broken after STALE_POLLS polls" {
  local f
  stale_fixture empty
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ -e "$MARK" ]
  grep -qxF "suite-slot.sh: suite slot: broke a stale slot held by -/- (-, -, since -, token -): its beat did not move for 3 polls" <<< "$stderr" \
    || { echo "$stderr"; return 1; }
  [ "$(kind_lines broken)" -eq 1 ]
  [ "$(kind_lines held)" -eq 1 ]
  [[ "$(sed -n 1p "$LOG")" =~ $BROKEN_RE ]]
  IFS="$T" read -r -a f < "$LOG"
  [ "${f[1]}" = - ]
  [ "${f[5]}" = - ]
  [ "${f[6]}" = - ]
  [ "${f[7]}" = - ]
  [ "${f[8]}" = - ]
  [ "${f[9]}" = "$(env_field)" ]
  [ "$(poll_at 'break done')" -ge 4 ]
  [ ! -e "$LOCK" ]
  no_break_lock
}

@test "stale: a full lock with a frozen beat (a killed release) is broken" {
  stale_fixture
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ -e "$MARK" ]
  grep -qxF "suite-slot.sh: suite slot: broke a stale slot held by $FIX_REC: its beat did not move for 3 polls" <<< "$stderr"
  [ "$(kind_lines broken)" -eq 1 ]
  [ "$(kind_lines held)" -eq 1 ]
  [ "$(poll_at 'break done')" -ge 4 ]
  [ ! -e "$LOCK" ]
  no_break_lock
}

@test "stale: a SIGKILLed real holder is broken after the window" {
  local apid="$BATS_TEST_TMPDIR/a.pid" b tok t0 el
  bgw a run --project volk -- bash -c 'echo $$ > "$1"; exec sleep 300' _ "$apid"
  wait_for 10 test -s "$apid"
  tok="$(sed -n 's/^token=//p' "$LOCK/holder")"
  b="$(beat_pid)"
  [ -n "$tok" ]
  [ -n "$b" ]
  kill -9 "$WPID"
  wait "$WPID" || true
  wait_for 3 eval '! alive '"$b" || { echo "beat child $b still alive"; return 1; }
  now_ms; t0=$NOW_MS
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  now_ms; el=$(( NOW_MS - t0 ))
  echo "# margin: $el ms of $(( (3 + 3) * 1000 ))" >&3
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ "$el" -lt $(( (3 + 3) * 1000 )) ]
  [ -e "$MARK" ]
  [[ "$stderr" == *"suite slot: broke a stale slot held by volk/- (bash -c "*", token $tok): its beat did not move for 3 polls"* ]]
  [ "$(kind_lines broken)" -eq 1 ]
  [ "$(kind_lines held)" -eq 1 ]
  [ ! -e "$LOCK" ]
  no_break_lock
}

@test "live: a holder whose beat moves is never broken" {
  # The bound is reached by polls, not seconds: the library's clock jumps
  # past suite_slot_wait_secs at poll 9, after 8 ordinary polls.
  cfg 600
  export DEVAGENT_SUITE_SLOT_CLOCK_SKEW=9:3600
  live_fixture
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 75 ] || { echo "rc $status: $stderr"; return 1; }
  [ "$(grep -c '^poll ' "$TRACE")" -eq 9 ] || { cat "$TRACE"; return 1; }
  ! grep -q '^poll [2-8] count=[1-9]' "$TRACE" || { cat "$TRACE"; return 1; }
  [ "$(kind_lines broken)" -eq 0 ]
  ! grep -q '^break ' "$TRACE" || false
  [[ "$stderr" != *"broke a stale slot"* ]]
  [ "$(sed -n 's/^token=//p' "$LOCK/holder")" = "$FIX_TOKEN" ]
  [ ! -e "$MARK" ]
  no_break_lock
}

# ---- bounded removal ----

@test "bounded: a suite.lock with an extra file is not removed" {
  cfg 6
  stale_fixture
  : > "$LOCK/junk"
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 75 ] || { echo "rc $status: $stderr"; return 1; }
  [ "$(grep -cxF "suite-slot.sh: suite slot: not breaking $LOCK: it holds junk, which the slot never writes; the operator removes it by hand once no suite runs in either environment" <<< "$stderr")" -eq 1 ] \
    || { echo "$stderr"; return 1; }
  traced 'break skip-extra'
  [ -d "$LOCK" ]
  [ -f "$LOCK/holder" ]
  [ -f "$LOCK/junk" ]
  [ -f "$LOCK/beat" ]
  [ "$(sed -n 's/^token=//p' "$LOCK/holder")" = "$FIX_TOKEN" ]
  [ "$(kind_lines broken)" -eq 0 ]
  [ ! -e "$MARK" ]
  no_break_lock
}

@test "bounded: hidden and several extra files are all named" {
  cfg 5
  stale_fixture
  : > "$LOCK/.hidden"
  : > "$LOCK/junk2"
  run --separate-stderr "$WRAP" run --project volk -- true
  [ "$status" -eq 75 ]
  [[ "$stderr" == *"suite slot: not breaking $LOCK: it holds "*", which the slot never writes"* ]]
  [[ "$stderr" == *".hidden"* && "$stderr" == *"junk2"* ]]
  [ -f "$LOCK/.hidden" ]
  [ -f "$LOCK/junk2" ]
  [ -f "$LOCK/holder" ]
  no_break_lock
}

@test "remedy: removing the extra file lets the next waiter break the slot" {
  cfg 5
  stale_fixture
  : > "$LOCK/junk"
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 75 ]
  [[ "$stderr" == *"the operator removes it by hand"* ]]
  # the printed remedy, carried out
  rm "$LOCK/junk"
  cfg
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  grep -qxF "suite-slot.sh: suite slot: broke a stale slot held by $FIX_REC: its beat did not move for 3 polls" <<< "$stderr"
  [ -e "$MARK" ]
  [ "$(kind_lines broken)" -eq 1 ]
  [ "$(kind_lines held)" -eq 1 ]
  [ ! -e "$LOCK" ]
  no_break_lock
}

# ---- suspend: clock gaps and steps ----

@test "suspend: a forward gap restarts the count" {
  # The bound is 3660 s, past the +3600 s jump: a run that never breaks
  # refuses about 60 s after it rather than at the jump or after 7200 s.
  cfg 3660
  export DEVAGENT_SUITE_SLOT_CLOCK_SKEW=2:3600
  stale_fixture
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ "$(poll_after 'reset gap')" = 2 ] || { cat "$TRACE"; return 1; }
  [ "$(poll_at 'break done')" -ge 5 ] || { cat "$TRACE"; return 1; }
  [ "$(kind_lines broken)" -eq 1 ]
  no_break_lock
}

@test "suspend: a backward step restarts the count" {
  export DEVAGENT_SUITE_SLOT_CLOCK_SKEW=2:-3600
  stale_fixture
  # The -3600 s step holds the wait bound off for an hour, so timeout bounds
  # the run: a break that never comes fails (124) instead of hanging.
  run --separate-stderr timeout -k 5 60 "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ "$(poll_after 'reset gap')" = 2 ] || { cat "$TRACE"; return 1; }
  [ "$(poll_at 'break done')" -ge 5 ] || { cat "$TRACE"; return 1; }
  [ "$(kind_lines broken)" -eq 1 ]
  no_break_lock
}

@test "suspend: a live holder across a forward jump is not broken" {
  local rc=0
  # The bound is 3660 s, past the +3600 s jump: a run that never breaks
  # refuses about 60 s after it rather than at the jump or after 7200 s.
  cfg 3660
  export DEVAGENT_SUITE_SLOT_CLOCK_SKEW=2:3600
  live_fixture
  bgw w run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  # released once the waiter has polled 6 times across the jump
  wait_for 60 traced 'poll 6 count=0' || { cat "$TRACE"; return 1; }
  free_live_after 0
  bwait 60 "$WPID" || rc=$?
  [ "$rc" -eq 0 ] || { cat "$BATS_TEST_TMPDIR/w.err"; echo "rc $rc"; return 1; }
  [ -e "$MARK" ]
  ! grep -q '^poll [0-9]* count=[1-9]' "$TRACE" || { cat "$TRACE"; return 1; }
  [ "$(kind_lines broken)" -eq 0 ]
  [ "$(kind_lines held)" -eq 1 ]
  ! grep -q '^break ' "$TRACE" || false
  no_break_lock
}

@test "suspend: the wait bound is wall time, so a forward jump ends it early" {
  cfg 600
  export DEVAGENT_SUITE_SLOT_CLOCK_SKEW=2:3600
  live_fixture
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  echo "# polls: $(grep -c '^poll ' "$TRACE") of at most 4" >&3
  [ "$status" -eq 75 ] || { echo "rc $status: $stderr"; return 1; }
  [ "$(grep -c '^poll ' "$TRACE")" -le 4 ]
  [[ "$stderr" == *"SUITE SLOT BUSY — $LOCK is held by fixproj/Issue-9"*"(suite_slot_wait_secs = 600)"* ]]
  [ ! -e "$MARK" ]
}

# ---- the break lock ----

@test "break lock: a stale break lock is removed after twice STALE_POLLS polls, then the slot is broken" {
  local nl nb
  stale_fixture
  mkdir "$LOCK.break"
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  nl="$(grep -nxF "suite-slot.sh: suite slot: removed a stale break lock $LOCK.break (unchanged for 6 polls)" <<< "$stderr" | cut -d: -f1)"
  nb="$(grep -n 'suite slot: broke a stale slot held by ' <<< "$stderr" | cut -d: -f1)"
  [ -n "$nl" ] && [ -n "$nb" ] && [ "$nl" -lt "$nb" ] || { echo "$stderr"; return 1; }
  [ "$(poll_at breaklock-removed)" -ge 7 ] || { cat "$TRACE"; return 1; }
  # the poll that removed it does not also try the break (review M1)
  [ "$(poll_at 'break done')" -gt "$(poll_at breaklock-removed)" ] || { cat "$TRACE"; return 1; }
  [ "$(kind_lines broken)" -eq 1 ]
  [ "$(kind_lines held)" -eq 1 ]
  [ -e "$MARK" ]
  no_break_lock
}

@test "break lock: a gap restarts its count too" {
  # The bound is 3660 s, past the +3600 s jump: a run that never breaks
  # refuses about 60 s after it rather than at the jump or after 7200 s.
  cfg 3660
  export DEVAGENT_SUITE_SLOT_CLOCK_SKEW=2:3600
  stale_fixture
  mkdir "$LOCK.break"
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ "$(poll_at breaklock-removed)" -ge 8 ] || { cat "$TRACE"; return 1; }
  [ "$(kind_lines broken)" -eq 1 ]
  no_break_lock
}

@test "break lock: a signal inside the critical section releases the break lock" {
  local before rc=0 t0
  export DEVAGENT_SUITE_SLOT_RECHECK_GATE="$GATE"
  stale_fixture
  before="$(cat "$LOCK/holder"; stat -c %y "$LOCK/beat")"
  bgw w run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  wait_for 20 test -e "$GATE.reached"
  [ -d "$LOCK.break" ]                     # parked under the break lock
  now_ms; t0=$NOW_MS
  kill -TERM "$WPID"
  bwait 60 "$WPID" || rc=$?
  now_ms
  echo "# margin: $(( NOW_MS - t0 )) ms of 3000" >&3
  [ "$rc" -eq 143 ] || { cat "$BATS_TEST_TMPDIR/w.err"; echo "rc $rc"; return 1; }
  [ $(( NOW_MS - t0 )) -lt 3000 ]
  no_break_lock
  [ "$(cat "$LOCK/holder"; stat -c %y "$LOCK/beat")" = "$before" ]
  [ ! -e "$LOG" ]
  [ ! -e "$MARK" ]
  ! grep -q '^break done' "$TRACE" || false
}

# ---- the break race ----

# wbg <tag> <wrapper args...> — the wrapper in the background with its own
# trace (<tag>.trace) and RECHECK_GATE (<tag>.gate); WPID its pid.
wbg() {
  local tag="$1" d="$BATS_TEST_TMPDIR"; shift
  DEVAGENT_SUITE_SLOT_TRACE="$d/$tag.trace" DEVAGENT_SUITE_SLOT_RECHECK_GATE="$d/$tag.gate" \
    "$WRAP" "$@" </dev/null >"$d/$tag.out" 2>"$d/$tag.err" 3>&- &
  WPID=$!
  echo "$WPID" >> "$KILL"
}

@test "race: two waiters on one stale slot break it once" {
  local d="$BATS_TEST_TMPDIR" pa pb ra=0 rb=0
  # shellcheck disable=SC2016  # expanded by the command's own shell
  local cmd='date +%s.%N > "$1"; sleep 2; date +%s.%N >> "$1"'
  stale_fixture
  # A reaches the break first and is parked under the break lock ...
  wbg a run --project volk -- bash -c "$cmd" _ "$d/a.t"; pa=$WPID
  wait_for 20 test -e "$d/a.gate.reached"
  [ -d "$LOCK.break" ]
  # ... while B reaches its own break attempt: B must find the break lock
  # busy, never enter the section (its gate is never reached)
  wbg b run --project volk -- bash -c "$cmd" _ "$d/b.t"; pb=$WPID
  b_attempted() { grep -qx 'break busy' "$d/b.trace" 2>/dev/null || [ -e "$d/b.gate.reached" ]; }
  wait_for 20 b_attempted || { cat "$d/b.trace"; return 1; }
  [ ! -e "$d/b.gate.reached" ] || { echo "B entered the break's critical section while A held it"; cat "$d/b.trace"; return 1; }
  grep -q '^poll [0-9]* count=3$' "$d/b.trace"     # B judged the slot stale too
  touch "$d/b.gate" "$d/a.gate"
  bwait 60 "$pa" || ra=$?
  bwait 60 "$pb" || rb=$?
  [ "$ra" -eq 0 ] && [ "$rb" -eq 0 ] || { cat "$d/a.err" "$d/b.err"; return 1; }
  [ "$(grep -c '^break done$' "$d/a.trace")" -eq 1 ]
  ! grep -q '^break done$' "$d/b.trace" || false
  [ "$(kind_lines broken)" -eq 1 ] && [ "$(kind_lines held)" -eq 2 ] || { cat "$LOG"; return 1; }
  [ "$(cat "$d/a.err" "$d/b.err" | grep -c 'suite slot: broke a stale slot')" -eq 1 ]
  # the two runs' intervals are disjoint
  awk 'NR==FNR{a[FNR]=$1; next} {b[FNR]=$1}
       END{ if (a[2] <= b[1] || b[2] <= a[1]) exit 0; print "overlap: " a[1] "-" a[2] " " b[1] "-" b[2]; exit 1 }' \
    "$d/a.t" "$d/b.t"
  [ ! -e "$LOCK" ]
  no_break_lock
}

@test "race: a suite.lock gone under the break lock prevents the break" {
  local rc=0
  export DEVAGENT_SUITE_SLOT_RECHECK_GATE="$GATE"
  stale_fixture empty                    # watched: no token, absent beat
  bgw w run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  wait_for 20 test -e "$GATE.reached"
  [ -d "$LOCK.break" ]
  rmdir "$LOCK"                          # another breaker removed it (review M2)
  touch "$GATE"
  bwait 60 "$WPID" || rc=$?
  [ "$rc" -eq 0 ] || { cat "$BATS_TEST_TMPDIR/w.err"; echo "rc $rc"; return 1; }
  traced 'break skip-beat' || { cat "$TRACE"; return 1; }
  ! traced 'break done' || false
  [ "$(kind_lines broken)" -eq 0 ] && [ "$(kind_lines held)" -eq 1 ] || { cat "$LOG"; return 1; }
  ! grep -q 'broke a stale slot\|cannot remove' "$BATS_TEST_TMPDIR/w.err" || false
  [ -e "$MARK" ]
  no_break_lock
}

@test "race: a changed token under the break lock prevents the break" {
  local rc=0 new=9999.1700000001.5
  export DEVAGENT_SUITE_SLOT_RECHECK_GATE="$GATE"
  stale_fixture
  bgw w run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  wait_for 20 test -e "$GATE.reached"
  [ -d "$LOCK.break" ]
  sed -i "s/^token=.*/token=$new/" "$LOCK/holder"
  rm -f "$GATE.reached"
  touch "$GATE"
  wait_for 5 traced 'break skip-token' || { cat "$TRACE"; return 1; }
  rm -f "$GATE"                          # a later attempt parks again
  wait_for 3 no_break_lock
  kill -TERM "$WPID"
  bwait 60 "$WPID" || rc=$?
  [ "$rc" -eq 143 ]
  [ "$(sed -n 's/^token=//p' "$LOCK/holder")" = "$new" ]
  ! traced 'break done' || false
  [ "$(kind_lines broken)" -eq 0 ]
  [ ! -e "$MARK" ]
  no_break_lock
}

@test "race: a moved beat under the break lock prevents the break" {
  local rc=0
  export DEVAGENT_SUITE_SLOT_RECHECK_GATE="$GATE"
  stale_fixture
  bgw w run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  wait_for 20 test -e "$GATE.reached"
  [ -d "$LOCK.break" ]
  touch "$LOCK/beat"
  rm -f "$GATE.reached"
  touch "$GATE"
  wait_for 5 traced 'break skip-beat' || { cat "$TRACE"; return 1; }
  rm -f "$GATE"
  wait_for 3 no_break_lock
  kill -TERM "$WPID"
  bwait 60 "$WPID" || rc=$?
  [ "$rc" -eq 143 ]
  [ "$(sed -n 's/^token=//p' "$LOCK/holder")" = "$FIX_TOKEN" ]
  ! traced 'break done' || false
  [ "$(kind_lines broken)" -eq 0 ]
  [ ! -e "$MARK" ]
  no_break_lock
}

# ---- symbolic links ----

@test "symlink: suite.lock, suite.lock.break, slot.log and suite.lock/beat are each refused" {
  local tgt="$BATS_TEST_TMPDIR/target" tdir="$BATS_TEST_TMPDIR/tdir" p before
  ln -s "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR/probe" 2>/dev/null || true
  [ -L "$BATS_TEST_TMPDIR/probe" ] || skip "no real symlinks here (ln -s copies)"
  for p in "$LOCK" "$LOCK.break" "$LOG" "$LOCK/beat"; do
    rm -rf "$SLOT" "$tdir"; mkdir -p "$SLOT" "$tdir"
    printf 'keep\n' > "$tgt"; printf 'keep\n' > "$tdir/keep"
    case "$p" in
      "$LOCK") ln -s "$tdir" "$p" ;;
      "$LOCK/beat") stale_fixture nobeat; ln -s "$tgt" "$p" ;;
      *) ln -s "$tgt" "$p" ;;
    esac
    before="$(cat "$tgt"; ls -A "$tdir")"
    run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
    [ "$status" -eq 78 ] || { echo "$p: rc $status: $stderr"; return 1; }
    [[ "$stderr" == *"suite-slot.sh: suite slot: refusing $p: it is a symbolic link (#1278); nothing was run or written"* ]] \
      || { echo "$p: $stderr"; return 1; }
    [ "$(cat "$tgt"; ls -A "$tdir")" = "$before" ] || { echo "$p: target changed"; return 1; }
    [ ! -e "$MARK" ]
  done
}

@test "symlink: a beat link planted during the hold is never written through" {
  local tgt="$BATS_TEST_TMPDIR/target" bp
  ln -s "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR/probe" 2>/dev/null || true
  [ -L "$BATS_TEST_TMPDIR/probe" ] || skip "no real symlinks here (ln -s copies)"
  printf 'keep\n' > "$tgt"
  # BEAT_SECS=1: the command outlives three beats after it plants the link.
  run --separate-stderr "$WRAP" run --project volk -- \
    bash -c 'rm -f "$1/beat" && ln -s "$2" "$1/beat" && sleep 3.5 && touch "$3"' _ "$LOCK" "$tgt" "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ -e "$MARK" ]
  [ "$(cat "$tgt")" = keep ] || { echo "target now: $(cat "$tgt")"; return 1; }
  bp="$(beat_pid)"
  [ -n "$bp" ] && ! kill -0 "$bp" 2>/dev/null
  [ ! -e "$LOCK" ] && [ ! -L "$LOCK" ]
}

@test "display: control characters in another lane's holder record print as ?" {
  cfg 2
  live_fixture
  sed -i "s/^cmd=.*/cmd=red $(printf '\033')[31m title $(printf '\033')]0;x$(printf '\007')/" "$LOCK/holder"
  grep -q "$(printf '\033')" "$LOCK/holder"   # positive control: the record holds ESC
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 75 ] || { echo "rc $status: $stderr"; return 1; }
  [[ "$stderr" == *"SUITE SLOT BUSY"*"(red ?[31m title ?]0;x?, FixtureEnv,"* ]] || { echo "$stderr"; return 1; }
  ! printf '%s' "$stderr" | LC_ALL=C grep -q "$(printf '[\001-\010\013-\037\177]')" || { echo "control bytes in: $stderr" | od -c | head; return 1; }
  [ ! -e "$MARK" ]
}

@test "symlink: a slot.log planted while the breaker is parked is refused, nothing written through it" {
  local tgt="$BATS_TEST_TMPDIR/target" rc=0
  ln -s "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR/probe" 2>/dev/null || true
  [ -L "$BATS_TEST_TMPDIR/probe" ] || skip "no real symlinks here (ln -s copies)"
  export DEVAGENT_SUITE_SLOT_RECHECK_GATE="$GATE"
  printf 'keep\n' > "$tgt"
  stale_fixture
  bgw w run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  wait_for 20 test -e "$GATE.reached"
  ln -s "$tgt" "$LOG"
  touch "$GATE"
  bwait 60 "$WPID" || rc=$?
  [ "$rc" -eq 78 ] || { cat "$BATS_TEST_TMPDIR/w.err"; echo "rc $rc"; return 1; }
  grep -qF "suite-slot.sh: suite slot: refusing $LOG: it is a symbolic link (#1278); nothing was run or written" "$BATS_TEST_TMPDIR/w.err"
  [ "$(cat "$tgt")" = keep ]
  [ "$(sed -n 's/^token=//p' "$LOCK/holder")" = "$FIX_TOKEN" ]
  [ ! -e "$MARK" ]
  no_break_lock
}

# ---- slot.log that is not a regular file ----

@test "release: a slot.log that is a directory is skipped with a warning, and suite.lock is still removed" {
  mkdir "$LOG"
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"suite-slot.sh: WARNING: suite slot: not appending to $LOG: it is not a regular file"* ]]
  [ ! -e "$LOCK" ]
  [ -d "$LOG" ]
  [ -z "$(ls -A "$LOG")" ]
  # and a break with it: the warning, then the slot is broken and taken
  rm -f "$MARK"
  stale_fixture
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [[ "$stderr" == *"suite slot: broke a stale slot held by $FIX_REC"* ]]
  [ "$(grep -c "not appending to $LOG" <<< "$stderr")" -eq 2 ]
  [ -e "$MARK" ]
  [ ! -e "$LOCK" ]
  [ -d "$LOG" ]
  [ -z "$(ls -A "$LOG")" ]
  no_break_lock
}
