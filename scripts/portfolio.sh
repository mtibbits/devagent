#!/usr/bin/env bash
# scripts/portfolio.sh — #726. Write one portfolio document (schema v1.4,
# docs/portfolio-schema.md) over every configured project's WBS.md.
# Usage: portfolio.sh [--out PATH | --ready]
#
# --ready (#727) builds the same document in memory, without actuals, and
# prints one TSV line per ready leaf (project, issue, est, text) instead of
# writing it.
#
# Read-only over every devdoc: it writes the one document and nothing else (no
# WBS.md, no state, no devdoc file); under --ready it writes nothing at all.
# It acts on no single issue and calls no tracker or code host, so it is not a
# trust or resolver entry point, like status.sh. The default output sits under
# devagent's home, outside every devdoc and checkout: the document names
# private projects, and cleanup publishes whatever lies under a devdoc_dir.
#
# The projects reach scripts/lib/portfolio.py as indexed environment variables
# (PORTFOLIO_PROJECT_COUNT, PORTFOLIO_NAME_<i>, and PORTFOLIO_DEVDOC_<i>,
# PORTFOLIO_SOURCE_<i>, PORTFOLIO_WORKTREE_<i> when configured; #1050:
# PORTFOLIO_WORKTREE_<i> is also set to <source_dir>-wt when worktree_root is
# unset or empty, by worktree_root_rule), so no path can collide with a
# delimiter. #890 adds PORTFOLIO_MODEL_THINKING_<i>,
# PORTFOLIO_MODEL_CHECKING_<i> and PORTFOLIO_MODEL_DEFAULT_<i>, the project's
# raw step_models.thinking/.checking/.default (set when the key exists, even
# empty; a key whose value is not a string, e.g. a table, is exported as
# <unreadable>), which the per-leaf `models` field falls back to. #963 adds
# PORTFOLIO_STATE_STATUS_<i> (absent: no file at <devagent_home>/state/<p>.toml;
# read; unreadable: `_toml.py list-keys` exit 2, a load failure, or 3, a
# `parked` that is not a table) and, under read, PORTFOLIO_PARKED_<i>: the
# file's `[parked]` keys, one per line. The state file is read, never written.
# Each project's own devdoc_dir is read: never the test-only override that maps
# every project to one devdoc.
#
# #1046: before portfolio.py it makes three python3 starts whatever the
# project count: validate, one get-each for every project's fields
# (config_prime_each) and one list-keys-many for every step_models table and
# state file (config_prime_list_keys); the loop below reads through that memo
# (config.sh), which is not exported, so portfolio.py never sees it. A memo hit
# prints nothing on stderr where a table-valued path field printed _toml.py's
# line; the PORTFOLIO_* values are the same.
#
# Exit: 0 written (or printed, under --ready); 1 config missing or invalid;
# 2 usage error (--ready with --out included), refused path, or unwritable
# path; 3 self-check failed, nothing written or printed.

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"

USAGE="usage: portfolio.sh [--out PATH | --ready]"

usage_error() {
  [[ -n "${1:-}" ]] && echo "portfolio: $1" >&2
  echo "$USAGE" >&2
  exit 2
}

out=""
ready=""
while (( $# > 0 )); do
  case "$1" in
    -h|--help)
      echo "$USAGE"
      exit 0
      ;;
    --out)
      [[ -n "${2:-}" ]] || usage_error "--out needs a path"
      out="$2"
      shift 2
      ;;
    --out=*)
      out="${1#--out=}"
      [[ -n "$out" ]] || usage_error "--out needs a path"
      shift
      ;;
    --ready)
      ready=1
      shift
      ;;
    --*)
      usage_error "unknown flag '$1'"
      ;;
    *)
      usage_error "unexpected argument '$1'"
      ;;
  esac
done
[[ -n "$ready" && -n "$out" ]] && usage_error "--ready writes no document; drop --out"

# #735: the document now carries session ids, cwd slugs and unassigned working
# directories (the actuals slots), so an --out inside any git work tree is
# refused, as actuals.sh refuses its own. Fail closed: the nearest existing
# ancestor must be outside every repository by git's own answer.
_out_outside_git() {
  local anc err rc=0
  anc="$(dirname -- "$1")"
  while [[ ! -d "$anc" && "$anc" != "$(dirname -- "$anc")" ]]; do anc="$(dirname -- "$anc")"; done
  err="$(unset "${!GIT_@}"; GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 LC_ALL=C \
          GIT_DISCOVERY_ACROSS_FILESYSTEM=1 "${DEVAGENT_GIT:-git}" -C "$anc" rev-parse --is-inside-work-tree \
          2>&1 >/dev/null)" || rc=$?
  (( rc == 0 )) && usage_error "--out is inside a git work tree ($anc); the document lists session ids and working directories"
  (( rc == 128 )) && [[ "$err" == *"not a git repository"* ]] && return 0
  usage_error "cannot tell whether --out ($anc) is inside a git work tree (${err:-rc $rc}); refusing"
}
[[ -n "$out" ]] && _out_outside_git "$out"

