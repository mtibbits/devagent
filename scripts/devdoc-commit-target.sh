#!/usr/bin/env bash
# scripts/devdoc-commit-target.sh (#1388): commit the devDoc items nobody is editing, on
# this machine. Made to be called by a program: every choice is an argument, and the
# answer is one JSON record per line (spec §3.3). It never pushes and calls no machine.
#
#   usage: devdoc-commit-target.sh v1 <list|commit> <quiet-minutes> <seconds>
#            [--item <name>]... | [--hold <name>]...
#          devdoc-commit-target.sh gate <project>      (internal, one trust check)
#
# Exit status: 0 done, 3 incomplete, 1 failed. The last record says the same; an answer
# with no `end` or `failed` record was cut off. What an item is, what holds it and the
# result are in scripts/lib/devdoc_commit.py.
set -uo pipefail
# The caller's stdin can be a program (ssh), and no git call here may ask a question.
exec </dev/null
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_CEILING_DIRECTORIES CDPATH \
  GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
# A reader that went away: status 1, not death by signal. A handler, since children keep an
# ignored signal and drop a handler.
trap 'exit 1' PIPE
# devdoc_commit_paths asks git status what there is to commit: a user's
# status.showUntrackedFiles=no would hide every new file from it. The caller's entries stay.
[[ "${GIT_CONFIG_COUNT:-}" =~ ^[0-9]{1,4}$ ]] || GIT_CONFIG_COUNT=0
GIT_CONFIG_COUNT=$(( 10#$GIT_CONFIG_COUNT ))
export "GIT_CONFIG_KEY_$GIT_CONFIG_COUNT=status.showUntrackedFiles" "GIT_CONFIG_VALUE_$GIT_CONFIG_COUNT=all"
export GIT_CONFIG_COUNT=$(( GIT_CONFIG_COUNT + 1 ))
ENDED="" D=""

# _fail <why> <text>: the failed record and exit 1. Both are fixed texts, never data.
_fail() {
  ENDED=1
  printf '{"v":1,"type":"failed","why":"%s","text":"%s"}\n' "$1" "$2"
  exit 1
}
_on_exit() {
  [[ -z "$D" ]] || rm -rf "${D:?}"
  [[ -n "$ENDED" ]] || _fail crash "the run stopped early; some items may have been committed"
}
trap _on_exit EXIT

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
for lib in paths io config state permission trust devdoc-repo; do
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/$lib.sh" || exit 1
done

if [[ "${1:-}" == gate ]]; then
  ENDED=1
  # At column 0, where trust-entry.bats looks for it.
trust_entry_check "devdoc-commit-target" "${2:-}"
  permission_value "${2:-}" commit_devdoc
  exit 0
fi

# --- the arguments ----------------------------------------------------------
# _number <word>: in the C locale, since elsewhere [0-9] takes digits bash cannot count with.
_number() { local LC_ALL=C; [[ "$1" =~ ^[1-9][0-9]*$ ]]; }
[[ "${1:-}" == v1 ]] || _fail protocol "this devagent answers version v1 only"
[[ "${2:-}" == list || "${2:-}" == commit ]] || _fail usage "the second argument must be list or commit"
_number "${3:-}" || _fail usage "the quiet time must be a whole number of minutes from 1 up"
_number "${4:-}" || _fail usage "the time limit must be a whole number of seconds from 1 up"
mode="$2" quiet="$3" secs="$4"
# Past nine digits both mean "never", and bash arithmetic would wrap.
(( ${#quiet} < 10 )) || quiet=999999999
(( ${#secs} < 10 )) || secs=999999999
shift 4
items=() holds=()
while (( $# )); do
  case "$1" in
    --item|--hold) [[ -n "${2:-}" ]] || _fail usage "--item and --hold need a name" ;;
    *) _fail usage "unexpected argument after the time limit" ;;
  esac
  if [[ "$1" == --item ]]; then items+=("$2"); else holds+=("$2"); fi
  shift 2
done
(( ${#items[@]} == 0 || ${#holds[@]} == 0 )) || _fail usage "--item and --hold exclude each other"
[[ "$mode" == commit ]] || (( ${#items[@]} + ${#holds[@]} == 0 )) || _fail usage "a listing takes no names"

command -v python3 >/dev/null || _fail crash "python3 was not found"
bounded_now_us
END_US=$(( BOUNDED_NOW_US + secs * 1000000 ))
# _left: LEFT is the whole seconds left; rc 1 when the limit has passed.
_left() { bounded_now_us; LEFT=$(( (END_US - BOUNDED_NOW_US) / 1000000 )); (( END_US > BOUNDED_NOW_US )); }

cfg="$(config_path)"
[[ -f "$cfg" ]] || _fail config "there is no config.toml"
_config_toml validate "$cfg" >/dev/null 2>&1 || _fail config "config.toml cannot be read or is not valid TOML"
config_prime_all
D="$(mktemp -d)" || exit 1
_rules() { local word="$1"; shift; python3 -I "$PLUGIN_ROOT/scripts/lib/devdoc_commit.py" "$word" "$D" "$@"; }
_words() { (( $# == 0 )) || printf '%s\0' "$@"; }
_words ${items[@]+"${items[@]}"} > "$D/items" || exit 1
_words ${holds[@]+"${holds[@]}"} > "$D/holds" || exit 1
: > "$D/log"
# An answer nobody can read commits nothing: every record's status is tested.
printf '{"v":1,"type":"begin","action":"devdoc-commit","mode":"%s","quiet":%d}\n' "$mode" "$quiet" || exit 1
_note() { printf '%s\0%s' "$2" "$3" | _rules note "$1" || exit 1; }

# --- the repositories -------------------------------------------------------
# TOPS: each repository that holds a devdoc_dir. COMMON: its git common dir, empty when git
# cannot read it. OPEN: not every project there is switched off. PASSED: one may commit.
# PROJ: its projects, as judge reads them (US between fields, RS after a row). SRC: the
# default branches, by source common dir.
declare -A COMMON=() OPEN=() PASSED=() PROJ=() SRC=()
TOPS=()
trust_locate_host; policy=$TRUST_HOST
# _place <dir>: TOP and REL for a devdoc_dir; rc 1 outside git, rc 2 when git cannot read
# the repository (TOP is then the folder that holds the .git entry).
_place() {
  local d="$1" rest="" rc=0
  while [[ ! ( -d "$d" && -x "$d" ) && "$d" == */* ]]; do rest="/${d##*/}$rest"; d="${d%/*}"; done
  GIT_AT="$(devdoc_in_git "${d:-/}")" || rc=$?
  if (( rc == 0 )) && TOP="$(devdoc_repo_top "$d")" && REL="$(devdoc_rel "$TOP" "$d")"; then
    REL="$REL$rest"; REL="${REL#./}"
    return 0
  fi
  (( rc != 1 )) || return 1
  d="$(cd "$d" && pwd -P)" || return 1
  while [[ ! -e "$d/.git" && "$d" == */* ]]; do d="${d%/*}"; done
  TOP="$d" REL="" GIT_AT=""
  return 2
}
# Lists are read whole before a loop starts, so no child in it can read the rest of one.
mapfile -t projects < <(config_list_projects)
for p in ${projects[@]+"${projects[@]}"}; do
  [[ -n "$p" ]] || continue
  if src="$(config_get_project_field "$p" source_dir 2>/dev/null)" && src="$(devdoc_in_git "$src")"; then
    base="$(config_get_project_field "$p" default_baseline 2>/dev/null)"; base="${base#*/}"; base="${base:-main}"
    [[ "${SRC[$src]:-}" == *" $base "* ]] || SRC[$src]+=" $base "
  fi
  dd="$(config_get_project_field "$p" devdoc_dir 2>/dev/null)" && [[ -n "$dd" ]] || continue
  _place "$dd" || (( $? == 2 )) || continue
  why="" text=""
  rc=0
  if (( policy )); then         # the policy's own value counts, so its check gives it
    _left || LEFT=0
    allow="$(timeout "$(( LEFT > 0 ? LEFT : 1 ))" bash "$0" gate "$p" 2>/dev/null)" || rc=$?
  else allow="$(permission_value "$p" commit_devdoc)"; fi
  case "$rc" in
    0) [[ "$allow" == true ]] || why=off text="commit_devdoc is not true for $p" ;;
    10) why=trust text="the trust check of $p could not run" ;;
    124) why=trust text="the trust check of $p did not finish in time" ;;
    *) why=trust text="the trust check refused $p (exit $rc)" ;;
  esac
  PROJ[$TOP]+="$REL"$'\x1f'"$p"$'\x1f'"$why"$'\x1f'"$text"$'\x1e'
  # A devdoc_dir that is not there yet brings no repository in, but keeps its own rules.
  [[ -d "$dd" ]] || continue
  [[ -n "${COMMON[$TOP]+x}" ]] || TOPS+=("$TOP")
  COMMON[$TOP]="$GIT_AT"
  [[ "$why" == off ]] || OPEN[$TOP]=1
  [[ -n "$why" ]] || PASSED[$TOP]=1
done

# _inspect <repo index> <dir> [<pathspec>...]: the state, the changes and the verdicts of
# one repository, into <dir>. rc 1: git failed (<dir>/errors); rc 2: the rules failed.
_inspect() {
  local top="${TOPS[$1]}" d="$2" label="" state="" branch="" br="" bases rel loose="" loosetext=""
  shift 2
  mkdir -p "$d" || return 2
  # From the configured repositories alone, never from what else has changed.
  (( ${#TOPS[@]} < 2 )) || label="$top//"
  # An item of no project needs one project there that may commit.
  if [[ -z "${OPEN[$top]:-}" ]]; then loose=off loosetext="commit_devdoc is not true for any project there"
  elif [[ -z "${PASSED[$top]:-}" ]]; then loose=trust loosetext="no project there passed the trust check"; fi
  br="$(devdoc_git_ro -C "$top" symbolic-ref -q HEAD)" || state="the devDoc is not on a branch"
  if devdoc_mid_operation "$top"; then state="the devDoc is mid-$DEVDOC_MID_OP"; fi
  bases="${SRC[${COMMON[$top]}]:-}"
  if [[ -n "$bases" ]]; then        # it holds a source too: only the devdoc_dirs count
    br="${br#refs/heads/}"
    if [[ -n "$br" && "$bases" != *" $br "* ]]; then
      bases="${bases# }"; bases="${bases% }"
      branch="$br is checked out, not ${bases//  / or }"
    fi
    if (( $# == 0 )); then
      while IFS=$'\x1f' read -r -d $'\x1e' rel _; do
        if [[ "$rel" == . ]]; then set -- "$@" ":(top)"; else set -- "$@" ":(top,literal)$rel"; fi
      done < <(printf '%s' "${PROJ[$top]}")
    fi
  fi
  _words "label=$label" "quiet=$quiet" "state=$state" "branch=$branch" \
    "loose=$loose" "loosetext=$loosetext" > "$d/repo"
  printf '%s' "${PROJ[$top]}" | tr '\037\036' '\0\0' > "$d/projects"
  LC_ALL=C devdoc_git_ro -C "$top" status --porcelain -z --untracked-files=all --no-renames \
    --ignore-submodules=none -- "$@" > "$d/status" 2> "$d/errors" || return 1
  devdoc_git_ro -C "$top" ls-files -z -- "$@" > "$d/files" 2>> "$d/errors" || return 1
  ( cd "$top" && _rules judge "$d" ) && [[ -e "$d/unseen" ]] || return 2    # its last file
}

# --- the scan: every repository before the first commit ----------------------
dirs=()
for k in "${!TOPS[@]}"; do
  top="${TOPS[$k]}" d="$D/$k"
  if [[ -z "${OPEN[$top]:-}" ]]; then
    _note off "$top" "no project there has commit_devdoc = true"
    # Only an item the caller names is looked up there, to give its reason.
    [[ -s "$D/items" || -s "$D/holds" ]] || continue
  fi
  rc=1
  [[ -z "${COMMON[$top]}" ]] || { rc=0; _inspect "$k" "$d" || rc=$?; }
  case "$rc" in
    0) dirs+=("$d") ;;
    1) [[ -z "${OPEN[$top]:-}" ]] || _note bad-repo "$top" "git cannot read this repository: $(head -n 1 "$d/errors" 2>/dev/null)" ;;
    *) exit 1 ;;
  esac
  [[ "$rc" == 0 && -n "${OPEN[$top]:-}" ]] || continue
  while IFS= read -r -d '' line; do _note unseen "$top" "items may be missing: $line"; done < "$d/unseen"
done
_rules names ${dirs[@]+"${dirs[@]}"} || { (( $? != 4 )) || ENDED=1; exit 1; }   # 4: refused, and said so

# --- the items --------------------------------------------------------------
# _commit_one <repo index> <i>: one due item, judged again under the lock.
_commit_one() {
  local k="$1" i="$2" top="${TOPS[$1]}" d="$D/$1" n="$D/$1.$2" rc=0 wait="$lock_wait" scope=() still
  mapfile -d '' scope < "$d/scope.$i"
  (( LEFT >= wait )) || wait="$LEFT"
  (
    trap devdoc_lock_release EXIT
    trap 'exit 11' PIPE               # a subshell drops the handler set above
    mkdir -p "$n" || exit 9
    DEVAGENT_DEVDOC_LOCK_TIMEOUT="$wait" devdoc_lock_acquire "$top" - "the devDoc commit" || rc=$?
    (( rc != 1 )) || exit 5
    (( rc == 0 )) || { echo "git cannot say where the devDoc lock is" > "$n/why"; exit 9; }
    _inspect "$k" "$n" "${scope[@]}" || exit $(( $? == 1 ? 6 : 10 ))
    if [[ ! -s "$n/names" ]]; then      # another session committed it, or the scope missed it
      still="$(GIT_OPTIONAL_LOCKS=0 xargs -0 "$DEVAGENT_GIT" --literal-pathspecs -C "$top" \
        status --porcelain -- < "$d/paths.$i")" || exit 6
      [[ -n "$still" ]] || exit 7
      echo "it is still changed, but git did not find it under the lock" > "$n/why"
      exit 9
    fi
    [[ -s "$n/due" ]] || exit 8
    mapfile -d '' specs < "$n/specs.0"
    IFS= read -r -d '' subject < "$n/subject.0"
    # git add refuses a path that is staged as deleted; the commit needs no add for it.
    flags=(--as-devagent); [[ ! -e "$n/tracked.0" ]] || flags+=(--no-add)
    devdoc_commit_paths "$top" "${flags[@]}" -q -m "$subject" -- "${specs[@]}" >&2 && exit 0
    printf '%s' "$DEVDOC_COMMIT_WHY" > "$n/why"
    exit 9
  ) || rc=$?
  case "$rc" in
    0) _rules show "$n" 0 committed ;;
    5) lock_wait=0; _rules show "$d" "$i" held lock <<<"the devDoc lock is held by another run" ;;
    7) [[ ! -s "$D/items" ]] || _rules show "$d" "$i" held unknown <<<"no changed item has that name" ;;
    8) _rules show "$n" 0 held ;;
    10|11) exit 1 ;;    # the rules failed, or a reader went away: as in the scan
    *) { cat "$n/why" 2>/dev/null || echo "git could not read it under the lock"; } | _rules show "$d" "$i" held failed ;;
  esac || exit 1
}
_flight() {   # <repo dir> <i>: `flight` or `quiet`, for a listing
  local units=() u p
  mapfile -d '' units < "$1/units.$2"
  for (( u = 0; u + 1 < ${#units[@]}; u += 2 )); do
    p="${units[u]}"
    if _devdoc_unit_in_flight "$p" "$(config_get_project_field "$p" devdoc_dir)" "${units[u+1]}"; then echo flight; return; fi
  done
  echo quiet
}
late="the time limit passed"
for d in ${dirs[@]+"${dirs[@]}"}; do
  lock_wait=""; _devdoc_knob DEVAGENT_DEVDOC_LOCK_TIMEOUT 10 seconds lock_wait
  lists=("$d/due")
  if [[ "$mode" == commit ]]; then _rules held "$d" || exit 1; else lists+=("$d/held"); fi
  mapfile -d '' todo < <(cat "${lists[@]}")
  for i in ${todo[@]+"${todo[@]}"}; do
    if ! _left; then _rules show "$d" "$i" held time <<<"$late" || exit 1
    elif [[ "$mode" == commit ]]; then _commit_one "${d##*/}" "$i"
    else _rules show "$d" "$i" "$(_flight "$d" "$i")" || exit 1; fi
  done
done
rc=0; _rules end "$mode" || rc=$?
case "$rc" in 0|3) ENDED=1; exit "$rc" ;; *) exit 1 ;; esac
