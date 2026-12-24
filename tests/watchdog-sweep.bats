#!/usr/bin/env bats
# tests/watchdog-sweep.bats — #973: `watchdog.sh fire` ends the wrapped runs that
# a killed session left, and says in STUCK, in the detail and in its exit code
# what came of each.
#
# Linux only. The runs are started by the real wrapper; an entry is written by hand
# only where no wrapper would write it. Every "is ended" and "survives" has a
# control that the process was alive first, and no test asserts a real-clock
# upper bound.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'   # _lib _question_stuck _native _lines _field NF
load 'lib/notify-lock'
load 'lib/fire-fixture'   # ID WATCHDOG fire_* _stalled _fire _reason _detail _row

setup_file() { fire_setup_file; }
setup() {
  [[ "$OSTYPE" == linux* ]] || skip "runs are contained and swept on Linux only"
  fire_setup
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/runs.sh"
  L="$PLUGIN_ROOT/libexec/long-run.sh"
  FAMILY="$PLUGIN_ROOT/tests/fixtures/watchdog/family.sh"
  F="$BATS_TEST_TMPDIR/family"
  T="tok-$$-$RANDOM$RANDOM"
  mkdir -p "$F" "$WDD"
  PIDS=()
}
teardown() {
  local f p
  for f in "$BATS_TEST_TMPDIR"/family*/*.pid; do
    [ -f "$f" ] || continue
    kill -KILL "$(cat "$f")" 2>/dev/null || true
  done
  for p in ${PIDS[@]+"${PIDS[@]}"}; do kill -KILL "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done
  fire_teardown
}

wait_for() {
  local end=$((SECONDS + 60))
  until "$@"; do
    [ "$SECONDS" -lt "$end" ] || { echo "timed out waiting for: $*" >&2; return 1; }
    sleep 0.05
  done
}
running() { runs_proc_start "$1" && [[ "$RUNS_STATE" != Z ]]; }
alive() {
  local n
  for n in "$@"; do running "$(cat "$F/$n.pid")" || { echo "$n is not running" >&2; return 1; }; done
}
ended() {
  local n
  for n in "$@"; do
    [ -s "$F/$n.pid" ] || { echo "$n never started" >&2; return 1; }
    ! running "$(cat "$F/$n.pid")" || { echo "$n is still running" >&2; return 1; }
  done
}

# wrapped [<NAME=value>]... <command>... — a run of session $ID for p Issue-1 in
# the background; WPID is its wrapper.
wrapped() {
  local -a pins=()
  while [[ "$1" == *=* ]]; do pins+=("$1"); shift; done
  env DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" DEVAGENT_ACTIVE_PROJECT=p \
    DEVAGENT_ACTIVE_ISSUE=Issue-1 "${pins[@]}" bash "$L" --merge -- "$@" > /dev/null 2>&1 3>&- < /dev/null &
  WPID=$!
  PIDS+=("$WPID")
}
# family <word>... — that, running family.sh until it is told to stop.
family() { wrapped bash "$FAMILY" "$F" "$@" stay; wait_for test -e "$F/up"; }

# lone — a wrapped run of exactly one process, for the tests that count survivors
# (family.sh starts a short-lived sleep ten times a second).
lone() {
  wrapped bash -c 'echo "$$" > "$1/run.pid"; : > "$1/up"; exec sleep 120' _ "$F"
  wait_for test -e "$F/up"
  wait_for grep -qx sleep "/proc/$(cat "$F/run.pid")/comm"
}

# carrier [<token>] — a process that lists <token> (default $T) and no wrapper: PID.
carrier() {
  env DEVAGENT_RUN_TOKEN="${1:-$T}" sleep 120 > /dev/null 2>&1 3>&- < /dev/null &
  PID=$!
  PIDS+=("$PID")
  wait_for carries "$PID"
}
carries() { grep -qz '^DEVAGENT_RUN_TOKEN=tok-' "/proc/$1/environ" 2>/dev/null && [ "$(cat "/proc/$1/comm")" = sleep ]; }
# entry <run> [<key>=<value> | -<key>]... — an entry by hand: a dead wrapper, token
# $T, no run process, unless changed; -<key> leaves a line out.
entry() {
  local run="$1" a k gone
  local -A v
  shift
  true & gone=$!
  wait "$gone"
  runs_boot_id
  v=([session]="$ID" [project]=p [issue]=Issue-1 [run]="$run" [token]="$T" [boot]="$RUNS_BOOT"
     [wrapper_pid]="$gone" [wrapper_start]=1 [cmd]="sleep 120")
  for a in "$@"; do
    case "$a" in
      -*) unset "v[${a#-}]" ;;
      *) v["${a%%=*}"]="${a#*=}" ;;
    esac
  done
  { echo v1; for k in "${!v[@]}"; do printf '%s=%s\n' "$k" "${v[$k]}"; done; } > "$WDD/run.$run"
}

no_entry() { ! runs_any "$WDD" || { echo "an entry remains" >&2; return 1; }; }
# is <status> — fire's exit code, with its output when it is another.
is() { [ "$status" -eq "$1" ] || { echo "rc=$status out=$output err=$stderr" >&2; cat "$D/STUCK" >&2; return 1; }; }
stuck_has() { grep -qxF -- "$1" "$D/STUCK" || { echo "no line: $1" >&2; cat "$D/STUCK" >&2; return 1; }; }
stuck_like() { grep -qxE -- "$1" "$D/STUCK" || { echo "no line like: $1" >&2; cat "$D/STUCK" >&2; return 1; }; }
detail_has() { [[ "$(_detail)" == *"$1"* ]] || { echo "detail: $(_detail)" >&2; return 1; }; }
log_has() { grep -qF -- "$1" "$CK" || { echo "not in ## Log: $1" >&2; tail -5 "$CK" >&2; return 1; }; }
ONE_KILLED='Swept runs:  1: 1 killed, 0 already gone, 0 PID reused and left alone, 0 survived'
KILLS_FAIL=(DEVAGENT_RUNS_TEST_SEAMS=1 DEVAGENT_RUNS_KILL_FAILS=1 DEVAGENT_RUNS_GRACE_MS=100 DEVAGENT_RUNS_BOUND_MS=400)

# ---------------------------------------------------------------- What is ended

@test "sweep: fire kills a wrapped run, its orphaned grandchild and one in its own session; STUCK lists it killed; exit 0; no entry" {
  local pid start
  family child orphan own
  _stalled 9 implement
  alive run child orphan own
  running "$WPID"
  pid="$(cat "$F/run.pid")"
  runs_proc_start "$pid"
  start="$RUNS_START"
  _fire
  is 0
  ended run child orphan own
  no_entry
  stuck_has "$ONE_KILLED"
  stuck_has "- killed: pid $pid start $start cmd bash $FAMILY $F child orphan own stay"
  stuck_has 'Leftovers:   none seen'
  detail_has '; swept 1 killed, 0 gone, 0 reused, 0 survived'
  # the block comes before the leftovers
  [ "$(grep -n '^Swept runs:' "$D/STUCK" | cut -d: -f1)" -lt "$(grep -n '^Leftovers:' "$D/STUCK" | cut -d: -f1)" ]
}

@test "sweep: after KILL to the wrapper, fire ends the run" {
  family child
  kill -KILL "$WPID"
  wait "$WPID" || true
  _stalled 9 implement
  alive run child
  _fire
  is 0
  ended run child
  no_entry
  stuck_has "$ONE_KILLED"
}

@test "wrapped bats: fire ends a test's background process" {
  local v
  local -a scrub=()
  cp "$PLUGIN_ROOT/tests/fixtures/watchdog/leftover.bats.txt" "$BATS_TEST_TMPDIR/x.bats"
  while IFS= read -r v; do scrub+=(-u "$v"); done < <(compgen -e | grep '^BATS_')
  wrapped env "${scrub[@]}" "FAMILY_DIR=$F" HOLD=1 bats --tap "$BATS_TEST_TMPDIR/x.bats"
  wait_for test -e "$F/up"
  _stalled 9 implement
  alive leaf
  _fire
  is 0
  ended leaf
  stuck_has "$ONE_KILLED"
}

# ---------------------------------------------------------------- What is not

@test "identity: an entry whose PID belongs to an unrelated process reads \"PID reused and left alone\" and the process survives" {
  carrier tok-unrelated
  entry 1700000000-1 "run_pid=$PID" run_start=1
  _stalled 9 implement
  _fire
  is 0
  running "$PID"
  stuck_has 'Swept runs:  1: 0 killed, 0 already gone, 1 PID reused and left alone, 0 survived'
  stuck_has "- PID reused and left alone: pid $PID start 1 cmd sleep 120"
  detail_has '; swept 0 killed, 0 gone, 1 reused, 0 survived'
}

@test "identity: a process listing a token that no entry of this project, issue and session names survives" {
  carrier tok-unnamed
  entry 1700000000-1
  _stalled 9 implement
  _fire
  is 0
  running "$PID"
  stuck_has 'Swept runs:  1: 0 killed, 1 already gone, 0 PID reused and left alone, 0 survived'
  stuck_has '- already gone: pid - start - cmd sleep 120'
}

@test "scope: another issue's run and a session whose id shares 35 characters survive; STUCK counts one other run" {
  local mine near="${ID%?}f" other
  F="$BATS_TEST_TMPDIR/family.issue"; mkdir -p "$F"
  wrapped DEVAGENT_ACTIVE_ISSUE=Issue-2 bash "$FAMILY" "$F" stay
  wait_for test -e "$F/up"; mine="$F"
  F="$BATS_TEST_TMPDIR/family.session"; mkdir -p "$F"
  wrapped "CLAUDE_CODE_SESSION_ID=$near" bash "$FAMILY" "$F" stay
  wait_for test -e "$F/up"; other="$F"
  runs_any "$DA_HOME/state/watchdog/$near"
  _stalled 9 implement
  _fire
  is 0
  F="$mine"; alive run
  F="$other"; alive run
  stuck_has 'Swept runs:  0: 0 killed, 0 already gone, 0 PID reused and left alone, 0 survived'
  stuck_has 'Other runs:  1 of this session for other issues, not swept'
  detail_has '; sweep: 1 of other issues'
  [[ "$(_detail)" != *swept* ]]
}

@test "scope: an entry with no issue and one with no session are named \"not swept\" and their runs survive" {
  carrier tok-a; local a="$PID"
  carrier tok-b; local b="$PID"
  entry 1700000000-1 token=tok-a -issue
  entry 1700000000-2 token=tok-b -session
  _stalled 9 implement
  _fire
  is 0
  running "$a"; running "$b"
  stuck_has '- not swept: run.1700000000-1: missing-issue'
  stuck_has '- not swept: run.1700000000-2: missing-session'
  detail_has '; sweep: 2 invalid'
}

@test "scope: a malformed transcript name exits 2, writes nothing and signals nothing" {
  local before
  family child
  _stalled 9 implement
  before="$(_snap)"
  TR="${TR%.jsonl}x.jsonl"
  _fire
  is 2
  [ "$(_snap)" = "$before" ]
  alive run child
}

@test "validation: a non-numeric PID and a malformed token are named in STUCK and counted in detail; their runs survive; exit 0" {
  carrier
  entry 1700000000-1 "run_pid=${PID}x" run_start=1
  entry 1700000000-2 "token=$T *"
  _stalled 9 implement
  _fire
  is 0
  running "$PID"
  stuck_has '- not swept: run.1700000000-1: bad-run_pid'
  stuck_has '- not swept: run.1700000000-2: bad-token'
  detail_has '; sweep: 2 invalid'
}

# ---------------------------------------------------------------- What is said

@test "detail: STUCK gives outcome, PID, start time and a 500-character command with control characters, cleaned and cut to 200; detail and ## Log hold no command" {
  local long cmd
  printf -v long 'mark\e[31m\nLeftovers:   forged %0480d' 0
  family "$long"
  _question_stuck implement 9
  _stalled 9 implement
  # First with another STUCK, so that ## Log is written; then with none.
  _fire
  is 5
  log_has '; swept 1 killed, 0 gone, 0 reused, 0 survived'
  ! grep -q 'mark' "$CK" || false
  [[ "$(_detail)" != *mark* ]]
  F="$F.2"; mkdir -p "$F"
  _reset
  family "$long"
  _stalled 9 implement
  _fire
  is 0
  stuck_like "- killed: pid $(cat "$F/run.pid") start [0-9]+ cmd bash .*"
  cmd="$(sed -n 's/^- killed: pid [0-9]* start [0-9]* cmd //p' "$D/STUCK")"
  [ "${#cmd}" -eq 200 ]
  [[ "$cmd" == "bash $FAMILY $F mark"* || "${#F}" -gt 120 ]]
  [[ "$cmd" != *[[:cntrl:]]* ]]
  [ "$(grep -c '^Leftovers:' "$D/STUCK")" -eq 1 ]
  [[ "$(_detail)" != *mark* && "$(_detail)" != *family.sh* ]]
}

@test "survivor: with kills failing STUCK names the survivor, detail gives its PID, the entry stays, exit 4" {
  lone
  local pid; pid="$(cat "$F/run.pid")"
  _stalled 9 implement
  FENV=("${KILLS_FAIL[@]}")
  _fire
  is 4
  alive run
  runs_any "$WDD"
  stuck_like "- survived: pid $pid start [0-9]+ still running $pid cmd bash -c .*"
  detail_has "; swept 0 killed, 0 gone, 0 reused, 1 survived (pids $pid)"
  [ "$(_lines)" -eq 1 ]
  [ "$(_row 9)" = '!' ]
}

@test "survivor: a sweep out of time stops at its bound; STUCK and the line are written; exit 4" {
  family ignore
  # the wrapper and its helper would finish the job after fire has given up
  pkill -KILL -f "_longrun_sweep.py watch $WDD/run."
  kill -KILL "$WPID"
  _stalled 9 implement
  FENV=(DEVAGENT_RUNS_TEST_SEAMS=1 DEVAGENT_RUNS_GRACE_MS=5000 DEVAGENT_RUNS_BOUND_MS=300)
  _fire
  is 4
  alive ignore
  stuck_has 'Swept runs:  1: 0 killed, 0 already gone, 0 PID reused and left alone, 1 survived; the sweep ran out of time'
  detail_has ', out of time'
  [ "$(_lines)" -eq 1 ]
}

@test "precedence: another STUCK with a survivor exits 5, with the counts and PIDs in detail and ## Log" {
  local before
  lone
  _stalled 9 implement
  _question_stuck implement 9
  before="$(sha256sum "$D/STUCK")"
  FENV=("${KILLS_FAIL[@]}")
  _fire
  is 5
  [ "$(sha256sum "$D/STUCK")" = "$before" ]
  detail_has "; swept 0 killed, 0 gone, 0 reused, 1 survived (pids $(cat "$F/run.pid"))"
  log_has "(kind question); swept 0 killed, 0 gone, 0 reused, 1 survived (pids $(cat "$F/run.pid"))"
}

@test "precedence: a failed append with a survivor exits 3" {
  family
  _stalled 9 implement
  mkdir "$(NF)"
  FENV=("${KILLS_FAIL[@]}")
  _fire
  is 3
  [ "$(stuck_kind "$D")" = watchdog ]
}

@test "re-run: fire on its own STUCK sweeps again, leaves STUCK byte-identical and reports in detail and ## Log" {
  local before
  _stalled 9 implement
  _fire
  is 0
  before="$(sha256sum "$D/STUCK")"
  ! grep -q 're-run' "$CK" || false
  # with nothing to sweep a re-run logs nothing
  _fire
  is 0
  ! grep -q 're-run' "$CK" || false
  family child
  _old "$TR" "$WDD"/*
  _fire
  is 0
  ended run child
  [ "$(sha256sum "$D/STUCK")" = "$before" ]
  detail_has 're-run: STUCK kept'
  detail_has '; swept 1 killed, 0 gone, 0 reused, 0 survived'
  log_has "killed by the launcher's watchdog: re-run; swept 1 killed, 0 gone, 0 reused, 0 survived"
}

# ---------------------------------------------------------------- The logs

@test "leftover: a run with a session but no issue that still writes is named; the swept run's log and its nested wrapper's log are not" {
  local logs="$DA_HOME/state/watchdog/logs" tick loose
  tick='echo "$$" > "$1.tmp"; mv "$1.tmp" "$1"; for i in $(seq 400); do echo x; sleep 0.2; done'
  wrapped DEVAGENT_ACTIVE_ISSUE= bash -c "$tick" _ "$F/loose.pid"
  wait_for test -e "$F/loose.pid"
  loose="$(compgen -G "$logs/$ID.*-$WPID.log")"
  wrapped bash "$L" --merge -- bash -c "$tick" _ "$F/nested.pid"
  wait_for test -e "$F/nested.pid"
  [ "$(compgen -G "$logs/$ID.*.log" | wc -l)" -eq 3 ]
  _stalled 9 implement
  _fire
  is 0
  alive loose
  ended nested
  stuck_has "$ONE_KILLED"
  [ "$(grep -c '^- wrapped run still writing: ' "$D/STUCK")" -eq 1 ]
  stuck_has "- wrapped run still writing: $loose"
}

@test "leftover: a wrapper that logs its end between the two looks at the logs is not named" {
  family
  _stalled 9 implement
  # Stopped, the wrapper cannot log its end until a second after its run is gone:
  # after the first look, well before the second (WD_FIRE_SETTLE).
  kill -STOP "$WPID"
  ( wait_for ended run; sleep 1; kill -CONT "$WPID" ) > /dev/null 2>&1 3>&- &
  PIDS+=("$!")
  _fire
  is 0
  grep -q '^\[long-run\] end ' "$DA_HOME/state/watchdog/logs/$ID".*.log
  stuck_has "$ONE_KILLED"
  stuck_has 'Leftovers:   none seen'
}

@test "leftover: a survivor that still writes is named as a survivor only" {
  wrapped bash -c 'echo "$$" > "$1/run.pid"; : > "$1/up"; while sleep 0.2; do echo x; done' _ "$F"
  wait_for test -e "$F/up"
  _stalled 9 implement
  FENV=("${KILLS_FAIL[@]}")
  _fire
  is 4
  alive run
  stuck_like "- survived: pid $(cat "$F/run.pid") .*"
  stuck_has 'Leftovers:   none seen'
}

@test "not started: a live wrapper's entry with no run_pid is kept, not counted as gone, and its log is still looked at" {
  local logs="$DA_HOME/state/watchdog/logs"
  carrier tok-wrapper
  runs_proc_start "$PID"
  entry 1700000000-1 "wrapper_pid=$PID" "wrapper_start=$RUNS_START"
  mkdir -p "$logs"
  ( for _ in $(seq 300); do echo y >> "$logs/$ID.1700000000-1.log"; sleep 0.2; done ) > /dev/null 2>&1 3>&- &
  PIDS+=("$!")
  wait_for test -s "$logs/$ID.1700000000-1.log"
  _stalled 9 implement
  _fire
  is 0
  [ -e "$WDD/run.1700000000-1" ]
  stuck_has 'Swept runs:  1: 0 killed, 0 already gone, 0 PID reused and left alone, 0 survived, 1 not started'
  stuck_has '- not started: pid - start - cmd sleep 120'
  stuck_has "- wrapped run still writing: $logs/$ID.1700000000-1.log"
  detail_has '; swept 0 killed, 0 gone, 0 reused, 0 survived, 1 not started'
}

@test "open: an ended run whose wrapper still waits on a holder with no token says so, and its growing log is named as a leftover" {
  # the holder keeps the wrapper's pipe and has an empty environment
  wrapped bash -c 'env -i PATH="$PATH" bash -c "for i in \$(seq 400); do echo z; sleep 0.2; done" < /dev/null &
    echo "$!" > "$1/holder.pid"; exec bash "$2" "$1" stay' _ "$F" "$FAMILY"
  wait_for test -e "$F/up"
  _stalled 9 implement
  _fire
  is 0
  ended run
  alive holder
  running "$WPID"
  stuck_like '- killed: pid [0-9]+ start [0-9]+ cmd bash .*; its wrapper is still running'
  stuck_like "- wrapped run still writing: .*/$ID\\.[0-9]+-$WPID\\.log"
}

