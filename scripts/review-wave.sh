#!/usr/bin/env bash
# scripts/review-wave.sh — #669: one review wave per issue (spec §5.2, "Wave
# entries"). Review (step 15) and redmr (step 16) read one head before either
# report is triaged, and one joint fix pass fixes both. #930's rounds run for
# each report; this script only says how the two steps enter and share them.
#
#   usage: review-wave.sh <project> <Issue-N> <verb> [--skip]
#
#   review-wave.sh <project> <Issue-N> range           read-only: the diff range step 15's full run reviews
#   review-wave.sh <project> <Issue-N> mode            read-only: step 15's wave mode
#   review-wave.sh <project> <Issue-N> next            read-only: step 16's next move in the wave
#   review-wave.sh <project> <Issue-N> wait            log that review's run waits for redmr
#   review-wave.sh <project> <Issue-N> pass [--skip]   log the joint fix pass
#   review-wave.sh <project> <Issue-N> reopen [--skip] mark review pending and log why
#
# range prints one line:
#   range: <reviewed>..<head> (since implement review)
#   range: <baseline>..<head> (whole branch: <reason>)
# <reviewed> is the head implement's saved whole-branch review read: line 3 of
# the newest analysis/<YYYY-MM-DD>-implement-review.md, `range: <baseline>..
# <reviewed> (whole branch)` (commands/implement.md). <head> is HEAD of the
# issue's tree (active_tree_resolve: worktree_path, else source_dir) and
# <baseline> its baseline_sha. Any defect of that review answers the whole
# branch, never less review; the reasons, checked in this order:
#   no implement review                                no file by the canonical name
#   implement review was inline                        line 1 is `context: inline`
#   implement review rejected by dispatch-lint         --class review --kind full exits 1
#   implement review has no range line                 line 3 is not the range form
#   implement review does not start at baseline_sha    its left side is another commit
#   reviewed head is not an ancestor of HEAD           a reset or rebase dropped it
# A head is 40 or 64 hex digits (ROUND_HEAD_RE's alternation).
#
# The wave lines are Log lines under the reserved step name `wave`; this
# script is their only writer (log_append) and reader. Only the lines after
# the last reset marker (ROUND_RESET_RE: `revise:` or `redraft:`) count:
#   wave: review run <r> waits for redmr
#   wave: pass over review run <r|none>, redmr run <m|none>; fixes <a>..<b>|none
#   wave: review re-opened: <reason>
# Any other `wave:` line there is damaged: exit 1, refusal damaged-wave-line.
# Round data (runs, outcomes, heads, line numbers) comes only from round_scan.
#
# mode prints `mode: alone` when the active block has no redmr row or it is
# [x] or [-]; `mode: wave, run <r> waits` when review's last run was recorded
# after the last reset, no pass line names it and HEAD is its head; else
# `mode: wave`. next prints `next: <answer>`, with S the first wait line, by
# the first rule that applies:
#   (a) no wait line: alone;
#   (b) a redmr round line after S and after the newest pass:
#       triage review run <r|none>, redmr run <m>;
#   (c) a wait line after the newest pass names review's last run (a run
#       overridden at its cap never waited): when redmr owes a run, reopen
#       review (HEAD moved after review run <r>) if HEAD is not review's head,
#       else that run; when redmr owes nothing, triage review run <r>, redmr
#       run none, whatever HEAD is (a commit after it is the pass in progress);
#   (d) else: reopen review (review run <r> tripped) when review's last run
#       tripped and the newest pass names it; else what redmr owes; else done.
# redmr owes `dispatch full` with no run after S; `dispatch recheck <its head>`
# when its last run tripped, or when the newest pass committed (fixes not
# none) and no redmr round line follows it (the forced re-check, operator
# 2026-12-17), or when a checker read code redmr never read: under (c)
# review's waiting run's head, under (d) HEAD, is not redmr's last head (R9's
# commit at review's hold); a forced re-check while the committed passes since
# the last reset number at least `checklist-round.sh status`'s allowance is
# `hold cap`.
# In a triage answer review is named when a wait line for its last run follows
# the newest pass.
# wait needs mode `wave, run <r> waits` and is idempotent (`already`). pass
# needs next `triage`: its base is the newest run head of the runs it covers,
# its tip HEAD, `fixes none` when they are equal. pass --skip (a confirmed
# skip of redmr) covers the waiting review run alone, `redmr run none`, while
# redmr is the current step and has no run to triage. reopen needs next `reopen`,
# or --skip while a wait line exists and redmr is the current step (reason
# `redmr skipped`); it marks review pending, clears the step pointer, as the
# re-draft does, and logs the reason; a repeat of the same re-open prints
# `already`.
#
# Exits: 0; 1 cannot tell (`review-wave.sh: cannot tell: <detail>`: no
# baseline_sha, no HEAD, a git, lint or round failure that is not an answer),
# could not run (`review-wave: COULD NOT RUN — <reason>`: no issue directory or
# checklist) or a damaged wave line; 2 refused (`review-wave.sh: refused
# (<id>): <rule>`, nothing written); 9, 10 and 11 from the trust and
# quarantine guards; operator-question when reopen finds the issue held. Usage
# is checked before the guards, and the guards run before any read of the
# issue directory. range, mode and next write nothing.
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/state.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/active.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/log.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/round.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"

