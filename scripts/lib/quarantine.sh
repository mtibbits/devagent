#!/usr/bin/env bash
# scripts/lib/quarantine.sh — quarantine (#714): a tracker-anchored hold on an
# issue, separate from STUCK and [!]. The tracker label is the authority; the
# issue dir's QUARANTINE file is a cache of it. Source-only.
#
# Load after paths.sh, io.sh and config.sh; it sources state.sh, active.sh
# (after state.sh, which it needs), trust.sh, refusals.sh and issue-events.sh
# when they are not loaded yet.
# None of these functions dies inside $(…): the setter-globals are called bare.
#
# shellcheck shell=bash

# #1199: no subshell when paths.sh is already sourced (devagent_dir_of)
if declare -F devagent_dir_of >/dev/null; then devagent_dir_of _QUARANTINE_LIB_DIR "${BASH_SOURCE[0]}"; else _QUARANTINE_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; fi
# shellcheck source=/dev/null
declare -F quarantine_message >/dev/null || source "$_QUARANTINE_LIB_DIR/refusals.sh"
# shellcheck source=/dev/null
declare -F bc_rec_parse >/dev/null || source "$_QUARANTINE_LIB_DIR/issue-events.sh"
# shellcheck source=/dev/null
declare -F state_get >/dev/null || source "$_QUARANTINE_LIB_DIR/state.sh"
# shellcheck source=/dev/null
declare -F active_resolve_issue_try >/dev/null || source "$_QUARANTINE_LIB_DIR/active.sh"
# shellcheck source=/dev/null
declare -F trust_key >/dev/null || source "$_QUARANTINE_LIB_DIR/trust.sh"

# The human PASS of this pull (#953, D19): 1 when a trusted approver's release
# holds over this pull's own post-fetch read and the statement of work is
# unchanged since; else 0. Only sow.sh's sow_human_pass sets it; the checks
# that consult the PASS only read it. Reset when this file is sourced, so an
# inherited value never waives a check.
# shellcheck disable=SC2034  # read by the checks that consult the human PASS
QUARANTINE_HUMAN_PASS=0

# The provenance decision of this pull (#716): QUARANTINE_PROVENANCE is `PASS`
# or `QUARANTINE` once provenance.sh's provenance_decide has decided, else
# empty; QUARANTINE_PROVENANCE_DETAIL is the detail of a QUARANTINE
# (refusals.sh's QUARANTINE_DETAIL_PROV_RE), else empty. Only provenance_decide
# sets them; _quarantine_src_provenance only reads them. Reset when this file
# is sourced, so an inherited value never passes a pull.
QUARANTINE_PROVENANCE=""
QUARANTINE_PROVENANCE_DETAIL=""

# Every script that calls a quarantine guard, by its path under scripts/
# minus .sh — the #714 census. tests/quarantine-entry.bats holds it equal to
# the scripts carrying a column-0 guard call, both directions. Step-boundary
# guards (tracker read in scope): pull and quarantine_guard callers; the rest
# are marker-only (#714 operator answer, round 2). A new guarded script is
# also classified in tests/quarantine-guard.bats's two #1047 censuses (the
# want/argv tables; the id-taking table and its _refusal) and in
# tests/quarantine-leftover.bats's #1277 census (WANT and ARGV).
# shellcheck disable=SC2034  # read by tests/quarantine-entry.bats
QUARANTINE_GUARD_POINTS=(
  pull next park resume switch stuck unstuck revise branch commit ship
  mergetoall mergemr comments cleanup spike sync transition-draft-start
  checklist-advance checklist-init checklist-log checklist-mark checklist-round
  checklist-stuck checklist-unstuck promote-potholes migrate-checklist-numbering depends step-model
  analyze analyze-static analyze-shellcheck analyze-sanitizers born-red
  oneshot-zerodiff preship-evidence preship-verified-head rebaseline rederive
  record-scope run-suite evidence-stamp quarantine-check claims-check preship-preflight
  preship-deferred hold wbs-estimate answer redraft review-wave post
  post-draft
)

# The scripts the census sweep reaches that act on no issue dir's work: they
# read and report (#904 gives them the reader message), touch no issue dir, or
# write to one only through a guarded script.
# shellcheck disable=SC2034  # read by tests/quarantine-entry.bats
declare -gA QUARANTINE_UNGUARDED=(
  [where]=reader [catchup]=reader [history]=reader [grep]=reader [status]=reader
  [statusreport]=reader [wbs-update]="reader; also reads the active issue's imPlan.md for the auto-add's estimate, never a quarantined one's (#754)" [doctor]=reader [wbs-init]=reader
  [milestones]=reader
  [size-bins]="reader; reads <devdoc>/size-bins.toml (#937)"
  [estimate-source]="reader; answers quarantined for a marked issue dir without reading it (#937)"
  [scope-rules]="reader; refuses a marked issue dir unread (#1318)"
  [questions]="reader; lists questions across projects and prints a quarantined issue's as skipped, without its text (#1334)"
  [answer-for-step]="reader; --acted writes one line to a capture record, and a capture is no issue dir (#965)"
  [suite-schedule]="reader; prints the effective suite_schedule (#1265)"
  [issue-context]="reader; prints the issue's tree, branch, baseline and pending comments path (#751)"
  [pothole-pages]="reader; reads issue.md and imPlan.md and writes only under <devagent home>/state or --dir (#1358)"
  [issue-resolve]="reader: prints the id a bare number names; the step that acts on it is guarded (#1098)"
  [capture/file]="captures, not issue dirs"
  [capture/crrf-run]="captures, not issue dirs"
  [efficiency]="writes only <devdoc>/EfficiencyReviews/ (--close commits one review there) and, with --due, the [efficiency_closed_here] table of the project's state file; no issue dir (#1168, #1169)"
  [curate-potholes]="writes only <devdoc>/PotholeCurations/ and the private pothole layer, never an issue dir (#1360)"
  [watchdog]="writes only through the guarded checklist-stuck and checklist-log; reads the rest (#972)"
  [devdoc-commit-target]="holds a marked issue folder and never commits it (#1388)"
  [launch-target]="reader; reads the checklist's cleanup row to pick the first command; the session it starts runs the guarded steps (#1154); --ask reads the state file and that row and writes nothing (#1155)"
)

