#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/grant.bats — #965: the grant action of an operator question's option
# (`[grant: <scope> +N]`) in scripts/lib/question-actions.sh: the check that
# binds a grant to the step and the subject of its question, the perform that
# writes the one grant line under the checklist's `## Log`, and the reader
# every cap counts grants through (question_grant_total). A grant is counted
# through that reader here too, never through a regex of this file's own.
# The end-to-end legs run the grant through scripts/hold.sh and
# scripts/answer.sh: the tag is checked when the question is asked and again
# when it is answered, only the operator's answer writes the line, and an
# answer that is interrupted and run again writes it once.
# A capture's grant (`crrf`) is one line of the capture's own grants.log,
# counted through the same reader; its end-to-end legs are in
# tests/answer-capture.bats.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/capture-fixture'   # _cap

setup() {
  setup_tmp_devagent_home
  _toy
  _lib   # paths, io, config, checklist, question-actions: no log.sh
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"
Q1='grant: improve +3 (question 01)'

# _gq <value>: _q's question at $BATS_TEST_TMPDIR/q.md, option `a` tagged
# `[grant: <value>]`.
_gq() {
  _q "$BATS_TEST_TMPDIR/q.md"
  sed -i "s/^- \`a\` (recommended) /- \`a\` (recommended) [grant: $1] /" "$BATS_TEST_TMPDIR/q.md"
}

# _hold <rc> <step>: hold.sh, unattended, on the question at
# $BATS_TEST_TMPDIR/q.md; exits <rc>. A copy of tests/answer.bats's, which
# writes the file itself.
_hold() {
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step "$2" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq "$1" ] || { echo "hold rc=$status out=$output" >&2; return 1; }
}

# _answer <args...>: run answer.sh as the operator (marker unset).
_answer() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/answer.sh" "$@"; }

# _chk <want> <value> [<step> [<subject>]]: question_action_check grant
# returns <want>.
_chk() {
  local want="$1"
  shift
  run question_action_check grant "$@"
  [ "$status" -eq "$want" ] || { echo "grant check [$*]: want $want, got $status" >&2; return 1; }
}

# _grant [<NN> [<value> [<step>]]]: the perform, as a caller with no lock.
_grant() { question_action_perform grant "${2:-improve +3}" toy Issue-7 "${1:-01}" "${3:-improve}" issue; }

# _cgrant [<NN> [<value>]]: the same perform for the capture `idea` (_cap),
# at its crrf question.
_cgrant() { question_action_perform grant "${2:-crrf +3}" toy idea "${1:-01}" crrf capture; }

# _total <scope>: Issue-7's grants, through the library's reader.
_total() { question_grant_total "$D" "$1"; }

# _glines <text>: how many checklist lines hold the two blanks and <text>.
_glines() { grep -cF -- "  $1" "$CK" || true; }

# _drop <text>: delete the checklist lines that hold <text>.
_drop() {
  grep -vF -- "$1" "$CK" > "$BATS_TEST_TMPDIR/ck" || true
  cat "$BATS_TEST_TMPDIR/ck" > "$CK"
}

# _files: each file under the devdoc and the state dir with its checksum, the
# "nothing was written" witness of a library call. Not _snap: question_lock
# makes questions/, and only a script's EXIT trap removes it when empty.
_files() { find "$DEVDOC" "$DA_HOME/state" -type f -exec sha256sum {} + | sort; }

# ---- helpers of the end-to-end legs (hold.sh asks, answer.sh grants) ---------

R1="questions/01-improve.md"

# _asked [<step>]: an interactive hold.sh (exit 3) wrote an open record for the
# question at $BATS_TEST_TMPDIR/q.md. Sets REC. A copy of tests/answer.bats's,
# which writes the file itself.
_asked() {
  run env -u DEVAGENT_UNATTENDED "$S/hold.sh" toy Issue-7 --step "${1:-improve}" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ] || { echo "ask rc=$status out=$output" >&2; return 1; }
  REC="$output"
  [ -f "$REC" ]
}

# _refused <id> [<script>]: the last run exited 2 with the refusal <id> of
# <script>.sh (answer when left out) first on stderr.
_refused() {
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == "${2:-answer}.sh: refused ($1): "* ]] || { echo "want $1, err=$stderr" >&2; return 1; }
}

