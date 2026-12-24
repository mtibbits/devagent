#!/usr/bin/env bats
# tests/longrun-sweep.bats — #973: scripts/lib/_longrun_sweep.py, which finds and
# ends the processes a wrapped run leaves, and scripts/lib/runs.sh, which runs it.
#
# Linux only: the sweeper reads /proc. Entries are written by hand here;
# tests/long-run-contain.bats feeds it the wrapper's own. Every "is ended" has a
# control that the process was alive first, and no test asserts a real-clock
# upper bound.

load 'lib/bats-helpers'

ID=0f8fad5b-d9cb-469f-a165-70867728950e
RUN=1700000000-4242

setup() {
  [[ "$OSTYPE" == linux* ]] || skip "the sweeper is Linux only"
  setup_tmp_devagent_home
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/runs.sh"
  FAMILY="$PLUGIN_ROOT/tests/fixtures/watchdog/family.sh"
  WD="$DA_HOME/state/watchdog"
  SD="$WD/$ID"
  F="$BATS_TEST_TMPDIR/family"
  T="tok-$$-$RANDOM$RANDOM"
  mkdir -p "$SD" "$F"
  GONE_PID=""
  PIDS=()
}

teardown() {
  local f p
  for f in "$F"/*.pid "$F".*/*.pid; do
    [ -f "$f" ] || continue
    p="$(cat "$f")"
    kill -KILL "$p" 2>/dev/null || true
  done
  for p in "${PIDS[@]}"; do kill -KILL "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done
  teardown_tmp_devagent_home
}

sweeper() { python3 -I -B "$RUNS_SWEEPER" "$@"; }

# alive <name>... — each of the family's processes is running.
alive() {
  local n
  for n in "$@"; do
    runs_proc_start "$(cat "$F/$n.pid")" && [[ "$RUNS_STATE" != Z ]] \
      || { echo "$n is not running" >&2; return 1; }
  done
}
# ended <name>... — none of them is.
ended() {
  local n
  for n in "$@"; do
    [ -s "$F/$n.pid" ] || { echo "$n never started" >&2; return 1; }
    ! { runs_proc_start "$(cat "$F/$n.pid")" && [[ "$RUNS_STATE" != Z ]]; } \
      || { echo "$n is still running" >&2; return 1; }
  done
}

wait_for() {
  local end=$((SECONDS + 60))
  until "$@"; do
    [ "$SECONDS" -lt "$end" ] || { echo "timed out waiting for: $*" >&2; return 1; }
    sleep 0.05
  done
}

# family <word>... — the fixture as a run that lists token $T; waits for it to
# come up when the words end in stay, and for it to end otherwise.
family() {
  env DEVAGENT_RUN_TOKEN="$T" setsid bash "$FAMILY" "$F" "$@" > "$F/out" 2>&1 3>&- < /dev/null &
  FAMILY_PID=$!
  PIDS+=("$FAMILY_PID")
  if [[ "${*: -1}" == stay ]]; then wait_for test -e "$F/up"; else wait "$FAMILY_PID" || true; fi
}

# gone_pid — sets GONE_PID to the PID of a process that has ended.
gone_pid() { true & GONE_PID=$!; wait "$GONE_PID"; }

# live_wrapper — sets LIVE_PID and LIVE_START to a process that stands for one.
live_wrapper() {
  sleep 120 > /dev/null 2>&1 3>&- &
  LIVE_PID=$!
  PIDS+=("$LIVE_PID")
  runs_proc_start "$LIVE_PID"
  LIVE_START="$RUNS_START"
}

