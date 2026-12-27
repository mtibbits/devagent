#!/usr/bin/env bash
# issue-context.sh — #751: the one place a model-run step takes its
# issue's tree, branch, baseline and pending review comments from. Read-only.
#
# Usage: issue-context.sh <project> <Issue-N>
# Both are required: a session pin or the shared active_issue never picks the
# issue, so two sessions on one project cannot read each other's values (#659).
#
# stdout, on exit 0 only, is these four lines in this order. A value runs to the
# end of its line, so a path keeps its spaces; an unset value is empty.
#     tree=<the recorded worktree_path, else the project's source_dir>
#     branch=<the issue's branch>
#     baseline_sha=<the commit its diff starts from>
#     pending_comments_file=<the review comments a revision's draft must read>
#
# branch and baseline_sha are printed once the active revision block's branch row
# is [x]. Before that (a pending or skipped row, or a tier with none) both are
# empty and the exit is 0: no step before branch uses them.
#
# Exits: 0; 1 the project, issue, state or tree cannot be resolved (a recorded
# worktree that is gone is refused, never replaced by source_dir); 2 usage; 3 the
# branch step is done and branch or baseline_sha is empty: stderr names the key and
# prints one `fix:` line for each. A caller stops on any non-zero exit.
#
# redraft.sh --tree prints the same tree, by the same rule, for the steps that must
# also be refused on a held issue; this lookup has no guard.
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
source "$PLUGIN_ROOT/scripts/lib/active.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/worktree.sh"

_usage() {
  echo "usage: issue-context.sh <project> <Issue-N>" >&2
  exit 2
}

[ "$#" -eq 2 ] || _usage
project="$1" issue="$2"
# A full issue id, as redraft.sh takes it: no path, no dot, no bare number.
if ! [[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$ ]] || [[ "$issue" =~ ^[0-9]+$ ]]; then
  _usage
fi
config_is_project "$project" || die "unknown project '$project'"
issue_dir="$(issue_dir_for "$project" "$issue")"
ck="$issue_dir/checklist.md"
[[ -f "$ck" && -r "$ck" ]] || die "$issue has no readable checklist: $ck"

# _read <key>: the issue's own value into REPLY. Never muted: active_tree_resolve
# below mutes its own state read and falls back to source_dir, so a state file that
# cannot be read has to be refused here.
_read() {
  REPLY="$(state_issue_get "$project" "$issue" "$1")" \
    || die "cannot read $1 of $issue from $(state_path "$project")"
  REPLY="${REPLY//$'\r'/}"
  case "$REPLY" in null|'""') REPLY="" ;; esac
}
_read branch;                branch="$REPLY"
_read baseline_sha;          baseline_sha="$REPLY"
_read pending_comments_file; pending="$REPLY"

active_tree_resolve "$project" "$issue"     # setter-globals, and it dies; never $( … )
tree="$ACTIVE_TREE_DIR"

# The active block only: the by-name reader that falls back to an older block
# would call a new revision's pending branch step done.
glyph="$(checklist_active_step_state_by_name "$ck" branch)" || glyph=""
if [ "$glyph" != x ]; then
  branch="" baseline_sha=""
elif [ -z "$branch" ] || [ -z "$baseline_sha" ]; then
  missing="" fixes=""
  if [ -z "$branch" ]; then
    on="$(worktree_head_branch "$tree" 2>/dev/null)" || on="(git cannot say)"
    missing="no branch"
    fixes="  fix: set [context.$issue].branch in $(state_path "$project") to the issue's branch; the tree is on: ${on:-(detached)}"$'\n'
  fi
  if [ -z "$baseline_sha" ]; then
    # rebaseline.sh needs the branch, so with both missing its line comes second.
    fixes+="  fix: ${missing:+then }bash $(printf '%q' "$PLUGIN_ROOT/scripts/rebaseline.sh") $project $issue"$'\n'
    missing="${missing:+$missing and }no baseline_sha"
  fi
  printf 'issue-context.sh: %s: the branch step is done, but its state has %s\n%s' "$issue" "$missing" "$fixes" >&2
  exit 3
fi

printf 'tree=%s\nbranch=%s\nbaseline_sha=%s\npending_comments_file=%s\n' \
  "$tree" "$branch" "$baseline_sha" "$pending"
