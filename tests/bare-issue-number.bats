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

# ---- resume and switch (the parked domain) ----------------------------------

# _park <id>...: make each id parked in state (beside qf_project's Issue-8).
_park() {
  local id
  for id in "$@"; do python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" "parked.$id" true; done
}

# _snap / _restore: the state file and the devdoc tree, for an A/B pair of runs.
_snap() { rm -rf "$BATS_TEST_TMPDIR/snap"; mkdir -p "$BATS_TEST_TMPDIR/snap"; cp -a "$DA_HOME/state" "$BATS_TEST_TMPDIR/devDoc" "$BATS_TEST_TMPDIR/snap/"; }
_restore() { rm -rf "$DA_HOME/state" "$BATS_TEST_TMPDIR/devDoc"; cp -a "$BATS_TEST_TMPDIR/snap/state" "$DA_HOME/state"; cp -a "$BATS_TEST_TMPDIR/snap/devDoc" "$BATS_TEST_TMPDIR/devDoc"; }

# _masked_hash: _hash with log timestamps masked (`- YYYY-MM-DD HH:MM`) and
# updated_at values dropped, so two runs a minute apart compare equal.
_masked_hash() {
  (cd "$BATS_TEST_TMPDIR" && find "$DA_HOME/state" devDoc -type f | LC_ALL=C sort | while read -r p; do
     printf '%s ' "$p"; sed -E -e 's/^- [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}/- T/' -e '/^updated_at = /d' "$p" | sha256sum
   done) | sha256sum
}

# _no_bare_keys: no all-digits key under [parked] or [context].
_no_bare_keys() {
  local t k
  for t in parked context; do
    while IFS= read -r k; do
      case "$k" in ''|*[!0-9]*) ;; *) echo "bare key $t.$k" >&2; return 1 ;; esac
    done < <(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" list-keys "$STATE" "$t" 2>/dev/null || true)
  done
}

@test "resume 42 == resume Issue-42" {
  _park Issue-42
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" active_issue ""
  printf -- '- [P]  0. pull\n' > "$DEVDOC/Issue-42/checklist.md"
  _snap
  local a_rc a_out a_err a_h
  run --separate-stderr "$S/resume.sh" wid Issue-42
  a_rc="$status" a_out="$output" a_err="$stderr" a_h="$(_masked_hash)"
  [ "$a_rc" -eq 0 ]
  _restore
  run --separate-stderr "$S/resume.sh" wid 42
  [ "$status" -eq "$a_rc" ] && [ "$output" = "$a_out" ] && [ "$stderr" = "$a_err" ] || { echo "rc=$status out=$output err=$stderr"; false; }
  [ "$(_masked_hash)" = "$a_h" ]
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-42 ]
  [[ "$stderr" != *"names no"* ]]
  _no_bare_keys
}

@test "resume/switch count only parked candidates" {
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  printf -- '- [P]  0. pull\n' > "$DEVDOC/Issue-Fork-42/checklist.md"
  # none parked -> 14, the parked wording, nothing written
  local before
  before="$(_hash)"
  run --separate-stderr "$S/resume.sh" wid 42
  [ "$status" -eq "$NF" ]
  [ "$stderr" = "resume: '42' names no parked issue for wid (tried: Issue-42, Issue-Fork-42)" ]
  run --separate-stderr "$S/switch.sh" wid 42
  [ "$status" -eq "$NF" ]
  [ "$stderr" = "switch: '42' names no parked issue for wid (tried: Issue-42, Issue-Fork-42)" ]
  [ "$(_hash)" = "$before" ]
  # both dirs exist, only the fork one parked -> the fork id
  _park Issue-Fork-42
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" active_issue ""
  run --separate-stderr "$S/resume.sh" wid 42
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-Fork-42 ]
  _no_bare_keys
}

@test "resume 42 with both parked -> 15, both ids listed; --fork and --origin resolve" {
  _fork
  mkdir "$DEVDOC/Issue-Fork-42"
  _park Issue-42 Issue-Fork-42
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$STATE" active_issue ""
  _snap
  local before
  before="$(_hash)"
  run --separate-stderr "$S/resume.sh" wid 42
  [ "$status" -eq "$AMB" ]
  [[ "$stderr" == "resume: '42' is ambiguous for wid: Issue-42 and Issue-Fork-42 are both parked. Add --origin or --fork"* ]]
  [ "$(_hash)" = "$before" ]
  run --separate-stderr "$S/resume.sh" wid 42 --fork
  [ "$status" -eq 0 ]
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-Fork-42 ]
  _restore
  run --separate-stderr "$S/resume.sh" wid 42 --origin
  [ "$status" -eq 0 ]
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-42 ]
  _restore
  run --separate-stderr "$S/resume.sh" wid 42 --frok
  [ "$status" -eq 2 ]
  _no_bare_keys
}

@test "switch 42 parks the active issue and resumes Issue-42; a not-found target leaves the active issue untouched" {
  local before
  before="$(_hash)"
  run --separate-stderr "$S/switch.sh" wid 43
  [ "$status" -eq "$NF" ]
  [ "$(_hash)" = "$before" ]
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-7 ]
  _park Issue-42
  run --separate-stderr "$S/switch.sh" wid 42
  [ "$status" -eq 0 ] || { echo "$stderr"; false; }
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" active_issue)" = Issue-42 ]
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" list-keys "$STATE" parked | grep -qx Issue-7
  _no_bare_keys
}

# Accepted (improve): resume counts only [parked] candidates, so a quarantined
# Issue-42 that is not parked is "no parked issue" (14) for the bare number and
# a quarantine (11) for the full id. Nothing is acted on either way.
@test "resume 42 with Issue-42 quarantined but not parked -> 14, resume Issue-42 -> 11" {
  _mark "$DEVDOC/Issue-42"
  run --separate-stderr "$S/resume.sh" wid 42
  [ "$status" -eq "$NF" ]
  run --separate-stderr "$S/resume.sh" wid Issue-42
  [ "$status" -eq 11 ]
}