# ---- the marker (the local cache) ------------------------------------------
#
# <issue_dir>/QUARANTINE, LF only, exactly:
#   devagent-quarantine 1
#   key <key>
#   reason <token>
#   event <time> <seq>          (the tracker record; `<time> ?`: a landed
#                               write not yet read back, at this machine's
#                               write time; `? ?`: no write is known to land
#                               and the read showed no outstanding quarantine)
#   [detail: <detail>]          (optional, in refusals.sh's
#                               QUARANTINE_DETAIL_RE grammar. #923: the first
#                               `chars` hit; #716: the first deciding rule of
#                               a provenance quarantine)
#   <blank>
#   <the five quarantine_message lines>
# Only lines 1-5 are ever read back, each field against its rule; the message
# lines are for a human who opens the file. Without a detail the file is
# #714's, byte for byte.

# QM_DETAIL is set by quarantine_marker_read only; a path that never reads the
# marker (a first sight) must still find it bound under `set -u`.
QM_DETAIL=""

# _quarantine_detail_ok <detail>: 0 iff <detail> matches QUARANTINE_DETAIL_RE,
# in the C locale. An unset or empty regex accepts nothing: an empty regex
# would match everything.
_quarantine_detail_ok() {
  local LC_ALL=C
  [ -n "${QUARANTINE_DETAIL_RE:-}" ] || return 1
  [[ "$1" =~ $QUARANTINE_DETAIL_RE ]]
}

# _quarantine_detail_line <line>: SETTER-GLOBAL QD — the detail of a
# `detail: <detail>` line. Returns 1 (QD empty) unless the prefix is there and
# the rest passes _quarantine_detail_ok. The one parser of every detail
# carrier: a source's second line, a verdict's, and marker line 5.
_quarantine_detail_line() {
  QD=""
  [ "$1" != "${1#detail: }" ] && _quarantine_detail_ok "${1#detail: }" || return 1
  QD="${1#detail: }"
}

# quarantine_marked <issue_dir>: 0 iff the marker exists, a dangling or
# unreadable one included. quarantined() in devdoc_commit.py is the same rule in
# Python: change them together.
quarantine_marked() {
  [ -e "$1/QUARANTINE" ] || [ -L "$1/QUARANTINE" ]
}

# quarantine_marker_write <issue_dir> <key> <token> <time> <seq> [<detail>]:
# write the marker atomically (temp file, then mv), creating the dir. Line 5,
# `detail: <detail>`, is written only when <detail> matches
# QUARANTINE_DETAIL_RE; otherwise the file is #714's, byte for byte.
# A QUARANTINE that is a directory would take the mv inside it (#1048). A link
# to one is replaced, its target untouched. A real one loses its temp files (an
# earlier call's; never a subdirectory) and is replaced when that empties it;
# one that holds anything else stays, no marker is written and a warning is
# queued. The dir counts as marked either way, and the caller still refuses.
quarantine_marker_write() {
  local dir="$1" key="$2" token="$3" time="$4" seq="$5" detail="${6:-}" tmp m="$1/QUARANTINE"
  mkdir -p "$dir"
  tmp="$(mktemp "$dir/.QUARANTINE.XXXXXX")"
  {
    printf 'devagent-quarantine 1\nkey %s\nreason %s\nevent %s %s\n' "$key" "$token" "$time" "$seq"
    if _quarantine_detail_ok "$detail"; then printf 'detail: %s\n' "$detail"; fi
    printf '\n'
    quarantine_message "$key"
  } > "$tmp"
  if [ -d "$m" ] && [ -L "$m" ]; then
    rm -f "$m" 2>/dev/null || true
  elif [ -d "$m" ]; then
    rm -f "$m"/.QUARANTINE.* 2>/dev/null || true
    # -d again: another guarded call may have replaced the directory.
    if ! rmdir "$m" 2>/dev/null && [ -d "$m" ]; then
      rm -f "$tmp" 2>/dev/null || true
      _quarantine_warn "quarantine: $m is a directory that holds something else, so no marker was written; the issue stays held, and an operator must look at it"
      return 0
    fi
  fi
  mv -f "$tmp" "$m"
}

# _quarantine_now: the UTC time, in the marker's form.
_quarantine_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# _quarantine_confirms <qtime>: 0 iff the tracker's latest quarantine at
# <qtime> is the one the marker (just read) records. A marker event with a seq
# is the tracker's own record: <qtime> must not be older. A seq of `?` with a
# time is this machine's write time from a landed write whose read-back
# missed: <qtime> may be up to 300 s older (clock skew). `? ?` never confirms.
_quarantine_confirms() {
  local floor="$QM_TIME"
  [ "$QM_TIME" != "?" ] && [ "$1" != "?" ] || return 1
  if [ "$QM_SEQ" = "?" ]; then
    floor="$(jq -rn --arg t "$QM_TIME" '$t | fromdateiso8601 - 300 | todateiso8601' 2>/dev/null | tr -d '\r')"
    [ -n "$floor" ] || return 1
  fi
  [[ ! "$1" < "$floor" ]]
}

