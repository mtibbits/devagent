#!/usr/bin/env bats
# tests/launch.bats — #1152: /devagent:launch --list and --watch. scripts/lib/hosts.sh
# picks the ssh program and makes the one hardened ssh call; scripts/launch.sh fans
# the per-machine queries out and draws the table (scripts/lib/launch_table.py).
# The [hosts] rules are pinned in tests/test_hosts.py and the table text in
# tests/test_launch_table.py; this file pins the processes. Its Git Bash leg is
# tests/launch-gitbash.bats.
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/launch-fixture'
. "$(dirname "$BATS_TEST_FILENAME")/lib/changelog-text.bash"

setup() {
  launch_setup
  LAUNCH="$PLUGIN_ROOT/scripts/launch.sh"
}

teardown() { teardown_tmp_devagent_home; }

# The hardened argv after the program, for <dest>, spelled out literally: this text
# is the decision (imPlan Task 2), so it is not read back from hosts.sh.
_want_argv() {
  printf '%s\0' -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no \
    -o CheckHostIP=no -o ConnectTimeout=5 -T "$1" \
    "sh -c 'PATH=\"\$PATH:\$HOME/.local/bin\"; export PATH; exec claude agents --json --all'"
}

# _hosts_lib — source hosts.sh into the test shell, as launch.sh does.
_hosts_lib() {
  _DEVAGENT_NO_ENTRY_BEAT=1
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/hosts.sh"
}

# _query_ssh_entries <this-hostname> — resolve the config, pick the program and start
# one hosts_ssh_start job per ssh-mode entry, then wait for each, as launch.sh's fan-out
# does (hosts_ssh, the foreground form, has its own legs below).
_query_ssh_entries() {
  local i
  _hosts_lib
  hosts_resolve "$DA_HOME/config.toml" "$1"
  hosts_ssh_program_resolve
  for i in "${!HOSTS_MODES[@]}"; do
    [[ "${HOSTS_MODES[$i]}" == ssh ]] || continue
    hosts_ssh_start 10 "${HOSTS_DESTS[$i]}" "$HOSTS_REMOTE_LIST_CMD" \
      "$BATS_TEST_TMPDIR/$i.out" "$BATS_TEST_TMPDIR/$i.err"
    wait "$HOSTS_SSH_PID" || true
  done
}

_three_entries() {
  write_cfg <<'EOF'
[hosts.lap]
hostname = "lap"
[hosts.nuc]
hostname = "nuc-1"
ssh = "nuc"
[hosts.desk]
hostname = "desk"
ssh = "me@desk"
EOF
}

# --- Task 2: hosts.sh ---

@test "ssh: every call passes exactly the hardened options and the fixed command" {
  _three_entries
  stub_ssh_at "$STUBBIN/ssh"
  stub_uname Linux
  _query_ssh_entries lap
  [ "$(ssh_calls)" -eq 2 ]
  local f matched=0
  for f in "$LOG"/ssh.*; do
    if cmp -s <(_want_argv nuc) "$f" || cmp -s <(_want_argv me@desk) "$f"; then
      matched=$((matched + 1))
    fi
  done
  [ "$matched" -eq 2 ]
  # Positive control, then nothing relaxing host-key checking.
  [ "$(cat "$LOG"/ssh.* | tr '\0' '\n' | grep -c 'StrictHostKeyChecking=yes')" -eq 2 ]
  [ "$(cat "$LOG"/ssh.* | tr '\0' '\n' \
       | grep -cE 'StrictHostKeyChecking=(no|off|accept-new)|UserKnownHostsFile|GlobalKnownHostsFile|KnownHostsCommand')" -eq 0 ]
}

@test "ssh: the remote command is the same fixed text for every entry" {
  write_cfg <<'EOF'
[hosts.h1]
hostname = "h1"
ssh = "a@h1"
[hosts.h2]
hostname = "h2"
ssh = "h2"
EOF
  stub_ssh_at "$STUBBIN/ssh"
  stub_uname Linux
  _query_ssh_entries lap
  [ "$(ssh_calls)" -eq 2 ]
  local f dests=() rest=()
  for f in "$LOG"/ssh.*; do
    # 13 elements: ten -o words, -T, the destination (12th), the command.
    [ "$(tr '\0' '\n' < "$f" | wc -l)" -eq 13 ]
    dests+=("$(tr '\0' '\n' < "$f" | sed -n '12p')")
    rest+=("$(tr '\0' '\n' < "$f" | sed '12d')")
  done
  [ "${rest[0]}" = "${rest[1]}" ]
  [ "$(printf '%s\n' "${dests[@]}" | sort | tr '\n' ' ')" = "a@h1 h2 " ]
}

@test "ssh: an empty or dash-led destination runs nothing and returns 2" {
  stub_ssh_at "$STUBBIN/ssh"
  stub_uname Linux
  _hosts_lib
  hosts_ssh_program_resolve
  local rc
  for d in "" "-oProxyCommand=x"; do
    rc=0
    hosts_ssh 5 "$d" "$HOSTS_REMOTE_LIST_CMD" || rc=$?
    [ "$rc" -eq 2 ]
  done
  [ "$(ssh_calls)" -eq 0 ]
}

@test "ssh: the foreground hosts_ssh passes the same hardened argv" {
  stub_ssh_at "$STUBBIN/ssh"
  stub_uname Linux
  _hosts_lib
  hosts_ssh_program_resolve
  hosts_ssh 5 nuc "$HOSTS_REMOTE_LIST_CMD" >/dev/null
  [ "$(ssh_calls)" -eq 1 ]
  cmp -s <(_want_argv nuc) "$LOG"/ssh.*
}

