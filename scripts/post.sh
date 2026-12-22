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
  [step-held]='the step has a live question; answer it first'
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

# _sidecar_lines <state> <cause> <question> <url>: set _SC_TEXT to the
# sidecar's whole header; a key with no value is left out. It is built before
# any file is opened, and a writer puts it down with one printf, so the
# write's status is the printf's and a new sidecar is empty for as short a
# time as can be.
_sidecar_lines() {
  local k v line
  local -a kv=(State "$1" Step "$step" Kind "$kind" Target "$target" Sha256 "$sha"
               Cause "$2" Question "$3" Url "$4")
  _SC_TEXT=""
  while (( ${#kv[@]} )); do
    k="${kv[0]}" v="${kv[1]}"
    kv=("${kv[@]:2}")
    if [[ -n "$v" ]]; then
      line="$(question_kv "$k" "$v")"
      _SC_TEXT+="$line"$'\n'
    fi
  done
}

# _sidecar_write <state> [<cause> [<question> [<url>]]]: replace the sidecar
# whole, through a temp file beside it and question_move. 1 on a failed write.
_sidecar_write() {
  local tmp
  _sidecar_lines "$1" "${2:-}" "${3:-}" "${4:-}"
  tmp="$(mktemp "$posts_dir/.state.XXXXXX")" || return 1
  if ! printf '%s' "$_SC_TEXT" > "$tmp" \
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
    _sidecar_lines staged "" "" ""
    if ( set -C; printf '%s' "$_SC_TEXT" > "$sidecar" ) 2>/dev/null; then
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
    # A sidecar another session is still writing has no State yet.
    st="$(stuck_header_value "$f" State)"
    [[ -n "$st" ]] || continue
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
TRY_LATER="$(trust_exit_code try-later)"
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
  _ask "$cause"
}

# ---- the hold (C6, C7) ----------------------------------------------------------
# _options <token>: the option ids of a cause, the recommended one first.
_options() {
  case "$1" in
    names-hit) echo "recompose release drop" ;;
    review-missing|review-stale|review-blocking) echo "recompose drop" ;;
    unowned|push-mr|trust) echo "posted-by-hand drop" ;;
    post-unconfirmed) echo "posted-by-hand resend drop" ;;
    # denylist-missing, denylist-missing-unrecorded, denylist-empty,
    # no-utf8-locale, tracker-unavailable, gate-error, cannot-run, and
    # denylist-moved (#968 changes its row); a cause outside the vocabulary is
    # a gate error.
    *) echo "release drop" ;;
  esac
}

# _option_text <id> <token>: the sentence of an option.
_option_text() {
  case "$1:$2" in
    recompose:*) echo "Rewrite the text, review it afresh and post it as a new post; this post closes as superseded." ;;
    release:names-hit) echo "Send this text as it is: only for a false positive, once the name is on a \`# public:\` line." ;;
    release:denylist-moved) echo "Send this text as it is, once the denylist path is settled." ;;
    release:*) echo "Send this text as it is, once the cause is fixed outside the text." ;;
    posted-by-hand:post-unconfirmed) echo "The comment is on the tracker; the post closes as posted-by-hand." ;;
    posted-by-hand:*) echo "You made the write yourself; the post closes as posted-by-hand." ;;
    resend:*) echo "The comment is not on the tracker; send it once more." ;;
    drop:*) echo "Do not post this text; the post closes as dropped." ;;
  esac
}

# shellcheck disable=SC2016  # the backticks are the question's markdown
# _question_text <cause>: the question file. The Impediment holds the cause and
# the gate's detail, never a name; the Evidence names the post's text alone.
_question_text() {
  local token="${1%% *}" id rec=" (recommended)"
  printf '## Question\n\nPost %s, a %s to %s, was not sent: %s. What should be done with it?\n\n' \
    "$nn" "$kind" "$target" "$token"
  printf '## Impediment\n\n'
  case "$token" in
    post-unconfirmed) printf 'The tracker may already hold this comment, and no URL was recorded: `%s`.\n\n' "$1" ;;
    cannot-run) printf 'The %s backend cannot post this comment: `%s`.\n\n' "${backend:-configured}" "$1" ;;
    *) printf 'The leak gate held the post: `%s`.\n\n' "$1" ;;
  esac
  printf '## Options\n\n'
  for id in $(_options "$token"); do
    printf -- '- `%s`%s %s\n' "$id" "$rec" "$(_option_text "$id" "$token")"
    rec=""
  done
  printf '\n## Evidence\n\nposts/%s-%s.md\n' "$nn" "$kind"
}

# _live_question: 0 iff the step has a live question: its open blocking record
# (a notify-only record never counts), or an unanswered question STUCK of the
# step. Sets _LQ_NN (its number, or empty) and _LQ_PATH.
_live_question() {
  local rec stuck="$issue_dir/STUCK"
  _LQ_NN="" _LQ_PATH=""
  rec="$(question_open_record "$issue_dir" "$step")"
  if [[ -n "$rec" ]]; then
    _LQ_PATH="$rec" _LQ_NN="${rec##*/}"
    _LQ_NN="${_LQ_NN%%-*}"
    return 0
  fi
  if [[ "$(stuck_kind "$issue_dir")" == question ]] \
     && [[ "$(question_step "$stuck" 2>/dev/null)" == "$step" ]] \
     && ! question_answered "$stuck"; then
    _LQ_PATH="$stuck"
    _LQ_NN="$(question_number "$stuck" 2>/dev/null)" || _LQ_NN=""
    return 0
  fi
  return 1
}