# quarantine_marker_read <issue_dir>: SETTER-GLOBAL QM_KEY QM_REASON QM_TIME
# QM_SEQ QM_DETAIL. A field that fails its rule reads `?`; a bad header, a
# symlink or an unreadable file reads all four as `?` (and the dir still counts
# as marked). QM_DETAIL is empty unless line 5 is `detail: ` plus a match.
quarantine_marker_read() {
  local f="$1/QUARANTINE" l1="" l2="" l3="" l4="" l5="" v t s r
  QM_KEY="?" QM_REASON="?" QM_TIME="?" QM_SEQ="?" QM_DETAIL=""
  [ -f "$f" ] && [ ! -L "$f" ] && [ -r "$f" ] || return 0
  { IFS= read -r l1; IFS= read -r l2; IFS= read -r l3; IFS= read -r l4; IFS= read -r l5; } \
    < "$f" 2>/dev/null || true
  [ "$l1" = "devagent-quarantine 1" ] || return 0
  v="${l2#key }"
  [ "$l2" != "$v" ] && [[ "$v" =~ ^[A-Za-z0-9:._/#-]{1,200}$ ]] && QM_KEY="$v"
  v="${l3#reason }"
  if [ "$l3" != "$v" ]; then
    for r in "${QUARANTINE_REASONS[@]}"; do [ "$r" = "$v" ] && QM_REASON="$v"; done
  fi
  v="${l4#event }"
  if [ "$l4" != "$v" ] && [[ "$v" == *" "* ]]; then
    t="${v%% *}" s="${v#* }"
    [[ "$t" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z|\?)$ ]] && QM_TIME="$t"
    [[ "$s" =~ ^([0-9]{1,20}|\?)$ ]] && QM_SEQ="$s"
  fi
  if _quarantine_detail_line "$l5"; then QM_DETAIL="$QD"; fi
  return 0
}

# quarantine_print <issue_dir>: the message for the marker's key, then
# `Reason: <token>`, then `detail: <detail>` when the marker carries one, on
# stdout. No other marker byte is printed.
quarantine_print() {
  quarantine_marker_read "$1"
  quarantine_message "$QM_KEY"
  printf 'Reason: %s\n' "$QM_REASON"
  if [ -n "${QM_DETAIL:-}" ]; then printf 'detail: %s\n' "$QM_DETAIL"; fi
}

# ---- the tracker state (the authority) -------------------------------------

# The reader-side record rules of an issue's history, as jq definitions, for
# every fold over bc_rec lines (quarantine_state, claim.sh's claim_state):
# history errors unless a `created` record is there; tracker_order sorts by time,
# then by numeric seq, a seq that is no number first; token prints a field that
# matches <re>, else `?`; fold is the ASCII case fold that names compare under.
QUARANTINE_REC_JQ='
    def history: if any(.[]; .kind == "created") then . else error("no created record") end;
    def seqnum: if (.seq | test("^[0-9]+$")) then (.seq | tonumber) else -1 end;
    def tracker_order: sort_by([.time, seqnum]);
    def token(re): if test(re) then . else "?" end;
    def actor_token: .actor | token("^[A-Za-z0-9:._-]+$");
    def atype_token: .atype | token("^[a-z]+$");
    def fold: ascii_downcase;'

# quarantine_state <label> <set> <backend>: bc_rec lines (an `events` read
# from <backend>) on stdin →
# `<none|held|released> <label-present 0|1> <qtime> <qseq> <rtime> <ractor>`
# on stdout; <rtime> is the time of the earliest granted removal after Q and
# <ractor> that removal's actor id (#716: the releaser), each else `?`.
# Q is the latest `labeled` record for <label> (name matched
# case-insensitively). A removal counts only when it is strictly later than Q
# by time: a same-second removal is never after Q, whatever its seq (#714 U2,
# unmeasured: fail closed). Released iff trust_grants <set> accepts the actor of
# one removal after Q; there is no second predicate (D20). Needs a loaded
# policy (TRUST_ID/TRUST_VAL). Never dies. Returns 1, printing nothing on
# either stream, when a record does not parse or no record is a `created` one:
# every real history holds one, so its absence means the read failed (#1048;
# bc_rec_parse drops a malformed line, so an all-malformed read is empty here).
# The status does not depend on the caller's pipefail.
quarantine_state() {
  local label="$1" set="$2" backend="$3" recs line kind actor atype t qt="?" qs="?" present=0 state=none rt="?" ra="?"
  recs="$(set -o pipefail; { bc_rec_parse | jq -rs --arg l "$label" "$QUARANTINE_REC_JQ"'
    history
    | [ .[] | select((.kind == "labeled" or .kind == "unlabeled")
                   and ((.rest // "") | fold) == ($l | fold)) ] as $r
    | ([ $r[] | select(.kind == "labeled") ] | tracker_order | last) as $q
    | if $q == null then "none"
      else "Q \($q.time) \($q.seq)",
        ([ $r[] | select(.kind == "unlabeled" and .time > $q.time)
         | [.time, "U \(actor_token) \(atype_token) \(.time)"] ]
         | sort_by(.[0]) | .[][1])
      end' | tr -d '\r'; } 2>/dev/null)" || return 1
  while IFS= read -r line; do
    kind="${line%% *}"
    case "$kind" in
      Q) line="${line#Q }"; qt="${line%% *}" qs="${line#* }"; state=held present=1 ;;
      U) line="${line#U }"; actor="${line%% *}" line="${line#* }" atype="${line%% *}" t="${line#* }"
         present=0
         if trust_grants "$set" "$backend" "$actor" "$atype"; then
           state=released
           # The time and the actor are one removal's, set together.
           [ "$rt" != "?" ] || rt="$t" ra="$actor"
         fi ;;
    esac
  done <<<"$recs"
  printf '%s %s %s %s %s %s\n' "$state" "$present" "$qt" "$qs" "$rt" "$ra"
}

# _quarantine_state_fields <line>: the one parser of quarantine_state's output.
# SETTER-GLOBAL QF_STATE QF_PRESENT QF_TIME QF_SEQ QF_RTIME QF_RACTOR; call
# bare. A fifth field that is not a YYYY-MM-DDThh:mm:ssZ time reads `?`, and
# so does a sixth that is not an actor id (`^[A-Za-z0-9:._-]+$`): a five-field
# line reads QF_RACTOR `?`. A line of more than six fields reads `?` in both,
# so a field with a space in it never moves another word into the anchor.
_quarantine_state_fields() {
  local more=""
  QF_STATE="" QF_PRESENT="" QF_TIME="" QF_SEQ="" QF_RTIME="" QF_RACTOR=""
  read -r QF_STATE QF_PRESENT QF_TIME QF_SEQ QF_RTIME QF_RACTOR more <<<"$1"
  [ -z "$more" ] || QF_RTIME="?" QF_RACTOR="?"
  [[ "$QF_RTIME" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || QF_RTIME="?"
  [[ "$QF_RACTOR" =~ ^[A-Za-z0-9:._-]+$ ]] || QF_RACTOR="?"
}

# _quarantine_fold_eq <a> <b>: 0 when <a> and <b> are equal ignoring ASCII case.
# C locale: ${x,,} folds by locale, and tr_TR would not fold I to i. Runs no
# child process, so the local LC_ALL reaches none.
_quarantine_fold_eq() { local LC_ALL=C; [ "${1,,}" = "${2,,}" ]; }

# _quarantine_source <project> <issue_id>: SETTER-GLOBAL QK_SOURCE (origin|fork,
# empty when no source maps the id), QK_SECTION and QK_NUM — the source whose
# dir_prefix is the longest one that <issue_id> carries followed by digits.
# QK_FOLD_ID is the same match with the prefix compared case-insensitively,
# spelled with the configured prefix (issue-7 → Issue-7); empty when none.
_quarantine_source() {
  local which section prefix head rest best=-1 fold=-1
  QK_SOURCE="" QK_SECTION="" QK_NUM="" QK_FOLD_ID=""
  for which in origin fork; do
    section=issue_source
    [ "$which" = fork ] && section=issue_source_fork
    prefix="$(config_get_project_field "$1" "$section.dir_prefix" 2>/dev/null || true)"
    prefix="${prefix//$'\r'/}"
    [ -n "$prefix" ] || continue
    head="${2:0:${#prefix}}" rest="${2:${#prefix}}"
    [[ "$rest" =~ ^[0-9]+$ ]] || continue
    if _quarantine_fold_eq "$head" "$prefix" && [ "${#prefix}" -gt "$fold" ]; then
      fold="${#prefix}" QK_FOLD_ID="$prefix$rest"
    fi
    [ "$head" = "$prefix" ] || continue
    [ "${#prefix}" -gt "$best" ] || continue
    best="${#prefix}" QK_SOURCE="$which" QK_SECTION="$section" QK_NUM="$rest"
  done
}

# shellcheck disable=SC2034  # setter-globals, read by the callers
# quarantine_key <project> <issue_id>: SETTER-GLOBAL QK_BACKEND QK_REPO QK_NUM
# QK_SOURCE (origin|fork, empty when no source maps the id) and QK_KEY — the
# trust key of the issue, from the source whose dir_prefix is the longest one
# that <issue_id> carries followed by digits; `<project>/<issue_id>` when no
# source maps it or the key cannot be built. QK_CANON is 1 when QK_KEY is the
# canonical trust key, else 0 (the fallback).
quarantine_key() {
  local project="$1" id="$2" k
  QK_BACKEND="" QK_REPO="" QK_CANON=0
  _quarantine_source "$project" "$id"
  if [ -n "$QK_SOURCE" ]; then
    QK_BACKEND="$(config_get_project_field "$project" "$QK_SECTION.backend" 2>/dev/null || true)"
    QK_REPO="$(config_get_project_field "$project" "$QK_SECTION.repo" 2>/dev/null || true)"
    QK_BACKEND="${QK_BACKEND//$'\r'/}" QK_REPO="${QK_REPO//$'\r'/}"
    QK_BACKEND="${QK_BACKEND,,}"
  fi
  QK_KEY="$project/$id"
  if [ -n "$QK_SOURCE" ] && [ -n "$QK_BACKEND" ] && [ -n "$QK_REPO" ]; then
    declare -p TRUST_VAL >/dev/null 2>&1 || declare -gA TRUST_VAL=()
    if k="$(trust_key "$QK_BACKEND" "$QK_REPO" "$QK_NUM" 2>/dev/null)" && [ -n "$k" ]; then
      QK_KEY="${k//$'\r'/}" QK_CANON=1
    fi
  fi
  return 0
}

# ---- the refusing guard ------------------------------------------------------

# _quarantine_events <backend> <repo> <num>: one `events` read through the
# backend seam, memoised per process. SETTER-GLOBAL QE_RC QE_OUT QE_ERR (the
# first stderr line, reduced to a safe charset and 160 bytes: a failed read's
# diagnostic, since a 404 and an outage share the backend's exit 1); call
# bare. A transition write clears the memo (quarantine_events_forget), so a
# read-back is fresh.
QE_FOR=""
_quarantine_events() {
  local want="$1 $2 $3" err
  [ "$QE_FOR" != "$want" ] || return 0
  QE_RC=0
  err="$(mktemp)"
  QE_OUT="$("$(transition_backend_sh "$1")" events "$2" "$3" 2>"$err")" || QE_RC=$?
  QE_ERR="$(_quarantine_errline "$err")"
  QE_FOR="$want"
}

# quarantine_events_forget: drop _quarantine_events' per-process memo, so the next
# guard reads the tracker afresh (#1228: next.sh's dispatch re-guard).
# SETTER-GLOBAL QE_FOR; call bare.
quarantine_events_forget() { QE_FOR=""; }

# _quarantine_errline <file>: the file's first line in a safe charset, at most
# 160 bytes, on stdout; removes the file. A backend's stderr is shown only so.
_quarantine_errline() {
  head -n 1 "$1" | LC_ALL=C tr -cd 'A-Za-z0-9 .:,()#/_-' | cut -c1-160
  rm -f "$1"
}

# QW_LINES: the warnings of a refusal, printed after its message, so that the
# five message lines come first at every entry point (#1048). Reset when this
# file is sourced: an inherited value is never printed.
QW_LINES=""

# _quarantine_warn <line>: queue one warning line for _quarantine_refuse.
# SETTER-GLOBAL QW_LINES; call bare or in a condition, never in $(…).
_quarantine_warn() { QW_LINES+="$1"$'\n'; }

# _quarantine_refuse <code> <key>: the message on stderr, then the queued
# warnings, then exit <code>.
_quarantine_refuse() {
  quarantine_message "$2" >&2
  printf '%s' "$QW_LINES" >&2
  exit "$1"
}

# _quarantine_clear_slot <project> <issue> <dir>: when <dir> holds a
# checklist and <issue> is the shared active_issue, empty the slot as park.sh
# does (context saved). Never the parked list, never a glyph.
_quarantine_clear_slot() {
  local active
  [ -f "$3/checklist.md" ] || return 0
  active="$(state_get "$1" active_issue 2>/dev/null || true)"
  [ "$active" = "$2" ] || return 0
  state_context_save "$1" "$2"
  state_unset "$1" active_issue
  state_unset "$1" issue_dir
  state_context_clear "$1"
}

# _quarantine_read_state <label>: quarantine_state over the memoised events.
# SETTER-GLOBAL QS_STATE QS_PRESENT QS_TIME QS_SEQ QS_RTIME QS_RACTOR; returns
# 1, silently, when the records do not parse or hold no `created` record.
_quarantine_read_state() {
  local out
  out="$(printf '%s\n' "$QE_OUT" | quarantine_state "$1" trusted_approvers "$QK_BACKEND")" || return 1
  _quarantine_state_fields "$out"
  # shellcheck disable=SC2034  # setter-global, read by the callers
  QS_STATE="$QF_STATE" QS_PRESENT="$QF_PRESENT" QS_TIME="$QF_TIME" QS_SEQ="$QF_SEQ" QS_RTIME="$QF_RTIME" QS_RACTOR="$QF_RACTOR"
}

# _quarantine_stage_write <project> <quarantine|claim>: write that reserved
# stage's label on the QK_* issue and drop the events memo. Returns the verb's
# exit; SETTER-GLOBAL QW_DIAG, its stderr line. Call bare or in a condition.
_quarantine_stage_write() {
  local rc=0 err
  err="$(mktemp)"
  "$(transition_backend_sh "$QK_BACKEND")" transition "$QK_REPO" "$QK_NUM" "$2" --project "$1" >/dev/null 2>"$err" || rc=$?
  QW_DIAG="$(_quarantine_errline "$err")"
  quarantine_events_forget
  return "$rc"
}

# _quarantine_events_unavailable: refuse for now (10) on a history that could
# not be read: the read's own exit, or `parse` when it ran and said nothing usable.
_quarantine_events_unavailable() {
  [ "$QE_RC" != 0 ] || try_later events-unavailable "$QK_REPO#$QK_NUM" parse
  try_later events-unavailable "$QK_REPO#$QK_NUM" "$QE_RC${QE_ERR:+; $QE_ERR}"
}

# _quarantine_label_check <label> <missing id>: the policy label must exist on
# the QK_* repo. A missing one refuses 9 with <missing id>; so does a backend
# that cannot look (2, 78), since a renamed label would go unseen; any other
# failure asks for a retry, naming state-exists (#1048).
_quarantine_label_check() {
  local rc=0
  "$(transition_backend_sh "$QK_BACKEND")" state-exists "$QK_REPO" "$1" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) ;;
    4) refuse "$2" "$1" "$QK_REPO" ;;
    2|78) refuse state-exists-unsupported "$QK_BACKEND" "$rc" ;;
    *) try_later state-exists-unavailable "$1" "$QK_REPO" "$rc" ;;
  esac
}

# _quarantine_apply <project> <label> <verb>: one quarantine label write on
# the QK_* issue, then a fresh read-back into QS_* (QS_STATE `?` when there is
# none). SETTER-GLOBAL QA_TIME, the write time; call bare or in a condition.
# A failed write queues a warning (`could not be <verb>`), which the caller's
# _quarantine_refuse prints, and returns its exit.
_quarantine_apply() {
  local rc=0
  QA_TIME="$(_quarantine_now)"
  _quarantine_stage_write "$1" quarantine || rc=$?
  QS_STATE="?" QS_PRESENT=0
  if [ "$rc" -ne 0 ]; then
    _quarantine_warn "quarantine: the quarantine label could not be $3 on $QK_REPO#$QK_NUM (exit $rc${QW_DIAG:+; $QW_DIAG}); the next guarded call retries"
    return "$rc"
  fi
  _quarantine_events "$QK_BACKEND" "$QK_REPO" "$QK_NUM"
  if [ "$QE_RC" = 0 ] && [ -n "$2" ]; then _quarantine_read_state "$2" || QS_STATE="?"; fi
  return 0
}

# _quarantine_decide <dir> <project> <id> <step|pull>: refuse (exit 11 in step
# mode, 7 in pull mode) when <dir>'s issue is quarantined; return otherwise.
# Out of trust scope only the marker counts, with no network. In scope the
# tracker decides:
#   - no quarantine label in the policy refuses (9, quarantine-unmapped);
#   - events unsupported (2|78) refuses (9); any other failure refuses with the
#     mode's code when a marker exists, else asks for a retry (10);
#   - held refuses; so does a marker, unless the mode is pull and the tracker
#     released the very quarantine the marker read back. Before refusing it
#     re-applies an absent label (held, none with a marker, or a marker whose
#     quarantine the tracker does not show released) — never over a release of
#     the marker's own quarantine — writes or refreshes the marker, and clears
#     the shared slot;
#   - pull mode, released, marker confirmed: returns with
#     QUARANTINE_RELEASED=prework|inwork (the caller removes the marker).
QUARANTINE_RELEASED=""
# shellcheck disable=SC2034  # QUARANTINE_RELEASED is read by pull.sh
_quarantine_decide() {
  local dir="$1" project="$2" id="$3" mode="$4" code=11 marked=0 label
  local reason tt="?" ts="?" apply=0 confirmed=0 detail=""
  [ "$mode" = pull ] && code=7
  QUARANTINE_RELEASED=""
  quarantine_marked "$dir" && marked=1
  if [ "${TRUST_IN_SCOPE:-0}" != 1 ]; then
    [ "$marked" = 1 ] || return 0
    quarantine_key "$project" "$id"
    _quarantine_refuse "$code" "$QK_KEY"
  fi
  label="$(trust_quarantine_label)"
  [ -n "$label" ] || refuse quarantine-unmapped
  quarantine_key "$project" "$id"
  if [ -z "$QK_SOURCE" ] && _quarantine_case_alias "$project" "$dir"; then
    id="$QCA_ID" dir="$QCA_DIR"
    quarantine_key "$project" "$id"
  fi
  if [ -z "$QK_SOURCE" ] || [ -z "$QK_REPO" ]; then
    [ "$marked" = 1 ] || return 0
    _quarantine_refuse "$code" "$QK_KEY"
  fi
  _quarantine_events "$QK_BACKEND" "$QK_REPO" "$QK_NUM"
  case "$QE_RC" in
    0) ;;
    2|78) refuse events-unsupported "$QK_BACKEND" "$QE_RC" ;;
    *) [ "$marked" = 1 ] && _quarantine_refuse "$code" "$QK_KEY"
       _quarantine_events_unavailable ;;
  esac
  if ! _quarantine_read_state "$label"; then
    [ "$marked" = 1 ] && _quarantine_refuse "$code" "$QK_KEY"
    _quarantine_events_unavailable
  fi
  if [ "$marked" = 1 ]; then
    quarantine_marker_read "$dir"
    if _quarantine_confirms "$QS_TIME"; then confirmed=1; fi
  fi
  case "$QS_STATE" in
    # The quarantine this read shows outstanding is what a failed re-apply
    # records (#1048): only a later removal by a trusted approver confirms it.
    # In the other two arms the marker must stay non-confirming (`? ?`): the
    # tracker shows no quarantine there, or a release this call refuses.
    held) [ "$QS_PRESENT" = 1 ] || apply=1 tt="$QS_TIME" ts="$QS_SEQ" ;;
    none) [ "$marked" = 1 ] || return 0
          apply=1 ;;
    released)
      [ "$marked" = 1 ] || return 0
      if [ "$confirmed" = 1 ]; then
        if [ "$mode" = pull ]; then
          QUARANTINE_RELEASED=prework
          [ ! -f "$dir/checklist.md" ] || QUARANTINE_RELEASED=inwork
          return 0
        fi
      else
        apply=1
      fi ;;
  esac
  # the write landed but the read-back may lag: keep the write time
  if [ "$apply" = 1 ] && _quarantine_apply "$project" "$label" re-applied; then tt="$QA_TIME" ts="?"; fi
  if [ "$QS_STATE" = held ] && [ "$QS_PRESENT" = 1 ]; then tt="$QS_TIME" ts="$QS_SEQ"; fi
  reason=tracker
  if [ "$marked" = 1 ]; then
    [ "$QM_REASON" = "?" ] || reason="$QM_REASON"
    # a marker left alone keeps its event when the tracker shows no fresher one
    if [ "$apply" = 0 ] && [ "$tt" = "?" ]; then tt="$QM_TIME" ts="$QM_SEQ"; fi
  fi
  # #923: a rewrite that keeps the marker's reason keeps its detail.
  if [ "$marked" = 1 ] && [ "$QM_REASON" = "$reason" ]; then detail="${QM_DETAIL:-}"; fi
  if [ "$marked" = 0 ] || [ "$QM_KEY" != "$QK_KEY" ] || [ "$QM_REASON" != "$reason" ] \
     || [ "$QM_TIME" != "$tt" ] || [ "$QM_SEQ" != "$ts" ]; then
    quarantine_marker_write "$dir" "$QK_KEY" "$reason" "$tt" "$ts" "$detail"
  fi
  _quarantine_clear_slot "$project" "$id" "$dir"
  _quarantine_refuse "$code" "$QK_KEY"
}

