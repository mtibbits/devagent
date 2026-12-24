#!/usr/bin/env bats
# tests/long-run-wsl-real.bats — #974: a wrapped run started from Git Bash against a
# real WSL distro. Not tagged gitbash: CI's Windows runner has no distro.
#
#   DEVAGENT_TEST_WSL_DISTRO=<name> bats tests/long-run-wsl-real.bats
#
# The distro needs python3, timeout, setsid and a root user that wsl.exe may use.
# Every process started there ends itself within 120 s, and teardown ends it by its
# PID and start time. Killing wsl.exe ends what it started, unless that process
# has its own session or ignores the hangup, so the fixtures use setsid and nohup.

bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'

ID=0f8fad5b-d9cb-469f-a165-70867728950e

setup() {
  D="${DEVAGENT_TEST_WSL_DISTRO:-}"
  [ -n "$D" ] || skip "set DEVAGENT_TEST_WSL_DISTRO to a distro these tests may use"
  case "$OSTYPE" in msys*|cygwin*) ;; *) skip "needs Git Bash" ;; esac
  unset DEVAGENT_RUNS_TEST_SEAMS DEVAGENT_RUNS_LXSS     # the real registry read and the real wsl.exe
  setup_tmp_devagent_home
  L="$PLUGIN_ROOT/libexec/long-run.sh"
  WD="$DA_HOME/state/watchdog"
  SD="$WD/$ID"
  TMP="$BATS_TEST_TMPDIR"
  BG_PIDS=()
  # Every other running distro is left alone.
  python3 - "$D" > "$DA_HOME/config.toml" <<'PY'
import json, os, subprocess, sys
exe = os.path.join(os.environ["SystemRoot"], "System32", "wsl.exe")
out = subprocess.run([exe, "--list", "--running", "--quiet"], stdin=subprocess.DEVNULL,
                     stdout=subprocess.PIPE, env=dict(os.environ, WSL_UTF8="1")).stdout.decode()
others = [n.strip() for n in out.splitlines() if n.strip() and n.strip().lower() != sys.argv[1].lower()]
print("[defaults]\nwatchdog_telemetry_secs = 1\nwatchdog_wsl_exclude = %s\n[project.volk]\nsource_dir = \"x\"" % json.dumps(others))
PY
  # st.sh <pid> — its start time, while it runs.
  printf '%s\n' '{ read -r s < "/proc/$1/stat"; } 2>/dev/null || exit 1' 's="${s##*) }"; set -- $s; [ "$1" != Z ] && echo "${20}"' > "$TMP/st.sh"
  # leave.sh — leave a nohup process and one in its own session; "<pid> <start>" each.
  cat > "$TMP/leave.sh" <<'SH'
