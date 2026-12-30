#!/usr/bin/env bash
# scripts/lib/depends.sh — dependency CRUD, cycle detection, ship pre-flight, and
# whether an issue's dependencies are satisfied (depends_decide, #1092).
# Storage: <state_dir>/<project>.depends.toml with one table per dependent issue:
#   [Issue-100]
#   depends_on = ["Issue-101", "Issue-102"]
#
# Plain-text TOML is used (not Python tomllib write) so the file stays git/diff
# friendly and editable by hand. We parse with awk to avoid a Python dep.
#
# #78: self-source paths/io/config (DEVAGENT_ROOT from BASH_SOURCE, the #81
# template_resolve.sh precedent) so this lib's path resolver works no matter how
# the caller is wired: scripts/depends.sh sources this file first, and without this
# `config_get_project_field`/`die` would be undefined and devdoc resolution would
# silently fall back to $HOME/devdoc (Catalog B2 = A1). All three are safe to
# source multiple times.
: "${DEVAGENT_ROOT:=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/config.sh"

# #80: default the state dir in the lib (only ship.sh exported it, so the
# /devagent:depends entry — set -u — hit an unbound variable: list reported a
# false "(no dependencies)" and add crashed on `mkdir -p ""`). Uses devagent_home
# (from the self-sourced paths.sh), which honors DA_HOME — not a hardcoded $HOME
# (cf. #83) — and matches ship.sh's own value, so it is idempotent when set.
: "${DEVAGENT_STATE_DIR:=$(devagent_home)/state}"

depends_state_file() {
  printf '%s/%s.depends.toml\n' "${DEVAGENT_STATE_DIR}" "$1"
}

# depends_list <project> <issue> → prints space-separated dependencies (may be empty)
depends_list() {
  local project="$1" issue="$2"
  local file
  file="$(depends_state_file "${project}")"
  [ -f "${file}" ] || { printf '\n'; return 0; }

  awk -v want="${issue}" '
    BEGIN { in_block = 0 }
    /^\[/ {
      header = $0
      sub(/^\[/, "", header); sub(/\]$/, "", header)
      in_block = (header == want) ? 1 : 0
      next
    }
    in_block && /^depends_on[[:space:]]*=/ {
      line = $0
      sub(/^[^=]*=[[:space:]]*\[/, "", line)
      sub(/\][[:space:]]*$/, "", line)
      gsub(/"/, "", line)
      gsub(/,/, " ", line)
      print line
      exit
    }
  ' "${file}"
}

# depends_graph_problem <project> <issue> (#1092): prints why depends_list's answer for
# <issue> cannot be trusted, or nothing when it can: there is no graph file, or the file
# is TOML and holds that same list. depends_list reads one-line arrays only, so a
# hand-edited file can give it an empty answer that is wrong. Needs lib/state.sh.
depends_graph_problem() {
  local file toml other rc=0
  local -a want=() got=()
  file="$(depends_state_file "$1")"
  if [ ! -e "$file" ] && [ ! -L "$file" ]; then return 0; fi
  toml="$(_state_toml get-list "$file" "$2.depends_on" 2>&1)" || rc=$?
  if [ "$rc" -eq 2 ]; then             # the file does not load; toml is the reader's error
    printf 'cannot read %s: %s\n' "$file" "${toml#"_toml: $file: "}"
    return 0
  fi
  if [ "$rc" -eq 1 ]; then             # no such key: right only with no entry, or a table
    toml="" rc=0
    other="$(_state_toml get "$file" "$2" 2>&1)" || rc=$?
    case "$rc:$other" in 1:|1:*' is a table, not a value') rc=0 ;; *) rc=3 ;; esac
  fi
  read -ra want <<<"${toml//$'\n'/ }"
  read -ra got <<<"$(depends_list "$1" "$2")"
  if [ "$rc" -ne 0 ] || [ "${want[*]-}" != "${got[*]-}" ]; then
    printf 'cannot read the dependencies of %s in %s: expected depends_on = ["Issue-2"] on one line under [%s], with no CR\n' "$2" "$file" "$2"
  fi
}

