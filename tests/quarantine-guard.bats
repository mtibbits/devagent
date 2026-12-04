#!/usr/bin/env bats
# #714 Task 5: quarantine_guard, the refusing guard every entry point calls on
# the line after trust_entry_check. Trust off it reads the marker alone; in
# scope it reads the tracker (one `events` read through the backend seam).

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

KEY="github:github.com/acme/widgets#7"

setup() {
  qf_project
  D="$DEVDOC/Issue-7"
  STATE="$DA_HOME/state/wid.toml"
}

teardown() { teardown_tmp_devagent_home; }

# _drive [<issue-arg>]: an entry point in miniature — trust_entry_check, then
# quarantine_guard on the next line, then PROCEED.
_drive() {
  run --separate-stderr bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    trust_entry_check "drive" wid
    quarantine_guard "drive" wid "${1:-}"
    echo PROCEED' _ "$@"
}

_msg() { quarantine_message_text="$(bash -c 'source "$PLUGIN_ROOT/scripts/lib/refusals.sh"; quarantine_message "$1"' _ "$KEY")"; }

_sha() { sha256sum "$1" | cut -d' ' -f1; }

@test "guard: no policy, no marker → rc 0, silent, no backend call" {
  _drive
  [ "$status" -eq 0 ]
  [ "$output" = PROCEED ]
  [ "$stderr" = "" ]
  [ ! -s "$QB_DIR/calls" ]
}

@test "guard: marker, trust off → rc 11, stderr == message" {
  printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent ? ?\n' "$KEY" > "$D/QUARANTINE"
  local st
  st="$(_sha "$STATE")"
  _msg
  _drive
  [ "$status" -eq 11 ]
  [ "$output" = "" ]
  [ "$stderr" = "$quarantine_message_text" ]
  [ ! -s "$QB_DIR/calls" ]
  [ "$(_sha "$STATE")" = "$st" ]
}

@test "guard: held, no marker → rc 11, marker reason tracker, slot cleared, parked list and glyphs unchanged" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  local cl
  cl="$(_sha "$D/checklist.md")"
  _msg
  _drive
  [ "$status" -eq 11 ]
  [ "$stderr" = "$quarantine_message_text" ]
  [ "$(head -n 4 "$D/QUARANTINE")" = "devagent-quarantine 1
key $KEY
reason tracker
event 2026-11-02T10:00:00Z 5" ]
  [ "$(qf_calls | tr '\n' ' ')" = "whoami events " ]
  run grep -E '^(active_issue|issue_dir) *=' "$STATE"
  [ "$status" -eq 1 ]
  grep -qE '^Issue-8 *= *true' "$STATE"
  run grep -E '^Issue-7 *=' "$STATE"
  [ "$status" -eq 1 ]
  [ "$(_sha "$D/checklist.md")" = "$cl" ]
}

@test "guard: held, label absent → one transition call" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 1001 user unlabeled
  echo 9 > "$QB_DIR/seq"
  echo 2026-11-02T12:00:00Z > "$QB_DIR/clock"
  _drive
  [ "$status" -eq 11 ]
  [ "$(grep -c '^transition ' "$QB_DIR/calls")" -eq 1 ]
  grep -qxF 'transition acme/widgets 7 quarantine --project wid' "$QB_DIR/calls"
}

@test "guard: a re-apply invalidates the memo; the refreshed marker carries the new Q time and seq" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 1001 user unlabeled
  echo 9 > "$QB_DIR/seq"
  echo 2026-11-02T12:00:00Z > "$QB_DIR/clock"
  _drive
  [ "$status" -eq 11 ]
  [ "$(qf_calls | tr '\n' ' ')" = "whoami events transition events " ]
  [ "$(sed -n 4p "$D/QUARANTINE")" = "event 2026-11-02T12:00:00Z 10" ]
}

@test "guard: a failed re-apply only warns; the marker reads ? ?" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 1001 user unlabeled
  echo 4 > "$QB_DIR/transition.rc"
  echo "github.sh: label devagent:quarantine (quarantine) not found on acme/widgets" > "$QB_DIR/transition.err"
  _msg
  _drive
  [ "$status" -eq 11 ]
  [[ "$stderr" == *"quarantine label could not be re-applied on acme/widgets#7 (exit 4; github.sh: label devagent:quarantine (quarantine) not found on acme/widgets)"* ]]
  [[ "$stderr" == *"$quarantine_message_text" ]]
  [ "$(sed -n 4p "$D/QUARANTINE")" = "event ? ?" ]
}

