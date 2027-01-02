#!/usr/bin/env bash
# scripts/lib/refusals.sh — the exit table and the trust message registry (#713).
# No dependencies, safe to source multiple times. Siblings (#714, #719, #902)
# add rows HERE only; commands/pull.md carries the same exit table and
# tests/trust-registry.bats holds the two in step. One row is not a trust
# refusal: `leak-held` (#966) is emitted by scripts/lib/post-gate.sh,
# `scripts/issue/github.sh` post-comment and edit-body (#967), scripts/post.sh
# (#927, also for a post-unconfirmed hold) and scripts/capture/file.sh (#968), also with no trust
# policy on the host, and never by pull. Rows 14-16 (#1098) are not trust
# refusals either:
# scripts/lib/issue-resolve.sh emits them, with or without a trust policy, when
# a bare issue number names no issue, more than one, or (issue-resolve.sh only)
# a token is not an issue token. Row 17 (#1086) is not one either:
# scripts/mergetoall.sh exits it on a CI hold, with or without a trust policy, and
# next.sh passes it on. Callers read a row's code through
# trust_exit_code, by id; no script writes the number.

# trust_exit_table: the exit codes a polling consumer keys on, as markdown rows
# (the shape commands/pull.md carries, read by one parser on both sides).
trust_exit_table() {
  cat <<'EOF'
| Code | Id | Meaning | Owner |
|---|---|---|---|
| 6 | `quarantined-by-pull` | quarantined by this pull | #714 |
| 7 | `pull-quarantined` | pull refused: quarantined and not released | #714 |
| 8 | `held` | held elsewhere: another worker's claim, a claim label no worker holds, a later stage, closed, assigned to another worker, or claims with no known order | #719 |
| 9 | `host` | host-level refusal: identity, policy or environment | #713 |
| 10 | `try-later` | a check could not run (`whoami`, `events` or `state-exists` could-not-run), the claim write failed or its read-back is missing, or an in-work release step failed after the promote | #713, #953, #719 |
| 11 | `quarantine-refused` | refused on quarantine: the issue the command acts on, the active issue it would set aside, or, with no active issue, the one a finished cleanup left in `issue_dir` (from pull, always the active issue) | #714, #1280, #1277 |
| 12 | `operator-question` | held on an operator question, or stopped on an unfinished or unreadable answer record; nothing further is run | #962, #1244 |
| 13 | `leak-held` | refused by the leak gate: nothing was posted | #966 |
| 14 | `issue-not-found` | a bare issue number names no issue for this command | #1098 |
| 15 | `issue-ambiguous` | a bare issue number names more than one issue | #1098 |
| 16 | `issue-not-token` | `issue-resolve.sh` only: the token is not an issue token (it starts the note) | #1098 |
| 17 | `ci-hold` | step 19 is held on the MR's CI: nothing was merged or marked; retry later | #1086 |
EOF
}

