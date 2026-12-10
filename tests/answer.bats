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

# The probe tree _ptree points at: no test changes it, so one copy serves the
# file.
setup_file() {
  local t="$BATS_FILE_TMPDIR/ptree"
  mkdir -p "$t"
  cp -r "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/templates" "$t/"
  cat "$PLUGIN_ROOT/tests/fixtures/answer/probe-tag.sh" >> "$t/scripts/lib/question-actions.sh"
}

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

# _hold <rc> <step>: hold.sh from $S, unattended, exits <rc> and leaves a
# question STUCK.
_hold() {
  _qf "$BATS_TEST_TMPDIR/q.md"
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step "$2" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq "$1" ] || { echo "hold rc=$status out=$output" >&2; return 1; }
  [ "$(head -1 "$D/STUCK")" = "Kind:        question" ]
}

# _held [<step>]: Issue-7 held on a real question (hold.sh from $S,
# unattended), so parked. A copy of tests/hold-guards.bats's, taking the step.
_held() {
  _hold 0 "${1:-improve}"
  grep -q '^\[parked\]' "$DA_HOME/state/toy.toml"
  grep -q '^Issue-7 = ' "$DA_HOME/state/toy.toml"
}

# _held_active [<step>]: the same hold through a staged tree whose park.sh
# refuses, so Issue-7 stays the active issue. Sets TREE and S.
_held_active() {
  [ -n "${TREE:-}" ] || _tree
  S="$TREE/scripts"
  printf '#!/usr/bin/env bash\nexit 11\n' > "$TREE/scripts/park.sh"
  _hold 11 "${1:-improve}"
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
  TREE="$BATS_FILE_TMPDIR/ptree"
  S="$TREE/scripts"
  PROBE=1
  PROBE_LOG="$BATS_TEST_TMPDIR/probe.log"
  export PROBE_LOG
}

# _answer <args...>: run answer.sh from $S as the operator (marker unset).
_answer() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/answer.sh" "$@"; }

# _refused <id>: the last run exited 2 with refusal <id> first.
_refused() {
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$(head -1 <<<"$stderr")" == "answer.sh: refused ($1): "* ]] || { echo "err=$stderr" >&2; return 1; }
}

# _reset: a fresh toy devdoc and state dir.
_reset() {
  rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
  _toy
}

# _leg <id> <args...>: answer.sh <args> is refused with <id> and writes
# nothing; reads the caller's `before`, counts the caller's `legs`.
_leg() {
  local id="$1"; shift
  _answer "$@"
  _refused "$id" || { echo "leg: $*" >&2; return 1; }
  [ "$(_snap)" = "$before" ] || { echo "wrote: $*" >&2; return 1; }
  legs=$((legs + 1))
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
    _leg usage $c
  done
  # The empty value, spelled as its own argument.
  _leg usage toy Issue-7 01 --text-file ""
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
  # Unset, the same call answers.
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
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
  printf 'del \177 byte\n' > "$t/del.txt"
  _leg text toy Issue-7 01 --text-file "$t/del.txt"
  printf 'c1 \302\205 next-line\n' > "$t/c1.txt"
  _leg text toy Issue-7 01 --text-file "$t/c1.txt"
  _leg text toy Issue-7 01 --text-file "$t/missing.txt"
  mkdir "$t/adir"
  _leg text toy Issue-7 01 --text-file "$t/adir"
  _leg no-question toy Issue-7 07 a
  # A probe-tagged question: its check refused, and from the real tree, where
  # `probe` is not registered.
  _reset
  _ptree
  _held
  before="$(_snap)"
  PROBE_REFUSE=1 _leg tag-check toy Issue-7 01 a
  S="$PLUGIN_ROOT/scripts" _leg tag toy Issue-7 01 a
  [ "$legs" -eq 14 ]
}

