#!/usr/bin/env bats
# tests/human-pass.bats -- #953 end to end: the checks consult the human PASS.
# A trusted approver's release of the quarantine label, with the statement of
# work (title, body, trusted comments) unchanged since, waives the `steering`
# and `size` floor checks and the `screen` source on the next pull; `chars` and
# `provenance` are never waived. The real pull.sh, on #714's quarantine project
# (qf_project: in-work Issue-7, active) and the stub's records (qf_rec,
# qf_crec, qf_kinds). The `human-pass:` tests scaffold pre-work Issue-9 from a
# released steering quarantine: only steering the policy lists is applied.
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

# _held_size [<policy line>…]: a fresh tracker and Issue-9 dir, a size_cap
# the ticket exceeds, and a pull that quarantines Issue-9 with `size`, then
# the release. The policy lines are appended to the separate shape: a test
# whose history is `unknown` to provenance by design (#716) passes
# "${QF_OPTIONAL[@]}", so the pull after the release turns on the human PASS
# alone.
_held_size() {
  rm -f "$QB_DIR/events.tsv" "$QB_DIR/seq" "$QB_DIR/clock" "$QB_DIR/events.n" "$QB_DIR/crecs.tsv"
  rm -rf "$DEVDOC/Issue-9"
  qf_policy separate 'size_cap = 100' "$@"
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

# _why <leg> <reason>: the last run's stderr says the release was not
# honoured, for <reason> (pull.sh's _pull_pass_why_note).
_why() {
  grep -qxF "pull.sh: trust: a release by a trusted approver is not honoured: $2" <<<"$stderr" \
    || { echo "$1: no not-honoured line for '$2': $stderr" >&2; return 1; }
}

# _no_why <leg>: the last run's stderr has no not-honoured line.
_no_why() {
  ! grep -qF 'not honoured: ' <<<"$stderr" || { echo "$1: not-honoured line: $stderr" >&2; return 1; }
}

# _passed <leg>: the last pull passed Issue-9 through the waived size check.
_passed() {
  [ "$status" -eq 0 ] || { echo "$1: rc=$status stderr=$stderr" >&2; return 1; }
  _waived size || { echo "$1: no waived line: $stderr" >&2; return 1; }
  _no_why "$1"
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
  # The released pull is Issue-7's first PASS under trust: the in-work
  # release's rule 2 records the baseline and does not revise (its draft is [x]).
  grep -qxE '[0-9a-f]{64}' "$DEVDOC/Issue-7/sow_hash"
  ! grep -q '^## Revision 2' "$DEVDOC/Issue-7/checklist.md" || false
  [ ! -e "$DEVDOC/Issue-7/revisions" ]
  [ ! -e "$DEVDOC/Issue-7/STUCK" ]
  [ "$output" = "pulled Issue-7" ]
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
  # The reporter (3003) edits, the approver releases: an approver who edited
  # the text would not be independent of it (#716).
  qf_rec 2026-11-02T10:30:00Z '?' 3003 user edited-body
  qf_rec 2026-11-02T10:40:00Z '?' 3003 user edited-title
  _release
  run --separate-stderr "$PULL" wid origin 9
  _passed "edit before the release"
}

@test "holds: edited-body coverage actor-unknown" {
  qf_kinds created full edited-title full edited-body actor-unknown edited-comment full \
    deleted-comment detail-unknown labeled full unlabeled full commented full
  _held_size "${QF_OPTIONAL[@]}"
  qf_rec 2026-11-02T10:30:00Z '?' '?' '?' edited-body
  run --separate-stderr "$PULL" wid origin 9
  _passed actor-unknown
}

@test "holds: JIRA-shaped kinds with nothing after the release" {
  qf_kinds "${JIRA_KINDS[@]}"
  _held_size "${QF_OPTIONAL[@]}"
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
  local leg why
  for leg in body title comment-edit comment-new; do
    _held_size
    case "$leg" in
      body)  qf_rec 2026-11-02T11:30:00Z '?' 2002 user edited-body
             why="the body changed at or after the release" ;;
      title) qf_rec 2026-11-02T11:30:00Z '?' 3003 user edited-title
             why="the title changed at or after the release" ;;
      comment-edit)
        qf_crec 501 2002 2026-11-02T09:00:00Z 2026-11-02T11:30:00Z 'Approver words, edited.'
        qf_rec 2026-11-02T11:30:00Z '?' 2002 user edited-comment 501
        why="a trusted approver's comment was edited at or after the release" ;;
      comment-new)
        qf_crec 501 2002 2026-11-02T11:30:00Z "" 'A new approver comment.'
        why="a trusted approver commented at or after the release" ;;
    esac
    run --separate-stderr "$PULL" wid origin 9
    _requarantined "$leg"
    _why "$leg" "$why"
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
  _why "same second" "the body changed at or after the release"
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
    _why "deleted by $who" "a comment by a trusted approver (or by an unknown author) was deleted at or after the release"
  done
  _held_size
  qf_rec 2026-11-02T11:30:00Z '?' '?' '?' deleted-comment '? 3003'
  run --separate-stderr "$PULL" wid origin 9
  _passed "deleted by an outsider"
}

