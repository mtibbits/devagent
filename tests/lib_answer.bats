#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/lib_answer.bats — #1244: the read side of an operator answer in
# scripts/lib/question-actions.sh: a question's state (open, unfinished,
# done), a key of its `## Answer` block, the list of an issue's questions, the
# reader a step finds its answer through (answer_for_step), and that reader's
# script door, scripts/answer-for-step.sh. Also the option-tag perform for a
# caller that already holds the question lock (question_action_perform_held).
# #965 adds the capture forms: the answer of a capture's question
# (answer_for_step --capture), the mark that a caller acted on it
# (answer_acted --capture) and the door's two capture forms.
# Every answer here is a block written by hand (_block); no test runs
# #964's answer script.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/capture-fixture'

setup() {
  setup_tmp_devagent_home
  _toy
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"
TAB=$'\t'
# The acted-on mark of a capture's answer, as it stands in the record (#965).
ACTED_RE='^Acted:       [0-9T:+-]+$'

# _rec <issue-dir> <step> <NN> [notify]: a rendered record at
# questions/<NN>-<step>.md; with a fourth argument it is notify-only.
_rec() {
  local d="$1" step="$2" nn="$3" num
  _lib
  _q "$BATS_TEST_TMPDIR/q.md"
  mkdir -p "$d/questions"
  num="$(sed -nE "s/^- \[.\] +([0-9]+)\. $step\$/\1/p" "$CK")"
  if [ -n "${4:-}" ]; then
    question_render "$BATS_TEST_TMPDIR/q.md" toy Issue-7 "$step" "${num:-9}" r "4 scope" "$nn" t | sed '1a Blocking:    no' > "$d/questions/$nn-$step.md"
  else
    question_render "$BATS_TEST_TMPDIR/q.md" toy Issue-7 "$step" "${num:-9}" r "4 scope" "$nn" t > "$d/questions/$nn-$step.md"
  fi
}

# _block <file> <option> <text> [done]: append the `## Answer` block by hand.
# The format is #964's; label plus padding is 13 columns. Without a fourth
# argument the block has no `Done:` line.
_block() {
  printf '\n## Answer\n\nOption:      %s\nText:        %s\n' "$2" "$3" >> "$1"
  [ -z "${4:-}" ] || printf 'Done:        %s\n' "$4" >> "$1"
}

# _crlf <lf-file> <crlf-file>: a CRLF twin, built with printf and checked with
# od -c: Git Bash's grep can strip a CR from a text file before matching.
_crlf() {
  local l
  while IFS= read -r l; do printf '%s\r\n' "$l"; done < "$1" > "$2"
  [ "$(od -An -v -c "$2" | tr -s ' \n' '\n\n' | grep -c '^\\r$')" -eq "$(wc -l < "$1")" ]
}

# The nine readable fixtures as <name>=<state>. _fixtures builds each as
# $FX/<name>, a rendered record for improve (question 01).
FIX=(open=open unfinished=unfinished "done=done"
  open-crlf=open unfinished-crlf=unfinished done-crlf=done
  evidence-done=open text-done=unfinished answers=open)
_fixtures() {
  local n
  _lib
  _q "$BATS_TEST_TMPDIR/q.md"
  FX="$BATS_TEST_TMPDIR/fx"
  mkdir -p "$FX"
  question_render "$BATS_TEST_TMPDIR/q.md" toy Issue-7 improve 5 r "4 scope" 01 t > "$FX/open"
  cp "$FX/open" "$FX/unfinished"
  _block "$FX/unfinished" a "(none)"
  cp "$FX/open" "$FX/done"
  _block "$FX/done" a "(none)" t
  for n in open unfinished "done"; do _crlf "$FX/$n" "$FX/$n-crlf"; done
  # A Done: line in ## Evidence, and no block.
  sed '/^analysis\/2026-11-20-improve\.md$/a Done:        x' "$FX/open" > "$FX/evidence-done"
  [ "$(grep -c '^Done:        x$' "$FX/evidence-done")" -eq 1 ]
  # A block whose Text: value is a Done: line.
  cp "$FX/open" "$FX/text-done"
  _block "$FX/text-done" a "Done:        x"
  # A whole block, Done: included, under a `## Answers` heading.
  cp "$FX/open" "$FX/answers"
  printf '\n## Answers\n\nOption:      a\nText:        (none)\nDone:        t\n' >> "$FX/answers"
}

# _fresh: a new _toy, so a leg never sees what the leg before it wrote.
_fresh() {
  rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
  _toy
}

# ---- question_state: a question's state, read from its Answer block -----------

@test "state: open, unfinished and done are read from the Answer block" {
  _fixtures
  run question_state "$FX/open"
  [ "$status" -eq 0 ]
  [ "$output" = open ]
  run question_state "$FX/unfinished"
  [ "$status" -eq 0 ]
  [ "$output" = unfinished ]
  run question_state "$FX/done"
  [ "$status" -eq 0 ]
  [ "$output" = "done" ]
  run question_state "$FX/open-crlf"
  [ "$status" -eq 0 ]
  [ "$output" = open ]
  run question_state "$FX/unfinished-crlf"
  [ "$status" -eq 0 ]
  [ "$output" = unfinished ]
  run question_state "$FX/done-crlf"
  [ "$status" -eq 0 ]
  [ "$output" = "done" ]
}

@test "state: a Done: line outside the block or inside Text finishes nothing, and ## Answers is not an answer" {
  _fixtures
  run question_state "$FX/evidence-done"
  [ "$status" -eq 0 ]
  [ "$output" = open ]
  run question_state "$FX/text-done"
  [ "$status" -eq 0 ]
  [ "$output" = unfinished ]
  run question_state "$FX/answers"
  [ "$status" -eq 0 ]
  [ "$output" = open ]
}

@test "state: a label with only padding after it has no value: a blank Done: finishes nothing and a blank Option: reads (none)" {
  local rec="$D/questions/01-improve.md"
  _rec "$D" improve 01
  printf '\n## Answer\n\nOption:      \nText:        \nDone:        \n' >> "$rec"
  [ "$(grep -c '^Done: *$' "$rec")" -eq 1 ]
  run question_state "$rec"
  [ "$status" -eq 0 ]
  [ "$output" = unfinished ]
  run question_answer_value "$rec" Option
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  # With a Done: value, the answer is done and its blank Option: is no option.
  sed 's/^Done: *$/Done:        2026-11-28T10:00:00-05:00/' "$rec" > "$BATS_TEST_TMPDIR/r.md"
  mv "$BATS_TEST_TMPDIR/r.md" "$rec"
  run question_state "$rec"
  [ "$status" -eq 0 ]
  [ "$output" = "done" ]
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$rec${TAB}(none)" ]
}

@test "state: an unreadable file returns 1 and prints nothing" {
  _lib
  [ "$(type -t question_state)" = function ]
  mkdir -p "$D/questions/01-improve.md"
  run question_state "$D/questions/01-improve.md"
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ ! -e "$D/questions/02-improve.md" ]
  run question_state "$D/questions/02-improve.md"
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  # "Cannot tell" is never "open": the wrapper counts it as answered.
  run question_answered "$D/questions/01-improve.md"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "state: hold.sh, question_open_record and hold_refuse agree with question_state on each readable fixture" {
  _fixtures
  [ "${#FIX[@]}" -ge 9 ]
  local row name want exp got st before legs=0 bad=""
  for row in "${FIX[@]}"; do
    name="${row%%=*}" want="${row#*=}"
    [ -f "$FX/$name" ]
    if [ "$want" = open ]; then exp=open; else exp=answered; fi
    # question_state's own reading is the one the three readers must share.
    st="$(question_state "$FX/$name" 2>/dev/null)" || true
    [ "$st" = "$want" ] || bad+=" $name:question_state=${st:-(nothing)}"

    # As questions/01-improve.md: the finder prints it iff it is open.
    _fresh
    mkdir -p "$D/questions"
    cp "$FX/$name" "$D/questions/01-improve.md"
    run question_open_record "$D" improve
    case "$output" in
      "$D/questions/01-improve.md") got=open ;;
      "") got=answered ;;
      *) got="?" ;;
    esac
    [ "$got" = "$exp" ] || bad+=" $name:question_open_record=$got"
    legs=$((legs + 1))

    # As STUCK: hold_refuse's third line ends --finish iff it is not open.
    _fresh
    cp "$FX/$name" "$D/STUCK"
    run --separate-stderr bash -c '
      for l in paths io checklist; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
      hold_refuse resume "$1"' _ "$D"
    case "${stderr_lines[2]:-}" in
      "  Answer:   /devagent:answer toy Issue-7 01 a") got=open ;;
      "  Answer:   /devagent:answer toy Issue-7 01 --finish") got=answered ;;
      *) got="?" ;;
    esac
    [ "$got" = "$exp" ] || bad+=" $name:hold_refuse=$got"
    legs=$((legs + 1))

    # As STUCK: hold.sh is refused one-stop (exit 2, nothing written) iff it
    # is not open; an open one is a re-entry, which it completes.
    _fresh
    cp "$FX/$name" "$D/STUCK"
    before="$(_snap)"
    run --separate-stderr "$S/hold.sh" toy Issue-7 --step improve --no-ask
    if [ "$status" -eq 2 ] && [[ "$stderr" == "hold.sh: refused (one-stop): "* ]] && [ "$(_snap)" = "$before" ]; then
      got=answered
    elif [ "$status" -eq 0 ] && [[ "$stderr" != *one-stop* ]]; then
      got=open
    else
      got="?(rc=$status)"
    fi
    [ "$got" = "$exp" ] || bad+=" $name:hold.sh=$got"
    legs=$((legs + 1))
  done
  [ "$legs" -eq $((3 * ${#FIX[@]})) ]
  [ -z "$bad" ] || { echo "legs that disagree:$bad" >&2; false; }
}

# ---- question_answer_value: one key of the Answer block ------------------------

@test "value: Option, Text and Done read back, and an absent key prints nothing" {
  local f="$D/questions/01-improve.md" g="$D/questions/02-improve.md"
  _rec "$D" improve 01
  # Before the block is written no key reads back.
  run question_answer_value "$f" Option
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  _block "$f" a "Run round 4, then stop." 2026-11-28T10:00:00-05:00
  run question_answer_value "$f" Option
  [ "$status" -eq 0 ]
  [ "$output" = a ]
  run question_answer_value "$f" Text
  [ "$status" -eq 0 ]
  [ "$output" = "Run round 4, then stop." ]
  run question_answer_value "$f" Done
  [ "$status" -eq 0 ]
  [ "$output" = 2026-11-28T10:00:00-05:00 ]
  # An absent key, and a header key that exists only before the block.
  run question_answer_value "$f" Answered
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$(question_reason "$f")" = r ]
  run question_answer_value "$f" Reason
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  # The first match wins.
  printf 'Option:      b\n' >> "$f"
  run question_answer_value "$f" Option
  [ "$output" = a ]
  # A text-only answer, whose text quotes another key: a key counts only at
  # the start of its line.
  _rec "$D" improve 02
  _block "$g" "(none)" "Done:        never" t
  run question_answer_value "$g" Option
  [ "$status" -eq 0 ]
  [ "$output" = "(none)" ]
  run question_answer_value "$g" Text
  [ "$output" = "Done:        never" ]
  run question_answer_value "$g" Done
  [ "$output" = t ]
}

# ---- question_list: an issue's questions, in number order ----------------------

@test "list: the STUCK and the records in number order with state, step and blocking" {
  _rec "$D" draft 01
  _block "$D/questions/01-draft.md" a "(none)" t
  _rec "$D" commit 02 notify
  question_render "$BATS_TEST_TMPDIR/q.md" toy Issue-7 improve 5 r "4 scope" 03 t > "$D/STUCK"
  run question_list "$D"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = "done${TAB}01${TAB}draft${TAB}blocking${TAB}$D/questions/01-draft.md" ]
  [ "${lines[1]}" = "open${TAB}02${TAB}commit${TAB}notify-only${TAB}$D/questions/02-commit.md" ]
  [ "${lines[2]}" = "open${TAB}03${TAB}improve${TAB}blocking${TAB}$D/STUCK" ]
}

@test "list: a leftover record with the STUCK's number is not listed, and a plain STUCK with no questions/ prints nothing" {
  _rec "$D" improve 02
  _rec "$D" improve 03
  question_render "$BATS_TEST_TMPDIR/q.md" toy Issue-7 improve 5 r "4 scope" 03 t > "$D/STUCK"
  run question_list "$D"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "open${TAB}02${TAB}improve${TAB}blocking${TAB}$D/questions/02-improve.md" ]
  [ "${lines[1]}" = "open${TAB}03${TAB}improve${TAB}blocking${TAB}$D/STUCK" ]
  # The same record once it is answered is no leftover: it is listed, after
  # the STUCK that shares its number.
  _block "$D/questions/03-improve.md" a "(none)"
  run question_list "$D"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = "open${TAB}02${TAB}improve${TAB}blocking${TAB}$D/questions/02-improve.md" ]
  [ "${lines[1]}" = "open${TAB}03${TAB}improve${TAB}blocking${TAB}$D/STUCK" ]
  [ "${lines[2]}" = "unfinished${TAB}03${TAB}improve${TAB}blocking${TAB}$D/questions/03-improve.md" ]
  # A plain STUCK is no question, and there is no questions/ directory.
  _fresh
  printf 'Step:        5 improve\nReason:      x\n' > "$D/STUCK"
  [ ! -e "$D/questions" ]
  run question_list "$D"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  # Not a directory: 1, and nothing printed.
  run question_list "$D/no-such-issue"
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

@test "list: records 99 and 100 sort by number, and a record with no Step: header takes its name's step" {
  _rec "$D" improve 100
  _rec "$D" draft 99
  # No Step: header line; and a directory in a record's place, whose state
  # cannot be read and so is unfinished.
  _rec "$D" prune 07
  sed -i '/^Step:/d' "$D/questions/07-prune.md"
  run ! grep -q '^Step:' "$D/questions/07-prune.md"
  mkdir "$D/questions/08-scope.md"
  # A header that names another step than the file name: the header decides.
  _rec "$D" improve 50
  mv "$D/questions/50-improve.md" "$D/questions/50-scope.md"
  # Not records: no number, a one-digit number, a five-digit number, no .md.
  : > "$D/questions/notes.md"
  : > "$D/questions/1-improve.md"
  : > "$D/questions/12345-improve.md"
  : > "$D/questions/05-improve.txt"
  run question_list "$D"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 5 ]
  [ "${lines[0]}" = "open${TAB}07${TAB}prune${TAB}blocking${TAB}$D/questions/07-prune.md" ]
  [ "${lines[1]}" = "unfinished${TAB}08${TAB}scope${TAB}blocking${TAB}$D/questions/08-scope.md" ]
  [ "${lines[2]}" = "open${TAB}50${TAB}improve${TAB}blocking${TAB}$D/questions/50-scope.md" ]
  [ "${lines[3]}" = "open${TAB}99${TAB}draft${TAB}blocking${TAB}$D/questions/99-draft.md" ]
  [ "${lines[4]}" = "open${TAB}100${TAB}improve${TAB}blocking${TAB}$D/questions/100-improve.md" ]
}

