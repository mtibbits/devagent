#!/usr/bin/env bats
# tests/suite-slot.bats — #1278 Task 2: the suite slot itself (suite.lock, the
# wait, the beat child, the release, the telemetry) through its real entry
# point, scripts/suite-slot.sh run. A fixture holder is a hand-made
# suite.lock/holder; when it must look live, a background loop rewrites its
# beat every second. The timing seams run at 1-3 s; each bound is one-sided
# and its measured margin is printed (# margin: on fd 3).
#
# Every background process a leg starts is recorded (kill.pids, the trace's
# beat-child lines, the command's own pid files) and killed in teardown, so
# nothing outlives the test.

bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'

TS='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
T=$'\t'
REL_RE='^(run-suite|suite-slot)\.sh: suite slot: waited (0|[1-9][0-9]*)s, held (0|[1-9][0-9]*)s$'
OFF_RE='^suite-slot\.sh: suite slot: off \((.+)\); running without it$'
HELD_RE="^held$T$TS$T$TS$T(0|[1-9][0-9]*)$T(0|[1-9][0-9]*)($T[^$T]+){4}\$"
FIX_TOKEN=4242.1700000000.7
FIX_WHO='fixproj/Issue-9 (fixture cmd, FixtureEnv, since 2026-12-14T00:00:00Z)'

setup() {
  setup_tmp_devagent_home
  SLOT="$BATS_TEST_TMPDIR/slot"
  LOCK="$SLOT/suite.lock"
  LOG="$SLOT/slot.log"
  TRACE="$BATS_TEST_TMPDIR/trace"
  KILL="$BATS_TEST_TMPDIR/kill.pids"
  MARK="$BATS_TEST_TMPDIR/ran"
  WRAP="$PLUGIN_ROOT/scripts/suite-slot.sh"
  mkdir -p "$SLOT" "$DA_HOME/src"
  export WRAP
  export DEVAGENT_SUITE_SLOT_TEST_SEAMS=1 DEVAGENT_SUITE_SLOT_POLL_SECS=1 \
    DEVAGENT_SUITE_SLOT_BEAT_SECS=1 DEVAGENT_SUITE_SLOT_STALE_POLLS=3 \
    DEVAGENT_SUITE_SLOT_NOTE_SECS=300 DEVAGENT_SUITE_SLOT_TOUCH_SECS=60 \
    DEVAGENT_SUITE_SLOT_TRACE="$TRACE"
  unset DEVAGENT_SUITE_SLOT_GAP_SECS DEVAGENT_SUITE_SLOT_CLOCK_SKEW \
    DEVAGENT_SUITE_SLOT_RECHECK_GATE DEVAGENT_SUITE_SLOT_MKDIR_GATE DEVAGENT_SUITE_SLOT_TOKEN \
    DEVAGENT_ACTIVE_PROJECT DEVAGENT_ACTIVE_ISSUE DEVAGENT_UNATTENDED \
    CLAUDE_CODE_SESSION_ID
  cfg on
}

