#!/usr/bin/env bash
# scripts/post.sh — #927: post a tracker comment after the leak gate.
#
#   post.sh <project> <issue> --kind comment --target <repo>#<n> --file <post> --review <record>
#
# Spec §9.1 ("post.sh"). Refusals are `post.sh: refused (<id>): <rule>` on
# stderr, exit 2, nothing written.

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
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/log.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/transition.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"

POST_USAGE='post.sh <project> <issue> --kind comment --target <repo>#<n> --file <post> --review <record>'

# The rule printed with each refusal id.
declare -A POST_RULE=(
  [usage]="$POST_USAGE"
  [issue]='the issue has no checklist'
  [no-log]='the checklist has no ## Log section'
  [no-step]='the checklist has no open row'
  [file]='--file and --review must name readable regular files'
  [posts-full]='no post number is left (9999 used)'
)

# _refuse <id> [<rule>]: the refusal line, exit 2. A rule given replaces the
# table's.
_refuse() {
  printf 'post.sh: refused (%s): %s\n' "$1" "${2:-${POST_RULE[$1]}}" >&2
  exit 2
}

# _target_ok <target>: 0 iff <target> is <repo>#<n> (bytes, under LC_ALL=C).
_target_ok() {
  local LC_ALL=C
  [[ "$1" =~ ^[^[:space:]#]+#[1-9][0-9]{0,9}$ ]]
}

# _gh_repo_ok <repo>: 0 iff the GitHub verb would take <repo>: its own shape
# check (_gh_repo_syntax), sourced in a subshell so none of its names leak.
_gh_repo_ok() {
  ( local LC_ALL=C
    # shellcheck source=/dev/null
    source "$PLUGIN_ROOT/scripts/issue/github.sh"
    _gh_repo_syntax "$1" )
}

# ---- argv ------------------------------------------------------------------
project="" issue="" kind="" target="" file="" review=""
_pos=()
# A value flag's value is never empty, so a set variable is a repeated flag.
while (( $# )); do
  case "$1" in
    --kind|--target|--file|--review)
      if (( $# < 2 )) || [[ -z "$2" ]]; then _refuse usage; fi
      case "$1" in
        --kind) [[ -z "$kind" ]] || _refuse usage; kind="$2" ;;
        --target) [[ -z "$target" ]] || _refuse usage; target="$2" ;;
        --file) [[ -z "$file" ]] || _refuse usage; file="$2" ;;
        --review) [[ -z "$review" ]] || _refuse usage; review="$2" ;;
      esac
      shift 2 ;;
    -*) _refuse usage ;;   # --resume included, until #1331
    *) _pos+=("$1"); shift ;;
  esac
done
(( ${#_pos[@]} == 2 )) || _refuse usage
project="${_pos[0]}" issue="${_pos[1]}"
[[ -n "$project" && -n "$issue" && -n "$target" && -n "$file" && -n "$review" ]] || _refuse usage
[[ "$kind" == comment ]] || _refuse usage
_target_ok "$target" || _refuse usage
repo="${target%#*}"
# hold.sh's id shape (the notifications file's issue rule).
if ! [[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || ! _state_issue_id_ok "$issue"; then _refuse usage; fi
config_is_project "$project" || _refuse usage
# The backend, read once (C4). A GitHub target must also pass the verb's own
# repo shape, so a malformed one is refused here and never becomes a hold.
backend="$(config_get_project_field "$project" issue_source.backend 2>/dev/null)" || backend=""
if [[ "$backend" == github ]]; then _gh_repo_ok "$repo" || _refuse usage; fi

trust_entry_check "post" "$project"
quarantine_guard "post" "$project" "$issue"

issue_dir="$(issue_dir_for "$project" "$issue" 2>/dev/null)" || _refuse issue
checklist="$issue_dir/checklist.md"
[[ -f "$checklist" ]] || _refuse issue
grep -q '^## Log' "$checklist" || _refuse no-log
# The step is the first open row (checklist_current_step dies: tested here).
step_num="$(checklist_current_step "$checklist" 2>/dev/null)" || _refuse no-step
[[ "$step_num" != "done" ]] || _refuse no-step
step="$(checklist_step_name "$checklist" "$step_num" 2>/dev/null)" || _refuse no-step
[[ -n "$step" ]] || _refuse no-step
[[ -f "$file" && -r "$file" && -f "$review" && -r "$review" ]] || _refuse file

echo "post.sh: not implemented" >&2
exit 1