@test "list: a question STUCK with no answer line and no Step: header lists - for each, before every record" {
  _rec "$D" draft 01
  question_render "$BATS_TEST_TMPDIR/q.md" toy Issue-7 improve 5 r "4 scope" 03 t \
    | sed -e '/^Step:/d' -e '/^## How to answer$/,$d' > "$D/STUCK"
  [ "$(stuck_kind "$D")" = question ]
  run question_list "$D"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "open${TAB}-${TAB}-${TAB}blocking${TAB}$D/STUCK" ]
  [ "${lines[1]}" = "open${TAB}01${TAB}draft${TAB}blocking${TAB}$D/questions/01-draft.md" ]
}

# ---- answer_for_step -----------------------------------------------------------

# _answered <step> <NN> <option> [notify]: a record in $D whose answer is done.
# The option `(none)` makes it a text-only answer.
_answered() {
  local text="(none)"
  [ "$3" != "(none)" ] || text="Run round 4, then stop."
  _rec "$D" "$1" "$2" "${4:-}"
  _block "$D/questions/$2-$1.md" "$3" "$text" 2026-11-28T10:00:00-05:00
}

@test "read: the newest done answer for the step, as path TAB option" {
  _lib
  [ "$(type -t answer_for_step)" = function ]
  # No questions/ directory, then one open record: no answer yet.
  [ ! -e "$D/questions" ]
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  _rec "$D" improve 01
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  _block "$D/questions/01-improve.md" a "(none)" 2026-11-28T10:00:00-05:00
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
  # A newer done answer supersedes it; a text-only answer prints (none).
  _answered improve 02 "(none)"
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/02-improve.md${TAB}(none)" ]
  # An unfinished newer record changes nothing.
  _rec "$D" improve 03
  _block "$D/questions/03-improve.md" b "(none)"
  [ "$(question_state "$D/questions/03-improve.md")" = unfinished ]
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/02-improve.md${TAB}(none)" ]
  # The Step: header decides, not the file name: a record named for commit
  # whose header names improve is improve's answer and not commit's.
  _answered improve 04 b
  mv "$D/questions/04-improve.md" "$D/questions/04-commit.md"
  [ "$(question_step "$D/questions/04-commit.md")" = improve ]
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/04-commit.md${TAB}b" ]
  run answer_for_step "$D" commit
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  # A done block with no Option: line at all, written by hand: the second
  # field is (none), never empty.
  _rec "$D" improve 05
  printf '\n## Answer\n\nText:        Stop here.\nDone:        t\n' >> "$D/questions/05-improve.md"
  run ! grep -q '^Option:' "$D/questions/05-improve.md"
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/05-improve.md${TAB}(none)" ]
}

