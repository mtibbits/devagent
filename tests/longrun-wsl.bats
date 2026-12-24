#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/longrun-wsl.bats — #974: the run sweeper on a Git Bash host, through its
# command line and scripts/lib/runs.sh, with tests/fixtures/watchdog/wsl_stub.py in
# place of wsl.exe. On Linux the host is a seam and a `real` distro runs the real
# in-distro scan on this test's own processes. tests/test_longrun_wsl.py has the
# rules one by one; tests/long-run-wsl-real.bats has a real distro.

load 'lib/bats-helpers'
load 'lib/runs-fixture'   # wait_for alive ended reap_family

ID=0f8fad5b-d9cb-469f-a165-70867728950e
RUN=1700000000-4242
GONE=(wrapper_pid=999999 wrapper_start=1)

setup() {
  setup_tmp_devagent_home
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/runs.sh"
  SD="$DA_HOME/state/watchdog/$ID"
  F="$BATS_TEST_TMPDIR/family"
  STUB="$BATS_TEST_TMPDIR/stub"
  T="$RUN-0123456789ab"
  PIDS=()
  mkdir -p "$SD" "$F" "$STUB"
  export WSL_STUB_DIR="$STUB"
  export DEVAGENT_RUNS_TEST_SEAMS=1 DEVAGENT_RUNS_HOST=gitbash DEVAGENT_RUNS_LXSS=present
  export DEVAGENT_RUNS_WSL_STUB="$PLUGIN_ROOT/tests/fixtures/watchdog/wsl_stub.py"
}

teardown() {
  reap_family ${PIDS[@]+"${PIDS[@]}"}
  teardown_tmp_devagent_home
}

# distro <name> <mode> — one more running distro; <mode> is the stub's.
distro() {
  printf '%s\n' "$1" >> "$STUB/list.bin"
  printf '%s\n' "$2" > "$STUB/${1,,}.mode"
}

# entry [<key>=<value> | -<key>]... — writes a Git Bash entry whose wrapper is gone. Sets E.
entry() {
  local a k
  local -A v=([session]="$ID" [project]=p [issue]=Issue-1 [run]="$RUN" [token]="$T" [host]=gitbash
    [wsl]=present [cmd]="wsl.exe -- make")
  for a in "${GONE[@]}" "$@"; do
    case "$a" in
      -*) unset "v[${a#-}]" ;;
      *) v["${a%%=*}"]="${a#*=}" ;;
    esac
  done
  E="$SD/run.$RUN"
  { echo v1; for k in "${!v[@]}"; do printf '%s=%s\n' "$k" "${v[$k]}"; done; } > "$E"
}

# asked <text> — the stub was called with it.
asked() { [ -f "$STUB/calls.log" ] && grep -qF -- "$1" "$STUB/calls.log"; }

# carrier — a process here that lists the token and ignores HUP and TERM-less ends.
carrier() {
  env DEVAGENT_RUN_TOKEN="$T" setsid bash "$PLUGIN_ROOT/tests/fixtures/watchdog/family.sh" "$F" child stay \
    > "$F/out" 2>&1 3>&- < /dev/null &
  PIDS+=("$!")
  wait_for test -e "$F/up"
  alive child run
}

@test "running: an empty listing, no wsl.exe and wsl=absent each read already gone and start no distro" {
  distro Ubuntu survived
  entry wsl=absent
  run runs_sweep exit "$E" --now normal
  [ "$status" -eq 0 ] || { echo "$output" >&2; false; }
  [ ! -e "$E" ]
  [ ! -e "$STUB/calls.log" ]
  entry
  DEVAGENT_RUNS_WSL_STUB="$STUB/none.py" run runs_sweep exit "$E" --now normal
  [ "$status" -eq 0 ]
  [ ! -e "$E" ]
  [ ! -e "$STUB/calls.log" ]
  : > "$STUB/list.bin"
  entry
  run runs_sweep exit "$E" --now normal
  [ "$status" -eq 0 ]
  [ ! -e "$E" ]
  asked "--list --running --quiet"
  ! asked " -d " || false
}

