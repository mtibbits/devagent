#!/usr/bin/env bats
# Not gitbash-tagged: tagging this file is #1188's (#1197's sharding has
# landed). Its Windows evidence is the hand-run file in the issue directory.
# tests/question-state.bats — #1244: what a question's state does to the
# commands around it. An unfinished answer (a `## Answer` block with no
# `Done:` line) is never asked again: for a blocking record of the step, picked
# by its file name, hold.sh refuses the step (`unfinished`) and next.sh stops
# before it dispatches (`UNFINISHED ANSWER:`). A record that cannot be read
# refuses and stops the same way (`unreadable`, `UNREADABLE QUESTION:`), and an
# answered question STUCK prints its finish line in place of the hold lines.
# Every refusal asserts the exact code, the refusal line and a byte-identical
# `_snap`. Every answer here is a block written by hand (_block); no test runs
# answer.sh, which is #964's.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

setup_file() {
  OQ="$(bash -c 'source "$1"; trust_exit_code operator-question' _ "$PLUGIN_ROOT/scripts/lib/refusals.sh")"
  [[ "$OQ" =~ ^[0-9]+$ ]]
  export OQ
}

setup() {
  setup_tmp_devagent_home
  _toy
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"

# The pointer printed where a STUCK has no answer line to build a finish line from.
FALLBACK="(no answer line; read the STUCK's ## How to answer section)"

# _held: Issue-7 held on a real question (hold.sh, unattended), so parked.
_held() {
  _q "$BATS_TEST_TMPDIR/q.md"
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step improve --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 0 ] || { echo "hold rc=$status out=$output" >&2; return 1; }
  [ "$(head -1 "$D/STUCK")" = "Kind:        question" ]
  grep -q '^\[parked\]' "$DA_HOME/state/toy.toml"
  grep -q '^Issue-7 = ' "$DA_HOME/state/toy.toml"
}

# _held_active: the same hold through a staged tree whose park.sh refuses, so
# Issue-7 stays the active issue.
_held_active() {
  _tree
  printf '#!/usr/bin/env bash\nexit 11\n' > "$TREE/scripts/park.sh"
  _q "$BATS_TEST_TMPDIR/q.md"
  DEVAGENT_UNATTENDED=1 run "$TREE/scripts/hold.sh" toy Issue-7 --step "${1:-improve}" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 11 ] || { echo "hold rc=$status out=$output" >&2; return 1; }
  [ "$(head -1 "$D/STUCK")" = "Kind:        question" ]
  grep -q '^active_issue = "Issue-7"$' "$DA_HOME/state/toy.toml"
}

# _at_commit: rows 5 improve and 6 prune done, so commit is the first unchecked row.
_at_commit() {
  sed -i -e 's/^- \[~\]  5\. improve/- [x]  5. improve/' -e 's/^- \[ \]  6\. prune/- [x]  6. prune/' "$CK"
}

# _step <hold 0|1> <exit>: stage a tree whose scripts/commit.sh is the fixture
# step. Sets TREE, COUNTER and QF.
_step() {
  _tree
  COUNTER="$BATS_TEST_TMPDIR/counter"
  QF="$BATS_TEST_TMPDIR/q.md"
  _q "$QF"
  sed -e "s|@COUNTER@|$COUNTER|" -e "s|@HOLD@|$1|" -e "s|@EXIT@|$2|" -e "s|@QFILE@|$QF|" \
    "$PLUGIN_ROOT/tests/fixtures/hold/holding-step.sh" > "$TREE/scripts/commit.sh"
  chmod +x "$TREE/scripts/commit.sh"
  : > "$COUNTER"
  _at_commit
}

_runs() { wc -l < "$COUNTER" | tr -d ' '; }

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

# _fresh: a new _toy, so a leg never sees what the leg before it wrote.
_fresh() {
  rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
  _toy
}

# _unfinished_lines <path> <finish line>: the UNFINISHED ANSWER block, whole.
_unfinished_lines() {
  printf '%s\n' "UNFINISHED ANSWER: $1" "  Finish:   $2"
}

# _refusal <id> <rule>: hold.sh's refusal line, whole.
_refusal() { printf 'hold.sh: refused (%s): %s\n' "$1" "$2"; }

