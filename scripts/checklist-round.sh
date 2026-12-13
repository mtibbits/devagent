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
# nothing.
# Exits: 0; 2 usage (nothing was read); 1 cannot tell or cannot write (nothing
# was written); 9, 10 and 11 from the trust and quarantine guards.
# It starts no python3 and reads no config of its own.
set -euo pipefail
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
          # A value is never empty, so a value that is set marks its flag as
          # given. The value is the next argument as it stands.
          case "$1" in
            --repo) [[ -z "$repo" ]] || _refuse repeat ;;
            --subject) [[ -z "$subject" ]] || _refuse repeat ;;
            --note) [[ -z "$note" ]] || _refuse repeat ;;
          esac
          [[ $# -ge 2 && -n "$2" ]] || _refuse value
          case "$1" in
            --repo) repo="$2" ;;
            --subject) subject="$2" ;;
            --note) note="$2" ;;
          esac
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
if grants="$(question_grant_total "$issue_dir" "$scope")"; then
  _count_ok "$grants" || _cannot grants "the grant reader did not print a count"
else
  _cannot grants "the grants of the scope could not be read"
fi
allowance=$(( 3 + 10#$grants ))

if [[ "$verb" == status ]]; then
  kind=full
  if [[ "$ROUND_LAST" == tripped ]] && (( ! ROUND_RESET )); then kind=recheck; fi
  line="run=$ROUND_RUNS rounds=$ROUND_TRIPPED allowance=$allowance next_run=$(( ROUND_RUNS + 1 )) kind=$kind"
  case "$scope:$kind" in
    review:recheck|redmr:recheck) line+=" prev_head=$ROUND_LAST_HEAD" ;;
  esac
  printf '%s\n' "$line"
  exit 0
fi

# record is not built yet: nothing is written.
printf 'checklist-round.sh: record is not built yet (%s)\n' "$outcome" >&2
exit 1
