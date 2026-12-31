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

# _drive_with <guard-fn> [<arg>…]: _drive with any guard function and every
# argument passed through (#1047: a fourth argument, the scan declaration).
_drive_with() {
  run --separate-stderr bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    trust_entry_check "drive" wid
    "$1" "drive" wid "${@:2}"
    echo PROCEED' _ "$@"
}

_msg() { quarantine_message_text="$(bash -c 'source "$PLUGIN_ROOT/scripts/lib/refusals.sh"; quarantine_message "$1"' _ "$KEY")"; }

_sha() { sha256sum "$1" | cut -d' ' -f1; }

# _mark <dir> <key>: a screen QUARANTINE marker in <dir> under <key>.
_mark() { printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent ? ?\n' "$2" > "$1/QUARANTINE"; }

# _seed_comments: Issue-7 review comments, so a revise that gets past its
# guard and resolve appends a revision block.
_seed_comments() {
  mkdir -p "$D/revisions/r1"
  printf '# comments\n\n- fix the thing\n' > "$D/revisions/r1/comments.md"
}

# _slot7: the shared slot names Issue-7 (prepended: top-level keys precede tables).
_slot7() { printf 'active_issue = "Issue-7"\nissue_dir = "%s"\n' "$D" | cat - "$STATE" > "$STATE.n" && mv "$STATE.n" "$STATE"; }

# _snap / _restore: copy the devdoc and the state file aside, and put them back.
_snap() { SNAP="$BATS_TEST_TMPDIR/snap"; mkdir -p "$SNAP"; cp -a "$DEVDOC" "$SNAP/devdoc"; cp "$STATE" "$SNAP/state"; }
_restore() { rm -rf "$DEVDOC"; cp -a "$SNAP/devdoc" "$DEVDOC"; cp "$SNAP/state" "$STATE"; }

# _tq <verb> <toml> <key> [value]: the fail-loud TOML helper (#335), never sed -i.
_tq() { python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" "$@"; }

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

# _then_warning <text>: stderr is the five message lines, then exactly one more
# line, which holds <text> (#1048: the message comes first, byte for byte).
_then_warning() {
  _msg
  [ "$(head -n 5 <<<"$stderr")" = "$quarantine_message_text" ] || { echo "message not first: $stderr" >&2; return 1; }
  [ "$(wc -l <<<"$stderr")" -eq 6 ] || { echo "want 6 lines: $stderr" >&2; return 1; }
  [[ "$(sed -n 6p <<<"$stderr")" == *"$1"* ]] || { echo "line 6: $stderr" >&2; return 1; }
}

@test "guard: a failed re-apply warns after the message; the marker keeps the outstanding quarantine (#1048)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 1001 user unlabeled
  echo 4 > "$QB_DIR/transition.rc"
  echo "github.sh: label devagent:quarantine (quarantine) not found on acme/widgets" > "$QB_DIR/transition.err"
  _drive
  [ "$status" -eq 11 ]
  _then_warning "quarantine label could not be re-applied on acme/widgets#7 (exit 4; github.sh: label devagent:quarantine (quarantine) not found on acme/widgets)"
  [ "$(sed -n 4p "$D/QUARANTINE")" = "event 2026-11-02T10:00:00Z 5" ]
  # The next guarded call fails the same way and leaves the marker as it is.
  # It names the issue: the first call emptied the slot.
  local sha
  sha="$(_sha "$D/QUARANTINE")"
  _drive Issue-7
  [ "$status" -eq 11 ]
  _then_warning "could not be re-applied"
  [ "$(_sha "$D/QUARANTINE")" = "$sha" ]
}

@test "guard: a re-apply whose read-back lags records the write time and no sequence (#1048)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  qf_ev 2026-11-02T11:00:00Z 9 1001 user unlabeled
  touch "$QB_DIR/transition.silent"
  _drive
  [ "$status" -eq 11 ]
  [[ "$(sed -n 4p "$D/QUARANTINE")" =~ ^event\ [0-9TZ:-]+\ \?$ ]] || { cat "$D/QUARANTINE" >&2; return 1; }
  [ "$(sed -n 4p "$D/QUARANTINE")" != "event 2026-11-02T10:00:00Z ?" ]
}

