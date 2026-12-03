#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/watchdog-fire.bats — #972: `watchdog.sh fire` records a launcher's kill
# of a stalled unattended session as a `Kind: watchdog` STUCK beside a `[!]` row
# and one `stuck` notification line. Tagged for the Git Bash job (#1097): the
# writer's rename, the transcript helper and fire's file and process handling
# must hold on Windows as on Linux.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'   # _native

ID=0f8fad5b-d9cb-469f-a165-70867728950e

setup() {
  setup_tmp_devagent_home
  local l
  for l in paths io config checklist; do
    # shellcheck source=/dev/null
    source "$PLUGIN_ROOT/scripts/lib/$l.sh"
  done
  D="$BATS_TEST_TMPDIR/devdoc/Issue-1"
  mkdir -p "$D"
  TR="$BATS_TEST_TMPDIR/projects/x/$ID.jsonl"
  SUB="${TR%.jsonl}/subagents"
  mkdir -p "${TR%/*}"
}

teardown() { teardown_tmp_devagent_home; }

# ---- writer (Task 1): the Windows leg of stuck_write's atomic replace ----------

@test "writer: an atomic replace over an existing STUCK leaves the new bytes and no temp" {
  printf '%s\n' 'Step:        1 research' 'Reason:      old' > "$D/STUCK"
  printf '%s\n' 'Session:     abc' 'Leftovers:   none seen' > "$BATS_TEST_TMPDIR/b"
  run stuck_write "$D" 6 prune r '5 improve' watchdog "$BATS_TEST_TMPDIR/b"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  printf '%s\n' 'Kind:        watchdog' 'Step:        6 prune' 'Reason:      r' \
    'Last good:   5 improve' 'Created:     T' '' 'Session:     abc' 'Leftovers:   none seen' \
    > "$BATS_TEST_TMPDIR/want"
  sed -E 's/^(Created:     ).+$/\1T/' "$D/STUCK" | cmp "$BATS_TEST_TMPDIR/want" -
  [ -z "$(find "$D" -maxdepth 1 -name '.tmp.*')" ]
}

# ---- helper (Task 2): scripts/lib/_watchdog_fire.py ----------------------------
# Transcript records, one JSON object per line (the shapes in imPlan
# Preconditions). _use <file> <id> <tool> [sidechain] / _result <file> <id> /
# _text <file> / _other <file> <type> append one record to <file>.
_use() {
  printf '{"type":"assistant","isSidechain":%s,"message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"%s","input":{}}]}}\n' \
    "${4:-false}" "$2" "$3" >> "$1"
}
_result() {
  printf '{"type":"user","isSidechain":%s,"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":"done"}]}}\n' \
    "${3:-false}" "$2" >> "$1"
}
_text() {
  printf '{"type":"assistant","isSidechain":false,"message":{"role":"assistant","content":[{"type":"text","text":"all done"}]}}\n' >> "$1"
}
_other() { printf '{"type":"%s","x":1}\n' "$2" >> "$1"; }

