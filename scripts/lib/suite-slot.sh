#!/usr/bin/env bash
# scripts/lib/suite-slot.sh — #1278: one full test suite per machine at a time.
#
# This file resolves the slot's configuration (suite_slot_resolve), then
# takes, holds and releases the slot (suite_slot_acquire, suite_slot_release;
# the second half of the file). Three keys (docs/configuration.md,
# "Suite slot"):
#
#   [defaults] suite_slot_dir        a directory path, ~ expanded, absolute
#                                    (/… or X:/… X:\…) and existing. Unset: no
#                                    slot anywhere.
#   [project.<p>] suite_slot         a TOML boolean; true opts the project in.
#                                    Absent means false. Anything else, a TOML
#                                    string "true" included, is refused, and so
#                                    is a [defaults] suite_slot: the opt-in is
#                                    per project. Both are refused even when
#                                    the slot is off, so a malformed opt-in never
#                                    reads as "off".
#   [defaults] suite_slot_wait_secs  ^(0|[1-9][0-9]{0,4})$ and <= 86400 (a quoted
#                                    integer reads like a bare one). Default
#                                    7200; 0 means one attempt.
#
# suite_slot_dir and suite_slot_wait_secs are checked only when the project is
# opted in and the directory is set. A project-level suite_slot_dir or
# suite_slot_wait_secs is never read (doctor fails it).
#
# Requires paths.sh, io.sh and config.sh sourced first (config_path,
# expand_tilde), and upstream.sh for bounded_now_us. Sources heartbeat.sh
# itself, so heartbeat_touch is defined attended too. Sourcing defines
# functions and constants only: it sets no shell option, reads no config and
# uses no bash >= 4 construct.
#
# Test seams: every DEVAGENT_SUITE_SLOT_* timing or hook variable (listed at
# _suite_slot_seams) is honoured only when DEVAGENT_SUITE_SLOT_TEST_SEAMS=1
# (exactly "1"); otherwise each is ignored and the production value holds.
#
# Residual risks, stated rather than designed out (I8):
#   - a breaker stalled for more than 2 x STALE_POLLS polls (600 s) inside its
#     critical section, whose break lock another waiter then removes as stale,
#     could remove a newer holder's slot;
#   - an acquirer between its mkdir of suite.lock and its holder write shows
#     "no token, no beat"; a waiter that watched exactly that on an earlier,
#     empty suite.lock, and whose stale poll and re-check land in that
#     millisecond, breaks the new slot;
#   - two waiters that both count one stale break lock to its window: if the
#     first removes it and takes a new break lock between the second's stat
#     and rmdir, the second removes that live break lock, and two breakers
#     are in the critical section at once (each still re-checks the beat and
#     token). The poll that removes a stale break lock does not also try the
#     break, which spaces the new break lock a poll after the old one for two
#     waiters; a third waiter can still land in the window.
#
# Nothing here dies: each function reports through setter globals and its
# return code, and the caller owns the failure policy. Only acquire (its
# waiting lines) and release (its release line and warnings) print, through
# io.sh's info/warn. Call them bare, with `rc=0; suite_slot_resolve "$p" ||
# rc=$?` under set -e; never inside $( … ).

# #1199: no subshell when paths.sh is already sourced (devagent_dir_of)
if declare -F devagent_dir_of >/dev/null; then
  devagent_dir_of _SUITE_SLOT_LIB_DIR "${BASH_SOURCE[0]}"
else
  _SUITE_SLOT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
# shellcheck source=scripts/lib/heartbeat.sh
declare -F heartbeat_touch >/dev/null || . "$_SUITE_SLOT_LIB_DIR/heartbeat.sh"

# shellcheck disable=SC2034  # the constants and setter globals are read by callers
SUITE_SLOT_WAIT_DEFAULT=7200
SUITE_SLOT_WAIT_MAX=86400
SUITE_SLOT_WAIT_RE='^(0|[1-9][0-9]{0,4})$'
SUITE_SLOT_SEAM_RE='^[1-9][0-9]{0,4}$'
SUITE_SLOT_SKEW_RE='^[1-9][0-9]{0,5}:-?[1-9][0-9]{0,6}$'
# A line whose first non-blank is not # and that holds suite_slot, or a TOML
# \u or \U escape (which could spell it in a quoted key).
_SUITE_SLOT_PREFILTER_RE=$'(^|\n)[ \t]*([^#\n \t][^\n]*)?(suite_slot|\\\\[uU][0-9A-Fa-f]{4})'

# _suite_slot_seams_on — 0 iff the test seams are honoured: the one switch
# DEVAGENT_SUITE_SLOT_TEST_SEAMS is exactly 1. Production never sets it, so it
# reads none of the seams.
_suite_slot_seams_on() {
  [ "${DEVAGENT_SUITE_SLOT_TEST_SEAMS:-}" = 1 ]
}

# _suite_slot_show <text> — sets _SUITE_SLOT_SHOWN: <text> fit for one message
# line, control characters as ? and cut at 120 characters.
_suite_slot_show() {
  _SUITE_SLOT_SHOWN="${1//[[:cntrl:]]/?}"
  [ "${#_SUITE_SLOT_SHOWN}" -le 120 ] || _SUITE_SLOT_SHOWN="${_SUITE_SLOT_SHOWN:0:120}..."
}

# _suite_slot_read <dotted>... — one typed read of config.toml. `get` and
# `get-many` print a TOML string verbatim, so they cannot tell suite_slot =
# "true" from suite_slot = true; this read keeps the type, through _toml.py's
# own loader and walk, in one python start for every key. Sets, per key in
# order, _SUITE_SLOT_KINDS[i] and _SUITE_SLOT_TEXTS[i]:
#   -  absent                    T  a table
#   b  a boolean (true|false)    i  an integer
#   s  a string, verbatim        o  any other value, as its TOML literal
#   u  a value that cannot be printed on one line (a control character, or a
#      type get cannot emit); its text is empty
# A config with no "suite_slot" on an uncommented line (and no \u or \U escape
# that could spell one) reads every key absent without a start; so does a
# missing config.
# Returns 0, or 2 when the config cannot be parsed (_SUITE_SLOT_READ_ERR holds
# the reader's first line).
_suite_slot_read() {
  local cfg text="" out="" rc=0 line
  _SUITE_SLOT_KINDS=() _SUITE_SLOT_TEXTS=() _SUITE_SLOT_READ_ERR=""
  # config_path without its two forks when config.sh offers that (#1199), and
  # the text by $(<…): `read -d ''` takes one read(2) per byte, ~0.3 s for a
  # 47 KB config in Git Bash.
  if declare -F _config_prime_all_cfg >/dev/null; then
    _config_prime_all_cfg
    cfg="$_CONFIG_ALL_CFG"
  else
    cfg="$(config_path)"
  fi
  if [ -f "$cfg" ]; then { text="$(<"$cfg")"; } 2>/dev/null || text=""; fi
  # Only an uncommented line counts: the skeleton's commented examples, and a
  # Windows path's \U, must not start python on every slot-off run. The glob
  # goes first: the regex takes ~50 ms on a 47 KB config in Git Bash.
  if ! case "$text" in *suite_slot*|*'\u'*|*'\U'*) [[ "$text" =~ $_SUITE_SLOT_PREFILTER_RE ]] ;; *) false ;; esac; then
    for line in "$@"; do _SUITE_SLOT_KINDS+=(-) _SUITE_SLOT_TEXTS+=(""); done
    return 0
  fi
  # The reader's refusal comes on stdout with rc 2, so no temp file is needed.
  out="$(python3 -X utf8 -c '