@test "fail closed: an unreadable record, a numberless STUCK, a failed list and a missing log are refused with their ids" {
  local before
  # A record that cannot be read: a directory in its place (portable; chmod does
  # not deny on NTFS).
  _asked improve
  rm "$REC"
  mkdir "$REC"
  before="$(_snap)"
  _leg unreadable toy Issue-7 01 a
  _reset
  # A block with neither Option: nor Text:, under --finish.
  _held
  printf '\n## Answer\n\nAnswered:    2026-12-04T10:00:00-05:00\n' >> "$D/STUCK"
  before="$(_snap)"
  _leg unreadable toy Issue-7 01 --finish
  # A torn block: Option: alone is not an answer, under --finish or a re-run.
  _reset
  _held
  printf '\n## Answer\n\nOption:      a\n' >> "$D/STUCK"
  before="$(_snap)"
  _leg unreadable toy Issue-7 01 --finish
  _leg unreadable toy Issue-7 01 a
  # A question STUCK whose block reads done: answer.sh moves a STUCK before
  # `Done:`, so this one was made by hand and is never finished.
  _reset
  _held
  printf '\n## Answer\n\nOption:      a\nText:        (none)\nAnswered:    2026-12-04T10:00:00-05:00\nBy:          operator\nDone:        2026-12-04T10:00:01-05:00\n' >> "$D/STUCK"
  before="$(_snap)"
  _leg unreadable toy Issue-7 01 --finish
  _leg unreadable toy Issue-7 01 a
  # A question STUCK with no answer line has no number.
  _reset
  _held
  sed -i '/^## How to answer$/,$d' "$D/STUCK"
  before="$(_snap)"
  _leg number toy Issue-7 a
  _leg number toy Issue-7 01 a
  # question_list failed.
  _reset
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
  _leg no-log toy Issue-7 01 a
  rm "$CK"
  before="$(_snap)"
  _leg issue toy Issue-7 01 a
  _leg issue toy Issue-9 01 a
}

@test "notify: a line the notifications check refuses exits 2 notify with the check's cause, and writes nothing" {
  _held
  # A relative devdoc_dir gives a relative record path, which the line's
  # `question` rule (absolute) refuses.
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.toy.devdoc_dir '"devdoc"'
  local before
  before="$(_snap)"
  cd "$BATS_TEST_TMPDIR"
  _answer toy Issue-7 01 a
  _refused notify
  [ -n "$(sed -n 2p <<<"$stderr")" ] || { echo "err=$stderr" >&2; return 1; }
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
  # An uncreatable questions/: a regular file in its place (portable; chmod does
  # not deny on NTFS).
  [ ! -e "$D/questions" ]
  printf 'not a directory\n' > "$D/questions"
  before="$(_snap)"
  _answer toy Issue-7 01 a
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$(tail -1 <<<"$stderr")" == "answer.sh: cannot "* ]]
  [ "$(_snap)" = "$before" ]
}

# ---- Task 2: answering a question STUCK -------------------------------------

R1() { printf '%s\n' "$D/questions/01-improve.md"; }

# _block_of <file> <lines-before>: the lines after the first <lines-before>,
# timestamps replaced by <ts>.
_block_of() {
  tail -n +"$(( $2 + 1 ))" "$1" | sed -E 's/^(Answered|Done|Notified):( +)[^ ].*$/\1:\2<ts>/; s/^(Action: +.* done ).*$/\1<ts>/'
}

# _mv_shim <dest-suffix>: a PATH dir whose mv fails for a destination ending
# in <dest-suffix> and runs the real mv otherwise. Sets SHIM.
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

@test "answer: a held issue is answered in order and the resume command is printed" {
  _held
  local t="$BATS_TEST_TMPDIR" n0 mode nlines R
  R="$(R1)"
  cp "$D/STUCK" "$t/stuck.orig"
  mode="$(stat -c %a "$D/STUCK")"
  nlines="$(wc -l < "$t/stuck.orig" | tr -d ' ')"
  n0="$(_lines)"
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$D/STUCK" ]
  [ -f "$R" ]
  head -c "$(wc -c < "$t/stuck.orig")" "$R" | cmp - "$t/stuck.orig"
  [ "$(_block_of "$R" "$nlines")" = "$(printf '%s\n' '' '## Answer' '' 'Option:      a' 'Text:        (none)' \
    'Answered:    <ts>' 'By:          operator' 'Done:        <ts>' 'Notified:    <ts>')" ]
  [ "$(stat -c %a "$R")" = "$mode" ]
  grep -q '^- \[P\]  5\. improve$' "$CK"
  [ "$(grep -c '  answer: answered question 01 (a); resume$' "$CK")" -eq 1 ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = answered ]
  [ "$(_field question)" = "$(_native "$R")" ]
  [ "$(_field detail)" = "operator question 01 at improve; answered a; resume" ]
  [ "$(sed -n 1p <<<"$output")" = "answered question 01: $R" ]
  [ "$(sed -n 2p <<<"$output")" = "If no launcher runs this issue: /devagent:resume toy Issue-7" ]
  [ ! -e "$D/questions/.lock" ]
  ( _lib; [ "$(question_state "$R")" = "done" ] )
  ( _lib; [ "$(answer_for_step "$D" improve)" = "$R"$'\t'a ] )
}

