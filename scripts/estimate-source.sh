#!/usr/bin/env bash
# scripts/estimate-source.sh — one issue's `est` or `tok` estimate, from the
# first source that carries it: the plan's estimate line, then the issue's WBS
# leaf, then (est only) the newest on-scale estimates file (#937;
# lib/estimate-source.py; spec §13.7). Read-only: it writes nothing.
#   estimate-source.sh (--project <p> <issue> | --issue-dir <d>) <est|tok>
# --issue-dir takes the issue from the dir's name and the devdoc from its parent.
# A quarantined issue dir (#714) is never read: the answer is unevaluated, class
# quarantined, exit 1.
# stdout: one JSON line (keys schema, key, status, source, path, line, class,
# raw, low, high, mid). Exit: 0 value; 1 unevaluated (never a zero in its place);
# 2 usage (a key other than est or tok, no such issue dir); 3 the devdoc does not
# resolve; 4 internal error.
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
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"

_usage() {
  printf 'estimate-source.sh: usage: estimate-source.sh (--project <p> <issue> | --issue-dir <d>) <est|tok>\n' >&2
  [ -z "${1:-}" ] || printf 'estimate-source.sh: %s\n' "$1" >&2
  exit 2
}

issue_dir=""
case "${1:-}" in
  --project)
    [ "$#" -eq 4 ] || _usage
    project="$2"; issue="$3"; key="$4"
    _state_issue_id_ok "$issue" || _usage "bad issue id '$issue'"
    # Resolved outside a `$( )` death: the failure is this script's exit 3. Not
    # issue_dir_for: under `||` its inner set -e is off and a failed lookup
    # still prints `/<issue>`.
    devdoc="$(project_devdoc_dir "$project")" || exit 3
    issue_dir="${devdoc%/}/$issue"
    ;;
  --issue-dir)
    [ "$#" -eq 3 ] || _usage
    issue_dir="$2"; key="$3"
    ;;
  *) _usage ;;
esac
case "$key" in est|tok) ;; *) _usage "key '$key' is not est or tok" ;; esac
[ -d "$issue_dir" ] || _usage "no such issue dir: $issue_dir"

flags=()
quarantine_marked "$issue_dir" && flags=(--quarantined)
exec python3 "$PLUGIN_ROOT/scripts/lib/estimate-source.py" --issue-dir "$issue_dir" ${flags[@]+"${flags[@]}"} "$key"
