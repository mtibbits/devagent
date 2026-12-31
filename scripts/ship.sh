#!/usr/bin/env bash
# scripts/ship.sh — workflow step 18. Push branch, create MR, fire on_ship.
# Honors permissions.push_mr and ship_as_draft. If fork_first=true, files MR
# on the fork before referencing upstream. With commit_devdoc (#1055) it
# commits the issue's devDoc folder alone at its end, best effort.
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
. "$DEVAGENT_ROOT/scripts/lib/depends.sh"
. "$DEVAGENT_ROOT/scripts/lib/coauthor.sh"
. "$DEVAGENT_ROOT/scripts/lib/stacked.sh"
. "$DEVAGENT_ROOT/scripts/lib/transition.sh"
# shellcheck source=lib/zerodiff.sh
. "$DEVAGENT_ROOT/scripts/lib/zerodiff.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/devdoc-repo.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/issue-resolve.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/ci.sh"   # #1064: _ci_secs, _ci_call, and upstream.sh's bounded_call

: "${DEVAGENT_GIT:=git}"
: "${DEVAGENT_CODE_BACKEND_DIR:=$DEVAGENT_ROOT/scripts/code}"
: "${DEVAGENT_ISSUE_BACKEND_DIR:=$DEVAGENT_ROOT/scripts/issue}"

# Strip --strict-deps from anywhere in argv before positional parsing.
strict_deps=0
filtered=()
for arg in "$@"; do
    case "$arg" in
        --strict-deps) strict_deps=1 ;;
        *) filtered+=("$arg") ;;
    esac
done
set -- "${filtered[@]+"${filtered[@]}"}"

project="${1:-}"
[ -n "$project" ] || die "project required"
config_is_project "$project" || die "unknown project '$project'"

trust_entry_check "ship" "$project"
issue_resolve_or_exit "ship" "$project" "" "${2:-}" "${3:-}" dir strict
# #1098: from here $2 is the resolved full id (or empty).
set -- "$project" "$IRES_ID"
quarantine_guard "ship" "$project" "${2:-}"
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

issue_dir="$(issue_context_dir "$project" "$issue_arg" 2>/dev/null || true)"
[ -d "$issue_dir" ] || die "issue_dir not set or missing"

# (#240 supersedes the #70 arg-vs-state crosscheck: an explicit arg IS the
# issue — branch/mr routing now read ITS [context] table; an issue with no
# recorded branch dies loudly below.)

# Phase 9 dependency pre-flight (warn unless --strict-deps was passed). It asks the forge
# (#828), and the INT trap below need not move above it: each read runs in $(…), so after
# a Ctrl-C bash ends ship when that bounded read returns.
export DEVAGENT_STATE_DIR="$(devagent_home)/state"
if ! depends_ship_preflight "$project" "$issue_arg" "$strict_deps"; then
    exit 2
fi

branch="$(state_ctx_get "$project" branch "$issue_arg" 2>/dev/null || true)"
[ -n "$branch" ] || die "no branch in state (run /devagent:branch first)"
# #885: this step's row, found by NAME (numbers are positions a renumber moves);
# resolved after the issue/branch guards (their messages win) and before any work,
# so a checklist without the row dies with nothing done.
self_num="$(checklist_step_num_by_name "$issue_dir/checklist.md" ship)" || die "no step named 'ship' in $issue_dir/checklist.md"

# #1055: commit the issue's devDoc folder alone — after the row and its log line
# (and, on the normal path, after the URL is on stdout), so the commit carries
# them and a kill during the bounded lock wait loses only the commit. Gated on
# commit_devdoc (permission_value); best effort: a failure warns, ship's exit
# is unchanged. Its own subshell holds the lock: no EXIT-trap edit here.
_ship_devdoc_commit() {
    [ "$(permission_value "$project" commit_devdoc)" = true ] || return 0
    local dd
    dd="$(project_devdoc_dir "$project" 2>/dev/null)" || return 0
    devdoc_commit_dir "$dd" "$issue_dir" "$issue_arg" "devdoc: $(basename "$issue_dir") ship" || true
}