# _quarantine_case_alias <project> <dir>: SETTER-GLOBAL QCA_ID QCA_DIR.
# On a case-insensitive filesystem (Git Bash, macOS) an unmapped id that differs
# from a mapped one only in case (issue-7) names the mapped issue's directory.
# Call right after quarantine_key on the unmapped id: returns 0 with the mapped
# id (its QK_FOLD_ID) and that issue's dir when <dir> is the same directory
# (-ef); 1 otherwise (a directory of its own, on a case-sensitive filesystem,
# is not an alias). Called only on the unmapped path (#1047 final review).
_quarantine_case_alias() {
  local cdir
  QCA_ID="" QCA_DIR=""
  [ -n "$QK_FOLD_ID" ] && [ -e "$2" ] || return 1
  cdir="$(issue_dir_for "$1" "$QK_FOLD_ID" 2>/dev/null)" || return 1
  [ "$2" -ef "$cdir" ] || return 1
  QCA_ID="$QK_FOLD_ID" QCA_DIR="$cdir"
}

# _quarantine_leftover <project>: SETTER-GLOBAL QG_DIR QG_FROM — the directory
# a bare script acts on when no arg, pin or slot names an issue: the state's
# issue_dir, which cleanup leaves behind (issue_context_dir, #240). Taken as it
# stands, never rebuilt from an id. QG_ISSUE stays empty: revise acts on it,
# and an unmarked run must stay as it was (#1277). 1 when there is none.
_quarantine_leftover() {
  local dir
  dir="$(issue_context_dir "$1" 2>/dev/null || true)"
  [ -n "$dir" ] || return 1
  QG_DIR="${dir%/}" QG_FROM=issue_dir
}