# The rule printed with each refusal id. The backticks are text, not expansions.
# shellcheck disable=SC2016
declare -A RW_RULE=(
  [usage]='review-wave.sh <project> <Issue-N> <range|mode|next|wait|pass|reopen> (--skip with pass and reopen only)'
  [bad-issue]='<Issue-N> is a full issue id: letters, digits, _ and -, and not a bare number'
  [project]='<project> is not a configured project'
  [not-waiting]='wait needs `mode: wave, run <r> waits`: review'"'"'s last run recorded at HEAD and named by no pass'
  [not-triage]='pass needs `next: triage ...`: a run of either step that no pass has covered; pass --skip needs a waiting review report and redmr as the current step'
  [not-reopen]='reopen needs `next: reopen review (...)`, or --skip while review waits and redmr is the current step'
  [damaged-wave-line]='a wave: Log line after the last reset is not one review-wave.sh writes; fix or remove that Log line by hand, then re-run'
)

# A head as git names one, sha1 or sha256.
RW_H='[0-9a-f]{40}|[0-9a-f]{64}'

# _refuse <id> [<seen>] [<rc>]: the refusal line, with what the call saw.
_refuse() {
  printf 'review-wave.sh: refused (%s): %s%s\n' "$1" "${RW_RULE[$1]}" "${2:+ (saw: $2)}" >&2
  exit "${3:-2}"
}
_cannot() {
  printf 'review-wave.sh: cannot tell: %s\n' "$1" >&2
  exit 1
}
_could_not_run() {
  printf 'review-wave: COULD NOT RUN — %s\n' "$1" >&2
  exit 1
}

# ---- usage: nothing is read here ----------------------------------------------

SKIP=0
_pos=()
for _a in "$@"; do
  case "$_a" in
    --skip) (( ! SKIP )) || _refuse usage; SKIP=1 ;;
    -*) _refuse usage ;;
    *) _pos+=("$_a") ;;
  esac
