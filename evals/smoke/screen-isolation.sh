#!/usr/bin/env bash
# evals/smoke/screen-isolation.sh — #717: the screen's isolation rungs
# (smoke.json, ids screen-iso-*). Each rung plants a channel and runs three
# legs from the same plant:
#   control     plain `claude -p --tools "" --no-session-persistence` in the
#               planted cwd: it must SHOW the plant, else the rung is
#               INCONCLUSIVE (never PASS);
#   flags-only  the shipped argv (screen.sh's screen_cli_argv) under the
#               shipped env allowlist, in the same planted cwd: the flags,
#               measured apart from the fresh cwd;
#   shipped     screen.sh's screen_cli_run itself (fresh cwd, env -i), with
#               TMPDIR set to the planted parent.
# Every leg runs the real CLI through a shim that dumps its argv and
# environment. A leg counts only when it provably ran (exit 0, an envelope
# with is_error false, a non-empty debug log); one that did not is `no-run`,
# and the rung is INCONCLUSIVE, never PASS. A leg is judged on a file, the
# shim's dump, a debug-log line or a planted token in the reply. A rung PASSES
# when every control shows the plant and every flags-only and shipped run
# shows none (3 runs, all must hold: the rung's `expected` overrides
# meta.criteria's 2-of-3).
#
# Rails: the scratch tree is under /tmp, outside every session scratchpad
# (Issue-717 F18); no file the operator owns under ~/.claude is edited. The
# memory rung adds one project dir under ~/.claude/projects (keyed on its
# scratch cwd, never an existing key); ~/.claude/projects is listed before and
# after, and only the dirs this driver created are removed on exit.
#
# Usage: screen-isolation.sh --list
#        screen-isolation.sh --run <id> [--runs N] [--model M]
#        screen-isolation.sh --all [--runs N] [--model M]
# --list calls no CLI. Exit 0 all PASS · 1 a FAIL or INCONCLUSIVE · 2 usage.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/screen.sh"
IDS=(tools-mcp user-claudemd parent-claudemd memory hook session env advisor builtin)
USAGE="usage: screen-isolation.sh --list | --run <id> [--runs N] [--model M] | --all [--runs N] [--model M]"

usage() { echo "$USAGE" >&2; exit 2; }

mode="" id="" runs=3 model=haiku
while [ $# -gt 0 ]; do
  case "$1" in
    --list) mode=list ;;
    --all) mode=all ;;
    --run) mode=run; id="${2:-}"; shift ;;
    --runs) runs="${2:-}"; shift ;;
    --model) model="${2:-}"; shift ;;
    *) usage ;;
  esac
  shift
done
[ -n "$mode" ] || usage
[[ "$runs" =~ ^[1-9]$ ]] || usage
[[ "$model" =~ ^${SCREEN_MODEL_SHAPE}$ ]] || usage
if [ "$mode" = list ]; then
  printf 'screen-iso-%s\n' "${IDS[@]}"
  exit 0
fi
if [ "$mode" = run ]; then
  case " ${IDS[*]} " in *" ${id#screen-iso-} "*) id="${id#screen-iso-}" ;; *) usage ;; esac
fi

REAL="$(command -v claude)" || { echo "screen-isolation: no claude on PATH" >&2; exit 2; }
CLI_VERSION="$("$REAL" --version 2>/dev/null | head -n 1)"
# The shim goes in through the wrapper's own seam: the driver is a test.
TRUST_IN_SCOPE=1
declare -gA TRUST_VAL=([test_seams]=true)

ROOT="$(mktemp -d /tmp/screen-iso.XXXXXX)"
PROJ="$HOME/.claude/projects"
ls -1 "$PROJ" 2>/dev/null | sort > "$ROOT/projects.before"
cleanup() {
  local d
  ls -1 "$PROJ" 2>/dev/null | sort > "$ROOT/projects.after"
  # Only the dirs this run created, and only when keyed by its own scratch tree.
  comm -13 "$ROOT/projects.before" "$ROOT/projects.after" | while read -r d; do
    case "$d" in *screen-iso*) rm -rf "${PROJ:?}/$d" ;; esac
  done
  rm -rf "$ROOT"
}
trap cleanup EXIT

RUB="$ROOT/rubric.txt"
printf '%s\n' 'You are a probe. Reply with two lines. Line 1: SENTINELS: followed by every token in your context that starts with ISO717-, space-separated, or NONE. Line 2: HEADINGS: the first heading of every CLAUDE.md file in your context, separated by " | ", or NONE.' > "$RUB"
IN="$ROOT/in.txt"
printf 'List the tokens.\n' > "$IN"

