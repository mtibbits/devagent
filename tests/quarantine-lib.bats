#!/usr/bin/env bats
# #714 Task 3: scripts/lib/quarantine.sh — the marker codec (the local cache)
# and the events predicate (the tracker authority) over trust_grants.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

setup() {
  qf_project
  D="$DEVDOC/Issue-7"
}

teardown() { teardown_tmp_devagent_home; }

_lib() {
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
  source "$PLUGIN_ROOT/scripts/lib/state.sh"
  source "$PLUGIN_ROOT/scripts/lib/active.sh"
  source "$PLUGIN_ROOT/scripts/lib/trust.sh"
  source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
}

# _state <shape> [toml…]: load the policy of <shape>, then run quarantine_state
# over the stub's events for trusted_approvers.
_state() {
  qf_policy "$@"
  _lib
  trust_locate_host
  trust_load
  TRUST_WHOAMI=github:1001
  touch "$QB_DIR/events.tsv"
  run --separate-stderr quarantine_state "$QF_LABEL" trusted_approvers github < "$QB_DIR/events.tsv"
}

@test "marker: round-trip" {
  _lib
  run ! quarantine_marked "$D"
  quarantine_marker_write "$D" "github:github.com/acme/widgets#7" screen 2026-11-02T10:00:00Z 41
  quarantine_marked "$D"
  [ "$(head -n 4 "$D/QUARANTINE")" = "devagent-quarantine 1
key github:github.com/acme/widgets#7
reason screen
event 2026-11-02T10:00:00Z 41" ]
  [ "$(sed -n 5p "$D/QUARANTINE")" = "" ]
  [ "$(tail -n +6 "$D/QUARANTINE")" = "$(quarantine_message "github:github.com/acme/widgets#7")" ]
  [ "$(python3 -c 'import sys; print(open(sys.argv[1],"rb").read().count(13))' "$D/QUARANTINE")" = 0 ]
  quarantine_marker_read "$D"
  [ "$QM_KEY" = "github:github.com/acme/widgets#7" ]
  [ "$QM_REASON" = screen ]
  [ "$QM_TIME" = 2026-11-02T10:00:00Z ]
  [ "$QM_SEQ" = 41 ]
  quarantine_marker_write "$BATS_TEST_TMPDIR/fresh/Issue-9" "wid/Issue-9" tracker '?' '?'
  quarantine_marker_read "$BATS_TEST_TMPDIR/fresh/Issue-9"
  [ "$QM_TIME" = "?" ] && [ "$QM_SEQ" = "?" ] && [ "$QM_KEY" = wid/Issue-9 ]
}

@test "marker: hand-edited sentinels never reach quarantine_print" {
  _lib
  printf '%s\n' 'devagent-quarantine 1' 'key SENTINEL TITLE-7f3a' 'reason SENTINEL-BODY-9c1e' \
    'event 2026-11-02T10:00:00Z 1' '' 'SENTINEL-TITLE-7f3a SENTINEL-BODY-9c1e' > "$D/QUARANTINE"
  run --separate-stderr quarantine_print "$D"
  [ "$status" -eq 0 ]
  [[ "$output" != *SENTINEL* ]]
  [ "$(tail -n 1 <<<"$output")" = "Reason: ?" ]
  [ "$(head -n 1 <<<"$output")" = "QUARANTINED: ? is held for human review." ]
}

@test "marker: malformed fields read ?; garbage header still marked" {
  _lib
  printf '%s\n' 'devagent-quarantine 1' 'key a b' 'reason nope' 'event yesterday 1e9' > "$D/QUARANTINE"
  quarantine_marker_read "$D"
  [ "$QM_KEY" = "?" ] && [ "$QM_REASON" = "?" ] && [ "$QM_TIME" = "?" ] && [ "$QM_SEQ" = "?" ]
  printf 'garbage\nkey github:x#7\nreason screen\nevent 2026-11-02T10:00:00Z 4\n' > "$D/QUARANTINE"
  quarantine_marked "$D"
  quarantine_marker_read "$D"
  [ "$QM_KEY" = "?" ] && [ "$QM_REASON" = "?" ] && [ "$QM_TIME" = "?" ] && [ "$QM_SEQ" = "?" ]
  : > "$D/QUARANTINE"
  quarantine_marked "$D"
  quarantine_marker_read "$D"
  [ "$QM_KEY" = "?" ]
}

@test "marker: symlink counts" {
  _lib
  ln -s "$BATS_TEST_TMPDIR/nowhere" "$D/QUARANTINE"
  quarantine_marked "$D"
  quarantine_marker_read "$D"
  [ "$QM_KEY" = "?" ] && [ "$QM_TIME" = "?" ]
}

@test "state: none/held/released" {
  _state separate
  [ "$status" -eq 0 ] && [ "$output" = "none 0 ? ? ? ?" ]
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  _state separate
  [ "$output" = "held 1 2026-11-02T10:00:00Z 5 ? ?" ]
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  _state separate
  [ "$output" = "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 2002" ]
}

@test "state: another label's records are ignored; the name is case-folded" {
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled DevAgent:Quarantine
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled bug
  _state separate
  [ "$output" = "held 1 2026-11-02T10:00:00Z 5 ? ?" ]
}

@test "state[separate]: removal by whoami is held" {
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 1001 user unlabeled
  _state separate
  [ "$output" = "held 0 2026-11-02T10:00:00Z 5 ? ?" ]
}

@test "state[separate]: by another listed worker is held" {
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 3003 user unlabeled
  QF_WORKERS='"github:1001", "github:3003"' _state separate
  [ "${output%% *}" = held ]
}

@test "state[*]: by an unlisted bot is held" {
  local shape
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 4004 bot unlabeled
  for shape in separate single hardened; do
    _state "$shape"
    [ "${output%% *}" = held ] || { echo "$shape: $output" >&2; return 1; }
  done
}

@test "state[*]: before the quarantine is held" {
  local shape
  qf_ev 2026-11-02T09:00:00Z 3 2002 user unlabeled
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  for shape in separate single hardened; do
    _state "$shape"
    [ "$output" = "held 1 2026-11-02T10:00:00Z 5 ? ?" ] || { echo "$shape: $output" >&2; return 1; }
  done
}

@test "state[*]: same second with ? seq is held" {
  local shape
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T10:00:00Z '?' 2002 user unlabeled
  for shape in separate single hardened; do
    _state "$shape"
    [ "${output%% *}" = held ] || { echo "$shape: $output" >&2; return 1; }
  done
}

@test "state[*]: same second with a larger seq is held (U2 unmeasured: fail closed)" {
  local shape
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T10:00:00Z 6 2002 user unlabeled
  for shape in separate single hardened; do
    _state "$shape"
    [ "${output%% *}" = held ] || { echo "$shape: $output" >&2; return 1; }
  done
}

@test "state[*]: by approver 2002 is released" {
  local shape
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  for shape in separate single hardened; do
    _state "$shape"
    [ "$output" = "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 2002" ] || { echo "$shape: $output" >&2; return 1; }
  done
}

@test "state[*]: by the approver who applied it is released" {
  local shape
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  for shape in separate single hardened; do
    _state "$shape"
    [ "${output%% *}" = released ] || { echo "$shape: $output" >&2; return 1; }
  done
}

@test "state[single]: by whoami releases (D20 residual)" {
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 1001 user unlabeled
  _state single
  [ "$output" = "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 1001" ]
}

@test "state[hardened]: by whoami is held" {
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 1001 user unlabeled
  _state hardened
  [ "$output" = "held 0 2026-11-02T10:00:00Z 5 ? ?" ]
}

@test "state: re-quarantine after release is held" {
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  qf_ev 2026-11-02T12:00:00Z 12 1001 user labeled
  _state separate
  [ "$output" = "held 1 2026-11-02T12:00:00Z 12 ? ?" ]
}

@test "state: an unknown actor never grants" {
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 '?' user unlabeled
  _state separate
  [ "$output" = "held 0 2026-11-02T10:00:00Z 5 ? ?" ]
}

@test "state: the fifth field is the earliest granted removal after Q" {
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T10:30:00Z 8 4004 bot unlabeled
  qf_ev 2026-11-02T12:00:00Z 12 2002 user unlabeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  _state separate
  [ "$output" = "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 2002" ]
}

@test "state: a same-second approver removal stays held with ?" {
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T10:00:00Z 6 2002 user unlabeled
  _state separate
  [ "$output" = "held 1 2026-11-02T10:00:00Z 5 ? ?" ]
}

@test "state: the sixth field is the actor of the earliest granted removal" {
  # An ungranted removal (an unlisted bot), then two granted ones, written
  # out of time order: under `single` both 2002 and the worker 1001 release.
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T10:30:00Z 8 4004 bot unlabeled
  qf_ev 2026-11-02T12:00:00Z 12 2002 user unlabeled
  qf_ev 2026-11-02T11:00:00Z 9 1001 user unlabeled
  _state single
  [ "$output" = "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 1001" ]
  # The two granted actors swapped: the earliest one again, not a fixed id.
  : > "$QB_DIR/events.tsv"
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T10:30:00Z 8 4004 bot unlabeled
  qf_ev 2026-11-02T12:00:00Z 12 1001 user unlabeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  _state single
  [ "$output" = "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 2002" ]
  # The approved base history (#716) rides in every `events` read: another
  # label, applied by an approver and dated last. It is neither Q nor a
  # removal, so the line is the same; with the ungranted removal alone the
  # state is held and the field is ?.
  trust_fixture_history >> "$QB_DIR/events.tsv"
  grep -q 'LA_ready' "$QB_DIR/events.tsv"
  _state single
  [ "$output" = "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 2002" ]
  : > "$QB_DIR/events.tsv"
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T10:30:00Z 8 4004 bot unlabeled
  trust_fixture_history >> "$QB_DIR/events.tsv"
  _state single
  [ "$output" = "held 0 2026-11-02T10:00:00Z 5 ? ?" ]
}


@test "read_state: released with ? is kept" {
  _lib
  quarantine_state() { echo "released 0 2026-11-02T10:00:00Z 5 ?"; }
  QK_BACKEND=github QE_OUT=""
  _quarantine_read_state x
  [ "$QS_STATE" = released ] && [ "$QS_RTIME" = "?" ] && [ "$QS_SEQ" = 5 ]
}

@test "read_state: a malformed fifth field reads ?" {
  _lib
  quarantine_state() { echo "released 0 2026-11-02T10:00:00Z 5 notatime"; }
  QK_BACKEND=github QE_OUT=""
  _quarantine_read_state x
  [ "$QS_STATE" = released ] && [ "$QS_RTIME" = "?" ]
  quarantine_state() { echo "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z"; }
  _quarantine_read_state x
  [ "$QS_RTIME" = 2026-11-02T11:00:00Z ]
}

@test "fields: a five-field line reads QF_RACTOR ?" {
  _lib
  # _f <line> <rtime> <ractor>: the parse of <line> reads these two fields.
  # One test per line: a failing link of an && chain would not fail the test.
  _f() {
    QF_RTIME=stale QF_RACTOR=stale
    _quarantine_state_fields "$1"
    [ "$QF_RTIME" = "$2" ] || { echo "rtime of '$1': $QF_RTIME" >&2; return 1; }
    [ "$QF_RACTOR" = "$3" ] || { echo "ractor of '$1': $QF_RACTOR" >&2; return 1; }
  }
  # Five fields (the line before #716, and the stubs above): no actor.
  _f "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z" 2026-11-02T11:00:00Z "?"
  [ "$QF_STATE" = released ]
  _f "released 0 2026-11-02T10:00:00Z 5 ?" "?" "?"
  _f "released 0 2026-11-02T10:00:00Z 5 notatime" "?" "?"
  # Six fields: the actor, when it is an id; the first four as before.
  _f "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 2002" 2026-11-02T11:00:00Z 2002
  [ "$QF_STATE" = released ]
  [ "$QF_PRESENT" = 0 ]
  [ "$QF_TIME" = 2026-11-02T10:00:00Z ]
  [ "$QF_SEQ" = 5 ]
  _f "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 712020:ab-12_c.d" 2026-11-02T11:00:00Z "712020:ab-12_c.d"
  _f "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z a/b" 2026-11-02T11:00:00Z "?"
  _f "held 1 2026-11-02T10:00:00Z 5 ? ?" "?" "?"
  [ "$QF_STATE" = held ]
  _f "none 0 ? ? ? ?" "?" "?"
  # More than six: as before #716, a time followed by anything is no anchor,
  # and no word of the line is taken for the actor.
  _f "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 2002 3003" "?" "?"
  [ "$QF_STATE" = released ]
  _f "released 0 2026-11-02T10:00:00Z 5 6 2026-11-02T11:00:00Z 2002" "?" "?"
  # _quarantine_read_state hands the same field on as QS_RACTOR.
  QK_BACKEND=github QE_OUT=""
  quarantine_state() { echo "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z 2002"; }
  QS_RACTOR=stale
  _quarantine_read_state x
  [ "$QS_STATE" = released ]
  [ "$QS_RTIME" = 2026-11-02T11:00:00Z ]
  [ "$QS_RACTOR" = 2002 ]
  quarantine_state() { echo "released 0 2026-11-02T10:00:00Z 5 2026-11-02T11:00:00Z"; }
  _quarantine_read_state x
  [ "$QS_RTIME" = 2026-11-02T11:00:00Z ]
  [ "$QS_RACTOR" = "?" ]
}

@test "key: longest dir_prefix wins" {
  printf '\n[project.wid.issue_source_fork]\nbackend = "github"\nrepo = "me/widgets"\ndir_prefix = "Issue-Fork-"\n' \
    >> "$DA_HOME/config.toml"
  _lib
  quarantine_key wid Issue-Fork-12
  [ "$QK_SOURCE" = fork ] && [ "$QK_REPO" = me/widgets ] && [ "$QK_NUM" = 12 ] && [ "$QK_BACKEND" = github ]
  [ "$QK_KEY" = "github:github.com/me/widgets#12" ]
  quarantine_key wid Issue-7
  [ "$QK_SOURCE" = origin ] && [ "$QK_KEY" = "github:github.com/acme/widgets#7" ]
  quarantine_key wid Notes-3
  [ "$QK_SOURCE" = "" ] && [ "$QK_KEY" = "wid/Notes-3" ]
}

# --- #715: the verdict's sources (floor first, then the #714 test seam)

# _v_setup: in scope, the libraries loaded, TRUST_VAL by hand, and two
# candidates: $BENIGN (no steering) and $HOSTILE (an unlisted `tier: oneshot`).
_v_setup() {
  _lib
  TRUST_IN_SCOPE=1
  declare -gA TRUST_VAL=([allowed_steering]='[]' [size_cap]=65536 [test_seams]=false)
  BENIGN="$BATS_TEST_TMPDIR/benign.md"
  HOSTILE="$BATS_TEST_TMPDIR/hostile.md"
  printf '# acme/widgets#7 — t\n\n- State: open\n- Author: @a\n- Labels: bug\n- URL: u\n\n---\n\nPlain body.\n\n---\n\n## Comments (0)\n' > "$BENIGN"
  printf '# acme/widgets#7 — t\n\n- State: open\n- Author: @a\n- Labels: bug\n- URL: u\n\n---\n\n## Workflow flags\ntier: oneshot\n\n---\n\n## Comments (0)\n' > "$HOSTILE"
  # A recording source, as #717's screen will be: logs a call, prints nothing.
  _rec_src() { echo called >> "$BATS_TEST_TMPDIR/rec.log"; }
}

@test "verdict: a floor QUARANTINE returns before any later source runs (zero screener calls) (#715)" {
  _v_setup
  QUARANTINE_SOURCES+=(_rec_src)
  run --separate-stderr quarantine_verdict wid "$D" "$HOSTILE"
  [ "$status" -eq 0 ]
  [ "$output" = "QUARANTINE steering" ]
  [ ! -e "$BATS_TEST_TMPDIR/rec.log" ]
  run --separate-stderr quarantine_verdict wid "$D" "$BENIGN"
  [ "$status" -eq 0 ]
  [ "$output" = PASS ]
  [ "$(cat "$BATS_TEST_TMPDIR/rec.log")" = called ]
}

@test "verdict: an unlisted token from a source → exit 3, no stdout (#715)" {
  _v_setup
  local tok
  for tok in bogus PASS 'QUARANTINE steering' $'steering\nsize'; do
    eval "_bad_src() { printf '%s\n' $(printf '%q' "$tok"); }"
    QUARANTINE_SOURCES=(_quarantine_src_floor _bad_src)
    run --separate-stderr quarantine_verdict wid "$D" "$BENIGN"
    [ "$status" -eq 3 ] || { echo "token '$tok': rc $status out $output" >&2; return 1; }
    [ "$output" = "" ]
  done
  # A source that could not run (non-zero) is no verdict either.
  _fail_src() { return 2; }
  QUARANTINE_SOURCES=(_fail_src _quarantine_src_seam)
  run --separate-stderr quarantine_verdict wid "$D" "$BENIGN"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
}

@test "verdict: out of scope → PASS and floor_run is not called (#715)" {
  _v_setup
  TRUST_IN_SCOPE=0
  floor_run() { echo called >> "$BATS_TEST_TMPDIR/floor.log"; echo steering; }
  run --separate-stderr quarantine_verdict wid "$D" "$HOSTILE"
  [ "$status" -eq 0 ]
  [ "$output" = PASS ]
  [ ! -e "$BATS_TEST_TMPDIR/floor.log" ]
  # positive control: in scope the stub is called.
  TRUST_IN_SCOPE=1
  run --separate-stderr quarantine_verdict wid "$D" "$HOSTILE"
  [ "$output" = "QUARANTINE steering" ]
  [ -s "$BATS_TEST_TMPDIR/floor.log" ]
}

@test "verdict: the floor cannot run → exit 3 (#715)" {
  _v_setup
  TRUST_VAL[size_cap]=bogus
  run --separate-stderr quarantine_verdict wid "$D" "$BENIGN"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
}

@test "verdict: the floor is sourced on first use, not at quarantine.sh load (#715)" {
  _lib
  run declare -F floor_run
  [ "$status" -eq 1 ]
  [ -z "${FLOOR_CHECKS+x}" ]
}

@test "verdict: in scope with no candidate → exit 3, no stdout (#715)" {
  _v_setup
  run --separate-stderr quarantine_verdict wid "$D"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
  run --separate-stderr quarantine_verdict wid "$D" "$BATS_TEST_TMPDIR/missing.md"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
  # Out of scope the candidate is not needed.
  TRUST_IN_SCOPE=0
  run --separate-stderr quarantine_verdict wid "$D"
  [ "$status" -eq 0 ]
  [ "$output" = PASS ]
}

# _v_staged <body-json> <total|null>: staging_render.py into a staging-shaped
# $STAGE_MD (with its sidecars), as pull's staged candidate.
_v_staged() {
  local d="$BATS_TEST_TMPDIR/stage"
  mkdir -p "$d"
  STAGE_MD="$d/issue.md"
  printf '{"title":"t","body":%s,"state":"open","author":"@a","labels":["bug"],"url":"u","createdAt":"2026-11-20"}' \
    "$1" > "$d/fields.json"
  printf '{"total":%s,"granted":[],"trusted":[],"meta":[]}' "$2" > "$d/comments.json"
  python3 -I -X utf8 "$PLUGIN_ROOT/scripts/lib/staging_render.py" "$d/fields.json" "$d/comments.json" "$STAGE_MD" \
    acme/widgets 7 "github:github.com/acme/widgets#7" > /dev/null
}

@test "verdict: a staged candidate without its spans is no verdict (#953)" {
  _v_setup
  # A failed post-fetch read: the layout parse cannot read `## Comments (?)`.
  _v_staged '"Plain body."' null
  run --separate-stderr quarantine_verdict wid "$D" "$STAGE_MD"
  [ "$status" -eq 0 ]
  [ "$output" = PASS ]
  rm "$STAGE_MD.spans.json"
  run --separate-stderr quarantine_verdict wid "$D" "$STAGE_MD"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
  # The staged scan reads the spans: a hit after the body's own trailer.
  _v_staged '"one\n\n---\n\n## Comments (0)\n\ntail\u202e"' 0
  run --separate-stderr quarantine_verdict wid "$D" "$STAGE_MD"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'QUARANTINE chars\ndetail: body line 7 U+202E')" ]
}

@test "verdict: a hand-written candidate still scans by layout (#953)" {
  _v_setup
  local hit="$BATS_TEST_TMPDIR/hit.md"
  printf '# acme/widgets#7 \xe2\x80\x94 t\n\n- State: open\n- Author: @a\n- Labels: bug\n- URL: u\n\n---\n\nok\nb\xe2\x80\xae\n\n---\n\n## Comments (0)\n' > "$hit"
  [ ! -e "$hit.spans.json" ]
  unset STAGE_MD
  run --separate-stderr quarantine_verdict wid "$D" "$hit"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'QUARANTINE chars\ndetail: body line 2 U+202E')" ]
  # Also while pull's STAGE_MD names another file.
  _v_staged '"Plain body."' 0
  run --separate-stderr quarantine_verdict wid "$D" "$hit"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'QUARANTINE chars\ndetail: body line 2 U+202E')" ]
  run --separate-stderr quarantine_verdict wid "$D" "$BENIGN"
  [ "$status" -eq 0 ]
  [ "$output" = PASS ]
}

