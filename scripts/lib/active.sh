#!/usr/bin/env bash
# scripts/lib/active.sh — context resolution: which project + which issue?
# #1279: hooks/lib/rehydrate.sh mirrors where.sh's issue resolution; change both
# together (tests/session-rehydrate-equiv.bats compares them).
#
# Resolution priority (project):
#   1. positional arg
#   2. DEVAGENT_ACTIVE_PROJECT env var
#   3. global pointer at $(devagent_home)/state/_active.toml
#   4. config_active_project (single-project shortcut; dies with a
#      helpful message when 0 or 2+ projects are configured)
#
# Resolution priority (issue, given a project):
#   1. positional arg
#   2. DEVAGENT_ACTIVE_ISSUE env var
#   3. per-project state file's `active_issue`
#   4. scan <devdoc>/Issue-*/checklist.md for the most-recently-modified
#      checklist that still has at least one incomplete box
#
# Requires: paths.sh, io.sh, config.sh, state.sh sourced first.

active_pointer_path() {
  echo "$(devagent_home)/state/_active.toml"
}

# active_set_project <project>
# Writes the global active-project pointer (mode 600).
active_set_project() {
  local project="$1"
  [ -n "$project" ] || { echo "active_set_project: project required" >&2; return 2; }
  local f
  f="$(active_pointer_path)"
  mkdir -p "$(dirname "$f")"
  # _toml.py mutates in place and requires the file to exist (like state_init's
  # first write) — create an empty 0600 file only when absent. `-f` guard keeps
  # this from truncating an existing pointer (install copies /dev/null).
  [ -f "$f" ] || install -m 600 /dev/null "$f"
  # #328: atomic write — route through _toml.py set-many, which takes the sibling
  # .lock for the whole RMW and writes via tmp + same-dir atomic rename with mode
  # 0600 on create. The prior truncating `printf >` (no lock, O_TRUNC window,
  # post-hoc chmod) let a concurrent reader see an empty/partial pointer → false
  # fallback → config_active_project die with 2+ projects. Safe: _state_list_projects
  # skips _* files (state.sh), and active_get_project's awk parses the same
  # `key = "value"` output. Requires state.sh sourced first (this file's header
  # contract; next.sh, the sole production caller, complies).
  _state_toml set-many "$f" \
    str active_project "$project" \
    str last_active_at "$(date -Iseconds)"
}

# active_get_project
# Prints the global active-project pointer, or empty + exit 1 if absent.
active_get_project() {
  local f
  f="$(active_pointer_path)"
  [ -f "$f" ] || return 1
  awk -F' *= *' '$1=="active_project" { gsub(/"/, "", $2); print $2; exit }' "$f"
}

# active_resolve_project_src [arg]
# Resolution engine (#282). Sets, in the CALLING shell (no stdout — callers
# must NOT command-substitute this, or the variables die in the subshell):
#   ACTIVE_RESOLVED_PROJECT  the resolved project name
#   ACTIVE_RESOLVED_FROM     arg | env | pointer | fallback
# Writers gate the pointer write on the source so an arg/env-pinned session
# never clobbers the pointer another session relies on. NB: `fallback` also
# fires when the pointer names a project failing config_is_project — with
# 2+ projects config_active_project then dies, so no write happens there.
active_resolve_project_src() {
  local arg="${1:-}"
  ACTIVE_RESOLVED_PROJECT=""
  ACTIVE_RESOLVED_FROM=""
  if [ -n "$arg" ]; then
    ACTIVE_RESOLVED_FROM="arg"; ACTIVE_RESOLVED_PROJECT="$arg"; return 0
  fi
  if [ -n "${DEVAGENT_ACTIVE_PROJECT:-}" ]; then
    ACTIVE_RESOLVED_FROM="env"; ACTIVE_RESOLVED_PROJECT="$DEVAGENT_ACTIVE_PROJECT"; return 0
  fi
  local p
  p="$(active_get_project 2>/dev/null || true)"
  if [ -n "$p" ] && config_is_project "$p"; then
    ACTIVE_RESOLVED_FROM="pointer"; ACTIVE_RESOLVED_PROJECT="$p"; return 0
  fi
  # shellcheck disable=SC2034  # consumed by callers (next.sh gate), not here
  ACTIVE_RESOLVED_FROM="fallback"
  ACTIVE_RESOLVED_PROJECT="$(config_active_project)"
}

# active_resolve_project [arg]
# Echo wrapper over the setter — keeps existing $(...) callers byte-compatible.
active_resolve_project() {
  active_resolve_project_src "${1:-}" || return $?
  printf '%s\n' "$ACTIVE_RESOLVED_PROJECT"
}

# ---- #572 scope guard -------------------------------------------------------