@test "order: a failing action stops with exit 5 after the block" {
  _ptree
  _held
  PROBE_FAIL=1 _answer toy Issue-7 01 a
  [ "$status" -eq 5 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -f "$D/STUCK" ]
  grep -q '^## Answer$' "$D/STUCK"
  ! grep -q '^Action:' "$D/STUCK" || false
  grep -q '^- \[?\]  5\. improve$' "$CK"
  ( _lib; [ "$(question_state "$D/STUCK")" = unfinished ] )
  [ ! -e "$PROBE_LOG" ]
}

@test "order: a failing move stops with exit 5 after the row" {
  _held
  local n0
  n0="$(_lines)"
  _mv_shim "/questions/01-improve.md"
  PATH="$SHIM:$PATH" _answer toy Issue-7 01 a
  [ "$status" -eq 5 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -q '^- \[P\]  5\. improve$' "$CK"
  [ "$(grep -c '  answer: answered question 01 (a); resume$' "$CK")" -eq 1 ]
  [ -f "$D/STUCK" ]
  [ ! -e "$(R1)" ]
  ( _lib; [ "$(question_state "$D/STUCK")" = unfinished ] )
  [ "$(_lines)" -eq "$n0" ]
}

@test "order: a failing appender exits 1 after Done" {
  _held
  rm -f "$(NF)"
  mkdir "$(NF)"
  _answer toy Issue-7 01 a
  [ "$status" -eq 1 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$D/STUCK" ]
  grep -q '^Done:        ' "$(R1)"
  ! grep -q '^Notified:' "$(R1)" || false
}

@test "action: the option's action runs once and is recorded in the record and the checklist log" {
  _ptree
  _held
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(wc -l < "$PROBE_LOG" | tr -d ' ')" -eq 1 ]
  [ "$(cat "$PROBE_LOG")" = "ok toy Issue-7 01" ]
  [ "$(grep -c '^Action:      probe ok done ' "$(R1)")" -eq 1 ]
  [ "$(grep -c '  answer: question 01 action probe ok done$' "$CK")" -eq 1 ]
  # The Action: line sits between By: and Done:.
  [ "$(grep -E '^(By|Action|Done):' "$(R1)" | cut -d: -f1 | xargs)" = "By Action Done" ]
}

@test "not parked: after a refused park the row returns to [~] and the line ends ; no resume" {
  _held_active improve
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -q '^- \[~\]  5\. improve$' "$CK"
  [ "$(grep -c '  answer: answered question 01 (a); no resume$' "$CK")" -eq 1 ]
  [ "$(_field detail)" = "operator question 01 at improve; answered a; no resume" ]
  [ "$output" = "answered question 01: $(R1)" ]
}

@test "row: a STUCK whose row reads x, or is absent from the active block, is answered, no row changes, the line ends ; no resume and stdout says the row was not returned" {
  _held
  sed -i 's/^- \[?\]  5\. improve$/- [x]  5. improve/' "$CK"
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -q '^- \[x\]  5\. improve$' "$CK"
  [ "$(grep -c '  answer: answered question 01 (a); no resume$' "$CK")" -eq 1 ]
  [ "$(sed -n 2p <<<"$output")" = "row not returned: improve reads x" ]
  _reset
  _held
  sed -i '/^- \[?\]  5\. improve$/d' "$CK"
  local before
  before="$(_rows "$CK")"
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_rows "$CK")" = "$before" ]
  [ "$(grep -c '  answer: answered question 01 (a); no resume$' "$CK")" -eq 1 ]
  [ "$(sed -n 2p <<<"$output")" = "row not returned: improve reads absent" ]
}

@test "text: a text-only answer records Option (none), the joined text and (text)" {
  local t="$BATS_TEST_TMPDIR"
  _held
  printf 'first line\r\nsecond  line\r\n' > "$t/reply.txt"
  _answer toy Issue-7 01 --text-file "$t/reply.txt"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -qx 'Option:      (none)' "$(R1)"
  grep -qx 'Text:        first line second  line' "$(R1)"
  [ "$(grep -c '  answer: answered question 01 (text); resume$' "$CK")" -eq 1 ]
  [ "$(_field detail)" = "operator question 01 at improve; answered (text); resume" ]
  ! grep -q 'second' "$(NF)" || false
  _reset
  _held
  python3 -c 'import sys; sys.stdout.buffer.write(("é" * 2000).encode())' > "$t/long.txt"
  _answer toy Issue-7 01 --text-file "$t/long.txt"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(grep '^Text:' "$(R1)" | cut -c14- | python3 -X utf8 -c 'import sys; print(len(sys.stdin.buffer.read().decode().rstrip("\n")))' | tr -d '\r')" -eq 2000 ]
}

@test "which: a STUCK and a leftover record with its number → the STUCK is answered and the record replaced" {
  _held
  mkdir -p "$D/questions"
  cp "$D/STUCK" "$(R1)"
  _answer toy Issue-7 001 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$D/STUCK" ]
  [ "$(find "$D/questions" -name '*.md' | wc -l | tr -d ' ')" -eq 1 ]
  [ "$(grep -c '^## Answer$' "$(R1)")" -eq 1 ]
  grep -q '^Notified:    ' "$(R1)"
}

# ---- Task 3: an in-session record, --in-session -----------------------------

# _norm <file>: the file with each timestamp and the By: value as tokens.
_norm() { sed -E 's/^(Created|Answered|Done|Notified):( +).*$/\1:\2<ts>/; s/^By:( +).*$/By:\1<by>/' "$1"; }

@test "in session: an option answer is recorded in place and changes no mark and no parked entry" {
  _asked improve
  local rows st n0
  rows="$(_rows "$CK")"
  st="$(cat "$DA_HOME/state/toy.toml")"
  n0="$(_lines)"
  _answer toy Issue-7 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -f "$REC" ]
  grep -qx 'By:          in session' "$REC"
  [ "$(grep -E '^(Option|Text|Answered|By|Done|Notified):' "$REC" | cut -d: -f1 | xargs)" = "Option Text Answered By Done Notified" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = answered ]
  [ "$(_field question)" = "$(_native "$REC")" ]
  [ "$(_field detail)" = "operator question 01 at improve; answered a; no resume" ]
  [ "$(grep -c '  answer: answered question 01 (a) in session; no resume$' "$CK")" -eq 1 ]
  [ "$(_rows "$CK")" = "$rows" ]
  [ "$(cat "$DA_HOME/state/toy.toml")" = "$st" ]
  [ "$output" = "answered question 01: $REC" ]
}

