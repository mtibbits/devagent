#!/usr/bin/env bash
# scripts/launch-target.sh — #1154: the target half of
# /devagent:launch <project> <issue> [<host>]. It runs on the target machine, under
# that machine's installed devagent (the locator in scripts/lib/hosts.sh runs it,
# or launch.sh directly for this machine), reads that machine's config, state file,
# checklist and session list, decides, starts one pinned `claude --bg` session in
# the project's source_dir, confirms it is listed, and prints one D8 JSON line.
#
#   usage: launch-target.sh [--ask] <project> <n> <secs>
#
# --ask (#1155) only answers whether this machine has the issue: the places in its
# state file that name it and its checklist's state, as one line. It reads config,
# state and that checklist row, and writes and starts nothing.
#
# <secs> is the one time budget (imPlan D9): the session query, the start (at most
# 45 s of it) and the confirmation poll all draw on what is left of it. Exit 0
# whenever it chose the answer; any other exit is a crash, which the launcher
# reports as "cannot answer". The rules and the answer's shape live in
# scripts/lib/launch_start.py.

# D3: the launching session's identity never reaches the session started here
# (Claude Code's per-session names, the pin, #961's marker, the watchdog's and the
# chain's flags). All else is kept: CLAUDE_CONFIG_DIR, CLAUDE_CODE_GIT_BASH_PATH,
# CLAUDE_CODE_USE_*. Measured on Claude Code 2.1.334; 2.1.339 added
# CLAUDE_CODE_STARTER_READS_FOLDER_SETTINGS to its Bash children; a 2.1.346 VS Code
# extension session adds the five from CLAUDE_AGENT_SDK_VERSION on. It also sets
# CLAUDE_CODE_ENABLE_TASKS and CLAUDE_CODE_STARTUP_FAILURE_RESULTS, which are kept:
# both are documented settings an operator may export (operator ruling 2026-12-15).
# A name a later version adds passes through until it is listed here.
LAUNCH_ENV_SCRUB=(AI_AGENT CLAUDECODE CLAUDE_CODE_BRIDGE_SESSION_ID CLAUDE_CODE_CHILD_NOTES_DIR
  CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_EXECPATH CLAUDE_CODE_MESSAGING_SOCKET
  CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_CODE_SESSION_ATTENDED CLAUDE_CODE_SESSION_ID CLAUDE_CODE_SSE_PORT
  CLAUDE_EFFORT CLAUDE_PID DEVAGENT_ACTIVE_PROJECT DEVAGENT_ACTIVE_ISSUE
  DEVAGENT_UNATTENDED DEVAGENT_WATCHDOG_TRANSCRIPT DEVAGENT_WATCHDOG_WRAP
  CLAUDE_CODE_HOST_SHORT_TEMP_DIRS CLAUDE_JOB_DIR CLAUDE_BG_BACKEND CLAUDE_BG_SOCKET_TOKENS_PATH
  CLAUDE_CODE_SESSION_KIND DEVAGENT_CHAIN_ACTIVE GIT_EDITOR
  CLAUDE_CODE_STARTER_READS_FOLDER_SETTINGS
  CLAUDE_AGENT_SDK_VERSION CLAUDE_CODE_EMIT_STARTUP_TIMING CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING
  CLAUDE_CODE_HOST_HONORS_DEFAULT_TO_NO_IN_DIFF CLAUDE_CODE_QUESTION_PREVIEW_FORMAT)
unset "${LAUNCH_ENV_SCRUB[@]}"

set -uo pipefail
SECONDS=0

# A start is not the launching session's progress (#932): no entry heartbeat.
_DEVAGENT_NO_ENTRY_BEAT=1
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 5
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh" || exit 5
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh" || exit 5
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh" || exit 5
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/platform.sh" || exit 5
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh" || exit 5
PATH="$PATH:${HOME:-}/.local/bin"
export PATH

ask=0
if [[ "${1:-}" == --ask ]]; then
  ask=1
  shift
fi
project="${1:-}" n="${2:-}" secs="${3:-}" issue_id=""
START="$PLUGIN_ROOT/scripts/lib/launch_start.py"

# _answer <reason> [key=value …] — print the D8 line for <reason> and exit 0; an
# ask's refusal carries mode=ask (#1155).
_answer() {
  local reason="$1"
  shift
  (( ask == 0 )) || set -- "$@" mode=ask
  python3 "$START" result "$reason" "project=$project" "issue=$issue_id" "$@" || exit "$?"
  exit 0
}

# _left [<cap>] — whole seconds left of the budget (at least 1), at most <cap>.
_left() {
  local left=$(( secs - SECONDS ))
  (( left < 1 )) && left=1
  if [[ -n "${1:-}" ]] && (( left > $1 )); then left="$1"; fi
  echo "$left"
}