# active_resolve_project_try [arg]
# Non-fatal setter form of the resolution engine. Runs the engine in a SUBSHELL
# so that the fallback branch's config_active_project die (io.sh — `die` is
# `exit 1` in the CALLING shell) cannot kill the caller: every pre-#572 call
# site relies on exactly that containment, and checklist-init.sh documents it
# as deliberate. Both values are ferried back over stdout as one TAB-joined
# token — the "stdout-token" option the #282 lesson names as the alternative to
# setter-globals, chosen because setter-globals are precisely what does not
# survive the containment subshell.
# The engine's stderr is deliberately NOT redirected: command substitution
# captures stdout only, so the resolver's message flows through to this
# function's caller, and each call site keeps its historical choice — the
# sites that suppressed keep their own `2>/dev/null` on the call, the sites
# that surfaced the message still surface it.
# Sets, in the CALLING shell:
#   ACTIVE_RESOLVED_PROJECT / ACTIVE_RESOLVED_FROM   (both "" and rc 1 on failure)
active_resolve_project_try() {
  local _t
  _t="$( { active_resolve_project_src "${1:-}" >/dev/null \
         && printf '%s\t%s' "$ACTIVE_RESOLVED_PROJECT" "$ACTIVE_RESOLVED_FROM"; } )" || _t=""
  if [ -z "$_t" ]; then
    ACTIVE_RESOLVED_PROJECT=""; ACTIVE_RESOLVED_FROM=""; return 1
  fi
  ACTIVE_RESOLVED_PROJECT="${_t%%$'\t'*}"
  ACTIVE_RESOLVED_FROM="${_t##*$'\t'}"
  [ -n "$ACTIVE_RESOLVED_PROJECT" ] || { ACTIVE_RESOLVED_FROM=""; return 1; }
}

# _active_pwd_worktree_common (#658)
# Prints the canonical common git dir of the checkout $PWD is in when that
# checkout's `.git` is a FILE: a linked worktree (or a submodule, whose common
# dir no configured project has). rc 1 and no output otherwise: no `.git` above
# $PWD, the nearest one is a directory (an ordinary checkout, which the
# source_dir path walk already decides), or git refused or failed.
# The walk starts no program, so a call from outside any worktree costs its callers' one subshell.
_active_pwd_worktree_common() {
  local d="${PWD%/}"   # "" at the root: "//.git" would be a network path on Windows
  until [ -e "$d/.git" ]; do
    case "$d" in
      */?*) d="${d%/*}" ;;
      *)    return 1 ;;
    esac
  done
  [ -f "$d/.git" ] || return 1
  _active_common_root "${d:-/}"
}

# _active_src_has_common <source_dir> <common> (#658)
# rc 0 when <source_dir> is the root of a checkout of the repository whose common
# dir is <common>. Never prints. An ordinary source_dir is compared without a
# spawn; git is asked only when the source_dir's own `.git` is a file (it is a
# linked worktree itself). So a missing dir, a non-repository and a subdirectory
# of a repository are "no" at no cost. <source_dir> must not be empty.
_active_src_has_common() {
  [ "$1/.git" -ef "$2" ] && return 0
  [ -f "$1/.git" ] || return 1
  local c
  c="$(_active_common_root "$1")" || return 1
  [ "$c" -ef "$2" ]
}

# active_context_project [<common>]
# The project the operator is DEMONSTRABLY working in, derived independently of
# the resolver: the configured project whose source_dir is $PWD or an ancestor
# of it, or (#658) whose repository the linked worktree around $PWD was made
# from, at whatever path. The walk is innermost-first, so a worktree placed inside
# another project's tree belongs to its own project. At each level the source_dirs
# are tried before the repository, so a source_dir that is itself a linked worktree
# is named as its own project, not as another one that shares its repository.
# <common> is _active_pwd_worktree_common's answer, which the guard already has;
# without the argument it is derived here, and an empty one means "no worktree".
# Identity is `[ a -ef b ]` (device+inode), NEVER string equality —
# `pwd` yields /c/src/... where config.toml spells c:/src/..., and
# devDoc tracks koopmanGNN/ where config spells KoopmanGNN (the #553
# correction). -ef makes drive-form and case stop mattering.
# The project→source_dir list is enumerated ONCE, before the ancestor walk
# (register Issue-566: measure a guard's cost — the walk never reads the config
# again, and asks git only about a source_dir that is itself a linked worktree,
# once, from inside a worktree, #658), and the enumeration's own failure is
# DISTINGUISHED from "cwd under no project" (register Issue-314: `|| true` on a config-layer
# failure must not read as an empty list). #664: the enumeration is ONE python3
# spawn whatever the project count (config_get_project_field_each → _toml.py
# get-each), falling back to the per-project reads (2+N spawns) when get-each
# fails; tests/bench/scope-guard-bench.sh measures it.
# Prints the project (rc 0); prints nothing and returns 1 when $PWD is under no
# configured source_dir and no configured project could be shown to own a worktree
# around it (git failing lands here); warns and returns 2 when the config
# enumeration itself failed. Both nonzero legs mean "CANNOT DECIDE" — never
# "no mismatch".
active_context_project() {
  local src dir parent i common
  if [ "$#" -gt 0 ]; then common="$1"; else common="$(_active_pwd_worktree_common)" || common=""; fi
  # setter-globals, called bare: this function already runs inside the guard's
  # ctx="$( … )", and the arrays are consumed here, in that same subshell
  config_get_project_field_each source_dir || {
    warn "active_context_project: project enumeration failed (cannot cross-check scope): $CONFIG_EACH_ERR"
    return 2
  }
  local -a _names=() _srcs=()
  for i in "${!CONFIG_EACH_NAMES[@]}"; do
    [ "${CONFIG_EACH_RCS[$i]}" = 0 ] || continue
    src="${CONFIG_EACH_VALUES[$i]}"
    [ -n "$src" ] || continue
    [ -d "$src" ] || continue
    _names+=("${CONFIG_EACH_NAMES[$i]}"); _srcs+=("$src")
  done
  [ "${#_names[@]}" -gt 0 ] || return 1
  dir="$PWD"
  while :; do
    for i in "${!_names[@]}"; do
      if [ "$dir" -ef "${_srcs[$i]}" ]; then printf '%s\n' "${_names[$i]}"; return 0; fi
    done
    # the first level with a `.git` is the root of the worktree <common> came from
    if [ -n "$common" ] && [ -e "$dir/.git" ]; then
      for i in "${!_names[@]}"; do
        if _active_src_has_common "${_srcs[$i]}" "$common"; then printf '%s\n' "${_names[$i]}"; return 0; fi
      done
      common=""
    fi
    parent="$(dirname "$dir")"
    [ "$parent" = "$dir" ] && break
    dir="$parent"
  done
  return 1
}

