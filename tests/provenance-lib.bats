#!/usr/bin/env bats
# tests/provenance-lib.bats — #716: scripts/lib/provenance.sh, the caller of
# the provenance fold. The fold's own rows are tests/test_provenance.py's;
# these tests cover the caller's part: what it hands the fold (params.json,
# the two grant files), whom the trust predicate passes, the one line it
# accepts, and the three setter-globals it leaves.
# Lib level, as tests/sow-lib.bats: a fixture policy loaded and in scope, the
# quarantine backend stub behind DEVAGENT_ISSUE_BACKEND_DIR, then pull's own
# order: sow_read_records, sow_classify, sow_human_pass, provenance_decide.
# The `replay:` test alone puts the real GitHub backend behind that seam, over
# two recorded histories.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
# shellcheck disable=SC2030,SC2031  # each @test is its own subshell: a global it sets is its own

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

C=2026-11-02T10:00:00Z      # a test's own history: the issue is created
A=2026-11-02T10:10:00Z      # … and approved
T20=2026-11-02T10:20:00Z
T30=2026-11-02T10:30:00Z
BASE=2099-01-01T00:00:00Z   # the fixture's base approval (trust_fixture_history)
LATER=2099-01-02T00:00:00Z  # after it

# The record of an issue nobody approved: with no effective approval, nothing
# anchors the three rules that start at one.
NO_APPROVAL='QUARANTINE fail approval=fail unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=- mode=required'

setup() {
  qf_project
  REAL_PYTHON3="$(command -v python3)"
  REAL_JQ="$(command -v jq)"
  PY="$PLUGIN_ROOT/scripts/lib/provenance.py"
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/trust.sh"
  source "$PLUGIN_ROOT/scripts/lib/sow.sh"
  source "$PLUGIN_ROOT/scripts/lib/provenance.sh"
  STAGE_DIR="$BATS_TEST_TMPDIR/stage"
  mkdir -p "$STAGE_DIR"
}

teardown() { teardown_tmp_devagent_home; }

# _load <whoami>: the policy on disk, loaded and in scope for that account.
_load() {
  trust_locate_host
  trust_load
  TRUST_WHOAMI="$1" TRUST_IN_SCOPE=1
}

# _policy <shape> [<toml-line>…]: qf_policy's policy (worker 1001, approver
# 2002), loaded and in scope for the worker.
_policy() {
  qf_policy "$@"
  _load github:1001
}

# _own_policy <toml-line>…: a policy over acme/widgets of these lines, for a
# test that names its own workers and approvers.
_own_policy() {
  trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/acme/widgets"]' \
    "quarantine = \"$QF_LABEL\"" "$@"
  _load github:1001
}

# _fresh: the stub with no record, table or failure of a test's own (the base
# history is qf_history's).
_fresh() {
  rm -f "$QB_DIR/events.tsv" "$QB_DIR/events.rc" "$QB_DIR/events.n" "$QB_DIR/kinds.tsv" "$QB_DIR/kinds.rc" \
    "$QB_DIR/crecs.tsv" "$QB_DIR/crecs.rc"
}

# _own <actor> [<atype> [<detail>]]: a history of the test's own and no base:
# created by 3003 at C, then the approval label applied by <actor> at A.
_own() {
  qf_history none
  _fresh
  qf_rec "$C" '?' 3003 user created
  qf_rec "$A" 7 "$1" "${2:-user}" labeled "${3:-LA_ready ready}"
}

# _reads [<backend> <repo> <num>]: pull's steps before the decider, over the
# stub: the post-fetch read, the trusted set, the human PASS.
_reads() {
  sow_read_records "${1:-github}" "${2:-acme/widgets}" "${3:-7}"
  sow_classify trusted_approvers
  sow_human_pass
}

# _run: the decider, called bare as pull calls it; its return in RC. The
# grants log (_spy_grants) then holds the decider's own questions only.
_run() {
  : > "$QB_DIR/grants"
  RC=0
  provenance_decide || RC=$?
}

# _decide [<backend> <repo> <num>]: _reads, then _run.
_decide() {
  _reads "$@"
  _run
}

# _clean <by> [<at> [<via>]]: the record of a pass with every rule on its
# default: approved by <by> at <at> (default A), reporter off, mode required.
_clean() {
  printf 'PASS pass approval=pass unedited=pass independence=pass reporter=off steering=pass via=%s at=%s by=%s cause=- mode=required\n' \
    "${3:-label}" "${2:-$A}" "$1"
}

_left() {
  printf '%s: rc=%s verdict=[%s] detail=[%s]\n  record=[%s]\n' "$1" "$RC" "$QUARANTINE_PROVENANCE" \
    "$QUARANTINE_PROVENANCE_DETAIL" "$PROV_RECORD" >&2
}

# _is <leg> <verdict> <record> <detail>: the last _run decided (returned 0) and
# left exactly these three globals.
_is() {
  if [ "$RC" = 0 ] && [ "$QUARANTINE_PROVENANCE" = "$2" ] && [ "$PROV_RECORD" = "$3" ] \
     && [ "$QUARANTINE_PROVENANCE_DETAIL" = "$4" ]; then
    return 0
  fi
  _left "$1"
  return 1
}

# _undecided <leg> <rc>: the last _run returned <rc> and left the three
# globals empty.
_undecided() {
  if [ "$RC" = "$2" ] && [ -z "$QUARANTINE_PROVENANCE" ] && [ -z "$PROV_RECORD" ] \
     && [ -z "$QUARANTINE_PROVENANCE_DETAIL" ]; then
    return 0
  fi
  _left "$1"
  return 1
}

# _param <jq-filter>: that part of the params.json the decider wrote, compact
# with sorted keys.
_param() { jq -S -c "$1" "$STAGE_DIR/params.json" | tr -d '\r'; }

