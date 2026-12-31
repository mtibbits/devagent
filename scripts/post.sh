#!/usr/bin/env bash
# scripts/post.sh — post a tracker comment (#927), or replace an issue's body
# (#967), after the leak gate; act on the operator's answers to the posts it held
# (#1331, #1374).
#
#   post.sh <project> <issue> (--kind comment | --kind edit-body --base <base>) --target <repo>#<n> --file <post> --review <record>
#   post.sh <project> <issue> --resume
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

POST_USAGE='post.sh <project> <issue> (--kind comment | --kind edit-body --base <base>) --target <repo>#<n> --file <post> --review <record> | post.sh <project> <issue> --resume'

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
project="" issue="" kind="" base="" target="" file="" review="" resume=0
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
    --resume) (( ! resume )) || _refuse usage; resume=1; shift ;;
    -*) _refuse usage ;;
    *) _pos+=("$1"); shift ;;
  esac
done
(( ${#_pos[@]} == 2 )) || _refuse usage
project="${_pos[0]}" issue="${_pos[1]}"
[[ -n "$project" && -n "$issue" ]] || _refuse usage

# _kind_words: what differs by kind, for the post in kind and target: the backend
# verb; noun, what the log, the hold reason and stderr call the post, so posts of
# two kinds are told apart there; the question's words; and the target's two
# parts. 1 for a kind that is not known.
_kind_words() {
  case "$kind" in
    comment)
      verb=post-comment noun=post thing=comment act="post this comment"
      a_post="a comment to $target" ;;
    edit-body)
      verb=edit-body noun=edit thing=edit act="make this edit"
      a_post="an edit of the body of $target" ;;
    *) return 1 ;;
  esac
  repo="${target%#*}" num="${target##*#}"
}

if (( resume )); then
  # --resume takes no flag of the send form.
  [[ -z "$kind$base$target$file$review" ]] || _refuse usage
else
  [[ -n "$target" && -n "$file" && -n "$review" ]] || _refuse usage
  _kind_words || _refuse usage
  # An edit has a base, and a comment has none.
  if [[ "$kind" == edit-body ]]; then [[ -n "$base" ]] || _refuse usage; else [[ -z "$base" ]] || _refuse usage; fi
  _target_ok "$target" || _refuse usage
fi
# hold.sh's id shape (the notifications file's issue rule).
if ! [[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || ! _state_issue_id_ok "$issue"; then _refuse usage; fi
config_is_project "$project" || _refuse usage
# The backend, read once (C4). A GitHub target must also pass the verb's own
# repo shape, so a malformed one is refused here and never becomes a hold.
backend="$(config_get_project_field "$project" issue_source.backend 2>/dev/null)" || backend=""
if (( ! resume )) && [[ "$backend" == github ]]; then _gh_repo_ok "$repo" || _refuse usage; fi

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
if (( ! resume )); then
  [[ -f "$file" && -r "$file" && -f "$review" && -r "$review" ]] || _refuse file
  [[ -z "$base" || ( -f "$base" && -r "$base" ) ]] || _refuse file '--base must name a readable regular file'
  if [[ "$kind" == edit-body ]] && ! LC_ALL=C grep -qa '[^[:space:]]' -- "$file"; then
    _refuse file 'the --file of an edit must have text: without any it would clear the issue'
  fi
fi

# ---- the post's record (C2) -------------------------------------------------
posts_dir="$issue_dir/posts"
# An issue that never staged a post has nothing to resume.
if (( resume )) && [[ ! -d "$posts_dir" ]]; then exit 0; fi
issue_name="${issue_dir##*/}"

# The private temps (copies of the text and the base, the verb's stderr),
# removed on every exit by the one EXIT trap.
_POST_TMPD=""
# shellcheck disable=SC2317  # run by the EXIT trap
_post_exit() {
  set +e
  [[ -z "$_POST_TMPD" ]] || rm -rf "$_POST_TMPD" 2>/dev/null
}
trap _post_exit EXIT
_POST_TMPD="$(mktemp -d "${TMPDIR:-/tmp}/post.XXXXXX")" \
  || die "cannot make a private temp directory"

# The send form's text, copied once: the bytes hashed are the bytes staged. The
# body an edit was made from is copied once like it; nothing for a comment.
text_copy="$_POST_TMPD/text" sha="" base_copy="" base_sha=""
# Header values that only --resume sets (_sidecar_lines).
acted="" unconfirmed=""
if (( ! resume )); then
  cp -- "$file" "$text_copy" || die "cannot copy $file"
  sha="$(bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" hash "$text_copy")" \
    || die "cannot hash $file"
fi
if [[ -n "$base" ]]; then
  base_copy="$_POST_TMPD/base"
  cp -- "$base" "$base_copy" || die "cannot copy $base"
  base_sha="$(bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" hash "$base_copy")" \
    || die "cannot hash $base"
