#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/watchdog-sweep-wsl.bats — #974: `watchdog.sh fire` ends what a killed
# session's Git Bash runs left inside WSL, and says so in STUCK, in the detail and
# in its exit code. With tests/fixtures/watchdog/wsl_stub.py in place of wsl.exe; on
# Linux the host is a seam and a `real` distro scans this test's own processes.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'   # _lib _native _lines _field NF
load 'lib/notify-lock'
load 'lib/fire-fixture'   # ID WATCHDOG fire_* _stalled _fire _detail
load 'lib/runs-fixture'   # wait_for alive ended reap_family

RUN=1700000000-4242

setup_file() { fire_setup_file; }
setup() {
  fire_setup
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/runs.sh"
  F="$BATS_TEST_TMPDIR/family"
  STUB="$BATS_TEST_TMPDIR/stub"
  GO="$BATS_TEST_TMPDIR/go"
  LOGS="$DA_HOME/state/watchdog/logs"
  PIDS=()
  mkdir -p "$F" "$STUB" "$WDD" "$LOGS"
  export WSL_STUB_DIR="$STUB"
  FENV=(DEVAGENT_RUNS_TEST_SEAMS=1 DEVAGENT_RUNS_HOST=gitbash DEVAGENT_RUNS_LXSS=present
        "DEVAGENT_RUNS_WSL_STUB=$PLUGIN_ROOT/tests/fixtures/watchdog/wsl_stub.py")
}
teardown() {
  : > "$GO"
  reap_family ${PIDS[@]+"${PIDS[@]}"}
  fire_teardown
}

# distro <name> <mode> — one more running distro; <mode> is the stub's.
distro() {
  printf '%s\n' "$1" >> "$STUB/list.bin"
  printf '%s\n' "$2" > "$STUB/${1,,}.mode"
}
asked() { [ -f "$STUB/calls.log" ] && grep -qF -- "$1" "$STUB/calls.log"; }

# entry <run> [<key>=<value> | -<key>]... — a Git Bash entry whose wrapper is gone.
entry() {
  local run="$1" a k
  shift
  local -A v=([session]="$ID" [project]=p [issue]=Issue-1 [run]="$run" [token]="$run-0123456789ab"
    [host]=gitbash [wsl]=present [wrapper_pid]=999999 [wrapper_start]=1 [cmd]="wsl.exe -- make")
  for a in "$@"; do
    case "$a" in
      -*) unset "v[${a#-}]" ;;
      *) v["${a%%=*}"]="${a#*=}" ;;
    esac
  done
  { echo v1; for k in "${!v[@]}"; do printf '%s=%s\n' "$k" "${v[$k]}"; done; } > "$WDD/run.$run"
}
# carrier <run> — on Linux, processes here that list its token.
carrier() {
  runs_linux || return 0
  env "DEVAGENT_RUN_TOKEN=$1-0123456789ab" setsid bash "$PLUGIN_ROOT/tests/fixtures/watchdog/family.sh" "$F" child stay \
    > "$F/out" 2>&1 3>&- < /dev/null &
  PIDS+=("$!")
  wait_for test -e "$F/up"
  alive child run
}
# mode — the stub's mode for a distro that holds the carrier.
mode() { if runs_linux; then echo real; else echo killed; fi; }

is() { [ "$status" -eq "$1" ] || { echo "rc=$status out=$output err=$stderr" >&2; cat "$D/STUCK" >&2; return 1; }; }
stuck_has() { grep -qxF -- "$1" "$D/STUCK" || { echo "no line: $1" >&2; cat "$D/STUCK" >&2; return 1; }; }
stuck_like() { grep -qxE -- "$1" "$D/STUCK" || { echo "no line like: $1" >&2; cat "$D/STUCK" >&2; return 1; }; }
detail_has() { [[ "$(_detail)" == *"$1"* ]] || { echo "detail: $(_detail)" >&2; return 1; }; }
log_has() { grep -qF -- "$1" "$CK" || { echo "not in ## Log: $1" >&2; tail -5 "$CK" >&2; return 1; }; }
WHO="wrapper pid 999999 start 1, command pid - start - cmd wsl.exe -- make"

