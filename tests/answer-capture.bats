#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/answer-capture.bats — #965: the capture forms of scripts/answer.sh.
# `--capture <slug>` takes the place of the issue: the operator's reply to a
# capture's question (its question STUCK, or an open record under its
# questions/) is recorded in the capture's own directory by the stages of an
# issue's answer, less the ones a capture has nothing for: `## Answer`, the
# option's action (`Action:`), the move to questions/<NN>-<name>.md, `Done:`,
# one `answered` line carrying `capture`, `Notified:`. No row is marked, no
# checklist log is written and nothing is resumed. An option tagged
# `[grant: crrf +N]` appends one line to the capture's grants.log, once.
# Every refusal asserts the exact code, the refusal id and a byte-identical
# `_snap`.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/capture-fixture'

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
  _cap
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"
USAGE='answer.sh <project> <issue> [<NN>] [<option-id>] [--text-file <path>] [--in-session] | answer.sh <project> <issue> <NN> --finish | answer.sh <project> --capture <slug> [<NN>] [<option-id>] [--text-file <path>] [--in-session] | answer.sh <project> --capture <slug> <NN> --finish'

# R1: the record the capture's question 01 at crrf ends in.
R1() { printf '%s\n' "$CAP/questions/01-crrf.md"; }

# _ptree: a staged tree whose library registers the test-only tag `probe`
# (tests/fixtures/answer/probe-tag.sh); option `a` of every question _cq
# writes carries `[probe: ok]` from here on. Sets TREE, S, PROBE and PROBE_LOG.
# A copy of tests/answer.bats's.
_ptree() {
  TREE="$BATS_FILE_TMPDIR/ptree"
  S="$TREE/scripts"
  # shellcheck disable=SC2034  # read by _cq (lib/capture-fixture)
  PROBE=1
  PROBE_LOG="$BATS_TEST_TMPDIR/probe.log"
  export PROBE_LOG
}

# _ans <args...>: answer.sh from $S as the operator (marker unset), with every
# argument the test's own. _canswer (the fixture) gives `toy --capture $SLUG`.
_ans() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/answer.sh" "$@"; }

# _refused <id> [<script>]: the last run exited 2 with the refusal <id> of
# <script>.sh (answer when left out) first on stderr.
_refused() {
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$(head -1 <<<"$stderr")" == "${2:-answer}.sh: refused ($1): "* ]] || { echo "want $1, err=$stderr" >&2; return 1; }
}

# _reset: a fresh toy devdoc, state dir and capture.
_reset() {
  rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
  _toy
  _cap
}

# _leg <id> <args...>: answer.sh <args> is refused with <id> and writes
# nothing; reads the caller's `before`, counts the caller's `legs`.
_leg() {
  local id="$1"; shift
  _ans "$@"
  _refused "$id" || { echo "leg: $*" >&2; return 1; }
  [ "$(_snap)" = "$before" ] || { echo "wrote: $*" >&2; return 1; }
  legs=$((legs + 1))
}

# _sha <file>: the file's checksum.
_sha() { sha256sum < "$1"; }

# _issues: every file of the two issues and the state dir but the
# notifications file, with its checksum: what a capture's answer never
# changes (no STUCK, no row mark, no parked entry, no checklist log).
_issues() {
  find "$D" "$DEVDOC/Issue-8" "$DA_HOME/state" | grep -v '/notifications\.jsonl' | sort
  find "$D" "$DEVDOC/Issue-8" "$DA_HOME/state" -type f ! -name 'notifications.jsonl*' -exec sha256sum {} + | sort
}

# _type <key>: the JSON type of the last line's <key> (str, null, absent).
_type() { python3 "$PLUGIN_ROOT/tests/helpers/notify_probe.py" type "$(NF)" -1 "$1"; }

_answered_lines() { if [ -f "$(NF)" ]; then grep -c '"event":"answered"' "$(NF)" || true; else echo 0; fi; }

