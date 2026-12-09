#!/usr/bin/env bash
# scripts/lib/provenance.sh — the provenance decision of one pull (#716; spec
# §8.2): did a trusted approver approve the statement of work pull just read?
# Source-only; do not execute.
#
# The rules are scripts/lib/provenance.py's, a pure fold over the post-fetch
# read that sow.sh staged in $STAGE_DIR (its docstring has every rule). This
# file is the fold's caller:
#   provenance_decide   hands the fold the policy's keys, how far the read got
#                       and the release sow_human_pass published; asks the
#                       trust predicate which actors pass; takes back one
#                       record line → QUARANTINE_PROVENANCE,
#                       QUARANTINE_PROVENANCE_DETAIL, PROV_RECORD
# It makes no tracker call and parses no record: the staged reads are opened
# only by provenance.py. Nothing here prints. No ticket text goes through
# $(…), argv or the environment: the fold reads files and writes files. What
# a shell variable holds of the tracker's is an account id of the actor
# charset (each line of the `actors` list; the release's actor), the
# release's time, and the one line kept of the fold's output, which is of
# PROV_RECORD_RE: fixed words, a tracker time and such an id. Two of those
# do reach an argv: the release's time and actor go to `jq` as `--arg`, both
# checked against their charsets first (quarantine.sh's
# _quarantine_state_fields).
#
# Needs a loaded policy (TRUST_ID/TRUST_VAL) and, run before it in this order,
# sow.sh's sow_read_records, sow_classify and sow_human_pass. Sources trust.sh
# when trust_grants is not loaded.
#
# shellcheck shell=bash

# #1199: no subshell when paths.sh is already sourced (devagent_dir_of)
if declare -F devagent_dir_of >/dev/null; then devagent_dir_of _PROVENANCE_LIB_DIR "${BASH_SOURCE[0]}"; else _PROVENANCE_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; fi
# shellcheck source=/dev/null
declare -F trust_grants >/dev/null || source "$_PROVENANCE_LIB_DIR/trust.sh"

# The record grammar: provenance.py's RECORD_RE, byte for byte
# (tests/provenance-lib.bats compares this copy with the `grammar` verb's
# output). An ERE; _provenance_record matches it in the C locale.
PROV_RECORD_RE='^(PASS|QUARANTINE) (pass|fail|unknown) approval=(pass|fail|unknown) unedited=(pass|fail:(title|body|comment-edit|comment-new|comment-deleted)|unknown|na) independence=(pass|fail|unknown|off|na) reporter=(pass|fail|unknown|off) steering=(pass|fail|unknown|na) via=(label|status|release|-) at=([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z|-) by=([A-Za-z0-9:._-]+|\?|-) cause=(read|coverage|actor|history|created|-) mode=(required|optional)( fallback=reporter)?$'

# _provenance_record <file>: the fold's line, accepted or not.
# SETTER-GLOBAL PROV_RECORD — call it bare: the line in <file>, when <file> is
# one line of PROV_RECORD_RE and its LF and nothing else (no second line, no
# CR, no NUL: `read` drops a NUL, so the size is compared too); else returns 1
# with PROV_RECORD empty. Matched in the C locale, where a range is its ASCII
# bytes and a length is a byte count.
_provenance_record() {
  local LC_ALL=C line="" size
  PROV_RECORD=""
  IFS= read -r line < "$1" || return 1
  size="$(wc -c < "$1" | tr -d ' ')" || return 1
  [ "$size" = "$(( ${#line} + 1 ))" ] || return 1
  [[ "$line" =~ $PROV_RECORD_RE ]] || return 1
  PROV_RECORD="$line"
}

