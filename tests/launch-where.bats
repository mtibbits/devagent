#!/usr/bin/env bats
# tests/launch-where.bats — #1155: /devagent:launch <project> <issue> [<host>] asks
# every machine, read-only, whether it has the issue, and launches on the one that
# does, or refuses naming each machine. The rules and text are pinned in
# tests/test_launch_start.py (ask_reading, where); this file pins the processes.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/launch-fixture'

setup() {
  launch_setup
  launch_target_setup
  LAUNCH="$PLUGIN_ROOT/scripts/launch.sh"
  target_project
  cp "$TGT_DA/config.toml" "$DA_HOME/config.toml"
  cat >> "$DA_HOME/config.toml" <<'EOF'
[hosts.lap]
hostname = "lap"
[hosts.nuc]
hostname = "nuc-1"
ssh = "nuc"
[hosts.desk]
hostname = "desk"
ssh = "desk"
EOF
  stub_hostname lap
  stub_claude_launch
  printf '[]\n' > "$FIX/agents.1.out"
  printf '[{"kind":"background","id":"new22222","name":"devagent-42","state":"working","cwd":"%s"}]\n' \
    "$TGT_SRC" > "$FIX/agents.2.out"
  printf 'backgrounded \xc2\xb7 new22222 \xc2\xb7 devagent-42\n' > "$FIX/bg.out"
}

teardown() { teardown_tmp_devagent_home; }

# lap_state <line>… — this machine's state file for devagent; lap_open — an open
# checklist for Issue-42 (this machine's devdoc is TGT_DEVDOC).
lap_state() { printf '%s\n' "$@" > "$DA_HOME/state/devagent.toml"; }
lap_open() { tgt_checklist " "; }

_launch() {
  run --separate-stderr "$LAUNCH" devagent 42 "$@" 3>&-
}

_ask_logged() {   # every ssh call that is not the start holds '--ask'
  local f n=0
  for f in "$LOG"/ssh.*; do
    [[ -e "$f" ]] || continue
    tr '\0' '\n' < "$f" | tail -n 1 | grep -q "devagent-launch '--ask' " && n=$((n + 1))
  done
  echo "$n"
}

_nothing_started() {
  [ "$(bg_calls)" -eq 0 ]
  [ "$(_ask_logged)" -eq "$(ssh_calls)" ]
}

# ---- the six no-host cases ---------------------------------------------------

@test "no host: one machine has it, so it launches there" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open; ask_fix desk '[]' open; start_fix nuc
  _launch
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "launch: nuc has Issue-42 (pulled); launching there" ]
  [ "${lines[1]}" = "launch: started devagent-42 on nuc" ]
  [ "$(ssh_calls)" -eq 3 ]
  [ "$(_ask_logged)" -eq 2 ]
}

@test "no host: none has it, so it refuses 7 and lists the machines" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '[]' open; ask_fix desk '["parked"]' finished
  _launch
  [ "$status" -eq 7 ]
  [ -z "$output" ]
  [[ "$stderr" == "launch: no machine has Issue-42, so nothing was started; name the machine to start it on: /devagent:launch devagent 42 <host>, with <host> one of lap, nuc, desk"* ]]
  [[ "$stderr" == *$'\n  lap: does not have it\n  nuc: does not have it\n  desk: does not have it (named in parked, but its checklist is finished)' ]]
  _nothing_started
}

@test "no host: two have it, so it refuses 7 naming both" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open; ask_fix desk '["active"]' open
  _launch
  [ "$status" -eq 7 ]
  [[ "$stderr" == "launch: nuc and desk both have Issue-42, so nothing was started; remove the stale entries by hand on one of them (see \"A stale record\" in /devagent:launch). Do not run cleanup."* ]]
  _nothing_started
}

@test "no host: one has it and one is silent, so it launches there and names the silent one" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open; start_fix nuc
  echo 255 > "$FIX/desk.ask.rc"; echo "ssh: connect to host desk port 22: No route to host" > "$FIX/desk.ask.err"
  _launch
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "launch: nuc has Issue-42 (pulled); launching there" ]
  [ "${lines[1]}" = "launch: warning: desk gave no answer (ssh exit 255: ssh: connect to host desk port 22: No route to host); Issue-42 may also be there" ]
  [ "${lines[2]}" = "launch: started devagent-42 on nuc" ]
}

