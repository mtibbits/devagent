#!/usr/bin/env bats
# tests/claim-pull.bats — #719 end to end: under a trust policy in scope the real
# pull.sh refuses a ticket another worker holds before it fetches it, and
# claims a free one, verified in the tracker's history, before issue.md is
# written. The holder rules' rows are tests/claim-lib.bats's; these are pull's.
# Fixtures: #714's quarantine project (qf_project) with two workers, 1001 (this
# one) and 1003, each pulling into its own devdoc (qf_as_worker) over one stub.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

CLAIM="devagent:claimed"
KEY="github:github.com/acme/widgets#9"

UNOWNED="carries the claim label, but no worker this policy lists holds it."

setup() {
  qf_project
  cp "$DA_HOME/state/wid.toml" "$BATS_TEST_TMPDIR/state.inwork"
  qf_empty_slot
  qf_sleep_stub
  STATE="$DA_HOME/state/wid.toml"
  cp "$STATE" "$BATS_TEST_TMPDIR/state.start"
  PULL="$PLUGIN_ROOT/scripts/pull.sh"
  STAGING="$DA_HOME/state/staging"
  QF_WORKERS='"github:1001", "github:1003"'
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/refusals.sh"
  unset DEVAGENT_TEST_QUARANTINE GH_STUB_BODY_JSON GH_STUB_LABELS_JSON GH_STUB_COMMENTS_JSON GH_STUB_TITLE_JSON
  run ! bash -c 'env | grep -E "^DEVAGENT_GITHUB_LABEL_"'
}

teardown() { teardown_tmp_devagent_home; }

# _pull [<worker>]: pull Issue-9, as worker 1001 unless another is given.
_pull() {
  if [ "${1:-1001}" = 1001 ]; then run --separate-stderr "$PULL" wid origin 9
  else run --separate-stderr qf_as_worker "$1" "$PULL" wid origin 9; fi
}

# _rc <code> [<leg>]: the last pull's exit.
_rc() { [ "$status" -eq "$1" ] || { echo "${2:-}: rc=$status, want $1; stderr=$stderr" >&2; return 1; }; }

# _elsewhere <the first line's end>: stderr holds the three lines, byte for byte.
_elsewhere() {
  local want="CLAIMED ELSEWHERE: ${2:-$KEY} $1
Do not remove or override another worker's claim. Pick another ticket.
A stale claim is released by a person on the tracker."
  [[ $'\n'"$stderr"$'\n' == *$'\n'"$want"$'\n'* ]] || { echo "stderr: $stderr" >&2; return 1; }
}

# _nothing_written [<devdoc>]: no issue dir, no staged text, no claims entry.
_nothing_written() {
  [ ! -e "${1:-$DEVDOC}/Issue-9" ] || { ls -la "${1:-$DEVDOC}/Issue-9" >&2; return 1; }
  [ ! -e "$STAGING" ] || [ -z "$(ls -A "$STAGING")" ] || { ls -A "$STAGING" >&2; return 1; }
  ! grep -q claims "$STATE" || { cat "$STATE" >&2; return 1; }
}

# _verbs: the call log as verbs; a transition with its stage, the gh-stub's
# issue view (pull's fetch) as `fetch`.
_verbs() {
  sed -E 's/^\[issue\] \[view\].*/fetch/; s/^transition [^ ]+ [^ ]+ ([a-z_]+).*/transition:\1/; s/^events --kinds.*/kinds/' \
    "$QB_DIR/calls" | cut -d' ' -f1 | tr '\n' ' '
}

_claims() { grep -c '^transition .* claim ' "$QB_DIR/calls" || true; }

# _reset: a ticket with no record of the test's own, and no pull of it yet.
_reset() {
  rm -rf "$QB_DIR"/events.tsv "$QB_DIR"/events.n "$QB_DIR"/seq "$QB_DIR"/claim.* "$QB_DIR"/transition.* "$QB_DIR"/label.* \
    "$QB_DIR"/sleep.calls "$DEVDOC/Issue-9" "$BATS_TEST_TMPDIR/w1003"
  cp "$BATS_TEST_TMPDIR/state.start" "$STATE"
  : > "$QB_DIR/calls"
}