teardown() {
  local p f
  for f in "$KILL" "$BATS_TEST_TMPDIR"/*.pid; do
    [ -f "$f" ] || continue
    while read -r p; do [ -z "$p" ] || kill -9 "$p" 2>/dev/null || true; done < "$f"
  done
  if [ -f "$TRACE" ]; then
    for p in $(sed -n 's/^beat-child //p' "$TRACE"); do kill -9 "$p" 2>/dev/null || true; done
  fi
  teardown_tmp_devagent_home
  true
}

# cfg <on|off> [<wait secs>] — volk opts in, other does not; `off` leaves
# suite_slot_dir unset. The wait defaults to 60 s, not 7200.
cfg() {
  local dirline="suite_slot_dir = \"$SLOT\"" waitline=""
  [ "${1:-on}" = on ] || dirline=""
  waitline="suite_slot_wait_secs = ${2:-60}"   # finite: a regression fails, never waits 7200 s
  cat > "$DA_HOME/config.toml" <<TOML
[defaults]
$dirline
$waitline

[project.volk]
source_dir = "$DA_HOME/src"
suite_slot = true

[project.other]
source_dir = "$DA_HOME/src"
TOML
}

# now_ms — sets NOW_MS from EPOCHREALTIME (no fork).
now_ms() { local t="${EPOCHREALTIME//[.,]/}"; NOW_MS=$(( t / 1000 )); }

# wait_for <secs> <command...> — poll every 0.1 s until <command> succeeds.
wait_for() {
  local end=$(( EPOCHSECONDS + $1 )); shift
  until "$@"; do
    [ "$EPOCHSECONDS" -lt "$end" ] || return 1
    sleep 0.1
  done
}

# alive <pid> — the process exists and is not a zombie.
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

lines() { local n=0; [ -z "$1" ] || n="$(printf '%s\n' "$1" | grep -c '')" || true; echo "$n"; }
held_lines() { local n=0; [ ! -f "$LOG" ] || n="$(grep -c '^held'"$T" "$LOG")" || true; echo "$n"; }
beat_pid() { sed -n 's/^beat-child //p' "$TRACE" 2>/dev/null | tail -n 1; }
has_beat_pid() { [ -n "$(beat_pid)" ]; }
# stop_orphan_beat — #1275: after its holder is SIGKILLed, the last beat child
# lives on by design until its next beat (30 s here). Check that it is alive and
# is the slot's (its cmdline names suite-slot.sh), then stop it with TERM, whose
# trap ends its sleep; teardown's kill -9 would leave that sleep running.
stop_orphan_beat() {
  local b cmd
  b="$(beat_pid)"
  [ -n "$b" ]
  alive "$b"
  if [ -r "/proc/$b/cmdline" ]; then cmd="$(tr '\0' ' ' <"/proc/$b/cmdline")"
  else cmd="$(ps -o args= -p "$b")"; fi   # a host without /proc
  [[ "$cmd" == *suite-slot.sh* ]]
  kill -TERM "$b"
  wait_for 3 eval '! alive '"$b"
}
env_field() { printf '%s' "$(uname -s)${WSL_DISTRO_NAME:+/$WSL_DISTRO_NAME}"; }

# hold_fixture — a hand-made holder whose beat a background loop rewrites
# every second (LOOP_PID); free_fixture [<after secs>] releases it, at once or
# from the background after <after secs>.
hold_fixture() {
  mkdir "$LOCK"
  printf 'token=%s\npid=4242\nenv=FixtureEnv\nproject=fixproj\nissue=Issue-9\ncmd=fixture cmd\nstart=2026-12-14T00:00:00Z\n' \
    "$FIX_TOKEN" > "$LOCK/holder"
  ( while :; do printf x > "$LOCK/beat"; sleep 1; done ) </dev/null >/dev/null 2>&1 3>&- &
  LOOP_PID=$!
  echo "$LOOP_PID" >> "$KILL"
}
free_fixture() {
  if [ -n "${1:-}" ]; then
    ( sleep "$1"; kill "$LOOP_PID" 2>/dev/null; sleep 0.2
      rm -f "$LOCK/holder" "$LOCK/beat"; rmdir "$LOCK" ) </dev/null >/dev/null 2>&1 3>&- &
    echo "$!" >> "$KILL"
    return 0
  fi
  kill "$LOOP_PID" 2>/dev/null || true
  wait "$LOOP_PID" 2>/dev/null || true
  rm -f "$LOCK/holder" "$LOCK/beat"
  rmdir "$LOCK"
}

# bg_wrap <args...> — the wrapper in the background, stdout/stderr to
# $OUT/$ERR, fd 3 closed (bats waits on it); WPID its pid.
bg_wrap() {
  OUT="$BATS_TEST_TMPDIR/out" ERR="$BATS_TEST_TMPDIR/err"
  "$WRAP" "$@" </dev/null >"$OUT" 2>"$ERR" 3>&- &
  WPID=$!
  echo "$WPID" >> "$KILL"
}
waiting_lines() { local n=0; n="$(grep -c 'suite slot: waiting ' "$ERR" 2>/dev/null)" || true; echo "${n:-0}"; }
has_waiting() { [ "$(waiting_lines)" -ge "${1:-1}" ]; }

# ---- the wrapper, off and on ----

@test "wrapper: off without suite_slot_dir runs the command, returns its code and prints one off note" {
  cfg off
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'exit 7'
  [ "$status" -eq 7 ]
  [ "$(lines "$stderr")" -eq 1 ]
  [[ "$stderr" =~ $OFF_RE ]]
  [ "${BASH_REMATCH[1]}" = "suite_slot_dir is not set" ]
  [ -z "$(ls -A "$SLOT")" ]
  [ ! -e "$TRACE" ]
}

@test "wrapper: a project not opted in runs without the slot" {
  run --separate-stderr "$WRAP" run --project other -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ]
  [ -e "$MARK" ]
  [[ "$stderr" =~ $OFF_RE ]]
  [ "${BASH_REMATCH[1]}" = "project other has not set suite_slot = true" ]
  [ -z "$(ls -A "$SLOT")" ]
  # the project may come from DEVAGENT_ACTIVE_PROJECT
  run --separate-stderr env DEVAGENT_ACTIVE_PROJECT=other "$WRAP" run true
  [ "$status" -eq 0 ]
  [[ "$stderr" =~ $OFF_RE ]]
  [ "${BASH_REMATCH[1]}" = "project other has not set suite_slot = true" ]
  [ -z "$(ls -A "$SLOT")" ]
}

@test "wrapper: usage" {
  local argv
  for argv in "" "frob -- true" "run --bogus -- true" "run --project" "run --project volk" \
              "run --project volk --" "run --" "run"; do
    # shellcheck disable=SC2086  # argv words
    run --separate-stderr "$WRAP" $argv
    [ "$status" -eq 64 ] || { echo "argv '$argv': rc $status: $stderr"; return 1; }
  done
  run --separate-stderr "$WRAP" run --project '' -- true
  [ "$status" -eq 64 ]
  # an unknown project is refused, nothing run
  run --separate-stderr "$WRAP" run --project nosuch -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 78 ]
  [[ "$stderr" == *nosuch* ]]
  [ ! -e "$MARK" ]
  # no project at all: the off note, and the command's own code
  run --separate-stderr "$WRAP" run -- bash -c 'exit 5'
  [ "$status" -eq 5 ]
  [ "$(lines "$stderr")" -eq 1 ]
  [[ "$stderr" =~ $OFF_RE ]]
  [ "${BASH_REMATCH[1]}" = "no project (pass --project or set DEVAGENT_ACTIVE_PROJECT)" ]
  [ -z "$(ls -A "$SLOT")" ]
}

@test "wrapper: with stderr full the off paths still run the command and each refusal keeps its code" {
  [ -w /dev/full ] || skip "no /dev/full here"
  # full <wrapper args...> — the wrapper with fd 2 on /dev/full: every note fails
  full() { run bash -c 'exec "$@" 2>/dev/full' _ "$WRAP" "$@"; }
  # off, no project: the note cannot be written, the command still runs
  full run -- bash -c 'touch "$1"; exit 5' _ "$MARK"
  [ "$status" -eq 5 ] || { echo "no project: rc $status"; return 1; }
  [ -e "$MARK" ]
  rm -f "$MARK"
  # off, a project not opted in
  full run --project other -- bash -c 'touch "$1"; exit 6' _ "$MARK"
  [ "$status" -eq 6 ] || { echo "not opted in: rc $status"; return 1; }
  [ -e "$MARK" ]
  rm -f "$MARK"
  # usage: 64
  full
  [ "$status" -eq 64 ] || { echo "no args: rc $status"; return 1; }
  full run --bogus -- true
  [ "$status" -eq 64 ] || { echo "bad option: rc $status"; return 1; }
  # refused: an unknown project, a bad seam value: 78, nothing run
  full run --project nosuch -- touch "$MARK"
  [ "$status" -eq 78 ] || { echo "unknown project: rc $status"; return 1; }
  run env DEVAGENT_SUITE_SLOT_POLL_SECS=abc bash -c 'exec "$@" 2>/dev/full' _ "$WRAP" run --project volk -- touch "$MARK"
  [ "$status" -eq 78 ] || { echo "bad seam: rc $status"; return 1; }
  [ ! -e "$MARK" ]
  # busy: 75, nothing run
  cfg on 0
  hold_fixture
  full run --project volk -- touch "$MARK"
  [ "$status" -eq 75 ] || { echo "busy: rc $status"; return 1; }
  [ ! -e "$MARK" ]
  free_fixture
  # refused by acquire: suite.lock is a symbolic link: 78
  ln -s "$BATS_TEST_TMPDIR" "$LOCK" 2>/dev/null || true
  if [ -L "$LOCK" ]; then
    full run --project volk -- touch "$MARK"
    rm -f "$LOCK"
    [ "$status" -eq 78 ] || { echo "symlink: rc $status"; return 1; }
    [ ! -e "$MARK" ]
  fi
}

@test "wrapper: takes and releases the slot" {
  local d="$BATS_TEST_TMPDIR" keys f
  run --separate-stderr env DEVAGENT_ACTIVE_ISSUE=Issue-5 "$WRAP" run --project volk -- \
    bash -c 'cp "$1/holder" "$2/rec"; printf %s "$DEVAGENT_SUITE_SLOT_TOKEN" > "$2/tok"' _ "$LOCK" "$d"
  [ "$status" -eq 0 ]
  # during: the record's seven keys, once each; the command's token is the record's
  keys="$(sed 's/=.*//' "$d/rec" | sort | tr '\n' ' ')"
  [ "$keys" = "cmd env issue pid project start token " ]
  [ "$(grep -c '' "$d/rec")" -eq 7 ]
  [ "$(sed -n 's/^token=//p' "$d/rec")" = "$(cat "$d/tok")" ]
  [[ "$(cat "$d/tok")" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
  grep -qx 'project=volk' "$d/rec"
  grep -qx 'issue=Issue-5' "$d/rec"
  grep -qx "env=$(env_field)" "$d/rec"
  grep -Eqx "start=$TS" "$d/rec"
  # after: the slot is gone, one held line, the release line last
  [ ! -e "$LOCK" ]
  [ "$(grep -c '' "$LOG")" -eq 1 ]
  [[ "$(cat "$LOG")" =~ $HELD_RE ]]
  IFS="$T" read -r -a f < "$LOG"
  [ "${f[5]}" = volk ]
  [ "${f[6]}" = Issue-5 ]
  [ "${f[8]}" = "$(env_field)" ]
  [[ "${f[7]}" == "bash -c cp "* ]]
  [ "$(lines "$stderr")" -eq 1 ]
  [[ "$(tail -n 1 <<< "$stderr")" =~ $REL_RE ]]
  [[ "$stderr" == suite-slot.sh:* ]]
}

@test "wrapper: the command's exit code is returned under the slot" {
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'exit 3'
  [ "$status" -eq 3 ]
  [ "$(held_lines)" -eq 1 ]
  [ ! -e "$LOCK" ]
  [[ "$stderr" =~ $REL_RE ]]
}

# ---- the wait ----

@test "wait: a waiter waits on a live holder, notes, touches the heartbeat and runs after release" {
  local id=0f1e2d3c-4b5a-6978-8a9b-0c1d2e3f4a5b hb
  export DEVAGENT_SUITE_SLOT_NOTE_SECS=2 DEVAGENT_SUITE_SLOT_TOUCH_SECS=1 \
    DEVAGENT_UNATTENDED=1 CLAUDE_CODE_SESSION_ID="$id"
  hb="$DA_HOME/state/watchdog/$id/script"
  hold_fixture
  bg_wrap run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  wait_for 10 has_waiting 1
  grep -qF "suite slot: waiting " "$ERR"
  grep -qF " for $FIX_WHO" "$ERR"
  wait_for 5 test -e "$hb"
  rm -f "$hb"
  wait_for 5 test -e "$hb"          # the wait touched it again (S:318)
  wait_for 8 has_waiting 2
  [ ! -e "$MARK" ]
  free_fixture
  bwait 60 "$WPID"
  [ -e "$MARK" ]
  [ "$(held_lines)" -eq 1 ]
  ! grep -q 'broke' "$ERR" || false
  [ ! -e "$LOCK" ]
  [[ "$(tail -n 1 "$ERR")" =~ $REL_RE ]]
}

@test "wait: an attended wait longer than TOUCH_SECS prints no command-not-found" {
  export DEVAGENT_SUITE_SLOT_TOUCH_SECS=1
  hold_fixture
  free_fixture 3
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ]
  [ -e "$MARK" ]
  [[ "$stderr" != *"command not found"* ]]
  [[ "$stderr" == *"suite slot: waiting "* ]]
}

@test "wait: suite_slot_wait_secs = 0 refuses at once" {
  local t0
  cfg on 0
  hold_fixture
  now_ms; t0=$NOW_MS
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  now_ms
  echo "# margin: $(( NOW_MS - t0 )) ms of 5000" >&3
  [ "$status" -eq 75 ]
  [ $(( NOW_MS - t0 )) -lt 5000 ]
  [[ "$stderr" == *"SUITE SLOT BUSY — $LOCK is held by $FIX_WHO; gave up after 0s (suite_slot_wait_secs = 0). Nothing was run or written. The operator can re-run it when the slot is free, or raise [defaults] suite_slot_wait_secs (#1278)."* ]]
  [[ "$stderr" != *"suite slot: waiting"* ]]
  [ ! -e "$MARK" ]
  [ ! -e "$LOG" ]
  [ "$(sed -n 's/^token=//p' "$LOCK/holder")" = "$FIX_TOKEN" ]
}

@test "remedy: raising suite_slot_wait_secs lets the waiter through" {
  cfg on 0
  hold_fixture
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 75 ]
  [[ "$stderr" == *"raise [defaults] suite_slot_wait_secs"* ]]
  [ ! -e "$MARK" ]
  # the printed remedy, carried out: raise the wait, the holder releases
  cfg on 10
  free_fixture 2
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ]
  [ -e "$MARK" ]
  [ "$(held_lines)" -eq 1 ]
}