nohup sleep 115 > /dev/null 2>&1 < /dev/null & a=$!
setsid sleep 116 > /dev/null 2>&1 < /dev/null & b=$!
sleep 0.3
for p in $a $b; do echo "$p $(bash "${0%/*}/st.sh" $p)"; done
[ -z "$1" ] || { until [ -e "$1" ]; do sleep 0.2; done; }
SH
  # shellcheck disable=SC2016
  printf '%s\n' 'setsid sleep 118 > /dev/null 2>&1 < /dev/null & sleep 0.2; echo "$! $(bash "${0%/*}/st.sh" $!)"' > "$TMP/other.sh"
  printf '%s\n' '[ "$(bash "${0%/*}/st.sh" $1)" != "$2" ] || kill -KILL $1' > "$TMP/end.sh"
  WT="$(dist wslpath -a "$(cygpath -m "$TMP")")"
  # an unrelated process, which every clean-up must leave
  dist bash "$WT/other.sh" > "$TMP/other"
}

teardown() {
  local p pid start
  [ -n "${WT:-}" ] || return 0
  : > "$TMP/go"
  for p in "${BG_PIDS[@]}"; do wait "$p" 2>/dev/null || true; done
  while read -r pid start; do
    [[ ! "$pid $start" =~ ^[0-9]+\ [0-9]+$ ]] || dist bash "$WT/end.sh" "$pid" "$start" || true
  done < <(cat "$TMP/other" "$TMP/out" 2>/dev/null)
  teardown_tmp_devagent_home
}

# dist <command>... — run it in the distro, its words untouched by msys.
dist() { MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' wsl.exe -d "$D" -e "$@" 7<&- < /dev/null | tr -d '\r'; }
in_distro() { [ "$(dist bash "$WT/st.sh" "$1")" = "$2" ]; }
# left_alive / left_ended — both processes of leave.sh, from "$TMP/out".
left_alive() {
  local pid start n=0
  while read -r pid start; do in_distro "$pid" "$start" || return 1; n=$((n + 1)); done < <(tr -d '\r' < "$TMP/out")
  [ "$n" -eq 2 ]
}
left_ended() {
  local pid start n=0
  while read -r pid start; do
    [[ "$start" =~ ^[0-9]+$ ]] || { echo "never ran: $pid $start" >&2; return 1; }
    ! in_distro "$pid" "$start" || { echo "still running: $pid" >&2; return 1; }
    n=$((n + 1))
  done < <(tr -d '\r' < "$TMP/out")
  [ "$n" -eq 2 ]
}
other_alive() { local pid start; read -r pid start < "$TMP/other"; in_distro "$pid" "$start"; }

wait_for() {
  local end=$((SECONDS + 60))
  until "$@"; do
    [ "$SECONDS" -lt "$end" ] || { echo "timed out waiting for: $*" >&2; return 1; }
    sleep 0.2
  done
}
unatt() { env DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-7 DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" bash "$L" "$@" 7<&-; }
no_entry() { ! compgen -G "$SD/run.*" > /dev/null; }
no_guard() { ! compgen -G "$SD/guard.*" > /dev/null; }

# same <word>... — the command gives the same bytes and exit code wrapped as bare.
same() {
  local rc1=0 rc2=0
  printf 'in\0 put\r\n' > "$TMP/in"
  "$@" < "$TMP/in" > "$TMP/o1" 2> "$TMP/e1" 7<&- || rc1=$?
  unatt -- "$@" < "$TMP/in" > "$TMP/o2" 2> "$TMP/e2" || rc2=$?
  cmp "$TMP/o1" "$TMP/o2"
  cmp "$TMP/e1" "$TMP/e2"
  [ "$rc1" -eq "$rc2" ] || { echo "rc $rc1 / $rc2" >&2; return 1; }
  [ -s "$TMP/o1" ]
}

@test "unchanged: wsl.exe -d <distro> -- with two spaces, \$, /tmp/x, X=/tmp/x and --cd=/tmp gives the unwrapped bytes, stdin and exit code" {
  # shellcheck disable=SC2016
  same wsl.exe -d "$D" -- printf '[%s]' 'two  spaces' '$HOME' /tmp/x X=/tmp/x --cd=/tmp
  same wsl.exe -d "$D" -- cat
  same wsl.exe -d "$D" -e python3 -c 'import sys; print(sys.stdin.buffer.read()); sys.exit(7)'
  no_entry
}

@test "unchanged: a default-shell cd <dir> && <command> does too" {
  same env MSYS_NO_PATHCONV=1 wsl.exe -d "$D" cd /usr/bin '&&' pwd '&&' cat '&&' exit 3
  grep -q '^/usr/bin' "$TMP/o1"
}

@test "unchanged: the distro's environment differs only by the WSLENV name and DEVAGENT_RUN_TOKEN" {
  unset DEVAGENT_RUN_TOKEN WSLENV
  # WSL_INTEROP names each call's own socket
  wsl.exe -d "$D" -e env 7<&- < /dev/null | tr -d '\r' | grep -v '^WSL_INTEROP=' | sort > "$TMP/bare"
  unatt --merge -- wsl.exe -d "$D" -e env | tr -d '\r' | grep -v '^WSL_INTEROP=' | sort > "$TMP/wrapped"
  grep -q '^PATH=' "$TMP/bare"
  run diff "$TMP/bare" "$TMP/wrapped"
  [ "$(grep '^[<>]' <<<"$output" | sed 's/=.*//' | sort -u)" = "< WSLENV"$'\n'"> DEVAGENT_RUN_TOKEN"$'\n'"> WSLENV" ] || { echo "$output" >&2; false; }
  grep -qx 'WSLENV=' "$TMP/bare"          # WSL sets it, empty, in every call
  grep -qx 'WSLENV=DEVAGENT_RUN_TOKEN' "$TMP/wrapped"
}