UNFINISHED_RULE='the step has an unfinished answer; finish it with /devagent:answer … --finish'

# _leaving_step <exit>: stage a tree whose scripts/commit.sh, when run, leaves
# an unfinished record for commit (question 01) and exits <exit>. Nothing is
# under questions/ until it runs. Sets TREE, COUNTER and REC.
_leaving_step() {
  _step 0 "$1"
  _rec "$D" commit 01
  REC="$D/questions/01-commit.md"
  _block "$REC" a "(none)"
  mv "$REC" "$BATS_TEST_TMPDIR/unfinished.md"
  rmdir "$D/questions"
  cat > "$TREE/scripts/commit.sh" <<EOF
#!/usr/bin/env bash
printf 'run\n' >> '$COUNTER'
mkdir -p '$D/questions'
cp '$BATS_TEST_TMPDIR/unfinished.md' '$REC'
exit $1
EOF
}

# ---- the finish line ---------------------------------------------------------

@test "question_finish_line: the --finish line for a number, and with no number the fallback and status 1" {
  _lib
  [ "$(type -t question_finish_line)" = function ]
  run question_finish_line toy Issue-7 01
  [ "$status" -eq 0 ]
  [ "$output" = "/devagent:answer toy Issue-7 01 --finish" ]
  run question_finish_line toy Issue-7 ""
  [ "$status" -eq 1 ]
  [ "$output" = "$FALLBACK" ]
  run question_finish_line
  [ "$status" -eq 1 ]
  [ "$output" = "$FALLBACK" ]
}

@test "hold_refuse: its finish line and its fallback are question_finish_line's, built from the STUCK's answer line" {
  _held
  _block "$D/STUCK" a "(none)"
  # A stand-in builder that prints what it was given: hold_refuse's third line
  # is whatever the builder prints.
  # shellcheck disable=SC2016  # expanded by the bash -c shell, not here
  local call='
    for l in paths io checklist question-actions; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    question_finish_line() { printf "built <%s> <%s> <%s>\n" "${1-}" "${2-}" "${3-}"; [ -n "${3-}" ]; }
    hold_refuse "$1" "$2"'
  run --separate-stderr bash -c "$call" _ resume "$D"
  [ "$status" -eq "$OQ" ]
  [ "$(sed -n 3p <<<"$stderr")" = "  Answer:   built <toy> <Issue-7> <01>" ]
  sed -i '/^## How to answer$/,$d' "$D/STUCK"
  run --separate-stderr bash -c "$call" _ resume "$D"
  [ "$status" -eq "$OQ" ]
  [ "$(sed -n 3p <<<"$stderr")" = "  Answer:   built <> <> <>" ]
}

# ---- hold.sh: an unfinished answer is not asked again -----------------------

@test "hold: a step with an unfinished answer is refused unfinished in both modes and nothing is written" {
  _q "$BATS_TEST_TMPDIR/q.md"
  _rec "$D" improve 01
  _block "$D/questions/01-improve.md" a "(none)"
  local before marker n=0
  before="$(_snap)"
  for marker in "" 1; do
    DEVAGENT_UNATTENDED="$marker" run --separate-stderr "$S/hold.sh" toy Issue-7 --step improve --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [ "$stderr" = "$(_refusal unfinished "$UNFINISHED_RULE")" ]
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
  # --no-ask with no question file: the unfinished record is not "no question".
  run --separate-stderr "$S/hold.sh" toy Issue-7 --step improve --no-ask
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$stderr" = "$(_refusal unfinished "$UNFINISHED_RULE")" ]
  [ "$(_snap)" = "$before" ]
}

@test "hold: an unfinished notify-only record does not refuse the hold" {
  _q "$BATS_TEST_TMPDIR/q.md"
  _rec "$D" improve 01 notify
  _block "$D/questions/01-improve.md" a "(none)"
  grep -q '^Blocking:    no$' "$D/questions/01-improve.md"
  run --separate-stderr "$S/hold.sh" toy Issue-7 --step improve --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ]
  [ "$output" = "$D/questions/02-improve.md" ]
  [[ "$stderr" != *unfinished* ]]
}

