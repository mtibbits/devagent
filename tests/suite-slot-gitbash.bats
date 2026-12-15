#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/suite-slot-gitbash.bats — #1278: the suite slot's wrapper,
# scripts/suite-slot.sh run, under Git Bash as well as Linux. Git Bash is
# where the laptop's single files and tagged set run, and it differs from
# Linux where the slot depends on it: python3 is a native Windows process
# (the mkdir of suite.lock, the beat), the slot directory is a drive-letter
# path, and the beat child must hold no pipe a $( ) caller waits on. The
# fuller legs are in tests/suite-slot.bats and tests/suite-slot-break.bats,
# which run on Linux only.
#
# The seams run at 1 s (POLL 1, BEAT 1, STALE 3), honoured only under
# DEVAGENT_SUITE_SLOT_TEST_SEAMS=1. Each time bound is one-sided, prints its
# measured margin (# margin: on fd 3), and leaves Git Bash headroom: a poll
# there takes about 1.5 s (python3 start-up), so a stale break at STALE 3
# takes about 6 s against about 3 s on Linux. GAP is 10 s: at the default
# (2 x POLL = 2 s) one slow Git Bash poll would restart the stale count. The
# wait bound is 60 s, so a break that never comes fails rather than hangs. Test names are ASCII: a Git
# Bash shell with no UTF-8 locale would drop a non-ASCII name unseen.
#
# Every background process a leg starts (the trace's beat-child lines, and
# through its TERM trap the child's sleep) is killed in teardown, so nothing
# outlives the test.

# shellcheck disable=SC2154,SC2016  # $stderr is set by `run --separate-stderr`; the bash -c bodies expand in the child
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'

TS='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
T=$'\t'
REL_RE='^suite-slot\.sh: suite slot: waited (0|[1-9][0-9]*)s, held (0|[1-9][0-9]*)s$'
OFF_RE='^suite-slot\.sh: suite slot: off \((.+)\); running without it$'
HELD_RE="^held${T}${TS}${T}${TS}${T}(0|[1-9][0-9]*)${T}(0|[1-9][0-9]*)(${T}[^${T}]+){4}\$"
BROKEN_RE="^broken${T}(${TS}|-)${T}${TS}${T}-${T}-(${T}[^${T}]+){5}\$"
FIX_TOKEN=4242.1700000000.7
FIX_WHO='fixproj/Issue-9 (fixture cmd, FixtureEnv, since 2026-12-14T00:00:00Z)'
FIX_REC="fixproj/Issue-9 (fixture cmd, FixtureEnv, since 2026-12-14T00:00:00Z, token $FIX_TOKEN)"

setup() {
  setup_tmp_devagent_home
  SLOT="$BATS_TEST_TMPDIR/slot"
  LOCK="$SLOT/suite.lock"
  LOG="$SLOT/slot.log"
  TRACE="$BATS_TEST_TMPDIR/trace"
  MARK="$BATS_TEST_TMPDIR/ran"
  WRAP="$PLUGIN_ROOT/scripts/suite-slot.sh"
  mkdir -p "$SLOT" "$DA_HOME/src"
  export DEVAGENT_SUITE_SLOT_TEST_SEAMS=1 DEVAGENT_SUITE_SLOT_POLL_SECS=1 \
    DEVAGENT_SUITE_SLOT_BEAT_SECS=1 DEVAGENT_SUITE_SLOT_STALE_POLLS=3 \
    DEVAGENT_SUITE_SLOT_NOTE_SECS=300 DEVAGENT_SUITE_SLOT_TOUCH_SECS=60 \
    DEVAGENT_SUITE_SLOT_GAP_SECS=10 DEVAGENT_SUITE_SLOT_TRACE="$TRACE"
  unset DEVAGENT_SUITE_SLOT_CLOCK_SKEW \
    DEVAGENT_SUITE_SLOT_RECHECK_GATE DEVAGENT_SUITE_SLOT_MKDIR_GATE DEVAGENT_SUITE_SLOT_TOKEN \
    DEVAGENT_ACTIVE_PROJECT DEVAGENT_ACTIVE_ISSUE DEVAGENT_UNATTENDED \
    CLAUDE_CODE_SESSION_ID
  cfg on
}

