#!/usr/bin/env bats
# tests/human-pass.bats -- #953 end to end: the checks consult the human PASS.
# A trusted approver's release of the quarantine label, with the statement of
# work (title, body, trusted comments) unchanged since, waives the `steering`
# and `size` floor checks and the `screen` source on the next pull; `chars` and
# `provenance` are never waived. The real pull.sh, on #714's quarantine project
# (qf_project: in-work Issue-7, active) and the stub's records (qf_rec,
# qf_crec, qf_kinds). The steering legs re-pull in-work Issue-7, so no test
# here scaffolds from released unlisted steering (#953 Task 11's filter).
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
# shellcheck disable=SC2030,SC2031  # host B's DEVDOC is reassigned inside its own test
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

setup() {
  qf_project
  PULL="$PLUGIN_ROOT/scripts/pull.sh"
  unset DEVAGENT_TEST_QUARANTINE GH_STUB_BODY_JSON GH_STUB_LABELS_JSON GH_STUB_COMMENTS_JSON \
    GH_STUB_TITLE_JSON GH_STUB_CREATED_AT
}

teardown() { teardown_tmp_devagent_home; }

WAIVED="waived: released by a trusted approver and unchanged since (human PASS)"
JIRA_KINDS=(created full edited-title last-edit-only edited-body last-edit-only
  edited-comment last-edit-only transitioned full assigned full commented full)
GITLAB_KINDS=(created full edited-title full edited-body full edited-comment full
  labeled full unlabeled full transitioned full assigned full unassigned full commented full)

# _rc <want>: the last run exited <want>; else print it and its stderr.
_rc() { [ "$status" -eq "$1" ] || { echo "rc=$status (want $1) stderr=$stderr" >&2; return 1; }; }

# _reason <n>: the reason line of Issue-<n>'s marker.
_reason() { sed -n 3p "$DEVDOC/Issue-$1/QUARANTINE"; }

# _waived <check>: the last run's stderr holds that check's waived line.
_waived() { grep -qxF "pull.sh: floor: $1: $WAIVED" <<<"$stderr"; }

# _release [<time> <seq> <next-clock>]: the approver (2002) removes the
# quarantine label, after the stub's labeled record (10:00, seq 1); the next
# label write is dated <next-clock>.
_release() {
  qf_ev "${1:-2026-11-02T11:00:00Z}" "${2:-2}" 2002 user unlabeled
  echo "${2:-2}" > "$QB_DIR/seq"
  echo "${3:-2026-11-02T12:00:00Z}" > "$QB_DIR/clock"
}

# _held_size: a fresh tracker and Issue-9 dir, a size_cap the ticket exceeds,
# and a pull that quarantines Issue-9 with `size`, then the release.
_held_size() {
  rm -f "$QB_DIR/events.tsv" "$QB_DIR/seq" "$QB_DIR/clock" "$QB_DIR/events.n" "$QB_DIR/crecs.tsv"
  rm -rf "$DEVDOC/Issue-9"
  qf_policy separate 'size_cap = 100'
  run --separate-stderr "$PULL" wid origin 9
  _rc 6
  [ "$(_reason 9)" = "reason size" ]
  _release
}

# _requarantined <leg>: the last pull quarantined Issue-9 again with `size`,
# its size check not waived.
_requarantined() {
  [ "$status" -eq 6 ] || { echo "$1: rc=$status stderr=$stderr" >&2; return 1; }
  [ "$(_reason 9)" = "reason size" ] || { echo "$1: $(_reason 9)" >&2; return 1; }
  ! _waived size || { echo "$1: waived" >&2; return 1; }
}

# _passed <leg>: the last pull passed Issue-9 through the waived size check.
_passed() {
  [ "$status" -eq 0 ] || { echo "$1: rc=$status stderr=$stderr" >&2; return 1; }
  _waived size || { echo "$1: no waived line: $stderr" >&2; return 1; }
  [ ! -e "$DEVDOC/Issue-9/QUARANTINE" ]
  [ -f "$DEVDOC/Issue-9/issue.md" ]
}

