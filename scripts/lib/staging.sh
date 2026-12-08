#!/usr/bin/env bash
# scripts/lib/staging.sh — where pull keeps a fetched ticket under a trust
# policy until its floor passes (#715; spec §3.3, §9.3).
#
# Under a policy in scope, pull reads the ticket into a staging dir under
# devAgent's state directory (never inside this project's devdoc_dir),
# renders the candidate issue.md there (staging_render.py, from the structured
# reads: the fields and the trusted comments), runs the quarantine verdict on
# that candidate, and only on PASS installs it (staging_promote) — the pull's
# first devdoc write. Every other exit removes the dir: QUARANTINE discards it
# before the label write, and pull's `trap staging_discard EXIT` covers die,
# refuse, try_later, INT and TERM. A dir a KILL or power loss left behind, or
# a file a read or render child still running at TERM wrote after the trap, is
# swept by the next staging_open (older than 60 minutes, judged by age: a
# recorded PID can be reused).
#
# Layout: $(devagent_home)/state/staging/<project>.<issue_id>.XXXXXX/ (0700),
# holding the post-fetch reads (sow.sh: fields.json, events.tsv, events.jsonl,
# kinds.tsv, crecs.jsonl, granted, comments.json), the provenance decision's
# files (provenance.sh, #716: params.json, actors.tsv, approvers, reporters,
# provenance.record) and allow.json (the policy's allowed_chars);
# staging_render deletes every one of them (all but the candidate and its
# sidecars), so ticket text is on disk outside the candidate only while the
# render runs. Then issue.md (the candidate),
# issue.md.mixed.json (#923's mixed-script record) and issue.md.spans.json (the
# byte bounds of each scanned field, #953), read by later verdict sources as
# "<candidate>.mixed.json" and "<candidate>.spans.json"; they live and die
# with the candidate: promote copies only issue.md, then removes the dir.
#
# Source-only file: do not execute directly. Uses the caller's die().

# #1199: no subshell when paths.sh is already sourced (devagent_dir_of)
if declare -F devagent_dir_of >/dev/null; then devagent_dir_of _STAGING_LIB_DIR "${BASH_SOURCE[0]}"; else _STAGING_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; fi
# shellcheck source=/dev/null
declare -F devagent_home >/dev/null || source "$_STAGING_LIB_DIR/paths.sh"

# _staging_canon <path>: <path> with its nearest existing ancestor resolved by
# `pwd -P` and the missing tail appended, so a path that does not exist yet
# (a first pull's devdoc dir, the staging root) is compared canonically
# without creating anything.
_staging_canon() {
  local p="$1" anc tail=""
  anc="$p"
  while [ ! -d "$anc" ]; do
    tail="/$(basename "$anc")$tail"
    anc="$(dirname "$anc")"
  done
  printf '%s%s\n' "$(cd "$anc" && pwd -P)" "$tail"
}

