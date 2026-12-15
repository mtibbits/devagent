#!/usr/bin/env bats
# tests/suite-slot-config.bats — #1278 Task 1: the suite slot's three config
# keys, their resolution (suite_slot_resolve in scripts/lib/suite-slot.sh, a
# setter-global, so each leg calls it in this shell and reads the globals), the
# test seams it resolves, doctor's check_suite_slot and docs/configuration.md.

bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/doctor-harness'

setup() {
  setup_tmp_devagent_home
  seed_doctor_project
  stub_claude_cli enabled
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/suite-slot.sh"
  SLOT="$BATS_TEST_TMPDIR/slot"
  mkdir -p "$SLOT"
}
teardown() { teardown_tmp_devagent_home; }

# write_cfg <[defaults] lines> <[project.volk] lines> [<text after the tables>]
# The seeded doctor fixture with extra keys; the project keeps its state file.
write_cfg() {
  cat > "$DA_HOME/config.toml" <<TOML
[defaults]
checklist_template = "standard"
${1:-}

[project.volk]
source_dir = "$DA_HOME/fake-src"
devdoc_dir = "$DA_HOME/fake-devdoc"
default_baseline = "origin/main"
${2:-}

[project.volk.issue_source]
backend    = "github"
repo       = "gnuradio/volk"
dir_prefix = "Issue-"

[project.volk.code_source]
backend  = "github"
upstream = "gnuradio/volk"
fork     = "mtibbits/volk"
${3:-}
TOML
}

# res [<project>] — suite_slot_resolve in this shell (bats `run` would lose the
# globals). RC holds its status, PRINTED whatever it wrote on stdout or stderr.
res() {
  RC=0
  suite_slot_resolve "${1:-volk}" >"$BATS_TEST_TMPDIR/res.out" 2>&1 || RC=$?
  PRINTED="$(cat "$BATS_TEST_TMPDIR/res.out")"
}

# seams_on — the seams' one switch: DEVAGENT_SUITE_SLOT_TEST_SEAMS=1, exactly.
seams_on() { export DEVAGENT_SUITE_SLOT_TEST_SEAMS=1; }

on_cfg() { write_cfg "suite_slot_dir = \"$SLOT\"${1:+$'\n'$1}" "suite_slot = true"; }

doctor() { run "$PLUGIN_ROOT/scripts/doctor.sh" "$@"; }

@test "resolve: no suite_slot_dir is off" {
  write_cfg "" "suite_slot = true"
  res
  [ "$RC" -eq 0 ]
  [ "$SUITE_SLOT_ON" = 0 ]
  [ "$SUITE_SLOT_OFF_WHY" = "suite_slot_dir is not set" ]
  [ -z "$SUITE_SLOT_DIR" ]
  [ -z "$PRINTED" ]
  # a config with none of the keys is off for the same reason
  seed_doctor_project
  res
  [ "$RC" -eq 0 ] && [ "$SUITE_SLOT_ON" = 0 ]
  [ "$SUITE_SLOT_OFF_WHY" = "suite_slot_dir is not set" ]
  [ -z "$PRINTED" ]
}

@test "resolve: a project not opted in is off" {
  local line
  for line in "" "suite_slot = false"; do
    write_cfg "suite_slot_dir = \"$SLOT\"" "$line"
    res
    [ "$RC" -eq 0 ]
    [ "$SUITE_SLOT_ON" = 0 ]
    [ "$SUITE_SLOT_OFF_WHY" = "project volk has not set suite_slot = true" ]
    [ -z "$PRINTED" ]
  done
  # the directory and the wait are checked only for an opted-in project
  write_cfg "suite_slot_dir = \"rel/missing\""$'\n'"suite_slot_wait_secs = 86401" ""
  res
  [ "$RC" -eq 0 ] && [ "$SUITE_SLOT_ON" = 0 ]
  [ "$SUITE_SLOT_OFF_WHY" = "project volk has not set suite_slot = true" ]
}