# Zero-diff guard (shared core, #241): artifact-only issues have no commits to
# push/PR. Classify commits-ahead on the ISSUE BRANCH by name — source_dir's own
# HEAD need not be the issue branch (never is under a worktree); refs are shared,
# so "$branch" resolves regardless (#68). Only the 'empty' verdict authorizes the
# auto-skip; 'indeterminate' (no baseline or a rev-list FAILURE) never collapses
# into the destructive skip (fail-safe by direction, #25/#68).
baseline_sha="$(state_ctx_get "$project" baseline_sha "$issue_arg" 2>/dev/null || true)"
source_dir="$(config_get_project_field "$project" source_dir)"
if [ "$(zero_diff_classify "$DEVAGENT_GIT" "$source_dir" "$branch" "$baseline_sha")" = empty ]; then
    info "no commits on branch — auto-marking step 18 [-] (zero-diff issue)"
    checklist_mark_by_name "$issue_dir/checklist.md" ship -
    log_append "$issue_dir" ship "auto-skipped: zero commits on branch (artifact-only issue)"
    _ship_devdoc_commit
    exit 0
fi

# #148: refuse to push a branch that differs from the working tree. Review (15)
# and redmr (16) fixes applied after commit (12) land in the working tree; with
# no commit step remaining, ship used to push without them (Issues #101/#102 →
# recovery PR #147). Untracked paths are excluded deliberately (build dirs,
# scratch files) — the review/redmr docs' git-add instruction covers the
# new-untracked-file fix variant. Worktree-aware like commit.sh's work_dir.
# Placed after the zero-diff guard so artifact-only issues still auto-skip.
worktree_path="$(state_ctx_get "$project" worktree_path "$issue_arg" || true)"
work_dir="${worktree_path:-$source_dir}"
# Fail closed when git cannot inspect work_dir (stale worktree_path from a
# clobbered/aborted session): a silent 0-count here would re-enable the exact
# stranded-fix push this gate exists to prevent.
"$DEVAGENT_GIT" -C "$work_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || die "work_dir $work_dir is not a usable git tree (stale worktree_path in state?) — refusing to ship unverified (#148)"
modified_count="$("$DEVAGENT_GIT" -C "$work_dir" status --porcelain --ignore-submodules=dirty 2>/dev/null | grep -cv '^??' || true)"
if [ "$modified_count" -gt 0 ]; then
    die "$modified_count modified tracked file(s) in $work_dir — commit review/redmr fixes (git add … && git commit -s) or stash unrelated edits before shipping; refusing to push a branch that differs from the working tree (#148)"
fi

# #149: refuse to push while preship (17) is non-terminal — the fresh-context
# verification is the semantic half of #148's gate, and a direct /devagent:ship
# is exactly the ad-hoc path where the #101/#102 stranded-fix incidents lived.
# By name; absent step (pre-#149 checklists, research template) => no gate —
# the #231/#242 pattern.
preship_open="$(checklist_nonterminal_by_names "$issue_dir/checklist.md" preship)"
if [ -n "$preship_open" ]; then
    die "preship is non-terminal ($preship_open) — run /devagent:preship (or mark it [-] only for a genuinely unverifiable ship) before shipping (#149)"
fi

code_backend="$(config_get_project_field "$project" code_source.backend)"
# #1016: the local code backend pushes nothing and has no forge, so it needs no
# upstream; code_backend_is_local (lib/config.sh) is the one test for it.
code_local=0
code_backend_is_local "$code_backend" && code_local=1
upstream_repo=""
[ "$code_local" = 1 ] || upstream_repo="$(config_get_project_field "$project" code_source.upstream)"

# config_code_target_repo (lib/config.sh, #885) is the one home of the PR-target
# rule: it dies when fork_only=true has no code_source.fork, and sets
# CODE_TARGET_REPO (read into target_repo below) and the effective fork_first.
config_code_target_repo "$project"
fork_repo="$CODE_FORK" fork_first="$CODE_FORK_FIRST" fork_only="$CODE_FORK_ONLY"

# Resolved early (#41): code_sh and target_repo are needed to pre-validate the
# stacked parent base on the target repo before the permission-gate plan and the
# #26 pre-flight below.
code_sh="$DEVAGENT_CODE_BACKEND_DIR/$code_backend.sh"
[ -x "$code_sh" ] || die "missing code backend $code_sh"

# #1064: every push and code-backend call below is time-limited, and none may run
# unbounded, so a host with no timeout(1) stops here. After the zero-diff skip, which
# makes no such call.
command -v timeout >/dev/null 2>&1 \
    || die "timeout(1) not on PATH, so ship's push and forge calls cannot be bounded; install GNU coreutils and re-run ship (#1064)"
# #843: the #26 pre-flight's fetches read DEVAGENT_FETCH_TIMEOUT; a bad value stops ship
# here, before its first push or fetch.
if [ "$fork_first" = "true" ] && [ -n "$fork_repo" ]; then fetch_timeout_resolve; fi
# timeout(1) runs its command in a process group of its own, so Ctrl-C reaches ship and
# not the call. Without a trap ship would go on when that call returned, and open the PR
# the operator had just cancelled. From create-mr on, the trap only notes the interrupt:
# a PR that was opened is recorded first, and then ship exits 130 (at the end).
interrupted=""
trap 'exit 130' INT
_ship_stop_if_interrupted() {
    [ -n "$interrupted" ] || return 0
    warn "interrupted, but $mr_url was opened and is recorded, so step $self_num (ship) is done; stopping here (#1064)"
    exit 130
}

# _ship_parent_read <verb>: ask the backend about $parent_branch, bounded; the exit code
# is in _CALL_RC. An expired bound (124/137) is one more "can't determine", said aloud.
_ship_parent_read() {
    _ci_call DEVAGENT_SHIP_READ_SECS 20 "$code_sh" "$1" "$target_repo" "$parent_branch"
    case "$_CALL_RC" in
        124|137) warn "$1 for stacked parent '$parent_branch' on $target_repo $_CALL_ERR; keeping it as the PR base (#1064)" ;;
    esac
}