@test "read: the STUCK is never returned, numbers compare as integers, and a missing issue directory returns 1" {
  _answered improve 99 a
  _answered improve 100 b
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/100-improve.md${TAB}b" ]
  # A question STUCK for the step whose answer is done, with a higher number:
  # the list has it, and the reader still returns the record.
  question_render "$BATS_TEST_TMPDIR/q.md" toy Issue-7 improve 5 r "4 scope" 101 t > "$D/STUCK"
  _block "$D/STUCK" a "(none)" 2026-11-28T10:00:00-05:00
  run question_list "$D"
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[2]}" = "done${TAB}101${TAB}improve${TAB}blocking${TAB}$D/STUCK" ]
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/100-improve.md${TAB}b" ]
  # With the records gone the done STUCK alone is no answer.
  rm "$D/questions/99-improve.md" "$D/questions/100-improve.md"
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  # The list fails for a path that is no directory: 1, and nothing printed.
  [ ! -e "$D/no-such-issue" ]
  run answer_for_step "$D/no-such-issue" improve
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

@test "read: an acted-on answer is not returned and an older one stays hidden" {
  local want="$D/questions/02-improve.md${TAB}(none)"
  _answered improve 01 a
  _answered improve 02 "(none)"
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  # Once question 02's line is logged nothing is returned: question 01's
  # answer, done and never acted on, stays hidden behind it.
  "$S/checklist-log.sh" "$D" improve "acted on question 02 (text)"
  [ "$(grep -cE '^- [0-9-]+ [0-9:]+  improve: acted on question 02 \(text\)$' "$CK")" -eq 1 ]
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]

  # Four lines that are not question 02's entry: each leaves 02 returned.
  _fresh
  _answered improve 01 a
  _answered improve 02 "(none)"
  # Another question's entry.
  "$S/checklist-log.sh" "$D" improve "acted on question 01 (a)"
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  # A message that quotes the phrase later in its text.
  "$S/checklist-log.sh" "$D" improve "note: acted on question 02 (text) is not logged yet"
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  # The number unpadded.
  "$S/checklist-log.sh" "$D" improve "acted on question 2 (text)"
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  # A longer number that starts with this one.
  "$S/checklist-log.sh" "$D" improve "acted on question 020 (text)"
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  [ "$(grep -c 'acted on question' "$CK")" -eq 4 ]
  # And then the entry itself.
  "$S/checklist-log.sh" "$D" improve "acted on question 02 (text)"
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
}