done
(( ${#_pos[@]} == 3 )) || _refuse usage
PROJECT="${_pos[0]}" ISSUE="${_pos[1]}" VERB="${_pos[2]}"
[[ -n "$PROJECT" && -n "$ISSUE" ]] || _refuse usage
case "$VERB" in range|mode|next|wait|pass|reopen) ;; *) _refuse usage ;; esac
if (( SKIP )) && [[ "$VERB" != reopen && "$VERB" != pass ]]; then _refuse usage; fi
if ! [[ "$ISSUE" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$ ]] || [[ "$ISSUE" =~ ^[0-9]+$ ]]; then
  _refuse bad-issue
fi
config_is_project "$PROJECT" || _refuse project

# ---- the guards, then the first read of the issue directory --------------------

trust_entry_check "review-wave" "$PROJECT"
quarantine_guard "review-wave" "$PROJECT" "$ISSUE"

issue_dir="$(issue_dir_for "$PROJECT" "$ISSUE" 2>/dev/null)" \
  || _could_not_run "the devdoc of $PROJECT cannot be resolved"
ck="$issue_dir/checklist.md"
[[ -d "$issue_dir" && -f "$ck" ]] || _could_not_run "$ISSUE has no issue directory with a checklist"

active_tree_resolve "$PROJECT" "$ISSUE"
TREE="$ACTIVE_TREE_DIR"
_git() { "${DEVAGENT_GIT:-git}" -C "$TREE" "$@"; }

head="$(_git rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null)" \
  || _cannot "the tree $TREE has no HEAD commit"

# ---- the wave verbs ------------------------------------------------------------

if [[ "$VERB" != range ]]; then
  LC_ALL=C
  # ---- the round data, from round_scan only ------------------------------------
  round_scan "$ck" review || _cannot "$ROUND_ERR_TEXT ($ROUND_ERR_ID)"
  RV_RUNS="$ROUND_RUNS" RV_LAST="$ROUND_LAST" RV_HEAD="$ROUND_LAST_HEAD"
  RV_LINE=0
  if (( RV_RUNS > 0 )); then RV_LINE="${ROUND_LINES[RV_RUNS - 1]}"; fi
  round_scan "$ck" redmr || _cannot "$ROUND_ERR_TEXT ($ROUND_ERR_ID)"
  RM_RUNS="$ROUND_RUNS" RM_LAST="$ROUND_LAST" RM_HEAD="$ROUND_LAST_HEAD"
  RM_LINE=0
  if (( RM_RUNS > 0 )); then RM_LINE="${ROUND_LINES[RM_RUNS - 1]}"; fi

  # ---- the wave lines after the last reset, in one read of ## Log --------------
  WAVE_ENTRY_RE='^- [0-9-]+ [0-9:]+  wave: '
  WAVE_PREFIX_RE='^- [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}  wave: '
  WAVE_N='[1-9][0-9]{0,5}'
  WAVE_WAIT_RE="${WAVE_PREFIX_RE}review run ($WAVE_N) waits for redmr\$"
  WAVE_PASS_RE="${WAVE_PREFIX_RE}pass over review run ($WAVE_N|none), redmr run ($WAVE_N|none); fixes ((($RW_H)\\.\\.($RW_H))|none)\$"
  WAVE_REOPEN_RE="${WAVE_PREFIX_RE}review re-opened: (HEAD moved after review run $WAVE_N|review run $WAVE_N tripped|redmr skipped)\$"
  mapfile -t _body < "$ck" || _cannot "the checklist cannot be read"
  _on=0 _n=0 LAST_RESET=0
  W_KIND=() W_LINE=() W_A=() W_B=() W_C=()
  for _l in "${_body[@]}"; do
    _n=$(( _n + 1 ))
    _l="${_l%$'\r'}"
    if [[ "$_l" == "## "* ]]; then
      if (( _on )); then break; fi
      if [[ "$_l" == "## Log"* ]]; then _on=1; fi
      continue
    fi
    (( _on )) || continue
    if [[ "$_l" =~ $ROUND_RESET_RE ]]; then
      LAST_RESET=$_n W_KIND=() W_LINE=() W_A=() W_B=() W_C=()
      continue
    fi
    [[ "$_l" =~ $WAVE_ENTRY_RE ]] || continue
    if [[ "$_l" =~ $WAVE_WAIT_RE ]]; then
      W_KIND+=(wait) W_A+=("${BASH_REMATCH[1]}") W_B+=("") W_C+=("")
    elif [[ "$_l" =~ $WAVE_PASS_RE ]]; then
      W_KIND+=(pass) W_A+=("${BASH_REMATCH[1]}") W_B+=("${BASH_REMATCH[2]}") W_C+=("${BASH_REMATCH[3]}")
    elif [[ "$_l" =~ $WAVE_REOPEN_RE ]]; then
      W_KIND+=(reopen) W_A+=("${BASH_REMATCH[1]}") W_B+=("") W_C+=("")
    else
      _refuse damaged-wave-line "checklist line $_n" 1
    fi
    W_LINE+=("$_n")
  done
  # A run recorded before the last reset belongs to an earlier revision.
  if (( RV_LINE < LAST_RESET )); then RV_RUNS=0 RV_LINE=0 RV_LAST="" RV_HEAD=""; fi
  if (( RM_LINE < LAST_RESET )); then RM_LINE=0; fi

  # S, the first wait line; the newest pass; the committed passes; the last
  # wait line after the newest pass, and whether one names review's last run.
  S=0 P_LINE=0 P_REV="" P_FIX="" COMMITTED=0 REV_WAITING=""
  LAST_KIND="" LAST_REASON=""
  for _i in "${!W_KIND[@]}"; do
    case "${W_KIND[_i]}" in
      wait) if (( S == 0 )); then S="${W_LINE[_i]}"; fi ;;
      pass)
        P_LINE="${W_LINE[_i]}" P_REV="${W_A[_i]}" P_FIX="${W_C[_i]}"
        if [[ "$P_FIX" != none ]]; then COMMITTED=$(( COMMITTED + 1 )); fi ;;
    esac
    LAST_KIND="${W_KIND[_i]}" LAST_REASON="${W_A[_i]}"
  done
  for _i in "${!W_KIND[@]}"; do
    if [[ "${W_KIND[_i]}" == wait ]] && (( W_LINE[_i] > P_LINE )) && [[ "${W_A[_i]}" == "$RV_RUNS" ]]; then
      REV_WAITING="$RV_RUNS"
    fi
  done
  _named_by_pass() {
    local i
    for i in "${!W_KIND[@]}"; do
      if [[ "${W_KIND[i]}" == pass && "${W_A[i]}" == "$1" ]]; then return 0; fi
    done
    return 1
  }

  # ---- mode ----------------------------------------------------------------------
  _mode() {
    local st
    st="$(checklist_active_step_state_by_name "$ck" redmr 2>/dev/null)" || st=""
    if [[ -z "$st" || "$st" == x || "$st" == - ]]; then MODE=alone; return; fi
    if (( RV_RUNS > 0 )) && ! _named_by_pass "$RV_RUNS" && [[ "$head" == "$RV_HEAD" ]]; then
      MODE="wave, run $RV_RUNS waits"
      return
    fi
    MODE=wave
  }

  # ---- next ----------------------------------------------------------------------
  # _owes <read>: what redmr owes, into OWE (empty: nothing). <read> is the
  # newest head a checker read that redmr must also have read: review's
  # waiting run's head under rule (c), HEAD under rule (d).
  _owes() {
    local read="$1"
    OWE=""
    if (( RM_LINE <= S )); then OWE='dispatch full'; return; fi
    if [[ "$RM_LAST" == tripped ]]; then OWE="dispatch recheck $RM_HEAD"; return; fi
    # The forced re-check: a committed pass no redmr run has followed, or code
    # redmr never read, such as R9's commit at review's hold (#669 review).
    if { (( P_LINE > 0 )) && [[ "$P_FIX" != none ]] && (( RM_LINE < P_LINE )); } \
      || [[ "$read" != "$RM_HEAD" ]]; then
      if (( COMMITTED < $(_allowance) )); then OWE="dispatch recheck $RM_HEAD"; else OWE='hold cap'; fi
    fi
  }
  _allowance() {
    local out err rc=0
    err="$(mktemp)"
    out="$("$PLUGIN_ROOT/scripts/checklist-round.sh" "$issue_dir" redmr status 2> "$err")" || rc=$?
    if (( rc != 0 )); then
      _cannot "checklist-round.sh $issue_dir redmr status exited $rc: $(head -c 300 "$err")"
    fi
    rm -f -- "$err"
    [[ "$out" =~ (^| )allowance=([0-9]+)( |$) ]] || _cannot "checklist-round.sh status printed no allowance: $out"
    printf '%s\n' "${BASH_REMATCH[2]}"
  }
  _next() {
    local rv
    if (( S == 0 )); then NEXT=alone; return; fi
    rv="${REV_WAITING:-none}"
    if (( RM_LINE > S && RM_LINE > P_LINE )); then
      NEXT="triage review run $rv, redmr run $RM_RUNS"
      return
    fi
    # Rule (c): review waits only when a wait line after the newest pass names
    # its last run; a run overridden at its cap never waited.
    if [[ -n "$REV_WAITING" ]]; then
      _owes "$RV_HEAD"
      if [[ -n "$OWE" ]]; then
        if [[ "$head" != "$RV_HEAD" ]]; then NEXT="reopen review (HEAD moved after review run $RV_RUNS)"; else NEXT="$OWE"; fi
      else
        NEXT="triage review run $REV_WAITING, redmr run none"
      fi
      return
    fi
    if [[ "$RV_LAST" == tripped && "$P_REV" == "$RV_RUNS" ]]; then
      NEXT="reopen review (review run $RV_RUNS tripped)"
      return
    fi
    _owes "$head"
    NEXT="${OWE:-done}"
  }

  # _redmr_current: 0 iff redmr is the current step of the active block.
  _redmr_current() {
    local cur red_num
    cur="$(checklist_current_step "$ck")"
    red_num="$(checklist_step_num_by_name "$ck" redmr 2>/dev/null)" || red_num=""
    [[ -n "$red_num" && "$cur" == "$red_num" ]]
  }

  case "$VERB" in
    mode)
      _mode
      printf 'mode: %s\n' "$MODE" ;;
    next)
      _next
      printf 'next: %s\n' "$NEXT" ;;
    wait)
      _mode
      [[ "$MODE" == *' waits' ]] || _refuse not-waiting "mode: $MODE"
      for _i in "${!W_KIND[@]}"; do
        if [[ "${W_KIND[_i]}" == wait && "${W_A[_i]}" == "$RV_RUNS" ]]; then
          printf 'already\n'
          exit 0
        fi
      done
      msg="review run $RV_RUNS waits for redmr"
      log_append "$issue_dir" wave "$msg"
      printf 'wave: %s\n' "$msg" ;;
    pass)
      _next
      if (( SKIP )); then
        # A confirmed skip of redmr: the joint pass over the waiting review
        # report alone (commands/redmr.md, Skipping policy).
        if [[ -z "$REV_WAITING" ]] || ! _redmr_current || (( RM_LINE > S && RM_LINE > P_LINE )); then
          _refuse not-triage "next: $NEXT"
        fi
        p_rev="$REV_WAITING" p_red=none
      else
        [[ "$NEXT" =~ ^triage\ review\ run\ ([0-9]+|none),\ redmr\ run\ ([0-9]+|none)$ ]] \
          || _refuse not-triage "next: $NEXT"
        p_rev="${BASH_REMATCH[1]}" p_red="${BASH_REMATCH[2]}"
      fi
      # The base: the newest run head of the runs the pass covers.
      base_head="" base_line=0
      if [[ "$p_rev" != none ]]; then base_head="$RV_HEAD" base_line="$RV_LINE"; fi
      if [[ "$p_red" != none ]] && (( RM_LINE > base_line )); then base_head="$RM_HEAD"; fi
      [[ "$base_head" =~ ^($RW_H)$ ]] || _cannot "the runs the pass covers carry no head"
      if [[ "$base_head" == "$head" ]]; then fixes=none; else fixes="$base_head..$head"; fi
      msg="pass over review run $p_rev, redmr run $p_red; fixes $fixes"
      log_append "$issue_dir" wave "$msg"
      printf 'wave: %s\n' "$msg" ;;
    reopen)
      if (( SKIP )); then
        reason='redmr skipped'
        if [[ "$LAST_KIND" == reopen && "$LAST_REASON" == "$reason" ]]; then
          printf 'already\n'
          exit 0
        fi
        _next
        if (( S == 0 )) || ! _redmr_current; then _refuse not-reopen "next: $NEXT"; fi
      else
        _next
        [[ "$NEXT" =~ ^reopen\ review\ \((.+)\)$ ]] || _refuse not-reopen "next: $NEXT"
        reason="${BASH_REMATCH[1]}"
      fi
      hold_guard review-wave "$issue_dir"
      msg="review re-opened: $reason"
      if [[ "$LAST_KIND" == reopen && "$LAST_REASON" == "$reason" ]] \
        && [[ "$(checklist_active_step_state_by_name "$ck" review 2>/dev/null || true)" != x ]]; then
        printf 'already\n'
        exit 0
      fi
      checklist_mark_by_name "$ck" review " "
      state_ctx_set_many "$PROJECT" "$ISSUE" int last_step 0 str last_step_name ""
      log_append "$issue_dir" wave "$msg"
      printf 'wave: %s\n' "$msg" ;;
  esac
  exit 0