# entry [<key>=<value> | -<key> | +<line>]... — writes $SD/run.<run>: a dead
# wrapper and no run process, unless changed; -<key> leaves a line out, +<line>
# adds one. Sets E.
entry() {
  local a k run="$RUN"
  local -A v
  runs_boot_id
  [ -n "$GONE_PID" ] || gone_pid
  v=([session]="$ID" [project]=p [issue]=Issue-1 [token]="$T" [boot]="$RUNS_BOOT"
     [wrapper_pid]="$GONE_PID" [wrapper_start]=1 [log]="$WD/logs/x.log" [cmd]="sleep 1")
  local -a extra=()
  for a in "$@"; do
    case "$a" in
      run=*) run="${a#*=}" ;;
      +*) extra+=("${a#+}") ;;
      -*) v["${a#-}"]="" ;;
      *) v["${a%%=*}"]="${a#*=}" ;;
    esac
  done
  E="$SD/run.$run"
  {
    echo v1
    echo "run=$run"
    for k in session project issue token boot wrapper_pid wrapper_start log cmd run_pid run_start; do
      [ -z "${v[$k]:-}" ] || printf '%s=%s\n' "$k" "${v[$k]}"
    done
    for a in "${extra[@]+"${extra[@]}"}"; do printf '%s\n' "$a"; done
  } > "$E"
}

fire() { sweeper fire "$SD" "$ID" p Issue-1 "$@"; }

@test "scan: a child, a grandchild in its own session and an orphan that list the token are found; a process listing a longer token is not" {
  family child own orphan stay
  local other
  env DEVAGENT_RUN_TOKEN="${T}x a$T" sleep 120 > /dev/null 2>&1 3>&- < /dev/null &
  other=$!
  PIDS+=("$other")
  alive child own orphan run
  entry
  run fire --grace-ms 1000
  [ "$status" -eq 0 ]
  [[ "$output" == "entry"$'\t'"killed"$'\t'"$RUN"$'\t'* ]] || { echo "$output" >&2; false; }
  ended child own orphan run
  kill -0 "$other"
}

@test "sweep: a carrier gets TERM, a TERM-ignoring one is killed after the grace, and the entry is removed" {
  family echo ignore stay
  alive ignore run
  entry
  run fire --grace-ms 400
  [ "$status" -eq 0 ]
  [[ "$output" == *killed* ]]
  ended ignore run
  grep -qx 'told to stop' "$F/out"
  [ ! -e "$E" ]
}

@test "sweep: a carrier that forks when signalled leaves no survivor" {
  family refork
  wait_for test -e "$F/ready"
  alive refork
  entry
  run fire --grace-ms 1000
  [ "$status" -eq 0 ]
  [[ "$output" == "entry"$'\t'"killed"$'\t'* ]]
  [ -s "$F/again.pid" ]          # the replacement did start
  ended refork again
}

@test "sweep: a recorded PID that now has another start time is reused and survives" {
  live_wrapper
  entry "run_pid=$LIVE_PID" "run_start=$((LIVE_START + 1))"
  run fire
  [ "$status" -eq 0 ]
  [[ "$output" == "entry"$'\t'"reused"$'\t'* ]] || { echo "$output" >&2; false; }
  kill -0 "$LIVE_PID"
  [ ! -e "$E" ]
}

@test "sweep: a run process that is live but lists no token is a survivor and is not signalled" {
  live_wrapper
  entry "run_pid=$LIVE_PID" "run_start=$LIVE_START"
  run fire --grace-ms 100
  [ "$status" -eq 0 ]
  [[ "$output" == "entry"$'\t'"survived"$'\t'*$'\t'"$LIVE_PID"$'\t'"sleep 1" ]] || { echo "$output" >&2; false; }
  kill -0 "$LIVE_PID"
  [ -e "$E" ]
}

@test "sweep: a carrier with no entry in this registry is never signalled" {
  family child stay
  entry token=another-token
  run fire
  [ "$status" -eq 0 ]
  [[ "$output" == "entry"$'\t'"gone"$'\t'* ]]
  alive child run
}

@test "sweep: with kills failing the entry stays and watch exits 4" {
  family child
  alive child
  entry "run_pid=$FAMILY_PID" run_start=1
  run sweeper watch "$E" --grace-ms 100 --bound-ms 300 --test-kill-fails
  [ "$status" -eq 4 ]
  [ -e "$E" ]
  grep -qx "survived $(cat "$F/child.pid") sleep" "$SD/left.$RUN"
  alive child
  # the control: without the seam the same entry is swept
  run sweeper watch "$E"
  [ "$status" -eq 3 ]
  ended child
  [ ! -e "$E" ]
}

