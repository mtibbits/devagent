#!/usr/bin/env bats
# #714 Task 6: pull and quarantine — the pre-fetch guard (exit 7), the
# pre-work quarantine (exit 6), the read-back, and release by a trusted
# approver (pre-work: an ordinary first pull; in-work: context restored).

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

setup() {
  qf_project
  STATE="$DA_HOME/state/wid.toml"
  PULL="$PLUGIN_ROOT/scripts/pull.sh"
  unset DEVAGENT_TEST_QUARANTINE
}

teardown() { teardown_tmp_devagent_home; }

_sha() { sha256sum "$1" | cut -d' ' -f1; }

# _seq: the call log as verbs, the gh-stub's issue view (pull's issue-fields read) as `issue-fields`.
_seq() {
  sed -E 's/^\[issue\] \[view\].*/issue-fields/' "$QB_DIR/calls" | cut -d' ' -f1 | tr '\n' ' '
}

# _mark <dir> <time> <seq>: a marker as an earlier quarantine wrote it.
_mark() {
  mkdir -p "$1"
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#%s\nreason screen\nevent %s %s\n' \
    "${1##*-}" "$2" "$3" > "$1/QUARANTINE"
}

# _guard [<issue>]: an entry point in miniature (trust check, then the guard),
# as next.sh will be once Task 7 wires it.
_guard() {
  run --separate-stderr bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    trust_entry_check "next" wid
    quarantine_guard "next" wid "${1:-}"
    echo PROCEED' _ "$@"
}

@test "pull AC1: pre-work → only QUARANTINE on disk, rc 6, state sha unchanged, stub call log exactly: whoami, events, state-exists, events, state-exists, issue-fields, events, events, comment-records, transition, events" {
  qf_policy separate 'test_seams = true'
  local st
  st="$(_sha "$STATE")"
  DEVAGENT_TEST_QUARANTINE=operator run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 6 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ "$(ls -A "$DEVDOC/Issue-9")" = QUARANTINE ]
  [ "$(_sha "$STATE")" = "$st" ]
  [ "$(_seq)" = "whoami events state-exists events state-exists issue-fields events events comment-records transition events " ]
  [ "$(sed -n 2,4p "$DEVDOC/Issue-9/QUARANTINE")" = "key github:github.com/acme/widgets#9
reason operator
event 2026-11-02T10:00:00Z 1" ]
  [ "$output" = "" ]
  [ "$stderr" = "$(bash -c 'source "$PLUGIN_ROOT/scripts/lib/refusals.sh"; quarantine_message github:github.com/acme/widgets#9')" ]
}

@test "pull AC1: no sentinel in marker, stdout or stderr" {
  qf_policy separate 'test_seams = true'
  export GH_STUB_BODY_JSON='"SENTINEL-TITLE-7f3a\n\nSENTINEL-BODY-9c1e"'
  # Under a policy the comment is a comment record (#953).
  qf_crec 501 SENTINEL-TITLE-7f3a 2026-05-12T00:00:00Z "" SENTINEL-BODY-9c1e
  qf_crecs_probe "$BATS_TEST_TMPDIR/crecs.probe"
  DEVAGENT_TEST_QUARANTINE=operator run --separate-stderr "$QF_P2/scripts/pull.sh" wid origin 9
  [ "$status" -eq 6 ]
  # Non-vacuity: the comment reached the staged records.
  grep -q 'SENTINEL-BODY-9c1e' "$BATS_TEST_TMPDIR/crecs.probe"
  [[ "$output$stderr" != *SENTINEL* ]]
  run grep -rl SENTINEL "$DEVDOC" "$DA_HOME"
  [ "$status" -eq 1 ]
}

@test "pull AC2: deleted marker → recreated" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  rm -f "$DEVDOC/Issue-7/QUARANTINE"
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 7 ]
  [ "$(sed -n 3,4p "$DEVDOC/Issue-7/QUARANTINE")" = "reason tracker
event 2026-11-02T10:00:00Z 5" ]
  run grep -c '^\[issue\] \[view\]' "$QB_DIR/calls"
  [ "$output" = 0 ]
}

