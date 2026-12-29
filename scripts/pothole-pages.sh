#!/usr/bin/env bash
# pothole-pages.sh — #1358: cut the resolved pothole register into pages that the
# devagent:pothole-matcher agent reads whole, and check the matcher's result line,
# so that a caller gets the full text of the matching entries and nothing else.
#
# Usage:
#   pothole-pages.sh write <project> <Issue-N> --for improve|draft [--dir <dir>]
#                    [--register <file>] [--issue <file>] [--plan <file>]
#   pothole-pages.sh check <run> '<result line>'
#
# write makes a run directory, <dir>/<run> (default <devagent home>/state/pothole-pages),
# with issue.md, plan.md (improve only; without its Potholes considered, Scope
# evaluation and Improvements sections) and page-01.md, page-02.md, … Each page has at most 28,000 characters, its
# entries carry ids, and its last line is `PAGE <i>/<K> <code>`. stdout:
#     run=<run>
#     pages=<K> entries=<N> register=<12 hex>
#     prompt=<the matcher's prompt, one line>
# --register, --issue and --plan replace the files the project and issue resolve to.
# It first removes its own runs older than 24 hours.
#
# check takes the matcher's result line,
#     matched <M> <id> … pages <K> <code> …
# and proves from the codes that every page was returned. An id with the place of one
# entry and the hash of another on the same page returns both. stdout:
#     matched=<M> of <N>
#     read=<path>        one per match-NN.md, the full text of the matching entries
#     line=<the register line for the plan or report>
# It then deletes the run's other files, so a run is checked once.
#
# Exits: 0; 1 the register, issue or plan cannot be read, a file cannot be written,
# a line is too long for a page, or the run is unknown; 2 usage; 3 the reply is
# refused, with one `pothole-pages: refused (<id>): <detail>` line per fault on
# stderr. Nothing goes to stdout on a non-zero exit.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/template_resolve.sh
. "${SCRIPT_DIR}/lib/template_resolve.sh"   # sources paths, io and config

umask 077

_usage() {
  [ "$#" -eq 0 ] || printf 'pothole-pages: %s\n' "$1" >&2
  cat >&2 <<'U'
usage: pothole-pages.sh write <project> <Issue-N> --for improve|draft [--dir <dir>] [--register <file>] [--issue <file>] [--plan <file>]
       pothole-pages.sh check <run> '<result line>'
U
  exit 2
}

# _native <path>: the spelling the host's own programs open.
_native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m -- "$1"; else printf '%s\n' "$1"; fi
}

_py() { python3 -X utf8 "$(_native "$SCRIPT_DIR/lib/pothole_pages.py")" "$@"; }

_write() {
  [ "$#" -ge 2 ] || _usage
  local project="$1" issue="$2"
  local -A opt=()
  shift 2
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --for | --dir | --register | --issue | --plan) ;;
      *) _usage "unknown argument '$1'" ;;
    esac
    [ "$#" -ge 2 ] && [ -n "$2" ] || _usage "$1 needs a value"
    [ -z "${opt[$1]:-}" ] || _usage "$1 is given twice"
    opt[$1]="$2"
    shift 2
  done
  local step="${opt[--for]:-}" dir="${opt[--dir]:-}" register="${opt[--register]:-}"
  local issue_md="${opt[--issue]:-}" plan="${opt[--plan]:-}"
  if ! [[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$ ]] || [[ "$issue" =~ ^[0-9]+$ ]]; then
    _usage "'$issue' is not a full issue id"
  fi
  case "$step" in
    improve) ;;
    draft) [ -z "$plan" ] || _usage "--plan does not go with --for draft" ;;
    *) _usage "--for takes improve or draft" ;;
  esac
  config_is_project "$project" || die "unknown project '$project'"

  local issue_dir
  issue_dir="$(issue_dir_for "$project" "$issue")"
  [ -n "$issue_md" ] || issue_md="$issue_dir/issue.md"
  [ "$step" = draft ] || [ -n "$plan" ] || plan="$issue_dir/imPlan.md"
  if [ -z "$register" ]; then
    # Global: the trap runs after this function has returned.
    REGISTER_TMP="$(mktemp "${TMPDIR:-/tmp}/pothole-register.XXXXXX")"
    trap 'rm -f "$REGISTER_TMP"' EXIT
    register="$REGISTER_TMP"
    template_show "$project" potholes > "$register" \
      || die "the pothole register of '$project' cannot be resolved"
  fi
  local f
  for f in "$register" "$issue_md" ${plan:+"$plan"}; do
    [ -f "$f" ] && [ -r "$f" ] || die "cannot read $f"
  done

  local state
  state="$(devagent_home)/state"
  [ -n "$dir" ] || dir="$state/pothole-pages"
  mkdir -p "$dir" "$state/pothole-runs"
  dir="$(cd "$dir" && pwd)"
  _py write "$issue" "$(_native "$state/pothole-runs")" "$(_native "$dir")" \
    "$(_native "$register")" "$(_native "$issue_md")" ${plan:+"$(_native "$plan")"}
}

_check() {
  # No second argument is an empty reply, not a usage error: the caller passes
  # nothing when the matcher gave no result line.
  [ "$#" -ge 1 ] && [ "$#" -le 2 ] || _usage
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,63}$ ]] || _usage "'$1' is not a run"
  # On stdin, so that Git Bash rewrites nothing in it.
  printf '%s' "${2:-}" | _py check "$1" "$(_native "$(devagent_home)/state/pothole-runs")"
}

[ "$#" -ge 1 ] || _usage
verb="$1"; shift
case "$verb" in
  write) _write "$@" ;;
  check) _check "$@" ;;
  *) _usage "unknown command '$verb'" ;;
esac