@test "void: an edit between the guard's read and the fetch" {
  qf_empty_slot
  _held_size
  # Call 1 (the guard's read) sees the release alone; call 2 (the post-fetch
  # read) sees it and a body edit after it.
  rm -f "$QB_DIR/events.n"
  cp "$QB_DIR/events.tsv" "$QB_DIR/events.2.tsv"
  printf '2026-11-02T11:30:00Z\t?\t3003\tuser\tedited-body\t\n' >> "$QB_DIR/events.2.tsv"
  run --separate-stderr "$PULL" wid origin 9
  _requarantined "edit between the reads"
  _why "edit between the reads" "the body changed at or after the release"
  [ "$(cat "$QB_DIR/events.n")" = 3 ]
  # Control: the same two reads without the edit hold.
  _held_size
  rm -f "$QB_DIR/events.n"
  cp "$QB_DIR/events.tsv" "$QB_DIR/events.2.tsv"
  run --separate-stderr "$PULL" wid origin 9
  _passed control
}

@test "void: failing events, failing comment-records, kinds without edited-body" {
  qf_empty_slot
  local leg why
  local -a opt
  for leg in events comment-records kinds; do
    # A failed comment read and a kinds table without edited-body are unknown
    # to provenance (#716): under QF_OPTIONAL it passes, so the quarantine
    # below is the floor's own. A failed events read quarantines either way.
    opt=()
    [ "$leg" = events ] || opt=("${QF_OPTIONAL[@]}")
    _held_size "${opt[@]}"
    rm -f "$QB_DIR/events.n"
    case "$leg" in
      events) echo 1 > "$QB_DIR/events.2.rc"
              why="the post-fetch read failed (events exit 1)" ;;
      comment-records) echo 1 > "$QB_DIR/crecs.rc"
              why="the post-fetch read failed (comment-records exit 1)" ;;
      kinds) qf_kinds created full edited-title full edited-comment full \
               deleted-comment detail-unknown labeled full unlabeled full commented full
              why="events --kinds lists no edited-title or no edited-body" ;;
    esac
    run --separate-stderr "$PULL" wid origin 9
    _requarantined "$leg"
    _why "$leg" "$why"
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
  qf_ticket '"Body \u202e, long enough to exceed the size cap of this policy."'
  run --separate-stderr "$PULL" wid origin 9
  _rc 6
  [ "$(_reason 9)" = "reason size" ]
  _release
  run --separate-stderr "$PULL" wid origin 9
  _rc 6
  _waived size
  if _waived chars; then echo "chars waived" >&2; return 1; fi
  # The PASS held (size waived): no release went unhonoured.
  _no_why "chars"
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

# ---- human-pass: the scaffold applies only listed steering (Task 11) ------------

# _held_steering <body-json> [<labels-json>] [<policy line>…]: a fresh tracker
# and Issue-9 dir; pre-work Issue-9 served that ticket, quarantined with
# `steering`, then released. The policy lines are appended to the separate
# shape on both pulls.
_held_steering() {
  local body="$1" labels="${2:-}"
  shift 2
  rm -f "$QB_DIR/events.tsv" "$QB_DIR/seq" "$QB_DIR/clock" "$QB_DIR/events.n" "$QB_DIR/crecs.tsv"
  rm -rf "$DEVDOC/Issue-9"
  qf_policy separate "$@"
  qf_ticket "$body" "$labels"
  run --separate-stderr "$PULL" wid origin 9
  _rc 6
  [ "$(_reason 9)" = "reason steering" ]
  _release
}

# _skipped <line>…: each line is on the last run's stderr (pull.sh-prefixed)
# and in Issue-9's checklist log, once.
_skipped() {
  local l
  for l in "$@"; do
    [ "$(grep -cxF "pull.sh: $l" <<<"$stderr")" -eq 1 ] || { echo "stderr lacks: $l" >&2; return 1; }
    [ "$(grep -cE "^- .*  pull: $(sed 's/[][\\.*^$/]/\\&/g' <<<"$l")\$" "$DEVDOC/Issue-9/checklist.md")" -eq 1 ] \
      || { echo "log lacks: $l" >&2; return 1; }
  done
}

