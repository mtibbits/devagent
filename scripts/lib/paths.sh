#!/usr/bin/env bash
# scripts/lib/paths.sh — path helpers. Safe to source multiple times.

# _devagent_path_canonical <path> — 0 when <path> is absolute (a leading /) and
# holds no //, /./, /../, trailing /, /. or /.., and no backslash: then each
# `${p%/*}` names exactly the directory `cd "$(dirname p)" && pwd` prints under
# a logical cd (U6; a trailing / would make ${p%/*} the path itself, where
# dirname names its parent). Drive-letter and backslash forms are not
# canonical: they take today's command.
_devagent_path_canonical() {
  case "$1" in /*) ;; *) return 1 ;; esac
  case "$1" in *//*|*/./*|*/../*|*/|*/.|*/..|*\\*) return 1 ;; esac
  return 0
}

# _devagent_root_fast <var> — #1199: the plugin root in <var> with no subshell,
# cd or dirname: this definition's file (${BASH_SOURCE[0]}, the path paths.sh
# was sourced by) minus its last three components, when that path is canonical,
# the result is non-empty and $- holds no P (a physical cd resolves symlinks).
# Returns 1 otherwise, setting nothing: the caller runs today's cd-and-pwd.
# Derived on every call, so no global holds it (nothing to inherit or export:
# #699, inherited roots ran another clone's scripts), and a second tree's
# paths.sh, sourced later, answers for that tree.
_devagent_root_fast() {
  case "$-" in *P*) return 1 ;; esac
  _devagent_path_canonical "${BASH_SOURCE[0]}" || return 1
  local __drf_r="${BASH_SOURCE[0]%/*}"
  __drf_r="${__drf_r%/*}"; __drf_r="${__drf_r%/*}"
  [ -n "$__drf_r" ] || return 1
  printf -v "$1" '%s' "$__drf_r"
}

plugin_root() {
  # The file lives at <root>/scripts/lib/paths.sh. Walk up two dirs.
  local __pr_r
  if _devagent_root_fast __pr_r; then
    printf '%s\n' "$__pr_r"
    return 0
  fi
  cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd
}

# plugin_root_into <var> — #1199: plugin_root's answer in <var> (SETTER: call it
# bare), with no subshell on the fast path; otherwise <var> is today's
# $(plugin_root) (empty if that fails, as the substitution was).
plugin_root_into() {
  _devagent_root_fast "$1" && return 0
  printf -v "$1" '%s' "$(plugin_root)"
}

# devagent_dir_of <var> <path> — #1199: `cd "$(dirname <path>)" && pwd` in <var>
# (SETTER: call it bare): `${path%/*}` for a canonical path outside set -P (no
# fork), else that command, whose rc it returns so a set -e caller exits as
# before (under set -P the command's physical cd resolves symlinks, as
# _devagent_root_fast's guard). The libraries' self-location lines use it when
# paths.sh is already sourced.
devagent_dir_of() {
  local __ddo_p="$2" __ddo_d
  if [[ $- != *P* ]] && _devagent_path_canonical "$__ddo_p" && [ -n "${__ddo_p%/*}" ]; then
    printf -v "$1" '%s' "${__ddo_p%/*}"
    return 0
  fi
  __ddo_d="$(cd "$(dirname "$__ddo_p")" && pwd)" || { printf -v "$1" '%s' "$__ddo_d"; return 1; }
  printf -v "$1" '%s' "$__ddo_d"
}

# devagent_parent_into <var> <path> — #1199: a directory naming the same place
# as `dirname <path>`, in <var> (SETTER: call it bare), for a same-directory temp
# file: `${path%/*}` ("/" when that is empty) when <path> holds a /, no
# backslash (Git Bash's dirname splits on it too), and does not end in /, else
# `$(dirname <path>)`. The string may differ from dirname's (a//b gives a/);
# the directory does not. ci.sh and devdoc-repo.sh locate themselves by the
# same rule.
devagent_parent_into() {
  local __dpi_p="$2"
  if [[ $__dpi_p == */*[!/] && $__dpi_p != *\\* ]]; then
    __dpi_p="${__dpi_p%/*}"; printf -v "$1" '%s' "${__dpi_p:-/}"
  else
    printf -v "$1" '%s' "$(dirname "$__dpi_p")"
  fi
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
