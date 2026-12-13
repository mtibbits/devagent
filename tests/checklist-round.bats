#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/checklist-round.bats — #1297: the round counter of the fix-and-recheck
# loops. scripts/lib/round.sh holds the line regexes, the note rule, the one
# scan of a checklist's `## Log` and the two subject functions;
# scripts/checklist-round.sh is the argv checks, the two guard lines and the
# verbs `status` and `record`.
# The reader is tested by sourcing it, on lines this file writes by hand, so
# the reader and the writer never vouch for each other: a seeded round line
# comes from this file's own printf or from log_append with a hand-written
# message, never from `record`.
# Nothing here is skipped. A leg that needs a refusal the host may not give
# sits in an `if` that probes it, and says so on fd 3 when it does not run.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

setup() {
  setup_tmp_devagent_home
  _toy
  unset DEVAGENT_UNATTENDED
}
teardown() { teardown_tmp_devagent_home; }

L="$PLUGIN_ROOT/scripts/lib"

# Subjects and heads of hand-written lines.
S1=1111111111111111111111111111111111111111111111111111111111111111
S2=2222222222222222222222222222222222222222222222222222222222222222
S3=3333333333333333333333333333333333333333333333333333333333333333
S4=4444444444444444444444444444444444444444444444444444444444444444
S5=5555555555555555555555555555555555555555555555555555555555555555
H1=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
H2=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

# The start of a hand-written Log line, and of a hand-written round line.
T='- 2026-12-12 09:00  '
R="${T}round: "

# _rlib: source the reader as its caller does, after the three libraries it
# requires.
_rlib() {
  local l
  for l in paths io active round; do
    # shellcheck source=/dev/null
    source "$L/$l.sh"
  done
}

# _log <line>...: a checklist whose Log holds exactly those lines. The first of
# them is line 4 of the file.
_log() {
  printf '%s\n' '- [~]  5. improve' '' '## Log' > "$CK"
  [ "$#" -eq 0 ] || printf '%s\n' "$@" >> "$CK"
}

# _scan [<scope>]: round_scan on the checklist, its status in RC. Never under
# `run`: the scan sets globals.
_scan() {
  RC=0
  round_scan "$CK" "${1:-improve}" || RC=$?
}

# _is <want> <got> <what>
_is() { [ "$1" = "$2" ] || { echo "$3: want [$1], got [$2]" >&2; return 1; }; }

# _scan_fails <id> <what> [<scope>]: the scan of the checklist as it stands
# returns 1 with <id>.
_scan_fails() {
  _scan "${3:-improve}"
  _is 1 "$RC" "$2: status"
  _is "$1" "$ROUND_ERR_ID" "$2: id"
}

# _malformed <what> <scope> <line>: a Log holding that one line is malformed,
# and the text names the line. _wellformed is its twin: status 0, one run.
_malformed() {
  _log "$3"
  _scan_fails malformed "$1" "$2"
  [[ "$ROUND_ERR_TEXT" == "line 4: "* ]] || { echo "$1: text [$ROUND_ERR_TEXT]" >&2; return 1; }
}
_wellformed() {
  _log "$3"
  _scan "$2"
  _is 0 "$RC" "$1 (twin): status"
  _is 1 "$ROUND_RUNS" "$1 (twin): runs"
  _is "" "$ROUND_ERR_ID" "$1 (twin): id"
}

# _globals: every value the scan sets, as one string.
_globals() {
  printf '%s|' "$ROUND_RUNS" "$ROUND_TRIPPED" "$ROUND_LAST" "$ROUND_PREV_SUBJECT" \
    "$ROUND_LAST_HEAD" "$ROUND_RESET" "$ROUND_REDRAFT" "${#ROUND_NOTES[@]}" "${ROUND_NOTES[@]}"
}

# ---- the reader (scripts/lib/round.sh) ---------------------------------------

