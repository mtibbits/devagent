#!/usr/bin/env bash
# hooks/lib/hook-common.sh — shared conventions for devAgent PreToolUse /
# SessionStart hooks (#453 scaffold). New hook scripts under hooks/ source this to
# inherit the #352 git-guard contract. git-guard.sh sources this file only for the
# stamp helpers (#1234); its gate stays inline (the doctor canary pins its awk).
#
# CONTRACT (every hook honors it):
#   - FAIL-OPEN. A PreToolUse hook exits 0 = allow, exit 2 = deny (stderr shown to
#     the user). A PostToolUse hook (#457) exits 0 = nothing, exit 2 = SURFACE the
#     stderr as feedback to the model — the tool has ALREADY run, so exit 2 never
#     blocks it. A SessionStart hook (#456) exits 0 and prints its stdout as context.
#     Whichever event: a hook BUG must NEVER brick the tool — EVERY error / uncertain
#     / unreadable path returns the fail-SAFE (allow / nothing); ONLY a confirmed
#     match denies-or-surfaces. Deliberately NO `set -e` in hooks.
#   - OPT-IN, DEFAULT-OFF. Each hook is gated by a `[defaults].<key>` /
#     `[project.<active>].<key>` config bool (see hook_enabled); absent/unreadable
#     ⇒ disabled. Enabling a hook never changes behavior for a session that has not
#     opted in. The four guards decide through a per-guard-and-pin stamp (hook_gate,
#     #1234); an input put in place with an old mtime can stay hidden for up to
#     HOOK_STAMP_MAX_AGE (600 s), and /devagent:doctor clears the stamps.
#   - PER-CALL OVERRIDE. A single tool call bypasses a hook by setting its override
#     env (see hook_overridden), e.g. DEVAGENT_GIT_GUARD_OVERRIDE=1.
#   - STRING-MATCH ONLY. Hooks match the raw command string; `git -C <dir> …`,
#     aliases, `bash -c '…'`, variable indirection, and compound `a && cmd` can
#     evade (or rarely over-match). This obfuscation gap is ACCEPTED and DOCUMENTED
#     (the #352 KNOWN GAPS class) — a hook is a reflex backstop, not a sandbox.
#   - TIMEOUT. hooks.json sets a 5s per-hook timeout; a timed-out hook fails OPEN.
#
# LATENCY/NOISE BUDGET: every registered PreToolUse Bash hook spawns one process on
# EVERY Bash tool call (bounded by the 5s timeout each). Keep the stack small and
# each hook's fast path allocation-free (config-miss / non-match should return
# before any subprocess). See the spec "Hooks surface" section.
#   THE STAMP RULE (#1234). A guard that is off exits from a stamp, builtins only,
#   before parsing config.toml and before reading stdin. The stamp is
#   $DA_HOME/state/hook-stamps/<key>.<pin> (<pin> = the DEVAGENT_ACTIVE_PROJECT pin,
#   else _pointer / _nopointer by whether state/_active.toml exists), one line
#   "<key> <pin> <on|off> <write-epoch>". It answers only when it is strictly newer
#   (-nt) than config.toml and state/_active.toml, its content names this key and
#   pin byte for byte, and its write time is neither in the future nor 600 s old or
#   more. Any doubt is a miss: today's full path runs and rewrites the stamp, written
#   to a temp file, backdated to the decision's start minus 2 s, and renamed in. The
#   gap: an input put in place with an old mtime (mv, cp -p, rsync -t, tar x, a sync
#   tool), a clock step, or clock skew over 2 s between the filesystem and this host
#   stays hidden for up to 600 s; /devagent:doctor clears the stamps. The test seam
#   DEVAGENT_TEST_HOOK_STAMP_SEAM runs on every slow path, before the write.

# hook_home — the devAgent state/config home (mirrors git-guard.sh's DA_HOME).
hook_home() { printf '%s\n' "${DA_HOME:-$HOME/.claude/devagent}"; }