# _quarantine_resolve <project> [<issue-arg>] [scan|slot]: SETTER-GLOBAL QG_ISSUE
# QG_DIR QG_FROM — the issue a caller's resolver will act on, found without
# dying: the shared walk (active_resolve_issue_try, #1047) over <issue-arg>, a
# DEVAGENT_ACTIVE_ISSUE pin and the state's active_issue; the devdoc scan only
# when the third argument is the word `scan` (the caller acts on a scan pick).
# QG_FROM is the tier that resolved (arg|env|state|scan|issue_dir). An unmapped id is
# the issue checked like a mapped one; whether it is mapped decides only
# whether the tracker is read (_quarantine_decide). When every tier is empty (a
# scan that picked nothing included) the leftover issue_dir is what a bare
# script acts on, so it is taken instead (_quarantine_leftover, #1277), unless
# the third argument is the word `slot`. Returns 1, silently, when nothing
# resolves or the arg or pin is not a valid id (the caller's own error path
# then runs). The resolver's own globals stay local to this function.
_quarantine_resolve() {
  local project="${1:-}" walk=noscan
  local ACTIVE_RESOLVED_ISSUE ACTIVE_ISSUE_RESOLVED_FROM ACTIVE_ISSUE_RESOLVE_ERR
  QG_ISSUE="" QG_DIR="" QG_FROM=""
  [ -n "$project" ] || return 1
  if [ "${3:-}" = scan ]; then walk=""; fi
  if ! active_resolve_issue_try "$project" "${2:-}" "$walk"; then
    # ERR set: an invalid arg or pin, not an empty walk
    if [ -n "$ACTIVE_ISSUE_RESOLVE_ERR" ] || [ "${3:-}" = slot ]; then return 1; fi
    _quarantine_leftover "$project"
    return
  fi
  QG_DIR="$(issue_dir_for "$project" "$ACTIVE_RESOLVED_ISSUE" 2>/dev/null)" || { QG_DIR=""; return 1; }
  QG_ISSUE="$ACTIVE_RESOLVED_ISSUE" QG_FROM="$ACTIVE_ISSUE_RESOLVED_FROM"
}