@test "order: a run that prints when killed leaves the no-progress reason in STUCK" {
  family echo
  _stalled 9 implement
  _fire
  is 0
  grep -q '^told to stop$' "$DA_HOME/state/watchdog/logs/$ID".*.log
  [[ "$(_reason)" == *'no progress within limit=5s'* ]] || { _reason >&2; return 1; }
}

# ---------------------------------------------------------------- When it cannot

@test "sweeper gone: fire says \"sweep failed\", writes STUCK and exits 4" {
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\n[[ " $* " != *"/_longrun_sweep.py fire "* ]] || exit 7\nexec %q "$@"\n' \
    "$(type -P python3)" > "$bin/python3"
  chmod +x "$bin/python3"
  family
  _stalled 9 implement
  FENV=("PATH=$bin:$PATH")
  _fire
  is 4
  alive run
  [ "$(stuck_kind "$D")" = watchdog ]
  detail_has '; sweep failed (exit 7)'
  [ "$(_lines)" -eq 1 ]
}

@test "no entry: STUCK has no \"Swept runs\" line and detail no \"swept\"" {
  _stalled 9 implement
  _fire
  is 0
  ! grep -qE '^(Swept|Other) runs:' "$D/STUCK" || false
  [[ "$(_detail)" != *swe[ep]* ]]
}

@test "stdout unwritable: with a survivor and stdout on /dev/full fire still exits 4" {
  family
  _stalled 9 implement
  run env "${KILLS_FAIL[@]}" bash -c 'bash "$1" fire p Issue-1 --transcript "$2" --reason r > /dev/full 2>/dev/null' _ "$WATCHDOG" "$TR"
  [ "$status" -eq 4 ] || { echo "$status $output" >&2; return 1; }
  [ "$(_lines)" -eq 1 ]
}
