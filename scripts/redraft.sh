#!/usr/bin/env bash
# scripts/redraft.sh — #929: the re-draft of improve's fix-and-recheck loop
# (spec §5.2), and the file moves the loop makes around a run.
#
#   redraft.sh <project> <issue>                                         re-draft; prints the saved path
#   redraft.sh <project> <issue> --save                                  copy the plan for run R; prints the path
#   redraft.sh <project> <issue> --saved                                 read-only: does a completed re-draft cover the plan?
#   redraft.sh <project> <issue> --adopt <candidate> <run> <pass|reject> move a linted candidate report; prints where
#   redraft.sh <project> <issue> --tree                                  read-only: tree=<dir> head=<sha>
#   redraft.sh <project> <issue> --ancestor <commit>                     read-only: ancestor=yes|no
#   redraft.sh <project> <issue> --retire <step>                         archive an unrecorded report; prints where
#   redraft.sh <project> <issue> --dispatching <step>                    before a dispatch: keep the subject of the tree
#   redraft.sh <project> <issue> --held <step>                           has the tree moved since? retires the report if so
#   redraft.sh <project> <issue> --save-replaced [--file <name>]         copy a file its step is about to replace; prints the path
#   redraft.sh <project> <issue> --blob [--file <name>]                  read-only: <file> blob <hash>
#   redraft.sh <project> <issue> --clear-comments                        clear the issue's pending_comments_file; prints nothing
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
# --adopt moves analysis/<date>-<step>-run<run>.candidate.md, where <step> is
# improve, review or redmr (#930), read from the candidate's name, the current
# step of the active revision block, and <run> is that step's next run: on pass
# to analysis/<date>-<step>-run<run>.md, never over a report of that run under
# any date (run-taken); on reject to analysis/rejected/<date>-<step>-attempt<N>.md,
# N the next free number. It needs no draft, scope or improve row, so the tiers
# with review and no improve row adopt too. A review or redmr pass also needs the
# run's subject file (#1315, --dispatching below): with none it is refused
# (no-subject), and nothing moves.
# --tree (#930) writes nothing and prints tree=<dir> head=<sha>: <dir> is the
# issue's recorded worktree_path, else the project's source_dir
# (active_tree_resolve), the --repo of every review and redmr round line.
# --ancestor <commit> (#930) writes nothing and prints ancestor=yes|no: is
# <commit> an ancestor of HEAD in that tree. Any other git exit is 1, never no.
# --retire <step> (#930) moves each adopted report of <step>'s next run, one
# that was adopted and never recorded (an at-once hold answered with an abort, or
# an improve report that says the pothole register was not read whole, #1355),
# to analysis/rejected/<date>-<step>-run<run>-retired<N>.md, N the next free
# number, and prints each new path. <step> is improve, review or redmr, and must
# be current. With no such report it prints nothing and exits 0, so a repeated
# abort is harmless. The step's next start then finds no adopted report of its
# next run and dispatches the kind checklist-round.sh status names: a full run
# when no run is recorded, else a re-check whose range holds the rework.
# --dispatching <step> (#1315), <step> being review or redmr and current, runs
# just before the step dispatches a checker. It writes the round subject of the
# issue's committed tree (round_subject_tree, as checklist-round.sh record
# computes it) to analysis/<step>.run<run>.subject, <run> the step's next run,
# over an earlier one, and prints dispatching=<step> run=<run> subject=<subject>.
# No reader of the reports matches that name, and the file stays once the run is
# recorded. It is refused (run-taken) while a report of the run is adopted.
# --held <step> (#1315) runs before the step acts on an adopted report that is
# not recorded. It compares that subject with the tree now and prints one of
# held=same run=<run>; held=none run=<run>, for a report with no subject file,
# adopted before #1315; or held=retired run=<run>. The first two write nothing.
# On a difference it logs, under the step's name, `run <run> retired, not
# recorded: …` with both subjects and `question <NN> set aside` when there is one,
# and then moves to analysis/rejected/, in this order: the step's blocking
# question that is open, or answered and not acted on, which is about this report
# (<NN>-<step>.run<run>.<date>.retired<N>.question; question_next_number reads
# the <NN>, so no later question takes it); the report, as --retire does; the
# subject file (<step>.run<run>.<date>.retired<N>.subject). The entry comes
# first and the subject last, so that a call that was interrupted is finished by
# the next one, and no report is ever left without its subject. --retire moves
# the subject file too. checklist-round.sh record makes no such check.
# --save-replaced (#1339) copies imPlan.md to analysis/<date>-imPlan-replaced.md,
# or to the first free -replaced-2.md, -replaced-3.md, and prints the path. A
# byte-identical replaced copy under any date is reused. It needs a plan, and no
# run, row or current step.
# --blob (#1339) writes nothing and prints `imPlan.md blob <hash>`, the Evidence
# line of draft's question about an existing plan.
# --file <name> (#1340), with either of those two modes and in either order,
# names the issue directory's mr.md or lessonsLearned.md in place of the plan;
# any other name is a usage refusal. --blob then prints `<name> blob <hash>`.
# --save-replaced then copies beside the file, to <stem>-replaced.md or the
# first free <stem>-replaced-2.md, -replaced-3.md, and reuses a byte-identical
# copy. The plan is not read, and a missing or empty file is refused (no-file).
# --clear-comments (#751) empties pending_comments_file in the issue's own state
# table, once draft has written the plan that answers those comments: another
# issue's value, the shared slot's included, is left alone. Nothing pending writes
# nothing. It needs no plan, run or row.
#
# Exits: 0; 2 refused (`redraft.sh: refused (<id>): <rule>` on stderr, nothing
# written); 1 cannot tell, or a write failed; 9, 10 and 11 from the trust and
# quarantine guards; operator-question when the issue is held. Usage is checked
# before the guards, and the guards run before any read of the issue directory.
set -euo pipefail

