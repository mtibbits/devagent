#!/usr/bin/env bash
# scripts/branch.sh — workflow step 8. Compute prefix from branch_prefix_map,
# baseline on default_baseline, optionally create a git worktree.
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
# shellcheck source=lib/paths.sh
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
# shellcheck source=lib/io.sh
. "$DEVAGENT_ROOT/scripts/lib/io.sh"
# shellcheck source=lib/config.sh
. "$DEVAGENT_ROOT/scripts/lib/config.sh"
# shellcheck source=lib/state.sh
. "$DEVAGENT_ROOT/scripts/lib/state.sh"
. "$DEVAGENT_ROOT/scripts/lib/active.sh"
# shellcheck source=lib/checklist.sh
. "$DEVAGENT_ROOT/scripts/lib/checklist.sh"
# shellcheck source=lib/log.sh
. "$DEVAGENT_ROOT/scripts/lib/log.sh"
# shellcheck source=lib/conn-diag.sh
. "$DEVAGENT_ROOT/scripts/lib/conn-diag.sh"
# shellcheck source=lib/baseline.sh
. "$DEVAGENT_ROOT/scripts/lib/baseline.sh"
. "$DEVAGENT_ROOT/scripts/lib/issue-resolve.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"

: "${DEVAGENT_GIT:=git}"

project="${1:-}"
[ -n "$project" ] || die "project required"
config_is_project "$project" || die "unknown project '$project'"

trust_entry_check "branch" "$project"
issue_resolve_or_exit "branch" "$project" "" "${2:-}" "${3:-}" dir strict
# #1098: from here $2 is the resolved full id (or empty).
set -- "$project" "$IRES_ID"
quarantine_guard "branch" "$project" "${2:-}"
issue_arg="${2:-}"
if [ -z "$issue_arg" ]; then
    # #240: mutating steps never act on a scan-GUESSED issue (the scan tier
    # can adopt a parked issue's checklist) — pin/state only, else die.
    # (stderr NOT suppressed: an invalid pin must die loudly here, F6.)
    active_resolve_issue_src "$project" || true
    if [ -z "$ACTIVE_RESOLVED_ISSUE" ] || [ "$ACTIVE_ISSUE_RESOLVED_FROM" = "scan" ]; then
        die "no active issue and no issue arg"
    fi
    issue_arg="$ACTIVE_RESOLVED_ISSUE"
fi
[ -n "$issue_arg" ] || die "no active issue and no issue arg"

# Extract numeric portion: Issue-676 → 676 ; Issue-Fork-42 → 42
issue_num="${issue_arg#Issue-}"
issue_num="${issue_num#Fork-}"

issue_dir="$(issue_context_dir "$project" "$issue_arg" 2>/dev/null || true)"
[ -d "$issue_dir" ] || die "issue dir not found: $issue_dir"
# #885: this step's row, found by NAME (numbers are positions a renumber moves);
# resolved before any work so a checklist without the row dies with nothing done.
self_num="$(checklist_step_num_by_name "$issue_dir/checklist.md" branch)" || die "no step named 'branch' in $issue_dir/checklist.md"

# #1076: a revision re-runs this step; check out the issue's recorded branch
# instead of cutting a new one. Non-worktree path only: a recorded worktree_path
# or use_worktree = true falls through unchanged (#944).
reuse=false
recorded_branch="$(state_ctx_get "$project" branch "$issue_arg")" \
    || die "cannot read [context.$issue_arg].branch (or worktree_path) from $(state_path "$project")"
case "$recorded_branch" in null|'""') recorded_branch="" ;; esac
if [ -n "$recorded_branch" ]; then
    recorded_wt="$(state_ctx_get "$project" worktree_path "$issue_arg")" \
        || die "cannot read [context.$issue_arg].branch (or worktree_path) from $(state_path "$project")"
    case "$recorded_wt" in null|'""') recorded_wt="" ;; esac
    reuse_use_worktree="$(config_get_project_field "$project" use_worktree 2>/dev/null || echo false)"
    if [ -z "$recorded_wt" ] && [ "$reuse_use_worktree" != "true" ]; then reuse=true; fi