target_repo="$CODE_TARGET_REPO"
ship_as_draft_global="$(config_get_default ship_as_draft 2>/dev/null || echo false)"
ship_as_draft_proj="$(config_get_project_field "$project" ship_as_draft 2>/dev/null || echo "$ship_as_draft_global")"
# Per-issue draft override: .devagent-draft forces draft state.
[ -r "$issue_dir/.devagent-draft" ] && ship_as_draft_proj="true"

push_remote="$(config_get_project_field "$project" source_remote 2>/dev/null || echo origin)"

# Resolve the PR base branch. Default = the project's default baseline (remote
# prefix stripped). #34: if baseline_sha is the tip of a local branch other than
# the default base, the issue is stacked on an unmerged parent — base the PR on
# that parent branch so its three-dot diff shows only the child's delta (GitHub
# diffs against the merge-base, correct even if the parent advances). Set at create
# time so no `gh pr edit --base` re-target (GraphQL-deprecation-prone) is needed.
# Resolved here (before #26 and the gate) for two reasons: the chosen base appears
# in the permission-gate plan, and the #26 fork-base pre-flight is skipped for a
# stacked child — #26 keeps the FORK's default base current, which is irrelevant
# when the PR bases on the parent, not the default base.
base_branch="$(config_get_project_field "$project" default_baseline | sed 's|^[^/]*/||')"
[ -n "$base_branch" ] || base_branch="main"
# #48: pass the issue branch as the child so advanced-parent (merge-base) and
# multi-candidate (ancestor-of-child) resolution can engage. `branch` is the
# state branch, resolvable in $source_dir even under a worktree (refs are shared).
parent_branch="$(stacked_parent_branch "$source_dir" "$baseline_sha" "$base_branch" "$push_remote" "$branch")"
if [ -n "$parent_branch" ]; then
    # #41: confirm the parent exists on the PR target repo before basing on it;
    # otherwise `gh pr create --base` surfaces a raw "base not found". On an
    # explicit rc==1 (absent) fall back to the default base + warn (which
    # re-enables the #26 pre-flight below); rc==0 (exists) or rc>=2 (backend
    # lacks the verb / network error) leaves the parent base unchanged.
    _ship_parent_read branch-exists
    if [ "$_CALL_RC" -eq 1 ]; then
        warn "stacked parent '$parent_branch' not found on $target_repo — basing PR on default base '$base_branch' instead (#41)"
        parent_branch=""
    else
        # #154: branch-exists cannot tell a live parent from a DEAD one — a parent
        # whose own PR already SQUASH-merged still exists on the remote and still
        # satisfies the stacked topology, but basing a child PR on it strands the
        # child (the work never reaches the default base; close-keywords never fire).
        # Live: PR #152 based on PR #147's merged branch → reland #153. No git-only
        # predicate distinguishes this from a legitimate advanced parent, so ask the
        # forge. rc 0 = a merged PR has this head (dead) → fall back to the default
        # base + warn (re-enabling the #26 pre-flight); rc 1 = none (live) → keep;
        # rc >= 2 = verb absent / network error → leave unchanged (fail-open, exactly
        # like branch-exists).
        _ship_parent_read merged-pr-head
        if [ "$_CALL_RC" -eq 0 ]; then
            warn "stacked parent '$parent_branch' has an already-merged PR (dead branch) on $target_repo — basing PR on default base '$base_branch' instead (#154; live PR #152/#153)"
            parent_branch=""
        else
            base_branch="$parent_branch"
            info "stacked child (baseline ${baseline_sha:0:12}) → basing PR on parent branch '$parent_branch' (#34)"
        fi
    fi