@test "no host: none has it and one is silent, so it refuses 6 naming the silent one" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '[]' open
  echo 255 > "$FIX/desk.ask.rc"
  _launch
  [ "$status" -eq 6 ]
  [[ "$stderr" == "launch: no machine that answered has Issue-42, and desk gave no answer, so nothing was started: Issue-42 may be there. Fix that, or name the machine: /devagent:launch devagent 42 <host>"* ]]
  [[ "$stderr" == *$'\n  desk: no answer (ssh exit 255: (no message))' ]]
  _nothing_started
}

@test "no host: two have it and one is silent, so it refuses 7 naming both" {
  stub_ssh_at "$STUBBIN/ssh"
  lap_state '[pulled]' '"Issue-42" = true'; lap_open
  ask_fix nuc '["context"]' open
  echo 124 > "$FIX/desk.ask.rc"
  _launch
  [ "$status" -eq 7 ]
  [[ "$stderr" == "launch: lap and nuc both have Issue-42, so nothing was started;"* ]]
  [[ "$stderr" == *$'\n  lap: has it (pulled)\n  nuc: has it (context)\n  desk: no answer (no answer within 20 s)' ]]
  _nothing_started
}

# ---- a named host --------------------------------------------------------------

_sums() {
  find "$DA_HOME/state" "$TGT_DA/state" "$TGT_DEVDOC" -type f -exec sha256sum {} + 2>/dev/null | sort
}

@test "named: another machine has it, so it refuses 7 whether or not the named host has it; nothing starts and no state changes" {
  stub_ssh_at "$STUBBIN/ssh"
  lap_state 'active_issue = "Issue-9"'; lap_open
  ask_fix desk '["pulled"]' open; ask_fix nuc '[]' open; start_fix nuc
  local before; before="$(_sums)"
  _launch nuc
  [ "$status" -eq 7 ]
  [[ "$stderr" == "launch: desk has Issue-42 (pulled), so nothing was started on nuc; launch it there: /devagent:launch devagent 42 desk"* ]]
  _nothing_started
  ask_fix nuc '["parked"]' open
  _launch nuc
  [ "$status" -eq 7 ]
  [[ "$stderr" == "launch: nuc and desk both have Issue-42, so nothing was started;"* ]]
  _nothing_started
  [ "$(_sums)" = "$before" ]
}

@test "named: the named host gives no answer, so it refuses 6" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix desk '[]' open
  echo 255 > "$FIX/nuc.ask.rc"; echo "Connection refused" > "$FIX/nuc.ask.err"
  _launch nuc
  [ "$status" -eq 6 ]
  [[ "$stderr" == "launch: nuc gave no answer (ssh exit 255: Connection refused), so nothing was started"$'\n'* ]]
  _nothing_started
}

@test "named: no other machine has it and one is silent, so it starts with a warning naming it" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '[]' open; start_fix nuc
  echo 255 > "$FIX/desk.ask.rc"
  _launch nuc
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "launch: warning: desk gave no answer (ssh exit 255: (no message)); Issue-42 may also be there" ]
  [ "${lines[1]}" = "launch: started devagent-42 on nuc" ]
  [ "$(ssh_calls)" -eq 3 ]
}

# ---- this machine, writes, entries --------------------------------------------

@test "this machine is asked directly: as a [hosts] entry without ssh, and as local with no entry" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '[]' open; ask_fix desk '[]' open
  _launch
  [ "$status" -eq 7 ]
  [[ "$stderr" == *$'\n  lap: does not have it\n'* ]]
  local f
  for f in "$LOG"/ssh.*; do
    ! tr '\0' '\n' < "$f" | grep -qx lap || false
  done
  [ "$(ssh_calls)" -eq 2 ]
  # No [hosts] at all: this machine is "local".
  cp "$TGT_DA/config.toml" "$DA_HOME/config.toml"
  rm -f "$LOG"/ssh.*
  _launch
  [ "$status" -eq 7 ]
  [[ "$stderr" == *"one of local"$'\n'"  local: does not have it" ]]
  [ "$(ssh_calls)" -eq 0 ]
}

