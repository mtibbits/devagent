#!/usr/bin/env bash
# scripts/lib/preship-delta.sh — #1241: delta-mode preship re-verification.
#
# This file holds the opt-in's read (preship_delta_enabled) and the mode decider
# (preship_delta_mode, with the .preship-delta writer; its section is below).
# The opt-in is one key:
#
#   [project.<p>.preship] delta   a TOML boolean; true opts the project in.
#                                 Absent means false. Anything else, a TOML
#                                 string "true" included, is refused, so a
#                                 malformed opt-in reads as neither on nor off.
#                                 There is no [defaults] layer: a
#                                 [defaults.preship] table is never read.
#
# Requires paths.sh sourced first (config_path); the decider needs more, named
# in its section. Sourcing defines functions and this file's own directory
# only: with paths.sh sourced (devagent_dir_of) it starts no program, and it
# sets no shell option, reads no config, prints nothing and uses no bash >= 4
# construct.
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

# ---- the mode decider (#1241 Task 3) ---------------------------------------------
#
# preship_delta_mode decides whether this preship run may re-verify the pinned
# head by its delta from verified_head, and on delta writes
# <issue-dir>/.preship-delta. scripts/preship-preflight.sh's `mode` is its one
# caller. It needs config.sh, state.sh, active.sh, merge-forward.sh and
# preship-report.sh sourced as well, and DEVAGENT_GIT set.
#
# .preship-delta, version 1: seven LF-ended lines, K more, then two NUL-ended
# lists to EOF.
#
#   preship-delta 1
#   from <verified_head, the full id>
#   pin <the pin, the full id>
#   base <verified_head when the baseline did not move, else the id of the tree
#         that git's merge of verified_head and baseline_sha gives>
#   report <sha256 of the bound report>
#   carry <K>
#   paths <N>
#   <section> <label>     K lines: the items that may be carried, as
#                         preship-delta-check.py list prints them
#   <path>NUL             N times: the change list
#   idir <M>NUL           then <path>NUL M times: the files under the issue
#                         directory that the carry list was judged against
#
# The delta the verifier reviews as new code is `git diff <base> <pin>`. The
# change list is every path that differs between <from> and <pin>
# (`git diff --name-only -z --no-renames --ignore-submodules=none`): a rename
# shows both paths, and the files of a merged base commit are in it. The file
# stores no path of the bound report: a reader finds it by the hash
# (preship_report_locate).

# _preship_delta_full <reason> — the decider's refusal. Sets PRESHIP_DELTA_MODE
# to full and PRESHIP_DELTA_REASON to <reason> on one line: a control character,
# from a path or a state value, becomes ?. Returns 0; the caller returns 1.
# shellcheck disable=SC2034  # both are preship_delta_mode's return channel
_preship_delta_full() {
  PRESHIP_DELTA_MODE=full
  PRESHIP_DELTA_REASON="${1//[[:cntrl:]]/?}"
}

# _preship_delta_state <project> <key> <Issue-N> — sets _PRESHIP_DELTA_VALUE to
# the issue's state value, CRs dropped: state_ctx_get with the issue named, so
# never the shared slot of whichever issue is active. Empty when the key is
# unset or the read fails; each caller's reason for an empty value is a full run.
_preship_delta_state() {
  _PRESHIP_DELTA_VALUE="$(state_ctx_get "$1" "$2" "$3" 2>/dev/null)" || _PRESHIP_DELTA_VALUE=""
  _PRESHIP_DELTA_VALUE="${_PRESHIP_DELTA_VALUE//$'\r'/}"
}

# _preship_delta_git <args...> — git through DEVAGENT_GIT at the top level of the
# issue's tree (_PRESHIP_DELTA_TOP), stderr dropped. The top level, so that a
# tree below it, or diff.relative, cannot shorten a listing to that directory.
_preship_delta_git() { "$DEVAGENT_GIT" -C "$_PRESHIP_DELTA_TOP" "$@" 2>/dev/null; }

