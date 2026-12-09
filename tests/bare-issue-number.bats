#!/usr/bin/env bats
# bats file_tags=gitbash
# #1098: a bare issue number (`42`) wherever a command takes an issue. Each
# entry point resolves it to the one existing full id before any guard keys on
# it, and acts exactly as with the full id; 14 names no issue, 15 more than one.
# The fixture is quarantine-fixture's project `wid` (Issue-7 active, Issue-8
# parked), with Issue-42 (and, per test, Issue-Fork-42) beside it.
# Exit codes are read by id through trust_exit_code. Test names stay ASCII
# (register Issue-1234).

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

setup() {
  qf_project
  S="$PLUGIN_ROOT/scripts"
  STATE="$DA_HOME/state/wid.toml"
  mkdir -p "$DEVDOC/Issue-42"
  NF="$(_code issue-not-found)" AMB="$(_code issue-ambiguous)"
  [ "$NF" = 14 ] && [ "$AMB" = 15 ]
}

teardown() { teardown_tmp_devagent_home; }

_code() { bash -c 'source "$PLUGIN_ROOT/scripts/lib/refusals.sh"; trust_exit_code "$1"' _ "$1"; }

# _fork: configure the fork source (prefix Issue-Fork-) beside the origin.
_fork() {
  printf '\n[project.wid.issue_source_fork]\nbackend = "github"\nrepo = "acme/widgets-fork"\ndir_prefix = "Issue-Fork-"\n' >> "$DA_HOME/config.toml"
}

_mark() {
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#%s\nreason screen\nevent ? ?\n' \
    "${1##*-}" > "$1/QUARANTINE"
}

# _hash: the state file and the devdoc tree, names and bytes.
_hash() {
  (cd "$BATS_TEST_TMPDIR" && find "$DA_HOME/state" devDoc \( -type f -o -type d \) | LC_ALL=C sort \
    | while read -r p; do printf '%s ' "$p"; if [ -f "$p" ]; then sha256sum < "$p"; else echo; fi; done) | sha256sum
}

# ---- quarantine-check (the 16 skill-backed step commands + updatewbs) --------

@test "quarantine-check 42 == quarantine-check Issue-42" {
  local a b
  run --separate-stderr "$S/quarantine-check.sh" wid 42
  [ "$status" -eq 0 ] && [ "$stderr" = "" ]
  _mark "$DEVDOC/Issue-42"
  run --separate-stderr "$S/quarantine-check.sh" wid Issue-42
  [ "$status" -eq 11 ]
  a="$stderr"
  run --separate-stderr "$S/quarantine-check.sh" wid 42
  [ "$status" -eq 11 ]
  b="$stderr"
  [ "$a" = "$b" ] && [[ "$a" == *"Issue-42"* || "$a" == *"#42"* ]]
}

@test "quarantine-check: -- 42 tests fail checks the active issue" {
  _mark "$DEVDOC/Issue-42"
  run --separate-stderr "$S/quarantine-check.sh" wid -- 42 tests fail
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  _mark "$DEVDOC/Issue-7"
  run --separate-stderr "$S/quarantine-check.sh" wid -- 42 tests fail
  [ "$status" -eq 11 ]
}

@test "quarantine-check: fix the parser checks the active issue" {
  _mark "$DEVDOC/Issue-42"
  run --separate-stderr "$S/quarantine-check.sh" wid fix the parser
  [ "$status" -eq 0 ]
  _mark "$DEVDOC/Issue-7"
  run --separate-stderr "$S/quarantine-check.sh" wid fix the parser
  [ "$status" -eq 11 ]
}

@test "quarantine-check: 42 --fork fix it checks Issue-Fork-42" {
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  _mark "$DEVDOC/Issue-42"
  run --separate-stderr "$S/quarantine-check.sh" wid 42 --fork fix it
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  _mark "$DEVDOC/Issue-Fork-42"
  run --separate-stderr "$S/quarantine-check.sh" wid 42 --fork fix it
  [ "$status" -eq 11 ]
}

@test "quarantine-check: --fork alone and Issue-42 --fork -> 2" {
  _fork
  run --separate-stderr "$S/quarantine-check.sh" wid --fork
  [ "$status" -eq 2 ]
  [ "$stderr" = "quarantine-check: --origin and --fork need a bare issue number before them" ]
  run --separate-stderr "$S/quarantine-check.sh" wid Issue-42 --fork
  [ "$status" -eq 2 ]
  [ "$stderr" = "quarantine-check: --origin and --fork apply only to a bare issue number, got 'Issue-42'" ]
}

@test "quarantine-check: ambiguous -> 15; not found -> 14; nothing written" {
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  local before
  before="$(_hash)"
  run --separate-stderr "$S/quarantine-check.sh" wid 42
  [ "$status" -eq "$AMB" ]
  [[ "$stderr" == "quarantine-check: '42' is ambiguous for wid: Issue-42 and Issue-Fork-42 both exist."* ]]
  run --separate-stderr "$S/quarantine-check.sh" wid 43
  [ "$status" -eq "$NF" ]
  [ "$stderr" = "quarantine-check: '43' names no issue for wid (tried: Issue-43, Issue-Fork-43)" ]
  [ "$(_hash)" = "$before" ]
}
