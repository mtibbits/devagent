#!/usr/bin/env bats
# tests/launch-start.bats — #1154: /devagent:launch <project> <issue> <host>.
# scripts/lib/hosts.sh quotes the three values and builds the one remote command
# (the locator); scripts/launch-target.sh decides and starts on the target;
# scripts/launch.sh checks the arguments and renders the answer. The rules and text
# are pinned in tests/test_launch_start.py; this file pins the processes.
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/launch-fixture'

setup() {
  launch_setup
  launch_target_setup
  LAUNCH="$PLUGIN_ROOT/scripts/launch.sh"
  TARGET="$PLUGIN_ROOT/scripts/launch-target.sh"
}

teardown() { teardown_tmp_devagent_home; }

_hosts_lib() {
  _DEVAGENT_NO_ENTRY_BEAT=1
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/hosts.sh"
}

# ---- Task 2: quoting and the locator ----------------------------------------

@test "quote: hosts_quote spells each value for sh" {
  _hosts_lib
  [ "$(hosts_quote "a b")" = "'a b'" ]
  [ "$(hosts_quote "it's")" = "'it'\\''s'" ]
  [ "$(hosts_quote "")" = "''" ]
}

# _dump_through_ssh <values…> — the values quoted into `sh -c 'printf …' x …`, sent
# by hosts_ssh to stub_ssh_exec; the remote printf's NUL dump lands in $BATS_TEST_TMPDIR/dump.
_dump_through_ssh() {
  local cmd v
  # shellcheck disable=SC2016  # expanded by the remote sh
  cmd='sh -c '\''printf "%s\0" "$@"'\'' x'
  for v in "$@"; do
    cmd+=" $(hosts_quote "$v")"
  done
  hosts_ssh 10 nuc "$cmd" > "$BATS_TEST_TMPDIR/dump"
}

@test "quote: hostile values arrive as single literal arguments" {
  _hosts_lib
  stub_ssh_exec "$STUBBIN/ssh-exec"
  HOSTS_SSH_PROGRAM="$STUBBIN/ssh-exec"
  # shellcheck disable=SC2016  # literal values under test
  local vals=('a b' "it's" '"q"' '$HOME' 'a;b' '`id`' $'a\nb' '-n' '--x=/y')
  local shells=(sh) s want got
  command -v dash >/dev/null 2>&1 && shells+=(dash)
  want="$(printf '%s\0' "${vals[@]}" | od -An -c)"
  for s in "${shells[@]}"; do
    STUB_SH="$s" _dump_through_ssh "${vals[@]}"
    got="$(od -An -c < "$BATS_TEST_TMPDIR/dump")"
    [ "$got" = "$want" ]
    [ "$(tr -cd '\0' < "$BATS_TEST_TMPDIR/dump" | wc -c)" -eq 9 ]
  done
}

@test "ssh: the launch call is the hardened argv with one remote word" {
  _hosts_lib
  stub_ssh_at "$STUBBIN/ssh"
  HOSTS_SSH_PROGRAM=ssh
  hosts_remote_launch_cmd devagent 42 75
  hosts_ssh 90 nuc "$HOSTS_REMOTE_CMD"
  local want
  want="sh -c $(hosts_quote "$HOSTS_REMOTE_LAUNCH_PROG") devagent-launch 'devagent' '42' '75'"
  printf '%s\0' -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no \
    -o CheckHostIP=no -o ConnectTimeout=5 -T nuc "$want" > "$BATS_TEST_TMPDIR/want"
  cmp "$BATS_TEST_TMPDIR/want" "$LOG"/ssh.*
  # the program is the locator: it reads installed_plugins.json and runs launch-target.sh
  [[ "$HOSTS_REMOTE_LAUNCH_PROG" == *installed_plugins.json* ]]
  [[ "$HOSTS_REMOTE_LAUNCH_PROG" == *launch-target.sh* ]]
}

@test "locator: no installed_plugins.json, or no devagent entry in it, prints v1 -" {
  _hosts_lib
  hosts_remote_launch_cmd devagent 42 75
  run --separate-stderr env HOME="$TGT_HOME" CLAUDE_CONFIG_DIR= sh -c "$HOSTS_REMOTE_CMD"
  [ "$status" -eq 0 ]
  [ "$output" = "devagent-launch v1 -" ]
  mkdir -p "$TGT_HOME/.claude/plugins"
  echo '{"version":2,"plugins":{"other@x":[{"installPath":"/x","version":"1.0.0"}]}}' \
    > "$TGT_HOME/.claude/plugins/installed_plugins.json"
  run --separate-stderr env HOME="$TGT_HOME" CLAUDE_CONFIG_DIR= sh -c "$HOSTS_REMOTE_CMD"
  [ "$output" = "devagent-launch v1 -" ]
}

@test "locator: the highest devagent version is run with the three values" {
  _hosts_lib
  local low="$BATS_TEST_TMPDIR/inst/3.4.0" high="$BATS_TEST_TMPDIR/inst/3.10.0"
  mkdir -p "$low/scripts" "$high/scripts"
  # shellcheck disable=SC2016  # expanded by the stub
  printf '#!/usr/bin/env bash\nprintf "%%s|" "%s" "$@"\n' "$high" > "$high/scripts/launch-target.sh"
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\necho WRONG\n' > "$low/scripts/launch-target.sh"
  mkdir -p "$TGT_HOME/.claude/plugins"
  printf '{"version":2,"plugins":{"devagent@devagent":[{"installPath":"%s","version":"3.4.0"},{"installPath":"%s","version":"3.10.0"}]}}\n' \
    "$low" "$high" > "$TGT_HOME/.claude/plugins/installed_plugins.json"
  hosts_remote_launch_cmd devagent "it's" 75
  run --separate-stderr env HOME="$TGT_HOME" CLAUDE_CONFIG_DIR= sh -c "$HOSTS_REMOTE_CMD"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "devagent-launch v1 3.10.0 $high" ]
  [ "${lines[1]}" = "$high|devagent|it's|75|" ]
}

@test "locator: CLAUDE_CONFIG_DIR is where installed_plugins.json is read" {
  _hosts_lib
  local cfg="$BATS_TEST_TMPDIR/cfgdir"
  mkdir -p "$cfg/plugins"
  printf '{"plugins":{"devagent@devagent":[{"installPath":"/nowhere","version":"9.9.9"}]}}\n' \
    > "$cfg/plugins/installed_plugins.json"
  hosts_remote_launch_cmd devagent 42 75
  run -127 --separate-stderr env HOME="$TGT_HOME" CLAUDE_CONFIG_DIR="$cfg" sh -c "$HOSTS_REMOTE_CMD"
  [ "${lines[0]}" = "devagent-launch v1 9.9.9 /nowhere" ]
}
