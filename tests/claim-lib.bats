#!/usr/bin/env bats
# #719: the claim library (scripts/lib/claim.sh) at function level, and the
# fixtures its tests and tests/claim-pull.bats share.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

CLAIM="devagent:claimed"

setup() {
  qf_project
  local l
  for l in paths io config trust; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
  source "$PLUGIN_ROOT/scripts/lib/claim.sh"
}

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

# ---- the library: harness ---------------------------------------------------

# _github / _jira: a loaded, in-scope policy of that tracker, with the ids the
# tables use: workers A B C (A is whoami), approver V, a person P and a former
# worker F.
_github() {
  BK=github REPO=acme/widgets A=1001 B=1003 C=1005 V=2002 P=4004 F=6006
  QF_WORKERS='"github:1001", "github:1003", "github:1005"' qf_policy separate "$@"
  _load "${ME:-$A}"
}
_jira() {
  BK=jira REPO=PROJ A=5b10ac8d82e05b22cc7d1001 B=5b10ac8d82e05b22cc7d1003 C=5b10ac8d82e05b22cc7d1005
  V=5b10ac8d82e05b22cc7d2002 P=5b10ac8d82e05b22cc7d4004 F=5b10ac8d82e05b22cc7d6006
  local jb="$BATS_TEST_TMPDIR/jira-backend"
  mkdir -p "$jb"
  cp "$PLUGIN_ROOT/tests/fixtures/quarantine-backend/github.sh" "$jb/jira.sh"
  export DEVAGENT_ISSUE_BACKEND_DIR="$jb"
  trust_fixture_policy "$HOME/.config/devagent/trust" \
    'scopes = ["jira:corp.atlassian.net/PROJ"]' \
    "worker_identities = [\"jira:$A\", \"jira:$B\", \"jira:$C\"]" \
    "trusted_approvers = [\"jira:$V\"]" "quarantine = \"$QF_LABEL\"" \
    'approval = { kind = "status", id = "10001" }' \
    'trackers = { jira = { base_url = "https://corp.atlassian.net" } }' "$@"
  _load "${ME:-$A}"
}
_load() {
  trust_locate_host
  trust_load
  TRUST_WHOAMI="$BK:$1" TRUST_IN_SCOPE=1
  export QB_WHOAMI="$1"
  QK_BACKEND="$BK" QK_REPO="$REPO" QK_NUM=9 QK_SOURCE=origin QK_CANON=1 QK_KEY="$BK:host/$REPO#9"
}

# _rec <sec> <seq> <actor> <kind> [<detail>]: one bc_rec line on stdout, <sec>
# seconds after 10:00:00. L and U are the claim label's labeled and unlabeled.
_rec() {
  local kind="$4" detail="${5:-LA_c $CLAIM}"
  case "$kind" in L) kind=labeled ;; U) kind=unlabeled ;; esac
  printf '2026-11-02T10:00:%02dZ\t%s\t%s\tuser\t%s\t%s\n' "$1" "$2" "$3" "$kind" "$detail"
}

# _row <name> <want> [<sec> <seq> <actor> <kind>[:<detail>]]…: claim_state over
# a created record and the given ones prints <want>, compared on as many
# leading fields as <want> has.
_row() {
  local name="$1" want="$2" got rc=0 f
  shift 2
  got="$({ _rec 0 '?' "$P" created ' '
    for f in "$@"; do
      # shellcheck disable=SC2086  # the record's four words
      set -- ${f%%:*}
      if [[ "$f" == *:* ]]; then _rec "$1" "$2" "$3" "$4" "${f#*:}"; else _rec "$1" "$2" "$3" "$4"; fi
    done; } | claim_state "$CLAIM" "$BK" "$TRUST_WHOAMI")" || rc=$?
  [ "$rc" = 0 ] && [[ "$got " == "$want "* ]] && return 0
  echo "row '$name': rc=$rc got [$got], want [$want]" >&2
  return 1
}

