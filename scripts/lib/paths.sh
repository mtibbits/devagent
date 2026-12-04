#!/usr/bin/env bash
# scripts/lib/paths.sh — path helpers. Safe to source multiple times.

# _devagent_path_canonical <path> — 0 when <path> is absolute (a leading /) and
# holds no //, /./, /../, trailing /. or /.., and no backslash: then each
# `${p%/*}` names exactly the directory `cd "$(dirname p)" && pwd` prints (U6).
# Drive-letter and backslash forms are not canonical: they take today's command.
_devagent_path_canonical() {
  case "$1" in /*) ;; *) return 1 ;; esac
  case "$1" in *//*|*/./*|*/../*|*/.|*/..|*\\*) return 1 ;; esac
  return 0
}

# #1199: the plugin root, memoised as this file is sourced, so plugin_root
# costs no subshell, cd or dirname. Plain scalar statements at source time
# (register Issue-795). Set only when this file was reached by a canonical path
# with $- holding neither P (physical cd) nor a (allexport), as <that path> minus
# its last three components (non-empty); never exported: an inherited value is
# exported, so it is dropped here, and a reader ignores one carrying the export
# attribute (#699: inherited roots ran another clone's scripts).
unset _DEVAGENT_ROOT_MEMO _DEVAGENT_ROOT_MEMO_SRC
case "$-" in
  *P*|*a*) ;;
  *) if _devagent_path_canonical "${BASH_SOURCE[0]}"; then
       _DEVAGENT_ROOT_MEMO="${BASH_SOURCE[0]%/*}"
       _DEVAGENT_ROOT_MEMO="${_DEVAGENT_ROOT_MEMO%/*}"
       _DEVAGENT_ROOT_MEMO="${_DEVAGENT_ROOT_MEMO%/*}"
       if [ -n "$_DEVAGENT_ROOT_MEMO" ]; then
         _DEVAGENT_ROOT_MEMO_SRC="${BASH_SOURCE[0]}"
       else
         unset _DEVAGENT_ROOT_MEMO
       fi
     fi ;;
esac

# _devagent_root_memo_hit — 0 when the memo is set, not exported, and was set by
# THIS definition's file (a second tree's paths.sh, sourced later, redefines
# these functions and resets the memo for that tree).
_devagent_root_memo_hit() {
  # ${v+x} first: ${v@a} on an unset v is fatal under set -u
  [ -n "${_DEVAGENT_ROOT_MEMO+x}" ] && [ -n "${_DEVAGENT_ROOT_MEMO_SRC+x}" ] || return 1
  case "${_DEVAGENT_ROOT_MEMO@a}${_DEVAGENT_ROOT_MEMO_SRC@a}" in *x*) return 1 ;; esac
  [ "$_DEVAGENT_ROOT_MEMO_SRC" = "${BASH_SOURCE[0]}" ]
}

plugin_root() {
  # The file lives at <root>/scripts/lib/paths.sh. Walk up two dirs.
  if _devagent_root_memo_hit; then
    printf '%s\n' "$_DEVAGENT_ROOT_MEMO"
    return 0
  fi
  cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd
}

# plugin_root_into <var> — #1199: plugin_root's answer in <var> (SETTER: call it
# bare), with no subshell on a memo hit; on a miss <var> is today's
# $(plugin_root) (empty if that fails, as the substitution was).
plugin_root_into() {
  if _devagent_root_memo_hit; then
    printf -v "$1" '%s' "$_DEVAGENT_ROOT_MEMO"
    return 0
  fi
  printf -v "$1" '%s' "$(plugin_root)"
}

# devagent_dir_of <var> <path> — #1199: `cd "$(dirname <path>)" && pwd` in <var>
# (SETTER: call it bare): `${path%/*}` for a canonical path (no fork), else that
# command, whose rc it returns so a set -e caller exits as before. The
# libraries' self-location lines use it when paths.sh is already sourced.
devagent_dir_of() {
  local __ddo_p="$2" __ddo_d
  if _devagent_path_canonical "$__ddo_p" && [ -n "${__ddo_p%/*}" ]; then
    printf -v "$1" '%s' "${__ddo_p%/*}"
    return 0
  fi
  __ddo_d="$(cd "$(dirname "$__ddo_p")" && pwd)" || { printf -v "$1" '%s' "$__ddo_d"; return 1; }
  printf -v "$1" '%s' "$__ddo_d"
}