# _depends_set <dep> <status> [<reason>]: record what was decided about <dep>. The
# reason of the first `unknown` is DEPS_STOP.
_depends_set() {
  DEPS_STATUS[$1]="$2" DEPS_REASON[$1]="${3:-}"
  if [ "$2" = unknown ] && [ -z "$DEPS_STOP" ]; then DEPS_STOP="$3"; fi
}

# depends_decide <project> <issue> [first-unknown] (#1092): is each dependency <issue>
# records satisfied? The one decision behind the merge step's rule 7 (mergemr.sh),
# `depends.sh check` and ship's preflight (depends_ship_preflight, #828). For each
# dependency the first source that answers decides: (1) its
# recorded PR (mr-state), (2) its linked PRs (one issue-mrs call per tracker repo; a
# GitHub tracker only, as issue-mrs reads GitHub issue numbers), (3) its tracker issue
# (state-class). Sets:
#   DEPS_ORDER[]         the dependencies, in depends_list order
#   DEPS_STATUS[<dep>]   satisfied | waiting | unknown (a read that decided nothing)
#   DEPS_REASON[<dep>]   empty for satisfied, else one line of text
#   DEPS_STOP            the reason of the first unknown, else empty
#   DEPS_NO_CLASS        that unknown's dependency, when its tracker has no state-class
#                        (exit 78 or 2), which no retry changes; else empty
# With first-unknown it returns right after the first read that decided nothing, with no
# backend read after it.
# A dependency it did not reach has no status, so only the word `satisfied` satisfies.
# Only the github code backend is decided (as rule 7): on any other every dependency is
# unknown. An issue with no dependencies reads no config and no backend.
#
# A setter: call it bare, never in $(...), an `if` or left of `||` (ship.sh's `if` around
# depends_ship_preflight is the one exception; that function's header says why). It
# returns 0 (another mode word dies), prints nothing and writes nothing. Needs lib/ci.sh,
# lib/state.sh and lib/transition.sh at call time; this file does not source them: every
# caller has them loaded, and listing or recording dependencies does not need them.
# shellcheck disable=SC2034  # the DEPS_* globals are the return channel
depends_decide() {
  local project="$1" issue="$2" first="${3:-}"
  local deps dep url rc script st repo n line cls why
  local -A nums=() batch=() dep_of=() r_be=() r_repo=() r_num=()
  case "$first" in ''|first-unknown) ;; *) die "depends_decide: unknown mode '$first'" ;; esac
  declare -gA DEPS_STATUS=() DEPS_REASON=()
  DEPS_STOP="" DEPS_NO_CLASS=""
  deps="$(depends_list "$project" "$issue")"
  read -ra DEPS_ORDER <<<"$deps"
  [ "${#DEPS_ORDER[@]}" -gt 0 ] || return 0

  _ci_backend "$project"
  script="$_CI_SCRIPT"
  if [ "$_CI_BACKEND" != github ]; then
    for dep in "${DEPS_ORDER[@]}"; do
      _depends_set "$dep" unknown "dependencies are not decided on the ${_CI_BACKEND:-(none)} code backend"
    done
    return 0
  fi

  for dep in "${DEPS_ORDER[@]}"; do
    # Neither failure is "no PR recorded": 2 is a state file that cannot be read, 1 an id
    # state_issue_get refuses, which must not reach a tracker as a number.
    rc=0; url="$(state_issue_get "$project" "$dep" mr_url 2>/dev/null)" || rc=$?
    url="${url//$'\r'/}"
    if [ "$rc" -eq 2 ]; then
      _depends_set "$dep" unknown "could not read $dep PR state: the state file cannot be read"
    elif [ "$rc" -ne 0 ]; then
      _depends_set "$dep" unknown "could not read $dep PR state: not a valid issue id"
    elif [ -n "$url" ]; then
      _mr_state "$script" "$url"
      case "$_CALL_RC:$_ST" in
        0:merged)       _depends_set "$dep" satisfied ;;
        0:open|0:draft) _depends_set "$dep" waiting "PR open" ;;
        0:closed)       _depends_set "$dep" waiting "PR closed unmerged" ;;
        0:*) _depends_set "$dep" unknown "could not read $dep PR state: unrecognised mr-state output '$_ST'" ;;
        *)   _depends_set "$dep" unknown "could not read $dep PR state: $_CALL_ERR" ;;
      esac
    else
      transition_route "$project" "$dep"
      r_be[$dep]="$TR_BACKEND" r_repo[$dep]="$TR_REPO" r_num[$dep]="$TR_NUM"
      if [ "$TR_BACKEND" = github ] && [ -n "$TR_REPO" ] && [[ "$TR_NUM" =~ ^[0-9]+$ ]]; then
        nums[$TR_REPO]+=" $TR_NUM"
        batch[$TR_REPO]+=", $dep"
        dep_of["$TR_REPO#$TR_NUM"]="$dep"
      fi
    fi
    if [ -n "$first" ] && [ -n "$DEPS_STOP" ]; then return 0; fi
  done

  for repo in "${!nums[@]}"; do
    # shellcheck disable=SC2086  # the numbers are digits only
    _call DEVAGENT_MERGEMR_READ_SECS 20 "$script" issue-mrs "$repo" ${nums[$repo]}
    if [ "$_CALL_RC" -ne 0 ]; then
      line="could not read ${batch[$repo]#, } linked PRs: $_CALL_ERR"
      for dep in ${batch[$repo]//,/ }; do _depends_set "$dep" unknown "$line"; done
      [ -z "$first" ] || return 0
      continue
    fi
    while IFS=$'\t' read -r line n st; do
      if [ "$line" != issue ] || [ -z "${dep_of["$repo#$n"]:-}" ]; then continue; fi
      dep="${dep_of["$repo#$n"]}"
      case "$st" in
        merged)     _depends_set "$dep" satisfied ;;
        open|draft) _depends_set "$dep" waiting "PR open" ;;
      esac
    done <<<"$_CALL_OUT"
  done

  for dep in "${DEPS_ORDER[@]}"; do
    [ -z "${DEPS_STATUS[$dep]:-}" ] || continue
    if [ -z "${r_be[$dep]}" ] || [ -z "${r_repo[$dep]}" ]; then
      _depends_set "$dep" unknown "could not read $dep tracker state: no issue tracker configured"
    else
      _call DEVAGENT_MERGEMR_READ_SECS 20 "$(transition_backend_sh "${r_be[$dep]}")" state-class "${r_repo[$dep]}" "${r_num[$dep]}"
      case "$_CALL_RC" in
        0)
          IFS=$'\t' read -r cls why <<<"$_CALL_OUT"
          case "$cls" in
            done) _depends_set "$dep" satisfied ;;
            open|in_progress) _depends_set "$dep" waiting "open, no PR" ;;
            ?*) [ "${why:--}" != - ] || why="$cls"
                _depends_set "$dep" waiting "closed: $why" ;;
            *) _depends_set "$dep" unknown "could not read $dep tracker state: unrecognised state-class output" ;;
          esac ;;
        78|2)
          [ -n "$DEPS_STOP" ] || DEPS_NO_CLASS="$dep"
          _depends_set "$dep" unknown "cannot read $dep tracker state on ${r_be[$dep]}" ;;
        *) _depends_set "$dep" unknown "could not read $dep tracker state: $_CALL_ERR" ;;
      esac
    fi
    if [ -n "$first" ] && [ -n "$DEPS_STOP" ]; then return 0; fi
  done
  return 0
}

