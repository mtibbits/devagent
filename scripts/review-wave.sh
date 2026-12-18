#!/usr/bin/env bash
# scripts/review-wave.sh — #669: one review wave per issue (spec §5.2).
#
#   review-wave.sh <project> <Issue-N> range    read-only: the diff range step 15's full run reviews
#
# range prints one line:
#   range: <reviewed>..<head> (since implement review)
#   range: <baseline>..<head> (whole branch: <reason>)
# <reviewed> is the head implement's saved whole-branch review read: line 3 of
# the newest analysis/<YYYY-MM-DD>-implement-review.md, `range: <baseline>..
# <reviewed> (whole branch)` (commands/implement.md). <head> is HEAD of the
# issue's tree (active_tree_resolve: worktree_path, else source_dir) and
# <baseline> its baseline_sha. Any defect of that review answers the whole
# branch, never less review; the reasons, checked in this order:
#   no implement review                                no file by the canonical name
#   implement review was inline                        line 1 is `context: inline`
#   implement review rejected by dispatch-lint         --class review --kind full exits 1
#   implement review has no range line                 line 3 is not the range form
#   implement review does not start at baseline_sha    its left side is another commit
#   reviewed head is not an ancestor of HEAD           a reset or rebase dropped it
# A head is 40 or 64 hex digits (ROUND_HEAD_RE's alternation).
#
# Exits: 0; 1 cannot tell (`review-wave.sh: cannot tell: <detail>`: no
# baseline_sha, no HEAD, a git or lint failure that is not an answer) or could
# not run (`review-wave: COULD NOT RUN — <reason>`: no issue directory or
# checklist); 2 refused (`review-wave.sh: refused (<id>): <rule>`, nothing
# written); 9, 10 and 11 from the trust and quarantine guards. Usage is checked
# before the guards, and the guards run before any read of the issue directory.
# Writes nothing.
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
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"

# The rule printed with each refusal id.
declare -A RW_RULE=(
  [usage]='review-wave.sh <project> <Issue-N> range'
  [bad-issue]='<Issue-N> is a full issue id: letters, digits, _ and -, and not a bare number'
  [project]='<project> is not a configured project'
)

# A head as git names one, sha1 or sha256.
RW_H='[0-9a-f]{40}|[0-9a-f]{64}'

_refuse() {
  printf 'review-wave.sh: refused (%s): %s\n' "$1" "${RW_RULE[$1]}" >&2
  exit 2
}
_cannot() {
  printf 'review-wave.sh: cannot tell: %s\n' "$1" >&2
  exit 1
}
_could_not_run() {
  printf 'review-wave: COULD NOT RUN — %s\n' "$1" >&2
  exit 1
}

# ---- usage: nothing is read here ----------------------------------------------

(( $# == 3 )) || _refuse usage
PROJECT="$1" ISSUE="$2" VERB="$3"
for _a in "$@"; do [[ "$_a" != -* ]] || _refuse usage; done
[[ -n "$PROJECT" && -n "$ISSUE" ]] || _refuse usage
case "$VERB" in range) ;; *) _refuse usage ;; esac
if ! [[ "$ISSUE" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$ ]] || [[ "$ISSUE" =~ ^[0-9]+$ ]]; then
  _refuse bad-issue
fi
config_is_project "$PROJECT" || _refuse project

# ---- the guards, then the first read of the issue directory --------------------

trust_entry_check "review-wave" "$PROJECT"
quarantine_guard "review-wave" "$PROJECT" "$ISSUE"

issue_dir="$(issue_dir_for "$PROJECT" "$ISSUE" 2>/dev/null)" \
  || _could_not_run "the devdoc of $PROJECT cannot be resolved"
ck="$issue_dir/checklist.md"
[[ -d "$issue_dir" && -f "$ck" ]] || _could_not_run "$ISSUE has no issue directory with a checklist"

active_tree_resolve "$PROJECT" "$ISSUE"
TREE="$ACTIVE_TREE_DIR"
_git() { "${DEVAGENT_GIT:-git}" -C "$TREE" "$@"; }

# ---- range ---------------------------------------------------------------------

head="$(_git rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null)" \
  || _cannot "the tree $TREE has no HEAD commit"
base_ref="$(state_ctx_get "$PROJECT" baseline_sha "$ISSUE" 2>/dev/null || true)"
case "$base_ref" in null|'""') base_ref="" ;; esac
[[ -n "$base_ref" ]] || _cannot "$ISSUE has no baseline_sha in state"
base="$(_git rev-parse --verify -q "$base_ref^{commit}" 2>/dev/null)" \
  || _cannot "baseline_sha $base_ref names no commit in $TREE"

_whole() {
  printf 'range: %s..%s (whole branch: %s)\n' "$base" "$head" "$1"
  exit 0
}

# The newest canonical name: names sort by date, so the last one wins.
f=""
for c in "$issue_dir/analysis/"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-implement-review.md; do
  [[ -f "$c" && "${c##*/}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-implement-review\.md$ ]] && f="$c"
done
[[ -n "$f" ]] || _whole 'no implement review'

line1="" line3=""
{ IFS= read -r line1 || true; IFS= read -r _ || true; IFS= read -r line3 || true; } < "$f"
line1="${line1%$'\r'}" line3="${line3%$'\r'}"
[[ "$line1" != 'context: inline' ]] || _whole 'implement review was inline'

rc=0
"$PLUGIN_ROOT/scripts/dispatch-lint.sh" "$f" subagent --class review --kind full > /dev/null 2>&1 || rc=$?
case "$rc" in
  0) ;;
  1) _whole 'implement review rejected by dispatch-lint' ;;
  *) _cannot "dispatch-lint.sh $f subagent --class review --kind full exited $rc" ;;
esac

LC_ALL=C
[[ "$line3" =~ ^range:\ ($RW_H)\.\.($RW_H)\ \(whole\ branch\)$ ]] || _whole 'implement review has no range line'
left="${BASH_REMATCH[1]}" reviewed="${BASH_REMATCH[2]}"
[[ "$left" == "$base" ]] || _whole 'implement review does not start at baseline_sha'

rc=0
err="$(_git merge-base --is-ancestor "$reviewed" HEAD 2>&1)" || rc=$?
case "$rc" in
  0) printf 'range: %s..%s (since implement review)\n' "$reviewed" "$head" ;;
  1) _whole 'reviewed head is not an ancestor of HEAD' ;;
  *)
    # A head the object store never held is no ancestor; any other git exit cannot tell.
    if ! _git cat-file -e "$reviewed^{commit}" 2>/dev/null; then
      _whole 'reviewed head is not an ancestor of HEAD'
    fi
    _cannot "git merge-base --is-ancestor $reviewed HEAD in $TREE exited $rc: ${err:-no message}" ;;
esac