@test "resolve: dir and suite_slot = true are on, wait 7200" {
  on_cfg
  res
  [ "$RC" -eq 0 ]
  [ "$SUITE_SLOT_ON" = 1 ]
  [ "$SUITE_SLOT_DIR" = "$SLOT" ]
  [ "$SUITE_SLOT_WAIT" = 7200 ]
  [ -z "$SUITE_SLOT_OFF_WHY" ]
  [ -z "$SUITE_SLOT_ERR" ]
  [ -z "$PRINTED" ]
  # the production seam values
  [ "$SUITE_SLOT_BEAT_SECS $SUITE_SLOT_POLL_SECS $SUITE_SLOT_STALE_POLLS" = "30 30 10" ]
  [ "$SUITE_SLOT_NOTE_SECS $SUITE_SLOT_TOUCH_SECS $SUITE_SLOT_GAP_SECS" = "300 60 60" ]
  [ -z "$SUITE_SLOT_CLOCK_SKEW$SUITE_SLOT_TRACE$SUITE_SLOT_RECHECK_GATE$SUITE_SLOT_MKDIR_GATE" ]
}

@test "resolve: suite_slot_wait_secs bounds" {
  local v
  for v in 0 86400 '"300"'; do
    on_cfg "suite_slot_wait_secs = $v"
    res
    [ "$RC" -eq 0 ] || { echo "rc $RC for $v: $SUITE_SLOT_ERR"; return 1; }
    [ "$SUITE_SLOT_ON" = 1 ]
    [ "$SUITE_SLOT_WAIT" = "${v//\"/}" ]
  done
  for v in -1 86401 1.5 '"007"' '""' 12345678901234567890; do
    on_cfg "suite_slot_wait_secs = $v"
    res
    [ "$RC" -eq 2 ] || { echo "rc $RC for $v"; return 1; }
    [ "$SUITE_SLOT_ON" = 0 ]
    [[ "$SUITE_SLOT_ERR" == "[defaults] suite_slot_wait_secs must be whole seconds from 0 to 86400, got '${v//\"/}'" ]] \
      || { echo "for $v: $SUITE_SLOT_ERR"; return 1; }
    [ -z "$PRINTED" ]
  done
}

@test "resolve: a non-boolean suite_slot is refused even with the dir unset" {
  local v
  for v in '"yes"' '"true"' 1 '[{ a = 1 }]'; do
    write_cfg "" "suite_slot = $v"
    res
    [ "$RC" -eq 2 ] || { echo "rc $RC for $v"; return 1; }
    [ "$SUITE_SLOT_ON" = 0 ]
    [[ "$SUITE_SLOT_ERR" == "[project.volk] suite_slot must be true or false (a TOML boolean, unquoted), got "* ]]
    [ -z "$PRINTED" ]
  done
  write_cfg "" 'suite_slot = "true"'
  res
  [ "$SUITE_SLOT_ERR" = "[project.volk] suite_slot must be true or false (a TOML boolean, unquoted), got the string 'true'" ]
  write_cfg "" 'suite_slot = [{ a = 1 }]'
  res
  [[ "$SUITE_SLOT_ERR" == *"got a value that cannot be printed" ]]
  write_cfg "" "" $'[project.volk.suite_slot]\nx = 1'
  res
  [ "$RC" -eq 2 ]
  [[ "$SUITE_SLOT_ERR" == "[project.volk] suite_slot must be true or false"*"got a table" ]]
}

