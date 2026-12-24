#!/usr/bin/env bash
# scripts/post.sh — post a tracker comment (#927), or replace an issue's body
# (#967), after the leak gate.
#
#   post.sh <project> <issue> (--kind comment | --kind edit-body --base <base>) --target <repo>#<n> --file <post> --review <record>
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

POST_USAGE='post.sh <project> <issue> (--kind comment | --kind edit-body --base <base>) --target <repo>#<n> --file <post> --review <record>'

# The rule printed with each refusal id; busy, state and step-held pass their
# own.
declare -A POST_RULE=(
  [usage]="$POST_USAGE"
  [issue]='the issue has no checklist'
  [no-log]='the checklist has no ## Log section'
  [no-step]='the checklist has no open row'
  [file]='--file and --review must name readable regular files'
  [posts-full]='no post number is left (9999 used)'
)

# _refuse <id> [<rule>]: the refusal line, exit 2. A rule given replaces the
# table's.
_refuse() {
  printf 'post.sh: refused (%s): %s\n' "$1" "${2:-${POST_RULE[$1]}}" >&2
  exit 2
}

# _target_ok <target>: 0 iff <target> is <repo>#<n>, the repo in printable
# ASCII with no space or # (it is shown to the operator in a terminal).
_target_ok() {
  local LC_ALL=C re='^[!-"$-~]+#[1-9][0-9]{0,9}$'
  [[ "$1" =~ $re ]]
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
project="" issue="" kind="" base="" target="" file="" review=""
_pos=()
# A value flag's value is never empty, so a set variable is a repeated flag.
while (( $# )); do
  case "$1" in
    --kind|--base|--target|--file|--review)
      if (( $# < 2 )) || [[ -z "$2" ]]; then _refuse usage; fi
      case "$1" in
        --kind) [[ -z "$kind" ]] || _refuse usage; kind="$2" ;;
        --base) [[ -z "$base" ]] || _refuse usage; base="$2" ;;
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
# noun is what the log, the hold reason and stderr call the post, so posts of two
# kinds are told apart there. answered_by is the issue that will act on the
# answer to a held one.
case "$kind" in
  comment) [[ -z "$base" ]] || _refuse usage; noun=post answered_by=1331 ;;
  edit-body) [[ -n "$base" ]] || _refuse usage; noun=edit answered_by=1374 ;;
  *) _refuse usage ;;
esac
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
[[ -z "$base" || ( -f "$base" && -r "$base" ) ]] || _refuse file '--base must name a readable regular file'

# ---- the post's record (C2) -------------------------------------------------
posts_dir="$issue_dir/posts"
issue_name="${issue_dir##*/}"
num="${target##*#}"

# The private temps (copies of the text and the base, the verb's stderr), removed on every
# exit by the one EXIT trap.
_POST_TMPD=""
# shellcheck disable=SC2317  # run by the EXIT trap
_post_exit() {
  set +e
  [[ -z "$_POST_TMPD" ]] || rm -rf "$_POST_TMPD" 2>/dev/null
}
trap _post_exit EXIT
_POST_TMPD="$(mktemp -d "${TMPDIR:-/tmp}/post.XXXXXX")" \
  || die "cannot make a private temp directory"

# The text, copied once: the bytes hashed are the bytes staged.
text_copy="$_POST_TMPD/text"
cp -- "$file" "$text_copy" || die "cannot copy $file"
sha="$(bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" hash "$text_copy")" \
  || die "cannot hash $file"

# The body an edit was made from, copied once like the text; nothing for a
# comment.
base_copy="" base_sha=""
if [[ -n "$base" ]]; then
  base_copy="$_POST_TMPD/base"
  cp -- "$base" "$base_copy" || die "cannot copy $base"
  base_sha="$(bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" hash "$base_copy")" \
    || die "cannot hash $base"
fi

# _paths <NN>: the post's files.
_paths() {
  nn="$1"
  sidecar="$posts_dir/$nn-$kind.state"
  staged_text="$posts_dir/$nn-$kind.md"
  staged_record="$posts_dir/$nn-$kind.review.md"
  staged_base="$posts_dir/$nn-$kind.base.md"
  pending="$posts_dir/$nn-$kind.pending"
}

# _sc <Key>: a header value of the post's sidecar, or nothing.
_sc() { stuck_header_value "$sidecar" "$1"; }