# active_guard_scope <label> [<issue>]
# #572. Refuse a PROTECTED action when the scope was NOT asserted by THIS
# invocation and $PWD demonstrably belongs to a DIFFERENT configured project.
# Reads ACTIVE_RESOLVED_PROJECT / ACTIVE_RESOLVED_FROM from the CALLING shell,
# so it must NEVER be command-substituted (#282/#120) and must be preceded by
# active_resolve_project_try (or _src) in the same shell.
#
# Tri-state, and the blind spot is part of the contract (#558 — state what a
# checker cannot decide beside what it asserts):
#   FROM=arg            -> allow. An explicit scope is a per-invocation assertion.
#                          `env` is NOT in this class: an inherited pin is
#                          contamination, not an assertion (#458, run-suite.sh).
#   context == resolved -> allow, silently.
#   context != resolved -> DIE, naming both projects, both issues, and the source.
#                          "Context" is active_context_project's answer: a linked
#                          git worktree counts as its project's tree (#658).
#   context undecidable -> allow + ONE stderr WARNING that MUST name the resolved
#                          project and its resolution source, so an
#                          undecidable-but-wrong run still leaves wrong-scope
#                          evidence in the transcript. This message is a
#                          CONTRACT, not diagnostics: it is the only artifact
#                          the undecidable branch produces. The
#                          enumeration-failed sub-case (rc 2) names that cause.
#                          Git failing to answer for a worktree (a deleted main
#                          repository, a safe.directory refusal, no git) is
#                          undecidable too, never a mismatch (#658).
# <issue> is the issue the caller was given (#884): the message names it. Without
# it the message names the slot's. It never changes the decision.
#
# Ships default-ON. Per-call opt-out: DEVAGENT_SCOPE_GUARD_OVERRIDE=1 — the
# shape hooks/active-pointer-guard.sh uses (DEVAGENT_ACTIVE_POINTER_GUARD_OVERRIDE).
# Deliberately truth-valued, not presence-valued: an empty or 0/false/no value
# does NOT disable the guard, because an inherited-but-empty export is exactly
# the contamination shape this issue exists to stop (#458).
#
# #664 hand-forward (contract: config.sh C3): the guard's first statement clears
# it, so no early return (no project, FROM=arg, override) can leave an earlier
# call's value behind; the fast path's source_dir read sets it on rc 0, on every
# leg that reaches it (undecidable and mismatch included).
ACTIVE_SCOPE_MISMATCH_TAG="SCOPE MISMATCH"

active_guard_scope() {
  config_src_handoff_clear
  local label="${1:-devagent}"
  local project="${ACTIVE_RESOLVED_PROJECT:-}" from="${ACTIVE_RESOLVED_FROM:-}"
  [ -n "$project" ] || return 0
  [ "$from" = "arg" ] && return 0
  case "${DEVAGENT_SCOPE_GUARD_OVERRIDE:-}" in
    ''|0|false|no) : ;;
    *)             return 0 ;;
  esac

  # FAST PATH (register Issue-566 — a guard's cost must be measured and
  # prefiltered): the overwhelmingly common case is $PWD inside the RESOLVED
  # project's own tree. Deciding that needs ONE config lookup, not a full
  # project enumeration (measured on Windows: ~0.7s vs ~5.5s per call). The
  # full enumeration below runs only on the abnormal paths (mismatch — which
  # dies anyway — or undecidable — which warns).
  # Blind spot (#558 — state what a checker cannot decide): with NESTED
  # configured source_dirs, cwd inside the inner project still satisfies this
  # ancestor walk for the OUTER resolved project and is allowed, where the
  # full innermost-first derivation would call it a mismatch. No configured
  # projects nest today; if they ever do, drop this fast path. A worktree of
  # another project placed inside the resolved source_dir is the same blind spot.
  local res_src="" _dir _parent
  if res_src="$(config_get_project_field "$project" source_dir 2>/dev/null)"; then
    config_src_handoff_set "$project" "$res_src"
  fi
  if [ -n "$res_src" ] && [ -d "$res_src" ]; then
    _dir="$PWD"
    while :; do
      [ "$_dir" -ef "$res_src" ] && return 0
      _parent="$(dirname "$_dir")"
      [ "$_parent" = "$_dir" ] && break
      _dir="$_parent"
    done
  fi

  # FAST PATH for a linked worktree of the resolved project (#658): one git call
  # when $PWD is in a worktree, none otherwise, and no project enumeration.
  # Blind spot: it cannot see that two configured projects are checkouts of ONE
  # repository. $PWD in one project's source_dir, when that is a linked worktree,
  # then passes for the other project, where the enumeration would refuse. Drop
  # this test if two configured projects ever share a repository; nothing detects
  # that config.
  local common
  common="$(_active_pwd_worktree_common)" || common=""
  if [ -n "$common" ] && [ -n "$res_src" ] && _active_src_has_common "$res_src" "$common"; then
    return 0
  fi

  local ctx="" ctx_rc=0 res_issue="" ctx_issue="" cause
  res_issue="${2:-}"
  [ -n "$res_issue" ] || res_issue="$(state_get "$project" active_issue 2>/dev/null || true)"
  case "$res_issue" in null|'""') res_issue="" ;; esac

  ctx="$(active_context_project "$common")" || ctx_rc=$?
  if [ "$ctx_rc" -ne 0 ]; then
    # Q2 CONTRACT: the resolved project + its resolution source are MANDATORY
    # tokens here; rc 2 additionally names the enumeration failure (its own
    # warn was already emitted by active_context_project).
    cause="\$PWD is under no configured source_dir"
    [ "$ctx_rc" -eq 2 ] && cause="the project enumeration failed"
    warn "$label: acting on project '${project}' (resolved from ${from})${res_issue:+, issue ${project}/${res_issue}} — ${cause}, so the scope could NOT be cross-checked. If this is not the project you are working on, re-run with the project passed explicitly."
    return 0
  fi
  [ "$ctx" = "$project" ] && return 0

  ctx_issue="$(state_get "$ctx" active_issue 2>/dev/null || true)"
  case "$ctx_issue" in null|'""') ctx_issue="" ;; esac
  die "$label: ${ACTIVE_SCOPE_MISMATCH_TAG} — no project was passed, so this resolved '${project}'${res_issue:+ (${project}/${res_issue})} from ${from}; but \$PWD is inside project '${ctx}'${ctx_issue:+ (${ctx}/${ctx_issue})}, the work under way. Refusing to act on '${project}'. Re-run with the scope (\`${label} ${ctx}\` or \`--project ${ctx}\`), move the pointer with \`/devagent:use ${ctx}\`, or override this single call with DEVAGENT_SCOPE_GUARD_OVERRIDE=1."
}