@test "running: a hung listing and a hung scan stop at their bound, exit 4, and the entry stays" {
  distro Ubuntu hang
  : > "$STUB/list.hang"
  entry
  DEVAGENT_RUNS_WSL_BOUND_MS=1500 run runs_sweep exit "$E" --now normal
  [ "$status" -eq 4 ] || { echo "$status $output" >&2; false; }
  [ -e "$E" ]
  grep -qx 'note the listing timed out' "$SD/left.$RUN"
  rm "$STUB/list.hang"
  DEVAGENT_RUNS_WSL_BOUND_MS=4000 run runs_sweep exit "$E" --now normal
  [ "$status" -eq 4 ]
  [ -e "$E" ]
  asked "-d Ubuntu -u root"
  grep -qx 'note Ubuntu did not answer in time' "$SD/left.$RUN"
}

@test "running: a scan as root that breaks off is a survivor, whatever the default user would say" {
  distro Ubuntu rootcut
  entry
  run runs_sweep exit "$E" --now normal
  [ "$status" -eq 4 ] || { echo "$status $output" >&2; false; }
  [ -e "$E" ]
  [ "$(grep -c -- '-d Ubuntu' "$STUB/calls.log")" -eq 1 ]
}

@test "running: a star in watchdog_wsl_exclude ends the scans: a hung listing is not even asked" {
  distro Ubuntu survived
  : > "$STUB/list.hang"
  printf '[defaults]\nwatchdog_wsl_exclude = ["*"]\n' > "$DA_HOME/config.toml"
  entry
  run runs_sweep exit "$E" --now normal
  [ "$status" -eq 0 ] || { echo "$status $output" >&2; false; }
  [ ! -e "$E" ]
  [ ! -e "$STUB/calls.log" ]
}

@test "running: a scan that fails in one of two distros is a survivor; the other distro's carrier is ended" {
  distro Broken fail
  if runs_linux; then distro Ubuntu real; carrier; else distro Ubuntu killed; fi
  entry
  run runs_sweep exit "$E" --now normal
  [ "$status" -eq 4 ] || { echo "$status $output" >&2; false; }
  [ -e "$E" ]
  grep -q '^ended Ubuntu:[0-9]* ' "$SD/left.$RUN"
  grep -qx 'note scan failed in Broken (it needs python3 and timeout there; watchdog_wsl_exclude leaves a distro out)' "$SD/left.$RUN"
  if runs_linux; then ended child run; fi
}

@test "entry: a hint that starts with - or holds a bad character is invalid" {
  local bad
  distro Ubuntu killed
  for bad in -uroot 'a b' 'a/b' 'a;b' 'é'; do
    entry "wsl_distro=$bad"
    run runs_sweep exit "$E" --now normal
    [ "$status" -eq 5 ] || { echo "$bad: $status $output" >&2; false; }
    [ -e "$E" ]
  done
  [ ! -e "$STUB/calls.log" ]
  entry wsl_distro=Ubuntu
  run runs_sweep exit "$E" --now normal
  [ "$status" -eq 3 ]
}

@test "entry: a Linux sweeper refuses host=gitbash without the seam" {
  runs_linux || skip "the other direction: tests/test_longrun_wsl.py"
  unset DEVAGENT_RUNS_HOST
  distro Ubuntu killed
  entry
  run runs_sweep list "$DA_HOME/state/watchdog"
  [ "$output" = "invalid"$'\t'"$ID"$'\t'"run.$RUN"$'\t'foreign-host ] || { echo "$output" >&2; false; }
  run runs_sweep fire "$SD" "$ID" p Issue-1
  [ "$output" = "invalid"$'\t'"run.$RUN"$'\t'foreign-host ]
  [ -e "$E" ]
  [ ! -e "$STUB/calls.log" ]
}