@test "read: a checklist log that cannot be read returns 1 and prints nothing, and a missing one holds no entry" {
  local want="$D/questions/01-improve.md${TAB}a"
  _answered improve 01 a
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  # No checklist.md: no entry is logged, so the answer is not acted on.
  rm "$CK"
  [ ! -e "$CK" ]
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  # A directory in its place: the log is there and cannot be read. "Cannot
  # tell" is never "not acted on".
  mkdir "$CK"
  run answer_for_step "$D" improve
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

@test "read: --blocking skips a notify-only record and --notify-only returns only those" {
  _answered improve 01 a
  _answered improve 02 b notify
  [ "$(stuck_header_value "$D/questions/02-improve.md" Blocking)" = no ]
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/02-improve.md${TAB}b" ]
  run answer_for_step "$D" improve --blocking
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
  run answer_for_step "$D" improve --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/02-improve.md${TAB}b" ]
  # A second flag, and an unknown one: 2, and nothing printed.
  run answer_for_step "$D" improve --blocking --notify-only
  [ "$status" -eq 2 ]
  [ "$output" = "" ]
  run answer_for_step "$D" improve --x
  [ "$status" -eq 2 ]
  [ "$output" = "" ]
  # The flag filters before the newest is taken and before the acted-on line
  # is looked for: with 02 acted on, --blocking still returns 01.
  "$S/checklist-log.sh" "$D" improve "acted on question 02 (b)"
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  run answer_for_step "$D" improve --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  run answer_for_step "$D" improve --blocking
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
  # With the notify-only record removed --notify-only has nothing to return.
  rm "$D/questions/02-improve.md"
  run answer_for_step "$D" improve --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  run answer_for_step "$D" improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
}

# ---- a capture's answer: answer_for_step --capture and answer_acted (#965) --------

# _crec <NN> [<step words>]: an open record of the capture $SLUG at
# $CAP/questions/<NN>-<name>.md, rendered as hold.sh renders a capture's
# question: `Step:        - crrf r3` (the step, then the run) and the capture
# answer line. Sets CREC.
_crec() {
  local nn="$1" step="${2:-crrf r3}"
  _lib
  _q "$BATS_TEST_TMPDIR/q.md"
  mkdir -p "$CAP/questions"
  CREC="$CAP/questions/$nn-${step%% *}.md"
  question_render "$BATS_TEST_TMPDIR/q.md" toy "--capture $SLUG" "$step" - r "" "$nn" t capture > "$CREC"
}

# _canswered <NN> <option> [<step words>]: a capture record whose answer is
# done. The option `(none)` makes it a text-only answer. Sets CREC.
_canswered() {
  local text="(none)"
  [ "$2" != "(none)" ] || text="File it under the epic."
  _crec "$1" "${3:-crrf r3}"
  _block "$CREC" "$2" "$text" 2026-12-09T10:35:00-05:00
}

# _quiet <rc> <command...>: the command returns <rc> with an empty stdout.
_quiet() {
  local want="$1"
  shift
  run --separate-stderr "$@"
  [ "$status" -eq "$want" ] || { echo "rc=$status, want $want: $*" >&2; return 1; }
  [ "$output" = "" ] || { echo "printed $output: $*" >&2; return 1; }
}

@test "capture read: the step is matched without the run, an open or unfinished record is no answer, and the newest answer hides an older one" {
  _lib
  _cap
  # No questions/ directory, an open record, an unfinished answer: no answer.
  [ ! -e "$CAP/questions" ]
  _quiet 0 answer_for_step --capture "$CAP" crrf
  [ ! -e "$CAP/questions" ]
  _crec 01
  [ "$(sed -n 2p "$CREC")" = "Step:        - crrf r3" ]
  [ "$(question_answer_line "$CREC")" = "/devagent:answer toy --capture idea 01 a" ]
  _quiet 0 answer_for_step --capture "$CAP" crrf
  _block "$CREC" a "(none)"
  [ "$(question_state "$CREC")" = unfinished ]
  _quiet 0 answer_for_step --capture "$CAP" crrf
  # Done, it is crrf's answer: the step is the name in the header, and the
  # run beside it is no step.
  printf 'Done:        2026-12-09T10:35:00-05:00\n' >> "$CREC"
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CAP/questions/01-crrf.md${TAB}a" ]
  _quiet 0 answer_for_step --capture "$CAP" r3
  # A newer answer that was acted on: nothing, and the older 01 stays hidden.
  _canswered 02 b
  printf 'Acted:       2026-12-09T10:40:00-05:00\n' >> "$CREC"
  _quiet 0 answer_for_step --capture "$CAP" crrf
  # A done 03 at premise is premise's answer and not crrf's.
  _canswered 03 a premise
  [ "$(sed -n 2p "$CREC")" = "Step:        - premise" ]
  run answer_for_step --capture "$CAP" premise
  [ "$status" -eq 0 ]
  [ "$output" = "$CAP/questions/03-premise.md${TAB}a" ]
  _quiet 0 answer_for_step --capture "$CAP" crrf
  # A text-only answer prints (none).
  _canswered 04 "(none)"
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CAP/questions/04-crrf.md${TAB}(none)" ]
  # A newer record that is open, then unfinished, hides nothing.
  _crec 05
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CAP/questions/04-crrf.md${TAB}(none)" ]
  _block "$CREC" b "(none)"
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CAP/questions/04-crrf.md${TAB}(none)" ]
  # The STUCK is never the answer: a question STUCK of crrf whose answer is
  # done, with a higher number, is in the list and is not returned.
  question_render "$BATS_TEST_TMPDIR/q.md" toy "--capture $SLUG" "crrf r4" - r "" 09 t capture > "$CAP/STUCK"
  _block "$CAP/STUCK" a "(none)" 2026-12-09T10:50:00-05:00
  run question_list "$CAP"
  [ "${lines[-1]}" = "done${TAB}09${TAB}crrf${TAB}blocking${TAB}$CAP/STUCK" ]
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CAP/questions/04-crrf.md${TAB}(none)" ]
  rm "$CAP/STUCK"
  # The mark is a value of the answer block (question_answer_value): an
  # `Acted:` line in a section above the block marks nothing, and neither does
  # one with only padding after the label.
  _canswered 06 a
  sed -i '/^analysis\/2026-11-20-improve\.md$/a Acted:       2026-12-09T10:40:00-05:00' "$CREC"
  [ "$(grep -c '^Acted:' "$CREC")" -eq 1 ]
  printf 'Acted:       \n' >> "$CREC"
  [ "$(question_answer_value "$CREC" Acted)" = "" ]
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CAP/questions/06-crrf.md${TAB}a" ]
  # A capture has no checklist: an acted-on entry of a checklist.md beside the
  # draft is an issue's mark and hides nothing here.
  printf '%s\n' '## Log' '- 2026-12-09 10:41  crrf: acted on question 06 (a)' > "$CAP/checklist.md"
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CAP/questions/06-crrf.md${TAB}a" ]
}

@test "capture acted: the mark is one Acted line at the record's end, written once, under the capture's lock" {
  local orig="$BATS_TEST_TMPDIR/rec.orig" mode
  _lib
  _cap
  [ "$(type -t answer_acted)" = function ]
  _canswered 01 a
  cp "$CREC" "$orig"
  mode="$(stat -c %a "$CREC")"
  run --separate-stderr answer_acted --capture "$CAP" 01
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
  # The record as it was, then the one line: label plus padding 13 columns.
  head -n -1 "$CREC" | cmp - "$orig"
  [[ "$(tail -n 1 "$CREC")" =~ $ACTED_RE ]]
  [ "$(wc -l < "$CREC")" -eq $(( $(wc -l < "$orig") + 1 )) ]
  [ "$(stat -c %a "$CREC")" = "$mode" ]
  [ -n "$(question_answer_value "$CREC" Acted)" ]
  [ "$(question_state "$CREC")" = "done" ]
  # Nothing else is left: no lock, no other file.
  [ "$(ls -A "$CAP/questions")" = "01-crrf.md" ]
  [ "$(ls -A "$CAP" | LC_ALL=C sort | tr '\n' ' ')" = "draft.md questions " ]
  _quiet 0 answer_for_step --capture "$CAP" crrf
  # Again: 0, and the record is not touched.
  cp "$CREC" "$orig"
  _quiet 0 answer_acted --capture "$CAP" 01
  cmp "$CREC" "$orig"
  [ "$(grep -c '^Acted:' "$CREC")" -eq 1 ]
  # The number is compared as a number, as the answer command compares it.
  _canswered 02 b
  _quiet 0 answer_acted --capture "$CAP" 002
  [ "$(grep -c '^Acted:' "$CAP/questions/02-crrf.md")" -eq 1 ]
  [ "$(grep -c '^Acted:' "$CAP/questions/01-crrf.md")" -eq 1 ]
  # A record that does not end in a newline gets one before the line.
  _canswered 03 a
  printf 'Notified:    2026-12-09T10:36:00-05:00' >> "$CREC"
  cp "$CREC" "$orig"
  _quiet 0 answer_acted --capture "$CAP" 03
  [ "$(sed -n '$p' "$orig")" = "Notified:    2026-12-09T10:36:00-05:00" ]
  [ "$(tail -n 2 "$CREC" | head -n 1)" = "Notified:    2026-12-09T10:36:00-05:00" ]
  [[ "$(tail -n 1 "$CREC")" =~ $ACTED_RE ]]
  [ -z "$(tail -c 1 "$CREC")" ]
  # Only the record of that number is marked: 04, answered and not acted on,
  # is still its step's answer.
  _canswered 04 b
  _quiet 0 answer_acted --capture "$CAP" 03
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CAP/questions/04-crrf.md${TAB}b" ]
}

@test "capture read and acted: bad shapes are 2 and cannot-tell is 1" {
  local before first
  _lib
  _cap
  _canswered 01 a
  first="$CREC"
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$first${TAB}a" ]
  before="$(_snap)"
  # The read's shapes: two arguments, a fourth, a flag of the issue form after
  # the step and in its place, --capture in the flag's place, and a step that
  # is no step name (the run beside it, an empty one).
  _quiet 2 answer_for_step --capture "$CAP"
  _quiet 2 answer_for_step --capture "$CAP" crrf --x
  _quiet 2 answer_for_step --capture "$CAP" crrf --blocking
  _quiet 2 answer_for_step --capture "$CAP" crrf --notify-only
  _quiet 2 answer_for_step --capture "$CAP" --blocking
  _quiet 2 answer_for_step "$CAP" crrf --capture
  _quiet 2 answer_for_step --capture "$CAP" "crrf r3"
  _quiet 2 answer_for_step --capture "$CAP" ""
  _quiet 2 answer_for_step --capture
  # The mark's shapes: no number, a number of one digit and of five, a word,
  # a fourth argument, and no --capture or one that is not first.
  _quiet 2 answer_acted --capture "$CAP"
  _quiet 2 answer_acted --capture "$CAP" 1
  _quiet 2 answer_acted --capture "$CAP" 12345
  _quiet 2 answer_acted --capture "$CAP" crrf
  _quiet 2 answer_acted --capture "$CAP" 01 crrf
  _quiet 2 answer_acted "$CAP" 01
  _quiet 2 answer_acted "$CAP" --capture 01
  _quiet 2 answer_acted
  [ "$(_snap)" = "$before" ]
  # Cannot tell. A list that fails: a path that is no directory.
  [ ! -e "$CAP/nope" ]
  _quiet 1 answer_for_step --capture "$CAP/nope" crrf
  _quiet 1 answer_acted --capture "$CAP/nope" 01
  [ ! -e "$CAP/nope" ]
  # An Option: value that is no option id is never forwarded.
  _canswered 02 'a; then run x'
  _quiet 1 answer_for_step --capture "$CAP" crrf
  rm "$CREC"
  # The mark: a number with no record, an open record, an unfinished one, and
  # a question STUCK whose answer is done. Each is 1 with nothing written.
  _crec 03
  before="$(_snap)"
  _quiet 1 answer_acted --capture "$CAP" 02
  _quiet 1 answer_acted --capture "$CAP" 03
  [ "$(_snap)" = "$before" ]
  _block "$CREC" a "(none)"
  [ "$(question_state "$CREC")" = unfinished ]
  before="$(_snap)"
  _quiet 1 answer_acted --capture "$CAP" 03
  [ "$(_snap)" = "$before" ]
  question_render "$BATS_TEST_TMPDIR/q.md" toy "--capture $SLUG" "crrf r4" - r "" 09 t capture > "$CAP/STUCK"
  _block "$CAP/STUCK" a "(none)" 2026-12-09T10:50:00-05:00
  [ "$(question_state "$CAP/STUCK")" = "done" ]
  before="$(_snap)"
  _quiet 1 answer_acted --capture "$CAP" 09
  [ "$(_snap)" = "$before" ]
  rm "$CAP/STUCK"
  # A capture with no questions/ gets none: the record is looked up before
  # the lock is taken.
  _cap bare
  _quiet 1 answer_acted --capture "$CAP" 01
  [ ! -e "$CAP/questions" ]
  # A file in questions/'s place: the list fails for the read and the mark.
  : > "$CAP/questions"
  _quiet 1 answer_for_step --capture "$CAP" crrf
  _quiet 1 answer_acted --capture "$CAP" 01
  [ ! -s "$CAP/questions" ]
  # A record that cannot be read once it is chosen: 1, never "not acted on",
  # and the mark is not written. The list calls a file it cannot read
  # unfinished, so only a record that turns unreadable after the list gets
  # this far: the read of the mark is made to fail here.
  _cap idea
  eval "$(declare -f _question_scan | sed '1s/.*/_scan_real ()/')"
  _question_scan() { [[ "${2-}" != Acted ]] || return 1; _scan_real "$@"; }
  before="$(_snap)"
  _quiet 1 answer_for_step --capture "$CAP" crrf
  _quiet 1 answer_acted --capture "$CAP" 01
  [ "$(_snap)" = "$before" ]
  _lib
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$first${TAB}a" ]
  # A lock another command holds: 1 after the wait, the lock and the record as
  # they were. With the lock gone the same call marks the record.
  printf '999999\n' > "$CAP/questions/.lock"
  before="$(_snap)"
  run --separate-stderr answer_acted --capture "$CAP" 01
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ "$stderr" = "hold: lock busy: $CAP/questions/.lock (remove it if no devagent command is running)" ]
  [ "$(_snap)" = "$before" ]
  rm "$CAP/questions/.lock"
  _quiet 0 answer_acted --capture "$CAP" 01
  [ "$(grep -c '^Acted:' "$first")" -eq 1 ]
  [ ! -e "$CAP/questions/.lock" ]
  # A record it cannot append to: 1, no lock left, the record as it was.
  _canswered 04 a
  chmod 444 "$CREC"
  if [ -w "$CREC" ]; then
    chmod 644 "$CREC"
    skip "mode 444 denies nothing here (Git Bash, or root)"
  fi
  before="$(_snap)"
  _quiet 1 answer_acted --capture "$CAP" 04
  [ "$(_snap)" = "$before" ]
  chmod 644 "$CREC"
  [ ! -e "$CAP/questions/.lock" ]
}