# depends_add <project> <dependent> <dependency>
depends_add() {
  local project="$1" a="$2" b="$3"
  if [ -z "${project}" ] || [ -z "${a}" ] || [ -z "${b}" ]; then
    printf 'depends_add: usage: depends_add <project> <A> <B>\n' >&2
    return 2
  fi
  if [ "${a}" = "${b}" ]; then
    printf 'depends_add: an issue cannot depend on itself: %s\n' "${a}" >&2
    return 3
  fi

  mkdir -p "${DEVAGENT_STATE_DIR}"
  local file
  file="$(depends_state_file "${project}")"
  [ -f "${file}" ] || : > "${file}"

  local existing
  existing="$(depends_list "${project}" "${a}")"
  local dep
  for dep in ${existing}; do
    if [ "${dep}" = "${b}" ]; then
      return 0
    fi
  done

  if depends_would_cycle "${project}" "${a}" "${b}"; then
    printf 'depends_add: refusing to create cycle: %s depends on %s\n' "${a}" "${b}" >&2
    return 4
  fi

  local new_list="${existing} ${b}"
  # shellcheck disable=SC2086  # intentional word-split on whitespace-separated list
  new_list="$(printf '%s\n' ${new_list} | sort -u | tr '\n' ' ')"
  depends_write_block "${file}" "${a}" "${new_list}"
}

