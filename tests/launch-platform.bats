#!/usr/bin/env bats
# tests/launch-platform.bats — #1156: /devagent:launch <project> <issue> [<host>]
# reads the issue's `platform` key from this machine's WBS.md and refuses, before
# anything starts, a launch on a machine whose `uname -s` platform the key excludes.
# The rules and text are pinned in tests/test_launch_start.py (wbs_platform,
# platform_refusal) and tests/test_wbs_parser.py (uname_platform); this file pins
# the processes.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/launch-fixture'

_hosts_toml() {
  cat <<'EOF'
[hosts.lap]
hostname = "lap"
[hosts.nuc]
hostname = "nuc-1"
ssh = "nuc"
[hosts.desk]
hostname = "desk"
ssh = "desk"
EOF
}

setup() {
  launch_setup
  launch_target_setup
  LAUNCH="$PLUGIN_ROOT/scripts/launch.sh"
  target_project
  cp "$TGT_DA/config.toml" "$DA_HOME/config.toml"
  _hosts_toml >> "$DA_HOME/config.toml"
  stub_hostname lap
  stub_claude_launch
  printf '[]\n' > "$FIX/agents.1.out"
  printf '[{"kind":"background","id":"new22222","name":"devagent-42","state":"working","cwd":"%s"}]\n' \
    "$TGT_SRC" > "$FIX/agents.2.out"
  printf 'backgrounded \xc2\xb7 new22222 \xc2\xb7 devagent-42\n' > "$FIX/bg.out"
}

teardown() { teardown_tmp_devagent_home; }

_launch() {
  run --separate-stderr "$LAUNCH" devagent 42 "$@" 3>&-
}