# active_scan_recent_incomplete <project>
# Walks <devdoc>/Issue-* (and Issue-Fork-*), prints the basename of the
# most-recently-modified checklist that still has any "- [ ]" or "- [~]"
# line. Empty + exit 1 if no candidate.
active_scan_recent_incomplete() {
  local project="$1"
  local devdoc
  devdoc="$(config_get_project_field "$project" devdoc_dir 2>/dev/null || true)"
  devdoc="$(expand_tilde "$devdoc")"
  [ -d "$devdoc" ] || return 1
  local best="" best_ts=0
  local d cl ts
  shopt -s nullglob
  for d in "$devdoc"/Issue-*/; do
    [ -d "$d" ] || continue
    cl="$d/checklist.md"
    [ -f "$cl" ] || continue
    grep -qE '^- \[[ ~]\]' "$cl" || continue
    ts="$(stat -c '%Y' "$cl")"
    if [ "$ts" -gt "$best_ts" ]; then
      best_ts="$ts"
      best="$(basename "$d")"
    fi
  done
  shopt -u nullglob
  [ -n "$best" ] || return 1
  printf '%s\n' "$best"
}

# active_resolve_issue_try <project> [arg] [noscan]
# Issue resolution engine (#240, mirroring #282's project _src; non-dying since
# #1047). Sets, in the CALLING shell (no stdout, no stderr; callers must NOT
# command-substitute this, or the variables die in the subshell):
#   ACTIVE_RESOLVED_ISSUE      the resolved issue id
#   ACTIVE_ISSUE_RESOLVED_FROM arg | env | state | scan
#   ACTIVE_ISSUE_RESOLVE_ERR   why an id was refused; empty otherwise
# Tiers, in order: arg, the DEVAGENT_ACTIVE_ISSUE pin, the shared state slot,
# the devdoc scan. The arg and the pin are validated here (the choke point):
# ids become TOML table names ([context.<issue>]), so dots (table nesting),
# '#' (comment-guard brick), and any non-token character are refused before
# they can touch the state file.
# Returns: 0 resolved. 1 with ERR set: the arg or the pin is not a valid id
# (ISSUE and FROM empty; ERR is the dying form's message without the program
# prefix die adds). 1 with ERR empty: nothing resolved (FROM=scan after a scan
# miss; FROM empty when the third argument is `noscan` and the arg, pin and
# state tiers were empty, the scan never run). 2: empty <project>; ERR cleared,
# ISSUE and FROM left as they were.
# Never exits: call it bare and take the rc errexit-safely (`|| rc=$?`).
active_resolve_issue_try() {
  local project="${1:-}" arg="${2:-}" noscan="${3:-}"
  ACTIVE_ISSUE_RESOLVE_ERR=""
  [ -n "$project" ] || return 2
  ACTIVE_RESOLVED_ISSUE=""
  ACTIVE_ISSUE_RESOLVED_FROM=""
  if [ -n "$arg" ]; then
    _state_issue_id_ok "$arg" || {
      ACTIVE_ISSUE_RESOLVE_ERR="active_resolve_issue_src: issue arg '$arg' is not a valid issue id (allowed: A-Za-z0-9 _ -)"
      return 1
    }
    ACTIVE_ISSUE_RESOLVED_FROM="arg"; ACTIVE_RESOLVED_ISSUE="$arg"; return 0
  fi
  if [ -n "${DEVAGENT_ACTIVE_ISSUE:-}" ]; then
    _state_issue_id_ok "$DEVAGENT_ACTIVE_ISSUE" || {
      ACTIVE_ISSUE_RESOLVE_ERR="active_resolve_issue_src: DEVAGENT_ACTIVE_ISSUE '$DEVAGENT_ACTIVE_ISSUE' is not a valid issue id (allowed: A-Za-z0-9 _ - ; no dots — they nest TOML tables)"
      return 1
    }
    ACTIVE_ISSUE_RESOLVED_FROM="env"; ACTIVE_RESOLVED_ISSUE="$DEVAGENT_ACTIVE_ISSUE"; return 0
  fi
  local ai
  ai="$(state_get "$project" active_issue 2>/dev/null || true)"
  if [ -n "$ai" ] && [ "$ai" != "null" ] && [ "$ai" != '""' ]; then
    ACTIVE_ISSUE_RESOLVED_FROM="state"; ACTIVE_RESOLVED_ISSUE="$ai"; return 0
  fi
  [ "$noscan" != noscan ] || return 1
  # shellcheck disable=SC2034  # consumed by callers, not here
  ACTIVE_ISSUE_RESOLVED_FROM="scan"
  ACTIVE_RESOLVED_ISSUE="$(active_scan_recent_incomplete "$project")" || return 1
}

