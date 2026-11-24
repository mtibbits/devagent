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

# ---- Task 5: the reads and the trusted set (scripts/lib/sow.sh) -------------

# _sow [<shape>]: the policy of <shape> (default separate: worker 1001,
# approver 2002) loaded and in scope, sow.sh sourced after trust.sh only (its
# own guards load issue-events.sh), and an empty staging dir.
_sow() {
  qf_policy "${1:-separate}"
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/trust.sh"
  source "$PLUGIN_ROOT/scripts/lib/sow.sh"
  trust_locate_host
  trust_load
  TRUST_WHOAMI=github:1001 TRUST_IN_SCOPE=1
  STAGE_DIR="$BATS_TEST_TMPDIR/stage"
  mkdir -p "$STAGE_DIR"
}

# _classify: the records read, then the trusted set of trusted_approvers.
_classify() {
  sow_read_records github acme/widgets 7
  sow_classify trusted_approvers
  C="$STAGE_DIR/comments.json"
}

# _trusted: the trusted ids, space-separated, in record order.
_trusted() { jq -r '[.trusted[].id] | join(" ")' "$C" | tr -d '\r'; }

_calls() { cat "$QB_DIR/calls"; }

@test "reads: order is events, events --kinds, comment-records, and the first failure stops them" {
  _sow
  qf_rec 2026-11-01T09:00:00Z 11 2002 user commented 501
  qf_crec 501 2002 2026-11-01T09:00:00Z "" hello
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = ok ]
  [ "$(_calls)" = "$(printf '%s\n' 'events acme/widgets 7' 'events --kinds acme/widgets' 'comment-records acme/widgets 7')" ]
  # The staged files: the raw events kept for quarantine_state, the parses,
  # the table; the raw comment lines are not left behind.
  [ "$(cat "$STAGE_DIR/events.tsv")" = "$(cat "$QB_DIR/events.tsv")" ]
  [ "$(jq -r '.kind + " " + .id' "$STAGE_DIR/events.jsonl" | tr -d '\r')" = "commented 501" ]
  [ "$(cat "$STAGE_DIR/kinds.tsv")" = "$("$PLUGIN_ROOT/scripts/issue/github.sh" events --kinds acme/widgets)" ]
  [ "$(jq -r '.id + " " + .body' "$STAGE_DIR/crecs.jsonl" | tr -d '\r')" = "501 hello" ]
  [ "$(cd "$STAGE_DIR" && printf '%s ' *)" = "crecs.jsonl events.jsonl events.tsv kinds.tsv " ]
  : > "$QB_DIR/calls"
  echo 4 > "$QB_DIR/events.2.rc"
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed events 4" ]
  [ "$(_calls)" = "events acme/widgets 7" ]
  : > "$QB_DIR/calls"
  echo 78 > "$QB_DIR/kinds.rc"
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed events-kinds 78" ]
  [ "$(_calls)" = "$(printf '%s\n' 'events acme/widgets 7' 'events --kinds acme/widgets')" ]
  : > "$QB_DIR/calls"
  rm "$QB_DIR/kinds.rc"
  echo 1 > "$QB_DIR/crecs.rc"
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed comment-records 1" ]
  [ "$(_calls | wc -l)" -eq 3 ]
  # a failed re-read leaves no file of the earlier, good read
  [ ! -e "$STAGE_DIR/crecs.jsonl" ]
}

@test "reads: events is its own read, never the guard's memo" {
  _sow
  source "$PLUGIN_ROOT/scripts/lib/state.sh"
  source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
  # The guard's read (call 1) is memoised with no records; this read is call 2.
  : > "$QB_DIR/events.1.tsv"
  qf_rec 2026-11-01T09:00:00Z 11 2002 user commented 501
  _quarantine_events github acme/widgets 7
  [ "$QE_FOR" = "github acme/widgets 7" ] && [ -z "$QE_OUT" ]
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = ok ]
  [ "$(grep -c '^events acme/widgets 7$' "$QB_DIR/calls")" -eq 2 ]
  [ "$(wc -l < "$STAGE_DIR/events.jsonl")" -eq 1 ]
}

