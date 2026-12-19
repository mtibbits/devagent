#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/hold-capture.bats — #965: the two capture forms of scripts/hold.sh.
# `--capture <slug>` takes the place of the issue. With `--step` it is a
# capture question: from an unattended session, or with `--no-ask`, the
# question STUCK `<devdoc>/Captures/<slug>/STUCK` (`Step: - <name>[ r<N>]`, no
# `Blocking:` line, the capture answer line) and one `notify` line carrying
# `capture`; from an interactive session the open record
# `questions/<NN>-<name>.md` in the capture's directory, exit 3. With no
# `--step` it is a capture notice: one `notify` line, or the reason on stdout.
# Neither touches an issue's STUCK, a row mark, the parked list, the active
# issue or a checklist log. Every refusal asserts the exact code, the refusal
# id and a byte-identical `_snap`.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/capture-fixture'

setup() {
  setup_tmp_devagent_home
  _toy
  _cap
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"

Q() { printf '%s\n' "$BATS_TEST_TMPDIR/q.md"; }

# _refused <id>: the last run exited 2 with the refusal <id> first on stderr.
_refused() {
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == "hold.sh: refused ($1): "* ]] || { echo "want $1, err=$stderr" >&2; return 1; }
}

# _cu <args...>: hold.sh on project toy from a session a launcher started (the
# marker set).
_cu() { DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy "$@"; }

# _ci <args...>: the same call from the operator's own session (the marker
# unset).
_ci() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/hold.sh" toy "$@"; }

# _cquestion: set CQ to the arguments of a capture question on $SLUG at crrf,
# run r3, with the question file at $(Q) (_cq's, when the test has written
# none): what _chold and _casked pass.
_cquestion() {
  [ -f "$(Q)" ] || _cq
  CQ=(--capture "$SLUG" --step crrf --run r3 --reason r --question-file "$(Q)")
}

# _sha <file>: the file's checksum.
_sha() { sha256sum < "$1"; }

# _type <key>: the JSON type of the last line's <key> (str, null, absent).
_type() { python3 "$PLUGIN_ROOT/tests/helpers/notify_probe.py" type "$(NF)" -1 "$1"; }

# _records: the names of the records under the capture's questions/, in name
# order, on one line; empty when there is none.
_records() {
  local f out=""
  for f in "$CAP/questions"/*.md; do
    [ -e "$f" ] || continue
    out+="${f##*/} "
  done
  printf '%s\n' "$out"
}

# _block <file> <option> <text> [done]: append the `## Answer` block by hand,
# as tests/lib_answer.bats does (label plus padding is 13 columns). Without a
# fourth argument the block has no `Done:` line.
_block() {
  printf '\n## Answer\n\nOption:      %s\nText:        %s\n' "$2" "$3" >> "$1"
  [ -z "${4:-}" ] || printf 'Done:        %s\n' "$4" >> "$1"
}

# ---- the capture question, the unattended way --------------------------------