fi

# _paths <NN>: the post's files; a comment has no staged base.
_paths() {
  nn="$1"
  sidecar="$posts_dir/$nn-$kind.state"
  staged_text="$posts_dir/$nn-$kind.md"
  staged_record="$posts_dir/$nn-$kind.review.md"
  staged_base=""
  [[ "$kind" != edit-body ]] || staged_base="$posts_dir/$nn-$kind.base.md"
  pending="$posts_dir/$nn-$kind.pending"
}

# _hash_is <file> <sha256>: 0 iff the staged <file> is there and has that hash.
_hash_is() { [[ "$(bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" hash "$1" 2>/dev/null)" == "$2" ]]; }

# _marked: 0 iff the post has a marker, a dangling link included.
_marked() { [[ -e "$pending" || -L "$pending" ]]; }

# _sc <Key>: a header value of the post's sidecar, or nothing.
_sc() { stuck_header_value "$sidecar" "$1"; }

# _sidecar_lines <state> <cause> <question> <url>: set _SC_TEXT to the
# sidecar's whole header, less its last newline; a key with no value is left
# out. It is built before any file is opened, and a writer puts it down with
# one printf, so the write's status is the printf's and a new sidecar is empty
# for as short a time as can be. Acted, the last question whose answer was used,
# is in acted, and unconfirmed is `yes` for an edit that was ever held
# post-unconfirmed: every later write keeps both.
_sidecar_lines() {
  set -- State "$1" Step "$step" Kind "$kind" Target "$target" Sha256 "$sha" \
    Base-sha256 "$base_sha" Cause "$2" Question "$3" Acted "$acted" \
    Unconfirmed "$unconfirmed" Url "$4"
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
# with no State never matches; a State this version does not know matches after
# the others, and _settle refuses it. A `superseded` post matches last, and only
# with the review record it was held with: the operator asked for another text,
# and a session that lost that answer would send the old one. A new record says
# that the text was looked at again; declined then names that post, for stderr.
declare -A _RANK=([posted]=1 [posted-by-hand]=2 [dropped]=3 [held]=4 [staged]=5 [superseded]=7)
_same_post() {
  local f n st best=99 r
  match="" declined=""
  [[ -d "$posts_dir" ]] || return 0
  for f in "$posts_dir"/*-"$kind".state; do
    [[ -f "$f" ]] || continue
    n="${f##*/}"; n="${n%%-*}"
    [[ "$n" =~ ^[0-9]{2,4}$ ]] || continue
    [[ -r "$f" ]] || die "cannot read $f"
    # A sidecar another session is still writing has no State yet.
    st="$(stuck_header_value "$f" State)"
    [[ -n "$st" ]] || continue
    r="${_RANK[$st]:-6}"
    [[ "$(stuck_header_value "$f" Kind)" == "$kind" \
       && "$(stuck_header_value "$f" Target)" == "$target" \
       && "$(stuck_header_value "$f" Sha256)" == "$sha" \
       && "$(stuck_header_value "$f" Base-sha256)" == "$base_sha" ]] || continue
    if [[ "$st" == superseded ]] && ! cmp -s -- "$review" "$posts_dir/$n-$kind.review.md"; then
      declined="$n"
      continue
    fi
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
# _options <token>: the option ids of a cause, the recommended one first. A
# changed body may be the edit's own first attempt, changed since.
_options() {
  case "$1" in
    names-hit) echo "recompose release drop" ;;
    body-changed) echo "recompose${unconfirmed:+ posted-by-hand} drop" ;;
    base-damaged|review-missing|review-stale|review-blocking) echo "recompose drop" ;;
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
  case "$1:$2" in
    recompose:body-changed|recompose:base-damaged) echo "Read the body again, rebuild the edit, review it afresh and post it as a new post; this post closes as superseded." ;;
    recompose:*) echo "Rewrite the text, review it afresh and post it as a new post; this post closes as superseded." ;;
    release:names-hit) echo "Send this text as it is: only for a false positive, once the name is on a \`# public:\` line." ;;
    release:denylist-moved) echo "Send this text as it is, once the denylist path is settled." ;;
    release:*) echo "Send this text as it is, once the cause is fixed outside the text." ;;
    posted-by-hand:post-unconfirmed) echo "The $thing is on the tracker; the post closes as posted-by-hand." ;;
    posted-by-hand:body-changed) echo "The edit was made; the post closes as posted-by-hand." ;;
    posted-by-hand:*) echo "You made the write yourself; the post closes as posted-by-hand." ;;
    resend:*) echo "The $thing is not on the tracker; send it once more." ;;
    drop:*) echo "Do not post this text; the post closes as dropped." ;;
  esac
}