@test "mkdir: a create error other than EEXIST refuses with 78, never waits" {
  local rc=0
  # in the library: the slot directory removed after resolve
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/upstream.sh"
  source "$PLUGIN_ROOT/scripts/lib/suite-slot.sh"
  suite_slot_resolve volk
  [ "$SUITE_SLOT_ON" = 1 ]
  rmdir "$SLOT"
  suite_slot_acquire volk - "x" 2>"$BATS_TEST_TMPDIR/lib.err" || rc=$?
  [ "$rc" -eq 2 ]
  [[ "$SUITE_SLOT_MSG" == "suite slot: cannot create $LOCK: "*"No such file or directory"* ]] \
    || { echo "msg: $SUITE_SLOT_MSG"; return 1; }
  [ ! -s "$BATS_TEST_TMPDIR/lib.err" ]
  [ "${SUITE_SLOT_OWNED:-0}" = 0 ]
  [ ! -e "$SLOT" ]
  ! grep -q '^poll ' "$TRACE" 2>/dev/null || false
  suite_slot_release            # nothing owned: a quiet no-op
  # through the wrapper: an unwritable slot directory
  mkdir "$SLOT"
  chmod 555 "$SLOT"
  if touch "$SLOT/probe" 2>/dev/null; then
    rm -f "$SLOT/probe"; chmod 755 "$SLOT"
    skip "the slot directory stays writable after chmod 555 (noacl or root)"
  fi
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  chmod 755 "$SLOT"
  [ "$status" -eq 78 ]
  [[ "$stderr" == *"suite slot: cannot create $LOCK: "*"Permission denied"* ]]
  [[ "$stderr" != *"waiting"* ]]
  [ ! -e "$MARK" ]
  [ -z "$(ls -A "$SLOT")" ]
}