@test "library: sourcing round.sh prints nothing and changes no shell option" {
  local l before after
  for l in paths io active; do
    # shellcheck source=/dev/null
    source "$L/$l.sh"
  done
  before="$-|$(shopt -p)|$(shopt -po)"
  # shellcheck source=/dev/null
  source "$L/round.sh" > "$BATS_TEST_TMPDIR/out" 2>&1
  after="$-|$(shopt -p)|$(shopt -po)"
  [ ! -s "$BATS_TEST_TMPDIR/out" ]
  [ "$before" = "$after" ]
  declare -F round_scan > /dev/null
  declare -F round_note_ok > /dev/null
}

@test "scan: a Log with no round lines gives zero runs" {
  _rlib
  _log "${T}pull: fetched" "${T}revise: started revision 2" "${T}grant: improve +3 (question 01)"
  _scan improve
  _is 0 "$RC" status
  _is 0 "$ROUND_RUNS" runs
  _is 0 "$ROUND_TRIPPED" rounds
  _is "" "$ROUND_LAST" last
  _is "" "$ROUND_PREV_SUBJECT" "previous subject"
  _is "" "$ROUND_LAST_HEAD" "last head"
  _is 0 "$ROUND_RESET" reset
  _is 0 "$ROUND_REDRAFT" redraft
  _is 0 "${#ROUND_NOTES[@]}" notes
  # An empty Log too.
  _log
  _scan improve
  _is 0 "$RC" "empty Log: status"
  _is 0 "$ROUND_RUNS" "empty Log: runs"
}

@test "scan: hand-written lines give runs, rounds, last outcome, previous tripped subject, last head and notes" {
  _rlib
  _log \
    "${R}improve run 1; tripped; rounds 1/3; subject $S1; 14 bugs" \
    "${R}review run 1; tripped; rounds 1/3; subject $S3; head $H1" \
    "${T}improve: Improvements appended; 14 bugs" \
    "${R}improve run 2; clean; rounds 1/3; subject $S2" \
    "${R}split run 1; tripped; rounds 1/3; subject $S4" \
    "${R}review run 2; clean; rounds 1/3; subject $S4; head $H2" \
    "${R}split run 2; tripped; rounds 2/3; subject $S5" \
    "${R}improve run 3; tripped; rounds 2/3; subject $S1; 9 bugs; unchanged"
  local s=$'\xc3\xa9' before
  before="${#s}"
  _scan improve
  _is 0 "$RC" "improve: status"
  _is 3 "$ROUND_RUNS" "improve: runs"
  _is 2 "$ROUND_TRIPPED" "improve: rounds"
  _is tripped "$ROUND_LAST" "improve: last"
  _is "$S1" "$ROUND_PREV_SUBJECT" "improve: previous subject"
  _is "" "$ROUND_LAST_HEAD" "improve: last head"
  _is 3 "${#ROUND_NOTES[@]}" "improve: notes"
  _is "14 bugs" "${ROUND_NOTES[0]}" "improve: note of run 1"
  _is "" "${ROUND_NOTES[1]}" "improve: note of run 2"
  _is "9 bugs" "${ROUND_NOTES[2]}" "improve: note of run 3"
  _is "$before" "${#s}" "the caller's locale after round_scan"
  # Review's values are its own: the subject of its last TRIPPED line, the
  # head of its last line.
  _scan review
  _is 0 "$RC" "review: status"
  _is 2 "$ROUND_RUNS" "review: runs"
  _is 1 "$ROUND_TRIPPED" "review: rounds"
  _is clean "$ROUND_LAST" "review: last"
  _is "$S3" "$ROUND_PREV_SUBJECT" "review: previous subject"
  _is "$H2" "$ROUND_LAST_HEAD" "review: last head"
  # Of two tripped lines the later one gives the previous subject.
  _scan split
  _is 2 "$ROUND_TRIPPED" "split: rounds"
  _is "$S5" "$ROUND_PREV_SUBJECT" "split: previous subject"
  # A scope with no line of its own.
  _scan redmr
  _is 0 "$RC" "redmr: status"
  _is 0 "$ROUND_RUNS" "redmr: runs"
  _is "" "$ROUND_LAST" "redmr: last"
}

