#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/notify-only.bats — #965: what scripts/hold.sh tells or asks the
# operator without stopping the issue. A notice (`--notify-only --reason`, no
# `--step`) is one `notify` line from an unattended session or with `--no-ask`,
# and the reason on stdout from an interactive one; it writes nothing in the
# issue directory. A notify-only question (`--notify-only --step`) is a record
# questions/<NN>-<step>.md whose second header line is `Blocking:    no`, with
# one `notify` line the unattended way and exit 3 from an interactive session;
# `--no-ask` with no question file sends the line for the step's open record.
# Neither touches STUCK, a row mark, the parked list, the active issue or the
# checklist log. A notify-only question is answered in place by
# scripts/answer.sh, read apart from a hold of the same step, listed by `where`
# and `status`, and stops neither `next`, `resume` nor `pull`. Every refusal
# asserts the exact code, the refusal id and a byte-identical `_snap`.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

setup() {
  setup_tmp_devagent_home
  _toy
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"

# _refused <id> [<script>]: the last run exited 2 with the refusal <id> of
# <script>.sh (hold when left out) first on stderr.
_refused() {
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == "${2:-hold}.sh: refused ($1): "* ]] || { echo "want $1, err=$stderr" >&2; return 1; }
}

# _unattended <args...>: hold.sh on Issue-7 from a session a launcher started
# (the marker set).
_unattended() { DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy Issue-7 "$@"; }

# _interactive <args...>: the same call from the operator's own session (the
# marker unset).
_interactive() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/hold.sh" toy Issue-7 "$@"; }

# _kept: the listing and checksums of the devdoc, and toy's state file: what a
# call that stops nothing leaves as it was (the notifications file is beside
# the state file, so `_snap` cannot be the witness once a line is written).
_kept() {
  find "$DEVDOC" | sort
  find "$DEVDOC" -type f -exec sha256sum {} + | sort
  sha256sum "$DA_HOME/state/toy.toml"
}

# _type <key>: the JSON type of the last line's <key> (str, null, absent).
_type() { python3 "$PLUGIN_ROOT/tests/helpers/notify_probe.py" type "$(NF)" -1 "$1"; }

# ---- the notice (Task 3) ----------------------------------------------------

@test "notice: unattended, one notify line with the reason as detail and a null step and question, and nothing else changes" {
  local before n0
  before="$(_kept)"
  n0="$(_lines)"
  _unattended --notify-only --reason "waiting on #5"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = notify ]
  [ "$(_field project)" = toy ]
  [ "$(_field issue)" = Issue-7 ]
  [ "$(_type capture)" = absent ]
  [ "$(_field detail)" = "waiting on #5" ]
  [ "$(_type step)" = null ]
  [ "$(_type question)" = null ]
  [ "$(_kept)" = "$before" ]
}

@test "notice: interactive, the reason is printed and no line is written; --no-ask writes it" {
  local before kept
  before="$(_snap)"
  kept="$(_kept)"
  _interactive --notify-only --reason "waiting on #5"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "waiting on #5" ]
  [ "$(_lines)" = 0 ]
  [ "$(_snap)" = "$before" ]
  _interactive --notify-only --reason "waiting on #5" --no-ask
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_lines)" = 1 ]
  [ "$(_field event)" = notify ]
  [ "$(_field detail)" = "waiting on #5" ]
  [ "$(_kept)" = "$kept" ]
}

@test "notice: a 121-byte, blank or two-line reason is refused notice-reason; a failing appender exits 1" {
  local before kept long r m n=0
  long="$(printf '€%.0s' $(seq 1 40))"   # 40 three-byte characters: 120 bytes
  [ "$(printf '%s' "$long" | LC_ALL=C wc -c)" -eq 120 ]
  before="$(_snap)"
  kept="$(_kept)"
  # 41 characters and 121 bytes: the count is of bytes. A CR splits a line as
  # a newline does.
  for r in "${long}x" " " $'two\nlines' "two"$'\r'"lines"; do
    for m in "" 1; do
      DEVAGENT_UNATTENDED="$m" LC_ALL=C.UTF-8 run --separate-stderr "$S/hold.sh" toy Issue-7 --notify-only --reason "$r"
      _refused notice-reason || { echo "reason=$r marker=$m" >&2; return 1; }
      [ "$(_snap)" = "$before" ]
      n=$((n + 1))
    done
  done
  [ "$n" -eq 8 ]
  # 120 bytes is a notice.
  LC_ALL=C.UTF-8 _interactive --notify-only --reason "$long"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$long" ]
  [ "$(_snap)" = "$before" ]
  mkdir -p "$(NF)"   # a directory where the file goes makes the append fail
  _unattended --notify-only --reason "waiting on #5"
  [ "$status" -eq 1 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_kept)" = "$kept" ]
}

