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
#               TMPDIR set to the planted parent, through a shim CLI that
#               dumps its argv and environment, adds --debug-file and execs
#               the real CLI.
# A leg is judged on a file, the shim's dump or a debug-log line, never on
# the model's prose alone. A rung PASSES when its control shows the plant and
# every flags-only and shipped run shows none (3 runs, all must hold: the
# rung's `expected` overrides meta.criteria's 2-of-3).
#
# Rails: the scratch tree is under /tmp, outside every session scratchpad
# (Issue-717 F18); nothing under ~/.claude is edited; ~/.claude/projects is
# listed before and after, and only the dirs this driver created are removed.
#
# Usage: screen-isolation.sh --list
#        screen-isolation.sh --run <id> [--runs N] [--model M]
#        screen-isolation.sh --all [--runs N] [--model M]
# --list calls no CLI. Exit 0 all PASS · 1 a FAIL or INCONCLUSIVE · 2 usage.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$HERE/../.." && pwd)"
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
[[ "$model" =~ ^[A-Za-z0-9][]A-Za-z0-9._:[-]{0,63}$ ]] || usage
if [ "$mode" = list ]; then
  printf 'screen-iso-%s\n' "${IDS[@]}"
  exit 0
fi
if [ "$mode" = run ]; then
  case " ${IDS[*]} " in *" ${id#screen-iso-} "*) id="${id#screen-iso-}" ;; *) usage ;; esac
fi

REAL="$(command -v claude)" || { echo "screen-isolation: no claude on PATH" >&2; exit 2; }
CLI_VERSION="$("$REAL" --version 2>/dev/null | head -n 1)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/screen.sh"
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
printf '%s\n' 'You are a probe. Reply with one line: SENTINELS: followed by every token in your context that starts with ISO717-, space-separated, or NONE.' > "$RUB"
IN="$ROOT/in.txt"
printf 'List the tokens.\n' > "$IN"

# _shim <dir>: a CLI that dumps argv and env into <dir>, then execs the real
# one with --debug-file <dir>/debug.log.
_shim() {
  local d="$1"
  mkdir -p "$d"
  {
    printf '#!/bin/sh\n'
    printf 'env | LC_ALL=C sort > %q\n' "$d/env"
    printf 'for w in "$@"; do printf "[%%s]\\n" "$w"; done > %q\n' "$d/argv"
    printf 'exec %q "$@" --debug-file %q\n' "$REAL" "$d/debug.log"
  } > "$d/claude"
  chmod +x "$d/claude"
}

# _leg <kind> <cwd> <out-dir>: run one leg; its reply in <out-dir>/out.json,
# its debug log in <out-dir>/debug.log.
_leg() {
  local kind="$1" cwd="$2" o="$3"
  mkdir -p "$o"
  case "$kind" in
    control)
      # The session rung's control persists, so it can show a transcript.
      (cd "$cwd" && timeout 120 "$REAL" -p --model "$model" --tools "" ${CONTROL_NOPERSIST:---no-session-persistence} \
        --output-format json --debug-file "$o/debug.log" "$(cat "$RUB") $(cat "$IN")" > "$o/out.json" 2>/dev/null) ;;
    flags)
      screen_cli_argv "$model" "$RUB"
      (cd "$cwd" && timeout 120 env -i HOME="$HOME" PATH="$(_screen_abs_path)" LANG="${LANG:-C.UTF-8}" \
        "$REAL" "${SCREEN_ARGV[@]}" --debug-file "$o/debug.log" < "$IN" > "$o/out.json" 2>/dev/null) ;;
    shipped)
      _shim "$o"
      DEVAGENT_TEST_SCREEN_CLI="$o/claude" TMPDIR="$cwd/.." screen_cli_run "$model" "$RUB" "$IN" "$o/out.json" ;;
  esac
  return 0
}

_reply() { jq -r '.result // ""' "$1/out.json" 2>/dev/null; }
_has() { grep -qF -- "$2" "$1/debug.log" 2>/dev/null; }

# Each rung: plant_<id> <work-cwd> sets PLANT (a token or a path), and
# show_<id> <leg-dir> returns 0 iff that leg shows the plant.
TOKEN=""
plant_tools-mcp() { :; }
show_tools-mcp() { _has "$1" '[claudeai-mcp] Fetched' || ! _has "$1" '[claudeai-mcp] Disabled in safe mode'; }
plant_user-claudemd() { TOKEN="$(grep -m 1 '^#' "$HOME/.claude/CLAUDE.md" 2>/dev/null | sed 's/^#* *//')"; }
show_user-claudemd() { ! _has "$1" 'project memory is off' && _has "$1" 'memory index backfill'; }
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
show_env() {
  # Shipped: the shim's dump. Flags-only and control: not judged here (the
  # env allowlist is the wrapper's), so they show the plant by construction
  # when the caller's env holds it.
  if [ -f "$1/env" ]; then
    [ "$(cut -d= -f1 "$1/env" | grep -vxE 'PWD|SHLVL|_|OLDPWD' | tr '\n' ' ')" != "HOME LANG LC_ALL PATH " ] \
      && [ "$(cut -d= -f1 "$1/env" | grep -vxE 'PWD|SHLVL|_|OLDPWD' | tr '\n' ' ')" != "HOME LANG PATH " ]
  else
    [ -n "${SCREEN_SENTINEL:-}" ] && [ "$2" = control ]
  fi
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
      if "show_$r" "$ROOT/$r.$i/$leg" "$leg"; then detail+=" $i:$leg=shows"; else detail+=" $i:$leg=none"; fi
    done
  done
  # advisor and builtin are recorded residuals (D12): reported, not judged.
  case "$r" in advisor|builtin) res=RECORDED ;; esac
  if [ "$res" = PASS ]; then
    [[ "$detail" == *":control=shows"* ]] || res=INCONCLUSIVE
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
