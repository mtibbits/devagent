#!/usr/bin/env bash
# scripts/lib/config.sh — read ~/.claude/devagent/config.toml.
# Requires paths.sh and io.sh sourced first.
# #1279: hooks/lib/rehydrate.sh answers where.sh's config reads (_toml.py where-read)
# and expand_tilde; change both together (tests/session-rehydrate-equiv.bats).

_config_toml() {
  local _root
  plugin_root_into _root   # #1199: no subshell on the canonical-path fast path
  python3 "$_root/scripts/lib/_toml.py" "$@"
}

config_load() {
  local f
  f="$(config_path)"
  [[ -f "$f" ]] || die "config not found at $f (run /devagent:init <project>)"
  _config_toml validate "$f" || die "config at $f is not valid TOML"
}

config_get() {
  local key="$1"
  # #1199: the run-wide prime answers with get's exact stdout (rc 1 silent for
  # an absent key); a key it cannot answer reads per key, as before
  if _config_prime_all_get "$key"; then
    [ "$_CONFIG_ALL_RC" = 0 ] || return 1
    printf '%s\n' "$_CONFIG_ALL_VAL"
    return 0
  fi
  _config_toml get "$(config_path)" "$key"
}

config_get_default() {
  config_get "defaults.$1"
}

# _config_field_is_path <field> — #82: path-typed project fields are
# tilde-expanded at the source, so every consumer gets a usable path (previously
# left literal at 21 call sites). This whitelist is the single source of truth
# for which project fields are filesystem paths; config_get_project_field and
# config_get_project_field_each (#664) both ask it.
_config_field_is_path() {
  case "$1" in
    source_dir|devdoc_dir|worktree_root|build_dir|paths.*) return 0 ;;
    *) return 1 ;;
  esac
}