# _reset: a fresh toy devdoc and state dir.
_reset() {
  rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
  _toy
}

# _mv_shim <dest-suffix>: a PATH dir whose mv fails for a destination ending
# in <dest-suffix> and runs the real mv otherwise. Sets SHIM. A copy of
# tests/answer.bats's.
_mv_shim() {
  local real
  real="$(command -v mv)"
  SHIM="$BATS_TEST_TMPDIR/shim"
  mkdir -p "$SHIM"
  cat > "$SHIM/mv" <<SH
#!/usr/bin/env bash
for last; do :; done
case "\$last" in *"$1") exit 1 ;; esac
exec "$real" "\$@"
SH
  chmod +x "$SHIM/mv"
}

# _gends <text>: how many checklist lines end in the two blanks and <text>.
_gends() {
  local l n=0
  while IFS= read -r l; do
    [[ "$l" != *"  $1" ]] || n=$((n + 1))
  done < "$CK"
  printf '%s\n' "$n"
}

# _actions <file>: how many lines of <file> start with the `Action:` label. The
# library reads the first one's value (question_answer_value) and counts none.
_actions() { grep -c '^Action:' "$1" || true; }

# ---- the check -------------------------------------------------------------

@test "check: each scope is accepted only on its own question" {
  # The whole table: <value>|<step>|<subject>.
  local -a table=("improve +3|improve|issue" "review +1|review|issue" "redmr +9|redmr|issue"
    "split +1|scope|issue" "crrf +3|crrf|capture")
  local row v step subject n=0
  for row in "${table[@]}"; do
    IFS='|' read -r v step subject <<< "$row"
    _chk 0 "$v" "$step" "$subject"
    # Fail closed: with the step, the subject or both left out it is refused.
    _chk 1 "$v"
    _chk 1 "$v" "$step"
    _chk 1 "$v" "" "$subject"
    n=$((n + 1))
  done
  [ "$n" -eq 5 ]
  # A scope that is none of the five.
  _chk 1 "prune +3" prune issue
  # A scope on another step's question.
  _chk 1 "review +3" improve issue
  _chk 1 "split +1" improve issue
  _chk 1 "split +1" split issue
  # crrf belongs to a capture's crrf question, and nothing else does.
  _chk 1 "crrf +3" improve issue
  _chk 1 "crrf +3" crrf issue
  _chk 1 "crrf +3" premise capture
  _chk 1 "improve +3" improve capture
  _chk 1 "improve +3" improve project
  # N is one digit, 1 to 9, after a plus sign; nothing comes before or after.
  _chk 1 "improve +0" improve issue
  _chk 1 "improve +10" improve issue
  _chk 1 "improve 3" improve issue
  _chk 1 "improve +3 x" improve issue
  _chk 1 " improve +3" improve issue
  _chk 1 "improve +3 " improve issue
  _chk 1 "improve  +3" improve issue
  _chk 1 "" improve issue
  run question_action_check nosuchtag "improve +3" improve issue
  [ "$status" -eq 2 ]
}

@test "check: a question file's grant is checked at the step and the subject it is asked at" {
  _gq "improve +3"
  run question_validate "$BATS_TEST_TMPDIR/q.md" improve issue
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  # No step and no subject: refused, never passed unchecked.
  run question_validate "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 2 ]
  [ "$output" = tag-check ]
  run question_validate "$BATS_TEST_TMPDIR/q.md" review issue
  [ "$status" -eq 2 ]
  [ "$output" = tag-check ]
  run question_validate "$BATS_TEST_TMPDIR/q.md" improve capture
  [ "$status" -eq 2 ]
  [ "$output" = tag-check ]
  # The renderer checks it too, at its own step.
  run question_render "$BATS_TEST_TMPDIR/q.md" toy Issue-7 review 15 r "4 scope" 01 2026-11-20T10:31:00-05:00
  [ "$status" -eq 2 ]
  [ "$output" = tag-check ]
  question_render "$BATS_TEST_TMPDIR/q.md" toy Issue-7 improve 5 r "4 scope" 01 2026-11-20T10:31:00-05:00 > "$BATS_TEST_TMPDIR/r.md"
  grep -qxF -- '- `a` (recommended) [grant: improve +3] Run round 4.' "$BATS_TEST_TMPDIR/r.md"
}

# ---- the reader ------------------------------------------------------------