import sys
sys.path[0] = sys.argv[1]
import _toml
from pathlib import Path
try:
    data = _toml._load(Path(sys.argv[2]), retry=True)
except Exception as e:
    sys.stdout.buffer.write(((str(e).splitlines() or [type(e).__name__])[0] + "\n").encode("utf-8"))
    sys.exit(2)
recs = []
for dotted in sys.argv[3:]:
    try:
        v = _toml._walk(data, dotted)
    except KeyError:
        recs.append("-\t")
        continue
    if isinstance(v, dict):
        recs.append("T\t")
        continue
    if isinstance(v, bool):
        kind, text = "b", ("true" if v else "false")
    elif isinstance(v, int):
        kind, text = "i", str(v)
    elif isinstance(v, str):
        kind, text = "s", v
    else:
        try:
            kind, text = "o", _toml._emit_value(v)
        except TypeError:
            kind, text = "u", ""
    if any(ord(c) < 32 or ord(c) == 127 for c in text):
        kind, text = "u", ""
    recs.append(kind + "\t" + text)
sys.stdout.buffer.write(("\n".join(recs) + "\n").encode("utf-8"))
' "$_SUITE_SLOT_LIB_DIR" "$cfg" "$@" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    _SUITE_SLOT_READ_ERR="${out%%$'\n'*}"
    _suite_slot_show "${_SUITE_SLOT_READ_ERR//$'\r'/}"
    _SUITE_SLOT_READ_ERR="${_SUITE_SLOT_SHOWN:-the reader exited $rc}"
    return 2
  fi
  while IFS= read -r line; do
    _SUITE_SLOT_KINDS+=("${line%%$'\t'*}") _SUITE_SLOT_TEXTS+=("${line#*$'\t'}")
  done <<< "$out"
  if [ "${#_SUITE_SLOT_KINDS[@]}" -ne "$#" ]; then
    _SUITE_SLOT_READ_ERR="the reader printed ${#_SUITE_SLOT_KINDS[@]} records for $# keys"
    return 2
  fi
  return 0
}

# _suite_slot_bool_why <kind> <text> — sets _SUITE_SLOT_WHY: empty when the
# value is absent or a TOML boolean, else why it is refused.
_suite_slot_bool_why() {
  local pre="must be true or false (a TOML boolean, unquoted), got"
  _SUITE_SLOT_WHY=""
  _suite_slot_show "${2:-}"
  case "${1:-}" in
    -|b) ;;
    T) _SUITE_SLOT_WHY="$pre a table" ;;
    u) _SUITE_SLOT_WHY="$pre a value that cannot be printed" ;;
    s) _SUITE_SLOT_WHY="$pre the string '$_SUITE_SLOT_SHOWN'" ;;
    *) _SUITE_SLOT_WHY="$pre '$_SUITE_SLOT_SHOWN'" ;;
  esac
}

