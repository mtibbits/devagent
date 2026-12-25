#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/lib_question.bats — #962: the STUCK kind reader (stuck_kind in
# scripts/lib/checklist.sh) and the question library
# (scripts/lib/question-actions.sh): grammar, renderer, number, open-record
# finder, lock, no-clobber publish and the option-tag registry.
# #965 adds the capture form of a record (the step of `Step: - <name> r<N>`,
# the capture answer line), the resolver of a capture's directory
# (question_capture_dir) and the capture report (question_report_capture).
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'   # _q and _lib
load 'lib/capture-fixture'   # _cap and _cq

setup() {
  setup_tmp_devagent_home
  _lib
  D="$BATS_TEST_TMPDIR/Issue-7"
  mkdir -p "$D"
  printf '[project.toy]\ndevdoc_dir = "%s"\n' "$BATS_TEST_TMPDIR" > "$DA_HOME/config.toml"
}

# _render <file> [NN]: the fixture's render arguments.
_render() {
  question_render "$1" toy Issue-7 improve 5 "improve: 14 bugs after round 3 of 3" "4 scope" "${2:-03}" 2026-11-20T10:31:00-05:00
}

# _libs: a `source` line for the same libraries _lib loads, for a child bash.
_libs() {
  local l sep=""
  for l in paths io config checklist question-actions; do
    printf '%ssource %q' "$sep" "$PLUGIN_ROOT/scripts/lib/$l.sh"
    sep="; "
  done
  printf '\n'
}
teardown() { teardown_tmp_devagent_home; }

# ---- stuck_kind (Task 1) ----

@test "kind: prints none when there is no STUCK" {
  run stuck_kind "$D"
  [ "$status" -eq 0 ]
  [ "$output" = none ]
}

@test "kind: a STUCK with no Kind line reads stuck" {
  "$PLUGIN_ROOT/scripts/checklist-init.sh" "$D"
  "$PLUGIN_ROOT/scripts/checklist-stuck.sh" "$D" "needs help" >/dev/null
  [ -f "$D/STUCK" ]
  run stuck_kind "$D"
  [ "$status" -eq 0 ]
  [ "$output" = stuck ]
}

@test "kind: question, watchdog and an unknown value print as written" {
  local n=0 k
  for k in question watchdog frobnicate; do
    printf 'Kind:        %s\nStep:        5 improve\n' "$k" > "$D/STUCK"
    run stuck_kind "$D"
    [ "$status" -eq 0 ]
    [ "$output" = "$k" ]
    n=$((n + 1))
  done
  [ "$n" -eq 3 ]
}

@test "kind: a Kind line after the first blank line or a heading is ignored" {
  printf 'Step:        5 improve\n\nKind:        question\n' > "$D/STUCK"
  run stuck_kind "$D"
  [ "$output" = stuck ]
  printf 'Step:        5 improve\n## Question\nKind:        question\n' > "$D/STUCK"
  run stuck_kind "$D"
  [ "$output" = stuck ]
}

@test "kind: a CRLF STUCK reads the same as LF" {
  printf 'Kind:        question\r\nStep:        5 improve\r\n' > "$D/STUCK"
  run stuck_kind "$D"
  [ "$status" -eq 0 ]
  [ "$output" = question ]
}

@test "kind: an empty Kind value and a STUCK that is a directory read stuck" {
  printf 'Kind:   \nStep:        5 improve\n' > "$D/STUCK"
  run stuck_kind "$D"
  [ "$status" -eq 0 ]
  [ "$output" = stuck ]
  rm -f "$D/STUCK"; mkdir "$D/STUCK"
  run stuck_kind "$D"
  [ "$status" -eq 0 ]
  [ "$output" = stuck ]
}

# ---- the question library (Task 3) ----

