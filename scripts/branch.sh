#!/usr/bin/env bash
# scripts/branch.sh — workflow step 8. Compute prefix from branch_prefix_map,
# baseline on default_baseline, optionally create a git worktree.
# An issue with a recorded worktree is branched in that tree, never in source_dir (#944).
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
# shellcheck source=lib/worktree.sh
. "$DEVAGENT_ROOT/scripts/lib/worktree.sh"
# shellcheck source=lib/checklist.sh
. "$DEVAGENT_ROOT/scripts/lib/checklist.sh"
# shellcheck source=lib/log.sh
. "$DEVAGENT_ROOT/scripts/lib/log.sh"
# shellcheck source=lib/conn-diag.sh
. "$DEVAGENT_ROOT/scripts/lib/conn-diag.sh"
# shellcheck source=lib/upstream.sh
. "$DEVAGENT_ROOT/scripts/lib/upstream.sh"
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

# _warn_markers_not_applied <re-cut prefix>: on a re-run the recorded branch is authoritative
# (the open PR lives on it): per-issue markers that would have changed a first run are
# warned about, not applied.
_warn_markers_not_applied() {
    local marker_ref marker_type marker_prefix
    if [ -r "$issue_dir/.devagent-baseline" ]; then
        marker_ref="$(tr -d '\n' < "$issue_dir/.devagent-baseline")"
        warn ".devagent-baseline ('$marker_ref') is not applied on a re-run: keeping recorded branch '$recorded_branch' and its recorded baseline_sha (to re-cut from the marker, ${1}delete the branch and set [context.$issue_arg].branch = \"\" in $(state_path "$project"))"
    fi
    if [ -r "$issue_dir/.devagent-type" ]; then
        marker_type="$(tr -d '\n' < "$issue_dir/.devagent-type")"
        marker_prefix="$(config_get_project_field "$project" "branch_prefix_map.$marker_type" 2>/dev/null || true)"
        if [ -n "$marker_prefix" ] && [ "$marker_prefix" != "${recorded_branch%%/*}" ]; then
            warn ".devagent-type '$marker_type' maps to prefix '$marker_prefix', but the recorded branch '$recorded_branch' keeps its name"
        fi
    fi
}

# _finish <branch> <log text> [<type key value>...]: the end of every run. Writes the step
# pointer and any extra state in one transaction, so a concurrent session never sees this
# issue's branch beside another's baseline_sha (#96); marks the row, and exits 0.
_finish() {
    local on="$1" text="$2"; shift 2
    state_ctx_set_many "$project" "$issue_arg" "$@" \
      str last_step      "$self_num" \
      str last_step_name "branch"
    checklist_mark_by_name "$issue_dir/checklist.md" branch x
    log_append "$issue_dir" branch "$text${NOTE:+ — $NOTE}"
    echo "$on"
    checklist_print_next_hint "$issue_dir/checklist.md" "$project" "$issue_arg"
    exit 0
}

# What the issue has recorded. This is the only read of worktree_path here, so every
# decision below agrees on it: a record that is source_dir itself reads as none (#944).
recorded_branch="$(state_ctx_get "$project" branch "$issue_arg")" \
    || die "cannot read [context.$issue_arg].branch (or worktree_path) from $(state_path "$project")"
case "$recorded_branch" in null|'""') recorded_branch="" ;; esac
rc=0
recorded_wt="$(worktree_recorded "$project" "$issue_arg")" || rc=$?
[ "$rc" -le 1 ] || die "cannot read [context.$issue_arg].branch (or worktree_path) from $(state_path "$project")"