@test "notice: a line the notifications check refuses is refused notify, and a check that cannot run exits 1; neither writes" {
  # A staged tree: its helper refuses every line (exit 2), then is gone (the
  # check cannot run, as tests/answer.bats's notify_check leg).
  _tree
  printf '%s\n' 'import sys' 'sys.stderr.write("notify: refused (detail): a stub refusal\n")' 'sys.exit(2)' \
    > "$TREE/scripts/lib/_notify.py"
  local before
  before="$(_snap)"
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$TREE/scripts/hold.sh" toy Issue-7 --notify-only --reason "waiting on #5"
  _refused notify
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  rm "$TREE/scripts/lib/_notify.py"
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$TREE/scripts/hold.sh" toy Issue-7 --notify-only --reason "waiting on #5"
  [ "$status" -eq 1 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$stderr" = "notify: io: helper _notify.py is not readable" ]
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "notice: with no --reason it is a usage error in both modes and writes nothing" {
  local before m n=0
  before="$(_snap)"
  for m in "" 1; do
    DEVAGENT_UNATTENDED="$m" run --separate-stderr "$S/hold.sh" toy Issue-7 --notify-only
    _refused usage || { echo "marker=$m" >&2; return 1; }
    [ "$(_snap)" = "$before" ]
    DEVAGENT_UNATTENDED="$m" run --separate-stderr "$S/hold.sh" toy Issue-7 --notify-only --no-ask
    _refused usage || { echo "marker=$m --no-ask" >&2; return 1; }
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

@test "notice: a missing issue or a checklist with no Log is refused as the hold refuses it, before the reason is read" {
  local before
  before="$(_snap)"
  run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/hold.sh" toy Issue-9 --notify-only --reason " "
  _refused issue
  [ "$(_snap)" = "$before" ]
  sed -i '/^## Log$/d' "$CK"
  before="$(_snap)"
  _interactive --notify-only --reason " "
  _refused no-log
  [ "$(_snap)" = "$before" ]
}

# ---- the notify-only question's grammar (Task 3; its behaviour is Task 4) ----

@test "notify-only question: --reason and --question-file come together, with --no-ask too" {
  _q "$BATS_TEST_TMPDIR/q.md"
  local before
  before="$(_snap)"
  _interactive --notify-only --step improve --no-ask --reason r
  _refused usage
  [ "$(_snap)" = "$before" ]
  _interactive --notify-only --step improve --no-ask --question-file "$BATS_TEST_TMPDIR/q.md"
  _refused usage
  [ "$(_snap)" = "$before" ]
}

# ---- the notify-only question (Task 4) ---------------------------------------

Q() { printf '%s\n' "$BATS_TEST_TMPDIR/q.md"; }

# _nq <step> [<args>...]: a notify-only question at <step>, with _q's question
# file, from an unattended session.
_nq() {
  local s="$1"
  shift
  _q "$(Q)"
  _unattended --notify-only --step "$s" --reason r --question-file "$(Q)" "$@"
}

# _nq_ask <step> [<args>...]: the same call from an interactive session.
_nq_ask() {
  local s="$1"
  shift
  _q "$(Q)"
  _interactive --notify-only --step "$s" --reason r --question-file "$(Q)" "$@"
}

# _resend <step>: the call with no question file (`--no-ask` alone), from an
# interactive session: the fallback of an ask that could not be shown, and the
# retry after a line that was not sent.
_resend() { _interactive --notify-only --step "$1" --no-ask; }

# _nq_other <step> [<args>...]: a notify-only question with another text
# (round 5), from the operator's own session, or the unattended way when
# NQ_UNATTENDED is set.
_nq_other() {
  local s="$1"
  shift
  _q "$(Q)"
  sed -i 's/^Proceed with round 4?$/Proceed with round 5?/' "$(Q)"
  if [ -n "${NQ_UNATTENDED:-}" ]; then
    _unattended --notify-only --step "$s" --reason r --question-file "$(Q)" "$@"
  else
    _interactive --notify-only --step "$s" --reason r --question-file "$(Q)" "$@"
  fi
}

# _held: Issue-7 held on a real question at improve (the hold of #962,
# unattended), so parked, with question 01 in STUCK. A copy of tests/answer.bats's.
_held() {
  _q "$(Q)"
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step improve --reason r --question-file "$(Q)"
  [ "$status" -eq 0 ] || { echo "hold rc=$status out=$output" >&2; return 1; }
  [ "$(head -1 "$D/STUCK")" = "Kind:        question" ]
  grep -q '^\[parked\]' "$DA_HOME/state/toy.toml"
  grep -q '^Issue-7 = ' "$DA_HOME/state/toy.toml"
}

# _sha <file>: the file's checksum.
_sha() { sha256sum < "$1"; }

# _records: the names of the records under questions/, sorted, on one line.
_records() { ( cd "$D/questions" && printf '%s ' *.md ); }

@test "notify-only: one record with Blocking: no and one notify line; marks, STUCK, the parked list and the active issue are unchanged" {
  local rows ck state n0 rec="$D/questions/01-improve.md"
  rows="$(_rows "$CK")"
  ck="$(_sha "$CK")"
  state="$(_sha "$DA_HOME/state/toy.toml")"
  n0="$(_lines)"
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  [ "$(sed -n 1p "$rec")" = "Kind:        question" ]
  [ "$(sed -n 2p "$rec")" = "Blocking:    no" ]
  [ "$(sed -n 3p "$rec")" = "Step:        5 improve" ]
  [ "$(sed -n 5p "$rec")" = "Last good:   4 scope" ]
  [ "$(grep -c '^Blocking:' "$rec")" -eq 1 ]
  _lib
  [ "$(question_state "$rec")" = open ]
  [ "$(question_number "$rec")" = 01 ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = notify ]
  [ "$(_field project)" = toy ]
  [ "$(_field issue)" = Issue-7 ]
  [ "$(_field step)" = improve ]
  [ "$(_field question)" = "$(_native "$rec")" ]
  [ "$(_field detail)" = "notify-only question 01 at improve" ]
  [ "$(_rows "$CK")" = "$rows" ]
  [ "$(_sha "$CK")" = "$ck" ]
  [ "$(_sha "$DA_HOME/state/toy.toml")" = "$state" ]
  [ ! -e "$D/STUCK" ]
  [ "$(_parks)" -eq 0 ]
  [ "$(_records)" = "01-improve.md " ]
  [ ! -e "$D/questions/.lock" ]
  [ -z "$(find "$D/questions" -name '.tmp.*')" ]
}

@test "notify-only: the record has the umask mode" {
  case "$(uname -s)" in MINGW*|MSYS*) skip "POSIX modes: Git Bash has no umask-driven file modes" ;; esac
  umask 022
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  assert_file_mode "$D/questions/01-improve.md" 644
}

@test "notify-only: a step that is no checklist row is written as - name with Last good (none)" {
  local before name n=0 rec="$D/questions/01-reap.md"
  before="$(_snap)"
  # An upper-case letter, a _, a digit first, 65 characters, and the names
  # checklist-log.sh reserves.
  for name in Reap re_ap 9x "$(printf 'a%.0s' $(seq 1 65))" grant round redraft wave; do
    _nq "$name"
    _refused step-name || { echo "step=$name" >&2; return 1; }
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 8 ]
  _nq reap
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  [ "$(sed -n 2p "$rec")" = "Blocking:    no" ]
  [ "$(sed -n 3p "$rec")" = "Step:        - reap" ]
  [ "$(sed -n 5p "$rec")" = "Last good:   (none)" ]
  [ "$(_records)" = "01-reap.md " ]
  [ "$(_field step)" = reap ]
  [ "$(_field detail)" = "notify-only question 01 at reap" ]
}

@test "notify-only: a row marked [x] is asked at with its number; the hold's step-done refusal does not apply" {
  local rec="$D/questions/01-draft.md"
  _nq draft
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  [ "$(sed -n 3p "$rec")" = "Step:        2 draft" ]
  [ "$(sed -n 5p "$rec")" = "Last good:   0 pull" ]
}

@test "notify-only: a bad reason is refused before the step is read, and a question file that cannot be read before anything is written" {
  local before
  before="$(_snap)"
  _q "$(Q)"
  _unattended --notify-only --step Reap --reason " " --question-file "$(Q)"
  _refused reason
  [ "$(_snap)" = "$before" ]
  _unattended --notify-only --step improve --reason r --question-file "$BATS_TEST_TMPDIR/absent.md"
  _refused question-file
  [ "$(_snap)" = "$before" ]
  sed -i 's/^## Evidence$/## Proof/' "$(Q)"
  _unattended --notify-only --step improve --reason r --question-file "$(Q)"
  _refused heading
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "notify-only: it is written beside a question STUCK and beside a plain STUCK, whose bytes do not change" {
  local stuck rows state
  _held
  stuck="$(_sha "$D/STUCK")"
  rows="$(_rows "$CK")"
  state="$(_sha "$DA_HOME/state/toy.toml")"
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/questions/02-improve.md" ]
  [ "$(sed -n 2p "$output")" = "Blocking:    no" ]
  [ "$(_sha "$D/STUCK")" = "$stuck" ]
  [ "$(_rows "$CK")" = "$rows" ]
  [ "$(_sha "$DA_HOME/state/toy.toml")" = "$state" ]
  [ "$(_field event)" = notify ]
  [ "$(_field detail)" = "notify-only question 02 at improve" ]
  # A STUCK that is no question (checklist-stuck.sh's).
  rm -rf "${DEVDOC:?}" "${DA_HOME:?}/state"/*
  _toy
  run "$S/checklist-stuck.sh" "$D" "real stop"
  [ "$status" -eq 0 ] || { echo "stuck rc=$status out=$output" >&2; return 1; }
  [ "$(head -1 "$D/STUCK")" = "Step:        5 improve" ]
  stuck="$(_sha "$D/STUCK")"
  rows="$(_rows "$CK")"
  state="$(_sha "$DA_HOME/state/toy.toml")"
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/questions/01-improve.md" ]
  [ "$(sed -n 2p "$output")" = "Blocking:    no" ]
  [ "$(_sha "$D/STUCK")" = "$stuck" ]
  [ "$(_rows "$CK")" = "$rows" ]
  [ "$(_sha "$DA_HOME/state/toy.toml")" = "$state" ]
  [ "$(_field detail)" = "notify-only question 01 at improve" ]
}

@test "notify-only: an unfinished answer at the step, which the hold refuses, does not refuse it" {
  local rec="$D/questions/01-improve.md" sum
  _q "$(Q)"
  _interactive --step improve --reason r --question-file "$(Q)"
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  printf '\n## Answer\n\nOption:      a\n' >> "$rec"
  sum="$(_sha "$rec")"
  _unattended --step improve --reason r --question-file "$(Q)"
  _refused unfinished
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/questions/02-improve.md" ]
  [ "$(_sha "$rec")" = "$sum" ]
  [ ! -e "$D/STUCK" ]
}

@test "notify-only: a refused line exits 2 before the record is written; a failing appender exits 1 with the record written" {
  # A relative devdoc_dir gives a relative record path, which the line's
  # `question` rule (absolute) refuses: the leg of tests/hold.bats.
  local before
  cp "$DA_HOME/config.toml" "$BATS_TEST_TMPDIR/config.was"
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.toy.devdoc_dir '"devdoc"'
  before="$(_snap)"
  cd "$BATS_TEST_TMPDIR"
  _nq improve
  _refused notify
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  cp "$BATS_TEST_TMPDIR/config.was" "$DA_HOME/config.toml"
  mkdir -p "$(NF)"   # a directory where the file goes makes the append fail
  _nq improve
  [ "$status" -eq 1 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/questions/01-improve.md" ]
  [ "$(sed -n 2p "$D/questions/01-improve.md")" = "Blocking:    no" ]
  [ ! -e "$D/questions/.lock" ]
  [ ! -e "$D/STUCK" ]
}

@test "notify-only: after a failed append, the no-file --no-ask call re-sends the line for the same record" {
  local rec="$D/questions/01-improve.md" sum n0
  mkdir -p "$(NF)"
  _nq improve
  [ "$status" -eq 1 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  rmdir "$(NF)"
  sum="$(_sha "$rec")"
  n0="$(_lines)"
  _unattended --notify-only --step improve --no-ask
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = notify ]
  [ "$(_field question)" = "$(_native "$rec")" ]
  [ "$(_field detail)" = "notify-only question 01 at improve" ]
  [ "$(_sha "$rec")" = "$sum" ]
  [ "$(_records)" = "01-improve.md " ]
}

@test "numbering: two concurrent notify-only questions at different steps get different numbers, neither the open STUCK's" {
  _held
  local stuck n0 s f
  stuck="$(_sha "$D/STUCK")"
  n0="$(_lines)"
  for s in improve commit; do
    f="$BATS_TEST_TMPDIR/$s"
    ( rc=0
      DEVAGENT_UNATTENDED=1 "$S/hold.sh" toy Issue-7 --notify-only --step "$s" --reason r --question-file "$(Q)" \
        > "$f.out" 2> "$f.err" || rc=$?
      echo "$rc" > "$f.rc" ) &
  done
  wait
  for s in improve commit; do
    f="$BATS_TEST_TMPDIR/$s"
    [ "$(cat "$f.rc")" = 0 ] || { echo "$s: rc=$(cat "$f.rc")"; cat "$f.err"; return 1; } >&2
    [[ "$(cat "$f.out")" == "$D/questions/"0[23]"-$s.md" ]]
    [ -f "$(cat "$f.out")" ]
  done
  # The two numbers are 02 and 03, in either order; 01 is the STUCK's.
  [ "$(cd "$D/questions" && printf '%s\n' *.md | cut -d- -f1 | sort | tr '\n' ' ')" = "02 03 " ]
  [ "$(question_number_of "$D/STUCK")" = 01 ]
  [ "$(_sha "$D/STUCK")" = "$stuck" ]
  [ "$(_lines)" -eq $((n0 + 2)) ]
  [ ! -e "$D/questions/.lock" ]
}

@test "interactive: an open record with Blocking: no, no line, exit 3; the same ask re-asks it and another is refused notify-pending" {
  local rec="$D/questions/01-improve.md" sum
  _nq_ask improve
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  [ "$(sed -n 2p "$rec")" = "Blocking:    no" ]
  [ "$(_lines)" = 0 ]
  [ ! -e "$D/STUCK" ]
  _lib
  [ "$(question_state "$rec")" = open ]
  # It is not a blocking ask: the hold's finder does not see it.
  [ -z "$(question_open_record "$D" improve)" ]
  sum="$(_sha "$rec")"
  # The same question again: the open record is asked again, and nothing is written.
  _nq_ask improve
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  [ "$(_sha "$rec")" = "$sum" ]
  [ "$(_records)" = "01-improve.md " ]
  [ "$(_lines)" = 0 ]
  # Another question at the step, in both modes: refused, and nothing is written,
  # so the door, which reads the step's newest answer, never passes one over.
  local before m
  before="$(_snap)"
  for m in "" 1; do
    NQ_UNATTENDED="$m" _nq_other improve
    _refused notify-pending || { echo "marker=$m" >&2; return 1; }
    [ "$stderr" = "hold.sh: refused (notify-pending): the step already has a notify-only question whose answer is not yet acted on, $rec: answer it, or act on its answer, first, or ask the new one at another step name" ]
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ]
  done
  # At another step it is a new record.
  _nq_other reap
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/questions/02-reap.md" ]
}

@test "fallback: --no-ask with no question file sends the line for the open record and writes no second record" {
  local before rec="$D/questions/01-improve.md" sum n0
  # With no record: refused, and the questions directory the lock made is gone.
  before="$(_snap)"
  _resend improve
  _refused no-question
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  _nq_ask improve
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  sum="$(_sha "$rec")"
  n0="$(_lines)"
  _resend improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  [ "$(_sha "$rec")" = "$sum" ]
  [ "$(_records)" = "01-improve.md " ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = notify ]
  [ "$(_field step)" = improve ]
  [ "$(_field question)" = "$(_native "$rec")" ]
  [ "$(_field detail)" = "notify-only question 01 at improve" ]
  # Another step has no record of its own.
  before="$(_snap)"
  _resend commit
  _refused no-question
  [ "$(_snap)" = "$before" ]
  # With two open (one made by hand: hold.sh keeps one open per step), the
  # line names the higher number.
  cp "$rec" "$D/questions/02-improve.md"
  n0="$(_lines)"
  _resend improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/questions/02-improve.md" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field question)" = "$(_native "$D/questions/02-improve.md")" ]
  [ "$(_field detail)" = "notify-only question 02 at improve" ]
  [ "$(_records)" = "01-improve.md 02-improve.md " ]
}

@test "fallback: an open blocking record of the step is no notify-only record: no-question, and nothing is written" {
  local before
  _q "$(Q)"
  _interactive --step improve --reason r --question-file "$(Q)"
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/questions/01-improve.md" ]
  before="$(_snap)"
  _resend improve
  _refused no-question
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "script use: --no-ask with the same question file over an open record sends its line and writes no record; another is refused" {
  local sum n0 before
  _nq_ask improve
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  sum="$(_sha "$D/questions/01-improve.md")"
  n0="$(_lines)"
  _nq_ask improve --no-ask
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/questions/01-improve.md" ]
  [ "$(_records)" = "01-improve.md " ]
  [ "$(_sha "$D/questions/01-improve.md")" = "$sum" ]
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field question)" = "$(_native "$D/questions/01-improve.md")" ]
  [ "$(_field detail)" = "notify-only question 01 at improve" ]
  before="$(_snap)"
  _nq_other improve --no-ask
  _refused notify-pending
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "two questions at one step: the second waits until the first answer is acted on, so the door passes no answer over" {
  local rec1="$D/questions/01-improve.md" rec2="$D/questions/02-improve.md" before
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec1" ]
  run --separate-stderr "$S/answer.sh" toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  # Answered, not yet acted on: the door returns it, and a new question waits.
  run --separate-stderr "$S/answer-for-step.sh" toy Issue-7 improve --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "$rec1"$'\t'a ]
  before="$(_kept)"
  NQ_UNATTENDED=1 _nq_other improve
  _refused notify-pending
  [[ "$stderr" == *", $rec1: "* ]]
  [ -z "$output" ]
  [ "$(_kept)" = "$before" ]
  # Acted on: the door returns nothing, and the new question is asked.
  run "$S/checklist-log.sh" "$D" improve "acted on question 01 (a)"
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output" >&2; return 1; }
  run --separate-stderr "$S/answer-for-step.sh" toy Issue-7 improve --notify-only
  [ -z "$output" ]
  NQ_UNATTENDED=1 _nq_other improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec2" ]
}

# ---- the library's two functions (Task 4) ------------------------------------

@test "library: question_mark_nonblocking adds the line once, and only to a question render" {
  _lib
  _q "$(Q)"
  local f="$BATS_TEST_TMPDIR/render" plain="$BATS_TEST_TMPDIR/plain" was
  question_render "$(Q)" toy Issue-7 improve 5 r "4 scope" 01 t > "$f"
  cp "$f" "$f.was"
  question_mark_nonblocking "$f"
  [ "$(sed -n 1p "$f")" = "Kind:        question" ]
  [ "$(sed -n 2p "$f")" = "Blocking:    no" ]
  # Nothing else moved: without line 2 it is the render.
  [ "$(sed 2d "$f")" = "$(cat "$f.was")" ]
  [ "$(wc -l < "$f")" -eq $(( $(wc -l < "$f.was") + 1 )) ]
  [ "$(stuck_header_value "$f" Blocking)" = no ]
  # A second mark is refused, and so is a file whose first line is not the
  # question's Kind: line; neither file changes.
  was="$(_sha "$f")"
  run question_mark_nonblocking "$f"
  [ "$status" -eq 1 ]
  [ "$(_sha "$f")" = "$was" ]
  stuck_render 5 improve r "4 scope" t > "$plain"
  was="$(_sha "$plain")"
  run question_mark_nonblocking "$plain"
  [ "$status" -eq 1 ]
  [ "$(_sha "$plain")" = "$was" ]
  run question_mark_nonblocking "$BATS_TEST_TMPDIR/absent"
  [ "$status" -eq 1 ]
  [ ! -e "$BATS_TEST_TMPDIR/absent" ]
}

@test "library: question_open_notify_record is the highest open Blocking: no record named for the step" {
  _lib
  _q "$(Q)"
  # _rec <NN> <step> [notify]: a rendered record, marked when asked.
  _rec() {
    question_render "$(Q)" toy Issue-7 "$2" 5 r "4 scope" "$1" t > "$D/questions/$1-$2.md"
    [ -z "${3:-}" ] || question_mark_nonblocking "$D/questions/$1-$2.md"
  }
  [ -z "$(question_open_notify_record "$D" improve)" ]
  mkdir -p "$D/questions"
  _rec 01 improve notify
  _rec 02 improve notify
  _rec 03 improve
  _rec 04 commit notify
  [ "$(question_open_notify_record "$D" improve)" = "$D/questions/02-improve.md" ]
  [ "$(question_open_notify_record "$D" commit)" = "$D/questions/04-commit.md" ]
  [ -z "$(question_open_notify_record "$D" prune)" ]
  # The blocking finder sees the other one.
  [ "$(question_open_record "$D" improve)" = "$D/questions/03-improve.md" ]
  # An answered record is not open, finished or not.
  printf '\n## Answer\n\nOption:      a\n' >> "$D/questions/02-improve.md"
  [ "$(question_open_notify_record "$D" improve)" = "$D/questions/01-improve.md" ]
  printf '\n## Answer\n\nOption:      a\nDone:        t\n' >> "$D/questions/01-improve.md"
  [ -z "$(question_open_notify_record "$D" improve)" ]
}

# ---- answering, reading and showing them on an issue (Task 5) ----------------
# A test marked (HEAD) pins what answer.sh, next.sh and the report already did
# for a `Blocking: no` record before hold.sh could write one, and names the
# mutant that turns it red.

# _answer <args...>: answer.sh as the operator (the marker unset).
_answer() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/answer.sh" "$@"; }

# _block_of <file> <lines-before>: the lines after the first <lines-before>,
# timestamps replaced by <ts>. A copy of tests/answer.bats's.
_block_of() {
  tail -n +"$(( $2 + 1 ))" "$1" | sed -E 's/^(Answered|Done|Notified):( +)[^ ].*$/\1:\2<ts>/; s/^(Action: +.* done ).*$/\1<ts>/'
}

# _pullable: toy gains an issue source and the gh-stub (argv logged). A copy of
# tests/hold-guards.bats's.
_pullable() {
  cat >> "$DA_HOME/config.toml" <<EOF2

[project.toy.issue_source]
backend = "github"
repo = "o/toy"
dir_prefix = "Issue-"
EOF2
  STUB_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUB_BIN"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$STUB_BIN/gh"
  chmod +x "$STUB_BIN/gh"
  export PATH="$STUB_BIN:$PATH" GH_STUB_CASE=standard GH_STUB_ARGV_LOG="$BATS_TEST_TMPDIR/argv"
}

@test "same step: a hold and a notify-only question at draftmr are answered apart and read apart" {
  local r1="$D/questions/01-draftmr.md" r2="$D/questions/02-draftmr.md" sum
  _lib
  # The fixture gains a draftmr row, pending, after commit.
  sed -i '/^- \[ \] 12\. commit$/a - [ ] 14. draftmr' "$CK"
  grep -qxF -- '- [ ] 14. draftmr' "$CK"
  _nq draftmr
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$r1" ]
  [ "$(sed -n 2p "$r1")" = "Blocking:    no" ]
  sum="$(_sha "$r1")"
  # The hold of the same step takes its own number and leaves the record alone.
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/hold.sh" toy Issue-7 --step draftmr --reason r --question-file "$(Q)"
  [ "$status" -eq 0 ] || { echo "hold rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/STUCK" ]
  [ "$(question_number "$D/STUCK")" = 02 ]
  [ "$(question_number "$r1")" = 01 ]
  [ "$(_sha "$r1")" = "$sum" ]
  [ "$(_records)" = "01-draftmr.md " ]
  # Answered apart: 01 in place, and the hold still stands, unanswered.
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(sed -n 1p <<<"$output")" = "answered question 01: $r1" ]
  [ "$(question_state "$r1")" = "done" ]
  [ "$(question_state "$D/STUCK")" = open ]
  grep -q '^- \[?\] 14\. draftmr$' "$CK"
  sum="$(_sha "$r1")"
  _answer toy Issue-7 02 b
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(sed -n 1p <<<"$output")" = "answered question 02: $r2" ]
  [ ! -e "$D/STUCK" ]
  [ "$(question_state "$r2")" = "done" ]
  [ "$(_sha "$r1")" = "$sum" ]
  [ "$(_records)" = "01-draftmr.md 02-draftmr.md " ]
  # Read apart: each flag returns its own answer.
  run answer_for_step "$D" draftmr --notify-only
  [ "$status" -eq 0 ]
  [ "$output" = "$r1"$'\t'a ]
  run answer_for_step "$D" draftmr --blocking
  [ "$status" -eq 0 ]
  [ "$output" = "$r2"$'\t'b ]
}

@test "reading: a notify-only answer at reap, no row of the checklist, is read through the door until it is acted on" {
  local rec="$D/questions/01-reap.md" door="$S/answer-for-step.sh"
  _nq reap
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  [ "$(sed -n 3p "$rec")" = "Step:        - reap" ]
  # Open: there is no answer yet.
  run --separate-stderr "$door" toy Issue-7 reap --notify-only
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $rec" ]
  run --separate-stderr "$door" toy Issue-7 reap --notify-only
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec"$'\t'a ]
  [ -z "$stderr" ]
  # The blocking forms still want a row of the checklist.
  run --separate-stderr "$door" toy Issue-7 reap --blocking
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  # The step logs that it acted, and the answer is not returned again.
  run "$S/checklist-log.sh" "$D" reap "acted on question 01 (a)"
  [ "$status" -eq 0 ] || { echo "log rc=$status out=$output" >&2; return 1; }
  run --separate-stderr "$door" toy Issue-7 reap --notify-only
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "answer (HEAD): a notify-only record is answered in place" {
  # Mutant: answer.sh's move to the history (stage 6, `if (( is_stuck ))`) made
  # unconditional: with no STUCK to move, the answer stops at exit 5.
  local rec="$D/questions/01-improve.md" orig="$BATS_TEST_TMPDIR/rec.orig" rows state n0 nlines
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  cp "$rec" "$orig"
  nlines="$(wc -l < "$orig" | tr -d ' ')"
  rows="$(_rows "$CK")"
  state="$(_sha "$DA_HOME/state/toy.toml")"
  n0="$(_lines)"
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $rec" ]
  # The path is unchanged: the record is where it was asked, and nothing moved.
  [ "$(_records)" = "01-improve.md " ]
  [ ! -e "$D/STUCK" ]
  head -c "$(wc -c < "$orig")" "$rec" | cmp - "$orig"
  # `## Answer`, `Done:` and `Notified:`, in that order.
  [ "$(_block_of "$rec" "$nlines")" = "$(printf '%s\n' '' '## Answer' '' 'Option:      a' 'Text:        (none)' \
    'Answered:    <ts>' 'By:          operator' 'Done:        <ts>' 'Notified:    <ts>')" ]
  ( _lib; [ "$(question_state "$rec")" = "done" ] )
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = answered ]
  [ "$(_field step)" = improve ]
  [ "$(_field question)" = "$(_native "$rec")" ]
  [ "$(_field detail)" = "operator question 01 at improve; answered a; no resume" ]
  [ "$(_rows "$CK")" = "$rows" ]
  [ "$(_sha "$DA_HOME/state/toy.toml")" = "$state" ]
  [ "$(grep -c '  answer: answered question 01 (a); no resume$' "$CK")" -eq 1 ]
  [ ! -e "$D/questions/.lock" ]
}

@test "in session: an interactive notify-only record is answered in place with --in-session" {
  local rec="$D/questions/01-improve.md" n0
  _nq_ask improve
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  n0="$(_lines)"
  _answer toy Issue-7 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "answered question 01: $rec" ]
  [ "$(_records)" = "01-improve.md " ]
  [ "$(sed -n 2p "$rec")" = "Blocking:    no" ]
  grep -qxF 'By:          in session' "$rec"
  _lib
  [ "$(question_answer_value "$rec" By)" = "in session" ]
  [ -n "$(question_answer_value "$rec" Done)" ]
  [ "$(question_state "$rec")" = "done" ]
  # One answered line, the only line: the ask wrote none.
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [ "$(_field event)" = answered ]
  [ "$(_field question)" = "$(_native "$rec")" ]
  [ "$(_field detail)" = "operator question 01 at improve; answered a; no resume" ]
  [ ! -e "$D/STUCK" ]
}

@test "parked: a notify-only answer on a parked issue says nothing of a row not returned, and the park stands" {
  # A notify-only question held no row, so its answer has none to return: at
  # reap, no row of the checklist, and at improve, the row the park marked [P].
  local r1="$D/questions/01-reap.md" r2="$D/questions/02-improve.md" rows state
  _nq reap
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$r1" ]
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$r2" ]
  run "$S/park.sh" toy
  [ "$status" -eq 0 ] || { echo "park rc=$status out=$output" >&2; return 1; }
  grep -q '^- \[P\]  5\. improve$' "$CK"
  grep -q '^Issue-7 = ' "$DA_HOME/state/toy.toml"
  rows="$(_rows "$CK")"
  state="$(_sha "$DA_HOME/state/toy.toml")"
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  ! grep -q 'row not returned' <<<"$output" || false
  ! grep -q 'row not returned' <<<"$stderr" || false
  [ "$output" = "answered question 01: $r1" ]
  [ -z "$stderr" ]
  [ "$(_field detail)" = "operator question 01 at reap; answered a; no resume" ]
  _answer toy Issue-7 02 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  ! grep -q 'row not returned' <<<"$output" || false
  ! grep -q 'row not returned' <<<"$stderr" || false
  [ "$output" = "answered question 02: $r2" ]
  [ -z "$stderr" ]
  [ "$(_field detail)" = "operator question 02 at improve; answered a; no resume" ]
  # The park stands: the marks, the parked list and the cleared active issue.
  [ "$(_rows "$CK")" = "$rows" ]
  [ "$(_sha "$DA_HOME/state/toy.toml")" = "$state" ]
  [ ! -e "$D/STUCK" ]
}

@test "several open (HEAD): without NN a question STUCK and a notify-only record are both listed and nothing is written" {
  # Mutant: `<= 1` to `<= 2` in answer.sh's count of the open questions: the
  # reply then goes to the higher number, unasked.
  local before
  _held
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/questions/02-improve.md" ]
  before="$(_snap)"
  _answer toy Issue-7 a
  _refused ambiguous answer
  [ -z "$output" ]
  [ "$(sed -n 2p <<<"$stderr")" = "  01 improve blocking $D/STUCK" ]
  [ "$(sed -n 3p <<<"$stderr")" = "  02 improve notify-only $D/questions/02-improve.md" ]
  [ "$(wc -l <<<"$stderr" | tr -d ' ')" -eq 3 ]
  [ "$(_snap)" = "$before" ]
}

@test "not blocking (HEAD): an open notify-only question at the current step lets next, resume and pull run" {
  # Mutant: the open-record finder's `Blocking: no` test dropped (the
  # `|| kind=notify-only` line of _question_open_named), so next.sh takes the
  # record for a blocking ask of the step.
  local oq plain sum rec="$D/questions/01-improve.md"
  oq="$(bash -c 'source "$1"; trust_exit_code operator-question' _ "$S/lib/refusals.sh")"
  [[ "$oq" =~ ^[0-9]+$ ]]
  # What next prints for the step with no question at all.
  run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/next.sh" toy
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  plain="$output"
  [[ "$plain" == "dispatch: toy/Issue-7 "* ]]
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  sum="$(_sha "$rec")"
  # Interactive: no ASK block, and the step is dispatched as before.
  run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/next.sh" toy
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$output" != *"ASK:"* ]]
  [ "$output" = "$plain" ]
  # Unattended: the record is not taken over as a hold.
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$S/next.sh" toy
  [ "$status" -ne "$oq" ]
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "$plain" ]
  [ ! -e "$D/STUCK" ]
  [ "$(_sha "$rec")" = "$sum" ]
  # resume: parked by hand, the issue comes back.
  run "$S/park.sh" toy
  [ "$status" -eq 0 ] || { echo "park rc=$status out=$output" >&2; return 1; }
  run --separate-stderr "$S/resume.sh" toy Issue-7
  [ "$status" -eq 0 ] || { echo "resume rc=$status err=$stderr" >&2; return 1; }
  grep -q '^- \[~\]  5\. improve$' "$CK"
  # pull: the parked issue is fetched again.
  _pullable
  run "$S/park.sh" toy
  [ "$status" -eq 0 ] || { echo "park rc=$status out=$output" >&2; return 1; }
  run --separate-stderr "$S/pull.sh" toy 7
  [ "$status" -eq 0 ] || { echo "pull rc=$status err=$stderr" >&2; return 1; }
  grep -q 'issue' "$GH_STUB_ARGV_LOG"
  # The question is still open, byte for byte.
  [ "$(_sha "$rec")" = "$sum" ]
  ( _lib; [ "$(question_state "$rec")" = open ] )
}

@test "display (HEAD): where and status list a real open notify-only record with its path" {
  # Mutant: question_report's note for a record that is not blocking dropped
  # (its `|| note=" ($kind)"` line): the record is listed as a blocking ask.
  local before rec="$D/questions/01-improve.md"
  _nq improve
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rec" ]
  before="$(_snap)"
  # where: the record under Questions:, and the next-step hint still stands.
  run --separate-stderr "$S/where.sh" toy
  [ "$status" -eq 0 ]
  grep -qxF "  open question: Issue-7 01 at improve (notify-only): $rec" <<<"$output"
  [ "$output" = "$(printf '%s\n' \
    "Project: toy" \
    "Active issue: Issue-7" \
    "Current step: 5 (improve) [~]" \
    "Questions:" \
    "  open question: Issue-7 01 at improve (notify-only): $rec" \
    "Next step: 6 (prune)" \
    "" \
    "Run /devagent:next to execute the next step.")" ]
  [ -z "$stderr" ]
  run --separate-stderr "$S/status.sh" toy
  [ "$status" -eq 0 ]
  grep -qxF "    open question: Issue-7 01 at improve (notify-only): $rec" <<<"$output"
  [[ "$(sed -n 2p <<<"$output")" == "  Active: Issue-7 "*" step 5 (improve) [~]" ]]
  [ "$(wc -l <<<"$output" | tr -d ' ')" -eq 3 ]
  [ -z "$stderr" ]
  [ "$(_snap)" = "$before" ]
}
