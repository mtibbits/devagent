#!/usr/bin/env bash
# scripts/watchdog.sh — #932: the no-progress watchdog's two questions; #972: the
# kill record.
#
#   watchdog.sh check <project> <issue> [--transcript <path>] [--since <ISO time>] [--now <epoch>]
#   watchdog.sh heartbeat [--silent <window>]
#   watchdog.sh fire <project> <issue> --transcript <path> (--reason <text> | --reason-file <path>)
#
# `check` is a launcher's one-shot, stateless question about ONE unattended
# session: did it make progress within the no-progress limit? It kills nothing
# and writes nothing. `heartbeat` is the session's own explicit progress mark;
# `--silent <window>` (<N> or <N>m minutes, <N>s seconds) declares one gap of up
# to that long, ended by the next heartbeat.
#
#   0  ok
#   3  stalled no-progress limit=<L>s age=<A>s last=<source> at=<UTC time>[ silent-window=expired]
#   2  watchdog: usage: <message>
#   1  watchdog: error: <message>      cannot determine: never ok, never stalled
#
# Stdout carries exactly one line on exits 0 and 3 and nothing otherwise; every
# stderr line this script prints starts "watchdog: ".
#
# Progress is an mtime. The candidates, in the order that breaks a tie:
#   transcript           <path>, a file named <session id>.jsonl
#   subagent-transcript  the newest file under <path minus .jsonl>/
#   wrap, beat, dispatch, script
#                        this session's files under
#                        $(devagent_home)/state/watchdog/<session id>/
#   since                --since: the launch (or resume) time, for the seconds
#                        before the transcript exists
# The session is the one the transcript's name carries; CLAUDE_CODE_SESSION_ID
# is not read by `check`. Each candidate is allowed the limit; `beat` and a
# `wrap.<run>` are allowed max(limit, window) while their `.window` file holds
# seconds no greater than the silent-window maximum. A candidate more than 60 s
# ahead of now is not evidence and is dropped. `ok` when any candidate is within
# its allowance; otherwise `stalled`, naming the newest.
#
# --transcript absent (`check` only): the path is read from
# DEVAGENT_WATCHDOG_TRANSCRIPT (the flag wins). Either goes through `cygpath -u`
# where that exists, so a Windows launcher may pass C:\...\<id>.jsonl.
#
# `fire` (#972) is the launcher's kill record, run once after it has killed a
# stalled session: it marks the killed step [!] with a `Kind: watchdog` STUCK
# written by checklist-stuck.sh (its trust and quarantine guards apply; the body
# names the session, what it was waiting on and the leftovers, none removed) and
# appends one `stuck` line to the notifications file; with no STUCK written it
# logs the kill in ## Log instead. --transcript is required. It first ends
# the runs that the session registered for this issue (#973, "The sweep" there) and
# names each in STUCK; on Git Bash, what they left inside WSL (#974). It takes about
# 45 s at worst (the sweep, the settle, the
# question and notify locks, the rename retries); a launcher allows it at least
# 60 s. On every exit but 2, stdout is one line: the line's detail. The order,
# the formats and the run time are in spec §7.3, "The kill record (#972)".
#
# fire exits:
#   0   recorded: STUCK written, or this session's own STUCK kept (re-run); line appended
#   1   no issue dir or no checklist.md, its rows unreadable, the writer failed other
#       than by refusal, or an uncaptured failure the exit trap caught; line attempted
#   2   usage; nothing written
#   3   the line was not appended and no earlier step set a code; STUCK as written
#   4   recorded as for 0, but an entry survived the sweep, or the sweep failed
#   5   nothing to write: another STUCK (left as it is) or no row to mark; line attempted
#   9 10 11  the writer's host / try-later / quarantine refusal; line attempted
#
# This script opts out of the script-entry heartbeat (a launcher's poll is not
# the session's progress), prints through its own helpers, and calls no library
# function that can exit outside `$( )`. `check` and `heartbeat` read no devDoc
# path; `fire` reads the issue's and writes it only through the guarded
# checklist-stuck and checklist-log.

set -euo pipefail

_DEVAGENT_NO_ENTRY_BEAT=1

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/heartbeat.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/watchdog-limits.sh"

wd_usage() { echo "watchdog: usage: $*" >&2; exit 2; }
wd_error() { echo "watchdog: error: $*" >&2; exit 1; }
wd_warn()  { echo "watchdog: warning: $*" >&2; }

WD_SYNOPSIS_CHECK='watchdog.sh check <project> <issue> [--transcript <path>] [--since <ISO time>] [--now <epoch>]'
WD_SYNOPSIS_BEAT='watchdog.sh heartbeat [--silent <window>]'
WD_SYNOPSIS_FIRE='watchdog.sh fire <project> <issue> --transcript <path> (--reason <text> | --reason-file <path>) (about 45 s at worst, more if a trust check waits on the network; allow 60 s)'
WD_NAME_RE="$WATCHDOG_NAME_RE"
WD_NOW_RE='^[0-9]{1,12}$'
WD_FUTURE_SLACK=60
# The tie order: on equal times the earlier source is named.
WD_SOURCES="transcript subagent-transcript wrap beat dispatch script since"

# The candidates, as parallel arrays: time, allowance, source, and whether a
# valid silent window was read for it.
WD_TIME=() WD_ALLOW=() WD_SRC=() WD_WIN=()

wd_add() { WD_TIME+=("$1"); WD_ALLOW+=("$2"); WD_SRC+=("$3"); WD_WIN+=("${4:-0}"); }

# wd_rank <source> — sets WD_RANK to the source's place in the tie order.
wd_rank() {
  local s
  WD_RANK=0
  for s in $WD_SOURCES; do
    [[ "$s" != "$1" ]] || return 0
    WD_RANK=$((WD_RANK + 1))
  done
}

# wd_mtime <path> — sets WD_MTIME (epoch seconds); returns 1 when the file
# cannot be stat'ed.
wd_mtime() {
  WD_MTIME="$(stat -c %Y -- "$1" 2>/dev/null)" || { WD_MTIME=""; return 1; }
  WD_MTIME="${WD_MTIME//$'\r'/}"
  [[ "$WD_MTIME" =~ ^[0-9]+$ ]]
}

# wd_window <state file> <limit> <maximum> — sets WD_ALLOWANCE and WD_WINDOWED
# from <state file>.window. Only whole seconds in range and no greater than the
# maximum count; any other content, or no file, leaves the limit.
wd_window() {
  local w=""
  WD_ALLOWANCE="$2" WD_WINDOWED=0
  [[ -f "$1.window" ]] || return 0
  { IFS= read -r w < "$1.window"; } 2>/dev/null || true
  w="${w//$'\r'/}"
  watchdog_secs_ok "$w" || return 0
  (( 10#$w <= $3 )) || return 0
  WD_WINDOWED=1
  if (( 10#$w > $2 )); then WD_ALLOWANCE="$((10#$w))"; fi
  return 0
}

# wd_limit <key> <project> — sets WATCHDOG_LIMIT or exits 1: a malformed or
# unreadable limit is cannot-determine, never a default.
wd_limit() {
  local rc=0
  watchdog_limit "$1" "$2" || rc=$?
  case "$rc" in
    0) return 0 ;;
    2) wd_error "$1 in [${WATCHDOG_LIMIT_SRC}] is not whole seconds from 1 to ${WATCHDOG_SECS_MAX}: cannot determine progress (doctor names the value)" ;;
    *) wd_error "cannot read $1 from the config at $(config_path): cannot determine progress" ;;
  esac
}

# wd_project_table <project> — 0 when project.<project> is a table of the config.
# One read tells the three cases apart: a table (the reader's rc 1 and its "is a
# table" text), absent or a plain value (returns 1), and a config that cannot be
# read (returns 2). On 1 and 2, WD_TABLE_ERR names the case; on 2, WD_TABLE_OUT
# holds the reader's own message.
wd_project_table() {
  local out rc=0
  WD_TABLE_ERR="" WD_TABLE_OUT=""
  out="$(_config_toml get "$(config_path)" "project.${1}" 2>&1)" || rc=$?
  case "$rc" in
    1) [[ "$out" == *"is a table, not a value"* ]] && return 0
       WD_TABLE_ERR="project '$1' is not in the config at $(config_path)"
       return 1 ;;
    0) WD_TABLE_ERR="project '$1' is not a table in the config at $(config_path)"
       return 1 ;;
    *) WD_TABLE_ERR="cannot read the config at $(config_path)" WD_TABLE_OUT="$out"
       return 2 ;;
  esac
}

