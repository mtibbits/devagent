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

# _base: the base history qf_project gives every issue (#716), written out
# here and not taken from the fixture: created by the outsider 3003, then the
# approval label (LA_ready) applied by approver 2002, dated after every
# fixture time.
_base() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
    2026-01-01T00:00:00Z '?' 3003 user created '' \
    2099-01-01T00:00:00Z 990001 2002 user labeled 'LA_ready ready'
}

@test "fixture: events answers per call" {
  qf_history none   # each call's own file and nothing else; the base has its own test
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
  qf_history none   # the raw output is call 2's own file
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

@test "fixture: the trust shim answers events with the base history, --kinds with the GitHub table and comment-records with nothing" {
  trust_fixture_quarantine_shim
  run --separate-stderr "$DEVAGENT_ISSUE_BACKEND_DIR/github.sh" events --kinds acme/widgets
  [ "$status" -eq 0 ]
  [ "$output" = "$("$REAL" events --kinds acme/widgets)" ]
  run --separate-stderr "$DEVAGENT_ISSUE_BACKEND_DIR/github.sh" comment-records acme/widgets 7
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  # events: the same two base lines the stub starts with (#716), and no
  # quarantine record. The shim's own copy: QB_DIR's is not read.
  qf_history none
  run --separate-stderr "$DEVAGENT_ISSUE_BACKEND_DIR/github.sh" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ "$output" = "$(_base)" ]
  [ -z "$stderr" ]
  # Without its base file the shim's events prints nothing, as before #716.
  rm "$DEVAGENT_ISSUE_BACKEND_DIR/events.base.tsv"
  run --separate-stderr "$DEVAGENT_ISSUE_BACKEND_DIR/github.sh" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
}

# ---- #716: the default approval and the approved base history ---------------

@test "fixture: events prints the base history before each call's records" {
  local base
  base="$(_base)"
  # qf_project wrote it: those two lines, each a well-formed record.
  _base | cmp - "$QB_DIR/events.base.tsv"
  [ "$(. "$PLUGIN_ROOT/scripts/lib/issue-events.sh"
       bc_rec_parse < "$QB_DIR/events.base.tsv" | jq -r '[.kind, .actor, .seq, .detail] | join("|")' | tr -d '\r')" \
    = "$(printf '%s\n' 'created|3003|?|' 'labeled|2002|990001|LA_ready ready')" ]
  qf_rec 2026-11-01T09:00:00Z 11 2002 user commented 501
  printf 'two\n' > "$QB_DIR/events.2.tsv"
  echo 5 > "$QB_DIR/events.3.rc"
  # call 1: the base, then events.tsv.
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ "$output" = "$base"$'\n'"$(cat "$QB_DIR/events.tsv")" ]
  # call 2: the base, then events.2.tsv.
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ "$output" = "$base"$'\n'two ]
  # call 3 fails: it prints nothing, the base included.
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 5 ]
  [ -z "$output" ]
  # With no record of its own, a call prints the base alone.
  rm "$QB_DIR/events.tsv"
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ "$output" = "$base" ]
  # --kinds is a table, not a history: the base is not in it.
  run --separate-stderr "$STUB" events --kinds acme/widgets
  [ "$status" -eq 0 ]
  [ "$output" = "$("$REAL" events --kinds acme/widgets)" ]
}

@test "fixture: qf_history none removes the base" {
  qf_rec 2026-11-01T09:00:00Z 11 2002 user commented 501
  qf_history none
  [ ! -e "$QB_DIR/events.base.tsv" ]
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ "$output" = "$(cat "$QB_DIR/events.tsv")" ]
  # Asked twice it is still gone, and no error.
  qf_history none
  # approved writes it again, over whatever is there.
  echo junk > "$QB_DIR/events.base.tsv"
  qf_history approved
  _base | cmp - "$QB_DIR/events.base.tsv"
  run --separate-stderr "$STUB" events acme/widgets 7
  [ "$status" -eq 0 ]
  [ "$output" = "$(_base)"$'\n'"$(cat "$QB_DIR/events.tsv")" ]
  # Any other word is an error, and the base stays as it was.
  run qf_history later
  [ "$status" -ne 0 ]
  _base | cmp - "$QB_DIR/events.base.tsv"
}

