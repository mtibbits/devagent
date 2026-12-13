#!/usr/bin/env bash
# scripts/lib/round.sh — #1297: the reader of the round counter. It holds the
# line regexes, the note rule and the one scan of a checklist's `## Log`, so
# that scripts/checklist-round.sh, and the loops that call it, never read the
# Log a second way.
# Requires paths.sh, io.sh and active.sh, sourced by the caller before it.
# This file sets no shell option, prints nothing and never exits. round_scan
# sets globals that belong to the shell that called it: never call it inside
# `$( ... )`.
#
# A round line (spec §5.2, "Round entries") is a Log line whose step name is
# `round`. scripts/checklist-round.sh is its only writer, through log_append:
#   - <YYYY-MM-DD HH:MM>  round: <scope> run <R>; <tripped|clean>; rounds <N>/<A>; subject <sha256>[; <note>][; unchanged][; head <commit>]
# shellcheck disable=SC2034  # the regexes and the scan's globals are read by the caller

# The scopes; a Log line that claims to be a round line; and the whole of a
# line that is one. Groups of the last: 1 the scope, 2 R, 3 the outcome, 4 N,
# 5 A, 6 the subject, 7 the optional fields, each still behind its `; `.
ROUND_SCOPES='improve|review|redmr|split'
ROUND_ENTRY_RE='^- [0-9-]+ [0-9:]+  round: '
ROUND_LINE_RE="^- [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}  round: ($ROUND_SCOPES) run ([1-9][0-9]{0,5}); (tripped|clean); rounds (0|[1-9][0-9]{0,5})/([1-9][0-9]{0,5}); subject ([0-9a-f]{64})((; [^;]+)*)\$"
# The head field of a review or redmr line: group 1 is the commit.
ROUND_HEAD_RE='^head ([0-9a-f]{40}|[0-9a-f]{64})$'
# A reset marker: a Log line whose step name is `redraft` or `revise`, with any
# message. Group 1 is the name.
ROUND_RESET_RE='^- [0-9-]+ [0-9:]+  (redraft|revise): '
# A subject, as a round line carries it and as split's caller passes it.
ROUND_SUBJECT_RE='^[0-9a-f]{64}$'

# _round_err <id> <text>: what a failed read reports. The caller returns 1.
_round_err() { ROUND_ERR_ID="$1" ROUND_ERR_TEXT="$2"; }

# round_note_ok <text>: 0 iff <text> may be the note of a round line: 1 to 80
# bytes, no `;`, no control character, not all spaces, not `unchanged`, and
# not starting `head `. So a note can never be read as another field. The one
# rule for a note in argv and a note in a scanned line.
round_note_ok() {
  local LC_ALL=C t="${1-}"
  [[ -n "$t" ]] || return 1
  [[ "${#t}" -le 80 ]] || return 1
  [[ "$t" != *';'* ]] || return 1
  [[ "$t" != *[[:cntrl:]]* ]] || return 1
  [[ "$t" == *[!\ ]* ]] || return 1
  [[ "$t" != unchanged ]] || return 1
  [[ "$t" != 'head '* ]] || return 1
}

# round_subject_ok <text>: 0 iff <text> is a subject: 64 lower-case hex digits.
round_subject_ok() {
  local LC_ALL=C
  [[ "${1-}" =~ $ROUND_SUBJECT_RE ]]
}