@test "total: only whole grant lines of the Log section count" {
  # Written with printf, the CR lines too: Git Bash's sed and grep can drop a CR.
  {
    printf '%s\n' '- [~]  5. improve' ''
    printf '%s\n' '- 2026-11-09 10:00  grant: improve +3 (question 09)'    # above ## Log
    printf '%s\n' '' '## Log'
    printf '%s\n' '- 2026-11-09 10:01  grant: improve +3 (question 01)'
    printf '%s\n' '- 2026-11-09 10:02  grant: improve +2'
    printf '%s\r\n' '- 2026-11-09 10:03  grant: improve +1 (question 04)'
    printf '%s\n' '- 2026-11-09 10:04  grant: review +5 (question 02)'
    printf '%s\n' '- 2026-11-09 10:05  improve: noted grant: improve +3'
    # Not whole grant lines: more text, a leading blank, an N out of range.
    printf '%s\n' '- 2026-11-09 10:06  grant: improve +3 (question 05) and more'
    printf '%s\n' ' - 2026-11-09 10:07  grant: improve +3 (question 06)'
    printf '%s\n' '- 2026-11-09 10:08  grant: improve +0 (question 07)'
    printf '%s\n' '- 2026-11-09 10:09  grant: improve +10'
    # A CR ends no line: this is one line, under the step name improve.
    printf '%s\r%s\n' '- 2026-11-09 10:10  improve: x' '- 2026-11-09 10:11  grant: improve +3'
    # One trailing CR is allowed, and no other.
    printf '%s\r\r\n' '- 2026-11-09 10:12  grant: improve +3 (question 10)'
    printf '%s\r%s\n' '- 2026-11-09 10:13  grant: improve +3' ' (question 11)'
    printf '%s\n' '' '## Revision 2' ''
    printf '%s\n' '- 2026-11-09 10:14  grant: improve +3 (question 08)'    # under a later heading
  } > "$CK"
  [ "$(_total improve)" = 6 ]
  [ "$(_total review)" = 5 ]
  [ "$(_total split)" = 0 ]
  [ "$(_total redmr)" = 0 ]
  # A scope the checklist reader does not know: 2, and nothing printed.
  run question_grant_total "$D" prune
  [ "$status" -eq 2 ]
  [ "$output" = "" ]
  # No checklist, and no directory: nothing was granted.
  rm "$CK"
  run question_grant_total "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = 0 ]
  run question_grant_total "$DEVDOC/Issue-9" improve
  [ "$status" -eq 0 ]
  [ "$output" = 0 ]
}

@test "total: the whole Log counts, whatever revision is active" {
  # Grants are the operator's decisions and outlive a revision: the Log has no
  # revision boundary, so a line written during revision 1 still counts.
  cat > "$CK" <<'EOF'
Active revision: 2

## Revision 1

- [x]  5. improve

## Log
- 2026-11-09 10:01  grant: improve +3 (question 01)
- 2026-11-10 09:00  revise: revision 2 started
- 2026-11-10 10:01  grant: improve +2 (question 03)

## Revision 2

- [~]  5. improve
EOF
  [ "$(_total improve)" = 5 ]
}

