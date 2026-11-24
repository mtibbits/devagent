#!/usr/bin/env bats
# #953: the statement of work (scripts/lib/sow.sh) and the fixtures its tests
# share. Task 1: the quarantine backend stub answers the reads pull makes
# under trust — `events` per call, `events --kinds`, `comment-records` — and
# the trust shim answers them for the trust-identity and trust-doctor pulls.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

setup() {
  qf_project
  STUB="$DEVAGENT_ISSUE_BACKEND_DIR/github.sh"
  REAL="$PLUGIN_ROOT/scripts/issue/github.sh"
}

teardown() { teardown_tmp_devagent_home; }

@test "fixture: events answers per call" {
  qf_rec 2026-11-01T09:00:00Z 11 2002 user commented 501
  printf 'one\n' > "$QB_DIR/events.2.tsv"
  echo 0 > "$QB_DIR/events.2.rc"
  printf 'three\n' > "$QB_DIR/events.3.tsv"
  echo 5 > "$QB_DIR/events.3.rc"
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '2026-11-01T09:00:00Z\t11\t2002\tuser\tcommented\t501')" ]
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ "$output" = one ]
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 5 ]
  [ -z "$output" ]
  # call 4 has no override: the defaults again.
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ "$output" = "$(cat "$QB_DIR/events.tsv")" ]
  [ "$(cat "$QB_DIR/events.n")" = 4 ]
  # --kinds is not counted, and the log line is the whole argv.
  run --separate-stderr "$STUB" events --kinds acme/widgets
  [ "$(cat "$QB_DIR/events.n")" = 4 ]
  [ "$(tail -n 1 "$QB_DIR/calls")" = "events --kinds acme/widgets" ]
  [ "$(grep -c '^events acme/widgets 7$' "$QB_DIR/calls")" -eq 4 ]
}

@test "fixture: events falls back to events.rc per call" {
  echo 3 > "$QB_DIR/events.rc"
  echo 'boom' > "$QB_DIR/events.err"
  printf 'two\n' > "$QB_DIR/events.2.tsv"
  echo 0 > "$QB_DIR/events.2.rc"
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 3 ]
  [ "$stderr" = boom ]
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ "$output" = two ]
}

@test "fixture: --kinds defaults to the GitHub table and takes kinds.tsv" {
  run --separate-stderr "$STUB" events --kinds acme/widgets
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 11 ]
  [ "${lines[4]}" = "$(printf 'deleted-comment\tdetail-unknown')" ]
  [ "$output" = "$("$REAL" events --kinds acme/widgets)" ]
  qf_kinds created full edited-body actor-unknown commented full
  run --separate-stderr "$STUB" events --kinds acme/widgets
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'created\tfull\nedited-body\tactor-unknown\ncommented\tfull')" ]
  echo 78 > "$QB_DIR/kinds.rc"
  run --separate-stderr "$STUB" events --kinds acme/widgets
  [ "$status" -eq 78 ]
  [ -z "$output" ]
}

@test "fixture: comment-records prints crecs.tsv and honours crecs.rc" {
  run --separate-stderr "$STUB" comment-records acme/widgets 7
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  qf_crec 501 2002 2026-11-01T09:00:00Z "" $'line one\nline\ttwo \\ end\r'
  qf_crec 502 3003 2026-11-01T09:05:00Z 2026-11-01T09:06:00Z 'by a bot' bot
  run --separate-stderr "$STUB" comment-records acme/widgets 7
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "$(printf '501\t2002\tuser\t2026-11-01T09:00:00Z\t\tline one\\nline\\ttwo \\\\ end\\r')" ]
  [ "${lines[1]}" = "$(printf '502\t3003\tbot\t2026-11-01T09:05:00Z\t2026-11-01T09:06:00Z\tby a bot')" ]
  # the line is bc_crec's: its body unescapes to the bytes given.
  body="$(head -n 1 "$QB_DIR/crecs.tsv" | cut -f6 \
    | jq -jR "$(. "$PLUGIN_ROOT/scripts/lib/issue-events.sh"; printf '%s' "$BC_EVENTS_JQ") bc_tsv_unescape"; echo x)"
  [ "${body%x}" = $'line one\nline\ttwo \\ end\r' ]
  echo 4 > "$QB_DIR/crecs.rc"
  run --separate-stderr "$STUB" comment-records acme/widgets 7
  [ "$status" -eq 4 ]
  [ -z "$output" ]
  [ "$(tail -n 1 "$QB_DIR/calls")" = "comment-records acme/widgets 7" ]
}

@test "fixture: the trust shim answers --kinds with the GitHub table and comment-records with nothing" {
  trust_fixture_quarantine_shim
  run --separate-stderr "$DEVAGENT_ISSUE_BACKEND_DIR/github.sh" events --kinds acme/widgets
  [ "$status" -eq 0 ]
  [ "$output" = "$("$REAL" events --kinds acme/widgets)" ]
  run --separate-stderr "$DEVAGENT_ISSUE_BACKEND_DIR/github.sh" comment-records acme/widgets 7
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  run --separate-stderr "$DEVAGENT_ISSUE_BACKEND_DIR/github.sh" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
