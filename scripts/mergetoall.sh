#!/usr/bin/env bash
# scripts/mergetoall.sh — step 19. Squash-merge active branch into the
# all_prs_branch. Always local; remote push is opt-in via
# all_prs_auto_push=true (per-project config). NO GitHub PR closure
# either way. Honors permissions.merge_to_all_prs only: #885 retired the
# legacy permissions.merge_mr fallback (merge_mr now approves step 20, mergemr).
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
. "$DEVAGENT_ROOT/scripts/lib/io.sh"
. "$DEVAGENT_ROOT/scripts/lib/config.sh"
. "$DEVAGENT_ROOT/scripts/lib/state.sh"
. "$DEVAGENT_ROOT/scripts/lib/active.sh"
. "$DEVAGENT_ROOT/scripts/lib/checklist.sh"
. "$DEVAGENT_ROOT/scripts/lib/log.sh"
. "$DEVAGENT_ROOT/scripts/lib/permission.sh"
# shellcheck source=lib/zerodiff.sh
. "$DEVAGENT_ROOT/scripts/lib/zerodiff.sh"
. "$DEVAGENT_ROOT/scripts/lib/issue-resolve.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"

: "${DEVAGENT_GIT:=git}"

project="${1:-}"
[ -n "$project" ] || die "project required"
config_is_project "$project" || die "unknown project '$project'"

trust_entry_check "mergetoall" "$project"
issue_resolve_or_exit "mergetoall" "$project" "" "${2:-}" "${3:-}" dir strict
# #1098: from here $2 is the resolved full id (or empty).
set -- "$project" "$IRES_ID"
quarantine_guard "mergetoall" "$project" "${2:-}"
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

issue_dir="$(issue_context_dir "$project" "$issue_arg" 2>/dev/null || true)"
[ -d "$issue_dir" ] || die "issue_dir not set or missing"

# (#240 supersedes the #70 arg-vs-state crosscheck: an explicit arg IS the
# issue — the branch to squash now reads ITS [context] table; an issue with
# no recorded branch dies loudly below.)

branch="$(state_ctx_get "$project" branch "$issue_arg" 2>/dev/null || true)"
[ -n "$branch" ] || die "no branch in state"
# #885: this step's row, found by NAME (numbers are positions a renumber moves);
# resolved after the issue/branch guards (their messages win) and before any work,
# so a checklist without the row dies with nothing done.
self_num="$(checklist_step_num_by_name "$issue_dir/checklist.md" mergetoall)" || die "no step named 'mergetoall' in $issue_dir/checklist.md"

# Zero-diff guard (shared core, #241): artifact-only issues have nothing to
# squash-merge. Classify commits-ahead on the ISSUE BRANCH by name — source_dir's
# own HEAD need not be the issue branch (never is under a worktree); refs are
# shared, so "$branch" resolves regardless (#68). Only the 'empty' verdict
# authorizes the auto-skip; 'indeterminate' (no baseline or a rev-list FAILURE)
# never collapses into the destructive skip (fail-safe by direction, #25/#68).
baseline_sha="$(state_ctx_get "$project" baseline_sha "$issue_arg" 2>/dev/null || true)"
source_dir="$(config_get_project_field "$project" source_dir)"
if [ "$(zero_diff_classify "$DEVAGENT_GIT" "$source_dir" "$branch" "$baseline_sha")" = empty ]; then
    info "no commits on branch — auto-marking step 19 [-] (zero-diff issue)"
    checklist_mark_by_name "$issue_dir/checklist.md" mergetoall -
    log_append "$issue_dir" mergetoall "auto-skipped: zero commits on branch (artifact-only issue)"
    exit 0
fi

all_prs="$(config_get_project_field "$project" all_prs_branch 2>/dev/null || true)"
if [ -z "$all_prs" ]; then
    info "all_prs_branch not configured — auto-marking step 19 [-]"
    checklist_mark_by_name "$issue_dir/checklist.md" mergetoall -
    log_append "$issue_dir" mergetoall "auto-skipped: all_prs_branch not configured"
    exit 0
fi

