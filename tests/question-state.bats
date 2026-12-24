#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/question-state.bats — #1244: what a question's state does to the
# commands around it. An unfinished answer (a `## Answer` block with no
# `Done:` line) is never asked again: for a blocking record of the step, picked
# by its file name, hold.sh refuses the step (`unfinished`) and next.sh stops
# before it dispatches (`UNFINISHED ANSWER:`). A record that cannot be read
# refuses and stops the same way (`unreadable`, `UNREADABLE QUESTION:`), and an
# answered question STUCK prints its finish line in place of the hold lines.
# `where` and `status` show what waits on the operator, for the active issue
# and for each parked one: a question STUCK as `held:`, every record that is
# not done as `open question:` or `unfinished answer:`, and a record that
# cannot be read as `unreadable question:`; they write nothing.
# Every refusal asserts the exact code, the refusal line and a byte-identical
# `_snap`. Every answer here is a block written by hand (_block); no test runs
# #964's answer script.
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
  grep -qxF "→ Run /devagent:improve toy Issue-7" <<<"$output"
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

@test "next: a questions entry that is not a directory it can list stops the call with exit 1 and dispatches nothing" {
  _step 0 0
  : > "$D/questions"
  local before
  before="$(_snap)"
  run --separate-stderr "$TREE/scripts/next.sh" toy --auto
  [ "$status" -eq 1 ]
  [[ "$output" != *dispatch:* ]]
  [[ "$stderr" == *"cannot list the questions of $D"* ]]
  [ "$(_runs)" = 0 ]
  [ "$(_snap)" = "$before" ]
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

# ---- where and status: what waits on the operator ------------------------------

# _held_lines <indent> <NN> <third line>: the three lines of Issue-7's question
# STUCK, whole.
_held_lines() {
  printf '%s\n' "$1held: Issue-7 question $2 at improve [?]: $D/STUCK" "$1  Reason: r" "$1  $3"
}

# _waiting: Issue-7 held and parked (_held); Issue-8 parked with an open
# record, an open notify-only one, an unfinished one and a done one. The
# unfinished one is named for commit and its Step: header names prune. Sets Q8.
_waiting() {
  _held
  _tset parked.Issue-8 true
  Q8="$DEVDOC/Issue-8/questions"
  _rec "$DEVDOC/Issue-8" improve 01
  _rec "$DEVDOC/Issue-8" commit 02 notify
  _rec "$DEVDOC/Issue-8" prune 03
  mv "$Q8/03-prune.md" "$Q8/03-commit.md"
  _block "$Q8/03-commit.md" a "(none)"
  _rec "$DEVDOC/Issue-8" draft 04
  _block "$Q8/04-draft.md" b "(none)" t
}

# _waiting_lines <indent> <Issue-7's third line>: the report of _waiting's two
# issues, whole. The done record has no line, and the unfinished one is shown
# at the step its header names.
_waiting_lines() {
  _held_lines "$1" 01 "$2"
  printf '%s\n' \
    "$1open question: Issue-8 01 at improve: $Q8/01-improve.md" \
    "$1open question: Issue-8 02 at commit (notify-only): $Q8/02-commit.md" \
    "$1unfinished answer: Issue-8 03 at prune: $Q8/03-commit.md" \
    "$1  Finish: /devagent:answer toy Issue-8 03 --finish"
}

# _idle_lines <parked list>: what where.sh prints for toy with no active issue,
# down to its Parked: line.
_idle_lines() {
  printf '%s\n' "Project: toy" "Active issue: (none)" \
    "No active issue. Use /devagent:resume <issue> or /devagent:pull to begin." "Parked: $1"
}

# What where.sh and status.sh print for _toy with no question: the output
# recorded before either read a question.
WHERE_PLAIN="Project: toy
Active issue: Issue-7
Current step: 5 (improve) [~]
Next step: 6 (prune)

Run /devagent:next to execute the next step."
STATUS_PLAIN="── toy ──
  Active: Issue-7 — step 5 (improve) [~]"

@test "question_present: a STUCK or a questions/ directory, read with file tests alone" {
  _lib
  [ "$(type -t question_present)" = function ]
  run question_present "$D"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  run question_present "$BATS_TEST_TMPDIR/absent"
  [ "$status" -eq 1 ]
  # A file named questions counts: question_list refuses it, never lists it as
  # "no questions".
  : > "$D/questions"
  run question_present "$D"
  [ "$status" -eq 0 ]
  rm "$D/questions"
  mkdir "$D/questions"
  run question_present "$D"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  rmdir "$D/questions"
  # A STUCK of any shape counts, and no command is run to find it.
  mkdir "$D/STUCK"
  PATH=/nonexistent question_present "$D"
  run question_present "$D"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "question_report: a failed list returns 1 and prints nothing; question_report_parked with no issue reads nothing" {
  _lib
  [ "$(type -t question_report)" = function ]
  [ "$(type -t question_report_parked)" = function ]
  run --separate-stderr question_report toy Issue-7 "$BATS_TEST_TMPDIR/absent" "  "
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  # No issue: it returns before the project's devdoc directory is read.
  # shellcheck disable=SC2329  # called by question_report_parked, not here
  project_devdoc_dir() { echo "read" >> "$BATS_TEST_TMPDIR/reads"; printf '%s\n' "$DEVDOC"; }
  run --separate-stderr question_report_parked toy "  "
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "$BATS_TEST_TMPDIR/reads" ]
  # With issues: one read for them all, and an issue with nothing to read has no line.
  run --separate-stderr question_report_parked toy "  " Issue-7 Issue-8
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(wc -l < "$BATS_TEST_TMPDIR/reads" | tr -d ' ')" = 1 ]
  # A devdoc directory that does not resolve prints nothing.
  _held
  project_devdoc_dir() { echo "read" >> "$BATS_TEST_TMPDIR/reads"; echo "no devdoc" >&2; return 1; }
  run --separate-stderr question_report_parked toy "  " Issue-7
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  [ "$(wc -l < "$BATS_TEST_TMPDIR/reads" | tr -d ' ')" = 2 ]
  # A caller that already holds the directory gives it, and no read is made.
  run --separate-stderr question_report_parked --devdoc "$DEVDOC" toy "  " Issue-7
  [ "$status" -eq 0 ]
  [ "$output" = "$(_held_lines "  " 01 "Answer: /devagent:answer toy Issue-7 01 a")" ]
  [ -z "$stderr" ]
  run --separate-stderr question_report_parked --devdoc "$DEVDOC" toy "  "
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(wc -l < "$BATS_TEST_TMPDIR/reads" | tr -d ' ')" = 2 ]
}

@test "question_report: the row mark is the glyph of the STUCK's step in the active block, [ ] when pending and [no row] when it has none" {
  _held
  _lib
  run question_report toy Issue-7 "$D" ""
  [ "$status" -eq 0 ]
  [ "$output" = "$(_held_lines "" 01 "Answer: /devagent:answer toy Issue-7 01 a")" ]
  sed -i 's/^- \[?\]  5\. improve/- [ ]  5. improve/' "$CK"
  run question_report toy Issue-7 "$D" ""
  [ "$(sed -n 1p <<<"$output")" = "held: Issue-7 question 01 at improve [ ]: $D/STUCK" ]
  # A newer revision block without the row: an older block's row is not read.
  printf '%s\n' '' '## Revision 2' '' '- [~] 12. commit' >> "$CK"
  run question_report toy Issue-7 "$D" ""
  [ "$(sed -n 1p <<<"$output")" = "held: Issue-7 question 01 at improve [no row]: $D/STUCK" ]
  rm "$CK"
  run question_report toy Issue-7 "$D" ""
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p <<<"$output")" = "held: Issue-7 question 01 at improve [no row]: $D/STUCK" ]
  # A STUCK with no Reason: value and no answer line says so.
  sed -i -e '/^Reason:/d' -e '/^## How to answer$/,$d' "$D/STUCK"
  run question_report toy Issue-7 "$D" ""
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "held: Issue-7 question - at improve [no row]: $D/STUCK" "  Reason: (no reason)" "  Answer: (no answer line)")" ]
}