@test "in session: --text-file with no option records Option (none) and runs no action" {
  _ptree
  _asked improve
  printf 'do it my way\n' > "$BATS_TEST_TMPDIR/reply.txt"
  _answer toy Issue-7 01 --text-file "$BATS_TEST_TMPDIR/reply.txt" --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -qx 'Option:      (none)' "$REC"
  grep -qx 'Text:        do it my way' "$REC"
  grep -qx 'By:          in session' "$REC"
  ! grep -q '^Action:' "$REC" || false
  [ ! -e "$PROBE_LOG" ]
  [ "$(grep -c '  answer: answered question 01 (text) in session; no resume$' "$CK")" -eq 1 ]
}

@test "in session: a STUCK answered with --in-session on a parked issue returns the row to [P], the line ends ; resume, and no resume command is printed" {
  _held
  _answer toy Issue-7 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -q '^- \[P\]  5\. improve$' "$CK"
  [ "$(grep -c '  answer: answered question 01 (a) in session; resume$' "$CK")" -eq 1 ]
  [ "$(_field detail)" = "operator question 01 at improve; answered a; resume" ]
  grep -qx 'By:          in session' "$(R1)"
  [ "$output" = "answered question 01: $(R1)" ]
}

@test "same record: an answered hold and an answered ask have the same header, sections and block" {
  local t="$BATS_TEST_TMPDIR"
  _held improve
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  _norm "$(R1)" > "$t/hold.md"
  _reset
  _asked improve
  _answer toy Issue-7 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  _norm "$REC" > "$t/ask.md"
  diff "$t/hold.md" "$t/ask.md"
  grep -qx '## Answer' "$t/ask.md"
}