# _hook_active_project_set — resolve the active project the #433 way: the
# DEVAGENT_ACTIVE_PROJECT env pin FIRST (the box may pin it via settings.local.json),
# then the state/_active.toml pointer. Empty (unset) ⇒ defaults-only. Leaves it in
# HOOK_ACTIVE_PROJECT: no subshell under a pin, one (the pointer awk, captured the way
# hook_active_project always captured it) when unpinned (#1234). Trailing newlines in
# the pin and in DA_HOME are stripped, as the $(...) captures this replaced did.
_hook_active_project_set() {
  local p="${DEVAGENT_ACTIVE_PROJECT:-}"
  while [[ $p == *$'\n' ]]; do p=${p%$'\n'}; done
  if [ -n "$p" ]; then
    HOOK_ACTIVE_PROJECT=$p
    return 0
  fi
  _hook_home_set
  HOOK_ACTIVE_PROJECT="$(awk -F'"' '/^active_project[[:space:]]*=/{print $2; exit}' \
    "$HOOK_HOME/state/_active.toml" 2>/dev/null || true)"
}

# _hook_home_set — hook_home's value in HOOK_HOME, without a subshell; trailing
# newlines stripped as $(hook_home) strips them (#1234).
_hook_home_set() {
  HOOK_HOME="${DA_HOME:-$HOME/.claude/devagent}"
  while [[ $HOOK_HOME == *$'\n' ]]; do HOOK_HOME=${HOOK_HOME%$'\n'}; done
}

# hook_active_project — print the active project (see _hook_active_project_set).
hook_active_project() {
  _hook_active_project_set
  printf '%s\n' "$HOOK_ACTIVE_PROJECT"
}

# hook_enabled <config-key> — 0 (enabled) iff the opt-in gate is ON for the active
# project. A LITERALLY BARE `[project.<active>].<key> = true|false` overrides a bare
# `[defaults].<key> = true`; absent/false/unreadable ⇒ 1 (disabled, the fail-safe).
# The awk mirrors git-guard.sh's gate structure with the key generalized (a bare
# `<key> = true  # note` does NOT enable — anchored `$`, the #432 strictness). A
# behavioral-equivalence canary (tests/hooks-scaffold.bats) pins hook_enabled
# git_guard == git-guard.sh's inline gate so the two never diverge.
hook_enabled() {
  local key="$1" cfg proj
  _hook_home_set; cfg="$HOOK_HOME/config.toml"   # builtin: no subshell (#1234)
  [ -f "$cfg" ] || return 1
  _hook_active_project_set; proj=$HOOK_ACTIVE_PROJECT
  # LITERAL key match (not a dynamic regex): split each line on its first `=` and
  # string-compare the trimmed LHS to the key, so a key containing a regex
  # metacharacter (`.`/`*`/`?`) cannot over-match a different line (the divergence
  # from git-guard's literal gate a dynamic-regex build would introduce). Bare-line
  # strictness preserved: the trimmed RHS must equal exactly `true`/`false` (a
  # `= true  # note` yields RHS `true  # note` ≠ `true`, so it does not enable — the
  # #432 anchored-`$` semantics, keeping parity with git-guard's reference gate).
  awk -v proj="$proj" -v key="$key" '
    /^\[/ {
      in_def  = ($0 == "[defaults]")
      in_proj = (proj != "" && $0 == "[project." proj "]")
    }
    {
      line = $0
      sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line)
      eq = index(line, "=")
      if (eq > 0) {
        k = substr(line, 1, eq - 1); v = substr(line, eq + 1)
        sub(/[[:space:]]+$/, "", k); sub(/^[[:space:]]+/, "", v)
        if (k == key) {
          if      (v == "true"  && in_proj) { pv = 1; ps = 1 }
          else if (v == "false" && in_proj) { pv = 0; ps = 1 }
          else if (v == "true"  && in_def)  { dv = 1 }
        }
      }
    }
    END { exit((ps ? pv : dv) ? 0 : 1) }
  ' "$cfg" 2>/dev/null || return 1
}