@test "where: a question STUCK is shown beside its [?] row with the Answer line in place of the next hint" {
  _held_active
  local before
  before="$(_snap)"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' \
    "Project: toy" \
    "Active issue: Issue-7" \
    "Current step: 5 (improve) [?]" \
    "Questions:" \
    "$(_held_lines "  " 01 "Answer: /devagent:answer toy Issue-7 01 a")" \
    "Next step: 6 (prune)")" ]
  [ -z "$stderr" ]
  [ "$(_snap)" = "$before" ]
}

@test "where: after All steps complete. a held issue is still shown" {
  _held_active
  sed -i -E 's/^- \[.\]/- [x]/' "$CK"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' \
    "Project: toy" \
    "Active issue: Issue-7" \
    "All steps complete." \
    "Questions:" \
    "  held: Issue-7 question 01 at improve [x]: $D/STUCK" \
    "    Reason: r" \
    "    Answer: /devagent:answer toy Issue-7 01 a")" ]
  [ -z "$stderr" ]
}

@test "where: the parked list marks a held issue, an open in-session record and an unfinished answer" {
  _waiting
  local before
  before="$(_snap)"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(_idle_lines Issue-7,Issue-8; _waiting_lines "  " "Answer: /devagent:answer toy Issue-7 01 a")" ]
  [ -z "$stderr" ]
  [ "$(_snap)" = "$before" ]
  # Answered: the STUCK's Answer: line gives way to its Finish: line.
  _block "$D/STUCK" a "(none)"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(_idle_lines Issue-7,Issue-8; _waiting_lines "  " "Finish: /devagent:answer toy Issue-7 01 --finish")" ]
  [ -z "$stderr" ]
}