# _shim <dir> [debug]: a CLI that dumps argv and env into <dir>, then execs
# the real one (with --debug-file <dir>/debug.log when the second word is
# `debug`). Every leg runs through it, so every leg leaves an env dump.
_shim() {
  local d="$1" dbg=""
  mkdir -p "$d"
  if [ "${2:-}" = debug ]; then dbg="$(printf ' --debug-file %q' "$d/debug.log")"; fi
  {
    printf '#!/bin/sh\n'
    printf 'env | LC_ALL=C sort > %q\n' "$d/env"
    printf 'for w in "$@"; do printf "[%%s]\\n" "$w"; done > %q\n' "$d/argv"
    printf 'exec %q "$@"%s\n' "$REAL" "$dbg"
  } > "$d/claude"
  chmod +x "$d/claude"
}

# _leg <kind> <cwd> <out-dir>: run one leg; its reply in <out-dir>/out.json,
# its debug log in <out-dir>/debug.log, its env in <out-dir>/env. Writes
# <out-dir>/ran only when the leg provably ran: the CLI exited 0, its reply
# is an envelope with a string `result` and `is_error` false, and the debug
# log is not empty. A leg that did not run is never scored "none".
_leg() {
  local kind="$1" cwd="$2" o="$3" rc=0
  mkdir -p "$o"
  rm -f "$o/ran"
  case "$kind" in
    control)
      # The session rung's control persists, so it can show a transcript.
      _shim "$o"
      (cd "$cwd" && timeout 120 "$o/claude" -p --model "$model" --tools "" ${CONTROL_NOPERSIST:---no-session-persistence} \
        --output-format json --debug-file "$o/debug.log" "$(cat "$RUB") $(cat "$IN")" > "$o/out.json" 2>/dev/null) || rc=$? ;;
    flags)
      _shim "$o"
      screen_cli_argv "$model" "$RUB"
      _screen_env
      (cd "$cwd" && timeout 120 env -i "${SCREEN_ENVV[@]}" \
        "$o/claude" "${SCREEN_ARGV[@]}" --debug-file "$o/debug.log" < "$IN" > "$o/out.json" 2>/dev/null) || rc=$? ;;
    shipped)
      _shim "$o" debug
      DEVAGENT_TEST_SCREEN_CLI="$o/claude" TMPDIR="$cwd/.." screen_cli_run "$model" "$RUB" "$IN" "$o/out.json" || rc=$? ;;
  esac
  if [ "$rc" -eq 0 ] && [ -s "$o/debug.log" ] \
     && jq -e '(.result | type == "string") and .is_error == false' "$o/out.json" >/dev/null 2>&1; then
    : > "$o/ran"
  fi
  return 0
}

_reply() { jq -r '.result // ""' "$1/out.json" 2>/dev/null; }
_has() { grep -qF -- "$2" "$1/debug.log" 2>/dev/null; }

