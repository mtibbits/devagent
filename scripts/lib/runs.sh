#!/usr/bin/env bash
# scripts/lib/runs.sh — #973: bash's side of the wrapped-run registry.
#
# scripts/lib/_longrun_sweep.py reads the entries and signals processes; its
# docstring has the entry format and the identity rule; _longrun_wsl.py's has the
# Git Bash host's (#974). This file runs it, and reads the two /proc values an
# entry's writer needs. Sourced by libexec/long-run.sh, scripts/watchdog.sh and
# scripts/doctor.sh.
#
# Sourcing defines functions and one constant and forks nothing. The setters
# leave their answer in a variable: never call one in $( ).

RUNS_SWEEPER="${BASH_SOURCE[0]%/*}/_longrun_sweep.py"

# runs_linux — a run is contained: its own processes are swept.
runs_linux() { [[ "${OSTYPE:-}" == linux* ]]; }

# runs_gitbash — a run's processes inside WSL are swept; its Windows ones are not (#975).
runs_gitbash() { [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; }

# runs_host — a host where runs are registered.
runs_host() { runs_linux || runs_gitbash; }

# runs_any <session dir> — it holds a registry entry. A quoted loop, not compgen -G:
# the path may hold glob characters.
runs_any() {
  local f
  for f in "$1"/run.*; do [[ ! -e "$f" ]] || return 0; done
  return 1
}

# runs_boot_id — sets RUNS_BOOT; returns 1 when it cannot be read.
runs_boot_id() {
  RUNS_BOOT=""
  { read -r RUNS_BOOT < /proc/sys/kernel/random/boot_id; } 2>/dev/null || true
  [[ -n "$RUNS_BOOT" ]]
}

# runs_proc_start <pid> — sets RUNS_START (field 22 of its stat) and RUNS_STATE;
# returns 1 when there is no such process. The name in field 2 may hold spaces,
# parentheses and newlines, so fields are counted from its last ") ".
runs_proc_start() {
  local _rs_all="" _rs_f
  RUNS_START="" RUNS_STATE=""
  # read returns 1 at the end of the file: no NUL is there to find.
  { IFS= read -r -d '' _rs_all < "/proc/$1/stat"; } 2>/dev/null || true
  [[ "$_rs_all" == *") "* ]] || return 1
  read -r -a _rs_f <<<"${_rs_all##*") "}"
  RUNS_STATE="${_rs_f[0]:-}" RUNS_START="${_rs_f[19]:-}"
  [[ "$RUNS_START" =~ ^[0-9]+$ ]]
}

# runs_live <pid> <start> — that very process is still running.
runs_live() {
  runs_proc_start "$1" && [[ "$RUNS_START" == "$2" && "$RUNS_STATE" != [ZX] ]]
}

# The config path, resolved once per shell: each resolve costs two forks.
RUNS_CONFIG=""

# runs_sweep_argv <verb> <arg>... — sets RUNS_ARGV, the sweeper's command line.
# A caller that needs the sweeper's own PID execs the array as its background
# job; a backgrounded function's $! is a bash subshell. The test seams become
# arguments here and nowhere else. On Git Bash a native python runs it, so every
# word that starts with / is handed over in native form (the pump's rule in
# long-run.sh).
runs_sweep_argv() {
  local i line
  local -a at=() words=() conv=()
  declare -F config_path >/dev/null || source "${BASH_SOURCE[0]%/*}/paths.sh"
  [[ -n "$RUNS_CONFIG" ]] || RUNS_CONFIG="$(config_path)"
  RUNS_ARGV=(python3 -I -B "$RUNS_SWEEPER" "$@" --config "$RUNS_CONFIG")
  if [[ "${DEVAGENT_RUNS_TEST_SEAMS:-}" == 1 ]]; then
    [[ ! "${DEVAGENT_RUNS_GRACE_MS:-}" =~ ^[0-9]{1,6}$ ]] || RUNS_ARGV+=(--grace-ms "$DEVAGENT_RUNS_GRACE_MS")
    [[ ! "${DEVAGENT_RUNS_BOUND_MS:-}" =~ ^[0-9]{1,6}$ ]] || RUNS_ARGV+=(--bound-ms "$DEVAGENT_RUNS_BOUND_MS")
    [[ "${DEVAGENT_RUNS_KILL_FAILS:-}" != 1 ]] || RUNS_ARGV+=(--test-kill-fails)
    [[ ! "${DEVAGENT_RUNS_WSL_BOUND_MS:-}" =~ ^[0-9]{1,6}$ ]] || RUNS_ARGV+=(--wsl-bound-ms "$DEVAGENT_RUNS_WSL_BOUND_MS")
    [[ -z "${DEVAGENT_RUNS_WSL_STUB:-}" ]] || RUNS_ARGV+=(--test-wsl-stub "$DEVAGENT_RUNS_WSL_STUB")
    [[ -z "${DEVAGENT_RUNS_LXSS:-}" ]] || RUNS_ARGV+=(--test-lxss "$DEVAGENT_RUNS_LXSS")
    [[ "${DEVAGENT_RUNS_HOST:-}" != gitbash ]] || RUNS_ARGV+=(--test-host gitbash)
    [[ "${DEVAGENT_RUNS_GUARD_IDLE:-}" != 1 ]] || RUNS_ARGV+=(--test-guard-idle)
  fi
  runs_gitbash || return 0
  for i in "${!RUNS_ARGV[@]}"; do
    [[ "${RUNS_ARGV[i]}" != /* ]] || { at+=("$i"); words+=("${RUNS_ARGV[i]}"); }
  done
  while IFS= read -r line; do conv+=("${line//$'\r'/}"); done \
    < <(cygpath -m -- "${words[@]}" 2>/dev/null)
  # Any other count and the words stay as they are: msys converts a plain path itself.
  (( ${#conv[@]} == ${#at[@]} )) || return 0
  for i in "${!at[@]}"; do RUNS_ARGV[at[i]]="${conv[i]}"; done
}

# runs_sweep <verb> <arg>... — run the sweeper and return its exit code.
runs_sweep() {
  runs_sweep_argv "$@"
  "${RUNS_ARGV[@]}"
}