@test "capture question: a STUCK with Step - crrf r3 and no Blocking line, one notify line carrying capture, and nothing parked" {
  local ck state n0 first
  ck="$(_sha "$CK")"
  state="$(_sha "$DA_HOME/state/toy.toml")"
  n0="$(_lines)"
  _cheld
  [ "$output" = "$CAP/STUCK" ]
  [ "$(sed -n 1p "$CAP/STUCK")" = "Kind:        question" ]
  [ "$(sed -n 2p "$CAP/STUCK")" = "Step:        - crrf r3" ]
  [ "$(sed -n 3p "$CAP/STUCK")" = "Reason:      r" ]
  [ "$(sed -n 4p "$CAP/STUCK")" = "Last good:   (none)" ]
  ! grep -q '^Blocking:' "$CAP/STUCK" || false
  _lib
  [ "$(question_answer_line "$CAP/STUCK")" = "/devagent:answer toy --capture idea 01 a" ]
  [ "$(question_step "$CAP/STUCK")" = crrf ]
  [ "$(question_number "$CAP/STUCK")" = 01 ]
  [ "$(question_state "$CAP/STUCK")" = open ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = notify ]
  [ "$(_field project)" = toy ]
  [ "$(_field capture)" = idea ]
  [ "$(_field issue)" = null ]
  [ "$(_type issue)" = absent ]
  [ "$(_field step)" = crrf ]
  [ "$(_field question)" = "$(_native "$CAP/STUCK")" ]
  [ "$(_field detail)" = "capture question 01 at crrf" ]
  # Nothing of an issue is touched: no mark, no park, no log entry, no STUCK.
  [ "$(_sha "$CK")" = "$ck" ]
  [ "$(_sha "$DA_HOME/state/toy.toml")" = "$state" ]
  [ "$(_parks)" -eq 0 ]
  [ ! -e "$D/STUCK" ]
  # The lock is gone, and so is the questions directory it made.
  [ ! -e "$CAP/questions" ]
  [ "$(ls -A "$CAP" | LC_ALL=C sort | tr '\n' ' ')" = "STUCK draft.md " ]
  # --capture implies --notify-only: with both, the same STUCK but for Created:.
  first="$(grep -v '^Created:' "$CAP/STUCK")"
  [ "$(grep -c '^Created:' "$CAP/STUCK")" -eq 1 ]
  rm "$CAP/STUCK"
  _cheld --notify-only
  [ "$output" = "$CAP/STUCK" ]
  [ "$(grep -v '^Created:' "$CAP/STUCK")" = "$first" ]
  [ "$(_lines)" -eq $((n0 + 2)) ]
  # With no --run the step is the name alone.
  rm "$CAP/STUCK"
  _cu --capture idea --step crrf --reason r --question-file "$(Q)"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(sed -n 2p "$CAP/STUCK")" = "Step:        - crrf" ]
  [ "$(question_step "$CAP/STUCK")" = crrf ]
  [ "$(_field step)" = crrf ]
}

@test "capture question: the STUCK has the umask mode" {
  case "$(uname -s)" in MINGW*|MSYS*) skip "POSIX modes: Git Bash has no umask-driven file modes" ;; esac
  umask 022
  _cheld
  assert_file_mode "$CAP/STUCK" 644
}

@test "capture question: the capture is the named project's own, whatever DEVAGENT_DEVDOC_DIR says" {
  # Another tree holds a capture of the same name: it is never written to.
  local other="$BATS_TEST_TMPDIR/other"
  mkdir -p "$other/Captures/idea"
  cp "$CAP/draft.md" "$other/Captures/idea/draft.md"
  _cquestion
  DEVAGENT_DEVDOC_DIR="$other" DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy "${CQ[@]}"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$CAP/STUCK" ]
  [ -f "$CAP/STUCK" ]
  [ "$(ls -A "$other/Captures/idea")" = draft.md ]
}

@test "capture question: an option tag is checked at the capture's step, as a capture's" {
  local before
  # crrf is a capture's scope at the step crrf; improve is an issue's.
  _cq "improve +3"
  before="$(_snap)"
  _chold 2
  _refused tag-check
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  _cq "crrf +3"
  _cheld
  [ "$output" = "$CAP/STUCK" ]
  grep -qF '[grant: crrf +3]' "$CAP/STUCK"
}

@test "capture question: a second question, a bad slug, a missing draft.md and a bad --run are refused and write nothing" {
  local before slug r m s n=0
  _cheld
  mkdir -p "$DEVDOC/Captures/nodraft"
  before="$(_snap)"
  # A second question, at another step: a capture has one STUCK at a time.
  for m in "" 1; do
    DEVAGENT_UNATTENDED="$m" run --separate-stderr "$S/hold.sh" toy --capture idea --step premise --reason r --question-file "$(Q)"
    _refused capture-stuck || { echo "marker=$m" >&2; return 1; }
    [ "$stderr" = "hold.sh: refused (capture-stuck): the capture already has a STUCK: answer it with /devagent:answer toy --capture idea, or remove a STUCK that is no question" ]
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
  # A path, a leading dot, a leading dash, no such capture, and one with no draft.md.
  n=0
  for slug in a/b .x -x nope nodraft; do
    _cu --capture "$slug" --step crrf --run r3 --reason r --question-file "$(Q)"
    _refused capture || { echo "slug=$slug" >&2; return 1; }
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 5 ]
  [ "$stderr" = "hold.sh: refused (capture): --capture must name a draft under the project's Captures directory" ]
  n=0
  for r in 3 r R3; do
    _cu --capture idea --step crrf --run "$r" --reason r --question-file "$(Q)"
    _refused run || { echo "run=$r" >&2; return 1; }
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 3 ]
  [ "$stderr" = "hold.sh: refused (run): --run must be r and digits" ]
  _cu --capture idea --step Crrf --run r3 --reason r --question-file "$(Q)"
  _refused step-name
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  # The names checklist-log.sh reserves.
  for s in grant round redraft wave; do
    _cu --capture idea --step "$s" --run r3 --reason r --question-file "$(Q)"
    _refused step-name || { echo "step=$s" >&2; return 1; }
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ]
  done
}

