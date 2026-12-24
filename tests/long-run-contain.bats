#!/usr/bin/env bats
# tests/long-run-contain.bats — #973: what libexec/long-run.sh does with the
# processes an unattended run starts: their own session, a token, a registry
# entry, and the clean-up when the run ends, when the wrapper is told to stop
# and after the wrapper was killed outright.
#
# Linux only; tests/long-run.bats covers the rest of the wrapper there and on Git
# Bash. The families of processes come from tests/fixtures/watchdog/family.sh.
# Every "is ended" has a control that the process was alive first, and no test
# asserts a real-clock upper bound. DEVAGENT_RUN_TOKEN may be inherited from a
# wrapped run this suite is part of, so a test asserts on its last word or
# removes it.

bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/runs-fixture'   # wait_for running alive ended reap_family

ID=0f8fad5b-d9cb-469f-a165-70867728950e
OTHER=7c9e6679-7425-40de-944b-e07fc1f90ae7

setup() {
  [[ "$OSTYPE" == linux* ]] || skip "runs are contained on Linux only"
  setup_tmp_devagent_home
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/runs.sh"
  L="$PLUGIN_ROOT/libexec/long-run.sh"
  FAMILY="$PLUGIN_ROOT/tests/fixtures/watchdog/family.sh"
  WD="$DA_HOME/state/watchdog"
  SD="$WD/$ID"
  LOGS="$WD/logs"
  TMP="$BATS_TEST_TMPDIR"
  F="$TMP/family"
  PY="$(type -P python3)"
  mkdir -p "$F"
  # with no config the wrapper warns on stderr
  printf '[project.volk]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' "$DA_HOME/src" "$DA_HOME/devdoc" > "$DA_HOME/config.toml"
  BG_PIDS=()
}

teardown() {
  reap_family ${BG_PIDS[@]+"${BG_PIDS[@]}"}
  teardown_tmp_devagent_home
}