# ---- a post's question (#1331) -------------------------------------------------

# _post_rec <NN> <post path> [<option>]: improve's question <NN> whose
# `## Evidence` is <post path> alone; answered and done when given an option.
_post_rec() {
  _rec "$D" improve "$1"
  sed -i "s|^analysis/2026-11-20-improve.md\$|$2|" "$D/questions/$1-improve.md"
  [ -z "${3:-}" ] || _block "$D/questions/$1-improve.md" "$3" "(none)" 2026-11-28T10:00:00-05:00
}

@test "question_post: the Evidence alone decides" {
  local q="$D/questions" ours n rc
  _post_rec 01 posts/01-comment.md
  _post_rec 02 posts/0012-edit-body.md
  _crlf "$q/01-improve.md" "$q/03-improve.md"
  # not a post's: a second line beside the path, the path in the Impediment
  # alone, another file, and a file that is not there.
  _post_rec 04 'posts/01-comment.md\nanalysis/x.md'
  _rec "$D" improve 05
  sed -i 's|^improve found 14 bugs.*|posts/01-comment.md|' "$q/05-improve.md"
  grep -qxF 'posts/01-comment.md' "$q/05-improve.md"
  _post_rec 06 analysis/x.md
  [ ! -e "$q/07-improve.md" ]
  for n in 01 02 03; do
    ours=posts/01-comment.md
    [ "$n" != 02 ] || ours=posts/0012-edit-body.md
    rc=0; question_post "$q/$n-improve.md" || rc=$?
    [ "$rc" -eq 0 ] || { echo "$n: rc=$rc" >&2; false; }
    [ "$_QP_PATH" = "$ours" ] || { echo "$n: '$_QP_PATH'" >&2; false; }
  done
  for n in 04 05 06 07; do
    question_post "$q/01-improve.md"
    [ -n "$_QP_PATH" ]
    rc=0; question_post "$q/$n-improve.md" || rc=$?
    [ "$rc" -eq 1 ] || { echo "$n: rc=$rc" >&2; false; }
    [ -z "$_QP_PATH" ] || { echo "$n: '$_QP_PATH'" >&2; false; }
  done
}

@test "question_acted_logged: acted on, not acted on, and cannot tell" {
  _lib
  "$S/checklist-log.sh" "$D" improve "acted on question 02 (a)"
  run question_acted_logged "$D" 02
  [ "$status" -eq 0 ]
  run question_acted_logged "$D" 2
  [ "$status" -eq 1 ]
  run question_acted_logged "$D" 03
  [ "$status" -eq 1 ]
  # no log is "not acted on"; one that is there and cannot be read is neither.
  rm "$CK"
  run question_acted_logged "$D" 02
  [ "$status" -eq 1 ]
  mkdir "$CK"
  run question_acted_logged "$D" 02
  [ "$status" -eq 2 ]
  [ "$output" = "" ]
}

@test "read: a post's answer is never returned and never hides the step's own" {
  local want="$D/questions/04-improve.md${TAB}a" leg flag
  _answered improve 04 a
  _post_rec 05 posts/01-comment.md release
  _post_rec 06 posts/02-edit-body.md drop
  # the question decides, not the post's files: there is no posts/ here.
  [ ! -e "$D/posts" ]
  for leg in waiting acted; do
    if [ "$leg" = acted ]; then
      "$S/checklist-log.sh" "$D" improve "acted on question 05 (release)"
      "$S/checklist-log.sh" "$D" improve "acted on question 06 (drop)"
    fi
    for flag in "" --blocking; do
      run answer_for_step "$D" improve ${flag:+"$flag"}
      [ "$status" -eq 0 ]
      [ "$output" = "$want" ] || { echo "$leg $flag: $output" >&2; false; }
    done
  done
  "$S/checklist-log.sh" "$D" improve "acted on question 04 (a)"
  for flag in "" --blocking; do
    run answer_for_step "$D" improve ${flag:+"$flag"}
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
  done
}

# ---- scripts/answer-for-step.sh: the reader's door --------------------------------

DOOR="$S/answer-for-step.sh"
# The three usage lines, one per form (#965 adds the capture forms).
USAGE=(
  'answer-for-step.sh: usage: answer-for-step.sh <project> <issue> <step> [--blocking | --notify-only]'
  'answer-for-step.sh: usage: answer-for-step.sh <project> --capture <slug> <step>'
  'answer-for-step.sh: usage: answer-for-step.sh <project> --capture <slug> --acted <NN>'
)

@test "door: answer-for-step.sh is tracked 100755" {
  run git -C "$PLUGIN_ROOT" ls-files -s scripts/answer-for-step.sh
  [ "$status" -eq 0 ]
  [[ "$output" == 100755\ * ]]
}

@test "door: each flag prints its literal line" {
  _answered improve 01 a
  _answered improve 02 b notify
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/02-improve.md${TAB}b" ]
  [ "$stderr" = "" ]
  [ "$("$DOOR" toy Issue-7 improve | wc -l)" -eq 1 ]
  run --separate-stderr "$DOOR" toy Issue-7 improve --blocking
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
  [ "$stderr" = "" ]
  run --separate-stderr "$DOOR" toy Issue-7 improve --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/02-improve.md${TAB}b" ]
  [ "$stderr" = "" ]
  # A flag ahead of the positionals reads the same.
  run --separate-stderr "$DOOR" --blocking toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
  [ "$stderr" = "" ]
}

@test "door: the issue and the step come from argv, not from the active issue" {
  local d8="$DEVDOC/Issue-8"
  _answered improve 01 a
  _rec "$d8" improve 01
  _block "$d8/questions/01-improve.md" b "(none)" 2026-11-28T10:00:00-05:00
  grep -q '^active_issue = "Issue-7"$' "$DA_HOME/state/toy.toml"
  run --separate-stderr "$DOOR" toy Issue-8 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$d8/questions/01-improve.md${TAB}b" ]
  [ "$stderr" = "" ]
  # A session pinned to Issue-7 still reads the issue it names.
  DEVAGENT_ACTIVE_PROJECT=toy DEVAGENT_ACTIVE_ISSUE=Issue-7 run --separate-stderr "$DOOR" toy Issue-8 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$d8/questions/01-improve.md${TAB}b" ]
  # Another step of the same issue has no answer (the fixture's Issue-8
  # checklist gains a prune row: the door refuses a step it does not name).
  printf '%s\n' '- [~]  5. improve' '- [ ]  6. prune' '' '## Log' > "$d8/checklist.md"
  run --separate-stderr "$DOOR" toy Issue-8 prune
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
}

@test "door: no answer and an acted-on answer print nothing and exit 0" {
  # No questions/ directory: not one byte on stdout, and none is made.
  [ ! -e "$D/questions" ]
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
  [ "$("$DOOR" toy Issue-7 improve | wc -c)" -eq 0 ]
  [ ! -e "$D/questions" ]
  # An open record.
  _rec "$D" improve 01
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
  # An unfinished answer.
  _block "$D/questions/01-improve.md" a "(none)"
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
  # Finished, it is the line; once it is acted on, nothing again.
  printf 'Done:        2026-11-28T10:00:00-05:00\n' >> "$D/questions/01-improve.md"
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
  "$S/checklist-log.sh" "$D" improve "acted on question 01 (a)"
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
}