@test "capture question: the checks run in the order capture, step name, run, reason, question file, and write nothing" {
  local before bad="$BATS_TEST_TMPDIR/bad.md"
  _cq
  sed 's/^## Evidence$/## Proof/' "$(Q)" > "$bad"
  before="$(_snap)"
  # Each call has the fault it is refused for and the next one's.
  _cu --capture nope --step Crrf --run r3 --reason r --question-file "$(Q)"
  _refused capture
  [ "$(_snap)" = "$before" ]
  _cu --capture idea --step Crrf --run 3 --reason r --question-file "$(Q)"
  _refused step-name
  [ "$(_snap)" = "$before" ]
  _cu --capture idea --step crrf --run 3 --reason " " --question-file "$(Q)"
  _refused run
  [ "$(_snap)" = "$before" ]
  _cu --capture idea --step crrf --run r3 --reason " " --question-file "$BATS_TEST_TMPDIR/absent.md"
  _refused reason
  [ "$(_snap)" = "$before" ]
  _cu --capture idea --step crrf --run r3 --reason $'two\nlines' --question-file "$(Q)"
  _refused reason
  [ "$(_snap)" = "$before" ]
  _cu --capture idea --step crrf --run r3 --reason r --question-file "$BATS_TEST_TMPDIR/absent.md"
  _refused question-file
  [ "$(_snap)" = "$before" ]
  # A malformed question file is refused in an interactive session too.
  _ci --capture idea --step crrf --run r3 --reason r --question-file "$bad"
  _refused heading
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "capture question: a project whose devdoc does not resolve exits 1 with the one message and writes nothing" {
  local before
  _cquestion
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/config.toml" project.toy.devdoc_dir
  before="$(_snap)"
  _cu "${CQ[@]}"
  [ "$status" -eq 1 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$stderr" == *"cannot resolve devdoc_dir for project 'toy'"* ]]
  [ "$(wc -l <<<"$stderr")" -eq 1 ]
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "capture-stuck: a plain STUCK, a done question STUCK and one with no number are refused in both modes and write nothing" {
  local kind m before n=0
  _cheld
  cp "$CAP/STUCK" "$BATS_TEST_TMPDIR/stuck.was"
  for kind in plain finished no-number; do
    case "$kind" in
      plain)     printf 'Step:        - crrf\nReason:      x\n' > "$CAP/STUCK" ;;
      finished)  cp "$BATS_TEST_TMPDIR/stuck.was" "$CAP/STUCK"; _block "$CAP/STUCK" a "(none)" 2026-12-10T00:00:00 ;;
      no-number) grep -v '^/devagent:answer ' "$BATS_TEST_TMPDIR/stuck.was" > "$CAP/STUCK" ;;
    esac
    before="$(_snap)"
    for m in "" 1; do
      _cquestion
      DEVAGENT_UNATTENDED="$m" run --separate-stderr "$S/hold.sh" toy "${CQ[@]}"
      _refused capture-stuck || { echo "$kind marker=$m" >&2; return 1; }
      [ -z "$output" ]
      [ "$(_snap)" = "$before" ] || { echo "$kind marker=$m wrote" >&2; return 1; }
      n=$((n + 1))
    done
  done
  [ "$n" -eq 6 ]
}

@test "capture-unfinished: a question STUCK whose answer is unfinished is refused with its finish line, in both modes, and nothing is written" {
  local m before n=0
  _cheld
  _block "$CAP/STUCK" a "(none)"
  before="$(_snap)"
  for m in "" 1; do
    _cquestion
    DEVAGENT_UNATTENDED="$m" run --separate-stderr "$S/hold.sh" toy "${CQ[@]}"
    _refused capture-unfinished || { echo "marker=$m" >&2; return 1; }
    [ "$stderr" = "hold.sh: refused (capture-unfinished): the capture's question STUCK has an unfinished answer; finish it with /devagent:answer toy --capture idea 01 --finish" ]
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ] || { echo "marker=$m wrote" >&2; return 1; }
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