# _step_held: refuse to stage while the step has a live question (one live
# question per step: hold.sh would rewrite it), naming the post held on it,
# else the question.
_step_held() {
  local f n=""
  _live_question || return 0
  if [[ -n "$_LQ_NN" && -d "$posts_dir" ]]; then
    for f in "$posts_dir"/*.state; do
      [[ -f "$f" ]] || continue
      if [[ "$(stuck_header_value "$f" State)" == held \
            && "$(stuck_header_value "$f" Question)" == "$_LQ_NN" ]]; then
        n="${f##*/}"; n="${n%%-*}"
        break
      fi
    done
  fi
  if [[ -n "$n" ]]; then
    _refuse step-held "post $n is held on question $_LQ_NN of step $step ($_LQ_PATH); answer it first"
  fi
  _refuse step-held "question ${_LQ_NN:-(unnumbered)} of step $step is unanswered ($_LQ_PATH); answer it first"
}

# _stuck_is_ours: 0 iff STUCK is an unanswered question STUCK of the step
# whose `## Evidence` names this post's text. Sets _SQ_NN.
_stuck_is_ours() {
  local stuck="$issue_dir/STUCK"
  _SQ_NN=""
  [[ "$(stuck_kind "$issue_dir")" == question ]] || return 1
  [[ "$(question_step "$stuck" 2>/dev/null)" == "$step" ]] || return 1
  ! question_answered "$stuck" || return 1
  question_body "$stuck" 2>/dev/null \
    | awk '/^## Evidence$/ { on = 1; next } /^## / { on = 0 } on' \
    | grep -qxF "posts/$nn-$kind.md" || return 1
  _SQ_NN="$(question_number "$stuck" 2>/dev/null)" || return 1
}

# _ask_lines <record> <step>: the ASK block (next.sh's, less the line #1331
# adds).
_ask_lines() {
  _say "ASK: $1"
  _say "  No answer in the session: hold.sh $project $issue --step $2 --no-ask"
}

# _held_no_question [<rc>]: the post stays held with no question: say so, print
# its line, and exit 1, or <rc> when it is a trust or quarantine code.
_held_no_question() {
  local rc="${1:-1}"
  echo "post.sh: post $nn is held with no question" >&2
  _say "$nn held $token"
  if (( rc == HOST_CODE || rc == TRY_LATER || rc == QUARANTINE_CODE )); then exit "$rc"; fi
  exit 1
}

# _ask <cause>: one operator question for the held post, through hold.sh.
_ask() {
  local cause="$1" qf out rc=0 rec qq
  token="${cause%% *}"
  # A live question that appeared after staging: hold.sh would rewrite it, so
  # no question is written.
  if _live_question; then
    echo "post.sh: question ${_LQ_NN:-(unnumbered)} of step $step is live ($_LQ_PATH)" >&2
    _held_no_question
  fi
  qf="$_POST_TMPD/question.md"
  _question_text "$cause" > "$qf" || { echo "post.sh: cannot write the question" >&2; _held_no_question; }
  out="$(bash "$PLUGIN_ROOT/scripts/hold.sh" "$project" "$issue" --step "$step" \
    --reason "post $nn held: $token" --question-file "$qf")" || rc=$?
  if (( rc == 3 )); then
    rec="${out##*$'\n'}"
    qq="${rec##*/}"; qq="${qq%%-*}"
    _sidecar_write held "$cause" "$qq" || { echo "post.sh: cannot write $sidecar" >&2; exit 1; }
    _say "$nn held $token"
    _ask_lines "$rec" "$step"
    exit 3
  fi
  if _stuck_is_ours; then
    _sidecar_write held "$cause" "$_SQ_NN" || { echo "post.sh: cannot write $sidecar" >&2; exit 1; }
    echo "post.sh: issue $issue is held on question $_SQ_NN ($issue_dir/STUCK)" >&2
    _say "$nn held $token"
    exit "$LEAK_HELD"
  fi
  echo "post.sh: hold.sh exited $rc and no question of this post was written" >&2
  _held_no_question "$rc"
}

# _held_again: a held post sent again (C7): nothing is sent, asked or logged.
_held_again() {
  local cause qq qstep rec
  cause="$(_sc Cause)" qq="$(_sc Question)" qstep="$(_sc Step)"
  token="${cause%% *}"
  [[ -n "$qq" ]] || _held_no_question
  _say "$nn held $token"
  rec="$issue_dir/questions/$qq-$qstep.md"
  if [[ -f "$rec" && "$(stuck_header_value "$rec" Blocking)" != no ]] \
     && [[ "$(question_state "$rec" 2>/dev/null)" == open ]]; then
    _ask_lines "$rec" "$qstep"
    exit 3
  fi
  echo "post.sh: issue $issue is held on question $qq" >&2
  exit "$LEAK_HELD"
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
    held) _held_again ;;
    staged)
      _pending_check
      cp -- "$review" "$staged_record" || { echo "post.sh: cannot copy $review" >&2; exit 1; }
      [[ -e "$staged_text" ]] || cp -- "$text_copy" "$staged_text" || { echo "post.sh: cannot copy $file" >&2; exit 1; }
      [[ "$(_sc Step)" == "$step" ]] || _sidecar_write staged || { echo "post.sh: cannot write $sidecar" >&2; exit 1; }
      ;;
  esac
else
  _step_held
  _stage
fi
_send