# _quarantine_marker_refuse <dir> <project> [<id>]: the marker-only check —
# exit 11 when <dir> is marked, with no network whatever the trust scope.
# The key is the issue's (as every guard prints it), or the marker's own when
# no project is known. An absent or empty <id> is <dir>'s own name (#1277).
_quarantine_marker_refuse() {
  quarantine_marked "$1" || return 0
  if [ -n "$2" ]; then
    quarantine_key "$2" "${3:-$(basename -- "$1")}"
  else
    quarantine_marker_read "$1"
    QK_KEY="$QM_KEY"
  fi
  _quarantine_refuse 11 "$QK_KEY"
}

# quarantine_guard <caller> <project> [<issue-arg>] [scan|slot]: the step-boundary
# guard (#714 operator answer, round 2): call BARE on the line after
# trust_entry_check. In scope it reads the tracker (_quarantine_decide); out of
# scope only the marker counts. Exits 11 on a quarantined issue.
# The fourth argument, the literal word `scan`, declares that the caller acts
# on the resolver's devdoc-scan pick (revise); pass an empty <issue-arg> as ""
# so it stays fourth. Undeclared, a scan pick is nothing to check. A declared
# scan pick is checked marker-only, with no network (#1047, keeping #240: a
# scan-guessed issue is never acted on for a tracker read or mutation).
# The word `slot` declares that the call asks only about the issue the caller
# would displace (pull, resume, switch): with an empty slot there is none.
# Every other bare call that resolves nothing checks the leftover issue_dir,
# marker-only like a scan pick (#1277). Any other fourth word is ignored.
# On return QG_ISSUE names the issue it checked (empty when none resolved, and
# for the leftover issue_dir).
quarantine_guard() {
  _quarantine_resolve "$2" "${3:-}" "${4:-}" || return 0
  if [ "$QG_FROM" = scan ] || [ "$QG_FROM" = issue_dir ]; then
    _quarantine_marker_refuse "$QG_DIR" "$2" "$QG_ISSUE"
    return 0
  fi
  _quarantine_decide "$QG_DIR" "$2" "$QG_ISSUE" step
}

