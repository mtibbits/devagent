#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/long-run-gitbash.bats — #974: a wrapped run started from Git Bash is
# registered, carries its token into WSL, and has its processes there ended. With
# tests/fixtures/watchdog/wsl_stub.py in place of wsl.exe: what is asserted is what
# the stub was asked, the entry, the log and the exit code. That a process in a
# distro really ends: tests/long-run-wsl-real.bats.

bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/runs-fixture'   # wait_for

ID=0f8fad5b-d9cb-469f-a165-70867728950e
OLD=7c9e6679-7425-40de-944b-e07fc1f90ae7

setup() {
  case "$OSTYPE" in msys*|cygwin*) ;; *) skip "needs Git Bash's /proc/<pid>/winpid" ;; esac
  setup_tmp_devagent_home
  L="$PLUGIN_ROOT/libexec/long-run.sh"
  WD="$DA_HOME/state/watchdog"
  SD="$WD/$ID"
  TMP="$BATS_TEST_TMPDIR"
  GO="$TMP/go"
  STUB="$TMP/stub"
  BG_PIDS=()
  mkdir -p "$STUB"
  printf '[defaults]\n[project.volk]\nsource_dir = "x"\n' > "$DA_HOME/config.toml"
  export WSL_STUB_DIR="$STUB"
  export DEVAGENT_RUNS_TEST_SEAMS=1 DEVAGENT_RUNS_LXSS=present
  export DEVAGENT_RUNS_WSL_STUB="$PLUGIN_ROOT/tests/fixtures/watchdog/wsl_stub.py"
}

teardown() {
  local p
  [ -n "${TMP:-}" ] || return 0
  : > "$GO"
  for p in "${BG_PIDS[@]}"; do wait "$p" 2>/dev/null || true; done
  wait_for no_guard || true
  teardown_tmp_devagent_home
}