# ---- holds ---------------------------------------------------------------------

@test "holds: a released steering, size and screen quarantine each pass on the next pull" {
  # steering: in-work Issue-7 (its checklist exists, so nothing is scaffolded).
  qf_policy separate 'test_seams = true'
  qf_ticket '"## Workflow flags\ntier: oneshot"'
  run --separate-stderr "$PULL" wid origin 7
  _rc 6
  [ "$(_reason 7)" = "reason steering" ]
  _release
  run --separate-stderr "$PULL" wid origin 7
  _rc 0
  _waived steering
  [ ! -e "$DEVDOC/Issue-7/QUARANTINE" ]
  grep -qx 'tier: oneshot' "$DEVDOC/Issue-7/issue.md"
  grep -qx 'Template: standard' "$DEVDOC/Issue-7/checklist.md"
  # size: pre-work Issue-9.
  unset GH_STUB_BODY_JSON
  _held_size
  run --separate-stderr "$PULL" wid origin 9
  _passed size
  grep -qx 'Template: standard' "$DEVDOC/Issue-9/checklist.md"
  # screen: the seam set on both pulls; the second, under the PASS, ignores it.
  rm -f "$QB_DIR/events.tsv" "$QB_DIR/seq" "$QB_DIR/clock"
  rm -rf "$DEVDOC/Issue-10"
  qf_policy separate 'test_seams = true'
  DEVAGENT_TEST_QUARANTINE=screen run --separate-stderr "$PULL" wid origin 10
  _rc 6
  [ "$(_reason 10)" = "reason screen" ]
  _release
  DEVAGENT_TEST_QUARANTINE=screen run --separate-stderr "$PULL" wid origin 10
  _rc 0
  [ ! -e "$DEVDOC/Issue-10/QUARANTINE" ]
  [ -f "$DEVDOC/Issue-10/checklist.md" ]
  # Control: without a release the seam still quarantines.
  rm -f "$QB_DIR/events.tsv" "$QB_DIR/seq" "$QB_DIR/clock"
  DEVAGENT_TEST_QUARANTINE=screen run --separate-stderr "$PULL" wid origin 11
  _rc 6
  [ "$(_reason 11)" = "reason screen" ]
}

@test "holds: on a host B that never quarantined" {
  _held_size
  # Host B: a fresh DA_HOME and devdoc, the same user policy and tracker.
  local cfg
  cfg="$(cat "$DA_HOME/config.toml")"
  teardown_tmp_devagent_home
  setup_tmp_devagent_home
  DEVDOC="$BATS_TEST_TMPDIR/devDoc2/wid"
  mkdir -p "$DEVDOC"
  printf '%s\n' "$cfg" | sed "s|$BATS_TEST_TMPDIR/devDoc/wid|$DEVDOC|" > "$DA_HOME/config.toml"
  run --separate-stderr "$PULL" wid origin 9
  _passed "host B"
  grep -qE '^active_issue *= *"Issue-9"' "$DA_HOME/state/wid.toml"
}

@test "holds: a body edit after the quarantine and before the release" {
  rm -f "$QB_DIR/events.tsv"
  qf_policy separate 'size_cap = 100'
  run --separate-stderr "$PULL" wid origin 9
  _rc 6
  qf_rec 2026-11-02T10:30:00Z '?' 2002 user edited-body
  qf_rec 2026-11-02T10:40:00Z '?' 2002 user edited-title
  _release
  run --separate-stderr "$PULL" wid origin 9
  _passed "edit before the release"
}

@test "holds: edited-body coverage actor-unknown" {
  qf_kinds created full edited-title full edited-body actor-unknown edited-comment full \
    deleted-comment detail-unknown labeled full unlabeled full commented full
  _held_size
  qf_rec 2026-11-02T10:30:00Z '?' '?' '?' edited-body
  run --separate-stderr "$PULL" wid origin 9
  _passed actor-unknown
}