@test "resolve: a table or unprintable suite_slot_wait_secs or suite_slot_dir is refused, not defaulted" {
  write_cfg "suite_slot_dir = \"$SLOT\"" "suite_slot = true" $'[defaults.suite_slot_wait_secs]\nx = 1'
  res
  [ "$RC" -eq 2 ] && [ "$SUITE_SLOT_ON" = 0 ]
  [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot_wait_secs is a table, not a value" ]
  on_cfg 'suite_slot_wait_secs = [{ a = 1 }]'
  res
  [ "$RC" -eq 2 ]
  [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot_wait_secs holds a value that cannot be printed" ]
  write_cfg "" "suite_slot = true" $'[defaults.suite_slot_dir]\nx = 1'
  res
  [ "$RC" -eq 2 ] && [ "$SUITE_SLOT_ON" = 0 ]
  [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot_dir is a table, not a value" ]
  write_cfg 'suite_slot_dir = [{ a = 1 }]' "suite_slot = true"
  res
  [ "$RC" -eq 2 ]
  [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot_dir holds a value that cannot be printed" ]
  # a control character is never printed back
  write_cfg 'suite_slot_dir = "/tmp/a\u0007b"' "suite_slot = true"
  res
  [ "$RC" -eq 2 ]
  [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot_dir holds a value that cannot be printed" ]
}

@test "resolve: exported seams are ignored without DEVAGENT_SUITE_SLOT_TEST_SEAMS=1" {
  on_cfg
  export DEVAGENT_SUITE_SLOT_POLL_SECS=1 DEVAGENT_SUITE_SLOT_BEAT_SECS=2 DEVAGENT_SUITE_SLOT_TRACE="$BATS_TEST_TMPDIR/trace"
  res
  [ "$RC" -eq 0 ] && [ "$SUITE_SLOT_ON" = 1 ]
  [ "$SUITE_SLOT_POLL_SECS" = 30 ] && [ "$SUITE_SLOT_BEAT_SECS" = 30 ] && [ -z "$SUITE_SLOT_TRACE" ]
  # only exactly "1" opens the switch
  local v
  for v in "" 0 true yes " 1" "1 " 01; do
    export DEVAGENT_SUITE_SLOT_TEST_SEAMS="$v"
    res
    [ "$RC" -eq 0 ] && [ "$SUITE_SLOT_POLL_SECS" = 30 ] || { echo "switch '$v' opened the seams"; return 1; }
  done
  # a trust policy's test_seams = true is not the switch
  unset DEVAGENT_SUITE_SLOT_TEST_SEAMS
  TRUST_IN_SCOPE=1
  declare -gA TRUST_VAL=([test_seams]=true)
  res
  [ "$SUITE_SLOT_POLL_SECS" = 30 ]
  # control: with the switch the seams are honoured; GAP follows POLL
  unset TRUST_IN_SCOPE TRUST_VAL
  seams_on
  res
  [ "$RC" -eq 0 ]
  [ "$SUITE_SLOT_POLL_SECS $SUITE_SLOT_BEAT_SECS $SUITE_SLOT_GAP_SECS" = "1 2 2" ]
  [ "$SUITE_SLOT_TRACE" = "$BATS_TEST_TMPDIR/trace" ]
  export DEVAGENT_SUITE_SLOT_STALE_POLLS=3 DEVAGENT_SUITE_SLOT_NOTE_SECS=4 DEVAGENT_SUITE_SLOT_TOUCH_SECS=5 \
         DEVAGENT_SUITE_SLOT_GAP_SECS=9 DEVAGENT_SUITE_SLOT_CLOCK_SKEW=3:-3600 \
         DEVAGENT_SUITE_SLOT_RECHECK_GATE="$BATS_TEST_TMPDIR/gate" \
         DEVAGENT_SUITE_SLOT_MKDIR_GATE="$BATS_TEST_TMPDIR/mkgate"
  res
  [ "$RC" -eq 0 ]
  [ "$SUITE_SLOT_STALE_POLLS $SUITE_SLOT_NOTE_SECS $SUITE_SLOT_TOUCH_SECS $SUITE_SLOT_GAP_SECS" = "3 4 5 9" ]
  [ "$SUITE_SLOT_CLOCK_SKEW" = 3:-3600 ]
  [ "$SUITE_SLOT_RECHECK_GATE" = "$BATS_TEST_TMPDIR/gate" ]
  [ "$SUITE_SLOT_MKDIR_GATE" = "$BATS_TEST_TMPDIR/mkgate" ]
}

@test "resolve: [defaults] suite_slot is refused even with the dir unset" {
  local v
  for v in true false; do
    write_cfg "suite_slot = $v" ""
    res
    [ "$RC" -eq 2 ] && [ "$SUITE_SLOT_ON" = 0 ]
    [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot is refused: the opt-in is per project; set [project.<name>] suite_slot = true instead" ]
    [ -z "$PRINTED" ]
  done
}

@test "resolve: a relative or missing suite_slot_dir is refused; ~ is expanded" {
  write_cfg 'suite_slot_dir = "rel/slot"' "suite_slot = true"
  res
  [ "$RC" -eq 2 ] && [ "$SUITE_SLOT_ON" = 0 ]
  [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot_dir must be an absolute path, got 'rel/slot'" ]
  write_cfg "suite_slot_dir = \"$BATS_TEST_TMPDIR/nope\"" "suite_slot = true"
  res
  [ "$RC" -eq 2 ]
  [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot_dir is not an existing directory, got '$BATS_TEST_TMPDIR/nope'" ]
  : > "$BATS_TEST_TMPDIR/afile"
  write_cfg "suite_slot_dir = \"$BATS_TEST_TMPDIR/afile\"" "suite_slot = true"
  res
  [ "$RC" -eq 2 ]
  [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot_dir is not an existing directory, got '$BATS_TEST_TMPDIR/afile'" ]
  write_cfg 'suite_slot_dir = 5' "suite_slot = true"
  res
  [ "$RC" -eq 2 ]
  [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot_dir must be a string (a directory path), got '5'" ]
  # ~ is expanded
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/slots"
  write_cfg 'suite_slot_dir = "~/slots"' "suite_slot = true"
  res
  [ "$RC" -eq 0 ] || { echo "$SUITE_SLOT_ERR"; return 1; }
  [ "$SUITE_SLOT_ON" = 1 ]
  [ "$SUITE_SLOT_DIR" = "$HOME/slots" ]
  rmdir "$HOME/slots"
  res
  [ "$RC" -eq 2 ]
  [ "$SUITE_SLOT_ERR" = "[defaults] suite_slot_dir is not an existing directory, got '~/slots' ($HOME/slots)" ]
}

@test "resolve: an invalid seam is refused naming it, only when on" {
  seams_on
  on_cfg
  local name v
  for name in BEAT_SECS POLL_SECS STALE_POLLS NOTE_SECS TOUCH_SECS GAP_SECS; do
    for v in 0 abc 100000 -1 01; do
      export "DEVAGENT_SUITE_SLOT_$name=$v"
      res
      [ "$RC" -eq 2 ] || { echo "rc $RC for $name=$v"; return 1; }
      [ "$SUITE_SLOT_ON" = 0 ]
      [ "$SUITE_SLOT_ERR" = "DEVAGENT_SUITE_SLOT_$name must be a whole number from 1 to 99999, got '$v'" ] \
        || { echo "$SUITE_SLOT_ERR"; return 1; }
    done
    unset "DEVAGENT_SUITE_SLOT_$name"
  done
  for v in abc 0:5 3:0 3 :5 3:5x 1234567:5; do
    export DEVAGENT_SUITE_SLOT_CLOCK_SKEW="$v"
    res
    [ "$RC" -eq 2 ] || { echo "rc $RC for SKEW=$v"; return 1; }
    [ "$SUITE_SLOT_ERR" = "DEVAGENT_SUITE_SLOT_CLOCK_SKEW must be <poll>:<seconds> (poll 1-999999, seconds a non-zero integer of up to 7 digits), got '$v'" ]
  done
  unset DEVAGENT_SUITE_SLOT_CLOCK_SKEW
  for name in TRACE RECHECK_GATE MKDIR_GATE; do
    export "DEVAGENT_SUITE_SLOT_$name=rel/file"
    res
    [ "$RC" -eq 2 ]
    [ "$SUITE_SLOT_ERR" = "DEVAGENT_SUITE_SLOT_$name must be an absolute file path, got 'rel/file'" ]
    unset "DEVAGENT_SUITE_SLOT_$name"
  done
  # off: the seams are not read, so a bad one is not refused
  export DEVAGENT_SUITE_SLOT_BEAT_SECS=0 DEVAGENT_SUITE_SLOT_POLL_SECS=abc DEVAGENT_SUITE_SLOT_CLOCK_SKEW=bad
  write_cfg "suite_slot_dir = \"$SLOT\"" ""
  res
  [ "$RC" -eq 0 ] && [ "$SUITE_SLOT_ON" = 0 ]
  [ "$SUITE_SLOT_BEAT_SECS $SUITE_SLOT_POLL_SECS" = "30 30" ] && [ -z "$SUITE_SLOT_CLOCK_SKEW" ]
}

@test "resolve: sourcing suite-slot.sh leaves set +o and shopt -p unchanged and prints nothing" {
  run --separate-stderr bash -euo pipefail -c '
    source "$1/scripts/lib/paths.sh"
    source "$1/scripts/lib/io.sh"
    source "$1/scripts/lib/config.sh"
    before="$(set +o; shopt -p)"
    source "$1/scripts/lib/suite-slot.sh"
    after="$(set +o; shopt -p)"
    [ "$before" = "$after" ] && declare -F heartbeat_touch >/dev/null && echo same
  ' _ "$PLUGIN_ROOT"
  [ "$status" -eq 0 ]
  [ "$output" = same ]
  [ -z "$stderr" ]
}

@test "doctor: absent keys print no suite_slot row" {
  doctor volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"[project: volk]"* ]]   # control: the project block ran
  [[ "$output" != *suite_slot* ]]
  doctor
  [ "$status" -eq 0 ]
  [[ "$output" != *suite_slot* ]]
}

@test "doctor: suite_slot_dir ok / missing fail / unwritable fail" {
  write_cfg "suite_slot_dir = \"$SLOT\"" "suite_slot = true"
  doctor volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK   defaults.suite_slot_dir"* ]]
  [[ "$output" == *"OK   project.volk.suite_slot"* ]]
  [ -z "$(ls -A "$SLOT")" ]   # the probe left nothing behind
  write_cfg "suite_slot_dir = \"$BATS_TEST_TMPDIR/nope\""
  doctor volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL defaults.suite_slot_dir — is not an existing directory, got '$BATS_TEST_TMPDIR/nope'"* ]]
  write_cfg 'suite_slot_dir = "rel/slot"'
  doctor volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL defaults.suite_slot_dir — must be an absolute path, got 'rel/slot'"* ]]
  chmod a-w "$SLOT"
  if ( : > "$SLOT/x" ) 2>/dev/null; then
    rm -f "$SLOT/x"; chmod u+w "$SLOT"
    skip "a dir stays writable after chmod a-w (root or noacl)"
  fi
  write_cfg "suite_slot_dir = \"$SLOT\""
  doctor volk
  chmod u+w "$SLOT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL defaults.suite_slot_dir — is not writable: a probe file could not be created in '$SLOT'"* ]]
}

@test "doctor: wait out of range fails; [defaults] suite_slot fails; non-boolean project suite_slot fails; project-level suite_slot_dir and suite_slot_wait_secs fail" {
  write_cfg "suite_slot_wait_secs = 86400" ""
  doctor volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK   defaults.suite_slot_wait_secs"* ]]
  write_cfg "suite_slot_wait_secs = 86401" ""
  doctor volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL defaults.suite_slot_wait_secs — must be whole seconds from 0 to 86400, got '86401'"* ]]
  write_cfg "suite_slot = true" ""
  doctor volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL defaults.suite_slot — refused: the opt-in is per project; set [project.<name>] suite_slot = true instead"* ]]
  write_cfg "" 'suite_slot = "yes"'
  doctor volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL project.volk.suite_slot — must be true or false (a TOML boolean, unquoted), got the string 'yes'"* ]]
  write_cfg "" $'suite_slot_dir = "/tmp"\nsuite_slot_wait_secs = 60'
  doctor volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL project.volk.suite_slot_dir — [defaults] only; never read here: move it to [defaults]"* ]]
  [[ "$output" == *"FAIL project.volk.suite_slot_wait_secs — [defaults] only; never read here: move it to [defaults]"* ]]
}

@test "doctor: suite_slot = true with no suite_slot_dir warns that it never waits" {
  write_cfg "" "suite_slot = true"
  doctor volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN project.volk.suite_slot — suite_slot = true, but [defaults] suite_slot_dir is not set, so this project never waits"* ]]
  write_cfg "" "suite_slot = false"
  doctor volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK   project.volk.suite_slot"* ]]
  [[ "$output" != *"never waits"* ]]
}

# _slot_section — docs/configuration.md from "## Suite slot" to the next "## ".
_slot_section() {
  awk '/^## Suite slot/ { s = 1; print; next } s && /^## / { exit } s' "$PLUGIN_ROOT/docs/configuration.md"
}

@test "docs: configuration.md documents the three keys and the two-config laptop example" {
  local sec k
  sec="$(_slot_section)"
  [ -n "$sec" ]
  for k in suite_slot_dir suite_slot suite_slot_wait_secs; do
    printf '%s\n' "$sec" | grep -qE "^\| \`$k\` \|" || { echo "no table row for $k"; return 1; }
  done
  # one example block carries suite_slot_dir for both environments
  printf '%s\n' "$sec" | awk '
    /^```/ { if (inb) { if (c && m) ok = 1; inb = 0; c = 0; m = 0 } else inb = 1; next }
    inb && /suite_slot_dir *= *"C:\// { c = 1 }
    inb && /suite_slot_dir *= *"\/mnt\/c\// { m = 1 }
    END { exit (ok ? 0 : 1) }'
  for k in 7200 86400 'CI never sets' 'suite-slot.sh run' 'shortest timeout'; do
    printf '%s\n' "$sec" | tr '\n' ' ' | grep -qF "$k" || { echo "section lacks: $k"; return 1; }
  done
}