@test "fixture: QF_OPTIONAL lines load on a policy" {
  # The lines of a test whose history is unknown by design.
  qf_policy separate "${QF_OPTIONAL[@]}"
  run trust_py get "$HOME/.config/devagent/trust" provenance
  [ "$status" -eq 0 ]
  [ "$output" = '"optional"' ]
  run trust_py get "$HOME/.config/devagent/trust" trusted_reporters
  [ "$status" -eq 0 ]
  [ "$output" = '["github:3003"]' ]
}

@test "fixture: trust_fixture_policy adds the default approval once" {
  local d="$BATS_TEST_TMPDIR/pol"
  [ "$TRUST_FIXTURE_APPROVAL" = 'approval = { kind = "label", id = "LA_ready" }' ]
  # No lines given: the approval first, then TRUST_FIXTURE_MIN as it was.
  [ "${#TRUST_FIXTURE_MIN[@]}" -eq 2 ]
  trust_fixture_policy "$d/min"
  [ "$(cat "$d/min/policy.toml")" = "$(printf '%s\n' "$TRUST_FIXTURE_APPROVAL" "$TRUST_FIXTURE_SCREEN" "$TRUST_FIXTURE_CLAIM" "${TRUST_FIXTURE_MIN[@]}")" ]
  run trust_py get "$d/min" approval
  [ "$status" -eq 0 ]
  [ "$output" = '{"id":"LA_ready","kind":"label"}' ]
  # Lines given: still the first line, so a later line may open a table.
  trust_fixture_policy "$d/table" "${TRUST_FIXTURE_MIN[@]}" '[trackers.github]' 'host = "github.com"'
  [ "$(head -n 1 "$d/table/policy.toml")" = "$TRUST_FIXTURE_APPROVAL" ]
  [ "$(grep -c approval "$d/table/policy.toml")" -eq 1 ]
  run trust_py load "$d/table"
  [ "$status" -eq 0 ]
  # A line that only mentions the key assigns nothing: the default is added.
  trust_fixture_policy "$d/comment" "${TRUST_FIXTURE_MIN[@]}" '# approval = set below'
  [ "$(head -n 1 "$d/comment/policy.toml")" = "$TRUST_FIXTURE_APPROVAL" ]
  # A given line assigns approval: the policy's own stands alone.
  trust_fixture_policy "$d/own" "${TRUST_FIXTURE_MIN[@]}" '  approval = { kind = "label", id = "LA_own" }'
  [ "$(grep -c approval "$d/own/policy.toml")" -eq 1 ]
  run trust_py get "$d/own" approval
  [ "$status" -eq 0 ]
  [ "$output" = '{"id":"LA_own","kind":"label"}' ]
  # TRUST_FIXTURE_NO_APPROVAL=1: the given lines and nothing else.
  TRUST_FIXTURE_NO_APPROVAL=1 trust_fixture_policy "$d/none"
  [ "$(cat "$d/none/policy.toml")" = "$(printf '%s\n' "$TRUST_FIXTURE_SCREEN" "$TRUST_FIXTURE_CLAIM" "${TRUST_FIXTURE_MIN[@]}")" ]
  # qf_policy writes through the same helper.
  qf_policy separate
  run trust_py get "$HOME/.config/devagent/trust" approval
  [ "$status" -eq 0 ]
  [ "$output" = '{"id":"LA_ready","kind":"label"}' ]
}

