#!/usr/bin/env bash
# scripts/lib/claim.sh — the claim at pull (#719). Under a trust policy in
# scope, one worker holds a ticket: pull writes the policy's claim label on it
# and proceeds only when the tracker's history names this worker as the holder.
# The tracker is the authority; the state file's [claims] entry only records
# what pull verified. Spec §8.2. Source-only.
#
# Load after paths.sh, io.sh and config.sh; quarantine.sh, which it sources when
# it is not loaded yet, brings the trust, state and events libraries.
# The setter-globals are called bare, never in $(…): claim_refuse, refuse and
# try_later exit.
#
# shellcheck shell=bash

# #1199: no subshell when paths.sh is already sourced (devagent_dir_of)
if declare -F devagent_dir_of >/dev/null; then devagent_dir_of _CLAIM_LIB_DIR "${BASH_SOURCE[0]}"; else _CLAIM_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; fi
# shellcheck source=/dev/null
declare -F quarantine_pull_guard >/dev/null || source "$_CLAIM_LIB_DIR/quarantine.sh"
# shellcheck source=/dev/null
declare -F transition_fire >/dev/null || source "$_CLAIM_LIB_DIR/transition.sh"

# How often claim_take reads the history for its own record, and the seconds
# between two reads. Measured on GitHub (Issue-719, probe U2): every record was
# visible within 2.5 s of the write. Assigned here, so the environment cannot
# set them.
CLAIM_VERIFY_READS=6
CLAIM_VERIFY_WAIT=2

# CLAIM_TOOK: written (this pull wrote the claim and verified it) or kept (the
# worker already held the ticket). Reset when this file is sourced.
CLAIM_TOOK=""

# _claim_is_worker <backend> <actor>: 0 iff the actor is a worker identity.
_claim_is_worker() {
  [ "$2" != "?" ] && [ -n "${TRUST_ID["worker_identities|$1:$2"]:-}" ]
}