@test "pull claim: same-second race, both orders, exactly one worker proceeds and the next pulls agree" {
  qf_policy separate
  # 1001's record comes first; 1003's lands right after it.
  qf_claim_rec 0 2 1003 L > "$QB_DIR/claim.post.tsv"
  _pull; _rc 0 "1001 first"
  _pull 1003; _rc 8 "1003 second"
  _elsewhere "is held by github:1001."
  [ ! -e "$BATS_TEST_TMPDIR/w1003/devDoc/Issue-9" ]
  _pull; _rc 0 "1001 again"
  _pull 1003; _rc 8 "1003 again"
  # 1003's record comes first; 1001 already saw no holder, writes, and loses.
  _reset
  qf_claim_rec 0 1 1003 L > "$QB_DIR/claim.pre.tsv"; echo 1 > "$QB_DIR/seq"
  _pull; _rc 8 "1001 second"
  _elsewhere "is held by github:1003."
  [ "$(_claims)" -eq 1 ]
  _nothing_written
  _pull 1003; _rc 0 "1003 first"
  _pull; _rc 8 "1001 again"
  _pull 1003; _rc 0 "1003 again"
  [ "$(_claims)" -eq 1 ]
}

@test "pull claim: seq ? on a same-second pair exits 8 for both workers" {
  qf_policy separate
  echo '?' > "$QB_DIR/claim.seq"
  qf_claim_rec 0 '?' 1003 L > "$QB_DIR/claim.post.tsv"
  _pull; _rc 8 1001
  _elsewhere "has same-second claims with no known order."
  _nothing_written
  _pull 1003; _rc 8 1003
  _elsewhere "has same-second claims with no known order."
}

@test "pull claim: JIRA-shaped race through pull.sh, both orders" {
  # A plugin copy whose jira.sh answers issue-fields (#900 adds the real one),
  # and the stub as the jira backend behind the seam.
  local P2="$BATS_TEST_TMPDIR/plugin-jira"
  local A=5b10ac8d82e05b22cc7d1001 B=5b10ac8d82e05b22cc7d1003 V=5b10ac8d82e05b22cc7d2002 R=5b10ac8d82e05b22cc7d3003
  mkdir -p "$P2"
  cp -r "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/templates" "$P2/"
  # shellcheck disable=SC2016  # the copy's text
  printf '#!/usr/bin/env bash\n[ "$1" = issue-fields ] || exit 2\nexec "$(dirname "$0")/github.sh" issue-fields acme/widgets "$3"\n' > "$P2/scripts/issue/jira.sh"
  "$PLUGIN_ROOT/scripts/issue/github.sh" events --kinds acme/widgets > "$QB_DIR/kinds.tsv"
  trust_fixture_history | sed "s/3003/$R/; s/2002/$V/" > "$QB_DIR/events.base.tsv"
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.wid.issue_source.backend jira
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.wid.issue_source.repo PROJ
  qf_jira "$V" "$A" "$B"
  PULL="$P2/scripts/pull.sh"
  _jpull() { run --separate-stderr qf_as_worker "$1" "$PULL" wid origin 9; }
  local first lose
  for first in "$A" "$B"; do
    rm -rf "$QB_DIR/events.tsv" "$QB_DIR/seq" "$BATS_TEST_TMPDIR/w$A" "$BATS_TEST_TMPDIR/w$B"
    if [ "$first" = "$A" ]; then lose="$B"; qf_claim_rec 0 2 "$B" L > "$QB_DIR/claim.post.tsv"
    else lose="$A"; qf_claim_rec 0 1 "$B" L > "$QB_DIR/claim.pre.tsv"; echo 1 > "$QB_DIR/seq"; fi
    _jpull "$A"
    if [ "$first" = "$A" ]; then _rc 0 "A first"; else _rc 8 "A second"; fi
    _jpull "$first"; _rc 0 "$first again"
    _jpull "$lose"; _rc 8 "$lose loses"
    [[ "$stderr" == *" is held by jira:$first."* ]]
    [ ! -e "$BATS_TEST_TMPDIR/w$lose/devDoc/Issue-9" ]
  done
}

