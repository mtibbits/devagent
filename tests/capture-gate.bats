#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/capture-gate.bats — #965: scripts/capture/file.sh files a capture draft
# only when nothing in it waits on the operator. A question of the capture
# that is not done (its question STUCK, an open record under its questions/,
# an answer that was stopped before `Done:`), a STUCK there that is no
# readable question, and a questions/ entry that cannot be listed each stop
# the filing with exit 3, before the permission gate: nothing is sent to the
# tracker and no .pending is left. The refusal is one line and then the
# capture report (question_report_capture), indented two spaces. Every
# refusal asserts the exact code, the lines and a byte-identical `_snap`.
# scripts/status.sh lists the same report under `  Capture questions:`, after a
# project's parked issues: only the captures that have a line, and nothing for
# a project whose captures wait on nothing. where.sh names no capture.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/capture-fixture'
load 'lib/file-gate-fixture'

# The mock backend of tests/file.bats: a `create` is one record in the log.
setup() {
  setup_tmp_devagent_home
  _toy
  fg_setup
  export DEVAGENT_ISSUE_BACKEND_DIR="$PLUGIN_ROOT/tests/fixtures/mock-backend/issue"
  export DEVAGENT_REPO_ORIGIN="fakeorg/fake"
  MOCK_INVOCATION_LOG="$BATS_TEST_TMPDIR/mock.log"
  export MOCK_INVOCATION_LOG
  _cap_real
  fg_deps "$SLUG" "$DEVDOC"
  fg_stamp "$SLUG" "$DEVDOC"
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"

# _cap_real: a capture draft written by capture.sh itself, so its slug carries
# the day. Sets SLUG, and CAP to the capture's directory.
_cap_real() {
  local d
  DEVAGENT_DEVDOC_DIR="$DEVDOC" DEVAGENT_PLUGIN_DIR="$PLUGIN_ROOT" \
    "$S/capture/capture.sh" --type issue --subtype bug --title "Corn planting" > /dev/null
  CAP=""
  for d in "$DEVDOC/Captures"/*-corn-planting; do CAP="$d"; done
  [ -f "$CAP/draft.md" ]
  SLUG="${CAP##*/}"
}

# _file <push_mr> [<args>...]: file.sh files the capture $SLUG at origin with
# the permission gate set to <push_mr>. With `false` and no --yes a filing
# that reaches the gate exits 4.
_file() {
  local gate="$1"
  shift
  run --separate-stderr env DEVAGENT_DEVDOC_DIR="$DEVDOC" DEVAGENT_PERMISSION_PUSH_MR="$gate" \
    "$S/capture/file.sh" --slug "$SLUG" --target origin "$@"
}

# FIRST [<project>]: the first line of the refusal (project `toy` when left
# out).
FIRST() {
  printf '%s\n' "file.sh: capture $SLUG has an operator question that is not done; answer it with /devagent:answer ${1:-toy} --capture $SLUG, then file:"
}

# _stopped <snap-before>: the last run was stopped: exit 3, nothing on stdout,
# nothing written, nothing sent to the tracker.
_stopped() {
  [ "$status" -eq 3 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ ! -e "$CAP/.pending" ]
  [ ! -e "$CAP/filed.toml" ]
  [ ! -s "$MOCK_INVOCATION_LOG" ]
  [ "$(_snap)" = "$1" ] || { echo "the refused filing wrote" >&2; return 1; }
}

# _filed: the last run filed the capture: exit 0, the URL, filed.toml, one
# create, no .pending.
_filed() {
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "https://github.com/fakeorg/fake/issues/4242" ]
  grep -qxF 'issue_num = "4242"' "$CAP/filed.toml"
  [ "$(grep -cxF 'verb=create' "$MOCK_INVOCATION_LOG")" -eq 1 ]
  [ ! -e "$CAP/.pending" ]
}

# _answer_line: the answer line of the capture's STUCK, read by the library.
_answer_line() { ( _lib; question_answer_line "$CAP/STUCK" ); }

# _state <file>: the state of a question, read by the library.
_state() { ( _lib; question_state "$1" ); }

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

# What status.sh and where.sh print for _toy with no question: the literals of
# tests/question-state.bats, recorded before either read a question.
STATUS_PLAIN="── toy ──
  Active: Issue-7 — step 5 (improve) [~]"
WHERE_PLAIN="Project: toy
Active issue: Issue-7
Current step: 5 (improve) [~]
Next step: 6 (prune)

Run /devagent:next to execute the next step."

# _status: status.sh toy exits 0. Its output is in $output and $stderr.
_status() {
  run --separate-stderr "$S/status.sh" toy
  [ "$status" -eq 0 ] || { echo "status rc=$status out=$output err=$stderr" >&2; return 1; }
}

