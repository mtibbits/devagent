#!/usr/bin/env bats
# tests/provenance-pull.bats -- #716 end to end: under a trust policy in scope
# the real pull.sh decides, from tracker history alone, whether a trusted
# approver approved the statement of work it just read (provenance_decide,
# scripts/lib/provenance.sh: after the human PASS, before the render), and
# quarantines with the token `provenance` when that is not shown.
# The fold's rows are tests/test_provenance.py's and the decider's are
# tests/provenance-lib.bats's. These are pull's: the decision's place in the
# verdict (after the floor, before the seam), the marker's detail, the line
# `trust: provenance <record>` on stderr and in the checklist log, and what a
# failed post-fetch read costs now. Fixtures: #714's quarantine project
# (qf_project: project wid, scope acme/widgets, worker 1001, approver 2002,
# in-work Issue-7) and the stub's records. Every issue starts created by 3003
# and approved by 2002 at BASE, unless the test writes a history of its own.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

C=2026-11-02T09:00:00Z      # a test's own history: the issue is created
A=2026-11-02T09:10:00Z      # … and approved
T05=2026-11-02T09:05:00Z    # between the two
T20=2026-11-02T09:20:00Z    # after the approval
REL=2026-11-02T11:00:00Z    # _release's time (the stub's label write is at 10:00)
BASE=2099-01-01T00:00:00Z   # the fixture's base approval (trust_fixture_history)
LATER=2099-01-02T00:00:00Z  # after it
KEY="github:github.com/acme/widgets"
WAIVED="waived: released by a trusted approver and unchanged since (human PASS)"

# The records pull prints after `trust: provenance `.
# _pass <at> [<via>]: every rule passes; approved by 2002 at <at>.
_pass() {
  printf 'PASS pass approval=pass unedited=pass independence=pass reporter=off steering=pass via=%s at=%s by=2002 cause=- mode=required' \
    "${2:-label}" "$1"
}
# Nobody approved: nothing anchors the three rules that start at an approval.
NO_APPROVAL='QUARANTINE fail approval=fail unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=- mode=required'
# The `events` read failed: nothing can be judged.
NO_EVENTS='QUARANTINE unknown approval=unknown unedited=na independence=na reporter=off steering=na via=- at=- by=- cause=read mode=required'

setup() {
  qf_project
  STATE="$DA_HOME/state/wid.toml"
  PULL="$PLUGIN_ROOT/scripts/pull.sh"
  STAGING="$DA_HOME/state/staging"
  POLICY="$HOME/.config/devagent/trust/policy.toml"
  REAL_PYTHON3="$(command -v python3)"
  # The exit table and quarantine_message; no dependencies.
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/refusals.sh"
  unset DEVAGENT_TEST_QUARANTINE GH_STUB_BODY_JSON GH_STUB_LABELS_JSON GH_STUB_COMMENTS_JSON \
    GH_STUB_TITLE_JSON GH_STUB_CREATED_AT
}

teardown() { teardown_tmp_devagent_home; }

_sha() { sha256sum "$1" | cut -d' ' -f1; }

# _pull <n> [<pull.sh>]: pull Issue-<n>.
_pull() { run --separate-stderr "${2:-$PULL}" wid origin "$1"; }

# _rc <0|id>: the last run exited 0, or with the code of that row of the exit
# table (refusals.sh, read by id); else print it and its stderr.
_rc() {
  local want=0
  if [ "$1" != 0 ]; then want="$(trust_exit_code "$1")"; fi
  [ "$status" -eq "$want" ] || { echo "rc=$status (want $1: $want) stderr=$stderr" >&2; return 1; }
}

# _seq: the call log as verbs, the gh-stub's issue view (pull's issue-fields read) as `issue-fields`.
_seq() {
  sed -E 's/^\[issue\] \[view\].*/issue-fields/' "$QB_DIR/calls" | cut -d' ' -f1 | tr '\n' ' '
}

_empty_staging() {
  [ ! -e "$STAGING" ] || [ -z "$(ls -A "$STAGING")" ] || { echo "staged: $(ls -A "$STAGING")" >&2; return 1; }
}

# _fresh: the stub with no record, table, failure or label write of a test's
# own (the stub keeps one events log for every issue number; the base history
# is qf_history's).
_fresh() {
  rm -f "$QB_DIR/events.tsv" "$QB_DIR/events.2.tsv" "$QB_DIR/events.rc" "$QB_DIR/events.2.rc" "$QB_DIR/events.n" \
    "$QB_DIR/kinds.tsv" "$QB_DIR/kinds.rc" "$QB_DIR/crecs.tsv" "$QB_DIR/crecs.rc" "$QB_DIR/seq" "$QB_DIR/clock"
}

