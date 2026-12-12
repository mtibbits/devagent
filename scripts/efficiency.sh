#!/usr/bin/env bash
# /devagent:efficiency — a per-host review of recently closed issues' per-step figures (#1168).
#
#   efficiency.sh [project] [--last N]
#   efficiency.sh [project] --close <file>
#
# Write mode: one `cost-report --project <p> --time --json` run, then scripts/lib/efficiency.py
# writes <devdoc>/EfficiencyReviews/<host>/<UTC date>.md with the window's tables and four
# "(answer here)" lines for core-efficiency. Write mode never commits. --close checks the
# answers, marks the review closed and commits it to devDoc under the lock.
#
# DEVAGENT_COST_REPORT, when set and non-empty, replaces the whole cost-report command (a test
# seam); DEVAGENT_HOST_ID overrides [archive].host_id.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/paths.sh
source "$SCRIPT_DIR/lib/paths.sh"
# shellcheck source=lib/io.sh
source "$SCRIPT_DIR/lib/io.sh"
# shellcheck source=lib/config.sh
source "$SCRIPT_DIR/lib/config.sh"
# shellcheck source=lib/state.sh
source "$SCRIPT_DIR/lib/state.sh"
# shellcheck source=lib/active.sh
source "$SCRIPT_DIR/lib/active.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/trust.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/lib/permission.sh"

LIB="$SCRIPT_DIR/lib/efficiency.py"

usage() {
  [[ $# -gt 0 ]] && echo "$(basename "$0"): $*" >&2
  cat >&2 <<'EOF'
usage: efficiency.sh [project] [--last N]
       efficiency.sh [project] --close <file>
EOF
  exit 2
}

project_arg="" last="" last_set=0 close_file="" close_set=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --last)
      [[ $# -ge 2 ]] || usage "--last needs a value"
      last="$2"; last_set=1; shift 2 ;;
    --close)
      [[ $# -ge 2 && -n "$2" ]] || usage "--close needs a file"
      close_file="$2"; close_set=1; shift 2 ;;
    --*) usage "unknown flag '$1'" ;;
    *)
      [[ -z "$project_arg" ]] || usage "unexpected argument '$1'"
      project_arg="$1"; shift ;;
  esac
done
if [[ "$last_set" -eq 1 && "$close_set" -eq 1 ]]; then
  usage "--last and --close do not go together"
fi
if [[ "$last_set" -eq 1 ]]; then
  if ! [[ "$last" =~ ^[1-9][0-9]{0,8}$ ]]; then
    echo "$(basename "$0"): --last needs a whole number of 1 or more: '$last'" >&2
    exit 2
  fi
else
  last=10
fi

active_resolve_project_try "$project_arg"
project="$ACTIVE_RESOLVED_PROJECT"
config_is_project "$project" || die "unknown project '$project'"
active_guard_scope efficiency
devdoc_dir="$(expand_tilde "$(config_get_project_field "$project" devdoc_dir)")"
[[ -n "$devdoc_dir" ]] || die "devdoc_dir not configured for $project"
trust_entry_check "efficiency" "$project"
commit_devdoc="$(permission_value "$project" commit_devdoc)"

if [[ "$close_set" -eq 1 ]]; then
  die "--close is not implemented yet"
fi

# ---- write mode ------------------------------------------------------------------

rc=0
check_out="$(python3 "$LIB" check --devdoc "$devdoc_dir" --project "$project")" || rc=$?
[[ "$rc" -eq 0 ]] || exit "$rc"
scan="" archive="" reason=""
while IFS= read -r line; do
  case "$line" in
    scan=*)    scan="${line#scan=}" ;;
    archive=*) archive="${line#archive=}" ;;
    reason=*)  reason="${line#reason=}" ;;
  esac
done <<< "$check_out"
case "$scan" in
  no)  echo "efficiency: $project: no review written - $reason"; exit 0 ;;
  yes) : ;;
  *)   die "efficiency.py check gave no scan= line" ;;
esac

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if [[ -n "${DEVAGENT_COST_REPORT:-}" ]]; then
  cr=("$DEVAGENT_COST_REPORT")
else
  cr=(bash "$SCRIPT_DIR/cost-report.sh")
fi
cr+=(--project "$project" --time --json)
[[ -z "$archive" ]] || cr+=(--archive "$archive")

no_calls=()
rc=0
"${cr[@]}" > "$tmp/figures.jsonl" 2> "$tmp/cost-report.err" || rc=$?
cat "$tmp/cost-report.err" >&2
if [[ "$rc" -ne 0 ]]; then
  if [[ "$rc" -eq 1 ]] && grep -qxF "cost-report: no calls attributed to project $project" "$tmp/cost-report.err"; then
    no_calls=(--no-calls)
  else
    die "cost-report exited $rc; no review written"
  fi
fi

rc=0
python3 "$LIB" write --devdoc "$devdoc_dir" --project "$project" --last "$last" \
  --figures "$tmp/figures.jsonl" "${no_calls[@]}" || rc=$?
: "$commit_devdoc"   # read here for the --close commit (Task 5)
exit "$rc"