@test "ssh: hosts_ssh_start refuses an empty or dash-led destination" {
  stub_ssh_at "$STUBBIN/ssh"
  stub_uname Linux
  _hosts_lib
  hosts_ssh_program_resolve
  local rc=0
  hosts_ssh_start 5 -x "$HOSTS_REMOTE_LIST_CMD" /dev/null /dev/null || rc=$?
  [ "$rc" -eq 2 ]
  rc=0
  hosts_ssh_start 5 "" "$HOSTS_REMOTE_LIST_CMD" /dev/null /dev/null || rc=$?
  [ "$rc" -eq 2 ]
  [ "$(ssh_calls)" -eq 0 ]
}

@test "ssh: hosts_ssh returns the program's exit status" {
  stub_ssh_at "$STUBBIN/ssh"
  stub_uname Linux
  echo 255 > "$FIX/nuc.rc"
  _hosts_lib
  hosts_ssh_program_resolve
  local rc=0
  hosts_ssh 5 nuc "$HOSTS_REMOTE_LIST_CMD" || rc=$?
  [ "$rc" -eq 255 ]
}

@test "ssh: hosts_resolve passes hosts.py's refusal through" {
  write_cfg <<'EOF'
[hosts.nuc]
hostname = "nuc"
ssh = "-x"
EOF
  _hosts_lib
  local rc=0 err
  err="$(hosts_resolve "$DA_HOME/config.toml" lap 2>&1)" || rc=$?
  [ "$rc" -eq 3 ]
  [ "$err" = "launch: config: [hosts.nuc]: ssh must not start with '-'" ]
}

@test "ssh: hosts_resolve sets the record arrays" {
  _three_entries
  printf '[launch]\nssh_program = "C:/x y/ssh.exe"\n' >> "$DA_HOME/config.toml"
  _hosts_lib
  hosts_resolve "$DA_HOME/config.toml" LAP
  [ "${HOSTS_NAMES[*]}" = "lap nuc desk" ]
  [ "${HOSTS_MODES[*]}" = "local ssh ssh" ]
  [ "${HOSTS_DESTS[*]}" = "- nuc me@desk" ]
  [ "$HOSTS_SSH_PROGRAM_CFG" = "C:/x y/ssh.exe" ]
  [ "$(printf '%s\n' "$HOSTS_RECORDS" | head -n 1)" = "P	C:/x y/ssh.exe" ]
}

@test "ssh program: Windows uses SystemRoot's OpenSSH when it exists" {
  _three_entries
  stub_uname MINGW64_NT-10.0-26100
  export SYSTEMROOT="$BATS_TEST_TMPDIR/win"
  stub_ssh_at "$SYSTEMROOT/System32/OpenSSH/ssh.exe" winssh
  stub_ssh_at "$STUBBIN/ssh"
  _query_ssh_entries lap
  [ "$(ssh_calls winssh)" -eq 2 ]
  [ "$(ssh_calls)" -eq 0 ]
}

@test "ssh program: Windows reads SystemRoot when SYSTEMROOT is unset" {
  _three_entries
  stub_uname MSYS_NT-10.0-26100
  unset SYSTEMROOT
  export SystemRoot="$BATS_TEST_TMPDIR/win"
  stub_ssh_at "$SystemRoot/System32/OpenSSH/ssh.exe" winssh
  stub_ssh_at "$STUBBIN/ssh"
  _query_ssh_entries lap
  [ "$(ssh_calls winssh)" -eq 2 ]
  [ "$(ssh_calls)" -eq 0 ]
}

@test "ssh program: Windows without OpenSSH falls back to ssh" {
  _three_entries
  stub_uname MINGW64_NT-10.0-26100
  export SYSTEMROOT="$BATS_TEST_TMPDIR/win"
  mkdir -p "$SYSTEMROOT/System32"
  stub_ssh_at "$STUBBIN/ssh"
  _query_ssh_entries lap
  [ "$(ssh_calls)" -eq 2 ]
}

@test "ssh program: [launch] ssh_program overrides the Windows default" {
  _three_entries
  printf '[launch]\nssh_program = "%s"\n' "$BATS_TEST_TMPDIR/myssh" >> "$DA_HOME/config.toml"
  stub_uname MINGW64_NT-10.0-26100
  export SYSTEMROOT="$BATS_TEST_TMPDIR/win"
  stub_ssh_at "$SYSTEMROOT/System32/OpenSSH/ssh.exe" winssh
  stub_ssh_at "$BATS_TEST_TMPDIR/myssh" myssh
  stub_ssh_at "$STUBBIN/ssh"
  _query_ssh_entries lap
  [ "$(ssh_calls myssh)" -eq 2 ]
  [ "$(ssh_calls winssh)" -eq 0 ]
  [ "$(ssh_calls)" -eq 0 ]
}

@test "ssh program: Linux ignores SYSTEMROOT" {
  _three_entries
  stub_uname Linux
  export SYSTEMROOT="$BATS_TEST_TMPDIR/win"
  stub_ssh_at "$SYSTEMROOT/System32/OpenSSH/ssh.exe" winssh
  stub_ssh_at "$STUBBIN/ssh"
  _query_ssh_entries lap
  [ "$(ssh_calls)" -eq 2 ]
  [ "$(ssh_calls winssh)" -eq 0 ]
}

# --- Task 4: launch.sh ---