@test "capture-stuck: another question at the same step over its unanswered STUCK is refused in both modes; the same one is a re-run" {
  local m before n=0 other="$BATS_TEST_TMPDIR/other.md"
  _cheld
  sed 's/^Proceed with round 4?$/Proceed with round 5?/' "$(Q)" > "$other"
  run ! cmp -s "$(Q)" "$other"
  before="$(_snap)"
  for m in "" 1; do
    DEVAGENT_UNATTENDED="$m" run --separate-stderr "$S/hold.sh" toy --capture idea --step crrf --run r4 --reason other --question-file "$other"
    _refused capture-stuck || { echo "marker=$m" >&2; return 1; }
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ] || { echo "marker=$m wrote" >&2; return 1; }
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
  # The same question again is a re-run: the line is sent again, the STUCK stays.
  _cheld
  [ "$output" = "$CAP/STUCK" ]
}

@test "capture-stuck: a STUCK that appears before the publish is refused and is left as it was" {
  # An `ln` that writes another stop's STUCK at its target and then fails: the
  # race the no-clobber publish is for.
  local real shim="$BATS_TEST_TMPDIR/shim" n0
  real="$(command -v ln)"
  mkdir -p "$shim"
  cat > "$shim/ln" <<SH
#!/usr/bin/env bash
for last; do :; done
case "\$last" in
  */STUCK) printf 'Step:        - crrf\nReason:      another stop\n' > "\$last"; exit 1 ;;
esac
exec "$real" "\$@"
SH
  chmod +x "$shim/ln"
  n0="$(_lines)"
  _cquestion
  PATH="$shim:$PATH" DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy "${CQ[@]}"
  _refused capture-stuck
  [ -z "$output" ]
  [ "$(cat "$CAP/STUCK")" = "$(printf 'Step:        - crrf\nReason:      another stop')" ]
  [ "$(_lines)" -eq "$n0" ]
  [ ! -e "$CAP/questions" ]
}

@test "capture question: usage errors exit 2 and write nothing" {
  local before n=0
  _cq
  before="$(_snap)"
  _row() {
    run --separate-stderr "$S/hold.sh" "$@"
    _refused usage || { echo "row: $*" >&2; return 1; }
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ] || { echo "wrote: $*" >&2; return 1; }
    n=$((n + 1))
  }
  # An <issue> positional beside --capture, and --capture twice.
  _row toy Issue-7 --capture idea --step crrf --reason r --question-file "$(Q)"
  _row toy --capture idea --capture idea --step crrf --reason r --question-file "$(Q)"
  # --run on a notice, and --run with no question file.
  _row toy --capture idea --run r3 --reason r
  _row toy --capture idea --step crrf --run r3 --no-ask
  # --reason and --question-file come together.
  _row toy --capture idea --step crrf --reason r
  _row toy --capture idea --step crrf --no-ask --question-file "$(Q)"
  # Neither a question file nor --no-ask; a notice with a question file or no reason.
  _row toy --capture idea --step crrf
  _row toy --capture idea --reason r --question-file "$(Q)"
  _row toy --capture idea
  _row toy --capture idea --no-ask
  # --run twice, --run with no --capture, a flag with no value, no project.
  _row toy --capture idea --step crrf --run r3 --run r3 --reason r --question-file "$(Q)"
  _row toy Issue-7 --step improve --run r3 --reason r --question-file "$(Q)"
  _row toy --step crrf --reason r --question-file "$(Q)" --capture
  _row toy --capture idea --step crrf --reason r --question-file "$(Q)" --run
  _row --capture idea --step crrf --reason r --question-file "$(Q)"
  _row nope --capture idea --step crrf --reason r --question-file "$(Q)"
  [ "$n" -eq 16 ]
}

# ---- the ask, the fallback and the takeover ----------------------------------

