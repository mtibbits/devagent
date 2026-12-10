#!/usr/bin/env bash
# scripts/answer.sh — #964: record the operator's reply to an operator question
# and put the held step back in line.
#
#   answer.sh <project> <issue> [<NN>] [<option-id>] [--text-file <path>] [--in-session]
#   answer.sh <project> <issue> <NN> --finish
#   answer.sh <project> --capture <slug> [<NN>] [<option-id>] [--text-file <path>] [--in-session]
#   answer.sh <project> --capture <slug> <NN> --finish
#
# A question is a question STUCK (a hold) or an open record under questions/
# (an in-session ask). Under the issue's question lock, in this order, each
# stage skipped when its effect is already on disk: append the `## Answer`
# block; perform the chosen option's action and record it (`Action:`); return
# the held row (`[P]` when the issue is parked, else `[~]`) and log the answer;
# move the STUCK to questions/<NN>-<step>.md; append `Done:`; append one
# `answered` line to the notifications file; append `Notified:`. A re-run of
# the same answer, or `--finish`, resumes from the first stage not on disk.
# The format and the readers live in scripts/lib/question-actions.sh (#1244);
# spec §5.3, §7.3 and §7.6 (Standing answers).
#
# #965: with `--capture <slug>` in the issue's place the question is a capture
# draft's, in the capture's own directory (`<devdoc>/Captures/<slug>`,
# question_capture_dir), under that directory's question lock. The stages are
# the same but for what a capture does not have: it has no checklist, so no
# row is returned and no log entry is written, and nothing is resumed. Its
# `answered` line carries `capture` and always ends `; no resume`. A capture
# has no quarantine guard either.
#
# Exits: 0 done (also an identical re-run, or --finish with nothing left);
# 2 refused, nothing written (`answer.sh: refused (<id>): <rule>` on stderr);
# 3 could not run or could not tell, nothing written (`answer.sh: cannot …`);
# 4 the question lock's wait ran out, nothing written; 5 a stage after
# `## Answer` and before `Done:` failed, so the answer is unfinished (--finish
# completes it); 1 `Done:` is written but the `answered` line was not appended
# (--finish re-sends it); the trust or quarantine code.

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
source "$PLUGIN_ROOT/scripts/lib/notify.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"

# The rule printed with each refusal id. A rule never repeats the reply's text.
declare -A ANSWER_RULE=(
  [usage]='answer.sh <project> <issue> [<NN>] [<option-id>] [--text-file <path>] [--in-session] | answer.sh <project> <issue> <NN> --finish | answer.sh <project> --capture <slug> [<NN>] [<option-id>] [--text-file <path>] [--in-session] | answer.sh <project> --capture <slug> <NN> --finish'
  [unattended]='an unattended session never answers an operator question; the operator does'
  [issue]='the issue has no checklist'
  [capture]='--capture must name a draft under the project'"'"'s Captures directory'
  [no-log]='the checklist has no ## Log section'
  [no-question]='no open question of the issue matches; name an open question by its number'
  [ambiguous]='more than one question is open; name one by its number:'
  [number]="the question STUCK has no answer line, so it has no number; read its ## How to answer section"
  [unreadable]='cannot read the question or its ## Answer block'
  [list]='cannot list the questions of the issue'
  [option]="the option is not one of the question's options"
  [no-reply]='a reply needs an option, --text-file, or both'
  [text]='the text file must be readable UTF-8 with no control character, and once its lines are joined be one non-blank line of at most 2,000 characters other than (none)'
  [tag]="the option's action tag is not registered"
  [tag-check]="the option's action value was refused by its check"
  [recorded]='the question already has a different answer'
  [not-answered]='--finish needs an answered question; this one has no ## Answer'
  [notify]='the notifications check refused the answered line'
)

_ANSWER_REFUSED=0 _ANSWER_LOCKWAIT=0 _ANSWER_SAID=0