# _helper <args...>: run the helper as fire runs it (native paths, binary LF
# stdout); stdout is kept in $output, stderr apart.
_helper() {
  local a
  local -a args=()
  for a in "$@"; do
    case "$a" in
      /*) args+=("$(_native "$a")") ;;
      *) args+=("$a") ;;
    esac
  done
  run --separate-stderr env MSYS_NO_PATHCONV=1 python3 -X utf8 \
    "$(_native "$PLUGIN_ROOT/scripts/lib/_watchdog_fire.py")" "${args[@]}"
}

# _one_line_each: every output line is one of the helper's line kinds.
_one_line_each() {
  local l
  while IFS= read -r l; do
    [[ "$l" =~ ^(reason|waiting|note|problem)\  ]] || { echo "stray line: [$l]" >&2; return 1; }
  done <<<"$output"
}

@test "helper: control characters become spaces and the reason is cut to 300 code points" {
  # quotes, a newline, a tab, a C1 control (U+0085), invalid UTF-8 and DEL
  python3 - > "$BATS_TEST_TMPDIR/reason" <<'PY'
import sys
unit = b'say "no" \'here\'\n\tthen' + "\u0085".encode("utf-8") + b"\xff\xfe\x7f end "
sys.stdout.buffer.write((unit * 400)[:10240])
PY
  [ "$(wc -c < "$BATS_TEST_TMPDIR/reason")" -eq 10240 ]
  _helper "$TR" < "$BATS_TEST_TMPDIR/reason"
  [ "$status" -eq 0 ] || { echo "$status $stderr" >&2; return 1; }
  printf '%s\n' "$output" | head -1 > "$BATS_TEST_TMPDIR/line"
  python3 - "$BATS_TEST_TMPDIR/line" <<'PY'
import sys, unicodedata
b = open(sys.argv[1], "rb").read()
assert b.endswith(b"\n") and b.count(b"\n") == 1, b
assert b.startswith(b"reason "), b[:20]
body = b[len(b"reason "):-1]
assert not any(c < 0x20 or c == 0x7F for c in body), body
s = body.decode("utf-8")
assert len(s) == 300, len(s)
assert not any(unicodedata.category(c) == "Cc" for c in s), s
assert '"no"' in s and "�" in s, s
PY
}

@test "helper: a here-string reason has no trailing space" {
  _helper "$TR" <<< "the launcher's limit"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "reason the launcher's limit" ]
}

@test "helper: an unreadable reason file prints the placeholder and a problem" {
  _helper "$TR" --reason-file "$BATS_TEST_TMPDIR/absent" < /dev/null
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = 'reason (reason file unreadable)' ]
  grep -qxF 'problem reason file unreadable' <<<"$output"
}

@test "helper: a reason file is read as bytes and cleaned like stdin" {
  printf 'line one\r\nline "two"\r\n' > "$BATS_TEST_TMPDIR/r"
  _helper "$TR" --reason-file "$BATS_TEST_TMPDIR/r" < /dev/null
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = 'reason line one  line "two"' ]
}

@test "helper: a pending AskUserQuestion is named after trailing non-message records" {
  _use "$TR" tu1 Read; _result "$TR" tu1
  _use "$TR" tu2 AskUserQuestion
  _other "$TR" cost-state; _other "$TR" system
  _helper "$TR" <<< r
  [ "$status" -eq 0 ]
  [ "$output" = $'reason r\nwaiting transcript AskUserQuestion' ]
}

@test "helper: of two parallel calls the one without a result is named" {
  _use "$TR" tu1 Read; _use "$TR" tu2 Bash; _result "$TR" tu1
  _helper "$TR" <<< r
  [ "$status" -eq 0 ]
  [ "$output" = $'reason r\nwaiting transcript Bash' ]
}

@test "helper: the newest subagent transcript is scanned, its meta.json and older files are not" {
  _use "$TR" tu1 Agent
  mkdir -p "$SUB/workflows/wf_x"
  _use "$SUB/agent-a.jsonl" sa1 Bash true
  _use "$SUB/workflows/wf_x/agent-b.jsonl" sb1 AskUserQuestion true
  printf '{}\n' > "$SUB/workflows/wf_x/agent-b.meta.json"
  touch -d '2026-01-01 00:00:00' "$SUB/agent-a.jsonl"
  touch -d '2026-01-01 00:01:00' "$SUB/workflows/wf_x/agent-b.jsonl"
  touch -d '2026-01-01 00:02:00' "$SUB/workflows/wf_x/agent-b.meta.json"
  _helper "$TR" <<< r
  [ "$status" -eq 0 ]
  grep -qxF 'waiting subagent:agent-b AskUserQuestion' <<<"$output"
  [[ "$output" != *agent-a* ]]
  grep -qxF 'waiting transcript Agent' <<<"$output"
}

@test "helper: an answered question, a text ending and a missing file name nothing" {
  _use "$TR" tu1 AskUserQuestion; _result "$TR" tu1
  _helper "$TR" <<< r
  [ "$status" -eq 0 ]; [ "$output" = 'reason r' ]
  : > "$TR"
  _use "$TR" tu1 Bash; _result "$TR" tu1; _text "$TR"
  _helper "$TR" <<< r
  [ "$status" -eq 0 ]; [ "$output" = 'reason r' ]
  rm -f "$TR"
  _helper "$TR" <<< r
  [ "$status" -eq 0 ]
  [ "$output" = "reason r"$'\n'"note transcript missing $(_native "$TR")" ]
}

@test "helper: a tool name with a newline is replaced by <unnamed tool>" {
  printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"Bash\\nSession:     forged","input":{}}]}}\n' > "$TR"
  _helper "$TR" <<< r
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[1]}" = 'waiting transcript <unnamed tool>' ]
  _one_line_each
}

@test "helper: a subagent stem with a space is replaced by <unnamed>" {
  mkdir -p "$SUB"
  _use "$SUB/agent x.jsonl" s1 Bash true
  _helper "$TR" <<< r
  [ "$status" -eq 0 ]
  grep -qxF 'waiting subagent:<unnamed> Bash' <<<"$output"
  _one_line_each
}

@test "helper: a transcript directory with a control character stays one line" {
  local t="$BATS_TEST_TMPDIR/pro"$'\x1b'"jects/$ID.jsonl"
  _helper "$t" <<< r
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [[ "${lines[1]}" == "note transcript missing "*"jects/$ID.jsonl" ]]
  [[ "${lines[1]}" != *$'\x1b'* ]]
  # Linux passes the ESC through and the helper makes it a space; on Git Bash
  # cygpath -m has already mapped it to a private-use character (U+F01B).
  command -v cygpath >/dev/null 2>&1 || [[ "${lines[1]}" == *"pro jects/$ID.jsonl" ]]
  _one_line_each
}

@test "helper: a null, list or deeply nested line is skipped" {
  { printf 'null\n[1,2]\n"s"\n{"type":"assistant","message":"x"}\n'
    python3 -c 'print("[" * 200000 + "]" * 200000)'
    printf '{"type":"assistant","message":{"content":[1,"x"]}}\n'
  } > "$TR"
  _use "$TR" tu9 Bash
  _helper "$TR" <<< r
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = $'reason r\nwaiting transcript Bash' ]
}

@test "helper: a missing transcript argument is a usage error" {
  _helper < /dev/null
  [ "$status" -eq 2 ]
  [[ "$stderr" == "_watchdog_fire.py: usage: "* ]]
  _helper "$TR" --bogus < /dev/null
  [ "$status" -eq 2 ]
  [[ "$stderr" == "_watchdog_fire.py: usage: "* ]]
}