# _block_of <file> <lines-before>: the lines after the first <lines-before>,
# timestamps replaced by <ts>. A copy of tests/answer.bats's.
_block_of() {
  tail -n +"$(( $2 + 1 ))" "$1" | sed -E 's/^(Answered|Done|Notified):( +)[^ ].*$/\1:\2<ts>/; s/^(Action: +.* done ).*$/\1<ts>/'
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

# _grants: the lines of the capture's grants.log, counted; 0 when there is no
# file. What the lines grant is read through question_grant_total.
_grants() { if [ -f "$CAP/grants.log" ]; then wc -l < "$CAP/grants.log" | tr -d ' '; else echo 0; fi; }

# _total: the capture's crrf grants, through the library's reader.
_total() { ( _lib; question_grant_total "$CAP" crrf ); }

# _action <file>: the value of the record's `Action:` line with its stamp
# cut, through the library's reader.
_action() { ( _lib; question_answer_value "$1" Action | sed -E 's/ done .*$/ done/' ); }

# ---- answering a capture's question -----------------------------------------

@test "capture answer: the STUCK moves to the capture's questions and one answered line carries capture" {
  local t="$BATS_TEST_TMPDIR" ck issues n0 mode nlines R
  R="$(R1)"
  ck="$(_sha "$CK")"
  issues="$(_issues)"
  _cheld
  cp "$CAP/STUCK" "$t/stuck.orig"
  mode="$(stat -c %a "$CAP/STUCK")"
  nlines="$(wc -l < "$t/stuck.orig" | tr -d ' ')"
  n0="$(_lines)"
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$CAP/STUCK" ]
  [ -f "$R" ]
  head -c "$(wc -c < "$t/stuck.orig")" "$R" | cmp - "$t/stuck.orig"
  [ "$(_block_of "$R" "$nlines")" = "$(printf '%s\n' '' '## Answer' '' 'Option:      a' 'Text:        (none)' \
    'Answered:    <ts>' 'By:          operator' 'Done:        <ts>' 'Notified:    <ts>')" ]
  [ "$(stat -c %a "$R")" = "$mode" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = answered ]
  [ "$(_field project)" = toy ]
  [ "$(_field capture)" = idea ]
  [ "$(_field issue)" = null ]
  [ "$(_type issue)" = absent ]
  [ "$(_field step)" = crrf ]
  [ "$(_field question)" = "$(_native "$R")" ]
  [ "$(_field detail)" = "capture question 01 at crrf; answered a; no resume" ]
  # One line of stdout: no resume hint follows it.
  [ "$output" = "answered question 01: $R" ]
  [ -z "$stderr" ]
  ( _lib; [ "$(question_state "$R")" = "done" ] )
  [ ! -e "$CAP/questions/.lock" ]
  [ "$(ls -A "$CAP" | LC_ALL=C sort | tr '\n' ' ')" = "draft.md questions " ]
  [ "$(ls -A "$CAP/questions")" = "01-crrf.md" ]
  # Nothing of an issue is touched: no STUCK, no mark, no park, no log entry.
  [ "$(_sha "$CK")" = "$ck" ]
  [ "$(_issues)" = "$issues" ]
  [ ! -e "$D/STUCK" ]
  [ ! -e "$D/questions" ]
  # Without NN the capture's one open question is answered, the same way.
  _reset
  _cheld
  n0="$(_lines)"
  _canswer a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$CAP/STUCK" ]
  [ "$(_block_of "$R" "$nlines")" = "$(printf '%s\n' '' '## Answer' '' 'Option:      a' 'Text:        (none)' \
    'Answered:    <ts>' 'By:          operator' 'Done:        <ts>' 'Notified:    <ts>')" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field capture)" = idea ]
  [ "$(_field detail)" = "capture question 01 at crrf; answered a; no resume" ]
  [ "$output" = "answered question 01: $R" ]
  [ "$(_sha "$CK")" = "$ck" ]
}

@test "capture answer: an in-session record is answered in place" {
  local ck n0
  ck="$(_sha "$CK")"
  _casked
  [ "$REC" = "$(R1)" ]
  n0="$(_lines)"
  _canswer 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -f "$REC" ]
  [ ! -e "$CAP/STUCK" ]
  [ "$(ls -A "$CAP/questions")" = "01-crrf.md" ]
  grep -qx 'By:          in session' "$REC"
  [ "$(grep -E '^(Option|Text|Answered|By|Done|Notified):' "$REC" | cut -d: -f1 | xargs)" = "Option Text Answered By Done Notified" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_answered_lines)" -eq 1 ]
  [ "$(_field event)" = answered ]
  [ "$(_field capture)" = idea ]
  [ "$(_type issue)" = absent ]
  [ "$(_field step)" = crrf ]
  [ "$(_field question)" = "$(_native "$REC")" ]
  [ "$(_field detail)" = "capture question 01 at crrf; answered a; no resume" ]
  [ "$output" = "answered question 01: $REC" ]
  [ "$(_sha "$CK")" = "$ck" ]
  # A text-only reply, without NN: Option (none), and (text) on the line.
  _reset
  _casked
  printf 'file it under\r\nthe epic\r\n' > "$BATS_TEST_TMPDIR/reply.txt"
  _canswer --text-file "$BATS_TEST_TMPDIR/reply.txt" --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -qx 'Option:      (none)' "$REC"
  grep -qx 'Text:        file it under the epic' "$REC"
  [ "$(_field detail)" = "capture question 01 at crrf; answered (text); no resume" ]
  ! grep -q 'epic' "$(NF)" || false
  [ "$(_sha "$CK")" = "$ck" ]
}