@test "pull AC2: deleted dir → only the marker" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  rm -rf "$DEVDOC/Issue-7"
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 7 ]
  [ "$(ls -A "$DEVDOC/Issue-7")" = QUARANTINE ]
}

@test "pull AC2: fresh DA_HOME, same user policy → marker created" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  local cfg
  cfg="$(cat "$DA_HOME/config.toml")"
  teardown_tmp_devagent_home
  setup_tmp_devagent_home
  DEVDOC="$BATS_TEST_TMPDIR/devDoc2/wid"
  printf '%s\n' "$cfg" | sed "s|$BATS_TEST_TMPDIR/devDoc/wid|$DEVDOC|" > "$DA_HOME/config.toml"
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 7 ]
  [ "$(ls -A "$DEVDOC/Issue-7")" = QUARANTINE ]
  [ ! -e "$DA_HOME/state/wid.toml" ] || ! grep -q Issue-7 "$DA_HOME/state/wid.toml"
}

@test "pull AC2: trust off + marker → no backend call" {
  _mark "$DEVDOC/Issue-7" 2026-11-02T10:00:00Z 5
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 7 ]
  [ ! -s "$QB_DIR/calls" ]
  [[ "$stderr" == "QUARANTINED: github:github.com/acme/widgets#7 is held for human review."* ]]
}

@test "pull AC3: removal by worker 1001 (separate) → one re-apply, rc 7" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 6 1001 user unlabeled
  echo 6 > "$QB_DIR/seq"
  echo 2026-11-02T12:00:00Z > "$QB_DIR/clock"
  _mark "$DEVDOC/Issue-7" 2026-11-02T10:00:00Z 5
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 7 ]
  [ "$(grep -c '^transition ' "$QB_DIR/calls")" -eq 1 ]
  [ "$(sed -n 4p "$DEVDOC/Issue-7/QUARANTINE")" = "event 2026-11-02T12:00:00Z 7" ]
}

@test "pull: read-back miss → event <write time> ?; next pull re-applies, rc 7" {
  qf_policy separate 'test_seams = true'
  touch "$QB_DIR/transition.silent"
  DEVAGENT_TEST_QUARANTINE=operator run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 6 ]
  [[ "$(sed -n 4p "$DEVDOC/Issue-9/QUARANTINE")" =~ ^event\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\ \?$ ]]
  rm -f "$QB_DIR/transition.silent"
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 7 ]
  [ "$(grep -c '^transition ' "$QB_DIR/calls")" -eq 2 ]
  [ "$(sed -n 3,4p "$DEVDOC/Issue-9/QUARANTINE")" = "reason operator
event 2026-11-02T10:00:00Z 1" ]
}

@test "pull: a release after a missed read-back is honoured, not re-applied (final review #3)" {
  qf_policy separate 'test_seams = true'
  touch "$QB_DIR/transition.silent"
  DEVAGENT_TEST_QUARANTINE=operator run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 6 ]
  # the write landed; the tracker shows it only now, then the approver's removal
  local now later
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  later="$(date -u -d '+1 minute' +%Y-%m-%dT%H:%M:%SZ)"
  qf_ev "$now" 41 1001 user labeled
  qf_ev "$later" 42 2002 user unlabeled
  rm -f "$QB_DIR/transition.silent"
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(grep -c '^transition .* quarantine ' "$QB_DIR/calls")" -eq 1 ]
  [ ! -e "$DEVDOC/Issue-9/QUARANTINE" ]
}

@test "pull: a quarantine older than the write is not taken for it" {
  qf_policy separate 'test_seams = true'
  # an earlier quarantine, released long before this pull's write
  qf_ev 2026-01-01T10:00:00Z 3 1001 user labeled
  qf_ev 2026-01-01T11:00:00Z 4 2002 user unlabeled
  touch "$QB_DIR/transition.silent"
  DEVAGENT_TEST_QUARANTINE=operator run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 6 ]
  rm -f "$QB_DIR/transition.silent"
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 7 ]
  [ "$(grep -c '^transition ' "$QB_DIR/calls")" -eq 2 ]
}