@test "sweep: the bound stops a sweep of TERM-ignoring carriers and names them survivors" {
  family ignore stay
  entry
  run fire --grace-ms 5000 --bound-ms 300
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "entry"$'\t'"survived"$'\t'* ]] || { echo "$output" >&2; false; }
  [[ "${lines[0]}" == *"$(cat "$F/ignore.pid")"* ]]
  [ "${lines[1]}" = timeout ]
  alive ignore
  [ -e "$E" ]
}

@test "entry: each broken rule makes it invalid with its reason, and its carriers survive" {
  family child stay
  local -a cases=(
    "bad-wrapper_pid|wrapper_pid=12x" "bad-wrapper_pid|wrapper_pid=99999999"
    "bad-token|token=a;b" "bad-token|token=a b"
    "missing-issue|-issue" "missing-session|-session"
    "duplicate-key|+issue=Issue-1" "missing-run_start|run_pid=5"
    "bad-run_pid|run_pid=abc" "session-mismatch|session=7c9e6679-7425-40de-944b-e07fc1f90ae7"
    "bad-log|+log=a"$'\t'"b")
  local c
  for c in "${cases[@]}"; do
    entry "${c#*|}"
    run fire
    [ "$status" -eq 0 ]
    [ "$output" = "invalid"$'\t'"run.$RUN"$'\t'"${c%%|*}" ] || { echo "$c: $output" >&2; false; }
    [ -e "$E" ]
  done
  entry; sed -i 1s/v1/v2/ "$E"
  run fire
  [ "$output" = "invalid"$'\t'"run.$RUN"$'\t'version ]
  entry; head -c 20000 /dev/zero | tr '\0' x >> "$E"
  run fire
  [ "$output" = "invalid"$'\t'"run.$RUN"$'\t'too-large ]
  rm -f "$E"; entry; mv "$E" "$SD/run.x"
  run fire
  [ "$output" = "invalid"$'\t'run.x$'\t'bad-name ]
  alive child run
  # the control: a valid entry with this token does end them
  rm -f "$SD/run.x"; entry
  run fire
  [[ "$output" == *killed* ]]
  ended child run
}

@test "entry: a cmd with a cut UTF-8 character and a log path with a non-ASCII directory are valid under LC_ALL=C, and the output is UTF-8" {
  entry "log=/home/zoé/x.log" "cmd=echo caf"$'\xc3'
  run env LC_ALL=C LANG=C python3 -I -B "$RUNS_SWEEPER" list "$WD"
  [ "$status" -eq 0 ]
  [ "$output" = "gone"$'\t'"$ID"$'\t'p$'\t'Issue-1$'\t'"$RUN"$'\t'-$'\t'"/home/zoé/x.log" ] || { echo "$output" >&2; false; }
  run env LC_ALL=C LANG=C python3 -I -B "$RUNS_SWEEPER" fire "$SD" "$ID" p Issue-1
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\t'"echo caf"$'\xef\xbf\xbd' ]]
}

@test "outcome: a live wrapper's entry is not-started without run_pid, reused with another start time, gone with no such process" {
  live_wrapper
  entry "wrapper_pid=$LIVE_PID" "wrapper_start=$LIVE_START"
  run fire
  [[ "$output" == "entry"$'\t'"not-started"$'\t'* ]] || { echo "$output" >&2; false; }
  [ -e "$E" ]
  entry "wrapper_pid=$LIVE_PID" "wrapper_start=$LIVE_START" "run_pid=$$" run_start=1
  run fire
  [[ "$output" == "entry"$'\t'"reused"$'\t'* ]]
  entry "wrapper_pid=$LIVE_PID" "wrapper_start=$LIVE_START" "run_pid=$GONE_PID" run_start=1
  run fire
  [[ "$output" == "entry"$'\t'"gone"$'\t'* ]]
}