@test "status: a held parked issue is listed with its STUCK path and reason, and open records and unfinished answers with their paths" {
  _waiting
  local before
  before="$(_snap)"
  run --separate-stderr "$S/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "── toy ──" "  Active: (idle)" "  Parked: Issue-7,Issue-8"; _waiting_lines "    " "Answer: /devagent:answer toy Issue-7 01 a")" ]
  [ -z "$stderr" ]
  [ "$(_snap)" = "$before" ]
  # The active issue: its report follows the STUCK: line.
  _fresh
  _held_active
  before="$(_snap)"
  run --separate-stderr "$S/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "── toy ──" "  Active: Issue-7 — step 5 (improve) [?]" "  STUCK: r"; _held_lines "    " 01 "Answer: /devagent:answer toy Issue-7 01 a")" ]
  [ -z "$stderr" ]
  [ "$(_snap)" = "$before" ]
}

@test "display: a STUCK of another kind is shown as today, and with no question where and status print the literal recorded at HEAD" {
  local before
  before="$(_snap)"
  # No question: neither a STUCK nor a questions/ directory.
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$WHERE_PLAIN" ]
  [ -z "$stderr" ]
  run --separate-stderr "$S/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$STATUS_PLAIN" ]
  [ -z "$stderr" ]
  [ "$(_snap)" = "$before" ]
  # A question-shaped STUCK of another kind beside a [~] row.
  _question_stuck improve 5 watchdog
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$WHERE_PLAIN" ]
  run --separate-stderr "$S/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$STATUS_PLAIN"$'\n'"  STUCK: r" ]
  # A STUCK that cannot be read has the kind `stuck`: it is no question either.
  rm "$D/STUCK"
  mkdir "$D/STUCK"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$WHERE_PLAIN" ]
  run --separate-stderr "$S/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$STATUS_PLAIN" ]
  rmdir "$D/STUCK"
  # A plain STUCK beside a [!] row, as checklist-stuck.sh writes it. Its
  # Created: value is the clock's, so the recorded one is written over it.
  run "$S/checklist-stuck.sh" "$D" "a plain reason"
  [ "$status" -eq 0 ]
  sed -i 's/^Created: .*/Created:     2026-11-28T16:24:02+00:00/' "$D/STUCK"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' \
    "Project: toy" \
    "Active issue: Issue-7" \
    "Current step: 5 (improve) [!]" \
    "" \
    "STUCK:" \
    "  Step:        5 improve" \
    "  Reason:      a plain reason" \
    "  Last good:   4 scope" \
    "  Created:     2026-11-28T16:24:02+00:00" \
    "" \
    "Run /devagent:unstuck to clear.")" ]
  [ -z "$stderr" ]
  run --separate-stderr "$S/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "── toy ──" "  Active: Issue-7 — step 5 (improve) [!]" "  STUCK: a plain reason")" ]
  [ -z "$stderr" ]
  # Parked with that STUCK: the Parked: line and nothing under it.
  _tset parked.Issue-8 true
  cp "$D/STUCK" "$DEVDOC/Issue-8/STUCK"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 <<<"$output")" = "Parked: Issue-8" ]
  run --separate-stderr "$S/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 <<<"$output")" = "  Parked: Issue-8" ]
}