@test "capture answer: each bad call is refused and writes nothing" {
  local before legs=0 f="$BATS_TEST_TMPDIR/t.txt"
  printf 'go\n' > "$f"
  # No question of the capture.
  before="$(_snap)"
  _leg no-question toy --capture idea 01 a
  _leg no-question toy --capture idea a
  # A slug that names no draft under the project's Captures directory.
  mkdir -p "$DEVDOC/Captures/nodraft"
  before="$(_snap)"
  _leg capture toy --capture nope 01 a
  [ "$stderr" = "answer.sh: refused (capture): --capture must name a draft under the project's Captures directory" ]
  _leg capture toy --capture nodraft 01 a
  _leg capture toy --capture "a b" 01 a
  _leg capture toy --capture ../Issue-7 01 a
  _leg capture toy --capture .idea 01 a
  _leg capture toy --capture -idea 01 a
  # The capture is held on a question.
  _cheld
  before="$(_snap)"
  # Only the operator answers: the marker set, whatever the form, and before
  # the capture is looked at.
  run --separate-stderr env -u CLAUDE_CODE_SESSION_ID DEVAGENT_UNATTENDED=1 "$S/answer.sh" toy --capture idea 01 a
  _refused unattended
  [ "$(_snap)" = "$before" ]
  run --separate-stderr env -u CLAUDE_CODE_SESSION_ID DEVAGENT_UNATTENDED=1 "$S/answer.sh" toy --capture idea 01 a --in-session
  _refused unattended
  [ "$(_snap)" = "$before" ]
  run --separate-stderr env -u CLAUDE_CODE_SESSION_ID DEVAGENT_UNATTENDED=1 "$S/answer.sh" toy --capture idea 01 --finish
  _refused unattended
  [ "$(_snap)" = "$before" ]
  run --separate-stderr env -u CLAUDE_CODE_SESSION_ID DEVAGENT_UNATTENDED=1 "$S/answer.sh" toy --capture nope 01 a
  _refused unattended
  [ "$(_snap)" = "$before" ]
  # The grammar: --capture takes the issue's place, and is given once.
  _leg usage toy Issue-7 --capture idea 01 a
  [ "$stderr" = "answer.sh: refused (usage): $USAGE" ]
  _leg usage toy Issue-7 --capture idea a
  _leg usage toy --capture idea --capture idea 01 a
  _leg usage toy --capture idea 01 a --capture idea
  _leg usage toy 01 a --capture
  _leg usage toy --capture "" 01 a
  _leg usage --capture idea 01 a
  _leg usage toy --capture idea 01 a b
  _leg usage toy --capture idea a b
  _leg usage toy --capture idea --finish
  _leg usage toy --capture idea 01 a --finish
  _leg usage toy --capture idea 01 --finish --in-session
  _leg usage toy --capture idea 01 --finish --text-file "$f"
  _leg usage toy --capture idea 01 a --x
  _leg usage nosuch --capture idea 01 a
  # The reply's own checks, as an issue's.
  _leg not-answered toy --capture idea 01 --finish
  _leg no-question toy --capture idea 02 a
  _leg option toy --capture idea 01 zz
  _leg no-reply toy --capture idea 01
  _leg text toy --capture idea 01 --text-file "$BATS_TEST_TMPDIR/missing.txt"
  [ "$legs" -eq 28 ]
  # A lock another command holds: exit 4 after the wait.
  mkdir -p "$CAP/questions"
  printf '999999\n' > "$CAP/questions/.lock"
  before="$(_snap)"
  _canswer 01 a
  [ "$status" -eq 4 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$stderr" == *"$CAP/questions/.lock"* ]]
  [[ "$(tail -1 <<<"$stderr")" == "answer.sh: the question lock is busy: "* ]]
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "capture answer: two open questions without NN are refused and both are listed" {
  local before
  _casked
  run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/hold.sh" toy --capture idea --step premise --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ] || { echo "ask rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$CAP/questions/02-premise.md" ]
  before="$(_snap)"
  _canswer a
  _refused ambiguous
  [ "$(sed -n 2p <<<"$stderr")" = "  01 crrf blocking $CAP/questions/01-crrf.md" ]
  [ "$(sed -n 3p <<<"$stderr")" = "  02 premise blocking $CAP/questions/02-premise.md" ]
  [ "$(wc -l <<<"$stderr" | tr -d ' ')" -eq 3 ]
  [ "$(_snap)" = "$before" ]
  # Named, each is answered, at its own step.
  _canswer 02 b --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 02: $CAP/questions/02-premise.md" ]
  [ "$(_field step)" = premise ]
  [ "$(_field detail)" = "capture question 02 at premise; answered b; no resume" ]
  # And the one left open is then the capture's only open question.
  _canswer a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $(R1)" ]
}

@test "capture answer: the capture is the named project's own, whatever DEVAGENT_DEVDOC_DIR says" {
  # Another tree holds a capture of the same name with a question of its own.
  local other="$BATS_TEST_TMPDIR/other" before
  _cheld
  mkdir -p "$other/Captures"
  cp -a "$CAP" "$other/Captures/idea"
  before="$(find "$other" -type f -exec sha256sum {} + | sort)"
  DEVAGENT_DEVDOC_DIR="$other" _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $(R1)" ]
  [ ! -e "$CAP/STUCK" ]
  [ "$(find "$other" -type f -exec sha256sum {} + | sort)" = "$before" ]
}

@test "no guard: a capture's question is asked and answered while the project's active issue is quarantined" {
  # Given no issue, the quarantine guard checks the project's active one
  # (Issue-7 here): a capture has no guard, so its flow leaves before that line.
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#7\nreason screen\nevent ? ?\n' > "$D/QUARANTINE"
  # The control: the issue forms of both scripts are refused by the guard.
  _ans toy Issue-7 01 a
  [ "$status" -eq 11 ] || { echo "control rc=$status err=$stderr" >&2; return 1; }
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy Issue-7 --notify-only --reason "a notice"
  [ "$status" -eq 11 ] || { echo "control rc=$status err=$stderr" >&2; return 1; }
  _cheld
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $(R1)" ]
  # The same with the issue pinned by the environment.
  _cheld
  DEVAGENT_ACTIVE_ISSUE=Issue-7 _canswer 02 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 02: $CAP/questions/02-crrf.md" ]
}

@test "capture answer: a project whose devdoc does not resolve exits 3 with one line and writes nothing" {
  local before
  _cheld
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/config.toml" project.toy.devdoc_dir
  before="$(_snap)"
  _canswer 01 a
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$stderr" = "answer.sh: cannot resolve the devdoc directory of toy" ]
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "notify: a capture's answered line the notifications check refuses exits 2 notify and writes nothing" {
  # A relative devdoc_dir gives a relative record path, which the line's
  # `question` rule (absolute) refuses: the leg of tests/answer.bats.
  local before
  _cheld
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.toy.devdoc_dir '"devdoc"'
  before="$(_snap)"
  cd "$BATS_TEST_TMPDIR"
  _canswer 01 a
  _refused notify
  [ -n "$(sed -n 2p <<<"$stderr")" ] || { echo "err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "capture answer: a failing appender exits 1 after Done and --finish sends the line" {
  local ck
  ck="$(_sha "$CK")"
  _cheld
  rm -f "$(NF)"
  mkdir "$(NF)"
  _canswer 01 a
  [ "$status" -eq 1 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$CAP/STUCK" ]
  grep -q '^Done:        ' "$(R1)"
  ! grep -q '^Notified:' "$(R1)" || false
  rmdir "$(NF)"
  _canswer 01 --finish
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_lines)" -eq 1 ]
  [ "$(_field event)" = answered ]
  [ "$(_field capture)" = idea ]
  [ "$(_field detail)" = "capture question 01 at crrf; answered a; no resume" ]
  [ "$(tail -2 "$(R1)" | cut -d: -f1 | xargs)" = "Done Notified" ]
  [ "$output" = "answered question 01: $(R1)" ]
  [ "$(_sha "$CK")" = "$ck" ]
}

@test "rerun: the same capture answer again exits 0 and changes nothing; another option exits 2 and names the recorded one" {
  local before legs=0
  _cheld
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  before="$(_snap)"
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $(R1)" ]
  [ "$(_snap)" = "$before" ]
  _canswer 01 --finish
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_snap)" = "$before" ]
  _leg recorded toy --capture idea 01 b
  [[ "$(sed -n 2p <<<"$stderr")" == "  recorded: Option a, Text (none), Answered "*", By operator" ]]
  # A new question of the step is 02; the done record 01 is never replaced.
  _cheld
  ( _lib; [ "$(question_number "$CAP/STUCK")" = 02 ] )
  _canswer b
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 02: $CAP/questions/02-crrf.md" ]
  [ "$(ls -A "$CAP/questions" | LC_ALL=C sort | tr '\n' ' ')" = "01-crrf.md 02-crrf.md " ]
}

# ---- the crrf grant ----------------------------------------------------------

@test "capture grant: [grant: crrf +3] appends one grants.log line" {
  local ck issues
  ck="$(_sha "$CK")"
  issues="$(_issues)"
  _cq "crrf +3"
  _cheld
  [ ! -e "$CAP/grants.log" ]
  [ "$(_total)" = 0 ]
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(cat "$CAP/grants.log")" = "grant: crrf +3 (question 01)" ]
  [ "$(_grants)" -eq 1 ]
  [ "$(_total)" = 3 ]
  [ "$(_action "$(R1)")" = "grant crrf +3 done" ]
  [ "$(grep -c '^Action:      grant crrf +3 done [0-9]' "$(R1)")" -eq 1 ]
  # The Action: line sits between By: and Done:.
  [ "$(grep -E '^(By|Action|Done):' "$(R1)" | cut -d: -f1 | xargs)" = "By Action Done" ]
  [ -e "$CAP/questions/.performed-01-grant" ]
  [ "$(_sha "$CK")" = "$ck" ]
  [ "$(_issues)" = "$issues" ]
  # An option without the tag grants nothing.
  _cheld
  _canswer 02 b
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_grants)" -eq 1 ]
  [ "$(_total)" = 3 ]
  # A second question's grant is a second line.
  _cheld
  _canswer 03 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(sed -n 2p "$CAP/grants.log")" = "grant: crrf +3 (question 03)" ]
  [ "$(_grants)" -eq 2 ]
  [ "$(_total)" = 6 ]
  # The same from an in-session record.
  _reset
  _casked
  _canswer 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(cat "$CAP/grants.log")" = "grant: crrf +3 (question 01)" ]
  [ "$(_total)" = 3 ]
  [ "$(_action "$REC")" = "grant crrf +3 done" ]
  grep -qx 'By:          in session' "$REC"
  [ "$(_sha "$CK")" = "$ck" ]
}

@test "capture grant: an answer interrupted after the grant and re-run grants once" {
  # (i) The grant was performed and its marker is gone: the perform finds its
  # line and writes no second.
  _cq "crrf +3"
  _cheld
  ( _lib; question_action_perform grant "crrf +3" toy idea 01 crrf capture )
  [ "$(_grants)" -eq 1 ]
  [ -e "$CAP/questions/.performed-01-grant" ]
  rm "$CAP/questions/.performed-01-grant"
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(cat "$CAP/grants.log")" = "grant: crrf +3 (question 01)" ]
  [ "$(_total)" = 3 ]
  [ "$(grep -c '^Action:' "$(R1)")" -eq 1 ]
  # (ii) The move fails after the grant and its Action: line; --finish
  # completes the answer and grants nothing more.
  _reset
  _cheld
  _mv_shim "/questions/01-crrf.md"
  PATH="$SHIM:$PATH" _canswer 01 a
  [ "$status" -eq 5 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -f "$CAP/STUCK" ]
  [ ! -e "$(R1)" ]
  [ "$(_grants)" -eq 1 ]
  [ "$(_action "$CAP/STUCK")" = "grant crrf +3 done" ]
  _canswer 01 --finish
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$CAP/STUCK" ]
  [ "$(cat "$CAP/grants.log")" = "grant: crrf +3 (question 01)" ]
  [ "$(_total)" = 3 ]
  [ "$(grep -c '^Action:' "$(R1)")" -eq 1 ]
  # (iii) The crash window: the marker is there, Action: is not, and the line
  # was lost. The answer writes it back, once.
  _reset
  _cheld
  ( _lib; question_action_perform grant "crrf +3" toy idea 01 crrf capture )
  : > "$CAP/grants.log"
  [ -e "$CAP/questions/.performed-01-grant" ]
  [ "$(_total)" = 0 ]
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(cat "$CAP/grants.log")" = "grant: crrf +3 (question 01)" ]
  [ "$(_total)" = 3 ]
  # Once Action: is recorded the answer performs nothing more.
  : > "$CAP/grants.log"
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_total)" = 0 ]
}

@test "capture grant: a bad tag is refused at the hold and at the answer" {
  local before v
  before="$(_snap)"
  # At the hold: a scope that is not a capture's, and an N out of range.
  for v in "improve +3" "crrf +0"; do
    _cq "$v"
    _chold 2
    _refused tag-check hold
    [ "$(_snap)" = "$before" ]
  done
  # crrf belongs to the crrf question, not to another step's.
  _cq "crrf +3"
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy --capture idea --step premise --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  _refused tag-check hold
  [ "$(_snap)" = "$before" ]
  run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/hold.sh" toy --capture idea --step premise --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  _refused tag-check hold
  [ "$(_snap)" = "$before" ]
  # At the answer: a record edited after it was asked.
  _casked
  sed -i 's/\[grant: crrf +3\]/[grant: crrf +99]/' "$REC"
  grep -qF '[grant: crrf +99]' "$REC"
  before="$(_snap)"
  _canswer 01 a --in-session
  _refused tag-check
  [ "$(_snap)" = "$before" ]
  [ ! -e "$CAP/grants.log" ]
  # The same for the STUCK, edited to a scope that is an issue's.
  _reset
  _cheld
  sed -i 's/\[grant: crrf +3\]/[grant: improve +3]/' "$CAP/STUCK"
  before="$(_snap)"
  _canswer 01 a
  _refused tag-check
  [ "$(_snap)" = "$before" ]
  [ ! -e "$CAP/grants.log" ]
  # The untagged option is still answered, and grants nothing.
  _canswer 01 b
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$CAP/grants.log" ]
}

@test "capture grant: a grants.log that cannot be read stops the answer with exit 5, and --finish grants once it can" {
  # A directory in the file's place: "cannot tell" is never "not granted yet".
  _cq "crrf +3"
  _cheld
  mkdir "$CAP/grants.log"
  _canswer 01 a
  [ "$status" -eq 5 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$stderr" == *"grant: cannot read $CAP/grants.log; nothing was granted"* ]]
  [ -f "$CAP/STUCK" ]
  ( _lib; [ "$(question_state "$CAP/STUCK")" = unfinished ] )
  [ -z "$(_action "$CAP/STUCK")" ]
  [ ! -e "$CAP/questions/.performed-01-grant" ]
  [ ! -e "$CAP/questions/.lock" ]
  rmdir "$CAP/grants.log"
  _canswer 01 --finish
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(cat "$CAP/grants.log")" = "grant: crrf +3 (question 01)" ]
  [ "$(_total)" = 3 ]
}

# ---- the action record, and an interrupted answer ---------------------------

@test "action record: the test-only action leaves one Action line, one effect and no checklist line" {
  _ptree
  local ck before
  ck="$(_sha "$CK")"
  _cheld
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(grep -c '^Action:      probe ok done ' "$(R1)")" -eq 1 ]
  [ "$(grep -c '^Action:' "$(R1)")" -eq 1 ]
  [ "$(cat "$PROBE_LOG")" = "ok toy idea 01" ]
  [ "$(wc -l < "$PROBE_LOG" | tr -d ' ')" -eq 1 ]
  [ "$(grep -E '^(By|Action|Done):' "$(R1)" | cut -d: -f1 | xargs)" = "By Action Done" ]
  [ -e "$CAP/questions/.performed-01-probe" ]
  [ "$(_sha "$CK")" = "$ck" ]
  # The same answer again exits 0 and changes neither count.
  before="$(_snap)"
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(grep -c '^Action:' "$(R1)")" -eq 1 ]
  [ "$(wc -l < "$PROBE_LOG" | tr -d ' ')" -eq 1 ]
  [ "$(_snap)" = "$before" ]
  [ "$(_sha "$CK")" = "$ck" ]
}

# _rewind <stage>: from a completed answer to the held crrf question in _ptree,
# undo every stage after <stage>, so the tree is the one a run that stopped
# there leaves. Stages, in order: answer, performed, action, move, done, line
# (a capture has no row stage). $PROBE_LOG is truncated whatever the stage.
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
  mv "$R" "$CAP/STUCK"
  if [ "$st" != action ]; then
    sed -i '/^Action:/d' "$CAP/STUCK"
    [ "$st" = performed ] || rm -f "$CAP/questions/.performed-01-probe"
  fi
  # A stop before the move leaves no empty questions/: the run's EXIT trap
  # removes the one it made.
  rmdir "$CAP/questions" 2>/dev/null || true
}

# _completed: a fresh held crrf question in the probe tree, answered `a`. The
# first call answers it and keeps a copy; later calls restore the copy.
_completed() {
  local c="$BATS_TEST_TMPDIR/completed"
  if [ -d "$c" ]; then
    rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
    cp -a "$c/devdoc" "$DEVDOC"
    cp -a "$c/state/." "$DA_HOME/state/"
    return 0
  fi
  _reset
  _cheld
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  mkdir -p "$c"
  cp -a "$DEVDOC" "$c/devdoc"
  cp -a "$DA_HOME/state" "$c/state"
}

# _dump: every file under the devdoc and the state dir, path then content,
# each timestamp a token — two runs' trees compare equal when only time
# differs. A copy of tests/answer.bats's.
_dump() {
  local f
  find "$DEVDOC" "$DA_HOME/state" | sort
  while IFS= read -r f; do
    printf '== %s\n' "$f"
    sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]+)?)?([+-][0-9]{2}:?[0-9]{2}|Z)?/<ts>/g' "$f"
  done < <(find "$DEVDOC" "$DA_HOME/state" -type f | sort)
}