# _unapproved [<creator>]: a history of the test's own and no base: the issue
# was created at C (by 3003 unless given) and nobody approved it.
_unapproved() {
  qf_history none
  _fresh
  qf_rec "$C" '?' "${1:-3003}" user created
}

# _approved: a history of the test's own and no base: created by 3003 at C,
# the approval label applied by approver 2002 at A.
_approved() {
  _unapproved
  qf_rec "$A" 7 2002 user labeled 'LA_ready ready'
}

# _release: the approver (2002) removes the quarantine label at REL, after the
# stub's labeled record (10:00, seq 1); the next label write is dated 12:00.
_release() {
  qf_ev "$REL" 2 2002 user unlabeled
  echo 2 > "$QB_DIR/seq"
  echo 2026-11-02T12:00:00Z > "$QB_DIR/clock"
}

_reason() { sed -n 3p "$DEVDOC/Issue-$1/QUARANTINE"; }

# _held <n> [<detail>]: Issue-<n>'s marker gives the reason `provenance` and,
# as its line 5, exactly `detail: <detail>`; with no <detail>, no detail line.
_held() {
  local f="$DEVDOC/Issue-$1/QUARANTINE" want=""
  if [ -n "${2:-}" ]; then want="detail: $2"; fi
  [ "$(_reason "$1")" = "reason provenance" ] || { echo "Issue-$1: $(_reason "$1")" >&2; return 1; }
  [ "$(sed -n 5p "$f")" = "$want" ] || { echo "Issue-$1 line 5: [$(sed -n 5p "$f")] want [$want]" >&2; return 1; }
}

# _printed <record>: the last run's stderr holds `trust: provenance <record>`
# and no other provenance line: the record is printed once.
_printed() {
  local got
  got="$(grep -F 'trust: provenance' <<<"$stderr" || true)"
  [ "$got" = "pull.sh: trust: provenance $1" ] \
    || { printf 'provenance on stderr: [%s]\nwant: [pull.sh: trust: provenance %s]\nstderr: %s\n' "$got" "$1" "$stderr" >&2; return 1; }
}

# _unprinted: the last run's stderr holds no provenance line.
_unprinted() {
  [[ "$stderr" != *"trust: provenance"* ]] || { echo "provenance on stderr: $stderr" >&2; return 1; }
}

# _log_records <n>: the provenance records in Issue-<n>'s checklist log, in order.
_log_records() { sed -n 's/^- .*  pull: trust: provenance //p' "$DEVDOC/Issue-$1/checklist.md"; }

# _logged <n> [<record>…]: Issue-<n>'s checklist log holds exactly these
# provenance records, in this order (none given: none logged).
_logged() {
  local n="$1" want=""
  shift
  if [ $# -gt 0 ]; then want="$(printf '%s\n' "$@")"; fi
  [ "$(_log_records "$n")" = "$want" ] \
    || { printf 'Issue-%s log: [%s]\nwant: [%s]\n' "$n" "$(_log_records "$n")" "$want" >&2; return 1; }
}

# _read_note <what>: the line a failed post-fetch read leaves (pull.sh's
# _pull_read_failed_note), with pull's prefix.
_read_note() {
  printf 'pull.sh: trust: the post-fetch read failed (%s); no comment is rendered and no release is honoured' "$1"
}

# _python_shim: a python3 first on PATH that logs each call's argv to
# $QB_DIR/python.calls and runs the real interpreter, except that a call of
# provenance.py exits 3, printing nothing, while $QB_DIR/provenance.fail exists.
_python_shim() {
  cat > "$STUB_BIN/python3" <<SHIM
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "\$QB_DIR/python.calls"
case " \$* " in
  *"/provenance.py "*) [ ! -e "\$QB_DIR/provenance.fail" ] || exit 3 ;;
esac
exec "$REAL_PYTHON3" "\$@"
SHIM
  chmod +x "$STUB_BIN/python3"
  hash -r
}

# _plugin_probe <lib> <function> <shell text>: a tmp copy of the plugin's
# scripts/ and templates/ in P2 whose <function> (of scripts/lib/<lib>.sh)
# runs <shell text> around the real one: the text is the new body, and calls
# the real function as _pp_orig "$@". Run "$P2/scripts/pull.sh".
_plugin_probe() {
  P2="$BATS_TEST_TMPDIR/plugin-probe"
  rm -rf "$P2"
  mkdir -p "$P2"
  cp -r "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/templates" "$P2/"
  {
    printf '\n'
    # shellcheck disable=SC2016  # shell text appended to the copy
    printf 'eval "_pp_orig() $(declare -f %s | tail -n +2)"\n' "$2"
    printf '%s() { %s; }\n' "$2" "$3"
  } >> "$P2/scripts/lib/$1.sh"
}