# unatt <arg>... — the wrapper, as the unattended session $ID on volk's Issue-7.
unatt() { env DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-7 DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" bash "$L" "$@"; }

# bg <arg>... — unatt in the background. Sets BG_PID, the wrapper's MSYS PID.
bg() {
  env DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-7 DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" \
    bash "$L" "$@" > "$TMP/out" 2> "$TMP/err" 3>&- < /dev/null &
  BG_PID=$!
  BG_PIDS+=("$BG_PID")
}

# distro <name> <mode> — one more running distro; <mode> is the stub's.
distro() {
  printf '%s\n' "$1" >> "$STUB/list.bin"
  printf '%s\n' "$2" > "$STUB/${1,,}.mode"
}
asked() { [ -f "$STUB/calls.log" ] && grep -qF -- "$1" "$STUB/calls.log"; }
have() { compgen -G "$SD/$1" > /dev/null; }
no_guard() { ! have 'guard.*'; }
log_shows() { grep -qsF -- "$1" "$WD"/logs/*.log || { cat "$WD"/logs/*.log >&2; false; }; }
field() { sed -n "s/^$1=//p" "$SD"/run.*; }
# clean — nothing of a run is left: no entry and none of its siblings.
clean() {
  wait_for no_guard
  local f
  for f in run proc wsl exec pid left; do
    ! have "$f.*" || { echo "left: $(compgen -G "$SD/$f.*")" >&2; return 1; }
  done
}
# native_python — sets PY to a python.exe that is no launcher of another one.
native_python() { PY="$(cygpath -u "$(python3 -c 'import sys; print(getattr(sys, "_base_executable", sys.executable))' | tr -d '\r')")"; }
# creation <Windows PID> — its creation time, from the sweeper's own reader.
creation() {
  python3 -I -B -c 'import importlib.util as u, sys
spec = u.spec_from_file_location("w", sys.argv[1]); w = u.module_from_spec(spec); spec.loader.exec_module(w)
print(w.snapshot().get(int(sys.argv[2])))' "$PLUGIN_ROOT/scripts/lib/_longrun_wsl.py" "$1" | tr -d '\r'
}
SHOW_PID='import os, sys, time
print(os.getpid(), flush=True)
while not os.path.exists(sys.argv[1]): time.sleep(0.1)'

@test "registered: the entry is there before the command's first byte, host=gitbash, with token, cmd and the wrapper's Windows PID and creation time; proc.<run> follows and names the command's own process" {
  local wpid
  distro Ubuntu gone
  # shellcheck disable=SC2016  # the command's own variables
  bg --merge -- bash -c 'cat "$1"/run.*; echo "carried=$DEVAGENT_RUN_TOKEN"; until [ -e "$2" ]; do sleep 0.1; done' _ "$SD" "$GO"
  wait_for grep -qs '^carried=' "$TMP/out"
  grep -qx 'host=gitbash' "$TMP/out"
  grep -qx 'wsl=present' "$TMP/out"
  grep -qx 'issue=Issue-7' "$TMP/out"
  grep -q '^cmd=bash -c ' "$TMP/out"
  [ "$(sed -n 's/^token=//p' "$TMP/out")" = "$(sed -n 's/^carried=//p' "$TMP/out")" ]
  wpid="$(cat "/proc/$BG_PID/winpid")"
  [ "$(field wrapper_pid)" = "$wpid" ]
  [ "$(field wrapper_start)" = "$(creation "$wpid")" ]
  : > "$GO"
  wait "$BG_PID"
  clean
  # a native command, whose own PID it can tell
  rm "$GO"
  native_python
  bg --merge -- "$PY" -c "$SHOW_PID" "$GO"
  wait_for have 'proc.*'
  wpid="$(tr -d '\r' < "$TMP/out")"
  [ "$(cat "$SD"/proc.*)" = "$wpid $(creation "$wpid")" ] || { cat "$SD"/proc.* "$TMP/out" >&2; false; }
}

@test "registered: a command with a leading NAME=value records the program's own process, not env's" {
  local wpid
  native_python
  bg --merge -- LR_X=1 "$PY" -c "$SHOW_PID" "$GO"
  wait_for have 'proc.*'
  wpid="$(tr -d '\r' < "$TMP/out")"
  [ "$(cat "$SD"/proc.*)" = "$wpid $(creation "$wpid")" ] || { cat "$SD"/proc.* "$TMP/out" >&2; false; }
}

@test "registered: a command that ends at once, and one that is not found, leave no entry and no sibling, and the poll ends with them" {
  distro Ubuntu gone
  run --separate-stderr unatt --merge -- true
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; false; }
  asked "-d Ubuntu"      # it was registered
  clean
  run -127 --separate-stderr unatt --merge -- no-such-command-974
  clean
  run ! grep -h 'not recorded' "$WD"/logs/*.log
}

@test "registered: with no issue there is no entry, no guard, WSLENV is untouched and the log says unregistered" {
  distro Ubuntu survived
  # shellcheck disable=SC2016
  run --separate-stderr env DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" WSLENV=FOO/p bash "$L" --merge -- \
    bash -c 'echo "$WSLENV ${DEVAGENT_RUN_TOKEN-none}"; compgen -G "$1/[rg]u*.*"; true' _ "$SD"
  [ "$status" -eq 0 ]
  [ "$output" = "FOO/p ${DEVAGENT_RUN_TOKEN-none}" ] || { echo "$output" >&2; false; }
  log_shows "unregistered: no usable project or issue"
  [ ! -e "$STUB/calls.log" ]
}

@test "attended: no marker: no entry, no guard, WSLENV untouched, the stub never called, also with a 15-day-old session directory that holds a Git Bash entry" {
  distro Ubuntu survived
  mkdir -p "$WD/$OLD"
  printf 'v1\nsession=%s\nproject=volk\nissue=Issue-7\nrun=1700000000-1\ntoken=1700000000-1-0123456789ab\nhost=gitbash\nwsl=present\nwrapper_pid=999999\nwrapper_start=1\ncmd=x\n' \
    "$OLD" > "$WD/$OLD/run.1700000000-1"
  touch -d '15 days ago' "$WD/$OLD/run.1700000000-1" "$WD/$OLD"
  # shellcheck disable=SC2016
  run --separate-stderr env DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-7 WSLENV=FOO/p bash "$L" --merge -- \
    bash -c 'echo "$WSLENV ${DEVAGENT_RUN_TOKEN-none}"'
  [ "$status" -eq 0 ]
  [ "$output" = "FOO/p ${DEVAGENT_RUN_TOKEN-none}" ]
  [ ! -e "$SD" ]
  [ ! -e "$STUB/calls.log" ]
}

@test "WSLENV: FOO/p:DEVAGENT_RUN_TOKEN/w becomes FOO/p:DEVAGENT_RUN_TOKEN; unset becomes the name alone" {
  # shellcheck disable=SC2016
  WSLENV=FOO/p:DEVAGENT_RUN_TOKEN/w run --separate-stderr unatt --merge -- bash -c 'echo "$WSLENV"'
  [ "$output" = "FOO/p:DEVAGENT_RUN_TOKEN" ] || { echo "$output" >&2; false; }
  # shellcheck disable=SC2016
  run --separate-stderr unatt --merge -- bash -c 'echo "$WSLENV"'
  [ "$output" = "DEVAGENT_RUN_TOKEN" ]
}

@test "WSLENV: under a nested wrapper, and under a second token, the name is listed once" {
  # shellcheck disable=SC2016
  run --separate-stderr unatt --merge -- bash "$L" --merge -- bash -c 'echo "$WSLENV"; ls "$1" | grep -c "^run\."' _ "$SD"
  [ "$output" = "DEVAGENT_RUN_TOKEN"$'\n'1 ] || { echo "$output" >&2; false; }
  # shellcheck disable=SC2016
  DEVAGENT_RUN_TOKEN=other WSLENV=DEVAGENT_RUN_TOKEN:FOO run --separate-stderr unatt --merge -- bash -c 'echo "$WSLENV $DEVAGENT_RUN_TOKEN"'
  [[ "$output" == "FOO:DEVAGENT_RUN_TOKEN other "[0-9]*-* ]] || { echo "$output" >&2; false; }
}

@test "hint: -d and --distribution are recorded; a name with a bad character is not; a -d after -- is not" {
  local c want
  mkdir "$TMP/bin"
  printf '#!/usr/bin/env bash\ncat "%s"/run.*\n' "$SD" > "$TMP/bin/wsl"
  for c in "Ubuntu-22.04|-d Ubuntu-22.04 -- make" "Debian|-u root --distribution Debian -e make" \
           "|-d Ubu;ntu -- make" "|-- make -d Debian" "|-e make -d Debian" "|-d"; do
    want="${c%%|*}"
    # shellcheck disable=SC2086  # the words are separate arguments
    run --separate-stderr unatt --merge -- LR_X=1 "$TMP/bin/wsl" ${c#*|}
    [[ "$output" == *"host=gitbash"* ]] || { echo "$c: $output $stderr" >&2; false; }
    [ "$(sed -n 's/^wsl_distro=//p' <<<"$output")" = "$want" ] || { echo "$c: $output" >&2; false; }
  done
  # another program's -d is no hint
  # shellcheck disable=SC2016
  run --separate-stderr unatt --merge -- bash -c 'cat "$2"/run.*' -d Debian "$SD"
  [[ "$output" == *"host=gitbash"* && "$output" != *wsl_distro* ]]
}

@test "exit: a carrier the stub's distro holds is ended, the log notes it, no entry remains; a failed scan keeps the entry and warns" {
  distro Ubuntu killed
  run --separate-stderr unatt --merge -- bash -c 'exit 7'
  [ "$status" -eq 7 ]
  [ -z "$stderr" ] || { echo "$stderr" >&2; false; }
  log_shows "left behind: ended pid=Ubuntu:4242 comm=sleep"
  clean
  distro Broken fail
  run --separate-stderr unatt --merge -- bash -c 'exit 7'
  [ "$status" -eq 7 ]
  [[ "$stderr" == "long-run: warning: the WSL part of run "*" is not cleared; its registry entry is kept, and its log says why" ]] || { echo "$stderr" >&2; false; }
  log_shows "WSL part: scan failed in Broken (it needs python3 and timeout there; watchdog_wsl_exclude leaves a distro out)"
  log_shows "left behind: the entry is kept (exit 4)"
  have 'run.*'
  run ! have 'left.*'
}

@test "exit: a sweeper that cannot answer keeps the entry and warns" {
  distro Ubuntu killed
  # the entry is no longer one it accepts: exit 5
  # shellcheck disable=SC2016
  run --separate-stderr unatt --merge -- bash -c 'for f in "$1"/run.*; do echo v2 > "$f"; done' _ "$SD"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"is not cleared; its registry entry is kept, and its log says why" ]] || { echo "$stderr" >&2; false; }
  log_shows "WSL part: the sweeper failed (exit 5)"
  have 'run.*'
}

@test "no WSL: with wsl=absent the run pays no call at exit and no entry remains" {
  distro Ubuntu survived
  # shellcheck disable=SC2016
  DEVAGENT_RUNS_LXSS=absent run --separate-stderr unatt --merge -- bash -c 'cat "$1"/run.*' _ "$SD"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\nwsl=absent\n'* ]] || { echo "$output" >&2; false; }
  [ -z "$stderr" ]
  [ ! -e "$STUB/calls.log" ]
  clean
}

@test "old bash: with no EPOCHREALTIME (before 5.0) the run is registered, ends with the command's code, and its Windows process is not recorded" {
  distro Ubuntu gone
  echo 'unset EPOCHREALTIME' > "$TMP/old.sh"
  BASH_ENV="$TMP/old.sh" run --separate-stderr unatt --merge -- bash -c 'sleep 2; echo late; exit 7'
  [ "$status" -eq 7 ] || { echo "$status $stderr" >&2; false; }
  [ "$output" = late ]
  [ -z "$stderr" ]
  log_shows "the command's Windows process was not recorded"
  asked "-d Ubuntu -u root"
  clean
}

@test "guard: after KILL to the wrapper the guard ends the carrier and exits; after a normal exit it exits and leaves no guard file" {
  distro Ubuntu killed
  native_python
  bg --merge -- "$PY" -c "$SHOW_PID" "$GO"
  wait_for have 'proc.*'
  have 'guard.*'
  [ ! -e "$STUB/calls.log" ]
  kill -KILL "$BG_PID"
  : > "$GO"
  wait_for no_guard
  asked "-d Ubuntu -u root"
  clean
  rm -f "$GO" "$STUB/calls.log"
  bg --merge -- "$PY" -c "$SHOW_PID" "$GO"
  wait_for have 'guard.*'
  : > "$GO"
  wait "$BG_PID"
  clean
  [ "$(grep -c -- '-d Ubuntu' "$STUB/calls.log")" -eq 1 ]
}

@test "own calls: no call in calls.log carries DEVAGENT_RUN_TOKEN or names it in WSLENV" {
  distro Ubuntu gone
  DEVAGENT_RUN_TOKEN=other WSLENV=FOO/p:DEVAGENT_RUN_TOKEN run --separate-stderr unatt --merge -- true
  [ "$status" -eq 0 ]
  [ "$(grep -c '' "$STUB/calls.log")" -eq 2 ]
  [ "$(grep -c $'\tWSLENV=FOO/p\ttoken=unset$' "$STUB/calls.log")" -eq 2 ] || { cat "$STUB/calls.log" >&2; false; }
}

@test "bytes: a registered run's stdout, stderr, stdin and exit code are the direct run's" {
  local -a c=(bash -c 'printf "a\r\n\0b"; cat; printf "e\t\n" >&2; exit 9')
  local rc=0
  distro Ubuntu gone
  printf 'in\0\r\nput' > "$TMP/in"
  "${c[@]}" < "$TMP/in" > "$TMP/o1" 2> "$TMP/e1" || rc=$?
  [ "$rc" -eq 9 ]
  rc=0
  unatt -- "${c[@]}" < "$TMP/in" > "$TMP/o2" 2> "$TMP/e2" || rc=$?
  [ "$rc" -eq 9 ]
  cmp "$TMP/o1" "$TMP/o2"
  cmp "$TMP/e1" "$TMP/e2"
  asked "-d Ubuntu"
}

# held [<NAME=value>] — a native command that runs until $GO exists, registered and
# recorded. Its wrapper is BG_PID.
held() {
  native_python
  [ -z "${1:-}" ] || export "${1?}"
  bg --merge -- "$PY" -c "$SHOW_PID" "$GO"
  wait_for have 'proc.*'
  HELD="$(cut -d' ' -f1 "$SD"/proc.*)"
}
held_gone() { [ "$(creation "$HELD")" = None ]; }

@test "terminated: TERM to the wrapper ends the stub distro's carrier and exits 143; a second TERM changes nothing" {
  local rc=0 who
  distro Ubuntu killed
  held DEVAGENT_RUNS_GUARD_IDLE=1
  who="$(cat "/proc/$BG_PID/winpid")"
  kill -TERM "$BG_PID"
  sleep 0.2
  # by then it may have ended and its number may be another's
  [ "$(cat "/proc/$BG_PID/winpid" 2>/dev/null)" != "$who" ] || kill -TERM "$BG_PID" 2>/dev/null || true
  wait "$BG_PID" || rc=$?
  [ "$rc" -eq 143 ]
  # one scan, under the short bound
  asked "-d Ubuntu -u root -e timeout -k 1 3 "
  [ "$(grep -c -- '-d Ubuntu' "$STUB/calls.log")" -eq 1 ]
  # the command is a Windows process: it runs on, so the entry stays
  have 'run.*'
  run ! have 'left.*'
  run ! held_gone
  # it still writes the log: no `end` line comes from here
  run ! grep -h '^\[long-run\] end ' "$WD"/logs/*.log
}

@test "terminated: HUP exits 129" {
  local rc=0
  distro Ubuntu killed
  held DEVAGENT_RUNS_GUARD_IDLE=1
  kill -HUP "$BG_PID"
  wait "$BG_PID" || rc=$?
  [ "$rc" -eq 129 ]
  asked "-d Ubuntu -u root -e timeout -k 1 3 "
}

@test "killed: with the guard idle, the next top-level wrapper start of the session ends the carrier, notes it and removes the entry" {
  distro Ubuntu killed
  held DEVAGENT_RUNS_GUARD_IDLE=1
  kill -KILL "$BG_PID"
  : > "$GO"
  wait_for held_gone
  wait_for no_guard
  [ ! -e "$STUB/calls.log" ]
  have 'run.*'
  run --separate-stderr unatt --merge -- true
  [ "$status" -eq 0 ]
  log_shows "orphaned runs of this session: 1 killed, 0 already gone, 0 PID reused, 0 survived"
  clean
}

@test "killed: an entry whose command process still runs is kept by that start" {
  local kept
  distro Ubuntu gone
  held DEVAGENT_RUNS_GUARD_IDLE=1
  kept="$(compgen -G "$SD/run.*")"
  kill -KILL "$BG_PID"
  wait_for no_guard
  run --separate-stderr unatt --merge -- true
  asked "-d Ubuntu"
  [ -e "$kept" ]
  run ! held_gone
  : > "$GO"
  wait_for held_gone
  run --separate-stderr unatt --merge -- true
  [ ! -e "$kept" ]
}

@test "prune: a 15-day-old directory with a Git Bash entry stays while its command process lives, goes once it does not, and the stub is never called" {
  local d="$WD/$OLD" pid
  distro Ubuntu survived
  native_python
  "$PY" -c "$SHOW_PID" "$GO" > "$TMP/out" 2>&1 3>&- < /dev/null &
  BG_PIDS+=("$!")
  wait_for test -s "$TMP/out"
  pid="$(tr -d '\r' < "$TMP/out")"
  mkdir -p "$d"
  printf 'v1\nsession=%s\nproject=volk\nissue=Issue-7\nrun=1700000000-1\ntoken=1700000000-1-0123456789ab\nhost=gitbash\nwsl=present\nwrapper_pid=999999\nwrapper_start=1\ncmd=x\n' \
    "$OLD" > "$d/run.1700000000-1"
  printf '%s %s\n' "$pid" "$(creation "$pid")" > "$d/proc.1700000000-1"
  touch -d '15 days ago' "$d"/* "$d"
  bash "$L" --merge -- true
  [ -e "$d/run.1700000000-1" ]
  : > "$GO"
  wait "${BG_PIDS[0]}"
  bash "$L" --merge -- true
  [ ! -e "$d" ]
  [ ! -e "$STUB/calls.log" ]
}