@test "fixture: trust_fixture_policy adds screen_model = \"off\" before any table, once (#717)" {
  local d="$BATS_TEST_TMPDIR/pol" sample
  [ "$TRUST_FIXTURE_SCREEN" = 'screen_model = "off"' ]
  # Second line, after the approval, before any given line (which may open a table).
  trust_fixture_policy "$d/table" "${TRUST_FIXTURE_MIN[@]}" '[trackers.github]' 'host = "github.com"'
  [ "$(sed -n 2p "$d/table/policy.toml")" = "$TRUST_FIXTURE_SCREEN" ]
  [ "$(grep -c screen_model "$d/table/policy.toml")" -eq 1 ]
  run trust_py get "$d/table" screen_model
  [ "$status" -eq 0 ]
  [ "$output" = '"off"' ]
  # A given line assigns it, inside a multi-line argument: that one stands alone.
  sample=$'allowed_steering = []\n  screen_model = "sonnet"\nsize_cap = 100'
  trust_fixture_policy "$d/own" "${TRUST_FIXTURE_MIN[@]}" "$sample"
  [ "$(grep -c screen_model "$d/own/policy.toml")" -eq 1 ]
  run trust_py get "$d/own" screen_model
  [ "$output" = '"sonnet"' ]
  # A line that only mentions the key assigns nothing.
  trust_fixture_policy "$d/comment" "${TRUST_FIXTURE_MIN[@]}" '# screen_model = later'
  [ "$(sed -n 2p "$d/comment/policy.toml")" = "$TRUST_FIXTURE_SCREEN" ]
  # TRUST_FIXTURE_NO_SCREEN=1: no default line.
  TRUST_FIXTURE_NO_SCREEN=1 trust_fixture_policy "$d/none"
  run ! grep -q screen_model "$d/none/policy.toml"
}

@test "fixture: qf_project puts a claude tripwire first on PATH that logs under env -i (#717)" {
  [ "$(command -v claude)" = "$STUB_BIN/claude" ]
  [ ! -e "$QB_DIR/claude.calls" ]
  env -i PATH=/usr/bin:/bin "$STUB_BIN/claude" -p --model x
  [ "$(cat "$QB_DIR/claude.calls")" = "-p --model x" ]
  # qf_claude_stub is the same tripwire.
  qf_claude_stub
  env -i "$STUB_BIN/claude" again
  [ "$(sed -n 2p "$QB_DIR/claude.calls")" = again ]
}