# _preship_delta_commit <rev> — sets _PRESHIP_DELTA_SHA to the full id of the
# commit <rev> names and returns 0; returns 1 when it names none, with
# _PRESHIP_DELTA_SHA_RC git's exit.
_preship_delta_commit() {
  _PRESHIP_DELTA_SHA_RC=0
  _PRESHIP_DELTA_SHA="$(_preship_delta_git rev-parse --verify --quiet "$1^{commit}")" || _PRESHIP_DELTA_SHA_RC=$?
  [ "$_PRESHIP_DELTA_SHA_RC" -eq 0 ] && [ -n "$_PRESHIP_DELTA_SHA" ]
}

# _preship_delta_ancestor <a> <b> — returns 0 when commit <a> is an ancestor of
# <b>, 1 when it is not, and 2, with the reason set, when git could not say. So
# a rebased branch is 1: its verified_head is no ancestor of the pin.
_preship_delta_ancestor() {
  local rc=0
  _preship_delta_git merge-base --is-ancestor "$1" "$2" || rc=$?
  case "$rc" in
    0|1) return "$rc" ;;
  esac
  _preship_delta_full "git merge-base exited $rc"
  return 2
}

# _preship_delta_self_path <path> — returns 0 iff <path> is one of the files that
# decide, run or instruct a delta re-verification (issue.md's condition 9; D8
# added the last four). A change list that holds one is a full run: with the
# plugin run from the working clone, the changed file would judge its own edit
# (#839). Matched by whole repo-relative path, on every project (D1).
_preship_delta_self_path() {
  case "$1" in
    scripts/preship-preflight.sh|scripts/preship-verified-head.sh) return 0 ;;
    scripts/lib/preship-delta.sh|scripts/lib/preship-delta-check.py) return 0 ;;
    scripts/lib/preship-report.sh|scripts/lib/merge-forward.sh) return 0 ;;
    agents/preship-verifier.md|commands/preship.md) return 0 ;;
    skills/core-preship/SKILL.md|scripts/step-model.sh) return 0 ;;
    scripts/lib/config.sh|scripts/dispatch-lint.sh) return 0 ;;
  esac
  return 1
}

# _preship_delta_verdict <project> <Issue-N> <scripts-dir> — runs
# preship-verified-head.sh verdict-show and reads its eight lines into
# _PRESHIP_DELTA_V_VERDICT, _HEAD, _REPORT, _MODEL, _BASELINE, _TREE and _INPUTS
# (each value as printed, - for empty). Returns 0, or 1 with _PRESHIP_DELTA_V_RC
# the script's exit when it failed. Output of any other shape reads as verdict
# none, which is how verdict-show's own header has a failed read taken.
_preship_delta_verdict() {
  local scripts="$3" out="" line="" n=0 ok=1
  _PRESHIP_DELTA_V_RC=0 _PRESHIP_DELTA_V_VERDICT="" _PRESHIP_DELTA_V_HEAD=""
  _PRESHIP_DELTA_V_REPORT="" _PRESHIP_DELTA_V_MODEL="" _PRESHIP_DELTA_V_BASELINE=""
  _PRESHIP_DELTA_V_TREE="" _PRESHIP_DELTA_V_INPUTS=""
  out="$(bash "$scripts/preship-verified-head.sh" verdict-show "$1" "$2" 2>/dev/null)" || _PRESHIP_DELTA_V_RC=$?
  [ "$_PRESHIP_DELTA_V_RC" -eq 0 ] || return 1
  while IFS= read -r line; do
    n=$((n + 1))
    line="${line//$'\r'/}"
    case "$n:${line%% *}" in
      1:verdict)  _PRESHIP_DELTA_V_VERDICT="${line#* }" ;;
      2:head)     _PRESHIP_DELTA_V_HEAD="${line#* }" ;;
      3:failed)   ;;
      4:report)   _PRESHIP_DELTA_V_REPORT="${line#* }" ;;
      5:model)    _PRESHIP_DELTA_V_MODEL="${line#* }" ;;
      6:baseline) _PRESHIP_DELTA_V_BASELINE="${line#* }" ;;
      7:tree)     _PRESHIP_DELTA_V_TREE="${line#* }" ;;
      8:inputs)   _PRESHIP_DELTA_V_INPUTS="${line#* }" ;;
      *) ok=0 ;;
    esac
  done <<<"$out"
  case "$_PRESHIP_DELTA_V_VERDICT" in
    pass|fail|unknown|none) ;;
    *) ok=0 ;;
  esac
  if [ "$ok" -ne 1 ] || [ "$n" -ne 8 ]; then _PRESHIP_DELTA_V_VERDICT=none; fi
  return 0
}