# _provenance_fold: the fold over the staged reads, and its line.
# SETTER-GLOBAL PROV_RECORD (through _provenance_record) — call it bare.
# Returns 1 when any step fails. The caller drops its stderr. Its files, all
# in $STAGE_DIR, where staging_render deletes them with the staged reads:
#   params.json          the fold's parameters (provenance.py's docstring has
#                        the shape): the policy's approval, revoking,
#                        approver_not_author, require_trusted_reporter and
#                        provenance, as the loader printed them; `read`; and
#                        the release, null unless SOW_RELEASE_TIME and
#                        SOW_RELEASE_ACTOR are both set
#   actors.tsv           whom to ask about: the fold's `actors` list, one
#                        `<id> TAB <atype>` line per distinct actor of a
#                        record that can approve or report (never `?`, the
#                        literal `whoami` or an id outside the actor charset)
#   approvers, reporters the ids of that list that trust_grants granted for
#                        trusted_approvers and for trusted_reporters, each
#                        asked once per id, with sow_read_records' backend
#   provenance.record    what the fold printed
# `read` says how far sow.sh's post-fetch read got, from SOW_READ:
#   ok                          ok
#   failed comment-records …    partial
#   failed events-kinds …       kinds-failed
#   failed events …             none
# and anything else (no read at all) is none too: the fold then opens
# params.json alone and nothing is asked of the trust predicate. A key the
# loaded policy does not hold goes in as null, which the fold refuses: the
# defaults are the loader's, and are not repeated here.
_provenance_fold() {
  local d="$STAGE_DIR" py="$_PROVENANCE_LIB_DIR/provenance.py" how id atype
  case "${SOW_READ:-}" in
    ok) how=ok ;;
    "failed comment-records "*) how=partial ;;
    "failed events-kinds "*) how=kinds-failed ;;
    *) how=none ;;
  esac
  # A new decision voids every file an earlier one left.
  rm -f "$d/params.json" "$d/actors.tsv" "$d/approvers" "$d/reporters" "$d/provenance.record"
  jq -n --argjson approval "${TRUST_VAL[approval]:-null}" \
        --argjson revoking "${TRUST_VAL[revoking]:-null}" \
        --argjson not_author "${TRUST_VAL[approver_not_author]:-null}" \
        --argjson reporter "${TRUST_VAL[require_trusted_reporter]:-null}" \
        --argjson mode "${TRUST_VAL[provenance]:-null}" \
        --arg read "$how" --arg rtime "${SOW_RELEASE_TIME:-}" --arg ractor "${SOW_RELEASE_ACTOR:-}" \
    '{approval: $approval, revoking: $revoking, approver_not_author: $not_author,
      require_trusted_reporter: $reporter, mode: $mode, read: $read,
      release: (if $rtime != "" and $ractor != "" then {time: $rtime, actor: $ractor} else null end)}' \
    > "$d/params.json" || return 1
  if [ "$how" != none ]; then
    : > "$d/approvers" || return 1
    : > "$d/reporters" || return 1
    python3 -I -X utf8 "$py" actors "$d/events.jsonl" > "$d/actors.tsv" || return 1
    while IFS=$'\t' read -r id atype; do
      if trust_grants trusted_approvers "${SOW_BACKEND:-}" "$id" "$atype"; then
        printf '%s\n' "$id" >> "$d/approvers" || return 1
      fi
      if trust_grants trusted_reporters "${SOW_BACKEND:-}" "$id" "$atype"; then
        printf '%s\n' "$id" >> "$d/reporters" || return 1
      fi
    done < "$d/actors.tsv"
  fi
  python3 -I -X utf8 "$py" decide "$d/params.json" "$d/events.jsonl" "$d/kinds.tsv" "$d/comments.json" \
    "$d/approvers" "$d/reporters" > "$d/provenance.record" || return 1
  _provenance_record "$d/provenance.record"
}

# provenance_decide: the provenance decision of this pull, from the last
# sow_read_records, sow_classify and sow_human_pass. Run it after
# sow_human_pass and before staging_render, which deletes the staged reads.
# SETTER-GLOBAL QUARANTINE_PROVENANCE, QUARANTINE_PROVENANCE_DETAIL (both
# declared in quarantine.sh, which resets them when it is sourced) and
# PROV_RECORD — call it bare. All three are emptied on entry; when it decides:
#   PROV_RECORD                   the fold's record line, whole
#   QUARANTINE_PROVENANCE         the line's first word, PASS or QUARANTINE.
#                                 The verdict is the fold's: nothing here
#                                 derives it a second time
#   QUARANTINE_PROVENANCE_DETAIL  empty on PASS. On QUARANTINE,
#                                 `provenance <result> <rule>[ <cause>]`:
#                                 <result> is the line's second word (fail or
#                                 unknown); <rule> the first of approval,
#                                 unedited, independence, reporter, steering
#                                 whose value starts with that word; <cause>
#                                 the line's cause, added when the result is
#                                 unknown and the cause is not `-`
# Returns 0 decided; 1 could not run (jq or python failed, a file could not
# be written, or the fold printed anything but one line of the grammar): the
# three globals are empty; 3 out of scope (no read, no write, no python).
# shellcheck disable=SC2034  # setter-globals
provenance_decide() {
  local rule
  local -a f=()
  QUARANTINE_PROVENANCE="" QUARANTINE_PROVENANCE_DETAIL="" PROV_RECORD=""
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 3
  # Bare, so the record survives. Its stderr is dropped whole: a child's could
  # carry ticket bytes.
  _provenance_fold 2>/dev/null || return 1
  # The line is of the grammar: verdict, result, the five rules in order, via,
  # at, by, cause, mode.
  IFS=' ' read -ra f <<<"$PROV_RECORD"
  QUARANTINE_PROVENANCE="${f[0]}"
  [ "${f[0]}" = QUARANTINE ] || return 0
  for rule in "${f[@]:2:5}"; do
    if [[ "${rule#*=}" == "${f[1]}"* ]]; then
      QUARANTINE_PROVENANCE_DETAIL="provenance ${f[1]} ${rule%%=*}"
      if [ "${f[1]}" = unknown ] && [ "${f[10]}" != "cause=-" ]; then
        QUARANTINE_PROVENANCE_DETAIL+=" ${f[10]#cause=}"
      fi
      break
    fi
  done
  return 0
}
