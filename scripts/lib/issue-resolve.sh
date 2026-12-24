#!/usr/bin/env bash
# scripts/lib/issue-resolve.sh — a bare issue number names the one existing
# full id (#1098). Requires paths.sh, io.sh, config.sh and state.sh sourced
# first; sources issue-source.sh (issue_source_take_flag, issue_source_default)
# and refusals.sh (trust_exit_code) on demand.
#
# Every function is a SETTER called bare, never inside $(...) (register
# Issue-120/282); gate on its rc, never on IRES_ERR being empty. Each resets
# every global it owns at entry.
#
#   issue_token_digits <tok>          rc 0 iff <tok> is all ASCII digits.
#   issue_token_class <project> <tok> IRES_CLASS, first match wins:
#       flag    exactly --origin or --fork
#       digits  all ASCII digits
#       other   empty, `--`, or a token _state_issue_id_ok refuses
#       full    the legacy Issue-N / Issue-Fork-N shape (no config read), or a
#               configured dir_prefix (longest first) plus a non-empty rest of
#               its backend's shape: github/gitlab/disk digits; jira digits or
#               a key ([A-Z][A-Z0-9_]*-N); any other backend digits only
#       other   anything else
#     rc 0; rc 2 + IRES_ERR when the config cannot be read (never `other`).
#   issue_resolve <project> <devdoc> <tok> [<next>] [<domain>] [strict]
#     IRES_ID, IRES_FLAG (origin|fork|""), IRES_TOOK_FLAG (1 when <next> was
#     the source flag), IRES_TRIED=(), IRES_FOUND=(), IRES_ERR.
#     <devdoc> is the tree the caller acts on; empty means project_devdoc_dir's,
#     read only on the digits path.
#     <domain>: dir (default; <devdoc>/<id> is a directory), parked (an entry
#     of state's [parked] table) or default (dir, else the flagged source's or
#     the default issue source's id: issues with no local directory).
#     A non-digits <tok> is returned unchanged and unvalidated, with no config
#     read and no probe. A bare number is expanded textually, once per source
#     that has a dir_prefix (or only the flagged one). rc 0 one match;
#     rc issue-not-found (14) none; rc issue-ambiguous (15) more than one;
#     rc 2 usage, an unreadable config or state, or a devdoc root that is not a
#     directory.
#   issue_resolve_or_exit <caller> <project> <devdoc> <tok> [<next>] [<domain>] [strict]
#     issue_resolve; on a nonzero rc prints `<caller>: $IRES_ERR` on stderr and
#     exits that rc.
#   issue_scope_words <project> <id>
#     IRES_SCOPE: `<project> <id>`, the words a printed command carries so that
#     it still names this issue when it runs (#884). `<project>` alone when no
#     command would read <id> back as an issue (class other: some legacy dirs),
#     where a printed id would be taken as a note or refused. rc 0.
#
# Plain assignments only at source time (bash 3.2-safe).

_IRES_LIB_DIR="${BASH_SOURCE[0]%/*}"

# The scripts that carry a column-0 issue_resolve_or_exit call: the census list
# (tests/quarantine-entry.bats holds it equal to the scripts, both directions).
# shellcheck disable=SC2034  # read by the census
ISSUE_RESOLVE_POINTS=(quarantine-check resume switch branch commit analyze comments
  mergemr mergetoall cleanup ship park revise catchup history depends milestones next)

_ires_need() {
  if ! declare -F issue_source_take_flag >/dev/null || ! declare -F issue_source_default >/dev/null; then
    # shellcheck source=/dev/null
    source "$_IRES_LIB_DIR/issue-source.sh"
  fi
  if ! declare -F trust_exit_code >/dev/null; then
    # shellcheck source=/dev/null
    source "$_IRES_LIB_DIR/refusals.sh"
  fi
}

issue_token_digits() {
  case "${1-}" in ''|*[!0123456789]*) return 1 ;; esac
}

# _ires_field <project> <origin|fork> <field>: SETTER _IRES_VAL (CRs dropped,
# empty when unset). rc 0 read, rc 2 + IRES_ERR unreadable.
_ires_field() {
  local section=issue_source rc=0
  [ "$2" = fork ] && section=issue_source_fork
  _IRES_VAL="$(config_get_project_field "$1" "$section.$3" 2>/dev/null)" || rc=$?
  case "$rc" in
    0) _IRES_VAL="${_IRES_VAL//$'\r'/}" ;;
    1) _IRES_VAL="" ;;
    *) _IRES_VAL=""
       IRES_ERR="could not read [project.$1.$section] $3 (config rc $rc)"
       return 2 ;;
  esac
}

