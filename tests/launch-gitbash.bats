#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/launch-gitbash.bats — #1152: the Git Bash leg of /devagent:launch. Two tests,
# tagged so the `Git Bash tagged files` check runs them on Windows: the table drawn
# through the native python with stubbed machines (a session name outside cp1252,
# so the UTF-8 output path is exercised), and the real Windows OpenSSH default. The
# full behaviour is pinned, untagged, in tests/launch.bats.
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/launch-fixture'

setup() {
  launch_setup
  LAUNCH="$PLUGIN_ROOT/scripts/launch.sh"
}

teardown() { teardown_tmp_devagent_home; }

@test "gitbash: --list renders through the native python with stubbed machines" {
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
  stub_hostname lap
  stub_uname Linux
  stub_ssh_at "$STUBBIN/ssh"
  stub_claude
  local who
  for who in local nuc me@desk; do
    printf '[{"kind":"interactive","status":"busy","name":"\\u0142-%s","cwd":"C:\\\\Users\\\\u\\\\proj\\\\","startedAt":0,"pid":1}]\n' \
      "$who" > "$FIX/$who.out"
  done
  run --separate-stderr "$LAUNCH" --list 3>&-
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [[ "${lines[0]}" == "  HOST  KIND"* ]]
  [[ "$output" == *"  lap   interactive  busy   "$'\xc5\x82'"-local  "* ]]
  [[ "$output" == *"  nuc   interactive  busy   "$'\xc5\x82'"-nuc  "* ]]
  [[ "$output" == *"  desk  interactive  busy   "$'\xc5\x82'"-me@desk  proj"* ]]
  [[ "$output" != *$'\r'* ]]
  [ "${#lines[@]}" -eq 4 ]
}

@test "gitbash: the real SystemRoot OpenSSH is found" {
  if [[ "$IS_GIT_BASH" != 1 ]]; then
    skip "Git Bash only: the default reads the real SystemRoot"
  fi
  local root="${SYSTEMROOT:-${SystemRoot:-}}"
  [ -n "$root" ]
  local want
  want="$(cygpath -u "$root")/System32/OpenSSH/ssh.exe"
  if [[ ! -f "$want" ]]; then
    skip "runner has no Windows OpenSSH"
  fi
  _DEVAGENT_NO_ENTRY_BEAT=1
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/hosts.sh"
  PATH="${PATH#"$STUBBIN:"}"   # the real uname, not a stub
  # shellcheck disable=SC2034  # read by hosts_ssh_program_resolve
  HOSTS_SSH_PROGRAM_CFG=""
  hosts_ssh_program_resolve
  [ "$HOSTS_SSH_PROGRAM" = "$want" ]
}