NO_OTHERS='launch: no other machines are configured; add [hosts.<name>] tables to config.toml (see docs/configuration.md, "Hosts")'

# _answer <dest|local> — that machine's claude answers one interactive session named
# on-<dest>, so each machine's row can be found by name.
_answer() {
  printf '[{"kind":"interactive","status":"busy","name":"on-%s","cwd":"/w/p","startedAt":0,"pid":1}]\n' \
    "$1" > "$FIX/$1.out"
}

# _stubs <this-hostname> — the usual stubs: hostname, Linux uname, ssh and claude.
_stubs() {
  stub_hostname "$1"
  stub_uname Linux
  stub_ssh_at "$STUBBIN/ssh"
  stub_claude
}

# _row <host> — the table row whose HOST cell is <host>.
_row() {
  printf '%s\n' "$output" | grep -E "^(  |! )$1 " | head -n 1
}

@test "list: three machines print one table" {
  _three_entries
  _stubs lap
  _answer local; _answer nuc; _answer me@desk
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [[ "${lines[0]}" == "  HOST  KIND"* ]]
  [[ "$(_row lap)" == *"on-local"* ]]
  [[ "$(_row nuc)" == *"on-nuc"* ]]
  [[ "$(_row desk)" == *"on-me@desk"* ]]
  [ "${#lines[@]}" -eq 4 ]
  [ "$(claude_calls)" -eq 1 ]
  [ "$(ssh_calls)" -eq 2 ]
  # Each ssh call launch.sh made is exactly the hardened argv (the AC's option check,
  # end to end).
  local f matched=0
  for f in "$LOG"/ssh.*; do
    if cmp -s <(_want_argv nuc) "$f" || cmp -s <(_want_argv me@desk) "$f"; then
      matched=$((matched + 1))
    fi
  done
  [ "$matched" -eq 2 ]
  # The local query asks for every session, as the remote command does.
  [ "$(tr '\0' ' ' < "$(ls "$LOG"/claude.*)")" = "agents --json --all " ]
}

@test "list: this machine is queried without ssh" {
  write_cfg <<'EOF'
[hosts.nuc]
hostname = "nuc"
ssh = "nuc"
EOF
  _stubs NUC
  _answer local
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [ "$(ssh_calls)" -eq 0 ]
  [ "$(claude_calls)" -eq 1 ]
  [[ "$(_row nuc)" == *"on-local"* ]]
  [ "${lines[-1]}" = "$NO_OTHERS" ]
}

@test "list: no matching entry labels this machine local" {
  write_cfg <<'EOF'
[hosts.nuc]
hostname = "nuc"
ssh = "nuc"
EOF
  _stubs lap
  _answer local; _answer nuc
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [[ "$(_row local)" == *"on-local"* ]]
  [[ "$(_row nuc)" == *"on-nuc"* ]]
  [ "$(ssh_calls)" -eq 1 ]
}

@test "list: an entry without ssh is local on its own machine and a note elsewhere" {
  write_cfg <<'EOF'
[hosts.lap]
hostname = "lap"
[hosts.nuc]
hostname = "nuc"
ssh = "nuc"
EOF
  _stubs lap
  _answer local; _answer nuc
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [[ "$(_row lap)" == *"on-local"* ]]
  [ "$(ssh_calls)" -eq 1 ]
  rm -f "${LOG:?}"/ssh.* "${LOG:?}"/claude.*
  stub_hostname nuc
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [[ "$(_row nuc)" == *"on-local"* ]]
  [ "${lines[-1]}" = "lap: not reachable from here (its [hosts] entry has no ssh)" ]
  [ "$(ssh_calls)" -eq 0 ]
  [ "$(claude_calls)" -eq 1 ]
}

@test "list: a failing ssh names the machine, exit status and last line; others print; exit 0" {
  _three_entries
  _stubs lap
  _answer local; _answer me@desk
  echo 255 > "$FIX/nuc.rc"
  printf 'warn\nssh: connect to host nuc port 22: Connection refused\n' > "$FIX/nuc.err"
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [[ "$(_row lap)" == *"on-local"* ]]
  [[ "$(_row desk)" == *"on-me@desk"* ]]
  [ "${lines[-1]}" = "nuc: ssh exit 255: ssh: connect to host nuc port 22: Connection refused" ]
}

@test "list: a machine that never answers is cut off at the query bound" {
  _three_entries
  _stubs lap
  _answer local; _answer me@desk
  touch "$FIX/nuc.hang"
  local t0=$SECONDS
  DEVAGENT_LAUNCH_QUERY_SECS=1 run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  (( SECONDS - t0 < 10 ))
  [ "${lines[-1]}" = "nuc: no answer within 1 s" ]
  [[ "$(_row lap)" == *"on-local"* ]]
  [[ "$(_row desk)" == *"on-me@desk"* ]]
  [ -s "$LOG/hang.pid" ]
  run ! kill -0 "$(cat "$LOG/hang.pid")"
}

@test "list: unparseable output becomes the machine's note" {
  _three_entries
  _stubs lap
  _answer local; _answer me@desk
  echo 'not json' > "$FIX/nuc.out"
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "nuc: unreadable output" ]
}

@test "list: no [hosts] table says no other machines are configured" {
  printf '[defaults]\nx = 1\n' | write_cfg
  _stubs lap
  _answer local
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [[ "$(_row local)" == *"on-local"* ]]
  [ "${lines[-1]}" = "$NO_OTHERS" ]
  [ "$(ssh_calls)" -eq 0 ]
}