# round_scan <checklist> <scope>: the ONE reader of round lines and reset
# markers. It reads the Log section only, as the grant reader bounds it: from
# the first heading that starts `## Log` to the next line that starts `## `.
# Lines end at LF, one CR before it is dropped, and every regex is anchored to
# the whole line, in the C locale.
# For <scope> it sets:
#   ROUND_RUNS          the scope's round lines (R of its last one)
#   ROUND_TRIPPED       N, the tripped ones; a line's own `rounds N/A` is
#                       checked for form and never trusted
#   ROUND_LAST          `tripped` or `clean`, the last line's; empty with none
#   ROUND_PREV_SUBJECT  the subject of the scope's last tripped line
#   ROUND_LAST_HEAD     the head of the scope's last line (review and redmr)
#   ROUND_NOTES         element R-1 is run R's note, or empty
#   ROUND_RESET         1 when a reset marker follows the scope's last round
#                       line; 0 with no round line
#   ROUND_REDRAFT       1 when one of those markers is a `redraft` line
# Returns 1, with ROUND_ERR_ID and ROUND_ERR_TEXT set, when it cannot tell:
#   no-checklist  <checklist> is not a readable regular file
#   no-log        it has no `## Log` heading
#   malformed     a round line does not match the line form: its fields are
#                 out of order or repeated, its note breaks the note rule, a
#                 review or redmr line has no head, an improve or split line
#                 has one, or `unchanged` sits on a clean line
#   sequence      a round line's run number is not its position among the
#                 lines of its scope
# A damaged line of ANY scope fails the scan for every scope: a count is never
# guessed from a damaged Log.
round_scan() {
  local LC_ALL=C file="${1-}" scope="${2-}" line tail field
  local l_scope l_run l_outcome l_subject l_note l_unchanged l_head
  local on=0 n=0 stage ok want
  local -a body=()
  local -A seen=()
  ROUND_RUNS=0 ROUND_TRIPPED=0 ROUND_LAST="" ROUND_PREV_SUBJECT="" ROUND_LAST_HEAD=""
  ROUND_NOTES=() ROUND_RESET=0 ROUND_REDRAFT=0 ROUND_ERR_ID="" ROUND_ERR_TEXT=""
  if [[ ! -f "$file" || ! -r "$file" ]] || ! mapfile -t body 2>/dev/null < "$file"; then
    _round_err no-checklist "the checklist is missing or cannot be read"
    return 1
  fi
  for line in "${body[@]}"; do
    n=$(( n + 1 ))
    line="${line%$'\r'}"
    if [[ "$line" == "## "* ]]; then
      if (( on )); then break; fi
      if [[ "$line" == "## Log"* ]]; then on=1; fi
      continue
    fi
    if (( ! on )); then continue; fi
    if [[ "$line" =~ $ROUND_RESET_RE ]]; then
      if (( ROUND_RUNS > 0 )); then
        ROUND_RESET=1
        if [[ "${BASH_REMATCH[1]}" == redraft ]]; then ROUND_REDRAFT=1; fi
      fi
      continue
    fi
    if ! [[ "$line" =~ $ROUND_ENTRY_RE ]]; then continue; fi

    # The line form, then the optional fields: at most one note, one
    # `unchanged` and one head, in that order.
    ok=0
    if [[ "$line" =~ $ROUND_LINE_RE ]]; then
      ok=1
      l_scope="${BASH_REMATCH[1]}" l_run="${BASH_REMATCH[2]}" l_outcome="${BASH_REMATCH[3]}"
      l_subject="${BASH_REMATCH[6]}" tail="${BASH_REMATCH[7]}"
      l_note="" l_unchanged=0 l_head="" stage=0
      while [[ -n "$tail" ]]; do
        tail="${tail#; }"
        field="${tail%%;*}"
        tail="${tail:${#field}}"
        if [[ "$field" == unchanged ]]; then
          if (( stage >= 2 )); then ok=0; break; fi
          l_unchanged=1 stage=2
        elif [[ "$field" == 'head '* ]]; then
          if (( stage >= 3 )) || ! [[ "$field" =~ $ROUND_HEAD_RE ]]; then ok=0; break; fi
          l_head="${BASH_REMATCH[1]}" stage=3
        else
          if (( stage >= 1 )) || ! round_note_ok "$field"; then ok=0; break; fi
          l_note="$field" stage=1
        fi
      done
    fi
    if (( ok )); then
      case "$l_scope" in
        review|redmr) if [[ -z "$l_head" ]]; then ok=0; fi ;;
        *) if [[ -n "$l_head" ]]; then ok=0; fi ;;
      esac
      if (( l_unchanged )) && [[ "$l_outcome" != tripped ]]; then ok=0; fi
    fi
    if (( ! ok )); then
      _round_err malformed "line $n: a round line that does not match the line form"
      return 1
    fi

    want=$(( ${seen[$l_scope]:-0} + 1 ))
    if [[ "$l_run" != "$want" ]]; then
      _round_err sequence "line $n: run $l_run, expected $want"
      return 1
    fi
    seen[$l_scope]=$want

    if [[ "$l_scope" != "$scope" ]]; then continue; fi
    ROUND_RUNS=$want ROUND_LAST="$l_outcome" ROUND_LAST_HEAD="$l_head"
    ROUND_NOTES+=("$l_note")
    ROUND_RESET=0 ROUND_REDRAFT=0
    if [[ "$l_outcome" == tripped ]]; then
      ROUND_TRIPPED=$(( ROUND_TRIPPED + 1 ))
      ROUND_PREV_SUBJECT="$l_subject"
    fi
  done
  if (( ! on )); then
    _round_err no-log "the checklist has no ## Log section"
    return 1
  fi
  return 0
}