# shellcheck disable=SC2016  # the backticks are the question's markdown
# _question_text <cause>: the question file. The Impediment holds the cause and
# the gate's detail, never a name; the Evidence names the post's text alone.
_question_text() {
  local token="${1%% *}" id rec=" (recommended)" what
  what="was not sent: $token"
  [[ "$token" != post-unconfirmed ]] || what="may already be on the tracker, and no URL was recorded"
  [[ "$token" != body-changed && "$token" != base-damaged || -z "$unconfirmed" ]] \
    || what="was not sent again: $token; an earlier attempt was never confirmed, so the edit may already have been made"
  printf '## Question\n\nPost %s, %s, %s. What should be done with it?\n\n' \
    "$nn" "$a_post" "$what"
  printf '## Impediment\n\n'
  case "$token" in
    post-unconfirmed) printf 'The tracker may already hold this %s, and no URL was recorded: `%s`.\n\n' "$thing" "$1" ;;
    body-changed) printf 'The issue body is no longer the one this edit was made from: `%s`.\n\n' "$1" ;;
    base-damaged) printf 'The stored base of this edit is missing, or is not the body the edit was made from: `posts/%s` (`%s`).\n\n' "${staged_base##*/}" "$1" ;;
    cannot-run) printf 'The %s backend cannot %s: `%s`.\n\n' "${backend:-configured}" "$act" "$1" ;;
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
  question_post "$stuck" && [[ "$_QP_PATH" == "posts/$nn-$kind.md" ]] || return 1
  _SQ_NN="$(question_number "$stuck" 2>/dev/null)" || return 1
}

# _ask_lines <record> <step>: the ASK block (next.sh's, with this script's
# --resume in the place of next). The model follows an ASK: line wherever it
# sees one, so --resume prints it once, last, from its main shell alone.
_ask_lines() {
  _say "ASK: $1"
  _say "  After the reply is recorded, continue: post.sh $project $issue --resume"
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

# _wait_on <question>: --resume alone: the post stays held while <question>, its
# own or the step's live one, is unanswered; the exit is that question's.
_wait_on() {
  [[ "$1" != */STUCK ]] || _still "$LEAK_HELD"
  _still 3
}

# _ask <cause>: one operator question for the held post, through hold.sh.
_ask() {
  local cause="$1" token="${1%% *}" qf out rc=0 rec qq
  # A live question that appeared after staging: hold.sh would rewrite it, so
  # no question is written.
  if _live_question; then
    echo "post.sh: question ${_LQ_NN:-(unnumbered)} of step $step is live ($_LQ_PATH)" >&2
    (( ! resume )) || _wait_on "$_LQ_PATH"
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
    (( resume )) || _ask_lines "$rec" "$step"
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
  if [[ -z "$qq" ]]; then
    # --resume asks about a post of its own step.
    [[ "$qstep" == "$step" ]] || _held_no_question "$token"
    _say "$nn held $token"
    echo "post.sh: $noun $nn is held with no question; run post.sh $project $issue --resume to ask one" >&2
    exit "$LEAK_HELD"
  fi
  _say "$nn held $token"
  rec="$issue_dir/questions/$qq-$qstep.md"
  qstate="$(question_state "$rec" 2>/dev/null)" || qstate=""
  if [[ "$qstate" == open && "$(stuck_header_value "$rec" Blocking)" != no ]]; then
    _ask_lines "$rec" "$qstep"
    exit 3
  fi
  if [[ "$qstate" == "done" && "$qstep" != "$step" ]]; then
    echo "post.sh: question $qq is answered, but step $qstep holds $noun $nn and the current step is $step; nothing acts on the answer" >&2
  elif [[ "$qstate" == "done" ]]; then
    echo "post.sh: question $qq is answered; run post.sh $project $issue --resume to act on it" >&2
  else
    echo "post.sh: issue $issue is held on question $qq" >&2
  fi
  exit "$LEAK_HELD"
}

# _declined <NN>: name on stderr the answer that asked for another text than post
# <NN>'s.
_declined() {
  local f="$posts_dir/$1-$kind.state" qq
  qq="$(stuck_header_value "$f" Question)"
  echo "post.sh: the operator wants another text than $noun $1's${qq:+; the answer is in $issue_dir/questions/$qq-$(stuck_header_value "$f" Step).md; read it}" >&2
}

# _settle <state>: report a post that is not `staged`, and exit. A `superseded`
# one gets --resume's line again: the step writes another text.
_settle() {
  case "$1" in
    posted|posted-by-hand|dropped) _say "$nn $1 unchanged"; exit 0 ;;
    superseded)
      _declined "$nn"
      _say "$nn closed superseded"
      exit 0 ;;
    held) _held_again ;;
  esac
  _refuse state "$noun $nn has a state this version does not know; look at $sidecar"
}