# claim_state <label> <backend> <whoami backend:id>: bc_rec lines on stdin →
# `<holder> <seq> <closed 0|1> <later 0|1> <assigned>` on stdout.
#   holder    none | unowned | ambiguous | <actor id>
#   seq       the seq of the record that made the holder, else -
#   assigned  none | an assigned worker identity that is not <whoami>
# The first `labeled` record of <label> decides. By a worker identity, it makes
# that account the holder until the holder's own or a trusted approver's removal
# (trust_grants); every other record then changes nothing. By anyone else, no
# later record makes a holder until the label is removed: that account may be a
# worker in another host's policy. Records sort by time, then
# by numeric seq; two or more of one second with no order between them (a `?`
# or an equal seq) are folded together by _claim_group. `unowned` is no holder
# while the label is carried: GitHub records no second `labeled` event for a
# carried label, so no worker could ever become its holder. Names compare under
# an ASCII case fold. Needs a loaded policy. Returns 1, printing nothing, when a
# record does not parse or none is a `created` one (as quarantine_state does).
claim_state() {
  local b="$2" who="$3" recs line kind rest
  local holder=none seq=- closed=0 later=0 carried=0 assigned=none group=0 blocked=0
  local -a g_kind=() g_actor=() g_atype=() g_seq=()
  recs="$(set -o pipefail; { bc_rec_parse | jq -rs --arg l "$1" --argjson ls "${TRUST_VAL[later_stages]:-[]}" '
    def fold: ascii_downcase;
    def num: if (.seq | test("^[0-9]+$")) then (.seq | tonumber) else -1 end;
    def ord: sort_by([.time, num]);
    def tok(re): if test(re) then . else "?" end;
    def is_later: fold as $n | any($ls[]; fold == $n);
    if any(.[]; .kind == "created") then . else error("no created record") end
    | ([ .[] | select(.kind == "labeled" or .kind == "unlabeled") | .rest = (.rest // "") ] | ord) as $lab
    | ([ .[] | select(.kind == "transitioned") ] | ord | last | (.rest // "")) as $status
    | ([ .[] | select(.kind == "assigned" or .kind == "unassigned") ] | ord) as $asg
    | ($lab | map(select((.rest | fold) == ($l | fold)))) as $claim
    | (if $status == "closed" then "closed" else empty end),
      (if ($status | is_later)
          or any($lab | group_by(.rest | fold)[]; (last.kind == "labeled") and (last.rest | is_later))
       then "later" else empty end),
      (if ($claim | length) > 0 and ($claim | last.kind) == "labeled" then "carried" else empty end),
      ($asg | group_by(.id)[] | last | select(.kind == "assigned")
       | "assigned \(.id | tostring | tok("^[A-Za-z0-9:._-]+$"))"),
      ($claim | group_by(.time)[]
       | ((length > 1) and (any(.[]; num < 0) or ((map(num) | unique | length) < length))) as $un
       | (if $un then "group" else empty end),
         (.[] | "\(.kind) \(.actor | tok("^[A-Za-z0-9:._-]+$")) \(.atype | tok("^[a-z]+$")) \(.seq | tok("^[0-9]+$"))"),
         (if $un then "end" else empty end))' | tr -d '\r'; } 2>/dev/null)" || return 1
  while IFS= read -r line; do
    kind="${line%% *}" rest="${line#* }"
    case "$kind" in
      closed) closed=1 ;;
      later) later=1 ;;
      carried) carried=1 ;;
      assigned)
        if [ "$assigned" = none ] && [ "$b:$rest" != "$who" ] && _claim_is_worker "$b" "$rest"; then
          assigned="$rest"
        fi ;;
      group) group=1 g_kind=() g_actor=() g_atype=() g_seq=() ;;
      end) group=0; _claim_group "$b" ;;
      labeled|unlabeled)
        local actor="${rest%% *}" atype s
        rest="${rest#* }" atype="${rest%% *}" s="${rest#* }"
        if [ "$group" = 1 ]; then
          g_kind+=("$kind") g_actor+=("$actor") g_atype+=("$atype") g_seq+=("$s")
        elif [ "$kind" = labeled ]; then
          if [ "$holder" = none ] && [ "$blocked" = 0 ]; then
            if _claim_is_worker "$b" "$actor"; then holder="$actor" seq="$s"; else blocked=1; fi
          fi
        elif [ "$holder" = none ] || { [ "$holder" != ambiguous ] && [ "$actor" = "$holder" ]; } \
             || trust_grants trusted_approvers "$b" "$actor" "$atype"; then
          holder=none seq=- blocked=0
        fi ;;
    esac
  done <<<"$recs"
  if [ "$holder" = none ] && [ "$carried" = 1 ]; then holder=unowned; fi
  printf '%s %s %s %s %s\n' "$holder" "$seq" "$closed" "$later" "$assigned"
}

# _claim_group <backend>: fold one group of same-second records that have no
# order between them into claim_state's <holder>, <seq> and <blocked> (its
# locals, as are the g_* arrays). The result is `ambiguous` only when two orders
# of the group give different holders; once ambiguous, a group settles nothing.
_claim_group() {
  local b="$1" i j removed=0 worker="" wseq=- many=0 other=0 undone=0
  [ "$holder" != ambiguous ] || return 0
  for i in "${!g_kind[@]}"; do
    [ "${g_kind[$i]}" = labeled ] || continue
    _claim_is_worker "$b" "${g_actor[$i]}" || { other=1; continue; }
    if [ -z "$worker" ]; then worker="${g_actor[$i]}" wseq="${g_seq[$i]}"
    elif [ "$worker" != "${g_actor[$i]}" ]; then many=1; fi
  done
  for i in "${!g_kind[@]}"; do
    [ "${g_kind[$i]}" = unlabeled ] || continue
    undone=1
    if [ "${g_actor[$i]}" = "$holder" ] \
       || trust_grants trusted_approvers "$b" "${g_actor[$i]}" "${g_atype[$i]}"; then
      removed=1
    elif [ "$holder" = none ]; then
      # A worker labelled in the group and removing in it may have held between.
      for j in "${!g_kind[@]}"; do
        if [ "${g_kind[$j]}" = labeled ] && [ "${g_actor[$j]}" = "${g_actor[$i]}" ] \
           && _claim_is_worker "$b" "${g_actor[$j]}"; then removed=1; fi
      done
    fi
  done
  if [ "$holder" != none ]; then
    [ "$removed" = 1 ] || return 0
    if [ -z "$worker" ]; then holder=none seq=-; else holder=ambiguous seq=-; fi
  elif [ "$blocked" = 1 ] && [ "$undone" = 0 ]; then
    return 0
  elif [ -n "$worker" ]; then
    if [ "$many" = 0 ] && [ "$removed" = 0 ] && [ "$other" = 0 ] && [ "$blocked" = 0 ]; then holder="$worker" seq="$wseq"
    else holder=ambiguous seq=-; fi
    blocked=0
  elif [ "$undone" = 1 ]; then blocked=0
  else blocked="$other"; fi
}