@test "guard: a failed re-apply with no quarantine on the tracker leaves ? ? (#1048)" {
  qf_policy separate
  printf 'devagent-quarantine 1\nkey %s\nreason screen\nevent 2026-11-02T10:00:00Z 5\n' "$KEY" > "$D/QUARANTINE"
  echo 4 > "$QB_DIR/transition.rc"
  _drive
  [ "$status" -eq 11 ]
  _then_warning "could not be re-applied"
  [ "$(sed -n 4p "$D/QUARANTINE")" = "event ? ?" ]
}

@test "guard: an inherited QW_LINES is never printed (#1048)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  export QW_LINES=planted
  _msg
  _drive
  [ "$status" -eq 11 ]
  [ "$stderr" = "$quarantine_message_text" ]
}

# _marker_file: QUARANTINE is a regular file (no link) in the documented form,
# recording the quarantine at 10:00, and no temp file is left in the issue dir.
_marker_file() {
  [ -f "$D/QUARANTINE" ] && [ ! -L "$D/QUARANTINE" ] || { ls -la "$D" >&2; return 1; }
  [ "$(head -n 4 "$D/QUARANTINE")" = "devagent-quarantine 1
key $KEY
reason tracker
event 2026-11-02T10:00:00Z 5" ] || { cat "$D/QUARANTINE" >&2; return 1; }
  _no_temp
}
_no_temp() { [ -z "$(find "$D" -maxdepth 1 -name '.QUARANTINE.*')" ] || { ls -la "$D" >&2; return 1; }; }

@test "guard: a QUARANTINE directory that is empty or holds only temp files is replaced by a marker (#1048)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  _msg
  local shape
  for shape in empty temps; do
    rm -rf "$D/QUARANTINE"
    mkdir "$D/QUARANTINE"
    [ "$shape" = empty ] || touch "$D/QUARANTINE/.QUARANTINE.abcdef" "$D/QUARANTINE/.QUARANTINE.ghijkl"
    _drive Issue-7
    [ "$status" -eq 11 ] || { echo "$shape: rc=$status err=$stderr" >&2; return 1; }
    [ "$stderr" = "$quarantine_message_text" ] || { echo "$shape: $stderr" >&2; return 1; }
    _marker_file || { echo "$shape" >&2; return 1; }
  done
}

@test "guard: any other QUARANTINE directory is left and named in a warning, and the call refuses (#1048)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  # The subdirectory has a temp file's name but is a user's: never removed.
  mkdir -p "$D/QUARANTINE/.QUARANTINE.d"
  echo mine > "$D/QUARANTINE/notes"
  echo kept > "$D/QUARANTINE/.QUARANTINE.d/keep"
  touch "$D/QUARANTINE/.QUARANTINE.abcdef"
  local call
  for call in 1 2; do
    _drive Issue-7
    [ "$status" -eq 11 ] || { echo "call $call: rc=$status err=$stderr" >&2; return 1; }
    _then_warning "quarantine: $D/QUARANTINE is a directory that holds something else, so no marker was written; the issue stays held, and an operator must look at it"
    [ "$(ls -A "$D/QUARANTINE" | sort | tr '\n' ' ')" = ".QUARANTINE.d notes " ] || { ls -A "$D/QUARANTINE" >&2; return 1; }
    [ "$(cat "$D/QUARANTINE/notes")" = mine ]
    [ "$(cat "$D/QUARANTINE/.QUARANTINE.d/keep")" = kept ]
    _no_temp
  done
}

@test "guard: a QUARANTINE link to a directory is replaced and its target untouched (#1048)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  local target="$BATS_TEST_TMPDIR/target"
  mkdir "$target"
  echo kept > "$target/keep"
  touch "$target/.QUARANTINE.abcdef"
  ln -s "$target" "$D/QUARANTINE"
  _msg
  _drive
  [ "$status" -eq 11 ]
  [ "$stderr" = "$quarantine_message_text" ]
  _marker_file
  [ "$(ls -A "$target" | sort | tr '\n' ' ')" = ".QUARANTINE.abcdef keep " ]
}

