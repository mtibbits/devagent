#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/answer-flow.bats — #964: after the operator's answer, `resume` then
# `next` re-runs the held step, which reads its answer through
# scripts/answer-for-step.sh (#1244's door) on the record answer.sh wrote; on
# an issue whose park was refused, `next` re-runs it with no resume. The held
# step is a staged scripts/commit.sh that writes what the door prints to a
# file and marks itself done.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

setup() {
  setup_tmp_devagent_home
  _toy
}
teardown() { teardown_tmp_devagent_home; }

# _stage <step> [<read-file>]: a staged tree (TREE) whose scripts/<step>.sh
# is a script-backed step: it appends its name to the run order, with
# <read-file> it writes the door's line for itself there, then it marks itself
# done. Every call stages into one tree; cleanup is always staged, so next's
# chain of script steps ends there.
_stage() {
  if [ -z "${TREE:-}" ]; then
    _tree
    _stage cleanup
  fi
  {
    printf '#!/usr/bin/env bash\n'
    printf 'printf "%s\\n" >> %q\n' "$1" "$BATS_TEST_TMPDIR/order"
    [ -z "${2:-}" ] || printf '"$(dirname "$0")/answer-for-step.sh" "$1" Issue-7 %s --blocking > %q\n' "$1" "$2"
    printf '"$(dirname "$0")/checklist-mark.sh" --by-name %q %s x > /dev/null\n' "$D" "$1"
  } > "$TREE/scripts/$1.sh"
  chmod +x "$TREE/scripts/$1.sh"
}

# _order: the steps that ran, in order, space-joined.
_order() { if [ -f "$BATS_TEST_TMPDIR/order" ]; then xargs < "$BATS_TEST_TMPDIR/order"; fi; }

# _hold_commit [park-refused]: hold Issue-7 on commit through the staged tree,
# unattended; with an argument park.sh refuses, so the issue stays active.
_hold_commit() {
  local want=0
  if [ -n "${1:-}" ]; then
    printf '#!/usr/bin/env bash\nexit 11\n' > "$TREE/scripts/park.sh"
    want=11
  fi
  _q "$BATS_TEST_TMPDIR/q.md"
  DEVAGENT_UNATTENDED=1 run "$TREE/scripts/hold.sh" toy Issue-7 --step commit --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq "$want" ] || { echo "hold rc=$status out=$output" >&2; return 1; }
  grep -q '^- \[?\] 12\. commit$' "$CK"
}

# _answer01: the operator answers question 01 with `a`.
_answer01() {
  run --separate-stderr env -u DEVAGENT_UNATTENDED "$TREE/scripts/answer.sh" toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "answer rc=$status err=$stderr" >&2; return 1; }
}

_done_rows() { sed -i -e "s/^- \[~\]  5\. improve$/- [x]  5. improve/" "$CK"; [ "${1:-}" = keep-prune ] || sed -i "s/^- \[ \]  6\. prune$/- [x]  6. prune/" "$CK"; }

# _expect_read: the held step ran once and read question 01's record and
# option `a`.
_expect_read() {
  [ "$(grep -c '^commit$' "$BATS_TEST_TMPDIR/order")" -eq 1 ]
  [ "$(cat "$BATS_TEST_TMPDIR/read")" = "$D/questions/01-commit.md"$'\t'a ]
  grep -q '^- \[x\] 12\. commit$' "$CK"
}

@test "resume: after the answer, resume then next re-runs the held step, which reads its answer" {
  _done_rows
  _stage commit "$BATS_TEST_TMPDIR/read"
  _hold_commit
  _answer01
  grep -q '^- \[P\] 12\. commit$' "$CK"
  run --separate-stderr "$TREE/scripts/resume.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "resume rc=$status err=$stderr" >&2; return 1; }
  run --separate-stderr "$TREE/scripts/next.sh" toy
  [ "$status" -eq 0 ] || { echo "next rc=$status out=$output err=$stderr" >&2; return 1; }
  _expect_read
}

@test "resume: the same in a session pinned to the issue" {
  _done_rows
  _stage commit "$BATS_TEST_TMPDIR/read"
  DEVAGENT_ACTIVE_ISSUE=Issue-7 _hold_commit
  DEVAGENT_ACTIVE_ISSUE=Issue-7 _answer01
  grep -q '^- \[P\] 12\. commit$' "$CK"
  DEVAGENT_ACTIVE_ISSUE=Issue-7 run --separate-stderr "$TREE/scripts/resume.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "resume rc=$status err=$stderr" >&2; return 1; }
  DEVAGENT_ACTIVE_ISSUE=Issue-7 run --separate-stderr "$TREE/scripts/next.sh" toy
  [ "$status" -eq 0 ] || { echo "next rc=$status out=$output err=$stderr" >&2; return 1; }
  _expect_read
}

@test "resume: an earlier unchecked row runs first and the held step reads its answer when it runs" {
  _done_rows keep-prune
  _stage commit "$BATS_TEST_TMPDIR/read"
  _stage prune
  _hold_commit
  _answer01
  run --separate-stderr "$TREE/scripts/resume.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "resume rc=$status err=$stderr" >&2; return 1; }
  run --separate-stderr "$TREE/scripts/next.sh" toy
  [ "$status" -eq 0 ] || { echo "next rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$(_order)" = "prune commit cleanup" ]
  grep -q '^- \[x\]  6\. prune$' "$CK"
  _expect_read
}

@test "not parked: next re-runs the held step without a resume" {
  _done_rows
  _stage commit "$BATS_TEST_TMPDIR/read"
  _hold_commit park-refused
  _answer01
  grep -q '^- \[~\] 12\. commit$' "$CK"
  run --separate-stderr "$TREE/scripts/next.sh" toy
  [ "$status" -eq 0 ] || { echo "next rc=$status out=$output err=$stderr" >&2; return 1; }
  _expect_read
}