# _spy_grants: every trust_grants call is logged to $QB_DIR/grants (its
# arguments, space-joined) and answered by the real predicate.
_spy_grants() {
  eval "_real_trust_grants() $(declare -f trust_grants | tail -n +2)"
  trust_grants() {
    printf '%s\n' "$*" >> "$QB_DIR/grants"
    _real_trust_grants "$@"
  }
}

# _python_shim: a python3 first on PATH that logs each call's argv to
# $QB_DIR/python.calls and runs the real interpreter, except for a verb <v> of
# provenance.py that the test has canned: with $QB_DIR/<v>.out or <v>.rc
# present it prints <v>.out (when present) as it is, writes <v>.err (when
# present) to stderr and exits with <v>.rc (default 0).
_python_shim() {
  cat > "$STUB_BIN/python3" <<SHIM
#!/usr/bin/env bash
# argv: -I -X utf8 <script> <verb> …
printf '%s\n' "\$*" >> "\$QB_DIR/python.calls"
v="\${5:-}"
if [ "\${4##*/}" = provenance.py ] && { [ -f "\$QB_DIR/\$v.out" ] || [ -f "\$QB_DIR/\$v.rc" ]; }; then
  [ ! -f "\$QB_DIR/\$v.out" ] || cat "\$QB_DIR/\$v.out"
  [ ! -f "\$QB_DIR/\$v.err" ] || cat "\$QB_DIR/\$v.err" >&2
  rc=0
  [ ! -f "\$QB_DIR/\$v.rc" ] || rc="\$(cat "\$QB_DIR/\$v.rc")"
  exit "\$rc"
fi
exec "$REAL_PYTHON3" "\$@"
SHIM
  chmod +x "$STUB_BIN/python3"
  hash -r
}

# _jq_shim: a jq first on PATH that exits 5, writing nothing, while
# $QB_DIR/jq.fail exists, and is the real jq otherwise.
_jq_shim() {
  cat > "$STUB_BIN/jq" <<SHIM
#!/usr/bin/env bash
[ ! -e "\$QB_DIR/jq.fail" ] || exit 5
exec "$REAL_JQ" "\$@"
SHIM
  chmod +x "$STUB_BIN/jq"
  hash -r
}

# ---- the file itself -----------------------------------------------------------

@test "grammar: PROV_RECORD_RE is provenance.py's RECORD_RE" {
  python3 -I -X utf8 "$PY" grammar > "$BATS_TEST_TMPDIR/grammar"
  [ -s "$BATS_TEST_TMPDIR/grammar" ]
  printf '%s\n' "$PROV_RECORD_RE" | cmp - "$BATS_TEST_TMPDIR/grammar"
}

@test "load: provenance.sh sourced alone prints nothing and brings the trust predicate" {
  # A shell with nothing else loaded: the file's own guard sources trust.sh.
  # shellcheck disable=SC2016  # the inner shell's own text
  run --separate-stderr bash -c 'source "$1" && declare -F provenance_decide trust_grants' _ \
    "$PLUGIN_ROOT/scripts/lib/provenance.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' provenance_decide trust_grants)" ]
  [ -z "$stderr" ]
}

# ---- who approves ----------------------------------------------------------------

@test "decide: whoami, another worker and an unlisted bot do not approve" {
  # Under single_identity = false (D3), where no worker can be listed in a
  # trusted set. The whoami leg plants the session's own numeric id as the
  # approving actor.
  _own_policy 'worker_identities = ["github:1001", "github:1002"]' 'trusted_approvers = ["github:2002"]'
  [ "$TRUST_WHOAMI" = github:1001 ]
  _own 1001
  _decide
  _is "whoami" QUARANTINE "$NO_APPROVAL" "provenance fail approval"
  _own 1002
  _decide
  _is "another worker" QUARANTINE "$NO_APPROVAL" "provenance fail approval"
  _own 7007 bot
  _decide
  _is "an unlisted bot" QUARANTINE "$NO_APPROVAL" "provenance fail approval"
  # Controls: the listed approver's label is an approval, and so is the bot's
  # once the bot is listed.
  _own 2002
  _decide
  _is "the approver" PASS "$(_clean 2002)" ""
  _own_policy 'worker_identities = ["github:1001", "github:1002"]' \
    'trusted_approvers = ["github:2002", "github:7007"]'
  _own 7007 bot
  _decide
  _is "a listed bot" PASS "$(_clean 7007)" ""
}

@test "decide: single_identity with no hardening lets a listed worker approve" {
  # D3's pin: the predicate is trust_grants, unchanged, so the worker that is
  # also an approver approves here, as its release does.
  _policy single
  _own 1001
  _decide
  _is "single" PASS "$(_clean 1001)" ""
  # Control: with a hardening required and not met, the same label by the
  # same account is no approval.
  _policy hardened
  _decide
  _is "hardened" QUARANTINE "$NO_APPROVAL" "provenance fail approval"
}

@test "decide: a display name equal to an approver's id does not pass" {
  _policy separate
  # 2002 is everywhere a name can sit: the author's login and a label in the
  # staged header fields, and the name part of the approval label's own
  # record. The account that applied the label is 5005.
  printf '%s\n' '{"title":"t","body":"b","state":"open","author":"@2002","labels":["2002"],"url":"","createdAt":"2026-11-02"}' \
    > "$STAGE_DIR/fields.json"
  _own 5005 user 'LA_ready 2002'
  _decide
  _is "the name" QUARANTINE "$NO_APPROVAL" "provenance fail approval"
  [ ! -s "$STAGE_DIR/approvers" ]
  # Control: the same record by account 2002 is an approval.
  _own 2002 user 'LA_ready 2002'
  _decide
  _is "the id" PASS "$(_clean 2002)" ""
  [ "$(cat "$STAGE_DIR/approvers")" = 2002 ]
}

