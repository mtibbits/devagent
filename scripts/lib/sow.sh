#!/usr/bin/env bash
# scripts/lib/sow.sh — the statement of work's reads and its trusted set
# (#953; spec §8.2). Source-only; do not execute.
#
# Under a trust policy in scope, pull reads three things from the issue
# backend after its fetch, into its staging dir ($STAGE_DIR, staging.sh):
#   sow_read_fields   the issue's fields (`issue-fields`)  → fields.json
#   sow_read_records  its event records and comment records:
#                       `events`          → events.tsv (raw, kept for
#                                           quarantine_state) and events.jsonl
#                       `events --kinds`  → kinds.tsv
#                       `comment-records` → crecs.jsonl
#   sow_classify      the trusted comments              → granted, comments.json
# and judges them:
#   sow_unedited_since  the "unedited since" fold (sow.py fold) at an anchor
#   sow_human_pass      the human PASS (D19) → QUARANTINE_HUMAN_PASS
# Every reader starts with the scope test and returns 3 out of scope, before
# any call or write. All are SETTER-GLOBAL where they set anything: call them
# bare, never in $(…). No ticket byte goes through $(…), argv or the
# environment: the reads go to files and the parses read files.
#
# Needs a loaded policy (TRUST_ID/TRUST_VAL) for sow_classify and
# sow_human_pass. Sources paths.sh, issue-events.sh, transition.sh, trust.sh
# and quarantine.sh when their functions are not loaded; each guard names
# every function this file calls from that library (devagent Issue-1050: a
# guard keyed on one function). quarantine.sh wants paths.sh, io.sh and
# config.sh loaded first, as every caller of sow.sh has.
#
# shellcheck shell=bash

_SOW_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
declare -F plugin_root >/dev/null || source "$_SOW_LIB_DIR/paths.sh"
# shellcheck source=/dev/null
{ declare -F bc_rec_parse && declare -F bc_crec_parse && declare -F bc_kinds_check; } >/dev/null \
  || source "$_SOW_LIB_DIR/issue-events.sh"
# shellcheck source=/dev/null
declare -F transition_backend_sh >/dev/null || source "$_SOW_LIB_DIR/transition.sh"
# shellcheck source=/dev/null
{ declare -F trust_grants && declare -F trust_quarantine_label; } >/dev/null \
  || source "$_SOW_LIB_DIR/trust.sh"
# shellcheck source=/dev/null
{ declare -F quarantine_state && declare -F _quarantine_state_fields; } >/dev/null \
  || source "$_SOW_LIB_DIR/quarantine.sh"

# The form comments.json takes when the read failed: nothing is trusted and
# the comment count is unknown.
_SOW_FAILED_JSON='{"total":null,"granted":[],"trusted":[],"meta":[]}'

# sow_read_fields <backend_script> <repo> <num>: the issue's fields, the
# verb's stdout, into $STAGE_DIR/fields.json (stderr dropped). Returns the
# verb's exit; 3 out of scope (no call). <backend_script> is pull's own, as
# fetch's is.
sow_read_fields() {
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 3
  "$1" issue-fields "$2" "$3" > "$STAGE_DIR/fields.json" 2>/dev/null
}

# _sow_parsed <parser> <in> <out>: <parser> over <in> into <out>; 0 iff the
# parse succeeded and kept every line of <in> (a parser drops a line without
# six fields: a dropped line is a malformed read, never a shorter one).
_sow_parsed() {
  local parser="$1" in="$2" out="$3" want got
  "$parser" < "$in" > "$out" 2>/dev/null || return 1
  want="$(grep -c '' < "$in")" || [ "$want" = 0 ] || return 1
  got="$(grep -c '' < "$out")" || [ "$got" = 0 ] || return 1
  [ "$want" = "$got" ]
}

