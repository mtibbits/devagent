#!/usr/bin/env bash
# scripts/cleanup.sh — step 24. Switch source tree back to default_baseline (an issue
# with a recorded worktree leaves it alone, #944), commit devdoc and sync it with
# origin (#1148) if permissions.commit_devdoc=true, clear active_issue.
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
. "$DEVAGENT_ROOT/scripts/lib/io.sh"
. "$DEVAGENT_ROOT/scripts/lib/config.sh"
. "$DEVAGENT_ROOT/scripts/lib/state.sh"
. "$DEVAGENT_ROOT/scripts/lib/checklist.sh"
. "$DEVAGENT_ROOT/scripts/lib/log.sh"
. "$DEVAGENT_ROOT/scripts/lib/permission.sh"
. "$DEVAGENT_ROOT/scripts/lib/template_resolve.sh"   # #611: potholes.sh layer paths (the exclude pathspecs below)
. "$DEVAGENT_ROOT/scripts/lib/devdoc-repo.sh"        # #749: owned-path commit, read-only git, mid-merge; #1148 sync
# shellcheck source=/dev/null
. "$DEVAGENT_ROOT/scripts/lib/ci.sh"                 # #1148: _ci_secs reads DEVAGENT_DEVDOC_SYNC_SECS
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/issue-resolve.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/worktree.sh"      # #944: after quarantine.sh, which loads active.sh

: "${DEVAGENT_GIT:=git}"

project="${1:-}"
[ -n "$project" ] || die "project required"
config_is_project "$project" || die "unknown project '$project'"

# #240: a pinned session cleans up ITS issue — derive the dir instead of
# trusting the shared slot (which belongs to the other session). The pin is
# VALIDATED first (review MED: a traversal pin like Issue-2/../Issue-1 would
# otherwise run the full cleanup against another issue's dir).
# #331: resolve the target issue ONCE (arg → pin → shared state) and let
# issue_arg follow it — previously issue_arg was arg → SHARED state (skipping the
# pin), so a pinned session's devdoc commit + permission plan named the OTHER
# session's issue. gc_issue (below) already uses the arg→pin→state chain.
trust_entry_check "cleanup" "$project"
cleanup_target="${2:-}"; cleanup_target="${cleanup_target##*/}"
[ "$cleanup_target" != "--" ] || cleanup_target=""
# #1098: a bare number names its one full id before the pin fallback and the guard.
issue_resolve_or_exit "cleanup" "$project" "" "$cleanup_target" "${3:-}" dir strict
cleanup_target="$IRES_ID"; cleanup_arg="$IRES_ID"
[ -n "$cleanup_target" ] || cleanup_target="${DEVAGENT_ACTIVE_ISSUE:-}"
quarantine_guard "cleanup" "$project" "$cleanup_target"
if [ -n "$cleanup_target" ]; then
    _state_issue_id_ok "$cleanup_target" \
        || die "invalid issue id '$cleanup_target' (allowed: A-Za-z0-9 _ -)"
    issue_dir="$(issue_dir_for "$project" "$cleanup_target")"
else
    cleanup_target="$(state_get "$project" active_issue 2>/dev/null || true)"
    issue_dir="$(state_get "$project" issue_dir 2>/dev/null || true)"
fi
issue_arg="$cleanup_target"
[ -d "$issue_dir" ] || die "issue_dir not set or missing"

# #242 (generalizes #231): refuse to close while ANY prior closeout step is
# non-terminal — updatewbs/impact/lessonslearned are exactly the steps skipped
# when "the code is merged, I'm done" (Issue-78/79/80), and lessonslearned is
# the [actionable]->reap producer whose loss is silent and unrecoverable.
# Design A1+B1+C2 per the issue: block (die) on all three, naming every
# offender at once; the per-step escape is marking [-] (skip), auditable in
# the checklist. BY NAME (numbers vary by template), absent step => no gate.
# #885: mergemr joins the list — a [?] there is a PR still waiting to merge.
# Runs before any side effect (the tree restore below).
offenders="$(checklist_nonterminal_by_names "$issue_dir/checklist.md" mergemr updatewbs impact lessonslearned)"
if [ -n "$offenders" ]; then
    # Derive the remediation commands from the offender list itself — one
    # authoritative name list (the helper args above).
    fix_cmds="$(printf '%s\n' "$offenders" | sed 's/:.*$//; s|^|/devagent:|' | tr '\n' ' ')"
    die "closeout steps not terminal: ${offenders//$'\n'/ } — run ${fix_cmds}first, or mark a genuinely-empty step [-] via /devagent:checklist-mark, then re-run (#242)"