# #1076: a revision re-runs this step; check out the issue's recorded branch
# instead of cutting a new one. With a recorded worktree the block after this one
# decides; use_worktree = true with none recorded falls through to a first run.
reuse=false
if [ -n "$recorded_branch" ] && [ -z "$recorded_wt" ]; then
    reuse_use_worktree="$(config_get_project_field "$project" use_worktree 2>/dev/null || echo false)"
    [ "$reuse_use_worktree" = "true" ] || reuse=true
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
    _warn_markers_not_applied ""
    # A refusal exits with git's code, via checkout_refused (#1075), before
    # anything is written or marked. --no-guess: never DWIM-recreate a vanished branch
    # from <remote>/<b>; --: a same-named path is not a pathspec; >&2: stdout
    # stays the bare branch name. --no-overwrite-ignore: refuse, never overwrite,
    # an ignored file the branch tracks (#1075).
    "$DEVAGENT_GIT" checkout --no-overwrite-ignore --no-guess "$recorded_branch" -- >&2 \
        || checkout_refused $?
    _finish "$recorded_branch" "reused $recorded_branch (recorded)"
fi

# #944: with a recorded worktree, step 8 acts in that tree whatever use_worktree says, and
# never falls back to source_dir. Each refusal below comes before anything is written.
# _wt_decide <expected branch>: settle every case but a detached tree with no recorded
# branch and no branch of that name, which returns so that it is created further down.
_wt_decide() {
    local expected="$1" baseline_sha free=""
    [ -z "$recorded_branch" ] || free="$(worktree_free_branch "$recorded_wt" "$recorded_branch" "$recorded_wt")"
    if [ "$wt_head" = "$expected" ]; then
        [ -z "$recorded_branch" ] || _warn_markers_not_applied "run git -C '$recorded_wt' checkout --detach, "
        baseline_sha="$(state_ctx_get "$project" baseline_sha "$issue_arg" 2>/dev/null || true)"
        case "$baseline_sha" in ''|null|'""')
            warn "$wt_is on branch '$expected', but no baseline_sha is recorded and later steps need one; compute it with: bash $DEVAGENT_ROOT/scripts/rebaseline.sh $project $issue_arg" ;;
        esac
        _finish "$expected" "reused $expected (recorded worktree $recorded_wt)" str branch "$expected"
    elif [ -n "$wt_head" ]; then
        die "$wt_is on branch '$wt_head', not the issue branch '$expected'; refusing to switch it (#944) — if nothing else uses that tree, run: ${free}git -C '$recorded_wt' checkout ${recorded_branch:---detach}, then re-run"
    elif [ -n "$recorded_branch" ]; then
        die "$wt_is detached, but branch '$recorded_branch' is already recorded; refusing to cut a second one (#944) — run: ${free}git -C '$recorded_wt' checkout $recorded_branch (restore it first if it is gone: git -C '$recorded_wt' branch $recorded_branch <remote>/$recorded_branch), then re-run; or, to abandon its commits, delete the branch and set [context.$issue_arg].branch = \"\" in $(state_path "$project") (do not delete the key)"
    elif worktree_git "$recorded_wt" rev-parse --verify --quiet "refs/heads/$expected^{commit}" >/dev/null; then
        free="$(worktree_free_branch "$recorded_wt" "$expected" "$recorded_wt")"
        die "$wt_is detached, and the issue branch '$expected' already exists but is not recorded; refusing to take it over (#944) — to keep it, run: ${free}git -C '$recorded_wt' checkout $expected, then re-run; or, to give up its commits, run: ${free}git -C '$recorded_wt' branch -D $expected, then re-run"
    fi
}
if [ -n "$recorded_wt" ]; then
    wt_is="recorded worktree '$recorded_wt' for $issue_arg is"
    source_dir="$(config_get_project_field "$project" source_dir)"
    [ -n "$source_dir" ] || die "no source_dir configured for '$project'"
    worktree_live "$source_dir" "$recorded_wt" \
        || die "$wt_is not a live worktree or recognised clone of $project; refusing to branch in source_dir instead (#944) — $(worktree_dead_remedy "$project" "$issue_arg" "$recorded_wt")"
    # The flag, not the user's status.showUntrackedFiles, decides what counts as dirty.
    wt_dirty="$(worktree_git "$recorded_wt" status --porcelain --untracked-files=normal)" \
        || die "could not read the state of recorded worktree '$recorded_wt' for $issue_arg (git status failed); refusing to guess"
    [ -z "$wt_dirty" ] \
        || die "recorded worktree '$recorded_wt' for $issue_arg has uncommitted or untracked files; refusing to branch over them (#944). They may be the operator's: do not delete or overwrite them. Commit or move them (git -C '$recorded_wt' status lists them), then re-run"
    wt_head="$(worktree_head_branch "$recorded_wt")" \
        || die "could not read which branch recorded worktree '$recorded_wt' for $issue_arg is on; refusing to guess"
    # A recorded branch settles it here: a revision needs no type or title marker.
    [ -z "$recorded_branch" ] || _wt_decide "$recorded_branch"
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
[ -z "$recorded_wt" ] || _wt_decide "$branch"
# #536: baseline resolution now lives in scripts/lib/baseline.sh (shared with
# spike.sh). Setter-globals, not `$(...)`: the resolver dies/warns and returns five
# values. Assign back into the historical lowercase names so every downstream
# reference below is untouched (behavior-preserving extraction).
baseline_resolve "$project" "$issue_dir" ${recorded_wt:+no-fallback}
baseline="$BASELINE_REF"
baseline_sha="$BASELINE_SHA"
baseline_override="$BASELINE_OVERRIDE"
source_dir="$BASELINE_SOURCE_DIR"