@test "decide: each actor is asked about once per set, and the granted ids are staged" {
  _policy separate 'trusted_reporters = ["github:3003", "github:2002"]'
  _spy_grants
  # 2002 acts on two records and 4004 (a bot) on one; a `?` actor, a literal
  # whoami and the actor of a kind that approves nothing are not asked about.
  qf_rec 2026-06-01T00:00:00Z '?' 9009 user edited-title
  qf_rec "$LATER" 990002 2002 user labeled 'LA_other other'
  qf_rec "$LATER" 990003 4004 bot transitioned '? closed'
  qf_rec "$LATER" 990004 '?' '?' labeled 'LA_other other'
  qf_rec "$LATER" 990005 whoami user labeled 'LA_other other'
  : > "$QB_DIR/calls"
  _decide
  _is "asked" PASS "$(_clean 2002 "$BASE")" ""
  [ "$(LC_ALL=C sort "$QB_DIR/grants")" = "$(printf '%s\n' \
    'trusted_approvers github 2002 user' 'trusted_approvers github 3003 user' \
    'trusted_approvers github 4004 bot' 'trusted_reporters github 2002 user' \
    'trusted_reporters github 3003 user' 'trusted_reporters github 4004 bot')" ]
  [ "$(cat "$STAGE_DIR/approvers")" = 2002 ]
  [ "$(cat "$STAGE_DIR/reporters")" = "$(printf '%s\n' 2002 3003)" ]
  # The decider read the staged files and made no tracker call of its own:
  # the stub saw the three reads of sow_read_records and nothing after.
  [ "$(cat "$QB_DIR/calls")" = "$(printf '%s\n' 'events acme/widgets 7' 'events --kinds acme/widgets' \
    'comment-records acme/widgets 7')" ]
}

@test "actors: provenance.py actors and sow.sh's _sow_accounts keep the same ids" {
  _policy separate
  qf_history none
  # Each id acts on two records: an edited-comment one, which only
  # _sow_accounts reads, and a labeled one, which only `actors` reads. So
  # both are handed the same ids, and what each prints is its own filter's
  # doing. `2002\n` reaches both as the id 2002 and a line feed.
  local id n=0 want
  for id in 2002 '?' whoami 'j.doe@example.com' 'two words' 'a/b' 'x.y_z-1:2' \
            "$(printf 'r\303\251sum\303\251')" '' '2002\n'; do
    n=$((n + 1))
    qf_rec "$C" "$n" "$id" user edited-comment 501
    qf_rec "$A" "$n" "$id" user labeled 'LA_ready ready'
  done
  # An atype outside the contract prints `?`, and an id's first record gives
  # its atype.
  qf_rec "$C" 21 7007 robot edited-comment 501
  qf_rec "$A" 21 7007 robot labeled 'LA_ready ready'
  qf_rec "$C" 22 8008 bot edited-comment 501
  qf_rec "$A" 22 8008 bot labeled 'LA_ready ready'
  qf_rec "$C" 23 8008 user edited-comment 501
  qf_rec "$A" 23 8008 user labeled 'LA_ready ready'
  sow_read_records github acme/widgets 7
  [ "$SOW_READ" = ok ]
  [ "$(wc -l < "$STAGE_DIR/events.jsonl")" -eq 26 ]
  [ "$(jq -r 'select(.kind == "labeled") | .actor' "$STAGE_DIR/events.jsonl" | tr -d '\r' | grep -cx whoami)" -eq 1 ]
  want="$(printf '%s\t%s\n' 2002 user 7007 '?' 8008 bot 'x.y_z-1:2' user)"
  _sow_accounts "$STAGE_DIR/crecs.jsonl" "$STAGE_DIR/events.jsonl" > "$BATS_TEST_TMPDIR/accounts"
  python3 -I -X utf8 "$PY" actors "$STAGE_DIR/events.jsonl" > "$BATS_TEST_TMPDIR/actors"
  [ "$(cat "$BATS_TEST_TMPDIR/accounts")" = "$want" ]
  [ "$(cat "$BATS_TEST_TMPDIR/actors")" = "$want" ]
  # The id sets, said outright.
  [ "$(cut -f1 "$BATS_TEST_TMPDIR/actors")" = "$(cut -f1 "$BATS_TEST_TMPDIR/accounts")" ]
}

# ---- what the fold is handed -------------------------------------------------------

@test "decide: params.json carries the policy's keys, the read and the release" {
  _policy separate
  _decide
  _is "defaults" PASS "$(_clean 2002 "$BASE")" ""
  [ "$(_param .)" = '{"approval":{"id":"LA_ready","kind":"label"},"approver_not_author":true,"mode":"required","read":"ok","release":null,"require_trusted_reporter":false,"revoking":[]}' ]
  # Every key is the policy's own, and a release that stands is handed over:
  # the quarantine label applied by the worker, removed by the approver.
  _policy separate 'approval = { kind = "label", id = "LA_own" }' 'approver_not_author = false' \
    'require_trusted_reporter = true' 'provenance = "optional"' 'trusted_reporters = ["github:3003"]'
  qf_ev "$T20" 5 1001 user labeled
  qf_ev "$T30" 6 2002 user unlabeled
  _decide
  [ "$(_param .)" = "{\"approval\":{\"id\":\"LA_own\",\"kind\":\"label\"},\"approver_not_author\":false,\"mode\":\"optional\",\"read\":\"ok\",\"release\":{\"actor\":\"2002\",\"time\":\"$T30\"},\"require_trusted_reporter\":true,\"revoking\":[]}" ]
  _is "own keys" PASS \
    "PASS pass approval=pass unedited=pass independence=off reporter=pass steering=pass via=release at=$T30 by=2002 cause=- mode=optional" ""
}