# _pf_state_absent <state-file>: 0 when the project has no state file — none
# at the path, and the state directory absent or searchable (one that exists
# but cannot be searched hides the file from -e, so it is not "absent"). The
# pre-pass and the loop share it.
_pf_state_absent() {
  local sd="${1%/*}"
  [[ ! -e "$1" && ! -L "$1" ]] && { [[ ! -e "$sd" ]] || [[ -d "$sd" && -x "$sd" ]]; }
}

config_load
# The manifest is this script's alone: an inherited PORTFOLIO_* var would fill a gap.
unset "${!PORTFOLIO_@}"
# #735: build copies <devagent_home>/actuals.json (scripts/actuals.sh) into the
# actuals slots; it only reads the file.
PORTFOLIO_ACTUALS="$(devagent_home)/actuals.json"
export PORTFOLIO_ACTUALS
# #1046: every field the loop reads, for every project, in one start
config_prime_each devdoc_dir source_dir worktree_root \
  step_models.thinking step_models.checking step_models.default
list="$(config_list_projects)" || die "cannot list the projects in $(config_path)"
if [[ -n "$ready" ]]; then
  args=(ready)
else
  args=(build --out "${out:-$(devagent_home)/portfolio/portfolio.json}")
fi

cfg="$(config_path)"
# #1046: every list-keys the loop makes, in one start: each project's
# step_models table and its three keys as tables, then each existing state
# file's [parked]. sfs[] keeps each project's state path for the loop.
lk=("$cfg") lk_state=() sfs=()
while IFS= read -r p; do
  [[ -n "$p" ]] || continue
  lk+=("project.$p.step_models" "project.$p.step_models.thinking"
       "project.$p.step_models.checking" "project.$p.step_models.default")
  sf="$(state_path "$p")"
  sfs+=("$sf")
  _pf_state_absent "$sf" || lk_state+=(--file "$sf" parked)
done <<< "$list"
config_prime_list_keys "${lk[@]}" "${lk_state[@]}"

i=0
while IFS= read -r p; do
  [[ -n "$p" ]] || continue
  export "PORTFOLIO_NAME_$i=$p"
  for pair in devdoc_dir:DEVDOC source_dir:SOURCE worktree_root:WORKTREE; do
    field="${pair%%:*}"
    var="PORTFOLIO_${pair##*:}_$i"
    if v="$(config_get_project_field "$p" "$field")"; then
      export "$var=$v"
    else
      rc=$?
      [[ $rc -eq 1 ]] || die "cannot read $field of project '$p' (rc $rc)"
    fi
  done
  # #1050 item 6: the worktree root trust applies, so an unset or empty
  # worktree_root rails <source_dir>-wt.
  wt="PORTFOLIO_WORKTREE_$i" src="PORTFOLIO_SOURCE_$i"
  if v="$(worktree_root_rule "${!wt-}" "${!src-}")"; then
    export "$wt=$v"
  fi
  # Stderr-quiet, as step_models_tier reads them. With no step_models table no
  # key exists, so the table is probed first. list-keys of the table names its
  # scalar and array keys; _toml.py get exits 1 on an array of tables, and a
  # sub-table is not listed but list-keys of it succeeds. Either is exported
  # as <unreadable>.
  if model_keys="$(config_list_keys "$cfg" "project.$p.step_models" 2>/dev/null)"; then
    for pair in thinking:THINKING checking:CHECKING default:DEFAULT; do
      key="${pair%%:*}"
      var="PORTFOLIO_MODEL_${pair##*:}_$i"
      if grep -Fxq -- "$key" <<< "$model_keys"; then
        if v="$(config_get_project_field "$p" "step_models.$key" 2>/dev/null)"; then
          export "$var=$v"
        else
          rc=$?
          [[ $rc -eq 1 ]] || die "cannot read step_models.$key of project '$p' (rc $rc)"
          export "$var=<unreadable>"
        fi
      elif config_list_keys "$cfg" "project.$p.step_models.$key" > /dev/null 2>&1; then
        export "$var=<unreadable>"
      fi
    done
  fi
  # #963: the project's devagent state, for issues[].parked and rule 1. Only
  # existence is pre-gated, so a dangling link or a directory reaches the
  # parser and reads unreadable (fail closed). A state directory that exists
  # but cannot be searched hides the file from -e, so it is not "absent"
  # either. state_list_parked is not reused: it returns nothing on an
  # unreadable file, which would fail open.
  sf="${sfs[$i]}"
  if _pf_state_absent "$sf"; then
    export "PORTFOLIO_STATE_STATUS_$i=absent"
  else
    rc=0; keys="$(config_list_keys "$sf" parked 2>/dev/null)" || rc=$?
    case "$rc" in
      0) export "PORTFOLIO_STATE_STATUS_$i=read" "PORTFOLIO_PARKED_$i=$keys" ;;
      1) export "PORTFOLIO_STATE_STATUS_$i=read" ;;   # no [parked] table: none parked
      *) export "PORTFOLIO_STATE_STATUS_$i=unreadable" ;;   # 2 load failure, 3 not a table
    esac
  fi
  i=$((i + 1))
done <<< "$list"
export PORTFOLIO_PROJECT_COUNT="$i"

exec python3 "$PLUGIN_ROOT/scripts/lib/portfolio.py" "${args[@]}"
