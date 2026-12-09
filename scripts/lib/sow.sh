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
#   sow_human_pass      the human PASS (D19) → QUARANTINE_HUMAN_PASS, and
#                       the release it read → SOW_RELEASE_TIME, SOW_RELEASE_ACTOR
# and, after pull's promote, keeps the plan baseline <issue-dir>/sow_hash:
#   sow_hash_check      the file's one shape rule (dies before the promote)
#   sow_baseline        rules 0 to 6: the baseline and the in-work release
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

# #1199: no subshell when paths.sh is already sourced (devagent_dir_of)
if declare -F devagent_dir_of >/dev/null; then devagent_dir_of _SOW_LIB_DIR "${BASH_SOURCE[0]}"; else _SOW_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; fi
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
# sow_baseline's libraries (paths.sh and io.sh are loaded by then).
# shellcheck source=/dev/null
{ declare -F checklist_current_step && declare -F checklist_active_step_state_by_name \
    && declare -F checklist_revision_number; } >/dev/null \
  || source "$_SOW_LIB_DIR/checklist.sh"
# shellcheck source=/dev/null
declare -F log_append >/dev/null || source "$_SOW_LIB_DIR/log.sh"
# shellcheck source=/dev/null
declare -F state_issue_get >/dev/null || source "$_SOW_LIB_DIR/state.sh"
# shellcheck source=/dev/null
declare -F state_ctx_set_many >/dev/null || source "$_SOW_LIB_DIR/active.sh"
# shellcheck source=/dev/null
declare -p PRESHIP_RECORD_KEYS >/dev/null 2>&1 || source "$_SOW_LIB_DIR/preship-report.sh"   # #1240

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
# order. Returns 0 either way (the read itself never stops pull: #716's
# provenance decision judges a failed one), 3 out of scope (no call, SOW_READ
# untouched).
# shellcheck disable=SC2034  # setter-globals
sow_read_records() {
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 3
  local sh d="$STAGE_DIR"
  SOW_BACKEND="$1" SOW_READ=""
  # A new read voids every file an earlier one (and its classify) left.
  rm -f "$d/events.tsv" "$d/events.jsonl" "$d/kinds.tsv" "$d/crecs.tsv" "$d/crecs.jsonl" \
    "$d/granted" "$d/comments.json"
  sh="$(transition_backend_sh "$1")"
  "$sh" events "$2" "$3" > "$d/events.tsv" 2>/dev/null \
    || { SOW_READ="failed events $?"; return 0; }
  _sow_parsed bc_rec_parse "$d/events.tsv" "$d/events.jsonl" \
    || { SOW_READ="failed events malformed"; return 0; }
  "$sh" events --kinds "$2" > "$d/kinds.tsv" 2>/dev/null \
    || { SOW_READ="failed events-kinds $?"; return 0; }
  # An empty table is a failed read, not "nothing supported": fail closed.
  if [ ! -s "$d/kinds.tsv" ] || ! bc_kinds_check sow_read_records < "$d/kinds.tsv" 2>/dev/null; then
    SOW_READ="failed events-kinds malformed"
    return 0
  fi
  "$sh" comment-records "$2" "$3" > "$d/crecs.tsv" 2>/dev/null \
    || SOW_READ="failed comment-records $?"
  [ -n "$SOW_READ" ] || _sow_parsed bc_crec_parse "$d/crecs.tsv" "$d/crecs.jsonl" \
    || SOW_READ="failed comment-records malformed"
  rm -f "$d/crecs.tsv"
  [ -n "$SOW_READ" ] || SOW_READ=ok
}