# ---- Task 4: re-run, --finish, interruption, race, lock ---------------------

_answered_lines() { if [ -f "$(NF)" ]; then grep -c '"event":"answered"' "$(NF)" || true; else echo 0; fi; }

# _rewind <stage>: from a completed answer to the held improve question in
# _ptree, undo every stage after <stage>, so the tree is the one a run that
# stopped there leaves. Stages, in order: answer, performed, action, row,
# move, done, line. $PROBE_LOG is truncated whatever the stage.
_rewind() {
  local st="$1" R
  R="$(R1)"
  : > "$PROBE_LOG"
  sed -i '/^Notified:/d' "$R"
  [ "$st" != line ] || return 0
  sed -i '$d' "$(NF)"
  [ "$st" != "done" ] || return 0
  sed -i '/^Done:/d' "$R"
  [ "$st" != move ] || return 0
  mv "$R" "$D/STUCK"
  # A stop before the move leaves no empty questions/: the run's EXIT trap
  # removes the one it made.
  if [ "$st" != row ]; then
    sed -i 's/^- \[P\]  5\. improve$/- [?]  5. improve/' "$CK"
    sed -i '/  answer: answered question 01 (/d' "$CK"
    if [ "$st" != action ]; then
      sed -i '/^Action:/d' "$D/STUCK"
      sed -i '/  answer: question 01 action /d' "$CK"
      [ "$st" = performed ] || rm -f "$D/questions/.performed-01-probe"
    fi
  fi
  rmdir "$D/questions" 2>/dev/null || true
}

# _completed: a fresh held improve question in the probe tree, answered `a`.
# The first call answers it and keeps a copy; later calls restore the copy.
_completed() {
  local c="$BATS_TEST_TMPDIR/completed"
  if [ -d "$c" ]; then
    rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
    cp -a "$c/devdoc" "$DEVDOC"
    cp -a "$c/state/." "$DA_HOME/state/"
    return 0
  fi
  _reset
  _held
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  mkdir -p "$c"
  cp -a "$DEVDOC" "$c/devdoc"
  cp -a "$DA_HOME/state" "$c/state"
}

# _dump: every file under the devdoc and the state dir, path then content,
# each timestamp a token — two runs' trees compare equal when only time differs.
_dump() {
  local f
  find "$DEVDOC" "$DA_HOME/state" | sort
  while IFS= read -r f; do
    printf '== %s\n' "$f"
    sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]+)?)?([+-][0-9]{2}:?[0-9]{2}|Z)?/<ts>/g' "$f"
  done < <(find "$DEVDOC" "$DA_HOME/state" -type f | sort)
}

@test "rewind: each injected stop leaves the tree a completed answer leaves when rewound to that stage" {
  _ptree
  local t="$BATS_TEST_TMPDIR" saved
  # Stopped after ## Answer: the action failed.
  _completed
  _rewind answer
  _dump > "$t/want"
  _reset
  _held
  PROBE_FAIL=1 _answer toy Issue-7 01 a
  [ "$status" -eq 5 ]
  _dump > "$t/got"
  diff "$t/want" "$t/got"
  # Stopped after the row: the move failed.
  _completed
  _rewind row
  _dump > "$t/want"
  _reset
  _held
  _mv_shim "/questions/01-improve.md"
  PATH="$SHIM:$PATH" _answer toy Issue-7 01 a
  [ "$status" -eq 5 ]
  _dump > "$t/got"
  diff "$t/want" "$t/got"
  # Stopped after Done: the appender failed.
  _completed
  _rewind "done"
  _dump > "$t/want"
  _reset
  _held
  saved="$(cat "$(NF)")"
  rm -f "$(NF)"
  mkdir "$(NF)"
  _answer toy Issue-7 01 a
  [ "$status" -eq 1 ]
  rmdir "$(NF)"
  printf '%s\n' "$saved" > "$(NF)"
  _dump > "$t/got"
  diff "$t/want" "$t/got"
}