# ---- pass ----------------------------------------------------------------------

@test "pull: an approved issue passes and logs its provenance" {
  qf_empty_slot
  qf_policy separate
  _pull 9
  _rc 0
  [ "$output" = "pulled Issue-9" ]
  [ ! -e "$DEVDOC/Issue-9/QUARANTINE" ]
  _printed "$(_pass "$BASE")"
  _logged 9 "$(_pass "$BASE")"
  # Directly after the policy record, on stderr and in the log.
  [ "$(grep -A1 '^pull\.sh: trust: policy ' <<<"$stderr" | sed -n 2p)" = "pull.sh: trust: provenance $(_pass "$BASE")" ]
  [ "$(grep -A1 '  pull: trust: policy ' "$DEVDOC/Issue-9/checklist.md" | sed -n 2p | sed 's/^- .*  pull: //')" \
    = "trust: provenance $(_pass "$BASE")" ]
  # The decider reads what the post-fetch read staged: no backend call is its own.
  # The second state-exists is the claim label's; the two transitions are the
  # claim and on_draft_start, and the last events the claim's read-back (#719).
  [ "$(_seq)" = "whoami state-exists events state-exists issue-fields events events comment-records transition transition events " ]
  _empty_staging
  # Every pull decides: the re-pull prints its record once and logs one more.
  _pull 9
  _rc 0
  _printed "$(_pass "$BASE")"
  _logged 9 "$(_pass "$BASE")" "$(_pass "$BASE")"
}

@test "pull: the decider runs before the render, whatever the floor says" {
  qf_policy separate
  local at="$BATS_TEST_TMPDIR/at-render"
  _plugin_probe staging staging_render \
    "cp \"\$STAGE_DIR/provenance.record\" $(printf '%q' "$at") 2>/dev/null || true; _pp_orig \"\$@\""
  # The floor passes: the record was staged when the render began.
  _pull 9 "$P2/scripts/pull.sh"
  _rc 0
  [ "$(cat "$at")" = "$(_pass "$BASE")" ]
  _printed "$(_pass "$BASE")"
  # The floor quarantines: the decision was made all the same. It is a PASS,
  # so the quarantine's stderr holds no provenance line.
  rm -f "$at"
  _fresh
  qf_ticket '"## Workflow flags\ntier: oneshot"'
  _pull 10 "$P2/scripts/pull.sh"
  _rc quarantined-by-pull
  [ "$(_reason 10)" = "reason steering" ]
  [ "$(cat "$at")" = "$(_pass "$BASE")" ]
  _unprinted
}

# ---- quarantine ------------------------------------------------------------------

@test "pull: a failing approval quarantines with provenance and calls no screener" {
  qf_empty_slot
  qf_policy separate 'test_seams = true'
  qf_claude_stub
  _unapproved
  local st
  st="$(_sha "$STATE")"
  DEVAGENT_TEST_QUARANTINE=screen _pull 9
  _rc quarantined-by-pull
  # The marker alone.
  [ "$(ls -A "$DEVDOC/Issue-9")" = QUARANTINE ]
  _held 9 "provenance fail approval"
  [ "$(sed -n 2p "$DEVDOC/Issue-9/QUARANTINE")" = "key $KEY#9" ]
  [ "$(sed -n 4p "$DEVDOC/Issue-9/QUARANTINE")" = "event 2026-11-02T10:00:00Z 1" ]
  # No screener: the seam's token is not the reason, and nothing ran claude.
  [ ! -e "$QB_DIR/claude.calls" ]
  [ "$(_sha "$STATE")" = "$st" ]
  _empty_staging
  [ "$output" = "" ]
  [ "$(_seq)" = "whoami state-exists events state-exists issue-fields events events comment-records transition events " ]
  local want
  want="pull.sh: trust: provenance $NO_APPROVAL"$'\n'"$(quarantine_message "$KEY#9")"
  [ "$stderr" = "$want" ] || { diff <(echo "$stderr") <(echo "$want") >&2; return 1; }
  # Control: the seam is live. On an approved issue the same pull is its quarantine.
  _fresh
  qf_history approved
  DEVAGENT_TEST_QUARANTINE=screen _pull 10
  _rc quarantined-by-pull
  [ "$(_reason 10)" = "reason screen" ]
  [ ! -e "$QB_DIR/claude.calls" ]
}