@test "question: a valid file renders the header, four sections and the answer block" {
  _q "$BATS_TEST_TMPDIR/q.md"
  run _render "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 0 ]
  [ "$output" = 'Kind:        question
Step:        5 improve
Reason:      improve: 14 bugs after round 3 of 3
Last good:   4 scope
Created:     2026-11-20T10:31:00-05:00

## Question

Proceed with round 4?

## Impediment

improve found 14 bugs after round 3 of 3.

## Options

- `a` (recommended) Run round 4.
- `b` Stop and prune.

## Evidence

analysis/2026-11-20-improve.md

## How to answer

/devagent:answer toy Issue-7 03 a
Other options: b' ]
}

@test "question: each malformed file is refused with its id" {
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/tests/fixtures/hold/test-tag.sh"
  local q="$BATS_TEST_TMPDIR/q.md" f="$BATS_TEST_TMPDIR/bad.md" n=0
  _q "$q"
  _case() { # <want-id>: validate $f and expect that refusal id
    run question_validate "$f"
    [ "$status" -eq 2 ] && [ "$output" = "$1" ] || { echo "row $((n + 1)) want $1 got rc=$status out=$output" >&2; return 1; }
    n=$((n + 1))
  }
  local sec
  for sec in Question Impediment Options Evidence; do
    awk -v s="## $sec" '/^## /{skip = ($0 == s)} !skip' "$q" > "$f"; _case section
  done
  sed '/^improve found/d' "$q" > "$f";                         _case section
  { cat "$q"; printf '\n## Answer\n\na\n'; } > "$f";           _case heading
  { printf 'preface\n'; cat "$q"; } > "$f";                    _case heading
  { cat "$q"; printf '\n## \n\nx\n'; } > "$f";                 _case heading
  sed '/^- `/d' "$q" > "$f";                                   _case option
  sed 's/^- `b` Stop/- b Stop/' "$q" > "$f";                   _case option
  sed 's/^- `b`/- `B`/' "$q" > "$f";                           _case option
  sed 's/^- `b`/- `-b`/' "$q" > "$f";                          _case option
  sed 's/^- `b`/- `a`/' "$q" > "$f";                           _case option-id
  sed 's/ (recommended)//' "$q" > "$f";                        _case recommended
  sed 's/^- `b`/- `b` (recommended)/' "$q" > "$f";             _case recommended
  sed 's/^- `b`/- `b` [nosuchtag: x]/' "$q" > "$f";            _case tag
  sed 's/^- `b`/- `b` [probe: no]/' "$q" > "$f";               _case tag-check
  # a malformed mark or tag is never prose (review I2)
  sed 's/^- `b` Stop and prune\.$/- `b` (recommended)/' "$q" > "$f";      _case option
  sed 's/^- `b` Stop and prune\.$/- `b` [nosuchtag: x]/' "$q" > "$f";     _case option
  sed 's/^- `b`/- `b` [nosuchtag: x] /' "$q" > "$f";                       _case option
  sed 's/^- `b`/- `b` [nosuchtag:x]/' "$q" > "$f";                         _case option
  sed 's/^- `b`/- `b` [NoSuch: x]/' "$q" > "$f";                           _case option
  [ "$n" -eq 22 ]
  sed 's/^- `b`/- `b` [probe: ok]/' "$q" > "$f"
  run question_validate "$f"
  [ "$status" -eq 0 ]
  run question_validate "$q"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "question: a CRLF file renders byte-identical to its LF twin" {
  _q "$BATS_TEST_TMPDIR/lf.md"
  # Built and checked without grep or sed: Git Bash's grep can strip CRs from
  # a text file before matching, so `grep $'\r'` missed them there (#962).
  local l
  while IFS= read -r l; do printf '%s\r\n' "$l"; done < "$BATS_TEST_TMPDIR/lf.md" > "$BATS_TEST_TMPDIR/crlf.md"
  [ "$(od -An -v -tx1 "$BATS_TEST_TMPDIR/crlf.md" | tr -s ' \n' '\n\n' | grep -c '^0d$')" -eq "$(wc -l < "$BATS_TEST_TMPDIR/lf.md")" ]
  run question_validate "$BATS_TEST_TMPDIR/crlf.md"
  [ "$status" -eq 0 ]
  _render "$BATS_TEST_TMPDIR/lf.md" > "$BATS_TEST_TMPDIR/a.out"
  _render "$BATS_TEST_TMPDIR/crlf.md" > "$BATS_TEST_TMPDIR/b.out"
  cmp "$BATS_TEST_TMPDIR/a.out" "$BATS_TEST_TMPDIR/b.out"
}

@test "question: the number, step, reason and body read back from a rendered file" {
  _q "$BATS_TEST_TMPDIR/q.md"
  _render "$BATS_TEST_TMPDIR/q.md" > "$D/STUCK"
  [ "$(question_number "$D/STUCK")" = 03 ]
  [ "$(question_answer_line "$D/STUCK")" = "/devagent:answer toy Issue-7 03 a" ]
  [ "$(question_step "$D/STUCK")" = improve ]
  [ "$(question_reason "$D/STUCK")" = "improve: 14 bugs after round 3 of 3" ]
  question_body "$D/STUCK" > "$BATS_TEST_TMPDIR/body.md"
  cmp "$BATS_TEST_TMPDIR/body.md" "$BATS_TEST_TMPDIR/q.md"
  run question_answered "$D/STUCK"
  [ "$status" -eq 1 ]
  _render "$BATS_TEST_TMPDIR/body.md" > "$BATS_TEST_TMPDIR/again"
  cmp "$BATS_TEST_TMPDIR/again" "$D/STUCK"
  printf '\n## Answer\n\na\n' >> "$D/STUCK"
  question_answered "$D/STUCK"
}

@test "question: the next number follows the highest record and open STUCK number" {
  [ "$(question_next_number "$D")" = 01 ]
  mkdir -p "$D/questions"
  : > "$D/questions/08-improve.md"; : > "$D/questions/09-prune.md"
  [ "$(question_next_number "$D")" = 10 ]
  _q "$BATS_TEST_TMPDIR/q.md"
  _render "$BATS_TEST_TMPDIR/q.md" 12 > "$D/STUCK"
  [ "$(question_next_number "$D")" = 13 ]
}

@test "#1315 question: the next number skips the number of a question that was set aside" {
  mkdir -p "$D/questions" "$D/analysis/rejected"
  : > "$D/questions/02-review.md"
  : > "$D/analysis/rejected/08-review.run1.2026-12-12.retired1.question"
  : > "$D/analysis/rejected/2026-12-12-review-run1-retired1.md"
  : > "$D/analysis/rejected/review.run1.2026-12-12.retired1.subject"
  [ "$(question_next_number "$D")" = 09 ]
}

@test "question: the finder returns only the step's open in-session record" {
  _q "$BATS_TEST_TMPDIR/q.md"
  mkdir -p "$D/questions"
  _render "$BATS_TEST_TMPDIR/q.md" 01 > "$D/questions/01-improve.md"
  printf '\n## Answer\n\na\n' >> "$D/questions/01-improve.md"
  _render "$BATS_TEST_TMPDIR/q.md" 02 | sed '1a Blocking:    no' > "$D/questions/02-improve.md"
  grep -q '^Blocking:    no$' "$D/questions/02-improve.md"
  _render "$BATS_TEST_TMPDIR/q.md" 03 > "$D/questions/03-prune.md"
  run question_open_record "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  _render "$BATS_TEST_TMPDIR/q.md" 04 > "$D/questions/04-improve.md"
  _render "$BATS_TEST_TMPDIR/q.md" 05 > "$D/questions/05-improve.md"
  run question_open_record "$D" improve
  [ "$output" = "$D/questions/05-improve.md" ]
  run question_open_record "$D" prune
  [ "$output" = "$D/questions/03-prune.md" ]
}

@test "registry: grant is the one production tag" {
  run question_action_tags
  [ "$status" -eq 0 ]
  [ "$output" = grant ]
}

@test "registry: the probe tag checks, performs once per question, and a duplicate or undefined registration fails" {
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/tests/fixtures/hold/test-tag.sh"
  export PROBE_LOG="$BATS_TEST_TMPDIR/probe.log"
  [ "$(question_action_tags)" = "grant"$'\n'"probe" ]
  run question_action_check probe ok;    [ "$status" -eq 0 ]
  run question_action_check probe no;    [ "$status" -eq 1 ]
  run question_action_check nosuchtag x; [ "$status" -eq 2 ]
  question_action_perform probe ok toy Issue-7 03
  question_action_perform probe ok toy Issue-7 03
  [ "$(wc -l < "$PROBE_LOG")" -eq 1 ]
  question_action_perform probe ok toy Issue-7 04
  [ "$(wc -l < "$PROBE_LOG")" -eq 2 ]
  run question_action_perform probe no toy Issue-7 05
  [ "$status" -eq 1 ]
  [ "$(wc -l < "$PROBE_LOG")" -eq 2 ]
  [ ! -e "$D/questions/.lock" ]
  # A re-source re-registers the same functions (0, listed once); the tag with
  # other functions is a duplicate (1).
  question_action_register probe _probe_check _probe_perform
  run question_action_register probe _probe_check _probe_check;    [ "$status" -eq 1 ]
  run question_action_register other _probe_check _no_such_fn;     [ "$status" -eq 1 ]
  run question_action_register Bad _probe_check _probe_perform;    [ "$status" -eq 1 ]
  [ "$(question_action_tags)" = "grant"$'\n'"probe" ]
}

@test "registry: a check receives the step and the subject" {
  local seen="$BATS_TEST_TMPDIR/seen" q="$BATS_TEST_TMPDIR/q.md"
  _args_check() { printf '%s\n' "$*" > "$seen"; }
  _args_perform() { printf '%s\n' "$*" > "$seen.perform"; }
  question_action_register args _args_check _args_perform
  question_action_check args v improve issue
  [ "$(cat "$seen")" = "v improve issue" ]
  rm "$seen"
  _q "$q"
  sed -i 's/^- `b`/- `b` [args: v]/' "$q"
  question_validate "$q" improve issue
  [ "$(cat "$seen")" = "v improve issue" ]
  # The renderer hands on the first word of its step, and `issue` unless told.
  rm "$seen"
  _render "$q" > /dev/null
  [ "$(cat "$seen")" = "v improve issue" ]
  question_render "$q" toy idea "crrf r3" - r "(none)" 01 2026-11-20T10:31:00-05:00 capture > /dev/null
  [ "$(cat "$seen")" = "v crrf capture" ]
  # The perform's inner check and the perform itself get both too.
  rm "$seen"
  question_action_perform args v toy Issue-7 03 improve issue
  [ "$(cat "$seen")" = "v improve issue" ]
  [ "$(cat "$seen.perform")" = "v toy Issue-7 03 improve issue" ]
  [ -e "$D/questions/.performed-03-args" ]
  # A capture performs in its own directory (question_capture_dir): the
  # marker and the lock are there, never in an issue's.
  rm "$seen" "$seen.perform"
  DEVDOC="$BATS_TEST_TMPDIR"
  _cap
  question_action_perform args v toy idea 04 crrf capture
  [ "$(cat "$seen")" = "v crrf capture" ]
  [ "$(cat "$seen.perform")" = "v toy idea 04 crrf capture" ]
  [ -e "$CAP/questions/.performed-04-args" ]
  [ ! -e "$CAP/questions/.lock" ]
  [ ! -e "$D/questions/.performed-04-args" ]
  # A caller that holds the capture's lock performs through the held form.
  question_lock "$CAP"
  question_action_perform_held args v toy idea 06 crrf capture
  [ "$(cat "$CAP/questions/.lock")" = "$_QUESTION_LOCK_PID" ]
  question_unlock
  [ -e "$CAP/questions/.performed-06-args" ]
  # A slug that names no capture, and a subject that is neither, have no
  # directory to perform in: 1, and no lock is taken.
  rm "$seen" "$seen.perform"
  run question_action_perform args v toy nope 04 crrf capture
  [ "$status" -eq 1 ]
  run question_action_perform_held args v toy nope 04 crrf capture
  [ "$status" -eq 1 ]
  run question_action_perform args v toy idea 04 crrf project
  [ "$status" -eq 1 ]
  [ ! -e "$seen" ]
  [ ! -e "$seen.perform" ]
  [ ! -e "$D/questions/.lock" ]
  [ ! -e "$CAP/questions/.lock" ]
  [ ! -e "$BATS_TEST_TMPDIR/Captures/nope" ]
  # The probe tag, which reads its value alone, still passes with or without them.
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/tests/fixtures/hold/test-tag.sh"
  export PROBE_LOG="$BATS_TEST_TMPDIR/probe.log"
  run question_action_check probe ok improve issue
  [ "$status" -eq 0 ]
  run question_action_check probe ok
  [ "$status" -eq 0 ]
  run question_action_check probe no improve issue
  [ "$status" -eq 1 ]
  sed -i 's/\[args: v\]/[probe: ok]/' "$q"
  question_validate "$q" improve issue
  question_validate "$q"
  question_action_perform probe ok toy Issue-7 05 improve issue
  [ "$(cat "$PROBE_LOG")" = "ok toy Issue-7 05" ]
}

@test "registry: a tag registered recheck is performed again over its marker" {
  local log="$BATS_TEST_TMPDIR/again.log"
  _again_check() { [[ "$1" == ok ]]; }
  _again_perform() { printf '%s\n' "$4" >> "$log"; }
  question_action_register again _again_check _again_perform recheck
  # The same registration again is 0; without the word, or with another, it is 1.
  question_action_register again _again_check _again_perform recheck
  run question_action_register again _again_check _again_perform
  [ "$status" -eq 1 ]
  run question_action_register other _again_check _again_perform sometimes
  [ "$status" -eq 1 ]
  question_action_perform again ok toy Issue-7 03
  [ -e "$D/questions/.performed-03-again" ]
  question_action_perform again ok toy Issue-7 03
  [ "$(cat "$log")" = "03"$'\n'"03" ]
  # The marker never lets a value through that the check refuses.
  run question_action_perform again no toy Issue-7 03
  [ "$status" -eq 1 ]
  [ "$(wc -l < "$log")" -eq 2 ]
  [ ! -e "$D/questions/.lock" ]
  # grant is registered so, and a tag without the word still stops at its marker.
  question_action_register grant _question_grant_check _question_grant_perform recheck
  run question_action_register grant _question_grant_check _question_grant_perform
  [ "$status" -eq 1 ]
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/tests/fixtures/hold/test-tag.sh"
  export PROBE_LOG="$BATS_TEST_TMPDIR/probe.log"
  question_action_perform probe ok toy Issue-7 03
  question_action_perform probe ok toy Issue-7 03
  [ "$(wc -l < "$PROBE_LOG")" -eq 1 ]
}

@test "question: an answer line quoted in a body section does not change the number" {
  _q "$BATS_TEST_TMPDIR/q.md"
  printf '/devagent:answer toy Issue-7 07 a\n' >> "$BATS_TEST_TMPDIR/q.md"
  _render "$BATS_TEST_TMPDIR/q.md" 03 > "$D/STUCK"
  [ "$(question_number "$D/STUCK")" = 03 ]
  [ "$(question_next_number "$D")" = 04 ]
}

@test "question: a CRLF checklist's hold-line entry still reads as logged" {
  printf '%s\r\n' '- [?]  5. improve' '' '## Log' \
    '- 2026-11-20 10:31  improve: hold line written for question 04' > "$D/checklist.md"
  question_line_logged "$D" improve 04
  run question_line_logged "$D" improve 05
  [ "$status" -eq 1 ]
}

@test "question: the next number skips numbers named in the log" {
  printf '%s\n' '- [~]  5. improve' '' '## Log' \
    '- 2026-11-20 10:31  improve: hold line written for question 04' > "$D/checklist.md"
  [ ! -e "$D/questions" ]
  [ ! -e "$D/STUCK" ]
  [ "$(question_next_number "$D")" = 05 ]
}

@test "question: the next number skips numbers named in grant lines, the checklist's and grants.log's" {
  # questions/ and the STUCK are gone (removed by hand): only the grant lines
  # still name the numbers, so a new question never reuses one and its grant
  # is never skipped as already written.
  printf '%s\r\n' '- [~]  5. improve' '' '## Log' \
    '- 2026-11-20 10:31  grant: improve +3 (question 06)' > "$D/checklist.md"
  [ ! -e "$D/questions" ]
  [ ! -e "$D/STUCK" ]
  [ "$(question_next_number "$D")" = 07 ]
  printf '%s\n' 'grant: crrf +2 (question 09)' > "$D/grants.log"
  [ "$(question_next_number "$D")" = 10 ]
  rm "$D/checklist.md"
  [ "$(question_next_number "$D")" = 10 ]
}

@test "lock: a second taker returns 1 after its wait and the lock file is unchanged" {
  question_lock "$D"
  local before
  before="$(cat "$D/questions/.lock")"
  [ "$before" = "$BASHPID" ]
  run --separate-stderr bash -c "$(_libs); question_lock '$D' 1"
  [ "$status" -eq 1 ]
  [ "$stderr" = "hold: lock busy: $D/questions/.lock (remove it if no devagent command is running)" ]
  [ "$(cat "$D/questions/.lock")" = "$before" ]
  question_unlock
  [ ! -e "$D/questions/.lock" ]
}

@test "lock: a waiting taker still takes the lock after the holder removes an empty questions directory" {
  question_lock "$D"
  local rcf="$BATS_TEST_TMPDIR/rc"
  ( rc=0; bash -c "$(_libs); question_lock '$D' 5" 2>/dev/null || rc=$?; echo "$rc" > "$rcf" ) &
  sleep 0.5
  question_unlock
  # As hold.sh's EXIT trap: the waiter may take the lock between the unlock and
  # the rmdir (under load it does), so a non-empty questions/ is not a failure.
  rmdir "$D/questions" 2>/dev/null || true
  wait
  [ "$(cat "$rcf")" = 0 ]
}

@test "lock: 20 concurrent allocators take 20 distinct numbers" {
  local i libs
  libs="$(_libs)"
  for i in $(seq 1 20); do
    bash -c "$libs; question_lock '$D' 60 || exit 1; n=\$(question_next_number '$D'); : > '$D/questions/'\$n-x$i.md; question_unlock" &
  done
  wait
  [ "$(find "$D/questions" -name '*.md' | wc -l)" -eq 20 ]
  [ "$(find "$D/questions" -name '*.md' -printf '%f\n' | cut -d- -f1 | sort -u | wc -l)" -eq 20 ]
  [ ! -e "$D/questions/.lock" ]
}

@test "publish: an existing target is never replaced" {
  printf 'theirs\n' > "$BATS_TEST_TMPDIR/T"
  printf 'mine\n' > "$BATS_TEST_TMPDIR/t1"
  run question_publish "$BATS_TEST_TMPDIR/t1" "$BATS_TEST_TMPDIR/T"
  [ "$status" -eq 1 ]
  [ "$(cat "$BATS_TEST_TMPDIR/T")" = theirs ]
  [ ! -e "$BATS_TEST_TMPDIR/t1" ]
  local i libs w
  libs="$(_libs)"
  mkdir -p "$BATS_TEST_TMPDIR/race"
  for i in $(seq 1 20); do
    for w in x y; do
      bash -c "$libs; printf '%s\n' $w > '$BATS_TEST_TMPDIR/race/$i.$w'; if question_publish '$BATS_TEST_TMPDIR/race/$i.$w' '$BATS_TEST_TMPDIR/race/T$i'; then echo $w > '$BATS_TEST_TMPDIR/race/win$i.$w'; fi" &
    done
  done
  wait
  for i in $(seq 1 20); do
    [ "$(ls "$BATS_TEST_TMPDIR/race"/win"$i".* | wc -l)" -eq 1 ]
    w="$(cat "$BATS_TEST_TMPDIR/race"/win"$i".*)"
    [ "$(cat "$BATS_TEST_TMPDIR/race/T$i")" = "$w" ]
    [ ! -e "$BATS_TEST_TMPDIR/race/$i.x" ]
    [ ! -e "$BATS_TEST_TMPDIR/race/$i.y" ]
  done
}

# ---- a capture's questions (#965) -------------------------------------------

TAB=$'\t'

# _block <file> <option> <text> [done]: append the `## Answer` block by hand, as
# tests/lib_answer.bats does (label plus padding is 13 columns). Without a
# fourth argument the block has no `Done:` line.
_block() {
  printf '\n## Answer\n\nOption:      %s\nText:        %s\n' "$2" "$3" >> "$1"
  [ -z "${4:-}" ] || printf 'Done:        %s\n' "$4" >> "$1"
}

# _capture: toy's devdoc (_toy), the capture `idea` in it and _q's question.
_capture() {
  _toy
  _cap
  _cq
}

# _crender <NN> [<step>]: a question of the capture $SLUG as hold.sh renders
# it: `--capture <slug>` in the issue's place, `-` for the row number, the
# subject `capture`. The step is `crrf r3` when left out.
_crender() {
  question_render "$BATS_TEST_TMPDIR/q.md" toy "--capture $SLUG" "${2:-crrf r3}" - \
    "crrf: findings remain after round 3" "" "$1" 2026-12-09T10:31:00-05:00 capture
}

@test "capture form: the step, the row, the number and the answer line of a capture STUCK" {
  _capture
  _crender 01 > "$CAP/STUCK"
  [ "$(sed -n 2p "$CAP/STUCK")" = "Step:        - crrf r3" ]
  [ "$(question_step "$CAP/STUCK")" = crrf ]
  [ "$(question_step_row "$CAP/STUCK")" = "- crrf r3" ]
  [ "$(question_number "$CAP/STUCK")" = 01 ]
  [ "$(question_answer_line "$CAP/STUCK")" = "/devagent:answer toy --capture idea 01 a" ]
  # A step with no run.
  _crender 02 reap > "$BATS_TEST_TMPDIR/reap.md"
  [ "$(question_step_row "$BATS_TEST_TMPDIR/reap.md")" = "- reap" ]
  [ "$(question_step "$BATS_TEST_TMPDIR/reap.md")" = reap ]
  [ "$(question_number "$BATS_TEST_TMPDIR/reap.md")" = 02 ]
}

@test "question: a Step: line with one word names no step" {
  local f="$BATS_TEST_TMPDIR/one" word n=0
  for word in improve 5 -; do
    printf 'Kind:        question\nStep:        %s\nReason:      r\n' "$word" > "$f"
    [ "$(question_step_row "$f")" = "$word" ]
    run question_step "$f"
    [ "$status" -eq 1 ] || { echo "Step: $word: rc=$status out=$output" >&2; return 1; }
    [ "$output" = "" ]
    n=$((n + 1))
  done
  [ "$n" -eq 3 ]
}

@test "capture form: question_list lists a capture directory" {
  _capture
  mkdir "$CAP/questions"
  _crender 01 > "$CAP/STUCK"
  _crender 02 > "$CAP/questions/02-crrf.md"
  _crender 03 > "$CAP/questions/03-crrf.md"
  _block "$CAP/questions/03-crrf.md" a "(none)" 2026-12-09T11:00:00-05:00
  run question_list "$CAP"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = "open${TAB}01${TAB}crrf${TAB}blocking${TAB}$CAP/STUCK" ]
  [ "${lines[1]}" = "open${TAB}02${TAB}crrf${TAB}blocking${TAB}$CAP/questions/02-crrf.md" ]
  [ "${lines[2]}" = "done${TAB}03${TAB}crrf${TAB}blocking${TAB}$CAP/questions/03-crrf.md" ]
}

@test "capture dir: a draft under the project's Captures resolves, whatever DEVAGENT_DEVDOC_DIR says, and every other slug is refused" {
  local other="$BATS_TEST_TMPDIR/other" slug n=0
  _toy
  _cap
  [ "$(type -t question_capture_dir)" = function ]
  # Another tree holds a capture of the same name and one of its own: the
  # ambient variable decides nothing.
  mkdir -p "$other/Captures/idea" "$other/Captures/theirs"
  : > "$other/Captures/idea/draft.md"
  : > "$other/Captures/theirs/draft.md"
  export DEVAGENT_DEVDOC_DIR="$other"
  run --separate-stderr question_capture_dir toy idea
  [ "$status" -eq 0 ]
  [ "$output" = "$DEVDOC/Captures/idea" ]
  [ -z "$stderr" ]
  # Called bare, it leaves the variable as it was.
  question_capture_dir toy idea > /dev/null
  [ "$DEVAGENT_DEVDOC_DIR" = "$other" ]
  # Each name the slug rule refuses has a draft where the file system can hold
  # it, so the name alone is what is refused.
  for slug in .x a/b "a b" -x $'a\tb' $'a\x7fb' $'a\xc2\x85b'; do
    if mkdir -p -- "$DEVDOC/Captures/$slug" 2>/dev/null; then : > "$DEVDOC/Captures/$slug/draft.md"; fi
  done
  mkdir "$DEVDOC/Captures/nodraft"
  [ ! -e "$DEVDOC/Captures/missing" ]
  [ ! -e "$DEVDOC/Captures/theirs" ]
  for slug in "" .x a/b "a b" -x $'a\tb' $'a\x7fb' $'a\xc2\x85b' missing nodraft theirs; do
    run --separate-stderr question_capture_dir toy "$slug"
    [ "$status" -eq 2 ] || { echo "slug [$slug]: rc=$status out=$output err=$stderr" >&2; return 1; }
    [ -z "$output" ]
    [ -z "$stderr" ]
    n=$((n + 1))
  done
  [ "$n" -eq 11 ]
  unset DEVAGENT_DEVDOC_DIR
  run --separate-stderr question_capture_dir toy idea
  [ "$status" -eq 0 ]
  [ "$output" = "$DEVDOC/Captures/idea" ]
  # A project whose devdoc_dir is empty: 1, and the slug rule still comes first.
  printf '[project.toy]\nsource_dir = "%s"\ndevdoc_dir = ""\n' "$SRC" > "$DA_HOME/config.toml"
  run --separate-stderr question_capture_dir toy idea
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"devdoc_dir for project 'toy' resolved empty"* ]]
  run --separate-stderr question_capture_dir toy "a b"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  # A link out of Captures to a directory that holds a draft.md: the parent of
  # what it names is not the Captures directory.
  _toy
  : > "$DEVDOC/Issue-7/draft.md"
  ln -s ../Issue-7 "$DEVDOC/Captures/out" 2>/dev/null || true
  [ -L "$DEVDOC/Captures/out" ] || skip "no real symlinks here (ln -s copies)"
  [ -f "$DEVDOC/Captures/out/draft.md" ]
  run --separate-stderr question_capture_dir toy out
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
}