@test "rewind: each injected stop leaves the tree a completed capture answer leaves when rewound to that stage" {
  _ptree
  local t="$BATS_TEST_TMPDIR" saved
  # Stopped after ## Answer: the action failed.
  _completed
  _rewind answer
  _dump > "$t/want"
  _reset
  _cheld
  PROBE_FAIL=1 _canswer 01 a
  [ "$status" -eq 5 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -s "$PROBE_LOG" ]
  _dump > "$t/got"
  diff "$t/want" "$t/got"
  # Stopped after Action: the move failed.
  _completed
  _rewind action
  _dump > "$t/want"
  _reset
  _cheld
  _mv_shim "/questions/01-crrf.md"
  PATH="$SHIM:$PATH" _canswer 01 a
  [ "$status" -eq 5 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  _dump > "$t/got"
  diff "$t/want" "$t/got"
  # Stopped after Done: the appender failed.
  _completed
  _rewind "done"
  _dump > "$t/want"
  _reset
  _cheld
  saved="$(cat "$(NF)")"
  rm -f "$(NF)"
  mkdir "$(NF)"
  _canswer 01 a
  [ "$status" -eq 1 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  rmdir "$(NF)"
  printf '%s\n' "$saved" > "$(NF)"
  _dump > "$t/got"
  diff "$t/want" "$t/got"
}

@test "interrupted: from every stopping point --finish and a plain re-run complete the capture answer once" {
  _ptree
  local st cmd legs=0 R ck
  R="$(R1)"
  ck="$(_sha "$CK")"
  for st in answer performed action move "done" line; do
    for cmd in finish rerun; do
      _completed
      _rewind "$st"
      if [ "$cmd" = finish ]; then _canswer 01 --finish; else _canswer 01 a; fi
      echo "# leg: $st $cmd" >&2
      [ "$status" -eq 0 ] || { echo "$st $cmd: rc=$status err=$stderr" >&2; return 1; }
      [ ! -e "$CAP/STUCK" ]
      [ "$(grep -c '^## Answer$' "$R")" -eq 1 ]
      [ "$(grep -c '^Action:' "$R")" -eq 1 ]
      if [ "$st" = answer ]; then
        [ "$(wc -l < "$PROBE_LOG" | tr -d ' ')" -eq 1 ]
      else
        [ "$(wc -l < "$PROBE_LOG" | tr -d ' ')" -eq 0 ]
      fi
      [ "$(_sha "$CK")" = "$ck" ]
      [ "$(tail -2 "$R" | cut -d: -f1 | xargs)" = "Done Notified" ]
      [ "$(find "$CAP/questions" -name '*.md' | wc -l | tr -d ' ')" -eq 1 ]
      if [ "$st" = line ]; then
        [ "$(_answered_lines)" -eq 2 ]
        [ "$(python3 "$PLUGIN_ROOT/tests/helpers/notify_probe.py" field "$(NF)" -2 question)" = "$(_field question)" ]
      else
        [ "$(_answered_lines)" -eq 1 ]
      fi
      [ "$(_field capture)" = idea ]
      [ "$(_field detail)" = "capture question 01 at crrf; answered a; no resume" ]
      [ "$output" = "answered question 01: $R" ]
      legs=$((legs + 1))
    done
  done
  [ "$legs" -eq 12 ]
}

@test "interrupted: a re-run with a different option is refused and names the recorded one" {
  _ptree
  _completed
  _rewind answer
  local before legs=0
  before="$(_snap)"
  _leg recorded toy --capture idea 01 b
  [[ "$(sed -n 2p <<<"$stderr")" == "  recorded: Option a, "* ]]
}

# ---- reading a capture's answer, and recording that it was acted on ------------
# The reader (answer_for_step --capture), the mark (answer_acted --capture)
# and their door, scripts/answer-for-step.sh, on the record answer.sh wrote.

# The acted-on mark as it stands in the record: label plus padding 13 columns.
ACTED_RE='^Acted:       [0-9T:+-]+$'

# _door <args...>: the door from $S.
_door() { run --separate-stderr "$S/answer-for-step.sh" "$@"; }

@test "capture read: the answer is returned until the caller records that it acted" {
  local R orig="$BATS_TEST_TMPDIR/rec.orig" issues n0
  R="$(R1)"
  _cheld
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  cp "$R" "$orig"
  _lib
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$R"$'\t'a ]
  run --separate-stderr answer_acted --capture "$CAP" 01
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  [[ "$(tail -n 1 "$R")" =~ $ACTED_RE ]]
  head -n -1 "$R" | cmp - "$orig"
  run answer_for_step --capture "$CAP" crrf
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run answer_acted --capture "$CAP" 01
  [ "$status" -eq 0 ]
  [ "$(grep -c '^Acted:' "$R")" -eq 1 ]
  # The same through the door: the read form, --acted 01, the read form.
  _reset
  issues="$(_issues)"
  _cheld
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  cp "$R" "$orig"
  n0="$(_lines)"
  _door toy --capture idea crrf
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$R"$'\t'a ]
  [ -z "$stderr" ]
  cmp "$R" "$orig"
  _door toy --capture idea --acted 01
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ -z "$stderr" ]
  [[ "$(tail -n 1 "$R")" =~ $ACTED_RE ]]
  head -n -1 "$R" | cmp - "$orig"
  _door toy --capture idea crrf
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  # Again: exit 0, and one Acted: line stands.
  _door toy --capture idea --acted 01
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
  [ "$(grep -c '^Acted:' "$R")" -eq 1 ]
  # The line is the door's one write: no notification is sent, no lock or
  # other file is left, and nothing of an issue is touched.
  [ "$(_lines)" -eq "$n0" ]
  [ "$(ls -A "$CAP/questions")" = "01-crrf.md" ]
  [ "$(ls -A "$CAP" | LC_ALL=C sort | tr '\n' ' ')" = "draft.md questions " ]
  [ "$(_issues)" = "$issues" ]
  # The question is still an answered one to the answer command: the same
  # reply again exits 0 and leaves the record as it is.
  cp "$R" "$orig"
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $R" ]
  cmp "$R" "$orig"
  # A second question of the step: its answer is the one returned, and
  # marking it leaves the first record's one mark alone.
  _cheld
  _canswer 02 b
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  _door toy --capture idea crrf
  [ "$status" -eq 0 ]
  [ "$output" = "$CAP/questions/02-crrf.md"$'\t'b ]
  _door toy --capture idea --acted 02
  [ "$status" -eq 0 ]
  [ "$(grep -c '^Acted:' "$CAP/questions/02-crrf.md")" -eq 1 ]
  cmp "$R" "$orig"
  _door toy --capture idea crrf
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "capture door: both forms run with the marker set and beside a quarantined issue, on the named project's own capture" {
  local R other="$BATS_TEST_TMPDIR/other" before refused
  R="$(R1)"
  _cheld
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  # Another tree holds a capture of the same name whose answer is b.
  mkdir -p "$other/Captures"
  cp -a "$CAP" "$other/Captures/idea"
  sed -i 's/^Option:      a$/Option:      b/' "$other/Captures/idea/questions/01-crrf.md"
  ( _lib; [ "$(answer_for_step --capture "$other/Captures/idea" crrf)" = "$other/Captures/idea/questions/01-crrf.md"$'\t'b ] )
  before="$(find "$other" -type f -exec sha256sum {} + | sort)"
  # The project's active issue is quarantined: a guarded script refuses it.
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#7\nreason screen\nevent ? ?\n' > "$D/QUARANTINE"
  refused="$(bash -c 'source "$1"; trust_exit_code quarantine-refused' _ "$S/lib/refusals.sh")"
  _ans toy Issue-7 01 a
  [ "$status" -eq "$refused" ] || { echo "control rc=$status err=$stderr" >&2; return 1; }
  # The read, as an unattended session runs it.
  DEVAGENT_DEVDOC_DIR="$other" DEVAGENT_UNATTENDED=1 DEVAGENT_ACTIVE_ISSUE=Issue-7 _door toy --capture idea crrf
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$R"$'\t'a ]
  [ -z "$stderr" ]
  # The mark, the same way: a capture has no guard, and the door does not
  # refuse on the marker.
  DEVAGENT_DEVDOC_DIR="$other" DEVAGENT_UNATTENDED=1 DEVAGENT_ACTIVE_ISSUE=Issue-7 _door toy --capture idea --acted 01
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ -z "$stderr" ]
  [[ "$(tail -n 1 "$R")" =~ $ACTED_RE ]]
  DEVAGENT_DEVDOC_DIR="$other" DEVAGENT_UNATTENDED=1 DEVAGENT_ACTIVE_ISSUE=Issue-7 _door toy --capture idea crrf
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # The other tree is as it was: its record has no mark.
  [ "$(find "$other" -type f -exec sha256sum {} + | sort)" = "$before" ]
}