@test "pull claim: hosts whose policies list different workers refuse each other's claims" {
  local first
  for first in 1001 1003; do
    _reset
    QF_WORKERS='"github:1001"' qf_policy separate
    if [ "$first" = 1001 ]; then qf_claim_rec 0 2 1003 L > "$QB_DIR/claim.post.tsv"
    else qf_claim_rec 0 1 1003 L > "$QB_DIR/claim.pre.tsv"; echo 1 > "$QB_DIR/seq"; fi
    _pull
    if [ "$first" = 1001 ]; then _rc 0 "1001 first"
    else _rc 8 "1001 second"; _elsewhere "$UNOWNED"; _nothing_written; fi
    QF_WORKERS='"github:1003"' qf_policy separate
    _pull 1003
    if [ "$first" = 1003 ]; then _rc 0 "1003 first"; else _rc 8 "1003 second"; _elsewhere "$UNOWNED"; fi
  done
}

@test "pull claim: a non-holder worker's removal does not reset the holder" {
  qf_policy separate
  { qf_claim_rec 1 1 1003 L; qf_claim_rec 2 2 1001 U; } > "$QB_DIR/events.tsv"
  _pull; _rc 8
  _elsewhere "is held by github:1003."
  [ "$(_claims)" -eq 0 ]
}

@test "pull claim: held refusals exit 8 before the fetch and write nothing" {
  qf_policy separate 'later_stages = ["In Review"]'
  local row want
  while IFS='|' read -r row want; do
    _reset
    case "$row" in
      held) qf_claim_rec 1 1 1003 L ;;
      later) qf_claim_rec 1 1 4004 L 'LA_r In Review' ;;
      closed) qf_claim_rec 1 1 4004 transitioned '? closed' ;;
      assigned) qf_claim_rec 1 1 4004 assigned 1003 ;;
      ambiguous) qf_claim_rec 1 '?' 1001 L; qf_claim_rec 1 '?' 1003 L ;;
      unowned) qf_claim_rec 1 1 4004 L ;;
    esac > "$QB_DIR/events.tsv"
    _pull; _rc 8 "$row"
    _elsewhere "$want"
    _nothing_written
    local calls; calls="$(_verbs)"
    [ "${calls//kinds /}" = "whoami state-exists events " ] || { echo "$row: $calls" >&2; false; }
  done <<'ROWS'
held|is held by github:1003.
later|is in a later stage.
closed|is closed.
assigned|is assigned to another worker, github:1003.
ambiguous|has same-second claims with no known order.
unowned|carries the claim label, but no worker this policy lists holds it.
ROWS
}

@test "pull claim: assignment to a person does not hold" {
  qf_policy separate
  qf_claim_rec 1 1 4004 assigned 4004 > "$QB_DIR/events.tsv"
  _pull; _rc 0
  [ "$(_claims)" -eq 1 ]
}

@test "pull claim: held by whoami proceeds with no second claim write" {
  qf_policy separate
  qf_claim_rec 1 41 1001 L > "$QB_DIR/events.tsv"
  _pull; _rc 0
  run ! grep -q '^transition' "$QB_DIR/calls"
  grep -qF "trust: claim $KEY holder=github:1001 seq=41 kept" "$DEVDOC/Issue-9/checklist.md"
  [ "$(qf_get claims.Issue-9)" = github:1001 ]
}