@test "hold: a done answer for the step does not refuse the hold" {
  _q "$BATS_TEST_TMPDIR/q.md"
  _rec "$D" improve 01
  _block "$D/questions/01-improve.md" a "(none)" t
  run --separate-stderr "$S/hold.sh" toy Issue-7 --step improve --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ]
  [ "$output" = "$D/questions/02-improve.md" ]
  [[ "$stderr" != *unfinished* ]]
}

@test "hold: the record's file name, not its Step: header, decides whose unfinished answer it is" {
  _q "$BATS_TEST_TMPDIR/q.md"
  _rec "$D" commit 01
  mv "$D/questions/01-commit.md" "$D/questions/01-improve.md"
  grep -q '^Step:        12 commit$' "$D/questions/01-improve.md"
  _block "$D/questions/01-improve.md" a "(none)"
  local before
  before="$(_snap)"
  run --separate-stderr "$S/hold.sh" toy Issue-7 --step improve --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 2 ]
  [ "$stderr" = "$(_refusal unfinished "$UNFINISHED_RULE")" ]
  [ "$(_snap)" = "$before" ]
  # commit, the step the header names, is not refused on its account.
  run --separate-stderr "$S/hold.sh" toy Issue-7 --step commit --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ]
  [ "$output" = "$D/questions/02-commit.md" ]
}