@test "pull: label missing → rc 9, nothing written" {
  qf_policy separate
  echo 4 > "$QB_DIR/label.rc"
  local st
  st="$(_sha "$STATE")"
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 9 ]
  [[ "$stderr" == *"the quarantine label devagent:quarantine is not on acme/widgets"* ]]
  [ ! -e "$DEVDOC/Issue-9" ]
  [ "$(_sha "$STATE")" = "$st" ]
}

# _label_check <label.rc> <want rc> <text>: with the label check exiting
# <label.rc>, the pull exits <want rc>, says <text> and writes nothing.
_label_check() {
  local st
  st="$(_sha "$STATE")"
  echo "$1" > "$QB_DIR/label.rc"
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq "$2" ] || { echo "label.rc=$1: rc=$status stderr=$stderr" >&2; return 1; }
  [[ "$stderr" == *"$3"* ]] || { echo "label.rc=$1: $stderr" >&2; return 1; }
  [ ! -e "$DEVDOC/Issue-9" ] && [ "$(_sha "$STATE")" = "$st" ] || { echo "label.rc=$1: wrote" >&2; return 1; }
}

@test "pull: a backend with no state-exists → rc 9 naming state-exists, nothing written (#1048)" {
  qf_policy separate
  local rc
  for rc in 78 2; do
    _label_check "$rc" 9 "the github backend has no state-exists verb (exit $rc)"
  done
}

@test "pull: a state-exists that could not run → rc 10 naming state-exists, not events (#1048)" {
  qf_policy separate
  local rc
  for rc in 1 3; do
    _label_check "$rc" 10 "state-exists for the trust policy label $QF_LABEL on acme/widgets could not run (exit $rc)"
    [[ "$stderr" != *"events for"* ]] || { echo "$stderr" >&2; return 1; }
  done
}

@test "pull: approver release, pre-work → marker gone, checklist scaffolded, rc 0" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  _mark "$DEVDOC/Issue-9" 2026-11-02T10:00:00Z 5
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ ! -e "$DEVDOC/Issue-9/QUARANTINE" ]
  [ -f "$DEVDOC/Issue-9/checklist.md" ]
  grep -qE '^active_issue *= *"Issue-9"' "$STATE"
}

@test "pull: a release after a failed re-apply is honoured with no second re-apply (#1048)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 1001 user unlabeled
  echo 4 > "$QB_DIR/transition.quarantine.rc"
  _guard
  [ "$status" -eq 11 ]
  # The approver quarantines again and then releases, all before a write lands.
  qf_ev 2026-11-02T12:00:00Z 10 2002 user labeled
  qf_ev 2026-11-02T13:00:00Z 11 2002 user unlabeled
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ ! -e "$DEVDOC/Issue-7/QUARANTINE" ]
  [ "$(grep -c '^transition .* quarantine ' "$QB_DIR/calls")" -eq 1 ]
}

@test "pull: a failed re-apply over an unconfirmed release never confirms it (#1048)" {
  qf_policy separate
  # The marker is newer than the tracker's latest quarantine, so its release
  # is not the marker's. A failed write must not turn it into one.
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  _mark "$DEVDOC/Issue-7" 2026-11-02T12:00:00Z 12
  echo 4 > "$QB_DIR/transition.rc"
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 7 ] || { echo "first: rc=$status stderr=$stderr" >&2; return 1; }
  [ "$(sed -n 4p "$DEVDOC/Issue-7/QUARANTINE")" = "event ? ?" ]
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 7 ] || { echo "second: rc=$status stderr=$stderr" >&2; return 1; }
  [ "$(grep -c '^transition ' "$QB_DIR/calls")" -eq 2 ]
}

@test "pull: a failed label write at quarantine warns after the message (#1048)" {
  qf_policy separate 'test_seams = true'
  echo 4 > "$QB_DIR/transition.rc"
  DEVAGENT_TEST_QUARANTINE=operator run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 6 ]
  [ "$(head -n 5 <<<"$stderr")" = "$(bash -c 'source "$PLUGIN_ROOT/scripts/lib/refusals.sh"; quarantine_message github:github.com/acme/widgets#9')" ] \
    || { echo "message not first: $stderr" >&2; return 1; }
  [ "$(wc -l <<<"$stderr")" -eq 6 ] || { echo "want 6 lines: $stderr" >&2; return 1; }
  [[ "$(sed -n 6p <<<"$stderr")" == *"the quarantine label could not be applied on acme/widgets#9"* ]]
  [ "$(sed -n 4p "$DEVDOC/Issue-9/QUARANTINE")" = "event ? ?" ]
}