@test "pull claim: the holder in a later stage is not refused" {
  qf_policy separate 'later_stages = ["In Review"]'
  { qf_claim_rec 1 41 1001 L; qf_claim_rec 2 42 4004 L 'LA_r In Review'; } > "$QB_DIR/events.tsv"
  _pull; _rc 0
  [[ "$stderr" == *"holder=github:1001 seq=41 kept"* ]]
  run ! grep -q '^transition' "$QB_DIR/calls"
}

@test "pull claim: a held ticket assigned to another worker refuses both" {
  qf_policy separate
  { qf_claim_rec 1 41 1001 L; qf_claim_rec 2 42 4004 assigned 1003; } > "$QB_DIR/events.tsv"
  _pull; _rc 8 holder
  _elsewhere "is assigned to another worker, github:1003."
  _nothing_written
  _pull 1003; _rc 8 assignee
  _elsewhere "is held by github:1001."
}

@test "pull claim: a claim label that is also a stage label exits 9 before the fetch" {
  local stage
  for stage in on_draft_start on_ship on_merge; do
    _reset
    python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" "project.wid.issue_workflow.$stage" "DevAgent:Claimed"
    qf_policy separate
    _pull; _rc 9 "$stage"
    [[ "$stderr" == *"the claim label $CLAIM is also the project's $stage label; a transition would remove the claim"* ]]
    _nothing_written
    run ! grep -qE '^(transition|\[issue\])' "$QB_DIR/calls"
    python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/config.toml" "project.wid.issue_workflow.$stage"
  done
}

# _released_in_work: Issue-7, quarantined in work on branch feat/7-widgets, and
# released by the approver; its context is saved and the slot is empty.
_released_in_work() {
  _reset
  rm -f "$DEVDOC/Issue-7/QUARANTINE"
  cp "$BATS_TEST_TMPDIR/state.inwork" "$STATE"
  qf_ev 2026-11-02T09:00:00Z 5 1001 user labeled
  run bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    trust_entry_check next wid; quarantine_guard next wid'
  [ "$status" -eq 11 ]
  [ -e "$DEVDOC/Issue-7/QUARANTINE" ]
  qf_ev 2026-11-02T09:30:00Z 9 2002 user unlabeled
  echo 9 > "$QB_DIR/seq"
}

@test "pull claim: a refusal after a release leaves no marker, and the next pull restores the context" {
  local row want
  while read -r row want; do
    qf_policy separate 'later_stages = ["In Review"]'
    _released_in_work
    case "$row" in
      unmapped) TRUST_FIXTURE_NO_CLAIM=1 qf_policy separate ;;
      flake) echo 1 > "$QB_DIR/label.claim.rc" ;;
      later) qf_claim_rec 1 41 4004 L 'LA_r In Review' >> "$QB_DIR/events.tsv" ;;
      write) echo 1 > "$QB_DIR/transition.claim.rc" ;;
      fetch) export GH_STUB_CASE=fail ;;
    esac
    run --separate-stderr "$PULL" wid origin 7; _rc "$want" "$row"
    # The release stands: no marker holds the issue, and the state remembers it.
    [ ! -e "$DEVDOC/Issue-7/QUARANTINE" ] || { echo "$row: marker kept" >&2; false; }
    [ "$(qf_get released.Issue-7)" = true ] || { echo "$row: no released entry" >&2; false; }
    unset GH_STUB_CASE
    rm -f "$QB_DIR/label.claim.rc" "$QB_DIR/transition.claim.rc"
    [ "$row" != later ] || qf_claim_rec 30 77 4004 U 'LA_r In Review' >> "$QB_DIR/events.tsv"
    qf_policy separate 'later_stages = ["In Review"]'
    run --separate-stderr "$PULL" wid origin 7; _rc 0 "$row, retry"
    qf_absent released.Issue-7
    [ "$(qf_get active_issue)" = Issue-7 ]
    [ "$(qf_get branch)" = feat/7-widgets ] || { echo "$row: branch [$(qf_get branch)]" >&2; false; }
  done <<< $'unmapped 9\nflake 10\nlater 8\nwrite 10\nfetch 1'
}