@test "scan: each malformed round line returns 1 with id malformed" {
  _rlib
  local n80 n81 ok="${R}improve run 1; clean; rounds 0/3; subject $S1"
  printf -v n80 '%080d' 0
  printf -v n81 '%081d' 0
  _wellformed "the plain line" improve "$ok"

  _malformed "a one-digit day" improve "- 2026-12-1 09:00  round: improve run 1; clean; rounds 0/3; subject $S1"
  _malformed "scope prune" improve "${R}prune run 1; clean; rounds 0/3; subject $S1"
  _malformed "run 01" improve "${R}improve run 01; clean; rounds 0/3; subject $S1"
  _malformed "run 0" improve "${R}improve run 0; clean; rounds 0/3; subject $S1"
  _malformed "rounds 00/3" improve "${R}improve run 1; clean; rounds 00/3; subject $S1"
  _malformed "a 63-hex subject" improve "${R}improve run 1; clean; rounds 0/3; subject ${S1%1}"
  _malformed "an upper-case subject" improve "${R}improve run 1; clean; rounds 0/3; subject ${S1%1}A"
  _wellformed "a lower-case hex subject" improve "${R}improve run 1; clean; rounds 0/3; subject ${S1%1}a"

  _malformed "two notes" improve "$ok; a; b"
  _wellformed "one note" improve "$ok; a"
  _malformed "a note of one space" improve "$ok;  "
  _malformed "an empty note" improve "$ok; "
  _malformed "an 81-byte note" improve "$ok; $n81"
  _wellformed "an 80-byte note" improve "$ok; $n80"

  _malformed "head abc" review "${R}review run 1; clean; rounds 0/3; subject $S1; head abc"
  _wellformed "a 40-hex head" review "${R}review run 1; clean; rounds 0/3; subject $S1; head $H1"
  _wellformed "a 64-hex head" redmr "${R}redmr run 1; clean; rounds 0/3; subject $S1; head $S2"
  _malformed "a head before unchanged" review "${R}review run 1; tripped; rounds 1/3; subject $S1; head $H1; unchanged"
  _wellformed "unchanged before the head" review "${R}review run 1; tripped; rounds 1/3; subject $S1; unchanged; head $H1"
  _malformed "a note after unchanged" improve "${R}improve run 1; tripped; rounds 1/3; subject $S1; unchanged; a"
  _wellformed "a note before unchanged" improve "${R}improve run 1; tripped; rounds 1/3; subject $S1; a; unchanged"
  _malformed "unchanged on a clean line" improve "$ok; unchanged"
  _wellformed "unchanged on a tripped line" improve "${R}improve run 1; tripped; rounds 1/3; subject $S1; unchanged"
  _malformed "a review line with no head" review "${R}review run 1; clean; rounds 0/3; subject $S1"
  _malformed "a redmr line with no head" redmr "${R}redmr run 1; clean; rounds 0/3; subject $S1; a"
  _malformed "an improve line with a head" improve "$ok; head $H1"
  _malformed "a split line with a head" split "${R}split run 1; clean; rounds 0/3; subject $S1; head $H1"
  _wellformed "a split line" split "${R}split run 1; clean; rounds 0/3; subject $S1"

  # Two trailing CRs: one is dropped, the other is not part of a round line.
  printf '%s\n%s\n%s\n%s\r\r\n' '- [~]  5. improve' '' '## Log' "$ok" > "$CK"
  _scan_fails malformed "two trailing CRs"
  printf '%s\n%s\n%s\n%s\r\n' '- [~]  5. improve' '' '## Log' "$ok" > "$CK"
  _scan improve
  _is 0 "$RC" "one trailing CR: status"
  _is 1 "$ROUND_RUNS" "one trailing CR: runs"

  # A malformed line of another scope fails the scan too.
  _log "$ok" "${R}review run 1; clean; rounds 0/3; subject $S1"
  _scan_fails malformed "another scope's damaged line"
  _is "line 5: " "${ROUND_ERR_TEXT:0:8}" "another scope's damaged line: text"
}