_holder_rows() {
  _row "no claim record" "none - 0 0 none"
  _row "a worker's label" "$A 11" "1 11 $A L"
  _row "a person's label" "unowned -" "1 11 $P L"
  _row "a person's label, removed" "none -" "1 11 $P L" "2 12 $P U"
  _row "a person's label, then a worker's" "unowned -" "1 11 $P L" "2 12 $A L"
  _row "a person's label, removed, then a worker's" "$A 13" "1 11 $P L" "2 12 $P U" "3 13 $A L"
  _row "a label by nobody known, then a worker's" "unowned -" "1 11 ? L" "2 12 $A L"
  _row "one second, a person first" "unowned -" "1 11 $P L" "1 12 $A L"
  _row "one second, a worker, then a person" "$A 11" "1 11 $A L" "1 12 $P L"
  _row "one second, a person and a worker, a seq ?" "ambiguous -" "1 ? $P L" "1 12 $A L"
  _row "a person's label, then a worker's label and a removal unordered" "ambiguous -" "1 11 $P L" "2 ? $P U" "2 ? $A L"
  _row "a person's label, then two workers' unordered" "unowned -" "1 11 $P L" "2 ? $A L" "2 ? $B L"
  _row "a person's label unordered, then a worker's" "unowned -" "1 ? $P L" "1 ? $F L" "2 12 $A L"
  _row "a former worker's label" "unowned -" "1 11 $F L"
  _row "A, then B" "$A 11" "1 11 $A L" "2 12 $B L"
  _row "one second, A first" "$A 11" "1 11 $A L" "1 12 $B L"
  _row "one second, B first" "$B 11" "1 12 $A L" "1 11 $B L"
  _row "one second, seq by number" "$B 9" "1 10 $A L" "1 9 $B L"
  _row "one second, and the loser's duplicate" "$A 11" "1 12 $B L" "1 11 $A L" "2 13 $B L"
  _row "one second, a seq ?" "ambiguous -" "1 ? $A L" "1 12 $B L"
  _row "one second, equal seqs" "ambiguous -" "1 11 $A L" "1 11 $B L"
  _row "A holds, then B and C in one second" "$A 11" "1 11 $A L" "2 ? $B L" "2 ? $C L"
  _row "A's own removal" "none -" "1 11 $A L" "2 12 $A U"
  _row "A's own removal, then B" "$B 13" "1 11 $A L" "2 12 $A U" "3 13 $B L"
  _row "an approver's removal" "none -" "1 11 $A L" "2 12 $V U"
  _row "worker B's removal" "$A 11" "1 11 $A L" "2 12 $B U"
  _row "an outsider's removal" "$A 11" "1 11 $A L" "2 12 $P U"
  _row "ambiguous, a worker's removal" "ambiguous -" "1 ? $A L" "1 ? $B L" "2 13 $A U"
  _row "ambiguous, an approver's removal" "none -" "1 ? $A L" "1 ? $B L" "2 13 $V U"
  _row "ambiguous, an approver's removal nobody can order" "ambiguous -" "1 ? $A L" "1 ? $B L" "2 ? $V U" "2 ? $C L"
  _row "A holds, then removal and B's label unordered" "ambiguous -" "1 11 $A L" "2 ? $V U" "2 ? $B L"
  _row "A holds, then an unordered removal, no label" "none -" "1 11 $A L" "2 ? $V U" "2 ? $P U"
  _row "A holds, then B's label and B's removal unordered" "$A 11" "1 11 $A L" "2 ? $B L" "2 ? $B U"
  _row "no holder, B's label and B's removal unordered" "ambiguous -" "1 ? $B L" "1 ? $B U"
  _row "one worker's double add" "$A ?" "1 ? $A L" "1 ? $A L"
  _row "a lone record with seq ?" "$A ?" "1 ? $A L"
  _row "another case" "$A 11" "1 11 $A L:LA_c DevAgent:CLAIMED"
  _row "another label" "none - 0 0 none" "1 11 $A L:LA_x bug" "2 12 $A U:LA_x bug"
}