teardown() {
  local p pids=()
  if [ -f "$TRACE" ]; then
    mapfile -t pids < <(sed -n 's/^beat-child //p' "$TRACE")
  fi
  # TERM first: the beat child's TERM trap kills its sleep, which a KILL
  # would leave running for up to a beat.
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done
  [ "${#pids[@]}" -eq 0 ] || sleep 0.3
  for p in "${pids[@]}"; do kill -9 "$p" 2>/dev/null || true; done
  teardown_tmp_devagent_home
  true
}

# cfg <on|off> [<wait secs>] — volk opts in; `off` leaves suite_slot_dir unset.
# The wait defaults to 60 s, not 7200, so a stale break that never comes fails
# red in bounded time.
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
TOML
}

# now_ms — sets NOW_MS from EPOCHREALTIME (no fork).
now_ms() { local t="${EPOCHREALTIME//[.,]/}"; NOW_MS=$(( t / 1000 )); }

lines() { local n=0; [ -z "$1" ] || n="$(printf '%s\n' "$1" | grep -c '')" || true; echo "$n"; }
kind_lines() { local n=0; [ ! -f "$LOG" ] || n="$(grep -c "^$1$T" "$LOG")" || true; echo "$n"; }
env_field() { printf '%s' "$(uname -s)${WSL_DISTRO_NAME:+/$WSL_DISTRO_NAME}"; }
# poll_at <trace line> — the number of the poll that traced <line>
poll_at() { awk -v w="$1" '/^poll /{p=$2} $0==w{print p; exit}' "$TRACE" 2>/dev/null; }

# dead_fixture — a hand-made holder whose beat was written once and never moves.
dead_fixture() {
  mkdir "$LOCK"
  printf 'token=%s\npid=4242\nenv=FixtureEnv\nproject=fixproj\nissue=Issue-9\ncmd=fixture cmd\nstart=2026-12-14T00:00:00Z\n' \
    "$FIX_TOKEN" > "$LOCK/holder"
  printf '0\n' > "$LOCK/beat"
}

@test "gitbash off: without suite_slot_dir the command runs with its own exit code and one off note" {
  cfg off
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"; exit 7' _ "$MARK"
  [ "$status" -eq 7 ] || { echo "rc $status: $stderr"; return 1; }
  [ -e "$MARK" ]
  [ "$(lines "$stderr")" -eq 1 ]
  [[ "$stderr" =~ $OFF_RE ]]
  [ "${BASH_REMATCH[1]}" = "suite_slot_dir is not set" ]
  [ -z "$(ls -A "$SLOT")" ]
  [ ! -e "$TRACE" ]
}