@test "native part: a run whose command process outlives the kill reads WSL part already gone, never killed; its growing log is a leftover; the entry stays, and goes at the fire after that process ends, whose re-run writes its log line" {
  local pid start
  distro Ubuntu gone
  entry "$RUN"
  # a native process that writes the run's log until $GO, recorded as the command's
  python3 -B -c 'import importlib.util as u, os, sys, time
spec = u.spec_from_file_location("s", sys.argv[1]); s = u.module_from_spec(spec); sys.modules["s"] = s; spec.loader.exec_module(s)
start = s.wsl_side().snapshot()[os.getpid()]
with open(sys.argv[2], "w", newline="\n") as f: f.write("%d %d\n" % (os.getpid(), start))
end = time.time() + 110
while time.time() < end and not os.path.exists(sys.argv[4]):
    with open(sys.argv[3], "a") as f: f.write("x\n")
    time.sleep(0.2)' "$(_native "$PLUGIN_ROOT/scripts/lib/_longrun_sweep.py")" "$(_native "$WDD/proc.$RUN")" \
    "$(_native "$LOGS/$ID.$RUN.log")" "$(_native "$GO")" > /dev/null 2>&1 3>&- < /dev/null &
  BG+=("$!")
  wait_for test -s "$LOGS/$ID.$RUN.log"
  read -r pid start < "$WDD/proc.$RUN"
  _stalled 9 implement
  _fire
  is 0
  stuck_has "WSL parts:   1: 0 killed, 1 already gone, 0 survived"
  stuck_has "- WSL part already gone: wrapper pid 999999 start 1, command pid $pid start $start cmd wsl.exe -- make; its Windows process is still running and is not swept"
  stuck_like "- wrapped run still writing: .*/$ID\.$RUN\.log"
  [ -e "$WDD/run.$RUN" ]
  : > "$GO"
  wait "${BG[0]}"
  BG=()
  _fire
  is 0
  [ ! -e "$WDD/run.$RUN" ]
  [ ! -e "$WDD/proc.$RUN" ]
  detail_has "re-run: STUCK kept"
  log_has "killed by the launcher's watchdog: re-run; wsl 0 killed, 1 gone, 0 survived"
}

@test "only Git Bash entries: STUCK, detail and the log line each carry the WSL part" {
  distro Ubuntu killed
  entry "$RUN"
  _stalled 9 implement
  _fire
  is 0
  stuck_has "WSL parts:   1: 1 killed, 0 already gone, 0 survived"
  stuck_has "- WSL part killed: $WHO"
  stuck_has "  - Ubuntu:4242 start 99 sleep ended"
  run ! grep -q '^Swept runs:' "$D/STUCK"
  detail_has "; wsl 1 killed, 0 gone, 0 survived"
  [ ! -e "$WDD/run.$RUN" ]
  # the block comes before the leftovers
  [ "$(grep -n '^WSL parts:' "$D/STUCK" | cut -d: -f1)" -lt "$(grep -n '^Leftovers:' "$D/STUCK" | cut -d: -f1)" ]
  # a re-run leaves STUCK alone, so its account is the log line
  entry "$RUN"
  _fire
  is 0
  log_has "killed by the launcher's watchdog: re-run; wsl 1 killed, 0 gone, 0 survived"
}

@test "sweep: both running distros are asked, the hint first; the carrier is ended; STUCK shows <distro>:<pid>, its start and comm; detail has no command" {
  distro Debian gone
  distro Ubuntu-22.04 "$(mode)"
  carrier "$RUN"
  entry "$RUN" wsl_distro=ubuntu-22.04 "cmd=wsl.exe -- secret-word"
  _stalled 9 implement
  _fire
  is 0
  [ "$(grep -oE -- '-d [^ ]+' "$STUB/calls.log" | tr '\n' ' ')" = "-d Ubuntu-22.04 -d Debian " ] || { cat "$STUB/calls.log" >&2; false; }
  stuck_like "  - Ubuntu-22\.04:[0-9]+ start [0-9]+ (sleep|bash) ended"
  if runs_linux; then ended child run; fi
  run ! grep -E 'secret-word|sleep|comm' <<<"$(_detail)"
  grep -q secret-word "$D/STUCK"
}

@test "no root: with -u root refused STUCK says the scan ran without root" {
  distro Ubuntu noroot
  carrier "$RUN"
  entry "$RUN"
  _stalled 9 implement
  _fire
  is 0
  stuck_has "- WSL part killed: $WHO; scan ran without root in Ubuntu"
  detail_has "wsl 1 killed, 0 gone, 0 survived, no root in 1"
  if runs_linux; then ended child run; fi
}

@test "bound: a hung listing and a hung scan stop at the bound; STUCK and the line are written; exit 4" {
  distro Ubuntu hang
  distro Debian killed
  : > "$STUB/list.hang"
  entry "$RUN"
  _stalled 9 implement
  FENV+=(DEVAGENT_RUNS_WSL_BOUND_MS=1500)
  _fire
  is 4
  stuck_has "- WSL part survived: $WHO; the listing timed out"
  detail_has "wsl 0 killed, 0 gone, 1 survived"
  [ -e "$WDD/run.$RUN" ]
  _reset
  rm "$STUB/list.hang"
  _stalled 9 implement
  FENV+=(DEVAGENT_RUNS_WSL_BOUND_MS=5000)
  _fire
  is 4
  stuck_has "- WSL part survived: $WHO; Ubuntu did not answer in time; Debian was not reached in time"
  detail_has "wsl 0 killed, 0 gone, 1 survived, out of time"
  [ -e "$WDD/run.$RUN" ]
}