# --- #782: requires green CI. After the auto-skips (a skip reads nothing) and before
# the #26 preflight and the permission gate (a non-green read fetches nothing and
# prompts nothing, so DA_YES cannot bypass it). No mr_url → no MR → no CI to gate (D2).
# Red marks its own row [!] by name (the current step may be an earlier row); a hold exits
# ci-hold (#1086), so a launcher can tell it from a failure and next.sh's #558 advance
# guard never sees an unmarked exit 0. next.sh passes a step's status on.
. "$DEVAGENT_ROOT/scripts/lib/ci.sh"     # sources upstream.sh
# #843: the #26 preflight's fetch reads DEVAGENT_FETCH_TIMEOUT; when it will run, a bad
# value stops the step here, before the CI read.
up_ref="$(config_get_project_field "$project" default_baseline 2>/dev/null || true)"
if [ -n "$up_ref" ] && upstream_remote_configured "$source_dir" "${up_ref%%/*}"; then fetch_timeout_resolve; fi
mr_url="$(state_ctx_get "$project" mr_url "$issue_arg" 2>/dev/null || true)"
if [ -n "$mr_url" ]; then
    ci_gate_resolve "$project"
    if [ "$CI_GATE" != off ]; then
        ci_read "$project" "$issue_arg" "$mr_url"
        ci_report "$issue_dir"
        # #1086: ci_verdict reads a closed MR as nothing to gate, which holds for next's
        # report but not here: its PR was rejected. Before the head comparison below, so
        # a stale branch does not hide the reason. mergemr rule 4 is step 20's own stop.
        if [ "$CI_RESULT" = closed ]; then
            # A re-run after the squash: the merge stands, so the row keeps its [x].
            if [ "$(checklist_step_state_by_name "$issue_dir/checklist.md" mergetoall || true)" = x ]; then
                echo "mergetoall: PR closed unmerged; step 19 is already done, so this run merged and marked nothing" >&2
                exit 1
            fi
            closed_why="PR closed unmerged; nothing was merged into $all_prs. If you reopen it, run /devagent:unstuck and re-run this step. To close out an abandoned PR, run /devagent:unstuck, then mark this step [-] with /devagent:checklist-mark"
            echo "mergetoall: $closed_why" >&2
            bash "$DEVAGENT_ROOT/scripts/checklist-stuck.sh" --name mergetoall "$issue_dir" "$closed_why" || true
            exit 1
        fi
        ci_verdict
        case "$CI_VERDICT" in
            red)
                bash "$DEVAGENT_ROOT/scripts/checklist-stuck.sh" --name mergetoall "$issue_dir" "$CI_LINE" || true
                exit 1 ;;
            hold)
                # Launchers match this line whole: keep it as it is.
                echo "mergetoall: not merging until CI is green; nothing was marked" >&2
                hold_code="$(trust_exit_code ci-hold)" || die "the exit table has no ci-hold row"
                exit "$hold_code" ;;
            proceed) ;;
            *) die "mergetoall: unexpected CI verdict '$CI_VERDICT'; nothing was marked" ;;
        esac
        # The squash below takes the LOCAL $branch; CI checked the forge's head. A local
        # commit not pushed (or a branch behind the forge) would merge code CI never ran.
        if [ -n "$CI_HEAD" ]; then
            local_tip="$("$DEVAGENT_GIT" -C "$source_dir" rev-parse --verify --quiet "$branch^{commit}" 2>/dev/null || true)"
            if [ "$local_tip" != "$CI_HEAD" ]; then
                echo "mergetoall: local $branch (${local_tip:0:7}) is not the MR head CI checked (${CI_HEAD:0:7}); push or pull it so CI runs on what merges, then re-run; nothing was marked" >&2
                exit 1
            fi
        fi
    fi
fi

# --- #26 Defect B: a stale all_prs base bundles the upstream delta into the
# squash commit. FF is impossible (squash-divergent), so detect and refuse. ---
if [ -n "$up_ref" ]; then
    up_remote="${up_ref%%/*}"
    upstream_fetch "$source_dir" "$up_remote"
    behind="$(upstream_behind_count "$source_dir" "$all_prs" "$up_ref")"
    if [ -n "$behind" ] && [ "$behind" -gt 0 ] 2>/dev/null; then
        die "$all_prs is $behind commits behind $up_ref — squashing now would bundle the upstream delta into the issue commit (#26). Integrate upstream first (merge $up_ref into $all_prs, or cherry-pick $branch's commit onto an up-to-date $all_prs), then re-run. Refusing to misrepresent the issue diff."
    fi