@test "pull AC in-work release: same row, [context.Issue-7] restored, not parked" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  local rows
  rows="$(grep '^- \[' "$DEVDOC/Issue-7/checklist.md")"
  _guard
  [ "$status" -eq 11 ]
  run grep -E '^active_issue *=' "$STATE"
  [ "$status" -eq 1 ]
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ ! -e "$DEVDOC/Issue-7/QUARANTINE" ]
  grep -qE '^active_issue *= *"Issue-7"' "$STATE"
  grep -qE '^branch *= *"feat/7-widgets"' "$STATE"
  run grep -E '^\[context\.Issue-7\]' "$STATE"
  [ "$status" -eq 1 ]
  # Not parked (#1155: [pulled] names it, so read the [parked] key, not any line).
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" parked.Issue-7
  [ "$status" -eq 1 ]
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$STATE" pulled.Issue-7 >/dev/null
  grep -qE '^Issue-8 *= *true' "$STATE"
  [ "$(grep '^- \[' "$DEVDOC/Issue-7/checklist.md")" = "$rows" ]
  [ "$(_resumed)" -eq 0 ]   # never parked, so no un-park is logged (#1048)
}

# _parked_release [guard]: park Issue-7 with park.sh, quarantine it while it is
# parked (through the guard, or by its marker alone), then release it on the
# tracker. ROWS is its step rows as park left them.
_parked_release() {
  "$PLUGIN_ROOT/scripts/park.sh" wid Issue-7 >/dev/null 2>&1
  ROWS="$(grep '^- \[' "$DEVDOC/Issue-7/checklist.md")"
  [ "$(grep -c '^- \[P\]' <<<"$ROWS")" -eq 1 ] || { echo "park marked: $ROWS" >&2; return 1; }
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  if [ "${1:-}" = guard ]; then
    _guard Issue-7
    [ "$status" -eq 11 ] || { echo "guard rc=$status stderr=$stderr" >&2; return 1; }
  else
    _mark "$DEVDOC/Issue-7" 2026-11-02T10:00:00Z 5
  fi
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
}

# _resumed: how often the checklist logs an un-park, which closes the milestones
# report's parked span.
_resumed() { grep -c ' resume: issue resumed$' "$DEVDOC/Issue-7/checklist.md"; }

# _plugin_copy: a copy of the plugin to plant a failure in, at $P2.
_plugin_copy() {
  P2="$BATS_TEST_TMPDIR/plugin"
  mkdir -p "$P2"
  cp -r "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/templates" "$P2/"
}

# _row <name>: the glyph of that row in Issue-7's active revision block.
_row() {
  ( source "$PLUGIN_ROOT/scripts/lib/io.sh"; source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
    checklist_active_step_state_by_name "$DEVDOC/Issue-7/checklist.md" "$1" )
}

@test "pull: releasing a parked issue returns its [P] row to [~] (#1048)" {
  qf_policy separate
  local want
  _parked_release guard
  qf_get parked.Issue-7 >/dev/null
  qf_get context.Issue-7.branch >/dev/null
  [[ "$ROWS" == *"- [P] 4. scope"* ]]
  want="${ROWS/- \[P\] 4. scope/- [~] 4. scope}"
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ "$(grep '^- \[' "$DEVDOC/Issue-7/checklist.md")" = "$want" ] || { cat "$DEVDOC/Issue-7/checklist.md" >&2; return 1; }
  [ "$(_resumed)" -eq 1 ]
  # The state of an in-work release, as in the test above.
  [ ! -e "$DEVDOC/Issue-7/QUARANTINE" ]
  grep -qE '^active_issue *= *"Issue-7"' "$STATE"
  grep -qE '^branch *= *"feat/7-widgets"' "$STATE"
  qf_absent context.Issue-7
  qf_absent parked.Issue-7
  qf_get pulled.Issue-7 >/dev/null
  grep -qE '^Issue-8 *= *true' "$STATE"
}