# _suite_slot_wait_why <kind> <text> — sets _SUITE_SLOT_WHY (empty when the
# value is whole seconds from 0 to 86400) and, when it is, _SUITE_SLOT_SECS.
_suite_slot_wait_why() {
  _SUITE_SLOT_WHY="" _SUITE_SLOT_SECS=""
  case "${1:-}" in
    T) _SUITE_SLOT_WHY="is a table, not a value"; return 0 ;;
    u) _SUITE_SLOT_WHY="holds a value that cannot be printed"; return 0 ;;
  esac
  if [[ "${2:-}" =~ $SUITE_SLOT_WAIT_RE ]] && (( 10#$2 <= SUITE_SLOT_WAIT_MAX )); then
    _SUITE_SLOT_SECS="$2"
    return 0
  fi
  _suite_slot_show "${2:-}"
  _SUITE_SLOT_WHY="must be whole seconds from 0 to $SUITE_SLOT_WAIT_MAX, got '$_SUITE_SLOT_SHOWN'"
}

# _suite_slot_dir_why <kind> <text> — sets _SUITE_SLOT_WHY (empty when the
# value names an existing directory by an absolute path) and _SUITE_SLOT_PATH,
# the value with ~ expanded.
_suite_slot_dir_why() {
  local raw="${2:-}"
  _SUITE_SLOT_WHY="" _SUITE_SLOT_PATH=""
  _suite_slot_show "$raw"
  case "${1:-}" in
    T) _SUITE_SLOT_WHY="is a table, not a value"; return 0 ;;
    u) _SUITE_SLOT_WHY="holds a value that cannot be printed"; return 0 ;;
    s) ;;
    *) _SUITE_SLOT_WHY="must be a string (a directory path), got '$_SUITE_SLOT_SHOWN'"; return 0 ;;
  esac
  _SUITE_SLOT_PATH="$raw"
  case "$raw" in "~"*) _SUITE_SLOT_PATH="$(expand_tilde "$raw")" ;; esac
  case "$_SUITE_SLOT_PATH" in
    /*|[A-Za-z]:/*|[A-Za-z]:\\*) ;;
    *) _SUITE_SLOT_WHY="must be an absolute path, got '$_SUITE_SLOT_SHOWN'"; return 0 ;;
  esac
  if [ ! -d "$_SUITE_SLOT_PATH" ]; then
    _SUITE_SLOT_WHY="is not an existing directory, got '$_SUITE_SLOT_SHOWN'"
    [ "$_SUITE_SLOT_PATH" = "$raw" ] || _SUITE_SLOT_WHY+=" ($_SUITE_SLOT_PATH)"
  fi
}

# _suite_slot_seams [on] — sets the seam globals. Without `on` (the slot is
# off, or DEVAGENT_SUITE_SLOT_TEST_SEAMS is not exactly 1) they hold the
# production values and no seam is read. With it,
# each DEVAGENT_SUITE_SLOT_* seam that is set and non-empty replaces its value
# when valid; the first invalid one returns 2 with SUITE_SLOT_ERR naming it.
#   SUITE_SLOT_BEAT_SECS 30   POLL_SECS 30   STALE_POLLS 10   NOTE_SECS 300
#   TOUCH_SECS 60   GAP_SECS 2 x POLL_SECS   (each ^[1-9][0-9]{0,4}$)
#   CLOCK_SKEW, TRACE, RECHECK_GATE, MKDIR_GATE: empty unless set (a skew
#   <poll>:<secs>; the others absolute file paths)
# shellcheck disable=SC2034  # setter globals
_suite_slot_seams() {
  local n v
  SUITE_SLOT_BEAT_SECS=30 SUITE_SLOT_POLL_SECS=30 SUITE_SLOT_STALE_POLLS=10
  SUITE_SLOT_NOTE_SECS=300 SUITE_SLOT_TOUCH_SECS=60 SUITE_SLOT_GAP_SECS=""
  SUITE_SLOT_CLOCK_SKEW="" SUITE_SLOT_TRACE="" SUITE_SLOT_RECHECK_GATE="" SUITE_SLOT_MKDIR_GATE=""
  if [ "${1:-}" = on ]; then
    for n in BEAT_SECS POLL_SECS STALE_POLLS NOTE_SECS TOUCH_SECS GAP_SECS; do
      v="DEVAGENT_SUITE_SLOT_$n"
      v="${!v:-}"
      [ -n "$v" ] || continue
      if ! [[ "$v" =~ $SUITE_SLOT_SEAM_RE ]]; then
        _suite_slot_show "$v"
        SUITE_SLOT_ERR="DEVAGENT_SUITE_SLOT_$n must be a whole number from 1 to 99999, got '$_SUITE_SLOT_SHOWN'"
        return 2
      fi
      printf -v "SUITE_SLOT_$n" '%s' "$v"
    done
    v="${DEVAGENT_SUITE_SLOT_CLOCK_SKEW:-}"
    if [ -n "$v" ]; then
      if ! [[ "$v" =~ $SUITE_SLOT_SKEW_RE ]]; then
        _suite_slot_show "$v"
        SUITE_SLOT_ERR="DEVAGENT_SUITE_SLOT_CLOCK_SKEW must be <poll>:<seconds> (poll 1-999999, seconds a non-zero integer of up to 7 digits), got '$_SUITE_SLOT_SHOWN'"
        return 2
      fi
      SUITE_SLOT_CLOCK_SKEW="$v"
    fi
    for n in TRACE RECHECK_GATE MKDIR_GATE; do
      v="DEVAGENT_SUITE_SLOT_$n"
      v="${!v:-}"
      [ -n "$v" ] || continue
      case "$v" in
        *[[:cntrl:]]*) ;;
        /*|[A-Za-z]:/*|[A-Za-z]:\\*) printf -v "SUITE_SLOT_$n" '%s' "$v"; continue ;;
      esac
      _suite_slot_show "$v"
      SUITE_SLOT_ERR="DEVAGENT_SUITE_SLOT_$n must be an absolute file path, got '$_SUITE_SLOT_SHOWN'"
      return 2
    done
  fi
  [ -n "$SUITE_SLOT_GAP_SECS" ] || SUITE_SLOT_GAP_SECS=$(( 2 * 10#$SUITE_SLOT_POLL_SECS ))
  return 0
}

# suite_slot_resolve <project> — SETTER-GLOBAL: call it bare. Returns
#   0  SUITE_SLOT_ON is 1 (SUITE_SLOT_DIR, the expanded directory, and
#      SUITE_SLOT_WAIT, seconds, are set) or 0 (SUITE_SLOT_OFF_WHY says why:
#      "suite_slot_dir is not set" or "project <p> has not set suite_slot =
#      true"). The seam globals are set either way (_suite_slot_seams); they
#      are read and validated only when the slot is on.
#   2  refused: SUITE_SLOT_ERR names the key or seam and its value. The caller
#      refuses the run; nothing may run as if the slot were off.
# Prints nothing.
# shellcheck disable=SC2034  # setter globals
suite_slot_resolve() {
  local p="${1:-}" k_def k_proj k_dir k_wait
  SUITE_SLOT_ON=0 SUITE_SLOT_DIR="" SUITE_SLOT_WAIT="$SUITE_SLOT_WAIT_DEFAULT"
  SUITE_SLOT_OFF_WHY="" SUITE_SLOT_ERR=""
  _suite_slot_seams
  if [ -z "$p" ]; then
    SUITE_SLOT_ERR="suite_slot_resolve: a project is required"
    return 2
  fi
  if ! _suite_slot_read defaults.suite_slot "project.$p.suite_slot" \
         defaults.suite_slot_dir defaults.suite_slot_wait_secs; then
    SUITE_SLOT_ERR="cannot read the suite slot keys from $(config_path): $_SUITE_SLOT_READ_ERR"
    return 2
  fi
  k_def="${_SUITE_SLOT_KINDS[0]}" k_proj="${_SUITE_SLOT_KINDS[1]}"
  k_dir="${_SUITE_SLOT_KINDS[2]}" k_wait="${_SUITE_SLOT_KINDS[3]}"
  if [ "$k_def" != - ]; then
    SUITE_SLOT_ERR="[defaults] suite_slot is refused: the opt-in is per project; set [project.<name>] suite_slot = true instead"
    return 2
  fi
  _suite_slot_bool_why "$k_proj" "${_SUITE_SLOT_TEXTS[1]}"
  if [ -n "$_SUITE_SLOT_WHY" ]; then
    SUITE_SLOT_ERR="[project.$p] suite_slot $_SUITE_SLOT_WHY"
    return 2
  fi
  if [ "$k_dir" = - ]; then
    SUITE_SLOT_OFF_WHY="suite_slot_dir is not set"
    return 0
  fi
  if [ "$k_proj" != b ] || [ "${_SUITE_SLOT_TEXTS[1]}" != true ]; then
    SUITE_SLOT_OFF_WHY="project $p has not set suite_slot = true"
    return 0
  fi
  _suite_slot_dir_why "$k_dir" "${_SUITE_SLOT_TEXTS[2]}"
  if [ -n "$_SUITE_SLOT_WHY" ]; then
    SUITE_SLOT_ERR="[defaults] suite_slot_dir $_SUITE_SLOT_WHY"
    return 2
  fi
  if [ "$k_wait" != - ]; then
    _suite_slot_wait_why "$k_wait" "${_SUITE_SLOT_TEXTS[3]}"
    if [ -n "$_SUITE_SLOT_WHY" ]; then
      SUITE_SLOT_ERR="[defaults] suite_slot_wait_secs $_SUITE_SLOT_WHY"
      return 2
    fi
    SUITE_SLOT_WAIT="$(( 10#$_SUITE_SLOT_SECS ))"
  fi
  if _suite_slot_seams_on; then
    _suite_slot_seams on || return 2
  fi
  SUITE_SLOT_DIR="$_SUITE_SLOT_PATH"
  SUITE_SLOT_ON=1
  return 0
}

# ---------------------------------------------------------------------------
# The slot itself: suite.lock, the wait, the beat child and the release.
#
#   <dir>/suite.lock/          made by mkdir(2) (_suite_slot_mkdir): the slot
#   <dir>/suite.lock/holder    key=value: token pid env project issue cmd start
#   <dir>/suite.lock/beat      a counter the holder's beat child rewrites
#   <dir>/slot.log             one TAB-separated line per hold (and per break)
#
#   <dir>/suite.lock.break/    the break lock (_suite_slot_try_break): held
#                              only for a break's critical section
#
# The record is for messages only: no decision reads its pid across
# environments. A waiter judges the holder by its own polls of the beat's
# signature and the record's token (I2), and judges a break lock someone else
# holds by its own polls of that directory's signature (I7). Every write is
# made under the slot or the break lock, and nothing is removed recursively.
# Lines go out through io.sh's info/warn, so each carries the entry script's
# name.

SUITE_SLOT_TOKEN_RE='^[0-9]+\.[0-9]+\.[0-9]+$'
: "${SUITE_SLOT_OWNED:=0}" "${SUITE_SLOT_STAGE:=}" "${SUITE_SLOT_BEAT_PID:=}" "${_SUITE_SLOT_SLEEP_PID:=}" \
  "${_SUITE_SLOT_BREAK_HELD:=}"

# _suite_slot_links <dir> — rc 1 with SUITE_SLOT_MSG naming the first of
# suite.lock, suite.lock.break, slot.log and suite.lock/beat under <dir> that
# is a symbolic link; nothing is ever written through one.
_suite_slot_links() {
  local p
  for p in "$1/suite.lock" "$1/suite.lock.break" "$1/slot.log" "$1/suite.lock/beat"; do
    if [ -L "$p" ]; then
      SUITE_SLOT_MSG="suite slot: refusing $p: it is a symbolic link (#1278); nothing was run or written"
      return 1
    fi
  done
  return 0
}

# _suite_slot_trace <line> — one line to DEVAGENT_SUITE_SLOT_TRACE (a seam).
_suite_slot_trace() {
  [ -n "${SUITE_SLOT_TRACE:-}" ] || return 0
  { printf '%s\n' "$1" >> "$SUITE_SLOT_TRACE"; } 2>/dev/null || true
}

# _suite_slot_mkdir <path> — one mkdir(2): 0 created, 1 it exists, 2 any other
# error (_SUITE_SLOT_MKDIR_ERR names it). An error is never read as "held".
# Not external mkdir: uutils' lets two concurrent calls both succeed (#1009).
# Python runs in <path>'s parent with the bare name, so no path crosses to a
# native Windows python3 (whatever MSYS_NO_PATHCONV says); it exits 10 on
# FileExistsError and 11, with the errno text, on any other OSError. Any other
# status, Python's own 1 and 2 included, is an error too.
_suite_slot_mkdir() {
  local path="$1" parent name out rc=0
  _SUITE_SLOT_MKDIR_ERR=""
  parent="${path%/*}" name="${path##*/}"
  [ "$parent" != "$path" ] || parent=.
  [ -n "$parent" ] || parent=/
  # TERM/INT/HUP are ignored in the substitution and so in python3 (an ignored
  # disposition survives exec; Python leaves an ignored SIGINT alone): a
  # group-directed signal cannot kill it between os.mkdir and its exit. The
  # caller's deferral records that signal and re-raises it once the stage is
  # set. (A native Windows python3 under Git Bash does not inherit this.)
  out="$(trap '' TERM INT HUP
         cd -- "$parent" 2>&1 || exit 12
         python3 -I -c '