@test "claim_state: holder table (#719)" {
  _github
  _holder_rows
  # No created record, or an unknown escape: the read failed, nothing is printed.
  run claim_state "$CLAIM" "$BK" "$TRUST_WHOAMI" < <(_rec 1 11 "$A" L)
  [ "$status" -eq 1 ] && [ -z "$output" ]
  run claim_state "$CLAIM" "$BK" "$TRUST_WHOAMI" < <(_rec 0 '?' "$P" created; _rec 1 11 "$A" L 'LA_c a\q')
  [ "$status" -eq 1 ] && [ -z "$output" ]
}

@test "claim_state: the holder table on JIRA-shaped records (#719)" {
  _jira
  _holder_rows
  _row "a person's move to In Progress" "none - 0 0 none" "1 11 $P transitioned:10002 In Progress"
}

@test "claim_state: closed, later and assigned table (#719)" {
  _github 'later_stages = ["In Review", "Shipped"]'
  _row "closed" "none - 1 0 none" "1 11 $P transitioned:? closed"
  _row "closed, then reopened" "none - 0 0 none" "1 11 $P transitioned:? closed" "2 12 $P transitioned:? open"
  _row "a later label" "none - 0 1 none" "1 11 $P L:LA_r In Review"
  _row "a later label in another case" "none - 0 1 none" "1 11 $P L:LA_r in review"
  _row "a later label, removed" "none - 0 0 none" "1 11 $P L:LA_r In Review" "2 12 $P U:LA_r In Review"
  _row "a later status" "none - 0 1 none" "1 11 $P transitioned:31 Shipped"
  _row "a later status, left" "none - 0 0 none" "1 11 $P transitioned:31 Shipped" "2 12 $P transitioned:11 Backlog"
  _row "a worker assigned" "none - 0 0 $B" "1 11 $P assigned:$B"
  _row "a worker assigned, then unassigned" "none - 0 0 none" "1 11 $P assigned:$B" "2 12 $P unassigned:$B"
  _row "a person assigned" "none - 0 0 none" "1 11 $P assigned:$P"
  _row "whoami assigned" "none - 0 0 none" "1 11 $P assigned:$A"
  _row "whoami and another worker assigned" "none - 0 0 $B" "1 11 $P assigned:$A" "2 12 $P assigned:$B"
}

# _seq <me>: pull's claim sequence for that worker: the guard, then the take.
_seq() {
  TRUST_WHOAMI="$BK:$1" QB_WHOAMI="$1"
  quarantine_events_forget
  claim_pull_guard wid Issue-9
  claim_take wid Issue-9
}

@test "claim sequence, JIRA-shaped: same-second race in both orders, and seq ? refuses both (#719)" {
  run ! bash -c 'env | grep -E "^(DEVAGENT_PROJECT|DEVAGENT_JIRA_STAGE_|DEVAGENT_GITHUB_LABEL_)"'
  _jira
  qf_sleep_stub
  echo 2026-11-02T10:00:05Z > "$QB_DIR/clock"
  local first win lose
  for first in "$A" "$B"; do
    # A writes; B's record of the same second lands before or after it.
    rm -f "$QB_DIR/events.tsv" "$QB_DIR/seq"
    if [ "$first" = "$A" ]; then win="$A" lose="$B"; _rec 5 2 "$B" L > "$QB_DIR/claim.post.tsv"
    else win="$B" lose="$A"; echo 1 > "$QB_DIR/seq"; _rec 5 1 "$B" L > "$QB_DIR/claim.pre.tsv"; fi
    run _seq "$A"
    [ "$status" -eq "$([ "$win" = "$A" ] && echo 0 || echo 8)" ] || { echo "first=$first rc=$status $output" >&2; false; }
    local again
    for again in 1 2; do
      run _seq "$win"
      [ "$status" -eq 0 ] || { echo "win $again: rc=$status $output" >&2; false; }
      run _seq "$lose"
      [ "$status" -eq 8 ] || { echo "lose $again: rc=$status $output" >&2; false; }
      [ "${lines[0]}" = "CLAIMED ELSEWHERE: $QK_KEY is held by jira:$win." ]
    done
  done
  rm -f "$QB_DIR/events.tsv"
  echo '?' > "$QB_DIR/claim.seq"
  _rec 5 '?' "$B" L > "$QB_DIR/claim.post.tsv"
  run _seq "$A"
  [ "$status" -eq 8 ]
  [ "${lines[0]}" = "CLAIMED ELSEWHERE: $QK_KEY has same-second claims with no known order." ]
  run _seq "$B"
  [ "$status" -eq 8 ]
  [ ! -e "$QB_DIR/sleep.calls" ]
}

