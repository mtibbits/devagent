#!/usr/bin/env bats
# #719: the claim library (scripts/lib/claim.sh) at function level, and the
# fixtures its tests and tests/claim-pull.bats share.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

setup() { qf_project; }

teardown() { teardown_tmp_devagent_home; }

# ---- the shared fixtures ----------------------------------------------------

@test "fixture: trust_fixture_policy adds a claim label unless one is assigned (#719)" {
  local d="$BATS_TEST_TMPDIR/pol"
  [ "$TRUST_FIXTURE_CLAIM" = 'claim = "devagent:claimed"' ]
  # Third line, before any given line (which may open a table); the policy loads.
  trust_fixture_policy "$d/table" "${TRUST_FIXTURE_MIN[@]}" '[trackers.github]' 'host = "github.com"'
  [ "$(sed -n 3p "$d/table/policy.toml")" = "$TRUST_FIXTURE_CLAIM" ]
  [ "$(grep -c claim "$d/table/policy.toml")" -eq 1 ]
  run trust_py get "$d/table" claim
  [ "$status" -eq 0 ]
  [ "$output" = '"devagent:claimed"' ]
  # A given line assigns it: that one stands alone. A comment assigns nothing.
  trust_fixture_policy "$d/own" "${TRUST_FIXTURE_MIN[@]}" '  claim = "mine"'
  [ "$(grep -c claim "$d/own/policy.toml")" -eq 1 ]
  trust_fixture_policy "$d/comment" "${TRUST_FIXTURE_MIN[@]}" '# claim = later'
  [ "$(sed -n 3p "$d/comment/policy.toml")" = "$TRUST_FIXTURE_CLAIM" ]
  TRUST_FIXTURE_NO_CLAIM=1 trust_fixture_policy "$d/none"
  run ! grep -q claim "$d/none/policy.toml"
}

@test "fixture: the stub's claim write appends one labeled record (#719)" {
  local be="$DEVAGENT_ISSUE_BACKEND_DIR/github.sh" t=$'\t'
  qf_history none
  echo 2026-12-01T00:00:00Z > "$QB_DIR/clock"
  bash "$be" transition acme/widgets 9 claim --project wid
  [ "$(cat "$QB_DIR/events.tsv")" = "2026-12-01T00:00:00Z${t}1${t}1001${t}user${t}labeled${t}LA_c devagent:claimed" ]
  # Staged traffic lands around the write, once; claim.seq replaces the seq.
  echo pre > "$QB_DIR/claim.pre.tsv"; echo post > "$QB_DIR/claim.post.tsv"; echo '?' > "$QB_DIR/claim.seq"
  QB_WHOAMI=1003 bash "$be" transition acme/widgets 9 claim
  [ "$(sed -n '2p;4p' "$QB_DIR/events.tsv")" = $'pre\npost' ]
  [ "$(sed -n 3p "$QB_DIR/events.tsv")" = "2026-12-01T00:00:00Z${t}?${t}1003${t}user${t}labeled${t}LA_c devagent:claimed" ]
  [ ! -e "$QB_DIR/claim.pre.tsv" ] && [ ! -e "$QB_DIR/claim.post.tsv" ]
  # An issue's own file takes the record when it exists.
  : > "$QB_DIR/events.for-9.tsv"
  bash "$be" transition acme/widgets 9 claim
  [ "$(grep -c labeled "$QB_DIR/events.for-9.tsv")" -eq 1 ]
  [ "$(grep -c . "$QB_DIR/events.tsv")" -eq 4 ]
  # transition.silent: exit 0 and no record.
  touch "$QB_DIR/transition.silent"
  bash "$be" transition acme/widgets 9 claim
  [ "$(grep -c labeled "$QB_DIR/events.for-9.tsv")" -eq 1 ]
  # A stage's own exit file wins over transition.rc; each stage fails alone.
  echo 1 > "$QB_DIR/transition.rc"; echo 0 > "$QB_DIR/transition.on_draft_start.rc"; echo 4 > "$QB_DIR/transition.claim.rc"
  run bash "$be" transition acme/widgets 9 claim
  [ "$status" -eq 4 ]
  run bash "$be" transition acme/widgets 9 on_draft_start
  [ "$status" -eq 0 ]
  run bash "$be" transition acme/widgets 9 quarantine
  [ "$status" -eq 1 ]
  # state-exists answers for the claim label alone.
  echo 4 > "$QB_DIR/label.claim.rc"
  run bash "$be" state-exists acme/widgets devagent:claimed
  [ "$status" -eq 4 ]
  run bash "$be" state-exists acme/widgets "$QF_LABEL"
  [ "$status" -eq 0 ]
}

@test "fixture: the shim answers claim and on_draft_start itself (#719)" {
  trust_fixture_quarantine_shim
  local be="$DEVAGENT_ISSUE_BACKEND_DIR/github.sh" n
  n="$(bash "$be" events acme/widgets 9 | grep -c .)"
  bash "$be" transition acme/widgets 9 on_draft_start --project wid
  bash "$be" transition acme/widgets 9 claim --project wid
  [ "$(bash "$be" events acme/widgets 9 | grep -c .)" -eq $((n + 1)) ]
  bash "$be" events acme/widgets 9 | tail -n 1 | grep -q $'\t1001\tuser\tlabeled\tLA_c devagent:claimed$'
  [ ! -s "$QB_DIR/calls" ]   # no gh call was made
}

@test "fixture: qf_as_worker and qf_sleep_stub (#719)" {
  QF_WORKERS='"github:1001", "github:1003"' qf_policy separate
  run qf_as_worker 1003 bash -c 'echo "$QB_WHOAMI $QB_DIR"; grep devdoc_dir "$DA_HOME/config.toml"; cat "$HOME/.config/devagent/trust/policy.toml"'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "1003 $QB_DIR" ]
  [ "${lines[1]}" = "devdoc_dir = \"$BATS_TEST_TMPDIR/w1003/devDoc\"" ]
  [[ "$output" == *'"github:1003"'* ]]
  # Its devagent home is kept from one call to the next.
  qf_as_worker 1003 bash -c 'touch "$DA_HOME/state/kept"'
  qf_as_worker 1003 bash -c '[ -e "$DA_HOME/state/kept" ]'
  [ ! -e "$DA_HOME/state/kept" ]
  qf_sleep_stub
  bash -c 'sleep 2; sleep 30'
  [ "$(cat "$QB_DIR/sleep.calls")" = $'2\n30' ]
}