fi

# --- #26 Defect A: a stale fork base pollutes the PR's three-dot diff. ------
# Only when shipping against a fork whose default branch can lag upstream — and
# NOT for a stacked child (#34): its PR bases on the parent branch, so the fork's
# default-base currency is irrelevant and #26's main-based checks/FF must not fire.
ff_src=""; ff_dst=""; ff_plan=""
if [ -z "$parent_branch" ] && [ "$fork_first" = "true" ] && [ -n "$fork_repo" ]; then
    # || true to mirror the mergetoall guard: missing default_baseline no-ops
    # the pre-flight rather than aborting ship (it's a required field in
    # practice, but fail safe).
    up_ref="$(config_get_project_field "$project" default_baseline 2>/dev/null || true)"
    if [ -n "$up_ref" ]; then
        up_remote="${up_ref%%/*}"; base_br="${up_ref#*/}"
        fork_base="$push_remote/$base_br"                              # e.g. fork/main
        # Refresh BOTH refs: origin/main (upstream) and the fork base we may FF,
        # so the behind/FF-ability checks use current refs (a stale fork ref
        # could otherwise trigger a false hard-stop below).
        upstream_fetch "$source_dir" "$up_remote"
        upstream_fetch "$source_dir" "$push_remote"
        behind="$(upstream_behind_count "$source_dir" "$fork_base" "$up_ref")"
        if [ -n "$behind" ] && [ "$behind" -gt 0 ] 2>/dev/null; then
            # Upstream advanced. Hard-stop if the fork base has DIVERGED (carries
            # commits not on upstream) — it can't be fast-forwarded, so the PR
            # would open against a polluted base; the operator must reconcile it.
            if ! is_fast_forward "$source_dir" "$fork_base" "$up_ref"; then
                die "fork base $fork_base has diverged from $up_ref (carries commits not on upstream) and cannot be fast-forwarded — the PR would open against a polluted base. Reconcile the fork's default branch with $up_ref (e.g. reset/merge $fork_base to $up_ref on the fork) before shipping (#26)."
            fi
            # Hard-stop if the branch conflicts with upstream — FFing the base
            # would only surface the conflict on GitHub; rebase to resolve.
            if branch_conflicts_upstream "$source_dir" "$branch" "$up_ref"; then
                die "branch '$branch' conflicts with $up_ref — upstream changed files you touched. Rebase onto $up_ref and resolve before shipping (#26); refusing to ship a base that would conflict."
            fi
            ff_src="$up_ref"; ff_dst="refs/heads/$base_br"
            ff_plan="
  fast-forward: $fork_base → $up_ref ($behind commits behind)"
        fi
    fi
fi

# Route to the right issue tracker based on the issue's origin:
#   Issue-Fork-NNN -> issue_source_fork (the fork's tracker)
#   Issue-NNN      -> issue_source       (the upstream tracker)
transition_route "$project" "$issue_arg"
issue_backend="$TR_BACKEND" issue_repo="$TR_REPO" issue_num="$TR_NUM"

mr_body="$issue_dir/mr.md"
[ -r "$mr_body" ] || die "missing $mr_body (run /devagent:draftmr first)"

# Permission gate.
target_repo_for_plan="$upstream_repo"
push_to_for_plan="$push_remote"
if [ "$code_local" = 1 ]; then
    push_to_for_plan="not applicable (local)"
    target_repo_for_plan="$target_repo"
elif [ "$fork_only" = "true" ]; then
    target_repo_for_plan="$fork_repo (fork only — upstream not targeted)"
elif [ "$fork_first" = "true" ] && [ -n "$fork_repo" ]; then
    target_repo_for_plan="$fork_repo (fork)"