@test "signal: SIGTERM during the wait exits 143 at once, nothing held" {
  local t0 rc=0 before
  export DEVAGENT_SUITE_SLOT_POLL_SECS=30
  hold_fixture
  before="$(cat "$LOCK/holder")"
  bg_wrap run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  wait_for 10 has_waiting 1
  now_ms; t0=$NOW_MS
  kill -TERM "$WPID"
  bwait 60 "$WPID" || rc=$?
  now_ms
  echo "# margin: $(( NOW_MS - t0 )) ms of 3000" >&3
  [ "$rc" -eq 143 ]
  [ $(( NOW_MS - t0 )) -lt 3000 ]
  [ ! -e "$MARK" ]
  [ "$(cat "$LOCK/holder")" = "$before" ]
  [ ! -e "$LOG" ]
  [[ "$(cat "$ERR")" != *"suite slot: waited"* ]]
}

@test "signal: SIGINT to the wrapper reaches the command's children" {
  local pids="$BATS_TEST_TMPDIR/children.pid" rc=0 p
  # perl resets SIGINT to its default: a background job of this
  # non-interactive shell starts with it ignored, and an ignored signal
  # cannot be trapped.
  OUT="$BATS_TEST_TMPDIR/out" ERR="$BATS_TEST_TMPDIR/err"
  perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or die' "$WRAP" run --project volk -- \
    bash -c 'sleep 300 & echo $! >> "$1"; sleep 300 & echo $! >> "$1"; wait' _ "$pids" \
    </dev/null >"$OUT" 2>"$ERR" 3>&- &
  WPID=$!
  echo "$WPID" >> "$KILL"
  two() { [ "$(grep -c '' "$pids" 2>/dev/null)" = 2 ]; }
  wait_for 10 two
  kill -INT "$WPID"
  bwait 60 "$WPID" || rc=$?
  [ "$rc" -eq 130 ]
  for p in $(cat "$pids"); do
    wait_for 3 eval '! alive '"$p" || { echo "child $p survived"; return 1; }
  done
  [ "$(held_lines)" -eq 1 ]
  [ ! -e "$LOCK" ]
}