_key_skip() { printf "trust: steering key '%s' is not listed in allowed_steering; not applied" "$1"; }
_label_skip() { printf 'trust: steering label %s of %s is not listed in allowed_steering; not applied' "$1" "$2"; }

@test "human-pass: a released tier: oneshot passes and scaffolds the default template" {
  _held_steering '"## Workflow flags\ntier: oneshot"' ''
  run --separate-stderr "$PULL" wid origin 9
  _rc 0
  _waived steering
  [ ! -e "$DEVDOC/Issue-9/QUARANTINE" ]
  grep -qx 'tier: oneshot' "$DEVDOC/Issue-9/issue.md"
  grep -qx 'Template: standard' "$DEVDOC/Issue-9/checklist.md"
  grep -qE '^- \[ \] +2\. draft$' "$DEVDOC/Issue-9/checklist.md"
  _skipped "$(_key_skip tier)"
  [ ! -e "$DEVDOC/Issue-9/.devagent-step-models" ]
}

@test "human-pass: released unlisted model keys and a tier:check-* label write no marker" {
  _held_steering '"## Workflow flags\nimplementation-model: fable\nchecking-model: opus\ntier: fable-checking"' \
    '[{"name": "bug"}, {"name": "tier:check-fable"}, {"name": "tier:impl-opus"}, {"name": "docs"}]'
  run --separate-stderr "$PULL" wid origin 9
  _rc 0
  _waived steering
  grep -qx 'Template: standard' "$DEVDOC/Issue-9/checklist.md"
  [ ! -e "$DEVDOC/Issue-9/.devagent-step-models" ]
  _skipped "$(_key_skip tier)" "$(_key_skip implementation-model)" "$(_key_skip checking-model)" \
    "$(_label_skip 1 2)" "$(_label_skip 2 2)"
  [[ "$stderr" != *"model annotation"* ]]
  [[ "$stderr" != *"beats"* ]]
  run grep -c 'devagent-step-models' "$DEVDOC/Issue-9/checklist.md"
  [ "$output" = 0 ]
}

@test "human-pass: a released research: required leaves its row skipped" {
  _held_steering '"## Workflow flags\nresearch: required\nspike: required"' ''
  run --separate-stderr "$PULL" wid origin 9
  _rc 0
  _waived steering
  grep -qE '^- \[-\] +1\. research$' "$DEVDOC/Issue-9/checklist.md"
  grep -qE '^- \[-\] +3\. spike$' "$DEVDOC/Issue-9/checklist.md"
  _skipped "$(_key_skip research)" "$(_key_skip spike)"
}

@test "human-pass: a released illegal value is skipped, never died on or printed" {
  _held_steering '"## Workflow flags\ntier: SENTINEL\nimplementation-model: SENTINEL\nchecking-model: SENTINEL\nresearch: SENTINEL\nspike: SENTINEL"' \
    '[{"name": "tier:impl-SENTINEL"}, {"name": "tier:check-fable"}, {"name": "tier:check-opus"}, {"name": "tier:SENTINEL"}]'
  run --separate-stderr "$PULL" wid origin 9
  _rc 0
  _waived steering
  [[ "$stderr" != *SENTINEL* ]] || { echo "printed: $stderr" >&2; return 1; }
  grep -q SENTINEL "$DEVDOC/Issue-9/issue.md"
  grep -qx 'Template: standard' "$DEVDOC/Issue-9/checklist.md"
  [ ! -e "$DEVDOC/Issue-9/.devagent-step-models" ]
  _skipped "$(_key_skip tier)" "$(_key_skip implementation-model)" "$(_key_skip checking-model)" \
    "$(_key_skip research)" "$(_key_skip spike)" \
    "$(_label_skip 1 4)" "$(_label_skip 2 4)" "$(_label_skip 3 4)" "$(_label_skip 4 4)"
  run grep -c SENTINEL "$DEVDOC/Issue-9/checklist.md"
  [ "$output" = 0 ]
}

@test "human-pass: listed steering beside unlisted steering is still applied" {
  _held_steering '"## Workflow flags\ntier: oneshot"' '[{"name": "tier:check-fable"}]' \
    'allowed_steering = ["tier:check-fable"]'
  run --separate-stderr "$PULL" wid origin 9
  _rc 0
  _waived steering
  grep -qx 'Template: standard' "$DEVDOC/Issue-9/checklist.md"
  [ "$(cat "$DEVDOC/Issue-9/.devagent-step-models")" = "checking: fable" ]
  _skipped "$(_key_skip tier)"
  [[ "$stderr" != *"steering label"* ]]
}
