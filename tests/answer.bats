#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/answer.bats — #964: scripts/answer.sh records the operator's reply to
# an operator question (a question STUCK or an open in-session record) in one
# `## Answer` block, and puts the held step back in line: `## Answer`, the
# option's action, the row, the move to questions/<NN>-<step>.md, `Done:`, one
# `answered` line, `Notified:`. Every refusal asserts the exact code, the
# refusal id and a byte-identical `_snap`.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

setup() {
  setup_tmp_devagent_home
  _toy
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"

# _qf <file>: _q's question; with PROBE set, option `a` carries `[probe: ok]`.
_qf() {
  _q "$1"
  [ -z "${PROBE:-}" ] || sed -i 's/^- `a` (recommended) /- `a` (recommended) [probe: ok] /' "$1"
}

# _held [<step>]: Issue-7 held on a real question (hold.sh from $S,
# unattended), so parked. A copy of tests/hold-guards.bats's, taking the step.
_held() {
  _qf "$BATS_TEST_TMPDIR/q.md"
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step "${1:-improve}" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 0 ] || { echo "hold rc=$status out=$output" >&2; return 1; }
  [ "$(head -1 "$D/STUCK")" = "Kind:        question" ]
  grep -q '^\[parked\]' "$DA_HOME/state/toy.toml"
  grep -q '^Issue-7 = ' "$DA_HOME/state/toy.toml"
}

# _held_active [<step>]: the same hold through a staged tree whose park.sh
# refuses, so Issue-7 stays the active issue. Sets TREE and S.
_held_active() {
  [ -n "${TREE:-}" ] || _tree
  S="$TREE/scripts"
  printf '#!/usr/bin/env bash\nexit 11\n' > "$TREE/scripts/park.sh"
  _qf "$BATS_TEST_TMPDIR/q.md"
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step "${1:-improve}" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 11 ] || { echo "hold rc=$status out=$output" >&2; return 1; }
  [ "$(head -1 "$D/STUCK")" = "Kind:        question" ]
  grep -q '^active_issue = "Issue-7"$' "$DA_HOME/state/toy.toml"
}

# _asked [<step>]: an interactive hold.sh (exit 3) wrote an open record. Sets REC.
_asked() {
  _qf "$BATS_TEST_TMPDIR/q.md"
  run env -u DEVAGENT_UNATTENDED "$S/hold.sh" toy Issue-7 --step "${1:-improve}" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ] || { echo "ask rc=$status out=$output" >&2; return 1; }
  REC="$output"
  [ -f "$REC" ]
}

# _ptree: a staged tree whose library registers the test-only tag `probe`
# (tests/fixtures/answer/probe-tag.sh); option `a` of every question carries
# `[probe: ok]` from here on. Sets TREE, S, PROBE and PROBE_LOG.
_ptree() {
  _tree
  cat "$PLUGIN_ROOT/tests/fixtures/answer/probe-tag.sh" >> "$TREE/scripts/lib/question-actions.sh"
  S="$TREE/scripts"
  PROBE=1
  PROBE_LOG="$BATS_TEST_TMPDIR/probe.log"
  export PROBE_LOG
}

# _answer <args...>: run answer.sh from $S as the operator (marker unset).
_answer() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/answer.sh" "$@"; }

# _refused <id> <rc-or-empty>: the last run exited 2 with refusal <id> first.
_refused() {
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$(head -1 <<<"$stderr")" == "answer.sh: refused ($1): "* ]] || { echo "err=$stderr" >&2; return 1; }
}

# ---- Task 1: entry, grammar, refusals ---------------------------------------

@test "answer: answer.sh is tracked 100755" {
  run git -C "$PLUGIN_ROOT" ls-files -s scripts/answer.sh
  [ "$status" -eq 0 ]
  [[ "$output" == "100755 "* ]]
}

@test "usage: each malformed call exits 2 usage and writes nothing" {
  _held
  local before f="$BATS_TEST_TMPDIR/t.txt" legs=0
  printf 'go\n' > "$f"
  before="$(_snap)"
  local -a calls=(
    "toy"
    "toy Issue-7 01 a --x"
    "toy Issue-7 01 --text-file"
    "toy Issue-7 01 --text-file="
    "toy Issue-7 01 --text-file=$f"
    "toy Issue-7 01 a --in-session --in-session"
    "toy Issue-7 01 --text-file $f --text-file $f"
    "toy Issue-7 --finish"
    "toy Issue-7 01 a --finish"
    "toy Issue-7 01 --finish --text-file $f"
    "toy Issue-7 01 --finish --in-session"
    "toy Issue-7 a b"
    "toy Issue-7 01 a b"
    "toy ../Issue-7 01 a"
    "nosuch Issue-7 01 a"
  )
  local c
  for c in "${calls[@]}"; do
    # shellcheck disable=SC2086  # word-split each call on purpose
    _answer $c
    _refused usage || { echo "leg: $c" >&2; return 1; }
    [ "$(_snap)" = "$before" ] || { echo "wrote: $c" >&2; return 1; }
    legs=$((legs + 1))
  done
  # The empty value, spelled as its own argument.
  _answer toy Issue-7 01 --text-file ""
  _refused usage
  [ "$(_snap)" = "$before" ]
  legs=$((legs + 1))
  [ "$legs" -eq 16 ]
}

@test "only the operator: with the marker set answer.sh exits 2 unattended, with --in-session, without it and with --finish" {
  _held
  local before
  before="$(_snap)"
  run --separate-stderr env -u CLAUDE_CODE_SESSION_ID DEVAGENT_UNATTENDED=1 "$S/answer.sh" toy Issue-7 01 a
  _refused unattended
  [ "$(_snap)" = "$before" ]
  run --separate-stderr env -u CLAUDE_CODE_SESSION_ID DEVAGENT_UNATTENDED=1 "$S/answer.sh" toy Issue-7 01 a --in-session
  _refused unattended
  [ "$(_snap)" = "$before" ]
  run --separate-stderr env -u CLAUDE_CODE_SESSION_ID DEVAGENT_UNATTENDED=1 "$S/answer.sh" toy Issue-7 01 --finish
  _refused unattended
  [ "$(_snap)" = "$before" ]
}

