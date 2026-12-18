#!/usr/bin/env bash
# scripts/lib/preship-delta.sh — #1241: delta-mode preship re-verification.
#
# This file holds the opt-in's read (preship_delta_enabled). One key:
#
#   [project.<p>.preship] delta   a TOML boolean; true opts the project in.
#                                 Absent means false. Anything else, a TOML
#                                 string "true" included, is refused, so a
#                                 malformed opt-in reads as neither on nor off.
#                                 There is no [defaults] layer: a
#                                 [defaults.preship] table is never read.
#
# Requires paths.sh sourced first (config_path). Sourcing defines functions and
# this file's own directory only: with paths.sh sourced (devagent_dir_of) it
# starts no program, and it sets no shell option, reads no config, prints
# nothing and uses no bash >= 4 construct.
#
# Nothing here dies or prints: each function reports through setter globals and
# its return code, and the caller owns the failure policy. Call them bare, with
# `rc=0; preship_delta_enabled "$p" || rc=$?` under set -e; never inside $( … ).

# #1199: no subshell when paths.sh is already sourced (devagent_dir_of)
if declare -F devagent_dir_of >/dev/null; then
  devagent_dir_of _PRESHIP_DELTA_LIB_DIR "${BASH_SOURCE[0]}"
else
  _PRESHIP_DELTA_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

# _preship_delta_show <text> — sets _PRESHIP_DELTA_SHOWN: <text> fit for one
# message line, control characters as ? and cut at 120 characters.
_preship_delta_show() {
  _PRESHIP_DELTA_SHOWN="${1//[[:cntrl:]]/?}"
  [ "${#_PRESHIP_DELTA_SHOWN}" -le 120 ] || _PRESHIP_DELTA_SHOWN="${_PRESHIP_DELTA_SHOWN:0:120}..."
}

# _preship_delta_read <project> — the one typed read of config.toml, for
# project.<project>.preship.delta. `get` prints a TOML string verbatim, so
# config_get_project_field cannot tell delta = "true" from delta = true; this
# read keeps the type, through _toml.py's own loader and walk, as
# _suite_slot_read does (scripts/lib/suite-slot.sh). Sets _PRESHIP_DELTA_CFG
# (the config's path), _PRESHIP_DELTA_KIND and _PRESHIP_DELTA_TEXT:
#   -  absent                    T  a table
#   b  a boolean (true|false)    i  an integer
#   s  a string, verbatim        o  any other value, as its TOML literal
#   u  a value that cannot be printed on one line (a control character, or a
#      type get cannot emit); its text is empty
# Returns 0, or 2 when the config cannot be read or parsed, a missing
# config.toml included (_PRESHIP_DELTA_READ_ERR holds the reader's first line).
_preship_delta_read() {
  local p="${1:-}" out="" rc=0
  _PRESHIP_DELTA_CFG="" _PRESHIP_DELTA_KIND="" _PRESHIP_DELTA_TEXT="" _PRESHIP_DELTA_READ_ERR=""
  # config_path without its two forks when config.sh offers that (#1199)
  if declare -F _config_prime_all_cfg >/dev/null; then
    _config_prime_all_cfg
    _PRESHIP_DELTA_CFG="$_CONFIG_ALL_CFG"
  else
    _PRESHIP_DELTA_CFG="$(config_path 2>/dev/null)" || _PRESHIP_DELTA_CFG=""
  fi
  if [ -z "$_PRESHIP_DELTA_CFG" ]; then
    _PRESHIP_DELTA_READ_ERR="no config path (paths.sh is not sourced)"
    return 2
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
try:
    v = _toml._walk(data, sys.argv[3])
except KeyError:
    kind, text = "-", ""
else:
    if isinstance(v, dict):
        kind, text = "T", ""
    elif isinstance(v, bool):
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
sys.stdout.buffer.write((kind + "\t" + text + "\n").encode("utf-8"))
' "$_PRESHIP_DELTA_LIB_DIR" "$_PRESHIP_DELTA_CFG" "project.$p.preship.delta" 2>/dev/null)" || rc=$?
  out="${out//$'\r'/}"
  if [ "$rc" -ne 0 ]; then
    _preship_delta_show "${out%%$'\n'*}"
    _PRESHIP_DELTA_READ_ERR="${_PRESHIP_DELTA_SHOWN:-the reader exited $rc}"
    return 2
  fi
  # One record, <kind> TAB <text>: $( … ) took its newline, and no text holds one.
  case "$out" in
    *$'\n'*) ;;
    [-Tbisou]$'\t'*)
      _PRESHIP_DELTA_KIND="${out%%$'\t'*}" _PRESHIP_DELTA_TEXT="${out#*$'\t'}"
      return 0 ;;
  esac
  _PRESHIP_DELTA_READ_ERR="the reader printed no record for the key"
  return 2
}

# _preship_delta_bool_why <kind> <text> — sets _PRESHIP_DELTA_BOOL_WHY: empty
# when the value is absent or a TOML boolean, else why it is refused, in
# suite_slot's words (_suite_slot_bool_why; tests/preship-delta-config.bats
# holds the two to one spelling).
_preship_delta_bool_why() {
  local pre="must be true or false (a TOML boolean, unquoted), got"
  _PRESHIP_DELTA_BOOL_WHY=""
  _preship_delta_show "${2:-}"
  case "${1:-}" in
    -|b) ;;
    T) _PRESHIP_DELTA_BOOL_WHY="$pre a table" ;;
    u) _PRESHIP_DELTA_BOOL_WHY="$pre a value that cannot be printed" ;;
    s) _PRESHIP_DELTA_BOOL_WHY="$pre the string '$_PRESHIP_DELTA_SHOWN'" ;;
    *) _PRESHIP_DELTA_BOOL_WHY="$pre '$_PRESHIP_DELTA_SHOWN'" ;;
  esac
}

# preship_delta_enabled <project> — SETTER-GLOBAL: call it bare. Returns
#   0  [project.<project>.preship] delta is the TOML boolean true
#   1  it is absent, or the TOML boolean false
#   2  it is any other value (a quoted "true" included), or the config could
#      not be read: PRESHIP_DELTA_WHY names the key and says which
# PRESHIP_DELTA_WHY is empty on 0 and 1. Never dies, prints nothing.
# shellcheck disable=SC2034  # PRESHIP_DELTA_WHY is the return channel
preship_delta_enabled() {
  local p="${1:-}"
  PRESHIP_DELTA_WHY=""
  if [ -z "$p" ]; then
    PRESHIP_DELTA_WHY="preship_delta_enabled: a project is required"
    return 2
  fi
  if ! _preship_delta_read "$p"; then
    PRESHIP_DELTA_WHY="cannot read [project.$p.preship] delta from $_PRESHIP_DELTA_CFG: $_PRESHIP_DELTA_READ_ERR"
    return 2
  fi
  _preship_delta_bool_why "$_PRESHIP_DELTA_KIND" "$_PRESHIP_DELTA_TEXT"
  if [ -n "$_PRESHIP_DELTA_BOOL_WHY" ]; then
    PRESHIP_DELTA_WHY="[project.$p.preship] delta $_PRESHIP_DELTA_BOOL_WHY"
    return 2
  fi
  if [ "$_PRESHIP_DELTA_KIND" = b ] && [ "$_PRESHIP_DELTA_TEXT" = true ]; then
    return 0
  fi
  return 1
}