fi

# #594: the lessons lint is ENFORCED here. Step 23 writes lessonsLearned.md and
# this step commits it, so this is the one scripted chokepoint every new corpus
# file passes through. Pre-side-effect, the #242 placement: a die leaves the
# tree on the issue branch and a re-run after the fix is safe; cleanup is the
# --auto chain's last step, so the die strands nothing (register Issue-242).
# KEYED ON THE FILE, not the glyph proxy: present => linted whatever the glyph;
# lessonslearned [x] + absent => refused (a missing input is a failure,
# Issue-611); [-] or no row + absent => no subject — the existing auditable skip.
# Policy and remedies in full: commands/cleanup.md, "Precondition (#594)".
ll="$issue_dir/lessonsLearned.md"
ll_remedy() {
    printf '%s' "Fix first: every entry needs a tag from the closed taxonomy (actionable reference norm pattern) — add a '- Tags: [<tag>]' line under a '### claim' heading, or an indented '  - Tags: [<tag>]' line under a flat '- **claim**' bullet (shapes: templates/lessonsLearned_template.md); check with 'bash \"$DEVAGENT_ROOT/scripts/lessons-lint.sh\" \"$ll\"', then re-run. Reviewed de-scoping only: with NO lessons file at all, '/devagent:checklist-mark --by-name \"$issue_dir\" lessonslearned -' records the step as skipped and leaves this issue out of the reap pipeline; a file that is PRESENT is linted whatever the glyph says (#594)."
}
if [ -f "$ll" ]; then
    ll_rc=0
    ll_out="$("$DEVAGENT_ROOT/scripts/lessons-lint-corpus.sh" "$ll" 2>&1)" || ll_rc=$?
    case "$ll_rc" in
        0) : ;;
        1) die "the lessons file /devagent:lessonslearned wrote does not lint clean:
$ll_out
$(ll_remedy)" ;;
        # rc 2 = could not RUN: an unproven invariant does not close (#595 rc-4).
        *) die "the lessons lint could not RUN (rc=$ll_rc) — a tooling fault, not a lint verdict, and an unproven file does not close an issue:
$ll_out" ;;
    esac
# "|| true": the helper returns 1 on an absent row, which a bare capture turns
# into a silent abort under set -e (register devagent Issue-589).
elif [ "$(checklist_step_state_by_name "$issue_dir/checklist.md" lessonslearned 2>/dev/null || true)" = x ]; then
    die "lessonslearned is [x] but there is no lessonsLearned.md at $ll — run /devagent:lessonslearned to write it. $(ll_remedy)"
fi

# #595: enforce the ONESHOT no-repo-diff boundary mechanically, BEFORE any side
# effect — the same placement the #242 and #586 gates use, and load-bearing
# here: the tree restore below is a `git checkout`, which would carry a dirty
# oneshot footprint onto the base branch.
# The TIER READ LIVES HERE, not only in the checker, so a non-oneshot close
# spawns no subprocess and its output is byte-identical to today (the checker
# pays a bash spawn, seven lib sources and a python3 config read before its own
# tier gate). cleanup.sh already sources lib/checklist.sh (line 11), and this
# read goes through the same single-source helper the checker uses, and the
# checker resolves its TARGET through the same arg -> pin -> shared-slot chain
# as above (redmr M1), so both read the one checklist this close is about
# ("omits step 12" was never a oneshot key — research omits 12 too).
# The checker owns the whole predicate; this site owns only verdict->action.
# --auto CHAIN TRACE (register Issue-242 — "a die mid-chain is a different
# product than one on direct invocation, and warnings can't gate autonomous
# flows"): cleanup is the chain's through-target (next.sh:64), so a die here
# ends the chain non-zero with this message last, and nothing downstream is
# stranded because cleanup is the last step. A warn would scroll past unread in
# exactly the autonomous flow that most needs the gate.
if [ "$(checklist_template_name "$issue_dir/checklist.md")" = oneshot ]; then
    os_rc=0
    "$DEVAGENT_ROOT/scripts/oneshot-zerodiff.sh" "$project" "$issue_arg" || os_rc=$?
    case "$os_rc" in
        0) : ;;   # clean — the invariant holds
        5) : ;;   # operator-acknowledged; the checker already warned loudly
        3) die "oneshot boundary VIOLATED — see above. A one-shot is an operational action, not a repo change. If this issue produced the listed changes, escalate with 'bash $DEVAGENT_ROOT/scripts/revise.sh $project $issue_arg --retier standard' (restarts the issue at draft, step 2) and re-run the chain; if it did not, land or clear them first. This check cannot attribute them — the tree is shared (#595)." ;;
        4) die "oneshot boundary INDETERMINATE — see above. An invariant that cannot be proven must not authorize completion. Apply the remedy the checker named (the routine one: check out the base branch in the shared tree), then re-run. Reviewed de-scoping only: 'echo \"<reason>\" > $issue_dir/.devagent-oneshot-ack' records an acknowledgement and skips the check for this issue (#595)." ;;
        *) die "oneshot boundary check could not RUN (rc=$os_rc) — a usage or tooling fault, not a boundary verdict; see above (#595)." ;;
    esac