# --- the values, checked again here --------------------------------------------
if (( $# != 3 )); then
  _answer config "detail=launch-target.sh takes <project> <n> <secs> (got $# arguments)"
fi
[[ "$project" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] \
  || _answer config "detail=the project name is not usable here"
[[ "$n" =~ ^[1-9][0-9]{0,9}$ ]] || _answer config "detail=the issue number is not usable here"
if [[ ! "$secs" =~ ^[0-9]{1,3}$ ]] || (( 10#$secs < 1 || 10#$secs > 600 )); then
  _answer config "detail=the time budget is not usable here"
fi
secs=$(( 10#$secs ))

# Branch B (imPlan U4): Windows targets are refused, whatever claude --bg does there.
# Asking is read-only, so an ask is answered there too (#1155), and it reports this
# machine's platform, the cleaned `uname -s` (#1156).
sys="$(uname -s 2>/dev/null)" || sys=""
os_tok="$(_platform_token "$sys")"
if (( ask == 0 )); then
  case "$sys" in
    MINGW*|MSYS*|CYGWIN*) _answer windows "detail=$sys" ;;
  esac
fi

# --- this machine's config --------------------------------------------------------
cfg="$(config_path)"
[[ -f "$cfg" ]] || _answer config "detail=no config.toml at $cfg"
python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" validate "$cfg" >/dev/null 2>&1 \
  || _answer config "detail=config.toml is not valid TOML"
config_is_project "$project" || _answer not-configured "detail=-"

prefix=""
for key in backend repo dir_prefix; do
  rc=0
  val="$(config_get_project_field "$project" "issue_source.$key" 2>/dev/null)" || rc=$?
  case "$rc" in
    0) [[ -n "$val" ]] || _answer no-origin "detail=issue_source.$key is empty" ;;
    1) _answer no-origin "detail=issue_source.$key is not set" ;;
    *) _answer config "detail=issue_source.$key cannot be read" ;;
  esac
  prefix="$val"   # dir_prefix, the last key
done

if (( ask == 0 )); then
  rc=0
  src="$(config_get_project_field "$project" source_dir 2>/dev/null)" || rc=$?
  [[ $rc -eq 0 && -n "$src" ]] || _answer config "detail=source_dir is not set"
  [[ -d "$src" ]] || _answer config "detail=source_dir $src is not a folder"
fi
rc=0
devdoc="$(project_devdoc_dir "$project" 2>/dev/null)" || rc=$?
[[ $rc -eq 0 && -n "$devdoc" ]] || _answer config "detail=devdoc_dir is not set"
if (( ask == 1 )); then
  # #1155: a devdoc_dir not made yet holds no checklist; one that exists but
  # cannot be read is no answer, never "no checklist".
  [[ ! -e "$devdoc" ]] || [[ -d "$devdoc" && -r "$devdoc" && -x "$devdoc" ]] \
    || _answer config "detail=devdoc_dir $devdoc is not a readable folder"
else
  rc=0
  wt_cfg="$(config_get_project_field "$project" worktree_root 2>/dev/null)" || rc=$?
  (( rc == 0 || rc == 1 )) || _answer config "detail=worktree_root cannot be read"
  (( rc == 0 )) || wt_cfg=""
  wt="$(worktree_root_rule "$wt_cfg" "$src")" || wt="-"
fi

issue_id="$prefix$n"
# The pin rule (scripts/lib/active.sh): an id the session can be pinned to.
[[ "$issue_id" =~ ^[A-Za-z0-9_-]+$ ]] \
  || _answer bad-issue-id "detail=an issue id must match [A-Za-z0-9_-]+"

# The active revision block's cleanup row only (#1029, register Issue-933): a missing
# file is "none"; a file with no cleanup row in its active block reads "-", not done.
checklist="${devdoc%/}/$issue_id/checklist.md"
glyph=none
if (( ask == 1 )) && [[ -e "$checklist" && ! -r "$checklist" ]]; then
  # An ask never reads a checklist it cannot open as "open".
  _answer config "detail=$issue_id's checklist in devdoc_dir is not readable"
elif [[ -f "$checklist" ]]; then
  glyph="$(checklist_active_step_state_by_name "$checklist" cleanup 2>/dev/null)" || glyph=-
  [[ -n "$glyph" ]] || glyph=-
elif (( ask == 1 )) && [[ -e "${checklist%/*}" ]]; then
  # An issue folder that cannot be searched is no answer, never "no checklist".
  [[ -d "${checklist%/*}" && -r "${checklist%/*}" && -x "${checklist%/*}" ]] \
    || _answer config "detail=$issue_id's folder in devdoc_dir is not readable"
fi
state="$(state_path "$project")" || exit 5
if (( ask == 1 )); then
  python3 "$START" ask "$project" "$issue_id" "$state" "$glyph" "$os_tok" || exit "$?"
  exit 0
fi

# --- decide -------------------------------------------------------------------------
d="$(mktemp -d)" || exit 5
trap 'rm -rf "${d:?}"' EXIT

rc=0
timeout -k 2 "$(_left)" claude agents --json --all </dev/null \
  >"$d/agents.1.out" 2>"$d/agents.1.err" || rc=$?
answer="$(python3 "$START" decide "$d" "$project" "$n" "$issue_id" "$state" "$glyph" "$rc" \
  "$src" "$wt")" || exit "$?"
if [[ -n "$answer" ]]; then
  printf '%s\n' "$answer"
  exit 0
fi

# --- start, then confirm ----------------------------------------------------------
argv=()
mapfile -d '' argv < "$d/argv" || exit 5
(( ${#argv[@]} > 0 )) || exit 5
brc=0
( cd "$src" && exec timeout -k 2 "$(_left 45)" "${argv[@]}" ) </dev/null \
  >"$d/bg.out" 2>"$d/bg.err" || brc=$?

while :; do
  poll="more"
  (( secs - SECONDS <= 1 )) && poll="last"
  prc=0
  timeout -k 2 "$(_left)" claude agents --json --all </dev/null \
    >"$d/poll.out" 2>/dev/null || prc=$?
  answer="$(python3 "$START" confirm "$d" "$brc" "$prc" "$poll")" || exit "$?"
  if [[ -n "$answer" ]]; then
    printf '%s\n' "$answer"
    exit 0
  fi
  sleep 1
done
