#!/usr/bin/env bash
# scripts/lib/worktree.sh — an issue's recorded worktree (#944): is one recorded, is it
# live, are two paths the same, where would the default one be, and what to do about a
# dead one. branch.sh, cleanup.sh and resume.sh use it.
#
# Requires the caller to have sourced: config.sh (config_get_project_field), state.sh
# (state_path) and active.sh (state_ctx_get, _active_origin_is, _active_norm_url).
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
# compare by identity (-ef), and that is final; only when one is missing do the normalized
# spellings compare. An empty argument is never the same as anything.
worktree_path_same() {
  [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
  if [ -d "$1" ] && [ -d "$2" ]; then [ "$1" -ef "$2" ]; return; fi
  [ "$(worktree_path_norm "$1")" = "$(worktree_path_norm "$2")" ]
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
  local root src
  if ! root="$(config_get_project_field "$1" worktree_root 2>/dev/null)"; then
    src="$(config_get_project_field "$1" source_dir 2>/dev/null)" && [ -n "$src" ] || return 1
    root="$src-wt"
  fi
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

# _worktree_find <source_dir> <path|branch> <value>: walk `git worktree list` for an entry
# at <value> (path) or on branch <value> (branch). Prints the entry's path. rc 0 found,
# 1 not found, 2 git could not list them.
_worktree_find() {
  local out line at=""
  out="$(worktree_git "$1" worktree list --porcelain 2>/dev/null)" || return 2
  while IFS= read -r line; do
    line="${line%$'\r'}"
    case "$line" in
      "worktree "*)
        at="${line#worktree }"
        if [ "$2" != path ] || ! worktree_path_same "$at" "$3"; then continue; fi ;;
      "branch refs/heads/$3") [ "$2" = branch ] || continue ;;
      *) continue ;;
    esac
    printf '%s\n' "$at"
    return 0
  done <<<"$out"
  return 1
}

# worktree_listed <source_dir> <path>: rc 0 when git lists a worktree at <path>, deleted or
# not; 1 when it does not; 2 when git could not list them.
worktree_listed() { _worktree_find "$1" path "$2" >/dev/null; }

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
# step 8 would then fail on an existing branch or directory.
worktree_dead_remedy() {
  local project="$1" issue="$2" path="$3" state src branch use_wt def
  local listed=0 full=0 held="" first="" restore="" clear="" what
  state="$(state_path "$project")"
  if ! _worktree_path_abs "$path"; then
    printf '%s\n' "record the worktree's absolute path under [context.$issue].worktree_path in $state"
    return 0
  fi
  clear="set [context.$issue].worktree_path = \"\" (and the top-level worktree_path while $issue is the shared active_issue) in $state, and re-run /devagent:branch"
  src="$(config_get_project_field "$project" source_dir 2>/dev/null || true)"
  if [ -z "$src" ]; then
    printf '%s\n' "clear the record: $clear"
    return 0
  fi
  worktree_live "$src" "$path" || true
  branch="$(state_ctx_get "$project" branch "$issue" 2>/dev/null || true)"
  case "$branch" in null|'""') branch="" ;; esac
  use_wt="$(config_get_project_field "$project" use_worktree 2>/dev/null || echo false)"
  def="$(worktree_path_for "$project" "$issue" || true)"
  if [ "$use_wt" = true ] && { [ -n "$branch" ] || _worktree_in_the_way "$def"; }; then clear=""; fi

  case "$WORKTREE_WHY" in
    unlistable)
      restore="git could not list the worktrees of '$src': run git -C '$src' worktree list, fix what it reports, and re-run" ;;
    other)
      restore="it is a git checkout, but its origin and source_dir's differ or cannot be compared: compare git -C '$path' remote get-url origin with git -C '$src' remote get-url origin; if it is this project, make them equal with git -C '$path' remote set-url origin <url> (remote add origin <url> when it has none)" ;;
    *)
      worktree_listed "$src" "$path" || listed=$?
      if _worktree_in_the_way "$path"; then full=1; fi
      what="--detach '$path'"
      if [ -n "$branch" ]; then
        what="'$path' $branch"
        if ! worktree_git "$src" rev-parse --verify --quiet "refs/heads/$branch^{commit}" >/dev/null 2>&1; then
          first="recreate the branch: git -C '$src' branch $branch <remote>/$branch; then "
        fi
        held="$(_worktree_find "$src" branch "$branch" || true)"
        if worktree_path_same "$held" "$path"; then held=""; fi
      fi
      restore="restore the worktree at that path: "
      [ "$full" = 0 ] || restore+="move '$path' aside, then "
      [ -z "$held" ] || restore+="switch '$held' off $branch, then "
      restore+="git -C '$src' worktree add $([ "$listed" != 0 ] || printf -- '-f ')$what"
      # git removes the entry of a missing directory, but not of one left there without .git
      if [ "$listed" = 0 ] && [ -n "$clear" ]; then
        clear="run git -C '$src' worktree remove '$path', then $clear"
        [ ! -e "$path" ] || clear="move '$path' aside, then $clear"
      fi ;;
  esac
  printf '%s\n' "$first$restore${clear:+; or clear the record: $clear}"
}

# _worktree_in_the_way <path>: rc 0 when something other than an empty directory is there,
# so `git worktree add` would refuse the path.
_worktree_in_the_way() {
  [ -n "$1" ] || return 1
  [ -e "$1" ] || [ -L "$1" ] || return 1
  [ ! -d "$1" ] || [ -n "$(ls -A "$1" 2>/dev/null)" ]
}