fi

source_dir="$(config_get_project_field "$project" source_dir)"
devdoc_dir="$(config_get_project_field "$project" devdoc_dir)"
baseline="$(config_get_project_field "$project" default_baseline)"
base_branch="${baseline##*/}"

# #586: refuse a promotion CLAIM the register does not carry, BEFORE any side
# effect (the #242 placement). A claim can only come from a lessonslearned: log
# line or a staging file, so the common case skips the process entirely.
if [ -f "$issue_dir/potholes-promotion.md" ] || grep -q 'lessonslearned:' "$issue_dir/checklist.md" 2>/dev/null; then
    "$DEVAGENT_ROOT/scripts/promote-potholes.sh" "$project" "$issue_dir" --check \
        || die "pothole-promotion check failed (#586) — see above"
fi

# Restore source tree to base branch. --no-overwrite-ignore (#1075): refuse,
# never overwrite, an ignored file the base branch tracks; checkout_refused
# exits here with git's code, before the row mark.
# #944: an issue with a recorded worktree never had source_dir, so whatever is checked
# out there is another session's; leave it, whether or not the worktree still exists.
# The state GC runs much later, so a close that fails keeps the record for its re-run.
wt_rc=0
recorded_wt="$(worktree_recorded "$project" "$issue_arg")" || wt_rc=$?
case "$wt_rc" in
    0)
        src_on="$(worktree_head_branch "$source_dir" 2>/dev/null)" || src_on="an unreadable HEAD"
        src_on="${src_on:-a detached HEAD}"
        listed_rc=0; worktree_listed "$source_dir" "$recorded_wt" || listed_rc=$?
        if [ "$listed_rc" -eq 0 ]; then
            # No --force: git's refusal of a dirty tree protects unsaved work.
            wt_how="Remove it with: git -C '$source_dir' worktree remove '$recorded_wt'"
        elif [ "$listed_rc" -eq 2 ]; then
            wt_how="git could not list the worktrees; check it by hand"
        elif worktree_live "$source_dir" "$recorded_wt"; then
            wt_how="It is a separate clone, not a git worktree: delete the directory by hand when nothing in it is needed"
        else
            wt_how="git does not list it as a worktree; if the directory exists, check it by hand"
        fi
        warn "$issue_arg has a recorded worktree, so source_dir $source_dir is left as it is, on $src_on (no checkout of $base_branch). Worktree: $recorded_wt. $wt_how. The recorded path is cleared when this close finishes."
        tree_note="source tree not restored (recorded worktree $recorded_wt)" ;;
    1)
        ( cd "$source_dir" && "$DEVAGENT_GIT" checkout --no-overwrite-ignore "$base_branch" ) \
            || checkout_refused $?
        tree_note="tree restored" ;;
    *) die "cannot read the state of $issue_arg, so whether it has a recorded worktree is unknown; nothing was changed. Fix $(state_path "$project") and re-run" ;;
esac

