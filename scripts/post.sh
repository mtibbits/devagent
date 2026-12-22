#!/usr/bin/env bash
# scripts/post.sh — #927: post a tracker comment after the leak gate.
#
#   post.sh <project> <issue> --kind comment --target <repo>#<n> --file <post> --review <record>
#
# Spec §9.1 ("post.sh"). Refusals are `post.sh: refused (<id>): <rule>` on
# stderr, exit 2, nothing written.

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/state.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/log.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/transition.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"

POST_USAGE='post.sh <project> <issue> --kind comment --target <repo>#<n> --file <post> --review <record>'

# The rule printed with each refusal id.
declare -A POST_RULE=(
  [usage]="$POST_USAGE"
  [issue]='the issue has no checklist'
  [no-log]='the checklist has no ## Log section'
  [no-step]='the checklist has no open row'
  [file]='--file and --review must name readable regular files'
  [posts-full]='no post number is left (9999 used)'
  [busy]='another session is sending this post'
)

# _refuse <id> [<rule>]: the refusal line, exit 2. A rule given replaces the
# table's.
_refuse() {
  printf 'post.sh: refused (%s): %s\n' "$1" "${2:-${POST_RULE[$1]}}" >&2
  exit 2
}

# _target_ok <target>: 0 iff <target> is <repo>#<n> (bytes, under LC_ALL=C).
_target_ok() {
  local LC_ALL=C
  [[ "$1" =~ ^[^[:space:]#]+#[1-9][0-9]{0,9}$ ]]
}

# _gh_repo_ok <repo>: 0 iff the GitHub verb would take <repo>: its own shape
# check (_gh_repo_syntax), sourced in a subshell so none of its names leak.
_gh_repo_ok() {
  ( local LC_ALL=C
    # shellcheck source=/dev/null
    source "$PLUGIN_ROOT/scripts/issue/github.sh"
    _gh_repo_syntax "$1" )
}

# ---- argv ------------------------------------------------------------------
project="" issue="" kind="" target="" file="" review=""
_pos=()
# A value flag's value is never empty, so a set variable is a repeated flag.
while (( $# )); do
  case "$1" in
    --kind|--target|--file|--review)
      if (( $# < 2 )) || [[ -z "$2" ]]; then _refuse usage; fi
      case "$1" in
        --kind) [[ -z "$kind" ]] || _refuse usage; kind="$2" ;;
        --target) [[ -z "$target" ]] || _refuse usage; target="$2" ;;
        --file) [[ -z "$file" ]] || _refuse usage; file="$2" ;;
        --review) [[ -z "$review" ]] || _refuse usage; review="$2" ;;
      esac
      shift 2 ;;
    -*) _refuse usage ;;   # --resume included, until #1331
    *) _pos+=("$1"); shift ;;
  esac