_reset_log() { rm -rf "${LOG:?}"/*; }

_ask_logged() {   # every ssh call that is not the start holds '--ask'
  local f n=0
  for f in "$LOG"/ssh.*; do
    [[ -e "$f" ]] || continue
    tr '\0' '\n' < "$f" | tail -n 1 | grep -q "devagent-launch '--ask' " && n=$((n + 1))
  done
  echo "$n"
}

# Nothing started: no `claude --bg`, and every ssh call was an ask.
_nothing_started() {
  [ "$(bg_calls)" -eq 0 ]
  [ "$(_ask_logged)" -eq "$(ssh_calls)" ]
}

# No connection at all: no ssh call and no claude call (refused before the ask).
_no_connection() {
  [ "$(ssh_calls)" -eq 0 ]
  [ ! -e "$LOG/claude.count" ]
}

_sums() {
  find "$DA_HOME/state" "$TGT_DA/state" "$TGT_DEVDOC" -type f -exec sha256sum {} + 2>/dev/null | sort
}

_machines() {   # nuc and desk answer the ask, neither holding Issue-42
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '[]' open Linux; ask_fix desk '[]' open Linux
}

@test "platform: no key, a bare value and a one-entry list that match all start" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open Linux; ask_fix desk '[]' open Linux; start_fix nuc
  local meta
  for meta in "" "platform: linux" "platform: [linux]"; do
    wbs_row "$TGT_DEVDOC" "$meta"
    _reset_log
    _launch
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "launch: nuc has Issue-42 (pulled); launching there" ]
    [ "${lines[1]}" = "launch: started devagent-42 on nuc" ]
    [ "$(ssh_calls)" -eq 3 ]
  done
}

@test "platform: a mismatch refuses 7 naming both platforms, starts nothing and changes no state" {
  _machines; start_fix nuc
  wbs_row "$TGT_DEVDOC" 'platform: windows'
  local before; before="$(_sums)"
  _launch nuc
  [ "$status" -eq 7 ]
  [ -z "$output" ]
  [ "$stderr" = "launch: Issue-42 needs windows; nuc is linux, so nothing was started
  lap: does not have it
  nuc: does not have it
  desk: does not have it" ]
  _nothing_started
  [ "$(_sums)" = "$before" ]
  # the remedy: a row naming nuc's platform starts there
  wbs_row "$TGT_DEVDOC" 'platform: linux'
  _reset_log
  _launch nuc
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "launch: started devagent-42 on nuc" ]
}

@test "platform: two or more values refuse 2 before any connection" {
  _machines
  local leg
  for leg in "[windows, linux]|windows and linux" "[windows, linux, macos]|windows, linux and macos"; do
    wbs_row "$TGT_DEVDOC" "platform: ${leg%%|*}"
    _reset_log
    _launch nuc
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [ "$stderr" = "launch: Issue-42 needs a run on ${leg#*|}, so nothing was started; run it by hand" ]
    _no_connection
  done
}

@test "platform: a malformed value refuses 2 with #1146's text" {
  _machines
  wbs_row "$TGT_DEVDOC" 'platform: Linux'
  _launch nuc
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$stderr" = "launch: $TGT_DEVDOC/WBS.md line 3: platform 'Linux' is not windows, linux or macos, or a [list] of distinct ones; nothing was started" ]
  _no_connection
}

# _lap_cfg <devdoc_dir toml line> — this machine's config with that devdoc_dir line.
_lap_cfg() {
  write_cfg <<EOF
[project.devagent]
source_dir = "$TGT_SRC"
$1
[project.devagent.issue_source]
backend = "github"
repo = "acme/devagent"
dir_prefix = "Issue-"
$(_hosts_toml)
EOF
}

@test "platform: no row, no WBS.md or no devdoc_dir warns on stdout and starts" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open Linux; ask_fix desk '[]' open Linux; start_fix nuc
  printf '# devagent WBS\n\n- [ ] Other {issue: Issue-9, platform: windows}\n' > "$TGT_DEVDOC/WBS.md"
  _launch
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "launch: warning: no row of $TGT_DEVDOC/WBS.md names Issue-42, so its platform is not checked" ]
  [ "${lines[1]}" = "launch: nuc has Issue-42 (pulled); launching there" ]
  [ "${lines[2]}" = "launch: started devagent-42 on nuc" ]
  rm "$TGT_DEVDOC/WBS.md"
  _reset_log
  _launch
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "launch: warning: no WBS.md at $TGT_DEVDOC/WBS.md, so Issue-42's platform is not checked" ]
  [ "${lines[1]}" = "launch: nuc has Issue-42 (pulled); launching there" ]
  # No devdoc_dir here: this machine's own ask then gives no answer, and nuc still has it.
  local line
  for line in "" "devdoc_dir = { a = 1 }"; do
    _lap_cfg "$line"
    _reset_log
    _launch
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "launch: warning: devdoc_dir is not set for devagent on this machine, so Issue-42's platform is not checked" ]
    [ "${lines[1]}" = "launch: nuc has Issue-42 (pulled); launching there" ]
    [[ "$output" == *$'\nlaunch: started devagent-42 on nuc\n'* ]]
  done
}

@test "platform: a uname -s outside the mapping, empty or failing refuses 7 showing the cleaned value" {
  _machines
  wbs_row "$TGT_DEVDOC" 'platform: linux'
  local leg
  for leg in "FreeBSD|FreeBSD" "|(unknown)" "fail|(unknown)"; do
    if [[ "${leg%%|*}" == fail ]]; then stub_uname_fail; else stub_uname "${leg%%|*}"; fi
    _reset_log
    _launch lap
    [ "$status" -eq 7 ]
    [ -z "$output" ]
    [ "${stderr%%$'\n'*}" = "launch: Issue-42 needs linux; lap is not windows, linux or macos (uname -s: ${leg#*|}), so nothing was started" ]
    _nothing_started
  done
}

@test "platform: each uname -s row maps through the real ask" {
  _machines
  local leg
  for leg in "Linux|macos|lap is linux" "Darwin|linux|lap is macos" \
    "MINGW64_NT-10.0|linux|lap is windows" "MSYS_NT-10.0|linux|lap is windows" \
    "CYGWIN_NT-10.0|linux|lap is windows" \
    "FreeBSD|linux|lap is not windows, linux or macos (uname -s: FreeBSD)"; do
    IFS='|' read -r sys key want <<<"$leg"
    stub_uname "$sys"
    wbs_row "$TGT_DEVDOC" "platform: $key"
    _reset_log
    _launch lap
    [ "$status" -eq 7 ]
    [ "${stderr%%$'\n'*}" = "launch: Issue-42 needs $key; $want, so nothing was started" ]
    _nothing_started
  done
}

@test "platform: with no host, a holder of the wrong platform is refused the same way" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open Linux; ask_fix desk '[]' open Linux; start_fix nuc
  wbs_row "$TGT_DEVDOC" 'platform: macos'
  _launch
  [ "$status" -eq 7 ]
  [ -z "$output" ]
  [ "${stderr%%$'\n'*}" = "launch: Issue-42 needs macos; nuc is linux, so nothing was started" ]
  _nothing_started
}

# _no_wbs_over_ssh — nothing from WBS.md crossed ssh: no ssh argv logged since the
# last _reset_log names platform, windows or WBS. Each file fails on its own: a
# `!`-negated command inside a loop is exempt from set -e, so it cannot fail a test.
_no_wbs_over_ssh() {
  local f n=0
  for f in "$LOG"/ssh.*; do
    [ -f "$f" ] || continue
    n=$((n + 1))
    if tr '\0' '\n' < "$f" | grep -Eq 'platform|windows|WBS'; then
      echo "WBS.md content crossed ssh in $f" >&2
      return 1
    fi
  done
  [ "$n" -gt 0 ]
}

@test "platform: the launching machine's WBS.md decides, not the target's" {
  local lapdoc="$BATS_TEST_TMPDIR/lap-devdoc"
  mkdir -p "$lapdoc"
  write_cfg <<EOF
[project.devagent]
source_dir = "$TGT_SRC"
devdoc_dir = "$lapdoc"
[project.devagent.issue_source]
backend = "github"
repo = "acme/devagent"
dir_prefix = "Issue-"
[hosts.lap]
hostname = "lap"
[hosts.nuc]
hostname = "nuc-1"
ssh = "nuc"
EOF
  target_home "$PLUGIN_ROOT" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$PLUGIN_ROOT/.claude-plugin/plugin.json")"
  stub_ssh_exec "$STUBBIN/ssh"
  stub_uname Linux
  wbs_row "$lapdoc" 'platform: windows'
  wbs_row "$TGT_DEVDOC" 'platform: linux'
  _launch nuc
  [ "$status" -eq 7 ]
  [ "${stderr%%$'\n'*}" = "launch: Issue-42 needs windows; nuc is linux, so nothing was started" ]
  _nothing_started
  _no_wbs_over_ssh
  wbs_row "$lapdoc" 'platform: linux'
  wbs_row "$TGT_DEVDOC" 'platform: windows'
  _reset_log
  _launch nuc
  [ "$status" -eq 0 ]
  [[ "$output" == *"launch: started devagent-42 on nuc"* ]]
  _no_wbs_over_ssh
}

@test "platform: a target that does not report its platform refuses 6 only when the key is present" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open; ask_fix desk '[]' open Linux; start_fix nuc
  wbs_row "$TGT_DEVDOC" 'platform: linux'
  _launch
  [ "$status" -eq 6 ]
  [ -z "$output" ]
  [ "${stderr%%$'\n'*}" = "launch: Issue-42 needs linux; nuc does not report its platform, so nothing was started; update devagent there" ]
  _nothing_started
  wbs_row "$TGT_DEVDOC"
  _reset_log
  _launch
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "launch: started devagent-42 on nuc" ]
}