@test "rerun: the same answer again exits 0 and changes nothing; another option or text exits 2 and names the recorded one" {
  _held
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ]
  local before
  before="$(_snap)"
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_snap)" = "$before" ]
  _answer toy Issue-7 01 b
  _refused recorded
  [[ "$(sed -n 2p <<<"$stderr")" == "  recorded: Option a, Text (none), Answered "*", By operator" ]]
  [ "$(_snap)" = "$before" ]
  printf 'and this\n' > "$BATS_TEST_TMPDIR/reply.txt"
  _leg recorded toy Issue-7 01 a --text-file "$BATS_TEST_TMPDIR/reply.txt"
}

@test "finish: --finish on an open question exits 2 not-answered and on a done one exits 0" {
  _held
  local before
  before="$(_snap)"
  _leg not-answered toy Issue-7 01 --finish
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ]
  before="$(_snap)"
  _answer toy Issue-7 01 --finish
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_snap)" = "$before" ]
}

@test "interrupted: from every stopping point --finish and a plain re-run complete the answer once" {
  _ptree
  local st cmd legs=0 R
  R="$(R1)"
  for st in answer performed action row move "done" line; do
    for cmd in finish rerun; do
      _completed
      _rewind "$st"
      if [ "$cmd" = finish ]; then _answer toy Issue-7 01 --finish; else _answer toy Issue-7 01 a; fi
      echo "# leg: $st $cmd" >&2
      [ "$status" -eq 0 ] || { echo "$st $cmd: rc=$status err=$stderr" >&2; return 1; }
      [ ! -e "$D/STUCK" ]
      [ "$(grep -c '^## Answer$' "$R")" -eq 1 ]
      [ "$(grep -c '^Action:' "$R")" -eq 1 ]
      if [ "$st" = answer ]; then
        [ "$(wc -l < "$PROBE_LOG" | tr -d ' ')" -eq 1 ]
      else
        [ "$(wc -l < "$PROBE_LOG" | tr -d ' ')" -eq 0 ]
      fi
      [ "$(grep -c '  answer: answered question 01 ' "$CK")" -eq 1 ]
      [ "$(grep -c '  answer: question 01 action ' "$CK")" -eq 1 ]
      grep -q '^- \[P\]  5\. improve$' "$CK"
      [ "$(tail -2 "$R" | cut -d: -f1 | xargs)" = "Done Notified" ]
      [ "$(find "$D/questions" -name '*.md' | wc -l | tr -d ' ')" -eq 1 ]
      if [ "$st" = line ]; then
        [ "$(_answered_lines)" -eq 2 ]
        [ "$(python3 "$PLUGIN_ROOT/tests/helpers/notify_probe.py" field "$(NF)" -2 question)" = "$(_field question)" ]
      else
        [ "$(_answered_lines)" -eq 1 ]
      fi
      [[ "$(_field detail)" == *"; resume" ]]
      [ "$(sed -n 2p <<<"$output")" = "If no launcher runs this issue: /devagent:resume toy Issue-7" ]
      legs=$((legs + 1))
    done
  done
  [ "$legs" -eq 14 ]
}

@test "interrupted: a re-run with a different option is refused and names the recorded one" {
  _ptree
  _completed
  _rewind answer
  local before
  before="$(_snap)"
  _answer toy Issue-7 01 b
  _refused recorded
  [[ "$(sed -n 2p <<<"$stderr")" == "  recorded: Option a, "* ]]
  [ "$(_snap)" = "$before" ]
}

@test "interrupted: an in-session record stopped after ## Answer is finished by --finish with ; no resume" {
  _ptree
  _asked improve
  PROBE_FAIL=1 _answer toy Issue-7 01 a --in-session
  [ "$status" -eq 5 ]
  ( _lib; [ "$(question_state "$REC")" = unfinished ] )
  _answer toy Issue-7 01 --finish
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_field detail)" = "operator question 01 at improve; answered a; no resume" ]
  [ "$(grep -c '  answer: answered question 01 (a) in session; no resume$' "$CK")" -eq 1 ]
  [ "$(tail -2 "$REC" | cut -d: -f1 | xargs)" = "Done Notified" ]
  [ "$(wc -l < "$PROBE_LOG" | tr -d ' ')" -eq 1 ]
}