# _refuse <id> [<line>...]: the refusal line, then each <line>, exit 2.
_refuse() {
  local id="$1"
  shift
  printf 'answer.sh: refused (%s): %s\n' "$id" "${ANSWER_RULE[$id]}" >&2
  (( $# == 0 )) || printf '%s\n' "$@" >&2
  _ANSWER_REFUSED=1
  exit 2
}

# _cannot <what>: could not run or could not tell, exit 3.
_cannot() {
  printf 'answer.sh: cannot %s\n' "$1" >&2
  _ANSWER_SAID=1
  exit 3
}

# ---- the helpers of the answer ---------------------------------------------
# _normalise_text <file>: the text, one line, on stdout; 1 when it is refused.
# Bytes in, bytes out: strict UTF-8; NUL, DEL, C1 and the C0 controls other
# than tab, CR and LF refused; each CRLF, CR and LF becomes a space; outer blanks go; empty,
# `(none)` or over 2,000 code points refused.
_normalise_text() {
  [[ -f "$1" && -r "$1" ]] || return 1
  python3 -X utf8 -c '
import sys
data = sys.stdin.buffer.read()
try:
    s = data.decode("utf-8", "strict")
except UnicodeDecodeError:
    sys.exit(1)
if any((ord(c) < 32 and c not in "\t\r\n") or 127 <= ord(c) < 160 for c in s):
    sys.exit(1)
s = s.replace("\r\n", " ").replace("\r", " ").replace("\n", " ").strip()
if not s or s == "(none)" or len(s) > 2000:
    sys.exit(1)
sys.stdout.buffer.write(s.encode("utf-8"))
' < "$1"
}

# _recorded <file> <text-desc>: the `recorded:` line a `recorded` refusal
# prints under its rule.
_recorded() {
  printf '  recorded: Option %s, Text %s, Answered %s, By %s' \
    "$(question_answer_value "$1" Option)" "$2" \
    "$(question_answer_value "$1" Answered)" "$(question_answer_value "$1" By)"
}

# _append <file> <line>...: append the lines, after a newline when <file> does
# not end in one.
_append() {
  local f="$1" out
  shift
  printf -v out '%s\n' "$@"
  [[ ! -s "$f" || -z "$(tail -c 1 "$f")" ]] || out=$'\n'"$out"
  printf '%s' "$out" >> "$f"
}

# _kv <Key> <value>: a block line, label plus padding 13 columns.
_kv() { printf '%-13s%s' "$1:" "$2"; }

# Cached: answer.sh never parks or unparks, and each read starts python3.
_parked=""
_is_parked() {
  if [[ -z "$_parked" ]]; then
    _parked=0
    ! state_list_parked "$project" | grep -qxF -- "$issue" || _parked=1
  fi
  (( _parked ))
}

# ---- the lock: held to the end through the one EXIT trap -------------------
# The trap maps the status by stage: before `## Answer` a refusal keeps 2,
# the lock wait 4, and any other failure is 3; from `## Answer` to `Done:` a
# failure is 5; after `Done:` it is 1. subject_dir is the directory the
# question is in: the issue's, or the capture's (#965).
_ANSWER_STAGE=before _ANSWER_MADE_QDIR=0
_answer_exit() {
  local rc=$?
  # errexit is live in a trap: one failing rm must not skip the unlock.
  set +e
  question_unlock
  if (( _ANSWER_MADE_QDIR )); then rmdir "$subject_dir/questions" 2>/dev/null || true; fi
  (( rc != 0 )) || exit 0
  case "$_ANSWER_STAGE" in
    before)
      if (( rc == 2 && _ANSWER_REFUSED )) || (( rc == 4 && _ANSWER_LOCKWAIT )); then exit "$rc"; fi
      (( _ANSWER_SAID )) || printf 'answer.sh: cannot answer: a step failed before ## Answer (exit %s); nothing was written\n' "$rc" >&2
      exit 3 ;;
    answered) exit 5 ;;
    done) exit 1 ;;
  esac
}

