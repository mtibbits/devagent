#!/usr/bin/env bash
# scripts/launch.sh — #1152: one table of every Claude session (interactive and
# background) on this machine and on each machine in config.toml's [hosts] table.
#
#   usage: launch.sh --list | --watch [SECS]      (-h | --help prints the usage block)
#
# --watch redraws SECS seconds (default 30) after each table until interrupted; --slash marks a
# call from the slash command, which cannot run --watch. Each machine is queried once
# per draw, all at the same time, each bounded by DEVAGENT_LAUNCH_QUERY_SECS (1-600,
# default 20): this machine runs `claude agents --json --all`, any other runs it over
# the one hardened ssh call in scripts/lib/hosts.sh. The config is resolved once.
#
# Exits: 0 printed; 2 usage, a bad SECS, a bad query bound, or --slash with --watch;
# 3 a config value; 4 the config is unreadable or not TOML; 5 timeout or python3 is
# not on PATH, or python3 has no TOML parser; 130/143 interrupted (INT/TERM). Exit 1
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
source "$PLUGIN_ROOT/scripts/lib/hosts.sh"

usage() {
  cat <<'EOF'
usage: launch.sh --list | --watch [SECS]
  --list          print one table of the Claude sessions on this machine and every [hosts] machine
  --watch [SECS]  print it again SECS seconds after each table (a whole number from 1 up; default 30) until Ctrl+C
EOF
}

# usage_error <line> — the line, then the usage block, on stderr; exit 2.
usage_error() {
  printf 'launch: %s\n' "$1" >&2
  usage >&2
  exit 2
}

# --- argv, read left to right ------------------------------------------------
list=0 watch=0 slash=0 help=0 secs="" secs_given=0
args=("$@")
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
    *) usage_error "unexpected argument '$arg'" ;;
  esac
  i=$((i + 1))
done

if (( help == 1 )); then
  usage
  exit 0
fi
if (( slash == 1 && watch == 1 )); then
  printf 'launch: --watch redraws until interrupted, which a slash command cannot do; in a terminal run: bash "%s/scripts/launch.sh" --watch [SECS]\n' \
    "$PLUGIN_ROOT" >&2
  exit 2
fi
if (( list == 0 && watch == 0 )); then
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
if [[ ! "$QUERY_SECS" =~ ^[1-9][0-9]{0,2}$ ]] || (( QUERY_SECS > 600 )); then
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
trap '_stop_draw' EXIT
trap '_stop_draw; trap - EXIT; exit 130' INT
trap '_stop_draw; trap - EXIT; exit 143' TERM

draw() {
  local i k rc job_idx=()
  DRAW_TMP="$(mktemp -d)" || { echo "launch: cannot create a temporary directory" >&2; exit 5; }
  printf '%s\n' "$HOSTS_RECORDS" > "$DRAW_TMP/hosts.tsv" || exit 5
  for i in "${!HOSTS_MODES[@]}"; do
    case "${HOSTS_MODES[$i]}" in
      local)
        PATH="$PATH:${HOME:-}/.local/bin" timeout -k 2 "$QUERY_SECS" claude agents --json --all \
          </dev/null >"$DRAW_TMP/$i.out" 2>"$DRAW_TMP/$i.err" &
        JOB_PIDS+=("$!"); job_idx+=("$i")
        ;;
      ssh)
        if hosts_ssh_start "$QUERY_SECS" "${HOSTS_DESTS[$i]}" "$HOSTS_REMOTE_LIST_CMD" \
             "$DRAW_TMP/$i.out" "$DRAW_TMP/$i.err"; then
          JOB_PIDS+=("$HOSTS_SSH_PID"); job_idx+=("$i")
        else
          echo 2 > "$DRAW_TMP/$i.rc"
        fi
        ;;
    esac
  done
  for k in "${!job_idx[@]}"; do
    rc=0
    wait "${JOB_PIDS[$k]}" || rc=$?
    JOB_PIDS[k]=""   # reaped: an interrupt must not signal a reused pid
    echo "$rc" > "$DRAW_TMP/${job_idx[$k]}.rc"
  done
  JOB_PIDS=()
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