@test "claim sequence, JIRA-shaped: a person's move to In Progress makes no holder (#719)" {
  _jira
  _rec 1 1 "$P" transitioned '10002 In Progress' > "$QB_DIR/events.tsv"
  _seq "$A"
  [ "$CLAIM_TOOK" = written ]
  [ "$CLAIM_HOLDER" = "$A" ]
}

# _reads_then <k> <rc>: the events calls of one take: call 1 is the guard's. The
# record is first shown at verify read <k>; the reads before it exit <rc>.
_reads_then() {
  local i
  rm -f "$QB_DIR"/events*.tsv "$QB_DIR"/events.*.rc "$QB_DIR/events.n" "$QB_DIR/sleep.calls"
  qf_history approved
  touch "$QB_DIR/transition.silent"
  for (( i = 2; i <= $1; i++ )); do echo "$2" > "$QB_DIR/events.$i.rc"; done
  _rec 1 11 "$A" L > "$QB_DIR/events.$(( $1 + 1 )).tsv"
}

@test "claim_take: verify table (#719)" {
  CLAIM_VERIFY_READS=1 CLAIM_VERIFY_WAIT=0 bash -c '
    for l in paths io config claim; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    [ "$CLAIM_VERIFY_READS $CLAIM_VERIFY_WAIT" = "6 2" ]'
  _github
  qf_sleep_stub
  local k rc
  for rc in 0 1; do
    for k in 1 3 "$CLAIM_VERIFY_READS"; do
      _reads_then "$k" "$rc"
      run _seq "$A"
      [ "$status" -eq 0 ] || { echo "k=$k rc=$rc: $status $output" >&2; false; }
      [ "$(cat "$QB_DIR/events.n")" -eq $((k + 1)) ]
      [ "$(cat "$QB_DIR/sleep.calls" 2>/dev/null | grep -c '^2$')" -eq $((k - 1)) ]
    done
  done
  # Never there.
  _reads_then 20 0
  run _seq "$A"
  [ "$status" -eq 10 ]
  [[ "$output" == *"the claim on acme/widgets#9 is not in events after 6 reads"* ]]
  [ "$(cat "$QB_DIR/events.n")" -eq 7 ]
  # No read works.
  _reads_then 20 5
  run _seq "$A"
  [ "$status" -eq 10 ]
  [[ "$output" == *"events for acme/widgets#9 could not run (exit 5)"* ]]
  [ "$(cat "$QB_DIR/events.n")" -eq 7 ]
  # A rival's earlier record: refused on that read.
  _reads_then 2 0
  { _rec 1 11 "$B" L; _rec 2 12 "$A" L; } > "$QB_DIR/events.3.tsv"
  run _seq "$A"
  [ "$status" -eq 8 ]
  [ "$(cat "$QB_DIR/events.n")" -eq 3 ]
  # A person's label lands between the guard and the write: no holder, no retry.
  _reads_then 20 0
  _rec 1 11 "$P" L | tee "$QB_DIR"/events.{2,3,4,5,6,7}.tsv >/dev/null
  run _seq "$A"
  [ "$status" -eq 8 ]
  [ "${lines[-3]}" = "CLAIMED ELSEWHERE: $QK_KEY carries the claim label, but no worker this policy lists holds it." ]
}