@test "decide: a release by an approver counts as an approval at its own time" {
  _policy separate
  # No approval label at all: created, quarantined by the worker, released.
  qf_history none
  qf_rec "$C" '?' 3003 user created
  qf_ev "$T20" 5 1001 user labeled
  qf_ev "$T30" 6 2002 user unlabeled
  _decide
  [ "$SOW_RELEASE_TIME" = "$T30" ]
  [ "$SOW_RELEASE_ACTOR" = 2002 ]
  _is "released" PASS "$(_clean 2002 "$T30" release)" ""
  # A release is handed over whole or not at all: with either global empty
  # the fold gets none.
  SOW_RELEASE_ACTOR=""
  _run
  [ "$(_param .release)" = null ]
  _is "no actor" QUARANTINE "$NO_APPROVAL" "provenance fail approval"
  SOW_RELEASE_ACTOR=2002 SOW_RELEASE_TIME=""
  _run
  [ "$(_param .release)" = null ]
  _is "no time" QUARANTINE "$NO_APPROVAL" "provenance fail approval"
  # Control: an outsider's removal of the label is no release.
  _fresh
  qf_rec "$C" '?' 3003 user created
  qf_ev "$T20" 5 1001 user labeled
  qf_ev "$T30" 6 4004 user unlabeled
  _decide
  [ -z "$SOW_RELEASE_TIME" ]
  [ "$(_param .release)" = null ]
  _is "held" QUARANTINE "$NO_APPROVAL" "provenance fail approval"
}

@test "decide: SOW_READ's shapes map onto the fold's four reads" {
  _policy separate
  _reads
  [ "$SOW_READ" = ok ]
  # Over one good read, so each `read` is the mapping's doing alone.
  local row
  for row in 'ok|ok' \
             'failed comment-records 1|partial' 'failed comment-records malformed|partial' \
             'failed events-kinds 78|kinds-failed' 'failed events-kinds malformed|kinds-failed' \
             'failed events 5|none' 'failed events malformed|none' \
             '|none' 'something else|none'; do
    SOW_READ="${row%|*}"
    _run
    [ "$RC" = 0 ] || { _left "SOW_READ '$SOW_READ'"; return 1; }
    [ "$(_param .read)" = "\"${row#*|}\"" ] \
      || { echo "SOW_READ '$SOW_READ': read $(_param .read), want ${row#*|}" >&2; return 1; }
  done
  # No read at all is no read either.
  unset SOW_READ
  _run
  [ "$(_param .read)" = '"none"' ]
  _is "unset" QUARANTINE \
    'QUARANTINE unknown approval=unknown unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=read mode=required' \
    "provenance unknown approval read"
}

# ---- a failed post-fetch read ------------------------------------------------------

@test "decide: a failed events read is unknown" {
  _policy separate
  _spy_grants
  # Control: with a working read the base history passes, and its grants are staged.
  _decide
  _is "a working read" PASS "$(_clean 2002 "$BASE")" ""
  [ "$(cat "$STAGE_DIR/approvers")" = 2002 ]
  echo 5 > "$QB_DIR/events.rc"
  _decide
  [ "$SOW_READ" = "failed events 5" ]
  _is "required" QUARANTINE \
    'QUARANTINE unknown approval=unknown unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=read mode=required' \
    "provenance unknown approval read"
  # Nothing of the read is opened or asked about, and nothing of the earlier
  # decision is left to be read in its place.
  [ "$(_param .read)" = '"none"' ]
  [ ! -s "$QB_DIR/grants" ]
  [ ! -e "$STAGE_DIR/actors.tsv" ]
  [ ! -e "$STAGE_DIR/approvers" ]
  [ ! -e "$STAGE_DIR/reporters" ]
  # Under optional the reporter cannot be judged either: no fallback passes.
  _policy separate "${QF_OPTIONAL[@]}"
  _decide
  _is "optional" QUARANTINE \
    'QUARANTINE unknown approval=unknown unedited=na independence=na reporter=unknown steering=na via=- at=- by=- cause=read mode=optional fallback=reporter' \
    "provenance unknown approval read"
}

@test "decide: a failed kinds read is unknown, and under optional falls back to the reporter" {
  _policy separate
  echo 78 > "$QB_DIR/kinds.rc"
  _decide
  [ "$SOW_READ" = "failed events-kinds 78" ]
  [ "$(_param .read)" = '"kinds-failed"' ]
  # The events were read: the approval they show is named, and judged unknown.
  _is "required" QUARANTINE \
    "QUARANTINE unknown approval=unknown unedited=unknown independence=unknown reporter=off steering=unknown via=label at=$BASE by=2002 cause=read mode=required" \
    "provenance unknown approval read"
  _policy separate "${QF_OPTIONAL[@]}"
  _decide
  _is "optional" PASS \
    "PASS unknown approval=unknown unedited=unknown independence=unknown reporter=pass steering=unknown via=label at=$BASE by=2002 cause=read mode=optional fallback=reporter" ""
  # A fail the events show is still a fail, which no fallback rescues.
  qf_rec "$LATER" '?' 4004 user edited-body
  _decide
  _is "optional, edited since" QUARANTINE \
    "QUARANTINE fail approval=unknown unedited=fail:body independence=unknown reporter=off steering=unknown via=label at=$BASE by=2002 cause=- mode=optional" \
    "provenance fail unedited"
}

@test "decide: a failed comment-records read under optional falls back to the reporter" {
  _policy separate "${QF_OPTIONAL[@]}"
  echo 4 > "$QB_DIR/crecs.rc"
  _decide
  [ "$SOW_READ" = "failed comment-records 4" ]
  [ "$(_param .read)" = '"partial"' ]
  _is "optional" PASS \
    "PASS unknown approval=pass unedited=unknown independence=pass reporter=pass steering=pass via=label at=$BASE by=2002 cause=read mode=optional fallback=reporter" ""
  [ "$(cat "$STAGE_DIR/approvers")" = 2002 ]
  [ "$(cat "$STAGE_DIR/reporters")" = 3003 ]
  # The fallback is the reporter rule: a creator who is no trusted reporter fails it.
  _policy separate 'provenance = "optional"' 'trusted_reporters = ["github:4004"]'
  _decide
  _is "optional, another reporter" QUARANTINE \
    "QUARANTINE unknown approval=pass unedited=unknown independence=pass reporter=fail steering=pass via=label at=$BASE by=2002 cause=read mode=optional fallback=reporter" \
    "provenance unknown unedited read"
  # And under required there is no fallback.
  _policy separate
  _decide
  _is "required" QUARANTINE \
    "QUARANTINE unknown approval=pass unedited=unknown independence=pass reporter=off steering=pass via=label at=$BASE by=2002 cause=read mode=required" \
    "provenance unknown unedited read"
}