fi
# #710: the plan names the tracker repo and the state on_ship writes, or why it
# writes nothing. Informational: permission_gate prints it only when it prompts.
on_ship_note="$(transition_plan_note "$project" on_ship "$issue_backend" "$issue_repo" "$issue_arg")"
plan="$(cat <<EOF
ship plan
  branch:     $branch
  push to:    $push_to_for_plan
  MR repo:    $target_repo_for_plan
  base:       $base_branch
  draft?:     $ship_as_draft_proj
  issue:      $issue_arg → on_ship: ${on_ship_note}${ff_plan}
EOF
)"
# #1016: nothing leaves the machine on the local code backend, so push_mr is not
# asked; the plan is printed at every local ship instead.
if [ "$code_local" = 1 ]; then
    echo "$plan" >&2
else
    permission_gate "$project" push_mr "$plan"
fi

# Push the branch from work_dir, the tree the #148 gate checked. git runs
# client-side hooks at the top of the tree the push is invoked from (githooks(5)),
# so from source_dir a worktree issue's pre-push hook checked the wrong branch.
# Refs are shared between worktrees, so the same commits are pushed (#1251).
# #1064: bounded_call directly, not _ci_call, so git's and the hook's output stay live.
_ci_secs DEVAGENT_SHIP_PUSH_SECS 420
push_rc=0
( cd "$work_dir" && GIT_TERMINAL_PROMPT=0 bounded_call "$_CI_SECS" "$code_sh" push-branch "$push_remote" "$branch" </dev/null ) || push_rc=$?
case "$push_rc" in
    0) ;;
    124|137) die "pushing $branch from $work_dir timed out after ${_CI_SECS}s (DEVAGENT_SHIP_PUSH_SECS). No PR was opened. Its output, if any, is above. Usual causes: a credential or ssh prompt nobody can answer here (load the key or credential helper), a remote that does not answer, or a pre-push hook or upload that needs longer (raise the knob). Then re-run ship (#1064)" ;;
    *) die "pushing $branch from $work_dir failed; git's error is above. If a pre-push hook rejected it: fix the branch, re-verify the new head (run-suite.sh, evidence-stamp.sh, /devagent:preship), then re-run ship; 'git push --no-verify' cannot reach ship's push (#1251)" ;;
esac

# #26 Defect A: FF the fork base so the PR diff shows only this branch's work.
if [ -n "$ff_src" ]; then
    ff_rc=0
    ( cd "$source_dir" && GIT_TERMINAL_PROMPT=0 bounded_call "$_CI_SECS" "$DEVAGENT_GIT" push "$push_remote" "$ff_src:$ff_dst" </dev/null ) || ff_rc=$?
    case "$ff_rc" in
        0) ;;
        124|137) warn "fast-forward of fork base timed out after ${_CI_SECS}s (DEVAGENT_SHIP_PUSH_SECS; the pre-push hook runs again here, from $source_dir); PR diff may include upstream commits (#26)" ;;
        *) warn "fast-forward of fork base failed (non-FF or push denied); PR diff may include upstream commits (#26)" ;;
    esac
fi

title_file="$issue_dir/.devagent-title"
[ -r "$title_file" ] || die "missing $title_file (run /devagent:branch first)"
title="$(tr -d '\n' < "$title_file")"

draft_flag=()
[ "$ship_as_draft_proj" = "true" ] && draft_flag=(--draft)

# include_coauthor strip-guard (issue #31): hand create-mr a filtered COPY of the
# PR body with any Co-Authored-By trailer removed, on opt-out projects. mr.md on
# disk is the durable record and stays untouched. Default-true guard.
# CRITICAL: the trap MUST stay inside this branch, paired with the mktemp — if it
# were hoisted out while mr_body_send still aliases $mr_body, the EXIT trap would
# delete mr.md itself. ship.sh has no other EXIT trap, so adding one here is safe.
include_coauthor="$(config_get_project_field "$project" include_coauthor 2>/dev/null || echo true)"
mr_body_send="$mr_body"
if [ "$include_coauthor" = "false" ]; then
    mr_body_send="$(mktemp)"
    trap 'rm -f "$mr_body_send"' EXIT
    cp "$mr_body" "$mr_body_send"
    strip_coauthor "$mr_body_send"
    # Fail closed: never ship a blank PR body (same class as the #25 zero-diff
    # guard above). "Blank" = no non-whitespace content (a body of only trailers
    # plus blank separators strips to whitespace, which is still non-zero bytes,
    # so test content not size). Only the strip path can empty the body; the
    # default path is left byte-identical, so this guard does not touch it.
    grep -q '[^[:space:]]' "$mr_body_send" \
        || die "PR body empty after Co-Authored-By strip (#31) — mr.md was all trailer/blank lines; nothing to ship."