@test "asking writes nothing: state files and devdocs are byte-equal before and after" {
  target_home "$PLUGIN_ROOT" 9.0.0
  stub_ssh_exec "$STUBBIN/ssh"
  tgt_state '[pulled]' '"Issue-42" = true'; tgt_checklist " "
  lap_state 'active_issue = "Issue-9"'
  local before; before="$(_sums)"
  _launch      # nuc and desk answer from the same target: both have it
  [ "$status" -eq 7 ]
  [[ "$stderr" == "launch: nuc and desk both have Issue-42, so nothing was started;"* ]]
  [ "$(_sums)" = "$before" ]
  # A named go-ahead: no one has it, the start runs on nuc; neither the ask nor the
  # stubbed start writes state or devdoc.
  tgt_state 'active_issue = ""'
  before="$(_sums)"
  _launch nuc
  [ "$status" -eq 0 ]
  [[ "$output" == *"launch: started devagent-42 on nuc"* ]]
  [ "$(_sums)" = "$before" ]
}

@test "a refusal lists every entry that names the issue on each machine" {
  stub_ssh_at "$STUBBIN/ssh"
  lap_state 'active_issue = "Issue-42"' '[pulled]' '"Issue-42" = true' '[context."Issue-42"]' 'branch = "b"'
  lap_open
  ask_fix nuc '["pulled"]' open; ask_fix desk '[]' open
  _launch
  [ "$status" -eq 7 ]
  [[ "$stderr" == *$'\n  lap: has it (active, context, pulled)\n'* ]]
}

@test "an older devagent is no answer: no launch-target.sh, and #1154's four-word reply" {
  stub_ssh_exec "$STUBBIN/ssh"
  _fake_install 3.4.0 -
  _launch nuc
  [ "$status" -eq 6 ]
  [[ "$stderr" == "launch: nuc gave no answer (devagent 3.4.0 at $FAKE has no launch-target.sh; update devagent there), so nothing was started"$'\n'* ]]
  _fake_install 4.1.0 "printf '%s\n' '{\"v\": 1, \"result\": \"refused\", \"code\": 6, \"reason\": \"config\", \"project\": \"--ask\", \"issue\": \"\", \"detail\": \"launch-target.sh takes <project> <n> <secs> (got 4 arguments)\"}'"
  _launch nuc
  [ "$status" -eq 6 ]
  [[ "$stderr" == "launch: nuc gave no answer (devagent 4.1.0 at $FAKE there is too old to answer; update devagent there), so nothing was started"$'\n'* ]]
  # No host, this machine has it: it launches here and warns about nuc.
  lap_state '[pulled]' '"Issue-42" = true'; lap_open
  _launch
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "launch: lap has Issue-42 (pulled); launching there" ]
  [ "${lines[1]}" = "launch: warning: nuc gave no answer (devagent 4.1.0 at $FAKE there is too old to answer; update devagent there); Issue-42 may also be there" ]
  [[ "$output" == *"launch: started devagent-42 on lap"* ]]
}

@test "an [hosts] entry with no ssh is no answer and never blocks a named launch" {
  cp "$TGT_DA/config.toml" "$DA_HOME/config.toml"
  cat >> "$DA_HOME/config.toml" <<'EOF'
[hosts.lap]
hostname = "lap"
[hosts.nuc]
hostname = "nuc-1"
ssh = "nuc"
[hosts.desk]
hostname = "desk"
EOF
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '[]' open; start_fix nuc
  _launch nuc
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "launch: note: desk was not asked (its [hosts] entry has no ssh)" ]
  [ "${lines[1]}" = "launch: started devagent-42 on nuc" ]
  [ "$(ssh_calls)" -eq 2 ]
  _launch
  [ "$status" -eq 6 ]
  [[ "$stderr" == *"and desk gave no answer"* ]]
  [[ "$stderr" == *$'\n  desk: no answer (not reachable from here (its [hosts] entry has no ssh))' ]]
}