@test "display: with neither a STUCK nor a questions/ directory no question reader runs" {
  # A staged tree whose question readers say so on stderr when they are called.
  _tree
  local fn
  for fn in question_list question_report question_report_parked stuck_kind; do
    printf '%s() { echo "%s ran" >&2; }\n' "$fn" "$fn" >> "$TREE/scripts/lib/question-actions.sh"
  done
  run --separate-stderr "$TREE/scripts/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$WHERE_PLAIN" ]
  [ -z "$stderr" ]
  run --separate-stderr "$TREE/scripts/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$STATUS_PLAIN" ]
  [ -z "$stderr" ]
  # The readers are wired: with a questions/ directory the report is asked for.
  mkdir "$D/questions"
  run --separate-stderr "$TREE/scripts/where.sh" toy
  [ "$stderr" = "question_report ran"$'\n'"question_list ran" ]
  run --separate-stderr "$TREE/scripts/status.sh" toy
  [ "$stderr" = "question_report ran" ]
}

@test "where/status: an answered STUCK with no answer line and no number exits 0 and shows the fallback" {
  local leg n=0
  for leg in parked active; do
    _fresh
    if [ "$leg" = parked ]; then _held; else _held_active; fi
    sed -i '/^## How to answer$/,$d' "$D/STUCK"
    _block "$D/STUCK" a "(none)"
    run --separate-stderr "$S/where.sh" toy
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    if [ "$leg" = parked ]; then
      [ "$output" = "$(_idle_lines Issue-7; _held_lines "  " - "Finish: $FALLBACK")" ]
    else
      [ "$output" = "$(printf '%s\n' "Project: toy" "Active issue: Issue-7" "Current step: 5 (improve) [?]" "Questions:"; _held_lines "  " - "Finish: $FALLBACK"; echo "Next step: 6 (prune)")" ]
    fi
    run --separate-stderr "$S/status.sh" toy
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    if [ "$leg" = parked ]; then
      [ "$output" = "$(printf '%s\n' "── toy ──" "  Active: (idle)" "  Parked: Issue-7"; _held_lines "    " - "Finish: $FALLBACK")" ]
    else
      [ "$output" = "$(printf '%s\n' "── toy ──" "  Active: Issue-7 — step 5 (improve) [?]" "  STUCK: r"; _held_lines "    " - "Finish: $FALLBACK")" ]
    fi
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

@test "display: an unreadable record is listed as unreadable question" {
  mkdir -p "$D/questions/01-commit.md"
  local before
  before="$(_snap)"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' \
    "Project: toy" \
    "Active issue: Issue-7" \
    "Current step: 5 (improve) [~]" \
    "Questions:" \
    "  unreadable question: Issue-7 01: $D/questions/01-commit.md" \
    "Next step: 6 (prune)" \
    "" \
    "Run /devagent:next to execute the next step.")" ]
  [ -z "$stderr" ]
  run --separate-stderr "$S/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$STATUS_PLAIN"$'\n'"    unreadable question: Issue-7 01: $D/questions/01-commit.md" ]
  [ -z "$stderr" ]
  [ "$(_snap)" = "$before" ]
  # A listed STUCK that can no longer be read is shown the same way.
  _lib
  mkdir "$D/STUCK"
  question_list() { printf 'unfinished\t-\timprove\tblocking\t%s\n' "$D/STUCK"; }
  run question_report toy Issue-7 "$D" ""
  [ "$status" -eq 0 ]
  [ "$output" = "unreadable question: Issue-7 -: $D/STUCK" ]
}