# #749: the close, in order — the devDoc repository lock in TWO holds, never
# across a network call (spec §3.3; commands/cleanup.md has the narrative):
#   hold 1 (only for a pending promotion that will apply): the register drain,
#     run as a reentrant child; released before anything else.
#   then, unheld: the cleanup row marked done and its log line, and the WBS
#     reconcile (wbs-update.sh takes the lock for its own write, after its
#     tracker calls).
#   hold 2 (commit_devdoc = true, devdoc in git): the #611 layer lookup, the
#     unowned report, the owned-path commit, and the state GC; released before
#     the devDoc sync.
#   the devDoc sync (#1148; commit_devdoc = true, devdoc in git, an origin):
#     fetch, merge and push with the network unlocked and one short hold of its
#     own; a failed sync warns and the close still exits 0. The transcript
#     archive runs last, unheld.
# A close that fails after the row is marked never reads as closed: the EXIT
# trap returns the row to [~], logs a cleanup_open line, keeps the issue's
# state (the GC runs only after the commit) and exits 1 with a re-run remedy.
commit_devdoc="$(permission_value "$project" commit_devdoc)"   # #713: the policy alone under trust
_cleanup_armed=0; _cleanup_closed=0; _cleanup_reason=""
_cleanup_exit() {
    local rc=$?
    devdoc_lock_release || true
    if [ "$_cleanup_armed" = 1 ] && [ "$_cleanup_closed" != 1 ]; then
        [ -n "$_cleanup_reason" ] || _cleanup_reason="aborted (exit $rc)"
        ( checklist_mark_by_name "$issue_dir/checklist.md" cleanup '~' ) || true
        ( log_append "$issue_dir" cleanup_open "NOT closed - $_cleanup_reason; step left [~], state kept; re-run /devagent:cleanup" ) || true
        info "cleanup: $_cleanup_reason - the cleanup step is left [~] and the issue's state is kept; fix the cause above and re-run /devagent:cleanup $project $issue_arg" || true
        exit 1
    fi
}
# _cleanup_leave_open <reason> — end the close as NOT closed (the EXIT trap
# does the rest).
_cleanup_leave_open() { _cleanup_reason="$1"; _cleanup_armed=1; exit 1; }
trap _cleanup_exit EXIT
trap '_cleanup_reason=interrupted; exit 130' INT TERM
# _cleanup_hold — take the devDoc repository lock or leave the close open.
_cleanup_hold() {
    local rc=0
    devdoc_lock_acquire "$devdoc_dir" "$issue_arg" "/devagent:cleanup $project $issue_arg" || rc=$?
    case "$rc" in
        0) ;;
        1) _cleanup_leave_open "devdoc lock timeout" ;;
        *) _cleanup_leave_open "devdoc lock location cannot be determined" ;;
    esac
}
devdoc_git=0
devdoc_in_git "$devdoc_dir" >/dev/null || devdoc_git=$?
# #749 red-team: hold 1, the reconcile's own write and hold 2 share ONE
# deadline (spec §3.3), so this close's lock waits total at most the bound.
devdoc_lock_deadline_start
if [ "$commit_devdoc" = true ] && [ "$devdoc_git" -eq 2 ]; then
    warn "cleanup: cannot determine the devdoc lock for $devdoc_dir: a .git entry exists but git rev-parse failed there - fix git (PATH, safe.directory)"
    _cleanup_leave_open "devdoc lock location cannot be determined"
fi

# #586/#611: drain the pending register promotion NOW, after the source-tree
# restore. The drain commits each devdoc-resident layer file ITSELF (one
# path-scoped commit per layer, operator identity) — the devdoc commit below
# never carries them. rc 3 = deferred (stays pending, stays loud). Re-running
# cleanup after a die here is safe (--apply is idempotent).
# #749 hold 1: only a drain that will apply (pending, commit_devdoc, in git)
# runs under cleanup's lock; the drain is then a reentrant child that records
# cleanup as the holder. Otherwise it runs unheld and defers or no-ops as
# before. A drain failure (the die below) is not armed: the row stays as it was.
if [ -f "$issue_dir/potholes-promotion.md" ]; then
    if grep -q '^status: pending' "$issue_dir/potholes-promotion.md" \
        && [ "$commit_devdoc" = true ] && [ "$devdoc_git" -eq 0 ]; then
        _cleanup_hold
    fi
    pp_rc=0
    "$DEVAGENT_ROOT/scripts/promote-potholes.sh" "$project" "$issue_dir" --apply || pp_rc=$?
    devdoc_lock_release   # a no-op unless hold 1 was taken
    if [ "$pp_rc" -eq 3 ]; then
        warn "cleanup: pothole promotion DEFERRED — $issue_dir/potholes-promotion.md stays pending; see the reason above. Environment causes (commit_devdoc flag, dirty/untracked register, mid-merge, containment, held lock): fix and re-run promote-potholes.sh $project $issue_dir --apply. A pre-existing register-contract violation in the layer file (#613: '<file>:<line>: <reason>' is quoted — fix that line by hand, then re-run --apply). An op-validation cause (#612: STALE, multi-hit, old+new both present, a failed rail — the op and line are quoted): close the op with promote-potholes.sh $project $issue_dir --drop <op> (then reword the lessonslearned: log line if it counted that op), or land it by hand and set 'status: applied by-hand <sha>'; re-running --apply alone re-DEFERs"
    elif [ "$pp_rc" -ne 0 ]; then
        die "cleanup: pothole promotion FAILED (rc=$pp_rc) — the failing layer was restored; any layer commit reported above is already in devdoc history and the staging file stays pending (#586/#611)"
    fi