@test "pull: an edit between the pre-fetch read and the fetch fails through the post-fetch read" {
  qf_empty_slot
  qf_policy separate
  _approved
  # Call 1 (the guard's pre-fetch read) sees the approved history; call 2 (the
  # post-fetch read) sees it and a body edit after the approval.
  cp "$QB_DIR/events.tsv" "$QB_DIR/events.2.tsv"
  printf '%s\t?\t3003\tuser\tedited-body\t\n' "$T20" >> "$QB_DIR/events.2.tsv"
  _pull 9
  _rc quarantined-by-pull
  _held 9 "provenance fail unedited"
  _printed "QUARANTINE fail approval=pass unedited=fail:body independence=pass reporter=off steering=pass via=label at=$A by=2002 cause=- mode=required"
  # Both reads ran; the third call is the label write's read-back.
  [ "$(cat "$QB_DIR/events.n")" = 3 ]
  # Control: the same two reads without the edit pass.
  rm -rf "$DEVDOC/Issue-9"
  _approved
  cp "$QB_DIR/events.tsv" "$QB_DIR/events.2.tsv"
  _pull 9
  _rc 0
  _printed "$(_pass "$A")"
  # The third call is the claim's read-back (#719).
  [ "$(cat "$QB_DIR/events.n")" = 3 ]
}

@test "pull: a tier label applied after approval quarantines with provenance" {
  # Listed in allowed_steering, so the floor passes it.
  qf_policy separate 'allowed_steering = ["tier:check-haiku"]'
  qf_ticket '' '[{"name": "bug"}, {"name": "tier:check-haiku"}]'
  _approved
  qf_rec "$T20" 8 3003 user labeled 'LA_t tier:check-haiku'
  _pull 9
  _rc quarantined-by-pull
  _held 9 "provenance fail steering"
  _printed "QUARANTINE fail approval=pass unedited=pass independence=pass reporter=off steering=fail via=label at=$A by=2002 cause=- mode=required"
  # Nothing steered: the marker alone.
  [ "$(ls -A "$DEVDOC/Issue-9")" = QUARANTINE ]
  # Applied before the approval, it passes and steers.
  rm -rf "$DEVDOC/Issue-9"
  _unapproved
  qf_rec "$T05" 6 3003 user labeled 'LA_t tier:check-haiku'
  qf_rec "$A" 7 2002 user labeled 'LA_ready ready'
  _pull 9
  _rc 0
  _printed "$(_pass "$A")"
  [ "$(cat "$DEVDOC/Issue-9/.devagent-step-models")" = "checking: haiku" ]
}

@test "pull: a revoked approval on unchanged text re-quarantines on re-pull" {
  qf_policy separate
  _pull 7
  _rc 0
  _printed "$(_pass "$BASE")"
  local md sow
  md="$(_sha "$DEVDOC/Issue-7/issue.md")"
  sow="$(_sha "$DEVDOC/Issue-7/sow_hash")"
  grep -qE '^active_issue *= *"Issue-7"' "$STATE"
  # The approver takes the approval label off; the text does not change.
  qf_rec "$LATER" 990002 2002 user unlabeled 'LA_ready ready'
  _pull 7
  _rc quarantined-by-pull
  _held 7 "provenance fail approval"
  _printed "$NO_APPROVAL"
  # In work: the files stay as they were, and the shared slot is cleared.
  [ "$(_sha "$DEVDOC/Issue-7/issue.md")" = "$md" ]
  [ "$(_sha "$DEVDOC/Issue-7/sow_hash")" = "$sow" ]
  [ -f "$DEVDOC/Issue-7/checklist.md" ]
  run grep -cE '^active_issue *=' "$STATE"
  [ "$output" = 0 ]
}

@test "pull: an in-work provenance quarantine logs its record" {
  qf_policy separate
  _unapproved
  _pull 7
  _rc quarantined-by-pull
  _held 7 "provenance fail approval"
  _printed "$NO_APPROVAL"
  _logged 7 "$NO_APPROVAL"
  # Pre-work there is no checklist to log to: the marker's detail is the
  # trace, and the record is printed all the same.
  _unapproved
  _pull 9
  _rc quarantined-by-pull
  [ "$(ls -A "$DEVDOC/Issue-9")" = QUARANTINE ]
  _held 9 "provenance fail approval"
  _printed "$NO_APPROVAL"
  # A log that cannot be written does not stop the quarantine: a checklist
  # with no `## Log` section (log_append dies on one).
  _unapproved
  sed -i '/^## Log$/d' "$DEVDOC/Issue-8/checklist.md"
  _pull 8
  _rc quarantined-by-pull
  _held 8 "provenance fail approval"
  _printed "$NO_APPROVAL"
  _logged 8
  # The label write landed and was read back.
  [ "$(sed -n 4p "$DEVDOC/Issue-8/QUARANTINE")" = "event 2026-11-02T10:00:00Z 1" ]
}