worktree_dir=""
use_worktree="$(config_get_project_field "$project" use_worktree 2>/dev/null || echo false)"
if [ -n "$recorded_wt" ]; then
    worktree_dir="$recorded_wt"
    # A separate clone does not share source_dir's objects, and the baseline was just
    # fetched there. This brings the commit over and moves no ref in the clone.
    if [ "$WORKTREE_KIND" = clone ] && ! worktree_git "$worktree_dir" cat-file -e "$baseline_sha^{commit}" 2>/dev/null; then
        worktree_git "$worktree_dir" fetch --quiet --no-tags --no-write-fetch-head "$source_dir" "$baseline_sha" \
            || die "the baseline commit $baseline_sha is not in the clone '$worktree_dir' and could not be fetched from $source_dir; run git -C '$worktree_dir' fetch, then re-run"
    fi
    worktree_git "$worktree_dir" checkout --no-overwrite-ignore -b "$branch" "$baseline_sha" \
        || checkout_refused $?
elif [ "$use_worktree" = "true" ]; then
    worktree_dir="$(worktree_path_for "$project" "$issue_arg")" \
        || die "no source_dir configured for '$project'"
    "$DEVAGENT_GIT" worktree add -b "$branch" "$worktree_dir" "$baseline_sha"
else
    # --no-overwrite-ignore (#1075): refuse, never overwrite, an ignored file the baseline tracks.
    "$DEVAGENT_GIT" checkout --no-overwrite-ignore -b "$branch" "$baseline_sha" \
        || checkout_refused $?
fi

# #843: the baseline may be behind (baseline_resolve said why). The remedy is printed here
# because it needs the new branch's tree; rebaseline.sh reads only default_baseline. In a
# separate clone '$baseline' can be another branch (cloned from source_dir by path, it is
# source_dir's own main): nothing is merged there (#72).
if [ -n "$BASELINE_NOT_REFRESHED" ]; then
    base_remote="${baseline%%/*}"
    if [ "$baseline_override" -eq 1 ] || { [ -n "$recorded_wt" ] && [ "$WORKTREE_KIND" = clone ]; }; then
        warn "once '$base_remote' can be fetched: git -C '$source_dir' fetch $base_remote, then compare '$baseline' there with the commit used, ${baseline_sha:0:7}"
    else
        warn "to pick up newer commits once '$base_remote' can be fetched, before the first commit: git -C '${worktree_dir:-$source_dir}' fetch $base_remote && git -C '${worktree_dir:-$source_dir}' merge --ff-only $baseline, then bash '$DEVAGENT_ROOT/scripts/rebaseline.sh' $project $issue_arg"
    fi
fi

_finish "$branch" "created $branch from $baseline$([ "$baseline_override" -eq 1 ] && printf ' (per-issue override)') ($baseline_sha)${BASELINE_NOT_REFRESHED:+; baseline not refreshed: $BASELINE_NOT_REFRESHED}" \
  str branch         "$branch" \
  str baseline_sha   "$baseline_sha" \
  str worktree_path  "$worktree_dir"