# _sender_alive: 0 iff the post has a marker whose sender is alive on this host.
# Sets _SENDER, its pid.
_sender_alive() {
  local k v host=""
  _SENDER=""
  while read -r k v; do
    case "$k" in pid) _SENDER="$v" ;; host) host="$v" ;; esac
  done 2>/dev/null < "$pending" || true
  [[ "$host" == "$(_host)" && "$_SENDER" =~ ^[1-9][0-9]*$ ]] && kill -0 "$_SENDER" 2>/dev/null
}

# _pending_check: a marker this post already has. Its sender alive on this
# host is another session sending it (`busy`, nothing written). Otherwise the
# sender has ended, and it wrote the sidecar before it removed the marker: so
# the State read after the marker is its last word. Still `staged`, with the
# marker there, the post may be on the tracker, and holds `post-unconfirmed`
# with no call.
_pending_check() {
  local st
  _marked || return 0
  if _sender_alive; then
    _refuse busy "$noun $nn is being sent by process $_SENDER on this host; wait for it to end"
  fi
  st="$(_sc State)"
  [[ "$st" == staged ]] || _settle "$st"
  _marked || return 0
  _hold_post post-unconfirmed
}

# _take_marker: create the marker, whole or not at all, never over one that is
# there: a marker read half-written would name no live sender. 1 when it is not
# this run's. The pid is $BASHPID, the shell that sends: --resume's sending
# subshell outlives a killed parent, and $$ would then name a dead sender.
_take_marker() {
  local tmp
  tmp="$(mktemp "$posts_dir/.pending.XXXXXX")" || return 1
  printf 'pid %s\nhost %s\n' "$BASHPID" "$(_host)" > "$tmp" || { rm -f "$tmp"; return 1; }
  question_publish "$tmp" "$pending"
}

# _send: the send form's staging, then the call. Everything a send changes is
# changed under the marker, after the State is read again: another session may
# have sent the post since it was found.
_send() {
  local st
  if ! _take_marker; then
    _marked || die "cannot write $pending"
    _refuse busy "another session has just started to send $noun $nn; wait for it to end"
  fi
  st="$(_sc State)" || st=""
  [[ "$st" == staged ]] || { rm -f "$pending"; _settle "$st"; }
  if ! _copy_in || ! { [[ "$(_sc Step)" == "$step" ]] || _sidecar_write staged; }; then
    rm -f "$pending"
    die "cannot stage $noun $nn in $posts_dir"
  fi
  _call
}