@test "pull: a release by an approver ends a provenance quarantine" {
  qf_policy separate
  _unapproved
  _pull 9
  _rc quarantined-by-pull
  _held 9 "provenance fail approval"
  _release
  _pull 9
  _rc 0
  [ "$output" = "pulled Issue-9" ]
  [ ! -e "$DEVDOC/Issue-9/QUARANTINE" ]
  [ -f "$DEVDOC/Issue-9/issue.md" ]
  # The release is the approval, at its own time.
  _printed "$(_pass "$REL" release)"
  _logged 9 "$(_pass "$REL" release)"
}

@test "pull: an approver comment after approval quarantines until an approver releases" {
  qf_policy separate
  local rec md old new again=2026-11-02T09:22:00Z
  # Issue-7 is in work and its plan is drafted (`draft` at [x]); approved at A.
  _approved
  _pull 7
  _rc 0
  _printed "$(_pass "$A")"
  md="$(_sha "$DEVDOC/Issue-7/issue.md")"
  old="$(cat "$DEVDOC/Issue-7/sow_hash")"
  # The approver (2002) comments after the approval: the statement of work
  # is no longer the one approved.
  qf_crec 501 2002 "$T20" "" 'Approver clarification.'
  _pull 7
  _rc quarantined-by-pull
  _held 7 "provenance fail unedited"
  rec="QUARANTINE fail approval=pass unedited=fail:comment-new independence=pass reporter=off steering=pass via=label at=$A by=2002 cause=- mode=required"
  _printed "$rec"
  # No revision yet: the text, the baseline and the checklist's one block stay.
  [ "$(_sha "$DEVDOC/Issue-7/issue.md")" = "$md" ]
  [ "$(cat "$DEVDOC/Issue-7/sow_hash")" = "$old" ]
  [ "$(grep -c '^## Revision ' "$DEVDOC/Issue-7/checklist.md")" = 1 ]
  [ ! -e "$DEVDOC/Issue-7/revisions" ]
  # The approver releases: an approval, at its own time, of the text as it
  # now reads. That pull passes and runs the in-work release.
  _release
  _pull 7
  _rc 0
  [ "$output" = "pulled Issue-7" ]
  [ ! -e "$DEVDOC/Issue-7/QUARANTINE" ]
  _printed "$(_pass "$REL" release)"
  _logged 7 "$(_pass "$A")" "$rec" "$(_pass "$REL" release)"
  grep -qxF 'revise: advanced to revision 2 (0 comments pending)' <<<"$stderr"
  [ "$(grep -c '^## Revision 2$' "$DEVDOC/Issue-7/checklist.md")" = 1 ]
  new="$(cat "$DEVDOC/Issue-7/sow_hash")"
  [ "$new" != "$old" ]
  [ "$(cat "$DEVDOC/Issue-7/revisions/r1/comments.md")" = "statement of work changed since the plan (sow_hash $old -> $new)" ]
  grep -qxF 'Approver clarification.' "$DEVDOC/Issue-7/issue.md"
  # Control: the same comment on Issue-8 (parked, `draft` at [x]), whose
  # approver takes the approval label off and puts it back before the next
  # pull. The comment now comes before the approval: no quarantine, and
  # that pull opens the revision.
  _approved
  _pull 8
  _rc 0
  _printed "$(_pass "$A")"
  qf_crec 501 2002 "$T20" "" 'Approver clarification.'
  qf_rec 2026-11-02T09:21:00Z 8 2002 user unlabeled 'LA_ready ready'
  qf_rec "$again" 9 2002 user labeled 'LA_ready ready'
  _pull 8
  _rc 0
  [ ! -e "$DEVDOC/Issue-8/QUARANTINE" ]
  _printed "$(_pass "$again")"
  _logged 8 "$(_pass "$A")" "$(_pass "$again")"
  grep -qxF 'revise: advanced to revision 2 (0 comments pending)' <<<"$stderr"
  [ "$(grep -c '^## Revision 2$' "$DEVDOC/Issue-8/checklist.md")" = 1 ]
}

@test "pull: the human PASS never waives provenance" {
  qf_policy separate
  qf_ticket '"## Workflow flags\ntier: oneshot"'
  # The approver (2002) is the issue's creator.
  _unapproved 2002
  _pull 9
  _rc quarantined-by-pull
  # The floor comes first: its token. The decider ran all the same, and its
  # own verdict is printed whichever source gave the token.
  [ "$(_reason 9)" = "reason steering" ]
  [ "$(sed -n 5p "$DEVDOC/Issue-9/QUARANTINE")" = "" ]
  _printed "$NO_APPROVAL"
  _release
  _pull 9
  _rc quarantined-by-pull
  # The human PASS holds: the floor waives its steering check. The release
  # counts as the approval, and its approver is not independent of the text.
  grep -qxF "pull.sh: floor: steering: $WAIVED" <<<"$stderr"
  [[ "$stderr" != *"not honoured"* ]]
  _held 9 "provenance fail independence"
  [ "$(sed -n 4p "$DEVDOC/Issue-9/QUARANTINE")" = "event 2026-11-02T12:00:00Z 3" ]
  _printed "QUARANTINE fail approval=pass unedited=pass independence=fail reporter=off steering=pass via=release at=$REL by=2002 cause=- mode=required"
  # Control: the same ticket and release, the issue created by an outsider, passes.
  rm -rf "$DEVDOC/Issue-9"
  _unapproved
  _pull 9
  _rc quarantined-by-pull
  [ "$(_reason 9)" = "reason steering" ]
  _release
  _pull 9
  _rc 0
  grep -qxF "pull.sh: floor: steering: $WAIVED" <<<"$stderr"
  _printed "$(_pass "$REL" release)"
}

