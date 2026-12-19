#!/usr/bin/env bats
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'

setup() {
  setup_tmp_devagent_home
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
  source "$PLUGIN_ROOT/scripts/lib/log.sh"
  source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"
  ISSUE_DIR="$DA_HOME/Issue-1"
  "$PLUGIN_ROOT/scripts/checklist-init.sh" "$ISSUE_DIR"
}
teardown() { teardown_tmp_devagent_home; }

CL="$PLUGIN_ROOT/scripts/checklist-log.sh"
# #965: the two refusal lines, whole.
RESERVED='checklist-log.sh: refused (reserved): the step names grant, round, redraft and wave are written only by the answer command, the round counter, the re-draft and the review wave'
LINE_BREAK='checklist-log.sh: refused (line-break): a step name or message holds a line break or a carriage return'
# A message that spells a line break and a grant line: backslash, n, never a real LF.
FORGED='x\n- 2026-11-09 10:00  grant: improve +3 (question 01)'

# _snap: every path under the issue dir, then each file's checksum (the
# checklist's sha256 among them) — the "nothing was written" witness.
_snap() {
  find "$ISSUE_DIR" | sort
  find "$ISSUE_DIR" -type f -exec sha256sum {} + | sort
}

# _count: the checklist's line count.
_count() { grep -c '' "$ISSUE_DIR/checklist.md"; }

# _refused <line> <snap>: the last run exited 2 with exactly <line> on stderr
# and nothing on stdout, and the issue dir still equals <snap>.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
_refused() {
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$stderr" = "$1" ] || { echo "err=$stderr" >&2; return 1; }
  [ -z "$output" ] || { echo "out=$output" >&2; return 1; }
  [ "$(_snap)" = "$2" ] || { echo "the issue dir changed" >&2; return 1; }
}

# _entry_is <step> <message>: the last log entry is "- <stamp>  <step>: <message>",
# byte for byte after the 18-byte "- YYYY-MM-DD HH:MM".
_entry_is() {
  local last; last="$(log_tail "$ISSUE_DIR" 1)"
  [ "${last:18}" = "  $1: $2" ] || { echo "last=$last" >&2; return 1; }
}

@test "log appends a line" {
  run "$PLUGIN_ROOT/scripts/checklist-log.sh" "$ISSUE_DIR" pull "fetched #42"
  [ "$status" -eq 0 ]
  run grep 'pull: fetched #42' "$ISSUE_DIR/checklist.md"
  [ "$status" -eq 0 ]
}

@test "reserved: grant, a padded capitalised Grant and round exit 2 and write nothing" {
  local before; before="$(_snap)"
  run --separate-stderr "$CL" "$ISSUE_DIR" grant "improve +3"
  _refused "$RESERVED" "$before"
  run --separate-stderr "$CL" "$ISSUE_DIR" " Grant " "improve +3"
  _refused "$RESERVED" "$before"
  run --separate-stderr "$CL" "$ISSUE_DIR" round "improve"
  _refused "$RESERVED" "$before"
}

@test "checklist-log: wave is reserved: padded or capitalised, exit 2, nothing written (#669)" {
  local before; before="$(_snap)"
  run --separate-stderr "$CL" "$ISSUE_DIR" wave "review run 1 waits for redmr"
  _refused "$RESERVED" "$before"
  run --separate-stderr "$CL" "$ISSUE_DIR" " Wave " "pass over review run 1, redmr run 1; fixes none"
  _refused "$RESERVED" "$before"
}

@test "reserved: a redraft step name is refused, exit 2 (#929)" {
  local before; before="$(_snap)"
  run --separate-stderr "$CL" "$ISSUE_DIR" redraft "run 1: plan saved as analysis/x.md"
  _refused "$RESERVED" "$before"
  run --separate-stderr "$CL" "$ISSUE_DIR" " ReDraft" "run 1"
  _refused "$RESERVED" "$before"
}

@test "line break: a real LF or CR in the step name or the message exits 2 and writes nothing" {
  local before; before="$(_snap)"
  run --separate-stderr "$CL" "$ISSUE_DIR" $'impr\nove' "a note"            # LF in the step name
  _refused "$LINE_BREAK" "$before"
  run --separate-stderr "$CL" "$ISSUE_DIR" "improve"$'\r' "a note"          # CR in the step name
  _refused "$LINE_BREAK" "$before"
  run --separate-stderr "$CL" "$ISSUE_DIR" improve one $'two\nthree'        # LF in the joined message
  _refused "$LINE_BREAK" "$before"
  run --separate-stderr "$CL" "$ISSUE_DIR" improve "a"$'\r'"b"              # CR in the message
  _refused "$LINE_BREAK" "$before"
  # The forgery: at 0cee042 this step name opens a second line, a grant line.
  run --separate-stderr "$CL" "$ISSUE_DIR" $'improve: x\n- 2026-11-09 10:00  grant' "improve +3 (question 01)"
  _refused "$LINE_BREAK" "$before"
  [ "$(question_grant_total "$ISSUE_DIR" improve)" = 0 ]
}

@test "not forged: a message holding backslash-n and a grant line is one line, byte for byte, and counts zero" {
  local n; n="$(_count)"
  run --separate-stderr "$CL" "$ISSUE_DIR" improve "$FORGED"
  [ "$status" -eq 0 ]
  [ "$(_count)" -eq $((n + 1)) ]
  _entry_is improve "$FORGED"
  [ "$(question_grant_total "$ISSUE_DIR" improve)" = 0 ]
}

@test "not a grant: a message quoting a grant is written under its own step and counts zero" {
  local n; n="$(_count)"
  run --separate-stderr "$CL" "$ISSUE_DIR" improve "noted grant: improve +3"
  [ "$status" -eq 0 ]
  [ "$(_count)" -eq $((n + 1)) ]
  _entry_is improve "noted grant: improve +3"
  [ "$(question_grant_total "$ISSUE_DIR" improve)" = 0 ]
}

@test "docs: the command page states both refusals, their exit and the backslash rule" {
  local doc="$PLUGIN_ROOT/commands/checklist-log.md"
  grep -qF 'exit 2' "$doc"
  grep -qF 'checklist-log.sh: refused (<id>): <rule>' "$doc"
  tr -s '[:space:]' ' ' < "$doc" | grep -qF '`reserved`: the step name is `grant`, `round`, `redraft` or `wave`'
  grep -qF '`line-break`: the step name or the message holds a real line feed or' "$doc"
  grep -qF 'A backslash followed by `n` or `r`' "$doc"
}
