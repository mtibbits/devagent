#!/usr/bin/env bash
# scripts/checklist-round.sh — #1297: the round counter of the fix-and-recheck
# loops (spec §5.2, "Round entries"). For one of the scopes improve, review,
# redmr and split it says how many runs and rounds an issue has had, how many
# rounds it is allowed, and whether the next run is a full check or a
# re-check:
#   checklist-round.sh <issue-dir> <scope> status
#   checklist-round.sh <issue-dir> <scope> record (--tripped | --clean) [--repo <dir>] [--subject <sha256>] [--note <text>]
# `status` prints `run=R rounds=N allowance=A next_run=R+1 kind=full|recheck`,
# then ` prev_head=<commit>` before a review or redmr re-check, and writes
# nothing. `record` appends one `round` line to the checklist's `## Log`
# through log_append and prints `run=R rounds=N allowance=A`; N includes this
# run when it tripped. The subject of the run is computed here for improve
# (the plan), review and redmr (the tree at --repo, whose line also carries
# the commit); split's caller passes it.
# Exits: 0; 3 the cap (record: the run tripped and N >= A); 4 no change
# (record: the run tripped and its subject is the scope's previous tripped
# subject; it wins over the cap); 2 usage (nothing was read); 1 cannot tell or
# cannot write (nothing was written); 9, 10 and 11 from the trust and
# quarantine guards. The cap and no change are outcomes of a run that was
# recorded; every other non-zero exit wrote nothing. Once the line is written
# the exit is 0, 3 or 4, even when stdout cannot be written.
# With no trust policy it starts no python3 (the trust guard reads a policy
# with one), and it reads no config of its own.
set -euo pipefail
# --repo alone names the tree: an exported GIT_DIR overrides `git -C`. And no
# ceiling: one at the root would hide the devdoc's repository from a call made
# inside it, and the devdoc's records would stay in the subject.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CEILING_DIRECTORIES
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
source "$PLUGIN_ROOT/scripts/lib/io.sh"
source "$PLUGIN_ROOT/scripts/lib/config.sh"
source "$PLUGIN_ROOT/scripts/lib/state.sh"
source "$PLUGIN_ROOT/scripts/lib/active.sh"
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
source "$PLUGIN_ROOT/scripts/lib/log.sh"
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"
source "$PLUGIN_ROOT/scripts/lib/round.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"

# The usage rules, by the id a refusal names. A rule never repeats an argument.
declare -A ROUND_RULE=(
  [args]='an issue directory, a scope and a verb are required'
  [scope]='the scope is one of improve, review, redmr and split'
  [verb]='the verb is status or record'
  [status-args]='status takes no further argument'
  [flag]='record takes the flags --tripped, --clean, --repo, --subject and --note, each a word of its own'
  [repeat]='a flag is given once'
  [value]='--repo, --subject and --note each take a value that is not empty'
  [outcome]='record takes exactly one of --tripped and --clean'
  [subject-scope]='--subject is for split only: the subject of improve, review and redmr is computed here'
  [subject-form]='split takes --subject <sha256>: 64 lower-case hex digits'
  [repo-required]='review and redmr take --repo <dir>'
  [repo-scope]='--repo is for review and redmr only'
  [note]='a note is 1 to 80 bytes, holds no semicolon and no control character, is not blank, is not the word unchanged and does not start with the word head and a space'
)

# _refuse <id>: the refusal line, then the interface, exit 2. Nothing was read.
_refuse() {
  printf 'checklist-round.sh: refused (%s): %s\n' "$1" "${ROUND_RULE[$1]}" >&2
  printf '%s\n' \
    'usage: checklist-round.sh <issue-dir> <scope> status' \
    '       checklist-round.sh <issue-dir> <scope> record (--tripped | --clean) [--repo <dir>] [--subject <sha256>] [--note <text>]' >&2
  exit 2
}

# _cannot <id> <detail>: a read that failed, exit 1. Nothing was written, and a
# caller shows this line and stops: it is never a hold.
_cannot() {
  printf 'checklist-round.sh: cannot tell (%s): %s\n' "$1" "$2" >&2
  exit 1
}

# _count_ok <text>: 0 iff <text> is a count that is safe in arithmetic.
_count_ok() {
  local LC_ALL=C
  [[ "${1-}" =~ ^[0-9]{1,6}$ ]]
}

# ---- usage: every check here comes before the guards and reads nothing -------