# _call: the one call of the verb, for both forms, on the staged copies and under
# this run's marker. It maps the verb's exit and always exits.
_call() {
  local rc=0 out url
  # Only a built-in backend whose script is readable is called; the verb is
  # always the plugin's own.
  if ! stage_map_builtin "$backend" || [[ ! -f "$PLUGIN_ROOT/scripts/issue/$backend.sh" \
       || ! -r "$PLUGIN_ROOT/scripts/issue/$backend.sh" ]]; then
    _hold_post cannot-run
  fi
  out="$(bash "$PLUGIN_ROOT/scripts/issue/$backend.sh" "$verb" "$repo" "$num" \
    --project "$project" --issue "$issue_name" --file "$staged_text" ${staged_base:+--base "$staged_base"} \
    --review "$staged_record" 2>"$errf")" || rc=$?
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
    # Nothing was written: the post stays staged, and a later run sends it; or
    # held, its answer used up, and a later --resume asks again.
    rm -f "$pending"
    _log_gate
    (( ! resume )) || _still "$rc"
    exit "$rc"
  fi
  (( rc != 2 )) || _hold_post cannot-run
  # Any other exit, or 0 with no URL: the write may be on the tracker.
  _hold_post post-unconfirmed
}

# ---- --resume (#1331) -----------------------------------------------------------
# _held_still: 0 iff the post is still held on question <own>, with no live
# sender. Read under the question lock: the marker before the State, since a
# sender writes the State before it removes its marker.
_held_still() {
  if _sender_alive; then
    echo "post.sh: $noun $nn is being sent by process $_SENDER on this host; left alone" >&2
    return 1
  fi
  if [[ "$(_sc State)" != held || "$(_sc Question)" != "$own" ]]; then
    echo "post.sh: another session has changed $noun $nn; left alone" >&2
    return 1
  fi
}

# _lock_held: take the question lock on a post that is still held, or exit 1.
_lock_held() {
  question_lock "$issue_dir" || exit 1
  _held_still || exit 1
}

