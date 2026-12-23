#!/usr/bin/env bash
# scripts/lib/round.sh — #1297: the reader of the round counter. It holds the
# line regexes, the note rule and the one scan of a checklist's `## Log`, so
# that scripts/checklist-round.sh, scripts/review-wave.sh (#669) and the loops
# that call them never read round lines a second way.
# Requires paths.sh, io.sh and active.sh, sourced by the caller before it.
# This file sets no shell option, prints nothing and never exits. round_scan
# and the subject functions set globals that belong to the shell that called
# them: never call one inside `$( ... )`.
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
# The head field of a review or redmr line (group 1 is the commit), and a
# commit as git names one.
ROUND_HEAD_RE='^head ([0-9a-f]{40}|[0-9a-f]{64})$'
ROUND_COMMIT_RE='^([0-9a-f]{40}|[0-9a-f]{64})$'
# A reset marker: a Log line whose step name is `redraft` or `revise`, with any
# message. Group 1 is the name.
ROUND_RESET_RE='^- [0-9-]+ [0-9:]+  (redraft|revise): '
# A subject, as a round line carries it and as split's caller passes it.
ROUND_SUBJECT_RE='^[0-9a-f]{64}$'
# A triage heading of imPlan.md, tested on the line with its CRs removed. A
# trailing space, another level or another suffix makes a heading plan text.
ROUND_TRIAGE_RE='^## Improvements( \(round [0-9]+\))?$'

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
#   ROUND_LAST_LINE     the file line number of the scope's last round line,
#                       0 with none (#669: review-wave.sh orders wave lines by it)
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
  local on=0 n=0 ok want
  local -a body=()
  local -A seen=()
  ROUND_RUNS=0 ROUND_TRIPPED=0 ROUND_LAST="" ROUND_PREV_SUBJECT="" ROUND_LAST_HEAD=""
  ROUND_NOTES=() ROUND_LAST_LINE=0 ROUND_RESET=0 ROUND_REDRAFT=0 ROUND_ERR_ID="" ROUND_ERR_TEXT=""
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
    # `unchanged` and one head, in that order. They are taken off the end, and
    # what is left is the note: the note rule refuses a `;`, `unchanged` and a
    # `head ` start, so a field that is repeated, out of order or a damaged
    # head fails there.
    ok=0
    if [[ "$line" =~ $ROUND_LINE_RE ]]; then
      ok=1
      l_scope="${BASH_REMATCH[1]}" l_run="${BASH_REMATCH[2]}" l_outcome="${BASH_REMATCH[3]}"
      l_subject="${BASH_REMATCH[6]}" tail="${BASH_REMATCH[7]}"
      l_note="" l_unchanged=0 l_head=""
      field="${tail##*; }"
      if [[ "$field" =~ $ROUND_HEAD_RE ]]; then
        l_head="${BASH_REMATCH[1]}" tail="${tail%"; $field"}"
      fi
      if [[ "$tail" == *'; unchanged' ]]; then
        l_unchanged=1 tail="${tail%; unchanged}"
      fi
      if [[ -n "$tail" ]]; then
        l_note="${tail#; }"
        round_note_ok "$l_note" || ok=0
      fi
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
    ROUND_RUNS=$want ROUND_LAST="$l_outcome" ROUND_LAST_HEAD="$l_head" ROUND_LAST_LINE=$n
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