# active_resolve_issue_src <project> [arg]
# The dying form over active_resolve_issue_try (one tier walk, so the two
# cannot drift): same globals and returns, except that an invalid arg or pin
# dies with the engine's message instead of returning 1. Writers gate
# shared-pointer writes on ACTIVE_ISSUE_RESOLVED_FROM: an env-pinned session's
# pin IS its pointer, and writing the shared one is the same-project clobber.
active_resolve_issue_src() {
  [ -n "${1:-}" ] || { echo "active_resolve_issue_src: project required" >&2; return 2; }
  local rc=0
  active_resolve_issue_try "$1" "${2:-}" || rc=$?
  [ -z "$ACTIVE_ISSUE_RESOLVE_ERR" ] || die "$ACTIVE_ISSUE_RESOLVE_ERR"
  return "$rc"
}

# active_session_issue <project>: SETTER-GLOBAL SESSION_ISSUE, the issue a
# command given none acts on (the pin, else the slot; empty when neither, with
# no devdoc scan). The resolver's own globals stay local to this function.
active_session_issue() {
  # shellcheck disable=SC2034  # FROM and ERR are written by the resolver
  local ACTIVE_RESOLVED_ISSUE ACTIVE_ISSUE_RESOLVED_FROM ACTIVE_ISSUE_RESOLVE_ERR
  active_resolve_issue_try "$1" "" noscan || true
  # shellcheck disable=SC2034  # consumed by callers, not here
  SESSION_ISSUE="$ACTIVE_RESOLVED_ISSUE"
}

# active_resolve_issue <project> [arg]
# Echo wrapper over the setter — keeps existing $(...) callers byte-compatible.
active_resolve_issue() {
  active_resolve_issue_src "$@" || return $?
  printf '%s\n' "$ACTIVE_RESOLVED_ISSUE"
}

# ---- #240 session-view accessors --------------------------------------------
# Step scripts act on "the session's issue": the env pin or an explicit arg
# routes reads/writes to that issue's [context] table; an unpinned bare
# invocation keeps today's shared-slot behavior byte-for-byte (including the
# stale-issue_dir edge after cleanup — deliberately unchanged; the quarantine
# guards check that directory's marker, #1277).

# _active_warn_wt_divergence <project> <issue> — #879. Called only after a
# pinned/arg'd worktree_path read returned EMPTY. state_issue_get already falls
# back to a non-empty top level on a table MISS for the shared issue, so "empty
# result + top level non-empty + issue is the shared active_issue" can only be an
# empty table HIT: the table wins (#240) and the run silently falls back to
# source_dir while the top level names a worktree. Warn; never change the value.
# Cheapest exit first: 1 extra read in the common no-worktree case, at most 2.
_active_warn_wt_divergence() {
  local project="$1" issue="$2" top ai
  top="$(state_get "$project" worktree_path 2>/dev/null || true)"
  case "$top" in ''|null|'""') return 0 ;; esac
  ai="$(state_get "$project" active_issue 2>/dev/null || true)"
  [ "$ai" = "$issue" ] || return 0
  warn "state_ctx_get: worktree_path diverges for $issue: [context.$issue].worktree_path = \"\" (the table wins, #240) but top-level worktree_path = \"$top\"; fix the table: set [context.$issue].worktree_path = \"$top\" in $(state_path "$project") so both homes agree while $issue is the shared active_issue"
}

# state_ctx_get <project> <key> [issue-arg] — session-view read.
# A pinned/arg'd worktree_path read warns on stderr when the table value is
# empty beside a non-empty top-level mirror for the shared issue (#879); the
# printed value and rc are unchanged.
state_ctx_get() { _state_ctx_read 1 "$@"; }

# _state_ctx_read <check:0|1> <project> <key> [issue-arg] — state_ctx_get's
# body; check=0 skips the #879 divergence check (active_tree_resolve, whose read
# is muted and must not pay for a warning nobody sees).
_state_ctx_read() {
  local check="$1" project="$2" key="$3" arg="${4:-}"
  if [ -n "${DEVAGENT_ACTIVE_ISSUE:-}" ] || [ -n "$arg" ]; then
    local issue
    issue="$(active_resolve_issue "$project" "$arg")" || return 1
    if [ "$key" != "worktree_path" ]; then
      state_issue_get "$project" "$issue" "$key"
      return
    fi
    local out rc
    out="$(state_issue_get "$project" "$issue" "$key")"; rc=$?
    if [ "$rc" -eq 0 ] && [ -z "$out" ] && [ "$check" = 1 ]; then
      _active_warn_wt_divergence "$project" "$issue"
    fi
    # stdout as state_issue_get left it: nothing on an empty failure (rc 2)
    if [ "$rc" -eq 0 ] || [ -n "$out" ]; then printf '%s\n' "$out"; fi
    return "$rc"
  else
    state_get "$project" "$key"
  fi
}