# --- Hook stamps (#1234) -----------------------------------------------------------
# The rule is in the LATENCY/NOISE BUDGET paragraph above and in the spec, section
# 8.1. Assigned unconditionally: the age bound is a constant, not an environment knob.
HOOK_STAMP_MAX_AGE=600
_HOOK_PIN_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$'
_HOOK_EPOCH_RE='^[1-9][0-9]{0,11}$'

# _hook_stamp_path_set <key> — leave the stamp's pin field in HOOK_STAMP_PIN and its
# path in HOOK_STAMP_PATH. rc 1 (both empty) when no stamp may be used: a key or pin
# outside the pin charset (traversal, and the _-led placeholders stay collision-free).
# Builtins only.
_hook_stamp_path_set() {
  local key="${1:-}" home="${DA_HOME:-$HOME/.claude/devagent}" pin="${DEVAGENT_ACTIVE_PROJECT:-}"
  HOOK_STAMP_PIN='' HOOK_STAMP_PATH=''
  [[ $key =~ $_HOOK_PIN_RE ]] || return 1
  if [ -z "$pin" ]; then
    if [ -f "$home/state/_active.toml" ]; then pin=_pointer; else pin=_nopointer; fi
  else
    [[ $pin =~ $_HOOK_PIN_RE ]] || return 1
  fi
  HOOK_STAMP_PIN=$pin
  HOOK_STAMP_PATH=$home/state/hook-stamps/$key.$pin
}

# hook_stamp_check <key> — the fast path. Builtins only (no $(...), no pipe, no
# here-string) and never reads stdin. rc 0 = fresh "off"; rc 1 = fresh "on" (counts
# only while config.toml exists); rc 2 = no usable stamp (missing, corrupt, foreign,
# stale, future, or a newer input).
hook_stamp_check() {
  local key="${1:-}" home="${DA_HOME:-$HOME/.claude/devagent}" st g p a t x now
  _hook_stamp_path_set "$key" || return 2
  st=$HOOK_STAMP_PATH
  [ -f "$st" ] || return 2
  { [ "$st" -nt "$home/config.toml" ] && [ "$st" -nt "$home/state/_active.toml" ]; } || return 2
  IFS=' ' read -r g p a t x < "$st" 2>/dev/null || return 2
  { [ "$g" = "$key" ] && [ "$p" = "$HOOK_STAMP_PIN" ] && [ -z "$x" ] && [[ $t =~ $_HOOK_EPOCH_RE ]]; } || return 2
  printf -v now '%(%s)T' -1 2>/dev/null || return 2
  [[ $now =~ $_HOOK_EPOCH_RE ]] || return 2
  (( t <= now && now - t < HOOK_STAMP_MAX_AGE )) || return 2
  case $a in
    off) return 0 ;;
    on)  [ -f "$home/config.toml" ] && return 1 ;;
  esac
  return 2
}