# wd_transcript <path> — WD_TRANSCRIPT: <path> through `cygpath -u` where that
# exists; WD_BASE: its file name; WD_STEM: the name without `.jsonl`. Returns 1
# when the name is not <session id>.jsonl, the id a UUID.
wd_transcript() {
  local converted=""
  WD_TRANSCRIPT="$1"
  if command -v cygpath >/dev/null 2>&1; then
    converted="$(cygpath -u -- "$1" 2>/dev/null)" || converted=""
    [[ -z "$converted" ]] || WD_TRANSCRIPT="$converted"
  fi
  WD_BASE="${WD_TRANSCRIPT##*/}" WD_STEM="${WD_BASE%.jsonl}"
  [[ "$WD_BASE" == *.jsonl && "$WD_STEM" =~ $HEARTBEAT_ID_RE ]]
}

cmd_check() {
  local project issue transcript="" since="" now=""
  local -a pos=()
  while (( $# )); do
    case "$1" in
      --transcript|--since|--now)
        (( $# >= 2 )) || wd_usage "$1 needs a value; $WD_SYNOPSIS_CHECK"
        [[ -n "$2" ]] || wd_usage "$1 needs a non-empty value; $WD_SYNOPSIS_CHECK"
        case "$1" in
          --transcript) transcript="$2" ;;
          --since)      since="$2" ;;
          --now)        now="$2" ;;
        esac
        shift 2 ;;
      --*) wd_usage "unknown option $1; $WD_SYNOPSIS_CHECK" ;;
      *)   pos+=("$1"); shift ;;
    esac
  done
  (( ${#pos[@]} == 2 )) || wd_usage "check takes <project> and <issue>; $WD_SYNOPSIS_CHECK"
  project="${pos[0]}" issue="${pos[1]}"
  [[ "$project" =~ $WD_NAME_RE ]] || wd_usage "<project> must match $WD_NAME_RE"
  [[ "$issue" =~ $WD_NAME_RE ]] || wd_usage "<issue> must match $WD_NAME_RE"
  if [[ -n "$now" ]]; then
    [[ "$now" =~ $WD_NOW_RE ]] || wd_usage "--now must be epoch seconds matching $WD_NOW_RE"
    now="$((10#$now))"
  else
    printf -v now '%(%s)T' -1
  fi

  # The transcript: the flag, else the variable; never both.
  [[ -n "$transcript" ]] || transcript="${DEVAGENT_WATCHDOG_TRANSCRIPT:-}"
  [[ -n "$transcript" ]] || wd_usage "no transcript: pass --transcript <path> or set DEVAGENT_WATCHDOG_TRANSCRIPT"
  wd_transcript "$transcript" \
    || wd_usage "the transcript must be a file named <session id>.jsonl, the id a UUID; got '$WD_BASE'"
  transcript="$WD_TRANSCRIPT"
  local stem="$WD_STEM"

  local since_epoch="" rc=0
  if [[ -n "$since" ]]; then
    watchdog_parse_since "$since" || rc=$?
    case "$rc" in
      0) since_epoch="$WATCHDOG_SINCE_EPOCH" ;;
      2) wd_usage "--since must be an ISO time with a zone, like 2026-11-20T18:35:00Z or 2026-11-20T19:35:00+01:00; got '$since'" ;;
      *) wd_error "python3 could not convert --since '$since': cannot determine progress" ;;
    esac
  fi

  rc=0
  wd_project_table "$project" || rc=$?
  case "$rc" in
    0) ;;
    1) wd_error "$WD_TABLE_ERR" ;;
    *) wd_error "$WD_TABLE_ERR: cannot determine progress" ;;
  esac

  local limit max
  wd_limit watchdog_no_progress_secs "$project"
  limit="$WATCHDOG_LIMIT"
  wd_limit watchdog_silent_max_secs ""
  max="$WATCHDOG_LIMIT"

  heartbeat_dir_for "$stem" || wd_error "cannot name the state directory for session $stem"
  local id="$HEARTBEAT_ID" dir="$HEARTBEAT_DIR"

  # A session dispatched for another issue is not the one being asked about. An
  # empty record (a writer between its truncate and its line) and a record of a
  # later version say nothing either way.
  if [[ -f "$dir/dispatch" ]]; then
    local d_ver="" d_project="" d_issue=""
    { read -r d_ver d_project d_issue _ < "$dir/dispatch"; } 2>/dev/null || true
    d_issue="${d_issue//$'\r'/}"
    if [[ "$d_ver" == v1 && -n "$d_project" && -n "$d_issue" ]] \
       && [[ "$d_project" != "$project" || "$d_issue" != "$issue" ]]; then
      wd_error "session $id was last dispatched for $d_project $d_issue, not $project $issue: cannot determine progress"
    fi
  fi

  # Candidates. The transcript first.
  if [[ -e "$transcript" ]]; then
    wd_mtime "$transcript" || wd_error "cannot stat the transcript $transcript: cannot determine progress"
    wd_add "$WD_MTIME" "$limit" transcript
  elif [[ -z "$since_epoch" ]]; then
    wd_error "no transcript at $transcript and no --since: cannot determine progress (pass --since <launch time> until the transcript exists)"
  fi

  # The newest file under the session's own transcript directory: subagents
  # write there while the parent's file stands still. A file that vanishes
  # between the listing and its stat is skipped; a listing that failed and
  # gave no time at all cannot tell progress from silence.
  local sub="${transcript%.jsonl}" t newest="" listing lrc
  if [[ -d "$sub" ]]; then
    lrc=0
    listing="$(find "$sub" -type f -printf '%T@\n' 2>/dev/null)" || lrc=$?
    while IFS= read -r t; do
      t="${t//$'\r'/}" t="${t%%.*}"
      [[ "$t" =~ ^[0-9]+$ ]] || continue
      if [[ -z "$newest" ]] || (( t > newest )); then newest="$t"; fi
    done <<<"$listing"
    if [[ -n "$newest" ]]; then
      wd_add "$newest" "$limit" subagent-transcript
    elif (( lrc != 0 )); then
      wd_error "cannot list $sub: cannot determine progress"
    fi
  fi

  # This session's state files, and no other session's. One stat for all.
  local f name line
  local -a files=()
  if [[ -d "$dir" ]]; then
    for f in "$dir"/wrap.* "$dir/beat" "$dir/dispatch" "$dir/script"; do
      [[ -f "$f" && "$f" != *.window ]] || continue
      files+=("$f")
    done
  fi
  if (( ${#files[@]} )); then
    local parsed=0
    lrc=0
    listing="$(stat -c '%Y %n' -- "${files[@]}" 2>/dev/null)" || lrc=$?
    while IFS= read -r line; do
      line="${line//$'\r'/}"
      t="${line%% *}" f="${line#* }"
      [[ "$t" =~ ^[0-9]+$ ]] || continue
      parsed=$((parsed + 1))
      name="${f##*/}"
      case "$name" in
        wrap.*|beat) wd_window "$f" "$limit" "$max"; wd_add "$t" "$WD_ALLOWANCE" "${name%%.*}" "$WD_WINDOWED" ;;
        *)           wd_add "$t" "$limit" "$name" ;;
      esac
    done <<<"$listing"
    (( parsed > 0 || lrc == 0 )) || wd_error "cannot stat the state files in $dir: cannot determine progress"
  fi

  [[ -z "$since_epoch" ]] || wd_add "$since_epoch" "$limit" since

  # Judge. A time more than the slack ahead of now is dropped.
  local i kept=0 best=-1 best_rank=0
  for i in "${!WD_TIME[@]}"; do
    t="${WD_TIME[$i]}"
    (( t <= now + WD_FUTURE_SLACK )) || continue
    kept=$((kept + 1))
    if (( now - t <= WD_ALLOW[i] )); then
      echo ok
      exit 0
    fi
    wd_rank "${WD_SRC[$i]}"
    if (( best < 0 )) || (( t > WD_TIME[best] )) \
       || { (( t == WD_TIME[best] )) && (( WD_RANK < best_rank )); }; then
      best="$i" best_rank="$WD_RANK"
    fi
  done
  (( kept > 0 )) || wd_error "every progress time for session $id is more than ${WD_FUTURE_SLACK} s ahead of now ($now): cannot determine progress"

  local at tail=""
  TZ=UTC0 printf -v at '%(%Y-%m-%dT%H:%M:%SZ)T' "${WD_TIME[$best]}"
  (( WD_WIN[best] == 0 )) || tail=" silent-window=expired"
  echo "stalled no-progress limit=${limit}s age=$((now - WD_TIME[best]))s last=${WD_SRC[$best]} at=${at}${tail}"
  exit 3
}