@test "total: a checklist that is there and cannot be read returns 1 and prints nothing" {
  printf '%s\n' "- 2026-11-09 10:01  $Q1" >> "$CK"
  [ "$(_total improve)" = 3 ]
  # A directory in its place: the portable case (chmod denies nothing on NTFS).
  mv "$CK" "$BATS_TEST_TMPDIR/ck.md"
  mkdir "$CK"
  run question_grant_total "$D" improve
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  rmdir "$CK"
  mv "$BATS_TEST_TMPDIR/ck.md" "$CK"
  chmod 000 "$CK"
  if [ -r "$CK" ]; then
    chmod 644 "$CK"
    skip "mode 000 denies nothing here (Git Bash, or root)"
  fi
  run question_grant_total "$D" improve
  chmod 644 "$CK"
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

@test "total: grants.log counts only whole grant lines" {
  _cap
  local g="$CAP/grants.log"
  # No file: nothing was granted.
  run question_grant_total "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = 0 ]
  # Written with printf, the CR lines too: Git Bash's sed and grep can drop a CR.
  {
    printf '%s\n' 'grant: crrf +3 (question 01)'
    printf '%s\n' 'grant: crrf +2'
    printf '%s\r\n' 'grant: crrf +1 (question 02)'
    printf '%s\n' 'noted grant: crrf +3'
    printf '%s\n' 'grant: crrf +0'
    # The scope of an issue's loop is never a capture's grant.
    printf '%s\n' 'grant: improve +3 (question 01)'
    # Not whole grant lines: more text, a leading blank, an N out of range,
    # the checklist's form, a second CR.
    printf '%s\n' 'grant: crrf +3 (question 03) and more'
    printf '%s\n' ' grant: crrf +3 (question 04)'
    printf '%s\n' 'grant: crrf +10'
    printf '%s\n' '- 2026-11-09 10:01  grant: crrf +3 (question 05)'
    printf '%s\r\r\n' 'grant: crrf +3 (question 06)'
    # A CR ends no line: this is one line, and no grant.
    printf '%s\r%s\n' 'noted' 'grant: crrf +3 (question 07)'
  } > "$g"
  [ "$(question_grant_total "$CAP" crrf)" = 6 ]
  # Each scope has one home: an issue's scopes are read from a checklist, and
  # crrf from a grants.log, whatever the other file holds.
  [ "$(question_grant_total "$CAP" improve)" = 0 ]
  printf '%s\n' '- 2026-11-09 10:01  grant: crrf +3 (question 01)' >> "$CK"
  [ "$(_total crrf)" = 0 ]
  # A grants.log that is there and cannot be read: 1, and nothing printed. A
  # directory in its place is the portable case (chmod denies nothing on NTFS).
  mv "$g" "$BATS_TEST_TMPDIR/grants.was"
  mkdir "$g"
  run question_grant_total "$CAP" crrf
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  rmdir "$g"
  mv "$BATS_TEST_TMPDIR/grants.was" "$g"
  chmod 000 "$g"
  if [ -r "$g" ]; then
    chmod 644 "$g"
    skip "mode 000 denies nothing here (Git Bash, or root)"
  fi
  run question_grant_total "$CAP" crrf
  chmod 644 "$g"
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

# ---- the perform -----------------------------------------------------------

@test "perform: one line under the step name grant, none when the question has one" {
  # The fixture's libraries leave log.sh out: the perform sources it itself.
  ! declare -F log_append > /dev/null || false
  _grant 01
  [ -e "$D/questions/.performed-01-grant" ]
  [ ! -e "$D/questions/.lock" ]
  [[ "$(tail -n 1 "$CK")" == *"  $Q1" ]]
  # The line and no marker: the perform finds its line and writes no second.
  rm "$D/questions/.performed-01-grant"
  _grant 01
  [ "$(_glines "$Q1")" -eq 1 ]
  [ "$(_total improve)" = 3 ]
  [ -e "$D/questions/.performed-01-grant" ]
  # The line and the marker: the same.
  _grant 01
  [ "$(_glines "$Q1")" -eq 1 ]
  [ "$(_total improve)" = 3 ]
  # One question grants once, whatever the scope of a second try.
  rm "$D/questions/.performed-01-grant"
  _grant 01 "review +2" review
  [ "$(_total review)" = 0 ]
  [ "$(_total improve)" = 3 ]
  # A second question's grant adds to the total.
  _grant 02
  [ "$(_glines 'grant: improve +3 (question 02)')" -eq 1 ]
  [ "$(_total improve)" = 6 ]
  [ ! -e "$D/questions/.lock" ]
}

@test "perform: a grant the check refuses, or one with no step, writes nothing" {
  local before
  mkdir -p "$D/questions"
  before="$(_snap)"
  run question_action_perform grant "improve +3" toy Issue-7 01
  [ "$status" -eq 1 ]
  run question_action_perform grant "improve +3" toy Issue-7 01 improve
  [ "$status" -eq 1 ]
  run question_action_perform grant "review +3" toy Issue-7 01 improve issue
  [ "$status" -eq 1 ]
  run question_action_perform grant "improve +10" toy Issue-7 01 improve issue
  [ "$status" -eq 1 ]
  # A slug that names no capture has no directory to perform in.
  run question_action_perform grant "crrf +3" toy idea 01 crrf capture
  [ "$status" -eq 1 ]
  [ "$(_snap)" = "$before" ]
  [ "$(_total improve)" = 0 ]
  # A capture that is there: its grant is crrf's, at the crrf question.
  _cap
  mkdir -p "$CAP/questions"
  before="$(_snap)"
  run question_action_perform grant "crrf +3" toy idea 01 premise capture
  [ "$status" -eq 1 ]
  run question_action_perform grant "improve +3" toy idea 01 improve capture
  [ "$status" -eq 1 ]
  run question_action_perform grant "crrf +10" toy idea 01 crrf capture
  [ "$status" -eq 1 ]
  run question_action_perform grant "crrf +3" toy idea 01 "" capture
  [ "$status" -eq 1 ]
  [ "$(_snap)" = "$before" ]
  [ "$(question_grant_total "$CAP" crrf)" = 0 ]
}

@test "perform: a crrf grant is one line of the capture's grants.log, none when the question has one" {
  _cap
  local g="$CAP/grants.log" ck
  ck="$(sha256sum < "$CK")"
  _cgrant 01
  [ "$(cat "$g")" = "grant: crrf +3 (question 01)" ]
  [ "$(question_grant_total "$CAP" crrf)" = 3 ]
  [ -e "$CAP/questions/.performed-01-grant" ]
  [ ! -e "$CAP/questions/.lock" ]
  # The line and no marker: the perform finds its line and writes no second.
  rm "$CAP/questions/.performed-01-grant"
  _cgrant 01
  [ "$(cat "$g")" = "grant: crrf +3 (question 01)" ]
  [ -e "$CAP/questions/.performed-01-grant" ]
  # The line and the marker: the same.
  _cgrant 01
  [ "$(cat "$g")" = "grant: crrf +3 (question 01)" ]
  # The marker and no line: the line is written back, once.
  : > "$g"
  _cgrant 01
  [ "$(cat "$g")" = "grant: crrf +3 (question 01)" ]
  _cgrant 01
  [ "$(cat "$g")" = "grant: crrf +3 (question 01)" ]
  # One question grants once, whatever the N of a second try.
  rm "$CAP/questions/.performed-01-grant"
  _cgrant 01 "crrf +5"
  [ "$(question_grant_total "$CAP" crrf)" = 3 ]
  # A second question's grant adds to the total.
  _cgrant 02 "crrf +2"
  [ "$(cat "$g")" = "grant: crrf +3 (question 01)"$'\n'"grant: crrf +2 (question 02)" ]
  [ "$(question_grant_total "$CAP" crrf)" = 5 ]
  # A file that does not end in a newline gets one before the line.
  printf '%s' 'grant: crrf +1 (question 07)' > "$g"
  _cgrant 08
  [ "$(cat "$g")" = "grant: crrf +1 (question 07)"$'\n'"grant: crrf +3 (question 08)" ]
  [ "$(tail -c 1 "$g" | od -An -c | tr -d ' ')" = '\n' ]
  # A grant line that names no question is not this question's.
  printf '%s\n' 'grant: crrf +2' > "$g"
  _cgrant 09
  [ "$(question_grant_total "$CAP" crrf)" = 5 ]
  # A line that ends in a CR is this question's grant all the same.
  printf '%s\r\n' 'grant: crrf +3 (question 10)' > "$g"
  _cgrant 10
  [ "$(question_grant_total "$CAP" crrf)" = 3 ]
  # A grants.log holds crrf grants alone: a line of an issue's scope that
  # names the question is no grant of it.
  printf '%s\n' 'grant: improve +3 (question 11)' > "$g"
  _cgrant 11
  [ "$(sed -n 2p "$g")" = "grant: crrf +3 (question 11)" ]
  [ "$(question_grant_total "$CAP" crrf)" = 3 ]
  # Nothing of an issue is written: no checklist line, no marker.
  [ "$(sha256sum < "$CK")" = "$ck" ]
  [ ! -e "$D/questions" ]
  [ ! -e "$CAP/questions/.lock" ]
}

@test "perform: a grants.log it cannot read or write returns 1, leaves no lock and grants nothing" {
  _cap
  local g="$CAP/grants.log"
  # A directory in the file's place: "cannot tell" is never "not granted yet".
  mkdir "$g"
  run question_action_perform grant "crrf +3" toy idea 01 crrf capture
  [ "$status" -eq 1 ]
  [ "$output" = "grant: cannot read $g; nothing was granted" ]
  [ ! -e "$CAP/questions/.lock" ]
  [ ! -e "$CAP/questions/.performed-01-grant" ]
  [ -d "$g" ]
  rmdir "$g"
  # A file it can read and cannot append to.
  printf '%s\n' 'grant: crrf +1 (question 07)' > "$g"
  chmod 444 "$g"
  if [ -w "$g" ]; then
    chmod 644 "$g"
    skip "mode 444 denies nothing here (Git Bash, or root)"
  fi
  run question_action_perform grant "crrf +3" toy idea 01 crrf capture
  chmod 644 "$g"
  [ "$status" -eq 1 ]
  [ "$output" = "grant: cannot write $g; nothing was granted" ]
  [ "$(cat "$g")" = "grant: crrf +1 (question 07)" ]
  [ ! -e "$CAP/questions/.lock" ]
  [ ! -e "$CAP/questions/.performed-01-grant" ]
}

@test "perform: a missing ## Log returns 1, leaves no lock and writes nothing" {
  local before rc=0
  printf '%s\n' '- [~]  5. improve' > "$CK"
  before="$(_files)"
  # Called bare: a perform that exits would end this test's shell, lock in place.
  question_action_perform grant "improve +3" toy Issue-7 01 improve issue 2> "$BATS_TEST_TMPDIR/err" || rc=$?
  [ "$rc" -eq 1 ]
  [ ! -e "$D/questions/.lock" ]
  [ ! -e "$D/questions/.performed-01-grant" ]
  [ "$(_files)" = "$before" ]
  grep -qF "'## Log' section missing" "$BATS_TEST_TMPDIR/err"
  # The same for a caller that holds the lock: it is still that caller's.
  question_lock "$D"
  rc=0
  question_action_perform_held grant "improve +3" toy Issue-7 01 improve issue 2> /dev/null || rc=$?
  [ "$rc" -eq 1 ]
  [ "$(cat "$D/questions/.lock")" = "$_QUESTION_LOCK_PID" ]
  question_unlock
  [ ! -e "$D/questions/.performed-01-grant" ]
  [ "$(_files)" = "$before" ]
  # And for no checklist at all.
  rm "$CK"
  before="$(_files)"
  rc=0
  question_action_perform grant "improve +3" toy Issue-7 01 improve issue 2> "$BATS_TEST_TMPDIR/err" || rc=$?
  [ "$rc" -eq 1 ]
  [ ! -e "$D/questions/.lock" ]
  [ "$(_files)" = "$before" ]
  grep -qF "no checklist at $CK" "$BATS_TEST_TMPDIR/err"
}

@test "perform: a checklist it cannot read returns 1 and grants nothing" {
  # A directory in the checklist's place: "cannot tell" is never "not granted yet".
  rm "$CK"
  mkdir "$CK"
  run question_action_perform grant "improve +3" toy Issue-7 01 improve issue
  [ "$status" -eq 1 ]
  [ "$output" = "grant: cannot read $CK; nothing was granted" ]
  [ ! -e "$D/questions/.lock" ]
  [ ! -e "$D/questions/.performed-01-grant" ]
  [ -d "$CK" ]
}

@test "perform: a grant line lost after the marker is written once on re-run" {
  # The library. The marker stays and the line goes, as when another writer of
  # checklist.md replaced the file from an older read.
  _grant 01
  _drop "$Q1"
  [ -e "$D/questions/.performed-01-grant" ]
  [ "$(_total improve)" = 0 ]
  _grant 01
  [ "$(_glines "$Q1")" -eq 1 ]
  [ "$(_total improve)" = 3 ]
  _grant 01
  [ "$(_glines "$Q1")" -eq 1 ]
  # A marker never lets a value through that the check refuses.
  _drop "$Q1"
  run question_action_perform grant "improve +10" toy Issue-7 01 improve issue
  [ "$status" -eq 1 ]
  [ "$(_total improve)" = 0 ]

  # The answer. Question 01 is held, its grant was performed and the answer
  # stopped there (the marker, no Action:); the line is then lost, and the
  # answer is run again.
  rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
  _toy
  _gq "improve +3"
  _hold 0 improve
  _grant 01
  _drop "$Q1"
  [ -e "$D/questions/.performed-01-grant" ]
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_glines "$Q1")" -eq 1 ]
  [ "$(_total improve)" = 3 ]
  [ "$(grep -c '^Action:      grant improve +3 done ' "$D/questions/01-improve.md")" -eq 1 ]
}

# ---- the callers -----------------------------------------------------------

@test "callers: hold.sh and answer.sh give the grant its question's step and subject" {
  # An interactive ask (the question file is validated), the hold that takes
  # the open record over (its body is validated again), then the answer (the
  # option's check, and the perform under the answer's lock).
  _gq "improve +3"
  run env -u DEVAGENT_UNATTENDED "$S/hold.sh" toy Issue-7 --step improve --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ] || { echo "ask rc=$status out=$output" >&2; return 1; }
  [ -f "$D/questions/01-improve.md" ]
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step improve --no-ask
  [ "$status" -eq 0 ] || { echo "hold rc=$status out=$output" >&2; return 1; }
  [ -f "$D/STUCK" ]
  [ "$(_total improve)" = 0 ]
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_glines "$Q1")" -eq 1 ]
  [ "$(_total improve)" = 3 ]
  [ -e "$D/questions/.performed-01-grant" ]
}