@test "survivor: a process that outlives the kill is named, at most 10 rows and 10 PIDs; exit 4; the entry stays" {
  local i
  distro Ubuntu survived
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do distro "D$i" survived; done
  entry "$RUN"
  _stalled 9 implement
  FENV+=(DEVAGENT_RUNS_WSL_BOUND_MS=120000)      # 13 scans; a busy host needs more than 15 s
  _fire
  is 4
  stuck_has "- WSL part survived: $WHO; still running Ubuntu:4242,D1:4242,D2:4242,D3:4242,D4:4242,D5:4242,D6:4242,D7:4242,D8:4242,D9:4242,+3"
  [ "$(grep -c '^  - .* start 99 sleep survived$' "$D/STUCK")" -eq 10 ]
  stuck_has "  - 3 more"
  detail_has "wsl 0 killed, 0 gone, 1 survived (Ubuntu:4242,D1:4242,D2:4242,D3:4242,D4:4242,D5:4242,D6:4242,D7:4242,D8:4242,D9:4242,+3)"
  [ -e "$WDD/run.$RUN" ]
}

@test "many: STUCK lists 20 runs, a survivor first, and counts the rest" {
  local i
  distro Ubuntu killed
  for i in $(seq 1 22); do entry "17000000$((i + 10))-1"; done
  entry 1700000099-1 "cmd=last one"
  printf '1700000099-1-0123456789ab\n' > "$STUB/ubuntu.survivor"
  _stalled 9 implement
  _fire
  is 4
  stuck_has "WSL parts:   23: 22 killed, 0 already gone, 1 survived"
  [ "$(grep -c '^- WSL part ' "$D/STUCK")" -eq 20 ]
  [[ "$(grep -m1 '^- WSL part ' "$D/STUCK")" == "- WSL part survived: "*"cmd last one; still running Ubuntu:4242" ]]
  stuck_has "- 3 more runs"
}

@test "off: with a star on the exclusion list nothing is called and STUCK says so" {
  local c
  distro Ubuntu survived
  entry "$RUN"
  c="$(cat "$DA_HOME/config.toml")"
  printf '%s\n' "[defaults]" 'watchdog_wsl_exclude = ["*"]' "${c#*]}" > "$DA_HOME/config.toml"
  _stalled 9 implement
  _fire
  is 0
  stuck_has "- WSL part already gone: $WHO; WSL is not scanned (watchdog_wsl_exclude holds *)"
  [ ! -e "$STUB/calls.log" ]
  [ ! -e "$WDD/run.$RUN" ]
}

@test "validation: an entry with a bad hint is named not swept and its name reaches no call" {
  distro Ubuntu killed
  entry "$RUN" "wsl_distro=-e;reboot"
  _stalled 9 implement
  _fire
  is 0
  stuck_has "- not swept: run.$RUN: bad-wsl_distro"
  run ! grep -q reboot "$D/STUCK" "$CK"
  [ ! -e "$STUB/calls.log" ]
  [ -e "$WDD/run.$RUN" ]
}

@test "excluded: a listed distro on the exclusion list is not asked and STUCK counts it" {
  local c
  distro Ubuntu killed
  distro Debian survived
  entry "$RUN"
  c="$(cat "$DA_HOME/config.toml")"
  printf '%s\n' "[defaults]" 'watchdog_wsl_exclude = ["debian"]' "${c#*]}" > "$DA_HOME/config.toml"
  _stalled 9 implement
  _fire
  is 0
  stuck_has "- WSL part killed: $WHO; 1 excluded, not scanned"
  asked "-d Ubuntu"
  run ! asked "-d Debian"
}

@test "hosts: of a Linux entry and a Git Bash entry in one directory only the host's own is swept; the other is named" {
  distro Ubuntu killed
  entry "$RUN"
  entry 1700000001-7 -host -wsl boot=0f8fad5b-d9cb-469f-a165-70867728950e
  _stalled 9 implement
  _fire
  is 0
  stuck_has "- WSL part killed: $WHO"
  stuck_has "- not swept: run.1700000001-7: foreign-host"
  [ ! -e "$WDD/run.$RUN" ]
  [ -e "$WDD/run.1700000001-7" ]
}

@test "no entry: fire calls no wsl.exe and says nothing of WSL" {
  distro Ubuntu killed
  _stalled 9 implement
  _fire
  is 0
  [ ! -e "$STUB/calls.log" ]
  run ! grep -qi wsl "$D/STUCK"
}