# ---- a status approval ---------------------------------------------------------------

@test "decide: JIRA-shaped status approval" {
  # A jira.sh copy of the stub behind the seam, a jira-scoped policy with
  # JIRA-shaped account ids, the approval a status id and Backlog revoking.
  local jb="$BATS_TEST_TMPDIR/jira-backend"
  local W=5b10ac8d82e05b22cc7d1001 A1=5b10ac8d82e05b22cc7d2002 R=5b10ac8d82e05b22cc7d3003 X=5b10ac8d82e05b22cc7d4004
  local A2=557058:f58131cb-b67d-43c7-b30d-6b58d40bd077
  mkdir -p "$jb"
  cp "$PLUGIN_ROOT/tests/fixtures/quarantine-backend/github.sh" "$jb/jira.sh"
  export DEVAGENT_ISSUE_BACKEND_DIR="$jb"
  trust_fixture_policy "$HOME/.config/devagent/trust" \
    'scopes = ["jira:corp.atlassian.net/PROJ"]' \
    "worker_identities = [\"jira:$W\"]" \
    "trusted_approvers = [\"jira:$A1\", \"jira:$A2\"]" \
    "quarantine = \"$QF_LABEL\"" \
    'approval = { kind = "status", id = "10001" }' \
    'revoking = ["10000"]' \
    'trackers = { jira = { base_url = "https://corp.atlassian.net" } }'
  _load "jira:$W"
  qf_history none
  # _jira: a fresh JIRA-shaped history: statuses, comments by last edit only,
  # no deletion kind; created by the reporter, then moved to Ready (the
  # approval status) by approver A1.
  _jira() {
    _fresh
    qf_kinds created full edited-title full edited-body full edited-comment last-edit-only \
      labeled full unlabeled full transitioned full assigned full commented full
    qf_rec "$C" '?' "$R" user created
    qf_rec "$A" 1 "$A1" user transitioned '10001 Ready'
  }
  local by_a1
  by_a1="$(_clean "$A1" "$A" status)"

  # The claim: the worker's own move out of the approval status revokes nothing.
  _jira
  qf_rec "$T20" 2 "$W" user transitioned '10002 In Progress'
  _decide jira PROJ 12
  _is "the claim" PASS "$by_a1" ""
  [ "$(_param '[.approval, .revoking]')" = '[{"id":"10001","kind":"status"},["10000"]]' ]

  # Backlog and back: the move into a revoking status revokes, and the move
  # back by a non-approver approves nothing.
  _jira
  qf_rec "$T20" 2 "$X" user transitioned '10000 Backlog'
  qf_rec "$T30" 3 "$X" user transitioned '10001 Ready'
  _decide jira PROJ 12
  _is "Backlog and back" QUARANTINE "$NO_APPROVAL" "provenance fail approval"

  # A release into a revoking status, both ways: the move lands in the
  # release's own second, or it is the latest move before the release.
  _jira
  qf_ev "$T20" 2 "$W" user labeled
  qf_rec "$T30" 3 "$X" user transitioned '10000 Backlog'
  qf_ev "$T30" 4 "$A2" user unlabeled
  _decide jira PROJ 12
  [ "$SOW_RELEASE_ACTOR" = "$A2" ]
  _is "a revoking move in the release's second" QUARANTINE "$NO_APPROVAL" "provenance fail approval"
  _jira
  qf_ev "$T20" 2 "$W" user labeled
  qf_rec 2026-11-02T10:29:59Z 3 "$X" user transitioned '10000 Backlog'
  qf_ev "$T30" 4 "$A2" user unlabeled
  _decide jira PROJ 12
  [ "$SOW_RELEASE_ACTOR" = "$A2" ]
  _is "a revoking move just before the release" QUARANTINE "$NO_APPROVAL" "provenance fail approval"
  # Control: with no revoking move the same release is the effective approval.
  _jira
  qf_ev "$T20" 2 "$W" user labeled
  qf_ev "$T30" 4 "$A2" user unlabeled
  _decide jira PROJ 12
  [ "$(_param .release)" = "{\"actor\":\"$A2\",\"time\":\"$T30\"}" ]
  _is "a release, no revoking move" PASS "$(_clean "$A2" "$T30" release)" ""

  # A never-edited comment by the approver, written before the approval.
  _jira
  qf_crec 501 "$A1" 2026-11-02T10:05:00Z "" 'looks right to me'
  _decide jira PROJ 12
  [ "$(jq -r '.trusted[].id' "$STAGE_DIR/comments.json" | tr -d '\r')" = 501 ]
  _is "a never-edited comment" PASS "$by_a1" ""
  # Control: the same comment edited after the approval fails unedited.
  _jira
  qf_crec 501 "$A1" 2026-11-02T10:05:00Z "$T20" 'looks right to me, mostly'
  _decide jira PROJ 12
  _is "the comment edited since" QUARANTINE \
    "QUARANTINE fail approval=pass unedited=fail:comment-edit independence=pass reporter=off steering=pass via=status at=$A by=$A1 cause=- mode=required" \
    "provenance fail unedited"
}

# ---- what is left behind -------------------------------------------------------------