@test "where: an unfinished or unreadable record for the current step drops the next hint; one for another step keeps it" {
  local rec="$D/questions/01-improve.md"
  _rec "$D" improve 01
  _block "$rec" a "(none)"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [[ "$output" == *"  unfinished answer: Issue-7 01 at improve: $rec"* ]]
  [ "${lines[-1]}" = "Next step: 6 (prune)" ]
  [[ "$output" != *"Run /devagent:next"* ]]
  [ -z "$stderr" ]
  # Unreadable: a directory in the record's place.
  rm "$rec"
  mkdir "$rec"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "Next step: 6 (prune)" ]
  [[ "$output" != *"Run /devagent:next"* ]]
  # A questions entry that cannot be listed: a warning, and no hint.
  rm -rf "$D/questions"
  : > "$D/questions"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "Next step: 6 (prune)" ]
  [[ "$stderr" == *"where.sh: WARNING: "* ]]
  # An unfinished record for another step leaves the hint.
  rm "$D/questions"
  _rec "$D" commit 01
  _block "$D/questions/01-commit.md" a "(none)"
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "Run /devagent:next to execute the next step." ]
}

@test "where/status: a report that fails warns and the command goes on" {
  _waiting
  _tset active_issue '"Issue-7"'
  _tset issue_dir "\"$D\""
  _tree
  printf '\nquestion_list() { return 1; }\n' >> "$TREE/scripts/lib/question-actions.sh"
  run --separate-stderr "$TREE/scripts/where.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "Project: toy" "Active issue: Issue-7" "Current step: 5 (improve) [?]" "Next step: 6 (prune)" "Parked: Issue-7,Issue-8")" ]
  [ "$(grep -c '^where.sh: WARNING: ' <<<"$stderr")" -eq 2 ]
  run --separate-stderr "$TREE/scripts/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' "── toy ──" "  Active: Issue-7 — step 5 (improve) [?]" "  STUCK: r" "  Parked: Issue-7,Issue-8")" ]
  [ "$(grep -c '^status.sh: WARNING: ' <<<"$stderr")" -eq 2 ]
}

@test "display: a project's devdoc directory is read once, and only for its parked issues" {
  local real log="$BATS_TEST_TMPDIR/python.log"
  real="$(command -v python3)"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # #1199: the shim refuses `_toml.py dump`, so no run memo is stored and each
  # config read is the per-key `get` this test counts (with the memo, every
  # devdoc_dir read is answered from the one dump, and the count is 0).
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\ncase "${2:-}" in dump) exit 2 ;; esac\nexec %q "$@"\n' "$log" "$real" > "$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  # No parked issue: where.sh reads no devdoc directory, status.sh its one.
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run --separate-stderr "$S/where.sh" toy
  [ "$output" = "$WHERE_PLAIN" ]
  [ "$(grep -c 'project\.toy\.devdoc_dir$' "$log")" -eq 0 ]
  : > "$log"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run --separate-stderr "$S/status.sh" toy
  [ "$output" = "$STATUS_PLAIN" ]
  [ "$(grep -c 'project\.toy\.devdoc_dir$' "$log")" -eq 1 ]
  # Two parked issues: one read for both, and status.sh makes no second one.
  _waiting
  : > "$log"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run --separate-stderr "$S/where.sh" toy
  [ "$(sed -n 4p <<<"$output")" = "Parked: Issue-7,Issue-8" ]
  [ "$(wc -l <<<"$output")" -eq 11 ]
  [ "$(grep -c 'project\.toy\.devdoc_dir$' "$log")" -eq 1 ]
  : > "$log"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run --separate-stderr "$S/status.sh" toy
  [ "$(sed -n 3p <<<"$output")" = "  Parked: Issue-7,Issue-8" ]
  [ "$(wc -l <<<"$output")" -eq 10 ]
  [ "$(grep -c 'project\.toy\.devdoc_dir$' "$log")" -eq 1 ]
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