@test "mode: scripts/suite-slot.sh is 100755 in the index" {
  run git -C "$PLUGIN_ROOT" ls-files -s scripts/suite-slot.sh
  [ "$status" -eq 0 ]
  [[ "$output" == 100755\ * ]]
}

@test "wait: the bound refuses, naming the holder" {
  local t0
  cfg on 2
  hold_fixture
  now_ms; t0=$NOW_MS
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  now_ms
  echo "# waited: $(( NOW_MS - t0 )) ms for a bound of 2000" >&3
  [ "$status" -eq 75 ]
  [ $(( NOW_MS - t0 )) -ge 2000 ]
  [[ "$stderr" == *"SUITE SLOT BUSY — $LOCK is held by $FIX_WHO; gave up after "*"s (suite_slot_wait_secs = 2)."* ]]
  [[ "$stderr" == *fixproj* && "$stderr" == *Issue-9* && "$stderr" == *"fixture cmd"* ]]
  [[ "$stderr" == *FixtureEnv* && "$stderr" == *2026-12-14T00:00:00Z* ]]
  [ ! -e "$MARK" ]
  [ ! -e "$LOG" ]
}

@test "reentrancy: a wrapper inside a wrapper takes the slot once" {
  run --separate-stderr "$WRAP" run --project volk -- "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ]
  [ -e "$MARK" ]
  [ "$(held_lines)" -eq 1 ]
  [ "$(grep -c 'suite slot:' <<< "$stderr")" -eq 1 ]
  [[ "$stderr" =~ $REL_RE ]]
  [ "$(grep -c '^beat-child ' "$TRACE")" -eq 1 ]
}

# ---- no held pipe (#1213) ----

@test "fd: the beat child holds only 0, 1 and 2, all /dev/null" {
  [ -d /proc/self/fd ] || skip "no /proc/<pid>/fd here (Linux only)"
  local gate="$BATS_TEST_TMPDIR/gate" started="$BATS_TEST_TMPDIR/started" pid rc=0 f t got="" bad=""
  export DEVAGENT_SUITE_SLOT_BEAT_SECS=30
  # fd 3 (bats') stays open to the wrapper, and fd 9 is an extra one
  "$WRAP" run --project volk -- bash -c 'touch "$1"; while [ ! -e "$2" ]; do sleep 0.1; done' _ "$started" "$gate" \
    </dev/null >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err" 9>"$BATS_TEST_TMPDIR/fd9" &
  WPID=$!
  echo "$WPID" >> "$KILL"
  wait_for 10 test -e "$started"
  pid="$(beat_pid)"
  [ -n "$pid" ]
  fds() { got="$(ls /proc/"$pid"/fd 2>/dev/null | sort -n | tr '\n' ' ')"; [ "$got" = "0 1 2 " ]; }
  wait_for 3 fds || true
  for f in 0 1 2; do
    t="$(readlink "/proc/$pid/fd/$f")" || t="?"
    [ "$t" = /dev/null ] || bad+=" $f->$t"
  done
  touch "$gate"
  bwait 60 "$WPID" || rc=$?
  [ "$got" = "0 1 2 " ] || { echo "beat child $pid fds: $got"; return 1; }
  [ -z "$bad" ] || { echo "beat child $pid:$bad"; return 1; }
  [ "$rc" -eq 0 ]
}

@test "fd: out=\$(wrapper) returns within 5 s of the wrapper's exit" {
  local t0 out el
  export DEVAGENT_SUITE_SLOT_BEAT_SECS=30
  # a normal run
  now_ms; t0=$NOW_MS
  out="$("$WRAP" run --project volk -- echo hi 2>/dev/null)"
  now_ms; el=$(( NOW_MS - t0 ))
  echo "# margin (normal): $el ms of 5000" >&3
  [ "$out" = hi ]
  [ "$el" -lt 5000 ]
  [ ! -e "$LOCK" ]
  # the command SIGKILLs the wrapper: its beat child lives on, holding nothing
  now_ms; t0=$NOW_MS
  out="$("$WRAP" run --project volk -- bash -c 'echo hi; kill -9 $PPID' 2>/dev/null)" || true
  now_ms; el=$(( NOW_MS - t0 ))
  echo "# margin (kill -9): $el ms of 5000" >&3
  [ "$out" = hi ]
  [ "$el" -lt 5000 ]
  [ -d "$LOCK" ]                       # SIGKILL leaves the slot held
  [ "$(grep -c '^beat-child ' "$TRACE")" -eq 2 ]
  stop_orphan_beat
}