# quarantine_guard_marker <caller> <project> [<issue-arg>]: quarantine_guard's
# resolution, marker only — for helpers that run inside a step (analyzers,
# evidence, scope, depends): the step boundary already read the tracker. It
# takes no fourth word: a scan pick is nothing to check here, and the leftover
# issue_dir always is (#1277).
quarantine_guard_marker() {
  _quarantine_resolve "$2" "${3:-}" || return 0
  _quarantine_marker_refuse "$QG_DIR" "$2" "$QG_ISSUE"
}

# quarantine_guard_dir <caller> <issue_dir>: the marker-only check for an entry
# point handed an issue dir (the checklist-* family, promote-potholes,
# migrate-checklist-numbering). The project is the trust check's in scope,
# else the one config project owning the dir's parent — looked up only when
# the dir is marked, so an unmarked run stays [ -e ] / [ -L ].
quarantine_guard_dir() {
  local dir="${2%/}" project
  [ -n "$dir" ] || return 0
  quarantine_marked "$dir" || return 0
  project="${TRUST_PROJECT:-}"
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || project="$(trust_project_for_devdoc "$(dirname -- "$dir")")"
  _quarantine_marker_refuse "$dir" "$project"
}

# ---- pull --------------------------------------------------------------------

# quarantine_pull_guard <project> <issue_id> <issue_dir>: pull's pre-fetch
# guard, called bare after trust_entry_check, before the issue dir
# is created. In scope the policy's label must exist on the repo: a deleted or
# renamed label stops the queue. Then the decision in pull mode:
# exit 7 while quarantined. On a release by a trusted approver it leaves
# QUARANTINE_RELEASED=prework|inwork for the promotion block and the parked row's
# flip, and removes the marker. Pull can still refuse after this (#719), so an
# in-work release is kept in the state file until quarantine_release_done: a
# later pull finds it there, with no marker left to stop the other commands.
quarantine_pull_guard() {
  local project="$1" id="$2" dir="$3" label
  if [ "${TRUST_IN_SCOPE:-0}" = 1 ]; then
    label="$(trust_quarantine_label)"
    [ -n "$label" ] || refuse quarantine-unmapped
    quarantine_key "$project" "$id"
    [ -z "$QK_REPO" ] || _quarantine_label_check "$label" quarantine-label-missing
  fi
  _quarantine_decide "$dir" "$project" "$id" pull
  if [ -n "$QUARANTINE_RELEASED" ]; then
    [ "$QUARANTINE_RELEASED" != inwork ] || state_add_released "$project" "$id"
    rm -f "$dir/QUARANTINE"
  elif [ "${TRUST_IN_SCOPE:-0}" = 1 ] && state_is_released "$project" "$id"; then
    QUARANTINE_RELEASED=inwork
  fi
}

# quarantine_release_done <project> <issue_id>: this pull can no longer refuse,
# so it finishes the in-work release itself.
quarantine_release_done() {
  [ "$QUARANTINE_RELEASED" != inwork ] || state_remove_released "$1" "$2"
}

# quarantine_verdict <project> <issue_dir> [<candidate>]: `PASS` or
# `QUARANTINE <token>` on stdout; never dies. It walks QUARANTINE_SOURCES in
# order, each called as `<source> <project> <issue_dir> [<candidate>]`.
#
# THE SOURCE CONTRACT (for #717's screen and every later decider): a source
# prints one QUARANTINE_REASONS token, or nothing, and returns non-zero when it
# could not run. A token may be followed by one second line,
# `detail: <detail>` matching QUARANTINE_DETAIL_RE (#923), which the verdict
# repeats after `QUARANTINE <token>`; any other second line, or a third, is no
# verdict. The first token ends the walk, so a later source is never
# called after a quarantine (the floor quarantines with zero screener calls);
# PASS is printed only after every source printed nothing, so no source can
# turn another's QUARANTINE into PASS. A source that could not run, or prints
# anything but one listed token (`PASS` included), is no verdict: nothing on
# stdout, and quarantine_verdict returns 3 (callers treat anything but the
# exact word PASS as no verdict). Out of scope a source prints nothing and
# returns 0: pull's no-policy path calls quarantine_verdict without capturing
# its status, under `set -e`. Append a source; never reorder the floor.
# The provenance source (#716) reads a decision pull made before the verdict
# (provenance.sh's provenance_decide, in _pull_staged): an in-scope caller
# that has not decided gets no verdict, never a PASS.
QUARANTINE_SOURCES=(_quarantine_src_floor _quarantine_src_provenance _quarantine_src_seam _quarantine_src_screen)

quarantine_verdict() {
  local src out r tok detail
  for src in "${QUARANTINE_SOURCES[@]}"; do
    out="$("$src" "$@")" || return 3
    [ -n "$out" ] || continue
    tok="$out" detail=""
    if [[ "$out" == *$'\n'* ]]; then
      tok="${out%%$'\n'*}" detail="${out#*$'\n'}"
      [[ "$detail" != *$'\n'* ]] && _quarantine_detail_line "$detail" || return 3
      detail="$QD"
    fi
    for r in "${QUARANTINE_REASONS[@]}"; do
      if [ "$r" = "$tok" ]; then
        echo "QUARANTINE $tok"
        if [ -n "$detail" ]; then echo "detail: $detail"; fi
        return 0
      fi
    done
    return 3
  done
  echo PASS
}

# quarantine_verdict_split <verdict>: SETTER-GLOBAL QV_TOKEN QV_DETAIL — the
# token and the detail (empty when none) of a `QUARANTINE <token>` verdict, as
# quarantine_verdict prints it; call bare. The one parser both pull call sites
# use. A detail that does not match QUARANTINE_DETAIL_RE reads empty.
# shellcheck disable=SC2034  # setter-globals, read by pull.sh
quarantine_verdict_split() {
  local v="${1#QUARANTINE }"
  QV_TOKEN="${v%%$'\n'*}" QV_DETAIL=""
  if [[ "$v" == *$'\n'* ]] && _quarantine_detail_line "${v#*$'\n'}"; then QV_DETAIL="$QD"; fi
  return 0
}