# _sidecar_lines <state> <cause> <question> <url>: set _SC_TEXT to the
# sidecar's whole header, less its last newline; a key with no value is left
# out. It is built before any file is opened, and a writer puts it down with
# one printf, so the write's status is the printf's and a new sidecar is empty
# for as short a time as can be.
_sidecar_lines() {
  set -- State "$1" Step "$step" Kind "$kind" Target "$target" Sha256 "$sha" \
    Base-sha256 "$base_sha" Cause "$2" Question "$3" Url "$4"
  _SC_TEXT="$(
    while (( $# )); do
      if [[ -n "$2" ]]; then question_kv "$1" "$2"; printf '\n'; fi
      shift 2
    done)"
}

# _sidecar_write <state> [<cause> [<question> [<url>]]]: replace the sidecar
# whole, through a temp file beside it and question_move. 1 on a failed write.
_sidecar_write() {
  local tmp
  _sidecar_lines "$1" "${2:-}" "${3:-}" "${4:-}"
  tmp="$(mktemp "$posts_dir/.state.XXXXXX")" || return 1
  if ! printf '%s\n' "$_SC_TEXT" > "$tmp" \
     || ! chmod "$(stuck_umask_mode)" "$tmp" || ! question_move "$tmp" "$sidecar"; then
    rm -f "$tmp"
    return 1
  fi
}

# _sidecar_save <the arguments of _sidecar_write>: the same, or die.
_sidecar_save() { _sidecar_write "$@" || die "cannot write $sidecar"; }

# _stage: take the first number free in every kind (two sessions that stage
# different kinds in one instant can still share one: the create below is
# exclusive within a kind only), with an exclusive create of its sidecar,
# which writes the whole `staged` header in that one redirection. Sets the
# post's paths. The staged copies are _copy_in's, under the marker.
_stage() {
  local n rc f
  mkdir -p "$posts_dir" || die "cannot create $posts_dir"
  for (( n = 1; n <= 9999; n++ )); do
    printf -v nn '%02d' "$n"
    _paths "$nn"
    for f in "$posts_dir/$nn"-*.state; do
      [[ ! -e "$f" && ! -L "$f" ]] || continue 2
    done
    _sidecar_lines staged "" "" ""
    rc=0
    # 8: the file is this run's and the write failed. Any other failure is the
    # create's: another session took the number, or nothing can be created.
    ( set -C; { printf '%s\n' "$_SC_TEXT" || exit 8; } > "$sidecar" ) 2>/dev/null || rc=$?
    (( rc != 0 )) || return 0
    if (( rc == 8 )); then rm -f "$sidecar"; die "cannot write $sidecar"; fi
    [[ -e "$sidecar" || -L "$sidecar" ]] || die "cannot write $sidecar"
  done
  _refuse posts-full
}

# _copy_in: the staged copies, from the text and the base hashed and from
# --review, which may itself be the staged record.
_copy_in() {
  cat -- "$text_copy" > "$staged_text" || return 1
  if [[ -n "$base_copy" ]]; then cat -- "$base_copy" > "$staged_base" || return 1; fi
  [[ "$review" -ef "$staged_record" ]] || cat -- "$review" > "$staged_record"
}

# ---- the same post (C3) -------------------------------------------------------
# _same_post: set match to the NN of the post with this kind, target, hash and
# base (an edit rebuilt on a newer body is another edit, whatever its text)
# that decides (state order, then the lowest NN), or leave it empty. A sidecar
# with no State, or `superseded`, never matches; a State this version does not
# know matches last, and _settle refuses it.
declare -A _RANK=([posted]=1 [posted-by-hand]=2 [dropped]=3 [held]=4 [staged]=5)
_same_post() {
  local f n st best=99 r
  match=""
  [[ -d "$posts_dir" ]] || return 0
  for f in "$posts_dir"/*-"$kind".state; do
    [[ -f "$f" ]] || continue
    n="${f##*/}"; n="${n%%-*}"
    [[ "$n" =~ ^[0-9]{2,4}$ ]] || continue
    [[ -r "$f" ]] || die "cannot read $f"
    # A sidecar another session is still writing has no State yet.
    st="$(stuck_header_value "$f" State)"
    [[ -n "$st" && "$st" != superseded ]] || continue
    r="${_RANK[$st]:-6}"
    [[ "$(stuck_header_value "$f" Kind)" == "$kind" \
       && "$(stuck_header_value "$f" Target)" == "$target" \
       && "$(stuck_header_value "$f" Sha256)" == "$sha" \
       && "$(stuck_header_value "$f" Base-sha256)" == "$base_sha" ]] || continue
    # The glob lists in name order, so the first of a rank is its lowest NN.
    if (( r < best )); then best="$r" match="$n"; fi
  done
}