# devagent_parent_into <var> <path> — #1199: a directory naming the same place
# as `dirname <path>`, in <var> (SETTER: call it bare), for a same-directory temp
# file: `${path%/*}` ("/" when that is empty) when <path> holds a / and does not
# end in one, else `$(dirname <path>)`. The string may differ from dirname's
# (a//b gives a/); the directory does not.
devagent_parent_into() {
  local __dpi_p="$2"
  case "$__dpi_p" in
    */*[!/]) __dpi_p="${__dpi_p%/*}"; printf -v "$1" '%s' "${__dpi_p:-/}" ;;
    *)       printf -v "$1" '%s' "$(dirname "$__dpi_p")" ;;
  esac
}

devagent_home() {
  echo "${DA_HOME:-$HOME/.claude/devagent}"
}

config_path() {
  echo "$(devagent_home)/config.toml"
}

state_path() {
  local project="$1"
  [[ -n "$project" ]] || { echo "state_path: project required" >&2; return 1; }
  echo "$(devagent_home)/state/${project}.toml"
}

# devagent_unattended: 0 iff DEVAGENT_UNATTENDED is set and non-empty (#961). The
# ONE reader of the marker: every script asks through this, never its own test of
# the variable. A launcher sets it in a session it starts with no person at the
# keyboard; devagent never sets it, and does not read its value. Not a trust
# boundary: any process in the session can unset it. Spec §7.3.
devagent_unattended() { [[ -n "${DEVAGENT_UNATTENDED:-}" ]]; }

secrets_dir() {
  echo "$(devagent_home)/secrets"
}

expand_tilde() {
  # ~ / ~/...  → $HOME (env var). ~user / ~user/... → that user's passwd home
  # (#82: the old `${p/#\~/$HOME}` mis-expanded ~user to ${HOME}user). An unknown
  # user (or no getent) leaves the value untouched rather than mangling it.
  # Anything not starting with a leading ~ is returned verbatim.
  local p="$1"
  # SC2088: the quoted ~ here is a case PATTERN matching a literal leading tilde
  # in the input — intentionally not an expansion.
  # shellcheck disable=SC2088
  case "$p" in
    "~"|"~/"*)
      printf '%s\n' "${p/#\~/$HOME}" ;;
    "~"*)
      local rest user home
      rest="${p#\~}"            # user[/...]
      user="${rest%%/*}"        # user
      home="$(getent passwd "$user" 2>/dev/null | cut -d: -f6 || true)"
      if [ -n "$home" ]; then
        printf '%s\n' "${home}${rest#"$user"}"
      else
        printf '%s\n' "$p"
      fi ;;
    *)
      printf '%s\n' "$p" ;;
  esac
}

# #932: script-entry heartbeat. In an unattended session, every script that
# sources this file moves <session id>/script (scripts/lib/heartbeat.sh), one
# of the progress sources `watchdog.sh check` reads. A script that must not
# count as the session's progress sets _DEVAGENT_NO_ENTRY_BEAT before sourcing.
# The statement leaves the sourcing script running, under `set -euo pipefail`,
# in the cases tests/heartbeat.bats pins ("broken tail"), and in no others by
# promise: heartbeat.sh missing (the -r test: sourcing a missing file ends a
# POSIX-mode shell), heartbeat.sh with a syntax error, a heartbeat_touch that
# reads an unbound variable (-u is off for the call and restored after it), an
# unwritable state root (one warning), an absent session id, and this file
# sourced by bare name (no directory to find heartbeat.sh in: nothing is written).
if devagent_unattended && [[ -z "${_DEVAGENT_NO_ENTRY_BEAT:-}" && -r "${BASH_SOURCE[0]%/*}/heartbeat.sh" ]]; then
  # shellcheck disable=SC1091,SC2015  # a runtime path; `|| true` is the point
  case "$-" in
    *u*) set +u
         source "${BASH_SOURCE[0]%/*}/heartbeat.sh" 2>/dev/null && heartbeat_touch script || true
         set -u ;;
    *)   source "${BASH_SOURCE[0]%/*}/heartbeat.sh" 2>/dev/null && heartbeat_touch script || true ;;
  esac
fi