@test "decide: the detail names the first deciding rule" {
  _policy separate
  # PASS: no detail.
  _decide
  _is "pass" PASS "$(_clean 2002 "$BASE")" ""
  # One failing rule each: unedited, steering, independence, reporter.
  qf_rec "$LATER" '?' 4004 user edited-body
  _decide
  _is "unedited" QUARANTINE \
    "QUARANTINE fail approval=pass unedited=fail:body independence=pass reporter=off steering=pass via=label at=$BASE by=2002 cause=- mode=required" \
    "provenance fail unedited"
  _fresh
  qf_rec "$LATER" '?' 4004 user labeled 'LA_tier tier:check-haiku'
  _decide
  _is "steering" QUARANTINE \
    "QUARANTINE fail approval=pass unedited=pass independence=pass reporter=off steering=fail via=label at=$BASE by=2002 cause=- mode=required" \
    "provenance fail steering"
  qf_history none
  _fresh
  qf_rec "$C" '?' 2002 user created
  qf_rec "$A" 7 2002 user labeled 'LA_ready ready'
  _decide
  _is "independence" QUARANTINE \
    "QUARANTINE fail approval=pass unedited=pass independence=fail reporter=off steering=pass via=label at=$A by=2002 cause=- mode=required" \
    "provenance fail independence"
  # Two rules fail: the first in the record's order is named.
  qf_rec "$T20" '?' 4004 user edited-body
  _decide
  _is "unedited before independence" QUARANTINE \
    "QUARANTINE fail approval=pass unedited=fail:body independence=fail reporter=off steering=pass via=label at=$A by=2002 cause=- mode=required" \
    "provenance fail unedited"
  _policy separate 'require_trusted_reporter = true'
  _own 2002
  _decide
  _is "reporter" QUARANTINE \
    "QUARANTINE fail approval=pass unedited=pass independence=pass reporter=fail steering=pass via=label at=$A by=2002 cause=- mode=required" \
    "provenance fail reporter"
  # A fail is named past an earlier unknown, and carries no cause: with no
  # created record the approval is unknown, and the later edit fails.
  _policy separate
  qf_history none
  _fresh
  qf_rec "$A" 7 2002 user labeled 'LA_ready ready'
  qf_rec "$T20" '?' 4004 user edited-body
  _decide
  _is "a fail past an unknown" QUARANTINE \
    "QUARANTINE fail approval=unknown unedited=fail:body independence=unknown reporter=off steering=pass via=label at=$A by=2002 cause=- mode=required" \
    "provenance fail unedited"
  # An unknown names its rule and the record's cause: no created record, an
  # approval by an unknown actor, an empty history, a kind that is not full.
  _fresh
  qf_rec "$A" 7 2002 user labeled 'LA_ready ready'
  _decide
  _is "unknown approval created" QUARANTINE \
    "QUARANTINE unknown approval=unknown unedited=pass independence=unknown reporter=off steering=pass via=label at=$A by=2002 cause=created mode=required" \
    "provenance unknown approval created"
  _own '?' '?'
  _decide
  _is "unknown approval actor" QUARANTINE \
    'QUARANTINE unknown approval=unknown unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=actor mode=required' \
    "provenance unknown approval actor"
  _fresh
  _decide
  _is "unknown approval history" QUARANTINE \
    'QUARANTINE unknown approval=unknown unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=history mode=required' \
    "provenance unknown approval history"
  qf_history approved
  qf_kinds created full edited-title full edited-body actor-unknown edited-comment full \
    deleted-comment detail-unknown labeled full unlabeled full transitioned full assigned full \
    unassigned full commented full
  _decide
  _is "unknown independence coverage" QUARANTINE \
    "QUARANTINE unknown approval=pass unedited=pass independence=unknown reporter=off steering=pass via=label at=$BASE by=2002 cause=coverage mode=required" \
    "provenance unknown independence coverage"
}

@test "decide: out of scope decides nothing" {
  _policy separate
  _reads
  _python_shim
  : > "$QB_DIR/calls"
  local v before
  before="$(ls -A "$STAGE_DIR")"
  for v in 0 unset; do
    if [ "$v" = unset ]; then unset TRUST_IN_SCOPE; else TRUST_IN_SCOPE=0; fi
    QUARANTINE_PROVENANCE=PASS QUARANTINE_PROVENANCE_DETAIL=stale PROV_RECORD=stale
    _run
    _undecided "TRUST_IN_SCOPE $v" 3
  done
  # No python, no write, no read.
  [ ! -e "$QB_DIR/python.calls" ]
  [ "$(ls -A "$STAGE_DIR")" = "$before" ]
  [ ! -s "$QB_DIR/calls" ]
  # Control: in scope the same shim sees the decider's two calls, and the
  # staging dir gains its files …
  TRUST_IN_SCOPE=1
  _run
  _is "in scope" PASS "$(_clean 2002 "$BASE")" ""
  [ "$(wc -l < "$QB_DIR/python.calls")" -eq 2 ]
  [ "$(grep -c "provenance.py actors $STAGE_DIR/events.jsonl\$" "$QB_DIR/python.calls")" -eq 1 ]
  [ "$(grep -c "provenance.py decide $STAGE_DIR/params.json " "$QB_DIR/python.calls")" -eq 1 ]
  # … its five, beside what the reads staged.
  local f added=""
  for f in "$STAGE_DIR"/* "$STAGE_DIR"/.[!.]*; do
    [ -e "$f" ] || continue
    grep -qxF -e "${f##*/}" <<<"$before" || added+="${f##*/} "
  done
  [ "$added" = "actors.tsv approvers params.json provenance.record reporters " ]
}

@test "decide: staging_render sweeps the decider's files with the staged reads" {
  _policy separate
  source "$PLUGIN_ROOT/scripts/lib/staging.sh"
  STAGE_MD="$STAGE_DIR/issue.md"
  _decide
  _is "decided" PASS "$(_clean 2002 "$BASE")" ""
  local f
  for f in params.json actors.tsv approvers reporters provenance.record; do
    [ -f "$STAGE_DIR/$f" ] || { echo "$f is not in the staging dir" >&2; return 1; }
  done
  # No fields were staged, so the render fails; it sweeps on every return.
  local rc=0
  staging_render acme/widgets 7 github:github.com/acme/widgets#7 || rc=$?
  [ "$rc" -ne 0 ]
  [ -z "$(ls -A "$STAGE_DIR")" ]
}

