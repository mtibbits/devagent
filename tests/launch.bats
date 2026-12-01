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

# _query_ssh_entries <this-hostname> — resolve the config, pick the program and make
# one hosts_ssh call per ssh-mode entry, the way launch.sh's fan-out does.
_query_ssh_entries() {
  local i rc
  _hosts_lib
  hosts_resolve "$DA_HOME/config.toml" "$1"
  hosts_ssh_program_resolve
  for i in "${!HOSTS_MODES[@]}"; do
    [[ "${HOSTS_MODES[$i]}" == ssh ]] || continue
    rc=0
    hosts_ssh 10 "${HOSTS_DESTS[$i]}" "$HOSTS_REMOTE_LIST_CMD" >/dev/null 2>&1 || rc=$?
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