@test "pull: a [P] row that cannot be flipped warns and the pull still succeeds (#1048)" {
  qf_policy separate
  _parked_release
  _plugin_copy
  printf '\nchecklist_mark_line() { die "checklist_mark_line: planted"; }\n' >> "$P2/scripts/lib/checklist.sh"
  run --separate-stderr "$P2/scripts/pull.sh" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ "$output" = "pulled Issue-7" ]
  [[ "$stderr" == *"could not be returned from [P] to [~]"* ]] || { echo "$stderr" >&2; return 1; }
  [ "$(grep '^- \[' "$DEVDOC/Issue-7/checklist.md")" = "$ROWS" ]
  grep -qE '^active_issue *= *"Issue-7"' "$STATE"
}

@test "pull: an un-park that cannot be logged warns and the pull still succeeds (#1048)" {
  qf_policy separate
  _parked_release
  _plugin_copy
  cat >> "$P2/scripts/lib/log.sh" <<'PLANT'
declare -F real_log_append >/dev/null || eval "real_$(declare -f log_append)"
log_append() { [ "$2" != resume ] || die "log_append: planted"; real_log_append "$@"; }
PLANT
  run --separate-stderr "$P2/scripts/pull.sh" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ "$output" = "pulled Issue-7" ]
  [[ "$stderr" == *"checklist.md could not log it"* ]] || { echo "$stderr" >&2; return 1; }
  [ "$(_row scope)" = "~" ] || { cat "$DEVDOC/Issue-7/checklist.md" >&2; return 1; }
}

@test "pull: a [P] row in an older revision block is the one flipped (#1048)" {
  qf_policy separate
  # Draft is done and the text changed since the plan, so this release revises.
  printf '%064d\n' 0 > "$DEVDOC/Issue-7/sow_hash"
  _parked_release
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  grep -qx '## Revision 2' "$DEVDOC/Issue-7/checklist.md"
  [ "$(grep -cE '^- \[~\] +4\. scope$' "$DEVDOC/Issue-7/checklist.md")" = 1 ] || { cat "$DEVDOC/Issue-7/checklist.md" >&2; return 1; }
  [ "$(_row scope)" = " " ] || { cat "$DEVDOC/Issue-7/checklist.md" >&2; return 1; }
  run grep -c '^- \[P\]' "$DEVDOC/Issue-7/checklist.md"
  [ "$output" = 0 ]
}

@test "pull: a release parked at draft with a changed statement of work still goes STUCK (#1048)" {
  qf_policy separate
  local cl="$DEVDOC/Issue-7/checklist.md" old
  sed 's/^- \[x\] 2\. draft$/- [ ] 2. draft/' "$cl" > "$cl.n" && mv "$cl.n" "$cl"
  old="$(printf '%064d' 0)"
  printf '%s\n' "$old" > "$DEVDOC/Issue-7/sow_hash"
  _parked_release
  [[ "$ROWS" == *"- [P] 2. draft"* ]]
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ -f "$DEVDOC/Issue-7/STUCK" ]
  [ "$(_row draft)" = "!" ] || { cat "$cl" >&2; return 1; }
  [ "$(cat "$DEVDOC/Issue-7/sow_hash")" = "$old" ]
  [ "$(_resumed)" -eq 1 ] || { cat "$cl" >&2; return 1; }
}

@test "pull: a release that exits 10 after the promote has logged the un-park once (#1048)" {
  qf_policy separate
  printf '%064d\n' 0 > "$DEVDOC/Issue-7/sow_hash"
  _parked_release
  _plugin_copy
  printf '#!/usr/bin/env bash\nexit 1\n' > "$P2/scripts/revise.sh"
  run --separate-stderr "$P2/scripts/pull.sh" wid origin 7
  [ "$status" -eq 10 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  qf_absent parked.Issue-7
  [ "$(_resumed)" -eq 1 ] || { cat "$DEVDOC/Issue-7/checklist.md" >&2; return 1; }
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ "$(_resumed)" -eq 1 ] || { cat "$DEVDOC/Issue-7/checklist.md" >&2; return 1; }
}