# sow_read_records <backend> <repo> <num>: the post-fetch record reads, in
# this order: `events`, `events --kinds`, `comment-records`, through
# transition_backend_sh (the DEVAGENT_ISSUE_BACKEND_DIR seam). Its own read:
# never the guard's memo (_quarantine_events), so the records are this read's.
# The first failure stops the rest.
# SETTER-GLOBAL SOW_READ SOW_BACKEND — call it bare. SOW_READ is `ok`, or
# `failed <verb> <rc>` with <verb> one of events, events-kinds,
# comment-records and <rc> the verb's exit, or `malformed` when it exited 0
# with output that does not parse: a dropped or unescapable line, an empty
# kinds table, or a kinds line that is not `<kind> TAB <coverage>` in table
# order. Returns 0 either way (a failed read never stops pull), 3 out of
# scope (no call, SOW_READ untouched).
# shellcheck disable=SC2034  # setter-globals
sow_read_records() {
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 3
  local sh rc=0 d="$STAGE_DIR"
  SOW_BACKEND="$1" SOW_READ=""
  # A new read voids every file an earlier one (and its classify) left.
  rm -f "$d/events.tsv" "$d/events.jsonl" "$d/kinds.tsv" "$d/crecs.tsv" "$d/crecs.jsonl" \
    "$d/granted" "$d/comments.json"
  sh="$(transition_backend_sh "$1")"
  "$sh" events "$2" "$3" > "$d/events.tsv" 2>/dev/null || rc=$?
  if [ "$rc" -ne 0 ]; then SOW_READ="failed events $rc"; return 0; fi
  _sow_parsed bc_rec_parse "$d/events.tsv" "$d/events.jsonl" \
    || { SOW_READ="failed events malformed"; return 0; }
  "$sh" events --kinds "$2" > "$d/kinds.tsv" 2>/dev/null || rc=$?
  if [ "$rc" -ne 0 ]; then SOW_READ="failed events-kinds $rc"; return 0; fi
  # An empty table is a failed read, not "nothing supported": fail closed.
  if [ ! -s "$d/kinds.tsv" ] || ! bc_kinds_check sow_read_records < "$d/kinds.tsv" 2>/dev/null; then
    SOW_READ="failed events-kinds malformed"
    return 0
  fi
  "$sh" comment-records "$2" "$3" > "$d/crecs.tsv" 2>/dev/null || rc=$?
  if [ "$rc" -ne 0 ]; then rm -f "$d/crecs.tsv"; SOW_READ="failed comment-records $rc"; return 0; fi
  _sow_parsed bc_crec_parse "$d/crecs.tsv" "$d/crecs.jsonl" || rc=1
  rm -f "$d/crecs.tsv"
  if [ "$rc" -ne 0 ]; then SOW_READ="failed comment-records malformed"; return 0; fi
  SOW_READ=ok
}

# _sow_accounts <crecs.jsonl> <events.jsonl>: one `<id> TAB <atype>` line per
# distinct account the trusted set depends on — every comment author, every
# edited-comment actor, every deleted-comment deleted author (its detail's
# second part; atype `?`). An id outside the actor charset (`?` included) is
# left out: it is never asked, so never granted. Exit non-zero when jq fails.
_sow_accounts() (
  set -o pipefail
  jq -nr --slurpfile c "$1" --slurpfile e "$2" '
    [ ($c[] | {id: .author, atype}),
      ($e[] | select(.kind == "edited-comment") | {id: .actor, atype}),
      ($e[] | select(.kind == "deleted-comment") | {id: .rest, atype: "?"}) ]
    | map(select((.id | type) == "string" and (.id | test("\\A[A-Za-z0-9:._-]+\\z"))))
    | unique_by(.id) | .[]
    | "\(.id)\t\(if (.atype | type) == "string" and (.atype | test("\\A[a-z?]+\\z")) then .atype else "?" end)"' \
    | tr -d '\r'
)

# sow_classify <set>: the trusted set of the last sow_read_records.
# Asks `trust_grants <set> $SOW_BACKEND <id> <atype>` once per distinct
# account id among the comment authors, the edited-comment actors and the
# deleted-comment deleted authors (`?` and an id outside the actor charset
# are never asked: never granted), writes the granted ids to
# $STAGE_DIR/granted, then `sow.py classify` writes $STAGE_DIR/comments.json:
#   {"total": <n|null>, "granted": [<id>…],
#    "trusted": [{"id","author","created","body"}…],
#    "meta": [{"id","granted","created","last_edited","kind","trusted"}…]}
# (the rules are classify()'s, scripts/lib/sow.py). When SOW_READ is not ok,
# or the records are malformed (classify exits non-zero: a repeated comment
# id, a bad time…), comments.json takes the failed form
#   {"total":null,"granted":[],"trusted":[],"meta":[]}
# and a malformed read sets SOW_READ=`failed comment-records malformed`.
# SETTER-GLOBAL SOW_READ — call it bare. Returns 0 when comments.json is
# written, 1 when it cannot be, 3 out of scope (no call, no write).
sow_classify() {
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 3
  local set="$1" d="$STAGE_DIR" id atype rc=0
  if [ "${SOW_READ:-}" = ok ]; then
    : > "$d/granted" || return 1
    if _sow_accounts "$d/crecs.jsonl" "$d/events.jsonl" > "$d/accounts.tsv"; then
      while IFS=$'\t' read -r id atype; do
        if trust_grants "$set" "$SOW_BACKEND" "$id" "$atype"; then
          printf '%s\n' "$id" >> "$d/granted" || return 1
        fi
      done < "$d/accounts.tsv"
    else
      rc=1
    fi
    rm -f "$d/accounts.tsv"
    if [ "$rc" -eq 0 ]; then
      python3 -I -X utf8 "$_SOW_LIB_DIR/sow.py" classify "$d/crecs.jsonl" "$d/events.jsonl" \
        "$d/kinds.tsv" "$d/granted" > "$d/comments.json.tmp" 2>/dev/null || rc=$?
    fi
    if [ "$rc" -eq 0 ]; then
      mv -f "$d/comments.json.tmp" "$d/comments.json" || return 1
      return 0
    fi
    rm -f "$d/comments.json.tmp"
    SOW_READ="failed comment-records malformed"
  fi
  printf '%s\n' "$_SOW_FAILED_JSON" > "$d/comments.json" || return 1
}