import os, sys, time
try:
    os.mkdir(sys.argv[1])
except FileExistsError:
    sys.exit(10)
except OSError as e:
    sys.stderr.buffer.write(((e.strerror or type(e).__name__) + "\n").encode("utf-8", "replace"))
    sys.exit(11)
if sys.argv[2]:
    open(sys.argv[2] + ".reached", "a").close()
    for _ in range(600):
        if os.path.exists(sys.argv[2]):
            break
        time.sleep(0.1)
' "$name" "${SUITE_SLOT_MKDIR_GATE:-}" 2>&1 >/dev/null)" || rc=$?
  case "$rc" in
    0) return 0 ;;
    10) return 1 ;;
  esac
  out="${out//$'\r'/}"
  out="${out%$'\n'}"
  case "$rc" in
    11) _SUITE_SLOT_MKDIR_ERR="${out%%$'\n'*}" ;;
    12) _SUITE_SLOT_MKDIR_ERR="${out##*: }" ;;           # cd's own errno text
    *)  _SUITE_SLOT_MKDIR_ERR="python3 exited $rc${out:+: ${out##*$'\n'}}" ;;
  esac
  [ -n "$_SUITE_SLOT_MKDIR_ERR" ] || _SUITE_SLOT_MKDIR_ERR="mkdir failed ($rc)"
  return 2
}

# _suite_slot_defer_on / _suite_slot_defer_off — a critical section. Between
# them TERM, INT and HUP are only recorded; defer_off puts the caller's own
# traps back exactly as `trap -p` showed them (a signal with none goes back to
# its default) and re-raises each recorded signal once, in arrival order, so
# the caller's handler then runs as it would have. The caller's traps are
# never replaced for longer than the section. Pairs nest; only the outermost
# acts. A signal the caller ignores stays ignored, so the section's external
# children inherit the ignore (a trapped signal is reset to its default in a
# child). The capture costs one fork: a signal during it reaches the caller's
# trap before the section starts (a caller whose EXIT handler releases should
# ignore TERM, INT and HUP first, as scripts/suite-slot.sh does).
_suite_slot_defer_on() {
  local sig
  _SUITE_SLOT_DEFER_DEPTH=$(( ${_SUITE_SLOT_DEFER_DEPTH:-0} + 1 ))
  [ "$_SUITE_SLOT_DEFER_DEPTH" -eq 1 ] || return 0
  _SUITE_SLOT_DEFER_SAVED="$(trap -p TERM INT HUP)"
  _SUITE_SLOT_DEFER_SIGS="" _SUITE_SLOT_DEFER_UNSET=""
  # shellcheck disable=SC2064  # the signal's name is meant to expand now
  for sig in TERM INT HUP; do
    case $'\n'"$_SUITE_SLOT_DEFER_SAVED"$'\n' in
      *" SIG$sig"$'\n'*) ;;
      *) _SUITE_SLOT_DEFER_UNSET="$_SUITE_SLOT_DEFER_UNSET $sig" ;;
    esac
    case $'\n'"$_SUITE_SLOT_DEFER_SAVED"$'\n' in
      *$'\n'"trap -- '' SIG$sig"$'\n'*) ;;
      *) trap "_suite_slot_defer_note $sig" "$sig" ;;
    esac
  done
}

# shellcheck disable=SC2317,SC2329  # invoked by defer_on's traps
_suite_slot_defer_note() {
  case " ${_SUITE_SLOT_DEFER_SIGS:-} " in
    *" $1 "*) ;;
    *) _SUITE_SLOT_DEFER_SIGS="${_SUITE_SLOT_DEFER_SIGS:+$_SUITE_SLOT_DEFER_SIGS }$1" ;;
  esac
}

_suite_slot_defer_off() {
  local sig sigs
  [ "${_SUITE_SLOT_DEFER_DEPTH:-0}" -gt 0 ] || return 0
  _SUITE_SLOT_DEFER_DEPTH=$(( _SUITE_SLOT_DEFER_DEPTH - 1 ))
  [ "$_SUITE_SLOT_DEFER_DEPTH" -eq 0 ] || return 0
  eval "$_SUITE_SLOT_DEFER_SAVED"
  for sig in $_SUITE_SLOT_DEFER_UNSET; do trap - "$sig"; done
  sigs="$_SUITE_SLOT_DEFER_SIGS"
  _SUITE_SLOT_DEFER_SIGS=""
  for sig in $sigs; do kill -s "$sig" "$BASHPID" 2>/dev/null || true; done
  return 0
}

# _suite_slot_sig <path> — sets _SUITE_SLOT_SIG: the `stat -c %y` string,
# `absent`, or `unreadable` (no GNU stat, or it failed on a file that is
# there). An unreadable signature resets the count, so such a host never
# breaks a slot; it refuses at the bound instead.
_suite_slot_sig() {
  local out=""
  if out="$(stat -c %y -- "$1" 2>/dev/null)" && [ -n "$out" ]; then
    _SUITE_SLOT_SIG="$out"
  elif [ ! -e "$1" ] && [ ! -L "$1" ]; then
    _SUITE_SLOT_SIG=absent
  else
    _SUITE_SLOT_SIG=unreadable
  fi
}