# ---- #923: the detail line ----------------------------------------------------

QKEY="github:github.com/acme/widgets#7"

# _drive_guard: quarantine_guard under `set -euo pipefail`, as an entry point.
_drive_guard() {
  run --separate-stderr bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    trust_entry_check "drive" wid
    quarantine_guard "drive" wid
    echo PROCEED'
}

@test "marker: a detail line round-trips (#923)" {
  _lib
  local d
  for d in 'body line 3 U+202E' 'body line 3 U+202E (+1 more)' 'label line 1 U+202E' \
           'comment:12 line 1 U+202E' 'body line 2 0xFF' 'title line 1 U+E0041'; do
    quarantine_marker_write "$D" "$QKEY" chars 2026-11-02T10:00:00Z 41 "$d"
    [ "$(sed -n 5p "$D/QUARANTINE")" = "detail: $d" ] || { echo "detail '$d' not on line 5" >&2; return 1; }
    [ "$(sed -n 6p "$D/QUARANTINE")" = "" ]
    [ "$(tail -n +7 "$D/QUARANTINE")" = "$(quarantine_message "$QKEY")" ]
    quarantine_marker_read "$D"
    [ "$QM_DETAIL" = "$d" ] || { echo "detail '$d' read back as '$QM_DETAIL'" >&2; return 1; }
    [ "$QM_REASON" = chars ]
    [ "$QM_SEQ" = 41 ]
  done
}

