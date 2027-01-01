# tests/lib/crrf-fixture.bash — #928: one capture in crrf's follow-up mode, for
# tests/crrf-run.bats and tests/crrf-followup.bats. Load after
# lib/bats-helpers, lib/hold-fixture, lib/capture-fixture and
# lib/file-gate-fixture. Every step is the real script: stamp-review.sh stamps
# a report, hold.sh asks and answer.sh answers. Only the tracker is a stub.
# shellcheck shell=bash disable=SC2034,SC2154
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322, #338)

ORIGIN=$'[project.toy.issue_source]\nbackend = "github"\nrepo = "o/r"'
FORK=$'[project.toy.issue_source_fork]\nbackend = "github"\nrepo = "me/r"'
OPEN_GATE=$'[project.toy.permissions]\npush_mr = true'

# _crrf_setup: project toy, filing to origin with push_mr = true, the capture
# `idea`, and a tracker that logs each call as one line of $STUB_LOG.
_crrf_setup() {
  setup_tmp_devagent_home
  _toy
  fg_setup
  CRRF="$PLUGIN_ROOT/scripts/capture/crrf-run.sh"
  # The key saves each call a python that tells an absent key from a table.
  _cfg 'default_issue_source = "origin"' "$ORIGIN" "$OPEN_GATE"
  _cap idea
  STUB_DIR="$BATS_TEST_TMPDIR/issue" STUB_LOG="$BATS_TEST_TMPDIR/backend.log"
  mkdir -p "$STUB_DIR"
  cat > "$STUB_DIR/github.sh" <<EOF
#!/usr/bin/env bash
echo "\$1 \$2" >> "$STUB_LOG"
case "\$1" in
  create) [ -z "\${STUB_DIES:-}" ] || exit "\$STUB_DIES"; echo 7 ;;
  repo-owner) printf '2002\tsomeone\n' ;;
  whoami) echo 1001 ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "$STUB_DIR/github.sh"
  export DEVAGENT_ISSUE_BACKEND_DIR="$STUB_DIR"
  unset DEVAGENT_DEVDOC_DIR DEVAGENT_PROJECT DEVAGENT_PERMISSION_PUSH_MR \
    DEVAGENT_ISSUE_BACKEND DEVAGENT_REPO_ORIGIN DEVAGENT_REPO_FORK
}

# _cfg <project keys> [<table>…]: config.toml, whole.
_cfg() {
  local keys="$1" t
  shift
  {
    printf '%s\n' '[project.toy]' "source_dir = \"$SRC\"" "devdoc_dir = \"$DEVDOC\""
    [ -z "$keys" ] || printf '%s\n' "$keys"
    for t in "$@"; do printf '\n%s\n' "$t"; done
  } > "$DA_HOME/config.toml"
  fg_config
}

_created() { if [ -e "$STUB_LOG" ]; then grep -c '^create ' "$STUB_LOG" || true; else echo 0; fi; }

# _report <verdict line> [<blocking>]: one red-team run of the draft as it is:
# redteam.md, stamped. Each differs from the one before, as two runs do.
_report() {
  REPORTS=$(( ${REPORTS:-0} + 1 ))
  bash "$PLUGIN_ROOT/scripts/capture/stamp-review.sh" --begin "$CAP/draft.md" > /dev/null || return 1
  printf '%s\n' "# Red-team: $SLUG" '' "Run: $REPORTS" '' "### Blocking (${2:-0})" '' \
    '### Recommended (0)' '' "$1" > "$CAP/redteam.md"
  bash "$PLUGIN_ROOT/scripts/capture/stamp-review.sh" --end "$CAP/draft.md" > /dev/null
}

# _ran <verdict> [<blocking>]: a red-team run, counted by the real `save`.
_ran() { _report "Verdict: $1" "${2:-0}" && bash "$CRRF" toy save --capture "$SLUG" > /dev/null; }

# _earlier <n>: r1 to r<n>, which the script only counts, as placeholders.
_earlier() {
  local i
  for ((i = 1; i <= $1; i++)); do mkdir -p "$CAP/revisions/r$i"; : > "$CAP/revisions/r$i/redteam.md"; done
}

# _opts [<option line>…]: a question file with these options (the mode's four).
_opts() {
  [ $# -gt 0 ] || set -- '- `more` (recommended) [grant: crrf +1] Run one more red-team round; I may have edited the draft.' \
    '- `go-on` The cause is settled; go on from where it stopped.' \
    '- `by-hand` I file it myself with /devagent:file; do nothing more.' '- `drop` Do not file this one.'
  { printf '%s\n' '## Question' '' 'Go on with this draft?' '' '## Impediment' '' 'The barn door is open.' '' '## Options' ''
    printf '%s\n' "$@"
    printf '%s\n' '' '## Evidence' '' 'redteam.md'; } > "$BATS_TEST_TMPDIR/q.md"
}

# _held <run|-> [<reason>]: hold.sh holds the capture on that file, unattended.
_held() {
  local run=()
  [ "$1" = - ] || run=(--run "$1")
  DEVAGENT_UNATTENDED=1 bash "$PLUGIN_ROOT/scripts/hold.sh" toy --capture "$SLUG" --step crrf "${run[@]}" \
    --reason "${2:-follow-up held: no-ship-verdict}" --question-file "$BATS_TEST_TMPDIR/q.md" > /dev/null
}

# _answered <option|text> <run|-> [<reason>]: a question held at <run> and
# answered so.
_answered() {
  local nn
  case "$1" in
    fixed | stop) _opts '- `fixed` (recommended) I restored the denylist; file again.' '- `stop` File nothing more in this run.' ;;
    odd) _opts '- `odd` (recommended) An option of another command.' ;;
    *) _opts ;;
  esac
  _held "$2" "${3:-}" || return 1
  nn="$(question_number_of "$CAP/STUCK")"
  if [ "$1" = text ]; then
    echo 'Look at the silo first.' > "$BATS_TEST_TMPDIR/reply"
    _canswer "$nn" --text-file "$BATS_TEST_TMPDIR/reply"
  else
    _canswer "$nn" "$1"
  fi
  [ "$status" -eq 0 ] || { echo "answer rc=$status err=$stderr" >&2; return 1; }
}
_mark_acted() { bash "$PLUGIN_ROOT/scripts/answer-for-step.sh" toy --capture "$SLUG" --acted "$1"; }

# _status: crrf-run.sh status into ST, one key per line; it exits 0.
declare -gA ST
_status() {
  local line
  run --separate-stderr bash "$CRRF" toy status --capture "$SLUG"
  [ "$status" -eq 0 ] || { echo "status rc=$status err=$stderr" >&2; return 1; }
  ST=()
  for line in "${lines[@]}"; do ST["${line%%=*}"]="${line#*=}"; done
}
# _next_is <next> <case> <state>; _st_is the same of the ST that is there.
_next_is() { _status && _st_is "$@"; }
_st_is() {
  [ "${ST[next]} ${ST[case]} ${ST[state]}" = "$1 $2 $3" ] \
    || { echo "$SLUG: want '$1 $2 $3', got '${ST[next]} ${ST[case]} ${ST[state]}'" >&2; return 1; }
}