# hook_stamp_write <key> <on|off> <start-epoch> [<pin>] — the slow-path writer; may
# fork. Always rc 0, never writes to stdout or stderr, and on any failure leaves no
# stamp and no temp file. <start-epoch> is when the decision began (before any read);
# the stamp's mtime is start-2. <pin>, when given, is the pin field computed at that
# start: if the pointer appeared or vanished since, the name differs and nothing is
# written. <project>, when given, is the project the decision resolved: a _nopointer
# stamp is never written for a decision that read a project (a pointer that appeared
# and vanished within the decision). Writes only under an existing $DA_HOME/state.
hook_stamp_write() {
  local key="${1:-}" ans="${2:-}" start="${3:-}" want="${4:-}" resolved="${5:-}"
  local home="${DA_HOME:-$HOME/.claude/devagent}" dir st tmp now
  if [ -n "${DEVAGENT_TEST_HOOK_STAMP_SEAM:-}" ]; then
    "$DEVAGENT_TEST_HOOK_STAMP_SEAM" "$key" </dev/null >/dev/null 2>&1
  fi
  _hook_stamp_path_set "$key" || return 0
  [ -z "$want" ] || [ "$want" = "$HOOK_STAMP_PIN" ] || return 0
  [ "$HOOK_STAMP_PIN" = _nopointer ] && [ -n "$resolved" ] && return 0
  [[ $start =~ $_HOOK_EPOCH_RE ]] || return 0
  case $ans in on|off) ;; *) return 0 ;; esac
  [ -d "$home/state" ] || return 0
  dir=$home/state/hook-stamps
  st=$HOOK_STAMP_PATH
  [ -d "$st" ] && return 0
  [ -d "$dir" ] || mkdir -p -- "$dir" 2>/dev/null || return 0
  tmp=$dir/.$key.$HOOK_STAMP_PIN.$$.tmp
  printf -v now '%(%s)T' -1 2>/dev/null || return 0
  if ! { printf '%s %s %s %s\n' "$key" "$HOOK_STAMP_PIN" "$ans" "$now" > "$tmp"; } 2>/dev/null \
     || ! touch -d "@$((start - 2))" -- "$tmp" 2>/dev/null \
     || ! mv -fT -- "$tmp" "$st" 2>/dev/null; then
    rm -f -- "$tmp" 2>/dev/null
  fi
  return 0
}

# hook_gate <key> — the guards' gate: rc 0 = ON (run the body), rc 1 = OFF; the same
# polarity and answers as hook_enabled. A fresh stamp answers first; on a miss the
# start time is taken, hook_enabled decides exactly as before, and the stamp is
# rewritten.
hook_gate() {
  local key="${1:-}" start='' pin='' rc
  hook_stamp_check "$key"; rc=$?
  case $rc in 0) return 1 ;; 1) return 0 ;; esac
  printf -v start '%(%s)T' -1 2>/dev/null || start=''
  _hook_stamp_path_set "$key" && pin=$HOOK_STAMP_PIN
  HOOK_ACTIVE_PROJECT=''
  if hook_enabled "$key"; then
    hook_stamp_write "$key" on "$start" "$pin" "$HOOK_ACTIVE_PROJECT"
    return 0
  fi
  hook_stamp_write "$key" off "$start" "$pin" "$HOOK_ACTIVE_PROJECT"
  return 1
}

# hook_overridden <env-var-name> — 0 iff the named per-call override env is set to a
# non-empty value. Lets a single tool call bypass a hook.
hook_overridden() {
  local name="$1"
  [ -n "${!name:-}" ]
}

# hook_read_input — echo the hook's stdin (the PreToolUse/SessionStart JSON),
# fail-open: empty string on any read error (a downstream parse of "" also fails
# open). Never returns non-zero for an empty read.
hook_read_input() {
  cat 2>/dev/null || true
}

# hook_json_field <json> <python-key-path> — extract a STRING tool_input field
# fail-open via python3 (available; jq not assumed). Mirrors git-guard's reference
# extract `jq -r '.tool_input.command // empty'`: a string value prints as-is; a
# null / missing / non-string value (number, bool, object, array) prints EMPTY — so
# a child's natural presence test `[ -n "$cmd" ]` treats a null/absent command as
# absent, and a container value never leaks a serialized blob into a deny match.
hook_json_field() {
  local json="$1" path="$2"
  # Script via -c (so stdin is free for the JSON); path via argv[1]. Fail-open.
  printf '%s' "$json" | python3 -c '
import json, sys
try:
    cur = json.load(sys.stdin)
    for part in sys.argv[1].split("."):
        cur = cur[part]
    if isinstance(cur, str):
        sys.stdout.write(cur)
except Exception:
    pass
' "$path" 2>/dev/null || true
}

# --- Path containment (#950) -------------------------------------------------------
# The rule lives in the spec, section 8.1 "Path containment"; these two functions are
# its implementation for HOOKS. Scripts under scripts/ must NOT source this file: the
# scripts-side helper (#944) implements the same spec paragraph on its own.

