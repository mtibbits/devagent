#!/usr/bin/env bash
# scripts/lib/suite-slot.sh — #1278: one full test suite per machine at a time.
#
# This file resolves the slot's configuration; the lock, the wait and the
# release build on suite_slot_resolve. Three keys (docs/configuration.md,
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
# Nothing here prints or dies: each function reports through setter globals and
# its return code, and the caller owns the failure policy. Call them bare, with
# `rc=0; suite_slot_resolve "$p" || rc=$?` under set -e; never inside $( … ).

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
# A config with no "suite_slot" in its text (and no \u escape that could spell
# one) reads every key absent without a start; so does a missing config.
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
  case "$text" in
    *suite_slot*|*'\u'*|*'\U'*) ;;
    *) for line in "$@"; do _SUITE_SLOT_KINDS+=(-) _SUITE_SLOT_TEXTS+=(""); done
       return 0 ;;
  esac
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
#   CLOCK_SKEW, TRACE, RECHECK_GATE: empty unless set (a skew <poll>:<secs>;
#   TRACE and RECHECK_GATE absolute file paths)
# shellcheck disable=SC2034  # setter globals
_suite_slot_seams() {
  local n v
  SUITE_SLOT_BEAT_SECS=30 SUITE_SLOT_POLL_SECS=30 SUITE_SLOT_STALE_POLLS=10
  SUITE_SLOT_NOTE_SECS=300 SUITE_SLOT_TOUCH_SECS=60 SUITE_SLOT_GAP_SECS=""
  SUITE_SLOT_CLOCK_SKEW="" SUITE_SLOT_TRACE="" SUITE_SLOT_RECHECK_GATE=""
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
    for n in TRACE RECHECK_GATE; do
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
