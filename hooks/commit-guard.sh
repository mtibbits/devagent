#!/usr/bin/env bash
# hooks/commit-guard.sh — #455 PreToolUse commit-discipline guard. Denies a
# `git commit` that lacks a DCO sign-off (`-s`/`--signoff`), INCLUDING
# `git commit --amend` without `-s` (the recorded sign-off-drop failure). Fires ONLY
# when a devAgent issue is active for the resolved project AND the command's cwd is
# under that project's source_dir (hook_path_under; spec 8.1 'Path containment',
# #950) — DCO is this operator's PER-PROJECT policy, not
# universal, so commits in unrelated repos pass. A signed `git commit -s` outside
# scripts/commit.sh is ALLOWED (ship.sh's #148 review/redmr-fix recovery path).
#
# CONTRACT (hook-common.sh): fail-OPEN (exit 0 allow / exit 2 deny); OPT-IN default-
# off via `commit_guard`; per-call override DEVAGENT_COMMIT_GUARD_OVERRIDE; STRING-
# MATCH only (a `-s` inside a quoted message under-matches → falsely ALLOWS, the safe
# direction; obfuscation is the accepted #352 KNOWN GAPS class). NO `set -e`.
#
# FAST PATH (#1073): a call whose raw input holds neither `commit` nor a JSON NUL escape
# exits right after reading stdin, with no parse. Otherwise one `python3` start
# (hook_json_fields_set) serves both fields, and the two matches are bash builtins, so
# the hook starts no `grep`. A command that spells `commit` only through JSON escapes of
# its letters is allowed unparsed: the same string-match gap, in the safe direction.