# ---- the log and stdout (C5) ---------------------------------------------------
# _log <message>: one checklist log entry; a failed write is reported and never
# changes the exit (the sidecar is the record of a post).
_log() {
  ( log_append "$issue_dir" "$step" "$1" ) 2>/dev/null \
    || echo "post.sh: could not log $noun $nn to $checklist" >&2
}

# _say <line>: one stdout line; a closed stdout, a pipe's included, is reported
# where it can be and never changes the exit.
_say() {
  trap '' PIPE
  printf '%s\n' "$1" 2>/dev/null || echo "post.sh: could not print: $1" >&2 || true
  trap - PIPE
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
    if [[ "$line" == post-gate:* ]]; then _log "$noun $nn $line"; fi
  done < "$errf"
}

# _gate_cause: the cause and detail of the verb's last `post-gate: <check>
# hold …` line, or gate-error.
_gate_cause() {
  local line cause=gate-error
  while IFS= read -r line; do
    if [[ "$line" =~ ^post-gate:\ [a-z]+\ hold\ (.+)$ ]]; then cause="${BASH_REMATCH[1]}"; fi
  done < "$errf"
  printf '%s\n' "$cause"
}

# _hold_post <cause>: the post is held on <cause> (the token, then the gate's
# detail): the sidecar first, then the marker (kept on post-unconfirmed), then
# the log, then stdout.
_hold_post() {
  local cause="$1" token="${1%% *}"
  _sidecar_save held "$cause"
  [[ "$token" == post-unconfirmed ]] || rm -f "$pending"
  _log_gate
  _log "$noun $nn held $token"
  _ask "$cause"
}

# ---- the hold (C6, C7) ----------------------------------------------------------
# _options <token>: the option ids of a cause, the recommended one first.
_options() {
  case "$1" in
    names-hit) echo "recompose release drop" ;;
    body-changed|review-missing|review-stale|review-blocking) echo "recompose drop" ;;
    unowned|push-mr|trust) echo "posted-by-hand drop" ;;
    post-unconfirmed) echo "posted-by-hand resend drop" ;;
    # denylist-missing, denylist-missing-unrecorded, denylist-empty,
    # no-utf8-locale, tracker-unavailable, gate-error, cannot-run, and
    # denylist-moved (#1356 changes its row); a cause outside the vocabulary is
    # a gate error.
    *) echo "release drop" ;;
  esac
}

# _option_text <id> <token>: the sentence of an option.
_option_text() {
  case "$kind:$1:$2" in
    edit-body:posted-by-hand:post-unconfirmed) echo "The edit is on the tracker; the post closes as posted-by-hand."; return ;;
    edit-body:resend:*) echo "The edit is not on the tracker; make it once more."; return ;;
  esac
  case "$1:$2" in
    recompose:body-changed) echo "Read the body again, rebuild the edit, review it afresh and post it as a new post; this post closes as superseded." ;;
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
  local token="${1%% *}" id rec=" (recommended)" what a_post="a comment to $target" this="this comment" do="post"
  if [[ "$kind" == edit-body ]]; then a_post="an edit of the body of $target" this="this edit" do="make"; fi
  what="was not sent: $token"
  [[ "$token" != post-unconfirmed ]] || what="may already be on the tracker, and no URL was recorded"
  printf '## Question\n\nPost %s, %s, %s. What should be done with it?\n\n' \
    "$nn" "$a_post" "$what"
  printf '## Impediment\n\n'
  case "$token" in
    post-unconfirmed) printf 'The tracker may already hold %s, and no URL was recorded: `%s`.\n\n' "$this" "$1" ;;
    body-changed) printf 'The issue body is no longer the one this edit was made from: `%s`.\n\n' "$1" ;;
    cannot-run) printf 'The %s backend cannot %s %s: `%s`.\n\n' "${backend:-configured}" "$do" "$this" "$1" ;;
    *) printf 'The leak gate held the post: `%s`.\n\n' "$1" ;;
  esac
  printf '## Options\n\n'
  for id in $(_options "$token"); do
    printf -- '- `%s`%s %s\n' "$id" "$rec" "$(_option_text "$id" "$token")"
    rec=""
  done
  printf '\n## Evidence\n\nposts/%s-%s.md\n' "$nn" "$kind"
}