@test "reads: a malformed --kinds line is a failed read" {
  _sow
  qf_kinds created full edited-comment fully commented full
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed events-kinds malformed" ]
  [ "$(_calls | tail -n 1)" = "events --kinds acme/widgets" ]
  qf_kinds commented full created full
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed events-kinds malformed" ]
  qf_kinds created full created full
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed events-kinds malformed" ]
  run ! grep -q comment-records "$QB_DIR/calls"
}

@test "reads: an empty --kinds is a failed read" {
  _sow
  : > "$QB_DIR/kinds.tsv"
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed events-kinds malformed" ]
  run ! grep -q comment-records "$QB_DIR/calls"
}

@test "reads: a --kinds table without a final LF is read whole" {
  _sow
  printf 'created\tfull\ngarbage' > "$QB_DIR/kinds.tsv"
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed events-kinds malformed" ]
  qf_rec 2026-11-01T10:00:00Z '?' 2002 user edited-comment 501
  qf_crec 501 2002 2026-11-01T09:00:00Z 2026-11-01T10:00:00Z edited
  printf 'created\tfull\nedited-comment\tfull' > "$QB_DIR/kinds.tsv"
  _classify
  [ "$SOW_READ" = ok ]
  [ "$(_trusted)" = 501 ]
}

@test "reads: a malformed events line is a failed read" {
  _sow
  qf_rec 2026-11-01T09:00:00Z 11 2002 user commented 501
  printf '2026-11-01T09:01:00Z\t12\t2002\tuser\tcommented\n' >> "$QB_DIR/events.tsv"
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed events malformed" ]
  [ "$(_calls)" = "events acme/widgets 7" ]
  # an unknown escape fails the parse itself
  qf_rec 2026-11-01T09:00:00Z 11 2002 user commented 501
  qf_rec 2026-11-01T09:02:00Z 13 2002 user labeled 'LA_x bad\q'
  echo 0 > "$QB_DIR/events.n"
  printf '%s\n' "$(tail -n 2 "$QB_DIR/events.tsv")" > "$QB_DIR/events.1.tsv"
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed events malformed" ]
  # a blank line is a dropped line too
  printf '%s\n\n' "$(sed -n 3p "$QB_DIR/events.tsv")" > "$QB_DIR/events.1.tsv"
  echo 0 > "$QB_DIR/events.n"
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed events malformed" ]
}

@test "reads: a malformed comment-records line is a failed read" {
  _sow
  qf_crec 501 2002 2026-11-01T09:00:00Z "" hello
  printf '502\t2002\tuser\t2026-11-01T09:00:00Z\tfive fields\n' >> "$QB_DIR/crecs.tsv"
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = "failed comment-records malformed" ]
  [ "$(_calls | wc -l)" -eq 3 ]
}

@test "reads: sow_read_fields writes the verb's stdout and returns its exit" {
  _sow
  local be="$BATS_TEST_TMPDIR/fields.sh"
  cat > "$be" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$QB_DIR/calls"
printf '{"title":"t"}\n'
echo noise >&2
exit "${FIELDS_RC:-0}"
SH
  chmod +x "$be"
  run --separate-stderr sow_read_fields "$be" acme/widgets 7
  [ "$status" -eq 0 ]
  [ -z "$output" ] && [ -z "$stderr" ]
  [ "$(cat "$STAGE_DIR/fields.json")" = '{"title":"t"}' ]
  [ "$(_calls)" = "issue-fields acme/widgets 7" ]
  FIELDS_RC=78 run --separate-stderr sow_read_fields "$be" acme/widgets 7
  [ "$status" -eq 78 ]
  [ -z "$stderr" ]
}

@test "reads: every sow.sh reader returns 3 out of scope and makes no call" {
  _sow
  qf_crec 501 2002 2026-11-01T09:00:00Z "" hello
  local v
  for v in 0 unset; do
    if [ "$v" = unset ]; then unset TRUST_IN_SCOPE; else TRUST_IN_SCOPE=0; fi
    run sow_read_fields "$DEVAGENT_ISSUE_BACKEND_DIR/github.sh" acme/widgets 7
    [ "$status" -eq 3 ]
    run sow_read_records github acme/widgets 7
    [ "$status" -eq 3 ]
    run sow_classify trusted_approvers
    [ "$status" -eq 3 ]
  done
  [ ! -s "$QB_DIR/calls" ]
  [ -z "$(ls -A "$STAGE_DIR")" ]
}