@test "pull: a seam provenance quarantine prints no provenance record" {
  qf_policy separate 'test_seams = true'
  # The decider passes (the approved history); the token is the seam's.
  DEVAGENT_TEST_QUARANTINE=provenance _pull 9
  _rc quarantined-by-pull
  _held 9
  [ "$stderr" = "$(quarantine_message "$KEY#9")" ] \
    || { diff <(echo "$stderr") <(quarantine_message "$KEY#9") >&2; return 1; }
  # In work too: nothing on stderr, nothing in the log.
  _fresh
  DEVAGENT_TEST_QUARANTINE=provenance _pull 7
  _rc quarantined-by-pull
  _held 7
  [ "$stderr" = "$(quarantine_message "$KEY#7")" ]
  _logged 7
  # Control: without the seam the same pull passes, and prints its PASS record.
  _fresh
  _pull 10
  _rc 0
  _printed "$(_pass "$BASE")"
}

@test "pull: the marker's detail is the decider's own, cause included" {
  qf_empty_slot
  qf_policy separate
  local probe="$BATS_TEST_TMPDIR/detail" leg want
  _plugin_probe provenance provenance_decide \
    "local rc=0; _pp_orig || rc=\$?; printf '%s\\n' \"\$QUARANTINE_PROVENANCE_DETAIL\" > $(printf '%q' "$probe"); return \"\$rc\""
  for leg in "fail approval" "unknown approval read" "unknown independence coverage" "unknown approval created"; do
    rm -rf "$DEVDOC/Issue-9" "$probe"
    qf_history approved
    _fresh
    qf_policy separate
    case "$leg" in
      "fail approval") _unapproved ;;
      "unknown approval read") echo 5 > "$QB_DIR/events.2.rc" ;;
      "unknown independence coverage")
        qf_kinds created full edited-title full edited-body actor-unknown edited-comment full \
          deleted-comment detail-unknown labeled full unlabeled full commented full ;;
      "unknown approval created")
        # The approval label is there, but the post-fetch read (call 2)
        # holds no `created` record: it cannot be judged. The guard's own
        # read (call 1) holds one, or it would stop the pull (#1048).
        qf_history none
        qf_rec "$A" 7 2002 user labeled 'LA_ready ready'
        mv "$QB_DIR/events.tsv" "$QB_DIR/events.2.tsv"
        qf_rec 2026-01-01T00:00:00Z '?' 3003 user created ;;
    esac
    want="provenance $leg"
    _pull 9 "$P2/scripts/pull.sh"
    _rc quarantined-by-pull
    # What the decider left ...
    [ "$(cat "$probe")" = "$want" ] || { echo "$leg: decider left [$(cat "$probe")]" >&2; return 1; }
    # ... is the marker's line 5, byte for byte ...
    _held 9 "$(cat "$probe")" || { echo "$leg: marker" >&2; return 1; }
    # ... and the marker's reader takes it back.
    run bash -c 'for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
      quarantine_marker_read "$1"; printf "%s\n" "$QM_REASON" "$QM_DETAIL"' _ "$DEVDOC/Issue-9"
    [ "$output" = "provenance"$'\n'"$want" ] || { echo "$leg: read back [$output]" >&2; return 1; }
  done
}

# ---- unknown, and a failed post-fetch read ------------------------------------------

@test "pull: kinds without a full edited-body is unknown and quarantines" {
  qf_policy separate
  qf_kinds created full edited-title full edited-body actor-unknown edited-comment full \
    deleted-comment detail-unknown labeled full unlabeled full commented full
  _pull 9
  _rc quarantined-by-pull
  _held 9 "provenance unknown independence coverage"
  _printed "QUARANTINE unknown approval=pass unedited=pass independence=unknown reporter=off steering=pass via=label at=$BASE by=2002 cause=coverage mode=required"
  # Under provenance = "optional" the unknown falls back to the trusted
  # reporter (3003 created the issue): it passes, and says how.
  _fresh
  qf_kinds created full edited-title full edited-body actor-unknown edited-comment full \
    deleted-comment detail-unknown labeled full unlabeled full commented full
  qf_policy separate "${QF_OPTIONAL[@]}"
  local rec="PASS unknown approval=pass unedited=pass independence=unknown reporter=pass steering=pass via=label at=$BASE by=2002 cause=coverage mode=optional fallback=reporter"
  _pull 10
  _rc 0
  _printed "$rec"
  _logged 10 "$rec"
}