# The library path is a builtin computation (no subshell, no dirname): the fast path
# below starts no process (#1234).
case ${BASH_SOURCE[0]} in */*) _hc_dir=${BASH_SOURCE[0]%/*} ;; *) _hc_dir=. ;; esac
# shellcheck source=/dev/null
source "$_hc_dir/lib/hook-common.sh" 2>/dev/null || exit 0

hook_gate commit_guard || exit 0   # opt-in default-off; a fresh stamp answers (#1234)
hook_overridden DEVAGENT_COMMIT_GUARD_OVERRIDE && exit 0

input="$(hook_read_input)"

# Fast path (#1073): a call whose raw input holds neither "commit" nor a JSON NUL escape
# cannot be a commit, so it exits here, before any parse, having started no python3 and no grep. A
# parse drops a decoded NUL (as $(...) did), so "com\u0000mit" reads as "commit": that
# input takes the full path. Only a JSON escape of the word's own letters ("\u0063ommit")
# passes unparsed, and it is allowed: the string-match KNOWN GAPS direction (spec 8.1).
case $input in *commit* | *'\u0000'*) ;; *) exit 0 ;; esac

hook_json_fields_set "$input" tool_input.command cwd   # one python3 start, both fields
cmd=${HOOK_JSON_FIELDS[0]:-} cwd=${HOOK_JSON_FIELDS[1]:-}
[ -n "$cmd" ] || exit 0

# Per-call override carried in the command itself, as git-guard.sh honours it: the
# hook's own environment is the session's, so a command prefix never reaches
# hook_overridden above (#950 redmr).
case "$cmd" in
  *DEVAGENT_COMMIT_GUARD_OVERRIDE=1*) exit 0 ;;
esac

# >>> cg-match: the two string matches, bash builtins (no grep, #1073). The patterns are
# byte for byte the ones grep -qE used; Issue-1073's differential sources this block.
#
# cg_utf8_locale - is the inherited locale UTF-8? (improve run 1, bug 1). grep matched
# in the inherited locale, and so do the functions below, with one exception: under a
# locale that is not UTF-8 (unset, C, POSIX), grep's [[:space:]] is the six ASCII
# whitespace bytes and every byte >= 0x80 is a non-space non-letter, while Git Bash's
# bash regex classes 0xA0 as [[:space:]]. There each function matches under its own
# function-local LC_ALL=C with the two classes spelled out as those six bytes, which is
# grep's answer on every host, in time linear in the command (a byte rewrite of the
# command was quadratic). Measured by Issue-1073's differential.
cg_utf8_locale() {
  case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in *[Uu][Tt][Ff]-8* | *[Uu][Tt][Ff]8*) return 0 ;; esac
  return 1
}
# cg_is_commit <cmd> - is `commit` the git SUBCOMMAND? `commit` must follow `git` and
# (optionally) git's global options only, so `git commit`, `git -C <dir> commit`, `git -c k=v commit`
# match, but `git log commit` (a ref named commit), `git commit-tree`, and a bare
# `echo commit` do NOT. Exotic globals before `commit` under-match → allow (safe).
# Line by line, as grep matched: a multi-line command matches only if one of its lines
# does. A line that matches makes the whole string match too (a newline is
# [[:space:]]), so a whole-string miss is a miss, and a single-line command is never split.
cg_is_commit() {
  local re='(^|[[:space:]])git[[:space:]]+((-C[[:space:]]+[^[:space:]]+|-c[[:space:]]+[^[:space:]]+|--git-dir=[^[:space:]]+|--work-tree=[^[:space:]]+)[[:space:]]+)*commit([[:space:]]|$)'
  local s=$1 line IFS=$'\n'
  local -a lines
  if ! cg_utf8_locale; then
    local LC_ALL=C sp=$' \t\n\v\f\r'
    re=${re//'[^[:space:]]'/"[^$sp]"}; re=${re//'[[:space:]]'/"[$sp]"}
  fi
  [[ $s =~ $re ]] || return 1
  [[ $s == *$'\n'* ]] || return 0
  set -f   # no globbing in the split below
  # shellcheck disable=SC2206  # the split IS the point: one linear split on LF (IFS);
  lines=($s)                   # empty lines are dropped, and cannot match
  set +f
  for line in "${lines[@]}"; do
    [[ $line == *commit* ]] && [[ $line =~ $re ]] && return 0
  done
  return 1
}
# cg_is_signed <cmd> - already signed? `--signoff`, or a single-dash short-flag cluster
# containing a lowercase `s` (`-s`/`-sm`/`-ms`) — NOT `-S` (gpg-sign) nor `--message`/`--signoff`'s
# double-dash forms other than --signoff itself. The MANDATORY letter is lowercase `s` (so
# `-S` gpg-sign alone stays UNSIGNED), but uppercase letters may sit around it in a fused
# cluster: `-sS`/`-Ss` (DCO sign-off + gpg-sign) are correctly SIGNED (#455 redmr). The
# whole string is matched: the pattern's only separators are at its edges, so whole-string
# and line-by-line answers agree.
cg_is_signed() {
  local re='(--signoff|(^|[[:space:]])-[A-Za-z]*s[A-Za-z]*([[:space:]]|=|$))' s=$1
  if ! cg_utf8_locale; then
    local LC_ALL=C sp=$' \t\n\v\f\r'
    re=${re//'[^[:space:]]'/"[^$sp]"}; re=${re//'[[:space:]]'/"[$sp]"}
  fi
  [[ $s =~ $re ]]
}
# <<< cg-match

cg_is_commit "$cmd" || exit 0
cg_is_signed "$cmd" && exit 0

# Firing scope (per-project): active project + non-empty active_issue + cwd ⊂ source_dir
# (hook_path_under).
# The cheap active_issue read runs before the path walk.
proj="$(hook_active_project)"
[ -n "$proj" ] || exit 0
cfg="$(hook_home)/config.toml"
[ -f "$cfg" ] || exit 0
src="$(awk -F'"' -v p="$proj" '
  /^\[/ { inp = ($0 == "[project." p "]") }
  inp && $0 ~ /^[[:space:]]*source_dir[[:space:]]*=/ { print $2; exit }
' "$cfg" 2>/dev/null || true)"
[ -n "$src" ] || exit 0

active_issue="$(awk -F'"' '/^active_issue[[:space:]]*=/{print $2; exit}' \
  "$(hook_home)/state/${proj}.toml" 2>/dev/null || true)"
[ -n "$active_issue" ] || exit 0   # no active issue → not enforcing

hook_path_under "$cwd" "$src" || exit 0   # unrelated repo / no cwd -> allow (per-project policy)

# In scope, git commit, unsigned → deny.
printf 'devAgent commit-guard: this `git commit` in %s (active issue %s) has no DCO sign-off.\n' "$src" "$active_issue" >&2
printf 'Re-run with `-s` — devAgent requires `git commit -s` (a `--amend` must also carry -s; amending drops the trailer otherwise).\n' >&2
printf 'Override this single call: DEVAGENT_COMMIT_GUARD_OVERRIDE=1\n' >&2
exit 2