@test "classify: a granted author's never-edited plain comment is trusted" {
  _sow
  qf_crec 501 2002 2026-11-01T09:00:00Z "" $'hello\r\n'
  qf_crec 502 3003 2026-11-01T09:01:00Z "" outsider
  _classify
  [ "$SOW_READ" = ok ]
  [ "$(jq -S -c . "$C" | tr -d '\r')" = "$(jq -S -c . <<'JSON'
{"total": 2, "granted": ["2002"],
 "trusted": [{"id": "501", "author": "2002", "created": "2026-11-01T09:00:00Z", "body": "hello\r\n"}],
 "meta": [{"id": "501", "granted": true, "created": "2026-11-01T09:00:00Z", "last_edited": "", "kind": "plain", "trusted": true},
          {"id": "502", "granted": false, "created": "2026-11-01T09:01:00Z", "last_edited": "", "kind": "plain", "trusted": false}]}
JSON
)" ]
  [ "$(cat "$STAGE_DIR/granted")" = 2002 ]
}

@test "classify: trusted comments keep record order" {
  _sow
  qf_crec 900 2002 2026-11-01T09:00:00Z "" first
  qf_crec 1000 3003 2026-11-01T09:01:00Z "" outsider
  qf_crec 80 2002 2026-11-01T09:02:00Z "" third
  _classify
  [ "$(_trusted)" = "900 80" ]
  [ "$(jq -r '[.meta[].id] | join(" ")' "$C" | tr -d '\r')" = "900 1000 80" ]
}

@test "classify: a widening or signature comment is untrusted" {
  _sow
  qf_crec 501 2002 2026-11-01T09:00:00Z "" $'\ndevagent-scope: widen it'
  qf_crec 502 2002 2026-11-01T09:01:00Z "" $'```\ndevagent-sig v1 abc\n```'
  qf_crec 503 2002 2026-11-01T09:02:00Z "" 'plain words'
  _classify
  [ "$(_trusted)" = 503 ]
  [ "$(jq -r '[.meta[].kind] | join(" ")' "$C" | tr -d '\r')" = "widening signature plain" ]
  [ "$(jq -r '[.meta[].granted] | join(" ")' "$C" | tr -d '\r')" = "true true true" ]
}

@test "classify: an ungranted author's comment is untrusted" {
  _sow
  qf_crec 501 3003 2026-11-01T09:00:00Z "" outsider
  qf_crec 502 1001 2026-11-01T09:01:00Z "" worker
  qf_crec 503 '?' 2026-11-01T09:02:00Z "" unknown
  qf_crec 504 2002 2026-11-01T09:03:00Z "" approver
  _classify
  [ "$(_trusted)" = 504 ]
  [ "$(jq -c .granted "$C" | tr -d '\r')" = '["2002"]' ]
}

@test "classify: an edited comment is untrusted unless edited-comment coverage is full" {
  _sow
  qf_rec 2026-11-01T10:00:00Z '?' 2002 user edited-comment 501
  qf_crec 501 2002 2026-11-01T09:00:00Z 2026-11-01T10:00:00Z edited
  qf_kinds created full edited-comment last-edit-only commented full
  _classify
  [ "$SOW_READ" = ok ]
  [ "$(_trusted)" = "" ]
  [ "$(jq -r '.meta[0].last_edited' "$C" | tr -d '\r')" = 2026-11-01T10:00:00Z ]
  qf_kinds created full edited-comment full commented full
  _classify
  [ "$(_trusted)" = 501 ]
}

@test "classify: an edited comment with no edit record is untrusted" {
  _sow
  qf_rec 2026-11-01T10:00:00Z '?' 2002 user edited-comment 999
  qf_crec 501 2002 2026-11-01T09:00:00Z 2026-11-01T10:00:00Z edited
  _classify
  [ "$SOW_READ" = ok ]
  [ "$(_trusted)" = "" ]
}