@test "interactive: an open record under the capture's questions, no STUCK, no line, exit 3; asked again it is rewritten in place" {
  local n0 ck
  ck="$(_sha "$CK")"
  n0="$(_lines)"
  _casked
  [ "$output" = "$CAP/questions/01-crrf.md" ]
  [ ! -e "$CAP/STUCK" ]
  [ "$(_lines)" -eq "$n0" ]
  _lib
  [ "$(question_state "$REC")" = open ]
  ! grep -q '^Blocking:' "$REC" || false
  [ "$(sed -n 1p "$REC")" = "Kind:        question" ]
  [ "$(sed -n 2p "$REC")" = "Step:        - crrf r3" ]
  [ "$(sed -n 4p "$REC")" = "Last good:   (none)" ]
  [ "$(question_answer_line "$REC")" = "/devagent:answer toy --capture idea 01 a" ]
  [ "$(question_open_record "$CAP" crrf)" = "$REC" ]
  [ ! -e "$CAP/questions/.lock" ]
  [ -z "$(find "$CAP/questions" -name '.tmp.*')" ]
  [ "$(_sha "$CK")" = "$ck" ]
  # Asked again, with other question text: the same path, one record, the new text.
  sed -i 's/^Proceed with round 4?$/Proceed with round 5?/' "$(Q)"
  _casked
  [ "$output" = "$CAP/questions/01-crrf.md" ]
  [ "$(_records)" = "01-crrf.md " ]
  grep -qxF 'Proceed with round 5?' "$REC"
  [ ! -e "$CAP/STUCK" ]
  [ "$(_lines)" -eq "$n0" ]
}

@test "fallback: --no-ask moves the open record's question and number into the STUCK and removes the record" {
  local before body n0
  # With no open record: refused, and the questions directory the lock made is gone.
  before="$(_snap)"
  _ci --capture idea --step crrf --no-ask
  _refused no-question
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  _casked
  _lib
  body="$(question_body "$REC")"
  [ -n "$body" ]
  n0="$(_lines)"
  _ci --capture idea --step crrf --no-ask
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$CAP/STUCK" ]
  [ "$(question_number_of "$CAP/STUCK")" = 01 ]
  [ "$(question_body "$CAP/STUCK")" = "$body" ]
  [ "$(sed -n 2p "$CAP/STUCK")" = "Step:        - crrf r3" ]
  [ "$(question_reason "$CAP/STUCK")" = r ]
  ! grep -q '^Blocking:' "$CAP/STUCK" || false
  [ ! -e "$REC" ]
  [ -z "$(_records)" ]
  [ ! -e "$CAP/questions/.lock" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = notify ]
  [ "$(_field capture)" = idea ]
  [ "$(_field question)" = "$(_native "$CAP/STUCK")" ]
  [ "$(_field detail)" = "capture question 01 at crrf" ]
}

@test "takeover: unattended, an open record left by an earlier session is taken into the STUCK with its number" {
  local n0
  _casked
  sed -i 's/^Proceed with round 4?$/Proceed with round 5?/' "$(Q)"
  n0="$(_lines)"
  _chold 0
  [ "$output" = "$CAP/STUCK" ]
  [ "$(question_number_of "$CAP/STUCK")" = 01 ]
  grep -qxF 'Proceed with round 5?' "$CAP/STUCK"
  [ -z "$(_records)" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field detail)" = "capture question 01 at crrf" ]
}

# ---- the re-run over the capture's own STUCK ---------------------------------

@test "line re-sent: after exit 1 with a failing appender the same call sends the line and leaves the STUCK alone" {
  local sum n0
  mkdir -p "$(NF)"   # a directory where the file goes makes the append fail
  _chold 1
  [ "$output" = "$CAP/STUCK" ]
  [ -f "$CAP/STUCK" ]
  rmdir "$(NF)"
  sum="$(_sha "$CAP/STUCK")"
  n0="$(_lines)"
  _chold 0
  [ "$output" = "$CAP/STUCK" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_sha "$CAP/STUCK")" = "$sum" ]
  [ "$(_field event)" = notify ]
  [ "$(_field capture)" = idea ]
  [ "$(_field question)" = "$(_native "$CAP/STUCK")" ]
  [ "$(_field detail)" = "capture question 01 at crrf" ]
  # No log proves a line, so a third call sends one more.
  _chold 0
  [ "$output" = "$CAP/STUCK" ]
  [ "$(_lines)" -eq $((n0 + 2)) ]
  [ "$(_sha "$CAP/STUCK")" = "$sum" ]
  [ ! -e "$CAP/questions" ]
}