# state_ctx_set_many <project> <issue> <type key value>... — session-view
# write: always issue-keyed (the in-lock mirror keeps the unpinned shared
# view identical; see state_issue_set_many).
state_ctx_set_many() {
  state_issue_set_many "$@"
}

# issue_context_dir <project> [issue-arg] — the issue dir a step script acts
# on: derived from the resolved issue when pinned/arg'd, else the shared slot.
issue_context_dir() {
  local project="$1" arg="${2:-}"
  if [ -n "${DEVAGENT_ACTIVE_ISSUE:-}" ] || [ -n "$arg" ]; then
    local issue
    issue="$(active_resolve_issue "$project" "$arg")" || return 1
    issue_dir_for "$project" "$issue"
  else
    state_get "$project" issue_dir
  fi
}

# ---- #571 tree resolution + guard -------------------------------------------

# active_tree_resolve <project> [issue-arg]
# The CHECKOUT the issue's work lives in — the tree an EVIDENCE step must measure.
# Same rule commit.sh:110-111 and ship.sh:92-98 already apply, given one shared
# home here for the evidence pair (#571; register Issue-82/94 — migrating the
# commit/ship pair onto this helper is a recorded follow-up).
# SETTER-GLOBALS, and it dies: never command-substitute it (#282/#120).
#   ACTIVE_TREE_DIR   the tree to act on
#   ACTIVE_TREE_FROM  "state" (recorded worktree_path) | "config" (source_dir)
#   ACTIVE_TREE_PROJECT, ACTIVE_TREE_ARG  this call's inputs, for
#                     active_guard_tree's refusal text (#879)
active_tree_resolve() {
  local project="$1" arg="${2:-}" wt src
  # #879: kept for active_guard_tree's refusal text, which resolves the issue id
  # lazily (die path only) — no spawn here.
  # shellcheck disable=SC2034  # consumed by active_guard_tree in the calling shell
  ACTIVE_TREE_PROJECT="$project" ACTIVE_TREE_ARG="$arg"
  # same `|| true` shape as ship.sh's read, but muted and check=0: a #879
  # warning nobody sees must not cost the ~13 callers two extra state reads. The
  # fail-closed liveness check below is what makes the `|| true` safe (register
  # Issue-314/316).
  wt="$(_state_ctx_read 0 "$project" worktree_path "$arg" 2>/dev/null || true)"
  case "$wt" in null|'""') wt="" ;; esac
  if [ -n "$wt" ]; then
    "${DEVAGENT_GIT:-git}" -C "$wt" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
      || die "active_tree_resolve: recorded worktree_path is not a usable git tree: $wt — refusing to silently measure a different tree instead (#571/#148)"
    ACTIVE_TREE_DIR="$wt"; ACTIVE_TREE_FROM="state"; return 0
  fi
  # source_dir resolved only on this fallback branch — a worktree-recorded issue
  # never pays the config read (one python3 spawn, ~0.5s on Windows).
  src="$(config_get_project_field "$project" source_dir)"
  [ -n "$src" ] || die "active_tree_resolve: no source_dir configured for '$project'"
  [ -d "$src" ] || die "active_tree_resolve: source_dir missing: $src"
  ACTIVE_TREE_DIR="$src"
  # shellcheck disable=SC2034  # consumed by active_guard_tree in the calling shell
  ACTIVE_TREE_FROM="config"
}

