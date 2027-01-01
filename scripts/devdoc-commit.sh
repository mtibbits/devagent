#!/usr/bin/env bash
# scripts/devdoc-commit.sh (#1414): /devagent:devdoc-commit's script. It reads the options
# and the config, runs devdoc-commit-target.sh (#1388) on this machine and prints a report
# (scripts/lib/devdoc_report.py). It adds no rule about an item, never pushes and contacts
# no other machine.
#
#   usage: devdoc-commit.sh [--here]      (-h | --help prints the usage)
#
# A scheduler runs it with `--here --unattended`: --here keeps it to this machine when a
# later version can contact others (#1413).
#
# Exit status: 0 done, 3 incomplete, 1 failed. The last line of stdout says the same.
# Everything that can be refused is refused before the target starts, so a refused run has
# committed nothing.
set -uo pipefail
exec </dev/null                 # no question is asked, and stdin may be closed
trap 'exit 1' PIPE              # a reader that went away: status 1, not death by signal

readonly QUIET_MINUTES=90 LIMIT_SECONDS=300

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
for lib in paths io config hosts; do
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/$lib.sh" || exit 1
done
REPORT="$PLUGIN_ROOT/scripts/lib/devdoc_report.py"

usage() {
  cat <<'EOF'
usage: devdoc-commit.sh [--here] [--list]
  --here     this machine only (the same as leaving it out)
  --list     list every item and commit nothing
EOF
}

# _refuse <text>: the report of a run that never started, and exit 1.
_refuse() {
  local rc=0
  printf '%s' "$1" | python3 -I "$REPORT" refused 2>/dev/null || rc=$?
  (( rc == 4 )) || printf 'devdoc-commit\n  failed: %s\n' "${1//[[:cntrl:]]/?}" 2>/dev/null
  exit 1
}

# --- the options ------------------------------------------------------------
list=0
while (( $# )); do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --here) ;;
    --list) list=1 ;;
    *) exit 1 ;;
  esac
  shift
done

# --- this machine and the config --------------------------------------------
command -v python3 >/dev/null || _refuse "python3 was not found"
cfg="$(config_path)"
this="$(hostname 2>/dev/null)" || this="$(uname -n 2>/dev/null)" || this=""
rc=0
hosts_resolve "$cfg" "$this" 2>/dev/null || rc=$?
if (( rc )); then       # a setter, so called bare; its text is read in a second call
  why=""
  while IFS= read -r line; do
    [[ "$line" == "launch: "* ]] && why+="${why:+; }${line#launch: }"
  done < <(hosts_resolve "$cfg" "$this" 2>&1 >/dev/null)
  _refuse "${why:-python3 could not read the config (exit $rc)}"
fi
machine="${HOSTS_NAMES[0]}"

# --- the run ----------------------------------------------------------------
mode=commit may="; some items may have been committed"
(( ! list )) || mode=list may=""
# A signal to the whole run ends the target. The report then still gets its last line, so
# this shell must outlive it. Not set earlier: until here a Ctrl-C just ends the run.
trap : INT TERM
bash "$PLUGIN_ROOT/scripts/devdoc-commit-target.sh" v1 "$mode" "$QUIET_MINUTES" "$LIMIT_SECONDS" \
  | python3 -I "$REPORT" records "$mode" "$machine"
rc="${PIPESTATUS[1]}"
case "$rc" in
  0|3) exit "$rc" ;;
  4) exit 1 ;;          # failed, and the report says so
esac
printf '  failed: the report could not be finished (exit %s)%s\n' "$rc" "$may" 2>/dev/null
exit 1