@test "list: no config file lists this machine alone" {
  _stubs lap
  _answer local
  [ ! -e "$DA_HOME/config.toml" ]
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [[ "$(_row local)" == *"on-local"* ]]
  [ "${lines[-1]}" = "$NO_OTHERS" ]
}

@test "list: an invalid config exits 4" {
  printf '[hosts\n' | write_cfg
  _stubs lap
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 4 ]
  [ -z "$output" ]
  [ "$stderr" = "launch: config is not valid TOML: $DA_HOME/config.toml" ]
  [ "$(claude_calls)" -eq 0 ]
}

@test "list: a machine with no sessions gets its line" {
  _three_entries
  _stubs lap
  _answer local; _answer me@desk
  echo '[]' > "$FIX/nuc.out"
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "nuc: no sessions" ]
}

@test "list: no temporary files remain" {
  _three_entries
  _stubs lap
  _answer local; _answer nuc; _answer me@desk
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [ -z "$(ls -A "$TMPDIR")" ]
  run timeout -s INT 2 "$LAUNCH" --watch 1 3>&-
  [ -z "$(ls -A "$TMPDIR")" ]
}

# _refuse <stderr line>... — status 3, nothing on stdout, exactly those stderr lines,
# and no query ran.
_refuse() {
  _stubs lap
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  [ "$stderr" = "$(printf '%s\n' "$@")" ]
  [ "$(ssh_calls)" -eq 0 ]
  [ "$(claude_calls)" -eq 0 ]
}

@test "refuse: an entry without hostname" {
  printf '[hosts.nuc]\nssh = "nuc"\n' | write_cfg
  _refuse "launch: config: [hosts.nuc] has no hostname"
}

@test "refuse: two entries with the same hostname" {
  printf '[hosts.a]\nhostname = "NUC"\n[hosts.b]\nhostname = "nuc"\n' | write_cfg
  _refuse "launch: config: [hosts.a] and [hosts.b] have the same hostname 'NUC'"
}

@test "refuse: a name of local" {
  printf '[hosts.local]\nhostname = "x"\nssh = "x"\n' | write_cfg
  _refuse "launch: config: [hosts.local]: 'local' is reserved for this machine's rows when no entry matches it"
}

@test "refuse: a name outside the allowed characters" {
  printf '[hosts."a b"]\nhostname = "x"\nssh = "x"\n' | write_cfg
  _refuse "launch: config: [hosts.a b]: the name must match [A-Za-z0-9][A-Za-z0-9._-]{0,63}"
}

@test "refuse: an ssh value outside the allowed characters" {
  printf '[hosts.nuc]\nhostname = "x"\nssh = "nuc;id"\n' | write_cfg
  _refuse "launch: config: [hosts.nuc]: ssh may hold only letters, digits, '.', '_', '-' and '@' (1 to 255)"
}

@test "refuse: an ssh value starting with -" {
  printf '[hosts.nuc]\nhostname = "x"\nssh = "-oProxyCommand=x"\n' | write_cfg
  _refuse "launch: config: [hosts.nuc]: ssh must not start with '-'"
}

@test "refuse: a --watch SECS that is not a whole number from 1 up" {
  _stubs lap
  local v
  for v in 0 -3 1.5 abc '' 01; do
    run --separate-stderr "$LAUNCH" --watch "$v" 3>&-
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [ "$stderr" = "launch: --watch SECS must be a whole number from 1 up (got '$v')" ]
  done
  run --separate-stderr "$LAUNCH" --watch= 3>&-
  [ "$status" -eq 2 ]
  [ "$stderr" = "launch: --watch SECS must be a whole number from 1 up (got '')" ]
  [ "$(claude_calls)" -eq 0 ]
}

USAGE_BLOCK='usage: launch.sh --list | --watch [SECS] | <project> <issue> [<host>]
  --list                       print one table of the Claude sessions on this machine and every [hosts] machine
  --watch [SECS]               print it again SECS seconds after each table (a whole number from 1 up; default 30) until Ctrl+C
  <project> <issue> [<host>]   start a background session for that issue on the machine that has it, or on <host>'

@test "usage: no arguments, a host name and --frobnicate print usage and exit 2" {
  _stubs lap
  run --separate-stderr "$LAUNCH" 3>&-
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$stderr" = "$USAGE_BLOCK" ]
  run --separate-stderr "$LAUNCH" nuc 3>&-
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$stderr" = "launch: starting a session needs <project> <issue> [<host>] (got 1 argument)
$USAGE_BLOCK" ]
  run --separate-stderr "$LAUNCH" --frobnicate 3>&-
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$stderr" = "launch: unexpected argument '--frobnicate'
$USAGE_BLOCK" ]
  run --separate-stderr "$LAUNCH" --list extra 3>&-
  [ "$status" -eq 2 ]
  [ "${stderr%%$'\n'*}" = "launch: unexpected argument 'extra'" ]
  [ "$(claude_calls)" -eq 0 ]
}

@test "usage: an echoed argument has its control characters scrubbed" {
  _stubs lap
  run --separate-stderr "$LAUNCH" --list $'ev\x1b[31mil' 3>&-
  [ "$status" -eq 2 ]
  [ "${stderr%%$'\n'*}" = "launch: unexpected argument 'ev?[31mil'" ]
  run --separate-stderr "$LAUNCH" $'--x\ry' 3>&-
  [ "$status" -eq 2 ]
  [ "${stderr%%$'\n'*}" = "launch: unexpected argument '--x?y'" ]
}