done
(( ${#_pos[@]} == 2 )) || _refuse usage
project="${_pos[0]}" issue="${_pos[1]}"
[[ -n "$project" && -n "$issue" && -n "$target" && -n "$file" && -n "$review" ]] || _refuse usage
[[ "$kind" == comment ]] || _refuse usage
_target_ok "$target" || _refuse usage
repo="${target%#*}"
# hold.sh's id shape (the notifications file's issue rule).
if ! [[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || ! _state_issue_id_ok "$issue"; then _refuse usage; fi
config_is_project "$project" || _refuse usage
# The backend, read once (C4). A GitHub target must also pass the verb's own
# repo shape, so a malformed one is refused here and never becomes a hold.
backend="$(config_get_project_field "$project" issue_source.backend 2>/dev/null)" || backend=""
if [[ "$backend" == github ]]; then _gh_repo_ok "$repo" || _refuse usage; fi

trust_entry_check "post" "$project"
quarantine_guard "post" "$project" "$issue"

issue_dir="$(issue_dir_for "$project" "$issue" 2>/dev/null)" || _refuse issue
checklist="$issue_dir/checklist.md"
[[ -f "$checklist" ]] || _refuse issue
grep -q '^## Log' "$checklist" || _refuse no-log
# The step is the first open row (checklist_current_step dies: tested here).
step_num="$(checklist_current_step "$checklist" 2>/dev/null)" || _refuse no-step
[[ "$step_num" != "done" ]] || _refuse no-step
step="$(checklist_step_name "$checklist" "$step_num" 2>/dev/null)" || _refuse no-step
[[ -n "$step" ]] || _refuse no-step
[[ -f "$file" && -r "$file" && -f "$review" && -r "$review" ]] || _refuse file

# ---- the post's record (C2) -------------------------------------------------
posts_dir="$issue_dir/posts"
issue_name="${issue_dir##*/}"
num="${target##*#}"

# The private temps (a copy of the text, the verb's stderr), removed on every
# exit by the one EXIT trap.
_POST_TMPD=""
# shellcheck disable=SC2317  # run by the EXIT trap
_post_exit() {
  set +e
  [[ -z "$_POST_TMPD" ]] || rm -rf "$_POST_TMPD" 2>/dev/null
}
trap _post_exit EXIT
_POST_TMPD="$(mktemp -d "${TMPDIR:-/tmp}/post.XXXXXX")" \
  || { echo "post.sh: cannot make a private temp directory" >&2; exit 1; }

# The text, copied once: the bytes hashed are the bytes staged.
text_copy="$_POST_TMPD/text"
cp -- "$file" "$text_copy" || { echo "post.sh: cannot copy $file" >&2; exit 1; }
sha="$(bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" hash "$text_copy")" \
  || { echo "post.sh: cannot hash $file" >&2; exit 1; }

# _paths <NN>: the post's files.
_paths() {
  nn="$1"
  sidecar="$posts_dir/$nn-$kind.state"
  staged_text="$posts_dir/$nn-$kind.md"
  staged_record="$posts_dir/$nn-$kind.review.md"
  pending="$posts_dir/$nn-$kind.pending"
}

# _sc <Key>: a header value of the post's sidecar, or nothing.
_sc() { stuck_header_value "$sidecar" "$1"; }

# _sidecar_lines <state> <cause> <question> <url>: the sidecar's whole header;
# a key with no value is left out.
_sidecar_lines() {
  local k v
  local -a kv=(State "$1" Step "$step" Kind "$kind" Target "$target" Sha256 "$sha"
               Cause "$2" Question "$3" Url "$4")
  while (( ${#kv[@]} )); do
    k="${kv[0]}" v="${kv[1]}"
    kv=("${kv[@]:2}")
    [[ -z "$v" ]] || { question_kv "$k" "$v"; printf '\n'; }
  done
}

# _sidecar_write <state> [<cause> [<question> [<url>]]]: replace the sidecar
# whole, through a temp file beside it and question_move. 1 on a failed write.
_sidecar_write() {
  local tmp
  tmp="$(mktemp "$posts_dir/.state.XXXXXX")" || return 1
  if ! _sidecar_lines "$1" "${2:-}" "${3:-}" "${4:-}" > "$tmp" \
     || ! chmod "$(stuck_umask_mode)" "$tmp" || ! question_move "$tmp" "$sidecar"; then
    rm -f "$tmp"
    return 1
  fi
}

# _stage: take the first free number with an exclusive create of its sidecar,
# which writes the whole `staged` header in that one redirection; then the
# staged copies. Sets the post's paths.
_stage() {
  local n
  mkdir -p "$posts_dir" || { echo "post.sh: cannot create $posts_dir" >&2; exit 1; }
  for (( n = 1; n <= 9999; n++ )); do
    _paths "$(printf '%02d' "$n")"
    [[ ! -e "$sidecar" && ! -L "$sidecar" ]] || continue
    if ( set -C; _sidecar_lines staged "" "" "" > "$sidecar" ) 2>/dev/null; then
      if ! cp -- "$text_copy" "$staged_text" || ! cp -- "$review" "$staged_record"; then
        echo "post.sh: cannot stage post $nn in $posts_dir" >&2
        exit 1
      fi
      return 0
    fi
    [[ -e "$sidecar" || -L "$sidecar" ]] \
      || { echo "post.sh: cannot write $sidecar" >&2; exit 1; }
  done
  _refuse posts-full
}

# ---- the same post (C3) -------------------------------------------------------
# _same_post: set match to the NN of the post with this kind, target and hash
# that decides (state order, then the lowest NN), or leave it empty. A sidecar
# with no State, or `superseded`, never matches.
declare -A _RANK=([posted]=1 [posted-by-hand]=2 [dropped]=3 [held]=4 [staged]=5)
_same_post() {
  local f n st best=99 r
  match=""
  [[ -d "$posts_dir" ]] || return 0
  for f in "$posts_dir"/*-"$kind".state; do
    [[ -f "$f" ]] || continue
    n="${f##*/}"; n="${n%%-*}"
    [[ "$n" =~ ^[0-9]{2,4}$ ]] || continue
    st="$(stuck_header_value "$f" State)"
    r="${_RANK[$st]:-}"
    [[ -n "$r" ]] || continue
    [[ "$(stuck_header_value "$f" Kind)" == "$kind" \
       && "$(stuck_header_value "$f" Target)" == "$target" \
       && "$(stuck_header_value "$f" Sha256)" == "$sha" ]] || continue
    # The glob lists in name order, so the first of a rank is its lowest NN.
    if (( r < best )); then best="$r" match="$n"; fi
  done
}

# ---- the log and stdout (C5) ---------------------------------------------------
# _log <message>: one checklist log entry; a failed write is reported and never
# changes the exit (the sidecar is the record of a post).
_log() {
  ( log_append "$issue_dir" "$step" "$1" ) 2>/dev/null \
    || echo "post.sh: could not log post $nn to $checklist" >&2
}

# _say <line>: one stdout line; a closed stdout is reported where it can be.
_say() {
  printf '%s\n' "$1" 2>/dev/null || echo "post.sh: could not print: $1" >&2 || true
}

# ---- the send (C4) -------------------------------------------------------------
# The verb's exits, read by id.
LEAK_HELD="$(trust_exit_code leak-held)"
HOST_CODE="$(trust_exit_code host)"
QUARANTINE_CODE="$(trust_exit_code quarantine-refused)"
errf="$_POST_TMPD/verb.err"

_host() { uname -n; }

# _log_gate: each `post-gate:` line the verb printed, logged verbatim.
_log_gate() {
  local line
  [[ -f "$errf" ]] || return 0
  while IFS= read -r line; do
    if [[ "$line" == post-gate:* ]]; then _log "post $nn $line"; fi
  done < "$errf"
}

# _gate_cause: the cause and detail of the verb's last `post-gate: <check>
# hold …` line, or nothing.
_gate_cause() {
  local line cause=""
  [[ -f "$errf" ]] || return 0
  while IFS= read -r line; do
    if [[ "$line" =~ ^post-gate:\ [a-z]+\ hold\ (.+)$ ]]; then cause="${BASH_REMATCH[1]}"; fi
  done < "$errf"
  printf '%s\n' "$cause"
}

# _hold_post <cause> [keep]: the post is held on <cause> (the token, then the
# gate's detail): the sidecar first, then the marker (removed unless <keep> is
# 1), then the log, then stdout.
_hold_post() {
  local cause="$1" token="${1%% *}"
  _sidecar_write held "$cause" || { echo "post.sh: cannot write $sidecar" >&2; exit 1; }
  [[ "${2:-0}" == 1 ]] || rm -f "$pending"
  _log_gate
  _log "post $nn held $token"
  _say "$nn held $token"
  exit 1
}

# _pending_check: a marker this post already has. Its sender alive on this
# host is another session sending it (`busy`, nothing written); otherwise the
# post may be on the tracker, and holds `post-unconfirmed` with no call.
_pending_check() {
  local k v pid="" host=""
  [[ -e "$pending" || -L "$pending" ]] || return 0
  [[ -z "$(_sc Url)" ]] || return 0
  while read -r k v; do
    case "$k" in pid) pid="$v" ;; host) host="$v" ;; esac
  done < "$pending" 2>/dev/null || true
  if [[ "$host" == "$(_host)" && "$pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null; then
    _refuse busy "post $nn is being sent by process $pid on this host; wait for it to end"
  fi
  _hold_post post-unconfirmed 1
}

# _send: the one call of the verb, for a staged post whose marker check passed.
_send() {
  local rc=0 out url
  # Only a built-in backend whose script is readable is called; the verb is
  # always the plugin's own.
  if ! stage_map_builtin "$backend" || [[ ! -f "$PLUGIN_ROOT/scripts/issue/$backend.sh" \
       || ! -r "$PLUGIN_ROOT/scripts/issue/$backend.sh" ]]; then
    _hold_post cannot-run
  fi
  ( set -C; printf 'pid %s\nhost %s\n' "$$" "$(_host)" > "$pending" ) 2>/dev/null \
    || { echo "post.sh: cannot write $pending" >&2; exit 1; }
  out="$(bash "$PLUGIN_ROOT/scripts/issue/$backend.sh" post-comment "$repo" "$num" \
    --project "$project" --issue "$issue_name" --file "$staged_text" --review "$staged_record" 2>"$errf")" || rc=$?
  cat -- "$errf" >&2 2>/dev/null || true
  url="${out%%$'\n'*}"
  if (( rc == 0 )) && [[ "$url" == https://* ]]; then
    _sidecar_write posted "" "" "$url" || { echo "post.sh: post $nn was posted at $url, but $sidecar could not be written" >&2; exit 1; }
    rm -f "$pending"
    _log_gate
    _log "post $nn posted $url"
    _say "$nn posted $url"
    exit 0
  fi
  if (( rc == LEAK_HELD )); then
    url="$(_gate_cause)"
    _hold_post "${url:-gate-error}"
  fi
  if (( rc == HOST_CODE || rc == QUARANTINE_CODE )); then
    # Nothing was written: the post stays staged, and a later run sends it.
    rm -f "$pending"
    _log_gate
    exit "$rc"
  fi
  (( rc != 2 )) || _hold_post cannot-run
  # Any other exit, or 0 with no URL: the comment may be on the tracker.
  _hold_post post-unconfirmed 1
}

# ---- main ----------------------------------------------------------------------
_same_post
if [[ -n "$match" ]]; then
  _paths "$match"
  st="$(_sc State)"
  case "$st" in
    posted|posted-by-hand|dropped) _say "$nn $st unchanged"; exit 0 ;;
    held) _st="$(_sc Cause)"; _say "$nn held ${_st%% *}"; exit 1 ;;
    staged)
      _pending_check
      cp -- "$review" "$staged_record" || { echo "post.sh: cannot copy $review" >&2; exit 1; }
      [[ -e "$staged_text" ]] || cp -- "$text_copy" "$staged_text" || { echo "post.sh: cannot copy $file" >&2; exit 1; }
      [[ "$(_sc Step)" == "$step" ]] || _sidecar_write staged || { echo "post.sh: cannot write $sidecar" >&2; exit 1; }
      ;;
  esac
else
  _stage
fi
_send
