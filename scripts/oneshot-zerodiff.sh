#!/usr/bin/env bash
# scripts/oneshot-zerodiff.sh — #595.
#
# WHAT THIS DECIDES, stated honestly: NOT "did this issue produce a diff" — that
# is unattributable. The source tree is SHARED: cleanup.sh:74 checks out the base
# branch on every close, a git pull lands other issues' work, and the tree may
# sit on any branch. Any two-point measurement of a shared tree attributes
# nothing (round 1 tried a pull-time SHA and had a strictly LARGER
# false-positive set than this basis).
#
# What IS decidable, and what the oneshot checklist's prose already promises
# ("an action that produces a diff belongs in the standard tier"):
#     the tree carries NO UNPUBLISHED CHANGE —
#     on the base branch, no commits beyond default_baseline, no uncommitted
#     paths.
# A one-shot closes with the tree as the published base left it. No message here
# asserts authorship; the refusal prints what it found and asks the operator to
# judge.
#
# Usage: oneshot-zerodiff.sh <project> [issue-id]
#
# Verdict line, one spelling per outcome (register Issue-586); the verdict is
# the only machine-read field, so no number beside it can drift:
#   oneshot-zerodiff: <verdict> basis=<ref>@<sha|unresolved> branch=<n|DETACHED> tree=<dir>
# basis/branch/tree are stamped AND branch is COMPARED to the base branch
# (register project Issue-69; workflow ambient-scope entry: "stamp the resolved
# SHA/tree and compare it to the branch before trusting any number"). A stamp
# alone records the wrong basis instead of hiding it; the comparison is the
# mitigation.
#
# Exit codes, distinct at the SOURCE so no caller parses prose (Issue-458):
#   0 n/a            not a oneshot issue
#   0 clean          on the base branch, no unpublished commits, no dirty paths
#   3 violated       unpublished commits and/or uncommitted paths
#   4 indeterminate  cannot classify — FAIL SAFE, never authorizes completion.
#                    One separately-worded cause per fault, each naming its
#                    remedy: the tree is on another branch (the ROUTINE trigger
#                    — a sibling issue's branch is checked out and cleanup
#                    restores the base only AFTER this gate), a recorded LINKED
#                    worktree, a stale recorded worktree_path, an
#                    unset/missing/non-git source_dir, an unset
#                    default_baseline, an unresolvable default_baseline, a
#                    faulted git status, no resolvable target issue at all.
#   5 acknowledged   .devagent-oneshot-ack present — operator escape seam
#   1 usage error ONLY: a missing/unknown project or a malformed issue id.
#     Every tree/state/config fault above is 4, never 1: a fault must not be
#     reported as a boundary verdict.
#
# LIMITS — each with its own fixture row, because a LIMITS list is itself a set
# of claims (register Issue-583):
#  * Gitignored paths are uncounted. `git status --porcelain` omits them by
#    design, and this repo ignores the analyzer's own build-*/ dirs for exactly
#    that reason (#324/#351).
#  * NO fetch. Cleanup does no network I/O. A stale remote-tracking ref can only
#    make this STRICTER — work already merged upstream but absent from the local
#    ref reads as unpublished, a loud false positive whose remedy (`git fetch`)
#    the message names. It cannot fail open.
#  * default_baseline is resolved HERE with `rev-parse --verify` and NEVER falls
#    back to HEAD. baseline_resolve() does fall back (baseline.sh:106-107),
#    which is correct for "where do I cut a branch from" and fail-OPEN here: it
#    would compare the tree against itself and print `clean`. A different
#    question deserves a different resolver (register Issue-565).
#  * The MEASURED tree is the recorded worktree_path when one exists, else
#    source_dir — active_tree_resolve, the #571 contract commit.sh, ship.sh,
#    run-suite.sh and preship-evidence.sh all share. A recorded tree that is a
#    separate clone is measured INSTEAD of source_dir (source_dir's own state
#    is then out of scope here, and cleanup.sh leaves source_dir as it is for
#    an issue with a recorded worktree, #944); a recorded tree
#    that is a LINKED worktree sits on its issue branch by construction, so it
#    is `indeterminate` with a remedy that fits (below), never `clean`.
#  * A checklist with NO `Template:` header (pre-#537) reads as not-oneshot:
#    fail-OPEN by decision, for backward compatibility, and the only such
#    branch in this design. A oneshot issue that wants the gate carries the
#    header (checklist-init.sh writes it).
#  * A default_baseline with more than one `/` (origin/release/2.0) is
#    UNSUPPORTED: the base-branch name is the last path segment — the same
#    derivation cleanup.sh's restore uses, kept identical so the two agree —
#    so such a project reads a permanent `indeterminate` here (and a failed
#    checkout at the restore, pre-existing). Pinned by a row; the shared
#    `base_branch_of()` cure is a recorded follow-up.
#  * No pipeline in this file has an early-closing reader. `git … | head` under
#    `set -o pipefail` dies with SIGPIPE (rc 141) past the tenth line and would
#    truncate the refusal BEFORE its remedies (round-2 improve B2, reproduced) —
#    every list is captured into a variable first and truncated with a single
#    `sed -n '1,10…p' <<<` (register Issue-314/589).
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
. "$DEVAGENT_ROOT/scripts/lib/io.sh"
. "$DEVAGENT_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
. "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
. "$DEVAGENT_ROOT/scripts/lib/state.sh"
. "$DEVAGENT_ROOT/scripts/lib/checklist.sh"
. "$DEVAGENT_ROOT/scripts/lib/active.sh"
# shellcheck source=lib/zerodiff.sh
. "$DEVAGENT_ROOT/scripts/lib/zerodiff.sh"

