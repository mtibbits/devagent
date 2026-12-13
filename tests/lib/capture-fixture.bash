# tests/lib/capture-fixture.bash — #965: the capture fixture shared by the
# tests of a capture's operator questions. Load after lib/hold-fixture: it uses
# that file's `_toy` (DEVDOC) and `_q`. The scripts run from $S when the test
# file sets it (a staged tree), else from the plugin's own scripts/.
# shellcheck shell=bash
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322, #338)

# _cap [<slug>]: a capture draft made by hand, $DEVDOC/Captures/<slug>/draft.md
# (default `idea`). Sets SLUG, and CAP to the capture's directory.
_cap() {
  SLUG="${1:-idea}"
  CAP="$DEVDOC/Captures/$SLUG"
  mkdir -p "$CAP"
  printf '# %s\n\nA capture draft.\n' "$SLUG" > "$CAP/draft.md"
}

# _cq [<value>]: _q's question at $BATS_TEST_TMPDIR/q.md. Option `a` is tagged
# `[grant: <value>]` when a value is given, else `[probe: ok]` when PROBE is
# set.
# shellcheck disable=SC2120  # the .bats callers pass a value
_cq() {
  _q "$BATS_TEST_TMPDIR/q.md"
  if [ -n "${1:-}" ]; then
    sed -i "s/^- \`a\` (recommended) /- \`a\` (recommended) [grant: $1] /" "$BATS_TEST_TMPDIR/q.md"
  elif [ -n "${PROBE:-}" ]; then
    sed -i 's/^- `a` (recommended) /- `a` (recommended) [probe: ok] /' "$BATS_TEST_TMPDIR/q.md"
  fi
}

# _chold <rc> [<args>...]: hold.sh asks the capture $SLUG the question at
# $BATS_TEST_TMPDIR/q.md (_cq's, when the test has written none) at step crrf,
# run r3, the unattended way (the marker set), with <args> after it; it exits
# <rc>.
# shellcheck disable=SC2154  # $output/$status are set by `run --separate-stderr` (bats idiom)
_chold() {
  local rc="$1"
  shift
  [ -f "$BATS_TEST_TMPDIR/q.md" ] || _cq
  DEVAGENT_UNATTENDED=1 run --separate-stderr "${S:-$PLUGIN_ROOT/scripts}/hold.sh" toy --capture "$SLUG" \
    --step crrf --run r3 --reason r --question-file "$BATS_TEST_TMPDIR/q.md" "$@"
  [ "$status" -eq "$rc" ] || { echo "capture hold rc=$status out=$output err=$stderr" >&2; return 1; }
}

# _cheld [<args>...]: the capture is held on the question: _chold 0.
_cheld() { _chold 0 "$@"; }

# _casked [<args>...]: the same call from the operator's own session (the
# marker unset) exits 3 and prints the path of what it wrote. Sets REC.
_casked() {
  [ -f "$BATS_TEST_TMPDIR/q.md" ] || _cq
  run --separate-stderr env -u DEVAGENT_UNATTENDED "${S:-$PLUGIN_ROOT/scripts}/hold.sh" toy --capture "$SLUG" \
    --step crrf --run r3 --reason r --question-file "$BATS_TEST_TMPDIR/q.md" "$@"
  [ "$status" -eq 3 ] || { echo "capture ask rc=$status out=$output err=$stderr" >&2; return 1; }
  REC="$output"
  [ -f "$REC" ]
}

# _canswer <args...>: answer.sh on the capture $SLUG as the operator (the
# marker unset).
_canswer() {
  run --separate-stderr env -u DEVAGENT_UNATTENDED "${S:-$PLUGIN_ROOT/scripts}/answer.sh" toy --capture "$SLUG" "$@"
}