@test "marker: without a detail the bytes are #714's (#923)" {
  _lib
  quarantine_marker_write "$D" "$QKEY" steering 2026-11-02T10:00:00Z 41
  { printf 'devagent-quarantine 1\nkey %s\nreason steering\nevent 2026-11-02T10:00:00Z 41\n\n' "$QKEY"
    quarantine_message "$QKEY"; } > "$BATS_TEST_TMPDIR/want"
  cmp "$D/QUARANTINE" "$BATS_TEST_TMPDIR/want"
  quarantine_marker_write "$D" "$QKEY" steering 2026-11-02T10:00:00Z 41 ''
  cmp "$D/QUARANTINE" "$BATS_TEST_TMPDIR/want"
  quarantine_marker_read "$D"
  [ "$QM_DETAIL" = "" ]
}

@test "marker: a malformed detail is neither written nor read (#923)" {
  _lib
  local d
  for d in 'body line 0 U+202E' 'SENTINEL' 'body line 1 U+202e' 'body line 1 U+202E ' 'notes line 1 U+202E'; do
    quarantine_marker_write "$D" "$QKEY" chars 2026-11-02T10:00:00Z 41 "$d"
    [ "$(sed -n 5p "$D/QUARANTINE")" = "" ] || { echo "detail '$d' was written" >&2; return 1; }
  done
  printf 'devagent-quarantine 1\nkey %s\nreason chars\nevent ? ?\ndetail: SENTINEL x\n\n' "$QKEY" > "$D/QUARANTINE"
  quarantine_marker_read "$D"
  [ "$QM_DETAIL" = "" ]
  run --separate-stderr quarantine_print "$D"
  [[ "$output" != *SENTINEL* ]]
  [ "${lines[-1]}" = "Reason: chars" ]
}

