#!/usr/bin/env bash
# scripts/redraft.sh — #929: the re-draft of improve's fix-and-recheck loop
# (spec §5.2), and the file moves the loop makes around a run.
#
#   redraft.sh <project> <issue>                                         re-draft; prints the saved path
#   redraft.sh <project> <issue> --save                                  copy the plan for run R; prints the path
#   redraft.sh <project> <issue> --saved                                 read-only: does a completed re-draft cover the plan?
#   redraft.sh <project> <issue> --adopt <candidate> <run> <pass|reject> move a linted candidate report; prints where
#
# <issue> is a full issue id, as for hold.sh; a bare number is refused. R is
# improve's last run, read from its round lines through round_scan; the
# re-draft and --save need that run to have tripped.
#
# The re-draft, in order:
#   1. saves imPlan.md as analysis/<date>-imPlan-run<R>.md, reusing a copy of
#      run R that is byte-identical, under any date. When that name holds other
#      bytes (the plan before a Task rewrite) the file stays and the copy goes
#      to analysis/<date>-imPlan-run<R>-redraft.md, reused when byte-identical
#      and refused (saved-differs) when it too holds other bytes;
#   2. marks draft, then scope, then improve pending in the active revision
#      block, and no other row; draft first, so an interrupted run leaves draft
#      next, where draft refuses to overwrite the plan;
#   3. clears the step pointer, and restores the block's pending_comments_file,
#      in one state transaction;
#   4. logs `redraft: run <R>: plan saved as analysis/<file>; draft, scope and improve pending`.
# Until 4 is logged a call repeats every step. Once a redraft line follows
# improve's last round line (ROUND_REDRAFT), a call prints the path that line
# names, writes nothing and exits 0.
#
# --save is step 1 alone, with no -redraft name: a copy of run R holding other
# bytes, under any date, is refused (saved-differs).
# --saved writes nothing: 0 and the path when a re-draft is logged after
# improve's last round line and a copy of run R, under either name, is
# byte-identical to imPlan.md; 3 when the re-draft is unfinished (no redraft
# line, improve's last run tripped, and such a copy exists); else 1 with the
# reason on stderr.
# --adopt moves analysis/<date>-improve-run<run>.candidate.md, where <run> is
# improve's next run: on pass to analysis/<date>-improve-run<run>.md, never over
# a report of that run under any date (run-taken); on reject to
# analysis/rejected/<date>-improve-attempt<N>.md, N the next free number.
#
# Exits: 0; 2 refused (`redraft.sh: refused (<id>): <rule>` on stderr, nothing
# written); 1 cannot tell, or a write failed; 9, 10 and 11 from the trust and
# quarantine guards; operator-question when the issue is held. Usage is checked
# before the guards, and the guards run before any read of the issue directory.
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
source "$PLUGIN_ROOT/scripts/lib/revision.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/round.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"

# The rule printed with each refusal id.
declare -A RD_RULE=(
  [usage]='redraft.sh <project> <issue> [--save | --saved | --adopt <candidate> <run> <pass|reject>]'
  [bad-issue]='<issue> is a full issue id: letters, digits, _ and -, and not a bare number'
  [project]='<project> is not a configured project'
  [no-issue-dir]='the issue has no directory with a checklist'
  [stalled]='a row is marked [!] and STUCK is present; unstick the issue first'
  [no-row]='draft, scope and improve must each be a row of the active revision block'
  [no-tripped-run]='improve has no run in this block, or its last run was clean'
  [no-plan]='imPlan.md is missing or empty'
  [not-current]='improve is not the current step of the active revision block (draft is, too, only for an unfinished re-draft)'
  [saved-differs]='a saved plan of the run holds other bytes than imPlan.md'
  [candidate]='the candidate is this issue'"'"'s analysis/<date>-improve-run<run>.candidate.md, and <run> is improve'"'"'s next run'
  [run-taken]='a report of the run is already adopted'
)

# _refuse <id>: the refusal line, exit 2. Nothing was written.
_refuse() {
  printf 'redraft.sh: refused (%s): %s\n' "$1" "${RD_RULE[$1]}" >&2
  exit 2
}

# _cannot <text>: a read or a write that failed, exit 1.
_cannot() {
  printf 'redraft.sh: cannot tell: %s\n' "$1" >&2
  exit 1
}

# ---- usage: nothing is read here ----------------------------------------------

mode=redraft cand="" arun="" verdict=""
_pos=()
while (( $# )); do
  case "$1" in
    --save|--saved)
      [[ "$mode" == redraft ]] || _refuse usage
      mode="${1#--}"
      shift ;;
    --adopt)
      [[ "$mode" == redraft ]] || _refuse usage
      (( $# >= 4 )) || _refuse usage
      mode=adopt cand="$2" arun="$3" verdict="$4"
      shift 4 ;;
    -*) _refuse usage ;;
    *) _pos+=("$1"); shift ;;
  esac
