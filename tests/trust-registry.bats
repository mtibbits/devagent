#!/usr/bin/env bats
# #713 task 2: the trust exit table and message registry. scripts/lib/refusals.sh
# is the one home of both; commands/pull.md carries the same exit table for a
# polling consumer. Siblings (#714, #719, #902) add rows only in refusals.sh.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'

REFUSALS="$PLUGIN_ROOT/scripts/lib/refusals.sh"

# _exit_rows: stdin markdown → `code|id|meaning|owner`, one line per row of the
# table headed `| Code | Id | Meaning | Owner |`. The ONE parser both sides use.
_exit_rows() {
  awk -F'|' '
    /^\| *Code *\| *Id *\| *Meaning *\| *Owner *\|/ { on = 1; next }
    on && /^\|[- |]+\|$/ { next }
    on && /^\|/ {
      out = ""
      for (i = 2; i <= 5; i++) { f = $i; gsub(/^ +| +$/, "", f); gsub(/`/, "", f); out = out (i > 2 ? "|" : "") f }
      print out; next
    }
    on { exit }'
}

@test "registry: pull.md exit table equals refusals.sh" {
  # shellcheck source=/dev/null
  type trust_exit_table 2>/dev/null || source "$REFUSALS"
  local doc lib
  doc="$(_exit_rows < "$PLUGIN_ROOT/commands/pull.md")"
  lib="$(trust_exit_table | _exit_rows)"
  # positive control: the parser finds rows on both sides.
  [ "$(grep -c . <<<"$lib")" -ge 6 ]
  [ "$doc" = "$lib" ] || { diff <(echo "$doc") <(echo "$lib"); false; }
}

@test "registry: pull.md names a consumer action for every code" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local code
  for code in $(trust_exit_table | _exit_rows | cut -d'|' -f1); do
    grep -Eq "^- \`$code\` → " "$PLUGIN_ROOT/commands/pull.md" || { echo "no action for $code" >&2; false; }
  done
}

# _codes_contiguous: stdin one code per line -> 0 iff they are unique and, sorted,
# equal 6, 7, ... with no gap (#966: the range grows by one per registered row).
_codes_contiguous() {
  local codes n
  codes="$(cat)"
  n="$(grep -c . <<<"$codes")" || return 1
  [ "$(sort <<<"$codes" | uniq -d)" = "" ] || return 1
  [ "$(sort -n <<<"$codes" | tr '\n' ' ')" = "$(seq 6 $((5 + n)) | tr '\n' ' ')" ]
}

@test "registry: codes are unique and contiguous from 6" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  trust_exit_table | _exit_rows | cut -d'|' -f1 | _codes_contiguous
  # the checker can fail: a gap, and a duplicate.
  run _codes_contiguous <<<$'6\n7\n9'
  [ "$status" -ne 0 ]
  run _codes_contiguous <<<$'6\n7\n7'
  [ "$status" -ne 0 ]
  run _codes_contiguous <<<$'6\n7\n8'
  [ "$status" -eq 0 ]
}

@test "registry: the leak-held row" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local code row
  code="$(trust_exit_code leak-held)"
  [[ "$code" =~ ^[0-9]+$ ]]
  [ "$code" -ge 12 ]
  row="$(trust_exit_table | _exit_rows | grep -E '^[0-9]+[|]leak-held[|]')"
  [ "$row" = "$code|leak-held|refused by the leak gate: nothing was posted|#966" ] || { echo "$row" >&2; false; }
}

@test "registry: trust_exit_code maps an id to its code" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  run trust_exit_code host
  [ "$status" -eq 0 ]
  [ "$output" = 9 ]
  run trust_exit_code quarantine-refused
  [ "$status" -eq 0 ]
  [ "$output" = 11 ]
  run trust_exit_code no-such-id
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

# #962: operator-question is a row with a consumer action, read by id.
@test "registry: operator-question is a row with a consumer action" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local code
  code="$(trust_exit_code operator-question)"
  [[ "$code" =~ ^[0-9]+$ ]]
  [ "$code" != 8 ]
  grep -Eq "^- \`$code\` → " "$PLUGIN_ROOT/commands/pull.md"
  [ "$(trust_exit_code held)" = 8 ]
  run trust_exit_code no-such-id
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

# #962: exit 8 is #719's `held` (the claim at pull); nothing #962 adds may emit it.
@test "registry: no script of #962 exits 8" {
  local f n=0
  for f in scripts/hold.sh scripts/park.sh scripts/next.sh scripts/lib/question-actions.sh; do
    [ -f "$PLUGIN_ROOT/$f" ]
    [ "$(grep -cE '(exit|return) +8\b' "$PLUGIN_ROOT/$f" || true)" = 0 ] || { echo "$f exits 8" >&2; return 1; }
    n=$((n + 1))
  done
  [ "$n" -eq 4 ]
}

@test "registry: refuse prints the exact template and exits 9" {
  run --separate-stderr bash -c "source '$REFUSALS'; refuse not-worker github:42"
  [ "$status" -eq 9 ]
  [ "$output" = "" ]
  [ "$stderr" = "bash: trust: account github:42 is not in worker_identities — host-level refusal (exit 9): stop and fix the host; do not retry or work around it" ]
}

@test "registry: try_later prints the exact template and exits 10" {
  run --separate-stderr bash -c "source '$REFUSALS'; try_later whoami-unavailable github.com 75"
  [ "$status" -eq 10 ]
  [ "$stderr" = "bash: trust: whoami could not reach github.com (backend exit 75) — try later (exit 10): a check could not run; retry later" ]
}

@test "registry: trust_warn prints a WARNING line and returns 0" {
  run --separate-stderr bash -c "source '$REFUSALS'; trust_warn user-ignored /home/u/.config/devagent/trust; echo after"
  [ "$status" -eq 0 ]
  [ "$output" = "after" ]
  [ "$stderr" = "bash: trust: WARNING: a user-level policy at /home/u/.config/devagent/trust is ignored: a system policy exists" ]
}

@test "registry: every refusal id has a detail and only the five try-later ids exit 10" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local id want
  for id in policy-defect whoami-failed whoami-unavailable whoami-unsupported not-worker \
            trusted-worker hardening-unmet gh-host-bare transition-off scope-unresolved \
            scope-unkeyable yes-refused user-ignored quarantine-unmapped \
            quarantine-label-missing events-unsupported events-unavailable disk-backend \
            local-backend fields-unsupported raw-body state-exists-unsupported \
            state-exists-unavailable links-under-policy claim-unmapped claim-label-missing \
            claim-write-failed claim-unconfirmed claim-stage-label; do
    [ -n "${TRUST_REFUSAL_DETAIL[$id]:-}" ] || { echo "no detail for $id" >&2; false; }
  done
  [ "${#TRUST_REFUSAL_DETAIL[@]}" -eq 30 ]
  for id in "${!TRUST_REFUSAL_DETAIL[@]}"; do
    want=9
    case "$id" in whoami-unavailable|events-unavailable|state-exists-unavailable|claim-write-failed|claim-unconfirmed) want=10 ;; esac
    [ "$(trust_refusal_code "$id")" = "$want" ] || { echo "$id code" >&2; false; }
  done
}

@test "registry: an unknown refusal id still exits 9" {
  run --separate-stderr bash -c "source '$REFUSALS'; refuse no-such-id x"
  [ "$status" -eq 9 ]
  [[ "$stderr" == *"trust: unknown refusal id 'no-such-id'"* ]]
}

@test "registry: every detail formats cleanly (a leading -- is not an option)" {
  run --separate-stderr bash -c "source '$REFUSALS'; for id in \"\${!TRUST_REFUSAL_DETAIL[@]}\"; do _trust_detail \"\$id\" a b; echo; done"
  [ "$status" -eq 0 ]
  [ "$stderr" = "" ]
  [[ "$output" == *"--yes is refused under a trust policy; the policy's file gate decides"* ]]
}

# #714: rows 6, 7 and 11 are emitted, and their exact text is the decision.
@test "registry: rows 6, 7 and 11 are emitted by #714 (no \"reserved\")" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local rows
  rows="$(trust_exit_table | _exit_rows | grep -E '^(6|7|11)[|]')"
  [ "$rows" = "6|quarantined-by-pull|quarantined by this pull|#714
7|pull-quarantined|pull refused: quarantined and not released|#714
11|quarantine-refused|refused on quarantine: the issue the command acts on, the active issue it would set aside, or, with no active issue, the one a finished cleanup left in issue_dir (from pull, always the active issue)|#714, #1280, #1277" ] || { echo "$rows" >&2; false; }
}

# #719: row 8 is emitted, and its exact text is the decision.
@test "registry: exit 8 is live on both sides (#719)" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local row="8|held|held elsewhere: another worker's claim, a claim label no worker holds, a later stage, closed, assigned to another worker, or claims with no known order|#719"
  [ "$(trust_exit_table | _exit_rows | grep '^8|')" = "$row" ]
  [ "$(_exit_rows < "$PLUGIN_ROOT/commands/pull.md" | grep '^8|')" = "$row" ]
  [ "$(_action 8)" = '- `8` → skip the ticket; it is held elsewhere. Do not remove or override the claim.' ]
}

@test "registry: claim_message prints each variant byte for byte (#719)" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local key=github:github.com/acme/widgets#9 v first
  while IFS='|' read -r v first; do
    [ "$(claim_message "$v" "$key" github:1003)" = "CLAIMED ELSEWHERE: $key $first
Do not remove or override another worker's claim. Pick another ticket.
A stale claim is released by a person on the tracker." ] || { echo "$v: $(claim_message "$v" "$key" github:1003)" >&2; false; }
  done <<'ROWS'
held|is held by github:1003.
ambiguous|has same-second claims with no known order.
unowned|carries the claim label, but no worker this policy lists holds it.
closed|is closed.
later|is in a later stage.
assigned|is assigned to another worker, github:1003.
ROWS
}

# _action <code>: that code's one consumer-action line in pull.md.
_action() { grep -E "^- \`$1\` → " "$PLUGIN_ROOT/commands/pull.md"; }

@test "registry: row 11's action says a pull's held issue is the active one, not the ticket (#1280)" {
  local line want
  line="$(_action 11)"
  for want in 'active issue' 'do not skip the ticket' 'pull the ticket once more' 'retry later' 'until a human releases' \
              'DEVAGENT_ACTIVE_ISSUE=<ticket id>' 'With no trust policy the tracker is never read' \
              'Keep it set for every later command on that ticket'; do
    [[ "$line" == *"$want"* ]] || { echo "missing: $want" >&2; return 1; }
  done
}

@test "registry: the 9 and 10 actions say the message may name the active issue (#1280)" {
  local code line
  for code in 9 10; do
    line="$(_action "$code")"
    [[ "$line" == *'active issue'* && "$line" == *'DEVAGENT_ACTIVE_ISSUE'* ]] || { echo "$code: $line" >&2; return 1; }
  done
  [[ "$(_action 10)" == *'per project'* ]]
  # 9's message names the backend, never an issue: the action quotes it as the
  # code prints it.
  line="$(_action 9)"
  # shellcheck source=/dev/null
  source "$REFUSALS"
  [[ "${TRUST_REFUSAL_DETAIL[events-unsupported]}" == *'backend has no events verb'* ]]
  [[ "$line" == *'backend has no events verb'* ]] || { echo "9: $line" >&2; return 1; }
}

@test "registry: quarantine_message renders the five fixed lines for a key" {
  run --separate-stderr bash -c "source '$REFUSALS'; quarantine_message github:github.com/acme/widgets#7"
  [ "$status" -eq 0 ]
  [ "$stderr" = "" ]
  [ "$output" = "QUARANTINED: github:github.com/acme/widgets#7 is held for human review.
This is not a stuck step. Nothing in this session can release it:
do not unstick, re-pull, edit, delete, park, resume, revise, switch to, ship or clean up this issue,
and do not change its labels on the tracker. A change made by any worker account does not count.
Release is a tracker action by a trusted approver. Wait for the operator." ]
}

@test "registry: QUARANTINE_REASONS is exactly the 15 issue tokens" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  [ "${QUARANTINE_REASONS[*]}" = "steering size chars provenance screen screen-failed operator tracker paths destination secrets drift actions diff-size signature" ]
  [ "${#QUARANTINE_REASONS[@]}" -eq 15 ]
}

# #953: exit 10 also covers an in-work release that failed after the promote
# (scripts/lib/sow.sh _sow_try_later): the text is promoted, sow_hash is
# unchanged and the next pull retries.
@test "registry: row 10 and its action cover a failed in-work release (#953)" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local row action
  row="$(trust_exit_table | _exit_rows | grep -E '^10[|]')"
  [[ "$row" == *"an in-work release step failed after the promote"* ]] || { echo "$row" >&2; false; }
  action="$(grep -E '^- `10` → ' "$PLUGIN_ROOT/commands/pull.md")"
  for want in 'in-work release' 'already promoted' '`sow_hash` is unchanged' 'the retry is safe'; do
    [[ "$action" == *"$want"* ]] || { echo "pull.md's exit-10 action lacks: $want" >&2; false; }
  done
  # The code's exit: the statement itself inside _sow_try_later's body, by
  # registry id and never the number (comments do not count), and the message
  # prefix every in-work failure passes it. sow-release.bats' _rc10 legs see 10.
  local body
  body="$(awk '/^_sow_try_later\(\) \{$/ { on = 1; next } on && /^\}$/ { exit } on' "$PLUGIN_ROOT/scripts/lib/sow.sh")"
  [ -n "$body" ] || { echo "no _sow_try_later in sow.sh" >&2; false; }
  grep -Eq '^[[:space:]]*exit "\$\(trust_exit_code try-later\)"[[:space:]]*$' <<<"$body" \
    || { echo "_sow_try_later does not exit try-later by id" >&2; false; }
  if grep -Eq '^[[:space:]]*exit 10\b' <<<"$body"; then echo "_sow_try_later writes the number" >&2; false; fi
  [ "$(grep -c '_sow_try_later "in-work release: ' "$PLUGIN_ROOT/scripts/lib/sow.sh")" -ge 4 ]
}

# #1098: the bare-issue-number rows. Not trust refusals: the resolver emits them
# with or without a trust policy, and scripts read them by id.
@test "registry: the issue-token rows (#1098)" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  [ "$(trust_exit_code issue-not-found)" = 14 ]
  [ "$(trust_exit_code issue-ambiguous)" = 15 ]
  [ "$(trust_exit_code issue-not-token)" = 16 ]
  local id
  for id in issue-not-found issue-ambiguous issue-not-token; do
    trust_exit_table | _exit_rows | grep -Eq "^[0-9]+[|]$id[|][^|]+[|]#1098\$" || { echo "row $id" >&2; false; }
  done
}

# #1098: callers read a code through trust_exit_code; no script writes the number.
# _writes_code <pattern> <dir>: a literal exit or return of a code matching <pattern>.
_writes_code() { grep -rEn "\b(exit|return) +($1)\b" "$2"; }

@test "registry: no script writes 14, 15, 16 (#1098) or the ci-hold code (#1086)" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local tmp codes
  codes="1[456]|$(trust_exit_code ci-hold)"
  tmp="$(mktemp -d)"
  # positive control: the pattern matches a planted literal.
  printf 'exit 15\n' > "$tmp/planted.sh"
  run _writes_code "$codes" "$tmp"
  [ "$status" -eq 0 ]
  rm -rf "$tmp"
  run _writes_code "$codes" "$PLUGIN_ROOT/scripts"
  [ "$status" -eq 1 ] || { echo "$output" >&2; false; }
}

# #1086: a CI hold at step 19 is a row of its own. Not a trust refusal:
# mergetoall.sh emits it, and next.sh passes it on.
@test "registry: ci-hold is a row with a consumer action (#1086)" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local code line want
  code="$(trust_exit_code ci-hold)"
  [[ "$code" =~ ^[0-9]+$ ]]
  [ "$code" -ne 1 ]
  # 2 and 78 mean "no such verb" for a backend.
  [ "$code" -ne 2 ]
  [ "$code" -ne 78 ]
  trust_exit_table | _exit_rows | grep -Eq "^${code}[|]ci-hold[|][^|]+[|]#1086\$" || { echo "row ci-hold" >&2; false; }
  line="$(_action "$code")"
  for want in 'retry later' 'do not skip the ticket' '/devagent:mergetoall' 'never from pull'; do
    [[ "$line" == *"$want"* ]] || { echo "missing: $want" >&2; return 1; }
  done
}

# #1048: the label check's two refusals name `state-exists`, and the consumer
# actions say what they are about. The phrase quoted in `9` is the registry's.
@test "registry: the 9 and 10 actions name the state-exists refusals (#1048)" {
  # shellcheck source=/dev/null
  source "$REFUSALS"
  local nine ten
  nine="$(_action "$(trust_exit_code host)")"
  ten="$(_action "$(trust_exit_code try-later)")"
  [[ "$nine" == *'`the <backend> backend has no state-exists verb`'* ]] || { echo "9: $nine" >&2; return 1; }
  [[ "$(_trust_detail state-exists-unsupported '<backend>' 78)" == 'the <backend> backend has no state-exists verb'* ]]
  [[ "$ten" == *'the message says `(exit parse)`'* ]] || { echo "10: $ten" >&2; return 1; }
  [[ "$ten" == *'`state-exists for the trust policy label`'* ]] || { echo "10: $ten" >&2; return 1; }
  [[ "$(_trust_detail state-exists-unavailable l r 1)" == 'state-exists for the trust policy label'* ]]
}