# _hook_path_norm_set <path> — the string normalizer. Leaves the normalized spelling
# in HOOK_PATH_NORM (no output, no fork, so hook_path_under stays builtin-only).
# Rules, in order: (1) every \ becomes /; (2) a leading /<letter> or /<letter>/...
# becomes <letter>:/...; (3) a leading drive letter is folded to lower case;
# (4) trailing / are dropped, except that a drive root is <letter>:/ and / stays /.
# Only the drive letter ignores case. Lexical only: no . / .. / symlink resolution.
_hook_path_norm_set() {
  local p="${1:-}" re
  p=${p//\\//}                                                       # 1  every \ becomes /
  re='^/([A-Za-z])(/.*)?$'
  [[ $p =~ $re ]] && p="${BASH_REMATCH[1]}:${BASH_REMATCH[2]:-/}"    # 2  /c, /c/... -> c:/...
  re='^([A-Za-z]):(.*)$'
  [[ $p =~ $re ]] && p="${BASH_REMATCH[1],,}:${BASH_REMATCH[2]}"     # 3  fold the drive letter
  re='^[a-z]:/*$'
  if [[ $p =~ $re ]]; then p="${p:0:2}/"                             # 4a a drive root is c:/
  else while [[ $p == */ && $p != / ]]; do p=${p%/}; done; fi        # 4b drop trailing /
  HOOK_PATH_NORM="$p"
}

# hook_path_norm <path> — print the normalized spelling plus a newline; rc 0 always.
hook_path_norm() {
  _hook_path_norm_set "${1:-}"
  printf '%s\n' "$HOOK_PATH_NORM"
}

# hook_path_under <path> <root> — rc 0 when <path> is under <root> (the same
# directory or a descendant), rc 1 otherwise. No output.
#   - An empty or missing argument is under nothing (rc 1): the fail-open answer.
#   - IDENTITY FIRST. When both are directories, <path> is under <root> exactly when
#     <path> or one of its parents is the same directory as <root> (`-ef`), walking
#     P, P/.., P/../.. through the filesystem until a root (where P/.. is P). That
#     verdict is final in both directions; the string rule is not consulted. The walk
#     starts from the normalized spelling when that spelling is a directory, because
#     in Git Bash /c/.. is the MSYS root, not c:/. The 64-candidate cap is a loop
#     guard only, never a lexical bound.
#   - STRING FALLBACK, only when either one is not a directory: normalize both;
#     under = equal, or <root> followed by / (the component boundary); a root
#     (<letter>:/ or /) covers everything that starts with it.
# Builtins only: no subshell, no external command, no cd. commit-guard calls it only
# on its deny path today; it stays fork-free for hot-path callers to come (#943).
# KNOWN LIMIT: for a UNC path (\\host\share\...) whose host is unreachable, the
# existence test can outlast the 5s hook timeout (measured 5.4 s); the hook then
# fails open. Recorded as a limit; there is no string-only arm for UNC paths.
hook_path_under() {
  local path="${1:-}" root="${2:-}" c n P R
  [ -n "$path" ] && [ -n "$root" ] || return 1
  if [ -d "$path" ] && [ -d "$root" ]; then
    _hook_path_norm_set "$path"
    c="$HOOK_PATH_NORM"
    [ "$c" = "$path" ] || [ -d "$c" ] || c="$path"
    for ((n = 0; n < 64; n++)); do
      [ "$c" -ef "$root" ] && return 0
      [ "$c/.." -ef "$c" ] && return 1
      c="$c/.."
    done
    return 1
  fi
  _hook_path_norm_set "$path"; P="$HOOK_PATH_NORM"
  _hook_path_norm_set "$root"; R="$HOOK_PATH_NORM"
  [[ $P == "$R" || $P == "${R%/}"/* ]]   # a root (c:/ or /) strips to c: or "", then /
}