@test "gitbash hold: the wrapper takes the slot, releases it and logs one held line" {
  local d="$BATS_TEST_TMPDIR" f
  run --separate-stderr env DEVAGENT_ACTIVE_ISSUE=Issue-5 "$WRAP" run --project volk -- \
    bash -c 'cp "$1/holder" "$2/rec"; printf %s "$DEVAGENT_SUITE_SLOT_TOKEN" > "$2/tok"' _ "$LOCK" "$d"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  # during: the holder record names this run, and the command's token is the record's
  grep -qx 'project=volk' "$d/rec"
  grep -qx 'issue=Issue-5' "$d/rec"
  grep -qx "env=$(env_field)" "$d/rec"
  grep -Eqx "start=$TS" "$d/rec"
  [ "$(sed -n 's/^token=//p' "$d/rec")" = "$(cat "$d/tok")" ]
  [[ "$(cat "$d/tok")" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
  # after: the slot is gone, one held line, and the release line is stderr's only line
  [ ! -e "$LOCK" ]
  [ "$(grep -c '' "$LOG")" -eq 1 ]
  [[ "$(cat "$LOG")" =~ $HELD_RE ]] || { cat "$LOG"; return 1; }
  IFS="$T" read -r -a f < "$LOG"
  [ "${f[5]}" = volk ]
  [ "${f[6]}" = Issue-5 ]
  [ "${f[8]}" = "$(env_field)" ]
  [ "$(lines "$stderr")" -eq 1 ]
  [[ "$stderr" =~ $REL_RE ]] || { echo "$stderr"; return 1; }
}

@test "gitbash fd: out=\$(wrapper) returns under 5 s after the command SIGKILLs the wrapper" {
  local t0 out el
  # BEAT 30: the beat child outlives the wrapper by up to 30 s, so a return
  # under 5 s shows it holds no pipe of the caller's (U3).
  export DEVAGENT_SUITE_SLOT_BEAT_SECS=30
  now_ms; t0=$NOW_MS
  out="$("$WRAP" run --project volk -- bash -c 'echo hi; kill -9 $PPID' 2>/dev/null)" || true
  now_ms; el=$(( NOW_MS - t0 ))
  echo "# margin: $el ms of 5000" >&3
  [ "$out" = hi ]
  [ "$el" -lt 5000 ]
  [ -d "$LOCK" ]                       # SIGKILL leaves the slot held
  [ "$(grep -c '^beat-child ' "$TRACE")" -eq 1 ]
}

@test "gitbash reentrancy: a wrapper inside a wrapper takes the slot once" {
  run --separate-stderr "$WRAP" run --project volk -- "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ -e "$MARK" ]
  [ "$(kind_lines held)" -eq 1 ]
  [ "$(grep -c 'suite slot:' <<< "$stderr")" -eq 1 ]
  [[ "$stderr" =~ $REL_RE ]]
  [ "$(grep -c '^beat-child ' "$TRACE")" -eq 1 ]
  [ ! -e "$LOCK" ]
}

@test "gitbash busy: suite_slot_wait_secs = 0 refuses with 75 at once, nothing run" {
  local t0 el
  cfg on 0
  dead_fixture
  now_ms; t0=$NOW_MS
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  now_ms; el=$(( NOW_MS - t0 ))
  echo "# margin: $el ms of 10000" >&3
  [ "$status" -eq 75 ] || { echo "rc $status: $stderr"; return 1; }
  [ "$el" -lt 10000 ]
  [[ "$stderr" == *"SUITE SLOT BUSY — $LOCK is held by $FIX_WHO; gave up after 0s (suite_slot_wait_secs = 0). Nothing was run or written."* ]] \
    || { echo "$stderr"; return 1; }
  [[ "$stderr" != *"suite slot: waiting"* ]]
  [ ! -e "$MARK" ]
  [ ! -e "$LOG" ]
  [ "$(sed -n 's/^token=//p' "$LOCK/holder")" = "$FIX_TOKEN" ]
}

@test "gitbash stale: a holder whose beat never moves is broken and the waiter runs" {
  local t0 el f
  dead_fixture
  now_ms; t0=$NOW_MS
  run --separate-stderr "$WRAP" run --project volk -- bash -c 'touch "$1"' _ "$MARK"
  now_ms; el=$(( NOW_MS - t0 ))
  echo "# margin: $el ms of 30000" >&3
  [ "$status" -eq 0 ] || { echo "rc $status: $stderr"; return 1; }
  [ "$el" -lt 30000 ]
  [ -e "$MARK" ]
  grep -qxF "suite-slot.sh: suite slot: broke a stale slot held by $FIX_REC: its beat did not move for 3 polls" <<< "$stderr" \
    || { echo "$stderr"; return 1; }
  [ "$(grep -c '' "$LOG")" -eq 2 ]
  [[ "$(sed -n 1p "$LOG")" =~ $BROKEN_RE ]] || { cat "$LOG"; return 1; }
  [[ "$(sed -n 2p "$LOG")" =~ $HELD_RE ]] || { cat "$LOG"; return 1; }
  IFS="$T" read -r -a f < "$LOG"
  [ "${f[5]}" = fixproj ]
  [ "${f[9]}" = "$(env_field)" ]
  [ "$(poll_at 'break done')" -ge 4 ]
  [ ! -e "$LOCK" ]
  [ ! -e "$LOCK.break" ]
}
