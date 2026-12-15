#!/usr/bin/env bash
# /devagent:efficiency — a per-host review of recently closed issues' per-step figures (#1168).
#
#   efficiency.sh [project] [--last N]
#   efficiency.sh [project] --close <file>
#   efficiency.sh <project> --due <Issue-N>
#
# Write mode: one `cost-report --project <p> --time --json` run, then scripts/lib/efficiency.py
# writes <devdoc>/EfficiencyReviews/<host>/<UTC date>.md with the window's tables and four
# "(answer here)" lines for core-efficiency. Write mode never commits. --close checks the
# answers, marks the review closed and commits it to devDoc under the lock.
# --due is cleanup's mode (#1169): it records the closed issue in this host's [efficiency_closed_here]
# list of the project's state file and prints one "efficiency review due for <q>: ..." line per
# project that is due; it runs no review.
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
       efficiency.sh <project> --due <Issue-N>
EOF
  exit 2
}

project_arg="" last="" last_set=0 close_file="" due_set=0 due_id=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --last)
      [[ $# -ge 2 ]] || usage "--last needs a value"
      last="$2"; last_set=1; shift 2 ;;
    --close)
      [[ $# -ge 2 && -n "$2" ]] || usage "--close needs a file"
      close_file="$2"; shift 2 ;;
    --due)
      [[ $# -ge 2 ]] || usage "--due needs an issue id"
      due_id="$2"; due_set=1; shift 2
      # checked before trust: the id becomes a dotted state-file key
      if ! _state_issue_id_ok "$due_id"; then
        echo "$(basename "$0"): --due needs an issue id of letters, digits, _ and -: '$due_id'" >&2
        exit 2
      fi ;;
    --*) usage "unknown flag '$1'" ;;
    *)
      [[ -z "$project_arg" ]] || usage "unexpected argument '$1'"
      project_arg="$1"; shift ;;
  esac
done
if [[ "$last_set" -eq 1 && -n "$close_file" ]]; then
  usage "--last and --close do not go together"
fi
if [[ "$due_set" -eq 1 && ( "$last_set" -eq 1 || -n "$close_file" ) ]]; then
  usage "--due does not go with --last or --close"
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

if [[ "$due_set" -eq 1 ]]; then
  # #1169: under a trust policy on this host (trust's own locator result), count this project only.
  scope=all
  [[ "${TRUST_HOST:-0}" != 1 ]] || scope=own
  exec python3 "$LIB" due --config "$(config_path)" --state-dir "$(devagent_home)/state" \
    --project "$project" --issue "$due_id" --scope "$scope"
fi

if [[ -n "$close_file" ]]; then
  commit_devdoc="$(permission_value "$project" commit_devdoc)"
  : "${DEVAGENT_GIT:=git}"
  # shellcheck source=lib/devdoc-repo.sh
  source "$SCRIPT_DIR/lib/devdoc-repo.sh"
  # One EXIT handler: release the lock, and while armed (from setting the status until the commit
  # completes) restore the path's index entry, put the header back to open and exit non-zero.
  # A forced kill skips it; commands/efficiency.md gives the hand commit.
  _eff_armed=0 _eff_added=0 rel=""
  # shellcheck disable=SC2317,SC2329  # invoked by the EXIT trap
  _eff_exit() {
    local rc=$?
    trap - EXIT
    # bash acts on INT or TERM only after the foreground git returns: if the commit landed, HEAD
    # already holds the closed review, and reopening it would undo a recorded close.
    if [[ "$_eff_armed" -eq 1 && "$_eff_added" -eq 1 ]] \
      && "$DEVAGENT_GIT" -C "$devdoc_dir" cat-file -e "HEAD:./$rel" 2>/dev/null \
      && "$DEVAGENT_GIT" -C "$devdoc_dir" diff --quiet HEAD -- "$rel" 2>/dev/null; then
      _eff_armed=0
    fi
    if [[ "$_eff_armed" -eq 1 ]]; then
      if [[ "$_eff_added" -eq 1 ]]; then
        # HEAD:./ resolves from devdoc_dir; a bare HEAD:<rel> reads from the repository root,
        # which differs when devdoc_dir is a subfolder (and would unstage a tracked review as a deletion).
        if "$DEVAGENT_GIT" -C "$devdoc_dir" cat-file -e "HEAD:./$rel" 2>/dev/null; then
          "$DEVAGENT_GIT" -C "$devdoc_dir" reset -q -- "$rel" || true
        else
          "$DEVAGENT_GIT" -C "$devdoc_dir" rm -q --cached --ignore-unmatch -- "$rel" || true
        fi
      fi
      python3 "$LIB" reopen --devdoc "$devdoc_dir" --file "$close_file" || true
      [[ "$rc" -ge 1 ]] || rc=1
    fi
    devdoc_lock_release
    exit "$rc"
  }
  trap _eff_exit EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  # The checks run first and change nothing; the status is set only once the lock is held and
  # the repository can take the commit, so no other session sees a closed, uncommitted review.
  rel="$(python3 "$LIB" close --check --devdoc "$devdoc_dir" --file "$close_file")"
  abs="$devdoc_dir/$rel"
  if [[ "$commit_devdoc" != "true" ]]; then
    python3 "$LIB" close --devdoc "$devdoc_dir" --file "$close_file" >/dev/null
    echo "closed: $abs"
    echo "not committed: commit_devdoc is false"
    exit 0
  fi
  in_git=0
  devdoc_in_git "$devdoc_dir" >/dev/null || in_git=$?
  case "$in_git" in
    0) ;;
    1)
      python3 "$LIB" close --devdoc "$devdoc_dir" --file "$close_file" >/dev/null
      warn "commit_devdoc is true but devdoc is not a git repository; the review is closed and not committed"
      echo "closed: $abs"
      exit 0 ;;
    *) die "devdoc has a .git entry but git cannot read it; nothing committed, review left open" ;;
  esac
  # #1056's shared devDoc-commit helper replaces the lines from here to the commit, once it lands.
  lk=0
  devdoc_lock_acquire "$devdoc_dir" - "/devagent:efficiency $project --close $close_file" || lk=$?
  case "$lk" in
    0) ;;
    1) die "devDoc lock timed out; nothing committed, review left open" ;;
    *) die "no devDoc lock location; nothing committed, review left open" ;;
  esac
  # A merge, rebase, cherry-pick or revert in progress, or a detached HEAD, would take the
  # commit onto a HEAD the operator may abandon (the guards devdoc_commit_dir runs).
  if devdoc_mid_operation "$devdoc_dir"; then
    die "devDoc is mid-$DEVDOC_MID_OP; nothing committed, review left open"
  fi
  devdoc_git_ro -C "$devdoc_dir" symbolic-ref -q HEAD >/dev/null 2>&1 \
    || die "devDoc HEAD is detached; nothing committed, review left open"
  # A gitignored path never shows in status and would never reach other hosts: refuse it.
  if devdoc_git_ro -C "$devdoc_dir" check-ignore -q -- "$rel" 2>/dev/null; then
    die "$rel is ignored by git in devDoc; nothing committed, review left open"
  fi
  _eff_armed=1
  python3 "$LIB" close --devdoc "$devdoc_dir" --file "$close_file" >/dev/null
  # add AND commit name the review only: a pathspec-less commit would also take whatever
  # another session staged in the shared devDoc repository. A failed status is a failure,
  # not "nothing to commit".
  st="$(devdoc_git_ro -C "$devdoc_dir" status --porcelain -- "$rel")" \
    || die "git status failed; nothing committed, review reopened"
  if [[ -n "$st" ]]; then
    _eff_added=1
    "$DEVAGENT_GIT" -C "$devdoc_dir" add -- "$rel" \
      || die "git add failed; nothing committed, review reopened"
    name="${rel#EfficiencyReviews/}"
    "$DEVAGENT_GIT" -C "$devdoc_dir" commit -q -s -m "efficiency($project): ${name%.md}" -- "$rel" \
      || die "git commit failed; nothing committed, review reopened"
    _eff_armed=0
    echo "closed: $abs"
    echo "committed: $rel"
    exit 0
  fi
  # Nothing to stage: HEAD already holds this closed review (status set, ignore refused above).
  _eff_armed=0
  echo "closed: $abs"
  echo "already committed: $rel"
  exit 0
fi

# ---- write mode ------------------------------------------------------------------

check_out="$(python3 "$LIB" check --devdoc "$devdoc_dir" --project "$project")"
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
  # A test seam, honoured anywhere (like DEVAGENT_GIT): say so, so a leftover export cannot
  # silently build a real review from stub figures.
  warn "using DEVAGENT_COST_REPORT=$DEVAGENT_COST_REPORT instead of cost-report"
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

python3 "$LIB" write --devdoc "$devdoc_dir" --project "$project" --last "$last" \
  --figures "$tmp/figures.jsonl" ${no_calls[@]+"${no_calls[@]}"}