# shellcheck disable=SC2034  # setter globals, read by the callers
issue_token_class() {
  local project="$1" tok="${2-}" which pfx be rest
  local -a pfxs=() srcs=()
  IRES_CLASS="" IRES_ERR=""
  case "$tok" in
    --origin|--fork) IRES_CLASS=flag; return 0 ;;
  esac
  if issue_token_digits "$tok"; then IRES_CLASS=digits; return 0; fi
  if [ -z "$tok" ] || [ "$tok" = -- ] || ! _state_issue_id_ok "$tok"; then
    IRES_CLASS=other
    return 0
  fi
  if [[ "$tok" =~ ^Issue(-Fork)?-[0-9]+$ ]]; then IRES_CLASS=full; return 0; fi
  config_prime_all
  for which in origin fork; do
    _ires_field "$project" "$which" dir_prefix || return 2
    [ -n "$_IRES_VAL" ] || continue
    pfxs+=("$_IRES_VAL") srcs+=("$which")
  done
  # longest prefix first; equal lengths keep the origin first, as parse_leaf does
  if [ "${#pfxs[@]}" -eq 2 ] && [ "${#pfxs[1]}" -gt "${#pfxs[0]}" ]; then
    pfxs=("${pfxs[1]}" "${pfxs[0]}") srcs=("${srcs[1]}" "${srcs[0]}")
  fi
  local i
  for i in "${!pfxs[@]}"; do
    pfx="${pfxs[$i]}"
    [ "${#tok}" -gt "${#pfx}" ] || continue
    [ "${tok:0:${#pfx}}" = "$pfx" ] || continue
    rest="${tok:${#pfx}}"
    # the backend is read only for a prefix the token carries
    _ires_field "$project" "${srcs[$i]}" backend || return 2
    be="${_IRES_VAL,,}"
    case "$be" in
      jira)
        if issue_token_digits "$rest" || [[ "$rest" =~ ^[A-Z][A-Z0-9_]*-[0-9]+$ ]]; then IRES_CLASS=full; return 0; fi ;;
      *)
        # github, gitlab, disk; and (narrowed, #1098) any backend with no rest rule
        if issue_token_digits "$rest"; then IRES_CLASS=full; return 0; fi ;;
    esac
  done
  IRES_CLASS=other
  return 0
}

# _ires_join <sep> <item>...: SETTER _IRES_JOINED.
_ires_join() {
  local sep="$1" x
  shift
  _IRES_JOINED=""
  for x in "$@"; do _IRES_JOINED+="${_IRES_JOINED:+$sep}$x"; done
}