# _sow_accounts <crecs.jsonl> <events.jsonl>: one `<id> TAB <atype>` line per
# distinct account the trusted set depends on — every comment author, every
# edited-comment actor, every deleted-comment deleted author (its detail's
# second part; atype `?`). An id outside the actor charset (`?` included) is
# left out: it is never asked, so never granted. So is the literal `whoami`,
# which trust_grants reads as this session's own account (#953 redmr). Exit non-zero when jq fails.
_sow_accounts() (
  set -o pipefail
  jq -nr --slurpfile c "$1" --slurpfile e "$2" "$BC_EVENTS_JQ"'
    [ ($c[] | {id: .author, atype}),
      ($e[] | select(.kind == "edited-comment") | {id: .actor, atype}),
      ($e[] | select(.kind == "deleted-comment") | {id: .rest, atype: "?"}) ]
    | map(select((.id | type) == "string" and .id != "?" and .id != "whoami" and (.id | bc_is_actor)))
    | unique_by(.id) | .[]
    | "\(.id)\t\(if (.atype as $a | bc_atypes | index([$a])) != null then .atype else "?" end)"' \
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
  local set="$1" d="$STAGE_DIR" id atype
  if [ "${SOW_READ:-}" = ok ]; then
    : > "$d/granted" || return 1
    if _sow_accounts "$d/crecs.jsonl" "$d/events.jsonl" > "$d/accounts.tsv"; then
      while IFS=$'\t' read -r id atype; do
        if trust_grants "$set" "$SOW_BACKEND" "$id" "$atype"; then
          printf '%s\n' "$id" >> "$d/granted" || return 1
        fi
      done < "$d/accounts.tsv"
      if python3 -I -X utf8 "$_SOW_LIB_DIR/sow.py" classify "$d/crecs.jsonl" "$d/events.jsonl" \
           "$d/kinds.tsv" "$d/granted" > "$d/comments.json.tmp" 2>/dev/null; then
        rm -f "$d/accounts.tsv"
        mv -f "$d/comments.json.tmp" "$d/comments.json" || return 1
        return 0
      fi
    fi
    rm -f "$d/accounts.tsv" "$d/comments.json.tmp"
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
# SETTER-GLOBAL QUARANTINE_HUMAN_PASS (declared in quarantine.sh) and
# SOW_PASS_WHY — call it bare. QUARANTINE_HUMAN_PASS is 1 only when all of:
#   - SOW_READ is ok;
#   - quarantine_state over this pull's OWN events ($STAGE_DIR/events.tsv,
#     never the guard's memo _quarantine_events) reads `released` with a
#     release time in the fifth field (`?` is no PASS);
#   - the fold holds at that time (sow_unedited_since; on a void it leaves
#     the row in SOW_FOLD_ROW).
# Else 0. SOW_PASS_WHY says why a release that stands was not honoured, as a
# fixed token for pull's line: `read` (SOW_READ not ok), `undated` (the
# release time is `?`), `void <row>` (the fold's row), `unchecked` (this
# read's events do not parse, or the fold could not run); empty when the
# PASS is 1 or no release stands. Whether a release stands comes from this
# read's events; only when the `events` verb failed, or its records do not
# parse, is the guard's QS_STATE consulted, and then only for SOW_PASS_WHY,
# never for the PASS. Its QF_* parse is local: the caller's QF_* are left
# alone. Returns 0; 3 out of scope (no read, QUARANTINE_HUMAN_PASS 0).
# SETTER-GLOBAL SOW_RELEASE_TIME and SOW_RELEASE_ACTOR too (#716): the
# release as this read's quarantine_state gave it, its fifth and sixth
# fields, for a reader that counts the release as an approval. Both are set
# when this read's own events show `released` with a time and an actor id,
# whether or not the fold holds and whatever a later read did; else both are
# empty (held, none, an undated release, a failed `events`, out of scope).
# Never the guard's QS_*, and never derived a second time.
# shellcheck disable=SC2034  # setter-global; the local QF_* are set by _quarantine_state_fields
sow_human_pass() {
  local label out have=0 rc=0 QF_STATE QF_PRESENT QF_TIME QF_SEQ QF_RTIME QF_RACTOR
  QUARANTINE_HUMAN_PASS=0 SOW_PASS_WHY="" SOW_FOLD_ROW="" SOW_RELEASE_TIME="" SOW_RELEASE_ACTOR=""
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 3
  label="$(trust_quarantine_label)"
  [ -n "$label" ] || return 0
  # A failed `events` verb leaves events.tsv partial or empty: not this
  # read's events.
  if [[ "${SOW_READ:-}" != "failed events "* ]] && [ -f "$STAGE_DIR/events.tsv" ] \
     && out="$(quarantine_state "$label" trusted_approvers "$SOW_BACKEND" < "$STAGE_DIR/events.tsv")"; then
    _quarantine_state_fields "$out"
    have=1
  fi
  if [ "$have" = 0 ]; then
    # No events of this read to judge by: the PASS is 0. Say why only when
    # the guard's own read saw a release.
    [ "${QS_STATE:-}" = released ] || return 0
    if [ "${SOW_READ:-}" = ok ]; then SOW_PASS_WHY="unchecked"; else SOW_PASS_WHY="read"; fi
    return 0
  fi
  [ "$QF_STATE" = released ] || return 0
  if [ "$QF_RTIME" != "?" ] && [ "$QF_RACTOR" != "?" ]; then
    SOW_RELEASE_TIME="$QF_RTIME" SOW_RELEASE_ACTOR="$QF_RACTOR"
  fi
  if [ "${SOW_READ:-}" != ok ]; then SOW_PASS_WHY="read"; return 0; fi
  if [ "$QF_RTIME" = "?" ]; then SOW_PASS_WHY="undated"; return 0; fi
  sow_unedited_since "$QF_RTIME" || rc=$?
  case "$rc" in
    0) QUARANTINE_HUMAN_PASS=1 ;;
    1) SOW_PASS_WHY="void $SOW_FOLD_ROW" ;;
    *) SOW_PASS_WHY="unchecked" ;;
  esac
  return 0
}

