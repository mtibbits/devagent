#!/usr/bin/env bash
set -euo pipefail
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
source "$PLUGIN_ROOT/scripts/lib/io.sh"
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
source "$PLUGIN_ROOT/scripts/lib/log.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"   # question_lock (#963)

# --step <N> <name> (#782): mark row N instead of the current step. Kept for operators;
# scripts use --name (#885). <name> is checklist_mark's #558 row guard: a row N that is
# not <name> dies unmarked.
# --name <step-name> (#885): mark the row NAMED <step-name> instead of the current step,
# wherever the template numbers it — mergetoall's CI gate and mergemr's stops mark their
# own row while an earlier row may still be the first unchecked one. An absent name dies,
# checklist untouched.
# --kind <kind> (#972): a `Kind:        <kind>` line leads the STUCK header. <kind> is
# [a-z][a-z0-9-]{0,31} and never `question` (hold.sh owns that renderer) or `none`
# (stuck_kind's word for no STUCK at all).
# --body-file <path> (#972): after the header, one empty line and the file's bytes.
# --unattended-only (#1339): act only in an unattended session (devagent_unattended).
# Without the marker it writes nothing, prints nothing and exits 0, before the checklist
# or any guard is read; argument errors still exit 2. A step calls it for a Stop, so the
# step never judges who is there. With the marker, a STUCK that is already there stays as
# it is (exit 0), and a reason of several lines (a script's stderr) is written as one.
# Options come before the issue dir, each at most once, and `--` ends them. Every
# argument after the issue dir is the reason, verbatim, so a reason that begins `--`
# is never parsed. A bad option exits 2 before the checklist is read.
_opt_err() { echo "checklist-stuck.sh: $*" >&2; exit 2; }
step="" step_name="" by_name="" kind="" body_file="" unattended_only=0 seen=" "
while [[ $# -gt 0 ]]; do
  case "$1" in
    --) shift; break ;;
    --step|--name|--kind|--body-file|--unattended-only)
      [[ "$seen" != *" $1 "* ]] || _opt_err "$1 given twice"
      seen+="$1 " ;;
    --*) _opt_err "unknown option $1" ;;
    *) break ;;
  esac
  case "$1" in
    --step)
      [[ "${2:-}" =~ ^[0-9]+$ && -n "${3:-}" ]] || _opt_err "--step needs a step number and name"
      step="$2"; step_name="$3"; shift 3 ;;
    --name)
      [[ -n "${2:-}" ]] || _opt_err "--name needs a step name"
      by_name="$2"; shift 2 ;;
    --kind)
      [[ "${2:-}" =~ ^[a-z][a-z0-9-]{0,31}$ && "$2" != question && "$2" != none ]] \
        || _opt_err "--kind needs a kind matching [a-z][a-z0-9-]{0,31}, never question or none"
      kind="$2"; shift 2 ;;
    --body-file)
      [[ -n "${2:-}" && -f "$2" && -r "$2" && -s "$2" ]] \
        || _opt_err "--body-file needs a readable, non-empty regular file"
      body_file="$2"; shift 2 ;;
    --unattended-only)
      unattended_only=1; shift ;;
  esac
done
[[ -z "$step" || -z "$by_name" ]] || _opt_err "--step and --name exclude each other"
[[ $# -ge 2 ]] || {
  echo "usage: checklist-stuck.sh [--unattended-only] [--kind <kind>] [--body-file <path>] [--step <N> <name> | --name <step-name>] [--] <issue-dir> <reason...>" >&2
  exit 2
}
(( ! unattended_only )) || devagent_unattended || exit 0
issue_dir="$1"; shift
reason="$*"
(( ! unattended_only )) || reason="${reason//$'\n'/ }"
file="$issue_dir/checklist.md"
[[ -f "$file" ]] || die "no checklist at $file"
trust_entry_check_devdoc "checklist-stuck" "$(dirname -- "$issue_dir")"
quarantine_guard_dir "checklist-stuck" "$issue_dir"

# #963: refuse to overwrite an operator question. The check and the STUCK write
# run under the question lock hold.sh takes while it creates STUCK, taken only
# when questions/ exists (an issue that never held gets no directory). A lock
# wait that runs out (its own stderr line is relayed) falls back to an
# unlocked read, so a real stop is never lost. The EXIT trap releases the lock
# and removes questions/ when it is left empty. Unlike hold.sh, which removes
# only a questions/ it created, this also removes an empty one that was there
# before the call.
_stuck_exit() { set +e; question_unlock; rmdir "$issue_dir/questions" 2>/dev/null; return 0; }
if [[ -d "$issue_dir/questions" ]]; then
  trap _stuck_exit EXIT
  question_lock "$issue_dir" || true
fi
hold_guard checklist-stuck "$issue_dir"
if (( unattended_only )) && [[ -e "$issue_dir/STUCK" || -L "$issue_dir/STUCK" ]]; then
  echo "checklist-stuck.sh: a STUCK is already there, left as it is: $issue_dir/STUCK"
  exit 0
fi

if [[ -n "$by_name" ]]; then
  cur="$(checklist_step_num_by_name "$file" "$by_name")" \
    || die "no step named '$by_name' in $file"
elif [[ -n "$step" ]]; then
  cur="$step"
else
  cur="$(checklist_current_step "$file")"
  [[ "$cur" != "done" ]] || die "checklist is already complete; nothing to mark stuck"
fi
if [[ -n "$by_name" ]]; then
  name="$by_name"
else
  name="$(checklist_step_name "$file" "$cur")" || die "no step $cur in $file"
fi

last_good="$(stuck_last_good "$file" "$cur")" \
  || die "could not read the last good step before $cur in $file"

if [[ -n "$by_name" ]]; then
  checklist_mark_by_name "$file" "$by_name" '!'
else
  checklist_mark "$file" "$cur" '!' "$step_name"
fi

stuck_write "$issue_dir" "$cur" "$name" "$reason" "$last_good" "$kind" "$body_file" \
  || die "could not write $issue_dir/STUCK"

log_append "$issue_dir" "$name" "STUCK: $reason"
echo "marked step $cur ($name) [!] and wrote $issue_dir/STUCK"