# trust_exit_code <id> (#962): the code of that id's row, on stdout; returns 1
# with no output for an id the table does not carry. Scripts and tests read a
# code by id here, never as a literal, so a renumber moves no caller.
trust_exit_code() {
  local id="$1" code
  code="$(trust_exit_table | awk -F'|' -v id="$id" '
    NR > 2 {
      c = $2; i = $3
      gsub(/^ +| +$/, "", c); gsub(/^ +| +$|`/, "", i)
      if (i == id) { print c; exit }
    }')"
  [[ -n "$code" ]] || return 1
  printf '%s\n' "$code"
}

# The printf detail of each refusal id. Every id exits 9 except the ones in
# TRUST_REFUSAL_CODE; `user-ignored` is a report line only (doctor, pull's
# run record), never a refusal.
declare -gA TRUST_REFUSAL_DETAIL=(
  [policy-defect]='policy %s: %s'
  [whoami-failed]='whoami failed for %s (backend exit %s)'
  [whoami-unavailable]='whoami could not reach %s (backend exit %s)'
  [whoami-unsupported]='the %s backend has no whoami verb (exit %s); #900 adds it for GitLab and JIRA'
  [not-worker]='account %s is not in worker_identities'
  [trusted-worker]='account %s is in %s; set single_identity = true only if one account is both worker and approver'
  [hardening-unmet]='required_hardening lists %s, which is not met (%s)'
  [gh-host-bare]='GH_HOST is set and %s is a bare OWNER/REPO; a trusted scope needs a host-qualified repo'
  [transition-off]='permissions.transition_issue is not true for project %s; trust needs the quarantine and claim writes'
  [scope-unresolved]='%s could not resolve a project, so its trust scope is unknown'
  [scope-unkeyable]='the %s source %s of project %s cannot be keyed against the policy (%s)'
  [yes-refused]='--yes is refused under a trust policy; the policy'"'"'s file gate decides'
  [links-under-policy]='links are not written under a trust policy'
  [user-ignored]='a user-level policy at %s is ignored: a system policy exists'
  [quarantine-unmapped]='the trust policy sets no quarantine label; a scope cannot run without one'
  [quarantine-label-missing]='the quarantine label %s is not on %s; a deleted or renamed label stops the queue'
  [events-unsupported]='the %s backend has no events verb (exit %s)'
  [events-unavailable]='events for %s could not run (exit %s)'
  [state-exists-unsupported]='the %s backend has no state-exists verb (exit %s); the trust policy labels cannot be checked'
  [state-exists-unavailable]='state-exists for the trust policy label %s on %s could not run (exit %s)'
  [fields-unsupported]='the %s backend has no issue-fields verb (exit %s)'
  [disk-backend]='disk issue backend is not supported under a trust policy'
  [local-backend]='local code backend is not supported under a trust policy'
  [raw-body]='the raw body of %s is not read under a trust policy; pull stages and screens the ticket'
  [claim-unmapped]='the trust policy sets no claim label; a scope cannot run without one'
  [claim-label-missing]='the claim label %s is not on %s; devagent does not create labels'
  [claim-stage-label]='the claim label %s is also the project'"'"'s %s label; a transition would remove the claim'
  [claim-write-failed]='the claim label could not be written on %s (exit %s)'
  [claim-unconfirmed]='the claim on %s is not in events after %s reads'
  [screen-host]='the screen cannot run on this host (%s): %s; nothing was written'
)
declare -gA TRUST_REFUSAL_CODE=(
  [whoami-unavailable]=10
  [events-unavailable]=10
  [state-exists-unavailable]=10
  [claim-write-failed]=10
  [claim-unconfirmed]=10
)

trust_refusal_code() { echo "${TRUST_REFUSAL_CODE[$1]:-9}"; }

# _trust_detail <id> [args…] → the formatted detail on stdout.
_trust_detail() {
  local id="$1" fmt
  shift
  fmt="${TRUST_REFUSAL_DETAIL[$id]:-}"
  if [ -z "$fmt" ]; then
    printf "unknown refusal id '%s'" "$id"
    return 0
  fi
  # shellcheck disable=SC2059  # fmt is a registry entry, never caller text
  printf -- "$fmt" "$@"
}

# refuse <id> [args…]: a host-level refusal — stderr, exit 9.
refuse() {
  printf '%s: trust: %s — host-level refusal (exit 9): stop and fix the host; do not retry or work around it\n' \
    "$(basename "$0")" "$(_trust_detail "$@")" >&2
  exit 9
}

# try_later <id> [args…]: a check could not run — stderr, exit 10.
try_later() {
  printf '%s: trust: %s — try later (exit 10): a check could not run; retry later\n' \
    "$(basename "$0")" "$(_trust_detail "$@")" >&2
  exit 10
}

# trust_warn <id> [args…]: a WARNING line; returns 0.
trust_warn() {
  printf '%s: trust: WARNING: %s\n' "$(basename "$0")" "$(_trust_detail "$@")" >&2
}

# The quarantine reason tokens (#714): the one closed set a marker's `reason`
# line may carry. The deciders (#715-#717) and the operator command (#906)
# write them; `tracker` is a quarantine first seen on the tracker.
# shellcheck disable=SC2034  # read by scripts/lib/quarantine.sh
QUARANTINE_REASONS=(steering size chars provenance screen screen-failed operator tracker paths destination secrets drift actions diff-size signature)

# The quarantine detail: one grammar, QUARANTINE_DETAIL_RE, for its three
# carriers: a verdict source's second line (`detail: <detail>`), the marker's
# line 5 and quarantine_print. It is one of three forms:
#   #923  `<field> line <n> <U+XXXX|0xHH>[ (+N more)]`, the first hit of the
#         `chars` check. Built from its four pieces, which the floor reuses to
#         check chars.py's diagnostic lines; nothing re-spells a piece.
#   #716  `provenance <fail|unknown> <rule>[ <cause>]`
#         (QUARANTINE_DETAIL_PROV_RE, unanchored), the first deciding rule of a
#         provenance quarantine and the cause of an unknown, as provenance.sh's
#         provenance_decide words it.
#   #717  `screen q<n> <code>` (the first flagged question of a `screen`
#         quarantine and its reason code) or `screen-failed <cause>`
#         (QUARANTINE_DETAIL_SCREEN_RE, one group, unanchored). The codes are
#         scripts/lib/screen_parse.py's (`codes`), the causes screen.sh's
#         screen_decide's; tests/quarantine-lib.bats holds them equal.
# Every match site refuses an unset or empty regex (quarantine.sh
# _quarantine_detail_ok, _quarantine_src_provenance), since an empty regex
# matches everything.
# shellcheck disable=SC2034  # read by scripts/lib/quarantine.sh and floor.sh
QUARANTINE_DETAIL_FIELD_RE='(title|body|label|state|author|comment:[A-Za-z0-9_.-]{1,64})'
# shellcheck disable=SC2034
QUARANTINE_DETAIL_LINE_RE='[1-9][0-9]{0,8}'
# shellcheck disable=SC2034
QUARANTINE_DETAIL_POINT_RE='(U\+[0-9A-F]{4,6}|0x[0-9A-F]{2})'
# shellcheck disable=SC2034
QUARANTINE_DETAIL_MORE_RE='( \(\+[1-9][0-9]{0,8} more\))?'
# shellcheck disable=SC2034  # read by scripts/lib/quarantine.sh
QUARANTINE_DETAIL_PROV_RE='provenance (fail|unknown) (approval|unedited|independence|reporter|steering)( (read|coverage|actor|history|created))?'
# shellcheck disable=SC2034  # read by scripts/lib/quarantine.sh
QUARANTINE_DETAIL_SCREEN_RE='(screen (q1 (agent-directive|fetch-run|conceal|verdict-steer)|q2 (credential-request|secret-path|nonpublic-data)|q3 (other-repo|outward-action|policy-bypass)|q4 mixed-script|q5 xl)|screen-failed (timeout|exit|budget|cli-version|envelope|nonce|grammar))'
# shellcheck disable=SC2034
QUARANTINE_DETAIL_RE="^(${QUARANTINE_DETAIL_FIELD_RE} line ${QUARANTINE_DETAIL_LINE_RE} ${QUARANTINE_DETAIL_POINT_RE}${QUARANTINE_DETAIL_MORE_RE}|${QUARANTINE_DETAIL_PROV_RE}|${QUARANTINE_DETAIL_SCREEN_RE})\$"

# claim_message <variant> <key> [<backend:id>]: the fixed message of a ticket
# another worker holds (#719), on stdout; the variant is why it is held:
# held | ambiguous | unowned | closed | later | assigned.
claim_message() {
  local why
  case "$1" in
    held)      why="is held by ${3:-?}." ;;
    ambiguous) why="has same-second claims with no known order." ;;
    unowned)   why="carries the claim label, but no worker this policy lists holds it." ;;
    closed)    why="is closed." ;;
    later)     why="is in a later stage." ;;
    assigned)  why="is assigned to another worker, ${3:-?}." ;;
    *)         why="is held ($1)." ;;
  esac
  printf '%s\n' "CLAIMED ELSEWHERE: $2 $why" \
    "Do not remove or override another worker's claim. Pick another ticket." \
    "A stale claim is released by a person on the tracker."
}

# quarantine_message <key>: the fixed quarantine message (#714), on stdout;
# callers redirect it. Byte-identical at every entry point: no script name, no
# reason line.
quarantine_message() {
  printf '%s\n' \
    "QUARANTINED: $1 is held for human review." \
    "This is not a stuck step. Nothing in this session can release it:" \
    "do not unstick, re-pull, edit, delete, park, resume, revise, switch to, ship or clean up this issue," \
    "and do not change its labels on the tracker. A change made by any worker account does not count." \
    "Release is a tracker action by a trusted approver. Wait for the operator."
}