@test "fd: a nested bats test whose command SIGKILLs the wrapper finishes under 10 s" {
  local t0 el bats_bin
  bats_bin="$(command -v bats)"
  export DEVAGENT_SUITE_SLOT_BEAT_SECS=30
  # No line of this file may start with the nested test's header: bats 1.10.0
  # (CI's apt bats) rewrites such a line even inside a heredoc.
  { printf '@test "%s" {\n' 'nested: the command SIGKILLs the wrapper'; cat <<'EOF'; } > "$BATS_TEST_TMPDIR/nested.bats"
  run "$WRAP" run --project volk -- bash -c 'kill -9 $PPID'
  [ "$status" -eq 137 ]
}
EOF
  now_ms; t0=$NOW_MS
  run "$bats_bin" "$BATS_TEST_TMPDIR/nested.bats"
  now_ms; el=$(( NOW_MS - t0 ))
  echo "# margin: $el ms of 10000" >&3
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$el" -lt 10000 ]
  [ -n "$(beat_pid)" ]
  stop_orphan_beat
}

# ---- the beat child through a transient I/O error (H3) ----

# gated_holder — the wrapper holds the slot for a command that waits until
# $GATE exists; HPID is the wrapper, B its beat child.
gated_holder() {
  local started="$BATS_TEST_TMPDIR/started"
  GATE="$BATS_TEST_TMPDIR/gate"
  bg_wrap run --project volk -- bash -c 'touch "$1"; while [ ! -e "$2" ]; do sleep 0.1; done' _ "$started" "$GATE"
  HPID=$WPID
  wait_for 10 test -e "$started"
  B="$(beat_pid)"
  [ -n "$B" ]
}
# beat_moved_from <v> — suite.lock/beat is a file whose value is not <v>.
beat_moved_from() { [ -f "$LOCK/beat" ] && [ "$(cat "$LOCK/beat" 2>/dev/null)" != "$1" ]; }

# beat_resumes_unbroken — after the fault: the beat child is alive and the
# beat moves again; a waiter started now polls past STALE_POLLS without
# breaking the holder; the gate opens and both finish 0, the waiter after.
beat_resumes_unbroken() {
  local v tok rc=0 wpid err2="$BATS_TEST_TMPDIR/err2"
  alive "$B" || { echo "beat child $B ended on the fault"; return 1; }
  v="$(cat "$LOCK/beat" 2>/dev/null)" || v=""
  wait_for 4 beat_moved_from "$v" || { echo "the beat did not move again (still '$v')"; return 1; }
  tok="$(sed -n 's/^token=//p' "$LOCK/holder")"
  "$WRAP" run --project volk -- touch "$MARK" </dev/null >/dev/null 2>"$err2" 3>&- &
  wpid=$!
  echo "$wpid" >> "$KILL"
  # poll 4 reaches STALE_POLLS (3); poll 5 comes after its break decision
  wait_for 10 grep -q '^poll 5 ' "$TRACE" || { echo "the waiter did not poll 5 times"; return 1; }
  [ ! -e "$MARK" ] || { echo "the waiter ran: the live holder was broken"; cat "$err2"; return 1; }
  [ "$(sed -n 's/^token=//p' "$LOCK/holder")" = "$tok" ]
  touch "$GATE"
  bwait 30 "$HPID" || rc=$?
  [ "$rc" -eq 0 ]
  bwait 30 "$wpid" || rc=$?
  [ "$rc" -eq 0 ]
  [ -e "$MARK" ]
  [[ "$(cat "$err2")" != *"broke"* ]]
}

@test "beat: a beat that cannot be written for a few beats does not stop the beat child" {
  local i=0
  gated_holder
  wait_for 5 beat_moved_from 0 || { echo "no first beat"; return 1; }
  # suite.lock/beat is a directory for 2.5 beats: every write fails
  until mkdir "$LOCK/beat" 2>/dev/null; do
    rm -f "$LOCK/beat"
    i=$((i + 1))
    [ "$i" -lt 100 ] || { echo "cannot plant the directory"; return 1; }
  done
  sleep 2.5
  rmdir "$LOCK/beat"
  beat_resumes_unbroken
}

@test "beat: a holder record unreadable for a few beats does not stop the beat child" {
  local probe="$BATS_TEST_TMPDIR/probe"
  : > "$probe"
  chmod 000 "$probe"
  if [ -r "$probe" ]; then
    chmod 644 "$probe"
    skip "a mode-000 file stays readable here (noacl or root)"
  fi
  chmod 644 "$probe"
  gated_holder
  wait_for 5 beat_moved_from 0 || { echo "no first beat"; return 1; }
  # the record is there but cannot be read for 2.5 beats
  chmod 000 "$LOCK/holder"
  sleep 2.5
  chmod 644 "$LOCK/holder"
  beat_resumes_unbroken
}