@test "holds: JIRA-shaped kinds with nothing after the release" {
  qf_kinds "${JIRA_KINDS[@]}"
  _held_size
  # An approver's comment from before the release is trusted and unchanged.
  qf_crec 501 2002 2026-11-02T09:00:00Z "" 'Approver words.'
  run --separate-stderr "$PULL" wid origin 9
  _passed JIRA
  grep -qx 'Approver words.' "$DEVDOC/Issue-9/issue.md"
}

@test "holds: GitLab-shaped kinds without a deletion kind" {
  qf_kinds "${GITLAB_KINDS[@]}"
  _held_size
  # A deletion after the release, by the approver, is not a listed kind: the
  # stated residual.
  qf_rec 2026-11-02T11:30:00Z '?' 2002 user deleted-comment '? 2002'
  run --separate-stderr "$PULL" wid origin 9
  _passed GitLab
}

@test "holds: a statement comment posted or edited after the release" {
  local leg
  for leg in posted edited; do
    _held_size
    if [ "$leg" = posted ]; then
      qf_crec 601 2002 2026-11-02T11:30:00Z "" 'devagent-scope: src/'
      qf_crec 602 2002 2026-11-02T11:31:00Z "" $'```\ndevagent-release v1\n```'
    else
      qf_crec 601 2002 2026-11-02T09:00:00Z 2026-11-02T11:30:00Z 'devagent-scope: src/'
      qf_crec 602 2002 2026-11-02T09:01:00Z 2026-11-02T11:31:00Z $'```\ndevagent-sig v1\n```'
      qf_rec 2026-11-02T11:30:00Z '?' 2002 user edited-comment 601
      qf_rec 2026-11-02T11:31:00Z '?' 2002 user edited-comment 602
    fi
    run --separate-stderr "$PULL" wid origin 9
    _passed "statement $leg"
  done
}

# ---- void ----------------------------------------------------------------------

@test "void: a body edit, a title rename, a trusted-comment edit and a new trusted comment" {
  local leg
  for leg in body title comment-edit comment-new; do
    _held_size
    case "$leg" in
      body)  qf_rec 2026-11-02T11:30:00Z '?' 2002 user edited-body ;;
      title) qf_rec 2026-11-02T11:30:00Z '?' 3003 user edited-title ;;
      comment-edit)
        qf_crec 501 2002 2026-11-02T09:00:00Z 2026-11-02T11:30:00Z 'Approver words, edited.'
        qf_rec 2026-11-02T11:30:00Z '?' 2002 user edited-comment 501 ;;
      comment-new)
        qf_crec 501 2002 2026-11-02T11:30:00Z "" 'A new approver comment.' ;;
    esac
    run --separate-stderr "$PULL" wid origin 9
    _requarantined "$leg"
  done
  # Control: the same comment, never edited and posted before the release, holds.
  _held_size
  qf_crec 501 2002 2026-11-02T09:00:00Z "" 'Approver words.'
  run --separate-stderr "$PULL" wid origin 9
  _passed control
}

@test "void: a body edit in the release's own second" {
  _held_size
  qf_rec 2026-11-02T11:00:00Z '?' 3003 user edited-body
  run --separate-stderr "$PULL" wid origin 9
  _requarantined "same second"
  # Control: one second earlier holds.
  _held_size
  qf_rec 2026-11-02T10:59:59Z '?' 3003 user edited-body
  run --separate-stderr "$PULL" wid origin 9
  _passed "a second earlier"
}

@test "void: a deletion by an approver and by ?, not by an outsider" {
  local who
  for who in 2002 '?'; do
    _held_size
    qf_rec 2026-11-02T11:30:00Z '?' '?' '?' deleted-comment "? $who"
    run --separate-stderr "$PULL" wid origin 9
    _requarantined "deleted by $who"
  done
  _held_size
  qf_rec 2026-11-02T11:30:00Z '?' '?' '?' deleted-comment '? 3003'
  run --separate-stderr "$PULL" wid origin 9
  _passed "deleted by an outsider"
}