# _where_plain: where.sh toy prints what it prints with no capture at all, so
# no line of a capture.
_where_plain() {
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ] || { echo "where rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "$WHERE_PLAIN" ]
  [ -z "$stderr" ]
}

@test "fixture: the leak gate's tracker and names checks pass on this suite's config (#968)" {
  fg_ready toy github fakeorg/fake
}

@test "file refused: a question STUCK stops the filing with exit 3 before the gate and leaves no .pending; after the answer it files" {
  _cheld
  local before ans want
  ans="$(_answer_line)"
  [ "$ans" = "/devagent:answer toy --capture $SLUG 01 a" ]
  want="$(FIRST)
  held: capture $SLUG question 01 at crrf: $CAP/STUCK
    Reason: r
    Answer: $ans"
  before="$(_snap)"
  # The gate is closed: a filing that reached it would exit 4.
  _file false
  _stopped "$before"
  [ "$stderr" = "$want" ]
  # --refile changes nothing.
  _file false --refile
  _stopped "$before"
  [ "$stderr" = "$want" ]
  # Neither does an open gate, nor --yes.
  _file true
  _stopped "$before"
  [ "$stderr" = "$want" ]
  _file false --yes
  _stopped "$before"
  [ "$stderr" = "$want" ]
  # Answered and done, the capture files.
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$CAP/STUCK" ]
  [ "$(_state "$CAP/questions/01-crrf.md")" = "done" ]
  _file true
  _filed
}

@test "file refused: an open in-session record stops the filing the same way" {
  _casked
  local before
  [ "$REC" = "$CAP/questions/01-crrf.md" ]
  [ ! -e "$CAP/STUCK" ]
  before="$(_snap)"
  _file false
  _stopped "$before"
  [ "$stderr" = "$(FIRST)
  open question: capture $SLUG 01 at crrf: $REC" ]
  _file false --refile
  _stopped "$before"
  _canswer 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_state "$REC")" = "done" ]
  _file true
  _filed
}