@test "capture: an interactive re-run over an unattended STUCK re-sends the line and exits 0" {
  local sum n0
  _cheld
  sum="$(_sha "$CAP/STUCK")"
  n0="$(_lines)"
  _cquestion
  _ci "${CQ[@]}"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$CAP/STUCK" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = notify ]
  [ "$(_field capture)" = idea ]
  [ "$(_field step)" = crrf ]
  [ "$(_field question)" = "$(_native "$CAP/STUCK")" ]
  [ "$(_field detail)" = "capture question 01 at crrf" ]
  # No ask: the STUCK's bytes stay and no record is written.
  [ "$(_sha "$CAP/STUCK")" = "$sum" ]
  [ -z "$(_records)" ]
  [ ! -e "$CAP/questions" ]
}

@test "re-run: an open record with the STUCK's number, left by a stopped takeover, is removed" {
  local sum n0
  # Stopped after the STUCK was published and before the record's removal.
  _casked
  cp "$REC" "$CAP/STUCK"
  sum="$(_sha "$CAP/STUCK")"
  n0="$(_lines)"
  _chold 0
  [ "$output" = "$CAP/STUCK" ]
  [ ! -e "$REC" ]
  [ -z "$(_records)" ]
  [ "$(_sha "$CAP/STUCK")" = "$sum" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field detail)" = "capture question 01 at crrf" ]
}

# ---- refusals inside the checks and the lock ---------------------------------

@test "refused line and busy lock: nothing is written" {
  # A relative devdoc_dir gives a relative STUCK path, which the line's
  # `question` rule (absolute) refuses: the leg of tests/hold.bats.
  local before
  cp "$DA_HOME/config.toml" "$BATS_TEST_TMPDIR/config.was"
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.toy.devdoc_dir '"devdoc"'
  before="$(_snap)"
  cd "$BATS_TEST_TMPDIR"
  _chold 2
  _refused notify
  [ -z "$output" ]
  [ ! -e "$CAP/STUCK" ]
  [ "$(_snap)" = "$before" ]
  # An interactive re-run sends a line too, so it checks it first.
  cp "$BATS_TEST_TMPDIR/config.was" "$DA_HOME/config.toml"
  _cheld
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.toy.devdoc_dir '"devdoc"'
  before="$(_snap)"
  _cquestion
  _ci "${CQ[@]}"
  _refused notify
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  # A lock another command holds: exit 1 after the wait.
  cp "$BATS_TEST_TMPDIR/config.was" "$DA_HOME/config.toml"
  rm "$CAP/STUCK"
  mkdir -p "$CAP/questions"
  printf '999999\n' > "$CAP/questions/.lock"
  before="$(_snap)"
  _chold 1
  [[ "$stderr" == *"hold: lock busy: $CAP/questions/.lock"* ]]
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "unfinished: a record of the step with an unfinished answer is refused unfinished" {
  local before m n=0
  _casked
  _block "$REC" a "(none)"
  before="$(_snap)"
  for m in "" 1; do
    _cquestion
    DEVAGENT_UNATTENDED="$m" run --separate-stderr "$S/hold.sh" toy "${CQ[@]}"
    _refused unfinished || { echo "marker=$m" >&2; return 1; }
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
  # --no-ask with no question file: the unfinished record is not "no question".
  _ci --capture idea --step crrf --no-ask
  _refused unfinished
  [ "$(_snap)" = "$before" ]
  # A record that cannot be read is refused by its path.
  rm "$REC"
  mkdir "$CAP/questions/01-crrf.md"
  before="$(_snap)"
  _chold 2
  [ "$stderr" = "hold.sh: refused (unreadable): cannot read $CAP/questions/01-crrf.md; fix it, then retry" ]
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

# ---- the capture notice ------------------------------------------------------

@test "capture notice: one notify line carrying capture and the reason, no STUCK and no record; interactive it is printed" {
  local n0 before long
  n0="$(_lines)"
  _cu --capture idea --notify-only --reason "waiting on #5"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = notify ]
  [ "$(_field project)" = toy ]
  [ "$(_field capture)" = idea ]
  [ "$(_type issue)" = absent ]
  [ "$(_field detail)" = "waiting on #5" ]
  [ "$(_type step)" = null ]
  [ "$(_type question)" = null ]
  [ "$(ls -A "$CAP")" = draft.md ]
  # --capture implies --notify-only: without it, the same line.
  _cu --capture idea --reason "waiting on #5"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_lines)" -eq $((n0 + 2)) ]
  [ "$(_field event)" = notify ]
  [ "$(_field capture)" = idea ]
  [ "$(_field detail)" = "waiting on #5" ]
  [ "$(_type step)" = null ]
  [ "$(_type question)" = null ]
  [ "$(ls -A "$CAP")" = draft.md ]
  # Interactive: the reason on stdout, and no line; --no-ask sends it.
  before="$(_snap)"
  _ci --capture idea --reason "waiting on #5"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "waiting on #5" ]
  [ "$(_lines)" -eq $((n0 + 2)) ]
  [ "$(_snap)" = "$before" ]
  _ci --capture idea --reason "waiting on #5" --no-ask
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_lines)" -eq $((n0 + 3)) ]
  [ "$(_field capture)" = idea ]
  [ "$(ls -A "$CAP")" = draft.md ]
  # A 121-byte reason is refused in both modes; 120 bytes is a notice.
  long="$(printf 'x%.0s' $(seq 1 120))"
  before="$(_snap)"
  _cu --capture idea --reason "${long}x"
  _refused notice-reason
  [ "$(_snap)" = "$before" ]
  _ci --capture idea --reason "${long}x"
  _refused notice-reason
  [ "$(_snap)" = "$before" ]
  _ci --capture idea --reason "$long"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$long" ]
  [ "$(_snap)" = "$before" ]
  # The capture is checked before the reason is read.
  _ci --capture nope --reason " "
  _refused capture
  [ "$(_snap)" = "$before" ]
}

