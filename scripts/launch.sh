#!/usr/bin/env bash
# scripts/launch.sh — #1152: one table of every Claude session (interactive and
# background) on this machine and on each machine in config.toml's [hosts] table.
# #1154: <project> <issue> [<host>] starts a pinned background session for that issue
# on that machine (the start mode, at the end of this file). #1155: with no host,
# every machine is asked first, read-only, whether it has the issue, and the start
# runs on the one that does; with a host, the ask still refuses when another
# machine has it. #1156: the issue's `platform` key in this machine's WBS.md is
# read first, before any connection, and the chosen machine is refused when its
# answered platform (its cleaned `uname -s`) is not the one the key names.
#
#   usage: launch.sh --list | --watch [SECS] | <project> <issue> [<host>]
#                                                 (-h | --help prints the usage block)
#
# --watch redraws SECS seconds (default 30) after each table until interrupted; --slash marks a
# call from the slash command, which cannot run --watch. Each machine is queried once
# per draw, all at the same time, each bounded by DEVAGENT_LAUNCH_QUERY_SECS (1-600,
# default 20): this machine runs `claude agents --json --all`, any other runs it over
# the one hardened ssh call in scripts/lib/hosts.sh. The config is resolved once.
#
# Exits: 0 printed; 2 usage, a bad SECS, a bad query bound, or --slash with --watch;
# 3 a config value; 4 the config is unreadable or not TOML; 5 timeout or python3 is
# not on PATH, or python3 has no TOML parser; 130/143 interrupted (INT/TERM). The
# start mode adds 6 the target is unusable, 7 the target refuses for its state, 8
# the start failed (scripts/lib/launch_start.py holds every start message); #1155's
# ask refuses 6 when a missing answer decided it and 7 when the answers did. #1156:
# 2 also covers this machine's WBS.md refusing the issue's platform (two or more
# platforms, a malformed value, rows that disagree, unreadable), 7 a chosen machine
# of another platform, 6 one that does not report its platform. Exit 1
# is never chosen: it is what a crash looks like, so there is no die, and every
# fallible command has an explicit exit. The [hosts] rules and their messages live in
# scripts/lib/hosts.py, the table in scripts/lib/launch_table.py.
set -euo pipefail

# A session looping on --list is not making progress (#932): no entry heartbeat.
_DEVAGENT_NO_ENTRY_BEAT=1
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 5
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/hosts.sh"
START_PY="$PLUGIN_ROOT/scripts/lib/launch_start.py"

usage() {
  cat <<'EOF'
usage: launch.sh --list | --watch [SECS] | <project> <issue> [<host>]
  --list                       print one table of the Claude sessions on this machine and every [hosts] machine
  --watch [SECS]               print it again SECS seconds after each table (a whole number from 1 up; default 30) until Ctrl+C
  <project> <issue> [<host>]   start a background session for that issue on the machine that has it, or on <host>
EOF
}

# usage_error <line> — the line (control characters scrubbed, as refuse_arg does;
# python3 is not checked yet, so bash's own scrub stands in), then the usage
# block, on stderr; exit 2.
usage_error() {
  local shown
  shown="$(python3 "$START_PY" sanitize "$1" 2>/dev/null)" || shown="${1//[[:cntrl:]]/?}"
  printf 'launch: %s\n' "$shown" >&2
  usage >&2
  exit 2
}

# --- argv, read left to right ------------------------------------------------
list=0 watch=0 slash=0 help=0 secs="" secs_given=0
args=("$@") positional=()
i=0
while (( i < ${#args[@]} )); do
  arg="${args[$i]}"
  case "$arg" in
    --list) list=1 ;;
    --watch)
      watch=1
      if (( i + 1 < ${#args[@]} )); then
        case "${args[$((i + 1))]}" in
          --list|--watch|--slash|-h|--help) ;;
          *) secs="${args[$((i + 1))]}"; secs_given=1; i=$((i + 1)) ;;
        esac
      fi
      ;;
    --watch=*) watch=1; secs="${arg#--watch=}"; secs_given=1 ;;
    --slash) slash=1 ;;
    -h|--help) help=1 ;;
    --*) usage_error "unexpected argument '$arg'" ;;
    *) positional+=("$arg") ;;
  esac
  i=$((i + 1))
done

if (( help == 1 )); then
  usage
  exit 0