fi

# Auto-push the all_prs branch to the remote after the local merge.
# Defaults: auto_push=false; remote=source_remote (which itself defaults
# to "origin"). Push is per-issue convenience — failure is non-fatal,
# the local commit is preserved.
all_prs_auto_push="$(config_get_project_field "$project" all_prs_auto_push 2>/dev/null || echo false)"
all_prs_remote="$(config_get_project_field "$project" all_prs_remote 2>/dev/null || true)"
[ -n "$all_prs_remote" ] || all_prs_remote="$(config_get_project_field "$project" source_remote 2>/dev/null || echo origin)"

source_dir="$(config_get_project_field "$project" source_dir)"
[ -d "$source_dir" ] || die "source_dir missing: $source_dir"

push_line=""
if [ "$all_prs_auto_push" = "true" ]; then
    push_line="
  push to:     $all_prs_remote/$all_prs (after local merge)"
fi
plan="$(cat <<EOF
mergetoall plan
  squash-merge $branch into $all_prs
  in           $source_dir${push_line}
EOF
)"
# #885: merge_to_all_prs alone gates this step; merge_mr approves mergemr (doctor
# warns when merge_mr is set without merge_to_all_prs).
permission_gate "$project" merge_to_all_prs "$plan"

cd "$source_dir"

# Restore target if a genuine conflict forces us to bail — never leave the
# operator on a half-applied all_prs (that silently breaks --auto, #33).
# Detached HEAD → empty → not restored, but all_prs is still left clean.
orig_branch="$("$DEVAGENT_GIT" symbolic-ref --quiet --short HEAD 2>/dev/null || true)"

# #71: require a clean tree before the checkout. `git checkout "$all_prs"` would
# carry compatible uncommitted TRACKED changes over, and the cherry-pick-conflict
# recovery below runs `git reset --hard`, destroying them. Untracked files (e.g.
# build dirs) are not at risk from reset --hard and would over-block, so they are
# excluded from the check.
if [ -n "$("$DEVAGENT_GIT" status --porcelain --untracked-files=no)" ]; then
    die "working tree in $source_dir has uncommitted tracked changes — commit, stash, or discard them first (mergetoall checks out $all_prs and a conflict recovery would reset --hard)."
fi

# Apply ONLY the issue branch's own delta (baseline_sha..branch) using baseline_sha
# as the 3-way base — NOT git's merge-base, which collapses to the default base for
# a child stacked on a squash-merged parent and re-derives the parent delta as
# spurious conflicts (#33). cherry-pick bases on a commit's PARENT, so a synthetic
# commit (branch's tree, parent = baseline_sha) makes baseline_sha the base
# directly. Non-stacked: baseline_sha == git merge-base, so the staged tree and the
# resulting squash commit are byte-identical to the old `git merge --squash`.
base="$baseline_sha"
[ -n "$base" ] || base="$("$DEVAGENT_GIT" merge-base "$all_prs" "$branch")"
squash_commit="$(GIT_AUTHOR_NAME=devagent GIT_AUTHOR_EMAIL=devagent@local \
    GIT_COMMITTER_NAME=devagent GIT_COMMITTER_EMAIL=devagent@local \
    "$DEVAGENT_GIT" commit-tree "$branch^{tree}" -p "$base" -m squash)"

"$DEVAGENT_GIT" checkout "$all_prs"
if ! "$DEVAGENT_GIT" cherry-pick --no-commit "$squash_commit"; then
    # Genuine overlap with already-integrated work. cherry-pick --no-commit sets no
    # CHERRY_PICK_HEAD, so `--abort` would fail; reset --hard discards the conflicted
    # index+worktree back to a clean all_prs. Restore the starting branch, then fail.
    "$DEVAGENT_GIT" reset --hard --quiet
    [ -n "$orig_branch" ] && "$DEVAGENT_GIT" checkout --quiet "$orig_branch"
    die "$branch's own delta conflicts with work already integrated into $all_prs (a genuine overlap, not the #33 stacked-parent artifact). Reconcile by merging/rebasing $all_prs into $branch (or applying the overlapping hunk by hand), then re-run. Refusing to leave a half-applied index."
fi