# staging_open <project> <issue_id> <devdoc_dir>: make this pull's staging dir.
# SETTER-GLOBAL STAGE_DIR STAGE_MD — call it bare. Dies when
# the staging root resolves inside <devdoc_dir> (checked before anything is
# created), so staged text never sits under this project's devdoc tree. Returns
# non-zero, with no staging dir made, when the root or the dir cannot be made.
# shellcheck disable=SC2034  # setter-globals
staging_open() {
  local project="$1" id="$2" devdoc="$3" root croot cdev
  root="$(devagent_home)/state/staging"
  croot="$(_staging_canon "$root")"
  cdev="$(_staging_canon "$devdoc")"
  cdev="${cdev%/}"
  case "$croot/" in
    "$cdev"/*) die "the staging root $root is inside devdoc_dir $devdoc; move devagent_home or devdoc_dir apart" ;;
  esac
  STAGE_DIR=""
  mkdir -p "$root" && chmod 700 "$root" && root="$(cd "$root" && pwd -P)" || return
  find "$root" -mindepth 1 -maxdepth 1 -type d -mmin +60 -exec rm -rf {} + 2>/dev/null || true
  STAGE_DIR="$(mktemp -d "$root/$project.$id.XXXXXX")" || return
  STAGE_MD="$STAGE_DIR/issue.md"
}

# staging_discard: remove this pull's staging dir. Idempotent; a no-op when
# STAGE_DIR is unset or empty; always returns 0 (it runs from an EXIT trap and
# as a statement under `set -e`).
staging_discard() {
  # #717: a screen still running for this pull is stopped first (its run file
  # sits in the staging dir) and its cwd removed.
  if declare -F screen_cleanup >/dev/null; then screen_cleanup "${STAGE_DIR:-}"; fi
  if [ -n "${STAGE_DIR:-}" ]; then rm -rf "$STAGE_DIR"; fi
  return 0
}

# staging_render <repo> <num> <key>: compose STAGE_MD from the post-fetch
# reads sow.sh staged ($STAGE_DIR/fields.json, `issue-fields`' object, and
# $STAGE_DIR/comments.json, the trusted set) with staging_render.py, which
# writes STAGE_MD.mixed.json and STAGE_MD.spans.json beside it. <key> is the
# canonical key the statement-of-work hash covers. The policy's allowed_chars
# (TRUST_VAL[allowed_chars] when TRUST_VAL is an associative array holding the
# key, else `[]`) goes in allow.json — never in argv or the environment.
# On every return everything in $STAGE_DIR but STAGE_MD and its two sidecars
# is deleted (the post-fetch reads, allow.json, the render's stderr), so ticket
# text is on disk outside the candidate only while the render runs, and, under
# #717's screen, while its call runs (the numbered input and the reply in a
# 0700 `.screen.XXXXXX` dir beside the candidate, removed on every return).
# SETTER-GLOBAL STAGE_SOW (the script's `sow <64 lowercase hex>`, the hex only)
# and STAGE_REASON (the script's stderr, kept only when it is exactly `fields`
# or `comments`, else empty: anything else could carry ticket bytes). Returns
# the script's exit (2 usage, 3 malformed input, 4 a malformed allowed_chars
# or a module that cannot load), or 3 when it exits 0 without a well-formed
# token or without either sidecar, or allow.json cannot be written.
# shellcheck disable=SC2034  # setter-globals
staging_render() {
  local repo="$1" num="$2" key="${3:-}" rc=0 out reason="" err="$STAGE_DIR/render.err" allow="$STAGE_DIR/allow.json"
  local chars='[]' d="$STAGE_DIR" keep
  STAGE_SOW="" STAGE_REASON=""
  # Under `set -u` an undeclared TRUST_VAL, and a declared one without the key,
  # are both unbound-variable errors unless guarded so.
  if [[ "$(declare -p TRUST_VAL 2>/dev/null)" == "declare -A"* ]]; then chars="${TRUST_VAL[allowed_chars]:-[]}"; fi
  if printf '%s' "$chars" > "$allow"; then
    out="$(python3 -I -X utf8 "$_STAGING_LIB_DIR/staging_render.py" "$d/fields.json" "$d/comments.json" \
      "$STAGE_MD" "$repo" "$num" "$key" "$allow" 2> "$err")" || rc=$?
    [ "$rc" -eq 0 ] || reason="$(head -c 32 "$err")"
  else
    rc=3
  fi
  keep="${STAGE_MD##*/}"
  find "$d" -mindepth 1 -maxdepth 1 ! -name "$keep" ! -name "$keep.mixed.json" ! -name "$keep.spans.json" \
    -exec rm -rf {} + 2>/dev/null || true
  if [ "$rc" -ne 0 ]; then
    if [[ "$reason" =~ ^(fields|comments)$ ]]; then STAGE_REASON="$reason"; fi
    return "$rc"
  fi
  [[ "$out" =~ ^sow\ ([0-9a-f]{64})$ ]] || return 3
  [ -f "$STAGE_MD.mixed.json" ] && [ -f "$STAGE_MD.spans.json" ] || return 3
  STAGE_SOW="${BASH_REMATCH[1]}"
}

# staging_promote <issue_dir>: install the candidate as <issue_dir>/issue.md —
# the one place issue.md is written under trust — then discard the staging dir.
# A plain redirect, then mv: the file takes the umask's mode, not mktemp's 0600.
# A failed copy removes the tmp file, removes <issue_dir> when this call's own
# mkdir -p created it, leaves any old issue.md untouched, and returns non-zero.
staging_promote() {
  local dir="$1" made=0 rc=0
  if [ ! -d "$dir" ]; then
    mkdir -p "$dir" || return
    made=1
  fi
  { cat "$STAGE_MD" > "$dir/issue.md.tmp"; } || rc=$?
  if [ "$rc" -eq 0 ]; then mv -f "$dir/issue.md.tmp" "$dir/issue.md" || rc=$?; fi
  if [ "$rc" -ne 0 ]; then
    rm -f "$dir/issue.md.tmp"
    if [ "$made" = 1 ]; then rmdir "$dir" 2>/dev/null || true; fi
    return "$rc"
  fi
  staging_discard
}