@test "guard: events rc 75 → rc 10, or rc 11 with a marker" {
  qf_policy separate
  echo 75 > "$QB_DIR/events.rc"
  _drive
  [ "$status" -eq 10 ]
  [[ "$stderr" == *"events for acme/widgets#7 could not run (exit 75)"* ]]
  [ ! -e "$D/QUARANTINE" ]
  printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent ? ?\n' "$KEY" > "$D/QUARANTINE"
  _msg
  _drive
  [ "$status" -eq 11 ]
  [ "$stderr" = "$quarantine_message_text" ]
}

@test "guard: a failed events read carries the backend's first stderr line, charset-reduced (a 404 is not silent)" {
  qf_policy separate
  echo 1 > "$QB_DIR/events.rc"
  printf 'gh: Not Found (HTTP 404) `$(x)` <b>\nsecond line\n' > "$QB_DIR/events.err"
  _drive
  [ "$status" -eq 10 ]
  [[ "$stderr" == *"events for acme/widgets#7 could not run (exit 1; gh: Not Found (HTTP 404) (x) b)"* ]]
  [[ "$stderr" != *"second line"* ]]
}

@test "guard: events rc 2 → rc 9" {
  qf_policy separate
  echo 2 > "$QB_DIR/events.rc"
  _drive
  [ "$status" -eq 9 ]
  [[ "$stderr" == *"the github backend has no events verb (exit 2)"* ]]
}

@test "guard: trusted-worker policy + marker → rc 9 (host first)" {
  # the loader refuses a worker that is also trusted, so whoami answers the
  # approver's id, as trust-entry.bats does.
  qf_policy separate
  printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent ? ?\n' "$KEY" > "$D/QUARANTINE"
  QB_WHOAMI=2002 _drive
  [ "$status" -eq 9 ]
  [[ "$stderr" == *"account github:2002 is in trusted_approvers"* ]]
  [[ "$stderr" != *QUARANTINED* ]]
}

@test "guard: unset quarantine key → rc 9 quarantine-unmapped" {
  trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/acme/widgets"]' \
    'worker_identities = ["github:1001"]' 'trusted_approvers = ["github:2002"]'
  _drive
  [ "$status" -eq 9 ]
  [[ "$stderr" == *"the trust policy sets no quarantine label; a scope cannot run without one"* ]]
  [ "$(qf_calls | tr '\n' ' ')" = "whoami " ]
}

@test "guard: invalid DEVAGENT_ACTIVE_ISSUE → rc 0, silent" {
  printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent ? ?\n' "$KEY" > "$D/QUARANTINE"
  DEVAGENT_ACTIVE_ISSUE='Issue.7' _drive
  [ "$status" -eq 0 ]
  [ "$output" = PROCEED ]
  [ "$stderr" = "" ]
}

@test "guard: released on tracker + marker + step mode → rc 11, no transition call" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent 2026-11-02T10:00:00Z 5\n' "$KEY" > "$D/QUARANTINE"
  _drive
  [ "$status" -eq 11 ]
  run grep -c '^transition ' "$QB_DIR/calls"
  [ "$output" = 0 ]
}

@test "guard: a marker that never read its record back re-applies even when the tracker reads released" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  echo 9 > "$QB_DIR/seq"
  echo 2026-11-02T12:00:00Z > "$QB_DIR/clock"
  printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent ? ?\n' "$KEY" > "$D/QUARANTINE"
  _drive
  [ "$status" -eq 11 ]
  [ "$(grep -c '^transition ' "$QB_DIR/calls")" -eq 1 ]
  [ "$(sed -n 3,4p "$D/QUARANTINE")" = "reason screen
event 2026-11-02T12:00:00Z 10" ]
}

@test "guard: released on tracker, no marker → rc 0" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 1001 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 2002 user unlabeled
  _drive
  [ "$status" -eq 0 ]
  [ "$output" = PROCEED ]
  [ ! -e "$D/QUARANTINE" ]
}

@test "guard: an unmapped token is the issue checked; an invalid one checks nothing (#1047)" {
  printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent ? ?\n' "$KEY" > "$D/QUARANTINE"
  _drive round-2
  [ "$status" -eq 0 ]
  [ "$output" = PROCEED ]
  [ "$stderr" = "" ]
  _drive "a reason"
  [ "$status" -eq 0 ]
  [ "$output" = PROCEED ]
  [ "$stderr" = "" ]
}