: "${DEVAGENT_GIT:=git}"

project="${1:-}"
[ -n "$project" ] || die "project required"
config_is_project "$project" || die "unknown project '$project'"

# Target resolution — cleanup.sh's OWN chain (cleanup.sh:31-41), so the gate
# measures the issue cleanup decided on: an arg or pin names the issue and the
# dir is derived from it; bare, the SHARED slot is read — active_issue for the
# name, issue_dir for the dir — INCLUDING the stale-issue_dir edge after a
# close (active.sh: "deliberately unchanged"), where a bare re-run of cleanup
# completed before #595 and must still (redmr M1: an rc-1 die here was a
# regression). issue_context_dir is that chain's dir half, single-sourced. The
# lib validates an arg or pin against the issue-id charset and dies on a
# traversal (usage: the ONE rc-1 shape); a scan never names the target — a
# boundary verdict is about the issue the operator meant, never one a scan
# adopted — so bare-with-no-slot is `indeterminate` below, not a guess.
quarantine_guard_marker "oneshot-zerodiff" "$project" "${2:-}"
issue_arg="${2:-}"
if [ -n "$issue_arg" ] || [ -n "${DEVAGENT_ACTIVE_ISSUE:-}" ]; then
    active_resolve_issue_src "$project" "$issue_arg"
    issue_arg="$ACTIVE_RESOLVED_ISSUE"
else
    issue_arg="$(state_get "$project" active_issue 2>/dev/null || true)"
    case "$issue_arg" in null|'""') issue_arg="" ;; esac
fi
issue_dir="$(issue_context_dir "$project" "${2:-}" 2>/dev/null || true)"
issue_label="${issue_arg:-${issue_dir##*/}}"

emit() {
    printf 'oneshot-zerodiff: %s basis=%s branch=%s tree=%s\n' "$1" "$2" "$3" "$4"
}

# indeterminate <basis> <branch> <tree> <reason> — the ONE fail-safe exit: the
# verdict/rc pairing lives here so no cause can drift from rc 4. Each caller
# keeps its own wording.
indeterminate() {
    emit indeterminate "$1" "$2" "$3"
    warn "$4 (#595)."
    exit 4
}

if [ -z "$issue_dir" ] || [ ! -d "$issue_dir" ]; then
    indeterminate - - - "no issue to check for '$project' — no issue arg, no session pin, and the shared state names no usable issue_dir (${issue_dir:-<unset>}). A state fault, not a boundary verdict: name the issue (oneshot-zerodiff.sh $project <Issue-N>) or /devagent:use it, then re-run"
fi

# Tier gate. cleanup.sh reads the tier itself and only invokes this script on a
# oneshot, so this branch serves DIRECT invocation (the step-11 verify beat, an
# operator hand-run) and keeps both consumers on one predicate.
tier="$(checklist_template_name "$issue_dir/checklist.md")"
if [ "$tier" != oneshot ]; then
    emit n/a - - -
    exit 0
fi

# The acknowledged escape seam. A fail-closed verdict with no operator seam
# turns every configuration outside the validated set from "unsupported" into
# "unshippable" (register Issue-466), so one exists — checked BEFORE any
# measurement, because its purpose is trees this cannot measure. `-s` not `-e`:
# a zero-byte file is an accident, and an accident must not read as consent.
# Per-issue and persistent: it is only ever READ on the oneshot path, so a
# retier out of oneshot leaves it inert rather than stale. Deliberately NOT
# offered as the remedy for a `violated` verdict; in the refusal text below it
# is ordered last and labelled.
ack="$issue_dir/.devagent-oneshot-ack"
if [ -s "$ack" ]; then
    emit acknowledged - - -
    warn "oneshot boundary NOT CHECKED for $issue_label — $ack records an operator acknowledgement: $(head -1 "$ack"). This is a reviewed de-scoping, not a clean verdict (#595)."
    exit 5