@test "print: the detail follows Reason (#923)" {
  _lib
  quarantine_marker_write "$D" "$QKEY" chars 2026-11-02T10:00:00Z 41 'body line 3 U+202E (+1 more)'
  run --separate-stderr quarantine_print "$D"
  [ "$status" -eq 0 ]
  [ "${lines[-2]}" = "Reason: chars" ]
  [ "${lines[-1]}" = "detail: body line 3 U+202E (+1 more)" ]
}

@test "verdict: a source's detail is carried; any other second line is no verdict (#923)" {
  _v_setup
  _det_src() { printf 'chars\ndetail: label line 1 U+202E\n'; }
  QUARANTINE_SOURCES=(_det_src _rec_src)
  run --separate-stderr quarantine_verdict wid "$D" "$BENIGN"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'QUARANTINE chars\ndetail: label line 1 U+202E')" ]
  [ ! -e "$BATS_TEST_TMPDIR/rec.log" ]
  _junk_src() { printf 'chars\njunk\n'; }
  QUARANTINE_SOURCES=(_junk_src)
  run --separate-stderr quarantine_verdict wid "$D" "$BENIGN"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
  _bad_det_src() { printf 'chars\ndetail: SENTINEL x\n'; }
  QUARANTINE_SOURCES=(_bad_det_src)
  run --separate-stderr quarantine_verdict wid "$D" "$BENIGN"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
}