# sow_hash_check <issue_dir>: dies (exit 1) when <issue_dir>/sow_hash exists
# and is not one line of 64 lowercase hex digits (its LF optional); 0 when it
# is, or is absent. The file's one shape rule: pull runs it before
# staging_promote, so a bad file stops pull with nothing written, whatever
# the issue's state, and sow_baseline runs it before it reads the file.
sow_hash_check() {
  local f="$1/sow_hash" n line=""
  [ -e "$f" ] || [ -L "$f" ] || return 0
  if [ -f "$f" ] && [ -r "$f" ]; then
    n="$(wc -c < "$f" | tr -d ' ')"
    IFS= read -r line < "$f" || true
    # read drops a NUL, so grep -x (one whole line, NUL-free) checks the bytes.
    if { [ "$n" = 64 ] || [ "$n" = 65 ]; } && [[ "$line" =~ ^[0-9a-f]{64}$ ]] \
       && LC_ALL=C grep -qxE '[0-9a-f]{64}' "$f"; then
      return 0
    fi
  fi
  die "sow_hash is not one line of 64 lowercase hex digits: $f; fix it, or delete it to accept the pulled text as the baseline"
}

# _sow_try_later <message>: the in-work release could not finish after the
# promote. <message> on stderr, then the `try-later` row's exit (10), read by
# id from refusals.sh: the text was promoted, sow_hash is unchanged, and the
# next pull retries. A child that fails for a standing reason fails the same
# way on each retry; the message names the child and its exit for the operator.
_sow_try_later() {
  printf '%s: %s\n' "$(basename "$0")" "$1" >&2
  exit "$(trust_exit_code try-later)"
}

# _sow_hash_write <issue_dir> <hash> <issue_id>: <hash> as sow_hash's one
# line, by temp file and mv. Exit 10 when it cannot be written.
_sow_hash_write() {
  local f="$1/sow_hash"
  if printf '%s\n' "$2" > "$f.tmp" && mv -f "$f.tmp" "$f"; then return 0; fi
  rm -f "$f.tmp"
  _sow_try_later "in-work release: could not write $f for $3; the next pull retries"
}

# _sow_change_append <file> <line>: append <line> to <file>, creating it and
# its dir when absent, after a newline when the file's last byte is not one.
# Never replaces the file (fetched MR comments stay above), and appends
# nothing when a line equal to <line> is already there (a retry). Exit 10
# when it cannot be written.
_sow_change_append() {
  local f="$1" line="$2" issue_id="$3"
  if [ -f "$f" ] && grep -qxF -- "$line" "$f"; then return 0; fi
  {
    mkdir -p "$(dirname "$f")" \
      && if [ -s "$f" ] && [ "$(tail -c 1 "$f" | wc -l | tr -d ' ')" = 0 ]; then printf '\n' >> "$f"; fi \
      && printf '%s\n' "$line" >> "$f"
  } || _sow_try_later "in-work release: could not append the change line to $f for $issue_id; sow_hash is unchanged and the next pull retries"
}