# #571. Refuse an EVIDENCE action that would measure a checkout other than the one
# the operator is demonstrably working in. Reads ACTIVE_TREE_DIR/ACTIVE_TREE_FROM
# from the CALLING shell — never command-substitute; must follow active_tree_resolve
# in the same shell.
#
# Verdicts, and the blind spots are part of the contract (register Issue-558):
#   FROM=state             -> allow, silently. devAgent RECORDED this tree; commit.sh
#                             and ship.sh act on it regardless of cwd and this must not
#                             disagree with them.
#   cwd outside any repo   -> allow. Nothing to compare against.
#   cwd in a DIFFERENT
#     project's checkout   -> allow. Running from devdoc, the plugin repo, or a second
#                             project is normal and is how the skill caller runs.
#   cwd in another checkout
#     of the SAME project  -> DIE, naming both trees. The Issue-553 shape. "Same
#                             project" is two clauses in order. Clause 1: a shared
#                             --git-common-dir (a linked git worktree). Clause 2: a
#                             separate CLONE — the second-clone shape, and the
#                             likeliest live divergence — decided in two steps:
#                             (2a) either side's origin, read as a local path, IS
#                             the other side's toplevel (-ef, both directions,
#                             before the empty-URL fail-open, #656); else (2b) an
#                             equal normalized `remote get-url origin`.
# STATED BLIND SPOT — the clone clause FAILS OPEN, by decision, when neither side's
# origin names the other side's toplevel AND either one side has no `origin` remote
# (the URLs read empty and the clause cannot decide) or the two origins differ past
# the cosmetic normalization below (they read as different projects). The run then
# PROCEEDS on ACTIVE_TREE_DIR. This comment is the one place that lists the
# surviving shapes, each by how it is held:
#   * suite-pinned (tests/suite-tree-guard.bats): one side has no `origin`;
#     distinct origins; a clone of a clone (its origin is a third tree).
#   * verified once (run by hand for #656 on 2026-10-01; not re-asserted by the
#     suite): different transports (ssh vs https); sibling clones of one origin
#     spelled differently; a clone of <P>/.git; the Windows file:///C:/... form;
#     file://<host>/...; a LINKED WORKTREE of <P> against a path clone of <P>
#     (the clone's origin names <P>'s main toplevel, not the worktree's); a
#     linked worktree of a clone whose origin is a literal RELATIVE path (it
#     resolves from the worktree's toplevel, not the clone's).
#   * not testable on one host: cross-environment spellings of one tree
#     (/mnt/c/... vs C:/...) beyond what -ef decides on the host that runs it.
# KNOWN FALSE-REFUSAL SHAPE (documented, not handled): a source_dir configured as a
# SUBDIRECTORY of a repo (monorepo subproject) makes cwd-inside-the-measured-tree
# look like clause 1. All configured projects are repo toplevels today; the
# active_guard_scope-style ancestor walk (active.sh fast path above) is the
# recorded follow-up (Issue-571's imPlan-potentialFutureEnhancements.md).
# A second one since #656: two separately configured projects, where one repo's
# origin is the other's tree by path, read as clones of one project and refuse
# each other, so "a DIFFERENT project's checkout -> allow" does not hold for that
# pair. The override covers it.
# In all fail-open shapes, the `tree:` line run-suite stamps is what makes the run
# legible after the fact — the guard is not the only mechanism, and must not be
# described as if it were.
ACTIVE_TREE_MISMATCH_TAG="TREE MISMATCH"

# Normalize a remote URL for comparison: trailing '/' and '.git' are cosmetic and
# differ between clones of one project. Nothing further is normalized on purpose —
# a transport difference is a real difference to this comparison (register
# Issue-548: compare the strings that are actually emitted, do not invent equalities).
_active_norm_url() { local u="${1%/}"; printf '%s' "${u%.git}"; }

# _active_origin_is <repo-toplevel> <raw origin of that repo> <other-toplevel>:
# rc 0 when the origin, read as a LOCAL PATH, is <other-toplevel> (#656). Identity
# is -ef only, never a string comparison.
#   * A relative origin resolves against the owning repo's toplevel, which is where
#     git resolves it (not $GIT_DIR, not the process cwd): hence the cd.
#   * An absolute origin (POSIX, or a Git Bash C:/...) ignores the cd.
#   * file:// is stripped because git stores it verbatim. The Windows file:///C:/...
#     form strips to /C:/..., which -ef cannot resolve: out of scope, fails open.
#   * Empty, or any other scheme://, is not a path: rc 1 before any cd.
# <other-toplevel> must be ABSOLUTE, since it is read after the cd; the callers
# pass git's --show-toplevel and the configured source_dir.
_active_origin_is() {
  local p="${2#file://}"
  case "$p" in ''|*://*) return 1 ;; esac
  ( cd "$1" 2>/dev/null && [ "$p" -ef "$3" ] )
}

# _active_git_env_clear: unsets the inherited git variables (the list worktree_git
# uses). Call it in a subshell only. An exported GIT_DIR or GIT_COMMON_DIR answers for
# its own repository, whatever directory git runs in: the scope guard would take one
# project's worktree for another's, and the tree guard would judge the wrong checkout
# (#658). _active_git <git args...> is git without them. The callers' own reads, such as
# run-suite.sh's `rev-parse HEAD`, are not covered.
_active_git_env_clear() { unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES; }
_active_git() ( _active_git_env_clear; "${DEVAGENT_GIT:-git}" "$@" )

# _active_common_root <dir>: canonical (pwd -P) path of <dir>'s repo COMMON dir.
# --git-common-dir is RELATIVE (".git") from a main worktree and ABSOLUTE from a
# linked one, so it must be resolved from inside <dir> and then canonicalized
# (measured on a scratch repo before this was written, #33; re-run in WSL
# 2026-08-07 — Issue-571's analysis/2026-08-07-probes.txt). Nonzero rc on failure.
# Two kinds of caller: the tree guard below, and the scope guard above (#658).
# CDPATH is emptied, not unset: unsetting a caller's `local CDPATH` uncovers the
# exported value.
_active_common_root() {
  # The common-dir is captured and tested non-empty BEFORE the cd: bash's
  # `cd ""` succeeds in place, so piping an empty rev-parse result straight
  # into cd silently yields the INPUT dir instead of failing — which routed
  # a not-a-repo tree past the warn branch into the clone clause's silent
  # fail-open (caught by the warn-branch test on its first WSL run).
  ( _active_git_env_clear
    CDPATH=""
    cd "$1" 2>/dev/null || exit 1
    _c="$("${DEVAGENT_GIT:-git}" rev-parse --git-common-dir 2>/dev/null)" || exit 1
    [ -n "$_c" ] || exit 1
    cd "$_c" 2>/dev/null || exit 1
    pwd -P )
}