[[ $# -ge 3 && -n "$1" ]] || _refuse args
issue_dir="$1" scope="$2" verb="$3"
shift 3
[[ "$scope" =~ ^($ROUND_SCOPES)$ ]] || _refuse scope

outcome="" repo="" subject="" note=""
case "$verb" in
  status)
    [[ $# -eq 0 ]] || _refuse status-args
    ;;
  record)
    tripped=0 clean=0
    while (( $# > 0 )); do
      case "$1" in
        --tripped)
          (( ! tripped )) || _refuse repeat
          tripped=1
          shift
          ;;
        --clean)
          (( ! clean )) || _refuse repeat
          clean=1
          shift
          ;;
        --repo|--subject|--note)
          # Each flag's variable has the flag's name. A value is never empty,
          # so a value that is set marks its flag as given. The value is the
          # next argument as it stands.
          var="${1#--}"
          [[ -z "${!var}" ]] || _refuse repeat
          [[ $# -ge 2 && -n "$2" ]] || _refuse value
          printf -v "$var" '%s' "$2"
          shift 2
          ;;
        *) _refuse flag ;;
      esac
    done
    (( tripped + clean == 1 )) || _refuse outcome
    outcome=clean
    if (( tripped )); then outcome=tripped; fi
    if [[ "$scope" == split ]]; then
      round_subject_ok "$subject" || _refuse subject-form
    else
      [[ -z "$subject" ]] || _refuse subject-scope
    fi
    case "$scope" in
      review|redmr) [[ -n "$repo" ]] || _refuse repo-required ;;
      *) [[ -z "$repo" ]] || _refuse repo-scope ;;
    esac
    [[ -z "$note" ]] || round_note_ok "$note" || _refuse note
    ;;
  *) _refuse verb ;;
esac

# ---- the guards, then the first read ------------------------------------------

trust_entry_check_devdoc "checklist-round" "$(dirname -- "$issue_dir")"
quarantine_guard_dir "checklist-round" "$issue_dir"

round_scan "$issue_dir/checklist.md" "$scope" || _cannot "$ROUND_ERR_ID" "$ROUND_ERR_TEXT"

# The allowance is 3 plus the scope's grants, read through the one grant
# reader and never a regex here. Its status is captured, and its output is a
# count before it reaches arithmetic.
if ! grants="$(question_grant_total "$issue_dir" "$scope")" || ! _count_ok "$grants"; then
  _cannot grants "the grants of the scope could not be read"
fi
allowance=$(( 3 + 10#$grants ))

if [[ "$verb" == status ]]; then
  kind=full
  if [[ "$ROUND_LAST" == tripped ]] && (( ! ROUND_RESET )); then kind=recheck; fi
  line="run=$ROUND_RUNS rounds=$ROUND_TRIPPED allowance=$allowance next_run=$(( ROUND_RUNS + 1 )) kind=$kind"
  # The scan gives a head for a review or redmr line and for no other.
  if [[ "$kind" == recheck && -n "$ROUND_LAST_HEAD" ]]; then line+=" prev_head=$ROUND_LAST_HEAD"; fi
  printf '%s\n' "$line"
  exit 0
fi

# ---- record: every failure above and below exits before the line is written --

# The subject. split's is the caller's, checked with the arguments; the others
# are computed here. A review or redmr run also records the commit it ran at.
head=""
case "$scope" in
  split) ;;
  improve)
    round_subject_plan "$issue_dir/imPlan.md" || _cannot "$ROUND_ERR_ID" "$ROUND_ERR_TEXT"
    subject="$ROUND_SUBJECT"
    ;;
  *)
    # The devdoc is the parent of the directory <issue-dir> names, with
    # symbolic links resolved. dirname reads the spelling: it takes `.` and
    # `<dir>/.` for their own parent, and a link's parent for the directory's.
    # A parent that cannot be named is an empty devdoc, which is no-tree.
    devdoc="$(CDPATH=''; cd -P -- "$issue_dir/.." 2>/dev/null && pwd -P)" || devdoc=""
    round_subject_tree "$repo" "$devdoc" || _cannot "$ROUND_ERR_ID" "$ROUND_ERR_TEXT"
    subject="$ROUND_SUBJECT" head="$ROUND_HEAD"
    ;;
esac

# A run is this call; a round is a run that tripped. N is recounted from the
# Log, never taken from a line. No change: a tripped run whose subject is the
# subject of the scope's previous tripped run.
run=$(( ROUND_RUNS + 1 ))
rounds=$ROUND_TRIPPED
unchanged=0
if [[ "$outcome" == tripped ]]; then
  rounds=$(( rounds + 1 ))
  if [[ -n "$ROUND_PREV_SUBJECT" && "$subject" == "$ROUND_PREV_SUBJECT" ]]; then unchanged=1; fi
fi

msg="$scope run $run; $outcome; rounds $rounds/$allowance; subject $subject"
if [[ -n "$note" ]]; then msg+="; $note"; fi
if (( unchanged )); then msg+="; unchanged"; fi
if [[ -n "$head" ]]; then msg+="; head $head"; fi

# Called bare: under `||` or `if` a failure inside log_append would not stop it.
log_append "$issue_dir" round "$msg"
# The run is recorded, and from here the exit says so. A stdout that cannot be
# written (a reader that has gone, a full disk) loses this line and nothing
# else: an exit 1 would tell the caller that nothing was written.
trap '' PIPE
printf 'run=%s rounds=%s allowance=%s\n' "$run" "$rounds" "$allowance" 2> /dev/null || true

# No change wins over the cap.
rc=0
if (( unchanged )); then
  rc=4
elif [[ "$outcome" == tripped ]] && (( rounds >= allowance )); then
  rc=3
fi
exit "$rc"