fi

# #88: qualify the PR head as <fork_owner>:<branch> when the MR target repo's
# owner differs from the branch (fork / push-remote) owner. gh resolves --head's
# owner from --repo, so a fork-branch → upstream-repo MR needs the explicit owner
# or the head is unresolvable. Same-repo and fork_only (target_repo == fork_repo)
# keep a bare head. Orthogonal to base_branch, so the stacked-parent base logic
# (#34/#41/#154) is untouched. The branch owner is code_source.fork's owner —
# this assumes source_remote (where the branch is pushed, line ~261) and
# code_source.fork share an owner, which holds for every configured project.
pr_head="$branch"
if [ -n "$fork_repo" ] && [ "${target_repo%%/*}" != "${fork_repo%%/*}" ]; then
    pr_head="${fork_repo%%/*}:$branch"
fi

# #1064: the forge can accept the PR and answer too late, so a timeout or an interrupt
# here must say that the PR may exist. $branch, not $pr_head: `gh pr list --head` does
# not take the <owner>:<branch> form. The local backend rewrites an open record on a
# re-ship and refuses a closed one, so there the advice is only to re-run.
create_check=""
[ "$code_backend" != github ] || create_check=" (gh pr list --repo $target_repo --head $branch)"
create_advice="the PR may have been created. Nothing was recorded for this issue. Before you re-run ship, look for an open PR from $branch on $target_repo$create_check. If there is none, re-run ship. If there is one, close it, then re-run ship to open and record a fresh one (#1064)"
[ "$code_local" = 0 ] || create_advice="nothing was recorded for this issue; re-run ship (#1064)"
trap 'interrupted=1' INT
_ci_secs DEVAGENT_SHIP_CREATE_SECS 120
mr_rc=0
# The substitution ignores INT, so one that lands as the backend returns cannot drop the URL.
mr_url="$(trap '' INT; bounded_call "$_CI_SECS" "$code_sh" create-mr "$target_repo" "$title" "$mr_body_send" "$pr_head" "$base_branch" "${draft_flag[@]}" </dev/null)" || mr_rc=$?
case "$mr_rc" in
    0) ;;
    124|137) die "create-mr timed out after ${_CI_SECS}s (DEVAGENT_SHIP_CREATE_SECS); $create_advice" ;;
    *) [ -z "$interrupted" ] || warn "interrupted during create-mr; $create_advice"
       exit "$mr_rc" ;;   # the backend's own stderr is above
esac
[ -n "$mr_url" ] || die "create-mr returned empty URL"

# #1064: record the PR before anything else can end ship. A repeated Ctrl-C would kill the
# commands that write it, so ship ignores INT while they run. In ship itself, not in a
# subshell: a fork resets a trapped INT to its default until the child's own trap runs.
trap '' INT
state_ctx_set_many "$project" "$issue_arg" \
  str mr_url         "$mr_url" \
  str last_step      "$self_num" \
  str last_step_name "ship"
checklist_mark_by_name "$issue_dir/checklist.md" ship x
log_append "$issue_dir" ship "MR $mr_url${NOTE:+ — $NOTE}"
trap 'interrupted=1' INT

# Fire on_ship. transition_fire gates it on permissions.transition_issue like
# every transition, skips an upstream (Issue-N) issue under fork_only (the
# upstream tracker is not targeted; an Issue-Fork-* issue's own tracker is),
# routes it (no-tracker when the routed backend/repo is not configured, e.g.
# Issue-Fork-* with no [issue_source_fork]) and passes the project as
# --project; a failure warns with its exit code and ship completes (§11).
# #710 reopens the #219/#344 audit, which left on_ship ungated as "only
# incidentally downstream of the push_mr gate" while it wrote nothing: once the
# mappings resolve, an ungated on_ship writes at every ship of a project whose
# transition_issue is false — for a fork_first project, to the upstream
# third-party tracker.
transition_fire ship "$project" "$issue_arg" on_ship "$issue_backend" "$issue_repo" "$issue_num"
_ship_stop_if_interrupted   # Ctrl-C also ends a hung transition
echo "$mr_url"
checklist_print_next_hint "$issue_dir/checklist.md" "$project" "$issue_arg"
_ship_devdoc_commit
_ship_stop_if_interrupted