active_guard_tree() {
  local label="${1:-devagent}"
  # Guard-before-resolve is programmer error, not a topology blind spot: an
  # unset ACTIVE_TREE_DIR must DIE, never silently no-op — a future caller
  # (e.g. the recorded commit/ship migration) that forgets the resolve call
  # would otherwise get an unguarded run that looks guarded (#571 redmr MINOR).
  [ -n "${ACTIVE_TREE_DIR:-}" ] \
    || die "$label: active_guard_tree called before active_tree_resolve — no tree is resolved, so there is nothing to guard; call active_tree_resolve first in the same shell (#571)"
  [ "${ACTIVE_TREE_FROM:-}" = "config" ] || return 0
  case "${DEVAGENT_TREE_GUARD_OVERRIDE:-}" in
    ''|0|false|no) : ;;
    *)             return 0 ;;
  esac
  local top c_cwd c_tree o_cwd o_tree u_cwd u_tree why remedy
  top="$(_active_git rev-parse --show-toplevel 2>/dev/null || true)"
  [ -n "$top" ] || return 0
  # identity by device+inode, NEVER string equality: `pwd` yields /c/src/...
  # where git yields C:/src/... (the #553 correction, active_context_project).
  [ "$top" -ef "$ACTIVE_TREE_DIR" ] && return 0
  # Clause 1 — linked worktree: both sides' common dirs via _active_common_root.
  c_cwd="$(_active_common_root "$top")" || c_cwd=""
  c_tree="$(_active_common_root "$ACTIVE_TREE_DIR")" || c_tree=""
  if [ -z "$c_cwd" ] || [ -z "$c_tree" ]; then
    warn "$label: could not compare \$PWD's checkout ($top) with the tree about to be measured ($ACTIVE_TREE_DIR) — proceeding on $ACTIVE_TREE_DIR; verify the artifact's head: before trusting it."
    return 0
  fi
  if [ "$c_cwd" -ef "$c_tree" ]; then
    why="a linked git worktree of the tree it would measure"
  else
    # Clause 2 — separate clone of the same project (2a then 2b, per the contract
    # above). In the URL leg, empty on either side means "cannot decide" and
    # PROCEEDS: the documented fail-open.
    o_cwd="$(_active_git -C "$top" remote get-url origin 2>/dev/null || true)"
    o_tree="$(_active_git -C "$ACTIVE_TREE_DIR" remote get-url origin 2>/dev/null || true)"
    if _active_origin_is "$top" "$o_cwd" "$ACTIVE_TREE_DIR"; then
      why="a separate clone of the same project (its origin '$o_cwd' is the tree it would measure)"
    elif _active_origin_is "$ACTIVE_TREE_DIR" "$o_tree" "$top"; then
      why="the origin of a separate clone of the same project (the tree it would measure has origin '$o_tree', which is this checkout)"
    else
      u_cwd="$(_active_norm_url "$o_cwd")"
      u_tree="$(_active_norm_url "$o_tree")"
      [ -n "$u_cwd" ] && [ -n "$u_tree" ] && [ "$u_cwd" = "$u_tree" ] || return 0
      why="a separate clone of the same project (origin $u_cwd)"
    fi
  fi
  remedy="$(_active_guard_remedy "$top")"
  die "$label: ${ACTIVE_TREE_MISMATCH_TAG} — \$PWD is inside the checkout '$top', but this would measure '$ACTIVE_TREE_DIR' (the configured source_dir; no worktree_path is visible to this read). '$top' is ${why}, so the evidence would be a true statement about a tree you are not working in (#571/#553). Re-run from '$ACTIVE_TREE_DIR', or record '$top' as this issue's tree $remedy, or override this single call with DEVAGENT_TREE_GUARD_OVERRIDE=1."
}

# _active_guard_remedy <top> — #879: the "record this tree" clause of the guard's
# refusal, naming the home(s) the next read and the next park actually use.
# Refusal path only: it costs one issue resolve and, when pinned, one
# active_issue read. A pinned/arg'd read uses [context.<id>] (#240); an unpinned
# one uses the top level; and while <id> is the shared active_issue the two must
# agree, because a park re-snapshots the table from the top level. A scan-guessed
# or unresolvable id is never named: the literal <issue> is printed instead.
_active_guard_remedy() {
  local top="$1" project="${ACTIVE_TREE_PROJECT:-}" res from id state ai
  state="$(state_path "$project" 2>/dev/null)" || state=""
  [ -n "$state" ] || state="the project's state file"
  # subshell: a die on a bad pin must not exit the caller mid-refusal
  res="$(active_resolve_issue_src "$project" "${ACTIVE_TREE_ARG:-}" >/dev/null 2>&1 \
        && printf '%s %s' "$ACTIVE_ISSUE_RESOLVED_FROM" "$ACTIVE_RESOLVED_ISSUE")" || res=""
  from="${res%% *}"; id="${res#* }"
  case "$from" in arg|env|state) ;; *) id="" ;; esac
  [ -n "$id" ] || id="<issue>"
  if [ "$from" = "arg" ] || [ "$from" = "env" ]; then
    ai="$(state_get "$project" active_issue 2>/dev/null || true)"
    if [ "$ai" != "$id" ]; then
      printf '%s' "(set worktree_path = '$top' under [context.$id].worktree_path in $state; $id is not the shared active_issue, so leave the top level alone)"
      return 0
    fi
  fi
  printf '%s' "(set worktree_path = '$top' in BOTH homes of $state, the top-level worktree_path and [context.$id].worktree_path: they must agree while $id is the shared active_issue, and a park re-snapshots the table from the top level)"
}