@test "guard: out of trust scope a QUARANTINE directory refuses and is not touched (#1048)" {
  mkdir "$D/QUARANTINE"
  touch "$D/QUARANTINE/.QUARANTINE.abcdef"
  _msg
  _drive
  [ "$status" -eq 11 ]
  [ "$stderr" = "$quarantine_message_text" ]
  [ "$(ls -A "$D/QUARANTINE")" = .QUARANTINE.abcdef ]
  [ ! -s "$QB_DIR/calls" ]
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

# _unparsed: the guard over an events read that exits 0 and does not parse —
# with no marker a retry (10), with one a refusal that writes nothing.
_unparsed() {
  _drive
  [ "$status" -eq 10 ] || { echo "no marker: rc=$status err=$stderr" >&2; return 1; }
  [[ "$stderr" == *"events for acme/widgets#7 could not run (exit parse)"* ]]
  [ "$output" = "" ]
  [ ! -e "$D/QUARANTINE" ]
  _mark "$D" "$KEY"
  local sha
  sha="$(_sha "$D/QUARANTINE")"
  _msg
  _drive
  [ "$status" -eq 11 ] || { echo "marker: rc=$status err=$stderr" >&2; return 1; }
  [ "$stderr" = "$quarantine_message_text" ] || { echo "marker: err=$stderr" >&2; return 1; }
  run grep -c '^transition ' "$QB_DIR/calls"
  [ "$output" = 0 ]
  [ "$(_sha "$D/QUARANTINE")" = "$sha" ]
}

@test "guard: events output with no created record → rc 10, or rc 11 with a marker and no re-apply (#1048)" {
  qf_policy separate
  qf_history none
  printf 'garbage\n2026-11-02T10:00:00Z 5 2002 user labeled LA_x %s\n' "$QF_LABEL" > "$QB_DIR/events.tsv"
  _unparsed
}

@test "guard: an events field with an unknown escape gives the same two outcomes (#1048)" {
  qf_policy separate
  qf_rec 2026-11-02T10:00:00Z 5 2002 user labeled 'LA_x bad\q'
  _unparsed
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
  _seed_comments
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
  _mark "$DEVDOC/Issue-8" github:github.com/acme/widgets#8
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
    _mark "$DEVDOC/local-1" wid/local-1
  fi
}

_mark7() { _mark "$D" "$KEY"; }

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
  _mark "$DEVDOC/Issue-8" github:github.com/acme/widgets#8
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

@test "guard: resume of an unmapped issue is refused for the marked active issue, nothing written (#1047, #1280)" {
  _mark7
  _local1
  printf 'local-1 = true\n' >> "$STATE"
  _msg
  local st
  st="$(_sha "$STATE")"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/resume.sh" wid local-1
  [ "$status" -eq 11 ]
  [ "$stderr" = "$quarantine_message_text" ]
  [ "$(_sha "$STATE")" = "$st" ]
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
  _tq unset "$STATE" active_issue
  _tq unset "$STATE" issue_dir
  if grep -qE '^(active_issue|issue_dir) *=' "$STATE"; then echo "_empty_slot: slot not empty" >&2; return 1; fi
  touch -d '2026-01-01 00:00' "$DEVDOC/Issue-8/checklist.md"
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
  _slot7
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
  _drive_with quarantine_guard "" scan
  [ "$status" -eq 11 ]
  [ "$stderr" = "$quarantine_message_text" ]
}

@test "guard: an undeclared scan pick is nothing to check (#1047)" {
  _empty_slot
  _mark7
  _drive_with quarantine_guard ""
  [ "$status" -eq 0 ]; [ "$output" = PROCEED ]; [ "$stderr" = "" ]
  _drive_with quarantine_guard "" scna
  [ "$status" -eq 0 ]; [ "$output" = PROCEED ]; [ "$stderr" = "" ]
  _drive_with quarantine_guard_marker "" scan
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
  _drive_with quarantine_guard "" scan
  [ "$status" -eq 0 ]; [ "$output" = PROCEED ]
  grep -q '^whoami' "$QB_DIR/calls"
  run grep -cE '^(events|transition)' "$QB_DIR/calls"
  [ "$output" = 0 ]
  [ ! -e "$D/QUARANTINE" ]
  _mark7
  _drive_with quarantine_guard "" scan
  [ "$status" -eq 11 ]
  run grep -cE '^(events|transition)' "$QB_DIR/calls"
  [ "$output" = 0 ]
}

@test "guard: revise on a tracker-held scan pick with no marker reads no events, no issue_dir (#1047)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  _empty_slot
  _seed_comments
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/revise.sh" wid --no-chain
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -q '^## Revision 2' "$D/checklist.md"
  grep -q '^whoami' "$QB_DIR/calls"
  run grep -cE '^(events|transition)' "$QB_DIR/calls"
  [ "$output" = 0 ]
  [ ! -e "$D/QUARANTINE" ]
  # Marked instead: refused, no new block, still no tracker read.
  sed -i '/^## Revision 2/,$d' "$D/checklist.md"
  _mark7
  local cl
  cl="$(_sha "$D/checklist.md")"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/revise.sh" wid --no-chain
  [ "$status" -eq 11 ]
  [ "$(_sha "$D/checklist.md")" = "$cl" ]
  run grep -cE '^(events|transition)' "$QB_DIR/calls"
  [ "$output" = 0 ]
}

