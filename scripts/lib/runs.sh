#!/usr/bin/env bash
# scripts/lib/runs.sh — #973: bash's side of the wrapped-run registry.
#
# scripts/lib/_longrun_sweep.py reads the entries and signals processes; its
# docstring has the entry format and the identity rule. This file runs it, and
# reads the two /proc values an entry's writer needs. Sourced by
# libexec/long-run.sh, scripts/watchdog.sh and scripts/doctor.sh.
#
# Sourcing defines functions and four constants and forks nothing. The setters
# leave their answer in a variable: never call one in $( ).

# The grace between TERM and KILL, and the most a sweep takes. The fast pair is
# for a wrapper that was told to stop: Claude Code kills outright about 1.0-1.4 s
# after its TERM (measured 2026-12-23, 2.1.357), so the clean-up has less.
RUNS_GRACE_MS=2000
RUNS_BOUND_MS=6000
RUNS_FAST_GRACE_MS=250
RUNS_FAST_BOUND_MS=700

RUNS_SWEEPER="${BASH_SOURCE[0]%/*}/_longrun_sweep.py"

# runs_linux — runs are contained and swept on Linux only (#974, #975: the rest).
runs_linux() { [[ "${OSTYPE:-}" == linux* ]]; }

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

# runs_sweep_argv <verb> <arg>... — sets RUNS_ARGV, the sweeper's command line.
# A caller that needs the sweeper's own PID execs the array as its background
# job; a backgrounded function's $! is a bash subshell. The test seams become
# arguments here and nowhere else.
runs_sweep_argv() {
  local grace="$RUNS_GRACE_MS" bound="$RUNS_BOUND_MS"
  local -a extra=()
  if [[ "${DEVAGENT_RUNS_TEST_SEAMS:-}" == 1 ]]; then
    [[ ! "${DEVAGENT_RUNS_GRACE_MS:-}" =~ ^[0-9]{1,6}$ ]] || grace="$DEVAGENT_RUNS_GRACE_MS"
    [[ ! "${DEVAGENT_RUNS_BOUND_MS:-}" =~ ^[0-9]{1,6}$ ]] || bound="$DEVAGENT_RUNS_BOUND_MS"
    [[ "${DEVAGENT_RUNS_KILL_FAILS:-}" != 1 ]] || extra=(--test-kill-fails)
  fi
  RUNS_ARGV=(python3 -I -B "$RUNS_SWEEPER" "$@")
  case "${1:-}" in
    watch|start|fire)
      RUNS_ARGV+=(--grace-ms "$grace" --bound-ms "$bound"
                  --fast-grace-ms "$RUNS_FAST_GRACE_MS" --fast-bound-ms "$RUNS_FAST_BOUND_MS"
                  "${extra[@]+"${extra[@]}"}") ;;
  esac
}

# runs_sweep <verb> <arg>... — run the sweeper and return its exit code.
runs_sweep() {
  runs_sweep_argv "$@"
  "${RUNS_ARGV[@]}"
}