@test "which: two open questions without NN are refused and both are listed" {
  _asked improve
  _asked commit
  local before
  before="$(_snap)"
  _answer toy Issue-7 a
  _refused ambiguous
  [ "$(sed -n 2p <<<"$stderr")" = "  01 improve blocking $D/questions/01-improve.md" ]
  [ "$(sed -n 3p <<<"$stderr")" = "  02 commit blocking $D/questions/02-commit.md" ]
  [ "$(wc -l <<<"$stderr" | tr -d ' ')" -eq 3 ]
  [ "$(_snap)" = "$before" ]
}

@test "checked: each bad reply exits 2 with its id and writes nothing" {
  local t="$BATS_TEST_TMPDIR" before legs=0
  _held
  before="$(_snap)"
  # _leg <id> <args...>: one refused call, nothing written.
  _leg() {
    local id="$1"; shift
    _answer "$@"
    _refused "$id" || { echo "leg: $*" >&2; return 1; }
    [ "$(_snap)" = "$before" ] || { echo "wrote: $*" >&2; return 1; }
    legs=$((legs + 1))
  }
  _leg option toy Issue-7 01 zz
  _leg no-reply toy Issue-7 01
  python3 -c 'import sys; sys.stdout.buffer.write(("é" * 2001).encode())' > "$t/long.txt"
  _leg text toy Issue-7 01 --text-file "$t/long.txt"
  printf '(none)\n' > "$t/none.txt"
  _leg text toy Issue-7 01 --text-file "$t/none.txt"
  printf '  \n\t\n' > "$t/blank.txt"
  _leg text toy Issue-7 01 --text-file "$t/blank.txt"
  printf 'bad \377 byte\n' > "$t/latin.txt"
  _leg text toy Issue-7 01 --text-file "$t/latin.txt"
  printf 'nul \000 byte\n' > "$t/nul.txt"
  _leg text toy Issue-7 01 --text-file "$t/nul.txt"
  _leg text toy Issue-7 01 --text-file "$t/missing.txt"
  mkdir "$t/adir"
  _leg text toy Issue-7 01 --text-file "$t/adir"
  _leg no-question toy Issue-7 07 a
  # A probe-tagged question: its check refused, and from the real tree, where
  # `probe` is not registered.
  rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
  _toy
  _ptree
  _held
  before="$(_snap)"
  PROBE_REFUSE=1 _leg tag-check toy Issue-7 01 a
  S="$PLUGIN_ROOT/scripts" _leg tag toy Issue-7 01 a
  [ "$legs" -eq 12 ]
}

@test "fail closed: an unreadable record, a numberless STUCK, a failed list and a missing log are refused with their ids" {
  local before
  if [ "$(id -u)" != 0 ]; then
    _asked improve
    before="$(_snap)"
    chmod 000 "$REC"
    _answer toy Issue-7 01 a
    chmod 644 "$REC"
    _refused unreadable
    [ "$(_snap)" = "$before" ]
    rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
    _toy
  fi
  # A block with neither Option: nor Text:, under --finish.
  _held
  printf '\n## Answer\n\nAnswered:    2026-12-04T10:00:00-05:00\n' >> "$D/STUCK"
  before="$(_snap)"
  _answer toy Issue-7 01 --finish
  _refused unreadable
  [ "$(_snap)" = "$before" ]
  # A question STUCK with no answer line has no number.
  rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
  _toy
  _held
  sed -i '/^## How to answer$/,$d' "$D/STUCK"
  before="$(_snap)"
  _answer toy Issue-7 a
  _refused number
  [ "$(_snap)" = "$before" ]
  _answer toy Issue-7 01 a
  _refused number
  [ "$(_snap)" = "$before" ]
  # question_list failed.
  rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
  _toy
  _held
  _tree
  printf 'question_list() { return 1; }\n' >> "$TREE/scripts/lib/question-actions.sh"
  before="$(_snap)"
  S="$TREE/scripts" _answer toy Issue-7 01 a
  _refused list
  [ "$(_snap)" = "$before" ]
  # No ## Log, then no checklist.md.
  sed -i '/^## Log$/d' "$CK"
  before="$(_snap)"
  _answer toy Issue-7 01 a
  _refused no-log
  [ "$(_snap)" = "$before" ]
  rm "$CK"
  before="$(_snap)"
  _answer toy Issue-7 01 a
  _refused issue
  [ "$(_snap)" = "$before" ]
  _answer toy Issue-9 01 a
  _refused issue
  [ "$(_snap)" = "$before" ]
}

@test "cannot: a notify_check failure and an uncreatable questions/ exit 3 and write nothing" {
  local before
  _held
  _tree
  rm "$TREE/scripts/lib/_notify.py"
  before="$(_snap)"
  S="$TREE/scripts" _answer toy Issue-7 01 a
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$(tail -1 <<<"$stderr")" == "answer.sh: cannot "* ]]
  [ "$(_snap)" = "$before" ]
  [ "$(id -u)" != 0 ] || skip "root ignores the directory mode"
  [ ! -e "$D/questions" ]
  chmod 555 "$D"
  before="$(_snap)"
  _answer toy Issue-7 01 a
  chmod 755 "$D"
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$(tail -1 <<<"$stderr")" == "answer.sh: cannot "* ]]
  [ "$(_snap)" = "$before" ]
}