# ---- end to end: hold.sh asks, answer.sh grants (Task 5) --------------------

@test "grants: choosing a tagged option writes one grant line for improve, and for split on a scope question" {
  local rec="$D/$R1"
  _gq "improve +3"
  _hold 0 improve
  [ "$(_total improve)" = 0 ]
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_gends "$Q1")" -eq 1 ]
  [ "$(_glines "$Q1")" -eq 1 ]
  [ "$(_total improve)" = 3 ]
  [ "$(_total split)" = 0 ]
  [[ "$(question_answer_value "$rec" Action)" == "grant improve +3 done "* ]]
  [ "$(_actions "$rec")" -eq 1 ]
  [ "$(question_state "$rec")" = "done" ]
  # A scope question: the row scope in progress, and the scope `split`.
  _reset
  sed -i -e 's/^- \[x\]  4\. scope$/- [~]  4. scope/' -e 's/^- \[~\]  5\. improve$/- [ ]  5. improve/' "$CK"
  grep -q '^- \[~\]  4\. scope$' "$CK"
  _gq "split +1"
  _hold 0 scope
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_gends 'grant: split +1 (question 01)')" -eq 1 ]
  [ "$(_total split)" = 1 ]
  [ "$(_total improve)" = 0 ]
  [[ "$(question_answer_value "$D/questions/01-scope.md" Action)" == "grant split +1 done "* ]]
}