@test "the ask and the start are bounded at 20 s and 90 s" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open; ask_fix desk '[]' open; start_fix nuc
  _timeout_logger
  _launch
  [ "$status" -eq 0 ]
  [ "$(grep -lx -- "-k 2 20 ssh" "$LOG"/timeout.* | wc -l)" -eq 2 ]
  [ "$(grep -lx -- "-k 2 20 bash" "$LOG"/timeout.* | wc -l)" -eq 1 ]
  [ "$(grep -lx -- "-k 2 90 ssh" "$LOG"/timeout.* | wc -l)" -eq 1 ]
}

@test "interrupt: TERM during the ask exits 143 and claims no start" {
  stub_ssh_at "$STUBBIN/ssh"
  touch "$FIX/nuc.ask.hang"; ask_fix desk '[]' open
  local start=$SECONDS
  run --separate-stderr timeout --preserve-status -s TERM 4 "$LAUNCH" devagent 42 3>&-
  [ "$status" -eq 143 ]
  (( SECONDS - start < 10 ))
  [[ "$stderr" != *"may have started"* ]]
  [ -s "$LOG/hang.pid" ]
  run ! kill -0 "$(cat "$LOG/hang.pid")"
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "pre: two arguments never print the table" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '[]' open; ask_fix desk '[]' open
  _launch
  [ "$status" -eq 7 ]
  [ "$(agents_calls)" -eq 0 ]
  [[ "$stderr" != *MACHINE* ]]
}

# _crlf_python — python3 that, after launch_start.py where succeeds, rewrites
# where.idx with a CRLF ending, as a native Windows python writes text (review C1).
_crlf_python() {
  local real; real="$(command -v python3)"
  cat > "$STUBBIN/python3" <<EOF2
#!/usr/bin/env bash
"$real" "\$@"; rc=\$?
if [[ \$rc -eq 0 && "\${2:-}" == where && -f "\$3/where.idx" ]]; then
  printf '%s\r\n' "\$(tr -d '\r\n' < "\$3/where.idx")" > "\$3/where.idx"
fi
exit \$rc
EOF2
  chmod +x "$STUBBIN/python3"
}

@test "review: a CRLF where.idx (native Windows python) still launches" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open; ask_fix desk '[]' open; start_fix nuc
  _crlf_python
  _launch
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "launch: nuc has Issue-42 (pulled); launching there" ]
  [ "${lines[1]}" = "launch: started devagent-42 on nuc" ]
}

@test "review: an index that is not a [hosts] row exits 5 with a line, and no go-ahead" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open; ask_fix desk '[]' open; start_fix nuc
  local real; real="$(command -v python3)"
  cat > "$STUBBIN/python3" <<EOF2
#!/usr/bin/env bash
if [[ "\${2:-}" == where ]]; then "$real" "\$@"; rc=\$?; printf '9\n' > "\$3/where.idx"; exit \$rc; fi
exec "$real" "\$@"
EOF2
  chmod +x "$STUBBIN/python3"
  _launch
  [ "$status" -eq 5 ]
  [ "$stderr" = "launch: the chosen machine's index is not a [hosts] row" ]
  [[ "$output" != *"launching there"* ]]
  [ "$(ssh_calls)" -eq 2 ]
}

@test "review: a where that fails after deciding prints no go-ahead line" {
  stub_ssh_at "$STUBBIN/ssh"
  ask_fix nuc '["pulled"]' open; ask_fix desk '[]' open; start_fix nuc
  local real; real="$(command -v python3)"
  cat > "$STUBBIN/python3" <<EOF2
#!/usr/bin/env bash
if [[ "\${2:-}" == where ]]; then mkdir -p "\$3/where.idx"; fi
exec "$real" "\$@"
EOF2
  chmod +x "$STUBBIN/python3"
  _launch
  [ "$status" -ne 0 ]
  [ "$status" -ne 7 ] && [ "$status" -ne 6 ]
  [[ "$output" != *"launching there"* ]]
  [ "$(ssh_calls)" -eq 2 ]
}
