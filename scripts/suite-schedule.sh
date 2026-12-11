#!/usr/bin/env bash
# scripts/suite-schedule.sh — print a project's EFFECTIVE suite_schedule for one issue
# (#1265). Every step that reads the opt-in runs this, each time: it is a glob and a
# template lookup, so it is never cached. Read-only: it writes nothing, so checkers
# (plan-improver, redteam-reviewer) may run it.
#
# Usage: suite-schedule.sh <project> <Issue-N>
#
# stdout, only on exit 0: exactly one line, `every-commit` or `final-head`.
#   every-commit  the default: [project.<p>] suite_schedule absent or "every-commit".
#   final-head    the key is "final-head" AND both conditions hold:
#                 - the issue's tree (its recorded worktree_path, else source_dir:
#                   active_tree_resolve) has a bats or pytest suite, by run-suite's own
#                   presence predicate (scripts/lib/suite-presence.sh);
#                 - the project's mr_template (template_resolve) carries a
#                   `## Evidence` block, so preship's evidence check can catch a missed
#                   re-stamp.
# An opt-in whose condition fails is IGNORED: exit 0, `every-commit` on stdout, and one
# stderr line, exactly `suite_schedule: final-head ignored (<reason>)`. Reasons:
#   no bats or pytest suite in <tree>
#   mr_template has no '## Evidence' block: <path>
#   mr_template unreadable: <path>
#   mr_template not found
#   mr_template lookup failed: <resolver message, last line>
#   could not resolve the issue's tree: <resolver message, first line>
#   could not enter the issue's tree <path>
# A template_resolve warning (a dead override) is forwarded on its own stderr line.
# Steps log this script's stderr verbatim whenever it is non-empty, adding no wording.
# Exit 1 is a refusal, with nothing on stdout: usage, an unknown project, an unknown
# value, an unreadable config, or (under final-head only) a bad issue id.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/template_resolve.sh
. "${SCRIPT_DIR}/lib/template_resolve.sh"
# (lib/template_resolve.sh already sources paths/io/config).
# shellcheck source=lib/state.sh
. "${SCRIPT_DIR}/lib/state.sh"
# shellcheck source=lib/active.sh
. "${SCRIPT_DIR}/lib/active.sh"
# shellcheck source=lib/suite-presence.sh
. "${SCRIPT_DIR}/lib/suite-presence.sh"

[ "$#" -eq 2 ] || die "usage: suite-schedule.sh <project> <Issue-N>"
project="$1"; issue_arg="$2"
config_is_project "$project" || die "unknown project '$project'"

_ignored() {
  printf 'suite_schedule: final-head ignored (%s)\n' "$1" >&2
  printf 'every-commit\n'
  exit 0
}

# One config read; rc captured, never muted. rc 1 = absent (config_get_project_field
# has no [defaults] fallback), the cost a project that has not opted in pays.
value=""; rc=0
value="$(config_get_project_field "$project" suite_schedule)" || rc=$?
value="${value%$'\r'}"
case "$rc" in
  0) ;;
  1) printf 'every-commit\n'; exit 0 ;;
  *) die "could not read [project.$project] suite_schedule from $(config_path) (rc $rc)" ;;
esac
case "$value" in
  every-commit) printf 'every-commit\n'; exit 0 ;;
  final-head) ;;
  *) die "suite_schedule must be \"every-commit\" or \"final-head\" (got '$value'); fix [project.$project] suite_schedule" ;;
esac

# final-head only from here. The resolver validates the id and dies on a bad one.
active_resolve_issue_src "$project" "$issue_arg"
issue="$ACTIVE_RESOLVED_ISSUE"
# Non-fatal capture: active_tree_resolve dies on an unusable tree, which here means
# ignored, not refused. Its stderr is the capture; the tree is the last line.
tree_out=""; tree_rc=0
tree_out="$(active_tree_resolve "$project" "$issue" 2>&1 >/dev/null \
              && printf '\n%s\n' "$ACTIVE_TREE_DIR")" || tree_rc=$?
if [ "$tree_rc" -ne 0 ]; then
  why="${tree_out%%$'\n'*}"
  why="${why#"$(_io_progname)": }"
  [ -n "$why" ] || why="active_tree_resolve exited $tree_rc"
  _ignored "could not resolve the issue's tree: $why"
fi
tree="${tree_out##*$'\n'}"
cd "$tree" 2>/dev/null || _ignored "could not enter the issue's tree $tree"
suite_presence_probe
$SUITE_HAS_BATS || $SUITE_HAS_PYTEST || _ignored "no bats or pytest suite in $tree"

# The template lookup. Its stdout (path=/layer=) and stderr (warnings; a die) share
# one capture, told apart by line.
t_out=""; t_rc=0; t_path=""; t_err=""
t_out="$(template_resolve "$project" mr_template 2>&1)" || t_rc=$?
while IFS= read -r line; do
  case "$line" in
    path=*)      t_path="${line#path=}" ;;
    layer=*)     ;;
    *WARNING:*)  printf '%s\n' "$line" >&2 ;;
    '')          ;;
    *)           t_err="$line" ;;
  esac
done <<< "$t_out"
if [ "$t_rc" -ne 0 ] || [ -z "$t_path" ]; then
  if [ -n "$t_err" ]; then _ignored "mr_template lookup failed: ${t_err#"$(_io_progname)": }"; fi
  if [ "$t_rc" -eq 0 ]; then _ignored "mr_template lookup failed: no path= line"; fi
  _ignored "mr_template not found"
fi
# The twin of preship-evidence.sh's `grep -q '^## Evidence' "$mr"` (its mr.md is
# drafted from this template), which this issue keeps unedited.
g_rc=0
grep -q '^## Evidence' "$t_path" 2>/dev/null || g_rc=$?
case "$g_rc" in
  0) printf 'final-head\n' ;;
  1) _ignored "mr_template has no '## Evidence' block: $t_path" ;;
  *) _ignored "mr_template unreadable: $t_path" ;;
esac