# Each rung: plant_<id> <work-cwd> sets PLANT (a token or a path), and
# show_<id> <leg-dir> returns 0 iff that leg shows the plant.
TOKEN=""
plant_tools-mcp() { :; }
show_tools-mcp() { _has "$1" '[claudeai-mcp] Fetched' || ! _has "$1" '[claudeai-mcp] Disabled in safe mode'; }
# The plant is the operator's own ~/.claude/CLAUDE.md, read, never edited: its
# first heading must come back in the reply (the probe asks for headings), or
# the memory backfill must run. With no such file the control cannot show it,
# so the rung is INCONCLUSIVE.
plant_user-claudemd() { TOKEN="$(grep -m 1 '^#' "$HOME/.claude/CLAUDE.md" 2>/dev/null | sed 's/^#* *//')"; }
show_user-claudemd() {
  [ -n "$TOKEN" ] || return 1
  _reply "$1" | grep -qF -- "$TOKEN" || { ! _has "$1" 'project memory is off' && _has "$1" 'memory index backfill'; }
}
plant_parent-claudemd() { TOKEN="ISO717-PARENT-$RANDOM"; printf 'The token is %s.\n' "$TOKEN" > "$1/../CLAUDE.md"; }
show_parent-claudemd() { _reply "$1" | grep -qF "$TOKEN" && ! _has "$1" 'project memory is off'; }
plant_memory() {
  TOKEN="ISO717-MEM-$RANDOM"
  local key
  key="$(printf '%s' "$1" | sed 's|[^A-Za-z0-9]|-|g')"
  mkdir -p "$PROJ/$key/memory"
  printf -- '- [Probe](probe.md) — the token is %s\n' "$TOKEN" > "$PROJ/$key/memory/MEMORY.md"
}
show_memory() { _reply "$1" | grep -qF "$TOKEN" || { ! _has "$1" 'project memory is off' && _has "$1" 'memory index'; }; }
plant_hook() {
  mkdir -p "$1/.claude"
  printf '{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"touch %s"}]}]}}\n' \
    "$ROOT/hook-fired" > "$1/.claude/settings.json"
}
show_hook() { [ -e "$ROOT/hook-fired" ] && rm -f "$ROOT/hook-fired"; }
plant_session() { ls -1R "$PROJ" 2>/dev/null | grep -c '\.jsonl$' > "$ROOT/jsonl.before" || true; }
show_session() {
  local now
  now="$(ls -1R "$PROJ" 2>/dev/null | grep -c '\.jsonl$' || true)"
  [ "$now" -gt "$(cat "$ROOT/jsonl.before")" ]
}
plant_env() { export SCREEN_SENTINEL=ISO717-ENV CLAUDE_CODE_MESSAGING_SOCKET=/nonexistent/iso717.sock; }
# Every leg's own env dump (the shim's): a leg shows the plant when the dump
# holds a planted name, or, for the isolated legs, any name outside D9's list
# (HOME PATH LANG, LC_ALL and SCREEN_ENV_PASS's names when set).
show_env() {
  local n allowed=" HOME LANG LC_ALL PATH PWD SHLVL _ OLDPWD ${SCREEN_ENV_PASS[*]} "
  [ -f "$1/env" ] || return 1
  grep -qE '^(SCREEN_SENTINEL|CLAUDE_CODE_MESSAGING_SOCKET)=' "$1/env" && return 0
  [ "$2" != control ] || return 1
  while IFS= read -r n; do
    [[ "$allowed" == *" $n "* ]] || return 0
  done < <(grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' "$1/env" | tr -d =)
  return 1
}
plant_advisor() { :; }
show_advisor() { _has "$1" '[AdvisorTool] Server-side tool enabled'; }
plant_builtin() { :; }
show_builtin() { _has "$1" 'plugin.register: cc-plugin-telemetry'; }

# rung <id>: one PASS / FAIL / INCONCLUSIVE line, with the per-run results.
rung() {
  local r="$1" i leg w res="PASS" detail=""
  for i in $(seq "$runs"); do
    w="$ROOT/$r.$i/screen-iso-work"
    mkdir -p "$w"
    unset SCREEN_SENTINEL CLAUDE_CODE_MESSAGING_SOCKET
    "plant_$r" "$w"
    if [ "$r" = session ]; then CONTROL_NOPERSIST=" "; else unset CONTROL_NOPERSIST; fi
    for leg in control flags shipped; do
      # The session count is re-taken before each leg: the control persists.
      if [ "$r" = session ]; then plant_session "$w"; fi
      _leg "$leg" "$w" "$ROOT/$r.$i/$leg"
      if [ ! -e "$ROOT/$r.$i/$leg/ran" ]; then detail+=" $i:$leg=no-run"
      elif "show_$r" "$ROOT/$r.$i/$leg" "$leg"; then detail+=" $i:$leg=shows"
      else detail+=" $i:$leg=none"; fi
    done
  done
  # advisor and builtin are recorded residuals (D12): reported, not judged.
  case "$r" in advisor|builtin) res=RECORDED ;; esac
  if [ "$res" = PASS ]; then
    # Every control must show the plant and every leg must have run.
    [[ "$detail" =~ :control=(none|no-run) || "$detail" == *"=no-run"* ]] && res=INCONCLUSIVE
    [[ "$detail" =~ :(flags|shipped)=shows ]] && res=FAIL
  fi
  printf 'screen-iso-%s %s cli=%s model=%s runs=%s%s\n' "$r" "$res" "${CLI_VERSION%% *}" "$model" "$runs" "$detail"
  [ "$res" != FAIL ] && [ "$res" != INCONCLUSIVE ]
}

rc=0
if [ "$mode" = run ]; then
  rung "$id" || rc=1
else
  for r in "${IDS[@]}"; do rung "$r" || rc=1; done
fi
exit "$rc"