# sow_unedited_since <anchor> [<comment-anchor>]: the "unedited since" fold
# (sow.py fold, whose docstring has the rows) over the last sow_read_records
# and sow_classify — did the statement of work change at or after <anchor>?
# A same-second change counts as after. The comment rows (edit, new,
# deletion) start at <comment-anchor>, by default <anchor>. The anchors are
# its only inputs: it reads no QS_* or QF_*, so #716 (approval) and #977 (a
# statement's time; H for the comment rows) substitute their own.
# SETTER-GLOBAL SOW_FOLD_ROW — call it bare: the voiding row (kinds, title,
# body, comment-edit, comment-new, comment-deleted) on rc 1, else empty.
# Returns 0 holds, 1 void, 3 could not run: out of scope, SOW_READ not ok
# (read it after sow_classify), a wrong argument count, or the fold exits
# non-zero (an anchor that is not a YYYY-MM-DDThh:mm:ssZ time, malformed
# staged input).
# shellcheck disable=SC2034  # setter-global
sow_unedited_since() {
  local d="$STAGE_DIR" out args
  SOW_FOLD_ROW=""
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 3
  [ "${SOW_READ:-}" = ok ] && [ "$#" -ge 1 ] && [ "$#" -le 2 ] || return 3
  args=(--anchor "$1")
  [ "$#" -lt 2 ] || args+=(--comment-anchor "$2")
  out="$(python3 -I -X utf8 "$_SOW_LIB_DIR/sow.py" fold "${args[@]}" \
    "$d/events.jsonl" "$d/kinds.tsv" "$d/comments.json" 2>/dev/null)" || return 3
  out="${out//$'\r'/}"
  case "$out" in
    holds) return 0 ;;
    "void kinds"|"void title"|"void body"|"void comment-edit"|"void comment-new"|"void comment-deleted")
      SOW_FOLD_ROW="${out#void }"
      return 1 ;;
  esac
  return 3
}

# sow_human_pass: the human PASS (D19) of this pull, from the last
# sow_read_records and sow_classify. Run it after sow_classify and before
# staging_render, which deletes events.tsv.
# SETTER-GLOBAL QUARANTINE_HUMAN_PASS (declared in quarantine.sh) — call it
# bare. 1 only when all of:
#   - SOW_READ is ok;
#   - quarantine_state over this pull's OWN events ($STAGE_DIR/events.tsv,
#     never the guard's memo _quarantine_events) reads `released` with a
#     release time in the fifth field (`?` is no PASS);
#   - the fold holds at that time (sow_unedited_since; on a void it leaves
#     the row in SOW_FOLD_ROW).
# Else 0. Its QF_* parse is local: the caller's QF_* are left alone.
# Returns 0; 3 out of scope (no read, QUARANTINE_HUMAN_PASS 0).
# shellcheck disable=SC2034  # setter-global; the local QF_* are set by _quarantine_state_fields
sow_human_pass() {
  local label out QF_STATE QF_PRESENT QF_TIME QF_SEQ QF_RTIME
  QUARANTINE_HUMAN_PASS=0
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 3
  [ "${SOW_READ:-}" = ok ] && [ -f "$STAGE_DIR/events.tsv" ] || return 0
  label="$(trust_quarantine_label)"
  [ -n "$label" ] || return 0
  out="$(quarantine_state "$label" trusted_approvers "$SOW_BACKEND" < "$STAGE_DIR/events.tsv")" \
    || return 0
  _quarantine_state_fields "$out"
  [ "$QF_STATE" = released ] && [ "$QF_RTIME" != "?" ] || return 0
  sow_unedited_since "$QF_RTIME" || return 0
  QUARANTINE_HUMAN_PASS=1
}