fi

# #1359: say when a register layer is over its size ceiling, as the drain left it
# (applied, deferred or nothing staged). Information only: never this close's outcome.
potholes_ceiling_report "$project" || true

# Record cleanup as done BEFORE the devdoc commit, so the commit carries the
# row and its log line. From here a failed close is armed: the EXIT trap puts
# the row back to [~] (a later cleanup_open line tells statusreport the close
# did not complete).
_cleanup_armed=1
checklist_mark_by_name "$issue_dir/checklist.md" cleanup x
log_append "$issue_dir" cleanup "$tree_note; devdoc commit and state GC follow${NOTE:+ - $NOTE}"

# Reconcile the WBS against the now-completed checklist so the leaf for
# this issue flips to [x]. --if-exists silently no-ops if the project
# has no WBS.md (it's an optional artifact). The closing issue is still in
# the shared slot (the state GC runs after the commit), so --skip-state-slot
# resolves the auto-add candidate as the close always has: an explicit pin
# still wins, the slot rung is skipped (#749). Unheld: wbs-update.sh takes
# the lock for its own write, after its tracker calls.
# Exit 4 (#754): WBS.md was written but its ownership record was not.
wbs_rc=0
"$DEVAGENT_ROOT/scripts/wbs-update.sh" --if-exists --skip-state-slot "$project" || wbs_rc=$?
if [ "$wbs_rc" -eq 4 ]; then
    warn "cleanup: WBS.md was updated but its ownership record was not saved (non-fatal) - follow the wbs update line above: it names the cause and the re-run"
elif [ "$wbs_rc" -ne 0 ]; then
    warn "cleanup: wbs reconcile failed (non-fatal) - the WBS leaf for $issue_arg was NOT updated; after the close, re-run /devagent:wbs update $project"
fi