@test "usage: --help exits 0 with the usage block on stdout" {
  local a
  for a in --help -h; do
    run --separate-stderr "$LAUNCH" "$a" 3>&-
    [ "$status" -eq 0 ]
    [ "$output" = "$USAGE_BLOCK" ]
    [ -z "$stderr" ]
  done
}

@test "query bound: DEVAGENT_LAUNCH_QUERY_SECS of 0, 601, 1e3 and x is a usage error" {
  _stubs lap
  local v
  for v in 0 601 1e3 x 0600; do
    DEVAGENT_LAUNCH_QUERY_SECS="$v" run --separate-stderr "$LAUNCH" --list 3>&-
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [ "$stderr" = "launch: DEVAGENT_LAUNCH_QUERY_SECS must be a whole number from 1 to 600 (got '$v')
$USAGE_BLOCK" ]
  done
  [ "$(claude_calls)" -eq 0 ]
  _answer local
  DEVAGENT_LAUNCH_QUERY_SECS=600 run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
}

@test "prereq: no timeout on PATH exits 5" {
  _stubs lap
  local nobin="$BATS_TEST_TMPDIR/nobin" d f
  mkdir -p "$nobin"
  for d in ${PATH//:/ }; do
    for f in "$d"/*; do
      [[ -x "$f" && ! -d "$f" ]] || continue
      [[ "${f##*/}" == timeout || -e "$nobin/${f##*/}" ]] && continue
      ln -s "$f" "$nobin/${f##*/}"
    done
  done
  PATH="$nobin" run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 5 ]
  [ -z "$output" ]
  [ "$stderr" = "launch: timeout not found on PATH" ]
  [ "$(claude_calls)" -eq 0 ]
}

@test "watch: --watch 1 draws the table at least twice in about three seconds" {
  if [[ "$IS_GIT_BASH" == 1 ]]; then
    skip "fork cost under Git Bash; the AC is measured on Linux CI"
  fi
  _three_entries
  _stubs lap
  _answer local; _answer nuc; _answer me@desk
  run timeout -s INT 3 "$LAUNCH" --watch 1 3>&-
  [ "$(printf '%s\n' "$output" | grep -c '^  HOST')" -ge 2 ]
  [ "$(printf '%s\n' "$output" | grep -cE '^launch: [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}, next draw 1 s after this table \(Ctrl\+C stops\)$')" -ge 2 ]
}

@test "watch: an interrupt kills the queries, removes the draw and exits 130 or 143" {
  _three_entries
  _stubs lap
  _answer local; _answer me@desk
  touch "$FIX/nuc.hang"
  DEVAGENT_LAUNCH_QUERY_SECS=60 run timeout --preserve-status -s INT 2 "$LAUNCH" --watch 5 3>&-
  [ "$status" -eq 130 ]
  [ -s "$LOG/hang.pid" ]
  run ! kill -0 "$(cat "$LOG/hang.pid")"
  [ -z "$(ls -A "$TMPDIR")" ]
  rm -f "${LOG:?}/hang.pid"
  DEVAGENT_LAUNCH_QUERY_SECS=60 run timeout --preserve-status -s TERM 2 "$LAUNCH" --list 3>&-
  [ "$status" -eq 143 ]
  [ -s "$LOG/hang.pid" ]
  run ! kill -0 "$(cat "$LOG/hang.pid")"
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "watch: a TERM to launch alone during the sleep stops it at once" {
  _three_entries
  _stubs lap
  _answer local; _answer nuc; _answer me@desk
  local pid rc=0 start
  "$LAUNCH" --watch 30 >"$BATS_TEST_TMPDIR/watch.out" 2>&1 3>&- &
  pid=$!
  start=$SECONDS
  sleep 2
  kill -TERM "$pid"
  wait "$pid" || rc=$?
  [ "$rc" -eq 143 ]
  (( SECONDS - start < 10 ))
  grep -q '^  HOST' "$BATS_TEST_TMPDIR/watch.out"   # positive control: one draw ran
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "watch: --slash refuses --watch and names the installed script" {
  _stubs lap
  _answer local
  local want="launch: --watch redraws until interrupted, which a slash command cannot do; in a terminal run: bash \"$PLUGIN_ROOT/scripts/launch.sh\" --watch [SECS]"
  local argv
  for argv in "--slash --watch" "--watch --slash" "--slash --watch abc" "--slash --watch=5"; do
    # shellcheck disable=SC2086  # word splitting is the point
    run --separate-stderr "$LAUNCH" $argv 3>&-
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [ "$stderr" = "$want" ]
  done
  run --separate-stderr "$LAUNCH" --slash --list 3>&-
  [ "$status" -eq 0 ]
  [[ "$(_row local)" == *"on-local"* ]]
}

@test "hermetic: DEVAGENT_LAUNCH_QUERY_SECS is in every scrub list" {
  grep -qE '^unset .*\bDEVAGENT_LAUNCH_QUERY_SECS\b' "$PLUGIN_ROOT/tests/lib/hermetic-env.bash"
  grep -q 'DEVAGENT_LAUNCH_QUERY_SECS' "$PLUGIN_ROOT/tests/README.md"
  # Positive control, then absent from the suite-child list (one-run knob, not a pin).
  grep -q 'SUITE_CHILD_UNSET=' "$PLUGIN_ROOT/scripts/lib/config.sh"
  child_list="$(sed -n '/^SUITE_CHILD_UNSET=/,/)/p' "$PLUGIN_ROOT/scripts/lib/config.sh")"
  [ -n "$child_list" ]
  run ! grep -q DEVAGENT_LAUNCH_QUERY_SECS <<<"$child_list"
}

@test "heartbeat: an unattended --list writes no entry beat" {
  _stubs lap
  _answer local
  local id=0f8fad5b-d9cb-469f-a165-70867728950e
  # Positive control: sourcing paths.sh unattended does beat.
  DEVAGENT_UNATTENDED=1 CLAUDE_CODE_SESSION_ID="$id" \
    bash -c 'source "$1/scripts/lib/paths.sh"' _ "$PLUGIN_ROOT"
  [ -e "$DA_HOME/state/watchdog/$id/script" ]
  rm -rf "${DA_HOME:?}/state/watchdog"
  DEVAGENT_UNATTENDED=1 CLAUDE_CODE_SESSION_ID="$id" \
    run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [ ! -e "$DA_HOME/state/watchdog/$id" ]
}

# --- Task 5: command doc ---

DOC_LAUNCH="$BATS_TEST_DIRNAME/../commands/launch.md"

# _fenced_block <pattern> — the body of the one ```bash block whose lines match
# <pattern> (fails unless exactly one block does).
_fenced_block() {
  python3 - "$DOC_LAUNCH" "$1" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
blocks = re.findall(r"^```bash\n(.*?)^```$", text, flags=re.S | re.M)
hits = [b for b in blocks if re.search(sys.argv[2], b)]
if len(hits) != 1:
    sys.exit("expected one block matching %r, found %d" % (sys.argv[2], len(hits)))
sys.stdout.write(hits[0])
PY
}

@test "command doc: the fenced line passes --slash and refuses --watch when run" {
  [ "$(grep -c 'scripts/launch.sh"' "$DOC_LAUNCH")" -eq 1 ]
  local line
  line="$(_fenced_block 'scripts/launch.sh"')"
  [ "$line" = 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/launch.sh" --slash $ARGUMENTS
' ] || [ "$line" = 'bash "${CLAUDE_PLUGIN_ROOT}/scripts/launch.sh" --slash $ARGUMENTS' ]
  _stubs lap
  _answer local
  CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" ARGUMENTS=--watch run --separate-stderr bash -c "$line" 3>&-
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$stderr" = "launch: --watch redraws until interrupted, which a slash command cannot do; in a terminal run: bash \"$PLUGIN_ROOT/scripts/launch.sh\" --watch [SECS]" ]
  CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" ARGUMENTS=--list run --separate-stderr bash -c "$line" 3>&-
  [ "$status" -eq 0 ]
  [[ "$(_row local)" == *"on-local"* ]]
}

@test "command doc: names the terminal recipe, the bound and the never-run rule" {
  grep -qF '## Watching in a terminal' "$DOC_LAUNCH"
  grep -qF 'installed_plugins.json' "$DOC_LAUNCH"
  grep -qF 'CLAUDE_CONFIG_DIR' "$DOC_LAUNCH"
  grep -qF 'DEVAGENT_LAUNCH_QUERY_SECS' "$DOC_LAUNCH"
  grep -qF 'Print these lines for the operator; never run them.' "$DOC_LAUNCH"
  grep -qF -- '--watch 30' "$DOC_LAUNCH"
  grep -qF 'description: List every Claude session on this machine and the machines in [hosts], or start a background session for an issue on one of them' "$DOC_LAUNCH"
  grep -qF 'argument-hint: "--list | <project> <issue> [<host>]"' "$DOC_LAUNCH"
}

# --- #1154: the start mode in the docs ---

@test "command doc: the exit map names 6, 7 and 8 and the fenced line runs" {
  local code
  for code in 6 7 8; do
    grep -qE "^- \*\*$code\*\*" "$DOC_LAUNCH" || { echo "exit $code not in the map" >&2; false; }
  done
  grep -qF '## Start a session' "$DOC_LAUNCH"
  grep -qF '## What a target needs' "$DOC_LAUNCH"
  grep -qF '## Stated limits' "$DOC_LAUNCH"
  grep -qF 'timeout: 150000' "$DOC_LAUNCH"
  local line
  line="$(_fenced_block 'scripts/launch.sh"')"
  stub_hostname lap
  printf '[project.devagent]\nsource_dir = "/s"\n[project.devagent.issue_source]\nbackend = "github"\nrepo = "a/b"\ndir_prefix = "Issue-"\n' > "$DA_HOME/config.toml"
  CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" ARGUMENTS="devagent x nuc" run --separate-stderr bash -c "$line" 3>&-
  [ "$status" -eq 2 ]
  [ "$stderr" = "launch: the issue must be a positive whole number (got 'x')" ]
}

@test "command doc: the stated limits carry the issue's list" {
  local limits phrase
  limits="$(awk '/^## Stated limits$/ { on = 1; next } on && /^## / { exit } on' "$DOC_LAUNCH")"
  for phrase in 'claude attach' 'claude stop' 'reboot' 'logs out' 'another machine' \
                'the session running launch' 'another folder' 'about an hour' \
                'a newer Claude Code'; do
    grep -qF -- "$phrase" <<<"$limits" || { echo "stated limits lack: $phrase" >&2; false; }
  done
}

@test "command doc: the never-run rule covers the start-mode remedies" {
  grep -qF 'Print every start-mode refusal and remedy line for the operator; never run them' "$DOC_LAUNCH"
  local cmd
  for cmd in 'claude attach' 'claude stop' 'claude rm'; do
    awk '/^## Start a session$/ { on = 1 } on && /^## What a target needs$/ { exit } on' "$DOC_LAUNCH" \
      | grep -qF "$cmd" || { echo "start section lacks $cmd" >&2; false; }
  done
}

@test "docs: FR-148, the changelog and the spec name the start mode" {
  run grep -A10 -E '^- FR-148:' "$PLUGIN_ROOT/docs/requirements.md"
  [ "$status" -eq 0 ]
  [[ "$output" == *"one session per project per machine"* ]]
  [[ "$output" == *"{refines: SR-12}"* ]]
  [ "$(grep -c '^- FR-148:' "$PLUGIN_ROOT/docs/requirements.md")" -eq 1 ]
  local cl; cl="$(changelog_text "$PLUGIN_ROOT")"
  # The bold title may wrap, as other entries' do.
  local flat="${cl//$'\n'/ }" re='- \*\*Added: [^*]*\(#1154\)\.\*\*'
  [[ "$flat" =~ $re ]]
  [[ "$cl" == *'/devagent:launch <project> <issue> <host>'* ]]
  [[ "$cl" == *'"worktree": {"bgIsolation": "none"}'* ]]
  local spec="$PLUGIN_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md"
  grep -qF '| `/devagent:launch <project> <issue> [<host>]` |' "$spec"
  grep -qF 'bgIsolation' "$spec"
  grep -qF 'bgIsolation' "$PLUGIN_ROOT/commands/launch.md"
  grep -qF 'launch-target.sh' "$spec"
  grep -qF 'launch_start.py' "$spec"
  grep -qF '<project> <issue> [<host>]' "$PLUGIN_ROOT/README.md"
}

@test "docs: spec §13.1, FR-143, FR-148 and the changelog name launch as the one reader that acts on platform" {
  # #1156: the "acts on nothing" stance of #1146 is amended in every home.
  local spec="$PLUGIN_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md" s131
  s131="$(awk '/^### 13\.1/ { on = 1 } on && /^### 13\.2/ { exit } on' "$spec")"
  [[ "$s131" == *'/devagent:launch'* ]]
  [[ "$s131" != *'devagent never acts on the value'* ]]
  [[ "$s131" == *'uname_platform'* ]]
  local req="$PLUGIN_ROOT/docs/requirements.md"
  [[ "$(grep -A8 '^- FR-148:' "$req")" == *platform* ]]
  [[ "$(grep -A8 '^- FR-150:' "$req")" == *platform* ]]
  [[ "$(grep -A3 '^- FR-143:' "$req")" == *'/devagent:launch'* ]]
  [[ "$(grep -A8 'The ask (#1155)' "$spec")" == *'"os"'* ]]
  local cl; cl="$(changelog_text "$PLUGIN_ROOT")"
  local flat="${cl//$'\n'/ }" re='- \*\*Added: [^*]*\(#1156\)\.\*\*'
  [[ "$flat" =~ $re ]]
}

@test "command doc: the platform section, the relay map and the stated limits" {
  grep -qx "## The issue's platform" "$DOC_LAUNCH"
  grep -qF 'run it by hand' "$DOC_LAUNCH"
  grep -qF 'does not report its platform' "$DOC_LAUNCH"
  local limits
  limits="$(awk '/^## Stated limits$/ { on = 1; next } on && /^## / { exit } on' "$DOC_LAUNCH")"
  [[ "$limits" == *'WBS.md'* ]]
  [[ "$limits" == *'#1148'* ]]
  [[ "$limits" == *'Finish it by hand'* ]]
}

# _plant_install <config-dir> <json> — installed_plugins.json under <config-dir> and a
# launch.sh stand-in under <config-dir>/inst/scripts that echoes its argv.
_plant_install() {
  mkdir -p "$1/plugins" "$1/inst/scripts"
  printf '%s\n' "$2" > "$1/plugins/installed_plugins.json"
  printf '#!/usr/bin/env bash\necho "planted $*"\n' > "$1/inst/scripts/launch.sh"
}

@test "command doc: the terminal recipe runs the installPath's launch.sh" {
  local recipe cfg="$BATS_TEST_TMPDIR/cfg"
  recipe="$(_fenced_block 'installed_plugins.json')"
  _plant_install "$cfg" "{\"version\": 2, \"plugins\": {\"other@x\": [{\"installPath\": \"$BATS_TEST_TMPDIR/nope\"}], \"devagent@devagent\": [{\"scope\": \"user\", \"installPath\": \"$cfg/inst\"}]}}"
  CLAUDE_CONFIG_DIR="$cfg" run --separate-stderr bash -c "$recipe"
  [ "$status" -eq 0 ]
  [ "$output" = "planted --watch 30" ]
  # HOME/.claude is the default when CLAUDE_CONFIG_DIR is unset.
  local home="$BATS_TEST_TMPDIR/home"
  _plant_install "$home/.claude" "{\"plugins\": {\"devagent@m\": [{\"installPath\": \"$home/.claude/inst\"}]}}"
  HOME="$home" run --separate-stderr env -u CLAUDE_CONFIG_DIR bash -c "$recipe"
  [ "$status" -eq 0 ]
  [ "$output" = "planted --watch 30" ]
}

@test "command doc: the terminal recipe fails with a message when nothing matches" {
  local recipe cfg="$BATS_TEST_TMPDIR/cfg"
  recipe="$(_fenced_block 'installed_plugins.json')"
  _plant_install "$cfg" "{\"plugins\": {\"devagentx@m\": [{\"installPath\": \"$cfg/inst\"}]}}"
  CLAUDE_CONFIG_DIR="$cfg" run --separate-stderr bash -c "$recipe"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *"devagent's launch.sh not found"* ]]
  CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/empty" run --separate-stderr bash -c "$recipe"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *"devagent's launch.sh not found"* ]]
}

# --- Task 6: docs ---

# _hosts_section — docs/configuration.md from "## Hosts" to the next "## " heading.
_hosts_section() {
  awk '/^## Hosts$/ { on = 1; print; next } on && /^## / { exit } on { print }' \
    "$PLUGIN_ROOT/docs/configuration.md"
}

@test "docs: configuration.md documents [hosts] and [launch]" {
  local section opt
  section="$(_hosts_section)"
  [ -n "$section" ]
  for opt in BatchMode=yes StrictHostKeyChecking=yes UpdateHostKeys=no CheckHostIP=no \
             ConnectTimeout=5 ssh_program '[hosts.<name>]' 'Permission denied (publickey)' \
             default_host_id 'Unknown keys' "launch: config: [hosts.<n>] has no hostname" \
             '`[launch]` is per machine'; do
    grep -qF -- "$opt" <<<"$section" || { echo "missing: $opt" >&2; return 1; }
  done
  # The anatomy excerpt carries the commented tables.
  grep -qE '^# \[hosts\.' "$PLUGIN_ROOT/docs/configuration.md"
}

@test "docs: the skeleton carries the commented tables and still parses" {
  local skel="$PLUGIN_ROOT/templates/config.toml.skel" rendered="$BATS_TEST_TMPDIR/skel.toml"
  grep -qE '^# \[hosts\.' "$skel"
  grep -qE '^# ssh_program' "$skel"
  grep -qF 'the same table can be copied to every machine' "$skel"
  grep -qF '[launch] is per machine' "$skel"
  # The sample program value is not offered for copying to every machine.
  run ! grep -qE '^# ssh_program = "C:/' "$skel"
  sed 's/{{[A-Z_]*}}/p/g' "$skel" > "$rendered"
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" validate "$rendered"
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" list-tables "$rendered"
  [ "$status" -eq 0 ]
  [[ "$output" == *"project.p"* ]]        # positive control: the tables are listed
  run ! grep -qE '^(hosts|launch)' <<<"$output"
}

@test "docs: FR-144 names the table" {
  run grep -A6 -E '^- FR-144:' "$PLUGIN_ROOT/docs/requirements.md"
  [ "$status" -eq 0 ]
  [[ "$output" == *"one table"* ]]
  [[ "$output" == *"host-key checking"* ]]
  [[ "$output" == *"{refines: SR-12}"* ]]
  [ "$(grep -c '^- FR-144:' "$PLUGIN_ROOT/docs/requirements.md")" -eq 1 ]
}

@test "docs: the spec carries the tables, the command row and the helpers" {
  local spec="$PLUGIN_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md"
  grep -qE '^# \[hosts\.' "$spec"
  grep -qF '`[hosts.<name>]` (#1152)' "$spec"
  grep -qF '| `/devagent:launch --list` |' "$spec"
  grep -qF 'hosts.py + hosts.sh' "$spec"
  grep -qF 'launch_table.py' "$spec"
}

@test "docs: the changelog entry names the command" {
  local cl; cl="$(changelog_text "$PLUGIN_ROOT")"
  [[ "$cl" == *'/devagent:launch'* ]]
  # The bold title may wrap, as other entries' do.
  local flat="${cl//$'\n'/ }" re='- \*\*Added: [^*]*\(#1152\)\.\*\*'
  [[ "$flat" =~ $re ]]
}

# --- #1155: which machine has the issue, in the docs ---

@test "command doc: which machine has the issue, the stale record and the cleanup warning" {
  grep -qF '## Which machine has the issue' "$DOC_LAUNCH"
  grep -qF '## A stale record' "$DOC_LAUNCH"
  grep -qF 'Do not run cleanup' "$DOC_LAUNCH"
  grep -qF '[pulled]' "$DOC_LAUNCH"
  grep -qF 'has no ssh' "$DOC_LAUNCH"
  grep -qF 'timeout: 150000' "$DOC_LAUNCH"
  grep -qF 'up to about 115' "$DOC_LAUNCH"
}

@test "docs: the new FR, the changelog, pull, cleanup, concurrency and the spec name [pulled]" {
  run grep -A6 -E '^- FR-150:' "$PLUGIN_ROOT/docs/requirements.md"
  [ "$status" -eq 0 ]
  [[ "$output" == *"{refines: SR-12}"* ]]
  [ "$(grep -c '^- FR-150:' "$PLUGIN_ROOT/docs/requirements.md")" -eq 1 ]
  . "${BATS_TEST_DIRNAME}/lib/changelog-text.bash"
  local cl; cl="$(changelog_text "$PLUGIN_ROOT")"
  tr '\n' ' ' <<<"$cl" | grep -qE -- '- \*\*Added: [^*]*\(#1155\)\.\*\*'
  local spec="$PLUGIN_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md" f
  for f in commands/pull.md commands/cleanup.md docs/concurrency.md \
           docs/specs/2026-05-19-devagent-plugin-design.md templates/config.toml.skel; do
    grep -qF '[pulled]' "$PLUGIN_ROOT/$f" || { echo "$f lacks [pulled]" >&2; false; }
  done
  grep -qF -- '--ask' "$spec"
  grep -qF -- '[--ask]' "$spec"
}