@test "door: a held comment's waiting answer is named on stderr" {
  local own="$D/questions/01-improve.md${TAB}a" kind
  local line='answer-for-step.sh: question 02 is a held comment'"'"'s (posts/01-comment.md) and is answered; run post.sh toy Issue-7 --resume first'
  _answered improve 01 a
  # a step with no posts
  run --separate-stderr "$DOOR" toy Issue-7 improve --blocking
  [ "$status" -eq 0 ]
  [ "$output" = "$own" ]
  [ "$stderr" = "" ]
  mkdir -p "$D/posts"
  for kind in comment edit-body; do
    printf 'State:       held\nQuestion:    02\n' > "$D/posts/01-$kind.state"
    _post_rec 02 "posts/01-$kind.md" release
    run --separate-stderr "$DOOR" toy Issue-7 improve --blocking
    [ "$status" -eq 0 ]
    [ "$output" = "$own" ]
    # an edit's answer waits for #1374, so nothing names it
    if [ "$kind" = comment ]; then [ "$stderr" = "$line" ]; else [ "$stderr" = "" ]; fi
  done
  _post_rec 02 posts/01-comment.md release
  # a post that is not held has nothing to resume
  printf 'State:       dropped\nQuestion:    02\n' > "$D/posts/01-comment.state"
  run --separate-stderr "$DOOR" toy Issue-7 improve --blocking
  [ "$output" = "$own" ]
  [ "$stderr" = "" ]
  printf 'State:       held\nQuestion:    02\n' > "$D/posts/01-comment.state"
  "$S/checklist-log.sh" "$D" improve "acted on question 02 (release)"
  run --separate-stderr "$DOOR" toy Issue-7 improve --blocking
  [ "$status" -eq 0 ]
  [ "$output" = "$own" ]
  [ "$stderr" = "" ]
}

@test "door: it answers with the marker set and on a quarantined issue, and writes nothing" {
  local want="$D/questions/01-improve.md${TAB}a" before refused
  _answered improve 01 a
  before="$(_snap)"
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  [ "$(_snap)" = "$before" ]
  # The unattended marker set (the marker's one reader agrees it is).
  DEVAGENT_UNATTENDED=1 run bash -c 'source "$PLUGIN_ROOT/scripts/lib/paths.sh"; devagent_unattended'
  [ "$status" -eq 0 ]
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  [ "$stderr" = "" ]
  [ "$(_snap)" = "$before" ]
  # A quarantined issue: a guarded script refuses it, and the door answers.
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#7\nreason screen\nevent ? ?\n' > "$D/QUARANTINE"
  refused="$(bash -c 'source "$1"; trust_exit_code quarantine-refused' _ "$S/lib/refusals.sh")"
  [[ "$refused" =~ ^[0-9]+$ ]]
  run "$S/checklist-log.sh" "$D" improve "a guarded script is refused"
  [ "$status" -eq "$refused" ]
  before="$(_snap)"
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  [ "$stderr" = "" ]
  [ "$(_snap)" = "$before" ]
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  [ "$stderr" = "" ]
  [ "$(_snap)" = "$before" ]
}

# _usage_error <args...>: the door run with <args> exits 2 with the three usage
# lines alone on stderr, an empty stdout and nothing written; counts the leg.
_usage_error() {
  run --separate-stderr "$DOOR" "$@"
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr: $*" >&2; return 1; }
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 3 ]
  [ "${stderr_lines[0]}" = "${USAGE[0]}" ]
  [ "${stderr_lines[1]}" = "${USAGE[1]}" ]
  [ "${stderr_lines[2]}" = "${USAGE[2]}" ]
  [ "$(_snap)" = "$BEFORE" ] || { echo "wrote: $*" >&2; return 1; }
  LEGS=$((LEGS + 1))
}

@test "door: each usage error exits 2 with an empty stdout" {
  _answered improve 01 a
  # The well-formed call answers; each call below differs from it in one way.
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
  BEFORE="$(_snap)"
  LEGS=0
  # Two positionals.
  _usage_error toy Issue-7
  # Four positionals.
  _usage_error toy Issue-7 improve prune
  # An unknown flag. In the step's place it leaves three words, so only the
  # rule against an unknown flag can refuse it.
  _usage_error toy Issue-7 --x
  # Both flags.
  _usage_error toy Issue-7 improve --blocking --notify-only
  # An issue id holding `/` (one that would resolve to the same directory).
  [ -d "$DEVDOC/../devdoc/Issue-7" ]
  _usage_error toy ../devdoc/Issue-7 improve
  # An unknown project.
  _usage_error nope Issue-7 improve
  # An issue with no directory.
  [ ! -e "$DEVDOC/Issue-9" ]
  _usage_error toy Issue-9 improve
  # An empty step: three words, the third of them empty.
  _usage_error toy Issue-7 ""
  # A step the issue's checklist does not name (a misspelling).
  _usage_error toy Issue-7 improvee
  [ "$LEGS" -eq 9 ]
  # The capture forms (#965). The well-formed read answers, and --acted is
  # not run here: each call below differs from one of the two in one way.
  _cap
  _canswered 01 a
  run --separate-stderr "$DOOR" toy --capture idea crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CREC${TAB}a" ]
  BEFORE="$(_snap)"
  LEGS=0
  # --capture idea with no step, and with two.
  _usage_error toy --capture idea
  _usage_error toy --capture idea crrf premise
  # A capture read with a flag of the issue form.
  _usage_error toy --capture idea crrf --blocking
  _usage_error toy --capture idea crrf --notify-only
  # --acted beside a step, and beside a flag of the issue form.
  _usage_error toy --capture idea crrf --acted 01
  _usage_error toy --capture idea --acted 01 --blocking
  # --acted with a number of one digit, of five, that is no number, and none.
  _usage_error toy --capture idea --acted 1
  _usage_error toy --capture idea --acted 12345
  _usage_error toy --capture idea --acted crrf
  _usage_error toy --capture idea --acted
  # A slug that names no capture of the project, one that leads back to the
  # capture through `..`, an empty one and none.
  [ ! -e "$DEVDOC/Captures/nope" ]
  _usage_error toy --capture nope crrf
  _usage_error toy --capture nope --acted 01
  [ -d "$DEVDOC/Captures/../Captures/idea" ]
  _usage_error toy --capture ../Captures/idea crrf
  _usage_error toy --capture "" crrf
  _usage_error toy --capture
  # --acted in the issue form, with the step and in its place.
  _usage_error toy Issue-7 improve --acted 01
  _usage_error toy Issue-7 --acted 01
  # --capture twice, --acted twice, and an issue beside --capture.
  _usage_error toy --capture idea --capture idea crrf
  _usage_error toy --capture idea --acted 01 --acted 01
  _usage_error toy Issue-7 --capture idea crrf
  # An unknown flag, and an unknown project in each form.
  _usage_error toy --capture idea crrf --x
  _usage_error nope --capture idea crrf
  _usage_error nope --capture idea --acted 01
  # A step that is no step name: an upper-case letter, a digit first, the run
  # beside the name, an empty one, and 65 characters where 64 are read.
  _usage_error toy --capture idea Crrf
  _usage_error toy --capture idea 9x
  _usage_error toy --capture idea "crrf r3"
  _usage_error toy --capture idea ""
  run --separate-stderr "$DOOR" toy --capture idea "$(printf 'a%.0s' $(seq 1 64))"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
  _usage_error toy --capture idea "$(printf 'a%.0s' $(seq 1 65))"
  [ "$LEGS" -eq 28 ]
}

# _reap_answered: a done notify-only answer (01, option a) at reap, a step that
# is no row of Issue-7's checklist, written as hold.sh writes such a record:
# `Step:        - reap`. Sets REAP.
_reap_answered() {
  _lib
  _q "$BATS_TEST_TMPDIR/q.md"
  REAP="$D/questions/01-reap.md"
  mkdir -p "$D/questions"
  question_render "$BATS_TEST_TMPDIR/q.md" toy Issue-7 reap - r "(none)" 01 t > "$REAP"
  question_mark_nonblocking "$REAP"
  [ "$(sed -n 3p "$REAP")" = "Step:        - reap" ]
  _block "$REAP" a "(none)" 2026-11-28T10:00:00-05:00
  ! checklist_active_step_state_by_name "$CK" reap || false
}