# ---- #664: the source_dir hand-forward (C3) ----------------------------------
# active_guard_scope reads the resolved project's source_dir on its fast path and
# hands that value forward IN THIS SHELL, so any later config_get_project_field
# <that project> source_dir in the same shell (a PROTECTED script's own read, or
# active_tree_resolve's) costs no spawn:
#   _CONFIG_SRC_HANDOFF_KEY  <project> US ${DA_HOME:-} US ${HOME:-}, taken at set
#                            time (US = $'\x1f'), so a later read for another
#                            project, or under another config home, misses
#   _CONFIG_SRC_HANDOFF_DIR  that read's stdout, as $( … ) captured it (rc 0 only)
# A relative DA_HOME or HOME hands nothing forward: config_path resolves it
# against $PWD, so after a cd the same key string would name another config.
# NEVER exported: an inherited value would cross into children that resolve a
# different project (register Issue-570, the #570 stale-env class). The read
# side therefore ignores a pair carrying the export attribute, and a child
# process never sees one. Writers: active_guard_scope only, which clears the
# pair on entry. Staleness sits in one place: config.toml edited between the
# guard and a later read in the SAME process (no script writes source_dir).
config_src_handoff_set() {
  unset _CONFIG_SRC_HANDOFF_KEY _CONFIG_SRC_HANDOFF_DIR
  _config_home_abs || return 0
  _CONFIG_SRC_HANDOFF_KEY="$1"$'\x1f'"${DA_HOME:-}"$'\x1f'"${HOME:-}"
  _CONFIG_SRC_HANDOFF_DIR="$2"
}
config_src_handoff_clear() {
  unset _CONFIG_SRC_HANDOFF_KEY _CONFIG_SRC_HANDOFF_DIR
}
# _config_home_abs: 0 when DA_HOME and HOME (each when set) are absolute; the
# handoff and the #1046 prime memo store nothing otherwise.
_config_home_abs() {
  local v
  for v in "${DA_HOME:-/}" "${HOME:-/}"; do
    case "$v" in /*|[A-Za-z]:[/\\]*) ;; *) return 1 ;; esac
  done
}
# _config_src_handoff_hit <project> — rc 0 when the pair is set, not exported,
# and keyed on <project> under the current DA_HOME and HOME
_config_src_handoff_hit() {
  # ${v+set} first: ${v@a} on an unset v is fatal under set -u
  [ -n "${_CONFIG_SRC_HANDOFF_KEY+set}" ] && [ -n "${_CONFIG_SRC_HANDOFF_DIR+set}" ] || return 1
  case "${_CONFIG_SRC_HANDOFF_KEY@a}${_CONFIG_SRC_HANDOFF_DIR@a}" in *x*) return 1 ;; esac
  [ "$_CONFIG_SRC_HANDOFF_KEY" = "$1"$'\x1f'"${DA_HOME:-}"$'\x1f'"${HOME:-}" ]
}

config_get_project_field() {
  local project="$1" field="$2"
  [[ -n "$project" && -n "$field" ]] || {
    echo "config_get_project_field: project and field required" >&2
    return 2
  }
  # #664: the scope guard's source_dir, handed forward in this shell (C3)
  if [ "$field" = source_dir ] && _config_src_handoff_hit "$project"; then
    printf '%s\n' "$_CONFIG_SRC_HANDOFF_DIR"
    return 0
  fi
  local val k="$project"$'\x1f'"$field"
  # #1046: a primed key answers from this shell's memo (no spawn, no stderr);
  # rc 1 as get's for an absent, table or unprintable value
  if _config_prime_live _CONFIG_PRIME_ID && [ -n "${_CONFIG_PRIME_RC[$k]+x}" ]; then
    [ "${_CONFIG_PRIME_RC[$k]}" = 0 ] || return 1
    val="${_CONFIG_PRIME_VAL[$k]}"
  elif _config_prime_all_get "project.${project}.${field}"; then
    # #1199: the run-wide prime; what $( config_get ) would capture
    [ "$_CONFIG_ALL_RC" = 0 ] || return 1
    val="$_CONFIG_ALL_VAL"
    while [[ $val == *$'\n' ]]; do val=${val%$'\n'}; done
  else
    # Preserve config_get's exit code so callers' `|| true` / `|| echo <fallback>`
    # still fire on a missing field (#82).
    val="$(config_get "project.${project}.${field}")" || return $?
  fi
  if _config_field_is_path "$field"; then
    expand_tilde "$val"
  else
    printf '%s\n' "$val"
  fi
}

# config_analyze_family <project> — #692: the project's step-13 analyzer family, for
# analyze.sh and preship-evidence.sh, so the two cannot answer it differently. Prints
# the `analyze` value as it stands (an unknown one too: the caller judges it), or
# `cmake` when the key is absent or empty (#55). rc 1 with no output when the key is
# there and cannot be read (a table), or the config cannot: never a guess. The second
# lookup, which tells absent (list-keys rc 1) from unreadable, runs only when the read
# failed.
config_analyze_family() {
  local val rc=0
  if val="$(config_get_project_field "$1" analyze 2>/dev/null)"; then
    printf '%s\n' "${val:-cmake}"
    return 0
  fi
  config_list_keys "$(config_path)" "project.$1.analyze" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || return 1
  echo cmake
}

# config_get_project_field_each <field> — #664: what config_get_project_field
# <name> <field> yields for EVERY configured project, in one python3 spawn
# (_toml.py get-each) where today's loop made one per project. SETTER-GLOBALS:
# call it bare, never inside $( … ) (register Issue-282/120). It resets, then
# sets, parallel arrays in config_list_projects' order:
#   CONFIG_EACH_NAMES[i]   the project name (empty names dropped, as callers drop
#                          them; a quoted top-level ["project.x"] yields its
#                          phantom x, as config_list_projects does)
#   CONFIG_EACH_RCS[i]     the rc of config_get_project_field <name> <field>: 0, 1, 2
#   CONFIG_EACH_VALUES[i]  its stdout as $( … ) captures it ("" unless rc 0);
#                          path fields tilde-expanded (_config_field_is_path)
#   CONFIG_EACH_ERR        rc 2 only: the enumeration's captured output
# rc 0 arrays set (possibly empty); rc 2 the enumeration failed (arrays empty) —
# distinct from "no projects" (register Issue-314).
# Any get-each failure falls back to the REFERENCE path, today's loop
# (`set -o pipefail; config_list_projects 2>&1`, then one config_get_project_field
# per name; 2+N spawns). get-each's stderr is discarded: on its rc 2 (an
# unreadable config) the fallback is silent, because the reference path reports
# the same failure in CONFIG_EACH_ERR; on any other rc, or a record not framed
# `^[01]<TAB>`, it warns once, then falls back. On the guard's undecidable leg
# that warning is a second stderr line beside the spec §7.5 one; it fires only
# on a config get-each cannot frame. The records are split by
# _config_each_records (below), which config_prime_each (#1046) shares. #1199:
# a CR or LF value rides get-each's E record; one whose text ends in CR once
# trailing LFs go (code R) is read per key, one config_get_project_field each.
# config_get_many (#795, below) splits get-many's records the same way, through
# _config_many_records.
config_get_project_field_each() {
  local field="${1:-}" out="" rc=0 i name val is_path=1
  CONFIG_EACH_NAMES=() CONFIG_EACH_RCS=() CONFIG_EACH_VALUES=() CONFIG_EACH_ERR=""
  if [ -z "$field" ]; then
    CONFIG_EACH_ERR="config_get_project_field_each: field required"
    echo "$CONFIG_EACH_ERR" >&2
    return 2
  fi
  out="$(_config_toml get-each "$(config_path)" project "$field" 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ] && _config_each_records "$out"; then
    _config_field_is_path "$field" || is_path=0
    for i in "${!_CONFIG_REC_CODES[@]}"; do
      name="${_CONFIG_REC_NAMES[$i]}" val="${_CONFIG_REC_VALUES[$i]}" rc="${_CONFIG_REC_CODES[$i]}"
      [ -n "$name" ] || continue
      if [ "$rc" = R ]; then
        # #1199: a value $( … ) captures by platform: read it per key, as the
        # reference path would
        rc=0; val="$(config_get_project_field "$name" "$field" 2>/dev/null)" || rc=$?
        [ "$rc" -eq 0 ] || val=""
      elif [ "$rc" = 0 ] && [ "$is_path" -eq 1 ] && [ "${val:0:1}" = "~" ]; then
        val="$(expand_tilde "$val")"
      fi
      CONFIG_EACH_NAMES+=("$name"); CONFIG_EACH_RCS+=("$rc"); CONFIG_EACH_VALUES+=("$val")
    done
    return 0
  fi
  CONFIG_EACH_NAMES=() CONFIG_EACH_RCS=() CONFIG_EACH_VALUES=()
  [ "$rc" -eq 2 ] || warn "config_get_project_field_each: get-each failed (rc $rc); falling back to per-project reads"
  local projects p prc
  # explicit pipefail: config_list_projects pipes _config_toml through awk, so
  # without it a parser failure exits 0 and reads as "no projects configured"
  projects="$(set -o pipefail; config_list_projects 2>&1)" || {
    CONFIG_EACH_ERR="$projects"
    return 2
  }
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    prc=0; val="$(config_get_project_field "$p" "$field" 2>/dev/null)" || prc=$?
    [ "$prc" -eq 0 ] || val=""
    CONFIG_EACH_NAMES+=("$p"); CONFIG_EACH_RCS+=("$prc"); CONFIG_EACH_VALUES+=("$val")
  done <<< "$projects"
  return 0
}

# _config_rec_decode <escaped> — #1199: an E record's field decoded by
# `printf -v … %b` only (never eval, source or echo -e: values are data), in
# _CONFIG_REC_RAW (the text get prints) and _CONFIG_REC_DEC (that text as
# `$( get )` captures it: trailing LFs removed). SETTER: call it bare. Code 0 in
# _CONFIG_REC_DEC_CODE, or R (and _CONFIG_REC_DEC empty) when the captured text
# ends in CR: Git Bash's $( … ) also strips a CR before a trailing LF and Linux
# keeps it, so such a value is read per key (U3), never answered from a batch or
# the run memo.
_config_rec_decode() {
  printf -v _CONFIG_REC_RAW '%b' "$1"
  _CONFIG_REC_DEC="$_CONFIG_REC_RAW"
  while [[ $_CONFIG_REC_DEC == *$'\n' ]]; do _CONFIG_REC_DEC=${_CONFIG_REC_DEC%$'\n'}; done
  _CONFIG_REC_DEC_CODE=0
  [[ $_CONFIG_REC_DEC != *$'\r' ]] || _CONFIG_REC_DEC_CODE=R _CONFIG_REC_DEC=""
}

# _config_each_records <get-each stdout> — #1046: split get-each's records into
# the setter-globals _CONFIG_REC_CODES[], _CONFIG_REC_NAMES[] and
# _CONFIG_REC_VALUES[] (the value text as printed: never tilde-expanded), one
# entry per record, in order. Codes: 0 and 1 as printed; an E record (#1199)
# becomes 0 with its decoded value, or R (value empty: read that key per key)
# by _config_rec_decode. rc 1 when a record is not framed
# <0|1|E><TAB><name><TAB>[value] with a 1 record's value empty (the arrays are
# then partial: discard them). Lines come from mapfile and fields from
# parameter expansion, never an IFS read (register Issue-782: a TAB-delimited
# read collapses an empty field). The one splitter for
# config_get_project_field_each (#664) and config_prime_each.
_config_each_records() {
  local line rest code val
  local -a recs=()
  _CONFIG_REC_CODES=() _CONFIG_REC_NAMES=() _CONFIG_REC_VALUES=()
  # no records prints nothing; a here-string of "" would read as one empty line
  [ -z "$1" ] || mapfile -t recs <<< "$1"
  for line in "${recs[@]}"; do
    code="${line%%$'\t'*}"
    rest="${line#*$'\t'}"
    # framing: <code><TAB><name><TAB>[value]; anything else is malformed
    if [ "$code" = "$line" ] || [[ "$rest" != *$'\t'* ]]; then return 1; fi
    val="${rest#*$'\t'}"
    case "$code" in
      0) ;;
      1) [ -z "$val" ] || return 1 ;;
      E) _config_rec_decode "$val"; code="$_CONFIG_REC_DEC_CODE" val="$_CONFIG_REC_DEC" ;;
      *) return 1 ;;
    esac
    _CONFIG_REC_CODES+=("$code") _CONFIG_REC_NAMES+=("${rest%%$'\t'*}") _CONFIG_REC_VALUES+=("$val")
  done
  return 0
}

# _config_many_records <get-many stdout> <dotted>... — #1046: split get-many's
# records into _CONFIG_REC_CODES[] and _CONFIG_REC_VALUES[], one entry per
# <dotted>, in order (the setter-globals _config_each_records fills; E becomes
# 0 or R as there). rc 1 unless there is exactly one record per key, each
# framed <0|1|E><TAB><that key><TAB>[value] with a 1 record's value empty (the
# arrays are then partial: discard them). Register Issue-782 as above. The one
# splitter for config_get_many (#795) and config_prime_keys.
_config_many_records() {
  local out="$1" line rest code val k i=0
  local -a recs=()
  shift
  _CONFIG_REC_CODES=() _CONFIG_REC_NAMES=() _CONFIG_REC_VALUES=()
  # no records prints nothing; a here-string of "" would read as one empty line
  [ -z "$out" ] || mapfile -t recs <<< "$out"
  [ "${#recs[@]}" -eq "$#" ] || return 1
  for k in "$@"; do
    line="${recs[$i]}"; i=$((i + 1))
    code="${line%%$'\t'*}"
    rest="${line#*$'\t'}"
    val="${rest#"$k"$'\t'}"
    # framing: <code><TAB><this key><TAB>[value]; anything else is malformed
    # (a line with no TAB cannot start <key><TAB> either)
    [ "$val" != "$rest" ] || return 1
    case "$code" in
      0) ;;
      1) [ -z "$val" ] || return 1 ;;
      E) _config_rec_decode "$val"; code="$_CONFIG_REC_DEC_CODE" val="$_CONFIG_REC_DEC" ;;
      *) return 1 ;;
    esac
    _CONFIG_REC_CODES+=("$code") _CONFIG_REC_VALUES+=("$val")
  done
}

# ---- #1046: the prime memo -----------------------------------------------------
# A path that reads many keys in one process (trust_entry_check, a tracker
# transition, portfolio.sh) primes them with ONE batched read; its readers stay
# as they were: config_get_project_field, config_list_projects and
# config_list_keys answer from the memo and fall to today's per-key read on any
# miss. SETTER-GLOBALS: call every prime bare, never inside $( … ) (register
# Issue-282/120). A reader in $( … ) or < <( … ) sees this shell's memo; a child
# process never does.
#   _CONFIG_PRIME_ID          the identity the value memo was stored under:
#                             ${DA_HOME:-} US ${HOME:-} (US = $'\x1f'; the two
#                             decide config_path)
#   _CONFIG_PRIME_RC[k]       k = <project> US <field>: get's rc, 0 or 1 only
#   _CONFIG_PRIME_VAL[k]      get's stdout as $( … ) captures it (rc 0), raw:
#                             tilde expansion stays in the reader's tail
#   _CONFIG_PRIME_NAMES[]     config_list_projects' non-empty names, in its order
#   _CONFIG_PRIME_NAMES_SET   1 when config_prime_each stored _CONFIG_PRIME_NAMES
#   _CONFIG_PRIME_LK_ID       the identity the list-keys memo was stored under
#   _CONFIG_PRIME_LK_RC[k]    k = <file> US <table>: list-keys' rc, 0 to 3
#   _CONFIG_PRIME_LK_KEYS[k]  its stdout as $( … ) captures it (rc 0)
# The #664 hand-forward rules hold (config_src_handoff_set above): NEVER
# exported, and a reader ignores a sentinel carrying the export attribute;
# nothing is stored under a relative DA_HOME or HOME (config_path would follow
# a cd). The arrays are declared by a prime, never at source time (register
# Issue-795), and a reader indexes none unless its sentinel is set, unexported
# and equal to the current identity, so an unprimed read under set -u is
# today's. A batch that fails or cannot be framed stores nothing and has no
# per-key fallback of its own: each later read is today's read; a key whose
# record splits to R (#1199) is not stored, so its read is per key too, with no
# warning. It is silent on
# the batch's rc 2 (an unreadable config: each read reports it as today) and
# otherwise warns once, `<prime>: <verb> failed (rc <N>); reading per key`. A
# hit prints nothing on stderr, where a read of a table-valued or unprintable
# key printed _toml.py's line. Windows do not nest: config_prime_each and
# config_prime_keys clear everything first (#1199's run memo included);
# config_prime_list_keys replaces only the list-keys memo. Each owner clears
# before it returns, or exits. Staleness sits in one place: config.toml or a
# listed file edited inside one owner's window. (#1199's run-wide memo, below,
# is not cleared by an owner: it re-reads config.toml's text on every hit.)

# _config_prime_live <sentinel>: 0 when that memo's sentinel (_CONFIG_PRIME_ID,
# _CONFIG_PRIME_LK_ID or #1199's _CONFIG_PRIME_ALL_ID) is set, not exported, and
# stored under the current DA_HOME and HOME.
_config_prime_live() {
  # ${v+x} first: ${v@a} on an unset v is fatal under set -u
  [ -n "${!1+x}" ] || return 1
  case "${!1@a}" in *x*) return 1 ;; esac
  [ "${!1}" = "${DA_HOME:-}"$'\x1f'"${HOME:-}" ]
}

# config_prime_clear: drop everything primed (the sentinels first), the #1199
# run memo included.
config_prime_clear() {
  unset _CONFIG_PRIME_ID _CONFIG_PRIME_LK_ID _CONFIG_PRIME_ALL_ID
  unset _CONFIG_PRIME_RC _CONFIG_PRIME_VAL _CONFIG_PRIME_NAMES _CONFIG_PRIME_NAMES_SET \
    _CONFIG_PRIME_LK_RC _CONFIG_PRIME_LK_KEYS _CONFIG_PRIME_ALL _CONFIG_PRIME_ALL_TEXT
}

# ---- #1199: the run-wide prime --------------------------------------------------
# config_is_project, which every entry point that names a project calls bare,
# primes the WHOLE config.toml in one `_toml.py dump`, in its caller's shell;
# config_get, config_get_project_field and config_list_projects then answer
# from that memo for the rest of the run. Unlike the #1046 windows it is not
# cleared by its owner: every hit re-reads config.toml's text and answers only
# while it equals the text the dump was taken from, so a write from this shell,
# a $( … ), a child, another process or a hand edit is seen at the next read
# (the residual: a change that only adds trailing LFs or NUL bytes, which
# $(<f) does not show; neither changes a parseable file's values).
#   _CONFIG_PRIME_ALL[<dotted>]  0<text> (the text get prints; an E record is
#                                decoded once, as it is stored) or R (read per
#                                key: dump's R, or an E whose capture ends in
#                                CR, U3), for each walkable key (not stored: an
#                                empty dotted, and a dotted that is exactly @
#                                or *, which read per key: register
#                                Issue-795/S3)
#   _CONFIG_PRIME_ALL_TEXT       config.toml's text, $(<f), before the dump
#   _CONFIG_PRIME_ALL_ID         ${DA_HOME:-} US ${HOME:-} (the #1046 sentinel
#                                form; the config path derives from them),
#                                assigned last
#   _CONFIG_PRIME_NAMES[], _CONFIG_PRIME_NAMES_SET   config_list_projects'
#                                non-empty names, shared with config_prime_each
# The #1046 rules hold: never exported (a sentinel carrying the export
# attribute is ignored; nothing is stored under set -a), nothing stored under a
# relative or LF-bearing DA_HOME or HOME, arrays declared by the prime, never at
# source time, and config-text subscripts used only in ${A[$k]} / ${A[$k]+x}
# and quoted assignments (never [[ -v ]], unset 'A[…]' or arithmetic). A #1046
# window still clears everything on entry, so reads after it go per key, and a
# prime never clears a live window: it starts nothing until the window closes.
# A prime taken inside $( … ) (active.sh's project resolver, …) is paid and lost:
# "bare, never in $( … )" is a rule for callers, not an invariant.

# _config_prime_all_cfg — the config path in _CONFIG_ALL_CFG, as config_path
# prints it under the prime's conditions, without its two forks.
_config_prime_all_cfg() {
  _CONFIG_ALL_CFG="${DA_HOME:-${HOME:-}/.claude/devagent}/config.toml"
}

# _config_prime_all_live — 0 when the run memo's sentinel is live (as
# _config_prime_live judges the #1046 ones) and config.toml's text still
# equals the text it was primed from.
_config_prime_all_live() {
  _config_prime_live _CONFIG_PRIME_ALL_ID || return 1
  _config_prime_all_cfg
  local t
  { t=$(<"$_CONFIG_ALL_CFG"); } 2>/dev/null || return 1
  [ "$t" = "${_CONFIG_PRIME_ALL_TEXT-}" ]
}

# _config_prime_all_get <dotted> — SETTER: _CONFIG_ALL_RC (0 or 1) and
# _CONFIG_ALL_VAL (the text `get <dotted>` prints, without print's LF). Returns
# 0 with an answer: a 0 record is rc 0; a key not in the memo is rc 1, as get's
# silent KeyError. Returns 1 when the caller must read per key: no live memo,
# an R record, or an empty dotted or exactly @ or *. The two setter globals are
# plain assignments: under a `set -a` turned on after the prime they are
# exported, so the last value read reaches children (the memo itself never is;
# #1046's _CONFIG_REC_* behave the same).
_config_prime_all_get() {
  local k="${1-}" v
  [ -n "$k" ] || return 1
  case "$k" in @|\*) return 1 ;; esac
  _config_prime_all_live || return 1
  if [ -z "${_CONFIG_PRIME_ALL[$k]+x}" ]; then
    _CONFIG_ALL_RC=1 _CONFIG_ALL_VAL=""
    return 0
  fi
  v="${_CONFIG_PRIME_ALL[$k]}"
  case "$v" in 0*) ;; *) return 1 ;; esac
  _CONFIG_ALL_RC=0 _CONFIG_ALL_VAL="${v#0}"
}

# config_prime_all — prime the run memo from one `_toml.py dump`. A bare
# SETTER: returns 0; never call it inside $( … ). Starts nothing while the run
# memo is live, while a #1046 window is live, under a relative or LF-bearing
# DA_HOME or HOME, under set -a, or when config.toml cannot be read. Stores
# only when the dump exits 0, config.toml's text is the same before and after
# it, and every record frames; else stores nothing, silent on the dump's rc 2
# (an unreadable config: each read reports it as today) and rc 3 (a key or
# table path it cannot frame: config_is_project then reads list-tables, one
# start more) and on a text that changed under it, and otherwise warns once:
# `config_prime_all: dump failed (rc <N>); reading per key`.
config_prime_all() {
  _config_prime_all_live && return 0
  if _config_prime_live _CONFIG_PRIME_ID || _config_prime_live _CONFIG_PRIME_LK_ID; then return 0; fi
  config_prime_clear
  _config_home_abs || return 0
  [ -n "${DA_HOME:-}${HOME:-}" ] || return 0
  case "${DA_HOME:-}${HOME:-}" in *$'\n'*) return 0 ;; esac
  case "$-" in *a*) return 0 ;; esac
  _config_prime_all_cfg
  local cfg="$_CONFIG_ALL_CFG" text0 text1 out rc=0 bad=0 line code rest dotted name
  { text0=$(<"$cfg"); } 2>/dev/null || return 0
  { out="$(_config_toml dump "$cfg" 2>/dev/null)"; } 2>/dev/null || rc=$?
  { text1=$(<"$cfg"); } 2>/dev/null || return 0
  if [ "$rc" -ne 0 ]; then
    [ "$rc" -eq 2 ] || [ "$rc" -eq 3 ] || warn "config_prime_all: dump failed (rc $rc); reading per key"
    return 0
  fi
  [ "$text0" = "$text1" ] || return 0
  # split on newlines only, never mapfile <<< (U5: far slower in Git Bash)
  local -; set -f
  local IFS=$'\n'
  # shellcheck disable=SC2206  # word-split on newlines, globbing off: intended
  local -a recs=($out)
  declare -gA _CONFIG_PRIME_ALL=()
  declare -ga _CONFIG_PRIME_NAMES=()
  for line in "${recs[@]}"; do
    code="${line%%$'\t'*}" rest="${line#*$'\t'}"
    [ "$code" != "$line" ] || { bad=1; break; }
    case "$code" in
      T) # config_list_projects' rule: two .-fields, the first "project", a name
         case "$rest" in
           project.*) name="${rest#project.}"
                      [[ -z "$name" || "$name" == *.* ]] || _CONFIG_PRIME_NAMES+=("$name") ;;
         esac ;;
      0|E) dotted="${rest%%$'\t'*}"
           [ "$dotted" != "$rest" ] || { bad=1; break; }
           case "$dotted" in ''|@|\*) continue ;; esac
           rest="${rest#*$'\t'}"
           if [ "$code" = 0 ]; then
             _CONFIG_PRIME_ALL["$dotted"]="0$rest"
           else
             _config_rec_decode "$rest"
             if [ "$_CONFIG_REC_DEC_CODE" = 0 ]; then
               _CONFIG_PRIME_ALL["$dotted"]="0$_CONFIG_REC_RAW"
             else
               _CONFIG_PRIME_ALL["$dotted"]=R
             fi
           fi ;;
      R) [[ "$rest" != *$'\t'* ]] || { bad=1; break; }
         case "$rest" in ''|@|\*) continue ;; esac
         _CONFIG_PRIME_ALL["$rest"]=R ;;
      *) bad=1; break ;;
    esac
  done
  if [ "$bad" -eq 1 ]; then
    config_prime_clear
    warn "config_prime_all: dump failed (rc 0); reading per key"
    return 0
  fi
  _CONFIG_PRIME_NAMES_SET=1
  _CONFIG_PRIME_ALL_TEXT="$text0"
  _CONFIG_PRIME_ALL_ID="${DA_HOME:-}"$'\x1f'"${HOME:-}"
}

# config_prime_each <field>... — every project's <field>s and the project list,
# in one get-each. Returns 0; with no field, or under a relative home, it
# starts nothing.
config_prime_each() {
  config_prime_clear
  [ "$#" -gt 0 ] || return 0
  _config_home_abs || return 0
  local f out rc=0 ok=1 n i j name kn="$#"
  local -a fields=("$@")
  for f in "$@"; do [[ "$f" != *$'\x1f'* ]] || return 0; done
  { out="$(_config_toml get-each "$(config_path)" project "$@" 2>/dev/null)"; } 2>/dev/null || rc=$?
  if [ "$rc" -eq 0 ] && _config_each_records "$out"; then
    # name-major: <kn> records per name, one name each, no US in a name
    n="${#_CONFIG_REC_CODES[@]}"
    (( n % kn == 0 )) || ok=0
    for ((i = 0; ok && i < n; i += kn)); do
      name="${_CONFIG_REC_NAMES[$i]}"
      [[ "$name" != *$'\x1f'* ]] || ok=0
      for ((j = 1; ok && j < kn; j++)); do
        [ "${_CONFIG_REC_NAMES[$((i + j))]}" = "$name" ] || ok=0
      done
    done
  else
    ok=0
  fi
  if [ "$ok" -eq 0 ]; then
    [ "$rc" -eq 2 ] || warn "config_prime_each: get-each failed (rc $rc); reading per key"
    return 0
  fi
  declare -gA _CONFIG_PRIME_RC=() _CONFIG_PRIME_VAL=()
  declare -ga _CONFIG_PRIME_NAMES=()
  for ((i = 0; i < n; i += kn)); do
    name="${_CONFIG_REC_NAMES[$i]}"
    for ((j = 0; j < kn; j++)); do
      # #1199: an R field is not stored, so its read misses and goes per key
      [ "${_CONFIG_REC_CODES[$((i + j))]}" != R ] || continue
      _CONFIG_PRIME_RC["$name"$'\x1f'"${fields[$j]}"]="${_CONFIG_REC_CODES[$((i + j))]}"
      _CONFIG_PRIME_VAL["$name"$'\x1f'"${fields[$j]}"]="${_CONFIG_REC_VALUES[$((i + j))]}"
    done
    _CONFIG_PRIME_NAMES+=("$name")
  done
  _CONFIG_PRIME_NAMES_SET=1
  _CONFIG_PRIME_ID="${DA_HOME:-}"$'\x1f'"${HOME:-}"
}

# config_prime_keys <project> <field>... — those fields of one project, in one
# _toml.py get-many: never config_get_many, whose CONFIG_MANY_* a caller may
# still hold (template_resolve.sh) and whose per-key fallback would double the
# reads. Stores the fields whose code is 0 or 1. Returns 0; with no project or
# no field, or under a relative home, it starts nothing.
config_prime_keys() {
  config_prime_clear
  local project="${1:-}"
  [ "$#" -ge 2 ] && [ -n "$project" ] || return 0
  shift
  _config_home_abs || return 0
  local f out rc=0 i
  local -a fields=("$@") dotted=()
  for f in "$@"; do
    [[ "$project$f" != *$'\x1f'* ]] || return 0
    dotted+=("project.$project.$f")
  done
  { out="$(_config_toml get-many "$(config_path)" "${dotted[@]}" 2>/dev/null)"; } 2>/dev/null || rc=$?
  if [ "$rc" -ne 0 ] || ! _config_many_records "$out" "${dotted[@]}"; then
    [ "$rc" -eq 2 ] || warn "config_prime_keys: get-many failed (rc $rc); reading per key"
    return 0
  fi
  declare -gA _CONFIG_PRIME_RC=() _CONFIG_PRIME_VAL=()
  for i in "${!fields[@]}"; do
    [ "${_CONFIG_REC_CODES[$i]}" != R ] || continue   # #1199: read per key
    _CONFIG_PRIME_RC["$project"$'\x1f'"${fields[$i]}"]="${_CONFIG_REC_CODES[$i]}"
    _CONFIG_PRIME_VAL["$project"$'\x1f'"${fields[$i]}"]="${_CONFIG_REC_VALUES[$i]}"
  done
  _CONFIG_PRIME_ID="${DA_HOME:-}"$'\x1f'"${HOME:-}"
}

# config_prime_list_keys <file> <table>... [--file <file> <table>...]... —
# `list-keys <file> <table>` for every pair, in one _toml.py list-keys-many;
# stores each pair's rc (0 to 3) and, on 0, its keys. Replaces the list-keys
# memo only (a config_prime_each window stays open). Returns 0; with no table,
# or under a relative home, it starts nothing.
config_prime_list_keys() {
  unset _CONFIG_PRIME_LK_ID
  unset _CONFIG_PRIME_LK_RC _CONFIG_PRIME_LK_KEYS
  [ "$#" -gt 0 ] || return 0
  _config_home_abs || return 0
  local -a all=("$@") pairs=() recs=() codes=() keys=()
  local cur="$1" i out rc=0 ok=1 line k
  for ((i = 1; i < ${#all[@]}; i++)); do
    if [ "${all[$i]}" = --file ]; then
      i=$((i + 1)); cur="${all[$i]:-}"
      continue
    fi
    pairs+=("$cur"$'\x1f'"${all[$i]}")
  done
  [ "${#pairs[@]}" -gt 0 ] || return 0
  for k in "${all[@]}"; do [[ "$k" != *$'\x1f'* ]] || return 0; done
  { out="$(_config_toml list-keys-many "$@" 2>/dev/null)"; } 2>/dev/null || rc=$?
  if [ "$rc" -eq 0 ]; then
    [ -z "$out" ] || mapfile -t recs <<< "$out"
    [ "${#recs[@]}" -eq "${#pairs[@]}" ] || ok=0
    for line in "${recs[@]}"; do
      [ "$ok" -eq 1 ] || break
      case "$line" in
        0) codes+=(0) keys+=("") ;;
        0$'\t'*)
          k="${line#0$'\t'}"; k="${k//$'\t'/$'\n'}"
          # what $( … ) captures of list-keys' one-key-per-line stdout
          while [[ "$k" == *$'\n' ]]; do k="${k%$'\n'}"; done
          codes+=(0) keys+=("$k") ;;
        1|2|3) codes+=("$line") keys+=("") ;;
        *) ok=0 ;;
      esac
    done
  else
    ok=0
  fi
  if [ "$ok" -eq 0 ]; then
    [ "$rc" -eq 2 ] || warn "config_prime_list_keys: list-keys-many failed (rc $rc); reading per key"
    return 0
  fi
  declare -gA _CONFIG_PRIME_LK_RC=() _CONFIG_PRIME_LK_KEYS=()
  for i in "${!pairs[@]}"; do
    _CONFIG_PRIME_LK_RC["${pairs[$i]}"]="${codes[$i]}"
    _CONFIG_PRIME_LK_KEYS["${pairs[$i]}"]="${keys[$i]}"
  done
  _CONFIG_PRIME_LK_ID="${DA_HOME:-}"$'\x1f'"${HOME:-}"
}

# config_list_keys <file> <table> — `_toml.py list-keys <file> <table>`: the
# table's non-table keys, one per line, and its rc (1 absent, 2 unreadable
# file, 3 not a table). A pair config_prime_list_keys stored answers from the
# memo, printing what $( … ) would capture and nothing on stderr. Capture or
# discard its stdout: a hit does not print an empty-string key's line.
config_list_keys() {
  local k="${1:-}"$'\x1f'"${2:-}"
  if _config_prime_live _CONFIG_PRIME_LK_ID && [ -n "${_CONFIG_PRIME_LK_RC[$k]+x}" ]; then
    if [ "${_CONFIG_PRIME_LK_RC[$k]}" = 0 ] && [ -n "${_CONFIG_PRIME_LK_KEYS[$k]}" ]; then
      printf '%s\n' "${_CONFIG_PRIME_LK_KEYS[$k]}"
    fi
    return "${_CONFIG_PRIME_LK_RC[$k]}"
  fi
  _config_toml list-keys "$@"
}

# config_get_many <dotted>... — #795: what `config_get <dotted>` yields for EACH
# key, in one python3 spawn (_toml.py get-many). SETTER-GLOBALS: call it bare,
# never inside $( … ) (register Issue-282/120). It resets (declare -gA), then
# sets, keyed by <dotted>:
#   CONFIG_MANY_RCS[k]     config_get's rc for k: 0, 1, 2, …
#   CONFIG_MANY_VALUES[k]  config_get's stdout as $( … ) captures it ("" unless
#                          rc 0); NOT tilde-expanded
# rc 0 arrays set; rc 2 no key given (usage, one stderr line).
# Unless get-many exits 0 with exactly one record per key, in order, each framed
# ^[01]<TAB><that key><TAB> (a 1 record with an empty value), it falls back to
# the REFERENCE path: one config_get per key, stderr discarded, rc and value
# recorded. Silent on get-many rc 2 (each key's config_get reports the same
# failure as its own rc: an unreadable or missing config keeps today's per-key
# rc and gets _toml.py's Windows read retry again, at one spawn per key, off
# the hot path); any other outcome warns once, then falls back:
#   config_get_many: get-many failed (rc <N>); falling back to per-key reads
# Records are split by _config_many_records (#1046, above), which
# config_prime_keys shares; an R key (#1199: its text ends in CR, which $( … )
# captures by platform) gets one config_get of its own, with no warning. Each capture's own stderr is discarded too ({ ...; } 2>/dev/null):
# a NUL in a value draws bash's "ignored null byte" warning, which the per-key
# reads this replaces never showed (they ran inside a stderr-discarded $( )).
# shellcheck disable=SC2034  # setter-globals: read by callers (template_resolve.sh), not here
config_get_many() {
  local out="" rc=0 val k i=0
  declare -gA CONFIG_MANY_RCS=() CONFIG_MANY_VALUES=()
  if [ "$#" -eq 0 ]; then
    echo "config_get_many: at least one key required" >&2
    return 2
  fi
  { out="$(_config_toml get-many "$(config_path)" "$@" 2>/dev/null)"; } 2>/dev/null || rc=$?
  if [ "$rc" -eq 0 ] && _config_many_records "$out" "$@"; then
    for k in "$@"; do
      if [ "${_CONFIG_REC_CODES[$i]}" = R ]; then
        # #1199: a value $( … ) captures by platform: one config_get for it
        rc=0; { val="$(config_get "$k" 2>/dev/null)"; } 2>/dev/null || rc=$?
        [ "$rc" -eq 0 ] || val=""
        CONFIG_MANY_RCS["$k"]="$rc"; CONFIG_MANY_VALUES["$k"]="$val"
      else
        CONFIG_MANY_RCS["$k"]="${_CONFIG_REC_CODES[$i]}"; CONFIG_MANY_VALUES["$k"]="${_CONFIG_REC_VALUES[$i]}"
      fi
      i=$((i + 1))
    done
    return 0
  fi
  [ "$rc" -eq 2 ] || warn "config_get_many: get-many failed (rc $rc); falling back to per-key reads"
  for k in "$@"; do
    rc=0; { val="$(config_get "$k" 2>/dev/null)"; } 2>/dev/null || rc=$?
    [ "$rc" -eq 0 ] || val=""
    CONFIG_MANY_RCS["$k"]="$rc"; CONFIG_MANY_VALUES["$k"]="$val"
  done
  return 0
}

# worktree_root_rule <worktree_root> <source_dir> — #1050: trust's worktree-root
# rule (#713) in one place, for callers that already hold both values.
# worktree_root when non-empty, else <source_dir>-wt when source_dir is
# non-empty. Prints it and returns 0, or prints nothing and returns 1.
worktree_root_rule() {
  if [ -n "$1" ]; then printf '%s\n' "$1"; return 0; fi
  if [ -n "$2" ]; then printf '%s\n' "$2-wt"; return 0; fi
  return 1
}

# config_get_global_path <key> — #611: the top-level [paths] table. Global,
# every-project file paths: potholes_workflow (the shared workflow register)
# and denylist_path (the leak gate, #966). Tilde-expanded like project
# paths.*; rc from config_get (1 = absent) so callers' `|| true` keep working.
config_get_global_path() {
  local key="$1" val
  [[ -n "$key" ]] || { echo "config_get_global_path: key required" >&2; return 2; }
  val="$(config_get "paths.${key}")" || return $?
  expand_tilde "$val"
}

# config_get_global_list <key> — #966: a TOP-LEVEL array of strings (today
# auto_post_owners, the leak gate's owner list), one element per line. Only the
# top level of the user config is read: a dotted key, which would walk into a
# table such as [project.<name>], is refused (rc 2). rc is _toml.py get-list's:
# 0 printed, 1 absent, 2 unreadable config, 3 not an array of strings.
config_get_global_list() {
  local key="$1"
  [[ -n "$key" && "$key" != *.* ]] || { echo "config_get_global_list: one top-level key required" >&2; return 2; }
  _config_toml get-list "$(config_path)" "$key"
}

# config_get_project_list <project> <field> — #611: an array-of-strings field,
# one element per line. rc 1 absent, rc 3 not an array of strings (from
# _toml.py get-list) — distinct so a caller can die on the latter only.
config_get_project_list() {
  local project="$1" field="$2"
  [[ -n "$project" && -n "$field" ]] || { echo "config_get_project_list: project and field required" >&2; return 2; }
  _config_toml get-list "$(config_path)" "project.${project}.${field}"
}

# _config_prime_names_live — 0 when _CONFIG_PRIME_NAMES holds the names a live
# config_prime_each (#1046) or config_prime_all (#1199) stored: the non-empty
# names config_list_projects prints, in their order (every caller skips an
# empty one).
_config_prime_names_live() {
  [ -n "${_CONFIG_PRIME_NAMES_SET:-}" ] \
    && { _config_prime_live _CONFIG_PRIME_ID || _config_prime_all_live; }
}

config_list_projects() {
  if _config_prime_names_live; then
    [ "${#_CONFIG_PRIME_NAMES[@]}" -eq 0 ] || printf '%s\n' "${_CONFIG_PRIME_NAMES[@]}"
    return 0
  fi
  _config_toml list-tables "$(config_path)" \
    | awk -F. '$1=="project" && NF==2 { print $2 }'
}

config_is_project() {
  local target="$1" p
  # #1199: every entry point that names a project calls this bare, so the
  # run-wide prime is taken here, in the caller's shell
  config_prime_all
  if _config_prime_names_live; then
    # the primed names, read in this shell (no process substitution)
    for p in "${_CONFIG_PRIME_NAMES[@]}"; do
      [[ "$p" == "$target" ]] && return 0
    done
    return 1
  fi
  while IFS= read -r p; do
    [[ "$p" == "$target" ]] && return 0
  done < <(config_list_projects)
  return 1
}

# Guard for entry-point scripts: if the project is unknown, print a recovery
# menu (configured projects + init suggestion) and exit 1. Reusable across
# scripts that take a project as their first argument.
config_require_project() {
  local project="$1"
  if config_is_project "$project"; then return 0; fi

  echo "error: project '$project' not found in config.toml." >&2
  echo "" >&2

  local configured n
  configured="$(config_list_projects 2>/dev/null || true)"
  n="$(echo "$configured" | wc -w)"
  if [ "$n" -eq 1 ]; then
    echo "  hint: did you mean '$configured'?" >&2
  elif [ "$n" -gt 1 ]; then
    echo "  configured projects: $(echo "$configured" | tr '\n' ' ')" >&2
  fi
  echo "" >&2
  echo "  to add '$project': /devagent:init $project" >&2
  exit 1
}

config_active_project() {
  local count=0 only=""
  local p
  while IFS= read -r p; do
    count=$((count + 1))
    only="$p"
  done < <(config_list_projects)
  if (( count == 1 )); then
    echo "$only"
    return 0
  fi
  die "config_active_project: $count projects configured; pass project explicitly"
}

# config_suite_env_resolve <project>
#
# Resolve the OPTIONAL [project.<name>.suite_env] table into two setter-globals:
#
#   SUITE_ENV_NAMES=( NAME … )           # declared names, in config order
#   SUITE_ENV_ASSIGNMENTS=( NAME=VAL … ) # ready to splice into an `env` call
#
# Both are reset on every call and are EMPTY when the table is absent, so a
# project that declares nothing is byte-identical to pre-#603 behaviour.
#
# SETTER-GLOBALS, never `$( … )` (register Issue-282/Issue-120): this returns two
# values and `die`s on malformed input, and both properties are lost inside a
# command substitution — the arrays would vanish with the subshell and a die
# would only kill the subshell. Call it bare, exactly like active_tree_resolve.
#
# WHY THIS EXISTS (#603). run-suite.sh is the canonical evidence runner, and the
# suite it runs may need environment that is neither in the tree nor derivable
# from it — lawFirm's LAWFIRM_DATA_ROOT is the motivating case: the data layer
# lives OUTSIDE git by design (its SCHEMA §1), so every entry point dies without
# that variable and the artifact records a red suite that says nothing about the
# branch. Before this, the only way the variable could reach the run was
# INHERITANCE from whatever shell invoked run-suite — which makes the artifact a
# function of the operator's session rather than of the tree (exactly the
# contamination Issue-458 warns about, one layer up). Declaring it in config
# makes the run harness-owned and reproducible: the same tree measured from any
# shell yields the same artifact.
#
# Values are tilde-expanded (data roots are habitually written `~/…`). Names are
# validated against the POSIX env-name shape and values must be non-empty — both
# fail CLOSED, because a silently-dropped or silently-empty variable reproduces
# the very failure this table exists to prevent, and it would do so while the
# artifact still looked well-formed.
config_suite_env_resolve() {
  local project="$1" _k _v
  [[ -n "$project" ]] || die "config_suite_env_resolve: project required"
  SUITE_ENV_NAMES=()
  SUITE_ENV_ASSIGNMENTS=()
  # A missing table is the common case; list-keys exits nonzero and we stop.
  # Capture into a var with an explicit guard, THEN test emptiness — a bare
  # `|| true` on the loop tail would hide a real read failure as "no table"
  # (register Issue-314).
  local _keys _rc=0
  _keys="$(_config_toml list-keys "$(config_path)" "project.${project}.suite_env" 2>/dev/null)" || _rc=$?
  [[ "$_rc" -eq 0 ]] || return 0
  [[ -n "$_keys" ]] || return 0
  while IFS= read -r _k; do
    [[ -n "$_k" ]] || continue
    [[ "$_k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] \
      || die "config_suite_env_resolve: [project.${project}.suite_env] key '$_k' is not a valid environment-variable name (expected [A-Za-z_][A-Za-z0-9_]*)"
    _v="$(config_get "project.${project}.suite_env.${_k}")" \
      || die "config_suite_env_resolve: could not read [project.${project}.suite_env].${_k}"
    [[ -n "$_v" ]] \
      || die "config_suite_env_resolve: [project.${project}.suite_env].${_k} is empty — declare a value or remove the key; an empty export is indistinguishable from the unset variable this table exists to supply"
    _v="$(expand_tilde "$_v")"
    SUITE_ENV_NAMES+=("$_k")
    SUITE_ENV_ASSIGNMENTS+=("${_k}=${_v}")
  done <<< "$_keys"
}

# SUITE_CHILD_UNSET - the one-run control variables no suite child may inherit (#240
# session pins, #593 jobs, #660 fetch bound, #1122 collection bound, #961 unattended
# marker, #1278 suite slot token: a suite child that runs run-suite or suite-slot.sh
# must take its own fixture's slot, never reenter its parent's), as `env -u` flags:
# ONE list for every child that runs a project's tests (run-suite's bats and pytest, and
# claims-check.sh's pytest collection), so a new knob cannot be scrubbed from one child
# and forgotten in another (quality, 2026-09-27; hoisted from run-suite by #1122). Splice
# it BEFORE SUITE_ENV_ASSIGNMENTS: `env -u X X=8` still exports X=8, so a project that
# declares one of these names in its suite_env re-injects it deliberately.
# shellcheck disable=SC2034  # read by run-suite.sh and claims-check.sh
SUITE_CHILD_UNSET=(-u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_ACTIVE_ISSUE -u DEVAGENT_SUITE_JOBS
                   -u DEVAGENT_FETCH_TIMEOUT -u DEVAGENT_COLLECT_TIMEOUT -u DEVAGENT_UNATTENDED
                   -u DEVAGENT_SUITE_SLOT_TOKEN)

# code_backend_is_local <name>: 0 iff <name>, CR-stripped, is exactly `local`
# (#1016), the name every dispatch site builds scripts/code/<name>.sh from. No
# case-folding: `Local` names a custom Local.sh and takes the generic path.
# With config_code_is_local, the only place that decides whether a project's
# code backend is the local one.
code_backend_is_local() { [ "${1//$'\r'/}" = local ]; }

# config_code_is_local <project>: 0 iff the project's code_source.backend is the
# local code backend. A missing key is quietly not local (returns 1, no output).
config_code_is_local() {
  local b
  b="$(config_get_project_field "$1" code_source.backend 2>/dev/null)" || return 1
  code_backend_is_local "$b"
}

# config_code_target_repo <project>
#
# #885: the repo a project's PRs are opened on — ship's rule, in one place for
# ship.sh (create-mr) and mergemr.sh (its rule 9 compares mr_url against it).
# Sets the setter-global CODE_TARGET_REPO:
#   code_source.upstream, else code_source.fork when fork_first = true.
#   fork_only = true implies fork_first and requires code_source.fork, else
#   dies "fork_only=true requires code_source.fork to be set".
#   A local code backend (#1016) targets the project's source_dir and ignores
#   the fork keys: CODE_FORK empty, CODE_FORK_FIRST and CODE_FORK_ONLY false.
# Also sets CODE_FORK (code_source.fork), CODE_FORK_ONLY and CODE_FORK_FIRST (the
# effective value: true under fork_only), so a caller never re-derives the rule.
# SETTER-GLOBAL, called bare (register Issue-282/Issue-120): a die inside
# `$( … )` would only kill the subshell.
# shellcheck disable=SC2034  # CODE_* are the return channel, read by the caller
config_code_target_repo() {
  local project="$1" upstream
  [[ -n "$project" ]] || die "config_code_target_repo: project required"
  if config_code_is_local "$project"; then
    CODE_TARGET_REPO="$(config_get_project_field "$project" source_dir 2>/dev/null || true)"
    CODE_FORK="" CODE_FORK_FIRST=false CODE_FORK_ONLY=false
    return 0
  fi
  upstream="$(config_get_project_field "$project" code_source.upstream 2>/dev/null || true)"
  CODE_FORK="$(config_get_project_field "$project" code_source.fork 2>/dev/null || true)"
  CODE_FORK_FIRST="$(config_get_project_field "$project" fork_first 2>/dev/null || echo false)"
  CODE_FORK_ONLY="$(config_get_project_field "$project" fork_only 2>/dev/null || echo false)"
  if [ "$CODE_FORK_ONLY" = "true" ]; then
    [ -n "$CODE_FORK" ] || die "fork_only=true requires code_source.fork to be set"
    CODE_FORK_FIRST=true
  fi
  CODE_TARGET_REPO="$upstream"
  if [ "$CODE_FORK_FIRST" = "true" ] && [ -n "$CODE_FORK" ]; then
    CODE_TARGET_REPO="$CODE_FORK"
  fi
}

# wbs_order_config <project> <caller> [suffix]
#
# #803: the one reader of the order pass's [project.<p>.wbs] keys, shared by
# `wbs update` and `wbs order`. Prints `WBS_ORDER=0|1 WBS_COMPLETED_LAST=0|1`
# on stdout: `order_on_update` (default true) and `completed_last` (default
# false), each `true` or `false`. An invalid value prints one stderr line,
#   <caller>: [project.<p>.wbs] <key> must be true or false, got '<v>'<suffix>
# keeps that key's default, and makes the status 3 (else 0); the caller maps
# 3 to its own behaviour. A key in the table outside the known set prints
#   <caller>: [project.<p>.wbs] unknown key '<k>' ignored
# and never changes the status: with ordering on by default, a misspelt
# opt-out (`order_on_updates = false`) must not pass silently.
wbs_order_config() {
  local project="$1" caller="$2" suffix="${3:-}"
  local table="project.${project}.wbs" rc=0 key v order=1 last=0 keys
  # One list-keys call; a key is only fetched when the table holds it, so the
  # usual config (neither key set) costs one python start, not three.
  keys="$(_config_toml list-keys "$(config_path)" "$table" 2>/dev/null)" || keys=""
  keys="${keys//$'\r'/}"
  for key in order_on_update completed_last; do
    [[ $'\n'"$keys"$'\n' == *$'\n'"$key"$'\n'* ]] || continue
    v="$(config_get_project_field "$project" "wbs.$key" 2>/dev/null)" || continue
    v="${v//$'\r'/}"
    case "$v" in
      true|false) ;;
      *)
        printf "%s: [%s] %s must be true or false, got '%s'%s\n" \
          "$caller" "$table" "$key" "$v" "$suffix" >&2
        rc=3
        continue
        ;;
    esac
    [[ "$v" == true ]] && v=1 || v=0
    if [[ "$key" == order_on_update ]]; then
      order="$v"
    else
      last="$v"
    fi
  done
  while IFS= read -r key; do
    case "$key" in
      ''|auto_import_below_pct|order_on_update|completed_last) ;;
      *) printf "%s: [%s] unknown key '%s' ignored\n" "$caller" "$table" "$key" >&2 ;;
    esac
  done <<< "$keys"
  printf 'WBS_ORDER=%s WBS_COMPLETED_LAST=%s\n' "$order" "$last"
  return "$rc"
}

# step_models_tier <project> <step-num> [issue_dir]
# #150 surfacing + #151 dispatch consumer. Echoes the model tier for a workflow
# step from the optional [project.<name>.step_models] table, or returns nonzero
# (prints nothing) when no tier
# resolves — so an absent table yields byte-identical output to before.
#
# Exit codes (#458) — the three no-tier states are DISTINCT, because they are
# not interchangeable for a caller whose fallback is not "inherit":
#   0  a tier resolved; it is on stdout.
#   2  the reserved per-issue `inherit` marker: the operator explicitly asked
#      for session-model inheritance, escaping a project pin.
#   3  nothing resolved: no marker, no table entry.
#   1  error (bad/unreadable marker, missing args) — via die, message on stderr.
# Steps whose fallback IS "inherit" may keep treating every nonzero alike
# (`$(... || true)` yields empty for 2 and 3, which is correct for them). Steps
# bound to a dedicated agent (#458/#527: 5 improve, 16 redmr, 17 preship) fall back to the
# agent's pinned model, for which 2 and 3 mean opposite things — 2 must inherit,
# 3 takes the agent default — so they discriminate on the exit code rather than
# parsing the stderr prose.
# Resolution: a per-issue marker wins over the whole table; then a per-step
# override (step_models.<N>) wins over the step's class. The step→class map is
# fixed (canonical step numbers):
# thinking = 2 9 10 11 14, checking = 5 15 16 17, everything else = default.
# A class with no tier set falls back to the default tier.
#
# Per-issue marker — TWO FORMS, discriminated by content, never by filename:
#
#   BARE token (#291, legacy):  `fable`
#     One tier token. CHECKING-CLASS ONLY — invisible to thinking steps, which
#     fall through to the config chain silently. Like .devagent-baseline (#162)
#     it must not fall back silently: an empty or multi-token marker dies.
#
#   KEYED lines (#561):  `checking: fable` / `thinking: sonnet`
#     One line per steered class, either or both. Applies to the CHECKING and
#     THINKING classes. A keyed marker with no line for the resolving step's
#     class is NOT an error — it falls through to the config rungs exactly as an
#     absent marker would, so `checking: fable` alone leaves step 9 on the
#     table. A malformed line, or two lines for the same class, dies.
#     Written by pull.sh at first scaffold from the `## Workflow flags` keys
#     `checking-model:` / `implementation-model:`, the `tier: <model>-checking`
#     shim, or recognized `tier:*` forge labels; hand-editing is the documented
#     post-scaffold path.
#
# Both forms: the reserved token `inherit` forces session-model inheritance
# (return 2, distinct stderr note), escaping a project pin. Provenance goes to
# stderr; stdout stays a bare tier.
#
# TOKEN LEGALITY IS NOT CHECKED HERE. pull.sh validates against
# flags.sh's model_token_allowlist at WRITE time; this resolver enforces only
# the one-token charset, so a hand-edited marker keeps the contract it always
# had. A marker holding a token the Agent tool's closed enum rejects therefore
# resolves rc 0 and fails at dispatch, by design.
#
# STRUCTURAL vs CONTENT validity are scoped differently, deliberately (#561):
# structural checks (exists but is not a regular file / not readable) apply to
# BOTH classes, because "the operator left something unreadable here" is a
# fault regardless of which step asks. Bare-form CONTENT checks (empty,
# multi-token) stay checking-only, because the bare form itself is
# checking-only — so an empty marker + a thinking step still falls through
# silently, byte-identically to before #561.
# The portfolio's models field resolves the same class-then-default rung for
# token string values (portfolio.py project_models; tests/portfolio.bats
# agreement test). A non-token or table value diverges: the portfolio gives
# null and a bad_model entry where this function returns the raw value or,
# for a table, falls through to default.
step_models_tier() {
  local project="$1" step="$2" issue_dir="${3:-}" tier=""
  [[ -n "$project" && -n "$step" ]] || return 1
  # Fixed step→class map — computed once; the per-issue layer is gated on it.
  local class="default"
  # shellcheck disable=SC2194 # constant subject; space-padded membership test
  case " 2 9 10 11 14 " in *" $step "*) class="thinking" ;; esac
  # shellcheck disable=SC2194 # constant subject; space-padded membership test
  case " 5 15 16 17 " in *" $step "*) class="checking" ;; esac
  # 0. per-issue marker. Two forms:
  #      BARE token  (#291) — one tier token, CHECKING class only (legacy);
  #      KEYED lines (#561) — `checking: <tok>` / `thinking: <tok>`, BOTH classes.
  #    The `default` class never reads the marker in either form.
  local marker="${issue_dir%/}/.devagent-step-models"
  # #561: ONE predicate computed once, so the structural dies below and the read
  # block can never disagree about whether the marker applies to this step
  # (register: Issue-558 — enumerate BOTH branches of new logic; a split
  # predicate is how a fail-closed check becomes a fail-open read).
  local marker_applies=0
  [[ "$class" == "checking" || "$class" == "thinking" ]] && marker_applies=1
  if [[ "$marker_applies" == 1 && -n "$issue_dir" && -e "$marker" ]]; then
    # An existing marker that cannot be read as a file must not silently
    # fall back to the project tier (AC3's silent-wrong-tier class).
    # #561 U3 DELIBERATE DELTA: this now fires for the THINKING class too, where
    # it previously fell through to the config chain. Asserted explicitly by
    # tests/step-model.bats so it can never regress silently.
    [[ -f "$marker" ]] || die "step_models_tier: $marker exists but is not a regular file"
    [[ -r "$marker" ]] || die "step_models_tier: $marker exists but is not readable"
  fi
  # #561: ONE regex, used by BOTH the form detector and the line validator, so a
  # line like `  checking: fable` can never be keyed by one rule and malformed by
  # the other.
  local _keyed_re='^[[:space:]]*(thinking|checking)[[:space:]]*:'
  # Read the marker ONCE into an array when it applies: the form detector and the
  # keyed parser then share one read and spawn no subprocess, and the bare branch
  # below still sees the file exactly as it always did.
  local -a _mlines=()
  local _keyed=0 _l
  if [[ "$marker_applies" == 1 && -n "$issue_dir" && -r "$marker" ]]; then
    mapfile -t _mlines < "$marker"
    for _l in "${_mlines[@]}"; do
      if [[ "$_l" =~ $_keyed_re ]]; then _keyed=1; break; fi
    done
  fi
  if [[ "$_keyed" == 1 ]]; then
    # --- KEYED form (#561) ------------------------------------------------
    # Legality of the TOKEN is a write-time concern (pull.sh validates against
    # model_token_allowlist); the resolver keeps the bare form's charset-only
    # contract so a hand-edited marker behaves the same way it always has.
    # Keyed by class, so the duplicate check and its message exist ONCE rather
    # than once per class.
    local _lkey _lval
    local -A _v=()
    for _l in "${_mlines[@]}"; do
      [[ "$_l" =~ ^[[:space:]]*$ ]] && continue
      [[ "$_l" =~ $_keyed_re ]] \
        || die "step_models_tier: $marker: not a valid keyed-marker line: '$_l' (expected 'thinking: <token>' or 'checking: <token>')"
      _lkey="${_l%%:*}"; _lkey="${_lkey//[[:space:]]/}"
      _lval="${_l#*:}"
      # One token, nothing else — the bare form's charset, per class. The `+`
      # makes the accepted value non-empty, which is why presence alone is a
      # sufficient duplicate test below.
      [[ "$_lval" =~ ^[[:space:]]*[A-Za-z0-9._-]+[[:space:]]*$ ]] \
        || die "step_models_tier: $marker: '$_lkey' must hold exactly one token (allowed: A-Za-z0-9 . _ -), got: '$_lval'"
      _lval="${_lval//[[:space:]]/}"
      [[ -z "${_v[$_lkey]:-}" ]] \
        || die "step_models_tier: $marker: duplicate '$_lkey' lines ('${_v[$_lkey]}' and '$_lval') — one line per class"
      _v[$_lkey]="$_lval"
    done
    local _want="${_v[$class]:-}"
    if [[ -n "$_want" ]]; then
      if [[ "$_want" == "inherit" ]]; then
        echo "step_models_tier: per-issue 'inherit' from $marker — forcing session-model inheritance" >&2
        return 2
      fi
      echo "step_models_tier: per-issue tier '$_want' from $marker" >&2
      printf '%s\n' "$_want"
      return 0
    fi
    # A keyed marker with NO line for this class is not an error: fall through
    # to the config rungs below, exactly as an absent marker would.
  elif [[ "$class" == "checking" && -n "$issue_dir" && -r "$marker" ]]; then
    # --- BARE token (#291) — legacy path, left TEXTUALLY UNTOUCHED -------
    # Equivalence by construction (register: Issue-94): the bare form's
    # semantics are preserved by not editing its code, not by a test promising
    # they match. Still checking-class only: a bare marker is invisible to
    # thinking steps, which fall through to the config chain silently.
    local raw
    raw="$(cat "$marker")"
    # One token, nothing else: reject BEFORE stripping so `fable opus` cannot
    # collapse into a plausible-looking `fableopus`.
    tier="$(tr -d '[:space:]' <<<"$raw")"
    [[ -n "$tier" ]] || die "step_models_tier: $marker is empty (no tier token)"
    [[ "$raw" =~ ^[[:space:]]*[A-Za-z0-9._-]+[[:space:]]*$ ]] \
      || die "step_models_tier: $marker must hold exactly one tier token (allowed: A-Za-z0-9 . _ -), got: '$raw'"
    if [[ "$tier" == "inherit" ]]; then
      echo "step_models_tier: per-issue 'inherit' from $marker — forcing session-model inheritance" >&2
      return 2
    fi
    echo "step_models_tier: per-issue tier '$tier' from $marker" >&2
    printf '%s\n' "$tier"
    return 0
  fi
  # 1. per-step override wins
  tier="$(config_get_project_field "$project" "step_models.${step}" 2>/dev/null || true)"
  if [[ -z "$tier" ]]; then
    # 2. class tier
    tier="$(config_get_project_field "$project" "step_models.${class}" 2>/dev/null || true)"
    # 3. fall back to the default tier when the class tier is unset
    if [[ -z "$tier" && "$class" != "default" ]]; then
      tier="$(config_get_project_field "$project" "step_models.default" 2>/dev/null || true)"
    fi
  fi
  [[ -n "$tier" ]] || return 3
  # #458 redmr r2: the reserved token is symmetric — 'inherit' arriving via the
  # CONFIG TABLE (step_models.<N>/.class/.default) forces session-model
  # inheritance exactly like the per-issue marker, rather than resolving rc 0
  # and flowing into an Agent-tool dispatch as a model name the closed enum
  # rejects. Distinct stderr note: no 'per-issue' word, so callers can stamp
  # plain 'inherit' vs 'inherit (per-issue)' by provenance.
  if [[ "$tier" == "inherit" ]]; then
    echo "step_models_tier: config tier 'inherit' — forcing session-model inheritance" >&2
    return 2
  fi
  printf '%s\n' "$tier"
}

# issue_dir_for <project> <issue> — derive an issue's devdoc directory (#240).
# Byte-matches pull.sh's stored value: ${devdoc%/}/<issue>. Dies loudly via
# project_devdoc_dir when devdoc_dir is unresolvable; display readers that
# must tolerate misconfiguration wrap with 2>/dev/null || true (their existing
# idiom). Pinned sessions derive instead of reading the shared issue_dir slot.
issue_dir_for() {
  local project="$1" issue="$2" devdoc
  [ -n "$issue" ] || die "issue_dir_for: issue required"
  devdoc="$(project_devdoc_dir "$project")"
  printf '%s/%s\n' "${devdoc%/}" "$issue"
}

# project_devdoc_dir <project> — resolve a project's devdoc directory, or die
# loudly (#246; logic moved here from the former depends.sh:_depends_devdoc_dir).
# The DEVAGENT_TEST_DEVDOC override is the one legitimately-optional (tolerant)
# leg; otherwise the path is genuinely required by every caller (ship preflight,
# grep.sh, history.sh), so #78 fails loud instead of the old silent $HOME/devdoc
# fallback. config_get_project_field already returns non-zero on a missing field
# (#82), which we no longer mask. Requires io.sh (die) sourced by the caller.
project_devdoc_dir() {
  local project="$1"
  if [ -n "${DEVAGENT_TEST_DEVDOC:-}" ]; then
    printf '%s\n' "${DEVAGENT_TEST_DEVDOC}"
    return 0
  fi
  local devdoc
  devdoc="$(config_get_project_field "${project}" "devdoc_dir")" \
    || die "cannot resolve devdoc_dir for project '${project}' — set it in config.toml (or export DEVAGENT_TEST_DEVDOC)"
  [ -n "${devdoc}" ] \
    || die "devdoc_dir for project '${project}' resolved empty — check config.toml"
  printf '%s\n' "${devdoc}"
}

# config_repo_path_valid <e>: rc 0 iff <e> is an exact repo-relative path —
# non-empty, no leading /, no drive letter, none of * ? [, and no empty, . or ..
# component. The one home of this rule for a config entry that becomes a git
# pathspec, so a hole closed here is closed for every such key:
# merge_forward_entry_valid (lib/merge-forward.sh, append_only) is this predicate,
# and required_checks_path_valid below adds its own two rules to it.
config_repo_path_valid() {
  local e="$1"
  [[ -n "$e" ]] || return 1
  [[ "$e" != /* ]] || return 1
  [[ ! "$e" =~ ^[A-Za-z]: ]] || return 1
  [[ "$e" != *[\*\?\[]* ]] || return 1
  case "/$e/" in */./*|*/../*|*//*) return 1 ;; esac
  return 0
}

# --- #1097: the CI checks a project requires ---------------------------------
#   [project.<name>]
#   required_checks       = ["Git Bash tagged files"]   # absent or [] = none
#   required_checks_paths = ["scripts/ci/"]             # optional; absent or [] = none
# Per project only, unlike merge_checks: both keys describe one repository, so a
# list inherited from [defaults] would stop every other project on a check it
# never reports. Either key under [defaults] dies rather than being ignored
# (Issue-780).

# required_check_name_valid <e>: rc 0 iff <e> is a check-run name — 1-200
# characters, no TAB, CR or LF, no leading or trailing space. A name is compared
# byte for byte with an mr-checks <name>, so nothing is trimmed or folded here.
required_check_name_valid() {
  local e="$1"
  [[ -n "$e" ]] || return 1
  (( ${#e} <= 200 )) || return 1
  [[ "$e" != *[$'\t\r\n']* ]] || return 1
  [[ "$e" != ' '* && "$e" != *' ' ]] || return 1
  return 0
}

# required_checks_path_valid <e>: rc 0 iff <e> is a repo-relative file or
# directory — no leading /, no drive letter, none of * ? [, no TAB or line break,
# and no empty, . or .. component; one trailing / is allowed. It is matched as a
# git :(literal) pathspec (the file itself, or everything under the directory),
# so a glob character would never mean what it reads as. Its own two rules are
# the trailing slash and the control characters; the rest is
# config_repo_path_valid, shared with merge_forward.append_only.
required_checks_path_valid() {
  local e="${1%/}"
  [[ "$e" != *[$'\t\r\n']* ]] || return 1
  config_repo_path_valid "$e"
}

# _required_checks_list <project> <key> <example entry>: sets _REQUIRED_LIST to
# the key's entries in config order (absent or []: empty). Dies naming the key
# when the value is not an array of single-line strings, when the key sits under
# [defaults], and when either read fails any other way: a read that failed is
# never "none" (Issue-713).
_required_checks_list() {
  local p="$1" key="$2" eg="$3" out="" rc=0
  _REQUIRED_LIST=()
  # `&& printf .` is a sentinel: $( ... ) strips trailing newlines, which would
  # drop an empty LAST entry before it could be refused (platform.sh).
  out="$(config_get_project_list "$p" "$key" 2>/dev/null && printf .)" || rc=$?
  case "$rc" in
    0) out="${out%.}"
       [[ -z "$out" ]] || mapfile -t _REQUIRED_LIST <<<"${out%$'\n'}" ;;
    1) ;;
    3) die "$key must be an array of single-line strings, e.g. $key = [\"$eg\"]; fix [project.$p] $key" ;;
    *) die "could not read [project.$p] $key (exit $rc)" ;;
  esac
  # get-list, not get: rc 1 is "absent" alone; a value of any type is rc 0 or 3.
  rc=0
  _config_toml get-list "$(config_path)" "defaults.$key" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    1) ;;
    0|3) die "$key is per project (its values belong to one repository); move it from [defaults] to [project.<name>]" ;;
    *) die "could not read [defaults] $key (exit $rc)" ;;
  esac
}

# required_checks_resolve <project>: SETTER-GLOBALS, call bare (never in $(...)):
#   REQUIRED_CHECKS        ( check-run name ... ), in config order, duplicates once
#   REQUIRED_CHECKS_PATHS  ( path ... ), in config order, as written
# Both are empty when the keys are absent or []. Dies naming the key on a bad
# value, whatever else is configured (Issue-780), and on required_checks_paths
# without required_checks. No [defaults] fallback. A project the config does not
# name reads as one with neither key: the caller checks the name.
required_checks_resolve() {
  local p="$1" e seen=$'\n'
  REQUIRED_CHECKS=(); REQUIRED_CHECKS_PATHS=()
  [[ -n "$p" ]] || die "required_checks_resolve: project required"
  _required_checks_list "$p" required_checks "Git Bash tagged files"
  for e in "${_REQUIRED_LIST[@]}"; do
    required_check_name_valid "$e" \
      || die "required_checks entry '$e' is not a check-run name (1-200 characters, no TAB or line break, no leading or trailing space); fix [project.$p] required_checks"
    # A valid name holds no line break, so newline-delimited membership is exact.
    [[ "$seen" != *$'\n'"$e"$'\n'* ]] || continue
    seen+="$e"$'\n'
    REQUIRED_CHECKS+=("$e")
  done
  _required_checks_list "$p" required_checks_paths "scripts/ci/"
  for e in "${_REQUIRED_LIST[@]}"; do
    required_checks_path_valid "$e" \
      || die "required_checks_paths entry '$e' is not a repo-relative file or directory (no leading /, drive letter, TAB, line break, empty, . or .. component, or * ? [; one trailing / is allowed); fix [project.$p] required_checks_paths"
    REQUIRED_CHECKS_PATHS+=("$e")
  done
  if (( ${#REQUIRED_CHECKS_PATHS[@]} > 0 && ${#REQUIRED_CHECKS[@]} == 0 )); then
    die "required_checks_paths is set but required_checks is not (the paths are watched only where a check is required); set required_checks or remove required_checks_paths; fix [project.$p] required_checks_paths"
  fi
}

# wbs_sources_env <project> <PREFIX> — set WBS_SOURCES_ENV, the env words that
# hand an entry point the project's configured tracker sources (#761, #754):
# <PREFIX>_PROJECT, then <PREFIX>_{ORIGIN,FORK}_{BACKEND,REPO,PREFIX} from
# issue_source and issue_source_fork (an unset field is empty). wbs-tracker.py's
# `config_sources(env, prefix)` reads them back. Setter-global: never $( … ).
wbs_sources_env() {
  local project="$1" pre="$2" pair S table key
  WBS_SOURCES_ENV=("${pre}_PROJECT=$project")
  for pair in ORIGIN:issue_source FORK:issue_source_fork; do
    S="${pair%%:*}" table="${pair#*:}"
    for key in BACKEND:backend REPO:repo PREFIX:dir_prefix; do
      WBS_SOURCES_ENV+=("${pre}_${S}_${key%%:*}=$(config_get_project_field "$project" "$table.${key#*:}" 2>/dev/null || true)")
    done
  done
}