# Commit devdoc if permitted (#749 hold 2: lookup, report, commit and GC).
if [ "$commit_devdoc" = "true" ]; then
    plan="cleanup plan: commit + push devdoc updates for $issue_arg"
    permission_gate "$project" commit_devdoc "$plan"
    [ "$devdoc_git" -ne 0 ] || _cleanup_hold
    cd "$devdoc_dir"

    # #140: --porcelain reports untracked files too. A fresh Issue-NNN/ dir from
    # pull.sh this cycle is entirely untracked; the old `git diff` guard saw only
    # tracked modifications and silently skipped the commit.
    # #611: the register LAYER FILES are the drain's to commit, never this
    # commit's: a layer the drain DEFERred on (dirty/untracked — another
    # session's edit) must not be committed here under devagent@local (#611
    # review). Since #749 the commit takes only its owned paths, so it cannot
    # carry a layer file; the layer paths under devdoc_dir are looked up only as
    # the unowned report's exclude pathspecs. A failed lookup therefore no
    # longer refuses the commit (#749 red-team: refusing left the closed issue's
    # dir uncommitted for good, with nothing to protect): it warns, and the
    # report may then list a layer file.
    _dc="$(pwd -P)"; excl=(); _lk=1
    _lp_pr="$(potholes_project_path "$project")"  || _lk=0
    _lp_wf="$(potholes_workflow_path "$project")" || _lk=0
    if [ "$_lk" -ne 1 ]; then
        warn "cleanup: register layer lookup failed (see above) - the devdoc commit still takes only $issue_arg's owned paths, but the unowned report may list a register layer file; fix [paths] potholes_workflow / the config"
    fi
    for _lp in "$_lp_pr" "$_lp_wf"; do
        [ -n "$_lp" ] && [ -d "$(dirname "$_lp")" ] || continue
        _lpc="$(cd "$(dirname "$_lp")" && pwd -P)/$(basename "$_lp")"
        case "$_lpc" in "$_dc"/*) excl+=(":(exclude)${_lpc#"$_dc"/}") ;; esac
    done
    unset _dc _lp _lpc _lp_pr _lp_wf
    # #749: the commit carries ONLY the paths this cleanup owns (the issue dir,
    # plus WBS.md when it changed) — never another issue's dir, a capture, or
    # another project's staged edit. devdoc_owned_pathspecs is the one definition
    # of the set; devdoc_commit_paths (#1056) probes, adds and commits those paths
    # alone, and waits out a briefly held index.lock. A `git status` that fails, in
    # either, leaves the close open: it is never "nothing to commit".
    _own_rc=0
    devdoc_owned_pathspecs "$devdoc_dir" "$issue_dir" || _own_rc=$?
    # #749 item 5: what this cleanup does NOT own is reported, never swept —
    # one line, a warning only for stale work no session is carrying. Not
    # printed when there is no owned set (rc 1/2/3), where it would list the
    # issue's own dir.
    [ "$_own_rc" -ne 0 ] || devdoc_unowned_report "$project" "$devdoc_dir" "$issue_arg" "${excl[@]}"
    if [ "$_own_rc" -eq 2 ]; then
        warn "cleanup: issue dir $issue_dir is not inside the git repository holding $devdoc_dir - devdoc commit skipped; commit it by hand"
    elif [ "$_own_rc" -eq 3 ]; then
        _cleanup_leave_open "devdoc commit failed: git status failed"
    elif [ "$_own_rc" -eq 0 ]; then
        _dc_rc=0
        devdoc_commit_paths . --as-devagent -m "devdoc: $issue_arg cleanup" -- "${DEVDOC_OWNED[@]}" || _dc_rc=$?
        case "$_dc_rc" in
            0|2) ;;                                          # committed, or nothing to commit
            3) warn "cleanup: devdoc repository $(devdoc_repo_top .) is mid-merge (MERGE_HEAD present) - finish or abort the merge"
               _cleanup_leave_open "devdoc repository mid-merge (MERGE_HEAD present)" ;;
            *) _cleanup_leave_open "devdoc commit failed: $DEVDOC_COMMIT_WHY" ;;
        esac
    fi
fi

# State GC — AFTER the devdoc commit (#749): a close whose commit failed keeps
# the issue's context so the re-run has it. Clear the per-issue context and GC
# any leftover snapshot for this issue (#98), with its displaced, parked and
# pulled entries (#1155: launch reads [pulled] to find the machine that has it).

# #240: GC the ISSUE BEING CLEANED, and touch the shared slot only when that
# issue owns it. A pinned session finishing Issue-2 while the shared pointer
# says Issue-1 must GC context.Issue-2 — not Issue-1's live table — and must
# not wipe the other session's top-level keys or pointer.
# Precedence: explicit arg (the arg IS the issue) → pin → shared state.
# #1098: the explicit arg as resolved above (a bare number is its full id).
gc_issue="$cleanup_arg"
[ -n "$gc_issue" ] || gc_issue="${DEVAGENT_ACTIVE_ISSUE:-}"
if [ -z "$gc_issue" ]; then
    gc_issue="$(state_get "$project" active_issue 2>/dev/null || true)"
fi
if [ -z "$gc_issue" ] || [ "$gc_issue" = "null" ]; then
    gc_issue="${issue_arg##*/}"
fi
shared_active="$(state_get "$project" active_issue 2>/dev/null || true)"
if [ -n "$gc_issue" ] && [ "$gc_issue" != "--" ]; then
    # #1155: the issue's context, displaced (#415), parked and pulled entries
    # go in ONE transaction: all four or none.
    state_issue_forget "$project" "$gc_issue"