@test "capture report: each state prints its lines" {
  _capture
  [ "$(type -t question_report_capture)" = function ]
  local stuck="$CAP/STUCK" q="$CAP/questions"
  # The capture STUCK, open.
  _crender 01 > "$stuck"
  run --separate-stderr question_report_capture toy idea "$CAP" "  "
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = "  held: capture idea question 01 at crrf: $stuck" ]
  [ "${lines[1]}" = "    Reason: crrf: findings remain after round 3" ]
  [ "${lines[2]}" = "    Answer: /devagent:answer toy --capture idea 01 a" ]
  [ -z "$stderr" ]
  # Answered and not finished: Finish: stands in place of Answer:.
  _block "$stuck" a "(none)"
  run question_report_capture toy idea "$CAP" ""
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = "held: capture idea question 01 at crrf: $stuck" ]
  [ "${lines[1]}" = "  Reason: crrf: findings remain after round 3" ]
  [ "${lines[2]}" = "  Finish: /devagent:answer toy --capture idea 01 --finish" ]
  # The records: an open one, an unfinished one, a done one, and one that
  # cannot be read (a directory in its place).
  rm "$stuck"
  mkdir "$q"
  _crender 02 > "$q/02-crrf.md"
  _crender 03 > "$q/03-crrf.md"
  _block "$q/03-crrf.md" a "(none)"
  _crender 04 > "$q/04-crrf.md"
  _block "$q/04-crrf.md" a "(none)" 2026-12-09T11:00:00-05:00
  mkdir "$q/05-crrf.md"
  run question_report_capture toy idea "$CAP" ""
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 4 ]
  [ "${lines[0]}" = "open question: capture idea 02 at crrf: $q/02-crrf.md" ]
  [ "${lines[1]}" = "unfinished answer: capture idea 03 at crrf: $q/03-crrf.md" ]
  [ "${lines[2]}" = "  Finish: /devagent:answer toy --capture idea 03 --finish" ]
  [ "${lines[3]}" = "unreadable question: capture idea 05: $q/05-crrf.md" ]
  # A done record has no line.
  rm -r "$q/02-crrf.md" "$q/03-crrf.md" "$q/05-crrf.md"
  run question_report_capture toy idea "$CAP" ""
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # A questions entry that is a file: the list fails, and nothing is printed.
  rm -r "$q"
  : > "$q"
  run --separate-stderr question_report_capture toy idea "$CAP" ""
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  # A record of mode 000.
  rm "$q"
  mkdir "$q"
  _crender 06 > "$q/06-crrf.md"
  chmod 000 "$q/06-crrf.md"
  if [ -r "$q/06-crrf.md" ]; then
    chmod 644 "$q/06-crrf.md"
    skip "mode 000 denies nothing here (Git Bash, or root)"
  fi
  run question_report_capture toy idea "$CAP" ""
  chmod 644 "$q/06-crrf.md"
  [ "$status" -eq 0 ]
  [ "$output" = "unreadable question: capture idea 06: $q/06-crrf.md" ]
}