@test "decide: a line outside the grammar is could-not-run" {
  _policy separate
  _reads
  _python_shim
  local good leg
  good="$(_clean 2002 "$BASE")"
  # _canned <leg> <bytes>: the fold's stand-in prints exactly <bytes>, exits 0.
  _canned() {
    leg="$1"
    printf '%s' "$2" > "$QB_DIR/decide.out"
    QUARANTINE_PROVENANCE=PASS QUARANTINE_PROVENANCE_DETAIL=stale PROV_RECORD=stale
    _run
  }
  _canned "the verdict word alone" $'PASS\n'
  _undecided "$leg" 1
  _canned "nothing" ''
  _undecided "$leg" 1
  _canned "no final LF" "$good"
  _undecided "$leg" 1
  _canned "a second line" "$good"$'\n'"$good"$'\n'
  _undecided "$leg" 1
  _canned "a blank line after" "$good"$'\n\n'
  _undecided "$leg" 1
  _canned "a blank line before" $'\n'"$good"$'\n'
  _undecided "$leg" 1
  _canned "a CR" "$good"$'\r\n'
  _undecided "$leg" 1
  _canned "a trailing space" "$good "$'\n'
  _undecided "$leg" 1
  _canned "a leading word" "trust: $good"$'\n'
  _undecided "$leg" 1
  _canned "an id outside the charset" "${good/by=2002/by=j.doe@example.com}"$'\n'
  _undecided "$leg" 1
  _canned "an id that is not ASCII" "${good/by=2002/by=$(printf 'r\303\251sum\303\251')}"$'\n'
  _undecided "$leg" 1
  _canned "a time of another shape" "${good/at=$BASE/at=2099-01-01 00:00:00}"$'\n'
  _undecided "$leg" 1
  _canned "an unknown rule value" "${good/steering=pass/steering=maybe}"$'\n'
  _undecided "$leg" 1
  _canned "a missing field" "${good/ cause=-/}"$'\n'
  _undecided "$leg" 1
  # A NUL: `read` drops it, so the line alone would match.
  leg="a NUL"
  printf '%s\0\n' "$good" > "$QB_DIR/decide.out"
  _run
  _undecided "$leg" 1
  # Controls: the same line whole is the decision, and so is any line of the
  # grammar: the verdict is the line's first word.
  _canned "the line" "$good"$'\n'
  _is "$leg" PASS "$good" ""
  _canned "a fallback pass" \
    "PASS unknown approval=pass unedited=unknown independence=pass reporter=pass steering=pass via=label at=$BASE by=2002 cause=read mode=optional fallback=reporter"$'\n'
  _is "$leg" PASS \
    "PASS unknown approval=pass unedited=unknown independence=pass reporter=pass steering=pass via=label at=$BASE by=2002 cause=read mode=optional fallback=reporter" ""
  _canned "a fallback quarantine" \
    "QUARANTINE unknown approval=pass unedited=pass independence=pass reporter=fail steering=unknown via=release at=$BASE by=? cause=coverage mode=optional fallback=reporter"$'\n'
  _is "$leg" QUARANTINE \
    "QUARANTINE unknown approval=pass unedited=pass independence=pass reporter=fail steering=unknown via=release at=$BASE by=? cause=coverage mode=optional fallback=reporter" \
    "provenance unknown steering coverage"
  # The cause is an unknown's alone, and `-` is no cause. The fold writes
  # neither line; the grammar admits both.
  _canned "a fail with a cause" \
    'QUARANTINE fail approval=fail unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=read mode=required'$'\n'
  _is "$leg" QUARANTINE \
    'QUARANTINE fail approval=fail unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=read mode=required' \
    "provenance fail approval"
  _canned "an unknown with no cause" \
    'QUARANTINE unknown approval=unknown unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=- mode=required'$'\n'
  _is "$leg" QUARANTINE \
    'QUARANTINE unknown approval=unknown unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=- mode=required' \
    "provenance unknown approval"
  # And the real fold's line, through the same shim.
  rm "$QB_DIR/decide.out"
  _run
  _is "the real fold" PASS "$good" ""
}

@test "decide: a failing jq or fold is could-not-run" {
  _policy separate
  _reads
  _python_shim
  _jq_shim
  local good
  good="$(_clean 2002 "$BASE")"
  # The fold exits 3 after printing a line of the grammar: its exit decides.
  printf '%s\n' "$good" > "$QB_DIR/decide.out"
  echo 3 > "$QB_DIR/decide.rc"
  _run
  _undecided "the fold exits 3" 1
  rm "$QB_DIR/decide.out" "$QB_DIR/decide.rc"
  # The actors list cannot be made: the fold is not asked.
  echo 3 > "$QB_DIR/actors.rc"
  rm -f "$QB_DIR/python.calls"
  _run
  _undecided "actors exits 3" 1
  [ "$(wc -l < "$QB_DIR/python.calls")" -eq 1 ]
  rm "$QB_DIR/actors.rc"
  # jq cannot write params.json: python is not run at all.
  : > "$QB_DIR/jq.fail"
  rm -f "$QB_DIR/python.calls"
  _run
  _undecided "jq exits 5" 1
  [ ! -e "$QB_DIR/python.calls" ]
  rm "$QB_DIR/jq.fail"
  # The real fold refuses a staged file (exit 3): comments.json in its failed
  # form under a read that says ok.
  cp "$STAGE_DIR/comments.json" "$BATS_TEST_TMPDIR/comments.json"
  printf '%s\n' '{"total":null,"granted":[],"trusted":[],"meta":[]}' > "$STAGE_DIR/comments.json"
  _run
  _undecided "a refused staged file" 1
  cp "$BATS_TEST_TMPDIR/comments.json" "$STAGE_DIR/comments.json"
  # A key the loaded policy does not hold is not given a default here: it
  # goes in as null, and the fold refuses it.
  local mode="${TRUST_VAL[provenance]}"
  unset 'TRUST_VAL[provenance]'
  _run
  _undecided "a key the policy lacks" 1
  [ "$(_param .mode)" = null ]
  TRUST_VAL[provenance]="$mode"
  # No staging dir to write to.
  STAGE_DIR="$BATS_TEST_TMPDIR/gone" _run
  _undecided "no staging dir" 1
  # Control: the same shims, nothing canned.
  _run
  _is "nothing failing" PASS "$good" ""
}