# _guarded <ere>: the scripts carrying a line that matches <ere>, by name minus
# .sh, over the same three globs as tests/quarantine-entry.bats's census.
_guarded() {
  grep -lE "$1" "$PLUGIN_ROOT"/scripts/*.sh "$PLUGIN_ROOT"/scripts/capture/*.sh "$PLUGIN_ROOT"/libexec/*.sh \
    | xargs -n1 basename | sed 's/\.sh$//' | sort
}

# _tree_sha <dir>: one hash over every file's path and bytes under <dir>.
_tree_sha() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1); }

@test "guard: no undeclared caller is refused for a scan pick or touches it (#1047)" {
  # Every script that carries a guard line is either a case here or a named
  # exemption, so a new guarded script fails this test until it is classified.
  local exempt="revise sync hold answer preship-deferred redraft review-wave post post-draft"
  # Exact statuses, the same on the baseline (23be8ddf) and with this change.
  local -A want=(
    [next]=1 [switch]=0 [resume]=0 [stuck]=1 [unstuck]=1 [park]=1 [cleanup]=1 [commit]=1 [ship]=1
    [mergetoall]=1 [mergemr]=1 [branch]=1 [spike]=1 [comments]=1 [analyze]=1
    [analyze-static]=1 [analyze-shellcheck]=1 [analyze-sanitizers]=1 [rebaseline]=1
    [transition-draft-start]=0 [quarantine-check]=0 [step-model]=3 [record-scope]=1
    [born-red]=1 [rederive]=1 [preship-evidence]=1 [wbs-estimate]=2 [run-suite]=1
    [claims-check]=2 [evidence-stamp]=1 [oneshot-zerodiff]=4 [preship-verified-head]=1
  )
  local -A argv=(
    [next]="wid" [switch]="wid Issue-8" [resume]="wid Issue-8" [stuck]="wid a-reason" [unstuck]="wid" [park]="wid"
    [cleanup]="wid" [commit]="wid" [ship]="wid" [mergetoall]="wid" [mergemr]="wid" [branch]="wid"
    [spike]="create wid" [comments]="wid" [analyze]="wid" [analyze-static]="wid"
    [analyze-shellcheck]="wid" [analyze-sanitizers]="wid" [rebaseline]="wid"
    [transition-draft-start]="wid" [quarantine-check]="wid" [step-model]="wid 2"
    [record-scope]="wid" [born-red]="wid" [rederive]="wid" [preship-evidence]="wid"
    [wbs-estimate]="confirm wid" [run-suite]="wid" [claims-check]="wid" [evidence-stamp]="wid"
    [oneshot-zerodiff]="wid" [preship-verified-head]="pin wid"
  )
  local guarded classified
  guarded="$(_guarded '^quarantine_(guard|guard_marker) "')"
  classified="$( { printf '%s\n' "${!want[@]}"; printf '%s\n' $exempt; } | sort)"
  [ "$guarded" = "$classified" ] || { diff <(echo "$guarded") <(echo "$classified") >&2; return 1; }
  # record-scope and born-red reach their issue reads only with these set
  # (their guard runs before the knob since #1098).
  _tq set-bool "$DA_HOME/config.toml" project.wid.commit_autostage true
  _tq set-bool "$DA_HOME/config.toml" project.wid.born_red true
  _empty_slot
  _mark7
  local s ran=0 bad="" got before
  _snap
  before="$(_tree_sha "$D")"
  for s in $(printf '%s\n' "${!want[@]}" | sort); do
    _restore
    # shellcheck disable=SC2086  # argv words
    run --separate-stderr timeout 60 bash "$PLUGIN_ROOT/scripts/$s.sh" ${argv[$s]}
    got="$status"
    [ "$got" = "${want[$s]}" ] || bad+=" $s:want=${want[$s]},got=$got"
    [[ "$stderr" != *QUARANTINED* ]] || bad+=" $s:QUARANTINED"
    [ "$(_tree_sha "$D")" = "$before" ] || bad+=" $s:touched-Issue-7"
    if [ "$s" = switch ] || [ "$s" = resume ]; then
      grep -qE '^active_issue *= *"Issue-8"' "$STATE" || bad+=" $s:slot-not-Issue-8"
    fi
    # Positive control: the slot naming the marked Issue-7 reaches the guard.
    _restore
    _slot7
    # shellcheck disable=SC2086
    run --separate-stderr timeout 60 bash "$PLUGIN_ROOT/scripts/$s.sh" ${argv[$s]}
    [ "$status" -eq 11 ] || bad+=" $s:control=$status"
    ran=$((ran + 1))
  done
  [ -z "$bad" ] || { echo "census:$bad" >&2; return 1; }
  [ "$ran" -eq 32 ]
}

@test "guard: the post-cleanup shape is refused on the leftover issue_dir's marker (#1047, #1277)" {
  # active_issue removed, issue_dir kept naming the marked Issue-7, which is the
  # directory a bare script acts on. #1047 recorded this as unchecked; #1277
  # checks it (tests/quarantine-leftover.bats has the census).
  _tq unset "$STATE" active_issue
  _mark7
  _msg
  local dd st
  dd="$(_tree_sha "$D")" st="$(_sha "$STATE")"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/stuck.sh" wid a-reason
  [ "$status" -eq 11 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$stderr" = "$quarantine_message_text" ]
  [ "$(_tree_sha "$D")" = "$dd" ]
  [ "$(_sha "$STATE")" = "$st" ]
}

@test "guard: sync with an empty slot makes no events call for a pinned marked issue (#1047)" {
  qf_policy separate
  _mark "$DEVDOC/Issue-8" github:github.com/acme/widgets#8
  _tq unset "$STATE" active_issue
  _tq set "$STATE" mr_url '"https://github.com/acme/widgets/pull/9"'
  DEVAGENT_ACTIVE_ISSUE=Issue-8 run --separate-stderr bash "$PLUGIN_ROOT/scripts/sync.sh" wid
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$stderr$output" != *QUARANTINED* ]]
  [ "$(qf_calls | tr '\n' ' ')" = "whoami " ]
}

# _refusal <token> <script>: the glob that <script>'s refusal of <token> must
# match in this fixture (Issue-7 marked and active). Each names the point where
# the id stops the script, not a later failure the fixture would cause with a
# usable id (no git repo, no mr.md): with a usable marked id every script
# reaches its guard instead (exit 11). revise refuses ./Issue-7 with no message
# (pre-existing, rulings declined-6), so only its empty stderr is matched.
_refusal() {
  case "$1:$2" in
  *:born-red|*:record-scope|*:transition-draft-start) echo "*no issue directory for $1*" ;;
  *:analyze|*:analyze-static|*:analyze-shellcheck|*:analyze-sanitizers|*:mergemr|*:mergetoall) echo '*issue_dir not set or missing*' ;;
  *:preship-evidence|*:preship-verified-head|*:rebaseline|*:rederive|*:ship|round-2:cleanup) echo '*issue_dir not set or missing*' ;;
  ./Issue-7:cleanup|*:quarantine-check|*:switch|*:resume) echo "QUARANTINED: $KEY *" ;;
  ./Issue-7:branch|./Issue-7:commit) echo '*issue dir not found:*' ;;
  ./Issue-7:claims-check|./Issue-7:comments|./Issue-7:evidence-stamp|./Issue-7:oneshot-zerodiff|./Issue-7:preship-deferred|./Issue-7:run-suite)
    echo "*issue arg './Issue-7' is not a valid issue id*" ;;
  ./Issue-7:hold|./Issue-7:answer) echo '*refused (usage)*' ;;
  ./Issue-7:park|./Issue-7:spike) echo "*invalid issue id './Issue-7'*" ;;
  ./Issue-7:revise) echo '' ;;
  ./Issue-7:redraft) echo '*refused (bad-issue)*' ;;
  round-2:redraft) echo '*refused (no-issue-dir)*' ;;
  ./Issue-7:review-wave) echo '*refused (bad-issue)*' ;;
  round-2:review-wave) echo '*COULD NOT RUN*' ;;
  ./Issue-7:post) echo '*refused (usage)*' ;;
  ./Issue-7:post-draft) echo '*usage: post-draft.sh*' ;;
  round-2:post-draft) echo '*no such issue directory: */round-2*' ;;
  round-2:post) echo '*refused (issue): the issue has no checklist*' ;;
  round-2:branch|round-2:comments|round-2:commit|round-2:park|round-2:spike|round-2:revise) echo '*issue dir not found: */round-2*' ;;
  round-2:claims-check|round-2:evidence-stamp|round-2:preship-deferred|round-2:run-suite) echo '*no issue directory for round-2*' ;;
  round-2:hold|round-2:answer) echo '*the issue has no checklist*' ;;
  round-2:oneshot-zerodiff) echo '*no issue to check*round-2*' ;;
  *:next) echo "next: '$1' is not an issue (a note goes after --)" ;;
  *:wbs-estimate) echo '*no issue resolved for wid*' ;;
  *) echo "<no refusal recorded for $1:$2>" ;;
  esac
}

