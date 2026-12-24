#!/usr/bin/env bash
# scripts/lib/worktree.sh — an issue's recorded worktree (#944): is one recorded, is it
# live, are two paths the same, where would the default one be, and what to do about a
# dead one. branch.sh, cleanup.sh and resume.sh use it. worktree_stamp (#689) names the
# commit, tree and branch an evidence artifact measured; analyze-shellcheck.sh uses it.
#
# Requires the caller to have sourced: config.sh (config_get_project_field,
# worktree_root_rule), state.sh (state_path) and active.sh (state_ctx_get,
# _active_origin_is, _active_norm_url).
# No lib self-sources its deps — that is the house convention.
#
# Source-only file: do not execute directly.

# worktree_git <path> <git args...>: git in <path>, whatever the caller exported. An
# inherited GIT_DIR or GIT_WORK_TREE overrides `git -C`, and would answer for another tree.
worktree_git() {
  (
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
    dir="$1"; shift
    "${DEVAGENT_GIT:-git}" -C "$dir" "$@"
  )
}

# worktree_path_norm <path>: the string-fallback spelling of the spec's "Path containment"
# paragraph (section 8.1), rules 1-4 in order. hooks/lib/hook-common.sh implements the same
# paragraph for hooks and may not be sourced here; lib_worktree.bats holds the two equal.
worktree_path_norm() {
  local p="${1:-}" re
  p=${p//\\//}                                                       # 1  every \ becomes /
  re='^/([A-Za-z])(/.*)?$'
  [[ $p =~ $re ]] && p="${BASH_REMATCH[1]}:${BASH_REMATCH[2]:-/}"    # 2  /c, /c/... -> c:/...
  re='^([A-Za-z]):(.*)$'
  [[ $p =~ $re ]] && p="${BASH_REMATCH[1],,}:${BASH_REMATCH[2]}"     # 3  fold the drive letter
  re='^[a-z]:/*$'
  if [[ $p =~ $re ]]; then p="${p:0:2}/"                             # 4a a drive root is c:/
  else while [[ $p == */ && $p != / ]]; do p=${p%/}; done; fi        # 4b drop trailing /
  printf '%s\n' "$p"
}

# worktree_path_same <a> <b>: rc 0 when both name one directory. Two existing directories
# compare by identity (-ef), and that is final. When one is missing they are the same when the
# normalized spellings are equal, or when the missing tail is and what exists above it is one
# directory: git lists a deleted worktree by its real path, whatever spelling was recorded.
# An empty argument is never the same as anything.
worktree_path_same() {
  local a="${1:-}" b="${2:-}"
  [ -n "$a" ] && [ -n "$b" ] || return 1
  if [ -d "$a" ] && [ -d "$b" ]; then [ "$a" -ef "$b" ]; return; fi
  if [ "$(worktree_path_norm "$a")" = "$(worktree_path_norm "$b")" ]; then return 0; fi
  while ! { [ -d "$a" ] && [ -d "$b" ]; }; do
    while [[ $a == */ && $a != / ]]; do a=${a%/}; done
    while [[ $b == */ && $b != / ]]; do b=${b%/}; done
    [[ $a == */?* && $b == */?* && ${a##*/} == "${b##*/}" ]] || return 1
    a=${a%/*}/ b=${b%/*}/
  done
  [ "$a" -ef "$b" ]
}

# _worktree_path_abs <path>: rc 0 when the path is absolute (/... or <letter>:/...).
_worktree_path_abs() {
  case "$(worktree_path_norm "${1:-}")" in /*|[a-z]:/*) return 0 ;; esac
  return 1
}

# worktree_path_for <project> <issue>: print the issue's default worktree path,
# <worktree_root>/<lowercased issue id>, worktree_root defaulting to <source_dir>-wt.
# The leaf is the FULL id (#332), so Issue-42 and Issue-Fork-42 stay apart. rc 1 when
# neither key is configured.
worktree_path_for() {
  local root
  root="$(config_get_project_field "$1" worktree_root 2>/dev/null)" \
    || root="$(worktree_root_rule "" "$(config_get_project_field "$1" source_dir 2>/dev/null)")" \
    || return 1
  printf '%s/%s\n' "$root" "$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
}

# worktree_recorded <project> <issue>: print the issue's recorded worktree_path.
#   rc 0  recorded
#   rc 1  not: absent, empty, the literal "" or null, or source_dir itself, which names
#         no separate tree (compared only when absolute, so the cwd never decides)
#   rc 2  the state could not be read
# The issue is always passed on, so the top level answers only for the shared active_issue
# and another issue's path is never returned. stderr is kept (the #879 warning).
worktree_recorded() {
  local wt src
  [ -n "${2:-}" ] || return 1
  wt="$(state_ctx_get "$1" worktree_path "$2")" || return 2
  wt="${wt//$'\r'/}"
  case "$wt" in ''|null|'""') return 1 ;; esac
  if _worktree_path_abs "$wt"; then
    src="$(config_get_project_field "$1" source_dir 2>/dev/null || true)"
    if worktree_path_same "$wt" "$src"; then return 1; fi
  fi
  printf '%s\n' "$wt"
}

# worktree_head_branch <path>: print the branch <path> is on, or nothing when it is
# detached. rc 2 when git could not say. The full ref is stripped by hand: --short prints
# heads/<b> when a tag shares the name.
worktree_head_branch() {
  local ref rc=0
  ref="$(worktree_git "$1" symbolic-ref --quiet HEAD)" || rc=$?
  case "$rc:$ref" in
    0:refs/heads/?*) printf '%s\n' "${ref#refs/heads/}" ;;
    1:) ;;
    *) return 2 ;;
  esac
}

# worktree_stamp <dir>: what an evidence artifact says about the tree it measures (#689).
# Call it ONCE, before the measurement starts. SETTER, so never call it in $( ):
#   WORKTREE_STAMP  the three header lines, with no trailing newline:
#                     head: <full sha>  dirty: yes|no
#                     tree: <pwd -P of dir>
#                     branch: <branch>|(detached)
#   WORKTREE_STAMP_HEAD, _DIRTY, _TREE, _BRANCH  the values alone
# rc 1, with WORKTREE_STAMP empty and WORKTREE_STAMP_WHY set, when git could not say one of
# them: an unread status is never "dirty: no", nor an unread branch "(detached)". It never
# dies. Callers run it left of `||`, where errexit is off, so each step is checked here.
# shellcheck disable=SC2034  # the setter's return channel
worktree_stamp() {
  local dir="$1" changes
  WORKTREE_STAMP="" WORKTREE_STAMP_HEAD="" WORKTREE_STAMP_DIRTY="" WORKTREE_STAMP_TREE=""
  WORKTREE_STAMP_BRANCH="" WORKTREE_STAMP_WHY=""
  WORKTREE_STAMP_TREE="$(CDPATH='' cd -- "$dir" 2>/dev/null && pwd -P)" \
    || { WORKTREE_STAMP_WHY="it cannot be entered"; return 1; }
  WORKTREE_STAMP_HEAD="$(worktree_git "$dir" rev-parse --verify --quiet 'HEAD^{commit}')" \
    || { WORKTREE_STAMP_WHY="its HEAD names no commit"; return 1; }
  WORKTREE_STAMP_BRANCH="$(worktree_head_branch "$dir")" \
    || { WORKTREE_STAMP_WHY="git could not say which branch it is on"; return 1; }
  [ -n "$WORKTREE_STAMP_BRANCH" ] || WORKTREE_STAMP_BRANCH="(detached)"
  changes="$(worktree_git "$dir" status --porcelain)" \
    || { WORKTREE_STAMP_WHY="git status failed in it"; return 1; }
  if [ -n "$changes" ]; then WORKTREE_STAMP_DIRTY=yes; else WORKTREE_STAMP_DIRTY=no; fi
  WORKTREE_STAMP="head: $WORKTREE_STAMP_HEAD  dirty: $WORKTREE_STAMP_DIRTY
tree: $WORKTREE_STAMP_TREE
branch: $WORKTREE_STAMP_BRANCH"
}

# worktree_listed <source_dir> <path>: rc 0 when git lists a worktree at <path>, deleted or
# not; 1 when it does not; 2 when git could not list them.
worktree_listed() {
  local out line
  out="$(worktree_git "$1" worktree list --porcelain 2>/dev/null)" || return 2
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ $line == "worktree "* ]] || continue
    if worktree_path_same "${line#worktree }" "$2"; then return 0; fi
  done <<<"$out"
  return 1
}

# worktree_free_branch <tree> <branch> <path>: print the step that must come before <path>
# can check <branch> out, "<step>, then ", or nothing when no other worktree is on it.
worktree_free_branch() {
  local held
  held="$(worktree_git "$1" for-each-ref --format='%(worktreepath)' "refs/heads/$2" 2>/dev/null || true)"
  if [ -z "$held" ] || worktree_path_same "$held" "$3"; then return 0; fi
  if [ -d "$held" ]; then printf '%s' "switch '$held' off $2, then "
  else printf '%s' "run git -C '$1' worktree remove '$held', then "; fi
}

# worktree_live <source_dir> <path>: rc 0 when <path> is the top of a usable tree of this
# project. SETTER, so never call it in $( ):
#   WORKTREE_KIND  linked (git lists it) | clone (a separate clone) | "" when not live
#   WORKTREE_WHY   "" when live, else relative | missing (no checkout has its top there) |
#                  other (a checkout not recognised as this project) | unlistable
# `--is-inside-work-tree` alone is not enough: it succeeds on an empty leftover directory
# inside another repository. Which separate clones count is active_guard_tree's clause 2, in
# its order; where that guard cannot decide it proceeds, and here the answer is "not live".
worktree_live() {
  local src="$1" path="$2" top rc=0 o_path o_src u_path u_src
  # shellcheck disable=SC2034  # both are the return channel
  WORKTREE_KIND="" WORKTREE_WHY=relative
  _worktree_path_abs "$path" || return 1
  WORKTREE_WHY=missing
  top="$(worktree_git "$path" rev-parse --show-toplevel 2>/dev/null)" || return 1
  [ -n "$top" ] && [ "$top" -ef "$path" ] || return 1
  worktree_listed "$src" "$path" || rc=$?
  case "$rc" in
    0) WORKTREE_KIND=linked WORKTREE_WHY=""; return 0 ;;
    1) ;;
    *) WORKTREE_WHY=unlistable; return 1 ;;
  esac
  WORKTREE_WHY=other
  o_path="$(worktree_git "$path" remote get-url origin 2>/dev/null || true)"
  o_src="$(worktree_git "$src" remote get-url origin 2>/dev/null || true)"
  if ! _active_origin_is "$path" "$o_path" "$src" && ! _active_origin_is "$src" "$o_src" "$path"; then
    u_path="$(_active_norm_url "$o_path")"
    u_src="$(_active_norm_url "$o_src")"
    [ -n "$u_path" ] && [ "$u_path" = "$u_src" ] || return 1
  fi
  # shellcheck disable=SC2034
  WORKTREE_KIND=clone WORKTREE_WHY=""
}

# worktree_dead_remedy <project> <issue> <path>: print, on one line, what the operator can
# do about a recorded path that is not live. It prints only what works in the state it
# finds (operator, #944): git refuses to add a worktree over other files, on a branch in
# use, or (without -f) at a path it still lists; and clearing the record is no way out when
# step 8 would then fail on an existing branch or directory, or on a recorded one that is gone.
worktree_dead_remedy() {
  local project="$1" issue="$2" path="$3" state src branch="" use_wt def why listed=0 rc=0
  local gone=false clearable=true restore="" what before="" reset
  state="$(state_path "$project")"
  if ! _worktree_path_abs "$path"; then
    printf '%s\n' "record the worktree's absolute path under [context.$issue].worktree_path in $state"
    return 0
  fi
  reset="set [context.$issue].worktree_path = \"\" (and the top-level worktree_path while $issue is the shared active_issue) in $state"
  src="$(config_get_project_field "$project" source_dir 2>/dev/null || true)"
  if [ -z "$src" ]; then
    printf '%s\n' "clear the record: $reset, and re-run /devagent:branch"
    return 0
  fi
  worktree_live "$src" "$path" || true
  why="$WORKTREE_WHY"
  worktree_listed "$src" "$path" || listed=$?
  if [ "$listed" -eq 2 ]; then why=unlistable
  elif [ "$why" = missing ] && _worktree_inside_checkout "$path"; then why=inside; fi

  branch="$(state_ctx_get "$project" branch "$issue" 2>/dev/null || true)"
  case "$branch" in null|'""') branch="" ;; esac
  if [ -n "$branch" ]; then
    worktree_git "$src" rev-parse --verify --quiet "refs/heads/$branch^{commit}" >/dev/null 2>&1 || rc=$?
    [ "$rc" -ne 1 ] || gone=true
  fi
  use_wt="$(config_get_project_field "$project" use_worktree 2>/dev/null || echo false)"
  if [ "$use_wt" = true ]; then
    def="$(worktree_path_for "$project" "$issue" || true)"
    if [ -n "$branch" ] && [ "$gone" = false ]; then clearable=false; fi
    if _worktree_in_the_way "$def"; then clearable=false; fi
  fi

  case "$why" in
    unlistable)
      clearable=false
      restore="git could not list the worktrees of '$src': run git -C '$src' worktree list, fix what it reports, and re-run" ;;
    other)
      restore="it is a git checkout, but its origin and source_dir's differ or cannot be compared: compare git -C '$path' remote get-url origin with git -C '$src' remote get-url origin; if it is this project, make them equal with git -C '$path' remote set-url origin <url> (remote add origin <url> when it has none)" ;;
    inside)
      restore="it is a directory inside the checkout '$(worktree_git "$path" rev-parse --show-toplevel)', not a worktree: record the right absolute path under [context.$issue].worktree_path in $state" ;;
    *)
      what="--detach '$path'"
      if [ -n "$branch" ]; then what="'$path' $branch"; fi
      if [ "$gone" = true ]; then
        restore="recreate the branch: git -C '$src' branch $branch <remote>/$branch; then "
      fi
      restore+="restore the worktree at that path: "
      if _worktree_in_the_way "$path"; then restore+="move '$path' aside, then "; fi
      if [ -n "$branch" ]; then restore+="$(worktree_free_branch "$src" "$branch" "$path")"; fi
      restore+="git -C '$src' worktree add "
      if [ "$listed" -eq 0 ]; then
        restore+="-f "
        # git removes the entry of a missing directory, but not of one left there without .git
        if [ -e "$path" ]; then before="move '$path' aside, then "; fi
        before+="run git -C '$src' worktree remove '$path', then "
      fi
      restore+="$what" ;;
  esac
  if [ "$clearable" = true ]; then
    restore+="; or "
    if [ "$gone" = true ]; then
      restore+="to give up the commits of $branch, "
      reset+=" and [context.$issue].branch = \"\" there too (do not delete the key)"
    fi
    restore+="clear the record: $before$reset, and re-run /devagent:branch"
  fi
  printf '%s\n' "$restore"
}

# _worktree_inside_checkout <path>: rc 0 when <path> is a directory that holds files some
# checkout tracks: part of that checkout, and not a leftover to move aside.
_worktree_inside_checkout() {
  [ -d "$1" ] && worktree_git "$1" ls-files --error-unmatch . >/dev/null 2>&1
}

# _worktree_in_the_way <path>: rc 0 when something other than an empty directory is there,
# so `git worktree add` would refuse the path.
_worktree_in_the_way() {
  [ -n "$1" ] || return 1
  [ -e "$1" ] || [ -L "$1" ] || return 1
  [ ! -d "$1" ] || [ -n "$(ls -A "$1" 2>/dev/null)" ]
}