@test "capture report: a STUCK that is no readable question is an unreadable question, before every record" {
  _capture
  local stuck="$CAP/STUCK" want
  want="unreadable question: capture idea --: $stuck"
  # A plain STUCK: no Kind: line.
  printf '%s\n' 'Step:        - crrf r3' 'Reason:      plain stop' > "$stuck"
  [ "$(stuck_kind "$CAP")" = stuck ]
  run question_report_capture toy idea "$CAP" ""
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  # The report of an issue leaves a STUCK of another kind out, as before.
  run question_report toy Issue-7 "$CAP" ""
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # A question STUCK whose Kind: line is damaged, with a record beside it.
  _crender 01 > "$stuck"
  sed -i '1s/.*/Kind:        questoin/' "$stuck"
  mkdir "$CAP/questions"
  _crender 02 > "$CAP/questions/02-crrf.md"
  run question_report_capture toy idea "$CAP" "  "
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "  $want" ]
  [ "${lines[1]}" = "  open question: capture idea 02 at crrf: $CAP/questions/02-crrf.md" ]
  # The list fails: 1, and not even that line.
  rm -r "$CAP/questions"
  : > "$CAP/questions"
  run question_report_capture toy idea "$CAP" ""
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  rm "$CAP/questions"
  # A directory in the STUCK's place.
  rm "$stuck"
  mkdir "$stuck"
  run question_report_capture toy idea "$CAP" ""
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  rmdir "$stuck"
  # A question STUCK of mode 000.
  _crender 01 > "$stuck"
  run question_report_capture toy idea "$CAP" ""
  [ "$(sed -n 1p <<<"$output")" = "held: capture idea question 01 at crrf: $stuck" ]
  chmod 000 "$stuck"
  if [ -r "$stuck" ]; then
    chmod 644 "$stuck"
    skip "mode 000 denies nothing here (Git Bash, or root)"
  fi
  run question_report_capture toy idea "$CAP" ""
  chmod 644 "$stuck"
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
}