# ---- numbering and the subagent's ask ----------------------------------------

@test "numbering: a capture counts its own questions" {
  # Issue-7 has the records 01 and 02 (notify-only questions at improve and reap).
  local s
  _cq
  for s in improve reap; do
    DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy Issue-7 --notify-only --step "$s" --reason r --question-file "$(Q)"
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  done
  [ -f "$D/questions/02-reap.md" ]
  _cheld
  [ "$(question_number_of "$CAP/STUCK")" = 01 ]
  [ "$(_field detail)" = "capture question 01 at crrf" ]
  # Answered: the STUCK is the done record questions/01-crrf.md.
  _canswer 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  _lib
  [ "$(question_state "$CAP/questions/01-crrf.md")" = "done" ]
  _cheld
  [ "$(question_number_of "$CAP/STUCK")" = 02 ]
  [ "$(_field detail)" = "capture question 02 at crrf" ]
  [ "$(_records)" = "01-crrf.md " ]
  # The issue's own count is where it was: its next question is 03.
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy Issue-7 --notify-only --step prune --reason r --question-file "$(Q)"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/questions/03-prune.md" ]
}

@test "subagent ask: a caller whose hold.sh --capture exits 3 hands back ASK: and the recorded reply answers that record" {
  local asker="$PLUGIN_ROOT/tests/fixtures/hold/capture-asker.sh" n0
  _cq
  n0="$(_lines)"
  run --separate-stderr env -u DEVAGENT_UNATTENDED bash "$asker" "$S" toy idea "$(Q)"
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "ASK: $CAP/questions/01-crrf.md" ]
  _lib
  [ "$(question_state "$CAP/questions/01-crrf.md")" = open ]
  [ ! -e "$CAP/STUCK" ]
  [ "$(_lines)" -eq "$n0" ]
  # Any other exit is handed back as it is: here a capture that does not exist.
  run --separate-stderr env -u DEVAGENT_UNATTENDED bash "$asker" "$S" toy nope "$(Q)"
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "hold exit 2" ]
  # The session asks the operator and records the reply on that record, in
  # place: the answer command's capture form with --in-session.
  _canswer 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $CAP/questions/01-crrf.md" ]
  grep -qx '## Answer' "$CAP/questions/01-crrf.md"
  grep -qx 'By:          in session' "$CAP/questions/01-crrf.md"
  grep -q '^Done:        [0-9]' "$CAP/questions/01-crrf.md"
  [ "$(question_state "$CAP/questions/01-crrf.md")" = "done" ]
  [ "$(question_answer_value "$CAP/questions/01-crrf.md" Option)" = a ]
  [ ! -e "$CAP/STUCK" ]
  [ "$(_records)" = "01-crrf.md " ]
}