fi
# #417: touch the shared slot ONLY when the issue being cleaned actually OWNS it
# (shared_active == gc_issue). The old guard keyed on pin-ABSENCE (a session
# property), so an unpinned `cleanup <proj> Issue-B` while active_issue=Issue-A
# ran state_context_clear + active_issue="" and wiped Issue-A's live top-level
# mirror. Ownership is a property of the SLOT, not of DEVAGENT_ACTIVE_ISSUE: this
# still clears on the normal unpinned cleanup of the active issue (shared==gc) and
# on a pinned session cleaning its own issue, and still skips a pinned session
# whose slot names another issue — but never clobbers a different active issue.
if [ "$shared_active" = "$gc_issue" ]; then
    # #536 redmr MAJOR: state_cleanup_finish resets spike_worktree_path along with the
    # other issue keys. If a spike worktree SURVIVED (a crashed create/teardown), that
    # reset erases the only pointer to it — turning a passive gap into active
    # pointer-erasure. Warn with the path BEFORE it is discarded.
    _spike_orphan="$(state_ctx_get "$project" spike_worktree_path "$issue_arg" 2>/dev/null || true)"
    if [ -n "${_spike_orphan:-}" ] && [ -e "$_spike_orphan" ]; then
        warn "spike worktree still present at '$_spike_orphan' — cleanup is about to clear the recorded path. Remove it by hand (git worktree remove --force '$_spike_orphan') or it becomes an untracked orphan."
    fi
    state_cleanup_finish "$project"   # #418: clear+stamp+pointer in ONE transaction
else
    info "cleanup: ${gc_issue} does not own the shared active_issue (${shared_active:-<none>}) — shared slot left untouched"
fi
_cleanup_closed=1
devdoc_lock_release

# #351: remove this issue's keyed analyze build dirs from the shared source
# tree. Per-issue keying isolates concurrent chains but would grow unbounded
# otherwise; cleanup bounds it to in-flight issues. The `-*` requires a dash
# after the key, so cleaning Issue-1 cannot wipe Issue-10's dirs (prefix).
# After the release (#749 review): a source-tree removal, not a devDoc write.
if [ -n "$gc_issue" ] && [ "$gc_issue" != "--" ]; then
    _bk="$(printf '%s-%s' "$project" "$gc_issue" | tr -c 'A-Za-z0-9' '-')"
    rm -rf -- "$source_dir/build-$_bk" 2>/dev/null || true
    for _d in "$source_dir/build-$_bk"-*; do
        [ -e "$_d" ] && rm -rf -- "$_d"
    done
    unset _bk _d
fi

# #1148: the devDoc sync - after the lock release; its own short hold only.
# wbs-update.sh's --sync-devdoc block (#1149, step 21) uses this same gate: keep them alike.
if [ "$commit_devdoc" = true ] && [ "$devdoc_git" -eq 0 ] && devdoc_sync_repo "$devdoc_dir"; then
    _ci_secs DEVAGENT_DEVDOC_SYNC_SECS 30                             # read only when a sync can run
    devdoc_sync "$devdoc_dir" "$issue_arg" "$_CI_SECS" || warn "$DEVDOC_SYNC_LINE"
fi