@test "door: a notify-only answer at reap is read through the door" {
  # #965: a notify-only question may be asked at a step that is no row, so
  # --notify-only takes any step name where the other forms want a row.
  local before
  _reap_answered
  before="$(_snap)"
  run --separate-stderr "$DOOR" toy Issue-7 reap --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "$REAP${TAB}a" ]
  [ "$stderr" = "" ]
  [ "$(_snap)" = "$before" ]
  # The flag ahead of the positionals reads the same.
  run --separate-stderr "$DOOR" --notify-only toy Issue-7 reap
  [ "$status" -eq 0 ]
  [ "$output" = "$REAP${TAB}a" ]
  # A step name nothing was asked at has no answer: exit 0 and nothing.
  run --separate-stderr "$DOOR" toy Issue-7 premise --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
  # A row of the checklist is read as before.
  _answered improve 02 b notify
  run --separate-stderr "$DOOR" toy Issue-7 improve --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/02-improve.md${TAB}b" ]
  # Once reap has logged that it acted, its answer is not returned again.
  "$S/checklist-log.sh" "$D" reap "acted on question 01 (a)"
  run --separate-stderr "$DOOR" toy Issue-7 reap --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
}

@test "door: --blocking at reap is still a usage error" {
  _reap_answered
  # The reader itself has the answer: only the door's check stands in the way.
  [ "$(answer_for_step "$D" reap)" = "$REAP${TAB}a" ]
  BEFORE="$(_snap)"
  LEGS=0
  # A step the checklist does not name, with --blocking and with no flag.
  _usage_error toy Issue-7 reap --blocking
  _usage_error toy Issue-7 reap
  # --notify-only takes a step name, not any word: an upper-case letter, a
  # digit first, a `_`, a blank inside, and 65 characters.
  _usage_error toy Issue-7 Reap --notify-only
  _usage_error toy Issue-7 9x --notify-only
  _usage_error toy Issue-7 re_ap --notify-only
  _usage_error toy Issue-7 "re ap" --notify-only
  _usage_error toy Issue-7 "$(printf 'a%.0s' $(seq 1 65))" --notify-only
  [ "$LEGS" -eq 7 ]
  # 64 characters is a step name: read, with no answer.
  run --separate-stderr "$DOOR" toy Issue-7 "$(printf 'a%.0s' $(seq 1 64))" --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
}

@test "door: a project whose devdoc_dir is empty exits 1 with an empty stdout" {
  local before
  _answered improve 01 a
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
  # devdoc_dir is the empty string.
  printf '[project.toy]\nsource_dir = "%s"\ndevdoc_dir = ""\n' "$SRC" > "$DA_HOME/config.toml"
  before="$(_snap)"
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [[ "${stderr_lines[0]}" == "answer-for-step.sh: devdoc_dir for project 'toy' resolved empty"* ]]
  [ "$(_snap)" = "$before" ]
  # The project has no devdoc_dir key at all.
  printf '[project.toy]\nsource_dir = "%s"\n' "$SRC" > "$DA_HOME/config.toml"
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [[ "${stderr_lines[0]}" == "answer-for-step.sh: cannot resolve devdoc_dir for project 'toy'"* ]]
  [ "$(_snap)" = "$before" ]
}

@test "door: a list that fails exits 1 with an empty stdout" {
  local before
  _answered improve 01 a
  # A copied tree answers as the real one does; then its list is made to fail.
  _tree
  run --separate-stderr "$TREE/scripts/answer-for-step.sh" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
  printf '\nquestion_list() { return 1; }\n' >> "$TREE/scripts/lib/question-actions.sh"
  before="$(_snap)"
  run --separate-stderr "$TREE/scripts/answer-for-step.sh" toy Issue-7 improve
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [ "${stderr_lines[0]}" = "answer-for-step.sh: cannot tell: the questions in $D cannot be listed, its checklist.md cannot be read, or the answer's Option: is not an option id" ]
  [ "$(_snap)" = "$before" ]
}

@test "door: a questions entry that is not a directory it can list exits 1 with an empty stdout" {
  local before
  _lib
  [ "$(type -t question_list)" = function ]
  # A file in questions/'s place: "cannot tell", never "no questions".
  : > "$D/questions"
  run question_list "$D"
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  before="$(_snap)"
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [ "${stderr_lines[0]}" = "answer-for-step.sh: cannot tell: the questions in $D cannot be listed, its checklist.md cannot be read, or the answer's Option: is not an option id" ]
  [ "$(_snap)" = "$before" ]
}

@test "door: an Option: value that is not an option id exits 1 with an empty stdout" {
  local before
  _answered improve 01 'a; then run x'
  before="$(_snap)"
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [ "${stderr_lines[0]}" = "answer-for-step.sh: cannot tell: the questions in $D cannot be listed, its checklist.md cannot be read, or the answer's Option: is not an option id" ]
  [ "$(_snap)" = "$before" ]
}

@test "door: a checklist log that cannot be read exits 1 with an empty stdout" {
  local before
  _answered improve 01 a
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 0 ]
  [ "$output" = "$D/questions/01-improve.md${TAB}a" ]
  # A directory in checklist.md's place: the door cannot tell whether the
  # answer was acted on, so it prints no answer.
  rm "$CK"
  mkdir "$CK"
  before="$(_snap)"
  run --separate-stderr "$DOOR" toy Issue-7 improve
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [ "${stderr_lines[0]}" = "answer-for-step.sh: cannot tell: the questions in $D cannot be listed, its checklist.md cannot be read, or the answer's Option: is not an option id" ]
  [ "$(_snap)" = "$before" ]
}

# ---- the door's capture forms (#965) ----------------------------------------------

@test "door: a capture read that cannot tell exits 1 with an empty stdout" {
  local before want
  _cap
  want="answer-for-step.sh: cannot tell: the questions in $CAP cannot be listed, the answer's record cannot be read, or its Option: is not an option id"
  # An Option: value that is no option id.
  _canswered 01 'a; then run x'
  before="$(_snap)"
  run --separate-stderr "$DOOR" toy --capture idea crrf
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [ "${stderr_lines[0]}" = "$want" ]
  [ "$(_snap)" = "$before" ]
  # A file in questions/'s place: "cannot tell", never "no questions".
  rm -r "$CAP/questions"
  : > "$CAP/questions"
  before="$(_snap)"
  run --separate-stderr "$DOOR" toy --capture idea crrf
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [ "${stderr_lines[0]}" = "$want" ]
  [ "$(_snap)" = "$before" ]
}

# _cannot_act <NN>: the door's --acted for question <NN> of the capture $SLUG
# exits 1 with its one `cannot` line and an empty stdout, and writes nothing.
_cannot_act() {
  local before
  before="$(_snap)"
  run --separate-stderr "$DOOR" toy --capture "$SLUG" --acted "$1"
  [ "$status" -eq 1 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 1 ]
  [ "${stderr_lines[0]}" = "answer-for-step.sh: cannot record that question $1 was acted on: the questions in $CAP cannot be listed or hold no done record of that number, the question lock is busy, or the record cannot be written" ]
  [ "$(_snap)" = "$before" ] || { echo "wrote: --acted $1" >&2; return 1; }
}

@test "door: --acted with no done record of the number exits 1 with one cannot line and writes nothing" {
  _cap
  # A capture with no questions/: none is made.
  _cannot_act 01
  [ ! -e "$CAP/questions" ]
  # An open record, a number with no record, and an unfinished answer.
  _crec 01
  _cannot_act 01
  _cannot_act 02
  _block "$CREC" a "(none)"
  _cannot_act 01
  [ "$(ls -A "$CAP/questions")" = "01-crrf.md" ]
  # Finished, the same call marks it: exit 0, nothing printed.
  printf 'Done:        2026-12-09T10:35:00-05:00\n' >> "$CREC"
  run --separate-stderr "$DOOR" toy --capture idea --acted 01
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$stderr" = "" ]
  [[ "$(tail -n 1 "$CREC")" =~ $ACTED_RE ]]
  [ "$(ls -A "$CAP/questions")" = "01-crrf.md" ]
  # A file in questions/'s place.
  _cap other
  : > "$CAP/questions"
  _cannot_act 01
}

@test "door: --acted under a busy lock exits 1 after the lock's own line and writes nothing" {
  local before
  _cap
  _canswered 01 a
  # A copied tree whose lock is always busy: the wait itself is the library's
  # (tests/lib_question.bats), and answer_acted's is in the test above.
  _tree
  printf '\nquestion_lock() { printf "hold: lock busy: %%s\\n" "$1/questions/.lock" >&2; return 1; }\n' >> "$TREE/scripts/lib/question-actions.sh"
  before="$(_snap)"
  run --separate-stderr "$TREE/scripts/answer-for-step.sh" toy --capture idea --acted 01
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
  [ "${#stderr_lines[@]}" -eq 2 ]
  [ "${stderr_lines[0]}" = "hold: lock busy: $CAP/questions/.lock" ]
  [ "${stderr_lines[1]}" = "answer-for-step.sh: cannot record that question 01 was acted on: the questions in $CAP cannot be listed or hold no done record of that number, the question lock is busy, or the record cannot be written" ]
  [ "$(_snap)" = "$before" ]
}