# _suite_slot_holder <lock> — reads <lock>/holder into _SH_TOKEN _SH_ENV
# _SH_PROJECT _SH_ISSUE _SH_CMD _SH_START (the first value per key).
# rc 1 when there is no readable record (no file, or no token in it).
_suite_slot_holder() {
  local line
  _SH_TOKEN="" _SH_ENV="" _SH_PROJECT="" _SH_ISSUE="" _SH_CMD="" _SH_START=""
  [ -f "$1/holder" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      token=*)   [ -n "$_SH_TOKEN" ]   || _SH_TOKEN="${line#*=}" ;;
      env=*)     [ -n "$_SH_ENV" ]     || _SH_ENV="${line#*=}" ;;
      project=*) [ -n "$_SH_PROJECT" ] || _SH_PROJECT="${line#*=}" ;;
      issue=*)   [ -n "$_SH_ISSUE" ]   || _SH_ISSUE="${line#*=}" ;;
      cmd=*)     [ -n "$_SH_CMD" ]     || _SH_CMD="${line#*=}" ;;
      start=*)   [ -n "$_SH_START" ]   || _SH_START="${line#*=}" ;;
    esac
  done 2>/dev/null < "$1/holder"
  # Another process wrote these; they reach this lane's terminal and slot.log.
  _SH_ENV="${_SH_ENV//[[:cntrl:]]/?}" _SH_PROJECT="${_SH_PROJECT//[[:cntrl:]]/?}"
  _SH_ISSUE="${_SH_ISSUE//[[:cntrl:]]/?}" _SH_CMD="${_SH_CMD//[[:cntrl:]]/?}"
  _SH_START="${_SH_START//[[:cntrl:]]/?}"
  [ -n "$_SH_TOKEN" ]
}

# _suite_slot_who — sets _SUITE_SLOT_WHO from the _SH_* record just read:
# "<project>/<issue> (<cmd>, <env>, since <start>)", or empty when there was
# none (the caller words the unknown holder).
_suite_slot_who() {
  _SUITE_SLOT_WHO=""
  [ -n "${_SH_TOKEN:-}" ] || return 0
  _SUITE_SLOT_WHO="${_SH_PROJECT:--}/${_SH_ISSUE:--} (${_SH_CMD:--}, ${_SH_ENV:--}, since ${_SH_START:--})"
}

# _suite_slot_clean <field>... — sets _SUITE_SLOT_C[]: each field with TAB, CR
# and LF as spaces, cut to at most 200 bytes on a UTF-8 character boundary,
# and `-` for an empty one. Printable ASCII of up to 200 bytes needs no fork;
# anything else goes through one python3 over stdin (bytes, no argv
# re-encoding). Should python3 fail, bash flattens and cuts by characters.
_suite_slot_clean() {
  local f fast=1 out
  _SUITE_SLOT_C=()
  for f in "$@"; do
    case "$f" in *[!\ -~]*) fast=0 ;; esac
    [ "${#f}" -le 200 ] || fast=0
  done
  if [ "$fast" = 1 ]; then
    for f in "$@"; do _SUITE_SLOT_C+=("${f:--}"); done
    return 0
  fi
  if out="$(printf '%s\0' "$@" | python3 -I -c '
import sys
res = []
for f in sys.stdin.buffer.read().split(b"\0")[:-1]:
    for c in (b"\t", b"\r", b"\n"):
        f = f.replace(c, b" ")
    if len(f) > 200:
        f = f[:200]
        j = len(f) - 1
        while j >= 0 and (f[j] & 0xC0) == 0x80:
            j -= 1
        if j >= 0:
            b = f[j]
            need = 1 if b < 0x80 else 2 if b < 0xE0 else 3 if b < 0xF0 else 4
            if len(f) - j < need:
                f = f[:j]
    res.append(f or b"-")
sys.stdout.buffer.write(b"\n".join(res) + b"\n")
' 2>/dev/null)"; then
    while IFS= read -r f; do _SUITE_SLOT_C+=("$f"); done <<< "$out"
  fi
  if [ "${#_SUITE_SLOT_C[@]}" -ne "$#" ]; then
    _SUITE_SLOT_C=()
    for f in "$@"; do
      f="${f//[$'\t\r\n']/ }"
      f="${f:0:200}"
      _SUITE_SLOT_C+=("${f:--}")
    done
  fi
}