fi
if [ "$reuse" = true ]; then
    source_dir="$(config_get_project_field "$project" source_dir)"
    [ -n "$source_dir" ] || die "no source_dir configured for '$project'"
    cd "$source_dir" || die "cannot enter source_dir '$source_dir'"
    # Three outcomes: 0 present, 1 absent, anything else = cannot tell.
    rc=0
    "$DEVAGENT_GIT" rev-parse --verify --quiet "refs/heads/$recorded_branch^{commit}" >/dev/null || rc=$?
    if [ "$rc" -eq 1 ]; then
        die "recorded branch '$recorded_branch' for $issue_arg does not exist in $source_dir; refusing to cut a new branch from the baseline (the issue's commits, and any open PR's, are on '$recorded_branch') — restore it with: git branch $recorded_branch <remote>/$recorded_branch (after a git fetch of the remote that carries it); or, to abandon those commits and cut a fresh branch from the baseline, set [context.$issue_arg].branch = \"\" in $(state_path "$project") (set it to \"\", do not delete it: a missing key reads the top-level branch while $issue_arg is the active issue)"
    elif [ "$rc" -ne 0 ]; then
        die "could not check whether recorded branch '$recorded_branch' exists in $source_dir (git rev-parse exited $rc); refusing to guess — fix the repository and re-run"
    fi
    # The recorded branch is authoritative (the open PR lives on it): per-issue
    # markers that would have changed a first run are warned about, not applied.
    if [ -r "$issue_dir/.devagent-baseline" ]; then
        marker_ref="$(tr -d '\n' < "$issue_dir/.devagent-baseline")"
        warn ".devagent-baseline ('$marker_ref') is not applied on a re-run: keeping recorded branch '$recorded_branch' and its recorded baseline_sha (to re-cut from the marker, delete the branch and set [context.$issue_arg].branch = \"\" in $(state_path "$project"))"
    fi
    if [ -r "$issue_dir/.devagent-type" ]; then
        marker_type="$(tr -d '\n' < "$issue_dir/.devagent-type")"
        marker_prefix="$(config_get_project_field "$project" "branch_prefix_map.$marker_type" 2>/dev/null || true)"
        if [ -n "$marker_prefix" ] && [ "$marker_prefix" != "${recorded_branch%%/*}" ]; then
            warn ".devagent-type '$marker_type' maps to prefix '$marker_prefix', but the recorded branch '$recorded_branch' keeps its name"
        fi
    fi
    # A refusal exits with git's code, via checkout_refused (#1075), before
    # anything is written or marked. --no-guess: never DWIM-recreate a vanished branch
    # from <remote>/<b>; --: a same-named path is not a pathspec; >&2: stdout
    # stays the bare branch name. --no-overwrite-ignore: refuse, never overwrite,
    # an ignored file the branch tracks (#1075).
    "$DEVAGENT_GIT" checkout --no-overwrite-ignore --no-guess "$recorded_branch" -- >&2 \
        || checkout_refused $?
    state_ctx_set_many "$project" "$issue_arg" \
      str last_step      "$self_num" \
      str last_step_name "branch"
    checklist_mark_by_name "$issue_dir/checklist.md" branch x
    log_append "$issue_dir" branch "reused $recorded_branch (recorded)${NOTE:+ — $NOTE}"
    echo "$recorded_branch"
    checklist_print_next_hint "$issue_dir/checklist.md"
    exit 0
fi

# Read issue type and title from marker files (written by /devagent:draft, step 2).
type_file="$issue_dir/.devagent-type"
title_file="$issue_dir/.devagent-title"
[ -r "$type_file" ]  || die "missing $type_file (issue type not classified)"
[ -r "$title_file" ] || die "missing $title_file (issue title not captured)"
issue_type="$(tr -d '\n' < "$type_file")"
title="$(tr -d '\n' < "$title_file")"