# _bound: the question the post is held on. It is the newest question of the step
# that names this post and has at least the number in the sidecar (own): a
# higher number is a question whose number a crash kept out of the sidecar. A
# file of the sidecar's number that names something else is another question's,
# whose record is gone from under it, and never decides. Sets _BQ (the number,
# or empty), _BQ_PATH and _BQ_STATE: open, unfinished, unreadable, done, or none.
# 1 when the questions cannot be listed.
_bound() {
  local list state n st k path
  _BQ="" _BQ_PATH="" _BQ_STATE=none
  list="$(question_list "$issue_dir")" || return 1
  while IFS=$'\t' read -r state n st k path; do
    [[ "$st" == "$step" && "$k" == blocking && "$n" =~ ^[0-9]{2,4}$ ]] || continue
    # The list is in number order, a STUCK before the record of its number.
    (( 10#$n >= 10#${own:-0} )) && [[ "$n" != "$_BQ" ]] || continue
    if [[ ! -r "$path" ]]; then
      [[ "$n" == "$own" ]] || continue
      state=unreadable
    else
      question_post "$path" && [[ "$_QP_PATH" == "posts/$nn-$kind.md" ]] || continue
    fi
    _BQ="$n" _BQ_PATH="$path" _BQ_STATE="$state"
  done <<< "$list"
}

# _still <rc>: the post stays as it is: its line, and the exit.
_still() { _say "$nn held ${cause%% *}"; exit "$1"; }

# _ask_again: the post's answer is used, or it has no question: ask, or wait
# behind the step's live question. No session can send it meanwhile, but one
# that is sending it now has used the answer too.
_ask_again() {
  _lock_held
  question_unlock
  ! _live_question || _wait_on "$_LQ_PATH"
  _hold_post "$cause"
}

# _act: use the answer to question _BQ, once (the claim), then do what it says.
# The acted-on entry is the claim: it is tested and written under the question
# lock, before anything is done, so two sessions cannot use one answer and a
# crash leaves it used. The sidecar's Acted is the same claim, for a log entry
# that another script's rewrite of the checklist loses. A close is whole under
# the lock; a send takes its marker there, and the sidecar says `held` until the
# verb's exit is mapped: a crash leaves a marker, and the next run asks.
_act() {
  local opt text ok=0 rc=0 st=""
  opt="$(question_answer_value "$_BQ_PATH" Option)" text="$(question_answer_value "$_BQ_PATH" Text)"
  if [[ -z "$opt" || "$opt" == "(none)" ]]; then
    opt=""
    [[ -z "$text" || "$text" == "(none)" ]] || ok=1
  else
    _QV_IDS=()
    if question_body "$_BQ_PATH" > /dev/null; then _question_check "$step" issue || true; fi
    [[ " ${_QV_IDS[*]} " != *" $opt "* ]] || ok=1
  fi
  case "$opt" in
    release|resend) ;;
    posted-by-hand) st=posted-by-hand ;;
    drop) st=dropped ;;
    recompose|"") st=superseded ;;
    *) ok=0 ;;
  esac
  if (( ! ok )); then
    echo "post.sh: the answer to question $_BQ is neither one of its options nor a text ($_BQ_PATH); $noun $nn stays held" >&2
    _still "$LEAK_HELD"
  fi
  _lock_held
  question_acted_logged "$issue_dir" "$_BQ" || rc=$?
  if (( rc != 1 )) || [[ "$(_sc Acted)" == "$_BQ" ]]; then
    echo "post.sh: another session has used the answer to question $_BQ; $noun $nn is left alone" >&2
    exit 1
  fi
  # Read back, not trusted: without the entry nothing may be done.
  ( log_append "$issue_dir" "$step" "$QUESTION_ACTED_LOGGED $_BQ (${opt:-text})" ) 2>/dev/null || true
  if ! question_acted_logged "$issue_dir" "$_BQ"; then
    echo "post.sh: could not log that question $_BQ was acted on; nothing was done for $noun $nn" >&2
    exit 1
  fi
  acted="$_BQ"
  _sidecar_save held "$cause" "$_BQ"
  [[ -z "$text" || "$text" == "(none)" ]] \
    || echo "post.sh: the operator's text is in $_BQ_PATH; read it" >&2
  # A marker says that the post may be on the tracker. Only posted-by-hand, resend
  # and drop answer that: a superseded post's text could be sent again.
  if [[ "$opt" == release || "$st" == superseded ]] && _marked; then
    question_unlock
    _hold_post post-unconfirmed
  fi
  if [[ -n "$st" ]]; then
    _sidecar_save "$st" "" "$_BQ"
    rm -f "$pending"
    _log "$noun $nn closed $st"
    question_unlock
    _say "$nn closed $st"
    exit 0
  fi
  if ! _hash_is "$staged_text" "$sha"; then
    question_unlock
    echo "post.sh: $staged_text is not the text that was reviewed; $noun $nn is not sent" >&2
    [[ "$cause" == post-unconfirmed ]] || cause="review-stale"
    _hold_post "$cause"
  fi
  # The verb writes over a body that equals the base it is given, so that base
  # must be the one the edit was made from. The marker goes with this hold, so
  # that recompose can close the edit; unconfirmed keeps what it said.
  if [[ -n "$staged_base" ]] && ! _hash_is "$staged_base" "$base_sha"; then
    question_unlock
    echo "post.sh: $staged_base is not the base this edit was made from; edit $nn is not sent" >&2
    _hold_post base-damaged
  fi
  rm -f "$pending"
  _take_marker || die "cannot write $pending"
  question_unlock
  _call
}