# ---- release ----

@test "release: SIGTERM to the wrapper stops the command, releases and logs" {
  local cpid="$BATS_TEST_TMPDIR/cmd.pid" rc=0 c
  bg_wrap run --project volk -- bash -c 'echo $$ > "$1"; exec sleep 300' _ "$cpid"
  wait_for 10 test -s "$cpid"
  c="$(cat "$cpid")"
  kill -TERM "$WPID"
  bwait 60 "$WPID" || rc=$?
  [ "$rc" -eq 143 ]
  [ "$(held_lines)" -eq 1 ]
  [ ! -e "$LOCK" ]
  ! alive "$c" || false
  [[ "$(tail -n 1 "$ERR")" =~ $REL_RE ]]
}

@test "release: after SIGKILL of the holder the beat child exits within one beat" {
  local cpid="$BATS_TEST_TMPDIR/cmd.pid" b t0
  bg_wrap run --project volk -- bash -c 'echo $$ > "$1"; exec sleep 300' _ "$cpid"
  wait_for 10 test -s "$cpid"
  b="$(beat_pid)"
  [ -n "$b" ]
  alive "$b"
  now_ms; t0=$NOW_MS
  kill -9 "$WPID"
  wait "$WPID" || true
  wait_for 3 eval '! alive '"$b" || { echo "beat child $b still alive"; return 1; }
  now_ms
  echo "# margin: $(( NOW_MS - t0 )) ms of 3000" >&3
  [ -d "$LOCK" ]
}

@test "release: the slot.log line is written when stderr is /dev/full" {
  [ -w /dev/full ] || skip "no /dev/full here"
  run bash -c 'exec "$@" 2>/dev/full' _ "$WRAP" run --project volk -- true
  [ "$status" -eq 0 ]
  [ "$(held_lines)" -eq 1 ]
  [[ "$(cat "$LOG")" =~ $HELD_RE ]]
  [ ! -e "$LOCK" ]
}

@test "telemetry: the release line and slot.log columns are pinned" {
  local f x194 cut
  x194="$(printf 'x%.0s' $(seq 194))"
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'exit 0' $'a\tb' $'c\nd' $'e\rf'
  [ "$status" -eq 0 ]
  [[ "$(tail -n 1 <<< "$stderr")" =~ $REL_RE ]]
  [ "$(grep -c '' "$LOG")" -eq 1 ]
  [[ "$(cat "$LOG")" =~ $HELD_RE ]]
  [ "$(awk -F'\t' '{print NF}' "$LOG")" = 9 ]
  IFS="$T" read -r -a f < "$LOG"
  [ "${f[0]}" = held ]
  [ "${f[6]}" = - ]                       # no issue
  [ "${f[7]}" = "bash -c exit 0 a b c d e f" ]
  [ "${f[8]}" = "$(env_field)" ]
  # cmd is cut to at most 200 bytes, on a UTF-8 character boundary
  rm -f "$LOG"
  run --separate-stderr "$WRAP" run --project volk -- true "$x194"$'\xc3\xa9'"tail"
  [ "$status" -eq 0 ]
  [ "$(awk -F'\t' '{print NF}' "$LOG")" = 9 ]
  cut="$(awk -F'\t' '{print $8}' "$LOG")"
  [ "$cut" = "true $x194" ]
  [ "$(LC_ALL=C; printf '%s' "$cut" | wc -c)" -eq 199 ]
}

# ---- signals inside the critical sections (fix round 1) ----

# lib_script <file> <body> — a bash script that sources the slot's libraries
# and resolves volk, then runs <body>.
lib_script() {
  {
    printf '%s\n' 'set -euo pipefail' \
      "for l in paths io config upstream suite-slot; do source \"$PLUGIN_ROOT/scripts/lib/\$l.sh\"; done" \
      'suite_slot_resolve volk'
    printf '%s\n' "$2"
  } > "$1"
}

@test "signal: SIGTERM between the mkdir and the record leaves no orphan suite.lock" {
  local gate="$BATS_TEST_TMPDIR/mkgate" rc=0 b
  export DEVAGENT_SUITE_SLOT_MKDIR_GATE="$gate"
  bg_wrap run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  wait_for 10 test -e "$gate.reached"
  [ -d "$LOCK" ]  # made, not yet recorded
  [ ! -e "$LOCK/holder" ]
  kill -TERM "$WPID"
  sleep 0.3                                      # the signal lands inside the window
  touch "$gate"
  bwait 60 "$WPID" || rc=$?
  [ "$rc" -eq 143 ] || { cat "$ERR"; echo "rc $rc"; return 1; }
  [ ! -e "$LOCK" ] || { ls -la "$LOCK"; return 1; }
  [ ! -e "$MARK" ]
  b="$(beat_pid)"
  if [ -n "$b" ]; then wait_for 3 eval '! alive '"$b"; fi
}