@test "fire: another issue's and another project's entries are counted, not swept" {
  family child stay
  entry issue=Issue-12
  run fire
  [ "$output" = other$'\t'1 ]
  entry project=q
  run fire
  [ "$output" = other$'\t'1 ]
  [ -e "$E" ]
  alive child run
}

@test "watch: when the run exits, a grandchild in its own session is ended, left.<run> names it, exit 3" {
  family own stay
  runs_proc_start "$FAMILY_PID"
  entry "run_pid=$FAMILY_PID" "run_start=$RUNS_START"
  python3 -I -B "$RUNS_SWEEPER" watch "$E" 3>&- &   # not the function: $! must be the sweeper
  local w=$! rc=0
  sleep 0.5
  alive own run                       # it waits for the run
  : > "$F/go"
  wait "$w" || rc=$?
  [ "$rc" -eq 3 ]
  ended own
  [ "$(cat "$SD/left.$RUN")" = "ended $(cat "$F/own.pid") sleep" ]
  [ ! -e "$E" ]
}

@test "watch: nothing left behind exits 0, writes no left file and removes the entry" {
  gone_pid
  entry "run_pid=$GONE_PID" run_start=1
  run sweeper watch "$E"
  [ "$status" -eq 0 ]
  [ ! -e "$E" ]
  [ ! -e "$SD/left.$RUN" ]
  run sweeper watch "$E"
  [ "$status" -eq 0 ]
}

@test "watch: TERM takes the fast path; a second TERM does not extend it" {
  family ignore stay
  runs_proc_start "$FAMILY_PID"
  entry "run_pid=$FAMILY_PID" "run_start=$RUNS_START"
  # The normal grace is longer than the whole test may take: only the fast
  # path can end a carrier that ignores TERM.
  python3 -I -B "$RUNS_SWEEPER" watch "$E" --grace-ms 900000 --bound-ms 990000 --fast-grace-ms 300 --fast-bound-ms 20000 3>&- &   # not the function: $! must be the sweeper
  local w=$! rc=0
  sleep 0.5
  for _ in 1 2 3; do kill -TERM "$w" 2>/dev/null || true; sleep 0.1; done
  wait "$w" || rc=$?
  [ "$rc" -eq 3 ]
  ended ignore run
}

@test "watch: with no run_pid it waits while the wrapper lives, and exits 5 with the entry kept once the wrapper is dead" {
  live_wrapper
  entry "wrapper_pid=$LIVE_PID" "wrapper_start=$LIVE_START"
  python3 -I -B "$RUNS_SWEEPER" watch "$E" 3>&- &   # not the function: $! must be the sweeper
  local w=$! rc=0
  sleep 2.5
  kill -0 "$w"
  kill "$LIVE_PID"; wait "$LIVE_PID" 2>/dev/null || true
  wait "$w" || rc=$?
  [ "$rc" -eq 5 ]
  [ -e "$E" ]
}

@test "watch: with no run_pid the end of the pipeline it was given ends it, though the wrapper lives" {
  live_wrapper
  gone_pid
  entry "wrapper_pid=$LIVE_PID" "wrapper_start=$LIVE_START"
  run timeout -k 5 60 python3 -I -B "$RUNS_SWEEPER" watch "$E" --pipeline "$GONE_PID:1"
  [ "$status" -eq 0 ]
  [ ! -e "$E" ]
}

@test "watch: a watcher that lists the token itself is skipped with its ancestors" {
  family child
  alive child
  entry "run_pid=$FAMILY_PID" run_start=1
  run env DEVAGENT_RUN_TOKEN="$T" bash -c 'python3 -I -B "$1" watch "$2"; rc=$?; echo "parent alive"; exit "$rc"' _ "$RUNS_SWEEPER" "$E"
  [ "$status" -eq 3 ]
  [ "$output" = "parent alive" ]
  ended child
}