# _cleanup_guard: what cleanup does first on Issue-7.
_cleanup_guard() {
  run bash -c '
    set -euo pipefail
    for l in paths io config state active trust quarantine; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    trust_entry_check cleanup wid; quarantine_guard cleanup wid Issue-7'
}

@test "pull claim: a released issue whose ticket is closed, or held elsewhere, does not stay quarantined" {
  local row
  for row in closed held; do
    QF_WORKERS='"github:1001", "github:1003"' qf_policy separate
    _released_in_work
    case "$row" in
      closed) qf_rec 2026-11-02T09:40:00Z 10 4004 user transitioned '? closed' ;;
      held) qf_claim_rec 1 41 1003 L >> "$QB_DIR/events.tsv" ;;
    esac
    _cleanup_guard
    [ "$status" -eq 11 ] || { echo "$row: guard before the pull rc=$status" >&2; false; }
    run --separate-stderr "$PULL" wid origin 7; _rc 8 "$row"
    _cleanup_guard
    [ "$status" -eq 0 ] || { echo "$row: guard after the pull rc=$status $output" >&2; false; }
  done
}

@test "pull claim: a question held before a quarantine can be answered after the release" {
  qf_policy separate
  _reset
  cp "$BATS_TEST_TMPDIR/state.inwork" "$STATE"
  printf '## Question\n\nWhich way?\n\n## Impediment\n\nscope: two ways.\n\n## Options\n\n- `a` (recommended) This way.\n- `b` That way.\n\n## Evidence\n\nimPlan.md\n' \
    > "$BATS_TEST_TMPDIR/q.md"
  DEVAGENT_UNATTENDED=1 run "$PLUGIN_ROOT/scripts/hold.sh" wid Issue-7 --step scope --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ -e "$DEVDOC/Issue-7/STUCK" ]
  qf_ev 2026-11-02T09:00:00Z 5 4004 user labeled
  run "$PLUGIN_ROOT/scripts/answer.sh" wid Issue-7 01 a
  [ "$status" -eq 11 ]
  qf_ev 2026-11-02T09:30:00Z 9 2002 user unlabeled
  echo 9 > "$QB_DIR/seq"
  run --separate-stderr "$PULL" wid origin 7; _rc 12
  run "$PLUGIN_ROOT/scripts/answer.sh" wid Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "answer rc=$status $output" >&2; false; }
}

@test "pull claim: a claim on an issue already in work does not fire on_draft_start" {
  qf_policy separate
  cp "$BATS_TEST_TMPDIR/state.inwork" "$STATE"
  [ -f "$DEVDOC/Issue-7/checklist.md" ]
  run --separate-stderr "$PULL" wid origin 7; _rc 0
  [ "$(qf_get claims.Issue-7)" = github:1001 ]
  [ "$(_claims)" -eq 1 ]
  run ! grep -q on_draft_start "$QB_DIR/calls"
}

@test "pull claim: try-later table exits 10 and writes nothing" {
  qf_policy separate
  local row
  for row in write:1 write:2 write:4 reads:5 silent:0; do
    _reset
    case "$row" in
      write:*) echo "${row#*:}" > "$QB_DIR/transition.claim.rc" ;;
      reads:*) local i; for i in 3 4 5 6 7 8; do echo 5 > "$QB_DIR/events.$i.rc"; done ;;
      silent:*) rm -f "$QB_DIR"/events.*.rc; touch "$QB_DIR/transition.silent" ;;
    esac
    _pull; _rc 10 "$row"
    _nothing_written
    case "$row" in
      write:*) [[ "$stderr" == *"the claim label could not be written on acme/widgets#9 (exit ${row#*:})"* ]]
               [ "$(_verbs | grep -c on_draft_start)" -eq 0 ] ;;
      reads:*) [[ "$stderr" == *"events for acme/widgets#9 could not run (exit 5)"* ]] ;;
      silent:*) [[ "$stderr" == *"the claim on acme/widgets#9 is not in events after 6 reads"* ]]
                [ "$(grep -c . "$QB_DIR/sleep.calls")" -eq 5 ] ;;
    esac
  done
}

