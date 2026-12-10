#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/notify-only.bats — #965: what scripts/hold.sh tells the operator
# without stopping the issue. A notice (`--notify-only --reason`, no `--step`)
# is one `notify` line from an unattended session or with `--no-ask`, and the
# reason on stdout from an interactive one; it writes nothing in the issue
# directory. Every refusal asserts the exact code, the refusal id and a
# byte-identical `_snap`.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

setup() {
  setup_tmp_devagent_home
  _toy
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"

# _refused <id>: the last run exited 2 with hold.sh's refusal <id> on stderr.
_refused() {
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == "hold.sh: refused ($1): "* ]] || { echo "want $1, err=$stderr" >&2; return 1; }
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

# Task 4 replaces this leg with the notify-only question's own tests.
@test "notify-only question: a well-formed call is not a hold: it exits 1, names what is missing and writes nothing" {
  _q "$BATS_TEST_TMPDIR/q.md"
  local before m n=0
  before="$(_snap)"
  for m in "" 1; do
    DEVAGENT_UNATTENDED="$m" run --separate-stderr "$S/hold.sh" toy Issue-7 --notify-only --step improve --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
    [ "$status" -eq 1 ] || { echo "rc=$status err=$stderr marker=$m" >&2; return 1; }
    [ -z "$output" ]
    [ "$stderr" = "hold.sh: a notify-only question (--notify-only --step) is not implemented yet" ]
    [ "$(_snap)" = "$before" ]
    DEVAGENT_UNATTENDED="$m" run --separate-stderr "$S/hold.sh" toy Issue-7 --notify-only --step improve --no-ask
    [ "$status" -eq 1 ] || { echo "rc=$status err=$stderr marker=$m --no-ask" >&2; return 1; }
    [ "$(_snap)" = "$before" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}