# Slugify: lowercase, non-alnum → '-', collapse, trim, cap 40 chars.
slug="$(printf '%s' "$title" \
    | tr '[:upper:]' '[:lower:]' \
    | sed -e 's/[^a-z0-9][^a-z0-9]*/-/g' -e 's/^-//' -e 's/-$//' \
    | cut -c1-40 \
    | sed 's/-$//')"

# Prefix lookup via direct dotted-key walk into the inline branch_prefix_map table.
prefix="$(config_get_project_field "$project" "branch_prefix_map.$issue_type" 2>/dev/null || true)"
[ -n "$prefix" ] || die "no prefix mapped for type '$issue_type'"

# #422: build the branch's issue component from the FULL arg (minus "Issue-",
# lowercased) so Issue-42 → 42 and Issue-Fork-42 → fork-42 get DISTINCT branch
# names. The bare $issue_num strips "Fork-" too and collapsed the twins onto one
# branch → `git worktree add -b` / `checkout -b` died "already exists". #332 fixed
# only the worktree leaf, not the branch name. Non-fork is unchanged (Issue-42 → 42).
branch_issue="$(printf '%s' "${issue_arg#Issue-}" | tr '[:upper:]' '[:lower:]')"
branch="$prefix/$branch_issue-$slug"
# #536: baseline resolution now lives in scripts/lib/baseline.sh (shared with
# spike.sh). Setter-globals, not `$(...)`: the resolver dies/warns and returns four
# values. Assign back into the historical lowercase names so every downstream
# reference below is untouched (behavior-preserving extraction).
baseline_resolve "$project" "$issue_dir"
baseline="$BASELINE_REF"
baseline_sha="$BASELINE_SHA"
baseline_override="$BASELINE_OVERRIDE"
source_dir="$BASELINE_SOURCE_DIR"

worktree_dir=""
use_worktree="$(config_get_project_field "$project" use_worktree 2>/dev/null || echo false)"
if [ "$use_worktree" = "true" ]; then
    worktree_root="$(config_get_project_field "$project" worktree_root 2>/dev/null || echo "$source_dir-wt")"
    # #332: leaf from the FULL issue arg (lowercased) so Issue-42 and
    # Issue-Fork-42 get distinct worktrees (issue-42 vs issue-fork-42). The bare
    # $issue_num strips "Fork-" and collapsed the twins onto one dir → the fork
    # twin's `git worktree add` failed "already exists". Non-fork leaf is
    # unchanged (Issue-42 → issue-42), so existing worktrees/state are intact.
    worktree_dir="$worktree_root/$(printf '%s' "$issue_arg" | tr '[:upper:]' '[:lower:]')"
    "$DEVAGENT_GIT" worktree add -b "$branch" "$worktree_dir" "$baseline_sha"
else
    # --no-overwrite-ignore (#1075): refuse, never overwrite, an ignored file the baseline tracks.
    "$DEVAGENT_GIT" checkout --no-overwrite-ignore -b "$branch" "$baseline_sha" \
        || checkout_refused $?
fi

# #96: one atomic transaction — a concurrent session can no longer observe
# branch from this issue paired with baseline_sha from another.
state_ctx_set_many "$project" "$issue_arg" \
  str branch         "$branch" \
  str baseline_sha   "$baseline_sha" \
  str worktree_path  "$worktree_dir" \
  str last_step      "$self_num" \
  str last_step_name "branch"

checklist_mark_by_name "$issue_dir/checklist.md" branch x
log_append "$issue_dir" branch "created $branch from $baseline$([ "$baseline_override" -eq 1 ] && printf ' (per-issue override)') ($baseline_sha)${NOTE:+ — $NOTE}"
echo "$branch"
checklist_print_next_hint "$issue_dir/checklist.md"