# _quarantine_src_floor <project> <issue_dir> [<candidate>]: #715's
# deterministic floor (scripts/lib/floor.sh) on the candidate issue.md, in
# scope only. In scope the candidate is required: a missing or unreadable one
# could not be checked, so it is no verdict (never a silent PASS). floor.sh is
# sourced here on first use, never at this file's load, so the guard points
# that source quarantine.sh load nothing new. Pull's staged candidate
# ($STAGE_MD, staging.sh) is scanned by its render's spans sidecar
# ("$3.spans.json", #953), which is then required: a staged candidate without
# it is no verdict, so production never falls back to the layout parse. Any
# other candidate (a hand-written one) is scanned by its layout.
_quarantine_src_floor() {
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 0
  [ -n "${3:-}" ] && [ -f "$3" ] && [ -r "$3" ] || return 3
  # shellcheck source=/dev/null
  declare -F floor_run >/dev/null || source "$_QUARANTINE_LIB_DIR/floor.sh"
  if [ "$3" = "${STAGE_MD:-}" ]; then
    [ -f "$3.spans.json" ] && [ -r "$3.spans.json" ] || return 3
    floor_run "$3" "$3.spans.json"
  else
    floor_run "$3"
  fi
}

# _quarantine_src_provenance: #716's provenance decision, as provenance.sh's
# provenance_decide left it in QUARANTINE_PROVENANCE; in scope only. `PASS`
# prints nothing. `QUARANTINE` prints `provenance` and, when the whole of
# QUARANTINE_PROVENANCE_DETAIL matches QUARANTINE_DETAIL_PROV_RE (in the C
# locale; an unset or empty regex accepts nothing), the line
# `detail: <detail>`. Any other detail is left out and the token stands alone,
# so what this prints is fixed words whatever the two globals hold. Anything
# but those two words is undecided (empty, unset or another word) and is no
# verdict (3), never a silent PASS. It never reads QUARANTINE_HUMAN_PASS: a
# release waives no provenance rule (the fold has already weighed it, as a
# candidate approval). In a source list its place is directly after the
# floor: the seam and every appended source come after it.
_quarantine_src_provenance() {
  local LC_ALL=C re="^${QUARANTINE_DETAIL_PROV_RE:-}\$"
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 0
  case "${QUARANTINE_PROVENANCE:-}" in
    PASS) return 0 ;;
    QUARANTINE) ;;
    *) return 3 ;;
  esac
  echo provenance
  if [ -n "${QUARANTINE_DETAIL_PROV_RE:-}" ] && [[ "${QUARANTINE_PROVENANCE_DETAIL:-}" =~ $re ]]; then
    printf 'detail: %s\n' "$QUARANTINE_PROVENANCE_DETAIL"
  fi
}

# _quarantine_src_seam: #714's policy-gated test seam. DEVAGENT_TEST_QUARANTINE
# =<token> is honoured only in scope, with test_seams = true, and a token in
# QUARANTINE_REASONS; anything else prints nothing. Under the human PASS
# (#953: QUARANTINE_HUMAN_PASS exactly 1) the token `screen` prints nothing,
# as #717's screen does: a release by a trusted approver approves the text it
# screened. Every other token (operator, provenance…) is unchanged.
_quarantine_src_seam() {
  local t="${DEVAGENT_TEST_QUARANTINE:-}" r
  [ "$t" != screen ] || [ "${QUARANTINE_HUMAN_PASS:-0}" != 1 ] || return 0
  if [ -n "$t" ] && [ "${TRUST_IN_SCOPE:-0}" = 1 ] && [ "${TRUST_VAL[test_seams]:-false}" = true ]; then
    for r in "${QUARANTINE_REASONS[@]}"; do
      if [ "$r" = "$t" ]; then echo "$t"; return 0; fi
    done
  fi
  return 0
}

# _quarantine_src_screen <project> <issue_dir> [<candidate>]: #717's screen,
# one isolated, tool-less model call on pull's staged candidate, in scope
# only; last in QUARANTINE_SOURCES, so the floor, the provenance decision and
# the seam have all printed nothing before it runs (a floor quarantine means
# zero screener calls). Out of scope it returns 0 before it sources or spawns
# anything. In scope it sources screen.sh on first use (never at this file's
# load) and runs screen_decide: nothing (PASS, a skip, or `off`), `screen` or
# `screen-failed` with a `detail:` line, or 3 (no verdict). It runs inside
# quarantine_verdict's command substitution, so its record goes to the
# sidecar <candidate>.screen, which pull reads (screen_record_take).
_quarantine_src_screen() {
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] || return 0
  # shellcheck source=/dev/null
  declare -F screen_decide >/dev/null || source "$_QUARANTINE_LIB_DIR/screen.sh"
  screen_decide "$2" "${3:-}"
}

# quarantine_pull_quarantine <project> <issue_id> <issue_dir> <token> [<detail>]:
# pull's quarantine of the ticket it just fetched; exits 6. <detail> (#923)
# goes to the marker's line 5. Pre-work (no checklist)
# the fetched issue.md is removed (under trust nothing was promoted, so this
# can only remove an earlier pull's file); in-work the files stay and the
# shared slot is cleared. One label write, one fresh read-back; the marker carries the
# quarantine's time and seq when the read-back shows it, else `? ?` (the next
# guarded call re-applies). No state change and no log line pre-work.
quarantine_pull_quarantine() {
  local project="$1" id="$2" dir="$3" token="$4" detail="${5:-}" tt="?" ts="?"
  quarantine_key "$project" "$id"
  if [ -f "$dir/checklist.md" ]; then
    _quarantine_clear_slot "$project" "$id" "$dir"
  else
    rm -f "$dir/issue.md"
  fi
  if _quarantine_apply "$project" "$(trust_quarantine_label)" applied; then
    tt="$QA_TIME"
    if [ "$QS_STATE" = held ] && [ "$QS_PRESENT" = 1 ]; then tt="$QS_TIME" ts="$QS_SEQ"; fi
  fi
  quarantine_marker_write "$dir" "$QK_KEY" "$token" "$tt" "$ts" "$detail"
  _quarantine_refuse 6 "$QK_KEY"
}