# _stuck_waits: 0 iff STUCK is an unanswered question STUCK of the step.
_stuck_waits() {
  local stuck="$issue_dir/STUCK"
  [[ "$(stuck_kind "$issue_dir")" == question ]] \
    && [[ "$(question_step "$stuck" 2>/dev/null)" == "$step" ]] \
    && ! question_answered "$stuck"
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
  if _stuck_waits; then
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
  local f n="" of=post
  _live_question || return 0
  if [[ -n "$_LQ_NN" && -d "$posts_dir" ]]; then
    for f in "$posts_dir"/*.state; do
      [[ -f "$f" ]] || continue
      if [[ "$(stuck_header_value "$f" State)" == held \
            && "$(stuck_header_value "$f" Question)" == "$_LQ_NN" ]]; then
        n="${f##*/}"; n="${n%%-*}"
        [[ "$f" != *-edit-body.state ]] || of=edit
        break
      fi
    done
  fi
  if [[ -n "$n" ]]; then
    _refuse step-held "$of $n is held on question $_LQ_NN of step $step ($_LQ_PATH); answer it first"
  fi
  _refuse step-held "question ${_LQ_NN:-(unnumbered)} of step $step is unanswered ($_LQ_PATH); answer it first"
}

# _stuck_is_ours: 0 iff STUCK is an unanswered question STUCK of the step
# whose `## Evidence` names this post's text. Sets _SQ_NN.
_stuck_is_ours() {
  local stuck="$issue_dir/STUCK"
  _SQ_NN=""
  _stuck_waits || return 1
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

# _held_no_question <token> [<rc>]: the post stays held with no question: say
# so, print its line, and exit 1, or <rc> when it is a trust or quarantine code.
_held_no_question() {
  local token="$1" rc="${2:-1}"
  echo "post.sh: $noun $nn is held with no question" >&2
  _say "$nn held $token"
  if (( rc == HOST_CODE || rc == TRY_LATER || rc == QUARANTINE_CODE )); then exit "$rc"; fi
  exit 1
}

# _ask <cause>: one operator question for the held post, through hold.sh.
_ask() {
  local cause="$1" token="${1%% *}" qf out rc=0 rec qq
  # A live question that appeared after staging: hold.sh would rewrite it, so
  # no question is written.
  if _live_question; then
    echo "post.sh: question ${_LQ_NN:-(unnumbered)} of step $step is live ($_LQ_PATH)" >&2
    _held_no_question "$token"
  fi
  qf="$_POST_TMPD/question.md"
  _question_text "$cause" > "$qf" || { echo "post.sh: cannot write the question" >&2; _held_no_question "$token"; }
  out="$(bash "$PLUGIN_ROOT/scripts/hold.sh" "$project" "$issue" --step "$step" \
    --reason "$noun $nn held: $token" --question-file "$qf")" || rc=$?
  if (( rc == 3 )); then
    rec="${out##*$'\n'}"
    qq="${rec##*/}"; qq="${qq%%-*}"
    _sidecar_save held "$cause" "$qq"
    _say "$nn held $token"
    _ask_lines "$rec" "$step"
    exit 3
  fi
  if _stuck_is_ours; then
    _sidecar_save held "$cause" "$_SQ_NN"
    echo "post.sh: issue $issue is held on question $_SQ_NN ($issue_dir/STUCK)" >&2
    _say "$nn held $token"
    exit "$LEAK_HELD"
  fi
  echo "post.sh: hold.sh exited $rc and no question of this post was written" >&2
  _held_no_question "$token" "$rc"
}

# _held_again: a held post sent again (C7): nothing is sent, asked or logged.
_held_again() {
  local token qq qstep rec qstate
  token="$(_sc Cause)" qq="$(_sc Question)" qstep="$(_sc Step)"
  token="${token%% *}"
  [[ -n "$qq" ]] || _held_no_question "$token"
  _say "$nn held $token"
  rec="$issue_dir/questions/$qq-$qstep.md"
  qstate="$(question_state "$rec" 2>/dev/null)" || qstate=""
  if [[ "$qstate" == open && "$(stuck_header_value "$rec" Blocking)" != no ]]; then
    _ask_lines "$rec" "$qstep"
    exit 3
  fi
  if [[ "$qstate" == "done" ]]; then
    echo "post.sh: question $qq is answered; $noun $nn stays held until the answer is acted on (#$answered_by)" >&2
  else
    echo "post.sh: issue $issue is held on question $qq" >&2
  fi
  exit "$LEAK_HELD"
}

# _settle <state>: report a post that is not `staged`, and exit.
_settle() {
  case "$1" in
    posted|posted-by-hand|dropped) _say "$nn $1 unchanged"; exit 0 ;;
    held) _held_again ;;
  esac
  _refuse state "$noun $nn has a state this version does not know; look at $sidecar"
}

