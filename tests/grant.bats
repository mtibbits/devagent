#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/grant.bats — #965: the grant action of an operator question's option
# (`[grant: <scope> +N]`) in scripts/lib/question-actions.sh: the check that
# binds a grant to the step and the subject of its question, the perform that
# writes the one grant line under the checklist's `## Log`, and the reader
# every cap counts grants through (question_grant_total). A grant is counted
# through that reader here too, never through a regex of this file's own.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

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
  # A capture has no directory to perform in yet.
  run question_action_perform grant "crrf +3" toy idea 01 crrf capture
  [ "$status" -eq 1 ]
  [ "$(_snap)" = "$before" ]
  [ "$(_total improve)" = 0 ]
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
