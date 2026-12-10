#!/usr/bin/env bash
# scripts/status.sh — multi-project dashboard. Spec §6.5.
# Usage: status.sh <project>      → one project
#        status.sh --all          → every configured project
#        status.sh                → every configured project (same as --all)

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
source "$PLUGIN_ROOT/scripts/lib/permission.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/devdoc-repo.sh"   # #1148: the not-pushed line
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"

# _devdoc_dir <project> (#1244): put the project's devdoc_dir, as the config
# gives it, in DEVDOC_DIR_OF[<project>] ("" when it gives none). Each config
# read is a python3 run and three readers want the value (the parked issues'
# question report, the capture questions, then _devdoc_lines), so it is read
# once and kept. Call it bare: a value kept inside `$( ... )` is lost.
declare -A DEVDOC_DIR_OF=()
_devdoc_dir() {
  [[ -z "${DEVDOC_DIR_OF[$1]+x}" ]] || return 0
  DEVDOC_DIR_OF[$1]="$(config_get_project_field "$1" devdoc_dir 2>/dev/null || true)"
}

# _capture_questions <project> (#965): what waits on the operator in the
# project's capture drafts, each directory <devdoc>/Captures/<slug>/ in the
# glob's order, as question_report_capture prints it, under one
# `  Capture questions:` line. The header is printed before the first line any
# capture has: a capture whose questions are all done has none, though its
# questions/ directory stays. A report that fails only warns, and the next
# capture is still read. The file tests come first (question_present): a
# capture with neither a STUCK nor a questions entry forks nothing, and the
# devdoc_dir is the read _devdoc_lines makes anyway.
_capture_questions() {
  local project="$1" devdoc d slug out header=0
  _devdoc_dir "$project"
  devdoc="${DEVDOC_DIR_OF[$project]}"
  [[ -n "$devdoc" ]] || return 0
  for d in "${devdoc%/}"/Captures/*/; do
    d="${d%/}"
    question_present "$d" || continue
    slug="${d##*/}"
    if ! out="$(question_report_capture "$project" "$slug" "$d" "    ")"; then
      warn "cannot list the questions of capture $slug"
      continue
    fi
    [[ -n "$out" ]] || continue
    if (( ! header )); then
      echo "  Capture questions:"
      header=1
    fi
    printf '%s\n' "$out"
  done
  return 0
}