# _gate: a PATH dir whose `date -Iseconds` (answer.sh's Answered: stamp, the
# first such call, under the lock) signals `ready` and waits for `go`, once.
_gate() {
  local real t="$BATS_TEST_TMPDIR"
  real="$(command -v date)"
  GATE="$t/gate"
  mkdir -p "$GATE"
  cat > "$GATE/date" <<SH
#!/usr/bin/env bash
case " \$* " in
  *" -Iseconds "*)
    if mkdir "$t/armed" 2>/dev/null; then
      : > "$t/ready"
      while [ ! -e "$t/go" ]; do sleep 0.05; done
    fi ;;
esac
exec "$real" "\$@"
SH
  chmod +x "$GATE/date"
}

# _race <second option>: answer `a` paused at its stamp, start the second
# answer, check it waits, release the first. Sets RC1, RC2, ERR2.
_race() {
  local t="$BATS_TEST_TMPDIR" p1 p2
  _gate
  PATH="$GATE:$PATH" env -u DEVAGENT_UNATTENDED "$S/answer.sh" toy Issue-7 01 a > "$t/a1.out" 2> "$t/a1.err" 3>&- &
  p1=$!
  for _ in $(seq 200); do [ -e "$t/ready" ] && break; sleep 0.05; done
  [ -e "$t/ready" ]
  [ -e "$D/questions/.lock" ]
  env -u DEVAGENT_UNATTENDED "$S/answer.sh" toy Issue-7 01 "$1" > "$t/a2.out" 2> "$t/a2.err" 3>&- &
  p2=$!
  sleep 1
  kill -0 "$p2"
  : > "$t/go"
  RC1=0 RC2=0
  wait "$p1" || RC1=$?
  wait "$p2" || RC2=$?
  ERR2="$(cat "$t/a2.err")"
}

@test "race: two different answers leave one ## Answer and the second names the first" {
  _held
  _race b
  [ "$RC1" -eq 0 ] || { cat "$BATS_TEST_TMPDIR/a1.err" >&2; return 1; }
  [ "$RC2" -eq 2 ] || { echo "rc2=$RC2 $ERR2" >&2; return 1; }
  [[ "$(head -1 <<<"$ERR2")" == "answer.sh: refused (recorded): "* ]]
  [[ "$(sed -n 2p <<<"$ERR2")" == "  recorded: Option a, "* ]]
  [ "$(grep -c '^## Answer$' "$(R1)")" -eq 1 ]
}

@test "race: two identical answers leave one answer and both exit 0" {
  _held
  _race a
  [ "$RC1" -eq 0 ] || { cat "$BATS_TEST_TMPDIR/a1.err" >&2; return 1; }
  [ "$RC2" -eq 0 ] || { echo "rc2=$RC2 $ERR2" >&2; return 1; }
  [ "$(grep -c '^## Answer$' "$(R1)")" -eq 1 ]
  [ "$(_answered_lines)" -eq 1 ]
}

@test "lock: a stale lock exits 4 and writes nothing" {
  _held
  mkdir -p "$D/questions"
  printf '999999\n' > "$D/questions/.lock"
  local before
  before="$(_snap)"
  _answer toy Issue-7 01 a
  [ "$status" -eq 4 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$stderr" == *"$D/questions/.lock"* ]]
  [[ "$(tail -1 <<<"$stderr")" == "answer.sh: the question lock is busy: "* ]]
  [ "$(_snap)" = "$before" ]
}

@test "reopen: after the hand reopen of an answer and a new hold, a new answer returns the row and logs it" {
  _held
  # The first answer stops after the row (the move fails), so its log entry exists.
  _mv_shim "/questions/01-improve.md"
  PATH="$SHIM:$PATH" _answer toy Issue-7 01 a
  [ "$status" -eq 5 ]
  # A hand reopen, the reference's record remedy applied to the STUCK: the
  # block goes, from its `## Answer` line to the end of the file; then the
  # step holds again (a re-entry marks the row [?]).
  sed -i '/^## Answer$/,$d' "$D/STUCK"
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step improve --no-ask
  [ "$status" -eq 0 ] || { echo "hold rc=$status out=$output" >&2; return 1; }
  grep -q '^- \[?\]  5\. improve$' "$CK"
  _answer toy Issue-7 01 b
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -q '^- \[P\]  5\. improve$' "$CK"
  [ "$(grep -c '  answer: answered question 01 (b); resume$' "$CK")" -eq 1 ]
  [ "$(_field detail)" = "operator question 01 at improve; answered b; resume" ]
  grep -qx 'Option:      b' "$(R1)"
}