# claim_read: the QK_* ticket's claim state over one `events` read (the
# quarantine guard's memo, when it stands). SETTER-GLOBAL CLAIM_HOLDER
# CLAIM_SEQ CLAIM_CLOSED CLAIM_LATER CLAIM_ASSIGNED; returns the read's exit, or
# 1 when the records do not parse, the CLAIM_* then empty. Call it bare or in a
# condition.
# shellcheck disable=SC2034  # CLAIM_SEQ is read by pull.sh's run record
claim_read() {
  local out
  CLAIM_HOLDER="" CLAIM_SEQ="" CLAIM_CLOSED="" CLAIM_LATER="" CLAIM_ASSIGNED=""
  _quarantine_events "$QK_BACKEND" "$QK_REPO" "$QK_NUM"
  [ "$QE_RC" = 0 ] || return "$QE_RC"
  out="$(printf '%s\n' "$QE_OUT" | claim_state "$(trust_claim_label)" "$QK_BACKEND" "$TRUST_WHOAMI")" || return 1
  read -r CLAIM_HOLDER CLAIM_SEQ CLAIM_CLOSED CLAIM_LATER CLAIM_ASSIGNED <<<"$out"
}

# claim_refuse <variant> [<backend:id>]: the ticket is held elsewhere — the
# fixed message on stderr, exit `held`. It writes nothing and removes nothing.
claim_refuse() {
  claim_message "$1" "$QK_KEY" "${2:-}" >&2
  exit "$(trust_exit_code held)"
}

# _claim_read_failed <rc>: refuse for now on a history that could not be read.
_claim_read_failed() {
  if [ "$QE_RC" = 0 ]; then
    try_later events-unavailable "$QK_REPO#$QK_NUM" parse
  fi
  try_later events-unavailable "$QK_REPO#$QK_NUM" "$1${QE_ERR:+; $QE_ERR}"
}

# _claim_holder_refuse: refuse when CLAIM_HOLDER is another worker, or no
# single one; return for whoami and for none.
_claim_holder_refuse() {
  case "$CLAIM_HOLDER" in
    none) ;;
    ambiguous|unowned) claim_refuse "$CLAIM_HOLDER" ;;
    *) [ "$QK_BACKEND:$CLAIM_HOLDER" = "$TRUST_WHOAMI" ] || claim_refuse held "$QK_BACKEND:$CLAIM_HOLDER" ;;
  esac
}

# _claim_assignment_counts: 0 iff the backend's history records both
# assignments and their removals in full; a partial one proves no assignee.
_claim_assignment_counts() {
  local be kind cov
  be="$(transition_backend_sh "$QK_BACKEND")"
  for kind in assigned unassigned; do
    cov="$(bc_events_coverage "$be" "$QK_REPO" "$kind" 2>/dev/null)" \
      || try_later events-unavailable "$QK_REPO#$QK_NUM" kinds
    [ "$cov" = full ] || return 1
  done
}

# _claim_stage_check <project> <label>: refuse 9 when the project's stage map
# uses the claim label for a stage: a transition removes the other stages'
# labels, so this worker's own on_ship would end its claim. JIRA's stages are
# statuses, which a label cannot be.
_claim_stage_check() {
  local s t key
  [ "$QK_BACKEND" != jira ] || return 0
  key="$(_stage_map_key "$QK_BACKEND" "$2")"
  stage_map_prime "$QK_BACKEND" "$1"
  for s in $_TRANSITION_STAGES; do
    t="$(stage_map_target "$QK_BACKEND" "$1" "$s")" || continue
    if [ -n "$t" ] && [ "$(_stage_map_key "$QK_BACKEND" "$t")" = "$key" ]; then
      refuse claim-stage-label "$2" "$s"
    fi
  done
  config_prime_clear
}