fi

# ---- range ---------------------------------------------------------------------

base_ref="$(state_ctx_get "$PROJECT" baseline_sha "$ISSUE" 2>/dev/null || true)"
case "$base_ref" in null|'""') base_ref="" ;; esac
[[ -n "$base_ref" ]] || _cannot "$ISSUE has no baseline_sha in state"
base="$(_git rev-parse --verify -q "$base_ref^{commit}" 2>/dev/null)" \
  || _cannot "baseline_sha $base_ref names no commit in $TREE"

_whole() {
  printf 'range: %s..%s (whole branch: %s)\n' "$base" "$head" "$1"
  exit 0
}

# The newest canonical name: names sort by date, so the last one wins.
f=""
for c in "$issue_dir/analysis/"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-implement-review.md; do
  [[ -f "$c" && "${c##*/}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-implement-review\.md$ ]] && f="$c"
done
[[ -n "$f" ]] || _whole 'no implement review'

line1="" line3=""
{ IFS= read -r line1 || true; IFS= read -r _ || true; IFS= read -r line3 || true; } < "$f"
line1="${line1%$'\r'}" line3="${line3%$'\r'}"
[[ "$line1" != 'context: inline' ]] || _whole 'implement review was inline'

rc=0
"$PLUGIN_ROOT/scripts/dispatch-lint.sh" "$f" subagent --class review --kind full > /dev/null 2>&1 || rc=$?
case "$rc" in
  0) ;;
  1) _whole 'implement review rejected by dispatch-lint' ;;
  *) _cannot "dispatch-lint.sh $f subagent --class review --kind full exited $rc" ;;
esac

LC_ALL=C
[[ "$line3" =~ ^range:\ ($RW_H)\.\.($RW_H)\ \(whole\ branch\)$ ]] || _whole 'implement review has no range line'
left="${BASH_REMATCH[1]}" reviewed="${BASH_REMATCH[2]}"
[[ "$left" == "$base" ]] || _whole 'implement review does not start at baseline_sha'

rc=0
err="$(_git merge-base --is-ancestor "$reviewed" HEAD 2>&1)" || rc=$?
case "$rc" in
  0) printf 'range: %s..%s (since implement review)\n' "$reviewed" "$head" ;;
  1) _whole 'reviewed head is not an ancestor of HEAD' ;;
  *)
    # A head the object store never held is no ancestor; any other git exit cannot tell.
    if ! _git cat-file -e "$reviewed^{commit}" 2>/dev/null; then
      _whole 'reviewed head is not an ancestor of HEAD'
    fi
    _cannot "git merge-base --is-ancestor $reviewed HEAD in $TREE exited $rc: ${err:-no message}" ;;
esac
