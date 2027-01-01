#!/usr/bin/env bash
# scripts/park.sh — park an issue; clears active_issue if it was active.
# Spec §5.1 [P], §6.5.
# Usage: park.sh <project> [issue [--origin|--fork]] [--reason <text>]
# --reason (#962): one non-empty line, appended to the park's log entry. A third
# positional is refused: /devagent:park passes $ARGUMENTS unquoted, so an
# unquoted multi-word reason would otherwise overflow into it.

set -euo pipefail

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
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/log.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/active.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/issue-resolve.sh"

_park_usage() {
  echo "park.sh: usage: park.sh <project> [issue [--origin|--fork]] [--reason <text>]" >&2
  exit 2
}

main() {
  local project="" issue="" reason="" issue_flag="" prev=""
  local -a pos=()
  while (( $# )); do
    case "$1" in
      --reason)
        # A blank reason is refused below, so a set one means a repeated flag.
        (( $# >= 2 )) && [[ -z "$reason" ]] || _park_usage
        reason="$2"
        [[ -n "${reason//[[:space:]]/}" && "$reason" != *$'\n'* && "$reason" != *$'\r'* ]] || _park_usage
        prev=reason; shift 2 ;;
      --origin|--fork)
        # #1098: a source flag belongs to the issue positional just before it.
        [[ "$prev" == pos && ${#pos[@]} -eq 2 && -z "$issue_flag" ]] || _park_usage
        issue_flag="$1"; prev=flag; shift ;;
      --*) _park_usage ;;
      *) pos+=("$1"); prev=pos; shift ;;
    esac
  done
  (( ${#pos[@]} <= 2 )) || _park_usage
  project="${pos[0]:-}"
  issue="${pos[1]:-}"
  [[ -n "$project" ]] || die "project required"
  config_is_project "$project" || die "unknown project '$project'"
  # #1047: the id names a directory and a state key; refuse a malformed one
  # before the guard and before any write.
  [[ -z "$issue" ]] || _state_issue_id_ok "$issue" \
    || die "invalid issue id '$issue' (allowed: A-Za-z0-9 _ -)"

trust_entry_check "park" "$project"
# the tree park acts on (its raw devdoc_dir), not project_devdoc_dir's
issue_resolve_or_exit "park" "$project" "$(config_get_project_field "$project" devdoc_dir 2>/dev/null || true)" \
  "$issue" "$issue_flag" dir
  issue="$IRES_ID"
quarantine_guard "park" "$project" "$issue"
  local active devdoc
  active="$(state_get "$project" active_issue 2>/dev/null || true)"
  devdoc="$(config_get_project_field "$project" devdoc_dir)"
  if [[ -z "$issue" ]]; then
    # #240: a pinned session's bare park means ITS issue, not the shared one
    # (the active == issue gate below then naturally skips the shared-slot
    # writes when they are not its own).
    if [[ -n "${DEVAGENT_ACTIVE_ISSUE:-}" ]]; then
      issue="$(active_resolve_issue "$project")" \
        || die "could not resolve the pinned issue"
    else
      [[ -n "$active" && "$active" != "null" ]] \
        || die "no active issue and no issue arg"
      issue="$active"
    fi
  fi

  local issue_dir="${devdoc%/}/$issue"
  # A21: refuse a typo'd issue id. Parking a non-existent dir used to skip the
  # checklist mark but still write a [parked] entry, stranding junk that resume
  # can never satisfy. Dir-existence is now a precondition, not an optional branch.
  [[ -d "$issue_dir" ]] || die "issue dir not found: $issue_dir (typo in issue id?)"
  # #962: `operator question <NN>: …` is the hold's own park reason, and the log
  # entry is read back as that question's number. Only a hold writes it, after
  # its question STUCK is on disk; anywhere else it would skew or exhaust the
  # numbers.
  if [[ "$reason" =~ ^operator\ question\ [0-9] && "$(stuck_kind "$issue_dir")" != question ]]; then
    echo "park.sh: a reason starting 'operator question <NN>' is reserved for hold.sh" >&2
    exit 2
  fi
  local checklist="$issue_dir/checklist.md"
  if [[ -f "$checklist" ]]; then
    local cur was name entry="issue parked"
    # #962: an issue held on an operator question keeps its `[?]` row — no row
    # is marked `[P]`, so the question's row stays the one the hold marked.
    if [[ "$(stuck_kind "$issue_dir")" != question ]]; then
      cur="$(checklist_current_step "$checklist")"
      if [[ -n "$cur" && "$cur" != "done" ]]; then
        was="$(checklist_step_state "$checklist" "$cur" 2>/dev/null || true)"
        name="$(checklist_step_name "$checklist" "$cur" 2>/dev/null || true)"
        checklist_mark "$checklist" "$cur" "P"
        # #962: the earlier mark is recorded so hold.sh can return the row to it.
        # A re-park's `[P]` is not one: the first park's entry stays the last
        # that names the row.
        [[ -z "$was" || -z "$name" || "$was" == P ]] || entry+=" (row $cur $name was [$was])"
      fi
    fi
    [[ -z "$reason" ]] || entry+=": $reason"
    ( log_append "$issue_dir" "park" "$entry" ) 2>/dev/null || true
  fi

  state_add_parked "$project" "$issue"
  # #415: an operator park is BY DEFINITION not a displacement — clear any stale
  # displacement marker so a later re-pull GCs this park (fresh start, #98 MAJ-1)
  # instead of resurrecting old context. Load-bearing: closes the MAJ-1 hole at
  # the consumption point regardless of how a marker might have leaked in.
  state_remove_displaced "$project" "$issue"
  state_remove_released "$project" "$issue"   # #719: the same, for a release no pull has finished
  if [[ "$active" == "$issue" ]]; then
    state_context_save "$project" "$issue"
    state_unset "$project" active_issue
    state_unset "$project" issue_dir
    state_context_clear "$project"
  fi
  info "parked $issue"
}

main "$@"