@test "grants: an option without the tag grants nothing" {
  local rec="$D/$R1"
  _gq "improve +3"
  _hold 0 improve
  _answer toy Issue-7 01 b
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(question_state "$rec")" = "done" ]
  [ "$(question_answer_value "$rec" Option)" = b ]
  [ "$(_total improve)" = 0 ]
  [ "$(_glines 'grant: ')" -eq 0 ]
  [ -z "$(question_answer_value "$rec" Action)" ]
  [ "$(_actions "$rec")" -eq 0 ]
  [ ! -e "$D/questions/.performed-01-grant" ]
}

@test "grants: an answer interrupted after the grant and re-run grants once" {
  local rec="$D/$R1"
  # (i) Stopped after the grant line and before its marker (the perform, then
  # the marker removed): the answer finds the line and writes no second.
  _gq "improve +3"
  _hold 0 improve
  _grant 01
  rm "$D/questions/.performed-01-grant"
  [ "$(_total improve)" = 3 ]
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_total improve)" = 3 ]
  [ "$(_glines "$Q1")" -eq 1 ]
  [ "$(_actions "$rec")" -eq 1 ]
  # (ii) Stopped after the marker and before Action: (the perform alone).
  _reset
  _gq "improve +3"
  _hold 0 improve
  _grant 01
  [ -e "$D/questions/.performed-01-grant" ]
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_total improve)" = 3 ]
  [ "$(_glines "$Q1")" -eq 1 ]
  [ "$(_actions "$rec")" -eq 1 ]
  # (iii) Stopped at the move, after the grant and its Action: (exit 5);
  # --finish completes the answer and grants nothing more.
  _reset
  _gq "improve +3"
  _hold 0 improve
  _mv_shim "/$R1"
  PATH="$SHIM:$PATH" _answer toy Issue-7 01 a
  [ "$status" -eq 5 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -f "$D/STUCK" ]
  [ ! -e "$rec" ]
  [ "$(_total improve)" = 3 ]
  [ "$(_actions "$D/STUCK")" -eq 1 ]
  _answer toy Issue-7 01 --finish
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$D/STUCK" ]
  [ "$(question_state "$rec")" = "done" ]
  [ "$(_total improve)" = 3 ]
  [ "$(_glines "$Q1")" -eq 1 ]
  [ "$(_actions "$rec")" -eq 1 ]
  # The finished answer, given again, changes nothing.
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_total improve)" = 3 ]
  [ "$(_actions "$rec")" -eq 1 ]
}