# _preship_delta_stamp <project> <issue-dir> <scripts-dir> <scratch-file> — sets
# PRESHIP_DELTA_STAMP to the model: value this dispatch will stamp, by rung 1's
# table (docs/checking-dispatch-contract.md) on step-model.sh's exit for step 17:
#   0  <tier>, or <tier> (per-issue)
#   2  inherit, or inherit (per-issue)
#   3  agent-default (preship-verifier)
# The (per-issue) forms are the contract's $prov predicate: a line of the
# script's stderr (kept in <scratch-file>) holds per-issue. The issue directory
# is always passed: without it step-model.sh reads the shared active_issue,
# which a session pinned to another issue does not own. Returns 0, or 1 on any
# other exit (_PRESHIP_DELTA_STAMP_RC), which names no stamp.
_preship_delta_stamp() {
  local scripts="$3" tier="" per=""
  PRESHIP_DELTA_STAMP="" _PRESHIP_DELTA_STAMP_RC=0
  tier="$(bash "$scripts/step-model.sh" "$1" 17 "$2" 2>"$4")" || _PRESHIP_DELTA_STAMP_RC=$?
  tier="${tier//$'\r'/}"
  if grep -q 'per-issue' "$4" 2>/dev/null; then per=" (per-issue)"; fi
  case "$_PRESHIP_DELTA_STAMP_RC" in
    0) PRESHIP_DELTA_STAMP="$tier$per" ;;
    2) PRESHIP_DELTA_STAMP="inherit$per" ;;
    3) PRESHIP_DELTA_STAMP="agent-default (preship-verifier)" ;;
    *) return 1 ;;
  esac
}

# _preship_delta_idir <issue-dir> <out> — writes the issue directory's file set
# to <out>: every entry at any depth that is not a directory, as a path relative
# to <issue-dir>, NUL-ended, in LC_ALL=C order. Sets _PRESHIP_DELTA_IDIR_N to
# their number. Returns 1 when the directory cannot be listed whole. Each
# stage's exit is checked: no pipe hides a failed find.
_preship_delta_idir() {
  local f=""
  _PRESHIP_DELTA_IDIR_N=0
  ( cd -- "$1" 2>/dev/null && find . ! -type d -print0 ) > "$2.found" 2>/dev/null || return 1
  LC_ALL=C sort -z "$2.found" > "$2.sorted" 2>/dev/null || return 1
  while IFS= read -r -d '' f; do
    printf '%s\0' "${f#./}" || return 1
    _PRESHIP_DELTA_IDIR_N=$((_PRESHIP_DELTA_IDIR_N + 1))
  done < "$2.sorted" > "$2"
}