@test "unfinished capture: an answer stopped before Done stops the filing with the finish line, status lists it, and --finish completes it" {
  _cheld
  local before
  # The move to the record fails: the answer stops after `## Answer`.
  _mv_shim "/questions/01-crrf.md"
  PATH="$SHIM:$PATH" _canswer 01 a
  [ "$status" -eq 5 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_state "$CAP/STUCK")" = unfinished ]
  before="$(_snap)"
  _file false
  _stopped "$before"
  [ "$stderr" = "$(FIRST)
  held: capture $SLUG question 01 at crrf: $CAP/STUCK
    Reason: r
    Finish: /devagent:answer toy --capture $SLUG 01 --finish" ]
  # status lists it as held, with the finish line in place of Answer:.
  _status
  [ "$output" = "$STATUS_PLAIN
  Capture questions:
    held: capture $SLUG question 01 at crrf: $CAP/STUCK
      Reason: r
      Finish: /devagent:answer toy --capture $SLUG 01 --finish" ]
  [ -z "$stderr" ]
  [ "$(_snap)" = "$before" ]
  _canswer 01 --finish
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$CAP/STUCK" ]
  _file true
  _filed
}

@test "file refused: a questions entry that cannot be listed stops the filing" {
  local before
  : > "$CAP/questions"
  before="$(_snap)"
  _file false
  _stopped "$before"
  [ "$stderr" = "file.sh: cannot list the questions of $CAP; check its permissions, then file again; nothing was filed" ]
  _file false --refile
  _stopped "$before"
  # With the entry gone the filing reaches the gate.
  rm "$CAP/questions"
  _file false
  [ "$status" -eq 4 ]
}

@test "file refused: with no single owning project the first line names <project> and the Answer: line the project that asked" {
  _cheld
  local before
  # A second project of the same devdoc: no one project owns it.
  cat >> "$DA_HOME/config.toml" <<EOF

[project.twin]
source_dir = "$SRC"
devdoc_dir = "$DEVDOC"
EOF
  before="$(_snap)"
  _file false
  _stopped "$before"
  [ "$stderr" = "$(FIRST '<project>')
  held: capture $SLUG question 01 at crrf: $CAP/STUCK
    Reason: r
    Answer: /devagent:answer toy --capture $SLUG 01 a" ]
}

@test "file: a mode-000 STUCK refuses" {
  _cheld
  local before
  before="$(_snap)"
  chmod 000 "$CAP/STUCK"
  if [ -r "$CAP/STUCK" ]; then
    chmod 644 "$CAP/STUCK"
    skip "mode 000 denies nothing here (Git Bash, or root)"
  fi
  _file false
  chmod 644 "$CAP/STUCK"
  _stopped "$before"
  [ "$stderr" = "$(FIRST)
  unreadable question: capture $SLUG --: $CAP/STUCK" ]
}

@test "file: a STUCK with a damaged Kind: line refuses" {
  _cheld
  local before
  sed -i '1s/.*/Kind:        questoin/' "$CAP/STUCK"
  before="$(_snap)"
  _file false
  _stopped "$before"
  [ "$stderr" = "$(FIRST)
  unreadable question: capture $SLUG --: $CAP/STUCK" ]
  _file false --refile
  _stopped "$before"
}

@test "file: a plain STUCK refuses" {
  local before
  printf '%s\n' 'Step:        - crrf r3' 'Reason:      plain stop' > "$CAP/STUCK"
  before="$(_snap)"
  _file false
  _stopped "$before"
  [ "$stderr" = "$(FIRST)
  unreadable question: capture $SLUG --: $CAP/STUCK" ]
  # A directory in the STUCK's place.
  rm "$CAP/STUCK"
  mkdir "$CAP/STUCK"
  before="$(_snap)"
  _file false
  _stopped "$before"
  [ "$stderr" = "$(FIRST)
  unreadable question: capture $SLUG --: $CAP/STUCK" ]
  # With the STUCK gone the filing reaches the gate.
  rmdir "$CAP/STUCK"
  _file false
  [ "$status" -eq 4 ]
}

@test "file: a STUCK that is a dangling link refuses" {
  local before
  ln -s "$CAP/none" "$CAP/STUCK" 2>/dev/null || true
  [ -L "$CAP/STUCK" ] || skip "no real symlinks here (ln -s copies)"
  [ ! -e "$CAP/STUCK" ]
  before="$(_snap)"
  _file false
  _stopped "$before"
  [ "$stderr" = "$(FIRST)
  unreadable question: capture $SLUG --: $CAP/STUCK" ]
}

@test "file: a question STUCK that is answered and done does not stop the filing" {
  _cheld
  # No answer leaves `Done:` in a STUCK (the move comes first): written by hand.
  printf '%s\n' '' '## Answer' '' 'Option:      a' 'Text:        (none)' \
    'Answered:    2026-12-09T10:00:00+00:00' 'By:          operator' \
    'Done:        2026-12-09T10:00:01+00:00' >> "$CAP/STUCK"
  [ "$(_state "$CAP/STUCK")" = "done" ]
  _file true
  _filed
  [ -f "$CAP/STUCK" ]
}

# ---- status lists a capture's questions ----------------------------------------

@test "display: status lists a capture's STUCK and another's open record under Capture questions, and no block when there is none" {
  local real_slug="$SLUG" real_cap="$CAP" before fn
  local none="$BATS_TEST_TMPDIR/none.out" got="$BATS_TEST_TMPDIR/got.out"
  # No Captures/ at all: what status printed before it read a capture.
  mv "$DEVDOC/Captures" "$BATS_TEST_TMPDIR/Captures.away"
  "$S/status.sh" toy > "$none" 2> "$BATS_TEST_TMPDIR/none.err"
  [ "$(cat "$none")" = "$STATUS_PLAIN" ]
  [ ! -s "$BATS_TEST_TMPDIR/none.err" ]
  _where_plain
  mv "$BATS_TEST_TMPDIR/Captures.away" "$DEVDOC/Captures"
  # Two captures and no question: the same bytes, and nothing written.
  _cap idea
  before="$(_snap)"
  "$S/status.sh" toy > "$got" 2> "$BATS_TEST_TMPDIR/got.err"
  cmp "$none" "$got"
  [ ! -s "$BATS_TEST_TMPDIR/got.err" ]
  [ "$(_snap)" = "$before" ]
  _where_plain
  # ... and no question reader runs for them: a staged tree whose readers say
  # so on stderr when they are called.
  _tree
  for fn in question_list question_report_capture stuck_kind; do
    printf '%s() { echo "%s ran" >&2; }\n' "$fn" "$fn" >> "$TREE/scripts/lib/question-actions.sh"
  done
  run --separate-stderr "$TREE/scripts/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$STATUS_PLAIN" ]
  [ -z "$stderr" ]
  # The reader is wired: with a questions/ directory the capture's report is
  # asked for, once, and a report that prints nothing gets no header.
  mkdir "$CAP/questions"
  run --separate-stderr "$TREE/scripts/status.sh" toy
  [ "$status" -eq 0 ]
  [ "$output" = "$STATUS_PLAIN" ]
  [ "$stderr" = "question_report_capture ran" ]
  rmdir "$CAP/questions"
  # One capture held on a question, the other asked in the operator's session.
  _casked
  [ "$REC" = "$CAP/questions/01-crrf.md" ]
  SLUG="$real_slug" _cheld
  before="$(_snap)"
  _status
  [ "$output" = "$STATUS_PLAIN
  Capture questions:
    held: capture $real_slug question 01 at crrf: $real_cap/STUCK
      Reason: r
      Answer: /devagent:answer toy --capture $real_slug 01 a
    open question: capture idea 01 at crrf: $REC" ]
  [ -z "$stderr" ]
  [ "$(_snap)" = "$before" ]
  _where_plain
  # Both answered: the records stay under questions/, and the block is gone.
  SLUG="$real_slug" _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  _canswer 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_state "$real_cap/questions/01-crrf.md")" = "done" ]
  [ "$(_state "$REC")" = "done" ]
  "$S/status.sh" toy > "$got" 2> "$BATS_TEST_TMPDIR/got.err"
  cmp "$none" "$got"
  [ ! -s "$BATS_TEST_TMPDIR/got.err" ]
  _where_plain
}

@test "display: a capture whose questions cannot be listed is a warning" {
  local real_slug="$SLUG" before
  : > "$CAP/questions"
  before="$(_snap)"
  _status
  [ "$output" = "$STATUS_PLAIN" ]
  [ "$stderr" = "status.sh: WARNING: cannot list the questions of capture $real_slug" ]
  [ "$(_snap)" = "$before" ]
  _where_plain
  # The command goes on: the next capture's question is still listed.
  _cap idea
  _cheld
  _status
  [ "$output" = "$STATUS_PLAIN
  Capture questions:
    held: capture idea question 01 at crrf: $CAP/STUCK
      Reason: r
      Answer: /devagent:answer toy --capture idea 01 a" ]
  [ "$stderr" = "status.sh: WARNING: cannot list the questions of capture $real_slug" ]
}

@test "display: a capture STUCK that is no readable question is listed as unreadable question" {
  local want
  want="$STATUS_PLAIN
  Capture questions:
    unreadable question: capture $SLUG --: $CAP/STUCK"
  # A damaged Kind: line.
  _cheld
  sed -i '1s/.*/Kind:        questoin/' "$CAP/STUCK"
  _status
  [ "$output" = "$want" ]
  [ -z "$stderr" ]
  # A plain STUCK.
  printf '%s\n' 'Step:        - crrf r3' 'Reason:      plain stop' > "$CAP/STUCK"
  _status
  [ "$output" = "$want" ]
  [ -z "$stderr" ]
  # One that cannot be read, where mode 000 denies anything.
  chmod 000 "$CAP/STUCK"
  if [ ! -r "$CAP/STUCK" ]; then
    _status
    [ "$output" = "$want" ]
    [ -z "$stderr" ]
  fi
  chmod 644 "$CAP/STUCK"
  _where_plain
}

@test "status.md documents the Capture questions block" {
  local f="$PLUGIN_ROOT/commands/status.md"
  # shellcheck disable=SC2016  # the backticks are literal markdown
  grep -qF '`  Capture questions:`' "$f"
  # shellcheck disable=SC2016
  grep -qF '`unreadable question: capture <slug> --: <STUCK path>`' "$f"
  grep -qF 'cannot list the questions of capture <slug>' "$f"
}

@test "file.md documents the question refusal: its two lines, the report's entries and exit 3" {
  local f="$PLUGIN_ROOT/commands/file.md"
  grep -qxF '   file.sh: capture <slug> has an operator question that is not done; answer it with /devagent:answer <project> --capture <slug>, then file:' "$f"
  grep -qxF '   file.sh: cannot list the questions of <capture dir>; check its permissions, then file again; nothing was filed' "$f"
  grep -qxF '     held: capture <slug> question <NN> at <step>: <STUCK path>' "$f"
  grep -qxF '     open question: capture <slug> <NN> at <step>: <record path>' "$f"
  grep -qxF '     unfinished answer: capture <slug> <NN> at <step>: <path>' "$f"
  grep -qxF '       Finish: /devagent:answer <project> --capture <slug> <NN> --finish' "$f"
  grep -qxF '     unreadable question: capture <slug> <NN>: <path>' "$f"
  grep -qF 'unreadable question: capture <slug> --: <STUCK path>' "$f"
  grep -qF 'an operator question that is not done, backend' "$f"
  # shellcheck disable=SC2016  # the backticks are literal markdown
  grep -qF 'with or without `--refile`' "$f"
}