@test "signal: SIGTERM during release lets it finish, then the caller's trap runs" {
  local order="$BATS_TEST_TMPDIR/order" s="$BATS_TEST_TMPDIR/rel.sh"
  export ORDER="$order"
  lib_script "$s" '
trap '\''echo trap >> "$ORDER"; exit 143'\'' TERM
suite_slot_acquire volk Issue-4 "x"
# the break-lock hook runs mid-release: the signal lands there
_suite_slot_break_release() { kill -TERM "$BASHPID"; echo mid-release >> "$ORDER"; }
suite_slot_release
echo after-release >> "$ORDER"'
  run --separate-stderr bash "$s"
  [ "$status" -eq 143 ] || { echo "rc $status: $stderr"; return 1; }
  [ "$(tr '\n' ' ' < "$order")" = "mid-release trap " ]
  [ ! -e "$LOCK" ]
  [ "$(held_lines)" -eq 1 ]
  # the release line, under this script's own name
  [[ "$(tail -n 1 <<< "$stderr")" =~ ^rel\.sh:\ suite\ slot:\ waited\ [0-9]+s,\ held\ [0-9]+s$ ]]
}

@test "signal: the deferral restores the caller's traps exactly and re-raises each signal once" {
  local s="$BATS_TEST_TMPDIR/defer.sh"
  lib_script "$s" '
trap '\''echo caller-term'\'' TERM
trap '\'''\'' HUP
before="$(trap -p TERM INT HUP)"
_suite_slot_defer_on
_suite_slot_defer_on                 # nested: only the outer pair acts
[ "$(trap -p TERM INT HUP)" != "$before" ]
kill -TERM "$BASHPID"; kill -HUP "$BASHPID"; kill -TERM "$BASHPID"
echo deferred
_suite_slot_defer_off
[ "$(trap -p TERM INT HUP)" != "$before" ]
echo inner-off
_suite_slot_defer_off
[ "$(trap -p TERM INT HUP)" = "$before" ] || { echo "traps: $(trap -p TERM INT HUP)"; exit 9; }
echo done'
  run --separate-stderr bash "$s"
  [ "$status" -eq 0 ] || { echo "rc $status: $output $stderr"; return 1; }
  [ "$output" = "$(printf 'deferred\ninner-off\ncaller-term\ndone')" ]
}

# ---- group-directed signals and the section's children (fix round 2) ----

@test "signal: a group-directed TERM while python3 holds the new suite.lock leaves no orphan" {
  local gate="$BATS_TEST_TMPDIR/mkgate" rc=0
  [ "$(python3 -c 'import os; print(os.name)')" = posix ] \
    || skip "python3 here is a native Windows process: an ignored disposition does not pass to it"
  export DEVAGENT_SUITE_SLOT_MKDIR_GATE="$gate"
  OUT="$BATS_TEST_TMPDIR/out" ERR="$BATS_TEST_TMPDIR/err"
  # the wrapper leads its own process group, so the TERM reaches python3 too
  perl -e 'setpgrp(0, 0); exec @ARGV or die' "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK" \
    </dev/null >"$OUT" 2>"$ERR" 3>&- &
  WPID=$!
  echo "$WPID" >> "$KILL"
  wait_for 10 test -e "$gate.reached"        # python3 has made suite.lock and waits
  [ -d "$LOCK" ]
  [ ! -e "$LOCK/holder" ]
  kill -TERM -- "-$WPID"
  sleep 0.3
  touch "$gate"
  bwait 60 "$WPID" || rc=$?
  [ "$rc" -eq 143 ] || { cat "$ERR"; echo "rc $rc"; return 1; }
  [ ! -e "$LOCK" ] || { ls -la "$LOCK"; cat "$ERR"; return 1; }
  [ ! -e "$MARK" ]
}

@test "signal: a signal the caller ignores stays ignored in the section and its children" {
  local s="$BATS_TEST_TMPDIR/ign.sh"
  lib_script "$s" '
trap '\'''\'' TERM
_suite_slot_defer_on
[ "$(trap -p TERM)" = "trap -- '\'''\'' SIGTERM" ] || { echo "in section: $(trap -p TERM)"; exit 9; }
bash -c '\''kill -TERM $$; echo child-survived'\''
_suite_slot_defer_off
[ "$(trap -p TERM)" = "trap -- '\'''\'' SIGTERM" ] || exit 8
echo done'
  run --separate-stderr bash "$s"
  [ "$status" -eq 0 ] || { echo "rc $status: $output $stderr"; return 1; }
  [ "$output" = "$(printf 'child-survived\ndone')" ]
}

@test "signal: a TERM that reaches release's rmdir does not leave an empty suite.lock" {
  local s="$BATS_TEST_TMPDIR/rmd.sh" stub="$BATS_TEST_TMPDIR/stub" real
  real="$(command -v rmdir)"
  mkdir -p "$stub"
  # an rmdir that the signal reaches first (as a group-directed TERM would)
  printf '#!/bin/sh\nkill -TERM $$\nexec %s "$@"\n' "$real" > "$stub/rmdir"
  chmod +x "$stub/rmdir"
  export STUB="$stub"
  lib_script "$s" '
trap '\''echo trap; exit 143'\'' TERM
suite_slot_acquire volk Issue-4 "x"
PATH="$STUB:$PATH"
suite_slot_release
echo released'
  run --separate-stderr bash "$s"
  [ "$status" -eq 0 ] || { echo "rc $status: $output $stderr"; return 1; }
  [ "$output" = released ]
  [ ! -e "$LOCK" ] || { ls -la "$LOCK"; echo "$stderr"; return 1; }
  [ "$(held_lines)" -eq 1 ]
}
