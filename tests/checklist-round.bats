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
# Every test here runs on every host. A leg that needs a refusal the host may not give
# sits in an `if` that probes it, and says so on fd 3 when it does not run.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
# A pure function layer with no setup, so it is sourced and not `load`-ed
# (tests/lib_setup_layers.bats's canary is for `load`-ed setup layers).
. "$BATS_TEST_DIRNAME/lib/python3-spawn-log.bash"

setup() {
  setup_tmp_devagent_home
  _toy
  unset DEVAGENT_UNATTENDED
}
teardown() { teardown_tmp_devagent_home; }

L="$PLUGIN_ROOT/scripts/lib"
CR="$PLUGIN_ROOT/scripts/checklist-round.sh"
# The two interface lines a refusal prints after its own.
U1='usage: checklist-round.sh <issue-dir> <scope> status'
U2='       checklist-round.sh <issue-dir> <scope> record (--tripped | --clean) [--repo <dir>] [--subject <sha256>] [--note <text>]'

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
  local -a rows=(   # not `lines`: bats run sets that
    '- [~]  5. improve' '' '## Log'
    "${R}improve run 1; tripped; rounds 1/3; subject $S1; 14 bugs"
    "${R}review run 1; tripped; rounds 1/3; subject $S3; unchanged; head $H1"
    "${T}redraft: y"
    "${R}improve run 2; tripped; rounds 2/3; subject $S2; 9 bugs; unchanged"
    "${T}revise: x"
    '' '## Revision 2' "${R}improve run 3; clean; rounds 2/3; subject $S1"
  )
  printf '%s\n' "${rows[@]}" > "$CK"
  cp "$CK" "$BATS_TEST_TMPDIR/lf"
  _scan improve
  _is 0 "$RC" "LF: status"
  lf="improve:$(_globals)"
  _scan review
  lf+=" review:$(_globals)"
  _is "improve:2|2|tripped|$S2||1|0|2|14 bugs|9 bugs| review:1|1|tripped|$S3|$H1|1|1|1||" "$lf" "LF: globals"

  printf '%s\r\n' "${rows[@]}" > "$CK"
  # The copy differs from its twin by one CR a line, and by nothing else.
  _is "$(( $(wc -c < "$BATS_TEST_TMPDIR/lf") + ${#rows[@]} ))" "$(( $(wc -c < "$CK") ))" "CRLF: size"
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

  # The CR note is assigned on its own, as one string, and never in an array's
  # list. Git Bash's bash drops every CR from the text it parses. An array's
  # list is such text, and one given to `local` is parsed a second time after
  # its words are expanded: a CR there is gone on that host, whether it was
  # written as $'\r' or came from an expansion.
  local t cr
  printf -v cr '\r'
  _is 1 "${#cr}" "the length of the CR"
  local -a good=("14 bugs" "$n80" " head x" $'caf\xc3\xa9' "$two40" "unchanged ")
  local -a bad=("" "$n81" "$two41" "a;b" $'a\tb' $'a\nb' $'a\x7fb' "   " "unchanged" "head abc")
  bad[${#bad[@]}]="a${cr}b"
  # The four control characters are in their notes: three bytes each.
  for i in 4 5 6 "$(( ${#bad[@]} - 1 ))"; do
    _is 3 "${#bad[i]}" "the length of the control character note at index $i"
  done
  for t in "${good[@]}"; do
    run round_note_ok "$t"
    _is 0 "$status" "a note that is allowed [$t]"
  done
  for t in "${bad[@]}"; do
    run round_note_ok "$t"
    _is 1 "$status" "a note that is refused [$t]"
  done
  run round_note_ok
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  # The rule counts bytes in the C locale and hands the caller's locale back.
  local s=$'\xc3\xa9' before
  before="${#s}"
  round_note_ok "14 bugs"
  _is "$before" "${#s}" "the caller's locale after round_note_ok"
}

# ---- the script (scripts/checklist-round.sh): argv, guards and status ---------

# _round <scope> <verb> [<arg>...]: the script on Issue-7.
_round() { run --separate-stderr "$CR" "$D" "$@"; }

# _append <step> <message>: a Log line of Issue-7 through log_append.
_append() {
  (
    # shellcheck source=/dev/null
    source "$L/paths.sh"
    # shellcheck source=/dev/null
    source "$L/io.sh"
    # shellcheck source=/dev/null
    source "$L/log.sh"
    log_append "$D" "$1" "$2"
  )
}

# _refused <id> [<arg>...]: the script, called with exactly those arguments,
# exits 2 with the refusal <id> first on stderr and the two interface lines
# after it, prints nothing on stdout and writes nothing: the tree is still
# SNAP, the snapshot its test took, so one snapshot serves every refusal.
_refused() {
  local id="$1"
  shift
  run --separate-stderr "$CR" "$@"
  [ "$status" -eq 2 ] || { echo "[$*]: rc=$status err=$stderr" >&2; return 1; }
  [[ "${stderr_lines[0]}" == "checklist-round.sh: refused ($id): "* ]] || { echo "[$*]: want $id, err=$stderr" >&2; return 1; }
  [ "${stderr_lines[1]}" = "$U1" ] || { echo "[$*]: err=$stderr" >&2; return 1; }
  [ "${stderr_lines[2]}" = "$U2" ] || { echo "[$*]: err=$stderr" >&2; return 1; }
  [ "${#stderr_lines[@]}" -eq 3 ] || { echo "[$*]: err=$stderr" >&2; return 1; }
  [ -z "$output" ] || { echo "[$*]: out=$output" >&2; return 1; }
  [ "$(_snap)" = "$SNAP" ] || { echo "[$*]: wrote before refusing" >&2; return 1; }
}

# _cannot <id> <script> <scope> <verb> [<arg>...]: <script> on Issue-7 exits 1
# with the one line `cannot tell (<id>): ...` on stderr, prints nothing on
# stdout and writes nothing.
_cannot() {
  local id="$1" script="$2" before
  shift 2
  before="$(_snap)"
  run --separate-stderr "$script" "$D" "$@"
  [ "$status" -eq 1 ] || { echo "[$*]: rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == "checklist-round.sh: cannot tell ($id): "* ]] || { echo "[$*]: want $id, err=$stderr" >&2; return 1; }
  [ "${#stderr_lines[@]}" -eq 1 ] || { echo "[$*]: err=$stderr" >&2; return 1; }
  [ -z "$output" ] || { echo "[$*]: out=$output" >&2; return 1; }
  [ "$(_snap)" = "$before" ] || { echo "[$*]: wrote before failing" >&2; return 1; }
}

# _status_is <scope> <line>: status prints exactly <line>, exits 0, says
# nothing on stderr and writes nothing.
_status_is() {
  local before
  before="$(_snap)"
  _round "$1" status
  [ "$status" -eq 0 ] || { echo "status $1: rc=$status err=$stderr" >&2; return 1; }
  _is "$2" "$output" "status $1"
  [ -z "$stderr" ] || { echo "status $1: err=$stderr" >&2; return 1; }
  [ "$(_snap)" = "$before" ] || { echo "status $1: wrote" >&2; return 1; }
}

# _grant_tree <body of question_grant_total>: a copy of the script and its
# libraries whose grant reader is that stand-in. The copy is made once for a
# test; each call appends its stand-in, and the last definition wins. Sets
# TREE_CR.
_grant_tree() {
  local t="$BATS_TEST_TMPDIR/tree"
  if [ ! -d "$t" ]; then
    mkdir -p "$t/scripts/lib"
    cp "$CR" "$t/scripts/"
    cp "$L"/*.sh "$t/scripts/lib/"
  fi
  printf '\nquestion_grant_total() { %s; }\n' "$1" >> "$t/scripts/lib/question-actions.sh"
  TREE_CR="$t/scripts/checklist-round.sh"
}

@test "usage: each bad call exits 2 and writes nothing" {
  local n81 SNAP
  printf -v n81 '%081d' 0
  SNAP="$(_snap)"
  _refused args
  _refused args "$D"
  _refused args "$D" improve
  _refused args "" improve status
  _refused scope "$D" crrf status
  _refused scope "$D" Improve status
  _refused scope "$D" "" status
  _refused scope "$D" crrf count
  _refused verb "$D" improve count
  _refused verb "$D" improve ""
  _refused verb "$D" improve --tripped record
  _refused status-args "$D" improve status --tripped
  _refused status-args "$D" improve status ""
  _refused flag "$D" improve record --tripped extra
  _refused flag "$D" improve record --note=x --tripped
  _refused flag "$D" improve record --Tripped
  _refused flag "$D" improve record ""
  _refused repeat "$D" improve record --tripped --tripped
  _refused repeat "$D" improve record --clean --clean
  _refused repeat "$D" improve record --clean --note a --note b
  _refused repeat "$D" review record --repo "$SRC" --repo "$SRC" --clean
  _refused repeat "$D" split record --subject "$S1" --subject "$S1" --clean
  _refused value "$D" improve record --tripped --note
  _refused value "$D" improve record --tripped --note ""
  _refused value "$D" review record --tripped --repo ""
  _refused value "$D" split record --tripped --subject
  _refused outcome "$D" improve record
  _refused outcome "$D" improve record --tripped --clean
  _refused outcome "$D" improve record --note x
  _refused subject-scope "$D" improve record --tripped --subject "$S1"
  _refused subject-scope "$D" review record --tripped --repo "$SRC" --subject "$S1"
  _refused subject-scope "$D" redmr record --clean --repo "$SRC" --subject "$S1"
  _refused subject-scope "$D" review record --tripped --subject "$S1"
  _refused subject-form "$D" split record --tripped
  _refused subject-form "$D" split record --tripped --subject "${S1%1}"
  _refused subject-form "$D" split record --tripped --subject "${S1%1}A"
  _refused subject-form "$D" split record --tripped --subject "${S1}1"
  _refused subject-form "$D" split record --tripped --repo "$SRC"
  _refused repo-required "$D" review record --tripped
  _refused repo-required "$D" redmr record --clean
  _refused repo-required "$D" review record --tripped --note "head abc"
  _refused repo-scope "$D" improve record --tripped --repo "$SRC"
  _refused repo-scope "$D" split record --tripped --subject "$S1" --repo "$SRC"
  _refused note "$D" improve record --tripped --note "x; unchanged"
  _refused note "$D" improve record --tripped --note unchanged
  _refused note "$D" improve record --tripped --note "head abc"
  _refused note "$D" improve record --tripped --note $'a\nb'
  _refused note "$D" improve record --tripped --note "$n81"
  _refused note "$D" split record --clean --subject "$S1" --note "   "
  # Usage comes before the guards: a bad call exits 2 on a quarantined
  # directory too.
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#7\nreason screen\nevent ? ?\n' > "$D/QUARANTINE"
  SNAP="$(_snap)"
  _refused verb "$D" improve count
  _refused flag "$D" split record --bogus
}

@test "status: no round lines prints run=0 rounds=0 allowance=3 next_run=1 kind=full and writes nothing" {
  local scope
  for scope in improve review redmr split; do
    _status_is "$scope" "run=0 rounds=0 allowance=3 next_run=1 kind=full"
  done
}

@test "status: the kind of the next run" {
  local t1="${R}improve run 1; tripped; rounds 1/3; subject $S1"
  local t2="${R}improve run 2; tripped; rounds 2/3; subject $S2"
  _log "$t1"
  _status_is improve "run=1 rounds=1 allowance=3 next_run=2 kind=recheck"
  _log "$t1" "${T}redraft: x"
  _status_is improve "run=1 rounds=1 allowance=3 next_run=2 kind=full"
  _log "$t1" "${T}revise: any text at all; even a round: one"
  _status_is improve "run=1 rounds=1 allowance=3 next_run=2 kind=full"
  # A tripped run after the marker is followed by a re-check again.
  _log "$t1" "${T}redraft: x" "$t2"
  _status_is improve "run=2 rounds=2 allowance=3 next_run=3 kind=recheck"
  _log "$t1" "${T}revise: started revision 2" "$t2"
  _status_is improve "run=2 rounds=2 allowance=3 next_run=3 kind=recheck"
  # A clean last line.
  _log "$t1" "${R}improve run 2; clean; rounds 1/3; subject $S2"
  _status_is improve "run=2 rounds=1 allowance=3 next_run=3 kind=full"
  # Another scope's lines, and markers before the scope's last line, change
  # nothing.
  _log "${R}split run 1; tripped; rounds 1/3; subject $S3" "${T}redraft: x" "${T}revise: y" "$t1" \
    "${R}split run 2; clean; rounds 1/3; subject $S4" "${R}review run 1; clean; rounds 0/3; subject $S5; head $H1"
  _status_is improve "run=1 rounds=1 allowance=3 next_run=2 kind=recheck"
  _status_is split "run=2 rounds=1 allowance=3 next_run=3 kind=full"
}

@test "status: a CRLF copy of the checklist prints the same line" {
  local lf
  local -a rows=(   # not `lines`: bats run sets that
    '- [~]  5. improve' '' '## Log'
    "${R}improve run 1; tripped; rounds 1/3; subject $S1; 14 bugs"
    "${T}grant: improve +3 (question 01)"
    "${T}revise: x"
    "${R}improve run 2; tripped; rounds 2/6; subject $S2"
    '' '## Revision 2' ''
  )
  printf '%s\n' "${rows[@]}" > "$CK"
  cp "$CK" "$BATS_TEST_TMPDIR/lf"
  _status_is improve "run=2 rounds=2 allowance=6 next_run=3 kind=recheck"
  lf="$output"
  printf '%s\r\n' "${rows[@]}" > "$CK"
  _is "$(( $(wc -c < "$BATS_TEST_TMPDIR/lf") + ${#rows[@]} ))" "$(( $(wc -c < "$CK") ))" "CRLF: size"
  _status_is improve "$lf"
}

@test "status: prev_head is printed before a review or redmr re-check only" {
  local r1="${R}review run 1; tripped; rounds 1/3; subject $S1; head $H1"
  _log "$r1"
  _status_is review "run=1 rounds=1 allowance=3 next_run=2 kind=recheck prev_head=$H1"
  # The head of the LAST line.
  _log "$r1" "${R}review run 2; tripped; rounds 2/3; subject $S2; 3 findings; head $H2"
  _status_is review "run=2 rounds=2 allowance=3 next_run=3 kind=recheck prev_head=$H2"
  # None before a full run: after a marker, and after a clean run.
  _log "$r1" "${T}revise: x"
  _status_is review "run=1 rounds=1 allowance=3 next_run=2 kind=full"
  _log "$r1" "${R}review run 2; clean; rounds 1/3; subject $S2; head $H2"
  _status_is review "run=2 rounds=1 allowance=3 next_run=3 kind=full"
  # redmr the same, with a 64-hex commit.
  _log "${R}redmr run 1; tripped; rounds 1/3; subject $S1; unchanged; head $S5"
  _status_is redmr "run=1 rounds=1 allowance=3 next_run=2 kind=recheck prev_head=$S5"
  _status_is review "run=0 rounds=0 allowance=3 next_run=1 kind=full"
  # split and improve have no head to print.
  _log "${R}split run 1; tripped; rounds 1/3; subject $S1" "${R}improve run 1; tripped; rounds 1/3; subject $S1"
  _status_is split "run=1 rounds=1 allowance=3 next_run=2 kind=recheck"
  _status_is improve "run=1 rounds=1 allowance=3 next_run=2 kind=recheck"
}

@test "status: only Log lines count" {
  local line="${R}improve run 1; tripped; rounds 1/3; subject $S1"
  printf '%s\n' '- [~]  5. improve' "$line" '' '## Notes' "$line" '' '## Log' \
    "${T}draft: ${line#- }" "${T}draft: round: improve run 1; tripped; rounds 1/3; subject $S1" \
    " $line" '' '## Revision 2' "$line" '' '## Log' "$line" > "$CK"
  _status_is improve "run=0 rounds=0 allowance=3 next_run=1 kind=full"
  # Control: the same line inside the Log is a run.
  printf '%s\n' '- [~]  5. improve' '' '## Log' "$line" '' '## Revision 2' > "$CK"
  _status_is improve "run=1 rounds=1 allowance=3 next_run=2 kind=recheck"
}

@test "status: a grant of the scope raises the allowance and another scope's does not" {
  _append grant "split +3"
  _status_is improve "run=0 rounds=0 allowance=3 next_run=1 kind=full"
  _status_is split "run=0 rounds=0 allowance=6 next_run=1 kind=full"
  _append grant "improve +3 (question 01)"
  _status_is improve "run=0 rounds=0 allowance=6 next_run=1 kind=full"
  _append grant "improve +2 (question 02)"
  _status_is improve "run=0 rounds=0 allowance=8 next_run=1 kind=full"
  _status_is review "run=0 rounds=0 allowance=3 next_run=1 kind=full"
}

@test "status: a missing checklist, a directory in its place, a malformed line, a run out of sequence and a failed grant read exit 1" {
  local ok="${R}improve run 1; clean; rounds 0/3; subject $S1" body
  cp "$CK" "$BATS_TEST_TMPDIR/ck"
  rm "$CK"
  _cannot no-checklist "$CR" improve status
  mkdir "$CK"
  _cannot no-checklist "$CR" improve status
  rmdir "$CK"
  printf '%s\n' '- [~]  5. improve' > "$CK"
  _cannot no-log "$CR" improve status
  _log "$ok" "${R}improve run 2; clean; rounds 0/3"
  _cannot malformed "$CR" improve status
  _is "checklist-round.sh: cannot tell (malformed): line 5: a round line that does not match the line form" "$stderr" "malformed: text"
  # Another scope's damage stops this one too.
  _cannot malformed "$CR" split status
  _log "$ok" "${R}improve run 3; clean; rounds 0/3; subject $S1"
  _cannot sequence "$CR" improve status
  _is "checklist-round.sh: cannot tell (sequence): line 5: run 3, expected 2" "$stderr" "sequence: text"
  _cannot sequence "$CR" review status

  # The grant reader, replaced in a copy of the script and its libraries: a
  # failed read, and output that is not a count.
  cp "$BATS_TEST_TMPDIR/ck" "$CK"
  for body in 'return 1' 'echo x' 'true' 'echo 1234567' 'echo -1' 'echo 3; return 2'; do
    _grant_tree "$body"
    _cannot grants "$TREE_CR" improve status
  done
  # Control: the copy runs, and a stand-in that prints a count is read.
  _grant_tree 'echo 4'
  run --separate-stderr "$TREE_CR" "$D" improve status
  [ "$status" -eq 0 ]
  [ "$output" = "run=0 rounds=0 allowance=7 next_run=1 kind=full" ]
}

@test "guards: a quarantined directory exits 11 before the checklist is read" {
  local before
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#7\nreason screen\nevent ? ?\n' > "$D/QUARANTINE"
  # A damaged round line, then no checklist at all: each is exit 1 once it is
  # read, so 11 says the guard ran first.
  _log "${R}improve run 1; clean; rounds 0/3"
  before="$(_snap)"
  _round improve status
  [ "$status" -eq 11 ] || { echo "status, damaged: rc=$status err=$stderr" >&2; return 1; }
  _round split record --tripped --subject "$S1"
  [ "$status" -eq 11 ] || { echo "record, damaged: rc=$status err=$stderr" >&2; return 1; }
  [ "$(_snap)" = "$before" ]
  rm "$CK"
  _round improve status
  [ "$status" -eq 11 ] || { echo "status, no checklist: rc=$status err=$stderr" >&2; return 1; }
  _round split record --tripped --subject "$S1"
  [ "$status" -eq 11 ] || { echo "record, no checklist: rc=$status err=$stderr" >&2; return 1; }
  # Control: without the marker the same calls are the failed read.
  rm "$D/QUARANTINE"
  _cannot no-checklist "$CR" improve status
  _log "${R}improve run 1; clean; rounds 0/3"
  _cannot malformed "$CR" split record --tripped --subject "$S1"
}

@test "script: tracked executable" {
  [ -x "$CR" ]
  run git -C "$PLUGIN_ROOT" ls-files -s scripts/checklist-round.sh
  [ "$status" -eq 0 ]
  [[ "$output" == 100755\ * ]]
}

@test "script: status and record start no python3" {
  local bin="$BATS_TEST_TMPDIR/bin" log="$BATS_TEST_TMPDIR/py.log" scope
  python3_spawn_log_install "$bin" "$log"
  # Positive control: the recorder sees a start.
  PATH="$bin:$PATH" run python3 -c 'pass'
  [ "$status" -eq 0 ]
  _is 1 "$(wc -l < "$log" | tr -d ' ')" "control: starts"
  : > "$log"
  for scope in improve review redmr split; do
    PATH="$bin:$PATH" run --separate-stderr "$CR" "$D" "$scope" status
    [ "$status" -eq 0 ] || { echo "$scope status: rc=$status err=$stderr" >&2; return 1; }
    _is 0 "$(wc -l < "$log" | tr -d ' ')" "$scope status: python3 starts"
  done
  # record, for each scope: the plan subject, the tree subject with the loop
  # over the devdoc's records, and the caller's subject.
  _repo
  _plan "$BASE"
  local -a calls=(
    "improve --tripped --note x"
    "review --tripped --repo $TOP"
    "redmr --clean --repo $TOP"
    "split --tripped --subject $S1"
  )
  for scope in "${calls[@]}"; do
    # shellcheck disable=SC2086  # the words of one call
    set -- $scope
    PATH="$bin:$PATH" run --separate-stderr "$CR" "$D" "$1" record "${@:2}"
    [ "$status" -eq 0 ] || { echo "record $scope: rc=$status err=$stderr" >&2; return 1; }
    _is 0 "$(wc -l < "$log" | tr -d ' ')" "record $scope: python3 starts"
  done
  _is 4 "$(grep -c '  round: ' "$CK")" "the four runs were recorded"
}

# ---- record: the line, the cap and no change (scope split) --------------------

# _rec <rc> <scope> [<arg>...]: record on Issue-7 exits <rc>. A recorded run
# (0, 3 or 4) prints one line on stdout and nothing on stderr.
_rec() {
  local want="$1" scope="$2"
  shift 2
  run --separate-stderr "$CR" "$D" "$scope" record "$@"
  [ "$status" -eq "$want" ] || { echo "record $scope $*: want $want, rc=$status out=$output err=$stderr" >&2; return 1; }
  case "$status" in
    0|3|4)
      [ "${#lines[@]}" -eq 1 ] || { echo "record $scope $*: out=$output" >&2; return 1; }
      [ -z "$stderr" ] || { echo "record $scope $*: err=$stderr" >&2; return 1; }
      ;;
  esac
}

# _last: the last entry of the checklist's Log section.
_last() { awk '/^## Log/ { p = 1; next } /^## / { p = 0 } p && /^- / { l = $0 } END { print l }' "$CK"; }

# _last_is <message>: the last Log entry is a stamp, then `round: <message>`,
# and nothing else.
_last_is() {
  local line
  line="$(_last)"
  [[ "$line" =~ ^-\ [0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}\ \ round:\  ]] || { echo "last entry: [$line]" >&2; return 1; }
  _is "round: $1" "${line:20}" "the last Log entry"
}

@test "record split: the line carries the given subject and no head" {
  local re
  local -a rows=()
  printf '%s\n' '- [~]  5. improve' '' '## Log' "${T}pull: fetched" '' '## Revision 2' '' '- [ ]  5. improve' > "$CK"
  _rec 0 split --tripped --subject "$S1"
  [ "$status" -eq 0 ]
  [ "$output" = "run=1 rounds=1 allowance=3" ]
  re="^- [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}  round: split run 1; tripped; rounds 1/3; subject $S1\$"
  [[ "$(_last)" =~ $re ]]
  # Inside the Log section: after its last entry, above the later heading.
  mapfile -t rows < "$CK"
  _is 9 "${#rows[@]}" "checklist lines"
  _is "${T}pull: fetched" "${rows[3]}" "line 4"
  [[ "${rows[4]}" =~ $re ]]
  _is "" "${rows[5]}" "line 6"
  _is "## Revision 2" "${rows[6]}" "line 7"
  _is "- [ ]  5. improve" "${rows[8]}" "line 9"
}

@test "record: once the run is recorded the exit says so, with a stdout that cannot be written" {
  local how sh ran=""
  for how in full gone; do
    case "$how" in
      full) sh='"$@" > /dev/full' ;;
      # A reader that has gone: it has ended before the call starts.
      gone) sh='exec 4> >(:); wait "$!"; "$@" >&4' ;;
    esac
    # The probe: a write of that kind fails on this host.
    run bash -c "$sh" _ bash -c 'echo x'
    if [ "$status" -eq 0 ]; then
      echo "# record: on this host a write to the '$how' stdout does not fail, so that leg did not run" >&3
      continue
    fi
    ran="$sh"
    _log
    run --separate-stderr bash -c "$sh" _ "$CR" "$D" split record --tripped --subject "$S1"
    _is "0 []" "$status [$stderr]" "$how: a first tripped run"
    _last_is "split run 1; tripped; rounds 1/3; subject $S1"
    # No change and the cap are still told: a caller that read 1 here would
    # record the run again.
    run --separate-stderr bash -c "$sh" _ "$CR" "$D" split record --tripped --subject "$S1"
    _is "4 []" "$status [$stderr]" "$how: no change"
    _last_is "split run 2; tripped; rounds 2/3; subject $S1; unchanged"
    run --separate-stderr bash -c "$sh" _ "$CR" "$D" split record --tripped --subject "$S2"
    _is "3 []" "$status [$stderr]" "$how: the cap"
    _last_is "split run 3; tripped; rounds 3/3; subject $S2"
    _is 3 "$(grep -c '  round: ' "$CK")" "$how: one entry for each call"
  done
  # status writes nothing, so its failed print is a failure.
  if [ -n "$ran" ]; then
    run bash -c "$ran" _ "$CR" "$D" split status
    [ "$status" -ne 0 ]
  fi
}

@test "record: a clean run is a run and not a round" {
  _rec 0 split --tripped --subject "$S1"
  _is "run=1 rounds=1 allowance=3" "$output" "tripped"
  _rec 0 split --clean --subject "$S2"
  _is "run=2 rounds=1 allowance=3" "$output" "clean"
  _last_is "split run 2; clean; rounds 1/3; subject $S2"
  _status_is split "run=2 rounds=1 allowance=3 next_run=3 kind=full"
  # A clean run with the previous tripped subject is not "unchanged".
  _rec 0 split --clean --subject "$S1" --note "0 bugs"
  _is "run=3 rounds=1 allowance=3" "$output" "clean, same subject"
  _last_is "split run 3; clean; rounds 1/3; subject $S1; 0 bugs"
  # A clean first run.
  _log
  _rec 0 split --clean --subject "$S1"
  _is "run=1 rounds=0 allowance=3" "$output" "clean first run"
  _last_is "split run 1; clean; rounds 0/3; subject $S1"
  _status_is split "run=1 rounds=0 allowance=3 next_run=2 kind=full"
}

@test "record: an unchanged subject exits 4, adds '; unchanged', and wins over the cap" {
  _rec 0 split --tripped --subject "$S1" --note "14 bugs"
  _last_is "split run 1; tripped; rounds 1/3; subject $S1; 14 bugs"
  _rec 4 split --tripped --subject "$S1" --note "12 bugs"
  _is "run=2 rounds=2 allowance=3" "$output" "S1, S1"
  _last_is "split run 2; tripped; rounds 2/3; subject $S1; 12 bugs; unchanged"

  # The previous TRIPPED subject: a clean run between does not hide it.
  _log
  _rec 0 split --tripped --subject "$S1"
  _rec 0 split --clean --subject "$S2"
  _rec 4 split --tripped --subject "$S1"
  _is "run=3 rounds=2 allowance=3" "$output" "S1, clean S2, S1"
  _last_is "split run 3; tripped; rounds 2/3; subject $S1; unchanged"

  # No change at the cap is no change: 4, not 3.
  _log
  _rec 0 split --tripped --subject "$S1"
  _rec 0 split --tripped --subject "$S2"
  _rec 4 split --tripped --subject "$S2"
  _is "run=3 rounds=3 allowance=3" "$output" "S1, S2, S2"
  _last_is "split run 3; tripped; rounds 3/3; subject $S2; unchanged"

  # A reset marker changes the kind only: the subject is still compared.
  _log
  _rec 0 split --tripped --subject "$S1"
  _append revise "started revision 2"
  _rec 4 split --tripped --subject "$S1"
  _last_is "split run 2; tripped; rounds 2/3; subject $S1; unchanged"

  # Another scope's tripped subject is not this scope's.
  _log "${R}improve run 1; tripped; rounds 1/3; subject $S1"
  _rec 0 split --tripped --subject "$S1"
  _last_is "split run 1; tripped; rounds 1/3; subject $S1"
}

@test "record: the third tripped run with changed subjects exits 3, and only a grant of the scope allows a fourth" {
  _rec 0 split --tripped --subject "$S1"
  _is "run=1 rounds=1 allowance=3" "$output" "run 1"
  _rec 0 split --tripped --subject "$S2"
  _is "run=2 rounds=2 allowance=3" "$output" "run 2"
  _rec 3 split --tripped --subject "$S3"
  _is "run=3 rounds=3 allowance=3" "$output" "run 3"
  _last_is "split run 3; tripped; rounds 3/3; subject $S3"
  _append grant "improve +3 (question 01)"
  _rec 3 split --tripped --subject "$S4"
  _is "run=4 rounds=4 allowance=3" "$output" "run 4, another scope's grant"
  _last_is "split run 4; tripped; rounds 4/3; subject $S4"
  _append grant "split +3 (question 02)"
  _rec 0 split --tripped --subject "$S5"
  _is "run=5 rounds=5 allowance=6" "$output" "run 5, the scope's grant"
  _last_is "split run 5; tripped; rounds 5/6; subject $S5"
}

@test "record: stdout is one line and stderr is empty on exits 0, 3 and 4" {
  _rec 0 split --tripped --subject "$S1"
  [ "$output" = "run=1 rounds=1 allowance=3" ]
  [ -z "$stderr" ]
  _rec 4 split --tripped --subject "$S1"
  [ "$output" = "run=2 rounds=2 allowance=3" ]
  [ -z "$stderr" ]
  _rec 3 split --tripped --subject "$S2"
  [ "$output" = "run=3 rounds=3 allowance=3" ]
  [ -z "$stderr" ]
  # A clean run at the cap is not a round: 0.
  _rec 0 split --clean --subject "$S3"
  [ "$output" = "run=4 rounds=3 allowance=3" ]
  [ -z "$stderr" ]
}

@test "record: the failures of status exit 1 and write nothing" {
  local ok="${R}improve run 1; clean; rounds 0/3; subject $S1" body before rc out
  cp "$CK" "$BATS_TEST_TMPDIR/ck"
  rm "$CK"
  _cannot no-checklist "$CR" split record --tripped --subject "$S1"
  mkdir "$CK"
  _cannot no-checklist "$CR" split record --tripped --subject "$S1"
  rmdir "$CK"
  printf '%s\n' '- [~]  5. improve' > "$CK"
  _cannot no-log "$CR" split record --tripped --subject "$S1"
  _log "$ok" "${R}improve run 2; clean; rounds 0/3"
  _cannot malformed "$CR" split record --tripped --subject "$S1"
  _log "$ok" "${R}improve run 3; clean; rounds 0/3; subject $S1"
  _cannot sequence "$CR" split record --clean --subject "$S1"
  cp "$BATS_TEST_TMPDIR/ck" "$CK"
  for body in 'return 1' 'echo x'; do
    _grant_tree "$body"
    _cannot grants "$TREE_CR" split record --tripped --subject "$S1"
  done
  # Control: on the same checklist the run is recorded.
  _rec 0 split --tripped --subject "$S1"

  # A write the host refuses: 1, and the checklist is as it was. The line has
  # no id of this script's: log_append reports it, or mktemp before it.
  before="$(_snap)"
  chmod a-w "$D"
  if ( : > "$D/.probe" ) 2> /dev/null; then
    rm -f "$D/.probe"
    chmod u+w "$D"
    echo "# record: this host writes into a read-only directory, so the refused-write leg did not run" >&3
  else
    run --separate-stderr "$CR" "$D" split record --tripped --subject "$S2"
    rc="$status" out="$output"
    chmod u+w "$D"
    _is 1 "$rc" "read-only directory: status"
    _is "" "$out" "read-only directory: stdout"
    [ "$(_snap)" = "$before" ]
  fi
}

@test "record: lines it wrote are read back" {
  _rec 0 split --tripped --subject "$S1" --note "14 bugs"
  _rec 0 split --clean --subject "$S2"
  _rec 0 split --tripped --subject "$S3" --note " head x"
  _status_is split "run=3 rounds=2 allowance=3 next_run=4 kind=recheck"
  _rlib
  _scan split
  _is 0 "$RC" "scan: status"
  _is "3|2|tripped|$S3||0|0|3|14 bugs|| head x|" "$(_globals)" "scan: globals"
}

# ---- the improve subject -------------------------------------------------------

# The base plan, as a printf format, and its bytes hashed by hand when the
# plan of #1297 was written; the hash of no bytes.
BASE='# P\n\n## Tasks\n- t1\n'
BASE_SUBJECT=653499d52760c0e3e029fef8cfb5cd89e1cdb2bf82e5d36bfca6d914da759f5a
EMPTY_SUBJECT=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855

# _plan <printf format>: Issue-7's imPlan.md. A CR is written `\r` in the format.
_plan() {
  # shellcheck disable=SC2059  # the format is the fixture
  printf "$1" > "$D/imPlan.md"
}

# _sha_of <printf format>: the sha256 of those bytes, by this file's own pipe.
_sha_of() {
  # shellcheck disable=SC2059  # the format is the fixture
  printf "$1" | sha256sum | cut -d' ' -f1
}

# _subj: the subject of imPlan.md as it stands, read from the line a clean
# improve run writes. Sets SUBJ.
_subj() {
  local line
  _rec 0 improve --clean
  line="$(_last)"
  [[ "$line" =~ \;\ subject\ ([0-9a-f]{64})$ ]] || { echo "no subject at the end of [$line]" >&2; return 1; }
  SUBJ="${BASH_REMATCH[1]}"
}

# _subj_is <want> <what>
_subj_is() {
  _subj
  _is "$1" "$SUBJ" "$2"
}

# _plan_size: imPlan.md's size in bytes.
_plan_size() { echo "$(( $(wc -c < "$D/imPlan.md") ))"; }

@test "improve subject: no triage section, one, and two give one subject; a Task edit moves it; a CRLF copy matches" {
  local one='\n## Improvements\n\n### Bugs\n- [merge] one\n' lf
  _plan "$BASE"
  _subj_is "$BASE_SUBJECT" "the base"
  _plan "$BASE$one"
  lf="$(_plan_size)"
  _subj_is "$BASE_SUBJECT" "one triage section"
  _plan "$BASE$one"'\n## Improvements (round 2)\n- [merge] two\n'
  _subj_is "$BASE_SUBJECT" "two triage sections"
  # A CRLF copy of the plan with one triage section: nine lines, nine CRs.
  _plan '# P\r\n\r\n## Tasks\r\n- t1\r\n\r\n## Improvements\r\n\r\n### Bugs\r\n- [merge] one\r\n'
  _is "$(( lf + 9 ))" "$(_plan_size)" "the CRLF copy: size"
  _subj_is "$BASE_SUBJECT" "a CRLF copy"
  _plan '# P\n\n## Tasks\n- t1'
  _subj_is "$BASE_SUBJECT" "no final newline"

  # An edit inside a Task moves it: the subject is the hash of the new bytes.
  _plan '# P\n\n## Tasks\n- t2\n'
  _subj_is "$(_sha_of '# P\n\n## Tasks\n- t2\n')" "an edit of the task"
  [ "$SUBJ" != "$BASE_SUBJECT" ]
  _plan '# P\n\n## Tasks\n\n- t1\n'
  _subj_is "$(_sha_of '# P\n\n## Tasks\n\n- t1\n')" "a blank line added inside the task"
  [ "$SUBJ" != "$BASE_SUBJECT" ]
}

@test "improve subject: stray CRs and trailing blank lines do not move it; other headings are plan text" {
  local f
  _plan '# P\r\r\n\r\r\n## Tasks\r\r\n- t1\r\r\n'
  _is 27 "$(_plan_size)" "CR CR LF endings: size"
  _subj_is "$BASE_SUBJECT" "CR CR LF endings"
  _plan '# P\n\n## Ta\rsks\n- t\r1\n'
  _subj_is "$BASE_SUBJECT" "a lone CR inside a line"
  _plan "$BASE"'\n\t\n  \t \n'
  _subj_is "$BASE_SUBJECT" "three trailing blank or tab-only lines"
  _plan "$BASE"'\n \t\n## Improvements\n- [merge] one\n \n\t\n'
  _subj_is "$BASE_SUBJECT" "blank lines above a triage heading and at the end of one"

  # Headings that are not a triage heading are plan text: hashed as they are.
  for f in "$BASE"'\n## Improvements \n- x\n' "$BASE"'\n### Improvements\n- x\n' \
    "$BASE"'\n## Improvements (inline; x)\n- x\n' "$BASE"'\n## Improvements (round two)\n- x\n' \
    "$BASE"'\n ## Improvements\n- x\n' "$BASE"'\n## improvements\n- x\n'; do
    _plan "$f"
    _subj_is "$(_sha_of "$f")" "plan text [$f]"
    [ "$SUBJ" != "$BASE_SUBJECT" ]
  done

  # Nothing left is the hash of no bytes, never of one line break.
  _plan '## Improvements\n- [merge] one\n'
  _subj_is "$EMPTY_SUBJECT" "only a triage section"
  _plan '\n \t\n## Improvements (round 12)\n- [merge] one\n'
  _subj_is "$EMPTY_SUBJECT" "blank lines and a triage section"
  : > "$D/imPlan.md"
  _is 0 "$(_plan_size)" "the zero-byte plan: size"
  _subj_is "$EMPTY_SUBJECT" "a zero-byte plan"
  _plan '\n\n'
  _subj_is "$EMPTY_SUBJECT" "only blank lines"

  # A line that ends in a byte that starts a two-byte character is hashed
  # whole, and the line after it is still a line of its own.
  f='# P\n\n## Tasks\n- t1 \xc3\n- t2\n'
  _plan "$f"
  _is 26 "$(_plan_size)" "the lone byte: size"
  _subj_is "$(_sha_of "$f")" "a line ending in a lone byte"
  f='# P\n\n## Tasks\n- t1 \xc3\n- t3\n'
  _plan "$f"
  _subj_is "$(_sha_of "$f")" "an edit on the line after it"
}

@test "improve subject: a triage section in mid-file is removed up to the next heading" {
  local want
  # What is left: the triage section is gone with the blank line above it, and
  # its neighbours are joined.
  want="$(_sha_of '# P\n\n## Tasks\n- t1\n## Validation\n- v1\n')"
  _plan "$BASE"'\n## Improvements\n- [merge] a\n\n## Validation\n- v1\n'
  _subj_is "$want" "a triage section in mid-file"
  _plan "$BASE"'\n## Improvements\n- [merge] b\n- [defer] c\n\n### Bugs\n\n## Validation\n- v1\n'
  _subj_is "$want" "an edit inside the triage"
  _plan "$BASE"'\n## Improvements\n- [merge] a\n\n## Validation\n- v2\n'
  _subj_is "$(_sha_of '# P\n\n## Tasks\n- t1\n## Validation\n- v2\n')" "an edit under the next heading"
  [ "$SUBJ" != "$want" ]
  # One triage section ends where the next begins.
  _plan "$BASE"'\n## Improvements\n- a\n## Improvements (round 2)\n- b\n\n## Validation\n- v1\n'
  _subj_is "$want" "two triage sections in mid-file"

  # Fences are not parsed: a triage heading inside one is removed too, up to
  # the next heading.
  _plan "$BASE"'\n```\n## Improvements\ninside\n```\n\n## Validation\n- v1\n'
  _subj_is "$(_sha_of '# P\n\n## Tasks\n- t1\n\n```\n## Validation\n- v1\n')" "a triage heading inside a code fence"
}

@test "record improve: a tripped run writes the criterion's line and touches only the Log" {
  local paths others ck
  _plan "$BASE"
  paths="$(find "$DEVDOC" "$DA_HOME/state" | sort)"
  others="$(find "$DEVDOC" "$DA_HOME/state" -type f ! -path "$CK" -exec sha256sum {} + | sort)"
  ck="$(sha256sum < "$CK")"
  _rec 0 improve --tripped --note "14 bugs"
  [ "$status" -eq 0 ]
  [ "$output" = "run=1 rounds=1 allowance=3" ]
  _last_is "improve run 1; tripped; rounds 1/3; subject $BASE_SUBJECT; 14 bugs"
  # checklist.md is the only file changed, and no file came or went.
  _is "$paths" "$(find "$DEVDOC" "$DA_HOME/state" | sort)" "the paths"
  _is "$others" "$(find "$DEVDOC" "$DA_HOME/state" -type f ! -path "$CK" -exec sha256sum {} + | sort)" "the other files"
  [ "$(sha256sum < "$CK")" != "$ck" ]
}

@test "improve subject: a line is read as far as its first NUL byte" {
  # bash holds no NUL: the rest of that line is not hashed, and the next line is.
  local want
  want="$(_sha_of '# P\n\n## Tasks\n- t1\n- t2\n')"
  _plan '# P\n\n## Tasks\n- t1\0 after\n- t2\n'
  _is 31 "$(_plan_size)" "the plan holds the NUL"
  _subj_is "$want" "a NUL in a line"
  _plan '# P\n\n## Tasks\n- t1\0 edited\n- t2\n'
  _subj_is "$want" "an edit after the NUL"
  _plan '# P\n\n## Tasks\n- t1\0 after\n- t3\n'
  _subj_is "$(_sha_of '# P\n\n## Tasks\n- t1\n- t3\n')" "an edit of the next line"
  [ "$SUBJ" != "$want" ]
}

@test "improve: a tripped re-run whose only change is an appended triage section exits 4 at run 2" {
  local one='\n## Improvements\n- [merge] one\n'
  _plan "$BASE"
  _rec 0 improve --tripped --note "14 bugs"
  _plan "$BASE$one"
  _rec 4 improve --tripped --note "12 bugs"
  [ "$output" = "run=2 rounds=2 allowance=3" ]
  _last_is "improve run 2; tripped; rounds 2/3; subject $BASE_SUBJECT; 12 bugs; unchanged"
  _plan "$BASE$one"'\n## Improvements (round 2)\n- [merge] two\n'
  _rec 4 improve --tripped
  [ "$output" = "run=3 rounds=3 allowance=3" ]
  _last_is "improve run 3; tripped; rounds 3/3; subject $BASE_SUBJECT; unchanged"
  # A Task edit: the cap, and no `unchanged`.
  _plan '# P\n\n## Tasks\n- t1 fixed\n'"$one"
  _rec 3 improve --tripped
  [ "$output" = "run=4 rounds=4 allowance=3" ]
  _last_is "improve run 4; tripped; rounds 4/3; subject $(_sha_of '# P\n\n## Tasks\n- t1 fixed\n')"
}

@test "record improve: the third tripped run exits 3 and a grant: improve +3 line allows a fourth" {
  _plan '# P\n\n## Tasks\n- t1\n'
  _rec 0 improve --tripped
  [ "$output" = "run=1 rounds=1 allowance=3" ]
  _plan '# P\n\n## Tasks\n- t2\n'
  _rec 0 improve --tripped
  [ "$output" = "run=2 rounds=2 allowance=3" ]
  _plan '# P\n\n## Tasks\n- t3\n'
  _rec 3 improve --tripped
  [ "$output" = "run=3 rounds=3 allowance=3" ]
  # A grant for another scope does not raise improve's allowance.
  _append grant "split +3"
  _status_is improve "run=3 rounds=3 allowance=3 next_run=4 kind=recheck"
  _append grant "improve +3"
  _plan '# P\n\n## Tasks\n- t4\n'
  _rec 0 improve --tripped
  [ "$output" = "run=4 rounds=4 allowance=6" ]
  _last_is "improve run 4; tripped; rounds 4/6; subject $(_sha_of '# P\n\n## Tasks\n- t4\n')"
}

@test "improve: a missing imPlan.md, a directory in its place and an unreadable one exit 1 and write nothing" {
  [ ! -e "$D/imPlan.md" ]
  _cannot no-plan "$CR" improve record --tripped
  _cannot no-plan "$CR" improve record --clean --note "0 bugs"
  # status reads no plan.
  _status_is improve "run=0 rounds=0 allowance=3 next_run=1 kind=full"
  mkdir "$D/imPlan.md"
  _cannot no-plan "$CR" improve record --tripped
  rmdir "$D/imPlan.md"
  _plan "$BASE"
  chmod 000 "$D/imPlan.md"
  if [ ! -r "$D/imPlan.md" ]; then
    run --separate-stderr "$CR" "$D" improve record --tripped
    chmod 644 "$D/imPlan.md"
    [ "$status" -eq 1 ]
    [[ "$stderr" == "checklist-round.sh: cannot tell (no-plan): "* ]]
    [ -z "$output" ]
    _is "" "$(_last)" "the Log after an unreadable plan"
  else
    chmod 644 "$D/imPlan.md"
    echo "# improve: this host reads a mode-000 file, so the unreadable-plan leg did not run" >&3
  fi
  # Control: the same plan, readable, is recorded.
  _rec 0 improve --tripped
  _last_is "improve run 1; tripped; rounds 1/3; subject $BASE_SUBJECT"
}

# ---- the tree subject and the head (review, redmr) ----------------------------

# _git <arg>...: git as the fixture's committer.
_git() { git -c user.email=t@example.com -c user.name=Test "$@"; }

# _repo: a repository at $BATS_TEST_TMPDIR whose first commit tracks the toy
# source, the toy devdoc and devdocs.txt, each added by name. One source name
# holds a space; devdocs.txt starts like the devdoc and is not under it. Sets
# TOP. (hold-fixture's _tree is another thing: a copy of scripts/.)
_repo() {
  TOP="$BATS_TEST_TMPDIR"
  _git -C "$TOP" init -q -b main
  printf 'one\n' > "$SRC/a file.txt"
  printf 'two\n' > "$SRC/b.txt"
  printf 'not under the devdoc\n' > "$TOP/devdocs.txt"
  _commit first src devdoc devdocs.txt
}

# _commit_in <dir> <message> <path>...: add those paths of the work tree at
# <dir> by name, and commit. _commit <message> <path>... is that for TOP.
_commit_in() {
  local d="$1" m="$2"
  shift 2
  _git -C "$d" add -- "$@"
  _git -C "$d" commit -q -m "$m"
}
_commit() { _commit_in "$TOP" "$@"; }

# _head [<dir>]: the commit HEAD names there.
_head() { git -C "${1:-$TOP}" rev-parse HEAD; }

# _src_sha [<dir>]: what the subject must be when the devdoc is TOP's devdoc/:
# git's own listing of devdocs.txt and the records under src, which are all
# the others, in the order of the whole listing.
_src_sha() { git -C "${1:-$TOP}" ls-tree -r -z --full-tree HEAD -- devdocs.txt src | sha256sum | cut -d' ' -f1; }

# _all_sha <dir>: the hash of git's whole listing there.
_all_sha() { git -C "$1" ls-tree -r -z --full-tree HEAD | sha256sum | cut -d' ' -f1; }

@test "tree subject: a devdoc-only commit and an empty commit keep it, a source change moves it" {
  local s1 h1
  _repo
  s1="$(_src_sha)" h1="$(_head)"
  [ "$s1" != "$(_all_sha "$TOP")" ]
  _rec 0 review --tripped --repo "$TOP"
  [ "$output" = "run=1 rounds=1 allowance=3" ]
  _last_is "review run 1; tripped; rounds 1/3; subject $s1; head $h1"

  _git -C "$TOP" commit -q --allow-empty -m empty
  [ "$(_head)" != "$h1" ]
  _rec 4 review --tripped --repo "$TOP"
  _last_is "review run 2; tripped; rounds 2/3; subject $s1; unchanged; head $(_head)"

  # The checklist as the two runs left it: a commit of that file alone.
  _commit "devdoc only" devdoc/Issue-7/checklist.md
  _rec 4 review --tripped --repo "$TOP"
  [ "$output" = "run=3 rounds=3 allowance=3" ]
  _last_is "review run 3; tripped; rounds 3/3; subject $s1; unchanged; head $(_head)"

  printf 'changed\n' > "$SRC/b.txt"
  _commit "a source change" src/b.txt
  [ "$(_src_sha)" != "$s1" ]
  _rec 3 review --tripped --repo "$TOP"
  [ "$output" = "run=4 rounds=4 allowance=3" ]
  _last_is "review run 4; tripped; rounds 4/3; subject $(_src_sha); head $(_head)"
}

@test "tree subject: a linked worktree gives the same subject, also for the repository that holds the devdoc" {
  local s1 wt="$DA_HOME/wt"
  _repo
  s1="$(_src_sha)"
  _rec 0 redmr --tripped --repo "$TOP"
  _last_is "redmr run 1; tripped; rounds 1/3; subject $s1; head $(_head)"

  # A linked worktree of the same commit. The devdoc stays in the main work
  # tree, whose repository the linked one shares.
  _git -C "$TOP" worktree add -q -b linked "$wt"
  _is "$(_head)" "$(_head "$wt")" "the linked worktree's commit"
  _rec 4 redmr --tripped --repo "$wt"
  _last_is "redmr run 2; tripped; rounds 2/3; subject $s1; unchanged; head $(_head "$wt")"

  # Commits made in the linked worktree: devdoc only, then empty.
  printf 'a note\n' > "$wt/devdoc/Issue-7/notes.md"
  _commit_in "$wt" "devdoc only" devdoc/Issue-7/notes.md
  [ "$(_head "$wt")" != "$(_head)" ]
  _rec 4 redmr --tripped --repo "$wt"
  _last_is "redmr run 3; tripped; rounds 3/3; subject $s1; unchanged; head $(_head "$wt")"
  _git -C "$wt" commit -q --allow-empty -m empty
  _rec 4 redmr --tripped --repo "$wt"
  _last_is "redmr run 4; tripped; rounds 4/3; subject $s1; unchanged; head $(_head "$wt")"

  # A source commit there moves it; the main work tree still has the old one.
  printf 'changed\n' > "$wt/src/b.txt"
  _commit_in "$wt" "a source change" src/b.txt
  [ "$(_src_sha "$wt")" != "$s1" ]
  _rec 3 redmr --tripped --repo "$wt"
  _last_is "redmr run 5; tripped; rounds 5/3; subject $(_src_sha "$wt"); head $(_head "$wt")"
  _rec 3 redmr --tripped --repo "$TOP"
  _last_is "redmr run 6; tripped; rounds 6/3; subject $s1; head $(_head)"
}

@test "tree subject: nothing is removed when the devdoc is in another repository or is the repository root" {
  local other="$BATS_TEST_TMPDIR/other" s1
  # A devdoc in no repository (when the test's own directory is in none): the
  # subject is the hash of git's whole listing.
  _git -C "$SRC" init -q -b main
  mkdir "$SRC/dd"
  printf 'one\n' > "$SRC/a file.txt"
  printf 'two\n' > "$SRC/dd/file"
  _commit_in "$SRC" first "a file.txt" dd/file
  s1="$(_all_sha "$SRC")"
  _rec 0 review --tripped --repo "$SRC"
  _last_is "review run 1; tripped; rounds 1/3; subject $s1; head $(_head "$SRC")"

  # The devdoc is the dd/ subdirectory of a second repository, so its prefix
  # there is dd/, and the source tracks a dd/file of its own: that record
  # stays, and a commit changing it moves the subject.
  mkdir -p "$other/dd/Issue-7"
  printf '%s\n' '- [~]  5. improve' '' '## Log' > "$other/dd/Issue-7/checklist.md"
  _git -C "$other" init -q -b main
  _commit_in "$other" first dd/Issue-7/checklist.md
  _is "dd/" "$(git -C "$other/dd" rev-parse --show-prefix)" "the devdoc's prefix in its own repository"
  D="$other/dd/Issue-7" CK="$other/dd/Issue-7/checklist.md"
  _rec 0 review --tripped --repo "$SRC"
  _last_is "review run 1; tripped; rounds 1/3; subject $s1; head $(_head "$SRC")"
  printf 'changed\n' > "$SRC/dd/file"
  _commit_in "$SRC" "dd/file changed" dd/file
  [ "$(_all_sha "$SRC")" != "$s1" ]
  _rec 0 review --tripped --repo "$SRC"
  _last_is "review run 2; tripped; rounds 2/3; subject $(_all_sha "$SRC"); head $(_head "$SRC")"

  # A repository whose root is the devdoc: nothing is removed there either.
  D="$DEVDOC/Issue-7" CK="$DEVDOC/Issue-7/checklist.md"
  _log
  printf 'the issue\n' > "$D/issue.md"
  _git -C "$DEVDOC" init -q -b main
  _commit_in "$DEVDOC" first Issue-7/issue.md Issue-7/checklist.md
  s1="$(_all_sha "$DEVDOC")"
  _rec 0 redmr --tripped --repo "$DEVDOC"
  _last_is "redmr run 1; tripped; rounds 1/3; subject $s1; head $(_head "$DEVDOC")"
  printf 'the issue, edited\n' > "$D/issue.md"
  _commit_in "$DEVDOC" "issue.md changed" Issue-7/issue.md
  [ "$(_all_sha "$DEVDOC")" != "$s1" ]
  _rec 0 redmr --tripped --repo "$DEVDOC"
  _last_is "redmr run 2; tripped; rounds 2/3; subject $(_all_sha "$DEVDOC"); head $(_head "$DEVDOC")"
}

@test "tree subject: configuration, a non-ASCII name and a subdirectory as --repo do not move it" {
  local s1 name=$'caf\xc3\xa9 notes.md'
  _repo
  s1="$(_src_sha)"
  _rec 0 review --tripped --repo "$TOP"
  _last_is "review run 1; tripped; rounds 1/3; subject $s1; head $(_head)"
  _git -C "$TOP" config core.quotePath false
  _rec 4 review --tripped --repo "$TOP"
  _last_is "review run 2; tripped; rounds 2/3; subject $s1; unchanged; head $(_head)"

  # A devdoc-only commit of a file whose name is not ASCII, read with
  # core.quotePath off and on.
  printf 'notes\n' > "$D/$name"
  _commit "notes" "devdoc/Issue-7/$name"
  _rec 4 review --tripped --repo "$TOP"
  _last_is "review run 3; tripped; rounds 3/3; subject $s1; unchanged; head $(_head)"
  _git -C "$TOP" config core.quotePath true
  _rec 4 review --tripped --repo "$TOP"
  _last_is "review run 4; tripped; rounds 4/3; subject $s1; unchanged; head $(_head)"

  # A subdirectory as --repo: the whole tree is still listed.
  _rec 4 review --tripped --repo "$BATS_TEST_TMPDIR/src"
  _last_is "review run 5; tripped; rounds 5/3; subject $s1; unchanged; head $(_head)"
  _rec 4 review --tripped --repo "$DEVDOC/Issue-8"
  _last_is "review run 6; tripped; rounds 6/3; subject $s1; unchanged; head $(_head)"
}

@test "head: review and redmr lines end '; head <commit>' and status prints it as prev_head before a re-check only" {
  local s1 h1 h2
  _repo
  s1="$(_src_sha)" h1="$(_head)"
  _rec 0 review --tripped --repo "$TOP" --note "3 findings"
  _last_is "review run 1; tripped; rounds 1/3; subject $s1; 3 findings; head $h1"
  _status_is review "run=1 rounds=1 allowance=3 next_run=2 kind=recheck prev_head=$h1"

  # The commit the run was recorded at, in the order of the line form.
  _git -C "$TOP" commit -q --allow-empty -m empty
  h2="$(_head)"
  _rec 4 review --tripped --repo "$TOP" --note "2 findings"
  _last_is "review run 2; tripped; rounds 2/3; subject $s1; 2 findings; unchanged; head $h2"
  _status_is review "run=2 rounds=2 allowance=3 next_run=3 kind=recheck prev_head=$h2"

  # None before a full run: after a marker, and after a clean run.
  _append revise "started revision 2"
  _status_is review "run=2 rounds=2 allowance=3 next_run=3 kind=full"
  _rec 0 redmr --tripped --repo "$TOP"
  _last_is "redmr run 1; tripped; rounds 1/3; subject $s1; head $h2"
  _status_is redmr "run=1 rounds=1 allowance=3 next_run=2 kind=recheck prev_head=$h2"
  _rec 0 redmr --clean --repo "$TOP" --note "0 findings"
  _last_is "redmr run 2; clean; rounds 1/3; subject $s1; 0 findings; head $h2"
  _status_is redmr "run=2 rounds=1 allowance=3 next_run=3 kind=full"

  # Improve and split lines have no head field.
  _plan "$BASE"
  _rec 0 improve --tripped
  _last_is "improve run 1; tripped; rounds 1/3; subject $BASE_SUBJECT"
  _status_is improve "run=1 rounds=1 allowance=3 next_run=2 kind=recheck"
  _rec 0 split --tripped --subject "$S1"
  _last_is "split run 1; tripped; rounds 1/3; subject $S1"
  _status_is split "run=1 rounds=1 allowance=3 next_run=2 kind=recheck"
}

@test "tree: a --repo that is not a work tree, or a HEAD that names no commit, exits 1 and writes nothing" {
  local plain="$BATS_TEST_TMPDIR/plain" bare="$BATS_TEST_TMPDIR/bare.git"
  mkdir "$plain"
  run git -C "$plain" rev-parse --is-inside-work-tree
  if [ "$status" -ne 0 ]; then
    _cannot no-tree "$CR" review record --tripped --repo "$plain"
    _cannot no-tree "$CR" redmr record --clean --repo "$plain"
  else
    echo "# tree: the test's own directory is inside a git work tree, so the plain-directory leg did not run" >&3
  fi
  _cannot no-tree "$CR" review record --tripped --repo "$BATS_TEST_TMPDIR/missing"

  # An unborn HEAD: a work tree whose HEAD names no commit.
  _git -C "$SRC" init -q -b main
  _cannot no-tree "$CR" review record --tripped --repo "$SRC"
  printf 'one\n' > "$SRC/a.txt"
  _commit_in "$SRC" first a.txt

  # A bare repository and the .git directory hold the commit and no work tree.
  _git clone -q --bare "$SRC" "$bare"
  _is "$(_head "$SRC")" "$(_head "$bare")" "the bare repository's commit"
  _cannot no-tree "$CR" review record --tripped --repo "$bare"
  _cannot no-tree "$CR" redmr record --tripped --repo "$SRC/.git"
  # status reads no tree.
  _status_is review "run=0 rounds=0 allowance=3 next_run=1 kind=full"

  # A listing that fails is never hashed: a git whose ls-tree prints a part of
  # its output and fails. Once with nothing to remove, and once with the
  # devdoc inside the repository, where the records are read one by one.
  local stub="$BATS_TEST_TMPDIR/git-stub"
  local -a part=('#!/usr/bin/env bash' 'for a; do'
    '  if [ "$a" = ls-tree ]; then printf "100644 blob 0000\tpart\0"; exit 1; fi'
    'done' 'exec git "$@"')
  printf '%s\n' "${part[@]}" > "$stub"
  chmod +x "$stub"
  DEVAGENT_GIT="$stub" _cannot no-tree "$CR" review record --tripped --repo "$SRC"
  mkdir -p "$SRC/dd/Issue-7"
  cp "$CK" "$SRC/dd/Issue-7/checklist.md"
  _is "dd/" "$(git -C "$SRC/dd" rev-parse --show-prefix)" "the inner devdoc's prefix"
  D="$SRC/dd/Issue-7" CK="$SRC/dd/Issue-7/checklist.md"
  DEVAGENT_GIT="$stub" run --separate-stderr "$CR" "$D" review record --tripped --repo "$SRC"
  [ "$status" -eq 1 ]
  [[ "$stderr" == "checklist-round.sh: cannot tell (no-tree): "* ]]
  [ -z "$output" ]
  _is "" "$(_last)" "the Log after a failed listing"
  # Control: with the stub's git passing every call through, the run is recorded.
  printf '%s\n' '#!/usr/bin/env bash' 'exec git "$@"' > "$stub"
  DEVAGENT_GIT="$stub" run --separate-stderr "$CR" "$D" review record --tripped --repo "$SRC"
  [ "$status" -eq 0 ]
  _last_is "review run 1; tripped; rounds 1/3; subject $(_all_sha "$SRC"); head $(_head "$SRC")"

  # The library does not lean on its caller's shell options: sourced into a
  # shell with pipefail off, a failed listing is still its own failure, with
  # nothing to remove and with the loop.
  local rc
  _rlib
  _is "set +o pipefail" "$(shopt -po pipefail)" "this shell's pipefail"
  printf '%s\n' "${part[@]}" > "$stub"
  rc=0
  DEVAGENT_GIT="$stub" round_subject_tree "$SRC" "$DEVDOC" || rc=$?
  _is "1 no-tree []" "$rc $ROUND_ERR_ID [$ROUND_SUBJECT]" "sourced, nothing to remove"
  rc=0
  DEVAGENT_GIT="$stub" round_subject_tree "$SRC" "$SRC/dd" || rc=$?
  _is "1 no-tree []" "$rc $ROUND_ERR_ID [$ROUND_SUBJECT]" "sourced, the loop"
  # A devdoc inside the repository whose path from the root cannot be read is
  # cannot tell, never nothing to remove.
  printf '%s\n' '#!/usr/bin/env bash' 'for a; do' \
    '  if [ "$a" = --show-prefix ]; then exit 1; fi' \
    'done' 'exec git "$@"' > "$stub"
  rc=0
  DEVAGENT_GIT="$stub" round_subject_tree "$SRC" "$SRC/dd" || rc=$?
  _is "1 no-tree []" "$rc $ROUND_ERR_ID [$ROUND_SUBJECT]" "sourced, no path from the root"
  rc=0
  DEVAGENT_GIT="$stub" round_subject_tree "$SRC" "$DEVDOC" || rc=$?
  _is "0  [$(_all_sha "$SRC")]" "$rc $ROUND_ERR_ID [$ROUND_SUBJECT]" "sourced, a devdoc in no repository reads no path"

  # Control: the work tree itself is recorded.
  D="$DEVDOC/Issue-7" CK="$DEVDOC/Issue-7/checklist.md"
  _rec 0 review --tripped --repo "$SRC"
  _last_is "review run 1; tripped; rounds 1/3; subject $(_all_sha "$SRC"); head $(_head "$SRC")"
}

@test "tree subject: a path ending in an incomplete byte is read whole" {
  local blob listing planted s1 s2
  _repo
  # The path src/m<0xc3> is planted in the index: no file of that name is on
  # disk. src/n.txt is the path after it. Under `run`: a git that refuses the
  # path is a leg that does not run, as for the tab below.
  blob="$(printf 'one\n' | git -C "$TOP" hash-object -w --stdin)"
  run _git -C "$TOP" update-index --add --cacheinfo "100644,$blob,src/m"$'\xc3'
  planted="$status"
  printf 'n\n' > "$SRC/n.txt"
  _commit planted src/n.txt
  # The byte survived when the index lists m, 0xc3 and the NUL in a row.
  listing="$(git -C "$TOP" ls-files -z | od -An -b)"
  listing="${listing//$'\n'/}"
  if [ "$planted" -eq 0 ] && [[ "$listing" == *" 155 303 000"* ]]; then
    s1="$(_src_sha)"
    _rec 0 review --tripped --repo "$TOP"
    _last_is "review run 1; tripped; rounds 1/3; subject $s1; head $(_head)"
    # A change to the blob the path names.
    blob="$(printf 'two\n' | git -C "$TOP" hash-object -w --stdin)"
    _git -C "$TOP" update-index --cacheinfo "100644,$blob,src/m"$'\xc3'
    _git -C "$TOP" commit -q -m "the planted blob changed"
    s2="$(_src_sha)"
    [ "$s2" != "$s1" ]
    _rec 0 review --tripped --repo "$TOP"
    _last_is "review run 2; tripped; rounds 2/3; subject $s2; head $(_head)"
    # A change to the path after it.
    printf 'n, changed\n' > "$SRC/n.txt"
    _commit "the path after it changed" src/n.txt
    [ "$(_src_sha)" != "$s2" ]
    _rec 3 review --tripped --repo "$TOP"
    _last_is "review run 3; tripped; rounds 3/3; subject $(_src_sha); head $(_head)"
  else
    echo "# tree subject: this host refused or altered the planted path that ends in a lone byte, so the incomplete-byte leg did not run" >&3
  fi

  # A record's path is the text after its FIRST tab: a source path that holds
  # a tab, then the devdoc's own prefix, is not under the devdoc. Planted the
  # same way, where git takes such a path.
  run _git -C "$TOP" update-index --add --cacheinfo "100644,$blob,src/t"$'\t'"devdoc/x"
  listing="$(git -C "$TOP" ls-files -z | od -An -b)"
  listing="${listing//$'\n'/}"
  if [ "$status" -eq 0 ] && [[ "$listing" == *" 164 011 144 145 166 144 157 143 057 170 000"* ]]; then
    _git -C "$TOP" commit -q -m "a path with a tab"
    _log
    _rec 0 review --tripped --repo "$TOP"
    _last_is "review run 1; tripped; rounds 1/3; subject $(_src_sha); head $(_head)"
    blob="$(printf 'three\n' | git -C "$TOP" hash-object -w --stdin)"
    _git -C "$TOP" update-index --cacheinfo "100644,$blob,src/t"$'\t'"devdoc/x"
    _git -C "$TOP" commit -q -m "its blob changed"
    _rec 0 review --tripped --repo "$TOP"
    _last_is "review run 2; tripped; rounds 2/3; subject $(_src_sha); head $(_head)"
  else
    echo "# tree subject: this host's git does not take a path that holds a tab, so that leg did not run" >&3
  fi
}

@test "tree subject: the devdoc is the parent of the directory <issue-dir> names, however it is spelled" {
  local s1 rc=0
  _repo
  # A devdoc file beside the issue: an <issue-dir> taken for the devdoc itself
  # would leave it in the hash.
  printf 'n\n' > "$DEVDOC/notes.txt"
  _commit "a devdoc file beside the issue" devdoc/notes.txt
  s1="$(_src_sha)"
  [ "$s1" != "$(_all_sha "$TOP")" ]
  _rec 0 review --tripped --repo "$TOP"
  _last_is "review run 1; tripped; rounds 1/3; subject $s1; head $(_head)"

  # The same directory as <dir>/., as a name relative to the devdoc, and as `.`.
  run --separate-stderr "$CR" "$D/." review record --tripped --repo "$TOP"
  [ "$status" -eq 4 ] || { echo "<dir>/.: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "review run 2; tripped; rounds 2/3; subject $s1; unchanged; head $(_head)"
  run --separate-stderr bash -c 'cd "$1" && "$2" Issue-7 review record --tripped --repo "$3"' _ "$DEVDOC" "$CR" "$TOP"
  [ "$status" -eq 4 ] || { echo "Issue-7: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "review run 3; tripped; rounds 3/3; subject $s1; unchanged; head $(_head)"
  run --separate-stderr bash -c 'cd "$1" && "$2" . review record --tripped --repo "$3"' _ "$D" "$CR" "$TOP"
  [ "$status" -eq 4 ] || { echo "dot: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "review run 4; tripped; rounds 4/3; subject $s1; unchanged; head $(_head)"
  # CDPATH names another place that holds an Issue-7: it is not consulted.
  mkdir -p "$BATS_TEST_TMPDIR/elsewhere/Issue-7"
  run --separate-stderr env CDPATH="$BATS_TEST_TMPDIR/elsewhere" bash -c 'cd "$1" && "$2" Issue-7 review record --tripped --repo "$3"' _ "$DEVDOC" "$CR" "$TOP"
  [ "$status" -eq 4 ] || { echo "CDPATH: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "review run 5; tripped; rounds 5/3; subject $s1; unchanged; head $(_head)"

  # An untracked symbolic link under src that names the issue's directory: the
  # link's parent is src, and the directory's parent is the devdoc.
  if ln -s "$D" "$SRC/current" 2>/dev/null && [ -L "$SRC/current" ] && [ -f "$SRC/current/checklist.md" ]; then
    run --separate-stderr "$CR" "$SRC/current" review record --tripped --repo "$TOP"
    [ "$status" -eq 4 ] || { echo "link: rc=$status out=$output err=$stderr" >&2; return 1; }
    _last_is "review run 6; tripped; rounds 6/3; subject $s1; unchanged; head $(_head)"
    # A source change is a change through the link too.
    printf 'changed\n' > "$SRC/b.txt"
    _commit "a source change" src/b.txt
    [ "$(_src_sha)" != "$s1" ]
    run --separate-stderr "$CR" "$SRC/current" review record --tripped --repo "$TOP"
    [ "$status" -eq 3 ] || { echo "link, changed: rc=$status out=$output err=$stderr" >&2; return 1; }
    _last_is "review run 7; tripped; rounds 7/3; subject $(_src_sha); head $(_head)"
    rm "$SRC/current"
  else
    rm -rf "$SRC/current"
    echo "# tree subject: this host made no symbolic link, so the linked issue directory leg did not run" >&3
  fi

  # The library: a devdoc that could not be named is cannot tell, never
  # nothing to remove.
  _rlib
  round_subject_tree "$TOP" "" || rc=$?
  _is 1 "$rc" "empty devdoc: status"
  _is no-tree "$ROUND_ERR_ID" "empty devdoc: id"
  _is "" "$ROUND_SUBJECT" "empty devdoc: subject"
}

@test "tree subject: an exported GIT_DIR, GIT_WORK_TREE, GIT_COMMON_DIR or GIT_CEILING_DIRECTORIES is not read" {
  local s1 o="$BATS_TEST_TMPDIR/other"
  _repo
  s1="$(_src_sha)"
  # Another repository, with another head and another tree.
  mkdir "$o"
  _git -C "$o" init -q -b main
  _git -C "$o" commit -q --allow-empty -m other
  [ "$(_head "$o")" != "$(_head)" ]
  run --separate-stderr env GIT_DIR="$o/.git" "$CR" "$D" review record --tripped --repo "$TOP"
  [ "$status" -eq 0 ] || { echo "GIT_DIR: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "review run 1; tripped; rounds 1/3; subject $s1; head $(_head)"
  run --separate-stderr env GIT_WORK_TREE="$o" "$CR" "$D" redmr record --tripped --repo "$TOP"
  [ "$status" -eq 0 ] || { echo "GIT_WORK_TREE: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "redmr run 1; tripped; rounds 1/3; subject $s1; head $(_head)"
  run --separate-stderr env GIT_COMMON_DIR="$o/.git" "$CR" "$D" review record --tripped --repo "$TOP"
  [ "$status" -eq 4 ] || { echo "GIT_COMMON_DIR: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "review run 2; tripped; rounds 2/3; subject $s1; unchanged; head $(_head)"
  # A ceiling at the root lets git find --repo and hides the devdoc's
  # repository from a call inside it: nothing would be removed.
  run --separate-stderr env GIT_CEILING_DIRECTORIES="$TOP" "$CR" "$D" redmr record --tripped --repo "$TOP"
  [ "$status" -eq 4 ] || { echo "GIT_CEILING_DIRECTORIES: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "redmr run 2; tripped; rounds 2/3; subject $s1; unchanged; head $(_head)"
}

@test "tree subject: the head and the subject are one commit's when another lands during the call" {
  local s1 h1 stub="$BATS_TEST_TMPDIR/git-stub"
  _repo
  s1="$(_src_sha)" h1="$(_head)"
  # A git that commits a staged source change before its first listing: after
  # the call has read HEAD, and before it lists the tree.
  printf 'changed\n' > "$SRC/b.txt"
  _git -C "$TOP" add -- src/b.txt
  printf '%s\n' '#!/usr/bin/env bash' 'for a; do' \
    '  if [ "$a" = ls-tree ] && [ ! -e "$0.done" ]; then' \
    '    : > "$0.done"' \
    '    git -c user.email=t@example.com -c user.name=Test -C "$STUB_TOP" commit -q -m "lands during the call"' \
    '  fi' 'done' 'exec git "$@"' > "$stub"
  chmod +x "$stub"
  STUB_TOP="$TOP" DEVAGENT_GIT="$stub" run --separate-stderr "$CR" "$D" review record --tripped --repo "$TOP"
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$(_head)" != "$h1" ]
  [ "$(_src_sha)" != "$s1" ]
  _last_is "review run 1; tripped; rounds 1/3; subject $s1; head $h1"
  # The next call reads the commit that landed.
  _rec 0 review --tripped --repo "$TOP"
  _last_is "review run 2; tripped; rounds 2/3; subject $(_src_sha); head $(_head)"

  # The same with nothing to remove: a repository of its own, which the
  # devdoc is not in.
  local o="$TOP/other"
  mkdir "$o"
  _git -C "$o" init -q -b main
  printf 'one\n' > "$o/a.txt"
  _commit_in "$o" first a.txt
  s1="$(_all_sha "$o")" h1="$(_head "$o")"
  printf 'changed\n' > "$o/a.txt"
  _git -C "$o" add -- a.txt
  rm "$stub.done"
  STUB_TOP="$o" DEVAGENT_GIT="$stub" run --separate-stderr "$CR" "$D" redmr record --tripped --repo "$o"
  [ "$status" -eq 0 ] || { echo "nothing to remove: rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$(_head "$o")" != "$h1" ]
  [ "$(_all_sha "$o")" != "$s1" ]
  _last_is "redmr run 1; tripped; rounds 1/3; subject $s1; head $h1"
}

@test "tree subject: a devdoc whose name is a pattern is removed by its name" {
  local want prefix
  _repo
  # d[e]v is the devdoc here. As a pattern it would name dev/ and not itself.
  mkdir -p "$TOP/d[e]v/Issue-7" "$TOP/dev"
  cp "$CK" "$TOP/d[e]v/Issue-7/checklist.md"
  printf 'source\n' > "$TOP/dev/x.txt"
  _commit "a devdoc whose name is a pattern" 'd[e]v' dev
  D="$TOP/d[e]v/Issue-7" CK="$TOP/d[e]v/Issue-7/checklist.md"
  # Git's own listing of every other top-level name: the first devdoc is
  # source now.
  want="$(git -C "$TOP" ls-tree -r -z --full-tree HEAD -- dev devdoc devdocs.txt src | sha256sum | cut -d' ' -f1)"
  [ "$want" != "$(_all_sha "$TOP")" ]
  # Git Bash hands its git a path that holds [ or ] as it stands, not as the
  # Windows path, and that git finds no directory there. On such a host the
  # script cannot tell where the devdoc is, and says so.
  if prefix="$(git -C "$TOP/d[e]v" rev-parse --show-prefix 2> /dev/null)"; then
    _is "d[e]v/" "$prefix" "the devdoc's prefix"
    _rec 0 review --tripped --repo "$TOP"
    _last_is "review run 1; tripped; rounds 1/3; subject $want; head $(_head)"
  else
    echo "# tree subject: this host's git is not handed a directory whose name is a pattern, so the script cannot tell and the removal leg did not run" >&3
    _cannot no-tree "$CR" review record --tripped --repo "$TOP"
  fi
}

@test "tree subject: a path that holds a backslash or ends in a blank is read as it stands" {
  local blob listing
  _repo
  # Planted in the index, as the incomplete byte is: src/b\x and src/e<space>.
  blob="$(printf 'one\n' | git -C "$TOP" hash-object -w --stdin)"
  run _git -C "$TOP" update-index --add --cacheinfo "100644,$blob,src/b\\x"
  [ "$status" -ne 0 ] || run _git -C "$TOP" update-index --add --cacheinfo "100644,$blob,src/e "
  listing="$(git -C "$TOP" ls-files -z | od -An -b)"
  listing="${listing//$'\n'/}"
  if [ "$status" -eq 0 ] && [[ "$listing" == *" 142 134 170 000"* && "$listing" == *" 145 040 000"* ]]; then
    _git -C "$TOP" commit -q -m "two planted paths"
    [ "$(_src_sha)" != "$(_all_sha "$TOP")" ]
    _rec 0 review --tripped --repo "$TOP"
    _last_is "review run 1; tripped; rounds 1/3; subject $(_src_sha); head $(_head)"
  else
    echo "# tree subject: this host's git does not take a path that holds a backslash or ends in a blank, so that leg did not run" >&3
  fi
}

@test "tree subject: an exported CDPATH does not keep the devdoc's records" {
  local s1 rc=0
  _repo
  s1="$(_src_sha)"
  [ "$s1" != "$(_all_sha "$TOP")" ]
  # Under a CDPATH with a `.` entry bash's cd prints the directory it chose
  # for a relative name, and git names the common directory of a main work
  # tree `.git`. Two lines where one path is read would compare unequal, and
  # nothing would be removed.
  run --separate-stderr env CDPATH=. "$CR" "$D" review record --tripped --repo "$TOP"
  [ "$status" -eq 0 ] || { echo "CDPATH=.: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "review run 1; tripped; rounds 1/3; subject $s1; head $(_head)"
  _commit "devdoc only" devdoc/Issue-7/checklist.md
  run --separate-stderr env CDPATH=. "$CR" "$D" review record --tripped --repo "$TOP"
  [ "$status" -eq 4 ] || { echo "CDPATH=., devdoc only: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "review run 2; tripped; rounds 2/3; subject $s1; unchanged; head $(_head)"
  # A bare relative --repo, named from its parent: the first cd is the one
  # that would print.
  run --separate-stderr env CDPATH=. bash -c 'cd "$1" && "$2" "$3" review record --tripped --repo "$4"' _ "$(dirname "$TOP")" "$CR" "$D" "$(basename "$TOP")"
  [ "$status" -eq 4 ] || { echo "CDPATH=., relative --repo: rc=$status out=$output err=$stderr" >&2; return 1; }
  _last_is "review run 3; tripped; rounds 3/3; subject $s1; unchanged; head $(_head)"
  # The library does not lean on its caller's CDPATH either.
  _rlib
  CDPATH=. round_subject_tree "$TOP" "$DEVDOC" || rc=$?
  _is "0 $s1" "$rc $ROUND_SUBJECT" "sourced, CDPATH set"
}

@test "library: round_subject_tree without active.sh returns 1 with id no-tree" {
  local l rc=0
  _repo
  for l in paths io round; do
    # shellcheck source=/dev/null
    source "$L/$l.sh"
  done
  run declare -F _active_common_root
  [ "$status" -eq 1 ]
  round_subject_tree "$TOP" "$DEVDOC" > "$BATS_TEST_TMPDIR/said" 2>&1 || rc=$?
  _is 1 "$rc" status
  _is no-tree "$ROUND_ERR_ID" id
  _is "" "$ROUND_SUBJECT" subject
  _is "" "$ROUND_HEAD" head
  # It is a check, not a call that fails: nothing is printed.
  [ ! -s "$BATS_TEST_TMPDIR/said" ]
  # Control: with active.sh the same call gives the subject and the head.
  # shellcheck source=/dev/null
  source "$L/active.sh"
  rc=0
  round_subject_tree "$TOP" "$DEVDOC" || rc=$?
  _is 0 "$rc" "control: status"
  _is "$(_src_sha)" "$ROUND_SUBJECT" "control: subject"
  _is "$(_head)" "$ROUND_HEAD" "control: head"
  _is "" "$ROUND_ERR_ID" "control: id"
}