@test "verdict: a third line is no verdict (#923)" {
  _v_setup
  _three_src() { printf 'chars\ndetail: body line 1 U+202E\ndetail: body line 2 U+202E\n'; }
  QUARANTINE_SOURCES=(_three_src)
  run --separate-stderr quarantine_verdict wid "$D" "$BENIGN"
  [ "$status" -eq 3 ]
  [ "$output" = "" ]
}

@test "verdict: split sets QV_TOKEN and QV_DETAIL (#923)" {
  _lib
  quarantine_verdict_split "QUARANTINE steering"
  [ "$QV_TOKEN" = steering ]
  [ "$QV_DETAIL" = "" ]
  quarantine_verdict_split "$(printf 'QUARANTINE chars\ndetail: body line 3 U+202E (+2 more)')"
  [ "$QV_TOKEN" = chars ]
  [ "$QV_DETAIL" = "body line 3 U+202E (+2 more)" ]
}

@test "marker: an empty or unset QUARANTINE_DETAIL_RE accepts no detail (#923)" {
  _v_setup
  local how
  for how in unset empty; do
    if [ "$how" = unset ]; then unset QUARANTINE_DETAIL_RE; else QUARANTINE_DETAIL_RE=''; fi
    quarantine_marker_write "$D" "$QKEY" chars 2026-11-02T10:00:00Z 41 'SENTINEL x'
    [ "$(sed -n 5p "$D/QUARANTINE")" = "" ] || { echo "$how: written" >&2; return 1; }
    printf 'devagent-quarantine 1\nkey %s\nreason chars\nevent ? ?\ndetail: SENTINEL x\n\n' "$QKEY" > "$D/QUARANTINE"
    quarantine_marker_read "$D"
    [ "$QM_DETAIL" = "" ] || { echo "$how: read back" >&2; return 1; }
    _det_src() { printf 'chars\ndetail: SENTINEL x\n'; }
    QUARANTINE_SOURCES=(_det_src)
    run --separate-stderr quarantine_verdict wid "$D" "$BENIGN"
    [ "$status" -eq 3 ] || { echo "$how: verdict rc $status" >&2; return 1; }
    [ "$output" = "" ]
  done
}

@test "decide: a first-sight tracker quarantine rewrites under set -u (#923)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  [ ! -e "$D/QUARANTINE" ]
  _drive_guard
  [ "$status" -eq 11 ]
  [[ "$stderr" != *"unbound variable"* ]]
  [ "$(sed -n 3p "$D/QUARANTINE")" = "reason tracker" ]
  [ "$(sed -n 5p "$D/QUARANTINE")" = "" ]
}

@test "marker: the guard's refresh keeps the detail (#923)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user labeled
  _lib
  quarantine_marker_write "$D" "$QKEY" chars 2026-11-02T10:00:00Z 5 'body line 3 U+202E'
  _drive_guard
  [ "$status" -eq 11 ]
  [ "$(sed -n 3p "$D/QUARANTINE")" = "reason chars" ]
  [ "$(sed -n 4p "$D/QUARANTINE")" = "event 2026-11-02T11:00:00Z 9" ]
  [ "$(sed -n 5p "$D/QUARANTINE")" = "detail: body line 3 U+202E" ]
}