@test "guard: an explicit issue arg is the issue checked, not the active one" {
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#8\nreason screen\nevent ? ?\n' > "$DEVDOC/Issue-8/QUARANTINE"
  _drive Issue-8
  [ "$status" -eq 11 ]
  [[ "$stderr" == "QUARANTINED: github:github.com/acme/widgets#8 is held"* ]]
  _drive
  [ "$status" -eq 0 ]
}

@test "guard_dir: a marked dir refuses with the same bytes as guard" {
  printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent ? ?\n' "$KEY" > "$D/QUARANTINE"
  _msg
  run --separate-stderr bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    trust_entry_check_devdoc "drive" "$1"
    quarantine_guard_dir "drive" "$2"
    echo PROCEED' _ "$DEVDOC" "$D"
  [ "$status" -eq 11 ]
  [ "$stderr" = "$quarantine_message_text" ]
}

# ---- #1047 -------------------------------------------------------------------

@test "revise: an invalid issue arg changes nothing (#1047)" {
  # The seeded review comments make a revise that got past its own resolve
  # append a block; the dying resolver inside revise's "$( … || true)" is what
  # stops it.
  mkdir -p "$D/revisions/r1"
  printf '# comments\n\n- fix the thing\n' > "$D/revisions/r1/comments.md"
  local st cl
  st="$(_sha "$STATE")"
  cl="$(_sha "$D/checklist.md")"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/revise.sh" wid Issue.7 --no-chain
  [ "$status" -eq 1 ]
  [ "$(_sha "$STATE")" = "$st" ]
  [ "$(_sha "$D/checklist.md")" = "$cl" ]
}

@test "park: a path-like issue id is refused with nothing written (#1047)" {
  local st cl cl8
  st="$(_sha "$STATE")"
  cl="$(_sha "$D/checklist.md")"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/park.sh" wid ./Issue-7
  [ "$status" -eq 1 ]
  [ "$stderr" = "park.sh: invalid issue id './Issue-7' (allowed: A-Za-z0-9 _ -)" ]
  [ "$(_sha "$D/checklist.md")" = "$cl" ]
  [ "$(_sha "$STATE")" = "$st" ]
  # A marked parked issue named through a path is refused the same way.
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#8\nreason screen\nevent ? ?\n' > "$DEVDOC/Issue-8/QUARANTINE"
  cl8="$(_sha "$DEVDOC/Issue-8/checklist.md")"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/park.sh" wid ./Issue-8
  [ "$status" -eq 1 ]
  [ "$stderr" = "park.sh: invalid issue id './Issue-8' (allowed: A-Za-z0-9 _ -)" ]
  [ "$(_sha "$DEVDOC/Issue-8/checklist.md")" = "$cl8" ]
}

@test "spike: a path-like issue id is refused (#1047)" {
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/spike.sh" create wid ./Issue-7
  [ "$status" -eq 1 ]
  [ "$stderr" = "spike.sh: invalid issue id './Issue-7' (allowed: A-Za-z0-9 _ -)" ]
}

# _local1 [marker]: an unmapped issue dir local-1 (a copy of Issue-7's
# checklist), optionally marked under its own key wid/local-1.
_local1() {
  mkdir -p "$DEVDOC/local-1"
  cp "$D/checklist.md" "$DEVDOC/local-1/checklist.md"
  if [ "${1:-}" = marker ]; then
    printf 'devagent-quarantine 1\nkey wid/local-1\nreason screen\nevent ? ?\n' > "$DEVDOC/local-1/QUARANTINE"
  fi
}

