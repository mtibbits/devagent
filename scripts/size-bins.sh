#!/usr/bin/env bash
# scripts/size-bins.sh — the four line bins of a plan's size report (#937;
# lib/size-bins.py; spec §13.7). Classes paths as production, tests, docs or
# other: the project's override <devdoc>/size-bins.toml first (first match
# wins), then the shipped defaults. Read-only: it writes nothing.
#   size-bins.sh classify (--project <p> | --issue-dir <d>) <path>...
#       one line per path: <bin>\t<path>\t<rule> (override:<i>, default:<pattern>
#       or fallback)
#   size-bins.sh total (--project <p> | --issue-dir <d>) <listing>
#       each listing line `<N|N-M> <path>` (blank and `#` lines skipped); prints
#       `prod: <a>, tests: <b>, docs: <c>, other: <d>` (scope's line, verbatim)
#   size-bins.sh check (--project <p> | --issue-dir <d> | --devdoc <dir>)
#       silent when there is no override, else `size-bins.toml ok: <n> entries`,
#       or the malformed line (stdout) with exit 3
# --project resolves the devdoc by project_devdoc_dir; --issue-dir takes the
# issue dir's parent (the <devdoc>/<issue> layout). Exactly one of the two;
# check also takes --devdoc <dir>, which wins over either.
# Exit: 0 ok; 1 the devdoc does not resolve (message on stderr); 2 usage, or a
# bad listing line (its number named); 3 a malformed override (classify and
# total refuse it too, on stderr: never the defaults in its place); 4 internal.
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"

_usage() {
  printf 'size-bins.sh: usage: size-bins.sh %s\n' \
    'classify (--project <p> | --issue-dir <d>) <path>...' \
    'total (--project <p> | --issue-dir <d>) <listing>' \
    'check (--project <p> | --issue-dir <d> | --devdoc <dir>)' >&2
  [ -z "${1:-}" ] || printf 'size-bins.sh: %s\n' "$1" >&2
  exit 2
}

[ "$#" -ge 1 ] || _usage
mode="$1"; shift
case "$mode" in classify|total|check) ;; *) _usage "unknown mode '$mode'" ;; esac

project=""; issue_dir=""; devdoc=""; have_project=0; have_issue_dir=0; have_devdoc=0
rest=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --project)   [ "$#" -ge 2 ] || _usage "--project needs a value"
                 project="$2"; have_project=1; shift 2 ;;
    --issue-dir) [ "$#" -ge 2 ] || _usage "--issue-dir needs a value"
                 issue_dir="$2"; have_issue_dir=1; shift 2 ;;
    --devdoc)    [ "$#" -ge 2 ] || _usage "--devdoc needs a value"
                 devdoc="$2"; have_devdoc=1; shift 2 ;;
    --)          shift; rest+=("$@"); break ;;
    *)           rest+=("$1"); shift ;;
  esac
done

[ "$have_project" -eq 1 ] && [ "$have_issue_dir" -eq 1 ] \
  && _usage "--project and --issue-dir are exclusive"
if [ "$have_devdoc" -eq 1 ]; then
  [ "$mode" = check ] || _usage "--devdoc is for check only"
elif [ "$have_project" -eq 1 ]; then
  # Resolved outside a `$( )` death: the failure is this script's exit 1.
  devdoc="$(project_devdoc_dir "$project")" || exit 1
elif [ "$have_issue_dir" -eq 1 ]; then
  if [ ! -d "$issue_dir" ]; then
    printf 'size-bins.sh: the issue dir %s is not a directory\n' "$issue_dir" >&2
    exit 1
  fi
  devdoc="$(cd "$issue_dir/.." && pwd)"
else
  _usage "one of --project or --issue-dir is required"
fi

rc=0
python3 "$PLUGIN_ROOT/scripts/lib/size-bins.py" "$mode" --devdoc "$devdoc" -- ${rest[@]+"${rest[@]}"} || rc=$?
exit "$rc"