# claim_pull_guard <project> <issue_id>: before the fetch, refuse a ticket this
# worker may not claim. Call it bare, right after quarantine_pull_guard, whose
# QK_* and `events` read it uses. Out of scope it does nothing. In scope: no
# `claim` in the policy, or one that is also a stage label, refuses 9; closed,
# held by another worker, held by none that can be named, assigned to another
# worker, or in a later stage exits 8. A ticket this worker holds passes the
# last, and only that. When a claim will be written,
# the label must exist on the repo (4 and no verb refuse 9, else retry, 10).
claim_pull_guard() {
  local label rc=0
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 0
  CLAIM_TOOK=""
  label="$(trust_claim_label)"
  [ -n "$label" ] || refuse claim-unmapped
  if [ -z "$QK_SOURCE" ] || [ -z "$QK_REPO" ]; then return 0; fi
  _claim_stage_check "$1" "$label"
  claim_read || _claim_read_failed "$?"
  [ "$CLAIM_CLOSED" = 0 ] || claim_refuse closed
  _claim_holder_refuse
  if [ "$CLAIM_ASSIGNED" != none ] && _claim_assignment_counts; then
    claim_refuse assigned "$QK_BACKEND:$CLAIM_ASSIGNED"
  fi
  if [ "$CLAIM_HOLDER" != none ]; then CLAIM_TOOK=kept; return 0; fi
  [ "$CLAIM_LATER" = 0 ] || claim_refuse later
  "$(transition_backend_sh "$QK_BACKEND")" state-exists "$QK_REPO" "$label" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) ;;
    4) refuse claim-label-missing "$label" "$QK_REPO" ;;
    2|78) refuse state-exists-unsupported "$QK_BACKEND" "$rc" ;;
    *) try_later state-exists-unavailable "$label" "$QK_REPO" "$rc" ;;
  esac
}

# claim_take <project> <issue_id>: claim the ticket the guard let through, and
# return only when the tracker names this worker as its holder. A ticket the
# guard saw held by this worker is kept: no write and no read. Else it writes
# the claim label, fires on_draft_start as a courtesy (which alone obeys
# fork_only, and never stops the pull), and reads the history back until the
# holder shows: another holder, or an order nobody can tell, exits 8 at once; a
# failed write, or no record after CLAIM_VERIFY_READS reads, exits 10. It never
# removes a label. SETTER-GLOBAL CLAIM_TOOK (written|kept) and claim_read's;
# call it bare, before anything of the ticket is written to disk.
claim_take() {
  local project="$1" id="$2" rc=0 err diag n
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 0
  [ "$CLAIM_TOOK" != kept ] || return 0
  err="$(mktemp)"
  "$(transition_backend_sh "$QK_BACKEND")" transition "$QK_REPO" "$QK_NUM" claim --project "$project" >/dev/null 2>"$err" || rc=$?
  diag="$(_quarantine_errline "$err")"
  [ "$rc" -eq 0 ] || try_later claim-write-failed "$QK_REPO#$QK_NUM" "$rc${diag:+; $diag}"
  transition_fire pull "$project" "$id" on_draft_start "$QK_BACKEND" "$QK_REPO" "$QK_NUM"
  for (( n = 1; n <= CLAIM_VERIFY_READS; n++ )); do
    [ "$n" -eq 1 ] || sleep "$CLAIM_VERIFY_WAIT"
    quarantine_events_forget
    rc=0
    claim_read || { rc=$?; continue; }
    [ "$CLAIM_HOLDER" != unowned ] || continue
    _claim_holder_refuse
    if [ "$CLAIM_HOLDER" != none ]; then CLAIM_TOOK=written; return 0; fi
  done
  [ "$rc" -eq 0 ] || _claim_read_failed "$rc"
  [ "$CLAIM_HOLDER" != unowned ] || claim_refuse unowned
  try_later claim-unconfirmed "$QK_REPO#$QK_NUM" "$CLAIM_VERIFY_READS"
}