@test "guard: every id-taking caller refuses an id the guard cannot use, writing nothing (#1047)" {
  # The guard checks the id it is given and nothing for an invalid one, so each
  # caller's own path must refuse an id it cannot act on, with its own message
  # (_refusal). The set is derived from the guard lines that pass an issue
  # argument; sync is exempt (its third argument is its own slot, it takes no id).
  local -A argv=(
    [analyze]="wid %s" [analyze-static]="wid %s" [analyze-shellcheck]="wid %s" [analyze-sanitizers]="wid %s"
    [answer]="wid %s 01 a"
    [branch]="wid %s" [cleanup]="wid %s" [commit]="wid %s" [comments]="wid %s" [evidence-stamp]="wid %s"
    [hold]="wid %s --step scope --no-ask" [oneshot-zerodiff]="wid %s" [claims-check]="wid %s"
    [mergemr]="wid %s" [park]="wid %s" [mergetoall]="wid %s" [preship-verified-head]="pin wid %s"
    [preship-evidence]="wid %s" [quarantine-check]="wid %s" [revise]="wid %s --no-chain" [resume]="wid %s"
    [spike]="create wid %s" [preship-deferred]="wid %s" [run-suite]="wid %s" [rebaseline]="wid %s"
    [rederive]="wid %s" [ship]="wid %s" [switch]="wid %s" [wbs-estimate]="confirm wid %s"
    [born-red]="wid %s" [record-scope]="wid %s" [transition-draft-start]="wid %s"
    [redraft]="wid %s"
    [review-wave]="wid %s mode"
    [next]="wid %s"
    [post]="wid %s --kind comment --target acme/widget#5 --file x --review y"
    [post-draft]="wid %s --record post-draft-5"
  )
  local derived classified
  derived="$(_guarded '^quarantine_(guard|guard_marker) "[^"]+" "[^"]+" "[^"]+')"
  classified="$( { printf '%s\n' "${!argv[@]}"; echo sync; } | sort)"
  [ "$derived" = "$classified" ] || { diff <(echo "$derived") <(echo "$classified") >&2; return 1; }
  _mark7
  local s tok ran=0 bad="" st dd
  _snap
  st="$(_sha "$STATE")"; dd="$(_tree_sha "$DEVDOC")"
  for tok in ./Issue-7 round-2; do
    for s in $(printf '%s\n' "${!argv[@]}" | sort); do
      _restore
      # shellcheck disable=SC2086  # argv words
      run --separate-stderr timeout 60 bash "$PLUGIN_ROOT/scripts/$s.sh" ${argv[$s]//%s/$tok}
      [ "$status" -ne 0 ] || bad+=" $s($tok):rc0"
      [ "$status" -ne 124 ] || bad+=" $s($tok):timeout"
      # shellcheck disable=SC2053  # the right side is a glob on purpose
      [[ "$stderr" == $(_refusal "$tok" "$s") ]] || bad+=" $s($tok):text=[${stderr:0:80}]"
      [ "$(_sha "$STATE")" = "$st" ] || bad+=" $s($tok):state"
      [ "$(_tree_sha "$DEVDOC")" = "$dd" ] || bad+=" $s($tok):devdoc"
      ran=$((ran + 1))
    done
  done
  [ -z "$bad" ] || { echo "census:$bad" >&2; return 1; }
  [ "$ran" -eq 74 ]
}

@test "guard: a slot value outside the id charset is checked, not skipped (#1047)" {
  # The base guard skipped such a slot (PROCEED); the shared walk takes the
  # state tier as it stands, so the guard checks it like the resolver does.
  _mark7
  _tq set "$STATE" active_issue '"./Issue-7"'
  [ "$(_resolve_both "")" = "Q=0:./Issue-7:$DEVDOC/./Issue-7 S=0:./Issue-7" ]
  _drive
  [ "$status" -eq 11 ]
  [ "$output" = "" ]
}

@test "guard: the caller's resolver globals survive a guard call (#1047)" {
  run --separate-stderr bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    ACTIVE_RESOLVED_ISSUE=s-issue ACTIVE_ISSUE_RESOLVED_FROM=s-from ACTIVE_ISSUE_RESOLVE_ERR=s-err
    trust_entry_check "drive" wid
    quarantine_guard "drive" wid Issue-8
    quarantine_guard "drive" wid Issue.7
    echo "$ACTIVE_RESOLVED_ISSUE $ACTIVE_ISSUE_RESOLVED_FROM $ACTIVE_ISSUE_RESOLVE_ERR"'
  [ "$status" -eq 0 ]
  [ "$output" = "s-issue s-from s-err" ]
}

# On a case-insensitive filesystem (Git Bash, macOS) issue-7 names Issue-7's
# directory; a symlink stands in for that alias on a case-sensitive one.
@test "guard: a case-variant alias of a mapped issue reads the tracker in scope (#1047)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  ln -s Issue-7 "$DEVDOC/issue-7"
  _msg
  local cl st
  cl="$(_sha "$D/checklist.md")"
  st="$(_sha "$STATE")"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/park.sh" wid issue-7
  [ "$status" -eq 11 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$stderr" = "$quarantine_message_text" ]
  grep -q '^events acme/widgets 7' "$QB_DIR/calls"
  [ "$(sed -n 2p "$D/QUARANTINE")" = "key $KEY" ]
  [ "$(_sha "$D/checklist.md")" = "$cl" ]
  run grep -qE '^issue-7 *=' "$STATE"
  [ "$status" -eq 1 ]
}

@test "guard: revise on a case-variant alias of a tracker-held issue is refused (#1047)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  ln -s Issue-7 "$DEVDOC/issue-7"
  _seed_comments
  local cl
  cl="$(_sha "$D/checklist.md")"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/revise.sh" wid issue-7 --no-chain
  [ "$status" -eq 11 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_sha "$D/checklist.md")" = "$cl" ]
}

@test "guard: a case-variant id that is a directory of its own reads no tracker (#1047)" {
  qf_policy separate
  qf_ev 2026-11-02T10:00:00Z 5 2002 user labeled
  mkdir -p "$DEVDOC/issue-8"
  cp "$DEVDOC/Issue-8/checklist.md" "$DEVDOC/issue-8/checklist.md"
  run --separate-stderr bash "$PLUGIN_ROOT/scripts/park.sh" wid issue-8
  [ "$status" -ne 11 ]
  [[ "$stderr" != *QUARANTINED* ]]
  [ "$(qf_calls | tr '\n' ' ')" = "whoami " ]
}