# round_subject_plan <file>: the subject of an improve run: the sha256 of
# <file> (an issue's imPlan.md) after these steps, in order:
#   1. every CR is removed;
#   2. each triage section is removed, from a line that is exactly
#      `## Improvements` or `## Improvements (round <digits>)` to the line
#      before the next line starting `## `, or to the end of the file;
#   3. a run of blank lines (empty, or only spaces and tabs) that ends at a
#      removed heading or at the end of the file is removed;
#   4. each remaining line is hashed with one LF.
# So triage that a loop appends never changes the subject, an edit inside a
# Task does, and a CRLF copy of the plan gives the same subject. A removed
# section ends at any line starting `## `, another triage heading included; a
# last line with no line break is hashed with one; code fences are not parsed.
# With no line left the subject is the hash of no bytes.
# In bash alone, in the C locale: the plan's bytes never pass through
# `$( ... )` or a text tool that could change them. One thing is lost: bash
# holds no NUL byte, so a line is read as far as its first NUL, and an edit
# after one on that line does not change the subject.
# Sets ROUND_SUBJECT. Returns 1 (no-plan), with ROUND_SUBJECT empty, when
# <file> is not a readable regular file or cannot be hashed: a failed read is
# never hashed as empty.
round_subject_plan() {
  local LC_ALL=C file="${1-}" line skip=0
  local hash
  local -a body=() out=() blanks=()
  ROUND_SUBJECT="" ROUND_ERR_ID="" ROUND_ERR_TEXT=""
  if [[ ! -f "$file" || ! -r "$file" ]] || ! mapfile -t body 2>/dev/null < "$file"; then
    _round_err no-plan "imPlan.md is missing or cannot be read"
    return 1
  fi
  # One pass. Blank lines wait in `blanks` until a line that is kept follows
  # them; a triage heading, and the end of the file, drop the ones waiting.
  for line in "${body[@]}"; do
    line="${line//$'\r'/}"
    if [[ "$line" == "## "* ]]; then
      skip=0
      if [[ "$line" =~ $ROUND_TRIAGE_RE ]]; then
        skip=1
        blanks=()
      fi
    fi
    if (( skip )); then continue; fi
    if [[ "$line" != *[!$' \t']* ]]; then
      blanks+=("$line")
      continue
    fi
    out+=("${blanks[@]}" "$line")
    blanks=()
  done
  # An empty array would still print one line break, which is not the hash of
  # no bytes.
  if (( ${#out[@]} > 0 )); then
    if ! hash="$(printf '%s\n' "${out[@]}" | sha256sum)"; then hash=""; fi
  else
    if ! hash="$(sha256sum < /dev/null)"; then hash=""; fi
  fi
  hash="${hash%% *}"
  if ! [[ "$hash" =~ $ROUND_SUBJECT_RE ]]; then
    _round_err no-plan "imPlan.md is missing or cannot be read"
    return 1
  fi
  ROUND_SUBJECT="$hash"
  return 0
}

# round_subject_tree <repo> <devdoc>: the subject of a review or redmr run,
# and the commit it is recorded at. The subject is the sha256 of
#   git -C <repo> ls-tree -r -z --full-tree HEAD
# with HEAD read once, so the commit and the subject are one commit's. It is
# read as NUL-terminated records, each hashed with its NUL in git's order,
# with the records under the devdoc directory removed when the devdoc lives
# inside the source repository. A record's path is the text after its first
# TAB. The listing is the NUL-record one of the whole tree, so the subject is
# a function of the tree alone: no configuration changes it, no name is
# quoted, and a subdirectory as <repo> lists the same records.
# The devdoc lives inside the source repository when it and <repo> have one
# git common directory (a linked worktree included) and the devdoc is not the
# root; the records removed are those whose path starts with the devdoc's path
# from the root. A devdoc in no repository, in another repository, or at the
# root removes nothing: git's output is hashed as it comes. So an empty
# commit, and a commit that changes nothing outside the devdoc, is no change.
# Removing reads the records in a loop, whose cost grows with the number of
# tracked paths.
# Sets ROUND_SUBJECT and ROUND_HEAD. Returns 1 (no-tree), with both empty, when
# it cannot tell: <repo> is not a git work tree, HEAD names no commit, the
# listing fails, <devdoc> is empty (the caller could not name it), the devdoc
# is in <repo>'s repository and its path from the root cannot be read, or
# active.sh is not loaded. Cannot tell is never read as nothing to remove, and
# a failed listing is never hashed.
round_subject_tree() {
  # No CDPATH here: under one with a `.` entry bash's cd prints the directory
  # it chose for a relative name, such as the `.git` git gives for a main work
  # tree, and _active_common_root would hand back two lines for one path.
  local LC_ALL=C CDPATH="" repo="${1-}" devdoc="${2-}" git="${DEVAGENT_GIT:-git}"
  local inside head c_repo c_dev hash rec prefix=""
  ROUND_SUBJECT="" ROUND_HEAD="" ROUND_ERR_ID="" ROUND_ERR_TEXT=""
  _round_err no-tree "--repo is not a git work tree, HEAD names no commit there, or its tree could not be read"
  if ! declare -F _active_common_root > /dev/null; then return 1; fi
  if [[ -z "$devdoc" ]]; then return 1; fi
  if ! inside="$("$git" -C "$repo" rev-parse --is-inside-work-tree 2>/dev/null)"; then return 1; fi
  if [[ "$inside" != true ]]; then return 1; fi
  if ! head="$("$git" -C "$repo" rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null)"; then return 1; fi
  if ! [[ "$head" =~ $ROUND_COMMIT_RE ]]; then return 1; fi

  # The devdoc's path from the root, when it is in <repo>'s repository.
  if ! c_repo="$(_active_common_root "$repo")"; then return 1; fi
  if c_dev="$(_active_common_root "$devdoc")" && [[ "$c_dev" -ef "$c_repo" ]]; then
    if ! prefix="$("$git" -C "$devdoc" rev-parse --show-prefix 2>/dev/null)"; then return 1; fi
  fi

  # pipefail, inside the substitution only, makes git's failure this one's.
  if [[ -z "$prefix" ]]; then
    if ! hash="$(
      set -o pipefail
      "$git" -C "$repo" ls-tree -r -z --full-tree "$head" 2>/dev/null | sha256sum
    )"; then return 1; fi
  else
    if ! hash="$(
      set -o pipefail
      "$git" -C "$repo" ls-tree -r -z --full-tree "$head" 2>/dev/null | {
        while IFS= read -r -d '' rec; do
          if [[ "${rec#*$'\t'}" != "$prefix"* ]]; then printf '%s\0' "$rec"; fi
        done
      } | sha256sum
    )"; then return 1; fi
  fi
  hash="${hash%% *}"
  if ! [[ "$hash" =~ $ROUND_SUBJECT_RE ]]; then return 1; fi
  ROUND_SUBJECT="$hash" ROUND_HEAD="$head" ROUND_ERR_ID="" ROUND_ERR_TEXT=""
  return 0
}