@test "start: a carried token with a live wrapper is nested; with a dead wrapper it is top and that entry is left; another dead wrapper's entry is swept" {
  family child stay
  live_wrapper
  entry "wrapper_pid=$LIVE_PID" "wrapper_start=$LIVE_START"
  run sweeper start "$SD" "$ID" --carried other --carried "$T"
  [ "$status" -eq 0 ]
  [ "$output" = "nested $T" ]
  entry
  run sweeper start "$SD" "$ID" --carried "$T"
  [ "$output" = top ]
  [ -e "$E" ]
  alive child run
  : > "$SD/left.1-1"; touch -d '2 hours ago' "$SD/left.1-1"
  : > "$SD/left.2-2"
  run sweeper start "$SD" "$ID"
  [ "${lines[0]}" = top ]
  [ "${lines[1]}" = "orphans 1 0 0 0" ]
  ended child run
  [ ! -e "$E" ]
  [ ! -e "$SD/left.1-1" ]
  [ -e "$SD/left.2-2" ]
}

@test "list and prunable: a dead wrapper's entry is listed and nothing is signalled; a directory whose entry names a live run is not prunable" {
  family child stay
  runs_proc_start "$FAMILY_PID"
  entry "run_pid=$FAMILY_PID" "run_start=$RUNS_START"
  mkdir -p "$WD/7c9e6679-7425-40de-944b-e07fc1f90ae7"
  run sweeper list "$WD"
  [ "$output" = "gone"$'\t'"$ID"$'\t'p$'\t'Issue-1$'\t'"$RUN"$'\t'"$FAMILY_PID"$'\t'"$WD/logs/x.log" ]
  run sweeper prunable "$SD" "$WD/7c9e6679-7425-40de-944b-e07fc1f90ae7"
  [ "$output" = 1 ]
  alive child run
  # a live wrapper's entry is not listed; an invalid one is, and blocks no prune
  live_wrapper
  entry "wrapper_pid=$LIVE_PID" "wrapper_start=$LIVE_START"
  run sweeper list "$WD"
  [ -z "$output" ]
  entry wrapper_pid=x
  run sweeper list "$WD"
  [ "$output" = "invalid"$'\t'"$ID"$'\t'"run.$RUN"$'\t'bad-wrapper_pid ]
  run sweeper prunable "$SD"
  [ "$output" = 0 ]
}

@test "seams: without the gate variable the three values are ignored" {
  export DEVAGENT_RUNS_GRACE_MS=7 DEVAGENT_RUNS_BOUND_MS=8 DEVAGENT_RUNS_KILL_FAILS=1
  runs_sweep_argv watch x
  [[ " ${RUNS_ARGV[*]} " == *" --grace-ms 2000 --bound-ms 6000 "* ]]
  [[ " ${RUNS_ARGV[*]} " != *test-kill-fails* ]]
  export DEVAGENT_RUNS_TEST_SEAMS=1
  runs_sweep_argv watch x
  [[ " ${RUNS_ARGV[*]} " == *" --grace-ms 7 --bound-ms 8 "*" --test-kill-fails "* ]]
  runs_sweep_argv list x
  [ "${#RUNS_ARGV[@]}" -eq 6 ]
}

@test "usage: a bad verb, option or count exits 2 and signals nothing" {
  local -a bad=("" "bogus" "watch" "watch a b" "fire $SD $ID p" "watch a --now soon" "watch a --grace-ms x" "watch a --nope" "watch a --pipeline 12" "start $SD $ID --carried")
  local b
  for b in "${bad[@]}"; do
    # shellcheck disable=SC2086  # the words are separate arguments
    run sweeper $b
    [ "$status" -eq 2 ] || { echo "'$b': $status $output" >&2; false; }
    [[ "$output" == "_longrun_sweep.py: usage: "* ]]
  done
}

@test "floor: the sweeper parses as Python 3.8 and imports its sibling under -I" {
  run python3 -I -B -c 'import ast,sys; ast.parse(open(sys.argv[1], encoding="utf-8").read(), feature_version=(3, 8))' "$RUNS_SWEEPER"
  [ "$status" -eq 0 ]
  cd /
  run python3 -I -B "$RUNS_SWEEPER" list "$WD"
  [ "$status" -eq 0 ]
}