# _suite_slot_clock <poll> — sets _SUITE_SLOT_NOW_US, the library's clock:
# the wall clock in microseconds, DEVAGENT_SUITE_SLOT_CLOCK_SKEW's seconds
# off from its poll on. It drives the gap rule and the wait bound.
_suite_slot_clock() {
  local at
  bounded_now_us
  _SUITE_SLOT_NOW_US="$BOUNDED_NOW_US"
  if [ -n "${SUITE_SLOT_CLOCK_SKEW:-}" ]; then
    at="${SUITE_SLOT_CLOCK_SKEW%%:*}"
    if [ "${1:-0}" -ge "$at" ]; then
      _SUITE_SLOT_NOW_US=$(( _SUITE_SLOT_NOW_US + ${SUITE_SLOT_CLOCK_SKEW#*:} * 1000000 ))
    fi
  fi
}

# _suite_slot_utc — sets _SUITE_SLOT_UTC to now, UTC, as 2026-12-14T22:00:00Z.
_suite_slot_utc() {
  _SUITE_SLOT_UTC="$(trap '' TERM INT HUP; date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" || _SUITE_SLOT_UTC=""
  [[ "$_SUITE_SLOT_UTC" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
    || _SUITE_SLOT_UTC="-"
}

# _suite_slot_gate — DEVAGENT_SUITE_SLOT_RECHECK_GATE (a seam): under the
# break lock, just before the re-check, touch <file>.reached and wait up to
# 60 s for <file>. A signal the section recorded ends the wait at once. A
# failed touch is ignored, so the seam cannot abort the section.
_suite_slot_gate() {
  local g="${SUITE_SLOT_RECHECK_GATE:-}" i=0
  [ -n "$g" ] || return 0
  { : >> "$g.reached"; } 2>/dev/null || true
  while [ ! -e "$g" ] && [ "$i" -lt 600 ] && [ -z "${_SUITE_SLOT_DEFER_SIGS:-}" ]; do
    sleep 0.1 2>/dev/null || true
    i=$((i + 1))
  done
  return 0
}

# _suite_slot_break_release — remove the suite.lock.break this process holds
# (a no-op when it holds none). The rmdir runs in a child deaf to TERM, INT
# and HUP, as release's is.
_suite_slot_break_release() {
  local brk="${_SUITE_SLOT_BREAK_HELD:-}"
  [ -n "$brk" ] || return 0
  ( trap '' TERM INT HUP; rmdir -- "$brk" ) 2>/dev/null || true
  _SUITE_SLOT_BREAK_HELD=""
  return 0
}

# _suite_slot_rmlock <lock> — remove holder, beat and <lock> as one child that
# ignores TERM/INT/HUP: a group-directed signal cannot stop it between them
# and leave an empty suite.lock. rc non-zero when any step failed.
_suite_slot_rmlock() {
  ( trap '' TERM INT HUP; rm -f -- "$1/holder" "$1/beat"; rmdir -- "$1" ) 2>/dev/null
}

# _suite_slot_log <lock> <field>... — append the fields, tab-joined, as one
# line of the slot.log beside <lock>: only to a regular or absent file, and a
# failure warns.
_suite_slot_log() {
  local log="${1%/*}/slot.log" line
  shift
  printf -v line '%s\t' "$@"
  if [ -L "$log" ] || { [ -e "$log" ] && [ ! -f "$log" ]; }; then
    warn "suite slot: not appending to $log: it is not a regular file" || true
  elif ! { printf '%s\n' "${line%$'\t'}" >> "$log"; } 2>/dev/null; then
    warn "suite slot: cannot append to $log" || true
  fi
}

# _suite_slot_break_out <rc> [<trace>] — every return of _suite_slot_try_break
# but 0: release the break lock, trace, end the deferral, and return <rc>.
_suite_slot_break_out() {
  _suite_slot_break_release
  [ -z "${2:-}" ] || _suite_slot_trace "$2"
  _suite_slot_defer_off
  return "$1"
}

# _suite_slot_try_break <lock> <sig> <token> <count> — the stale break (I6),
# called at STALE_POLLS unchanged polls with the watched beat signature and
# token. Its critical section runs deferred (_suite_slot_defer_on) and holds
# <lock>.break; every return but 0 releases the break lock and ends the
# deferral, and a signal or die that ends the process releases it through
# suite_slot_release. Returns
#   0  broken and taken: <lock> is this process's new slot
#      (SUITE_SLOT_STAGE=made), the deferral is still on and the break lock
#      still held; the caller writes the record and beat, then releases both
#   1  not now (count kept): another holds the break lock (traced
#      `break busy`), a signal arrived,
#      or <lock> holds a file the slot never writes (named once, by
#      _SUITE_SLOT_EXTRA_SAID)
#   2  refused: SUITE_SLOT_MSG says why (a symbolic link, a create error)
#   3  the count restarts: the beat or token differs from the watched one, or
#      the slot was broken but another took it first
_suite_slot_try_break() {
  local lock="$1" sig="$2" tok="$3" k="$4" brk="$1.break" rc=0 why="" f name extra="" \
        start
  _suite_slot_defer_on
  _suite_slot_mkdir "$brk" || rc=$?
  if [ "$rc" -eq 1 ]; then
    _suite_slot_break_out 1 "break busy" || return
  elif [ "$rc" -ne 0 ]; then
    SUITE_SLOT_MSG="suite slot: cannot create $brk: $_SUITE_SLOT_MKDIR_ERR; nothing was run or written"
    _suite_slot_break_out 2 || return
  fi
  _SUITE_SLOT_BREAK_HELD="$brk"
  _suite_slot_gate
  _suite_slot_links "${lock%/*}" || { _suite_slot_break_out 2 || return; }
  # (2) the re-check: absent equals absent; a missing token matches only a
  # missing token. A suite.lock that is gone (or no longer a directory) has
  # moved, even when the watched state was an empty lock.
  _suite_slot_sig "$lock/beat"
  if [ ! -d "$lock" ] || [ -L "$lock" ] || [ "$_SUITE_SLOT_SIG" != "$sig" ]; then
    why=skip-beat
  else
    _suite_slot_holder "$lock" || true
    [ "$_SH_TOKEN" = "$tok" ] || why=skip-token
  fi
  [ -z "$why" ] || { _suite_slot_break_out 3 "break $why" || return; }
  # (3) bounded removal: anything besides holder and beat stops the break
  for f in "$lock"/* "$lock"/.[!.]* "$lock"/..?*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    name="${f##*/}"
    case "$name" in holder|beat) continue ;; esac
    extra="${extra:+$extra, }$name"
  done
  if [ -n "$extra" ]; then
    if [ "${_SUITE_SLOT_EXTRA_SAID:-}" != 1 ]; then
      _SUITE_SLOT_EXTRA_SAID=1
      _suite_slot_show "$extra"
      info "suite slot: not breaking $lock: it holds $_SUITE_SLOT_SHOWN, which the slot never writes; the operator removes it by hand once no suite runs in either environment" || true
    fi
    _suite_slot_break_out 1 "break skip-extra" || return
  fi
  # A signal recorded so far leaves the slot as it is: the process is ending.
  [ -z "${_SUITE_SLOT_DEFER_SIGS:-}" ] || { _suite_slot_break_out 1 || return; }
  # (4) the break line, the broken line, then holder, beat and the rmdir
  start="${_SH_START:-}"
  [[ "$start" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || start=-
  _suite_slot_clean "${_SH_PROJECT:-}" "${_SH_ISSUE:-}" "${_SH_CMD:-}" "${_SH_ENV:-}" "${_SH_TOKEN:-}"
  info "suite slot: broke a stale slot held by ${_SUITE_SLOT_C[0]}/${_SUITE_SLOT_C[1]} (${_SUITE_SLOT_C[2]}, ${_SUITE_SLOT_C[3]}, since $start, token ${_SUITE_SLOT_C[4]}): its beat did not move for $k polls" || true
  _suite_slot_utc
  _suite_slot_log "$lock" broken "$start" "$_SUITE_SLOT_UTC" - - "${_SUITE_SLOT_C[@]:0:4}" \
    "${_SUITE_SLOT_F[3]:--}"
  if ! _suite_slot_rmlock "$lock"; then
    warn "suite slot: cannot remove $lock (rmdir failed); remove it by hand once no suite runs in either environment" || true
    _suite_slot_break_out 3 || return
  fi
  _suite_slot_trace "break done"
  [ -z "${_SUITE_SLOT_DEFER_SIGS:-}" ] || { _suite_slot_break_out 1 || return; }
  # (5) take the slot; the caller writes holder and beat before (6) the
  # break lock goes, so the next breaker's re-check sees the new token
  rc=0
  _suite_slot_mkdir "$lock" || rc=$?
  if [ "$rc" -eq 0 ]; then
    SUITE_SLOT_STAGE=made
    return 0
  fi
  [ "$rc" -ne 1 ] || { _suite_slot_break_out 3 || return; }
  SUITE_SLOT_MSG="suite slot: cannot create $lock: $_SUITE_SLOT_MKDIR_ERR; nothing was run or written"
  _suite_slot_break_out 2
}

# _suite_slot_ppid — sets _SUITE_SLOT_PPID to this process's real parent
# (bash's $PPID is fixed at startup, so an orphaned subshell cannot see its
# own change): /proc/<pid>/ppid (Cygwin) or field 4 of /proc/<pid>/stat
# (Linux). Empty when neither can be read.
_suite_slot_ppid() {
  local s=""
  _SUITE_SLOT_PPID=""
  if [ -r "/proc/$BASHPID/ppid" ]; then
    read -r _SUITE_SLOT_PPID < "/proc/$BASHPID/ppid" 2>/dev/null || _SUITE_SLOT_PPID=""
  elif [ -r "/proc/$BASHPID/stat" ]; then
    read -r s < "/proc/$BASHPID/stat" 2>/dev/null || s=""
    s="${s##*) }"
    read -r _ _SUITE_SLOT_PPID _ <<< "$s"
  fi
  [[ "$_SUITE_SLOT_PPID" =~ ^[0-9]+$ ]] || _SUITE_SLOT_PPID=""
}

# _suite_slot_beat_loop <holder pid> <lock> <token> <secs> — the beat child's
# body, run as `( … ) &` (I3). It first puts 0-2 on /dev/null and closes every
# other fd it inherited (those /proc/$BASHPID/fd lists, else 3-255), so it
# never holds a pipe a $( … ) caller, bats (fd 3) or long-run.sh waits on
# (#1213). It leaves its cwd for /. Every <secs> it rewrites <lock>/beat with a
# counter, and it exits when the holder's pid no longer answers kill -0, when
# its parent is no longer the holder (pid reuse), or when the record's token
# is not its holder's (it never beats for a newer holder). A record it cannot
# read while the file is still there, or a beat it cannot write while the lock
# is still there (a sharing violation, an indexer, a drvfs hiccup), skips that
# beat only: it exits when the record or the lock is gone, so a false break
# needs STALE_POLLS failed beats in a row. TERM kills its sleep first. A
# subshell does not inherit the caller's EXIT trap, so it never runs a release.
_suite_slot_beat_loop() {
  local hp="$1" lock="$2" tok="$3" secs="$4" n=0 f fd t line rd
  set +e
  exec </dev/null >/dev/null 2>&1
  if [ -d "/proc/$BASHPID/fd" ]; then
    for f in /proc/"$BASHPID"/fd/*; do
      fd="${f##*/}"
      case "$fd" in 0|1|2|''|*[!0-9]*) continue ;; esac
      exec {fd}>&-
    done
  else
    for ((fd = 3; fd < 256; fd++)); do exec {fd}>&-; done
  fi
  cd / || true
  _SUITE_SLOT_CHILD_SLEEP=""
  trap '[ -z "$_SUITE_SLOT_CHILD_SLEEP" ] || kill "$_SUITE_SLOT_CHILD_SLEEP"; exit 0' TERM
  while :; do
    sleep "$secs" &
    _SUITE_SLOT_CHILD_SLEEP=$!
    wait "$_SUITE_SLOT_CHILD_SLEEP"
    _SUITE_SLOT_CHILD_SLEEP=""
    kill -0 "$hp" || exit 0
    _suite_slot_ppid
    [ -z "$_SUITE_SLOT_PPID" ] || [ "$_SUITE_SLOT_PPID" = "$hp" ] || exit 0
    t="" rd=0
    while IFS= read -r line; do
      case "$line" in token=*) t="${line#token=}"; break ;; esac
    done < "$lock/holder" || rd=1
    if [ "$rd" = 1 ]; then
      [ -e "$lock/holder" ] || exit 0
      continue
    fi
    [ "$t" = "$tok" ] || exit 0
    n=$((n + 1))
    # A link planted during the hold is never written through: the beat stops,
    # and every waiter refuses the link (_suite_slot_links).
    [ ! -L "$lock" ] && [ ! -L "$lock/beat" ] || exit 0
    if ! printf '%s\n' "$n" > "$lock/beat"; then
      [ -d "$lock" ] || exit 0
    fi
  done
}

# suite_slot_acquire <project> <issue|-> <cmd> — SETTER-GLOBAL: call it bare,
# after suite_slot_resolve turned the slot on. Returns
#   0  held: SUITE_SLOT_OWNED=1, DEVAGENT_SUITE_SLOT_TOKEN exported, the beat
#      child running (SUITE_SLOT_BEAT_PID); or reentrant: the env token equals
#      the record's, SUITE_SLOT_OWNED=0, and nothing is created, printed or
#      logged
#   1  busy: the wait bound passed; SUITE_SLOT_MSG holds the Busy text
#   2  refused: a symbolic link, or a create error other than EEXIST;
#      SUITE_SLOT_MSG says which
# It prints the waiting lines itself (and the break's lines). The poll's
# sleep runs in the background and is waited for, so a trapped signal runs
# its handler at once; suite_slot_release kills that sleep. A caller arms its
# EXIT trap (suite_slot_release) before calling this.
# shellcheck disable=SC2034  # setter globals
suite_slot_acquire() {
  local project="${1:-}" issue="${2:--}" cmd="${3:-}" dir lock p tok rc poll=0 count=0 \
        prev_sig="" prev_tok="" prev_us=0 now t0 deadline note_us="" touch_us="" secs \
        gap bcount=0 prev_bsig="" bremoved
  SUITE_SLOT_MSG=""
  if [ "${SUITE_SLOT_ON:-0}" != 1 ] || [ -z "${SUITE_SLOT_DIR:-}" ]; then
    SUITE_SLOT_MSG="suite slot: suite_slot_acquire needs suite_slot_resolve to have turned the slot on"
    return 2
  fi
  dir="$SUITE_SLOT_DIR"
  [ "$dir" = / ] || dir="${dir%/}"
  lock="$dir/suite.lock"
  _suite_slot_links "$dir" || return 2
  tok="${DEVAGENT_SUITE_SLOT_TOKEN:-}"
  if [[ "$tok" =~ $SUITE_SLOT_TOKEN_RE ]] && _suite_slot_holder "$lock" && [ "$_SH_TOKEN" = "$tok" ]; then
    SUITE_SLOT_OWNED=0
    return 0
  fi
  _suite_slot_clean "$project" "$issue" "$cmd" \
    "$(uname -s 2>/dev/null)${WSL_DISTRO_NAME:+/$WSL_DISTRO_NAME}"
  _SUITE_SLOT_F=("${_SUITE_SLOT_C[@]}")
  SUITE_SLOT_LOCK="$lock" _SUITE_SLOT_TAKEN_US="" _SUITE_SLOT_START=""
  _SUITE_SLOT_EXTRA_SAID=""
  _suite_slot_clock 0                # a skew starts at poll 1 at the earliest
  t0="$_SUITE_SLOT_NOW_US"
  _SUITE_SLOT_T0_US="$t0"
  deadline=$(( t0 + SUITE_SLOT_WAIT * 1000000 ))
  while :; do
    # From the mkdir to the exported token a signal is only recorded, so the
    # stage, the record, the beat child's pid and the token are all set
    # before any handler can run a release (I1).
    _suite_slot_defer_on
    if _suite_slot_mkdir "$lock"; then
      SUITE_SLOT_STAGE=made
      break
    else
      rc=$?
    fi
    _suite_slot_defer_off
    if [ "$rc" -ne 1 ]; then
      SUITE_SLOT_MSG="suite slot: cannot create $lock: $_SUITE_SLOT_MKDIR_ERR; nothing was run or written"
      return 2
    fi
    _suite_slot_links "$dir" || return 2
    poll=$((poll + 1))
    _suite_slot_clock "$poll"
    now="$_SUITE_SLOT_NOW_US"
    gap=0
    if [ "$poll" -gt 1 ] && { [ $(( now - prev_us )) -lt 0 ] \
         || [ $(( now - prev_us )) -gt $(( SUITE_SLOT_GAP_SECS * 1000000 )) ]; }; then
      gap=1
    fi
    _suite_slot_holder "$lock" || true
    _suite_slot_sig "$lock/beat"
    if [ "$poll" -gt 1 ]; then
      if [ "$_SUITE_SLOT_SIG" = unreadable ] || [ "$_SUITE_SLOT_SIG" != "$prev_sig" ] \
         || [ "$_SH_TOKEN" != "$prev_tok" ]; then
        count=0
        _suite_slot_trace "reset moved"
      elif [ "$gap" = 1 ]; then
        count=0
        _suite_slot_trace "reset gap"
      else
        count=$((count + 1))
      fi
    fi
    prev_us="$now" prev_sig="$_SUITE_SLOT_SIG" prev_tok="$_SH_TOKEN"
    _suite_slot_trace "poll $poll count=$count"
    # I7: a break lock someone else holds is counted like the beat, with the
    # same resets, and removed after twice STALE_POLLS unchanged polls. The
    # poll that removes one does not also try the break (see the header).
    bremoved=0
    if [ ! -e "$lock.break" ] && [ ! -L "$lock.break" ]; then
      bcount=0 prev_bsig=""
    else
      _suite_slot_sig "$lock.break"
      if [ "$_SUITE_SLOT_SIG" = unreadable ] || [ "$_SUITE_SLOT_SIG" != "$prev_bsig" ] || [ "$gap" = 1 ]; then
        bcount=0
      else
        bcount=$((bcount + 1))
      fi
      prev_bsig="$_SUITE_SLOT_SIG"
      if [ "$bcount" -ge $(( 2 * SUITE_SLOT_STALE_POLLS )) ]; then
        if ( trap '' TERM INT HUP; rmdir -- "$lock.break" ) 2>/dev/null; then
          info "suite slot: removed a stale break lock $lock.break (unchanged for $bcount polls)" || true
          _suite_slot_trace breaklock-removed
          bremoved=1
        fi
        bcount=0 prev_bsig=""
      fi
    fi
    if [ "$count" -ge "$SUITE_SLOT_STALE_POLLS" ] && [ "$bremoved" = 0 ]; then
      rc=0
      _suite_slot_try_break "$lock" "$prev_sig" "$prev_tok" "$count" || rc=$?
      case "$rc" in
        0) break ;;                  # taken: the record is written below
        2) return 2 ;;
        3) count=0 ;;
      esac
    fi
    _suite_slot_who
    secs=$(( (now - t0) / 1000000 ))
    [ "$secs" -ge 0 ] || secs=0
    if [ "$now" -ge "$deadline" ]; then
      SUITE_SLOT_MSG="SUITE SLOT BUSY — $lock is held by ${_SUITE_SLOT_WHO:-an unknown holder (no readable record)}; gave up after ${secs}s (suite_slot_wait_secs = $SUITE_SLOT_WAIT). Nothing was run or written. The operator can re-run it when the slot is free, or raise [defaults] suite_slot_wait_secs (#1278)."
      return 1
    fi
    if [ -z "$note_us" ] || [ $(( now - note_us )) -ge $(( SUITE_SLOT_NOTE_SECS * 1000000 )) ]; then
      note_us="$now"
      if [ -n "$_SUITE_SLOT_WHO" ]; then
        info "suite slot: waiting ${secs}s for $_SUITE_SLOT_WHO" || true
      else
        info "suite slot: waiting ${secs}s for an unknown holder (no readable record in $lock)" || true
      fi
    fi
    if [ -z "$touch_us" ] || [ $(( now - touch_us )) -ge $(( SUITE_SLOT_TOUCH_SECS * 1000000 )) ]; then
      touch_us="$now"
      heartbeat_touch script
    fi
    # shellcheck disable=SC2217  # the redirects hand the sleep no caller fd
    sleep "$SUITE_SLOT_POLL_SECS" </dev/null >/dev/null 2>&1 3>&- &
    _SUITE_SLOT_SLEEP_PID=$!
    wait "$_SUITE_SLOT_SLEEP_PID" 2>/dev/null || true
    _SUITE_SLOT_SLEEP_PID=""
  done
  # Taken: SUITE_SLOT_STAGE=made, so a signal from here on releases it.
  bounded_now_us
  _SUITE_SLOT_TAKEN_US="$BOUNDED_NOW_US"
  _suite_slot_utc
  _SUITE_SLOT_START="$_SUITE_SLOT_UTC"
  tok="$$.$(( _SUITE_SLOT_TAKEN_US / 1000000 )).$RANDOM"
  _SUITE_SLOT_MINE="$tok"
  if ! { printf 'token=%s\npid=%s\nenv=%s\nproject=%s\nissue=%s\ncmd=%s\nstart=%s\n' \
           "$tok" "$$" "${_SUITE_SLOT_F[3]}" "${_SUITE_SLOT_F[0]}" "${_SUITE_SLOT_F[1]}" \
           "${_SUITE_SLOT_F[2]}" "$_SUITE_SLOT_START" > "$lock/holder"; } 2>/dev/null; then
    _suite_slot_rmlock "$lock" || true
    SUITE_SLOT_STAGE=""
    SUITE_SLOT_MSG="suite slot: cannot write $lock/holder; nothing was run or written"
    _suite_slot_break_release
    _suite_slot_defer_off
    return 2
  fi
  SUITE_SLOT_STAGE=recorded
  { printf '0\n' > "$lock/beat"; } 2>/dev/null || true
  _suite_slot_break_release          # after a break: holder and beat are written
  p="$BASHPID"
  ( _suite_slot_beat_loop "$p" "$lock" "$tok" "$SUITE_SLOT_BEAT_SECS" ) &
  SUITE_SLOT_BEAT_PID=$!
  _suite_slot_trace "beat-child $SUITE_SLOT_BEAT_PID"
  export DEVAGENT_SUITE_SLOT_TOKEN="$tok"
  SUITE_SLOT_OWNED=1
  _suite_slot_defer_off
  return 0
}