# Prefer the PR title (.devagent-title — the same source ship.sh uses for the
# GitHub PR title) so the squash subject on $all_prs matches the PR, not an
# arbitrary per-commit subject (#274). Fall back to the branch tip subject, then a
# generic message — both byte-identical to the pre-#274 behavior. A blank/whitespace
# title yields an empty subject and falls through to the tip subject, not the generic.
subject=""
title_file="$issue_dir/.devagent-title"
[ -r "$title_file" ] && subject="$(tr -d '\n' < "$title_file")"
# Treat an empty or whitespace-only title as absent so it falls through to the tip
# subject (not the generic message): match only when a non-whitespace char exists.
case "$subject" in *[![:space:]]*) ;; *) subject="" ;; esac
[ -n "$subject" ] || subject="$("$DEVAGENT_GIT" log -1 --pretty=%s "$branch")"
subject="${subject:-"merge $branch into $all_prs"}"
"$DEVAGENT_GIT" -c user.email=devagent@local -c user.name=devagent \
    commit -m "$subject"

# Opt-in auto-push of the all_prs branch. Non-fatal on failure: the
# local commit is the load-bearing artifact; remote sync is convenience.
# #1064: the squash is committed, so from here on an interrupt is only noted: the step is
# finished first, and the exit 130 at the end stops a chain.
push_status="local-only"
interrupted=""
trap 'interrupted=1' INT
_mta_stop_if_interrupted() {
    [ -n "$interrupted" ] || return 0
    warn "interrupted, but $branch is already squashed into $all_prs ($push_status), so step $self_num (mergetoall) is done; stopping here (#1064)"
    exit 130
}
if [ "$all_prs_auto_push" = "true" ]; then
    # #1064: time-limited, and never run without timeout(1). bounded_call directly, so
    # git's and the pre-push hook's output stay live. HEAD is on $all_prs here, so every
    # outcome must reach the branch restore below, Ctrl-C included: timeout(1)'s own
    # process group keeps it from the push.
    push_why=""
    _ci_secs DEVAGENT_MERGETOALL_PUSH_SECS 420
    if ! command -v timeout >/dev/null 2>&1; then
        push_why=" (timeout(1) not on PATH, so the push cannot be bounded)"
    elif GIT_TERMINAL_PROMPT=0 bounded_call "$_CI_SECS" "$DEVAGENT_GIT" push "$all_prs_remote" "$all_prs" </dev/null; then
        push_status="pushed to $all_prs_remote/$all_prs"
    else
        case "$?" in
            124|137) push_why=" (timed out after ${_CI_SECS}s; DEVAGENT_MERGETOALL_PUSH_SECS)" ;;
        esac
    fi
    if [ "$push_status" = local-only ]; then
        echo "warning: push of $all_prs to $all_prs_remote failed$push_why; commit retained locally" >&2
        push_status="push failed (local commit retained)"
    fi
fi

# #71: restore the operator's original branch on success too (the failure path
# already does). Leaving HEAD on all_prs is the enabling condition for the
# wrong-branch commit bug (#33 class). Detached HEAD → orig_branch empty → skip.
# INT is ignored meanwhile: a repeated Ctrl-C would kill the commands below and leave HEAD
# on all_prs or the row unmarked, and a re-run then finds nothing to commit. Not in a
# subshell: a fork resets a trapped INT to its default until the child's own trap runs. git
# installs its own INT handler even so, and then fails on its removed index.lock, so the
# checkout runs in a process group of its own: `timeout 0` is that, with no limit (#1064).
trap '' INT
own_group=()
! command -v timeout >/dev/null 2>&1 || own_group=(timeout 0)
[ -n "$orig_branch" ] && "${own_group[@]}" "$DEVAGENT_GIT" checkout --quiet "$orig_branch" </dev/null

state_ctx_set_many "$project" "$issue_arg" str last_step "$self_num" str last_step_name "mergetoall"
checklist_mark_by_name "$issue_dir/checklist.md" mergetoall x
log_append "$issue_dir" mergetoall "squashed $branch → $all_prs; $push_status${NOTE:+ — $NOTE}"
trap 'interrupted=1' INT
_mta_stop_if_interrupted
checklist_print_next_hint "$issue_dir/checklist.md" "$project" "$issue_arg"
_mta_stop_if_interrupted