# shellcheck disable=SC2034  # setter globals, read by the callers
issue_resolve() {
  local project="$1" devdoc="$2" tok="${3-}" next="${4-}" domain="${5:-dir}" strict="${6-}"
  local which id rc=0 code pfx_origin="" pfx_fork=""
  IRES_ID="" IRES_FLAG="" IRES_TOOK_FLAG=0 IRES_TRIED=() IRES_FOUND=() IRES_ERR=""
  _ires_need
  if [ -n "$next" ]; then
    issue_source_take_flag "$next" || { IRES_ERR="$ISRC_ERR"; return 2; }
    if [ -n "$ISRC_FLAG" ]; then
      if ! issue_token_digits "$tok"; then
        IRES_ERR="--origin and --fork apply only to a bare issue number, got '$tok'"
        return 2
      fi
      IRES_FLAG="$ISRC_FLAG" IRES_TOOK_FLAG=1
    fi
  fi
  if ! issue_token_digits "$tok"; then
    IRES_ID="$tok"
    return 0
  fi
  if [ "$strict" = strict ] && [ "$IRES_TOOK_FLAG" = 0 ]; then
    case "$next" in
      --) ;;
      -*) IRES_ERR="unknown option '$next' after a bare issue number (expected --origin or --fork)"
          return 2 ;;
    esac
  fi
  config_prime_all
  # one textual expansion per source with a dir_prefix (never arithmetic: 007
  # stays 007); equal prefixes give one
  local -a sources=(origin fork)
  [ -z "$IRES_FLAG" ] || sources=("$IRES_FLAG")
  for which in "${sources[@]}"; do
    _ires_field "$project" "$which" dir_prefix || return 2
    if [ "$which" = fork ]; then pfx_fork="$_IRES_VAL"; else pfx_origin="$_IRES_VAL"; fi
    if [ -z "$_IRES_VAL" ]; then
      if [ -n "$IRES_FLAG" ]; then
        IRES_ERR="--$IRES_FLAG names the $IRES_FLAG issue source of $project, which has no dir_prefix"
        return 2
      fi
      continue
    fi
    id="$_IRES_VAL$tok"
    [[ " ${IRES_TRIED[*]-} " == *" $id "* ]] || IRES_TRIED+=("$id")
  done
  # existence, per domain; every read is tri-state (unreadable is rc 2, never 14)
  case "$domain" in
    dir|default)
      # an empty <devdoc> is project_devdoc_dir's (DEVAGENT_TEST_DEVDOC first),
      # read here so a caller need not read the devdoc before its guard
      if [ -z "$devdoc" ]; then
        devdoc="$(project_devdoc_dir "$project" 2>/dev/null)" || {
          IRES_ERR="cannot resolve devdoc_dir for project '$project'"
          return 2
        }
      fi
      if [ ! -d "$devdoc" ]; then
        IRES_ERR="the devdoc root '$devdoc' of $project is not a directory"
        return 2
      fi
      for id in "${IRES_TRIED[@]}"; do
        [ -d "$devdoc/$id" ] && IRES_FOUND+=("$id")
      done ;;
    parked)
      local f keys k
      f="$(state_path "$project")" || { IRES_ERR="no state path for $project"; return 2; }
      if [ -e "$f" ] && [ "${#IRES_TRIED[@]}" -gt 0 ]; then
        rc=0
        keys="$(_state_toml list-keys "$f" parked 2>/dev/null)" || rc=$?
        case "$rc" in
          0) for id in "${IRES_TRIED[@]}"; do
               while IFS= read -r k; do
                 [ "$k" = "$id" ] && { IRES_FOUND+=("$id"); break; }
               done <<<"$keys"
             done ;;
          1) ;;
          *) IRES_ERR="could not read the [parked] table of $f (rc $rc); repair the state file"
             return 2 ;;
        esac
      fi ;;
    *)
      IRES_ERR="issue_resolve: unknown domain '$domain'"
      return 2 ;;
  esac
  if [ "${#IRES_FOUND[@]}" -eq 1 ]; then
    IRES_ID="${IRES_FOUND[0]}"
    return 0
  fi
  if [ "${#IRES_FOUND[@]}" -gt 1 ]; then
    _ires_join ' and ' "${IRES_FOUND[@]}"
    # two sources and a deduplicated IRES_TRIED: a tie is always exactly two
    local verb="both exist"
    [ "$domain" = parked ] && verb="are both parked"
    IRES_ERR="'$tok' is ambiguous for $project: $_IRES_JOINED $verb. Add --origin or --fork after the number, or pass the full id."
    if devagent_unattended; then
      IRES_ERR+=$'\n'"Unattended session: stop here. No issue was resolved, so write no STUCK."
    else
      IRES_ERR+=$'\n'"Ask the operator which issue was meant; do not guess."
    fi
    code="$(trust_exit_code issue-ambiguous)"
    return "$code"
  fi
  if [ "$domain" = default ]; then
    local src="$IRES_FLAG"
    if [ -z "$src" ]; then
      rc=0
      issue_source_default "$project" || rc=$?
      if [ "$rc" -ne 0 ]; then IRES_ERR="$ISRC_ERR"; return 2; fi
      src="$ISRC_DEFAULT"
    fi
    # the loop above already read $src's prefix (src is the flag or, unflagged,
    # one of both sources)
    local pfx="$pfx_origin"
    [ "$src" != fork ] || pfx="$pfx_fork"
    if [ -z "$pfx" ]; then
      IRES_ERR="the default issue source ($src) of $project has no dir_prefix, so '$tok' names no issue"
      return 2
    fi
    IRES_ID="$pfx$tok"
    return 0
  fi
  code="$(trust_exit_code issue-not-found)"
  if [ "${#IRES_TRIED[@]}" -eq 0 ]; then
    IRES_ERR="'$tok' names no issue for $project (no dir_prefix is configured, so a bare number names nothing)"
    return "$code"
  fi
  _ires_join ', ' "${IRES_TRIED[@]}"
  if [ "$domain" = parked ]; then
    IRES_ERR="'$tok' names no parked issue for $project (tried: $_IRES_JOINED)"
  else
    IRES_ERR="'$tok' names no issue for $project (tried: $_IRES_JOINED)"
  fi
  return "$code"
}

# shellcheck disable=SC2034  # setter global, read by the callers
issue_scope_words() {
  IRES_SCOPE="$1"
  if issue_token_class "$1" "${2-}" && [ "$IRES_CLASS" = full ]; then IRES_SCOPE="$1 $2"; fi
}

issue_resolve_or_exit() {
  local caller="$1" rc=0
  shift
  issue_resolve "$@" || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf '%s: %s\n' "$caller" "$IRES_ERR" >&2
    exit "$rc"
  fi
}