# _resume_post <sidecar>: one held post, in a subshell of its own (the hold and
# the send end in an exit). A post that is not held is nothing to do, but one
# whose send was cut short is named: a step that writes its text in other words
# would send a second one.
_resume_post() {
  local name="${1##*/}" by bad="" own cause rc=0
  rm -f "$errf"   # the last post's gate lines
  nn="${name%%-*}" kind="${name#*-}"
  kind="${kind%.state}"
  _paths "$nn"
  if [[ ! -f "$sidecar" || ! -r "$sidecar" ]]; then
    echo "post.sh: cannot read $sidecar" >&2
    exit 1
  fi
  if [[ "$(_sc State)" != held ]]; then
    # The marker first, then the State: _pending_check's order.
    if _marked && ! _sender_alive && [[ "$(_sc State)" == staged ]] && _marked; then
      echo "post.sh: the send of $sidecar was cut short, and its text may be on the tracker; send the same file again to be asked about it" >&2
    fi
    exit 0
  fi
  by="$(_sc Step)" target="$(_sc Target)" sha="$(_sc Sha256)" base_sha="$(_sc Base-sha256)"
  if [[ "$(_sc Kind)" != "$kind" ]] || ! _kind_words; then bad=Kind
  elif [[ -z "$by" ]]; then bad=Step
  elif ! _target_ok "$target"; then bad=Target
  elif ! [[ "$sha" =~ ^[0-9a-f]{64}$ ]]; then bad=Sha256
  elif [[ "$kind" == edit-body && ! "$base_sha" =~ ^[0-9a-f]{64}$ ]]; then bad=Base-sha256
  elif ! [[ "$(_sc Question)" =~ ^([0-9]{2,4})?$ ]]; then bad=Question; fi
  if [[ -n "$bad" ]]; then
    echo "post.sh: $sidecar has no usable $bad; the post is left alone" >&2
    exit 1
  fi
  if [[ "$by" != "$step" ]]; then
    echo "post.sh: $noun $nn is held by step $by, not by $step; left alone" >&2
    exit 0
  fi
  own="$(_sc Question)" cause="$(_sc Cause)" acted="$(_sc Acted)"
  # Held with a marker: the post may be on the tracker, whatever held it.
  if _marked; then cause=post-unconfirmed; fi
  if [[ "$kind" == edit-body ]]; then
    unconfirmed="$(_sc Unconfirmed)"
    [[ "${cause%% *}" != post-unconfirmed ]] || unconfirmed=yes
  fi
  if ! _bound; then
    echo "post.sh: the questions of issue $issue cannot be listed; $noun $nn is left alone" >&2
    exit 1
  fi
  if [[ -n "$_BQ" && "$_BQ" != "$own" ]]; then
    _lock_held
    _sidecar_save held "$(_sc Cause)" "$_BQ"
    own="$_BQ"
    question_unlock
  fi
  case "$_BQ_STATE" in
    none) _ask_again ;;
    open) _wait_on "$_BQ_PATH" ;;
    done)
      # A STUCK becomes a record before its answer is done.
      [[ "$_BQ_PATH" != */STUCK ]] || _still "$LEAK_HELD" ;;
    *)
      echo "post.sh: the answer to question $_BQ is $_BQ_STATE ($_BQ_PATH); $noun $nn stays held" >&2
      _still "$LEAK_HELD" ;;
  esac
  question_acted_logged "$issue_dir" "$_BQ" || rc=$?
  if (( rc > 1 )); then
    echo "post.sh: cannot tell whether question $_BQ was acted on; $noun $nn is left alone" >&2
    exit 1
  fi
  if (( rc == 0 )) || [[ "$acted" == "$_BQ" ]]; then _ask_again; fi
  _act
}

# _worse <rc>: take a post's status into the run's (_RUN_RC). The order is by what
# the caller must do, not by number: a trust or quarantine code (the first seen),
# any other failure as 1, leak-held, 3, 0.
_RUN_RC=0 _RUN_RANK=0
_worse() {
  local rc="$1" rank=3
  case "$rc" in
    0) rank=0 ;;
    3) rank=1 ;;
    "$LEAK_HELD") rank=2 ;;
    "$HOST_CODE"|"$TRY_LATER"|"$QUARANTINE_CODE") rank=4 ;;
    *) rc=1 ;;
  esac
  if (( rank > _RUN_RANK )); then _RUN_RC="$rc" _RUN_RANK="$rank"; fi
}

# _resume: every held post of the issue, each reported before the next starts.
_resume() {
  local f rc
  for f in "$posts_dir"/*.state; do
    [[ -e "$f" || -L "$f" ]] || continue
    [[ "${f##*/}" =~ ^[0-9]{2,4}-[a-z][a-z-]*\.state$ ]] || continue
    # Not `( … ) || rc=$?`: errexit would be off inside.
    set +e
    ( set -e; trap question_unlock EXIT; _resume_post "$f" )
    rc=$?
    set -e
    _worse "$rc"
  done
  # The one live question of the step, a post's or its own. Answered meanwhile,
  # there is nothing to ask, and the next --resume acts on it.
  if (( _RUN_RC == 3 )) && _live_question && [[ "$_LQ_PATH" != */STUCK ]]; then
    _ask_lines "$_LQ_PATH" "$step"
  fi
  exit "$_RUN_RC"
}

# ---- main ----------------------------------------------------------------------
(( ! resume )) || _resume
_same_post
if [[ -n "$match" ]]; then
  _paths "$match"
  st="$(_sc State)"
  [[ "$st" == staged ]] || _settle "$st"
  _pending_check
else
  _step_held
  _stage
  if [[ -n "$declined" ]]; then
    _declined "$declined"
    echo "post.sh: $noun $nn has the same text under another review record, and goes on" >&2
  fi
fi
_send