@test "seams: without the gate the six values are ignored" {
  local plain
  unset DEVAGENT_RUNS_TEST_SEAMS DEVAGENT_RUNS_HOST DEVAGENT_RUNS_LXSS DEVAGENT_RUNS_WSL_STUB
  runs_sweep_argv list x
  plain="${RUNS_ARGV[*]}"
  export DEVAGENT_RUNS_WSL_STUB=C:/s.py DEVAGENT_RUNS_LXSS=absent DEVAGENT_RUNS_HOST=gitbash \
    DEVAGENT_RUNS_WSL_BOUND_MS=5 DEVAGENT_RUNS_GUARD_IDLE=1 DEVAGENT_RUNS_PID_WAIT_MS=6
  runs_sweep_argv list x
  [ "${RUNS_ARGV[*]}" = "$plain" ]
  export DEVAGENT_RUNS_TEST_SEAMS=1
  runs_sweep_argv list x
  # the sixth, DEVAGENT_RUNS_PID_WAIT_MS, is read by the wrapper
  [ "${RUNS_ARGV[*]}" = "$plain --wsl-bound-ms 5 --test-wsl-stub C:/s.py --test-lxss absent --test-host gitbash --test-guard-idle" ] ||
    { echo "${RUNS_ARGV[*]}" >&2; false; }
}

@test "floor: both files parse as Python 3.8" {
  local f
  for f in _longrun_sweep.py _longrun_wsl.py; do
    run python3 -I -B -c 'import ast,sys; ast.parse(sys.stdin.buffer.read().decode(), feature_version=(3, 8))' \
      < "$PLUGIN_ROOT/scripts/lib/$f"
    [ "$status" -eq 0 ] || { echo "$f: $output" >&2; false; }
  done
}

@test "excluded: exit, start, guard and fire each leave an excluded distro unasked" {
  local verb
  printf '[defaults]\nwatchdog_wsl_exclude = ["UBUNTU"]\n' > "$DA_HOME/config.toml"
  distro Ubuntu killed
  distro Debian killed
  echo "999999 1" > "$BATS_TEST_TMPDIR/pid"
  for verb in exit start guard fire; do
    rm -f "$STUB/calls.log"
    entry
    case "$verb" in
      exit) run runs_sweep exit "$E" --now normal; [ "$status" -eq 3 ] ;;
      start) run runs_sweep start "$SD" "$ID"; [[ "$output" == *"orphans 1 0 0 0" ]] ;;
      guard) run runs_sweep guard "$E" --wrapper 999999:1 --pid-file "$BATS_TEST_TMPDIR/pid"; [ "$status" -eq 0 ] ;;
      fire) run runs_sweep fire "$SD" "$ID" p Issue-1; [[ "$output" == "wsl"$'\t'"killed"$'\t'* && "$output" == *"excluded=1"* ]] ;;
    esac || { echo "$verb: $status $output" >&2; false; }
    asked "-d Debian" || { echo "$verb asked no distro" >&2; false; }
    ! asked "-d Ubuntu" || { echo "$verb asked the excluded distro" >&2; false; }
    [ ! -e "$E" ] || { echo "$verb kept the entry" >&2; false; }
  done
}

@test "excluded: a scanning verb without --config is refused" {
  local -a words
  distro Ubuntu killed
  entry
  for verb in "exit $E --now normal" "start $SD $ID" "fire $SD $ID p Issue-1" "guard $E --wrapper 1:1 --pid-file x"; do
    read -r -a words <<<"$verb"
    run python3 -I -B "$RUNS_SWEEPER" "${words[@]}" --test-host gitbash
    [ "$status" -eq 2 ] || { echo "$verb: $status $output" >&2; false; }
    [[ "$output" == *"needs --config"* ]]
  done
  [ -e "$E" ]
  [ ! -e "$STUB/calls.log" ]
}