@test "WSLENV: inside the distro FOO is converted and the token list arrives whole" {
  # shellcheck disable=SC2016
  FOO='C:\Windows' WSLENV=FOO/p DEVAGENT_RUN_TOKEN=other run --separate-stderr unatt --merge -- \
    wsl.exe -d "$D" -e python3 -c 'import os; print(os.environ["FOO"], os.environ["DEVAGENT_RUN_TOKEN"])'
  [[ "${output//$'\r'/}" =~ ^/mnt/c/Windows\ other\ [0-9]+-[0-9]+-[0-9a-f]{12}$ ]] || { echo "$output $stderr" >&2; false; }
}

@test "telemetry: a gap in a wrapped wsl.exe run logs one quiet line" {
  run --separate-stderr unatt --merge --every 0 -- wsl.exe -d "$D" -e bash -c 'echo a; sleep 4; echo b'
  [ "$status" -eq 0 ]
  [ "$(grep -h -c '^\[long-run\] quiet ' "$WD/logs/$ID".*.log)" -eq 1 ] || { cat "$WD"/logs/*.log >&2; false; }
}

@test "left behind: exit 0 leaving a nohup background grandchild and one in its own session: both are ended, the log names them, no entry remains" {
  local pid start
  # the control: without the wrapper both live on
  dist bash "$WT/leave.sh" > "$TMP/out"
  left_alive
  while read -r pid start; do dist bash "$WT/end.sh" "$pid" "$start"; done < "$TMP/out"
  unatt --merge -- MSYS_NO_PATHCONV=1 wsl.exe -d "$D" -e bash "$WT/leave.sh" > "$TMP/out" 2> "$TMP/err"
  [ ! -s "$TMP/err" ] || { cat "$TMP/err" >&2; false; }
  left_ended
  while read -r pid start; do
    grep -h "left behind: ended pid=$D:$pid comm=sleep" "$WD"/logs/*.log
  done < <(tr -d '\r' < "$TMP/out")
  no_entry
  other_alive
}

@test "own calls: after a clean-up no scan process is left in the distro" {
  run --separate-stderr unatt --merge -- wsl.exe -d "$D" -e true
  [ "$status" -eq 0 ]
  no_entry
  # one another session's clean-up runs meanwhile ends by itself
  scan_gone() { [ "$(dist pgrep -fc -- '[-]I -B - tokens')" = 0 ]; }
  wait_for scan_gone
}

@test "case: the distro named in another case is found" {
  local other="${D,,}"
  [ "$other" != "$D" ] || other="${D^^}"
  unatt --merge -- MSYS_NO_PATHCONV=1 wsl.exe -d "$other" -e bash "$WT/leave.sh" > "$TMP/out"
  left_ended
  no_entry
}

# held [<NAME=value>] — a wrapped wsl.exe that has left both processes and waits.
# Its wrapper is BG_PID.
held() {
  env DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-7 DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" \
    DEVAGENT_RUNS_TEST_SEAMS=1 "${1:-LR_NONE=1}" bash "$L" --merge -- MSYS_NO_PATHCONV=1 wsl.exe -d "$D" \
    -e bash "$WT/leave.sh" "$WT/go" > "$TMP/out" 2> "$TMP/err" 3>&- 7<&- < /dev/null &
  BG_PID=$!
  BG_PIDS+=("$BG_PID")
  two_lines() { [ "$(grep -c '^[0-9]* [0-9]' "$TMP/out")" -eq 2 ]; }
  wait_for two_lines
  wait_for compgen -G "$SD/guard.*"
  left_alive
}

@test "terminated: TERM to the wrapper ends the setsid process inside the distro" {
  local rc=0
  held DEVAGENT_RUNS_GUARD_IDLE=1
  kill -TERM "$BG_PID"
  wait "$BG_PID" || rc=$?
  [ "$rc" -eq 143 ]
  left_ended
  other_alive
}

@test "killed: after KILL to the wrapper, with the guard idle, the next wrapper start ends it" {
  held DEVAGENT_RUNS_GUARD_IDLE=1
  kill -KILL "$BG_PID"
  wait_for no_guard
  left_alive
  run --separate-stderr unatt --merge -- true
  [ "$status" -eq 0 ]
  left_ended
  grep -hq "orphaned runs of this session: 1 killed, 0 already gone, 0 PID reused, 0 survived" "$WD"/logs/*.log
  no_entry
  other_alive
}

@test "guard: after KILL to the wrapper the guard ends it" {
  held
  kill -KILL "$BG_PID"
  wait_for no_guard
  left_ended
  no_entry
  other_alive
}

# killed_by_fire <command>... — the session's wrapped command is running with both
# processes of leave.sh; the launcher kills the wrapper and fires.
killed_by_fire() {
  local dd="$TMP/devdoc/Issue-7"
  mkdir -p "$dd" "$TMP/projects/x"
  printf 'devdoc_dir = "%s"\n' "$(cygpath -m "$TMP/devdoc")" >> "$DA_HOME/config.toml"
  "$PLUGIN_ROOT/scripts/checklist-init.sh" "$dd" > /dev/null 2>&1
  : > "$TMP/projects/x/$ID.jsonl"
  env DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-7 DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" \
    DEVAGENT_RUNS_TEST_SEAMS=1 DEVAGENT_RUNS_GUARD_IDLE=1 bash "$L" --merge -- "$@" \
    > "$TMP/out" 2> "$TMP/err" 3>&- 7<&- < /dev/null &
  BG_PID=$!
  BG_PIDS+=("$BG_PID")
  two_lines() { [ "$(grep -c '^[0-9]* [0-9]' "$TMP/out")" -eq 2 ]; }
  wait_for two_lines
  left_alive
  kill -KILL "$BG_PID"
  wait_for no_guard
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/watchdog.sh" fire volk Issue-7 --transcript "$TMP/projects/x/$ID.jsonl" --reason r
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; cat "$dd/STUCK" >&2; false; }
  left_ended
  other_alive
  grep -q '^WSL parts:   1: 1 killed, 0 already gone, 0 survived$' "$dd/STUCK" || { cat "$dd/STUCK" >&2; false; }
  no_entry
}

@test "fire: a direct wsl.exe run's setsid and nohup processes are ended inside the distro; an unrelated one, and another user's with no token, survive" {
  local pid start
  dist_nobody() { MSYS_NO_PATHCONV=1 wsl.exe -d "$D" -u nobody -e bash "$WT/other.sh" 7<&- < /dev/null | tr -d '\r'; }
  read -r pid start < <(dist_nobody)
  in_distro "$pid" "$start"
  killed_by_fire MSYS_NO_PATHCONV=1 wsl.exe -d "$D" -e bash "$WT/leave.sh" "$WT/go"
  in_distro "$pid" "$start"
  MSYS_NO_PATHCONV=1 wsl.exe -d "$D" -u root -e bash "$WT/end.sh" "$pid" "$start" 7<&- < /dev/null
}

@test "fire: one buried in a wrapped script is ended" {
  printf 'export MSYS_NO_PATHCONV=1\nwsl.exe -d "%s" -e bash "%s" "%s"\n' "$D" "$WT/leave.sh" "$WT/go" > "$TMP/buried.sh"
  killed_by_fire bash "$TMP/buried.sh"
}

@test "root: a run started with -u root is found and ended" {
  killed_by_fire MSYS_NO_PATHCONV=1 wsl.exe -d "$D" -u root -e bash "$WT/leave.sh" "$WT/go"
}