@test "claim_pull_guard: the assignment rule and coverage (#719)" {
  _github
  _kinds() { grep -c '^events --kinds' "$QB_DIR/calls" || true; }
  _rec 1 11 "$P" assigned "$P" > "$QB_DIR/events.tsv"
  quarantine_events_forget; claim_pull_guard wid Issue-9
  [ "$(_kinds)" -eq 0 ]
  _rec 1 11 "$P" assigned "$B" > "$QB_DIR/events.tsv"
  quarantine_events_forget; run claim_pull_guard wid Issue-9
  [ "$status" -eq 8 ]
  [ "${lines[0]}" = "CLAIMED ELSEWHERE: $QK_KEY is assigned to another worker, github:$B." ]
  [ "$(_kinds)" -gt 0 ]
  local a
  for a in "assigned last-edit-only unassigned full" "assigned full unassigned last-edit-only" "assigned full"; do
    # shellcheck disable=SC2086  # kind and coverage words
    qf_kinds created full $a
    quarantine_events_forget; run claim_pull_guard wid Issue-9
    [ "$status" -eq 0 ] || { echo "$a: rc=$status $output" >&2; false; }
  done
  echo 5 > "$QB_DIR/kinds.rc"
  quarantine_events_forget; run claim_pull_guard wid Issue-9
  [ "$status" -eq 10 ]
  # A held ticket that a person assigns to another worker refuses its holder
  # too, until a person resolves it; a partial coverage proves no assignee.
  _rec 2 12 "$A" L >> "$QB_DIR/events.tsv"
  quarantine_events_forget; run claim_pull_guard wid Issue-9
  [ "$status" -eq 10 ]
  rm "$QB_DIR/kinds.rc"
  quarantine_events_forget; claim_pull_guard wid Issue-9
  [ "$CLAIM_TOOK" = kept ]
  rm "$QB_DIR/kinds.tsv"
  quarantine_events_forget; run claim_pull_guard wid Issue-9
  [ "$status" -eq 8 ]
  [ "${lines[0]}" = "CLAIMED ELSEWHERE: $QK_KEY is assigned to another worker, github:$B." ]
}

@test "claim_pull_guard: the claim label check (#719)" {
  _github
  local rc want
  while read -r rc want; do
    echo "$rc" > "$QB_DIR/label.claim.rc"; : > "$QB_DIR/calls"
    quarantine_events_forget; run claim_pull_guard wid Issue-9
    [ "$status" -eq "$want" ] || { echo "label rc=$rc: $status, want $want: $output" >&2; false; }
    [ "$(grep -cxF "state-exists acme/widgets $CLAIM" "$QB_DIR/calls")" -eq 1 ]
  done <<< $'0 0\n4 9\n2 9\n78 9\n1 10'
  # Never asked when this worker holds the ticket, or another does.
  : > "$QB_DIR/calls"
  _rec 1 11 "$A" L > "$QB_DIR/events.tsv"
  quarantine_events_forget; claim_pull_guard wid Issue-9
  _rec 1 11 "$B" L > "$QB_DIR/events.tsv"
  quarantine_events_forget; run claim_pull_guard wid Issue-9
  [ "$status" -eq 8 ]
  run ! grep -q '^state-exists' "$QB_DIR/calls"
}

@test "claim: the trust-off census sees claim.sh without its allow-list entry (#719)" {
  local d="$BATS_TEST_TMPDIR/census"
  mkdir -p "$d/scripts/lib"
  cp "$PLUGIN_ROOT/scripts/lib/claim.sh" "$d/scripts/lib/"
  git -C "$d" init -q && git -C "$d" add scripts
  run git -C "$d" grep -lwE 'bc_events_coverage|issue-events' -- scripts
  [ "$output" = scripts/lib/claim.sh ]
  grep -qF "':!scripts/lib/claim.sh'" "$PLUGIN_ROOT/tests/events-trust-off.bats"
}