# The issue's tree alone names the repository, as in checklist-round.sh: an
# exported GIT_DIR overrides `git -C`.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CEILING_DIRECTORIES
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
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"

# The rule printed with each refusal id.
declare -A RD_RULE=(
  [usage]='redraft.sh <project> <issue> [--save | --saved | --tree | --ancestor <commit> | --retire <step> | --dispatching <step> | --held <step> | --adopt <candidate> <run> <pass|reject> | --save-replaced [--file <name>] | --blob [--file <name>] | --clear-comments]'
  [bad-issue]='<issue> is a full issue id: letters, digits, _ and -, and not a bare number'
  [project]='<project> is not a configured project'
  [no-issue-dir]='the issue has no directory with a checklist'
  [stalled]='a row is marked [!] and STUCK is present; unstick the issue first'
  [no-row]='draft, scope and improve must each be a row of the active revision block'
  [no-tripped-run]='improve has no run in this block, or its last run was clean'
  [no-plan]='imPlan.md is missing or empty'
  [no-file]='the file --file names is missing or empty'
  [not-current]='the step is not the current step of the active revision block: improve for a re-draft or --save (draft is, too, only for an unfinished re-draft), the candidate'"'"'s step for --adopt, <step> for --retire, --dispatching and --held'
  [saved-differs]='a saved plan of the run holds other bytes than imPlan.md'
  [candidate]='the candidate is this issue'"'"'s analysis/<date>-<step>-run<run>.candidate.md, <step> is improve, review or redmr, and <run> is that step'"'"'s next run'
  [run-taken]='a report of the run is already adopted'
  [no-subject]='no subject was recorded for this run: run --dispatching <step> before the dispatch, then dispatch the checker again'
  [no-report]='the step has no adopted report that is not recorded'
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

mode=redraft cand="" arun="" verdict="" acommit="" rstep="" cfile=""
_pos=()
while (( $# )); do
  case "$1" in
    --save|--saved|--tree|--save-replaced|--blob|--clear-comments)
      [[ "$mode" == redraft ]] || _refuse usage
      mode="${1#--}"
      shift ;;
    --ancestor)
      [[ "$mode" == redraft ]] || _refuse usage
      (( $# >= 2 )) || _refuse usage
      mode=ancestor acommit="$2"
      shift 2 ;;
    --retire|--dispatching|--held)
      [[ "$mode" == redraft ]] || _refuse usage
      (( $# >= 2 )) || _refuse usage
      mode="${1#--}" rstep="$2"
      shift 2 ;;
    --adopt)
      [[ "$mode" == redraft ]] || _refuse usage
      (( $# >= 4 )) || _refuse usage
      mode=adopt cand="$2" arun="$3" verdict="$4"
      shift 4 ;;
    --file)
      [[ -z "$cfile" ]] || _refuse usage
      (( $# >= 2 )) || _refuse usage
      [[ "$2" == mr.md || "$2" == lessonsLearned.md ]] || _refuse usage
      cfile="$2"
      shift 2 ;;
    -*) _refuse usage ;;
    *) _pos+=("$1"); shift ;;
  esac
done
(( ${#_pos[@]} == 2 )) || _refuse usage
PROJECT="${_pos[0]}" ISSUE="${_pos[1]}"
[[ -n "$PROJECT" && -n "$ISSUE" ]] || _refuse usage
if [[ -n "$cfile" ]]; then
  [[ "$mode" == save-replaced || "$mode" == blob ]] || _refuse usage
fi
if [[ "$mode" == adopt ]]; then
  [[ -n "$cand" && "$arun" =~ ^[1-9][0-9]{0,5}$ && "$verdict" =~ ^(pass|reject)$ ]] || _refuse usage
fi
if [[ "$mode" == ancestor ]]; then
  [[ "$acommit" =~ ^[0-9a-f]{7,64}$ ]] || _refuse usage
fi
if [[ "$mode" == retire ]]; then
  [[ "$rstep" =~ ^(improve|review|redmr)$ ]] || _refuse usage
fi
if [[ "$mode" == dispatching || "$mode" == held ]]; then
  [[ "$rstep" =~ ^(review|redmr)$ ]] || _refuse usage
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

# ---- --tree and --ancestor: read-only (#930) ----------------------------------

if [[ "$mode" == tree || "$mode" == ancestor ]]; then
  active_tree_resolve "$PROJECT" "$ISSUE"
  head="$(git -C "$ACTIVE_TREE_DIR" rev-parse --verify -q HEAD)" \
    || _cannot "the tree $ACTIVE_TREE_DIR has no HEAD commit"
  if [[ "$mode" == tree ]]; then
    printf 'tree=%s head=%s\n' "$ACTIVE_TREE_DIR" "$head"
    exit 0
  fi
  rc=0
  err="$(git -C "$ACTIVE_TREE_DIR" merge-base --is-ancestor "$acommit" HEAD 2>&1)" || rc=$?
  case "$rc" in
    0) printf 'ancestor=yes\n' ;;
    1) printf 'ancestor=no\n' ;;
    *) _cannot "git merge-base --is-ancestor $acommit HEAD in $ACTIVE_TREE_DIR exited $rc: ${err:-no message}" ;;
  esac
  exit 0
fi

# ---- the subject a checker was dispatched at (#1315) ---------------------------

# _subject_now: set SUBJECT to the round subject of the issue's tree, as
# checklist-round.sh record computes it. Call it bare.
_subject_now() {
  local devdoc
  active_tree_resolve "$PROJECT" "$ISSUE"
  devdoc="$(CDPATH=''; cd -P -- "$issue_dir/.." 2>/dev/null && pwd -P)" || devdoc=""
  round_subject_tree "$ACTIVE_TREE_DIR" "$devdoc" || _cannot "$ROUND_ERR_TEXT ($ROUND_ERR_ID)"
  SUBJECT="$ROUND_SUBJECT"
}

# _subject_kept <file> <remedy>: set KEPT to the subject <file> holds, or to
# nothing when there is no such file. Anything else that is not one line of 64
# lower-case hex digits (one CR before the LF is let through: autocrlf) is
# "cannot tell", never "none". Call it bare.
_subject_kept() {
  local -a body=()
  KEPT=""
  [[ -e "$1" || -L "$1" ]] || return 0
  if [[ -f "$1" && -r "$1" ]]; then mapfile -t body < "$1"; fi
  if (( ${#body[@]} != 1 )) || ! round_subject_ok "${body[0]%$'\r'}"; then
    _cannot "$1 is not one line of 64 lower-case hex digits; $2"
  fi
  KEPT="${body[0]%$'\r'}"
}

# _adopted <step> <run>: set ADOPTED to the adopted reports of the run, under
# any date.
_adopted() {
  local f
  ADOPTED=()
  for f in "$issue_dir/analysis/"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-"$1"-run"$2".md; do
    [[ ! -f "$f" ]] || ADOPTED+=("$f")
  done
}

# _to_rejected <file> <dest>: the move, never over a file.
_to_rejected() {
  mkdir -p -- "$issue_dir/analysis/rejected" || _cannot "$issue_dir/analysis/rejected could not be made"
  if ! mv -n -- "$1" "$2" || [[ -e "$1" ]]; then
    _cannot "${1##*/} could not be moved to $2"
  fi
}

# _retire <step> <run> [<question>]: move the question, each of ADOPTED and the
# run's subject file to analysis/rejected/, in that order, and set RETIRED to
# the reports' new paths. One free number serves the names one call moves; the
# call that finishes an interrupted one takes the next.
_retire() {
  local f base rdir="$issue_dir/analysis/rejected" stem="" n
  local subj="$issue_dir/analysis/$1.run$2.subject" q="${3-}" nn=""
  nn="${q##*/}" nn="${nn%%-*}"
  RETIRED=()
  for f in "${ADOPTED[@]}"; do
    base="${f##*/}" base="${base%.md}" n=1
    while :; do
      stem="$rdir/$1.run$2.${base:0:10}.retired$n"
      [[ -e "$rdir/$base-retired$n.md" || -e "$stem.subject" ]] \
        || compgen -G "$rdir/*-${stem##*/}.question" > /dev/null || break
      n=$(( n + 1 ))
    done
    if [[ -n "$q" ]]; then
      _to_rejected "$q" "$rdir/$nn-${stem##*/}.question"
      q=""
    fi
    _to_rejected "$f" "$rdir/$base-retired$n.md"
    RETIRED+=("$rdir/$base-retired$n.md")
  done
  if [[ -n "$stem" ]] && [[ -e "$subj" || -L "$subj" ]]; then _to_rejected "$subj" "$stem.subject"; fi
}

# _held_question <step>: take the question lock and set QUESTION to the step's
# blocking record that is open, or answered and not acted on, or to nothing.
# The report of a run that is not recorded is adopted, so the question is about
# it: the cap question comes after the record. A post's question (#1331) is about
# the post, so it is never the one. Call it bare.
_held_question() {
  QUESTION=""
  [[ -e "$issue_dir/questions" || -L "$issue_dir/questions" ]] || return 0
  trap question_unlock EXIT
  question_lock "$issue_dir" || exit 1
  question_unfinished_record "$issue_dir" "$1" || _cannot "the questions of $issue_dir cannot be listed"
  case "$_QU_STATE" in
    "") ;;
    unfinished) _cannot "the answer in $_QU_PATH is unfinished; finish it with $(question_finish_line "$PROJECT" "$ISSUE" "$_QU_NN"), then run the step again" ;;
    *) _cannot "the record $_QU_PATH is $_QU_STATE; fix it, then run the step again" ;;
  esac
  QUESTION="$(question_open_record "$issue_dir" "$1")"
  ! question_post "$QUESTION" || QUESTION=""
  if [[ -z "$QUESTION" ]]; then
    QUESTION="$(answer_for_step "$issue_dir" "$1" --blocking)" || _cannot "the answers of $issue_dir cannot be read"
    QUESTION="${QUESTION%%$'\t'*}"
  fi
}

# ---- --retire, --dispatching and --held: the step's next run (#930, #1315) -----

if [[ "$mode" == retire || "$mode" == dispatching || "$mode" == held ]]; then
  cur="$(checklist_current_step "$ck")"
  step_num="$(checklist_step_num_by_name "$ck" "$rstep" 2>/dev/null)" || step_num=""
  [[ -n "$step_num" && "$cur" == "$step_num" ]] || _refuse not-current
  round_scan "$ck" "$rstep" || _cannot "$ROUND_ERR_TEXT ($ROUND_ERR_ID)"
  rrun=$(( ROUND_RUNS + 1 ))
  sfile="$issue_dir/analysis/$rstep.run$rrun.subject"
  _adopted "$rstep" "$rrun"
fi

if [[ "$mode" == retire ]]; then
  _retire "$rstep" "$rrun"
  (( ${#RETIRED[@]} == 0 )) || printf '%s\n' "${RETIRED[@]}"
  exit 0
fi

if [[ "$mode" == dispatching ]]; then
  (( ${#ADOPTED[@]} == 0 )) || _refuse run-taken
  _subject_now
  [[ ! -d "$sfile" ]] || _cannot "$sfile is a directory; remove it, then run the step again"
  mkdir -p -- "$issue_dir/analysis"
  tmp="$(mktemp "$issue_dir/analysis/.redraft.XXXXXX")"
  if ! printf '%s\n' "$SUBJECT" > "$tmp" || ! mv -f -- "$tmp" "$sfile"; then
    rm -f -- "$tmp"
    _cannot "the subject could not be written to $sfile"
  fi
  printf 'dispatching=%s run=%s subject=%s\n' "$rstep" "$rrun" "$SUBJECT"
  exit 0
fi

if [[ "$mode" == held ]]; then
  (( ${#ADOPTED[@]} > 0 )) || _refuse no-report
  _subject_kept "$sfile" "run redraft.sh $PROJECT $ISSUE --retire $rstep, then the step again"
  if [[ -z "$KEPT" ]]; then printf 'held=none run=%s\n' "$rrun"; exit 0; fi
  _subject_now
  if [[ "$SUBJECT" == "$KEPT" ]]; then printf 'held=same run=%s\n' "$rrun"; exit 0; fi
  _held_question "$rstep"
  aside="${QUESTION##*/}"
  [[ -z "$aside" ]] || aside="; question ${aside%%-*} set aside"
  log_append "$issue_dir" "$rstep" \
    "run $rrun retired, not recorded: the tree moved after its checker was dispatched (subject $KEPT, now $SUBJECT)$aside"
  _retire "$rstep" "$rrun" "$QUESTION"
  printf 'held=retired run=%s\n' "$rrun"
  exit 0
fi

# ---- --adopt: the candidate's step, which must be current (#930) --------------

if [[ "$mode" == adopt ]]; then
  # The candidate is a file of this issue's analysis directory, by the staging
  # name of its step's next run.
  base="${cand##*/}"
  [[ "$base" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})-(improve|review|redmr)-run([1-9][0-9]{0,5})\.candidate\.md$ ]] \
    || _refuse candidate
  cdate="${BASH_REMATCH[1]}" astep="${BASH_REMATCH[2]}"
  [[ "${BASH_REMATCH[3]}" == "$arun" ]] || _refuse candidate
  cur="$(checklist_current_step "$ck")"
  step_num="$(checklist_step_num_by_name "$ck" "$astep" 2>/dev/null)" || step_num=""
  [[ -n "$step_num" && "$cur" == "$step_num" ]] || _refuse not-current
  round_scan "$ck" "$astep" || _cannot "$ROUND_ERR_TEXT ($ROUND_ERR_ID)"
  [[ "$arun" == "$(( ROUND_RUNS + 1 ))" ]] || _refuse candidate
  [[ -f "$cand" && "$cand" -ef "$issue_dir/analysis/$base" ]] || _refuse candidate
  if [[ "$verdict" == pass ]]; then
    for f in "$issue_dir/analysis/"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-"$astep"-run"$arun".md; do
      [[ ! -e "$f" ]] || _refuse run-taken
    done
    # #1315: a review or redmr report is adopted only with the subject its
    # checker was dispatched at.
    if [[ "$astep" != improve ]]; then
      _subject_kept "$issue_dir/analysis/$astep.run$arun.subject" \
        "run redraft.sh $PROJECT $ISSUE --dispatching $astep, then dispatch the checker again"
      [[ -n "$KEPT" ]] || _refuse no-subject
    fi
    dest="$issue_dir/analysis/$cdate-$astep-run$arun.md"
  else
    mkdir -p -- "$issue_dir/analysis/rejected"
    n=1
    while compgen -G "$issue_dir/analysis/rejected/*-$astep-attempt$n.md" > /dev/null; do n=$(( n + 1 )); done
    dest="$issue_dir/analysis/rejected/$cdate-$astep-attempt$n.md"
  fi
  if ! mv -n -- "$cand" "$dest" || [[ -e "$cand" ]]; then
    _cannot "the candidate could not be moved to $dest"
  fi
  printf '%s\n' "$dest"
  exit 0
fi

# _find <name>: over the saved plans imPlan-<name>.md, <name> a glob, under any
# date, FOUND is the first that holds imPlan.md's bytes (empty when none does)
# and ANY is 1 when there is one at all. The exact suffix: run1 never matches
# run10, nor a -redraft sibling.
_find() {
  local f
  FOUND="" ANY=0
  # shellcheck disable=SC2231  # <name> is a glob
  for f in "$issue_dir/analysis/"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-imPlan-$1.md; do
    [[ -f "$f" ]] || continue
    ANY=1
    if cmp -s -- "$f" "$plan"; then FOUND="$f"; return 0; fi
  done
  return 0
}

# _copy_to <dest> [<src>]: <src>, by default imPlan.md, copied to <dest> through
# a temporary file in <dest>'s directory, compared, then moved into place.
_copy_to() {
  local tmp src="${2:-$plan}" dir="${1%/*}"
  mkdir -p -- "$dir"
  tmp="$(mktemp "$dir/.redraft.XXXXXX")"
  if ! cp -- "$src" "$tmp" || ! cmp -s -- "$tmp" "$src" || ! mv -- "$tmp" "$1"; then
    rm -f -- "$tmp"
    _cannot "${src##*/} could not be copied to $1"
  fi
}

# ---- --save-replaced and --blob: a file, and no run (#1339, #1340) --------------

if [[ "$mode" == save-replaced || "$mode" == blob ]]; then
  # The plan's copies are dated, under analysis/; a --file copy is beside the file.
  if [[ -n "$cfile" ]]; then
    src="$issue_dir/$cfile"
    [[ -s "$src" ]] || _refuse no-file
    base="${src%.md}-replaced"
    copies=("$base.md" "$base-"[0-9]*.md)
  else
    src="$plan"
    [[ -s "$src" ]] || _refuse no-plan
    base="$issue_dir/analysis/$(date_tag)-imPlan-replaced"
    copies=("$issue_dir/analysis/"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-imPlan-replaced*.md)
  fi
  if [[ "$mode" == blob ]]; then
    hash="$(git hash-object --no-filters -- "$src")" || _cannot "git hash-object failed on $src"
    printf '%s blob %s\n' "${src##*/}" "$hash"
    exit 0
  fi
  for f in "${copies[@]}"; do
    [[ -f "$f" ]] || continue
    if cmp -s -- "$f" "$src"; then printf '%s\n' "$f"; exit 0; fi
  done
  dest="$base.md" n=2
  while [[ -e "$dest" ]]; do dest="$base-$n.md"; n=$(( n + 1 )); done
  _copy_to "$dest" "$src"
  printf '%s\n' "$dest"
  exit 0
fi

# ---- --clear-comments: the issue's own key, and no run (#751) -------------------

if [[ "$mode" == clear-comments ]]; then
  pend="$(state_ctx_get "$PROJECT" pending_comments_file "$ISSUE")" \
    || _cannot "pending_comments_file of $ISSUE could not be read"
  [[ -z "$pend" ]] || state_ctx_set_many "$PROJECT" "$ISSUE" str pending_comments_file ""
  exit 0
fi

# ---- improve's rounds: every mode below ----------------------------------------

round_scan "$ck" improve || _cannot "$ROUND_ERR_TEXT ($ROUND_ERR_ID)"
R="$ROUND_RUNS"

# _tripped: improve's last run in this block tripped, and no reset but a
# re-draft followed it.
_tripped() { [[ "$ROUND_LAST" == tripped ]] && ! (( ROUND_RESET && ! ROUND_REDRAFT )); }

# _save <allow-redraft>: step 1. Sets SAVED; never called inside $( ).
_save() {
  local today
  today="$(date_tag)"
  _find "run$R"
  if [[ -n "$FOUND" ]]; then SAVED="$FOUND"; return 0; fi
  if (( ! ANY )); then
    SAVED="$issue_dir/analysis/$today-imPlan-run$R.md"
    _copy_to "$SAVED"
    return 0
  fi
  # The run's name holds other bytes, and stays as it is.
  (( $1 )) || _refuse saved-differs
  _find "run$R-redraft"
  if [[ -n "$FOUND" ]]; then SAVED="$FOUND"; return 0; fi
  (( ! ANY )) || _refuse saved-differs
  SAVED="$issue_dir/analysis/$today-imPlan-run$R-redraft.md"
  _copy_to "$SAVED"
}

# ---- --saved: read-only -------------------------------------------------------

if [[ "$mode" == saved ]]; then
  if ! _tripped; then
    printf 'redraft.sh: improve has no tripped run to re-draft in this block\n' >&2
    exit 1
  fi
  if [[ ! -s "$plan" ]]; then
    printf 'redraft.sh: imPlan.md is missing or empty\n' >&2
    exit 1
  fi
  _find "run$R"
  if [[ -z "$FOUND" ]]; then _find "run$R-redraft"; fi
  match="$FOUND"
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

# The re-draft and --save: improve's last run in this block tripped.
_tripped || _refuse no-tripped-run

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