# depends_write_block <file> <issue> <space-separated-deps>
depends_write_block() {
  local file="$1" issue="$2" deps="$3"
  local tmp
  # #329: same-dir temp → atomic rename (a cross-fs mv can truncate the graph).
  tmp="$(mktemp "$(dirname "$file")/.tmp.XXXXXX")"
  awk -v want="${issue}" -v deps="${deps}" '
    BEGIN { in_block = 0; replaced = 0 }
    /^\[/ {
      header = $0
      sub(/^\[/, "", header); sub(/\]$/, "", header)
      if (header == want) {
        in_block = 1; replaced = 1
        print "[" want "]"
        printf "depends_on = ["
        n = split(deps, arr, " ")
        first = 1
        for (i = 1; i <= n; i++) {
          if (arr[i] == "") continue
          if (!first) printf ", "
          printf "\"%s\"", arr[i]
          first = 0
        }
        printf "]\n"
        next
      } else {
        in_block = 0
        print
        next
      }
    }
    in_block && /^depends_on[[:space:]]*=/ { next }
    in_block && /^[[:space:]]*$/ { in_block = 0; print; next }
    { print }
    END {
      if (!replaced) {
        print "[" want "]"
        printf "depends_on = ["
        n = split(deps, arr, " ")
        first = 1
        for (i = 1; i <= n; i++) {
          if (arr[i] == "") continue
          if (!first) printf ", "
          printf "\"%s\"", arr[i]
          first = 0
        }
        printf "]\n"
      }
    }
  ' "${file}" > "${tmp}"
  # #329: preserve the target's mode (mktemp is 0600) before replacing it.
  [ -e "${file}" ] && chmod --reference="${file}" "${tmp}"
  mv "${tmp}" "${file}"
}

# depends_would_cycle <project> <new-dependent> <new-dependency>
# Returns 0 (true) if adding the edge would create a cycle.
depends_would_cycle() {
  local project="$1" a="$2" b="$3"
  local visited_file
  visited_file="$(mktemp)"
  _depends_dfs "${project}" "${b}" "${a}" "${visited_file}"
  local rc=$?
  rm -f "${visited_file}"
  return ${rc}
}

_depends_dfs() {
  local project="$1" node="$2" target="$3" visited_file="$4"
  if [ "${node}" = "${target}" ]; then
    return 0
  fi
  if grep -Fxq "${node}" "${visited_file}" 2>/dev/null; then
    return 1
  fi
  printf '%s\n' "${node}" >> "${visited_file}"
  local children child
  children="$(depends_list "${project}" "${node}")"
  for child in ${children}; do
    [ -z "${child}" ] && continue
    if _depends_dfs "${project}" "${child}" "${target}" "${visited_file}"; then
      return 0
    fi
  done
  return 1
}

# depends_all_dependents <project> — print every issue that has a [block].
depends_all_dependents() {
  local project="$1"
  local file
  file="$(depends_state_file "${project}")"
  [ -f "${file}" ] || return 0
  awk '/^\[/ { gsub(/^\[|\]$/, ""); print }' "${file}"
}

# depends_graph <project> — ASCII tree of the dependency graph.
depends_graph() {
  local project="$1"
  local roots="" all
  all="$(depends_all_dependents "${project}")"
  if [ -z "${all}" ]; then
    printf '(no dependencies recorded for project %s)\n' "${project}"
    return 0
  fi

  local node is_child other deps dep
  for node in ${all}; do
    is_child=0
    for other in ${all}; do
      [ "${other}" = "${node}" ] && continue
      deps="$(depends_list "${project}" "${other}")"
      for dep in ${deps}; do
        [ "${dep}" = "${node}" ] && is_child=1 && break
      done
      [ "${is_child}" -eq 1 ] && break
    done
    [ "${is_child}" -eq 0 ] && roots="${roots} ${node}"
  done

  if [ -z "${roots}" ]; then
    roots="${all}"
  fi

  for node in ${roots}; do
    printf '%s\n' "${node}"
    _depends_graph_render "${project}" "${node}" "  "
  done
}

_depends_graph_render() {
  local project="$1" parent="$2" prefix="$3"
  local children child count i
  children="$(depends_list "${project}" "${parent}")"
  count=0
  for child in ${children}; do
    [ -n "${child}" ] && count=$((count + 1))
  done
  [ "${count}" -eq 0 ] && return 0

  i=0
  for child in ${children}; do
    [ -z "${child}" ] && continue
    i=$((i + 1))
    if [ "${i}" -eq "${count}" ]; then
      printf '%s└── %s\n' "${prefix}" "${child}"
      _depends_graph_render "${project}" "${child}" "${prefix}    "
    else
      printf '%s├── %s\n' "${prefix}" "${child}"
      _depends_graph_render "${project}" "${child}" "${prefix}│   "
    fi
  done
}

# #246: the devdoc-dir resolver moved to the public config.sh:project_devdoc_dir
# (config.sh is sourced above). The former private _depends_devdoc_dir is gone —
# entry points (grep.sh, history.sh) and this library now share one public path.

# depends_ship_preflight <project> <issue> <strict> (#828): ship's report on the
# dependencies <issue> records. Silent, returning 0, when depends_decide finds each one
# satisfied or none is recorded. Otherwise it names each other dependency with its reason:
#   strict=0 → a WARNING on stdout, returns 0
#   strict=1 → a refusal on stderr, returns 1
# A read that failed is reported as that, never taken for satisfied; so is a dependency
# file depends_list cannot be trusted on (depends_graph_problem), where nothing is asked.
# Needs what depends_decide needs: lib/ci.sh, lib/state.sh and lib/transition.sh.
#
# ship.sh calls this in an `if`, which turns errexit off in depends_decide too. That is
# wanted: an unexpected failure must not end a ship that was only to be warned. It cannot
# pass for satisfied either: only that word satisfies, so a status that was never set is
# reported, and so is a decision on another list than the one read here (a depends_list
# that failed inside depends_decide leaves it an empty one).
depends_ship_preflight() {
  local project="$1" issue="$2" strict="${3:-0}" what dep list rc=0
  local -a want=()
  what="$(depends_graph_problem "$project" "$issue")"
  if [ -z "$what" ]; then
    list="$(depends_list "$project" "$issue")" || rc=$?
    read -ra want <<<"$list"
    depends_decide "$project" "$issue"
    if [ "$rc" -ne 0 ] || [ "${want[*]-}" != "${DEPS_ORDER[*]-}" ]; then
      what="cannot read the dependencies of $issue in $(depends_state_file "$project")"
    else
      for dep in "${DEPS_ORDER[@]}"; do
        [ "${DEPS_STATUS[$dep]:-}" != satisfied ] || continue
        what+="${what:+; }$dep (${DEPS_REASON[$dep]:-undecided})"
      done
      [ -n "$what" ] || return 0
      what="unsatisfied dependencies: $what"
    fi
  fi
  if [ "$strict" = 1 ]; then
    printf 'depends: blocking ship of %s — %s\n' "$issue" "$what" >&2
    return 1
  fi
  printf 'WARNING: %s: %s (use --strict-deps to block)\n' "$issue" "$what"
  return 0
}