@test "pull: a released parked issue refused once is un-parked by the next pull, pinned or not (#719)" {
  qf_policy separate
  local pin
  for pin in "" Issue-7; do
    cp "$STATE" "$BATS_TEST_TMPDIR/before.toml"
    cp "$DEVDOC/Issue-7/checklist.md" "$BATS_TEST_TMPDIR/before.md"
    _parked_release
    echo 1 > "$QB_DIR/label.claim.rc"
    DEVAGENT_ACTIVE_ISSUE="$pin" run --separate-stderr "$PULL" wid origin 7
    [ "$status" -eq 10 ] || { echo "pin=$pin rc=$status stderr=$stderr" >&2; return 1; }
    [ "$(_row scope)" = P ]
    rm "$QB_DIR/label.claim.rc"
    DEVAGENT_ACTIVE_ISSUE="$pin" run --separate-stderr "$PULL" wid origin 7
    [ "$status" -eq 0 ] || { echo "pin=$pin retry rc=$status stderr=$stderr" >&2; return 1; }
    [ "$(_row scope)" = "~" ] || { cat "$DEVDOC/Issue-7/checklist.md" >&2; return 1; }
    [ "$(_resumed)" -eq 1 ]
    cp "$BATS_TEST_TMPDIR/before.toml" "$STATE"
    cp "$BATS_TEST_TMPDIR/before.md" "$DEVDOC/Issue-7/checklist.md"
    rm -f "$QB_DIR/events.tsv" "$QB_DIR/seq" "$DEVDOC/Issue-7/QUARANTINE"
  done
}

# _refused_release: a pull that saw Issue-7's release and was then refused.
_refused_release() {
  _parked_release
  echo 1 > "$QB_DIR/label.claim.rc"
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 10 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ "$(qf_get released.Issue-7)" = true ]
}

@test "pull: park ends a release that no pull has finished (#719)" {
  qf_policy separate
  _refused_release
  run "$PLUGIN_ROOT/scripts/park.sh" wid Issue-7
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  qf_absent released.Issue-7
}

@test "pull: resume ends a release that no pull has finished (#719)" {
  qf_policy separate
  _refused_release
  run "$PLUGIN_ROOT/scripts/resume.sh" wid Issue-7
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  qf_absent released.Issue-7
  [ "$(qf_get active_issue)" = Issue-7 ]
  [ "$(_row scope)" = "~" ]
}

@test "pull: a pinned pull of a released parked issue returns its [P] row too (#1048)" {
  qf_policy separate
  _parked_release
  DEVAGENT_ACTIVE_ISSUE=Issue-7 run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ "$(_row scope)" = "~" ] || { cat "$DEVDOC/Issue-7/checklist.md" >&2; return 1; }
  [ "$(_resumed)" -eq 1 ]
}

@test "pull: re-entry end to end — held: guard rc 11; approver removes the label; pull rc 0 (release branch); guard proceeds" {
  qf_policy separate 'test_seams = true'
  : > "$QB_DIR/events.for-7.tsv"   # the records below are Issue-9's alone (#1280)
  DEVAGENT_TEST_QUARANTINE=operator run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 6 ]
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 7 ]
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  grep -qE '^active_issue *= *"Issue-9"' "$STATE"
  _guard
  [ "$status" -eq 0 ]
  [ "$output" = PROCEED ]
}

@test "pull: test seam ignored without test_seams and with trust off" {
  qf_policy separate
  DEVAGENT_TEST_QUARANTINE=operator run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ ! -e "$DEVDOC/Issue-9/QUARANTINE" ]
  rm -rf "$HOME/.config/devagent/trust" "$DEVDOC/Issue-9"
  DEVAGENT_TEST_QUARANTINE=operator run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ]
  [ ! -e "$DEVDOC/Issue-9/QUARANTINE" ]
}