fi

# Pre-flight BOTH of active_tree_resolve's die branches (its recorded-state-path
# die and its configured-source_dir dies) so neither can surface as a boundary
# verdict — a state or config fault is `indeterminate` with its real reason, not
# rc 1 (round-1 SE4, round-2 B6: the worktree branch is reachable after
# `revise.sh --retier oneshot` on a project that already ran step 8, so
# "unreachable by construction" was false).
wt="$(state_ctx_get "$project" worktree_path "$issue_arg" || true)"
case "$wt" in null|'""') wt="" ;; esac
if [ -n "$wt" ]; then
    if ! "$DEVAGENT_GIT" -C "$wt" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        indeterminate - - "$wt" "recorded worktree_path '$wt' is not a usable git tree — a state fault (stale worktree_path from an aborted session?), not a boundary verdict. Cannot classify"
    fi
else
    src="$(config_get_project_field "$project" source_dir 2>/dev/null || true)"
    if [ -z "$src" ] || [ ! -d "$src" ]; then
        indeterminate - - "${src:-<unset>}" "source_dir is unset or missing for '$project' — a configuration fault, not a boundary verdict. Cannot classify"
    fi
    if ! "$DEVAGENT_GIT" -C "$src" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        indeterminate - - "$src" "source_dir '$src' is not a git work tree — cannot classify"
    fi
fi
# Both die branches are now excluded, so this is the one authoritative resolver
# (recorded worktree, else source_dir — register Issue-590) and cannot die.
active_tree_resolve "$project" "$issue_arg"
tree="$ACTIVE_TREE_DIR"

branch="$("$DEVAGENT_GIT" -C "$tree" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
[ -n "$branch" ] && [ "$branch" != HEAD ] || branch=DETACHED

base_ref="$(config_get_project_field "$project" default_baseline 2>/dev/null || true)"
if [ -z "$base_ref" ]; then
    indeterminate "<unset>" "$branch" "$tree" "no default_baseline configured for '$project' — nothing to measure 'published' against. Cannot classify"
fi
base_sha="$("$DEVAGENT_GIT" -C "$tree" rev-parse --verify "$base_ref" 2>/dev/null)" || base_sha=""
if [ -z "$base_sha" ]; then
    indeterminate "$base_ref@unresolved" "$branch" "$tree" "default_baseline '$base_ref' does not resolve in $tree — refusing to fall back to HEAD, which would compare the tree against itself and report a clean verdict. Fetch the ref or fix default_baseline, then re-run"
fi
basis="$base_ref@$base_sha"

# The branch COMPARISON (not just the stamp). The same derivation cleanup.sh:63
# uses for its own restore, so the two agree on what "the base branch" means.
# This is the gate's ROUTINE trigger (register volk Issue-Fork-165 / lawfirm
# Issue-8: name the routine action in the message): the shared tree is often on
# a sibling issue's in-flight branch, because cleanup.sh:74 is the only thing
# that restores the base and it runs AFTER this gate. From another branch
# "published state" cannot be judged — rev-list would list the sibling's live
# work as "unpublished" and the retier remedy would be a false diagnosis.
base_branch="${base_ref##*/}"
if [ "$branch" != "$base_branch" ]; then
    # A LINKED worktree (git-dir under the main checkout's common dir) cannot
    # check out a branch the main checkout holds, so the routine remedy below
    # would fail when typed (step-15 review I3). Such a tree is a standard-tier
    # step-8 artifact — a oneshot has no branch step — so the remedy is the
    # tier, not the checkout.
    git_dir="$("$DEVAGENT_GIT" -C "$tree" rev-parse --git-dir 2>/dev/null || true)"
    common_dir="$("$DEVAGENT_GIT" -C "$tree" rev-parse --git-common-dir 2>/dev/null || true)"
    if [ -n "$git_dir" ] && [ "$git_dir" != "$common_dir" ]; then
        indeterminate "$basis" "$branch" "$tree" "the recorded worktree '$tree' is a LINKED git worktree on '$branch', not the base branch '$base_branch'. The base branch is held by the main checkout, so it cannot be checked out here; a linked worktree is the standard tier's branch-step artifact, and a one-shot has no branch step. If '$branch' carries this issue's work the issue is not a one-shot: bash $DEVAGENT_ROOT/scripts/revise.sh $project $issue_label --retier standard. If it carries none, remove the worktree ($DEVAGENT_GIT -C '$tree' worktree remove .) and record the decision in $ack, then re-run"
    fi
    indeterminate "$basis" "$branch" "$tree" "the source tree is on '$branch', not the base branch '$base_branch' — routine (a sibling issue's branch is checked out; cleanup restores the base only after this gate, and only for an issue with no recorded worktree), but published state cannot be judged from here. Remedy: git -C '$tree' checkout '$base_branch' (stash or commit anything you want to keep first), then re-run"