@test "pull: a failing post-fetch events read quarantines" {
  qf_empty_slot
  qf_policy separate
  # The guard's read is the stub's first plain events call; pull's own is the second.
  echo 5 > "$QB_DIR/events.2.rc"
  _pull 9
  _rc quarantined-by-pull
  [ "$(ls -A "$DEVDOC/Issue-9")" = QUARANTINE ]
  _held 9 "provenance unknown approval read"
  _printed "$NO_EVENTS"
  [ "$output" = "" ]
  _empty_staging
  # Control: the same pull with the read working passes.
  _fresh
  _pull 10
  _rc 0
  _printed "$(_pass "$BASE")"
}

@test "pull: a failed events read quarantines under optional too" {
  qf_empty_slot
  # No records, so no reporter to fall back to: the reporter rule is unknown.
  qf_policy separate "${QF_OPTIONAL[@]}"
  echo 5 > "$QB_DIR/events.2.rc"
  _pull 9
  _rc quarantined-by-pull
  _held 9 "provenance unknown approval read"
  _printed "QUARANTINE unknown approval=unknown unedited=na independence=na reporter=unknown steering=na via=- at=- by=- cause=read mode=optional fallback=reporter"
  # #953's continue path stays: with `events` read and a trusted reporter, a
  # failed comment read passes, and main says what it cost, once.
  _fresh
  qf_crec 501 2002 2026-11-01T09:00:00Z "" 'SENTINEL-approver'
  echo 3 > "$QB_DIR/crecs.rc"
  local rec="PASS unknown approval=pass unedited=unknown independence=pass reporter=pass steering=pass via=label at=$BASE by=2002 cause=read mode=optional fallback=reporter"
  _pull 10
  _rc 0
  _printed "$rec"
  _logged 10 "$rec"
  # (sow_baseline's rule 0 has a line of its own about the failed read.)
  [ "$(grep -cF 'no comment is rendered' <<<"$stderr")" -eq 1 ]
  grep -qxF "$(_read_note "comment-records exit 3")" <<<"$stderr"
  grep -qx '## Comments (?)' "$DEVDOC/Issue-10/issue.md"
  run grep -c 'SENTINEL' "$DEVDOC/Issue-10/issue.md"
  [ "$output" = 0 ]
  # The fallback is the reporter's: with none trusted, the same read quarantines.
  _fresh
  echo 3 > "$QB_DIR/crecs.rc"
  qf_policy separate 'provenance = "optional"'
  _pull 11
  _rc quarantined-by-pull
  _held 11 "provenance unknown unedited read"
  _printed "QUARANTINE unknown approval=pass unedited=unknown independence=pass reporter=fail steering=pass via=label at=$BASE by=2002 cause=read mode=optional fallback=reporter"
}

@test "pull: a failing kinds read quarantines" {
  qf_policy separate
  echo 4 > "$QB_DIR/kinds.rc"
  _pull 9
  _rc quarantined-by-pull
  [ "$(ls -A "$DEVDOC/Issue-9")" = QUARANTINE ]
  _held 9 "provenance unknown approval read"
  # The events were read: the approval they show is named, and judged unknown.
  _printed "QUARANTINE unknown approval=unknown unedited=unknown independence=unknown reporter=off steering=unknown via=label at=$BASE by=2002 cause=read mode=required"
  # Control: the same pull with the table read passes.
  _fresh
  _pull 10
  _rc 0
  _printed "$(_pass "$BASE")"
}

