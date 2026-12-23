#!/usr/bin/env bats
# tests/preship-delta-config.bats — #1241 Task 1: the delta re-verification
# opt-in, [project.<name>.preship] delta. preship_delta_enabled
# (scripts/lib/preship-delta.sh) is a setter-global, so each leg calls it in
# this shell and reads PRESHIP_DELTA_WHY; doctor's check_preship_delta is read
# from doctor's output.

bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/doctor-harness'

setup() {
  setup_tmp_devagent_home
  seed_doctor_project
  stub_claude_cli enabled
  cp "$DA_HOME/config.toml" "$DA_HOME/config.seed"
}
teardown() { teardown_tmp_devagent_home; }

# _cfg [<line>...]: the seeded config again, with <line>... after its last table.
_cfg() {
  cp "$DA_HOME/config.seed" "$DA_HOME/config.toml"
  [ "$#" -eq 0 ] || printf '%s\n' "" "$@" >> "$DA_HOME/config.toml"
}

# _lib: the lib, sourced after the libraries it needs.
_lib() {
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/preship-delta.sh"
}

# en [<project>]: preship_delta_enabled in this shell (bats `run` would lose
# PRESHIP_DELTA_WHY). RC holds its status, PRINTED whatever it wrote on stdout
# or stderr.
en() {
  RC=0
  preship_delta_enabled "${1:-volk}" >"$BATS_TEST_TMPDIR/en.out" 2>&1 || RC=$?
  PRINTED="$(cat "$BATS_TEST_TMPDIR/en.out")"
}

# _delta_lines: doctor's output lines that mention preship.delta.
_delta_lines() { printf '%s\n' "$output" | grep -F 'preship.delta' || true; }

@test "#1241 config: delta absent or false is rc 1, true is rc 0" {
  _lib
  en                                      # no [project.volk.preship] table
  [ "$RC" -eq 1 ]
  [ -z "$PRESHIP_DELTA_WHY" ]
  [ -z "$PRINTED" ]
  _cfg '[project.volk.preship]'           # the table without the key
  en
  [ "$RC" -eq 1 ]
  [ -z "$PRESHIP_DELTA_WHY" ]
  _cfg '[project.volk.preship]' 'delta = false'
  en
  [ "$RC" -eq 1 ]
  [ -z "$PRESHIP_DELTA_WHY" ]
  [ -z "$PRINTED" ]
  _cfg '[project.volk.preship]' 'delta = true'
  en
  [ "$RC" -eq 0 ]
  [ -z "$PRESHIP_DELTA_WHY" ]
  [ -z "$PRINTED" ]
  en other                                # volk's true is not another project's
  [ "$RC" -eq 1 ]
  [ -z "$PRESHIP_DELTA_WHY" ]
}

@test "#1241 config: a quoted \"true\", an integer and a table are rc 2 with a reason" {
  local pre="[project.volk.preship] delta must be true or false (a TOML boolean, unquoted), got"
  _lib
  _cfg '[project.volk.preship]' 'delta = "true"'
  en
  [ "$RC" -eq 2 ]
  [ "$PRESHIP_DELTA_WHY" = "$pre the string 'true'" ]
  [ -z "$PRINTED" ]
  _cfg '[project.volk.preship]' 'delta = 1'
  en
  [ "$RC" -eq 2 ]
  [ "$PRESHIP_DELTA_WHY" = "$pre '1'" ]
  _cfg '[project.volk.preship.delta]' 'x = 1'
  en
  [ "$RC" -eq 2 ]
  [ "$PRESHIP_DELTA_WHY" = "$pre a table" ]
  [ -z "$PRINTED" ]
  # a value get cannot print on one line names no text
  _cfg '[project.volk.preship]' 'delta = [{ a = 1 }]'
  en
  [ "$RC" -eq 2 ]
  [ "$PRESHIP_DELTA_WHY" = "$pre a value that cannot be printed" ]
  # a config that does not parse, and one that is missing, are unreadable: rc 2, never 1
  _cfg '[project.volk.preship' 'delta = true'
  en
  [ "$RC" -eq 2 ]
  [[ "$PRESHIP_DELTA_WHY" == "cannot read [project.volk.preship] delta from $DA_HOME/config.toml: "?* ]]
  [ -z "$PRINTED" ]
  rm "$DA_HOME/config.toml"
  en
  [ "$RC" -eq 2 ]
  [[ "$PRESHIP_DELTA_WHY" == "cannot read [project.volk.preship] delta from $DA_HOME/config.toml: "?* ]]
  # no project named
  RC=0
  preship_delta_enabled || RC=$?
  [ "$RC" -eq 2 ]
  [ "$PRESHIP_DELTA_WHY" = "preship_delta_enabled: a project is required" ]
  # a good value after a refusal leaves no reason behind
  _cfg '[project.volk.preship]' 'delta = true'
  en
  [ "$RC" -eq 0 ]
  [ -z "$PRESHIP_DELTA_WHY" ]
}