@test "classify: an edit record by an ungranted editor makes the comment untrusted" {
  _sow
  qf_rec 2026-11-01T09:30:00Z '?' 3003 user edited-comment 501
  qf_rec 2026-11-01T10:00:00Z '?' 2002 user edited-comment 501
  qf_rec 2026-11-01T10:00:00Z '?' '?' '?' edited-comment 502
  qf_rec 2026-11-01T10:00:00Z '?' 2002 user edited-comment 503
  qf_crec 501 2002 2026-11-01T09:00:00Z 2026-11-01T10:00:00Z 'outsider edit'
  qf_crec 502 2002 2026-11-01T09:00:00Z 2026-11-01T10:00:00Z 'unknown editor'
  qf_crec 503 2002 2026-11-01T09:00:00Z 2026-11-01T10:00:00Z 'approver edit'
  _classify
  [ "$(_trusted)" = 503 ]
}

@test "classify: an edit newer than the newest edit record is untrusted" {
  _sow
  qf_rec 2026-11-01T10:00:00Z '?' 2002 user edited-comment 501
  qf_crec 501 2002 2026-11-01T09:00:00Z 2026-11-01T10:05:00Z 'edited again, unrecorded'
  _classify
  [ "$SOW_READ" = ok ]
  [ "$(_trusted)" = "" ]
}

@test "classify: last-edited earlier than the newest granted edit record is trusted" {
  _sow
  qf_rec 2026-11-01T10:00:00Z '?' 2002 user edited-comment 501
  qf_rec 2026-11-01T10:10:00Z '?' 2002 user edited-comment 501
  qf_rec 2026-11-01T10:10:00Z '?' 2002 user edited-comment 502
  qf_crec 501 2002 2026-11-01T09:00:00Z 2026-11-01T10:05:00Z earlier
  qf_crec 502 2002 2026-11-01T09:00:00Z 2026-11-01T10:10:00Z equal
  _classify
  [ "$(_trusted)" = "501 502" ]
}

@test "classify: trust_grants is asked once per distinct author, editor and deleted author" {
  _sow
  trust_grants() { printf '%s %s %s %s\n' "$@" >> "$BATS_TEST_TMPDIR/asked"; [ "$3" = 2002 ]; }
  qf_rec 2026-11-01T10:00:00Z '?' 2002 user edited-comment 501
  qf_rec 2026-11-01T10:01:00Z '?' 4004 user edited-comment 501
  qf_rec 2026-11-01T10:02:00Z '?' 4004 user edited-comment 502
  qf_rec 2026-11-01T10:03:00Z '?' 6006 user deleted-comment '? 5005'
  qf_rec 2026-11-01T10:04:00Z '?' 6006 user deleted-comment '? ?'
  qf_rec 2026-11-01T10:05:00Z '?' 2002 user deleted-comment '? 2002'
  qf_crec 501 2002 2026-11-01T09:00:00Z 2026-11-01T10:01:00Z one
  qf_crec 502 3003 2026-11-01T09:01:00Z 2026-11-01T10:02:00Z two
  qf_crec 503 2002 2026-11-01T09:02:00Z "" three
  _classify
  [ "$(cut -d' ' -f3 "$BATS_TEST_TMPDIR/asked" | sort | tr '\n' ' ')" = "2002 3003 4004 5005 " ]
  [ "$(cut -d' ' -f1-2 "$BATS_TEST_TMPDIR/asked" | sort -u)" = "trusted_approvers github" ]
  [ "$(jq -c .granted "$C" | tr -d '\r')" = '["2002"]' ]
  [ "$(_trusted)" = 503 ]
}

@test "classify: a failed read writes the empty form" {
  _sow
  qf_crec 501 2002 2026-11-01T09:00:00Z "" hello
  echo 1 > "$QB_DIR/crecs.rc"
  _classify
  [ "$SOW_READ" = "failed comment-records 1" ]
  [ "$(cat "$C")" = '{"total":null,"granted":[],"trusted":[],"meta":[]}' ]
}

@test "classify: malformed records are a failed read" {
  _sow
  qf_crec 501 2002 2026-11-01T09:00:00Z "" one
  qf_crec 501 2002 2026-11-01T09:01:00Z "" 'the same id'
  _classify
  [ "$SOW_READ" = "failed comment-records malformed" ]
  [ "$(cat "$C")" = '{"total":null,"granted":[],"trusted":[],"meta":[]}' ]
  : > "$QB_DIR/crecs.tsv"
  qf_crec 501 2002 yesterday "" one
  _classify
  [ "$SOW_READ" = "failed comment-records malformed" ]
  [ "$(cat "$C")" = '{"total":null,"granted":[],"trusted":[],"meta":[]}' ]
}