@test "validation: hold.sh refuses each bad grant tag with tag-check, in both modes, and writes nothing" {
  # <value>|<step>: a scope that is none of the five, at the step of its own
  # name; three scopes on another step's question; an N of 0 and one of 10.
  local -a table=("prune +3|prune" "review +3|improve" "split +1|improve" "crrf +3|improve"
    "improve +0|improve" "improve +10|improve")
  local before row v step m n=0
  before="$(_snap)"
  for row in "${table[@]}"; do
    IFS='|' read -r v step <<< "$row"
    _gq "$v"
    grep -qF -- "[grant: $v]" "$BATS_TEST_TMPDIR/q.md"
    # The hold (the marker set), then the ask (unset).
    for m in 1 ""; do
      DEVAGENT_UNATTENDED="$m" run --separate-stderr "$S/hold.sh" toy Issue-7 --step "$step" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
      _refused tag-check hold || { echo "value=$v step=$step marker=$m" >&2; return 1; }
      [ -z "$output" ]
      [ "$(_snap)" = "$before" ]
      n=$((n + 1))
    done
    # A notify-only question's tag is checked the same.
    DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy Issue-7 --notify-only --step "$step" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
    _refused tag-check hold || { echo "notify-only value=$v step=$step" >&2; return 1; }
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ]
  done
  [ "$n" -eq 12 ]
  [ "$(_total improve)" = 0 ]
  # The value alone refused them: a good one is asked, in each of the three.
  _gq "improve +3"
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy Issue-7 --notify-only --step improve --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 0 ] || { echo "notify-only rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/$R1" ]
  _asked improve
  [ "$REC" = "$D/questions/02-improve.md" ]
  _hold 0 improve
  [ "$(_total improve)" = 0 ]
}