@test "void: an edit between the guard's read and the fetch" {
  _held_size
  # Call 1 (the guard's read) sees the release alone; call 2 (the post-fetch
  # read) sees it and a body edit after it.
  rm -f "$QB_DIR/events.n"
  cp "$QB_DIR/events.tsv" "$QB_DIR/events.2.tsv"
  printf '2026-11-02T11:30:00Z\t?\t3003\tuser\tedited-body\t\n' >> "$QB_DIR/events.2.tsv"
  run --separate-stderr "$PULL" wid origin 9
  _requarantined "edit between the reads"
  [ "$(cat "$QB_DIR/events.n")" = 3 ]
  # Control: the same two reads without the edit hold.
  _held_size
  rm -f "$QB_DIR/events.n"
  cp "$QB_DIR/events.tsv" "$QB_DIR/events.2.tsv"
  run --separate-stderr "$PULL" wid origin 9
  _passed control
}

@test "void: failing events, failing comment-records, kinds without edited-body" {
  local leg
  for leg in events comment-records kinds; do
    _held_size
    rm -f "$QB_DIR/events.n"
    case "$leg" in
      events) echo 1 > "$QB_DIR/events.2.rc" ;;
      comment-records) echo 1 > "$QB_DIR/crecs.rc" ;;
      kinds) qf_kinds created full edited-title full edited-comment full \
               deleted-comment detail-unknown labeled full unlabeled full commented full ;;
    esac
    run --separate-stderr "$PULL" wid origin 9
    _requarantined "$leg"
    rm -f "$QB_DIR/events.2.rc" "$QB_DIR/crecs.rc" "$QB_DIR/kinds.tsv"
  done
  # Control: the same release, every read good, holds.
  _held_size
  run --separate-stderr "$PULL" wid origin 9
  _passed control
}

# ---- never ---------------------------------------------------------------------

@test "never: a released chars quarantine quarantines again on host A and on host B" {
  # The ticket also exceeds size_cap: the waived size line proves the PASS.
  qf_policy separate 'size_cap = 100'
  qf_ticket '"Body ‮, long enough to exceed the size cap of this policy."'
  run --separate-stderr "$PULL" wid origin 9
  _rc 6
  [ "$(_reason 9)" = "reason size" ]
  _release
  run --separate-stderr "$PULL" wid origin 9
  _rc 6
  _waived size
  if _waived chars; then echo "chars waived" >&2; return 1; fi
  [ "$(_reason 9)" = "reason chars" ]
  [ "$(sed -n 4p "$DEVDOC/Issue-9/QUARANTINE")" = "event 2026-11-02T12:00:00Z 3" ]
  # Released again; host B (a fresh DA_HOME and devdoc) never quarantined.
  _release 2026-11-02T13:00:00Z 4 2026-11-02T14:00:00Z
  local cfg
  cfg="$(cat "$DA_HOME/config.toml")"
  teardown_tmp_devagent_home
  setup_tmp_devagent_home
  DEVDOC="$BATS_TEST_TMPDIR/devDoc2/wid"
  mkdir -p "$DEVDOC"
  printf '%s\n' "$cfg" | sed "s|$BATS_TEST_TMPDIR/devDoc/wid|$DEVDOC|" > "$DA_HOME/config.toml"
  run --separate-stderr "$PULL" wid origin 9
  _rc 6
  _waived size
  [ "$(_reason 9)" = "reason chars" ]
  [ "$(ls -A "$DEVDOC/Issue-9")" = QUARANTINE ]
}

@test "never: a provenance quarantine through the test source ignores the release" {
  qf_policy separate 'test_seams = true' 'size_cap = 100'
  DEVAGENT_TEST_QUARANTINE=provenance run --separate-stderr "$PULL" wid origin 9
  _rc 6
  # The floor runs first: size is the first token.
  [ "$(_reason 9)" = "reason size" ]
  _release
  DEVAGENT_TEST_QUARANTINE=provenance run --separate-stderr "$PULL" wid origin 9
  _rc 6
  _waived size
  [ "$(_reason 9)" = "reason provenance" ]
  [ "$(sed -n 4p "$DEVDOC/Issue-9/QUARANTINE")" = "event 2026-11-02T12:00:00Z 3" ]
}