@test "pull: a failed read that quarantines names the failed verb" {
  qf_empty_slot
  qf_policy separate
  local leg what rule
  for leg in events kinds comment-records malformed; do
    _fresh
    rm -rf "$DEVDOC/Issue-9"
    # <what> failed, and the first rule it leaves unknown.
    case "$leg" in
      events) echo 5 > "$QB_DIR/events.2.rc"; what="events exit 5" rule=approval ;;
      kinds) echo 4 > "$QB_DIR/kinds.rc"; what="events-kinds exit 4" rule=approval ;;
      comment-records) echo 3 > "$QB_DIR/crecs.rc"; what="comment-records exit 3" rule=unedited ;;
      malformed) printf 'not\ta\trecord\n' > "$QB_DIR/crecs.tsv"; what="comment-records output malformed" rule=unedited ;;
    esac
    _pull 9
    _rc quarantined-by-pull || { echo "$leg" >&2; return 1; }
    _held 9 "provenance unknown $rule read" || { echo "$leg" >&2; return 1; }
    # Once, after the record and before the refusal.
    [ "$(grep -cF 'no comment is rendered' <<<"$stderr")" -eq 1 ] || { echo "$leg: $stderr" >&2; return 1; }
    [[ "$(sed -n 1p <<<"$stderr")" == "pull.sh: trust: provenance QUARANTINE unknown "*" cause=read mode=required" ]] \
      || { echo "$leg: line 1: $stderr" >&2; return 1; }
    [ "$(sed -n 2p <<<"$stderr")" = "$(_read_note "$what")" ] || { echo "$leg: line 2: $stderr" >&2; return 1; }
    [ "$(sed -n '3,$p' <<<"$stderr")" = "$(quarantine_message "$KEY#9")" ] || { echo "$leg: the rest: $stderr" >&2; return 1; }
  done
  # Control: a provenance quarantine over a working read prints no such line.
  rm -rf "$DEVDOC/Issue-9"
  _unapproved
  _pull 9
  _rc quarantined-by-pull
  _held 9 "provenance fail approval"
  [[ "$stderr" != *"post-fetch read failed"* ]]
}

# ---- could not run, and out of scope ------------------------------------------------

@test "pull: a decider that cannot run writes nothing" {
  qf_policy separate
  _python_shim
  : > "$QB_DIR/provenance.fail"
  local st
  st="$(_sha "$STATE")"
  _pull 9
  [ "$status" -eq 1 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ "$stderr" = "pull.sh: the provenance of acme/widgets#9 could not be decided (exit 1); nothing was written" ]
  [ "$output" = "" ]
  # No marker, no issue dir, no label write.
  [ ! -e "$DEVDOC/Issue-9" ]
  run grep -c '^transition' "$QB_DIR/calls"
  [ "$output" = 0 ]
  _empty_staging
  [ "$(_sha "$STATE")" = "$st" ]
  # In work: the issue's files are left as they were.
  cp -r "$DEVDOC/Issue-7" "$BATS_TEST_TMPDIR/before"
  _pull 7
  [ "$status" -eq 1 ]
  [ "$stderr" = "pull.sh: the provenance of acme/widgets#7 could not be decided (exit 1); nothing was written" ]
  diff -r "$BATS_TEST_TMPDIR/before" "$DEVDOC/Issue-7"
  [ "$(_sha "$STATE")" = "$st" ]
  # Control: the same shim, not failing: the pull passes, and the decider
  # went through it, once for the actors and once for the fold.
  rm "$QB_DIR/provenance.fail" "$QB_DIR/python.calls"
  _pull 9
  _rc 0
  [ "$(grep -c '/provenance\.py actors ' "$QB_DIR/python.calls")" -eq 1 ]
  [ "$(grep -c '/provenance\.py decide ' "$QB_DIR/python.calls")" -eq 1 ]
  _printed "$(_pass "$BASE")"
}

# Preservation pin: green before pull called the decider (Task 2's validation).
@test "pull: a policy with no approval refuses before any backend call" {
  TRUST_FIXTURE_NO_APPROVAL=1 qf_policy separate
  run grep -c 'approval' "$POLICY"
  [ "$output" = 0 ]
  _pull 9
  _rc host
  [[ "$stderr" == *"approval must be set"* ]]
  [ "$output" = "" ]
  # The stub's call log (the backend stub's and the gh-stub's) is empty.
  [ ! -s "$QB_DIR/calls" ]
  [ ! -e "$DEVDOC/Issue-9" ]
  # Control: with the approval line the same pull makes its calls and passes.
  qf_policy separate
  _pull 9
  _rc 0
  [ -s "$QB_DIR/calls" ]
}

# Preservation pin: green before pull called the decider.
@test "pull: with trust off nothing new runs" {
  _python_shim
  [ ! -e "$POLICY" ]
  _pull 9
  _rc 0
  [ "$output" = "pulled Issue-9" ]
  # The shim is live (pull ran python), and saw no call of the fold. The
  # script's name, not the bare word: a checkout path may hold that.
  [ -s "$QB_DIR/python.calls" ]
  run grep -c 'provenance\.py' "$QB_DIR/python.calls"
  [ "$output" = 0 ]
  _unprinted
  _logged 9
  # Control: a call of the fold through the same PATH is logged as one (under
  # a policy, pull's are counted in `a decider that cannot run writes nothing`).
  python3 -I -X utf8 "$PLUGIN_ROOT/scripts/lib/provenance.py" grammar > /dev/null
  [ "$(grep -c '/provenance\.py grammar' "$QB_DIR/python.calls")" -eq 1 ]
}