@test "pull: a seam token outside QUARANTINE_REASONS is ignored" {
  qf_policy separate 'test_seams = true'
  DEVAGENT_TEST_QUARANTINE=bogus run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ ! -e "$DEVDOC/Issue-9/QUARANTINE" ]
}

# #1280: pull checks the active issue it would displace before the ticket.

@test "pull: after an in-scope refusal the same pull goes on, and the held issue's release restores its context (#1280)" {
  qf_policy separate
  QF_FOR=7 qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 11 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$stderr" != *"return to it with"* ]]
  [ "$(qf_get active_issue)" = Issue-9 ]
  qf_absent parked.Issue-7
  qf_absent displaced.Issue-7
  [ "$(qf_get context.Issue-7.branch)" = feat/7-widgets ]
  QF_FOR=7 qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(qf_get branch)" = feat/7-widgets ]
  [ ! -e "$DEVDOC/Issue-7/QUARANTINE" ]
}

@test "pull: a ticket's own in-work release survives the check of the active issue (#1280)" {
  qf_policy separate
  : > "$QB_DIR/events.for-7.tsv"
  QF_FOR=9 qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  QF_FOR=9 qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  _mark "$DEVDOC/Issue-9" 2026-11-02T10:00:00Z 5
  cp "$DEVDOC/Issue-8/checklist.md" "$DEVDOC/Issue-9/checklist.md"
  printf '\n[context.Issue-9]\nbranch = "feat/9-gadgets"\n' >> "$STATE"
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(qf_get active_issue)" = Issue-9 ]
  [ "$(qf_get branch)" = feat/9-gadgets ]
  [ ! -e "$DEVDOC/Issue-9/QUARANTINE" ]
  [ "$(qf_get displaced.Issue-7)" = true ]
}

@test "pull: a released quarantine on the active issue itself is pulled back in (#1280)" {
  qf_policy separate
  QF_FOR=7 qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  QF_FOR=7 qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  _mark "$DEVDOC/Issue-7" 2026-11-02T10:00:00Z 5
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$DEVDOC/Issue-7/QUARANTINE" ]
  [ "$(qf_get branch)" = feat/7-widgets ]
}

@test "pull: a pinned session is not refused for the issue it does not displace (#1280)" {
  _mark "$DEVDOC/Issue-7" 2026-11-02T10:00:00Z 5
  DEVAGENT_ACTIVE_ISSUE=Issue-7 run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(qf_get active_issue)" = Issue-7 ]
  qf_absent parked.Issue-7
}

@test "pull: an active issue that cannot be read asks for a retry and writes nothing; a pinned pull goes on (#1280)" {
  qf_policy separate
  echo 1 > "$QB_DIR/events.for-7.rc"
  local st
  st="$(_sha "$STATE")"
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 10 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$stderr" == *"acme/widgets#7"* ]]
  [ ! -e "$DEVDOC/Issue-9" ]
  [ "$(_sha "$STATE")" = "$st" ]
  DEVAGENT_ACTIVE_ISSUE=Issue-9 run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(qf_get active_issue)" = Issue-7 ]
}

@test "pull: when the active issue and the ticket are both held, the refusal names the active issue (#1280)" {
  _mark "$DEVDOC/Issue-7" 2026-11-02T10:00:00Z 5
  _mark "$DEVDOC/Issue-9" 2026-11-02T10:00:00Z 5
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 11 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$stderr" == "QUARANTINED: github:github.com/acme/widgets#7 is held"* ]]
}

@test "pull: with no trust policy only the marker's removal ends the hold; a pinned session goes on (#1280)" {
  _mark "$DEVDOC/Issue-7" 2026-11-02T10:00:00Z 5
  # an approver's release on the tracker, which this host never reads
  QF_FOR=7 qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 11 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  run --separate-stderr "$PULL" wid origin 7
  [ "$status" -eq 7 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  DEVAGENT_ACTIVE_ISSUE=Issue-9 run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(qf_get active_issue)" = Issue-7 ]
  rm "$DEVDOC/Issue-7/QUARANTINE"
  run --separate-stderr "$PULL" wid origin 9
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(qf_get displaced.Issue-7)" = true ]
}
