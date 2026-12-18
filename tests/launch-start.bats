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

# ---- Task 3: launch-target.sh, the target half --------------------------------

NEW_REC='{"kind":"background","id":"new22222","name":"devagent-42","state":"working","cwd":"SRC"}'

_reset_log() { rm -f "${LOG:?}"/*; }

# _start_fix [<before json>] — agents answers: <before> (default []) at call 1, then
# the new record; --bg prints the backgrounded line.
_start_fix() {
  rm -f "${FIX:?}"/*
  stub_claude_launch
  target_project
  printf '%s\n' "${1:-[]}" > "$FIX/agents.1.out"
  printf '[%s]\n' "${NEW_REC//SRC/$TGT_SRC}" > "$FIX/agents.2.out"
  printf 'backgrounded \xc2\xb7 new22222 \xc2\xb7 devagent-42\n' > "$FIX/bg.out"
}

# _target [<n>] [<secs>] [<project>] — run the target half as the locator would, on
# the target.
_target() {
  run --separate-stderr env HOME="$TGT_HOME" DA_HOME="$TGT_DA" \
    bash "$TARGET" "${3:-devagent}" "${1:-42}" "${2:-5}"
}

# _j <key> — that key of the target's JSON answer (its only stdout line).
_j() {
  printf '%s\n' "$output" | python3 -c 'import json,sys
lines=sys.stdin.read().splitlines(); assert len(lines)==1, lines
v=json.loads(lines[0]).get(sys.argv[1]); print(v if isinstance(v,str) else json.dumps(v))' "$1"
}

_started_with() {   # <first command>
  [ "$status" -eq 0 ]
  [ "$(_j reason)" = started ]
  [ "$(_j first)" = "$1" ]
  [ "$(_j id)" = new22222 ]
  [ "$(bg_calls)" -eq 1 ]
}

_refused() {   # <reason> <code>
  [ "$status" -eq 0 ]
  [ "$(_j reason)" = "$1" ]
  [ "$(_j code)" = "$2" ]
  [ "$(bg_calls)" -eq 0 ]
}

@test "rows: no checklist and no state gives pull, with one --bg and clean JSON" {
  _start_fix
  _target
  _started_with "/devagent:pull devagent 42 --origin"
  [ "$(_j name)" = devagent-42 ]
  [ "$(_j folder)" = "$TGT_SRC" ]
}

@test "rows: a finished checklist refuses, with or without state" {
  _start_fix; tgt_checklist x
  _target; _refused finished 7
  tgt_state 'active_issue = "Issue-42"'
  _target; _refused finished 7
}

@test "rows: a leftover [parked] entry whose cleanup is done refuses finished" {
  _start_fix; tgt_checklist x
  tgt_state '[parked]' '"Issue-42" = true'
  _target; _refused finished 7
}

@test "rows: a revised checklist reads only its active block" {
  _start_fix; tgt_state 'active_issue = "Issue-42"'
  tgt_checklist x " "
  _target; _started_with "/devagent:next devagent --auto"
  _reset_log; tgt_checklist " " x
  _target; _refused finished 7
}

@test "rows: an active block with no cleanup row reads not done (Q2)" {
  _start_fix; tgt_state 'active_issue = "Issue-42"'
  tgt_checklist x norow
  _target; _started_with "/devagent:next devagent --auto"
}

@test "rows: held and parked gives resume; held gives next; named without checklist gives pull" {
  _start_fix; tgt_checklist " "
  tgt_state '[parked]' '"Issue-42" = true'
  _target; _started_with "/devagent:resume devagent Issue-42"
  _reset_log; tgt_state 'active_issue = "Issue-42"'
  _target; _started_with "/devagent:next devagent --auto"
  _reset_log; tgt_state '[context."Issue-42"]' 'branch = "b"'
  _target; _started_with "/devagent:next devagent --auto"
  _reset_log; rm -f "$TGT_DEVDOC/Issue-42/checklist.md"; tgt_state 'active_issue = "Issue-42"'
  _target; _started_with "/devagent:pull devagent 42 --origin"
}

@test "rows: an unreadable state file refuses, naming its path" {
  _start_fix
  tgt_state 'this is = = not toml'
  _target; _refused state-unreadable 6
  [ "$(_j path)" = "$TGT_DA/state/devagent.toml" ]
  rm -f "$TGT_DA/state/devagent.toml"; mkdir "$TGT_DA/state/devagent.toml"
  _target; _refused state-unreadable 6
}

@test "config: not configured, no origin, unusable config and a bad issue id refuse 6" {
  _start_fix
  _target 42 5 other; _refused not-configured 6
  [ "$(_j project)" = other ]
  printf '[project.devagent]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' "$TGT_SRC" "$TGT_DEVDOC" \
    > "$TGT_DA/config.toml"
  _target; _refused no-origin 6
  TP_NO_SRC=1 target_project
  _target; _refused config 6
  echo 'x = = y' > "$TGT_DA/config.toml"
  _target; _refused config 6
  TP_PREFIX="Is sue-" target_project
  _target; _refused bad-issue-id 6
  [ "$(_j issue)" = "Is sue-42" ]
  [ "$(agents_calls)" -eq 0 ]
}

@test "config: bad values from the launcher refuse 6 before anything runs" {
  _start_fix
  _target 042; _refused config 6
  _target 42 0; _refused config 6
  _target 42 5 'a b'; _refused config 6
  [ "$(agents_calls)" -eq 0 ]
}

@test "windows: a Git Bash target refuses 6 and starts nothing" {
  _start_fix
  stub_uname MINGW64_NT-10.0
  _target; _refused windows 6
  [ "$(agents_calls)" -eq 0 ]
}

@test "busy: a session in the project's tree refuses 7 and starts nothing" {
  _start_fix "[{\"kind\":\"background\",\"id\":\"blk11111\",\"state\":\"blocked\",\"cwd\":\"$TGT_SRC/sub\"}]"
  _target; _refused busy 7
  [[ "$(_j sessions)" == *blk11111* ]]
  # F1: done with a live pid is busy
  _start_fix "[{\"kind\":\"background\",\"id\":\"don11111\",\"state\":\"done\",\"pid\":77,\"cwd\":\"$TGT_SRC\"}]"
  _target; _refused busy 7
  # interactive in the worktree root
  _start_fix "[{\"kind\":\"interactive\",\"status\":\"busy\",\"name\":\"t\",\"cwd\":\"$TGT_SRC-wt/issue-9\"}]"
  _target; _refused busy 7
}

@test "busy: controls — done without a pid, and a sibling folder, start" {
  _start_fix "[{\"kind\":\"background\",\"id\":\"don11111\",\"state\":\"done\",\"cwd\":\"$TGT_SRC\"}]"
  _target; _started_with "/devagent:pull devagent 42 --origin"
  _reset_log
  mkdir -p "${TGT_SRC}2"
  _start_fix "[{\"kind\":\"background\",\"id\":\"sib11111\",\"state\":\"working\",\"cwd\":\"${TGT_SRC}2\"}]"
  _target; _started_with "/devagent:pull devagent 42 --origin"
}

@test "busy: a failed session list refuses 6" {
  _start_fix
  echo 1 > "$FIX/agents.1.rc"; echo boom > "$FIX/agents.1.err"
  _target; _refused agents-unreadable 6
  [ "$(_j detail)" = "claude exit 1: boom" ]
}

# The scrub list (imPlan D3), spelled out: this text is the decision.
SCRUB=(AI_AGENT CLAUDECODE CLAUDE_CODE_BRIDGE_SESSION_ID CLAUDE_CODE_CHILD_NOTES_DIR
  CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_EXECPATH CLAUDE_CODE_MESSAGING_SOCKET
  CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_CODE_SESSION_ATTENDED CLAUDE_CODE_SESSION_ID CLAUDE_CODE_SSE_PORT
  CLAUDE_EFFORT CLAUDE_PID DEVAGENT_ACTIVE_PROJECT DEVAGENT_ACTIVE_ISSUE
  DEVAGENT_UNATTENDED DEVAGENT_WATCHDOG_TRANSCRIPT DEVAGENT_WATCHDOG_WRAP
  CLAUDE_CODE_HOST_SHORT_TEMP_DIRS CLAUDE_JOB_DIR CLAUDE_BG_BACKEND CLAUDE_BG_SOCKET_TOKENS_PATH
  CLAUDE_CODE_SESSION_KIND DEVAGENT_CHAIN_ACTIVE GIT_EDITOR
  CLAUDE_CODE_STARTER_READS_FOLDER_SETTINGS
  CLAUDE_AGENT_SDK_VERSION CLAUDE_CODE_EMIT_STARTUP_TIMING CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING
  CLAUDE_CODE_HOST_HONORS_DEFAULT_TO_NO_IN_DIFF CLAUDE_CODE_QUESTION_PREVIEW_FORMAT)

@test "env: the launching session's variables never reach claude" {
  _start_fix
  local v envs=()
  for v in "${SCRUB[@]}"; do envs+=("$v=leak-$v"); done
  envs+=(DEVAGENT_ACTIVE_ISSUE=Issue-999 CLAUDE_CONFIG_DIR=/keep/cfg CLAUDE_CODE_GIT_BASH_PATH=/keep/bash
         CLAUDE_CODE_ENABLE_TASKS=0 CLAUDE_CODE_STARTUP_FAILURE_RESULTS=/keep/results)
  run --separate-stderr env "${envs[@]}" HOME="$TGT_HOME" DA_HOME="$TGT_DA" bash "$TARGET" devagent 42 5
  _started_with "/devagent:pull devagent 42 --origin"
  local f dump
  for f in "$LOG"/claude.*.env; do
    dump="$(tr '\0' '\n' < "$f")"
    for v in "${SCRUB[@]}"; do
      ! grep -q "^$v=" <<<"$dump" || { echo "$v reached claude ($f)" >&2; false; }
    done
    [ "$(grep -c '^DEVAGENT_ACTIVE_' <<<"$dump")" -eq 0 ]
    grep -qx 'CLAUDE_CONFIG_DIR=/keep/cfg' <<<"$dump"
    grep -qx 'CLAUDE_CODE_GIT_BASH_PATH=/keep/bash' <<<"$dump"
    grep -qx 'CLAUDE_CODE_ENABLE_TASKS=0' <<<"$dump"
    grep -qx 'CLAUDE_CODE_STARTUP_FAILURE_RESULTS=/keep/results' <<<"$dump"
  done
  # the pin is in the argv's --settings, for the launched issue only
  f="$(grep -l -- '--bg' "$LOG"/claude.*.argv)"
  python3 - "$f" <<'PY'
import json, sys
argv = open(sys.argv[1], "rb").read().split(b"\0")[:-1]
s = json.loads(argv[argv.index(b"--settings") + 1])
assert s == {"env": {"DEVAGENT_ACTIVE_PROJECT": "devagent", "DEVAGENT_ACTIVE_ISSUE": "Issue-42"},
             "worktree": {"bgIsolation": "none"}}, s
PY
}

@test "argv: the prompt follows -- and no permission flag is passed" {
  _start_fix
  _target
  _started_with "/devagent:pull devagent 42 --origin"
  local f want
  f="$(grep -l -- '--bg' "$LOG"/claude.*.argv)"
  # D6, spelled from launch_start.py's own builders (pinned literally in test_launch_start.py)
  want="$(python3 -c 'import importlib.util,sys
s=importlib.util.spec_from_file_location("m",sys.argv[1]);m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
a=m.claude_argv("devagent","42","Issue-42",m.prompt("devagent","Issue-42","/devagent:pull devagent 42 --origin"))
sys.stdout.write("\0".join(a[1:])+"\0")' "$PLUGIN_ROOT/scripts/lib/launch_start.py" | od -An -c)"
  [ "$(od -An -c < "$f")" = "$want" ]
  run ! grep -qzE -- '^--(dangerously-skip-permissions|permission-mode|allowedTools|tools)$' "$f"
  # it ran in source_dir
  grep -qzx "PWD=$TGT_SRC" "${f%.argv}.env"
}

@test "start: a listed new record beats a non-zero --bg exit" {
  _start_fix; echo 1 > "$FIX/bg.rc"
  _target; _started_with "/devagent:pull devagent 42 --origin"
  [[ "$(_j detail)" == *1* ]]
}

@test "start: an untrusted folder refuses 8 naming it, at exit 1 and exit 0" {
  local rc
  for rc in 1 0; do
    _start_fix; _reset_log
    printf 'Workspace not trusted. Run claude in %s once\n' "$TGT_SRC" > "$FIX/bg.err"
    echo "$rc" > "$FIX/bg.rc"
    _target
    [ "$(_j reason)" = untrusted ]
    [ "$(_j code)" = 8 ]
    [ "$(_j folder)" = "$TGT_SRC" ]
  done
}

@test "start: a --bg error, a session never listed, and a listed failure each give 8" {
  _start_fix; echo 3 > "$FIX/bg.rc"; echo nope > "$FIX/bg.out"; echo '[]' > "$FIX/agents.2.out"
  _target; [ "$(_j reason)" = bg-error ]; [ "$(_j rc)" = 3 ]; [[ "$(_j output)" == nope* ]]
  _start_fix; _reset_log; echo '[]' > "$FIX/agents.2.out"
  _target 42 2; [ "$(_j reason)" = not-listed ]; [ "$(_j code)" = 8 ]
  _start_fix; _reset_log
  printf '[%s]\n' "$(sed 's/working/failed/; s|SRC|'"$TGT_SRC"'|' <<<"$NEW_REC")" > "$FIX/agents.2.out"
  _target; [ "$(_j reason)" = listed-failed ]; [ "$(_j code)" = 8 ]
}

@test "start: an earlier stopped session with the same name is not the new one" {
  local old='{"kind":"background","id":"old11111","name":"devagent-42","state":"stopped","cwd":"'"$TGT_SRC"'"}'
  _start_fix "[$old]"
  printf '[%s]\n' "$old" > "$FIX/agents.2.out"
  _target 42 2; [ "$(_j reason)" = not-listed ]
  _start_fix "[$old]"; _reset_log
  printf '[%s,%s]\n' "$old" "${NEW_REC//SRC/$TGT_SRC}" > "$FIX/agents.2.out"
  _target; [ "$(_j id)" = new22222 ]
}

# ---- Task 4: launch.sh, the launcher mode -------------------------------------

# _launcher_cfg — this machine (lap)'s config: project devagent with an origin issue
# source (its paths are the target's, so a local launch finds them), project nosrc
# without one, and three machines: lap (this one), nuc (ssh) and desk (no ssh).
_launcher_cfg() {
  target_project
  cp "$TGT_DA/config.toml" "$DA_HOME/config.toml"
  cat >> "$DA_HOME/config.toml" <<EOF
[project.nosrc]
source_dir = "$TGT_SRC"
devdoc_dir = "$TGT_DEVDOC"
[hosts.lap]
hostname = "lap"
[hosts.nuc]
hostname = "nuc-1"
ssh = "nuc"
[hosts.desk]
hostname = "desk"
EOF
  stub_hostname lap
}

@test "pre: each refused argument prints one line, exits 2 and calls nothing" {
  _launcher_cfg
  stub_ssh_at "$STUBBIN/ssh"
  stub_claude_launch
  local -a cases=(
    "bad!|42|nuc|launch: project 'bad!' must match [A-Za-z0-9][A-Za-z0-9._-]{0,63}"
    "nope|42|nuc|launch: no project 'nope' in this machine's config.toml"
    "nosrc|42|nuc|launch: project 'nosrc' has no origin issue source (issue_source.backend, .repo and .dir_prefix) in this machine's config.toml"
    "devagent|0|nuc|launch: the issue must be a positive whole number (got '0')"
    "devagent|-5|nuc|launch: the issue must be a positive whole number (got '-5')"
    "devagent|007|nuc|launch: the issue must be a positive whole number (got '007')"
    "devagent|12a|nuc|launch: the issue must be a positive whole number (got '12a')"
    "devagent|99999999999|nuc|launch: the issue must be a positive whole number (got '99999999999')"
    "devagent|42|zz|launch: no machine 'zz' in [hosts]; name this machine ('lap') or a [hosts] entry with ssh"
    "devagent|42|NUC|launch: no machine 'NUC' in [hosts]; name this machine ('lap') or a [hosts] entry with ssh"
    "devagent|42|desk|launch: [hosts.desk] has no ssh, so it cannot be reached from here"
    $'bad\x1b|42|nuc|launch: project \'bad?\' must match [A-Za-z0-9][A-Za-z0-9._-]{0,63}'
  )
  local c p i h want
  for c in "${cases[@]}"; do
    IFS='|' read -r p i h want <<<"$c"
    run --separate-stderr "$LAUNCH" "$p" "$i" "$h" 3>&-
    [ "$status" -eq 2 ] || { echo "$c: status $status" >&2; false; }
    [ -z "$output" ]
    [ "$stderr" = "$want" ] || { echo "got: $stderr" >&2; false; }
  done
  [ "$(ssh_calls)" -eq 0 ]
  [ ! -e "$LOG/claude.count" ]
  # positive control: a valid call reaches ssh once
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$(ssh_calls)" -eq 1 ]
}

@test "pre: argument counts and stray options" {
  _launcher_cfg
  stub_ssh_at "$STUBBIN/ssh"
  run --separate-stderr "$LAUNCH" devagent 3>&-
  [ "$status" -eq 2 ]
  [ "${stderr%%$'\n'*}" = "launch: starting a session needs <project> <issue> [<host>] (got 1 argument)" ]
  run --separate-stderr "$LAUNCH" devagent 42 nuc extra 3>&-
  [ "${stderr%%$'\n'*}" = "launch: starting a session needs <project> <issue> [<host>] (got 4 arguments)" ]
  run --separate-stderr "$LAUNCH" devagent 42 nuc --x 3>&-
  [ "$status" -eq 2 ]
  [ "${stderr%%$'\n'*}" = "launch: unexpected argument '--x'" ]
  run --separate-stderr "$LAUNCH" --list devagent 3>&-
  [ "${stderr%%$'\n'*}" = "launch: unexpected argument 'devagent'" ]
  # #1155 red-team: an empty host is refused, never read as "no host".
  run --separate-stderr "$LAUNCH" devagent 42 "" 3>&-
  [ "$status" -eq 2 ]
  [ "$stderr" = "launch: the host must not be empty; leave it out to ask every machine" ]
  [ "$(ssh_calls)" -eq 0 ]
}

@test "e2e ssh: a launch through stub ssh into the real locator starts and reports" {
  _launcher_cfg
  _start_fix
  printf 'backgrounded \xc2\xb7 notthisid \xc2\xb7 devagent-42\n' > "$FIX/bg.out"
  target_home "$PLUGIN_ROOT" 9.0.0
  stub_ssh_exec "$STUBBIN/ssh"
  _timeout_logger
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$output" = "launch: note: desk was not asked (its [hosts] entry has no ssh)
launch: started devagent-42 on nuc
  id:     new22222
  first:  /devagent:pull devagent 42 --origin
  reach:  ssh nuc, then on that machine: claude attach new22222" ]
  [ "$(ssh_calls)" -eq 2 ]   # #1155: the ask, then the start
  [ "$(bg_calls)" -eq 1 ]
  # the start's ssh call is bounded at 90 s (75 + 15), and its last word names the values
  grep -qx -- "-k 2 90 ssh" "$LOG"/timeout.*
  local f start_log=""
  for f in "$LOG"/ssh.*; do
    tr '\0' '\n' < "$f" | tail -n 1 | grep -q "'--ask'" || start_log="$f"
  done
  [[ "$(tr '\0' '\n' < "$start_log" | tail -n 3 | tr '\n' ' ')" == *"devagent-launch 'devagent' '42' '75'"* ]]
}

@test "e2e local: this machine starts without ssh" {
  _launcher_cfg
  _start_fix
  cp "$DA_HOME/config.toml" "$TGT_DA/config.toml"
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '[]' open
  run --separate-stderr "$LAUNCH" devagent 42 lap 3>&-
  [ "$status" -eq 0 ]
  [ "$(ssh_calls)" -eq 1 ]   # #1155: nuc's ask only; this machine starts without ssh
  [[ "$output" == *$'\nlaunch: started devagent-42 on lap\n'* ]]
  [[ "$output" == *$'\n  reach:  claude attach new22222' ]]
}

# _silent_nuc <reason> — #1155: the ask's refusal when the named nuc gives no answer.
_silent_nuc() {
  printf '%s\n' "launch: nuc gave no answer ($1), so nothing was started" \
    "  lap: does not have it" "  nuc: no answer ($1)" \
    "  desk: no answer (not reachable from here (its [hosts] entry has no ssh))"
}

@test "target: not installed, an older devagent, newer, and a crash each refuse 6" {
  _launcher_cfg
  stub_ssh_exec "$STUBBIN/ssh"
  # #1155: the ask meets each first; the start-phase messages are pinned by test_render_*.
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 6 ]
  [ "$stderr" = "$(_silent_nuc "devagent is not installed there")" ]
  _fake_install 3.4.0 -
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 6 ]
  [ "$stderr" = "$(_silent_nuc "devagent 3.4.0 at $FAKE has no launch-target.sh; update devagent there")" ]
  _fake_install 9.0.0 "echo '{\"v\":2,\"result\":\"started\"}'"
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 6 ]
  [ "$stderr" = "$(_silent_nuc "it runs a newer devagent (9.0.0, answer v2); update devagent on this machine")" ]
  _fake_install 9.1.0 "echo 'Traceback' >&2; echo 'KeyError: boom' >&2; exit 1"
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 6 ]
  [ "$stderr" = "$(_silent_nuc "launch-target failed (devagent 9.1.0, exit 1): KeyError: boom")" ]
}

@test "target: not configured, no origin and an unusable config there refuse 6 with each remedy" {
  _launcher_cfg
  _start_fix
  target_home "$PLUGIN_ROOT" 9.0.0
  stub_ssh_exec "$STUBBIN/ssh"
  printf '[project.other]\nsource_dir = "/x"\n' > "$TGT_DA/config.toml"
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 6 ]
  [ "$stderr" = "$(_silent_nuc "project 'devagent' is not configured there")" ]
  printf '[project.devagent]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' "$TGT_SRC" "$TGT_DEVDOC" \
    > "$TGT_DA/config.toml"
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$stderr" = "$(_silent_nuc "project 'devagent' has no origin issue source there")" ]
  echo 'x = = y' > "$TGT_DA/config.toml"
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 6 ]
  [ "$stderr" = "$(_silent_nuc "its config is unusable (config.toml is not valid TOML)")" ]
  [ "$(bg_calls)" -eq 0 ]
}

@test "target: a busy tree refuses 7 with how to reach each session" {
  _launcher_cfg
  _start_fix "[{\"kind\":\"background\",\"id\":\"blk11111\",\"state\":\"done\",\"pid\":9,\"cwd\":\"$TGT_SRC\"}]"
  target_home "$PLUGIN_ROOT" 9.0.0
  stub_ssh_exec "$STUBBIN/ssh"
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 7 ]
  [ "$stderr" = "launch: nuc already has a session in devagent's tree, so nothing was started: background blk11111 (done): to continue it, ssh nuc, then claude attach blk11111; to end it, ssh nuc, then claude stop blk11111" ]
  [ "$output" = "launch: note: desk was not asked (its [hosts] entry has no ssh)" ]
  [ "$(bg_calls)" -eq 0 ]
}

@test "ssh: exit 255 refuses 6 with ssh's last line; a timeout may have started" {
  _launcher_cfg
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '[]' none   # #1155: the ask answers, so the 255 and 124 reach the start
  echo 255 > "$FIX/nuc.rc"
  printf 'debug1: x\nssh: connect to host nuc-1 port 22: Connection refused\n' > "$FIX/nuc.err"
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 6 ]
  [ "$stderr" = "launch: ssh to nuc failed (exit 255): ssh: connect to host nuc-1 port 22: Connection refused" ]
  echo 124 > "$FIX/nuc.rc"
  run --separate-stderr "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 6 ]
  [ "$stderr" = "launch: nuc gave no answer within 90 s; a session may have started there, so check /devagent:launch --list" ]
}

@test "interrupt: TERM during a launch kills the call and exits 143 promptly" {
  _launcher_cfg
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '[]' none   # #1155: the ask answers, so the hang is the start's
  touch "$FIX/nuc.hang"
  local start=$SECONDS
  run --separate-stderr timeout --preserve-status -s TERM 4 "$LAUNCH" devagent 42 nuc 3>&-
  [ "$status" -eq 143 ]
  (( SECONDS - start < 10 ))
  [ "$stderr" = "launch: interrupted; a session may have started on nuc, so check /devagent:launch --list" ]
  [ -s "$LOG/hang.pid" ]
  run ! kill -0 "$(cat "$LOG/hang.pid")"
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "pre: start mode ignores DEVAGENT_LAUNCH_QUERY_SECS, whatever it holds" {
  _launcher_cfg
  stub_ssh_at "$STUBBIN/ssh"
  local v
  # shellcheck disable=SC2016  # literal values under test
  for v in abc 'HOME[$(echo PWNED >&2)]' 08 700; do
    DEVAGENT_LAUNCH_QUERY_SECS="$v" run --separate-stderr "$LAUNCH" devagent 0 nuc 3>&-
    [ "$status" -eq 2 ] || { echo "$v: status $status" >&2; false; }
    [ "$stderr" = "launch: the issue must be a positive whole number (got '0')" ] \
      || { echo "$v: $stderr" >&2; false; }
  done
  [ "$(ssh_calls)" -eq 0 ]
}

# ---- #1155: the ask -----------------------------------------------------------

# _target_ask [<project>] — the target half in ask mode, as the locator would run it.
_target_ask() {
  run --separate-stderr env HOME="$TGT_HOME" DA_HOME="$TGT_DA" \
    bash "$TARGET" --ask "${1:-devagent}" 42 5
}

_asked() {   # <places-json> <checklist>
  [ "$status" -eq 0 ]
  [ "$(_j reason)" = asked ]
  [ "$(_j mode)" = ask ]
  [ "$(_j places)" = "$1" ]
  [ "$(_j checklist)" = "$2" ]
  [ "$(agents_calls)" -eq 0 ]
  [ "$(bg_calls)" -eq 0 ]
}

@test "ask: each of the four places names the issue while the checklist is open; none once cleanup is done" {
  _start_fix; tgt_checklist " "
  tgt_state 'active_issue = "Issue-42"'
  _target_ask; _asked '["active"]' open
  tgt_state '[parked]' '"Issue-42" = true'
  _target_ask; _asked '["parked"]' open
  tgt_state '[context."Issue-42"]' 'branch = "b"'
  _target_ask; _asked '["context"]' open
  tgt_state '[pulled]' '"Issue-42" = true'
  _target_ask; _asked '["pulled"]' open
  tgt_checklist x
  _target_ask; _asked '["pulled"]' finished
  rm -f "$TGT_DEVDOC/Issue-42/checklist.md"
  _target_ask; _asked '["pulled"]' none
}

@test "ask: the answer carries the target's uname -s, cleaned by _platform_token" {
  # #1156: the launcher checks the issue's platform against this value.
  _start_fix
  local leg
  for leg in "Linux|Linux" "FreeBSD|FreeBSD" "|(unknown)" "MINGW64_NT-10.0|MINGW64_NT-10.0" \
    $' Li nux\x01|Li_nux_'; do
    stub_uname "${leg%%|*}"
    _target_ask; _asked '[]' none
    [ "$(_j os)" = "${leg#*|}" ]
  done
  stub_uname_fail
  _target_ask; _asked '[]' none
  [ "$(_j os)" = "(unknown)" ]
}

@test "ask: a missing state file has no places; an unreadable one answers state-unreadable" {
  _start_fix; tgt_checklist " "
  _target_ask; _asked '[]' open
  tgt_state 'this is = = not toml'
  _target_ask
  [ "$(_j reason)" = state-unreadable ]
  [ "$(_j mode)" = ask ]
  [ "$(_j path)" = "$TGT_DA/state/devagent.toml" ]
  rm -f "$TGT_DA/state/devagent.toml"; mkdir "$TGT_DA/state/devagent.toml"
  _target_ask
  [ "$(_j reason)" = state-unreadable ]
  [ "$(_j mode)" = ask ]
}

@test "ask: no source_dir, no session list, no start, and a Windows target still answers" {
  _start_fix; tgt_checklist " "
  tgt_state '[pulled]' '"Issue-42" = true'
  TP_NO_SRC=1 target_project
  stub_uname MINGW64_NT-10.0
  _target_ask; _asked '["pulled"]' open
  [ ! -e "$LOG/claude.count" ]
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "rows: an issue only [pulled] names starts with next, not a second pull" {
  _start_fix; tgt_checklist " "
  tgt_state '[pulled]' '"Issue-42" = true'
  _target; _started_with "/devagent:next devagent --auto"
}

@test "ask: config refusals carry mode ask" {
  _start_fix
  _target_ask other
  [ "$(_j reason)" = not-configured ]; [ "$(_j mode)" = ask ]
  printf '[project.devagent]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' "$TGT_SRC" "$TGT_DEVDOC" \
    > "$TGT_DA/config.toml"
  _target_ask
  [ "$(_j reason)" = no-origin ]; [ "$(_j mode)" = ask ]
  echo 'x = = y' > "$TGT_DA/config.toml"
  _target_ask
  [ "$(_j reason)" = config ]; [ "$(_j mode)" = ask ]
  TP_PREFIX="Is sue-" target_project
  _target_ask
  [ "$(_j reason)" = bad-issue-id ]; [ "$(_j mode)" = ask ]
  run --separate-stderr env HOME="$TGT_HOME" DA_HOME="$TGT_DA" bash "$TARGET" --ask devagent 42
  [ "$(_j reason)" = config ]; [ "$(_j mode)" = ask ]
  [ "$(agents_calls)" -eq 0 ]
}

@test "ask: an unreadable checklist is no answer, never \"open\"" {
  _start_fix
  tgt_state '[pulled]' '"Issue-42" = true'
  tgt_checklist x
  chmod a-r "$TGT_DEVDOC/Issue-42/checklist.md"
  if [[ -r "$TGT_DEVDOC/Issue-42/checklist.md" ]]; then chmod u+r "$TGT_DEVDOC/Issue-42/checklist.md"; skip "a file stays readable after chmod a-r (root)"; fi
  _target_ask
  chmod u+r "$TGT_DEVDOC/Issue-42/checklist.md"
  [ "$status" -eq 0 ]
  [ "$(_j reason)" = config ]; [ "$(_j mode)" = ask ]
  [[ "$(_j detail)" == *"Issue-42's checklist"* ]]
  _target_ask
  _asked '["pulled"]' finished
}

@test "ask: an unsearchable issue folder is no answer, never \"no checklist\"" {
  _start_fix
  tgt_state '[pulled]' '"Issue-42" = true'
  mkdir -p "$TGT_DEVDOC/Issue-42"; chmod a-rx "$TGT_DEVDOC/Issue-42"
  if [[ -x "$TGT_DEVDOC/Issue-42" ]]; then chmod u+rx "$TGT_DEVDOC/Issue-42"; skip "a dir stays searchable after chmod a-rx (root)"; fi
  _target_ask
  chmod u+rx "$TGT_DEVDOC/Issue-42"
  [ "$status" -eq 0 ]
  [ "$(_j reason)" = config ]; [ "$(_j mode)" = ask ]
  [[ "$(_j detail)" == *"Issue-42's folder"* ]]
  rmdir "$TGT_DEVDOC/Issue-42"
  _target_ask
  [ "$(_j reason)" = asked ]; [ "$(_j checklist)" = none ]
}

@test "ask: a missing devdoc_dir has no checklist; an unsearchable one is no answer" {
  _start_fix
  tgt_state '[pulled]' '"Issue-42" = true'
  rm -rf "$TGT_DEVDOC"
  _target_ask
  _asked '["pulled"]' none
  printf 'x\n' > "$TGT_DEVDOC"
  _target_ask
  [ "$(_j reason)" = config ]; [ "$(_j mode)" = ask ]
  [[ "$(_j detail)" == *"devdoc_dir"* ]]
  rm -f "$TGT_DEVDOC"
  mkdir -p "$TGT_DEVDOC"; chmod a-x "$TGT_DEVDOC"
  if [[ -x "$TGT_DEVDOC" ]]; then chmod u+x "$TGT_DEVDOC"; skip "a dir stays searchable after chmod a-x (root)"; fi
  _target_ask
  chmod u+x "$TGT_DEVDOC"
  [ "$(_j reason)" = config ]; [ "$(_j mode)" = ask ]
}