# _preship_delta_prefix <top> <issue-dir> — sets _PRESHIP_DELTA_PREFIX to the
# issue directory's path below <top>, the tree's top level, and to empty when it
# lies outside the tree. By physical path (pwd -P): a devdoc reached through a
# symlink is where it really is. Returns 0; 1 when the issue directory is the top
# level itself, so every tracked path is in it; 2 when either cannot be entered.
_preship_delta_prefix() {
  local top="" dir=""
  _PRESHIP_DELTA_PREFIX=""
  top="$(cd -- "$1" >/dev/null 2>&1 && pwd -P)" || return 2
  dir="$(cd -- "$2" >/dev/null 2>&1 && pwd -P)" || return 2
  top="${top%/}"
  case "$dir" in
    "$top") return 1 ;;
    "$top"/*) _PRESHIP_DELTA_PREFIX="${dir#"$top"/}" ;;
  esac
  return 0
}

# _preship_delta_write <issue-dir> <from> <pin> <base> <report-sha> <K>
# <carry-file> <N> <changes-file> <M> <idir-file> — writes
# <issue-dir>/.preship-delta, version 1 (this section's header), through a temp
# file beside it and one mv: a reader sees the whole file or none. Returns 1,
# leaving no temp file, when it cannot (a directory in the file's place counts).
_preship_delta_write() {
  local out="$1/.preship-delta" tmp=""
  [ ! -d "$out" ] || return 1
  tmp="$(mktemp "$1/.preship-delta.XXXXXX" 2>/dev/null)" || return 1
  if { printf 'preship-delta 1\nfrom %s\npin %s\nbase %s\nreport %s\ncarry %s\npaths %s\n' \
         "$2" "$3" "$4" "$5" "$6" "$8" \
       && cat -- "$7" "$9" \
       && printf 'idir %s\0' "${10}" \
       && cat -- "${11}"; } > "$tmp" 2>/dev/null \
     && mv -f -- "$tmp" "$out" 2>/dev/null; then
    return 0
  fi
  rm -f -- "$tmp" 2>/dev/null
  return 1
}

# _preship_delta_decide <project> <Issue-N> <issue-dir> <scripts-dir> —
# preship_delta_mode's body: issue.md's conditions in order, then the carry list
# and the file. Returns 0 with the delta globals set, or 1 with the reason of the
# first condition that does not hold or could not be checked.
# shellcheck disable=SC2034,SC2154  # the PRESHIP_DELTA_* globals are the return channel; the MF_* and ACTIVE_TREE_DIR ones are set by the libs called here
_preship_delta_decide() {
  local project="$1" issue="$2" dir="${3%/}" scripts="$4"
  local rc=0 pin="" pin40="" by="" vh="" vh40="" tree="" st="" rel="" work=""
  local rb="" cb="" r40="" b40="" base="" basewhat="verified_head" cpath=""
  local p="" line="" n=0 k=0

  # 1. The project has opted in.
  preship_delta_enabled "$project" || rc=$?
  case "$rc" in
    0) ;;
    1) _preship_delta_full "not enabled"; return 1 ;;
    *) _preship_delta_full "preship.delta is not a boolean"; return 1 ;;
  esac

  # The pin is what step 2a recorded, never a fresh HEAD.
  _preship_delta_state "$project" preship_pin_head "$issue"
  pin="$_PRESHIP_DELTA_VALUE"
  if [ -z "$pin" ]; then _preship_delta_full "no pin"; return 1; fi

  # 2. verified_by is exactly preship.
  _preship_delta_state "$project" verified_by "$issue"
  by="$_PRESHIP_DELTA_VALUE"
  if [ "$by" != preship ]; then
    _preship_delta_show "$by"
    _preship_delta_full "verified_by is ${_PRESHIP_DELTA_SHOWN:-empty}"; return 1
  fi

  # 3. verified_head resolves, is not the pin, and is an ancestor of the pin.
  _preship_delta_state "$project" verified_head "$issue"
  vh="$_PRESHIP_DELTA_VALUE"
  if [ -z "$vh" ]; then _preship_delta_full "no verified_head"; return 1; fi
  # active_tree_resolve dies on a recorded tree that is not usable. The subshell
  # takes that exit; the bare call that follows sets the globals.
  if ! ( active_tree_resolve "$project" "$issue" ) >/dev/null 2>&1; then
    _preship_delta_full "no usable tree"; return 1
  fi
  active_tree_resolve "$project" "$issue"
  tree="$ACTIVE_TREE_DIR"
  rc=0
  _PRESHIP_DELTA_TOP="$("$DEVAGENT_GIT" -C "$tree" rev-parse --show-toplevel 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$_PRESHIP_DELTA_TOP" ]; then
    _preship_delta_full "git rev-parse exited $rc"; return 1
  fi
  if ! _preship_delta_commit "$vh"; then
    _preship_delta_show "${vh:0:7}"
    _preship_delta_full "verified_head $_PRESHIP_DELTA_SHOWN is not a commit"; return 1
  fi
  vh40="$_PRESHIP_DELTA_SHA"
  if ! _preship_delta_commit "$pin"; then
    _preship_delta_full "git rev-parse exited $_PRESHIP_DELTA_SHA_RC"; return 1
  fi
  pin40="$_PRESHIP_DELTA_SHA"
  if [ "$pin40" = "$vh40" ]; then _preship_delta_full "the pin is verified_head"; return 1; fi
  rc=0
  _preship_delta_ancestor "$vh40" "$pin40" || rc=$?
  case "$rc" in
    0) ;;
    1) _preship_delta_full "verified_head ${vh40:0:7} is not an ancestor of the pin"; return 1 ;;
    *) return 1 ;;
  esac

  # 4. verdict-show reports a pass of verified_head, on inputs that still match
  # and a clean tree (clean now too), by the model this dispatch will stamp, and
  # the report it hashed is at hand.
  if ! _preship_delta_verdict "$project" "$issue" "$scripts"; then
    _preship_delta_full "verdict-show exited $_PRESHIP_DELTA_V_RC"; return 1
  fi
  if [ "$_PRESHIP_DELTA_V_VERDICT" != pass ]; then
    _preship_delta_full "verdict $_PRESHIP_DELTA_V_VERDICT"; return 1
  fi
  if [ "$_PRESHIP_DELTA_V_HEAD" != "$vh40" ]; then
    _preship_delta_full "verdict head is not verified_head"; return 1
  fi
  if [ "$_PRESHIP_DELTA_V_INPUTS" != match ]; then _preship_delta_full "inputs changed"; return 1; fi
  if [ "$_PRESHIP_DELTA_V_TREE" != clean ]; then
    _preship_delta_full "tree dirty at the verdict"; return 1
  fi
  # The record's own predicate; a git status that fails reads dirty, as verdict reads it.
  st="$(preship_tree_state "$tree" 2>/dev/null)" || st=dirty
  if [ "$st" != clean ]; then _preship_delta_full "tree dirty now"; return 1; fi
  work="$(mktemp -d "${TMPDIR:-/tmp}/preship-delta.XXXXXX" 2>/dev/null)" || work=""
  if [ -z "$work" ]; then _preship_delta_full "cannot write .preship-delta"; return 1; fi
  _PRESHIP_DELTA_WORK="$work"
  if ! _preship_delta_stamp "$project" "$dir" "$scripts" "$work/stamp.err"; then
    case "$_PRESHIP_DELTA_STAMP_RC" in
      1) _preship_delta_full "step-model.sh exited 1" ;;
      *) _preship_delta_full "stamp (step-model exit $_PRESHIP_DELTA_STAMP_RC)" ;;
    esac
    return 1
  fi
  if [ "$_PRESHIP_DELTA_V_MODEL" != "$PRESHIP_DELTA_STAMP" ]; then
    _preship_delta_show "$_PRESHIP_DELTA_V_MODEL"
    _preship_delta_full "model $_PRESHIP_DELTA_SHOWN is not $PRESHIP_DELTA_STAMP"; return 1
  fi
  rel="$(preship_report_locate "$dir" "$_PRESHIP_DELTA_V_REPORT" 2>/dev/null)" || rel=""
  case "$rel" in
    ''|*[[:cntrl:]]*) _preship_delta_full "no report matches the record"; return 1 ;;
  esac

  # 5. The record's baseline and the state's baseline_sha both resolve. When they
  # differ, the first is an ancestor of the second and the second of the pin.
  rb="$_PRESHIP_DELTA_V_BASELINE"
  [ "$rb" != - ] || rb=""
  _preship_delta_state "$project" baseline_sha "$issue"
  cb="$_PRESHIP_DELTA_VALUE"
  if [ -z "$rb" ] || [ -z "$cb" ] || ! _preship_delta_commit "$rb"; then
    _preship_delta_full "baseline does not resolve"; return 1
  fi
  r40="$_PRESHIP_DELTA_SHA"
  if ! _preship_delta_commit "$cb"; then _preship_delta_full "baseline does not resolve"; return 1; fi
  b40="$_PRESHIP_DELTA_SHA"
  base="$vh40"
  if [ "$r40" != "$b40" ]; then
    rc=0
    _preship_delta_ancestor "$r40" "$b40" || rc=$?
    case "$rc" in
      0) ;;
      1) _preship_delta_full "recorded baseline ${r40:0:7} is not an ancestor of baseline_sha ${b40:0:7}"; return 1 ;;
      *) return 1 ;;
    esac
    rc=0
    _preship_delta_ancestor "$b40" "$pin40" || rc=$?
    case "$rc" in
      0) ;;
      1) _preship_delta_full "baseline_sha ${b40:0:7} is not an ancestor of the pin"; return 1 ;;
      *) return 1 ;;
    esac

    # 6. The baseline moved: git's own merge of verified_head and baseline_sha
    # exits 0 or 1, every conflict in it is a text conflict, and no merge driver
    # could have hidden one. Its tree is the base the delta is taken from.
    rc=0
    merge_forward_merge "$tree" "$vh40" "$b40" || rc=$?
    case "$rc" in
      0|1) ;;
      3) _preship_delta_full "a conflicted path contains a newline"; return 1 ;;
      4) _preship_delta_full "git reports a conflict but names no path"; return 1 ;;
      *) _preship_delta_full "git's merge exited $MF_MERGE_RC"; return 1 ;;
    esac
    for cpath in ${MF_CONFLICTED[@]+"${MF_CONFLICTED[@]}"}; do
      if [ "${MF_CONFLICT[$cpath]:-}" != text ]; then
        _preship_delta_full "non-text conflict in $cpath"; return 1
      fi
    done
    rc=0
    merge_forward_drivers "$tree" "$MF_MTREE" || rc=$?
    case "$rc" in
      0) ;;
      1) _preship_delta_full "merge driver: $MF_DRIVER_PATH has merge=$MF_DRIVER_VALUE"; return 1 ;;
      *) _preship_delta_full "merge driver: $MF_DRIVER_WHY"; return 1 ;;
    esac
    base="$MF_MTREE" basewhat="merge of ${b40:0:7}"
  fi

  # 7. mr.md names no merge gate (#911's one home).
  rc=0
  merge_forward_gate "$dir" || rc=$?
  case "$rc" in
    0) _preship_delta_full "merge gate at mr.md:$MF_GATE_LINE"; return 1 ;;
    1) ;;
    *) _preship_delta_full "cannot read mr.md"; return 1 ;;
  esac

  # 8. mr.md has an Evidence block, by preship-evidence.sh's own test: without
  # one, verification 4 only warns.
  rc=0
  grep -q '^## Evidence' "$dir/mr.md" 2>/dev/null || rc=$?
  case "$rc" in
    0) ;;
    1) _preship_delta_full "no Evidence block in mr.md"; return 1 ;;
    *) _preship_delta_full "cannot read mr.md"; return 1 ;;
  esac

  # The change list: every path that differs between verified_head and the pin.
  rc=0
  _preship_delta_git diff --name-only -z --no-renames --ignore-submodules=none \
    "$vh40" "$pin40" > "$work/changes" || rc=$?
  if [ "$rc" -ne 0 ]; then _preship_delta_full "git diff exited $rc"; return 1; fi

  # 9. It holds none of the files that would judge their own edit.
  while IFS= read -r -d '' p; do
    n=$((n + 1))
    if _preship_delta_self_path "$p"; then
      _preship_delta_full "the change list holds $p"; return 1
    fi
  done < "$work/changes"

  # The carry list (answer Q5): the bound report's items that the static rules
  # let a delta run carry, judged against the same listings the post-check reads.
  rc=0
  preship_report_parse "$dir/$rel" > "$work/records" 2>/dev/null || rc=$?
  if [ "$rc" -ne 0 ]; then
    _preship_delta_full "cannot list carriable items (exit $rc)"; return 1
  fi
  rc=0
  _preship_delta_git ls-tree -r -z --full-tree --name-only "$vh40" > "$work/from-tree" || rc=$?
  if [ "$rc" -eq 0 ]; then
    _preship_delta_git ls-tree -r -z --full-tree --name-only "$pin40" > "$work/pin-tree" || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then _preship_delta_full "git ls-tree exited $rc"; return 1; fi
  if ! _preship_delta_idir "$dir" "$work/idir"; then
    _preship_delta_full "cannot list carriable items (exit 1)"; return 1
  fi
  rc=0
  _preship_delta_prefix "$_PRESHIP_DELTA_TOP" "$dir" || rc=$?
  case "$rc" in
    0) ;;
    1) _preship_delta_full "nothing to carry"; return 1 ;;
    *) _preship_delta_full "cannot list carriable items (exit $rc)"; return 1 ;;
  esac
  rc=0
  python3 -I "$_PRESHIP_DELTA_LIB_DIR/preship-delta-check.py" list \
    --report "$dir/$rel" --records "$work/records" --changes "$work/changes" \
    --from-tree "$work/from-tree" --pin-tree "$work/pin-tree" --idir "$work/idir" \
    --prefix "$_PRESHIP_DELTA_PREFIX" --from "$vh40" --pin "$pin40" \
    > "$work/carry" 2>/dev/null || rc=$?
  if [ "$rc" -ne 0 ]; then
    _preship_delta_full "cannot list carriable items (exit $rc)"; return 1
  fi
  while IFS= read -r line; do k=$((k + 1)); done < "$work/carry"
  if [ "$k" -eq 0 ]; then _preship_delta_full "nothing to carry"; return 1; fi

  if ! _preship_delta_write "$dir" "$vh40" "$pin40" "$base" "$_PRESHIP_DELTA_V_REPORT" \
       "$k" "$work/carry" "$n" "$work/changes" "$_PRESHIP_DELTA_IDIR_N" "$work/idir"; then
    _preship_delta_full "cannot write .preship-delta"; return 1
  fi
  PRESHIP_DELTA_MODE="delta"
  PRESHIP_DELTA_REPORT="$rel"
  PRESHIP_DELTA_SUMMARY="from ${vh40:0:7}, $n paths, $k carriable, base $basewhat"
  return 0
}

# preship_delta_mode <project> <Issue-N> <issue-dir> <scripts-dir> —
# SETTER-GLOBAL: call it bare, as `preship_delta_mode … || true`. It checks
# issue.md's conditions in order and stops at the first that does not hold;
# anything it cannot read or run is a full run, never a delta one. Sets
#   PRESHIP_DELTA_MODE     delta | full
#   PRESHIP_DELTA_REASON   full: why, on one line (the spellings are the
#                          _preship_delta_full calls above)
#   PRESHIP_DELTA_REPORT   delta: the bound report's issue-dir-relative path
#   PRESHIP_DELTA_SUMMARY  delta: "from <vh7>, <N> paths, <K> carriable, base
#                          verified_head|merge of <b7>", for the log line
# and on delta has written <issue-dir>/.preship-delta. Returns 0 on delta and 1
# on full. <scripts-dir> holds preship-verified-head.sh and step-model.sh. It
# never dies and prints nothing; it does not remove an older .preship-delta
# (the caller does, before it calls).
# shellcheck disable=SC2034  # the PRESHIP_DELTA_* globals are the return channel
preship_delta_mode() {
  local rc=0
  PRESHIP_DELTA_MODE=full PRESHIP_DELTA_REASON="" PRESHIP_DELTA_REPORT=""
  PRESHIP_DELTA_SUMMARY="" PRESHIP_DELTA_STAMP=""
  _PRESHIP_DELTA_WORK="" _PRESHIP_DELTA_TOP=""
  _preship_delta_decide "$@" || rc=$?
  [ -z "$_PRESHIP_DELTA_WORK" ] || rm -rf -- "$_PRESHIP_DELTA_WORK"
  return "$rc"
}