fi
if (( ${#positional[@]} > 0 )); then
  if (( list == 1 || watch == 1 )); then
    usage_error "unexpected argument '${positional[0]}'"
  fi
  if (( ${#positional[@]} < 2 || ${#positional[@]} > 3 )); then
    plural=s
    (( ${#positional[@]} == 1 )) && plural=""
    usage_error "starting a session needs <project> <issue> [<host>] (got ${#positional[@]} argument$plural)"
  fi
fi
if (( slash == 1 && watch == 1 )); then
  printf 'launch: --watch redraws until interrupted, which a slash command cannot do; in a terminal run: bash "%s/scripts/launch.sh" --watch [SECS]\n' \
    "$PLUGIN_ROOT" >&2
  exit 2
fi
if (( list == 0 && watch == 0 && ${#positional[@]} == 0 )); then
  usage >&2
  exit 2
fi
if (( secs_given == 1 )); then
  if [[ ! "$secs" =~ ^[1-9][0-9]*$ ]]; then
    printf "launch: --watch SECS must be a whole number from 1 up (got '%s')\n" "$secs" >&2
    exit 2
  fi
else
  secs=30
fi

QUERY_SECS="${DEVAGENT_LAUNCH_QUERY_SECS:-20}"
# The start mode has its own budget (imPlan D9): this bound does not feed it.
if (( ${#positional[@]} == 0 )) && { [[ ! "$QUERY_SECS" =~ ^[1-9][0-9]{0,2}$ ]] || (( QUERY_SECS > 600 )); }; then
  usage_error "DEVAGENT_LAUNCH_QUERY_SECS must be a whole number from 1 to 600 (got '$QUERY_SECS')"
fi

for prog in timeout python3; do
  command -v "$prog" >/dev/null 2>&1 || { echo "launch: $prog not found on PATH" >&2; exit 5; }
done

# --- the machines, resolved once ---------------------------------------------
this="$(hostname 2>/dev/null)" || this="$(uname -n 2>/dev/null)" || this=""
hosts_resolve "$(config_path)" "$this" || exit "$?"
hosts_ssh_program_resolve

# --- one draw ----------------------------------------------------------------
DRAW_TMP=""
JOB_PIDS=()

# _stop_draw — stop the running queries (each is timeout itself, which passes the
# signal on to claude or ssh) or the --watch sleep, wait for them, and remove the
# draw's directory.
_stop_draw() {
  local p
  for p in ${JOB_PIDS[@]+"${JOB_PIDS[@]}"}; do
    [[ -z "$p" ]] || kill -TERM "$p" 2>/dev/null || true
  done
  wait 2>/dev/null || true
  JOB_PIDS=()
  if [[ -n "$DRAW_TMP" ]]; then
    rm -rf "${DRAW_TMP:?}"
    DRAW_TMP=""
  fi
}
# _on_signal <rc> — the INT/TERM handler of both modes: stop, clean up, and after a
# start was sent, say that a session may have started.
LAUNCH_HOST=""
_on_signal() {
  _stop_draw
  trap - EXIT
  if [[ -n "$LAUNCH_HOST" ]]; then
    printf 'launch: interrupted; a session may have started on %s, so check /devagent:launch --list\n' \
      "$LAUNCH_HOST" >&2
  fi
  exit "$1"
}
trap '_stop_draw' EXIT
trap '_on_signal 130' INT
trap '_on_signal 143' TERM

# fan_out <dir> <secs> <remote-cmd> <local argv…> — run <local argv> here and
# <remote-cmd> over ssh on every [hosts] entry with ssh, all at once, each bounded
# by <secs>; append each machine's output to <dir>/<i>.out and .err and write its
# exit to <dir>/<i>.rc (2 when ssh could not start). An entry with no ssh is skipped.
fan_out() {
  local dir="$1" secs="$2" remote="$3" i k rc job_idx=()
  shift 3
  for i in "${!HOSTS_MODES[@]}"; do
    case "${HOSTS_MODES[$i]}" in
      local)
        "$@" </dev/null >>"$dir/$i.out" 2>"$dir/$i.err" &
        JOB_PIDS+=("$!"); job_idx+=("$i")
        ;;
      ssh)
        if hosts_ssh_start "$secs" "${HOSTS_DESTS[$i]}" "$remote" "$dir/$i.out" "$dir/$i.err"; then
          JOB_PIDS+=("$HOSTS_SSH_PID"); job_idx+=("$i")
        else
          echo 2 > "$dir/$i.rc"
        fi
        ;;
    esac
  done
  for k in "${!job_idx[@]}"; do
    rc=0
    wait "${JOB_PIDS[$k]}" || rc=$?
    JOB_PIDS[k]=""   # reaped: an interrupt must not signal a reused pid
    echo "$rc" > "$dir/${job_idx[$k]}.rc"
  done
  JOB_PIDS=()
}

draw() {
  DRAW_TMP="$(mktemp -d)" || { echo "launch: cannot create a temporary directory" >&2; exit 5; }
  printf '%s\n' "$HOSTS_RECORDS" > "$DRAW_TMP/hosts.tsv" || exit 5
  fan_out "$DRAW_TMP" "$QUERY_SECS" "$HOSTS_REMOTE_LIST_CMD" \
    env PATH="$PATH:${HOME:-}/.local/bin" timeout -k 2 "$QUERY_SECS" claude agents --json --all
  python3 "$PLUGIN_ROOT/scripts/lib/launch_table.py" render "$DRAW_TMP" "$QUERY_SECS" \
    >"$DRAW_TMP/table" || exit "$?"
  # --watch clears only once the table is ready, so the old one stays up meanwhile.
  if (( watch == 1 )); then
    if [[ -t 1 ]]; then
      printf '\033[H\033[2J'
    fi
    printf 'launch: %s, next draw %s s after this table (Ctrl+C stops)\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$secs"
  fi
  cat "$DRAW_TMP/table" || exit "$?"
  rm -rf "${DRAW_TMP:?}"
  DRAW_TMP=""
}

# --- the start mode (#1154) -------------------------------------------------------
# refuse_arg <line> — one stderr line, its values scrubbed of control characters
# by launch_start.py (one implementation for the launcher and the target); exit 2.
refuse_arg() {
  local shown
  shown="$(python3 "$START_PY" sanitize "$1")" || exit "$?"
  printf 'launch: %s\n' "$shown" >&2
  exit 2
}

# ask_all <project> <n> <issue-id> <host|-> <need|-> — #1155: ask every machine at
# once, each bounded by A (+2), whether it has the issue (launch-target.sh --ask: it
# writes and starts nothing), then let launch_start.py where decide, refusing a
# chosen machine whose platform is not <need> (#1156). A refusal exits 6 or 7; a
# go-ahead prints its lines and sets ASK_IDX. A [hosts] entry with no ssh is never
# contacted.
ask_all() {
  local project="$1" n="$2" issue_id="$3" named="$4" need="$5" i rc A=20 dir
  dir="$DRAW_TMP/ask"
  mkdir "$dir" || exit 5
  printf '%s\n' "$HOSTS_RECORDS" > "$dir/hosts.tsv" || exit 5
  # This machine's answer follows the header the locator prints.
  for i in "${!HOSTS_MODES[@]}"; do
    [[ "${HOSTS_MODES[$i]}" != local ]] || python3 "$START_PY" header "$PLUGIN_ROOT" > "$dir/$i.out" || exit 5
  done
  hosts_remote_launch_cmd --ask "$project" "$n" "$A"
  fan_out "$dir" "$A" "$HOSTS_REMOTE_CMD" \
    timeout -k 2 "$A" bash "$PLUGIN_ROOT/scripts/launch-target.sh" --ask "$project" "$n" "$A"
  # The go-ahead lines are printed only once the chosen index has been read.
  python3 "$START_PY" where "$dir" "$project" "$n" "$issue_id" "$named" "$A" "$need" \
    >"$dir/where.out" || { rc=$?; cat "$dir/where.out"; exit "$rc"; }
  ASK_IDX="$(cat "$dir/where.idx")" \
    || { echo "launch: cannot read the chosen machine from $dir/where.idx" >&2; exit 5; }
  ASK_IDX="${ASK_IDX%$'\r'}"   # a native Windows python's line ending
  if [[ ! "$ASK_IDX" =~ ^[0-9]+$ ]] || (( ASK_IDX >= ${#HOSTS_NAMES[@]} )); then
    echo "launch: the chosen machine's index is not a [hosts] row" >&2
    exit 5
  fi
  cat "$dir/where.out" || { echo "launch: cannot print the ask's answer" >&2; exit 5; }
}

# start <project> <issue> [<host>] — check the arguments against this machine's
# config and [hosts] before any connection, ask every machine (#1155), run the
# target half on the chosen one (here, or over the one hardened ssh call), and render
# its answer. T is the target's time budget (imPlan D9); B, the call's own bound,
# leaves 15 s for ssh and the locator.
start() {
  local project="$1" n="$2" host="${3:-}" i idx="" mode dest rc v T=75 B=90 pid issue_id
  local backend="" repo="" devdoc="" wbs=- need=- plat
  (( $# < 3 )) || [[ -n "$host" ]] || refuse_arg "the host must not be empty; leave it out to ask every machine"
  [[ "$project" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] \
    || refuse_arg "project '$project' must match [A-Za-z0-9][A-Za-z0-9._-]{0,63}"
  config_is_project "$project" 2>/dev/null \
    || refuse_arg "no project '$project' in this machine's config.toml"
  for i in backend repo dir_prefix; do
    v="$(config_get_project_field "$project" "issue_source.$i" 2>/dev/null)" || v=""
    [[ -n "$v" ]] || refuse_arg "project '$project' has no origin issue source (issue_source.backend, .repo and .dir_prefix) in this machine's config.toml"
    case "$i" in
      backend) backend="$v" ;;
      repo) repo="$v" ;;
    esac
  done
  issue_id="$v$n"   # v holds dir_prefix, the loop's last key
  [[ "$n" =~ ^[1-9][0-9]{0,9}$ ]] || refuse_arg "the issue must be a positive whole number (got '$n')"
  if [[ -n "$host" ]]; then
    for i in "${!HOSTS_NAMES[@]}"; do
      [[ "${HOSTS_NAMES[$i]}" == "$host" ]] && { idx="$i"; break; }
    done
    [[ -n "$idx" ]] \
      || refuse_arg "no machine '$host' in [hosts]; name this machine ('${HOSTS_NAMES[0]}') or a [hosts] entry with ssh"
    [[ "${HOSTS_MODES[$idx]}" != none ]] \
      || refuse_arg "[hosts.$host] has no ssh, so it cannot be reached from here"
  fi

  # #1156: the issue's platform, from this machine's WBS.md, before any connection.
  # devdoc_dir is read from config.toml with its exit code kept (config.sh's devdoc
  # resolver dies on any failure): unset (1) is a warning, any other failure refuses.
  rc=0
  devdoc="$(config_get_project_field "$project" devdoc_dir 2>/dev/null)" || rc=$?
  if (( rc > 1 )); then
    printf "launch: devdoc_dir for %s cannot be read on this machine, so nothing was started; %s's platform cannot be checked\n" \
      "$project" "$issue_id" >&2
    exit 2
  fi
  (( rc != 0 )) || [[ -z "$devdoc" ]] || wbs="${devdoc%/}/WBS.md"
  plat="$(env LAUNCH_WBS_ORIGIN_BACKEND="$backend" LAUNCH_WBS_ORIGIN_REPO="$repo" \
    LAUNCH_WBS_ORIGIN_PREFIX="$v" python3 "$START_PY" platform "$wbs" "$project" "$issue_id")" \
    || exit "$?"
  plat="${plat%$'\r'}"   # a native Windows python's line ending
  case "$plat" in
    any) ;;
    "need "*) need="${plat#need }" ;;
    "warn "*) printf 'launch: warning: %s\n' "${plat#warn }" ;;
    *) echo "launch: the issue's platform check gave no answer" >&2; exit 5 ;;
  esac

  DRAW_TMP="$(mktemp -d)" || { echo "launch: cannot create a temporary directory" >&2; exit 5; }
  ask_all "$project" "$n" "$issue_id" "${host:--}" "$need"
  idx="$ASK_IDX"
  host="${HOSTS_NAMES[$idx]}"
  mode="${HOSTS_MODES[$idx]}" dest="${HOSTS_DESTS[$idx]}"
  LAUNCH_HOST="$host"
  if [[ "$mode" == local ]]; then
    # This machine's own launch-target.sh, under the header the locator prints
    # (ask_all's, the same line).
    head -n 1 "$DRAW_TMP/ask/$idx.out" > "$DRAW_TMP/out" || exit 5
    timeout -k 2 "$B" bash "$PLUGIN_ROOT/scripts/launch-target.sh" "$project" "$n" "$T" \
      </dev/null >>"$DRAW_TMP/out" 2>"$DRAW_TMP/err" &
    pid=$!
    dest=-
  else
    hosts_remote_launch_cmd "$project" "$n" "$T"
    hosts_ssh_start "$B" "$dest" "$HOSTS_REMOTE_CMD" "$DRAW_TMP/out" "$DRAW_TMP/err" || exit 6
    pid="$HOSTS_SSH_PID"
  fi
  # In the background and waited on, so INT/TERM run the trap at once.
  JOB_PIDS=("$pid")
  rc=0
  wait "$pid" || rc=$?
  JOB_PIDS=()
  LAUNCH_HOST=""
  python3 "$START_PY" render "$host" "$mode" "$dest" "$rc" "$DRAW_TMP/out" "$DRAW_TMP/err" "$B" \
    || exit "$?"
  exit 0
}

if (( ${#positional[@]} >= 2 )); then
  start "${positional[@]}"
fi

if (( watch == 0 )); then
  draw
  exit 0
fi
while :; do
  draw
  # In the background, so a TERM sent to this process alone runs its trap at once.
  sleep "$secs" &
  JOB_PIDS=("$!")
  wait "$!" || exit "$?"
  JOB_PIDS=()
done