@test "door: --acted ended by a signal while it holds the lock leaves no lock" {
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) skip "a signal sent to a waiting shell is not relied on under Git Bash" ;; esac
  local shim="$BATS_TEST_TMPDIR/shim" mark="$BATS_TEST_TMPDIR/in-lock" go="$BATS_TEST_TMPDIR/go" real pid
  _cap
  _canswered 01 a
  # A date that waits once the lock is there (until the test lets it go, ten
  # seconds at most), so the door is ended inside the lock.
  real="$(command -v date)"
  mkdir -p "$shim"
  cat > "$shim/date" <<SH
#!/usr/bin/env bash
if [ -e "$CAP/questions/.lock" ]; then
  : > "$mark"
  for i in \$(seq 1 100); do
    [ ! -e "$go" ] || break
    sleep 0.1
  done
fi
exec "$real" "\$@"
SH
  chmod +x "$shim/date"
  PATH="$shim:$PATH" "$DOOR" toy --capture idea --acted 01 &
  pid=$!
  for _ in $(seq 1 100); do
    [ ! -e "$mark" ] || break
    sleep 0.1
  done
  [ -e "$mark" ]
  [ -f "$CAP/questions/.lock" ]
  kill -TERM "$pid"
  wait "$pid" 2>/dev/null || true
  : > "$go"
  # The EXIT trap removed the lock this process took, and no mark was written.
  [ ! -e "$CAP/questions/.lock" ]
  ( _lib; [ -z "$(question_answer_value "$CREC" Acted)" ] )
  [ "$(ls -A "$CAP/questions")" = "01-crrf.md" ]
}

@test "door: a project whose devdoc_dir is empty exits 1 in both capture forms" {
  local before form
  _cap
  _canswered 01 a
  run --separate-stderr "$DOOR" toy --capture idea crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CREC${TAB}a" ]
  printf '[project.toy]\nsource_dir = "%s"\ndevdoc_dir = ""\n' "$SRC" > "$DA_HOME/config.toml"
  before="$(_snap)"
  for form in crrf "--acted 01"; do
    # shellcheck disable=SC2086  # the form is one word or two
    run --separate-stderr "$DOOR" toy --capture idea $form
    [ "$status" -eq 1 ] || { echo "$form: rc=$status out=$output err=$stderr" >&2; return 1; }
    [ "$output" = "" ]
    [ "${#stderr_lines[@]}" -eq 1 ]
    [[ "${stderr_lines[0]}" == "answer-for-step.sh: devdoc_dir for project 'toy' resolved empty"* ]]
    [ "$(_snap)" = "$before" ]
  done
}

# ---- question_action_perform_held: the perform under a caller's lock ---------------

# _tags: the test-only `probe` tag (its perform appends one line to $PROBE_LOG
# on every call) and a second tag, `witness`. Its check accepts any value; its
# perform appends `lock` or `no lock` to $WITNESS_LOG, as questions/.lock
# exists or not while it runs, and returns $WITNESS_RC (0 unless a test sets it).
_tags() {
  _lib
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/tests/fixtures/hold/test-tag.sh"
  export PROBE_LOG="$BATS_TEST_TMPDIR/probe.log"
  export WITNESS_LOG="$BATS_TEST_TMPDIR/witness.log"
  _witness_check() { return 0; }
  _witness_perform() {
    if [ -e "$D/questions/.lock" ]; then echo lock; else echo "no lock"; fi >> "$WITNESS_LOG"
    return "${WITNESS_RC:-0}"
  }
  question_action_register witness _witness_check _witness_perform
}

@test "registry: the held perform runs under a caller's lock, once per question" {
  _tags
  [ "$(type -t question_action_perform_held)" = function ]
  question_lock "$D"
  [ -f "$D/questions/.lock" ]
  # Twice for question 01: one perform, its marker, and no wait on the lock.
  run --separate-stderr question_action_perform_held probe ok toy Issue-7 01
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"lock busy"* ]]
  run --separate-stderr question_action_perform_held probe ok toy Issue-7 01
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"lock busy"* ]]
  [ "$(wc -l < "$PROBE_LOG")" -eq 1 ]
  [ "$(cat "$PROBE_LOG")" = "ok toy Issue-7 01" ]
  [ -e "$D/questions/.performed-01-probe" ]
  # Question 02 is another question: a second perform.
  run --separate-stderr question_action_perform_held probe ok toy Issue-7 02
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"lock busy"* ]]
  [ "$(wc -l < "$PROBE_LOG")" -eq 2 ]
  [ -e "$D/questions/.performed-02-probe" ]
  # The lock is still the caller's to release.
  [ -f "$D/questions/.lock" ]
  question_unlock
  [ ! -e "$D/questions/.lock" ]
  # Called with no lock held, it takes none: the action runs with none.
  run question_action_perform_held witness x toy Issue-7 03
  [ "$status" -eq 0 ]
  [ "$(cat "$WITNESS_LOG")" = "no lock" ]
}

@test "registry: the held perform keeps the perform's statuses and shares its marker with the locking entry" {
  _tags
  question_lock "$D"
  # An unregistered tag is 2; a number that is not two to four digits is 1.
  run question_action_perform_held nosuchtag x toy Issue-7 01
  [ "$status" -eq 2 ]
  run question_action_perform_held probe ok toy Issue-7 1
  [ "$status" -eq 1 ]
  # A value the tag's check refuses is 1: no perform and no marker.
  run question_action_perform_held probe no toy Issue-7 01
  [ "$status" -eq 1 ]
  [ ! -e "$PROBE_LOG" ]
  [ ! -e "$D/questions/.performed-01-probe" ]
  # A perform that fails returns its status and leaves no marker.
  WITNESS_RC=7 run question_action_perform_held witness x toy Issue-7 01
  [ "$status" -eq 7 ]
  [ "$(cat "$WITNESS_LOG")" = lock ]
  [ ! -e "$D/questions/.performed-01-witness" ]
  # The number is padded to two digits for the perform and the marker.
  run question_action_perform_held probe ok toy Issue-7 003
  [ "$status" -eq 0 ]
  [ "$(cat "$PROBE_LOG")" = "ok toy Issue-7 03" ]
  [ -e "$D/questions/.performed-03-probe" ]
  [ -f "$D/questions/.lock" ]
  question_unlock
  # The locking entry finds the held entry's marker, and the held entry the
  # locking entry's: neither performs a second time.
  run question_action_perform probe ok toy Issue-7 03
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$PROBE_LOG")" -eq 1 ]
  run question_action_perform probe ok toy Issue-7 04
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$PROBE_LOG")" -eq 2 ]
  question_lock "$D"
  run --separate-stderr question_action_perform_held probe ok toy Issue-7 04
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$PROBE_LOG")" -eq 2 ]
  question_unlock
}

@test "registry: the locking perform holds the lock for the action, returns its status, and takes no lock when a check fails" {
  _tags
  # A failing action through the locking entry: it ran under the lock, its
  # status comes back, no marker is written and the lock is released.
  WITNESS_RC=7 run question_action_perform witness x toy Issue-7 01
  [ "$status" -eq 7 ]
  [ "$(cat "$WITNESS_LOG")" = lock ]
  [ ! -e "$D/questions/.performed-01-witness" ]
  [ ! -e "$D/questions/.lock" ]
  # Succeeding, it writes the marker and releases the lock.
  run question_action_perform witness x toy Issue-7 01
  [ "$status" -eq 0 ]
  [ "$(cat "$WITNESS_LOG")" = "lock"$'\n'"lock" ]
  [ -e "$D/questions/.performed-01-witness" ]
  [ ! -e "$D/questions/.lock" ]
  # With the lock held by this shell, a call that fails one of the three
  # checks ahead of the lock returns at once and silently: it never asks for
  # the lock.
  question_lock "$D"
  # The tag is not registered.
  run --separate-stderr question_action_perform nosuchtag x toy Issue-7 02
  [ "$status" -eq 2 ]
  [ "$stderr" = "" ]
  # The number is not two to four digits.
  run --separate-stderr question_action_perform probe ok toy Issue-7 2
  [ "$status" -eq 1 ]
  [ "$stderr" = "" ]
  # The issue directory does not resolve (no issue is named).
  run --separate-stderr question_action_perform probe ok toy "" 02
  [ "$status" -eq 1 ]
  [ "$stderr" = "" ]
  [ ! -e "$PROBE_LOG" ]
  [ "$(cat "$D/questions/.lock")" = "$_QUESTION_LOCK_PID" ]
  question_unlock
  [ ! -e "$D/questions/.lock" ]
}