@test "scan: a run number that is not its position returns 1 with id sequence" {
  _rlib
  local a="; clean; rounds 0/3; subject $S1"
  _log "${R}improve run 1$a" "${R}improve run 3$a"
  _scan_fails sequence "runs 1, 3"
  _is "line 5: run 3, expected 2" "$ROUND_ERR_TEXT" "runs 1, 3: text"

  _log "${R}improve run 1$a" "${R}improve run 1$a"
  _scan_fails sequence "runs 1, 1"
  _is "line 5: run 1, expected 2" "$ROUND_ERR_TEXT" "runs 1, 1: text"

  _log "${R}improve run 2$a"
  _scan_fails sequence "a first line with run 2"
  _is "line 4: run 2, expected 1" "$ROUND_ERR_TEXT" "a first line with run 2: text"

  # The same damage in another scope stops this one.
  _log "${R}improve run 1$a" "${R}split run 1$a" "${T}pull: fetched" "${R}split run 3$a"
  _scan_fails sequence "another scope out of sequence"
  _is "line 7: run 3, expected 2" "$ROUND_ERR_TEXT" "another scope out of sequence: text"

  # Interleaved scopes each count from 1.
  _log "${R}improve run 1$a" "${R}split run 1$a" "${R}improve run 2$a" \
    "${R}review run 1$a; head $H1" "${R}split run 2$a" "${R}improve run 3$a"
  _scan improve
  _is 0 "$RC" "interleaved: status"
  _is 3 "$ROUND_RUNS" "interleaved: improve runs"
  _scan split
  _is 2 "$ROUND_RUNS" "interleaved: split runs"
}

@test "scan: reset markers count only after the scope's last round line" {
  _rlib
  local t="${R}improve run 1; tripped; rounds 1/3; subject $S1"
  _log "$t" "${T}revise: x"
  _scan improve
  _is "1 0" "$ROUND_RESET $ROUND_REDRAFT" "tripped, revise"

  _log "$t" "${T}revise: x" "${T}redraft: y"
  _scan improve
  _is "1 1" "$ROUND_RESET $ROUND_REDRAFT" "tripped, revise, redraft"

  _log "$t" "${T}redraft: y"
  _scan improve
  _is "1 1" "$ROUND_RESET $ROUND_REDRAFT" "tripped, redraft"

  # A marker before the scope's last round line is spent.
  _log "${T}redraft: y" "$t"
  _scan improve
  _is "0 0" "$ROUND_RESET $ROUND_REDRAFT" "redraft, tripped"

  _log "$t" "${T}redraft: y" "${T}revise: x" "${R}improve run 2; tripped; rounds 2/3; subject $S2"
  _scan improve
  _is "0 0" "$ROUND_RESET $ROUND_REDRAFT" "tripped, markers, tripped"

  # Another scope's round line after the marker does not spend it.
  _log "$t" "${T}revise: x" "${R}split run 1; tripped; rounds 1/3; subject $S2"
  _scan improve
  _is "1 0" "$ROUND_RESET $ROUND_REDRAFT" "tripped, revise, another scope's line"
  _scan split
  _is "0 0" "$ROUND_RESET $ROUND_REDRAFT" "the other scope"

  # A marker is a line whose STEP NAME is revise or redraft.
  _log "$t" "${T}improve: revise: x" "${T}improve: redraft: y"
  _scan improve
  _is "0 0" "$ROUND_RESET $ROUND_REDRAFT" "another step's message"
}

@test "scan: a missing checklist, a directory in its place and a checklist with no Log return 1" {
  _rlib
  rm -f "$CK"
  _scan_fails no-checklist "a missing checklist"
  mkdir "$CK"
  _scan_fails no-checklist "a directory in its place"
  rmdir "$CK"
  printf '%s\n' '- [~]  5. improve' '' "${R}improve run 1; clean; rounds 0/3; subject $S1" > "$CK"
  _scan_fails no-log "no Log"
  # Positive control: the same line under a Log heading is a run.
  _log "${R}improve run 1; clean; rounds 0/3; subject $S1"
  _scan improve
  _is 0 "$RC" "control: status"
  _is 1 "$ROUND_RUNS" "control: runs"
}