_mark7() { printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent ? ?\n' "$KEY" > "$D/QUARANTINE"; }

@test "quarantine-check: a note token checks the active issue (#1047)" {
  _mark7
  _local1
  _msg
  local tok
  for tok in keep-it-small "fix: the thing" local-1; do
    run --separate-stderr bash "$PLUGIN_ROOT/scripts/quarantine-check.sh" wid "$tok"
    [ "$status" -eq 11 ]
    [ "$stderr" = "$quarantine_message_text" ]
  done
}

@test "quarantine-check: a mapped token is the issue checked, and a marked unmapped one is still a note (#1047)" {
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#8\nreason screen\nevent ? ?\n' > "$DEVDOC/Issue-8/QUARANTINE"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/quarantine-check.sh" wid Issue-8
  [ "$status" -eq 11 ]
  [[ "$stderr" == "QUARANTINED: github:github.com/acme/widgets#8 is held"* ]]
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/quarantine-check.sh" wid
  [ "$status" -eq 0 ]
  rm "$DEVDOC/Issue-8/QUARANTINE"
  _local1 marker
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/quarantine-check.sh" wid local-1
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
}

_msg_local1() { local1_message_text="$(bash -c 'source "$PLUGIN_ROOT/scripts/lib/refusals.sh"; quarantine_message wid/local-1')"; }

@test "guard: park refuses a marked unmapped issue under its own key (#1047)" {
  _local1 marker
  _msg_local1
  local st cl
  st="$(_sha "$STATE")"
  cl="$(_sha "$DEVDOC/local-1/checklist.md")"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/park.sh" wid local-1
  [ "$status" -eq 11 ]
  [ "$stderr" = "$local1_message_text" ]
  [ "$(_sha "$DEVDOC/local-1/checklist.md")" = "$cl" ]
  [ "$(_sha "$STATE")" = "$st" ]
}

@test "guard: park of an unmapped issue is not refused for the active issue's marker (#1047)" {
  _mark7
  _local1
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/park.sh" wid local-1
  [ "$status" -eq 0 ]
  [[ "$stderr" != *QUARANTINED* ]]
  grep -qE '^local-1 *= *true' "$STATE"
}

@test "guard: resume refuses a marked unmapped issue under its own key (#1047)" {
  _local1 marker
  _msg_local1
  printf 'local-1 = true\n' >> "$STATE"
  local st
  st="$(_sha "$STATE")"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/resume.sh" wid local-1
  [ "$status" -eq 11 ]
  [ "$stderr" = "$local1_message_text" ]
  [ "$(_sha "$STATE")" = "$st" ]
}

@test "guard: resume of an unmapped issue is not refused for the active issue's marker (#1047)" {
  # Only the absence of Issue-7's refusal is asserted: resume displacing a
  # marked active issue is a separate hole (imPlan-potentialFutureEnhancements).
  _mark7
  _local1
  printf 'local-1 = true\n' >> "$STATE"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/resume.sh" wid local-1
  [ "$status" -ne 11 ]
  [[ "$stderr" != *"$KEY"* ]]
}

@test "guard: a marked unmapped issue refuses in scope with no events read (#1047)" {
  qf_policy separate
  _local1 marker
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/park.sh" wid local-1
  [ "$status" -eq 11 ]
  [ "$(qf_calls | tr '\n' ' ')" = "whoami " ]
}

# _empty_slot: no active_issue and no issue_dir in the state file; Issue-8's
# checklist aged, so the scan picks Issue-7.
_empty_slot() {
  sed -i -E '/^(active_issue|issue_dir) *=/d' "$STATE"
  touch -d '2026-01-01 00:00' "$DEVDOC/Issue-8/checklist.md"
}

# _drive4 <guard-fn> <issue-arg> [<declaration>]: _drive with a fourth argument.
_drive4() {
  run --separate-stderr bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    trust_entry_check "drive" wid
    "$1" "drive" wid "$2" "${3:-}"
    echo PROCEED' _ "$@"
}

# _resolve_both <arg> [<pin>] [<declaration>]: the guard's resolve and the
# shared resolver, each in a fresh shell: "Q=<rc>:<QG_ISSUE>:<QG_DIR> S=<rc>:<issue>".
_resolve_both() {
  local libs='for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done'
  local q s src_rc=0
  q="$(DEVAGENT_ACTIVE_ISSUE="${2:-}" bash -c "$libs"'; rc=0; _quarantine_resolve wid "$1" "$2" || rc=$?; echo "$rc:$QG_ISSUE:$QG_DIR"' _ "$1" "${3:-}")"
  s="$(DEVAGENT_ACTIVE_ISSUE="${2:-}" bash -c "$libs"'; rc=0; active_resolve_issue_src wid "$1" || rc=$?; echo "$rc:$ACTIVE_RESOLVED_ISSUE"' _ "$1" 2>/dev/null)" || src_rc=$?
  [ "$src_rc" -eq 0 ] || s="exit$src_rc"
  echo "Q=$q S=$s"
}

@test "resolve: _quarantine_resolve names the issue active_resolve_issue_src names (#1047)" {
  _local1
  local rows=0
  _row() { rows=$((rows + 1)); local got; got="$(_resolve_both "$2" "${3:-}" "${4:-}")"; [ "$got" = "$1" ] || { echo "row $rows: want [$1] got [$got]" >&2; return 1; }; }
  _row "Q=0:Issue-8:$DEVDOC/Issue-8 S=0:Issue-8" Issue-8
  _row "Q=0:local-1:$DEVDOC/local-1 S=0:local-1" local-1
  _row "Q=0:round-2:$DEVDOC/round-2 S=0:round-2" round-2
  _row "Q=0:Issue-8:$DEVDOC/Issue-8 S=0:Issue-8" Issue-8 local-1
  _row "Q=0:Issue-8:$DEVDOC/Issue-8 S=0:Issue-8" "" Issue-8
  _row "Q=0:Issue-7:$DEVDOC/Issue-7 S=0:Issue-7" ""
  # Invalid ids: the guard resolves nothing, the shared form dies.
  _row "Q=1:: S=exit1" "" Issue.7
  _row "Q=1:: S=exit1" Issue.7
  _row "Q=1:: S=exit1" "a note"
  # Empty slot (no issue_dir): a caller that declares scan is checked on the
  # scan pick; an undeclared one is not.
  _empty_slot
  _row "Q=0:Issue-7:$DEVDOC/Issue-7 S=0:Issue-7" "" "" scan
  _row "Q=1:: S=0:Issue-7" ""
  # Empty slot and no incomplete checklist: neither resolves.
  sed -i 's/- \[ \]/- [x]/' "$D/checklist.md" "$DEVDOC/Issue-8/checklist.md" "$DEVDOC/local-1/checklist.md"
  _row "Q=1:: S=1:" ""
  [ "$rows" -eq 12 ]
  # The invalid rows reach no marked issue through the guard either.
  _mark7
  state_set_slot() { printf 'active_issue = "Issue-7"\nissue_dir = "%s"\n' "$D" | cat - "$STATE" > "$STATE.n" && mv "$STATE.n" "$STATE"; }
  state_set_slot
  _drive Issue.7
  [ "$status" -eq 0 ]; [ "$output" = PROCEED ]; [ "$stderr" = "" ]
  _drive "a note"
  [ "$status" -eq 0 ]; [ "$output" = PROCEED ]; [ "$stderr" = "" ]
  export DEVAGENT_ACTIVE_ISSUE=Issue.7
  _drive
  unset DEVAGENT_ACTIVE_ISSUE
  [ "$status" -eq 0 ]; [ "$output" = PROCEED ]; [ "$stderr" = "" ]
}

@test "guard: a declared scan pick is checked marker-only, no issue_dir (#1047)" {
  _empty_slot
  _mark7
  _msg
  _drive4 quarantine_guard "" scan
  [ "$status" -eq 11 ]
  [ "$stderr" = "$quarantine_message_text" ]
}

@test "guard: an undeclared scan pick is nothing to check (#1047)" {
  _empty_slot
  _mark7
  _drive4 quarantine_guard ""
  [ "$status" -eq 0 ]; [ "$output" = PROCEED ]; [ "$stderr" = "" ]
  _drive4 quarantine_guard "" scna
  [ "$status" -eq 0 ]; [ "$output" = PROCEED ]; [ "$stderr" = "" ]
  _drive4 quarantine_guard_marker "" scan
  [ "$status" -eq 0 ]; [ "$output" = PROCEED ]; [ "$stderr" = "" ]
}

@test "guard: next with an empty slot reads no events for a scan pick (#1047)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  _empty_slot
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/next.sh" wid
  [ "$status" -eq 1 ]
  [[ "$stderr$output" == *"No active issue for project 'wid'"* ]]
  [ "$(qf_calls | tr '\n' ' ')" = "whoami " ]
  [ ! -e "$D/QUARANTINE" ]
}

@test "guard: a declared scan pick held on the tracker with no marker makes no network call (#1047)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  _empty_slot
  _drive4 quarantine_guard "" scan
  [ "$status" -eq 0 ]; [ "$output" = PROCEED ]
  grep -q '^whoami' "$QB_DIR/calls"
  run grep -cE '^(events|transition)' "$QB_DIR/calls"
  [ "$output" = 0 ]
  [ ! -e "$D/QUARANTINE" ]
  _mark7
  _drive4 quarantine_guard "" scan
  [ "$status" -eq 11 ]
  run grep -cE '^(events|transition)' "$QB_DIR/calls"
  [ "$output" = 0 ]
}