@test "validation: answer.sh refuses a grant edited after it was asked" {
  local before v n=0
  _gq "improve +3"
  _asked improve
  [ "$REC" = "$D/$R1" ]
  for v in "improve +99" "review +3"; do
    sed -i "s/\[grant: [^]]*\]/[grant: $v]/" "$REC"
    grep -qF -- "[grant: $v]" "$REC"
    before="$(_snap)"
    _answer toy Issue-7 01 a --in-session
    _refused tag-check
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ]
    [ "$(_total improve)" = 0 ]
    [ "$(_total review)" = 0 ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

@test "only the operator (HEAD): an answer that would grant is refused with the marker set" {
  # Mutant: answer.sh's `if devagent_unattended; then _refuse unattended; fi`
  # dropped: the launcher's own session then grants itself the rounds.
  local before
  _gq "improve +3"
  _hold 0 improve
  before="$(_snap)"
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/answer.sh" toy Issue-7 01 a
  _refused unattended
  [ -z "$output" ]
  [ "$(_total improve)" = 0 ]
  [ "$(_snap)" = "$before" ]
  # --in-session does not lift it.
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/answer.sh" toy Issue-7 01 a --in-session
  _refused unattended
  [ "$(_total improve)" = 0 ]
  [ "$(_snap)" = "$before" ]
}

@test "in session: a grant chosen in the session is written once, By: in session" {
  _gq "improve +3"
  _asked improve
  _answer toy Issue-7 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $REC" ]
  [ "$(_total improve)" = 3 ]
  [ "$(_gends "$Q1")" -eq 1 ]
  grep -qxF 'By:          in session' "$REC"
  [ "$(question_answer_value "$REC" By)" = "in session" ]
  [[ "$(question_answer_value "$REC" Action)" == "grant improve +3 done "* ]]
  # The same answer again: nothing more is granted.
  _answer toy Issue-7 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_total improve)" = 3 ]
  [ "$(_glines "$Q1")" -eq 1 ]
}