cmd_heartbeat() {
  local silent="" have_silent=0 rc=0
  while (( $# )); do
    case "$1" in
      --silent)
        (( $# >= 2 )) || wd_usage "--silent needs a window; $WD_SYNOPSIS_BEAT"
        [[ -n "$2" ]] || wd_usage "--silent needs a non-empty window; $WD_SYNOPSIS_BEAT"
        silent="$2" have_silent=1
        shift 2 ;;
      *) wd_usage "unknown argument $1; $WD_SYNOPSIS_BEAT" ;;
    esac
  done

  # The window is judged before anything is written, marker or not.
  if (( have_silent )); then
    # A heartbeat never fails a run over the config.
    watchdog_window_or_shipped "$silent" || rc=$?
    [[ -z "$WATCHDOG_WINDOW_NOTE" ]] || wd_warn "$WATCHDOG_WINDOW_NOTE"
    (( rc == 0 )) || wd_usage "$WATCHDOG_WINDOW_ERR"
    # The window first: a check between the two writes sees an old beat with a
    # window, never a fresh beat the window has not reached.
    heartbeat_note beat.window "$WATCHDOG_WINDOW_SECS"
    heartbeat_touch beat
  else
    heartbeat_touch beat
    heartbeat_drop beat.window
  fi
  echo ok
  exit 0
}

# ---- fire (#972) ---------------------------------------------------------------
# The kill record. Globals, not locals: the EXIT trap reads them after cmd_fire.
FIRE_STAGE="" FIRE_CODE="" FIRE_HEAD="" FIRE_LOG_HEAD="" FIRE_STEP="" FIRE_BODY="" FIRE_ERR=""
FIRE_LINE_DONE=0 FIRE_ID="" FIRE_PROJECT="" FIRE_ISSUE=""
FIRE_REASON="(reason not recorded: interrupted)"
FIRE_PROBLEMS=()
# Leftovers (Task 4): what the killed session may have left, named and never
# touched. A changed log size within WD_FIRE_SETTLE seconds is a run still writing.
WD_FIRE_SETTLE=3
FIRE_LEFT=() FIRE_LOCKS_SEEN=()
# The sweep (#973): its raw `entry` records, the `not swept:` rows, the count of
# this session's runs for other issues, the detail's swept part, and whether
# something survived. FIRE_SW_QUIET holds the runs whose logs are not leftovers,
# FIRE_SW_OPEN those whose wrapper still runs.
FIRE_SW_ENTRIES=() FIRE_SW_INVALID=() FIRE_SW_OTHER=0 FIRE_SW_TIMEOUT=0
FIRE_SWEPT="" FIRE_SURVIVOR=0
declare -A FIRE_SW_QUIET=() FIRE_SW_OPEN=()
declare -A FIRE_SW_N=([killed]=0 [gone]=0 [reused]=0 [survived]=0 [not-started]=0)
# #974, on Git Bash: the raw `wsl` records, their counts, and each run's `wslproc`
# rows as STUCK shows them.
FIRE_SW_WSL=()
declare -A FIRE_WSL_N=([killed]=0 [gone]=0 [survived]=0) FIRE_WSL_ROWS=()

# wd_native <path> — the native form a Windows reader takes (`cygpath -m`) where
# cygpath exists, else the path unchanged.
wd_native() {
  local p=""
  if command -v cygpath >/dev/null 2>&1; then p="$(cygpath -m -- "$1" 2>/dev/null)" || p=""; fi
  printf '%s\n' "${p:-$1}"
}

# wd_usage_relay <message> <child stderr> — fire's usage line, then the child's
# own stderr, raw; exit 2.
wd_usage_relay() {
  echo "watchdog: usage: $1" >&2
  [[ -z "$2" ]] || printf '%s\n' "$2" >&2
  exit 2
}

# _fire_session_of <STUCK> — the first body line (the one after the header's
# blank line), CR stripped.
_fire_session_of() {
  awk '{ sub(/\r$/, "") } body { print; exit } /^[ \t]*$/ { body = 1 }' "$1" 2>/dev/null || true
}

# _fire_own <issue-dir> <kind> — 0 when its STUCK, of <kind> (stuck_kind), is this
# session's watchdog STUCK.
_fire_own() {
  local first
  [[ "$2" == watchdog ]] || return 1
  first="$(_fire_session_of "$1/STUCK")"
  [[ "$first" =~ ^Session:[[:space:]]+([^[:space:]]+)[[:space:]]*$ ]] || return 1
  [[ "${BASH_REMATCH[1],,}" == "$FIRE_ID" ]]
}

# _fire_another <kind> <STUCK> — exit 5's heads: another STUCK, left as it is. The
# kind is that file's own text, so one outside checklist-stuck.sh's --kind form reads
# `unknown`: it must not forge the detail's `; `-separated fields or the ## Log line.
_fire_another() {
  local k="$1"
  [[ "$k" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || k=unknown
  FIRE_CODE=5 FIRE_HEAD="no STUCK: another STUCK at $(wd_native "$2") (kind $k)"
  FIRE_LOG_HEAD="no STUCK: another STUCK (kind $k)"
}

# _fire_refused <code> — 0 when <code> is the writer's host, try-later or
# quarantine refusal. Looked up only for a failed writer: each lookup forks.
_fire_refused() {
  local c_host c_try c_quar
  c_host="$(trust_exit_code host)" || c_host=9
  c_try="$(trust_exit_code try-later)" || c_try=10
  c_quar="$(trust_exit_code quarantine-refused)" || c_quar=11
  [[ "$1" == "$c_host" || "$1" == "$c_try" || "$1" == "$c_quar" ]]
}

# _fire_waiting <tool> <where> — one `Waiting on:` body line.
_fire_waiting() {
  local what="a permission prompt or a call that never returned"
  [[ "$1" != AskUserQuestion ]] || what="an unanswered AskUserQuestion"
  printf 'Waiting on:  %s in %s: %s\n' "$1" "$2" "$what"
}

# _fire_active_row <checklist> <N> — "<glyph> <name>" of row N in the active
# revision block (the block checklist_current_step reads); 1 when absent.
_fire_active_row() {
  local file="$1" want="$2" start line ln=0
  start="$(_checklist_active_start "$file")"
  while IFS= read -r line; do
    ln=$((ln + 1))
    (( ln > start )) || continue
    # shellcheck disable=SC2154  # set by checklist.sh, which cmd_fire sources
    if [[ "$line" =~ $_checklist_line_re && "${BASH_REMATCH[2]}" == "$want" ]]; then
      printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[3]}"
      return 0
    fi
  done < "$file"
  return 1
}

# _fire_child <stage> <command...> — run a child with its stderr held in FIRE_ERR,
# then relay that stderr raw after fire's own line naming the stage. Returns the
# child's status. Without FIRE_ERR (its mktemp failed) the stderr passes through.
_fire_child() {
  local stage="$1" rc=0
  shift
  if [[ -z "$FIRE_ERR" ]]; then
    "$@" || rc=$?
    return "$rc"
  fi
  "$@" 2> "$FIRE_ERR" || rc=$?
  if [[ -s "$FIRE_ERR" ]]; then
    printf 'watchdog: fire: stage %s, exit %s; its stderr follows\n' "$stage" "$rc" >&2
    cat -- "$FIRE_ERR" >&2 || true
  fi
  return "$rc"
}

# _fire_line — the one `stuck` line: append it, then print the detail on stdout.
# Append first: the line is the durable record, stdout may be gone (a dead
# launcher). Returns the appender's status; a failed print changes nothing.
_fire_line() {
  local detail p rc=0
  local -a f
  FIRE_LINE_DONE=1
  detail="$FIRE_HEAD; session $FIRE_ID; $FIRE_REASON"
  for p in "${FIRE_PROBLEMS[@]}"; do detail+="; $p"; done
  detail="${detail//[[:cntrl:]]/ }"
  f=(event=stuck "project=$FIRE_PROJECT" "issue=$FIRE_ISSUE")
  [[ -z "$FIRE_STEP" ]] || f+=("step=$FIRE_STEP")
  f+=("detail=$detail")
  notify_append "${f[@]}" || rc=$?
  printf '%s\n' "$detail" 2>/dev/null || true
  return "$rc"
}

# _fire_exit — fire's only EXIT trap: remove the body temp and, when the line was
# not attempted (an uncaptured failure), attempt it naming the stage.
# shellcheck disable=SC2329  # invoked as the EXIT trap
_fire_exit() {
  local rc=$? lrc=0
  set +e
  trap - EXIT
  [[ -z "$FIRE_BODY" ]] || rm -f -- "$FIRE_BODY"
  [[ -z "$FIRE_ERR" ]] || rm -f -- "$FIRE_ERR"
  (( FIRE_LINE_DONE )) && exit "$rc"
  FIRE_PROBLEMS+=("interrupted at ${FIRE_STAGE:-start} (status $rc)")
  [[ -n "$FIRE_HEAD" ]] || FIRE_HEAD="no STUCK: interrupted"
  _fire_line || lrc=$?
  if (( lrc != 0 )); then exit "${FIRE_CODE:-3}"; fi
  exit "${FIRE_CODE:-1}"
}

# _fire_left <text> — one leftover line, control characters shown as `?`.
_fire_left() { FIRE_LEFT+=("${1//[[:cntrl:]]/?}"); }

# _fire_lock <tree> <label> — name <tree>'s index lock when it exists. A tree that
# is missing or not a repo is skipped; a lock already named is not named again.
_fire_lock() {
  local lock seen
  lock="$(devdoc_git_ro -C "$1" rev-parse --path-format=absolute --git-path index.lock 2>/dev/null)" || return 0
  lock="${lock%$'\r'}"
  [[ -n "$lock" && ( -e "$lock" || -L "$lock" ) ]] || return 0
  for seen in ${FIRE_LOCKS_SEEN[@]+"${FIRE_LOCKS_SEEN[@]}"}; do
    [[ "$seen" != "$lock" ]] || return 0
  done
  FIRE_LOCKS_SEEN+=("$lock")
  _fire_left "- index lock: $(wd_native "$lock") ($2)"
}

# _fire_tree_locks <project> <issue> — _fire_lock the issue's recorded
# worktree_path ("worktree") and spike_worktree_path ("spike worktree"), read by
# state_issue_get's rule (a [context.<issue>] value wins, even empty; else the
# top-level key while <issue> is the active issue; else empty), in ONE parse of
# the state file (get-many): state_issue_get forks this large shell several times
# per key, seconds apiece on Git Bash. Records are split by mapfile and parameter
# expansion, never an IFS read (register Issue-782). Returns 1, naming no lock,
# when the state cannot be read (state_issue_get's die or its unparseable-file exit).
_fire_tree_locks() {
  local f out rec key val label
  local -a recs=()
  local -A got=()
  _state_issue_id_ok "$2" || return 1
  f="$(state_path "$1")" || return 1
  [[ -f "$f" ]] || return 0
  out="$(_state_toml get-many "$f" "context.$2.worktree_path" "context.$2.spike_worktree_path" \
    active_issue worktree_path spike_worktree_path 2>/dev/null)" || return 1
  [[ -z "$out" ]] || mapfile -t recs <<<"$out"
  for rec in ${recs[@]+"${recs[@]}"}; do
    [[ "${rec%%$'\t'*}" == 0 ]] || continue
    rec="${rec#*$'\t'}"
    got["${rec%%$'\t'*}"]="${rec#*$'\t'}"
  done
  for key in worktree_path spike_worktree_path; do
    if [[ -n "${got[context.$2.$key]+set}" ]]; then
      val="${got[context.$2.$key]}"
    elif [[ "${got[active_issue]-}" == "$2" ]]; then
      val="${got[$key]-}"
    else
      val=""
    fi
    case "$val" in
      ''|'""'|null) ;;
      *) label="${key%_path}"; _fire_lock "$val" "${label//_/ }" ;;
    esac
  done
}

# _fire_logs_look — "<size> <path>" for each of this session's wrapped-run logs
# (`$HEARTBEAT_LOG_DIR/<id>.*`), one per line; a name with a control character is
# skipped (one line per log). Empty when there are none.
_fire_logs_look() {
  local f
  local -a logs=()
  for f in "$HEARTBEAT_LOG_DIR/$FIRE_ID".*; do
    if [[ -f "$f" && "$f" != *[[:cntrl:]]* ]]; then logs+=("$f"); fi
  done
  (( ${#logs[@]} )) || return 0
  stat -c '%s %n' -- "${logs[@]}" 2>/dev/null || true
}

# _fire_sweep <heartbeat dir> — end the runs that this session registered for this
# project and issue (scripts/lib/_longrun_sweep.py: only a process that lists the
# token of a valid entry is signalled) and add what came of it to the detail. The
# detail and ## Log get counts and PIDs, never a command.
_fire_sweep() {
  local out="" rc=0 line rest text distro
  local -a lines=() pids=() left=()
  local -A noroot=()
  out="$(_fire_child sweep runs_sweep fire "$1" "$FIRE_ID" "$FIRE_PROJECT" "$FIRE_ISSUE" < /dev/null)" || rc=$?
  [[ -z "$out" ]] || mapfile -t lines <<<"$out"
  for line in ${lines[@]+"${lines[@]}"}; do
    rest="${line#*$'\t'}"
    case "$line" in
      entry$'\t'*)
        FIRE_SW_ENTRIES+=("$rest")
        _fire_sw_split "$rest"
        FIRE_SW_N[$SW_OUTCOME]=$(( ${FIRE_SW_N[$SW_OUTCOME]} + 1 ))
        if [[ "$SW_OUTCOME" == survived ]]; then
          IFS=, read -r -a left <<<"$SW_LEFT"
          pids+=("${left[@]}")
        fi ;;
      wsl$'\t'*)
        FIRE_SW_WSL+=("$rest")
        _fire_wsl_split "$rest"
        FIRE_WSL_N[$WP_OUTCOME]=$(( ${FIRE_WSL_N[$WP_OUTCOME]} + 1 ))
        if [[ "$WP_LEFT" != - ]]; then
          IFS=, read -r -a left <<<"$WP_LEFT"
          pids+=("${left[@]}")
        fi
        text=",$WP_NOTES,"
        while [[ "$text" == *,noroot=* ]]; do
          text="${text#*,noroot=}" distro="${text%%,*}"
          noroot["$distro"]=1
        done ;;
      wslproc$'\t'*)
        text="${rest#*$'\t'}"
        FIRE_WSL_ROWS["${rest%%$'\t'*}"]+="$text"$'\n' ;;
      invalid$'\t'*) FIRE_SW_INVALID+=("- not swept: ${rest%%$'\t'*}: ${rest#*$'\t'}") ;;
      other$'\t'*) [[ ! "$rest" =~ ^[0-9]+$ ]] || FIRE_SW_OTHER="$rest" ;;
      timeout) FIRE_SW_TIMEOUT=1 ;;
    esac
  done
  if (( ${#FIRE_SW_ENTRIES[@]} )); then
    FIRE_SWEPT="swept ${FIRE_SW_N[killed]} killed, ${FIRE_SW_N[gone]} gone, ${FIRE_SW_N[reused]} reused, ${FIRE_SW_N[survived]} survived"
    if (( ${#pids[@]} )); then
      _fire_ten "${pids[@]}"
      FIRE_SWEPT+=" (pids $FIRE_TEN)"
    fi
    (( ! ${FIRE_SW_N[not-started]} )) || FIRE_SWEPT+=", ${FIRE_SW_N[not-started]} not started"
    (( ! FIRE_SW_TIMEOUT )) || FIRE_SWEPT+=", out of time"
    FIRE_PROBLEMS+=("$FIRE_SWEPT")
  fi
  if (( ${#FIRE_SW_WSL[@]} )); then
    text="wsl ${FIRE_WSL_N[killed]} killed, ${FIRE_WSL_N[gone]} gone, ${FIRE_WSL_N[survived]} survived"
    if (( ${#pids[@]} )); then
      _fire_ten "${pids[@]}"
      text+=" ($FIRE_TEN)"
    fi
    (( ! ${#noroot[@]} )) || text+=", no root in ${#noroot[@]}"
    (( ! FIRE_SW_TIMEOUT )) || text+=", out of time"
    FIRE_PROBLEMS+=("$text")
    FIRE_SWEPT+="${FIRE_SWEPT:+; }$text"
  fi
  (( ! ${#FIRE_SW_INVALID[@]} )) || FIRE_PROBLEMS+=("sweep: ${#FIRE_SW_INVALID[@]} invalid")
  (( ! FIRE_SW_OTHER )) || FIRE_PROBLEMS+=("sweep: $FIRE_SW_OTHER of other issues")
  if (( rc )); then
    FIRE_PROBLEMS+=("sweep failed (exit $rc)")
    FIRE_SWEPT+="${FIRE_SWEPT:+; }sweep failed (exit $rc)"
  fi
  if (( ${FIRE_SW_N[survived]} || ${FIRE_WSL_N[survived]} || rc )); then FIRE_SURVIVOR=1; fi
}

# _fire_ten <word>... — sets FIRE_TEN: the first ten, by commas, and how many more.
_fire_ten() {
  local IFS=,
  FIRE_TEN="${*:1:10}"
  (( $# <= 10 )) || FIRE_TEN+=",+$(( $# - 10 ))"
}

# _fire_wsl_split <record> — a `wsl` record's fields, as _fire_sw_split.
_fire_wsl_split() {
  local rec="$1" name
  for name in WP_OUTCOME WP_RUN WP_WRAP WP_WPID WP_WSTART WP_PROC WP_PID WP_START WP_LEFT WP_NOTES; do
    printf -v "$name" '%s' "${rec%%$'\t'*}"
    rec="${rec#*$'\t'}"
  done
  WP_CMD="$rec"
  [[ -n "${FIRE_WSL_N[$WP_OUTCOME]+set}" ]] || WP_OUTCOME=survived
}

# _fire_wsl_note <note> — sets WP_NOTE to a scan note in words.
_fire_wsl_note() {
  local v="${1#*=}"
  case "$1" in
    no-wsl)             WP_NOTE="WSL was not installed when it started" ;;
    list-failed)        WP_NOTE="the listing failed" ;;
    list-timeout)       WP_NOTE="the listing timed out" ;;
    list-unparseable)   WP_NOTE="the listing could not be read" ;;
    bad-name)           WP_NOTE="a listed name is not a distro name" ;;
    failed=*)           WP_NOTE="scan failed in $v (it needs python3 and timeout there; watchdog_wsl_exclude leaves a distro out)" ;;
    noroot=*)           WP_NOTE="scan ran without root in $v" ;;
    late=*)             WP_NOTE="$v was not reached in time" ;;
    excluded=*)         WP_NOTE="$v excluded, not scanned" ;;
    exclude-unreadable) WP_NOTE="the exclusion list could not be read" ;;
    *)                  WP_NOTE="$1" ;;
  esac
}

# _fire_wsl_body — STUCK's account of the runs' WSL parts (#974).
_fire_wsl_body() {
  local rec text note row distro start state comm
  local -a notes=() rows=()
  printf 'WSL parts:   %s: %s killed, %s already gone, %s survived\n' \
    "${#FIRE_SW_WSL[@]}" "${FIRE_WSL_N[killed]}" "${FIRE_WSL_N[gone]}" "${FIRE_WSL_N[survived]}"
  for rec in "${FIRE_SW_WSL[@]}"; do
    _fire_wsl_split "$rec"
    text="${WP_OUTCOME/#gone/already gone}"
    text="- WSL part $text: wrapper pid $WP_WPID start $WP_WSTART, command pid $WP_PID start $WP_START cmd $WP_CMD"
    if [[ "$WP_LEFT" != - ]]; then
      IFS=, read -r -a rows <<<"$WP_LEFT"
      _fire_ten "${rows[@]}"
      text+="; still running $FIRE_TEN"
    fi
    [[ "$WP_PROC" != live ]] || text+="; its Windows process is still running and is not swept"
    [[ "$WP_WRAP" != live ]] || text+="; its wrapper is still running"
    notes=()
    [[ "$WP_NOTES" == - ]] || IFS=, read -r -a notes <<<"$WP_NOTES"
    for note in ${notes[@]+"${notes[@]}"}; do
      _fire_wsl_note "$note"
      text+="; $WP_NOTE"
    done
    printf '%s\n' "$text"
    rows=()
    [[ -z "${FIRE_WSL_ROWS["$WP_RUN"]-}" ]] || mapfile -t rows <<<"${FIRE_WSL_ROWS["$WP_RUN"]%$'\n'}"
    for row in ${rows[@]+"${rows[@]:0:10}"}; do
      IFS=$'\t' read -r distro start state comm <<<"$row"
      printf '  - %s start %s %s %s\n' "$distro" "$start" "$comm" "$state"
    done
    (( ${#rows[@]} <= 10 )) || printf '  - %s more\n' "$(( ${#rows[@]} - 10 ))"
  done
}

# _fire_sw_split <record> — sets SW_OUTCOME, SW_RUN, SW_WPID, SW_WSTART, SW_PID,
# SW_START, SW_LEFT and SW_CMD; an outcome it does not know is a survivor. By
# parameter expansion: an IFS read would merge empty fields (register Issue-782).
_fire_sw_split() {
  local rec="$1" name
  for name in SW_OUTCOME SW_RUN SW_WPID SW_WSTART SW_PID SW_START SW_LEFT; do
    printf -v "$name" '%s' "${rec%%$'\t'*}"
    rec="${rec#*$'\t'}"
  done
  SW_CMD="$rec"
  [[ -n "${FIRE_SW_N[$SW_OUTCOME]+set}" ]] || SW_OUTCOME=survived
}

# _fire_sw_logs — at the second look at the logs: a survivor's log is not named
# again as a leftover, nor is that of an ended run whose wrapper is gone. When
# the wrapper still runs, something with no token holds its streams: that run is
# open, and its log is judged like any other.
_fire_sw_logs() {
  local rec
  for rec in ${FIRE_SW_ENTRIES[@]+"${FIRE_SW_ENTRIES[@]}"}; do
    _fire_sw_split "$rec"
    case "$SW_OUTCOME" in
      survived) FIRE_SW_QUIET["$SW_RUN"]=1 ;;
      killed|gone|reused)
        if runs_live "$SW_WPID" "$SW_WSTART"; then
          FIRE_SW_OPEN["$SW_RUN"]=1
        else
          FIRE_SW_QUIET["$SW_RUN"]=1
        fi ;;
    esac
  done
}

# _fire_sw_body — STUCK's account of the sweep; nothing when no record came back.
_fire_sw_body() {
  local rec head
  local -A label=([killed]=killed [gone]="already gone" [reused]="PID reused and left alone"
                  [survived]=survived [not-started]="not started")
  local -a rows=()
  (( ${#FIRE_SW_ENTRIES[@]} || ${#FIRE_SW_WSL[@]} || ${#FIRE_SW_INVALID[@]} || FIRE_SW_OTHER )) || return 0
  for rec in ${FIRE_SW_ENTRIES[@]+"${FIRE_SW_ENTRIES[@]}"}; do
    _fire_sw_split "$rec"
    rec="- ${label[$SW_OUTCOME]}: pid $SW_PID start $SW_START"
    [[ "$SW_OUTCOME" != survived ]] || rec+=" still running $SW_LEFT"
    rec+=" cmd $SW_CMD"
    [[ -z "${FIRE_SW_OPEN[$SW_RUN]+set}" ]] || rec+="; its wrapper is still running"
    rows+=("$rec")
  done
  head="Swept runs:  ${#rows[@]}: ${FIRE_SW_N[killed]} killed, ${FIRE_SW_N[gone]} already gone, ${FIRE_SW_N[reused]} PID reused and left alone, ${FIRE_SW_N[survived]} survived"
  (( ! ${FIRE_SW_N[not-started]} )) || head+=", ${FIRE_SW_N[not-started]} not started"
  (( ! FIRE_SW_TIMEOUT )) || head+="; the sweep ran out of time"
  if (( ! ${#FIRE_SW_WSL[@]} || ${#rows[@]} )); then printf '%s\n' "$head" ${rows[@]+"${rows[@]}"}; fi
  (( ! ${#FIRE_SW_WSL[@]} )) || _fire_wsl_body
  (( ! ${#FIRE_SW_INVALID[@]} )) || printf '%s\n' "${FIRE_SW_INVALID[@]}"
  (( ! FIRE_SW_OTHER )) || printf 'Other runs:  %s of this session for other issues, not swept\n' "$FIRE_SW_OTHER"
}

# _fire_settle <start, in microseconds, or empty> — sleep until WD_FIRE_SETTLE
# seconds have passed since <start>; the whole window when the clock is unknown.
_fire_settle() {
  local now left
  if [[ -n "$1" && -n "${EPOCHREALTIME:-}" ]]; then
    now="${EPOCHREALTIME//[!0-9]/}"
    left=$(( WD_FIRE_SETTLE * 1000000 - (now - $1) ))
    (( left > 0 )) || return 0
    sleep "$(( left / 1000000 )).$(printf '%06d' "$(( left % 1000000 ))")"
  else
    sleep "$WD_FIRE_SETTLE"
  fi
}

cmd_fire() {
  local lib
  for lib in io checklist state notify refusals devdoc-repo runs; do
    # shellcheck source=/dev/null
    source "$PLUGIN_ROOT/scripts/lib/$lib.sh"
  done
  DEVAGENT_GIT="${DEVAGENT_GIT:-git}"
  # No child counts as the killed session's progress, whatever the env carries.
  export _DEVAGENT_NO_ENTRY_BEAT=1

  # ---- 1. usage: nothing is written before the checks pass -----------------
  local project issue transcript="" reason="" rfile="" n_tr=0 n_r=0 n_rf=0 rc=0 err
  local -a pos=()
  while (( $# )); do
    case "$1" in
      --transcript|--reason|--reason-file)
        (( $# >= 2 )) || wd_usage "$1 needs a value; $WD_SYNOPSIS_FIRE"
        [[ -n "$2" ]] || wd_usage "$1 needs a non-empty value; $WD_SYNOPSIS_FIRE"
        # A reason of only spaces and control characters cleans to nothing.
        [[ "$1" != --reason || "$2" =~ [^[:space:][:cntrl:]] ]] \
          || wd_usage "--reason needs a non-blank value; $WD_SYNOPSIS_FIRE"
        case "$1" in
          --transcript)  n_tr=$((n_tr + 1)) transcript="$2" ;;
          --reason)      n_r=$((n_r + 1)) reason="$2" ;;
          --reason-file) n_rf=$((n_rf + 1)) rfile="$2" ;;
        esac
        shift 2 ;;
      --*) wd_usage "unknown option $1; $WD_SYNOPSIS_FIRE" ;;
      *)   pos+=("$1"); shift ;;
    esac
  done
  (( ${#pos[@]} == 2 )) || wd_usage "fire takes <project> and <issue>; $WD_SYNOPSIS_FIRE"
  (( n_tr == 1 )) || wd_usage "fire takes --transcript <path> exactly once; $WD_SYNOPSIS_FIRE"
  (( n_r + n_rf == 1 )) || wd_usage "fire takes exactly one of --reason <text> and --reason-file <path>, once; $WD_SYNOPSIS_FIRE"
  project="${pos[0]}" issue="${pos[1]}"
  [[ "$project" =~ $WD_NAME_RE ]] || wd_usage "<project> must match $WD_NAME_RE"
  [[ "$issue" =~ $WD_NAME_RE ]] || wd_usage "<issue> must match $WD_NAME_RE"
  wd_transcript "$transcript" \
    || wd_usage "the transcript must be a file named <session id>.jsonl, the id a UUID"
  transcript="$WD_TRANSCRIPT"
  local stem="$WD_STEM"
  wd_project_table "$project" || wd_usage_relay "$WD_TABLE_ERR" "$WD_TABLE_OUT"
  # The fields the line will carry, with a fixed detail: the raw reason never
  # reaches the check, and a null step or question is an absent key.
  err="$(notify_check event=stuck "project=$project" "issue=$issue" detail=pending 2>&1)" || rc=$?
  case "$rc" in
    0) ;;
    2) wd_usage_relay "the notifications file refuses project '$project' or issue '$issue'" "$err" ;;
    *) FIRE_PROBLEMS+=("notify check could not run (exit $rc)")
       if [[ -n "$err" ]]; then
         printf 'watchdog: fire: stage usage, exit %s; its stderr follows\n' "$rc" >&2
         printf '%s\n' "$err" >&2
       fi ;;
  esac

  FIRE_ID="${stem,,}" FIRE_PROJECT="$project" FIRE_ISSUE="$issue"
  # A launcher that dies while fire runs leaves stdout or stderr a broken pipe.
  # SIGPIPE would end fire through the EXIT trap and lose or mislabel the line;
  # caught by a no-op, a write to it fails with EPIPE instead. Caught, not
  # ignored ('' would pass SIG_IGN on to every child, which then cannot reset it
  # and whose own `| head` pipes would fail with write errors).
  trap ':' PIPE
  trap _fire_exit EXIT
  # The children's stderr is held here and relayed after fire's stage line.
  FIRE_ERR="$(mktemp "${TMPDIR:-/tmp}/watchdog-fire-err.XXXXXX" 2>/dev/null)" || FIRE_ERR=""

  # ---- 2. gather: reads only, every exit code captured ----------------------
  FIRE_STAGE=gather
  local idir="" ck="" stuck=""
  rc=0
  idir="$(issue_dir_for "$project" "$issue")" || rc=$?
  if (( rc != 0 )) || [[ -z "$idir" ]]; then
    FIRE_CODE=1 FIRE_HEAD="no STUCK: no checklist: issue directory not resolved"
    FIRE_PROBLEMS+=("issue_dir_for failed (exit $rc)")
    idir=""
  else
    ck="$idir/checklist.md" stuck="$idir/STUCK"
  fi

  local hbdir=""
  if heartbeat_dir_for "$stem"; then hbdir="$HEARTBEAT_DIR"; fi

  FIRE_STAGE=check
  local chk_out="" chk_rc=0 progress
  chk_out="$(_fire_child check bash "$PLUGIN_ROOT/scripts/watchdog.sh" check "$project" "$issue" --transcript "$transcript")" || chk_rc=$?
  if [[ "$chk_rc" == 3 && "$chk_out" =~ limit=([0-9]+)s\ age=[0-9]+s\ last=([a-z-]+)\ at=([^ ]+) ]]; then
    progress="no progress within limit=${BASH_REMATCH[1]}s, last=${BASH_REMATCH[2]} at=${BASH_REMATCH[3]}"
    [[ -n "$hbdir" && -d "$hbdir" ]] || progress+=", no heartbeat directory"
  elif [[ "$chk_rc" == 0 ]]; then
    progress="check answers ok now (a source moved after the kill)"
  else
    progress="progress unknown (check exit $chk_rc)"
    FIRE_PROBLEMS+=("progress unknown")
  fi

  # The sweep (#973), after `check`: a run that prints as it is ended would move a
  # progress source. It runs whatever FIRE_CODE is. On Git Bash it reaches the runs'
  # processes inside WSL only (#974).
  if [[ -n "$hbdir" ]] && runs_host && runs_any "$hbdir"; then
    FIRE_STAGE=sweep
    _fire_sweep "$hbdir"
  fi

  # The first look at this session's wrapped-run logs, once the sweep is over; the
  # second comes at the leftovers stage, WD_FIRE_SETTLE seconds after this one.
  FIRE_STAGE=logs
  local logs_ok=0 look1="" t0=""
  if heartbeat_log_dir; then
    logs_ok=1
    look1="$(_fire_logs_look)" || look1=""
    t0="${EPOCHREALTIME:-}" t0="${t0//[!0-9]/}"
  fi

  FIRE_STAGE=dispatch
  local dv="" dp="" di="" dn="" dname="" d_bad=0
  if [[ -n "$hbdir" && ( -e "$hbdir/dispatch" || -L "$hbdir/dispatch" ) ]]; then
    { read -r dv dp di dn dname _ < "$hbdir/dispatch"; } 2>/dev/null || [[ -n "$dv" ]] \
      || { d_bad=1; FIRE_PROBLEMS+=("heartbeat unreadable"); }
    dv="${dv//[[:cntrl:]]/}"
    # A v1 record's tokens reach the Reason (which ## Log keeps) and the detail, so
    # one outside its form makes the record unreadable, never text in the line.
    if [[ "$dv" == v1 ]] && ! [[ "$dp" =~ $WD_NAME_RE && "$di" =~ $WD_NAME_RE \
         && "$dn" =~ ^[0-9]{1,4}$ && "$dname" =~ ^[A-Za-z][A-Za-z0-9_-]{0,63}$ ]]; then
      dp="" di="" dn="" dname="" d_bad=1
    fi
  fi

  FIRE_STAGE=helper
  local hout="" hrc=0 hpy tr_n line seen_reason=0 rest
  local w_tool="" w_sub="" w_sub_tool="" tr_note=""
  hpy="$(wd_native "$PLUGIN_ROOT/scripts/lib/_watchdog_fire.py")"
  tr_n="$(wd_native "$transcript")"
  if [[ -n "$rfile" ]]; then
    hout="$(_fire_child helper env MSYS_NO_PATHCONV=1 python3 -X utf8 "$hpy" "$tr_n" --reason-file "$(wd_native "$rfile")" < /dev/null)" || hrc=$?
  else
    hout="$(printf '%s' "$reason" | _fire_child helper env MSYS_NO_PATHCONV=1 python3 -X utf8 "$hpy" "$tr_n")" || hrc=$?
  fi
  while IFS= read -r line; do
    case "$line" in
      'reason '*) (( seen_reason )) || FIRE_REASON="${line#reason }"; seen_reason=1 ;;
      'waiting transcript '*) w_tool="${line#waiting transcript }" ;;
      'waiting subagent:'*) rest="${line#waiting subagent:}"; w_sub="${rest%% *}" w_sub_tool="${rest#* }" ;;
      'note transcript missing '*) tr_note="missing at ${line#note transcript missing }"
                                   FIRE_PROBLEMS+=("transcript missing") ;;
      'note transcript unreadable') tr_note="unreadable"; FIRE_PROBLEMS+=("transcript unreadable") ;;
      'note subagents unreadable') FIRE_PROBLEMS+=("subagents unreadable") ;;
      'problem '*) FIRE_PROBLEMS+=("${line#problem }") ;;
    esac
  done <<<"$hout"
  if (( hrc != 0 || ! seen_reason )); then
    FIRE_REASON="(reason not recorded: helper failed)"
    FIRE_PROBLEMS+=("helper failed (exit $hrc)")
  fi

  # Leftovers: reads only (devdoc_git_ro never takes the lock it looks for), before
  # the writer, so the writer's own temp is never seen. Nothing is removed.
  FIRE_STAGE=leftovers
  local -a left=("Leftovers:   none seen")
  local v f look2 sz p lrun
  rc=0
  v="$(config_get_project_field "$project" source_dir 2>/dev/null)" || rc=$?
  (( rc != 0 )) || [[ -z "$v" ]] || _fire_lock "$v" "source tree"
  _fire_tree_locks "$project" "$issue" || FIRE_PROBLEMS+=("worktree state unreadable")
  if [[ -n "$idir" ]]; then
    _fire_lock "$idir" devDoc
    for f in "$idir"/.tmp.*; do
      if [[ -e "$f" || -L "$f" ]]; then _fire_left "- temp file: $(wd_native "$f")"; fi
    done
    local -a staged=()
    mapfile -d '' -t staged < <(devdoc_git_ro -C "$idir" diff --cached --name-only -z -- . 2>/dev/null)
    (( ${#staged[@]} == 0 )) || _fire_left "- staged devDoc changes: ${#staged[@]} path(s) under $(wd_native "$idir")"
  fi
  if (( ! logs_ok )); then
    FIRE_PROBLEMS+=("wrapped runs not checked: no heartbeat root")
  elif [[ -n "$look1" ]]; then
    local -A size1=()
    while IFS= read -r p; do
      if [[ -n "$p" ]]; then size1["${p#* }"]="${p%% *}"; fi
    done <<<"$look1"
    _fire_settle "$t0"
    look2="$(_fire_logs_look)" || look2=""
    _fire_sw_logs
    while IFS= read -r p; do
      [[ -n "$p" ]] || continue
      f="${p#* }" sz="${p%% *}"
      # The log is <id>.<run>.log, .out.log or .err.log, rotated ones with a suffix.
      lrun="${f##*/}" lrun="${lrun#"$FIRE_ID".}"
      [[ -z "${FIRE_SW_QUIET["${lrun%%.*}"]+set}" ]] || continue
      if [[ "${size1[$f]-}" != "$sz" ]]; then _fire_left "- wrapped run still writing: $(wd_native "$f")"; fi
    done <<<"$look2"
  fi
  if (( ${#FIRE_LEFT[@]} )); then
    left=("Leftovers:   ${#FIRE_LEFT[@]}, none removed or stopped (a lock may belong to another live session)" "${FIRE_LEFT[@]}")
    FIRE_PROBLEMS+=("leftovers ${#FIRE_LEFT[@]}")
  fi

  # ---- 3-5. this session's STUCK, nothing to write, the row -----------------
  local kind="" cur="" row="" cur_g="" cur_name="" mark="" dispatch_txt="" rec_ok=0 rec_g=""
  local rerun=0 refused=0 written=0
  if [[ -n "$idir" ]]; then
    FIRE_STAGE=decide
    kind="$(stuck_kind "$idir")" || kind=stuck
    if _fire_own "$idir" "$kind"; then
      FIRE_CODE=0 FIRE_HEAD="STUCK $(wd_native "$stuck")" rerun=1
      FIRE_PROBLEMS+=("re-run: STUCK kept")
      local s_step s_num gl=""
      s_step="$(stuck_header_value "$stuck" Step)" || s_step=""
      # The STUCK's own text: outside `<N> <name>` it reads `unreadable`, so it
      # cannot forge the detail's `; `-separated fields or the ## Log line.
      if [[ "$s_step" =~ ^([0-9]{1,4})\ ([A-Za-z][A-Za-z0-9_-]{0,63})$ ]]; then
        s_num="${BASH_REMATCH[1]}" FIRE_STEP="${BASH_REMATCH[2]}"
      else
        s_step=unreadable s_num="" FIRE_STEP=""
      fi
      if [[ -f "$ck" ]]; then gl="$(checklist_find_glyph_line "$ck" '!' 2>/dev/null)" || gl=""; fi
      if [[ -z "$gl" ]]; then
        FIRE_PROBLEMS+=("row mismatch: no [!] row for the STUCK's step $s_step")
      elif [[ "${gl#*:}" != "$s_num" ]]; then
        FIRE_PROBLEMS+=("row mismatch: the STUCK names step $s_step, the [!] row is ${gl#*:}")
      fi
    elif [[ "$kind" != none ]]; then
      _fire_another "$kind" "$stuck"
    elif [[ ! -f "$ck" ]]; then
      FIRE_CODE=1 FIRE_HEAD="no STUCK: no checklist at $(wd_native "$ck")"
    elif ! cur="$(checklist_current_step "$ck")"; then
      FIRE_CODE=1 FIRE_HEAD="no STUCK: checklist rows unreadable"
    else
      # The recorded step counts only as a row of the active block, read by name
      # there, its number the recorded one (a string compare, W:d-774).
      if [[ "$dv" == v1 && "$dp" == "$project" && "$di" == "$issue" && -n "$dname" ]]; then
        if rec_g="$(checklist_active_step_state_by_name "$ck" "$dname")" \
           && [[ "$(checklist_step_num_by_name "$ck" "$dname")" == "$dn" ]]; then
          rec_ok=1 dispatch_txt="dispatched $dn $dname"
        else
          dispatch_txt="dispatched $dn $dname, not a row of the active block"
        fi
      elif [[ "$dv" == v1 && -n "$dp" && -n "$di" ]]; then
        dispatch_txt="dispatch record names $dp $di"
      elif (( d_bad )); then
        dispatch_txt="dispatch record unreadable"
      else
        dispatch_txt="no dispatch recorded"
      fi
      if [[ "$cur" == "done" ]]; then
        FIRE_CODE=5 FIRE_HEAD="no STUCK: no row to mark (checklist complete)"
      elif ! row="$(_fire_active_row "$ck" "$cur")"; then
        FIRE_CODE=1 FIRE_HEAD="no STUCK: checklist rows unreadable"
      else
        cur_g="${row:0:1}" cur_name="${row:2}"
        # A [P] row is never marked, dispatched or not: the park is the operator's
        # (issue #972, "Which row"); only mergemr re-dispatches its own [?] row.
        if (( rec_ok )) && [[ "$dn" == "$cur" && "$cur_g" != P ]]; then
          mark="$cur_name"
        elif [[ "$cur_g" == '?' || "$cur_g" == P ]]; then
          FIRE_CODE=5 FIRE_HEAD="no STUCK: no row to mark (step $cur $cur_name is [$cur_g])"
        else
          if (( rec_ok )) && [[ "$rec_g" == [x-] ]]; then dispatch_txt+=", which is [$rec_g]"; fi
          mark="$cur_name" dispatch_txt+="; marked $cur $cur_name"
        fi
      fi
    fi
  fi

  # ---- 6. the writer ----------------------------------------------------------
  if [[ -n "$mark" ]]; then
    FIRE_STAGE=body
    FIRE_BODY="$(mktemp "${TMPDIR:-/tmp}/watchdog-fire.XXXXXX")"
    {
      printf 'Session:     %s\n' "$FIRE_ID"
      [[ -z "$w_tool" ]] || _fire_waiting "$w_tool" "the transcript"
      [[ -z "$w_sub" ]] || _fire_waiting "$w_sub_tool" "subagent $w_sub"
      [[ -z "$tr_note" ]] || printf 'Transcript:  %s\n' "$tr_note"
      _fire_sw_body
      printf '%s\n' "${left[@]}"
    } > "$FIRE_BODY"

    FIRE_STAGE=writer
    local wrc=0 k2
    _fire_child writer bash "$PLUGIN_ROOT/scripts/checklist-stuck.sh" --kind watchdog --body-file "$FIRE_BODY" \
      --name "$mark" -- "$idir" \
      "killed by the launcher's watchdog: $progress; $dispatch_txt; launcher: $FIRE_REASON" \
      > /dev/null || wrc=$?
    if [[ "$wrc" == 0 ]]; then
      FIRE_CODE=0 FIRE_HEAD="STUCK $(wd_native "$stuck")" FIRE_STEP="$mark" written=1
    elif _fire_refused "$wrc"; then
      FIRE_CODE="$wrc" FIRE_HEAD="no STUCK: writer refused (exit $wrc)" refused=1
    else
      echo "watchdog: fire: the STUCK writer exited $wrc; reading STUCK back" >&2 || true
      k2="$(stuck_kind "$idir")" || k2=stuck
      if _fire_own "$idir" "$k2"; then
        FIRE_CODE=1 FIRE_HEAD="STUCK $(wd_native "$stuck") (writer exit $wrc after writing)" FIRE_STEP="$mark"
        FIRE_LOG_HEAD="STUCK (writer exit $wrc after writing)"
      elif [[ "$k2" != none ]]; then
        _fire_another "$k2" "$stuck"
      else
        FIRE_CODE=1 FIRE_HEAD="no STUCK: writer failed (exit $wrc)"
      fi
    fi
  fi

  # ---- 7. the kill line in ## Log --------------------------------------------
  if (( refused )); then
    FIRE_PROBLEMS+=("log skipped: writer refused")
  elif [[ -n "$ck" && -f "$ck" ]] && (( ! written && ( ! rerun || ${#FIRE_SW_ENTRIES[@]} || ${#FIRE_SW_WSL[@]} ) )); then
    # A re-run keeps STUCK as it is, so what it swept is recorded here.
    FIRE_STAGE=log
    local lrc=0 ltext="${FIRE_LOG_HEAD:-$FIRE_HEAD}"
    (( ! rerun )) || ltext="re-run"
    _fire_child log bash "$PLUGIN_ROOT/scripts/checklist-log.sh" "$idir" watchdog \
      "killed by the launcher's watchdog: $ltext${FIRE_SWEPT:+; $FIRE_SWEPT}" > /dev/null || lrc=$?
    (( lrc == 0 )) || FIRE_PROBLEMS+=("log not written (exit $lrc)")
  fi

  # ---- 8. the line -------------------------------------------------------------
  FIRE_STAGE=line
  rc=0
  _fire_line || rc=$?
  if [[ "${FIRE_CODE:-0}" != 0 ]]; then exit "$FIRE_CODE"; fi
  if (( rc != 0 )); then exit 3; fi
  if (( FIRE_SURVIVOR )); then exit 4; fi
  exit 0
}

case "${1:-}" in
  check)     shift; cmd_check "$@" ;;
  heartbeat) shift; cmd_heartbeat "$@" ;;
  fire)      shift; cmd_fire "$@" ;;
  "")        wd_usage "$WD_SYNOPSIS_CHECK | $WD_SYNOPSIS_BEAT | $WD_SYNOPSIS_FIRE" ;;
  *)         wd_usage "unknown command $1; $WD_SYNOPSIS_CHECK | $WD_SYNOPSIS_BEAT | $WD_SYNOPSIS_FIRE" ;;
esac