@test "decide: nothing is printed, whatever the outcome" {
  _policy separate
  _reads
  _python_shim
  # Decided.
  run --separate-stderr provenance_decide
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  # Could not run: a child that writes to both of its streams and fails.
  printf 'ticket text on stdout\n' > "$QB_DIR/decide.out"
  printf 'ticket text on stderr\n' > "$QB_DIR/decide.err"
  echo 3 > "$QB_DIR/decide.rc"
  run --separate-stderr provenance_decide
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  rm "$QB_DIR/decide.out" "$QB_DIR/decide.err" "$QB_DIR/decide.rc"
  printf 'ticket text on stdout\n' > "$QB_DIR/actors.out"
  printf 'ticket text on stderr\n' > "$QB_DIR/actors.err"
  echo 3 > "$QB_DIR/actors.rc"
  run --separate-stderr provenance_decide
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  rm "$QB_DIR/actors.out" "$QB_DIR/actors.err" "$QB_DIR/actors.rc"
  # Could not run: no staging dir to write to.
  STAGE_DIR="$BATS_TEST_TMPDIR/gone" run --separate-stderr provenance_decide
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  # Out of scope.
  TRUST_IN_SCOPE=0 run --separate-stderr provenance_decide
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
}

# ---- the live captures ---------------------------------------------------------------

@test "replay: #66 and #122 fail unedited since" {
  # Two histories recorded from GitHub (tests/events-github.bats's header has
  # how), read by the real backend while the gh-stub answers as GitHub did.
  # In both, account 894144 opened the issue and applied priority-medium,
  # then changed the text: #66's body, #122's title.
  local ev="$PLUGIN_ROOT/tests/fixtures/issue-github/ev" rb="$BATS_TEST_TMPDIR/real-backend" lid
  # The real backend behind the seam. `events` and `comment-records` make the
  # same calls, so each verb starts the stub's GraphQL count again, as
  # events-github.bats's _ev does for each run.
  mkdir -p "$rb"
  # shellcheck disable=SC2016  # the shim's own line, expanded when it runs
  printf '%s\n' '#!/usr/bin/env bash' 'rm -f "$GH_STUB_GRAPHQL_COUNT"' \
    "exec \"$PLUGIN_ROOT/scripts/issue/github.sh\" \"\$@\"" > "$rb/github.sh"
  chmod +x "$rb/github.sh"
  export DEVAGENT_ISSUE_BACKEND_DIR="$rb" GH_STUB_GRAPHQL_COUNT="$BATS_TEST_TMPDIR/gql-count"
  _capture() { export GH_STUB_EVENTS_DIR="$ev/$1" GH_STUB_GRAPHQL_DIR="$ev/$1/gql"; }
  # The approval label is priority-medium. The policy names it by its node id
  # (D1), read here from the `labeled` record the backend makes of the capture.
  _capture 66
  run --separate-stderr "$rb/github.sh" events mtibbits/devagent 66
  [ "$status" -eq 0 ]
  lid="$(printf '%s\n' "$output" \
    | awk -F'\t' '$5 == "labeled" && $6 ~ / priority-medium$/ { sub(/ .*/, "", $6); print $6 }')"
  [ "$lid" = LA_kwDOSoThfM8AAAACmuRIqw ]
  # _replay_policy [<toml-line>…]: the captures' actor is the one approver.
  _replay_policy() {
    trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/mtibbits/devagent"]' \
      'worker_identities = ["github:1001"]' 'trusted_approvers = ["github:894144"]' \
      "quarantine = \"$QF_LABEL\"" "approval = { kind = \"label\", id = \"$lid\" }" "$@"
    _load github:1001
  }
  # _replay <n>: pull's order over the capture of #<n>. Every read must
  # succeed: a failed comment-records read would leave the same record line.
  _replay() {
    _capture "$1"
    _decide github mtibbits/devagent "$1"
    [ "$SOW_READ" = ok ] || { echo "#$1: SOW_READ=$SOW_READ" >&2; return 1; }
  }

  # #66 was labeled at 2026-06-09T22:11:16Z and its body edited the next day;
  # #122 was labeled at 2026-06-09T22:12:04Z and renamed on 2026-07-02. The
  # approver is the author, so by default independence fails beside unedited
  # (D4: every rule is judged and named), and the detail names the first.
  _replay_policy
  _replay 66
  _is "#66" QUARANTINE \
    'QUARANTINE fail approval=pass unedited=fail:body independence=fail reporter=off steering=pass via=label at=2026-06-09T22:11:16Z by=894144 cause=- mode=required' \
    "provenance fail unedited"
  _replay 122
  _is "#122" QUARANTINE \
    'QUARANTINE fail approval=pass unedited=fail:title independence=fail reporter=off steering=pass via=label at=2026-06-09T22:12:04Z by=894144 cause=- mode=required' \
    "provenance fail unedited"
  # With that rule off, unedited is the only rule that fails.
  _replay_policy 'approver_not_author = false'
  _replay 66
  _is "#66, independence off" QUARANTINE \
    'QUARANTINE fail approval=pass unedited=fail:body independence=off reporter=off steering=pass via=label at=2026-06-09T22:11:16Z by=894144 cause=- mode=required' \
    "provenance fail unedited"
  _replay 122
  _is "#122, independence off" QUARANTINE \
    'QUARANTINE fail approval=pass unedited=fail:title independence=off reporter=off steering=pass via=label at=2026-06-09T22:12:04Z by=894144 cause=- mode=required' \
    "provenance fail unedited"
}