# _pending_check: a marker this post already has. Its sender alive on this
# host is another session sending it (`busy`, nothing written). Otherwise the
# sender has ended, and it wrote the sidecar before it removed the marker: so
# the State read after the marker is its last word. Still `staged`, with the
# marker there, the post may be on the tracker, and holds `post-unconfirmed`
# with no call.
_pending_check() {
  local k v pid="" host="" st
  [[ -e "$pending" || -L "$pending" ]] || return 0
  while read -r k v; do
    case "$k" in pid) pid="$v" ;; host) host="$v" ;; esac
  done < "$pending" 2>/dev/null || true
  if [[ "$host" == "$(_host)" && "$pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null; then
    _refuse busy "$noun $nn is being sent by process $pid on this host; wait for it to end"
  fi
  st="$(_sc State)"
  [[ "$st" == staged ]] || _settle "$st"
  [[ -e "$pending" || -L "$pending" ]] || return 0
  _hold_post post-unconfirmed
}

# _take_marker: create the marker, whole or not at all, never over one that is
# there: a marker read half-written would name no live sender. 1 when it is not
# this run's.
_take_marker() {
  local tmp
  tmp="$(mktemp "$posts_dir/.pending.XXXXXX")" || return 1
  printf 'pid %s\nhost %s\n' "$$" "$(_host)" > "$tmp" || { rm -f "$tmp"; return 1; }
  question_publish "$tmp" "$pending"
}

# _send: the one call of the verb. Everything a send changes is changed under
# the marker, after the State is read again: another session may have sent the
# post since it was found.
_send() {
  local rc=0 out url st verb=post-comment
  local -a from=()
  if ! _take_marker; then
    [[ -e "$pending" || -L "$pending" ]] || die "cannot write $pending"
    _refuse busy "another session has just started to send $noun $nn; wait for it to end"
  fi
  st="$(_sc State)" || st=""
  [[ "$st" == staged ]] || { rm -f "$pending"; _settle "$st"; }
  if ! _copy_in || ! { [[ "$(_sc Step)" == "$step" ]] || _sidecar_write staged; }; then
    rm -f "$pending"
    die "cannot stage $noun $nn in $posts_dir"
  fi
  # Only a built-in backend whose script is readable is called; the verb is
  # always the plugin's own.
  if ! stage_map_builtin "$backend" || [[ ! -f "$PLUGIN_ROOT/scripts/issue/$backend.sh" \
       || ! -r "$PLUGIN_ROOT/scripts/issue/$backend.sh" ]]; then
    _hold_post cannot-run
  fi
  if [[ "$kind" == edit-body ]]; then verb=edit-body from=(--base "$staged_base"); fi
  out="$(bash "$PLUGIN_ROOT/scripts/issue/$backend.sh" "$verb" "$repo" "$num" \
    --project "$project" --issue "$issue_name" --file "$staged_text" "${from[@]}" --review "$staged_record" 2>"$errf")" || rc=$?
  cat -- "$errf" >&2 2>/dev/null || true
  url="${out%%$'\n'*}"
  if (( rc == 0 )) && [[ "$url" == https://* ]]; then
    _sidecar_write posted "" "" "$url" || die "$noun $nn was posted at $url, but $sidecar could not be written"
    rm -f "$pending"
    _log_gate
    _log "$noun $nn posted $url"
    _say "$nn posted $url"
    exit 0
  fi
  if (( rc == LEAK_HELD )); then _hold_post "$(_gate_cause)"; fi
  if (( rc == HOST_CODE || rc == QUARANTINE_CODE )); then
    # Nothing was written: the post stays staged, and a later run sends it.
    rm -f "$pending"
    _log_gate
    exit "$rc"
  fi
  (( rc != 2 )) || _hold_post cannot-run
  # Any other exit, or 0 with no URL: the write may be on the tracker.
  _hold_post post-unconfirmed
}

# ---- main ----------------------------------------------------------------------
_same_post
if [[ -n "$match" ]]; then
  _paths "$match"
  st="$(_sc State)"
  [[ "$st" == staged ]] || _settle "$st"
  _pending_check
else
  _step_held
  _stage
fi
_send