done
(( ${#_pos[@]} == 2 )) || _refuse usage
PROJECT="${_pos[0]}" ISSUE="${_pos[1]}"
[[ -n "$PROJECT" && -n "$ISSUE" ]] || _refuse usage
if [[ "$mode" == adopt ]]; then
  [[ -n "$cand" && "$arun" =~ ^[1-9][0-9]{0,5}$ && "$verdict" =~ ^(pass|reject)$ ]] || _refuse usage
fi
# The id the quarantine guard checks is the directory acted on: no path, no dot.
if ! [[ "$ISSUE" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$ ]] || [[ "$ISSUE" =~ ^[0-9]+$ ]]; then
  _refuse bad-issue
fi
config_is_project "$PROJECT" || _refuse project

# ---- the guards, then the first read of the issue directory --------------------

trust_entry_check "redraft" "$PROJECT"
quarantine_guard "redraft" "$PROJECT" "$ISSUE"

issue_dir="$(issue_dir_for "$PROJECT" "$ISSUE" 2>/dev/null)" || _cannot "the devdoc of $PROJECT cannot be resolved"
ck="$issue_dir/checklist.md"
plan="$issue_dir/imPlan.md"
[[ -d "$issue_dir" && -f "$ck" ]] || _refuse no-issue-dir
# #963: the re-draft would move the held row; #880: and leave a [!] behind.
hold_guard redraft "$issue_dir"
[[ -z "$(checklist_sentinel_stall "$issue_dir")" ]] || _refuse stalled

round_scan "$ck" improve || _cannot "$ROUND_ERR_TEXT ($ROUND_ERR_ID)"
R="$ROUND_RUNS"
TODAY="$(date +%F)"

# _copies <run> [-redraft]: the saved plans of <run> under any date, one path a
# line. The exact suffix: run1 never matches run10, nor a -redraft sibling.
_copies() {
  local f
  for f in "$issue_dir/analysis/"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-imPlan-run"$1${2-}".md; do
    if [[ -f "$f" ]]; then printf '%s\n' "$f"; fi
  done
  return 0
}

# _same <file>: 0 iff <file> holds imPlan.md's bytes.
_same() { cmp -s -- "$1" "$plan"; }

# _match <run>: the first copy of <run>, under either name, that holds
# imPlan.md's bytes; empty when none does.
_match() {
  local f
  while IFS= read -r f; do
    if _same "$f"; then printf '%s\n' "$f"; return 0; fi
  done < <(_copies "$1"; _copies "$1" -redraft)
  return 0
}

# _copy_to <dest>: imPlan.md copied to <dest> through a temporary file in the
# same directory, compared, then moved into place.
_copy_to() {
  local tmp
  mkdir -p -- "$issue_dir/analysis"
  tmp="$(mktemp "$issue_dir/analysis/.redraft.XXXXXX")"
  if ! cp -- "$plan" "$tmp" || ! cmp -s -- "$tmp" "$plan" || ! mv -- "$tmp" "$1"; then
    rm -f -- "$tmp"
    _cannot "the plan could not be copied to $1"
  fi
}

# _save <allow-redraft>: step 1. Sets SAVED; never called inside $( ).
_save() {
  local f any=0
  SAVED=""
  while IFS= read -r f; do
    any=1
    if _same "$f"; then SAVED="$f"; return 0; fi
  done < <(_copies "$R")
  if (( ! any )); then
    SAVED="$issue_dir/analysis/$TODAY-imPlan-run$R.md"
    _copy_to "$SAVED"
    return 0
  fi
  # The run's name holds other bytes, and stays as it is.
  (( $1 )) || _refuse saved-differs
  any=0
  while IFS= read -r f; do
    any=1
    if _same "$f"; then SAVED="$f"; return 0; fi
  done < <(_copies "$R" -redraft)
  (( ! any )) || _refuse saved-differs
  SAVED="$issue_dir/analysis/$TODAY-imPlan-run$R-redraft.md"
  _copy_to "$SAVED"
}

# ---- --saved: read-only -------------------------------------------------------

if [[ "$mode" == saved ]]; then
  if [[ "$ROUND_LAST" != tripped ]] || (( ROUND_RESET && ! ROUND_REDRAFT )); then
    printf 'redraft.sh: improve has no tripped run to re-draft in this block\n' >&2
    exit 1
  fi
  if [[ ! -s "$plan" ]]; then
    printf 'redraft.sh: imPlan.md is missing or empty\n' >&2
    exit 1
  fi
  match="$(_match "$R")"
  if (( ROUND_REDRAFT )); then
    if [[ -n "$match" ]]; then printf '%s\n' "$match"; exit 0; fi
    printf 'redraft.sh: no saved copy of improve run %s holds the bytes of imPlan.md\n' "$R" >&2
    exit 1
  fi
  if [[ -n "$match" ]]; then
    printf 'redraft.sh: the re-draft of improve run %s is unfinished: %s holds the plan and no redraft line is logged\n' \
      "$R" "${match#"$issue_dir/"}" >&2
    exit 3
  fi
  printf 'redraft.sh: no re-draft is logged after improve run %s\n' "$R" >&2
  exit 1
fi

# ---- the forms that write ------------------------------------------------------

for _s in draft scope improve; do
  checklist_active_step_state_by_name "$ck" "$_s" > /dev/null || _refuse no-row
done
cur="$(checklist_current_step "$ck")"
improve_num="$(checklist_step_num_by_name "$ck" improve)"
draft_num="$(checklist_step_num_by_name "$ck" draft)"
scope_num="$(checklist_step_num_by_name "$ck" scope)"

if [[ "$mode" == adopt ]]; then
  [[ "$cur" == "$improve_num" ]] || _refuse not-current
  # The candidate is a file of this issue's analysis directory, by the staging
  # name of the next run.
  base="${cand##*/}"
  [[ "$arun" == "$(( R + 1 ))" && "$base" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})-improve-run${arun}\.candidate\.md$ ]] \
    || _refuse candidate
  cdate="${BASH_REMATCH[1]}"
  [[ -f "$cand" && "$cand" -ef "$issue_dir/analysis/$base" ]] || _refuse candidate
  if [[ "$verdict" == pass ]]; then
    for f in "$issue_dir/analysis/"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-improve-run"$arun".md; do
      [[ ! -e "$f" ]] || _refuse run-taken
    done
    dest="$issue_dir/analysis/$cdate-improve-run$arun.md"
  else
    mkdir -p -- "$issue_dir/analysis/rejected"
    n=1
    while compgen -G "$issue_dir/analysis/rejected/*-improve-attempt$n.md" > /dev/null; do n=$(( n + 1 )); done
    dest="$issue_dir/analysis/rejected/$cdate-improve-attempt$n.md"
  fi
  if ! mv -n -- "$cand" "$dest" || [[ -e "$cand" ]]; then
    _cannot "the candidate could not be moved to $dest"
  fi
  printf '%s\n' "$dest"
  exit 0
fi

# The re-draft and --save: improve's last run in this block tripped.
if [[ "$ROUND_LAST" != tripped ]] || (( ROUND_RESET && ! ROUND_REDRAFT )); then
  _refuse no-tripped-run
fi

# A completed re-draft: the path its Log line names, and nothing written.
if [[ "$mode" == redraft ]] && (( ROUND_REDRAFT )); then
  line="$(grep -E '^- [0-9-]+ [0-9:]+  redraft: run [0-9]+: plan saved as analysis/[^;]+;' "$ck" | tail -n 1)" || line=""
  [[ -n "$line" ]] || _cannot "the redraft line names no saved plan"
  file="${line#*plan saved as analysis/}"
  printf '%s\n' "$issue_dir/analysis/${file%%;*}"
  exit 0
fi

[[ -s "$plan" ]] || _refuse no-plan
case "$mode:$cur" in
  *:"$improve_num") ;;
  # An interrupted re-draft marked draft (and maybe scope) pending already.
  redraft:"$draft_num"|redraft:"$scope_num") ;;
  *) _refuse not-current ;;
esac

if [[ "$mode" == save ]]; then
  _save 0
  printf '%s\n' "$SAVED"
  exit 0
fi

# 1. the copy.
_save 1
# 2. the rows, draft first.
for _s in draft scope improve; do
  checklist_mark_by_name "$ck" "$_s" " "
done
# 3. the state: the step pointer, and the comments of the block's MR feedback
# (revise.sh sets the path; the re-draft's draft reads it again).
comments=()
n_rev="$(revision_current "$PROJECT" "$ISSUE")"
if [[ "$n_rev" =~ ^[0-9]+$ ]] && (( n_rev > 1 )); then
  prev="$(revision_dir "$issue_dir" "$(( n_rev - 1 ))")/comments.md"
  if [[ -f "$prev" ]]; then comments=(str pending_comments_file "$prev"); fi
fi
state_ctx_set_many "$PROJECT" "$ISSUE" int last_step 0 str last_step_name "" "${comments[@]}"
# 4. the marker that ends the re-draft.
log_append "$issue_dir" redraft "run $R: plan saved as ${SAVED#"$issue_dir/"}; draft, scope and improve pending"
printf '%s\n' "$SAVED"
