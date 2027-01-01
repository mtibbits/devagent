#!/usr/bin/env bash
# scripts/devdoc-commit.sh (#1414): /devagent:devdoc-commit's script. It reads the options
# and the config, runs devdoc-commit-target.sh (#1388) on this machine and prints a report
# (scripts/lib/devdoc_report.py). It adds no rule about an item, never pushes and contacts
# no other machine.
#
#   usage: devdoc-commit.sh [--here] [--quiet <minutes>] [--time-limit <seconds>]
#            [--unattended | --list | --item <machine>:<item>... | --hold <machine>:<item>...]
#
# --slash, which the usage leaves out, marks the command page's first call. With no other
# choice it means --list with the operator present and --unattended in a session marked as
# unattended, so that this script decides which, and not the model.
#
# A scheduler runs it with `--here --unattended`: --here keeps it to this machine when a
# later version can contact others (#1413).
#
# Exit status: 0 done, 3 incomplete, 1 failed. The last line of stdout says the same.
# Bad options, another machine's name and bad config values are refused before the target
# starts. The target refuses a missing config, and a --hold name that matches no changed
# item, before its first commit. So a refused run has committed nothing.
set -uo pipefail
exec </dev/null                 # no question is asked, and stdin may be closed
unset CDPATH                    # with it, cd prints the folder it went to
trap 'exit 1' PIPE              # a reader that went away: status 1, not death by signal

readonly QUIET_MINUTES=90 LIMIT_SECONDS=300

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
for lib in paths io config hosts; do
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/$lib.sh" || exit 1
done
REPORT="$PLUGIN_ROOT/scripts/lib/devdoc_report.py"

usage() {
  cat <<EOF
usage: devdoc-commit.sh [--here] [--quiet <minutes>] [--time-limit <seconds>]
                        [--unattended | --list | --item <machine>:<item>... | --hold <machine>:<item>...]
  --here                    this machine only (the same as leaving it out)
  --quiet <minutes>         an item is quiet when nothing in it changed for this long
                            (default: [defaults] devdoc_quiet_minutes, else $QUIET_MINUTES)
  --time-limit <seconds>    start no further item after this long (default: $LIMIT_SECONDS)
  --unattended              ask nothing: commit the quiet items and report the rest
  --list                    list every item and commit nothing
  --item <machine>:<item>   commit this item, quiet or not, and no other
  --hold <machine>:<item>   do not commit this item
With none of the last four, every quiet item is committed.
EOF
}

# _refuse <text>: the report of a run that never started, and exit 1.
_refuse() {
  local rc=0
  printf '%s' "$1" | python3 -I "$REPORT" refused 2>/dev/null || rc=$?
  (( rc == 4 )) || printf 'devdoc-commit\n  failed: %s\n' "${1//[[:cntrl:]]/?}" 2>/dev/null
  exit 1
}

# _number <word>: in the C locale, since elsewhere [0-9] takes digits bash cannot count with.
_number() { local LC_ALL=C; [[ "$1" =~ ^[1-9][0-9]*$ ]]; }

# --- the options ------------------------------------------------------------
quiet="" limit="$LIMIT_SECONDS" slash=0 choice="" names=()
while (( $# )); do
  case "$1" in
    --quiet|--time-limit|--item|--hold) [[ -n "${2:-}" ]] || _refuse "$1 needs a value" ;;
  esac
  case "$1" in
    --unattended|--list|--item|--hold)
      [[ -z "$choice" || "$choice" == "$1" ]] || _refuse "$choice and $1 exclude each other"
      choice="$1" ;;
  esac
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --here|--unattended|--list) ;;
    --slash) slash=1 ;;
    --quiet) quiet="$2"; shift ;;
    --time-limit) limit="$2"; shift ;;
    --item|--hold) names+=("$2"); shift ;;
    *) _refuse "unexpected argument '$1' (see --help)" ;;
  esac
  shift
done
if devagent_unattended; then
  [[ "$choice" != --item ]] \
    || _refuse "--item needs an operator; this session is marked unattended (DEVAGENT_UNATTENDED)"
elif (( slash )) && [[ -z "$choice" ]]; then
  choice=--list
fi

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

targs=()
for name in ${names[@]+"${names[@]}"}; do       # the first ":" ends the machine: an item may hold one
  [[ "$name" == ?*:?* ]] || _refuse "'$name' is not <machine>:<item>"
  [[ "${name%%:*}" == "$machine" ]] \
    || _refuse "'$name' is not this machine ($machine); this command commits on this machine only"
  targs+=("$choice" "${name#*:}")
done

# --- the two numbers --------------------------------------------------------
if [[ -n "$quiet" ]]; then
  _number "$quiet" || _refuse "the quiet time must be a whole number of minutes from 1 up (got '$quiet')"
elif [[ -f "$cfg" ]]; then      # with no config file the target says so and ends the run
  key=defaults.devdoc_quiet_minutes rc=0
  config_prime_list_keys "$cfg" "$key" defaults   # one python3 start for both questions
  config_list_keys "$cfg" "$key" >/dev/null 2>&1 || rc=$?
  if (( rc == 1 )); then        # absent, and no other status says so
    quiet=$QUIET_MINUTES rc=0
    config_list_keys "$cfg" defaults >/dev/null 2>&1 || rc=$?
    (( rc < 2 )) || _refuse "[defaults] in config.toml is not a table"
  else
    quiet="$(config_get "$key" 2>/dev/null)" || quiet="no number"
  fi
  _number "$quiet" \
    || _refuse "[defaults] devdoc_quiet_minutes must be a whole number of minutes from 1 up (got '$quiet')"
fi
_number "$limit" || _refuse "the time limit must be a whole number of seconds from 1 up (got '$limit')"

# --- the run ----------------------------------------------------------------
mode=commit may="; some items may have been committed"
[[ "$choice" != --list ]] || mode=list may=""
# A signal to the whole run ends the target. The report then still gets its last line, so
# this shell must outlive it. A signal to this shell alone does not stop the run.
# Not set earlier: until here a Ctrl-C just ends the run.
trap : INT TERM HUP
bash "$PLUGIN_ROOT/scripts/devdoc-commit-target.sh" v1 "$mode" "${quiet:-$QUIET_MINUTES}" "$limit" \
    ${targs[@]+"${targs[@]}"} \
  | python3 -I "$REPORT" records "$mode" "$machine"
rc="${PIPESTATUS[1]}"
case "$rc" in
  0|3) exit "$rc" ;;
  4) exit 1 ;;          # failed, and the report says so
esac
printf '  failed: the report could not be finished (exit %s)%s\n' "$rc" "$may" 2>/dev/null
exit 1