@test "pull claim: host refusals exit 9 before the fetch" {
  TRUST_FIXTURE_NO_CLAIM=1 qf_policy separate
  _pull; _rc 9 "no claim key"
  [[ "$stderr" == *"the trust policy sets no claim label; a scope cannot run without one"* ]]
  _nothing_written
  qf_policy separate
  echo 4 > "$QB_DIR/label.claim.rc"
  _pull; _rc 9 "no such label"
  [[ "$stderr" == *"the claim label $CLAIM is not on acme/widgets; devagent does not create labels"* ]]
  _nothing_written
  run ! grep -qE '^(transition|\[issue\])' "$QB_DIR/calls"
  [ ! -e "$QB_DIR/claude.calls" ]
}

@test "pull claim: a promote that fails after verify is recovered by the next pull" {
  qf_policy separate
  : > "$DEVDOC/Issue-9"   # a file where the issue dir goes: the promote's mkdir fails
  _pull; _rc 1
  [[ "$stderr" == *"could not write issue.md for acme/widgets#9"*"; the claim stays on the ticket, and pulling again continues from it"* ]]
  run ! grep -q claims "$STATE"
  rm "$DEVDOC/Issue-9"
  _pull; _rc 0
  [[ "$stderr" == *"trust: claim $KEY holder=github:1001 seq=1 kept"* ]]
  [ "$(_claims)" -eq 1 ]
  [ "$(qf_get claims.Issue-9)" = github:1001 ]
}

@test "pull claim: a passing pull claims before the promote and records the holder" {
  qf_policy separate
  QB_PROBE_DIR="$DEVDOC" _pull
  _rc 0
  # The stub's listing at each label write: no Issue-9 yet.
  [ "$(cat "$QB_DIR/probe")" = $'Issue-7\nIssue-8' ]
  [[ "$(_verbs)" == *"fetch "*"transition:claim transition:on_draft_start events " ]] || { _verbs >&2; false; }
  [ "$(qf_get claims.Issue-9)" = github:1001 ]
  local line="trust: claim $KEY holder=github:1001 seq=1 written"
  [[ "$stderr" == *"$line"* ]]
  grep -qF "$line" "$DEVDOC/Issue-9/checklist.md"
}

@test "pull claim: fork_only claims the upstream ticket and skips on_draft_start" {
  qf_policy separate
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set-bool "$DA_HOME/config.toml" project.wid.fork_only true
  _pull; _rc 0
  [ "$(_claims)" -eq 1 ]
  run ! grep -q on_draft_start "$QB_DIR/calls"
  [[ "$stderr" == *"fork_only: skipping on_draft_start transition for Issue-9"* ]]
}

@test "pull claim: a failed on_draft_start does not stop the pull" {
  qf_policy separate
  echo 1 > "$QB_DIR/transition.on_draft_start.rc"
  _pull; _rc 0
  [ "$(qf_get claims.Issue-9)" = github:1001 ]
}

@test "pull claim: a quarantined pull never writes the claim" {
  qf_policy separate 'test_seams = true'
  DEVAGENT_TEST_QUARANTINE=operator _pull; _rc 6
  _pull; _rc 7
  [ "$(_claims)" -eq 0 ]
  run ! grep -q claims "$STATE"
}

@test "pull claim: no policy makes no claim call and writes no claims table" {
  _pull; _rc 0
  run ! grep -qE '^(transition|events|state-exists|whoami)' "$QB_DIR/calls"
  run ! grep -q claims "$STATE"
  run ! grep -q 'trust: claim' "$DEVDOC/Issue-9/checklist.md"
}