# catt <command>... — run it as the unattended session $ID working on volk's Issue-7.
catt() { catt_bare DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-7 "$@"; }
catt_bare() { env DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" "$@"; }

# bg [<NAME=value>]... <command>... — the same in the background. $! is the
# command itself: a backgrounded function's would be a subshell of this test.
bg() {
  env DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" \
    DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-7 "$@" \
    > "$TMP/bg.out" 2> "$TMP/bg.err" 3>&- < /dev/null &
  BG_PID=$!
  BG_PIDS+=("$BG_PID")
}
# bg_rc — wait for the last bg; sets RC.
bg_rc() { RC=0; wait "$BG_PID" || RC=$?; }



entries() { compgen -G "$SD/run.*" | wc -l; }
no_entry() { ! runs_any "$SD" || { echo "an entry remains" >&2; return 1; }; }
noted() { grep -hEq "^\[long-run\] note [0-9TZ:-]+ run=[0-9]+-[0-9]+ $1\$" "$LOGS/"*.log; }
notes() { grep -hEc "^\[long-run\] note [0-9TZ:-]+ run=[0-9]+-[0-9]+ $1\$" "$LOGS/"*.log; }
last_line() { tail -n 1 "$LOGS/"*.log; }

# start_family <word>... — a wrapped family in the background, once it is up.
start_family() {
  bg bash "$L" --merge -- bash "$FAMILY" "$F" "$@" stay
  wait_for test -e "$F/up"
}
# stop_wrapper <signal> — signal the wrapper alone and wait for it; sets RC.
stop_wrapper() { kill -s "$1" "$BG_PID"; bg_rc; }

# shim <bash lines> — a python3 first on PATH that runs them before the real one
# when it is asked for the sweeper's `watch`. Sets SHIM.
shim() {
  SHIM="$TMP/shim"
  mkdir -p "$SHIM"
  printf '#!/usr/bin/env bash\nif [[ " $* " == *"/_longrun_sweep.py watch "* ]]; then\n%s\nfi\nexec %q "$@"\n' \
    "$1" "$PY" > "$SHIM/python3"
  chmod +x "$SHIM/python3"
}

# ---------------------------------------------------------------- Contained start

# Prints: its PID, its session, its token list, the registry entries it sees.
PROBE='read -r _ _ _ _ _ sid _ < "/proc/$$/stat"; echo "$$"; echo "$sid"; echo "${DEVAGENT_RUN_TOKEN-none}"; compgen -G "$1/run.*"'

@test "attended: with no marker there is no entry, the run is not a session leader and sees no DEVAGENT_RUN_TOKEN" {
  run --separate-stderr env -u DEVAGENT_RUN_TOKEN "CLAUDE_CODE_SESSION_ID=$ID" \
    DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-7 bash "$L" --merge -- bash -c "$PROBE; true" _ "$SD"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" != "${lines[1]}" ]
  [ "${lines[2]}" = none ]
  run ! grep -rq '^\[long-run\] note ' "$LOGS"
}

@test "contained: the run leads its own session and lists the token last; its entry is state/watchdog/<id>/run.<run>, mode 0600, with every key" {
  bg bash "$L" --merge -- bash -c "$PROBE; exec bash \"\$2\" \"\$3\" stay" _ "$SD" "$FAMILY" "$F"
  wait_for test -e "$F/up"
  wait_for grep -q '/run\.' "$TMP/bg.out"
  mapfile -t lines < "$TMP/bg.out"
  [ "${#lines[@]}" -eq 4 ]
  local e="${lines[3]}" run_id wstart token
  [ "${lines[0]}" = "${lines[1]}" ]
  run_id="${e##*/run.}"
  [ "$e" = "$SD/run.$run_id" ]
  [ -e "$LOGS/$ID.$run_id.log" ]
  [ "$(stat -c %a "$e")" = 600 ]
  runs_boot_id
  runs_proc_start "$BG_PID"
  wstart="$RUNS_START" token="${lines[2]##* }"
  [[ "$token" =~ ^${run_id}-[0-9a-f]{12}$ ]]
  runs_proc_start "${lines[0]}"
  diff <(printf '%s\n' v1 "session=$ID" project=volk issue=Issue-7 "run=$run_id" "token=$token" \
           "boot=$RUNS_BOOT" "wrapper_pid=$BG_PID" "wrapper_start=$wstart" "log=$LOGS/$ID.$run_id.log" \
           "run_pid=${lines[0]}" "run_start=$RUNS_START") <(grep -v '^cmd=' "$e")
  grep -q '^cmd=bash -c ' "$e"
  # the sweeper accepts it: once the wrapper is dead it is listed by its outcome
  local run_pid="${lines[0]}"
  stop_wrapper KILL
  run "$PY" -I -B "$RUNS_SWEEPER" list "$WD"
  [[ "$output" == *$'\t'"$ID"$'\t'volk$'\t'Issue-7$'\t'"$run_id"$'\t'"$run_pid"$'\t'* ]]
  [[ "$output" != *invalid* ]]
}

@test "attribution: --project and --issue win over the pin; with no issue the run is uncontained and unregistered, its log says so and stderr is empty" {
  run --separate-stderr catt bash "$L" --merge --project other --issue Issue-9 -- bash -c 'grep -hE "^(project|issue)=" "$1"/run.*' _ "$SD"
  [ "$output" = $'project=other\nissue=Issue-9' ]
  run ! noted 'uncontained: .*'
  run --separate-stderr catt_bare DEVAGENT_ACTIVE_PROJECT=volk bash "$L" --merge -- bash -c "$PROBE; exit 4" _ "$SD"
  [ "$status" -eq 4 ]
  [ -z "$stderr" ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" != "${lines[1]}" ]
  noted 'uncontained: no usable project or issue'
}

@test "attribution: an issue named only by the state file and the active pointer registers nothing" {
  printf 'active_project = "volk"\n' > "$DA_HOME/state/global.toml"
  printf 'active_issue = "Issue-7"\n' > "$DA_HOME/state/volk.toml"
  run --separate-stderr catt_bare bash "$L" --merge --project volk -- bash -c "$PROBE; true" _ "$SD"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  noted 'uncontained: no usable project or issue'
}

@test "no setsid: with a failing setsid first on PATH the run is uncontained and unregistered with the note; bytes and exit code are the direct run's" {
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/setsid"
  chmod +x "$TMP/bin/setsid"
  run --separate-stderr catt "PATH=$TMP/bin:$PATH" bash "$L" -- bash -c 'printf "a\0b" | od -c; echo oops >&2; compgen -G "$1/run.*"; exit 9' _ "$SD"
  [ "$status" -eq 9 ]
  [ "$output" = "$(printf 'a\0b' | od -c)" ]
  [ "$stderr" = oops ]
  noted 'uncontained: setsid --wait is not available'
}

@test "unwritable: when the entry cannot be written the run is uncontained with the note" {
  mkdir -p "$TMP/bin"
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\n[[ "${*: -1}" != */run.* ]] || exit 1\nexec %q "$@"\n' "$(type -P mv)" > "$TMP/bin/mv"
  chmod +x "$TMP/bin/mv"
  run --separate-stderr catt "PATH=$TMP/bin:$PATH" bash "$L" --merge -- bash -c "$PROBE; true" _ "$SD"
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "${#lines[@]}" -eq 3 ]
  noted 'uncontained: the registry entry could not be written'
  run ! compgen -G "$SD/.run.*"
}

@test "nesting: a wrapper that is itself the run registers nothing and adds no token" {
  local i
  for ((i = 0; i < 20; i++)); do
    run --separate-stderr catt bash "$L" --merge -- bash "$L" --merge -- \
      bash -c 'echo "${DEVAGENT_RUN_TOKEN##* }"; sed -n "s/^token=//p" "$1"/run.*' _ "$SD"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    [ -n "${lines[0]}" ] && [ "${lines[0]}" = "${lines[1]}" ]
    no_entry
  done
}

@test "nesting: an inherited token with no live entry here gets a second token and the note" {
  run --separate-stderr catt DEVAGENT_RUN_TOKEN=elsewhere-1 bash "$L" --merge -- bash -c "$PROBE" _ "$SD"
  [ "$status" -eq 0 ]
  [[ "${lines[2]}" =~ ^elsewhere-1\ [0-9]+-[0-9]+-[0-9a-f]{12}$ ]]
  [ "${#lines[@]}" -eq 4 ]
  noted 'inherited token with no live entry here'
}

@test "nesting: inherited words outside the token form are dropped and counted" {
  run --separate-stderr catt "DEVAGENT_RUN_TOKEN=good * a/b x"$'\n'"y" bash "$L" --merge -- bash -c "$PROBE" _ "$SD"
  [ "$status" -eq 0 ]
  [[ "${lines[2]}" =~ ^good\ [0-9]+-[0-9]+-[0-9a-f]{12}$ ]]
  noted 'dropped 3 inherited token word\(s\)'
}

@test "--issue with a bad name exits 2 before the command runs" {
  local bad
  for bad in 'a b' '../x' ''; do
    run --separate-stderr catt bash "$L" --issue "$bad" -- touch "$TMP/ran"
    [ "$status" -eq 2 ]
    [[ "$stderr" == "long-run: usage: "* ]]
    [ ! -e "$TMP/ran" ]
  done
}

@test "an issue name of 129 characters runs uncontained with the note" {
  local name
  printf -v name '%0129d' 7
  run --separate-stderr catt bash "$L" --merge --issue "$name" -- bash -c "$PROBE; true" _ "$SD"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  noted 'uncontained: no usable project or issue'
}

@test "cmd: env, -u pairs and assignments are skipped; a suite_env value never reaches the entry" {
  run --separate-stderr catt bash "$L" --merge -- env -u FOO "API_KEY=s3cret" B=2 bash -c 'cat "$1"/run.*' _ "$SD"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\ncmd=bash -c cat '* ]]
  [[ "$output" != *s3cret* ]]
}

@test "cmd: whatever options env is given, no assigned value reaches the entry" {
  local -a opts=() rows=(--chdir=/tmp '--chdir /tmp' '-C /tmp' --ignore-environment '-iu FOO' '-iC /tmp' '--unset FOO' a.b=1)
  local row
  for row in "${rows[@]}"; do
    read -r -a opts <<<"$row"
    run --separate-stderr catt bash "$L" --merge -- env "${opts[@]}" "PATH=$PATH" API_KEY=s3cret bash -c 'cat "$1"/run.*' _ "$SD"
    [ "$status" -eq 0 ] || { echo "$row: rc $status" >&2; false; }
    [[ "$output" == *$'\ncmd=bash -c cat '* && "$output" != *s3cret* ]] || { echo "$row: $output" >&2; false; }
  done
  run --separate-stderr catt bash "$L" --merge -- env -S "API_KEY=s3cret cat $SD/run.*"
  [[ "$output" != *s3cret* ]]
  run --separate-stderr catt bash "$L" --merge -- env -S "API_KEY=s3cret bash -c 'cat $SD/run.*'"
  [ "$status" -eq 0 ]
  [[ $'\n'"$output"$'\n' == *$'\ncmd=env\n'* && "$output" != *s3cret* ]] || { echo "$output" >&2; false; }
}

# ---------------------------------------------------------------- Left behind

@test "left behind: a grandchild holding stdout and stderr and one in its own session are ended; the wrapper returns the run's bytes and code 0; no entry remains" {
  run --separate-stderr catt bash "$L" -- bash -c 'printf "out\n"; printf "err\n" >&2; exec bash "$1" "$2" hold own orphan' _ "$FAMILY" "$F"
  [ "$status" -eq 0 ]
  [ "$output" = out ]
  [ "$stderr" = err ]
  ended own orphan
  no_entry
  local log
  for log in out err; do
    [ "$(grep -c ' left behind: ended pid=[0-9]* comm=sleep$' "$LOGS/"*".$log.log")" -eq 2 ]
    [[ "$(tail -n 1 "$LOGS/"*".$log.log")" =~ ^\[long-run\]\ end\ .*\ rc=0$ ]]
  done
  run ! compgen -G "$SD/left.*"
}

@test "left behind: with kills failing the entry stays and stderr names the run" {
  run --separate-stderr catt DEVAGENT_RUNS_TEST_SEAMS=1 DEVAGENT_RUNS_KILL_FAILS=1 DEVAGENT_RUNS_GRACE_MS=100 \
    DEVAGENT_RUNS_BOUND_MS=300 bash "$L" --merge -- bash -c 'bash "$1" "$2" child; exit 5' _ "$FAMILY" "$F"
  [ "$status" -eq 5 ]
  alive child
  [ "$(entries)" -eq 1 ]
  local e
  e="$(compgen -G "$SD/run.*")"
  [ "$stderr" = "long-run: warning: processes of run ${e##*/run.} survived its clean-up; its registry entry is kept" ]
  noted 'left behind: survived pid=[0-9]+ comm=sleep'
  noted 'left behind: the entry is kept \(exit 4\)'
  [[ "$(last_line)" == *" rc=5" ]]
}

@test "left behind: more than twenty are counted in one line, and the log stays under its cap" {
  # The second run fills the least cap allowed until only some lines fit.
  local fill n more
  for fill in 1 998300; do
    run --separate-stderr catt bash "$L" --merge --log-cap 1000000 -- \
      bash -c 'head -c "$1" /dev/zero | tr "\0" x; echo; for i in $(seq 30); do sleep 120 > /dev/null 2>&1 < /dev/null & done' _ "$fill"
    [ "$status" -eq 0 ]
    n="$(notes 'left behind: ended pid=[0-9]+ comm=(sleep|bash)')"
    more="$(sed -n 's/^.* left behind: \([0-9]*\) more$/\1/p' "$LOGS/"*.log)"
    [ "$((n + more))" -eq 30 ]
    if [ "$fill" -eq 1 ]; then [ "$n" -eq 20 ]; else [ "$n" -gt 0 ] && [ "$n" -lt 20 ]; fi
    [ "$(cat "$LOGS/"*.log | wc -c)" -le 1000000 ]
    [[ "$(last_line)" == *" rc=0" ]]
    rm -f "${LOGS:?}/$ID."*
  done
}

# ---------------------------------------------------------------- Told to stop

@test "terminated: TERM to the wrapper alone ends the run and its orphaned grandchild, exits 143 and removes the entry" {
  start_family child orphan own ignore
  alive run child orphan own ignore
  [ "$(entries)" -eq 1 ]
  stop_wrapper TERM
  [ "$RC" -eq 143 ]
  ended run child orphan own ignore
  no_entry
  noted 'left behind: ended pid=[0-9]+ comm=sleep'
  [[ "$(last_line)" == *" rc=143" ]]
}

# tree <pid> — it and its live descendants, one PID a line.
tree() {
  local p
  echo "$1"
  for p in $(ps -o pid= --ppid "$1"); do tree "$p"; done
}

@test "terminated: TERM to every process of the live tree at once, as Claude Code stops one, leaves nothing" {
  start_family child orphan own ignore
  alive run child orphan own ignore
  local -a all
  mapfile -t all < <(tree "$BG_PID")
  [[ " ${all[*]} " == *" $(cat "$F/run.pid") "* ]]
  [[ " ${all[*]} " != *" $(cat "$F/orphan.pid") "* ]]     # the one that is never told
  kill -s TERM "${all[@]}"
  bg_rc
  [ "$RC" -eq 143 ]
  ended run child orphan own ignore
  no_entry
  [ ! -s "$TMP/bg.err" ] || { cat "$TMP/bg.err" >&2; false; }
}

@test "terminated: HUP exits 129" {
  start_family orphan
  stop_wrapper HUP
  [ "$RC" -eq 129 ]
  ended run orphan
  no_entry
}

# A background job of a shell without job control ignores INT and QUIT; python
# gives the wrapper the defaults a foreground launch has.
FOREGROUND='import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL)
signal.signal(signal.SIGQUIT, signal.SIG_DFL)
os.execvp(sys.argv[1], sys.argv[1:])'

@test "terminated: INT from a foreground launch exits 130" {
  bg "$PY" -c "$FOREGROUND" bash "$L" --merge -- bash "$FAMILY" "$F" orphan stay
  wait_for test -e "$F/up"
  stop_wrapper INT
  [ "$RC" -eq 130 ]
  ended run orphan
  no_entry
}

@test "terminated: a second TERM during the clean-up changes nothing" {
  start_family child ignore
  kill -TERM "$BG_PID"
  sleep 0.05
  kill -TERM "$BG_PID" 2>/dev/null || true
  bg_rc
  [ "$RC" -eq 143 ]
  ended run child ignore
  no_entry
}

# ---------------------------------------------------------------- Killed outright

@test "killed: after KILL to the wrapper the run goes on; the next wrapper start of the session ends it, notes it and removes its entry" {
  start_family child own
  stop_wrapper KILL
  [ "$RC" -eq 137 ]
  alive run child own
  [ "$(entries)" -eq 1 ]
  run --separate-stderr catt bash "$L" --merge -- echo next
  [ "$status" -eq 0 ]
  [ "$output" = next ]
  [ -z "$stderr" ]
  ended run child own
  no_entry
  noted 'orphaned runs of this session: 1 killed, 0 already gone, 0 PID reused, 0 survived'
}

@test "killed: a wrapper started by the orphaned run ends neither that run nor itself" {
  bg bash "$L" --merge -- bash -c '
    echo "$$" > "$2/run.pid"; : > "$2/up"
    until [ -e "$2/go1" ]; do sleep 0.05; done
    bash "$1" --merge -- echo inner > "$2/inner" 2>&1; echo "$?" > "$2/inner.rc"
    exec sleep 120' _ "$L" "$F"
  wait_for test -e "$F/up"
  stop_wrapper KILL
  : > "$F/go1"
  wait_for test -s "$F/inner.rc"
  [ "$(cat "$F/inner.rc")" = 0 ]
  [ "$(cat "$F/inner")" = inner ]
  alive run
  [ "$(entries)" -eq 1 ]
  run ! noted 'orphaned runs .*'
}

# ---------------------------------------------------------------- What stays the command's

@test "signals: a contained run starts with INT and QUIT at their defaults" {
  local mode
  for mode in --merge --; do
    bg "$PY" -c "$FOREGROUND" bash "$L" "$mode" grep '^SigIgn:' /proc/self/status
    bg_rc
    [ "$RC" -eq 0 ]
    # bits 1 and 2: INT and QUIT
    [ "$(( 16#$(awk '{print $2}' "$TMP/bg.out") & 6 ))" -eq 0 ]
  done
}

@test "exit code: a contained run killed by TERM gives 143 and an empty stderr" {
  local mode
  for mode in --merge --; do
    run --separate-stderr catt bash "$L" "$mode" bash -c 'kill -TERM $$'
    [ "$status" -eq 143 ]
    [ -z "$output" ]
    [ -z "$stderr" ]
  done
}

@test "stdin: a contained run reads the wrapper's stdin; with stdin closed it still starts" {
  local got
  got="$(printf 'one\ntwo\n' | catt bash "$L" --merge -- cat)"
  [ "$got" = $'one\ntwo' ]
  got="$(catt bash "$L" --merge -- echo up <&-)"
  [ "$got" = up ]
  no_entry
}

@test "concurrent: two contained runs of one session leave each other's processes and entries alone" {
  local first
  mkdir -p "$F.2"
  start_family child
  first="$BG_PID"
  bg bash "$L" --merge -- bash "$FAMILY" "$F.2" child stay
  wait_for test -e "$F.2/up"
  [ "$(entries)" -eq 2 ]
  : > "$F.2/go"
  bg_rc
  [ "$RC" -eq 0 ]
  run ! running "$(cat "$F.2/child.pid")"
  alive run child
  [ "$(entries)" -eq 1 ]
  running "$first"
}

@test "prune: a 15-day-old session directory is kept while its entry's run lives and goes once nothing of it is left" {
  local e old
  # one process: family.sh's loop has a short-lived sleep that would outlive it
  bg "CLAUDE_CODE_SESSION_ID=$OTHER" bash "$L" --merge -- \
    bash -c 'echo "$$" > "$1/run.pid"; : > "$1/up"; exec sleep 120' _ "$F"
  wait_for test -e "$F/up"
  stop_wrapper KILL
  e="$(compgen -G "$WD/$OTHER/run.*")"
  # its helper would tidy up by itself when the run ends
  pkill -KILL -f "_longrun_sweep.py watch $e"
  old="@$(( $(date +%s) - 15 * 86400 ))"
  touch -d "$old" "$WD/$OTHER"/* "$WD/$OTHER"
  run --separate-stderr bash "$L" echo hi
  [ "$status" -eq 0 ]
  [ -e "$e" ]
  alive run
  kill -KILL "$(cat "$F/run.pid")"
  wait_for ended run
  touch -d "$old" "$WD/$OTHER"/* "$WD/$OTHER"
  run --separate-stderr bash "$L" echo hi
  [ "$status" -eq 0 ]
  [ ! -e "$WD/$OTHER" ]
}

@test "limits: a grandchild started with env -i survives the run's normal exit" {
  run --separate-stderr catt bash "$L" --merge -- bash "$FAMILY" "$F" child bare
  [ "$status" -eq 0 ]
  ended child
  alive bare
  no_entry
}

@test "nesting: a process left by a nested wrapper's run is ended by the outer run's normal exit" {
  run --separate-stderr catt bash "$L" --merge -- bash -c '
    bash "$1" --merge -- bash "$2" "$3" child
    kill -0 "$(cat "$3/child.pid")" && echo "still there"' _ "$L" "$FAMILY" "$F"
  [ "$status" -eq 0 ]
  [ "$output" = "still there" ]
  ended child
  no_entry
}

# ---------------------------------------------------------------- Real bats, wrapped

# wrapped_bats <fixture> — real bats on tests/fixtures/watchdog/<fixture>.bats.txt
# under the wrapper, without this test's own BATS_* (scripts/born-red.sh has why).
# By path: a plain `bats` here is the outer run's internal script, first on PATH,
# which needs the BATS_ROOT that is scrubbed.
wrapped_bats() {
  local v
  local -a scrub=()
  cp "$PLUGIN_ROOT/tests/fixtures/watchdog/$1.bats.txt" "$TMP/$1.bats"
  while IFS= read -r v; do scrub+=(-u "$v"); done < <(compgen -e | grep '^BATS_')
  run --separate-stderr catt "FAMILY=$FAMILY" "FAMILY_DIR=$F" "LONG_RUN=$L" \
    bash "$L" --merge -- env "${scrub[@]}" "$BATS_ROOT/bin/bats" --tap "$TMP/$1.bats"
}

@test "wrapped bats: a test's plain background process is ended by the outer run's normal exit" {
  wrapped_bats leftover
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "${lines[1]}" = "ok 1 leaves a process behind" ]
  ended leaf
  noted 'left behind: ended pid=[0-9]+ comm=sleep'
  no_entry
}

@test "wrapped bats: a test whose own wrapper, with its own DA_HOME, is killed leaves a process that the outer run's normal exit ends" {
  wrapped_bats killed-wrapper
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "${lines[1]}" = "ok 1 kills its own wrapper" ]
  ended run child
  noted 'left behind: ended pid=[0-9]+ comm=sleep'
  no_entry
}

# ---------------------------------------------------------------- The helper

@test "helper: a TERM, and an INT, before the helper is ready still ends the run" {
  local sig base="$F"
  shim ': > "$HELPER_UP"; [[ " $* " == *" --now "* ]] || sleep 1'
  for sig in TERM:143 INT:130; do
    F="$base.${sig%:*}"
    mkdir -p "$F"
    bg "PATH=$SHIM:$PATH" "HELPER_UP=$F/helper.up" \
      "$PY" -c "$FOREGROUND" bash "$L" --merge -- bash "$FAMILY" "$F" child orphan stay
    wait_for test -e "$F/up"
    wait_for test -e "$F/helper.up"
    alive run child orphan
    stop_wrapper "${sig%:*}"
    [ "$RC" -eq "${sig#*:}" ]
    ended run child orphan
    no_entry
  done
  F="$base"
}

@test "helper: one that is killed leaves the wrapper's stderr empty, and the run's leftovers are still ended" {
  start_family child
  local helper
  helper="$(pgrep -P "$BG_PID" -f '_longrun_sweep\.py watch')"
  alive child run
  kill -KILL "$helper"
  touch "$F/go"
  bg_rc
  [ "$RC" -eq 0 ]
  ended child run
  no_entry
  [ ! -s "$TMP/bg.err" ] || { cat "$TMP/bg.err" >&2; false; }
}

@test "helper: a short run starts one sweeper" {
  shim 'echo "$*" >> "$CALLS"'
  run --separate-stderr catt "PATH=$SHIM:$PATH" "CALLS=$TMP/calls" bash "$L" --merge -- true
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$TMP/calls")" -eq 1 ]
  no_entry
}

# Exported to the wrapper: note each signal bash sends, and whether its target exists.
kill() {
  local state=gone
  [[ ! -e "/proc/${*: -1}" ]] || state=there
  [[ -z "${KILLS:-}" ]] || printf '%s %s\n' "$state" "$*" >> "$KILLS"
  builtin kill "$@"
}

no_helper() { ! pgrep -P "$BG_PID" -f '_longrun_sweep[.]py' >/dev/null; }

@test "helper: once it has exited, neither the run's end nor a TERM signals its old PID" {
  local how
  export -f kill
  # Control: the noting works, and a helper that is still there is told.
  shim '[[ " $* " == *" --now "* ]] || sleep 1'
  catt "KILLS=$TMP/control" "PATH=$SHIM:$PATH" bash "$L" --merge -- true
  grep -q '^there -USR1 ' "$TMP/control"
  for how in end TERM; do
    rm -f "$F/holder.pid"
    # The holder lists no token, so the helper ends and leaves it with the pipe.
    # shellcheck disable=SC2016
    bg "KILLS=$TMP/kills.$how" bash "$L" --merge -- \
      bash -c 'env -i "$2" 300 & echo "$!" > "$1/holder.pid"' _ "$F" "$(type -P sleep)"
    wait_for test -s "$F/holder.pid"
    wait_for no_entry
    wait_for no_helper
    running "$BG_PID"
    if [ "$how" = end ]; then
      builtin kill -KILL "$(cat "$F/holder.pid")"
      bg_rc
      [ "$RC" -eq 0 ]
    else
      builtin kill -TERM "$BG_PID"
      bg_rc
      [ "$RC" -eq 143 ]
      builtin kill -KILL "$(cat "$F/holder.pid")"
    fi
    run ! grep '^gone' "$TMP/kills.$how"
  done
}

@test "helper: a short run whose process could not be added to its entry still returns" {
  # USR1 is lost while the helper is starting, so only the pipeline's end can tell it.
  shim '[[ " $* " == *" --now "* ]] || sleep 1'
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\n%q "$@" || exit\n[[ "${*: -1}" != */run.* ]] || chmod 0400 "${*: -1}"\n' "$(type -P mv)" > "$SHIM/mv"
  chmod +x "$SHIM/mv"
  # shellcheck disable=SC2016
  run --separate-stderr catt "PATH=$SHIM:$PATH" timeout -k 5 60 bash "$L" --merge -- \
    bash -c 'grep -c "^run_pid=" "$1"/run.* || true' _ "$SD"
  [ "$status" -eq 0 ]
  [ "$output" = 0 ]
  no_entry
}