fi

# The commits half: the SHARED three-verdict contract, called unchanged. Its
# fail-safe direction (a git fault or an empty baseline => indeterminate, never
# skippable) is the invariant three other callers depend on; this caller maps
# the same three verdicts to its own actions rather than weakening any of them.
verdict="$(zero_diff_classify "$DEVAGENT_GIT" "$tree" HEAD "$base_sha")"

# The dirty half — required, not belt-and-braces: a dirty-only tree classifies
# as `empty` (measured, U1), so commits-only measurement would miss half of AC1.
# git's rc is read in THIS shell: `2>/dev/null` alone would collapse ABSENT and
# CANNOT-DETERMINE into one empty result and report a faulted status as a clean
# tree (register fleet Issue-73).
dirty_ok=1
dirty_out="$("$DEVAGENT_GIT" -C "$tree" status --porcelain 2>/dev/null)" || dirty_ok=0
if [ "$dirty_ok" -ne 1 ]; then
    indeterminate "$basis" "$branch" "$tree" "git status failed in $tree — cannot classify the working tree, and an unprovable invariant must not read as clean"
fi

case "$verdict" in
    empty)   violated=0 ;;
    commits) violated=1 ;;
    *)
        indeterminate "$basis" "$branch" "$tree" "zero_diff_classify returned '${verdict:-unknown}' against $basis in $tree — fail-safe: this never authorizes completion"
        ;;
esac
[ -z "$dirty_out" ] || violated=1

if [ "$violated" -eq 0 ]; then
    emit clean "$basis" "$branch" "$tree"
    exit 0
fi

# Capture BEFORE printing (see LIMITS: no early-closing reader anywhere). The
# `|| true` is safe: the verdict already came from zero_diff_classify, this
# list is display only, and an empty list prints nothing.
commits_list=""
if [ "$verdict" = commits ]; then
    commits_list="$("$DEVAGENT_GIT" -C "$tree" log --oneline HEAD "^$base_sha" 2>/dev/null || true)"
fi

emit violated "$basis" "$branch" "$tree"
# stderr repeats the three stamps on purpose: the stdout line above is the
# machine-read verdict; this block is the operator's, and reads alone.
{
    printf 'oneshot boundary VIOLATED for %s — the source tree carries UNPUBLISHED CHANGES, and a one-shot must close with the tree as the published base left it.\n' "$issue_label"
    printf '  tree:   %s (on %s)\n' "$tree" "$branch"
    printf '  basis:  %s\n' "$basis"
    if [ -n "$commits_list" ]; then
        printf '  commits not in %s (first 10):\n' "$base_ref"
        sed -n '1,10s/^/    /p' <<<"$commits_list"
    fi
    if [ -n "$dirty_out" ]; then
        printf '  uncommitted paths (first 10):\n'
        sed -n '1,10s/^/    /p' <<<"$dirty_out"
    fi
    # Remedies fix-first, with the silencing path last and labelled — a
    # first-listed remedy can be the guard's own bypass (register lawfirm
    # Issue-8). This gate CANNOT attribute, so it says so rather than accusing:
    # the tree is shared. And the retier's cost is stated, because a remedy
    # that understates its own cost pushes operators toward the silencing seam.
    printf '  THIS DOES NOT ASSERT THE ONE-SHOT WROTE THEM — the tree is shared. Judge the lists above, then:\n'
    printf '  If this one-shot produced them, escalate the tier:\n'
    printf '    bash %s/scripts/revise.sh %s %s --retier standard\n' \
        "$DEVAGENT_ROOT" "$project" "$issue_label"
    printf '    (a revision: appends the standard rows and RESTARTS THE ISSUE AT DRAFT (step 2) — the full standard rail from there; never destructive)\n'
    printf '  If they are NOT this one-shot'\''s, land them or clear them and re-run — commit and push, or `git fetch` when %s is merely stale locally. Do not discard work you have not inspected.\n' "$base_ref"
    printf '  Reviewed de-scoping only: `echo "<reason>" > %s` records an acknowledgement and skips this check for this issue (persists across revisions).\n' "$ack"
} >&2
exit 3