@test "scan: a CRLF Log reads as its LF twin" {
  _rlib
  local lf crlf
  local -a lines=(
    '- [~]  5. improve' '' '## Log'
    "${R}improve run 1; tripped; rounds 1/3; subject $S1; 14 bugs"
    "${R}review run 1; tripped; rounds 1/3; subject $S3; unchanged; head $H1"
    "${T}redraft: y"
    "${R}improve run 2; tripped; rounds 2/3; subject $S2; 9 bugs; unchanged"
    "${T}revise: x"
    '' '## Revision 2' "${R}improve run 3; clean; rounds 2/3; subject $S1"
  )
  printf '%s\n' "${lines[@]}" > "$CK"
  cp "$CK" "$BATS_TEST_TMPDIR/lf"
  _scan improve
  _is 0 "$RC" "LF: status"
  lf="improve:$(_globals)"
  _scan review
  lf+=" review:$(_globals)"
  _is "improve:2|2|tripped|$S2||1|0|2|14 bugs|9 bugs| review:1|1|tripped|$S3|$H1|1|1|1||" "$lf" "LF: globals"

  printf '%s\r\n' "${lines[@]}" > "$CK"
  # The copy differs from its twin by one CR a line, and by nothing else.
  _is "$(( $(wc -c < "$BATS_TEST_TMPDIR/lf") + ${#lines[@]} ))" "$(( $(wc -c < "$CK") ))" "CRLF: size"
  run cmp -s "$CK" "$BATS_TEST_TMPDIR/lf"
  [ "$status" -eq 1 ]
  _scan improve
  _is 0 "$RC" "CRLF: status"
  crlf="improve:$(_globals)"
  _scan review
  crlf+=" review:$(_globals)"
  _is "$lf" "$crlf" "CRLF: globals"
}

@test "note rule: what a note may hold" {
  _rlib
  local n80 n81 two40="" two41="" i
  printf -v n80 '%080d' 0
  printf -v n81 '%081d' 0
  for (( i = 0; i < 40; i++ )); do two40+=$'\xc3\xa9'; done
  two41="$two40"$'\xc3\xa9'

  run round_note_ok "14 bugs"
  [ "$status" -eq 0 ]
  run round_note_ok "$n80"
  [ "$status" -eq 0 ]
  run round_note_ok " head x"
  [ "$status" -eq 0 ]
  run round_note_ok $'caf\xc3\xa9'
  [ "$status" -eq 0 ]
  run round_note_ok "$two40"
  [ "$status" -eq 0 ]
  run round_note_ok "unchanged "
  [ "$status" -eq 0 ]

  run round_note_ok ""
  [ "$status" -eq 1 ]
  run round_note_ok
  [ "$status" -eq 1 ]
  run round_note_ok "$n81"
  [ "$status" -eq 1 ]
  run round_note_ok "$two41"
  [ "$status" -eq 1 ]
  run round_note_ok "a;b"
  [ "$status" -eq 1 ]
  run round_note_ok $'a\tb'
  [ "$status" -eq 1 ]
  run round_note_ok $'a\nb'
  [ "$status" -eq 1 ]
  run round_note_ok $'a\rb'
  [ "$status" -eq 1 ]
  run round_note_ok $'a\x7fb'
  [ "$status" -eq 1 ]
  run round_note_ok "   "
  [ "$status" -eq 1 ]
  run round_note_ok "unchanged"
  [ "$status" -eq 1 ]
  run round_note_ok "head abc"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  # The rule counts bytes in the C locale and hands the caller's locale back.
  local s=$'\xc3\xa9' before
  before="${#s}"
  round_note_ok "14 bugs"
  _is "$before" "${#s}" "the caller's locale after round_note_ok"
}