# _sow_note <issue_dir> <line>: print <line>, and log it unless the checklist
# already holds it (a later pull meeting the same two hashes logs nothing new).
_sow_note() {
  info "$2"
  grep -qF -- "pull: $2" "$1/checklist.md" 2>/dev/null || log_append "$1" pull "$2"
}

# sow_baseline <project> <issue_id> <issue_dir> <hash> [scaffolded]: the statement-of-work
# baseline and the in-work release (#953; spec §8.2), after pull's promote
# block and its parked-flag cleanup. <hash> is H', this pull's STAGE_SOW;
# sow_hash holds H, the hash the current plan was built from. N is the
# current revision (checklist_revision_number); the anchor row is the active
# block's `draft` row, else its `implement` row. The first rule that matches
# applies:
#   0 SOW_READ is not ok (the post-fetch read failed, so H' lacks the trusted
#     comments): no other rule runs. When sow_hash is absent and <scaffolded>
#     is `scaffolded` (this pull created checklist.md, so the plan will be
#     built from exactly the text it promoted), H' is written as the
#     baseline; otherwise sow_hash is left alone. Logs and prints which.
#   1 no current step (checklist_current_step prints `done`): sow_hash left
#     alone; when H' differs, the change is logged (<old> `none` when absent).
#   2 no sow_hash: H' written.
#   3 H' equals H: nothing.
#   4 anchor draft [ ] or [~], or anchor implement [ ]: state `revision` set
#     to N; when revisions/r<N-1>/comments.md holds this change line and
#     pending_comments_file is unset (revise.sh appended its block and
#     failed before its state write), the rest of that write: pending_comments_file
#     set to that file, and last_step, last_step_name, verified_head,
#     preship_pin_head, verified_by and the preship record (#1240's eleven
#     PRESHIP_RECORD_KEYS) reset as revise.sh resets them;
#     then H' written.
#   5 anchor draft [x]: state `revision` set to N; the change line appended
#     to revisions/r<N>/comments.md (once); revise.sh <project> <issue_id>
#     --no-chain (its stdout to stderr: pull's stdout stays `pulled <id>`);
#     then H' written.
#   6 anything else (draft [-] [!] [?] [P], implement not [ ], neither row):
#     stuck.sh pinned to <issue_id> with the change line as the reason;
#     sow_hash kept.
# A STUCK file that already stands (the operator's, or rule 6's own) holds
# rules 5 and 6: no revision opens through it and stuck.sh is not re-run;
# sow_hash is kept and the hold is logged once (SOW_RULE 6). The first pull
# after /devagent:unstuck applies the change.
# The change line is `statement of work changed since the plan (sow_hash
# <old> -> <new>)`: hashes only. When revise.sh or stuck.sh fails, or a
# write does, it exits 10 naming the in-work release, sow_hash unchanged:
# the next pull retries. A malformed sow_hash dies (sow_hash_check).
# SETTER-GLOBAL SOW_RULE (0 to 6) — call it bare. Returns 0; 3 out of scope.
# shellcheck disable=SC2034  # setter-global
sow_baseline() {
  local project="$1" issue_id="$2" dir="$3" new="$4" scaffolded="${5:-}" old="" cl="$3/checklist.md" msg
  local root="${PLUGIN_ROOT:-$(cd "$_SOW_LIB_DIR/../.." && pwd)}"
  local n anchor glyph rule rc=0 cur pending prev k
  local -a upd=()
  SOW_RULE=""
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 3
  [[ "$new" =~ ^[0-9a-f]{64}$ ]] || die "sow_baseline: no statement-of-work hash for $issue_id"
  if [ "${SOW_READ:-}" != ok ]; then
    SOW_RULE=0
    if [ -f "$dir/sow_hash" ]; then
      msg="trust: sow_hash was not checked: the post-fetch read failed; the next pull with a working read checks it"
    elif [ "$scaffolded" = scaffolded ]; then
      # The first pull: the plan is built from the text promoted here, with no
      # trusted comment, so that text is the baseline. Without it the next
      # working pull would take rule 2 and record comments the plan never saw.
      _sow_hash_write "$dir" "$new" "$issue_id"
      msg="trust: the post-fetch read failed; sow_hash records the text this pull passed, with no trusted comment, as the plan baseline"
    else
      msg="trust: sow_hash was not written: the post-fetch read failed; the next pull with a working read writes it"
    fi
    log_append "$dir" pull "$msg"
    info "$msg"
    return 0
  fi
  sow_hash_check "$dir"
  if [ -f "$dir/sow_hash" ]; then IFS= read -r old < "$dir/sow_hash" || true; fi
  if [ "$(checklist_current_step "$cl")" = "done" ]; then
    SOW_RULE=1
    if [ "$old" != "$new" ]; then
      _sow_note "$dir" "statement of work changed after the work finished (sow_hash ${old:-none} -> $new); not reopened"
    fi
    return 0
  fi
  if [ -z "$old" ]; then SOW_RULE=2; _sow_hash_write "$dir" "$new" "$issue_id"; return 0; fi
  if [ "$old" = "$new" ]; then SOW_RULE=3; return 0; fi
  msg="statement of work changed since the plan (sow_hash $old -> $new)"
  n="$(checklist_revision_number "$cl")"
  if glyph="$(checklist_active_step_state_by_name "$cl" draft)"; then
    anchor=draft
  elif glyph="$(checklist_active_step_state_by_name "$cl" implement)"; then
    anchor=implement
  else
    anchor="" glyph=""
  fi
  case "$anchor:$glyph" in
    "draft: "|"draft:~"|"implement: ") rule=4 ;;
    "draft:x") rule=5 ;;
    *) rule=6 ;;
  esac
  if [ "$rule" != 4 ] && { [ -e "$dir/STUCK" ] || [ -L "$dir/STUCK" ]; }; then
    _sow_note "$dir" "$msg; not applied while the issue is STUCK: the first pull after /devagent:unstuck applies it"
    SOW_RULE=6
    return 0
  fi
  if [ "$rule" = 6 ]; then
    DEVAGENT_ACTIVE_ISSUE="$issue_id" "$root/scripts/stuck.sh" "$project" "$msg" >&2 || rc=$?
    [ "$rc" -eq 0 ] \
      || _sow_try_later "in-work release: stuck.sh failed (exit $rc) for $issue_id; sow_hash is unchanged and the next pull retries"
    SOW_RULE=6
    return 0
  fi
  # Rules 4 and 5 reconcile the state's revision to N first: an
  # operator-parked re-pull's promote reset it to 1, and revise.sh reads it.
  cur="$(state_issue_get "$project" "$issue_id" revision)" || cur=""
  [ "$cur" = "$n" ] || upd+=(int revision "$n")
  if [ "$rule" = 4 ] && [ "$n" -gt 1 ]; then
    prev="$dir/revisions/r$((n - 1))/comments.md"
    pending="$(state_issue_get "$project" "$issue_id" pending_comments_file)" || pending=""
    if [ -z "$pending" ] && [ -f "$prev" ] && grep -qxF -- "$msg" "$prev"; then
      # revise.sh's own state write, which was lost: the same keys (#414's
      # step pointer, #885's verified head and pin, #1125's verified_by, #1240's
      # preship record).
      upd+=(str pending_comments_file "$prev" int last_step 0 str last_step_name "" \
        str verified_head "" str preship_pin_head "" str verified_by "")
      for k in "${PRESHIP_RECORD_KEYS[@]}"; do upd+=(str "$k" ""); done
    fi
  fi
  # In a subshell: state.sh dies on a failed write, and this one must exit 10.
  [ "${#upd[@]}" -eq 0 ] || ( state_ctx_set_many "$project" "$issue_id" "${upd[@]}" ) \
    || _sow_try_later "in-work release: could not write the state of $issue_id; sow_hash is unchanged and the next pull retries"
  if [ "$rule" = 5 ]; then
    _sow_change_append "$dir/revisions/r$n/comments.md" "$msg" "$issue_id"
    "$root/scripts/revise.sh" "$project" "$issue_id" --no-chain >&2 || rc=$?
    [ "$rc" -eq 0 ] \
      || _sow_try_later "in-work release: revise.sh failed (exit $rc) for $issue_id; sow_hash is unchanged and the next pull retries"
  fi
  SOW_RULE="$rule"
  _sow_hash_write "$dir" "$new" "$issue_id"
}