_print_one() {
  local project="$1"
  echo "── $project ──"
  local active issue_dir
  active="$(state_get "$project" active_issue 2>/dev/null || true)"
  issue_dir="$(state_get "$project" issue_dir 2>/dev/null || true)"

  if [[ -z "$active" || "$active" == "null" ]]; then
    echo "  Active: (idle)"
  else
    local cur cur_state cur_name
    if [[ -f "$issue_dir/checklist.md" ]]; then
      cur="$(checklist_current_step "$issue_dir/checklist.md")"
      if [[ "$cur" == "done" ]]; then
        echo "  Active: $active — all steps complete"
      else
        cur_state="$(checklist_step_state "$issue_dir/checklist.md" "$cur")"
        cur_name="$(checklist_step_name "$issue_dir/checklist.md" "$cur")"
        echo "  Active: $active — step $cur ($cur_name) [$cur_state]"
      fi
    else
      echo "  Active: $active — (no checklist.md)"
    fi
    if [[ -n "$issue_dir" && -f "$issue_dir/STUCK" ]]; then
      local reason
      # The shared header reader (#909): verbatim, so a Reason holding ": " (a
      # watchdog STUCK's always does, #972) is not re-joined field by field.
      reason="$(stuck_header_value "$issue_dir/STUCK" Reason)" || reason=""
      echo "  STUCK: $reason"
    fi
    # #1244: what waits on the operator in the active issue. The file tests
    # come first: with neither a STUCK nor a questions/ directory, no fork.
    if [[ -n "$issue_dir" ]] && question_present "$issue_dir"; then
      question_report "$project" "$active" "$issue_dir" "    " \
        || warn "cannot list the questions of $issue_dir"
    fi
  fi

  local -a issues=()
  mapfile -t issues < <(state_list_parked "$project")
  if (( ${#issues[@]} )); then
    local joined
    printf -v joined '%s,' "${issues[@]}"
    echo "  Parked: ${joined%,}"
    # #1244: and in each parked issue, under the devdoc_dir this run reads once.
    _devdoc_dir "$project"
    if [[ -n "${DEVDOC_DIR_OF[$project]}" ]]; then
      question_report_parked --devdoc "${DEVDOC_DIR_OF[$project]}" "$project" "    " "${issues[@]}" \
        || warn "cannot list the questions of a parked issue of $project"
    fi
  fi
  _capture_questions "$project"
}

# _devdoc_lines <project>… — #1148: one line for each devDoc repository the named
# projects use that has commits not on origin, read from local refs only (no network
# call). A repository is in scope when it has an origin and at least one configured
# project with commit_devdoc = true uses it (the sync's scope, by repository), so a
# project whose own key is false can show its shared repository's line. A repository
# several projects share prints once. Called bare; prints nothing for a repository in
# sync, and nothing when git cannot read it. Each config read is a python3 run, so
# every project is read at most once, and scope reads stop once every needed
# repository is in scope.
_devdoc_lines() {
  local p dir top ref rc
  local -A top_of=() need=() inscope=() named=() seen=()
  for p in "$@"; do
    named[$p]=1
    _devdoc_dir "$p"; dir="${DEVDOC_DIR_OF[$p]}"
    [[ -n "$dir" ]] || continue
    devdoc_sync_repo "$dir" || continue
    top_of[$p]="$DEVDOC_SYNC_TOP"; need[$DEVDOC_SYNC_TOP]=1
  done
  (( ${#need[@]} > 0 )) || return 0
  for p in "$@"; do
    top="${top_of[$p]:-}"
    [[ -n "$top" && -z "${inscope[$top]+x}" ]] || continue
    if [[ "$(permission_value "$p" commit_devdoc)" == true ]]; then inscope[$top]=1; fi
  done
  for p in "${ALL_PROJECTS[@]}"; do
    (( ${#inscope[@]} < ${#need[@]} )) || break
    [[ -z "${named[$p]+x}" ]] || continue
    [[ "$(permission_value "$p" commit_devdoc)" == true ]] || continue
    dir="$(config_get_project_field "$p" devdoc_dir 2>/dev/null)" || continue
    [[ -n "$dir" ]] || continue
    devdoc_sync_repo "$dir" || continue
    [[ -z "${need[$DEVDOC_SYNC_TOP]+x}" ]] || inscope[$DEVDOC_SYNC_TOP]=1
  done
  for p in "$@"; do
    top="${top_of[$p]:-}"
    [[ -n "$top" && -n "${inscope[$top]+x}" && -z "${seen[$top]+x}" ]] || continue
    seen[$top]=1
    rc=0; ref="$("$DEVAGENT_GIT" -C "$top" symbolic-ref -q HEAD 2>/dev/null)" || rc=$?
    if [[ "$rc" -eq 1 ]]; then
      echo "devDoc $top: HEAD is detached, so the devDoc sync cannot run"
      continue
    fi
    [[ "$rc" -eq 0 && "$ref" == refs/heads/?* ]] || continue
    rc=0; devdoc_unpushed_text "$top" "${ref#refs/heads/}" || rc=$?
    [[ "$rc" -eq 1 ]] || echo "devDoc $top: $DEVDOC_UNPUSHED_TEXT"
  done
}

main() {
  local mode="all"
  local project=""
  case "${1:-}" in
    --all) mode="all" ;;
    "")    mode="all" ;;
    *)     mode="one"; project="$1" ;;
  esac

  local -a projects=()
  mapfile -t projects < <(config_list_projects 2>/dev/null || true)
  ALL_PROJECTS=("${projects[@]}")
  if (( ${#projects[@]} == 0 )); then
    echo "No projects configured. Add one to ~/.claude/devagent/config.toml."
    return 0
  fi

  case "$mode" in
    one)
      config_is_project "$project" || die "unknown project '$project'"
      _print_one "$project"
      _devdoc_lines "$project"
      ;;
    all)
      local p
      for p in "${projects[@]}"; do _print_one "$p"; done
      _devdoc_lines "${projects[@]}"
      ;;
  esac
}

main "$@"