# #735: rebuild <devagent_home>/actuals.json when it is stale, DETACHED. A
# build reads every transcript and runs one milestones.sh per project (tens of
# seconds to minutes of tracker calls), longer than a close's launcher budget,
# so the close never waits for it. Only the age gate runs here (actuals.py
# preflight --if-stale: one interpreter, no network; a file written at an older
# actuals_version is stale too, #1281): fresh is silent. Stale
# starts `actuals.sh --if-stale` in its own session (setsid where present),
# bounded by `timeout` where present, its output in actuals-rebuild.log, its
# pid in actuals-rebuild.pid and its exit status in actuals-rebuild.status. A
# stale close whose pid file is younger than that bound and names a live process
# starts no second rebuild; an older pid file is ignored (its pid may have been
# reused; without `timeout` a rebuild may still run, and an overlap is harmless:
# each write is atomic). The next close, fresh or stale, warns once about a
# non-zero status (124: timed out; 4: written, but missing a source the file it
# replaced had) and keeps that run's log as actuals-rebuild.log.1. Every
# failure warns and the close completes. Called inside the [archive] gate, after
# the archive run, so an unconfigured close still spawns nothing.
ACTUALS_REBUILD_TIMEOUT_S=900
_actuals_rebuild() {
    local home rc=0 pid log pidf statusf last
    home="$(devagent_home)"
    log="$home/actuals-rebuild.log" pidf="$home/actuals-rebuild.pid" statusf="$home/actuals-rebuild.status"
    # Before the age gate: a degraded build (4) left a fresh file behind.
    last="$(cat "$statusf" 2>/dev/null)" || last=""
    rm -f "$statusf"
    if [[ -n "$last" && "$last" != 0 ]]; then
        mv -f "$log" "$log.1" 2>/dev/null || true
        case "$last" in
            124) warn "cleanup: the last actuals rebuild timed out after ${ACTUALS_REBUILD_TIMEOUT_S}s (log: $log.1)" ;;
            4)   warn "cleanup: the last actuals rebuild wrote actuals.json without a source the file it replaced had (log: $log.1)" ;;
            *)   warn "cleanup: the last actuals rebuild failed (exit $last; log: $log.1)" ;;
        esac
    fi
    DA_HOME="$home" python3 "$DEVAGENT_ROOT/scripts/lib/actuals.py" preflight --if-stale || rc=$?
    case "$rc" in
        3) return 0 ;;   # fresh
        0) ;;
        *) warn "cleanup: actuals rebuild failed (non-fatal)"; return 0 ;;
    esac
    if [ -n "$(find "$pidf" -mmin "-$(( ACTUALS_REBUILD_TIMEOUT_S / 60 + 1 ))" 2>/dev/null)" ] \
            && pid="$(cat "$pidf" 2>/dev/null)" && [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
        info "an actuals rebuild is already running (pid $pid); not starting another"
        return 0
    fi
    local cmd=(bash "$DEVAGENT_ROOT/scripts/actuals.sh" --if-stale)
    command -v timeout >/dev/null 2>&1 && cmd=(timeout "$ACTUALS_REBUILD_TIMEOUT_S" "${cmd[@]}")
    # A wrapper records the exit status; its pid is the one the pid file names.
    # shellcheck disable=SC2016  # expanded by the wrapper, not here
    cmd=(bash -c 'rc=0; "$@" || rc=$?; (umask 077; echo "$rc" > "$0")' "$statusf" "${cmd[@]}")
    command -v setsid >/dev/null 2>&1 && cmd=(setsid "${cmd[@]}")
    # stdin, stdout, stderr and fd 3 (a test harness's) are not inherited, so
    # nothing waits on the child.
    ( umask 077; : > "$log" ) 2>/dev/null || { warn "cleanup: actuals rebuild failed (non-fatal)"; return 0; }
    DA_HOME="$home" nohup "${cmd[@]}" </dev/null >>"$log" 2>&1 3>&- &
    pid=$!
    ( umask 077; echo "$pid" > "$pidf" ) 2>/dev/null || true
    info "rebuilding actuals.json in the background (log: $log)"
}

# #731: copy this machine's transcripts into the durable archive when
# [archive].transcripts_dir is set (scripts/lib/archive-transcripts.py owns
# every rule). The bash-side table test keeps an unconfigured close spawn-free
# and its output byte-identical. Non-fatal like the WBS reconcile: a refusal or
# a failed file warns and the close completes. DA_HOME is passed explicitly so
# the helper reads the config this script resolved.
# The table test admits the table ([archive], [archive.x]), dotted-key
# (archive.<key>) and inline-table (archive = {...}) forms; quoted keys are not
# matched. A false match only costs a spawn.
if grep -Eq '^[[:space:]]*(\[[[:space:]]*archive[[:space:]]*[].]|archive[[:space:]]*[.=])' "$(config_path)" 2>/dev/null; then
    DA_HOME="$(devagent_home)" "$DEVAGENT_ROOT/scripts/archive-transcripts.sh" --if-configured || \
        warn "cleanup: transcript archive failed (non-fatal)"
    _actuals_rebuild
fi

# #1169: the efficiency review nudge - last, after the lock release, the sync and the
# archive, whatever commit_devdoc is, with the closed dir's own id (the shared slot is
# cleared by now and, in a pinned session, may name another issue). Silent when nothing
# is due; bounded; never fails the close.
_due_id="${issue_dir%/}"; _due_id="${_due_id##*/}"
_due=("$DEVAGENT_ROOT/scripts/efficiency.sh" "$project" --due "$_due_id")
command -v timeout >/dev/null 2>&1 && _due=(timeout 30 "${_due[@]}")
_due_rc=0; "${_due[@]}" || _due_rc=$?
if [ "$_due_rc" -eq 124 ]; then
    warn "cleanup: efficiency review check timed out after 30 s (non-fatal) - the issue is closed"
elif [ "$_due_rc" -ne 0 ]; then
    warn "cleanup: efficiency review check failed (exit $_due_rc, non-fatal) - the issue is closed; see the lines above"
fi