@test "#1241 config: a [defaults] preship table is never read" {
  _lib
  _cfg '[defaults.preship]' 'delta = true'
  en
  [ "$RC" -eq 1 ]
  [ -z "$PRESHIP_DELTA_WHY" ]
  _cfg '[defaults.preship]' 'delta = "junk"'    # not read, so not refused either
  en
  [ "$RC" -eq 1 ]
  [ -z "$PRESHIP_DELTA_WHY" ]
  _cfg '[defaults.preship]' 'delta = true' '' '[project.volk.preship]' 'delta = false'
  en
  [ "$RC" -eq 1 ]
  _cfg '[defaults.preship]' 'delta = false' '' '[project.volk.preship]' 'delta = true'
  en
  [ "$RC" -eq 0 ]
}

@test "#1241 config: sourcing preship-delta.sh sets no shell option, starts no program and prints nothing; the file holds no bash 4 construct" {
  # An empty PATH from before the source: an external command at source time
  # would fail it under set -e, or print.
  run --separate-stderr bash -euo pipefail -c '
    source "$1/scripts/lib/paths.sh"
    PATH=/nonexistent
    before="$(set +o; shopt -p)"
    source "$1/scripts/lib/preship-delta.sh"
    after="$(set +o; shopt -p)"
    [ "$before" = "$after" ] && declare -F preship_delta_enabled >/dev/null && echo same
  ' _ "$PLUGIN_ROOT"
  [ "$status" -eq 0 ]
  [ "$output" = same ]
  [ -z "$stderr" ]
  # The suite runs on bash 5, so a 4.x-only construct would stay green here while
  # an old-bash host got a parse error (the pattern is tests/doctor-prereqs.bats's).
  local banned hits
  banned='declare -[A-Za-z]*[Agn]|local -[A-Za-z]*n|\b(mapfile|readarray)\b|[,^]{1,2}\}|\[\[ -v |;;?&'
  hits="$(grep -v '^[[:space:]]*#' "$PLUGIN_ROOT/scripts/lib/preship-delta.sh" | grep -nE -- "$banned" || true)"
  [ -z "$hits" ] || { printf 'bash 4.x-only construct in preship-delta.sh:\n%s\n' "$hits" >&2; false; }
  run grep -cE -- "$banned" <<<'x="${v,,}"'   # the pattern does catch a known construct
  [ "$output" = 1 ]
}

@test "#1241 doctor: delta = \"yes\" is FAIL naming project.<p>.preship.delta; true and false are ok; absent prints no preship.delta line" {
  local v slot
  _cfg '[project.volk.preship]' 'delta = "yes"'
  # suite_slot's wording, word for word: the same value under its key too
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.volk.suite_slot yes
  run "$SCRIPTS/doctor.sh" volk
  [ "$status" -eq 1 ]
  [ "$(_delta_lines)" = "  FAIL project.volk.preship.delta — must be true or false (a TOML boolean, unquoted), got the string 'yes'" ]
  slot="$(printf '%s\n' "$output" | grep -F 'FAIL project.volk.suite_slot — ')"
  [ "${slot#* — }" = "must be true or false (a TOML boolean, unquoted), got the string 'yes'" ]
  for v in true false; do
    _cfg '[project.volk.preship]' "delta = $v"
    run "$SCRIPTS/doctor.sh" volk
    [ "$status" -eq 0 ]
    [ "$(_delta_lines)" = "  OK   project.volk.preship.delta" ]
  done
  _cfg
  run "$SCRIPTS/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"[project: volk]"* ]]   # control: the project block ran
  [ -z "$(_delta_lines)" ]
}