@test "hold: an unreadable record is refused unreadable in both modes and nothing is written" {
  _q "$BATS_TEST_TMPDIR/q.md"
  mkdir -p "$D/questions/01-commit.md"
  local before marker n=0
  before="$(_snap)"
  for marker in "" 1; do
    DEVAGENT_UNATTENDED="$marker" run --separate-stderr "$S/hold.sh" toy Issue-7 --step commit --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [ "$stderr" = "$(_refusal unreadable "cannot read $D/questions/01-commit.md; fix it, then retry")" ]
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

# ---- next.sh: the stop before a step with an unfinished answer --------------

@test "next: an unfinished answer for the current step prints UNFINISHED ANSWER and its finish line, dispatches nothing and exits 0" {
  _step 0 0
  _rec "$D" commit 01
  local rec="$D/questions/01-commit.md" before
  _block "$rec" a "(none)"
  before="$(_snap)"
  run --separate-stderr "$TREE/scripts/next.sh" toy --auto
  [ "$status" -eq 0 ]
  [ "$output" = "$(_unfinished_lines "$rec" "/devagent:answer toy Issue-7 01 --finish")" ]
  [[ "$output" != *dispatch:* ]]
  [[ "$output" != *CHAIN:* ]]
  [ "$(_runs)" = 0 ]
  [ "$(_snap)" = "$before" ]
}

@test "next: with the marker set the same state exits operator-question" {
  _step 0 0
  _rec "$D" commit 01
  local rec="$D/questions/01-commit.md" before
  _block "$rec" a "(none)"
  # An open record and a later unfinished one for the same step: the stop names
  # the lowest-numbered unfinished record, and the open one is not held.
  _rec "$D" commit 02
  _rec "$D" commit 03
  _block "$D/questions/03-commit.md" b "(none)"
  before="$(_snap)"
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$TREE/scripts/next.sh" toy --auto
  [ "$status" -eq "$OQ" ]
  [ "$output" = "$(_unfinished_lines "$rec" "/devagent:answer toy Issue-7 01 --finish")" ]
  [ "$(_runs)" = 0 ]
  [ ! -e "$D/STUCK" ]
  [ "$(_snap)" = "$before" ]
}

@test "next: an unfinished notify-only record does not stop next" {
  local marker n=0
  for marker in "" 1; do
    _fresh
    _step 0 5
    _rec "$D" commit 01 notify
    _block "$D/questions/01-commit.md" a "(none)"
    DEVAGENT_UNATTENDED="$marker" run --separate-stderr "$TREE/scripts/next.sh" toy --auto
    [ "$status" -eq 5 ]
    grep -qxF "dispatch: toy/Issue-7 — step 12 (commit), script-backed" <<<"$output"
    [ "$(_runs)" = 1 ]
    [[ "$output" != *"UNFINISHED ANSWER"* ]]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

@test "next: a done answer for the current step does not stop next" {
  _step 0 5
  _rec "$D" commit 01
  _block "$D/questions/01-commit.md" a "(none)" t
  run --separate-stderr "$TREE/scripts/next.sh" toy --auto
  [ "$status" -eq 5 ]
  [ "$(_runs)" = 1 ]
  [[ "$output" != *"UNFINISHED ANSWER"* ]]
}

@test "next: before a skill-backed step the stop prints no Run line and no CHAIN line" {
  local rec="$D/questions/01-improve.md"
  # The control: with no record the step is handed over, with its CHAIN line.
  run --separate-stderr "$S/next.sh" toy --auto
  [ "$status" -eq 0 ]
  grep -qxF "→ Run /devagent:improve toy" <<<"$output"
  grep -q '^CHAIN: ' <<<"$output"
  _rec "$D" improve 01
  _block "$rec" a "(none)"
  run --separate-stderr "$S/next.sh" toy --auto
  [ "$status" -eq 0 ]
  [ "$output" = "$(_unfinished_lines "$rec" "/devagent:answer toy Issue-7 01 --finish")" ]
}

@test "next: a record named for commit whose header names improve stops commit when unfinished" {
  _step 0 0
  _rec "$D" improve 01
  local rec="$D/questions/01-commit.md"
  mv "$D/questions/01-improve.md" "$rec"
  grep -q '^Step:        5 improve$' "$rec"
  _block "$rec" a "(none)"
  run --separate-stderr "$TREE/scripts/next.sh" toy --auto
  [ "$status" -eq 0 ]
  [ "$output" = "$(_unfinished_lines "$rec" "/devagent:answer toy Issue-7 01 --finish")" ]
  [ "$(_runs)" = 0 ]
}

@test "next: a record named for improve whose header names commit does not stop commit" {
  _step 0 5
  _rec "$D" commit 01
  mv "$D/questions/01-commit.md" "$D/questions/01-improve.md"
  grep -q '^Step:        12 commit$' "$D/questions/01-improve.md"
  _block "$D/questions/01-improve.md" a "(none)"
  run --separate-stderr "$TREE/scripts/next.sh" toy --auto
  [ "$status" -eq 5 ]
  [ "$(_runs)" = 1 ]
  [[ "$output" != *"UNFINISHED ANSWER"* ]]
}

@test "next: an unreadable record for the current step stops with UNREADABLE QUESTION, exit 0 or operator-question with the marker set" {
  _step 0 0
  mkdir -p "$D/questions/01-commit.md"
  local before marker want n=0
  before="$(_snap)"
  for marker in "" 1; do
    want=0
    [ -z "$marker" ] || want="$OQ"
    DEVAGENT_UNATTENDED="$marker" run --separate-stderr "$TREE/scripts/next.sh" toy --auto
    [ "$status" -eq "$want" ]
    [ "$output" = "UNREADABLE QUESTION: $D/questions/01-commit.md" ]
    [ "$(_runs)" = 0 ]
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

# ---- next.sh: the stop after a script step ran -------------------------------

@test "next: a failing script step keeps its exit when it leaves an unfinished record" {
  local marker n=0
  for marker in "" 1; do
    _fresh
    _leaving_step 3
    DEVAGENT_UNATTENDED="$marker" run --separate-stderr "$TREE/scripts/next.sh" toy --auto
    [ "$status" -eq 3 ]
    [ "$(_runs)" = 1 ]
    grep -qxF "UNFINISHED ANSWER: $REC" <<<"$output"
    grep -qxF "  Finish:   /devagent:answer toy Issue-7 01 --finish" <<<"$output"
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

@test "next: a script step that exits 0 and leaves an unfinished record stops the call there, exit 0 or operator-question with the marker set" {
  local marker want n=0
  for marker in "" 1; do
    _fresh
    _leaving_step 0
    want=0
    [ -z "$marker" ] || want="$OQ"
    DEVAGENT_UNATTENDED="$marker" run --separate-stderr "$TREE/scripts/next.sh" toy --auto
    [ "$status" -eq "$want" ]
    [ "$(_runs)" = 1 ]
    grep -qxF "UNFINISHED ANSWER: $REC" <<<"$output"
    [[ "$stderr" != *"did not mark itself"* ]]
    [ ! -e "$D/STUCK" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

# ---- next.sh: an answered question STUCK -------------------------------------

@test "next: an answered question STUCK prints UNFINISHED ANSWER, not OPERATOR QUESTION, runs no hold and exits operator-question in both modes" {
  _tree
  local holds="$BATS_TEST_TMPDIR/holds" fin marker before n=0
  printf '#!/usr/bin/env bash\nprintf "hold\\n" >> "%s"\n' "$holds" > "$TREE/scripts/hold.sh"
  # The control: an unanswered STUCK whose hold line is not logged runs the hold.
  _question_stuck improve 5
  run --separate-stderr "$TREE/scripts/next.sh" toy --auto
  [ "$status" -eq "$OQ" ]
  [ "$(sed -n 1p <<<"$output")" = "OPERATOR QUESTION: toy/Issue-7 is held at step 5 (improve); nothing further is run." ]
  [ "$(wc -l < "$holds")" -eq 1 ]
  rm -f "$holds"
  # Answered: the block alone (unfinished), then with its Done: line (done).
  for fin in "" t; do
    _question_stuck improve 5
    _block "$D/STUCK" a "(none)" "$fin"
    before="$(_snap)"
    for marker in "" 1; do
      DEVAGENT_UNATTENDED="$marker" run --separate-stderr "$TREE/scripts/next.sh" toy --auto
      [ "$status" -eq "$OQ" ]
      [ "$output" = "$(_unfinished_lines "$D/STUCK" "/devagent:answer toy Issue-7 01 --finish")" ]
      [ ! -e "$holds" ]
      [[ "$stderr" != *"hold not completed"* ]]
      [ "$(_snap)" = "$before" ]
      n=$((n + 1))
    done
  done
  [ "$n" -eq 4 ]
}

@test "next: after a real hold the answered STUCK of a still-active issue stops with UNFINISHED ANSWER" {
  _held_active
  _block "$D/STUCK" a "(none)"
  local before
  before="$(_snap)"
  run --separate-stderr "$TREE/scripts/next.sh" toy
  [ "$status" -eq "$OQ" ]
  [ "$output" = "$(_unfinished_lines "$D/STUCK" "/devagent:answer toy Issue-7 01 --finish")" ]
  [ "$(_snap)" = "$before" ]
}

@test "next: an answered question STUCK with no answer line and no number exits operator-question with the fallback finish line" {
  _held
  sed -i '/^## How to answer$/,$d' "$D/STUCK"
  _block "$D/STUCK" a "(none)"
  _lib
  run question_number "$D/STUCK"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  local before marker n=0
  before="$(_snap)"
  for marker in "" 1; do
    DEVAGENT_UNATTENDED="$marker" DEVAGENT_ACTIVE_PROJECT=toy DEVAGENT_ACTIVE_ISSUE=Issue-7 \
      run --separate-stderr "$S/next.sh" toy --auto
    [ "$status" -eq "$OQ" ]
    [ "$output" = "$(_unfinished_lines "$D/STUCK" "$FALLBACK")" ]
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

# ---- the hand remedy -----------------------------------------------------------

@test "remedy: deleting an unfinished record's ## Answer block makes it open, and next prints ASK" {
  _step 0 0
  _rec "$D" commit 01
  local rec="$D/questions/01-commit.md"
  _block "$rec" a "(none)"
  run --separate-stderr "$TREE/scripts/next.sh" toy --auto
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p <<<"$output")" = "UNFINISHED ANSWER: $rec" ]
  # The hand step: delete the block, from its `## Answer` line to the end.
  sed -i '/^## Answer$/,$d' "$rec"
  _lib
  [ "$(question_state "$rec")" = open ]
  run --separate-stderr "$TREE/scripts/next.sh" toy --auto
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p <<<"$output")" = "ASK: $rec" ]
  [ "$(_runs)" = 0 ]
  # The step asks again: hold.sh reuses the record instead of refusing.
  run --separate-stderr "$TREE/scripts/hold.sh" toy Issue-7 --step commit --reason r --question-file "$QF"
  [ "$status" -eq 3 ]
  [ "$output" = "$rec" ]
}