# ---- the answer ------------------------------------------------------------
# _answer: record the reply to the question of the subject and finish it. The
# caller has set subject (`issue` or `capture`), subject_dir (the issue's
# directory, or the capture's) and subject_name (the issue, or the capture's
# slug), and for an issue checklist. It takes the question lock of subject_dir,
# held to the end through the one EXIT trap, and it always exits. A capture
# (#965) has no checklist: the stages that mark a row, write a log entry or
# decide a resume are an issue's alone.
_answer() {
  [[ -d "$subject_dir/questions" ]] || _ANSWER_MADE_QDIR=1
  trap _answer_exit EXIT
  mkdir -p "$subject_dir/questions" 2>/dev/null || { _ANSWER_MADE_QDIR=0; _cannot "create $subject_dir/questions"; }
  if ! question_lock "$subject_dir"; then
    printf 'answer.sh: the question lock is busy: %s; if no devagent command is running, remove it and run this again\n' \
      "$subject_dir/questions/.lock" >&2
    _ANSWER_LOCKWAIT=1
    exit 4
  fi

  # ---- which question --------------------------------------------------------
  list_rc=0
  list="$(question_list "$subject_dir")" || list_rc=$?
  (( list_rc == 0 )) || _refuse list
  q_stuck="" q_rec=""
  declare -a open_lines=()
  while IFS=$'\t' read -r _st _nn _step _kind _path; do
    [[ -n "$_path" ]] || continue
    _row="$_nn"$'\t'"$_step"$'\t'"$_kind"$'\t'"$_path"
    if [[ "$_path" == "$subject_dir/STUCK" ]]; then
      # A question STUCK with no answer line has no number: no record can be
      # named for it, so nothing is answered while it stands.
      [[ "$_nn" != - ]] || _refuse number
    fi
    if [[ -n "$nn" ]]; then
      [[ "$_nn" != - ]] && (( 10#$_nn == 10#$nn )) || continue
      if [[ "$_path" == "$subject_dir/STUCK" ]]; then
        q_stuck="$_row"
      elif [[ -z "$q_rec" ]]; then
        q_rec="$_row"
      fi
    elif [[ "$_st" == open ]]; then
      open_lines+=("  $_nn $_step $_kind $_path")
      q_rec="$_row"
    fi
  done <<< "$list"
  if [[ -z "$nn" ]]; then
    (( ${#open_lines[@]} <= 1 )) || _refuse ambiguous "${open_lines[@]}"
  fi
  _sel="${q_stuck:-$q_rec}"
  [[ -n "$_sel" ]] || _refuse no-question
  IFS=$'\t' read -r q_nn q_step q_kind q_path <<< "$_sel"
  is_stuck=0
  [[ "$q_path" != "$subject_dir/STUCK" ]] || is_stuck=1
  # A notify-only record (#965; question_list's kind, the `Blocking: no` header
  # line) held no row. The STUCK holds its row whatever its header reads.
  notify_only=0
  (( is_stuck )) || [[ "$q_kind" != notify-only ]] || notify_only=1
  printf -v nn2 '%02d' "$((10#$q_nn))"

  # The list calls a file it cannot read unfinished; the scan tells them apart.
  _question_scan "$q_path" || _refuse unreadable
  q_state="$_QS_STATE"

  # ---- the reply -------------------------------------------------------------
  # The recorded answer, for a question already answered.
  # A block is an answer only with all four keys answer.sh writes; a torn or
  # hand-made one is never finished. A question STUCK never holds `Done:` (the
  # move comes first), so a done STUCK is refused too.
  rec_opt="" rec_text=""
  if [[ "$q_state" != open ]]; then
    (( ! is_stuck )) || [[ "$q_state" != "done" ]] || _refuse unreadable
    rec_opt="$(question_answer_value "$q_path" Option)"
    rec_text="$(question_answer_value "$q_path" Text)"
    [[ -n "$rec_opt" && -n "$rec_text" && -n "$(question_answer_value "$q_path" Answered)" \
       && -n "$(question_answer_value "$q_path" By)" ]] || _refuse unreadable
  fi

  if (( finish )); then
    [[ "$q_state" != open ]] || _refuse not-answered
    opt="$rec_opt" text="$rec_text"
    [[ "$opt" != "(none)" ]] || opt=""
  else
    text="(none)"
    if (( have_t )); then
      text="$(_normalise_text "$tfile")" || _refuse text
    fi
  fi
  want_opt="${opt:-(none)}"

  if [[ "$q_state" != open ]] && ! (( finish )); then
    # An answer's identity is (NN, option, text); By: is not part of it.
    if [[ "$want_opt" != "$rec_opt" || "$text" != "$rec_text" ]]; then
      _tdesc="(none)"
      [[ "$rec_text" == "(none)" ]] || _tdesc="(text, see $q_path)"
      _refuse recorded "$(_recorded "$q_path" "$_tdesc")"
    fi
  fi
  if [[ "$q_state" == "done" && -n "$(question_answer_value "$q_path" Notified)" ]]; then
    printf 'answered question %s: %s\n' "$nn2" "$q_path"
    exit 0
  fi

  [[ -n "$opt" || "$text" != "(none)" ]] || _refuse no-reply

  # The chosen option: one of the question's options, its tag registered and
  # its value accepted.
  tag="" tag_value=""
  if [[ -n "$opt" ]]; then
    question_body "$q_path" > /dev/null || _refuse unreadable
    found=0
    while IFS= read -r _line; do
      [[ "$_line" =~ $QUESTION_OPTION_RE ]] || continue
      [[ "${BASH_REMATCH[1]}" == "$opt" ]] || continue
      found=1
      if [[ -n "${BASH_REMATCH[3]}" ]]; then tag="${BASH_REMATCH[4]}" tag_value="${BASH_REMATCH[5]}"; fi
      break
    done <<< "${_QL_BODY[Options]-}"
    (( found )) || _refuse option
    if [[ -n "$tag" ]]; then
      _trc=0
      question_action_check "$tag" "$tag_value" "$q_step" "$subject" || _trc=$?
      case "$_trc" in
        0) ;;
        2) _refuse tag ;;
        *) _refuse tag-check ;;
      esac
    fi
  fi

  # The record the answer ends in, and the line's own checks. A done record at
  # the STUCK's history name is an answer already given: never replaced.
  if (( is_stuck )); then
    record="$subject_dir/questions/$nn2-$q_step.md"
    if [[ -e "$record" ]] && [[ "$(question_state "$record" 2>/dev/null)" == "done" ]]; then
      _refuse recorded "$(_recorded "$record" "(see $record)")"
    fi
  else
    record="$q_path"
  fi
  _ans="${opt:-(text)}"
  # The answered line, spelled once for the check here and the append of stage
  # 8: its fields but the detail, and the detail up to the resume decision. It
  # names its subject, `issue=<issue>` or `capture=<slug>`, and its detail
  # opens `operator question` or `capture question`.
  _what="operator question"
  [[ "$subject" == issue ]] || _what="capture question"
  _fields=(event=answered "project=$project" "$subject=$subject_name" "step=$q_step" "question=$record")
  _detail="$_what $nn2 at $q_step; answered $_ans"
  _nrc=0
  _nout="$(notify_check "${_fields[@]}" "detail=$_detail; no resume" 2>&1)" || _nrc=$?
  if (( _nrc == 2 )); then
    if [[ -n "$_nout" ]]; then _refuse notify "$_nout"; else _refuse notify; fi
  fi
  if (( _nrc != 0 )); then
    [[ -z "$_nout" ]] || printf '%s\n' "$_nout" >&2
    _cannot "run the notifications check (exit $_nrc)"
  fi

  # ---- the stages ------------------------------------------------------------
  # Each stage is an append or one move, skipped when its effect is on disk, so a
  # re-run resumes from the file's own state.

  by="operator"
  (( ! in_session )) || by="in session"
  target="$q_path"
  # The resume decision, the end of the answered line: stage 5 makes it for an
  # issue, and a capture has nothing to resume.
  suffix=""
  [[ "$subject" == issue ]] || suffix="no resume"
  # The answer's checklist log entry, up to its option: its suffix is the resume
  # decision, read back by a re-run after the row's stage.
  entry_re="^- [0-9-]+ [0-9:]+  answer: answered question $nn2 \\("

  # 3. The block.
  if [[ "$q_state" == open ]]; then
    _append "$target" "" "## Answer" "" "$(_kv Option "$want_opt")" "$(_kv Text "$text")" \
      "$(_kv Answered "$(date -Iseconds)")" "$(_kv By "$by")"
    q_state=unfinished
  fi
  _rby="$(question_answer_value "$target" By)"
  [[ -z "$_rby" ]] || by="$_rby"
  if [[ "$q_state" == unfinished ]]; then
    _ANSWER_STAGE=answered

    # 4. The option's action: performed once (the registry's .performed marker),
    # recorded by the Action: line and, on an issue, one log entry.
    if [[ -n "$tag" ]]; then
      if [[ -z "$(question_answer_value "$target" Action)" ]]; then
        question_action_perform_held "$tag" "$tag_value" "$project" "$subject_name" "$nn2" "$q_step" "$subject" \
          || die "the action $tag $tag_value failed"
        _append "$target" "$(_kv Action "$tag $tag_value done $(date -Iseconds)")"
      fi
      if [[ "$subject" == issue ]]; then
        grep -qE "^- [0-9-]+ [0-9:]+  answer: question $nn2 action " "$checklist" \
          || log_append "$subject_dir" answer "question $nn2 action $tag $tag_value done"
      fi
    fi

    # 5. The held row, then the log entry that carries the resume decision. An
    # entry for <NN> means this stage is done, unless the STUCK's row still reads
    # [?]: the row is marked before the entry is written, so that entry is an
    # earlier answer's, reopened by hand and held again.
    # A capture has no row and no log: this stage is an issue's alone.
    if [[ "$subject" == issue ]]; then
      need_entry=1
      ! grep -qE "$entry_re" "$checklist" || need_entry=0
      mark=""
      if (( is_stuck )); then
        mark="$(checklist_active_step_state_by_name "$checklist" "$q_step" 2>/dev/null)" || mark=""
        [[ "$mark" != "?" ]] || need_entry=1
      fi
      if (( need_entry )); then
        suffix="no resume"
        if (( is_stuck )) && [[ -n "$mark" && "$mark" != x && "$mark" != - ]]; then
          want='~'
          if _is_parked; then want=P suffix=resume; fi
          [[ "$mark" == "$want" ]] || checklist_mark_by_name "$checklist" "$q_step" "$want"
        fi
        _ins=""
        [[ "$by" != "in session" ]] || _ins=" in session"
        log_append "$subject_dir" answer "answered question $nn2 (${opt:-text})$_ins; $suffix"
      fi
    fi

    # 6. The move to the history. W:d-749: a Windows rename can fail while a
    # reader holds the target open.
    if (( is_stuck )); then
      moved=0
      for _try in 1 2 3 4 5; do
        if mv -f "$subject_dir/STUCK" "$record" 2>/dev/null; then moved=1; break; fi
        sleep 0.2
      done
      (( moved )) || die "could not move $subject_dir/STUCK to $record"
    fi
    target="$record"

    # 7. Done: the answer can now be read.
    _append "$target" "$(_kv Done "$(date -Iseconds)")"
  fi
  _ANSWER_STAGE="done"

  # 8. The answered line, then Notified:.
  # Stage 5 set the suffix when it wrote the entry; a resumed run reads it back.
  if [[ -z "$suffix" ]]; then
    suffix="$(sed -nE "s/${entry_re}.*; (resume|no resume)"$'\r'"?\$/\\1/p" "$checklist" | tail -n 1)"
    [[ -n "$suffix" ]] || suffix="no resume"
  fi
  notify_append "${_fields[@]}" "detail=$_detail; $suffix" || exit 1
  _append "$target" "$(_kv Notified "$(date -Iseconds)")"

  printf 'answered question %s: %s\n' "$nn2" "$record"
  # The resume hint is an issue's: a capture is never parked. A notify-only
  # record held no row, so there is none to resume or to report as not returned.
  if [[ "$subject" == issue && "$by" != "in session" ]] && (( ! notify_only )) && _is_parked; then
    if [[ "$suffix" == resume ]]; then
      printf 'If no launcher runs this issue: /devagent:resume %s %s\n' "$project" "$issue"
    else
      mark="$(checklist_active_step_state_by_name "$checklist" "$q_step" 2>/dev/null)" || mark=absent
      printf 'row not returned: %s reads %s\n' "$q_step" "$mark"
    fi
  fi
  exit 0
}

# _capture: the answer to a capture's question (#965). It is called between
# the entry check and the quarantine guard, since a capture has no guard, and
# it always exits. Only the operator answers, here too; then the capture is
# resolved through question_capture_dir, the one resolver, and the answer is
# the stages of _answer in the capture's directory.
_capture() {
  local rc=0
  if devagent_unattended; then _refuse unattended; fi
  subject_dir="$(question_capture_dir "$project" "$capture" 2>/dev/null)" || rc=$?
  (( rc != 2 )) || _refuse capture
  (( rc == 0 )) || _cannot "resolve the devdoc directory of $project"
  subject=capture subject_name="$capture"
  _answer
}

# ---- argv ----------------------------------------------------------------
project="" issue="" capture="" nn="" opt="" tfile="" in_session=0 finish=0 have_t=0
_pos=()
while (( $# )); do
  case "$1" in
    --text-file)
      (( $# >= 2 )) && [[ -n "$2" ]] && (( ! have_t )) || _refuse usage
      tfile="$2" have_t=1
      shift 2 ;;
    --capture)
      # Its value is never empty, so a set variable is a repeated flag.
      (( $# >= 2 )) && [[ -n "$2" && -z "$capture" ]] || _refuse usage
      capture="$2"
      shift 2 ;;
    --in-session)
      (( ! in_session )) || _refuse usage
      in_session=1; shift ;;
    --finish)
      (( ! finish )) || _refuse usage
      finish=1; shift ;;
    -*) _refuse usage ;;
    *) _pos+=("$1"); shift ;;
  esac
done
# --capture <slug> (#965) takes the issue's place: the words after the project
# are then the number and the option, as they are after the issue.
if [[ -n "$capture" ]]; then
  (( ${#_pos[@]} >= 1 && ${#_pos[@]} <= 3 )) || _refuse usage
  project="${_pos[0]}"
  [[ -n "$project" ]] || _refuse usage
  _pos=("${_pos[@]:1}")
else
  (( ${#_pos[@]} >= 2 && ${#_pos[@]} <= 4 )) || _refuse usage
  project="${_pos[0]}" issue="${_pos[1]}"
  [[ -n "$project" && -n "$issue" ]] || _refuse usage
  _pos=("${_pos[@]:2}")
fi
NN_RE='^[0-9]{2,4}$'
case "${#_pos[@]}" in
  1) if [[ "${_pos[0]}" =~ $NN_RE ]]; then nn="${_pos[0]}"; else opt="${_pos[0]}"; fi ;;
  2) [[ "${_pos[0]}" =~ $NN_RE ]] || _refuse usage
     nn="${_pos[0]}" opt="${_pos[1]}" ;;
esac
[[ -z "$opt" || -n "${opt// /}" ]] || _refuse usage
if (( finish )); then
  [[ -n "$nn" && -z "$opt" ]] && (( ! have_t && ! in_session )) || _refuse usage
fi
# The tracker id shape hold.sh checks: one path component, no dot. A capture's
# slug is checked by its resolver, after the entry check.
if [[ -z "$capture" ]]; then
  [[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] && _state_issue_id_ok "$issue" || _refuse usage
fi
config_is_project "$project" || _refuse usage

trust_entry_check "answer" "$project"
# A capture has no quarantine guard: its flow leaves here (#965).
if [[ -n "$capture" ]]; then _capture; fi
quarantine_guard "answer" "$project" "$issue"

# Only the operator answers: never in an unattended session, with or without
# --in-session or --finish.
if devagent_unattended; then _refuse unattended; fi

# The directory, as answer-for-step.sh resolves it (`<devdoc>/<issue>`), so a
# devdoc that does not resolve is this script's own exit, not an inner shell's.
devdoc="$(project_devdoc_dir "$project" 2>/dev/null)" || _cannot "resolve the devdoc directory of $project"
issue_dir="${devdoc%/}/$issue"
checklist="$issue_dir/checklist.md"
[[ -d "$issue_dir" && -f "$checklist" ]] || _refuse issue
grep -q '^## Log' "$checklist" || _refuse no-log

subject=issue subject_dir="$issue_dir" subject_name="$issue"
_answer
