#!/usr/bin/env bash
# wbs-estimate: the step-7 entry point (#754; spec §13.8). Copies the issue
# plan's confirmed estimate (`- Estimate (confirmed): {est: …, tok: …}`, the
# line tighten writes) onto the issue's WBS.md leaf through the one estimate
# write path, scripts/lib/wbs-estimate.py `write_estimates`: provenance keys
# (`est_src`, `tok_src`) and the ownership record WBS-ownership.jsonl beside
# WBS.md. Devagent replaces only a value it wrote and nobody touched since; an
# operator's value is kept, with one `kept` line.
#
#   wbs-estimate.sh confirm [project] [issue-id]
#
# Run by commands/tighten.md (step 7). Any other first word, a third
# positional, or any `--*` word prints usage and exits 2. The plan is read
# unlocked first; the write runs under the devDoc repository lock (#749),
# re-reading the plan, WBS.md and the record inside the hold. Every message
# goes to stderr as `wbs estimate: <line>` and to the issue's checklist log as
# `wbs_estimate: <line>`; a log failure is one warning and never fails the copy.
#
# Exit codes: 0 done (written, nothing to copy, or values kept; also no
# WBS.md); 1 nothing written (the lock, an unreadable WBS.md or record, a
# refused or failed write, a malformed estimate line that is not the confirmed
# line) — logged as `wbs_estimate: skipped (<cause>); re-run: …`; 2 usage,
# unknown project, unset devdoc_dir, no issue; 3 the confirmed line itself is
# malformed (fix it and run again). Trust (9, 10) and quarantine (11)
# refusals keep their codes.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=lib/paths.sh
source "$SCRIPT_DIR/lib/paths.sh"
# shellcheck source=lib/io.sh
source "$SCRIPT_DIR/lib/io.sh"
# shellcheck source=lib/config.sh
source "$SCRIPT_DIR/lib/config.sh"
# shellcheck source=lib/state.sh
source "$SCRIPT_DIR/lib/state.sh"
# shellcheck source=lib/active.sh
source "$SCRIPT_DIR/lib/active.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/trust.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/quarantine.sh"
# shellcheck source=lib/devdoc-repo.sh
source "$SCRIPT_DIR/lib/devdoc-repo.sh"   # #749: the devDoc repository lock
# shellcheck source=lib/log.sh
source "$SCRIPT_DIR/lib/log.sh"

usage() {
  printf 'usage: wbs-estimate.sh confirm [project] [issue-id]\n' >&2
  exit 2
}

(( $# >= 1 )) && [[ "$1" == confirm ]] || usage
shift
for arg in "$@"; do
  [[ "$arg" != --* ]] || usage
done
(( $# <= 2 )) || usage
project_arg="${1:-}"
issue_arg="${2:-}"

active_resolve_project_try "$project_arg" || exit 2
project="$ACTIVE_RESOLVED_PROJECT"
if ! config_is_project "$project"; then
  printf "wbs estimate: unknown project '%s'\n" "$project" >&2
  exit 2
fi
active_guard_scope "wbs estimate"
trust_entry_check "wbs-estimate" "$project"
quarantine_guard_marker "wbs-estimate" "$project" "$issue_arg"
devdoc_dir="$(expand_tilde "$(config_get_project_field "$project" devdoc_dir 2>/dev/null || true)")"
if [[ -z "$devdoc_dir" ]]; then
  printf 'wbs estimate: devdoc_dir not configured for %s\n' "$project" >&2
  exit 2
fi
issue_dir="$(issue_context_dir "$project" "$issue_arg" 2>/dev/null || true)"
if [[ -z "$issue_dir" || ! -d "$issue_dir" ]]; then
  printf 'wbs estimate: no issue resolved for %s (pass the issue id)\n' "$project" >&2
  exit 2
fi
issue="$(basename -- "$issue_dir")"

wbs="$devdoc_dir/WBS.md"
[[ -f "$wbs" ]] || exit 0

engine="$PLUGIN_ROOT/scripts/lib/wbs-estimate.py"
plan="$issue_dir/imPlan.md"
rerun="bash $PLUGIN_ROOT/scripts/wbs-estimate.sh confirm $project $issue"
lines_file="$(mktemp)"
# ONE EXIT trap: the #749 lock (held only around the write) and the temp file.
trap 'devdoc_lock_release; rm -f "$lines_file"' EXIT
wbs_sources_env "$project" WBS_EST
src_env=("${WBS_SOURCES_ENV[@]}")

# _log_messages: append each message line to the issue's checklist log. Every
# failure (no checklist, no `## Log`, a bad line) is one warning, never fatal.
_log_messages() {
  local line cl="$issue_dir/checklist.md"
  [[ -s "$lines_file" ]] || return 0
  if [[ ! -f "$cl" ]] || ! grep -q '^## Log' "$cl"; then
    printf 'wbs estimate: WARNING: could not log to %s (no checklist or no ## Log section)\n' "$cl" >&2
    return 0
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    line="${line//$'\n'/ }"
    [[ -n "$line" ]] || continue
    ( log_append "$issue_dir" wbs_estimate "$line" ) 2>/dev/null \
      || printf 'wbs estimate: WARNING: could not log to %s: %s\n' "$cl" "$line" >&2
  done < "$lines_file"
}

# _skipped <cause>: the exit-1 record of a skipped copy and its re-run line.
_skipped() {
  printf 'skipped (%s); re-run: %s\n' "$1" "$rerun" >> "$lines_file"
  printf 'wbs estimate: skipped (%s); re-run: %s\n' "$1" "$rerun" >&2
}

rc=0
env "${src_env[@]}" WBS_EST_LINES="$lines_file" DEVDOC_DIR="$devdoc_dir" \
  python3 "$engine" plan "$plan" "$issue" || rc=$?
case "$rc" in
  5) ;;                 # a confirmed estimate to copy
  0|3) _log_messages; exit "$rc" ;;
  *)
    _skipped "$(tail -n 1 "$lines_file" 2>/dev/null | tr -d '\r' || true)"
    _log_messages
    exit 1 ;;
esac

if ! devdoc_lock_acquire "$devdoc_dir" "$issue" "$rerun"; then
  _skipped "devdoc lock not taken"
  _log_messages
  exit 1
fi
rc=0
env "${src_env[@]}" WBS_EST_LINES="$lines_file" DEVDOC_DIR="$devdoc_dir" \
  python3 "$engine" confirm "$plan" "$wbs" "$issue" || rc=$?
devdoc_lock_release
case "$rc" in
  0|3) _log_messages; exit "$rc" ;;
  *)
    _skipped "$(tail -n 1 "$lines_file" 2>/dev/null | tr -d '\r' || true)"
    _log_messages
    exit 1 ;;
esac