# suite_slot_release — idempotent, returns 0, prints nothing when nothing is
# owned, and is safe as (or inside) an EXIT handler under set -e, so a caller
# arms it before suite_slot_acquire. In order (I4): stop the poll's sleep;
# kill and wait the beat child, then forget its pid; release a break lock this
# process holds (also when no slot is owned: a signal or die inside a break's
# critical section); if the record's token is ours (or the slot was made but not
# yet recorded), append the held line to slot.log (only a regular or absent
# one), remove holder and beat, and rmdir (a failure warns with the path); if
# the token is not ours, warn and touch nothing; print the release line last.
suite_slot_release() {
  local stage lock="${SUITE_SLOT_LOCK:-}" pid end_us waited held i=0
  # A signal during the release is only recorded, then re-raised at its end.
  _suite_slot_defer_on
  stage="${SUITE_SLOT_STAGE:-}"
  if [ -n "${_SUITE_SLOT_SLEEP_PID:-}" ]; then
    kill "$_SUITE_SLOT_SLEEP_PID" 2>/dev/null || true
    wait "$_SUITE_SLOT_SLEEP_PID" 2>/dev/null || true
    _SUITE_SLOT_SLEEP_PID=""
  fi
  if [ -z "$stage" ]; then
    _suite_slot_break_release
    _suite_slot_defer_off
    return 0
  fi
  SUITE_SLOT_STAGE=""
  pid="${SUITE_SLOT_BEAT_PID:-}"
  if [ -n "$pid" ]; then
    kill -TERM "$pid" 2>/dev/null || true
    # a recorded signal can end a wait early: wait until the child is reaped
    while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 50 ]; do
      wait "$pid" 2>/dev/null || true
      i=$((i + 1))
    done
    SUITE_SLOT_BEAT_PID=""
  fi
  _suite_slot_break_release || true
  bounded_now_us
  end_us="$BOUNDED_NOW_US"
  : "${_SUITE_SLOT_TAKEN_US:=$end_us}" "${_SUITE_SLOT_T0_US:=$_SUITE_SLOT_TAKEN_US}"
  waited=$(( (_SUITE_SLOT_TAKEN_US - _SUITE_SLOT_T0_US) / 1000000 ))
  held=$(( (end_us - _SUITE_SLOT_TAKEN_US) / 1000000 ))
  [ "$waited" -ge 0 ] || waited=0
  [ "$held" -ge 0 ] || held=0
  if [ "$stage" = made ] || { _suite_slot_holder "$lock" && [ "$_SH_TOKEN" = "${_SUITE_SLOT_MINE:-}" ]; }; then
    _suite_slot_utc
    _suite_slot_log "$lock" held "${_SUITE_SLOT_START:-$_SUITE_SLOT_UTC}" "$_SUITE_SLOT_UTC" \
      "$waited" "$held" "${_SUITE_SLOT_F[0]:--}" "${_SUITE_SLOT_F[1]:--}" "${_SUITE_SLOT_F[2]:--}" \
      "${_SUITE_SLOT_F[3]:--}"
    _suite_slot_rmlock "$lock" \
      || warn "suite slot: cannot remove $lock (rmdir failed); remove it by hand once no suite runs in either environment" \
      || true
  else
    warn "suite slot: $lock was taken while held (its record's token is not ours); left it as it is" || true
  fi
  SUITE_SLOT_OWNED=0
  unset DEVAGENT_SUITE_SLOT_TOKEN
  info "suite slot: waited ${waited}s, held ${held}s" || true
  _suite_slot_defer_off
  return 0
}