@test "fixture: a multi-line argument holding approval is not given a second one" {
  local d="$BATS_TEST_TMPDIR/pol" sample
  # One argument of several lines, as a sample read from a doc is (trust-docs.bats):
  # the assignment is found on its own line, not only at the argument's start.
  sample=$'allowed_steering = []\napproval = { kind = "label", id = "LA_sample" }\nsize_cap = 100'
  trust_fixture_policy "$d" "${TRUST_FIXTURE_MIN[@]}" "$sample"
  [ "$(grep -c approval "$d/policy.toml")" -eq 1 ]
  run trust_py load "$d"
  [ "$status" -eq 0 ] || { echo "load: $output" >&2; return 1; }
  run trust_py get "$d" approval
  [ "$status" -eq 0 ]
  [ "$output" = '{"id":"LA_sample","kind":"label"}' ]
  # A line that only ends with the key's name is no assignment of it.
  sample=$'allowed_steering = []\n# see approval\nsize_cap = 100'
  trust_fixture_policy "$d" "${TRUST_FIXTURE_MIN[@]}" "$sample"
  [ "$(head -n 1 "$d/policy.toml")" = "$TRUST_FIXTURE_APPROVAL" ]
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
  qf_history none   # the staged events are compared with this test's own record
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
  qf_history none   # the guard's memo is told from this read by being empty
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
  qf_history none   # events.1.tsv is built from this test's own lines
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

@test "classify: a literal whoami author is never asked, so never trusted (#953 redmr)" {
  _sow single
  trust_grants() { printf '%s\n' "$3" >> "$BATS_TEST_TMPDIR/asked"; return 0; }
  qf_crec 501 whoami 2026-11-01T09:00:00Z "" 'not the session'
  qf_crec 502 2002 2026-11-01T09:01:00Z "" approver
  _classify
  [ "$(cat "$BATS_TEST_TMPDIR/asked")" = 2002 ]
  [ "$(_trusted)" = 502 ]
  [ "$(jq -c .total "$C" | tr -d '\r')" = 2 ]
}

@test "classify: under single_identity the worker's own plain comment is trusted, under hardening its unsigned one is not (#953 redmr)" {
  _sow single
  qf_crec 501 1001 2026-11-01T09:00:00Z "" worker
  qf_crec 502 2002 2026-11-01T09:01:00Z "" approver
  qf_crec 503 3003 2026-11-01T09:02:00Z "" outsider
  _classify
  [ "$(_trusted)" = "501 502" ]
  [ "$(jq -c '.granted | sort' "$C" | tr -d '\r')" = '["1001","2002"]' ]
  # hardened: signatures required, and nothing is signed: the worker's grant
  # goes (trust_grants), the approver's, who is no worker, stays.
  _sow hardened
  _classify
  [ "$(_trusted)" = 502 ]
  [ "$(jq -c .granted "$C" | tr -d '\r')" = '["2002"]' ]
}

@test "human pass: under single_identity the worker's own removal releases, under hardening it does not (#953 redmr)" {
  _sow single
  qf_ev "$Q" 21 1001 user labeled
  qf_ev "$R" 22 1001 user unlabeled
  QUARANTINE_HUMAN_PASS=0
  _pass
  [ "$SOW_READ" = ok ] && [ "$QUARANTINE_HUMAN_PASS" = 1 ]
  _sow hardened
  QUARANTINE_HUMAN_PASS=1
  _pass
  [ "$SOW_READ" = ok ] && [ "$QUARANTINE_HUMAN_PASS" = 0 ]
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

# ---- Task 9: the fold and the human PASS (scripts/lib/sow.sh) ----------------

# The quarantine (worker 1001 at Q) and its release (approver 2002 at R).
Q=2026-11-02T09:00:00Z
R=2026-11-02T10:00:00Z

_released() {
  qf_ev "$Q" 21 1001 user labeled
  qf_ev "$R" 22 2002 user unlabeled
}

# _pass: the post-fetch read, the trusted set, then the human PASS.
_pass() {
  sow_read_records github acme/widgets 7
  sow_classify trusted_approvers
  sow_human_pass
}

@test "unedited since: rc 0 holds, rc 1 names the row, rc 3 when it cannot run" {
  _sow
  qf_rec 2026-11-02T09:30:00Z 31 2002 user edited-body
  qf_crec 501 2002 2026-11-02T10:30:00Z "" hello
  _classify
  # The anchor is the one input: QS_* and QF_* are not read.
  QS_RTIME=2026-11-01T00:00:00Z QF_RTIME=2026-11-01T00:00:00Z
  SOW_FOLD_ROW=stale
  run sow_unedited_since 2026-11-02T11:00:00Z
  [ "$status" -eq 0 ] && [ -z "$output" ]
  sow_unedited_since 2026-11-02T11:00:00Z
  [ -z "$SOW_FOLD_ROW" ]
  sow_unedited_since 2026-11-02T10:30:00Z || rc=$?
  [ "${rc:-0}" -eq 1 ] && [ "$SOW_FOLD_ROW" = comment-new ]
  rc=0
  sow_unedited_since 2026-11-02T09:30:00Z || rc=$?
  [ "$rc" -eq 1 ] && [ "$SOW_FOLD_ROW" = body ]
  # An anchor that is not a time, no anchor, a failed read, out of scope: 3.
  rc=0; sow_unedited_since '?' || rc=$?
  [ "$rc" -eq 3 ] && [ -z "$SOW_FOLD_ROW" ]
  run sow_unedited_since
  [ "$status" -eq 3 ]
  SOW_READ="failed events 1" run sow_unedited_since 2026-11-02T11:00:00Z
  [ "$status" -eq 3 ]
  TRUST_IN_SCOPE=0 run sow_unedited_since 2026-11-02T11:00:00Z
  [ "$status" -eq 3 ]
}

@test "fold: comment rows use --comment-anchor when given" {
  _sow
  qf_rec 2026-11-02T09:30:00Z 31 2002 user edited-title
  qf_crec 501 2002 2026-11-02T09:30:00Z "" hello
  _classify
  sow_unedited_since 2026-11-02T10:00:00Z
  rc=0; sow_unedited_since 2026-11-02T10:00:00Z 2026-11-02T09:00:00Z || rc=$?
  [ "$rc" -eq 1 ] && [ "$SOW_FOLD_ROW" = comment-new ]
  # The title row keeps the anchor.
  rc=0; sow_unedited_since 2026-11-02T09:00:00Z 2026-11-02T11:00:00Z || rc=$?
  [ "$rc" -eq 1 ] && [ "$SOW_FOLD_ROW" = title ]
  rc=0; sow_unedited_since 2026-11-02T10:00:00Z soon || rc=$?
  [ "$rc" -eq 3 ]
}

@test "human pass: released with a time and a holding fold sets 1" {
  _sow
  _released
  # Before the release: a body edit (the anchor is the release, not Q), an
  # approver's comment; after it, an outsider's comment and its deletion.
  qf_rec 2026-11-02T09:30:00Z 23 1001 user edited-body
  qf_crec 501 2002 2026-11-02T09:40:00Z "" before
  qf_crec 502 3003 2026-11-02T10:30:00Z "" outsider
  qf_rec 2026-11-02T10:40:00Z 24 3003 user deleted-comment '? 3003'
  QUARANTINE_HUMAN_PASS=0 QF_STATE=caller QF_RTIME=caller
  _pass
  [ "$SOW_READ" = ok ]
  [ "$QUARANTINE_HUMAN_PASS" = 1 ]
  # Its quarantine_state parse is its own: the caller's QF_* are untouched.
  [ "$QF_STATE" = caller ] && [ "$QF_RTIME" = caller ]
  # The read went to the backend once more after the guard (no memo used).
  [ "$(grep -c '^events acme/widgets 7$' "$QB_DIR/calls")" -eq 1 ]
}

@test "human pass: held, none, released with ?, a failed read and a void fold each set 0, with their reason" {
  _sow
  # none: no quarantine on record. No release stands, so no reason either.
  QUARANTINE_HUMAN_PASS=1 SOW_PASS_WHY=stale
  _pass
  [ "$SOW_READ" = ok ] && [ "$QUARANTINE_HUMAN_PASS" = 0 ] && [ -z "$SOW_PASS_WHY" ]
  # held: quarantined, never released (an outsider's removal is no release).
  qf_ev "$Q" 21 1001 user labeled
  qf_ev "$R" 22 3003 user unlabeled
  QUARANTINE_HUMAN_PASS=1
  _pass
  [ "$SOW_READ" = ok ] && [ "$QUARANTINE_HUMAN_PASS" = 0 ] && [ -z "$SOW_PASS_WHY" ]
  # released with ?: #977's state (a release with no anchor) is no PASS.
  : > "$QB_DIR/events.tsv"
  _released
  (
    quarantine_state() { cat > /dev/null; echo "released 0 $Q 21 ?"; }
    QUARANTINE_HUMAN_PASS=1
    _pass
    [ "$SOW_READ" = ok ] && [ "$QUARANTINE_HUMAN_PASS" = 0 ] && [ "$SOW_PASS_WHY" = undated ]
  )
  # The same records release with a time: the control.
  _pass
  [ "$QUARANTINE_HUMAN_PASS" = 1 ] && [ -z "$SOW_PASS_WHY" ]
  # a failed read: events, then comment-records, then a malformed record.
  echo 0 > "$QB_DIR/events.n"
  echo 1 > "$QB_DIR/events.1.rc"
  _pass
  [ "$SOW_READ" = "failed events 1" ] && [ "$QUARANTINE_HUMAN_PASS" = 0 ]
  # With no events of its own, only the guard's release gives a reason.
  [ -z "$SOW_PASS_WHY" ]
  echo 0 > "$QB_DIR/events.n"
  QS_STATE=released _pass
  [ "$SOW_READ" = "failed events 1" ] && [ "$SOW_PASS_WHY" = read ]
  echo 1 > "$QB_DIR/crecs.rc"
  _pass
  [ "$SOW_READ" = "failed comment-records 1" ] && [ "$QUARANTINE_HUMAN_PASS" = 0 ]
  # The events read held the release: its own reason, the guard unread.
  [ "$SOW_PASS_WHY" = read ]
  rm "$QB_DIR/crecs.rc"
  printf '2026-11-02T10:01:00Z\t25\t2002\tuser\tcommented\n' >> "$QB_DIR/events.tsv"
  _pass
  [ "$SOW_READ" = "failed events malformed" ] && [ "$QUARANTINE_HUMAN_PASS" = 0 ]
  [ -z "$SOW_PASS_WHY" ]
  QS_STATE=released _pass
  [ "$SOW_READ" = "failed events malformed" ] && [ "$SOW_PASS_WHY" = read ]
  # a void fold: a body edit in the release's own second.
  : > "$QB_DIR/events.tsv"
  _released
  qf_rec "$R" 23 1001 user edited-body
  _pass
  [ "$SOW_READ" = ok ] && [ "$QUARANTINE_HUMAN_PASS" = 0 ]
  [ "$SOW_PASS_WHY" = "void body" ] && [ "$SOW_FOLD_ROW" = body ]
  # a fold that cannot run, under a release that stands: unchecked.
  (
    sow_unedited_since() { return 3; }
    _pass
    [ "$QUARANTINE_HUMAN_PASS" = 0 ] && [ "$SOW_PASS_WHY" = unchecked ]
  )
  # out of scope: 0, and no call.
  : > "$QB_DIR/calls"
  QUARANTINE_HUMAN_PASS=1 TRUST_IN_SCOPE=0 SOW_PASS_WHY=stale
  rc=0; sow_human_pass || rc=$?
  [ "$rc" -eq 3 ] && [ "$QUARANTINE_HUMAN_PASS" = 0 ] && [ -z "$SOW_PASS_WHY" ]
  [ ! -s "$QB_DIR/calls" ]
}

@test "human pass: the release time and actor are published" {
  _sow
  # _rel <time> <actor>: what the last sow_human_pass published. One test per
  # line: a failing link of an && chain would not fail the test.
  _rel() {
    [ "$SOW_RELEASE_TIME" = "$1" ] || { echo "release time '$SOW_RELEASE_TIME', want '$1'" >&2; return 1; }
    [ "$SOW_RELEASE_ACTOR" = "$2" ] || { echo "release actor '$SOW_RELEASE_ACTOR', want '$2'" >&2; return 1; }
  }
  # none: no quarantine on record. A stale pair never survives a call.
  SOW_RELEASE_TIME=stale SOW_RELEASE_ACTOR=stale
  _pass
  [ "$SOW_READ" = ok ]
  _rel "" ""
  # held: quarantined, and an outsider's removal is no release.
  qf_ev "$Q" 21 1001 user labeled
  qf_ev "$R" 22 3003 user unlabeled
  SOW_RELEASE_TIME=stale SOW_RELEASE_ACTOR=stale
  _pass
  [ "$SOW_READ" = ok ]
  _rel "" ""
  # released with a time, and the fold holds: the removal's time and actor.
  # The base history's approval (by 2002, dated 2099) is in the same read and
  # is not the release: the time is R.
  : > "$QB_DIR/events.tsv"
  _released
  QF_RTIME=caller QF_RACTOR=caller
  _pass
  [ "$SOW_READ" = ok ]
  [ "$QUARANTINE_HUMAN_PASS" = 1 ]
  _rel "$R" 2002
  # Its quarantine_state parse is its own: the caller's QF_* are untouched.
  [ "$QF_RTIME" = caller ]
  [ "$QF_RACTOR" = caller ]
  # Whether or not the fold holds: a body edit in the release's own second.
  qf_rec "$R" 23 1001 user edited-body
  _pass
  [ "$QUARANTINE_HUMAN_PASS" = 0 ]
  [ "$SOW_PASS_WHY" = "void body" ]
  _rel "$R" 2002
  # And when a later read failed: the events are still this read's own.
  echo 1 > "$QB_DIR/crecs.rc"
  _pass
  [ "$SOW_READ" = "failed comment-records 1" ]
  [ "$QUARANTINE_HUMAN_PASS" = 0 ]
  _rel "$R" 2002
  rm "$QB_DIR/crecs.rc"
  # An undated release (#977's state) publishes nothing, actor or no actor.
  (
    quarantine_state() { cat > /dev/null; echo "released 0 $Q 21 ? 2002"; }
    _pass
    [ "$SOW_PASS_WHY" = undated ]
    _rel "" ""
  )
  # Nor does a time with no actor (a five-field line): a pair, or neither.
  (
    quarantine_state() { cat > /dev/null; echo "released 0 $Q 21 $R"; }
    _pass
    _rel "" ""
  )
  # A failed `events`: nothing, and never the guard's own read of a release.
  echo 0 > "$QB_DIR/events.n"
  echo 1 > "$QB_DIR/events.1.rc"
  SOW_RELEASE_TIME=stale SOW_RELEASE_ACTOR=stale
  QS_STATE=released QS_RTIME="$R" QS_RACTOR=2002 _pass
  [ "$SOW_READ" = "failed events 1" ]
  [ "$SOW_PASS_WHY" = read ]
  _rel "" ""
  # Records that do not parse are a failed `events` too.
  rm "$QB_DIR/events.1.rc"
  printf '2026-11-02T10:01:00Z\t25\t2002\tuser\tcommented\n' >> "$QB_DIR/events.tsv"
  SOW_RELEASE_TIME=stale SOW_RELEASE_ACTOR=stale
  _pass
  [ "$SOW_READ" = "failed events malformed" ]
  _rel "" ""
  # The actor is the remover, whoever approved: under single_identity the
  # worker's own removal releases (D20's residual), and 1001 is published,
  # not the base history's approver.
  _sow single
  : > "$QB_DIR/events.tsv"
  qf_ev "$Q" 21 1001 user labeled
  qf_ev "$R" 22 1001 user unlabeled
  _pass
  [ "$SOW_READ" = ok ]
  [ "$QUARANTINE_HUMAN_PASS" = 1 ]
  _rel "$R" 1001
  # Out of scope: emptied, and no call.
  : > "$QB_DIR/calls"
  SOW_RELEASE_TIME=stale SOW_RELEASE_ACTOR=stale
  rc=0; TRUST_IN_SCOPE=0 sow_human_pass || rc=$?
  [ "$rc" -eq 3 ]
  _rel "" ""
  [ ! -s "$QB_DIR/calls" ]
}

@test "human pass: events with no created record are not judged (#1048)" {
  _sow
  _released
  # Control: with the created record the same release is a PASS.
  _pass
  [ "$SOW_READ" = ok ] && [ "$QUARANTINE_HUMAN_PASS" = 1 ]
  qf_history none
  SOW_RELEASE_TIME=stale SOW_RELEASE_ACTOR=stale
  QS_STATE=released _pass
  [ "$SOW_READ" = ok ]
  [ "$QUARANTINE_HUMAN_PASS" = 0 ] || { echo "PASS without a created record" >&2; return 1; }
  [ "$SOW_PASS_WHY" = unchecked ]
  [ -z "$SOW_RELEASE_TIME" ] && [ -z "$SOW_RELEASE_ACTOR" ]
}

@test "human pass: its events are its own read" {
  qf_history none   # the second half asserts an empty guard memo
  _sow
  qf_rec 2026-01-01T00:00:00Z '?' 3003 user created
  source "$PLUGIN_ROOT/scripts/lib/state.sh"
  source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
  # The guard's read (call 1) shows a release; this pull's own read (call 2)
  # shows the quarantine alone: no PASS.
  qf_ev "$Q" 21 1001 user labeled
  cp "$QB_DIR/events.tsv" "$QB_DIR/events.2.tsv"
  qf_ev "$R" 22 2002 user unlabeled
  QK_BACKEND=github
  _quarantine_events github acme/widgets 7
  _quarantine_read_state "$QF_LABEL"
  [ "$QS_STATE" = released ] && [ "$QS_RTIME" = "$R" ]
  _pass
  [ "$SOW_READ" = ok ] && [ "$QUARANTINE_HUMAN_PASS" = 0 ]
  # The other way: the guard's memo holds no release, this read does.
  echo 0 > "$QB_DIR/events.n"
  rm "$QB_DIR/events.2.tsv"
  : > "$QB_DIR/events.1.tsv"
  QE_FOR=""
  _quarantine_events github acme/widgets 7
  [ -z "$QE_OUT" ]
  _pass
  [ "$SOW_READ" = ok ] && [ "$QUARANTINE_HUMAN_PASS" = 1 ]
  # The guard's memo is left as it was.
  [ "$QE_FOR" = "github acme/widgets 7" ] && [ -z "$QE_OUT" ]
}
