#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/watchdog-fire.bats — #972: `watchdog.sh fire` records a launcher's kill
# of a stalled unattended session as a `Kind: watchdog` STUCK beside a `[!]` row
# and one `stuck` notification line. Tagged for the Git Bash job (#1097): the
# writer's rename, the transcript helper and fire's file and process handling
# must hold on Windows as on Linux.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'   # _lib _question_stuck _tree _native _lines _field NF
load 'lib/notify-lock'    # probe hold_lock release
load 'lib/trust-fixture'  # trust_fixture_policy trust_fixture_home

ID=0f8fad5b-d9cb-469f-a165-70867728950e
WATCHDOG="$PLUGIN_ROOT/scripts/watchdog.sh"

# setup_file: one standard checklist from the real checklist-init.sh, copied by
# every test (the script costs seconds on Git Bash).
setup_file() {
  local h="$BATS_FILE_TMPDIR/home"
  mkdir -p "$h/state" "$BATS_FILE_TMPDIR/tpl/Issue-1"
  printf '[project.p]\ndevdoc_dir = "%s"\n' "$BATS_FILE_TMPDIR/tpl" > "$h/config.toml"
  DA_HOME="$h" "$PLUGIN_ROOT/scripts/checklist-init.sh" "$BATS_FILE_TMPDIR/tpl/Issue-1" > /dev/null 2>&1
  export CK_TEMPLATE="$BATS_FILE_TMPDIR/tpl/Issue-1/checklist.md"
  grep -qE '^- \[ \] +9\. implement$' "$CK_TEMPLATE"
}

# The fixture: project p (limit 5 s) whose source_dir and devdoc_dir are git
# repos, Issue-1 with the standard checklist (nothing done yet), the session's
# transcript path TR (not yet written) and its heartbeat directory WDD.
setup() {
  setup_tmp_devagent_home
  _lib
  SRC="$BATS_TEST_TMPDIR/src"
  DEVDOC="$BATS_TEST_TMPDIR/devdoc"
  D="$DEVDOC/Issue-1"
  CK="$D/checklist.md"
  mkdir -p "$SRC" "$D"
  git init -q "$SRC"
  git init -q "$DEVDOC"
  _cfg
  printf 'active_issue = "Issue-1"\nissue_dir = "%s"\n' "$D" > "$DA_HOME/state/p.toml"
  cp "$CK_TEMPLATE" "$CK"
  TR="$BATS_TEST_TMPDIR/projects/x/$ID.jsonl"
  SUB="${TR%.jsonl}/subagents"
  mkdir -p "${TR%/*}"
  WDD="$DA_HOME/state/watchdog/$ID"
  FENV=()
  BG=()
}

teardown() {
  [ -z "${HOLDER:-}" ] || release
  # Background writers (Task 4) stop on this file; reap them before the home goes.
  : > "$BATS_TEST_TMPDIR/stop"
  local p
  for p in ${BG[@]+"${BG[@]}"}; do wait "$p" 2>/dev/null || true; done
  teardown_tmp_devagent_home
}

# _cfg [<[project.p] lines>]: the config.
_cfg() {
  cat > "$DA_HOME/config.toml" <<EOF
[defaults]
watchdog_no_progress_secs = 5

[project.p]
source_dir = "$SRC"
devdoc_dir = "$DEVDOC"
${1:-}
EOF
}

# _g <glyph> <N>...: set rows N... of the checklist to <glyph>.
_g() {
  local glyph="$1" n
  shift
  for n in "$@"; do sed -i -E "s/^- \[.\]( +$n\. )/- [$glyph]\1/" "$CK"; done
}
# _row <N>: row N's glyph.
_row() { sed -nE "s/^- \[(.)\] +$1\. .*/\1/p" "$CK"; }
_bangs() { grep -c '^- \[!\]' "$CK" || true; }
_upto() { _g x $(seq 0 $(($1 - 1))); }   # rows 0 .. N-1 done

# _dispatch <N> <name> [<issue>]: the session's dispatch record.
_dispatch() { mkdir -p "$WDD"; printf 'v1 p %s %s %s\n' "${3:-Issue-1}" "$1" "$2" > "$WDD/dispatch"; }
# _old <path>...: back-date files by 600 s.
_old() { touch -d "@$(( $(date +%s) - 600 ))" "$@"; }
# _stalled <N> <name>: rows 0 .. N-1 done, N dispatched, a transcript ending in
# a pending Bash, every source 600 s old.
_stalled() {
  _upto "$1"
  _dispatch "$1" "$2"
  _use "$TR" tu1 Bash
  _old "$TR" "$WDD"/*
}

# _fire [<args>...]: fire for p Issue-1 with --reason r; _fire_with takes the
# reason options itself. FENV holds env assignments for the call.
_fire_with() {
  run --separate-stderr env "${FENV[@]}" bash "$WATCHDOG" fire p Issue-1 --transcript "$TR" "$@"
}
_fire() { _fire_with --reason r; }

# _reason: STUCK's Reason; _detail: the last line's detail.
_reason() { stuck_header_value "$D/STUCK" Reason; }
_detail() { _field detail; }

# _snap: the checklist's and STUCK's sha256 and the line count.
_snap() {
  sha256sum "$CK" 2>/dev/null || echo "no checklist"
  sha256sum "$D/STUCK" 2>/dev/null || echo "no STUCK"
  _lines
}

# _reset: a fresh standard checklist, no STUCK.
_reset() {
  rm -f "$D/STUCK"
  cp "$CK_TEMPLATE" "$CK"
}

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

@test "helper: a blank reason file prints the blank placeholder" {
  printf ' \t\r\n' > "$BATS_TEST_TMPDIR/r"
  _helper "$TR" --reason-file "$BATS_TEST_TMPDIR/r" < /dev/null
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = 'reason (reason file blank)' ]
}

# Red-team (redmr): a typed prompt is a user record with string content. It ends the
# assistant run, so a call an earlier turn abandoned is not named as pending.
@test "helper: a typed prompt ends the assistant run; a call made after it is still named" {
  _use "$TR" tu1 Bash
  printf '{"type":"user","isSidechain":false,"message":{"role":"user","content":"continue please"}}\n' >> "$TR"
  _text "$TR"
  _helper "$TR" <<< r
  [ "$status" -eq 0 ]
  [ "$output" = 'reason r' ]
  _use "$TR" tu2 Read
  _helper "$TR" <<< r
  [ "$status" -eq 0 ]
  [ "$output" = $'reason r\nwaiting transcript Read' ]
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

# ---- fire (Task 3) -------------------------------------------------------------

@test "stall: after the fixture launcher's kill, fire writes a watchdog STUCK for the dispatched step and marks it [!]" {
  _upto 9
  run env DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" bash "$PLUGIN_ROOT/scripts/next.sh" p
  [ "$status" -eq 0 ] || { echo "next: $status $output" >&2; return 1; }
  [ "$(cat "$WDD/dispatch")" = 'v1 p Issue-1 9 implement' ]
  _use "$TR" tu1 Bash
  _old "$TR" "$WDD"/*
  sleep 60 &
  local session=$!
  run bash "$PLUGIN_ROOT/tests/fixtures/watchdog/launcher.sh" "$WATCHDOG" p Issue-1 "$TR" "$(date +%s)" 1 3
  [ "$status" -eq 3 ] || { kill "$session"; echo "launcher: $status $output" >&2; return 1; }
  kill "$session"; wait "$session" 2>/dev/null || true
  _fire
  [ "$status" -eq 0 ] || { echo "fire: $status $output $stderr" >&2; return 1; }
  [ "${#lines[@]}" -eq 1 ]
  [ "$output" = "$(_detail)" ]
  [ "$(sed -n 1p "$D/STUCK")" = 'Kind:        watchdog' ]
  [ "$(sed -n 2p "$D/STUCK")" = 'Step:        9 implement' ]
  local r; r="$(_reason)"
  [[ "$r" == *'limit=5s'* && "$r" == *'last='* && "$r" == *'dispatched 9 implement'* ]] \
    || { echo "Reason: $r" >&2; return 1; }
  [ -z "$(sed -n 6p "$D/STUCK")" ]
  [ "$(sed -n 7p "$D/STUCK")" = "Session:     $ID" ]
  [ "$(_row 9)" = '!' ]; [ "$(_bangs)" -eq 1 ]
  run env DEVAGENT_ACTIVE_ISSUE=Issue-1 bash "$PLUGIN_ROOT/scripts/where.sh" p
  [[ "$output" == *'Step:        9 implement'* ]] || { echo "where: $output" >&2; return 1; }
}

@test "which row: a dispatched row already [x] or [-] is left and the first unfinished row is marked; STUCK names both" {
  local g
  for g in x -; do
    _reset
    _stalled 9 implement
    _g "$g" 9
    _fire
    [ "$status" -eq 0 ] || { echo "[$g]: $status $output $stderr" >&2; return 1; }
    [ "$(_row 9)" = "$g" ]; [ "$(_row 10)" = '!' ]
    [[ "$(_reason)" == *"dispatched 9 implement, which is [$g]; marked 10 quality"* ]] \
      || { echo "[$g] Reason: $(_reason)" >&2; return 1; }
  done
}

@test "which row: a dispatched row that is unfinished but not the first unfinished row is left; the first is marked and STUCK names both" {
  _stalled 8 branch
  _dispatch 9 implement
  _old "$WDD/dispatch"
  _fire
  [ "$status" -eq 0 ]
  [ "$(_row 8)" = '!' ]; [ "$(_row 9)" = ' ' ]
  [[ "$(_reason)" == *'dispatched 9 implement; marked 8 branch'* ]] || { echo "$(_reason)" >&2; return 1; }
}

@test "which row: with no dispatch recorded the first unfinished row is marked" {
  _stalled 9 implement
  rm -f "$WDD/dispatch"
  _fire
  [ "$status" -eq 0 ]
  [ "$(_row 9)" = '!' ]
  [[ "$(_reason)" == *'no dispatch recorded; marked 9 implement'* ]] || { echo "$(_reason)" >&2; return 1; }
}

# Final review (Minor 6, re-graded): the issue's Reason rule says a heartbeat
# that cannot be read is noted in STUCK and in detail, never as "none recorded".
@test "which row: an unreadable dispatch record is noted in STUCK and in detail; the first unfinished row is marked" {
  _stalled 9 implement
  rm -f "$WDD/dispatch"
  mkdir "$WDD/dispatch"
  _old "$WDD/dispatch"
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(_row 9)" = '!' ]
  [[ "$(_reason)" == *'dispatch record unreadable; marked 9 implement'* ]] || { echo "$(_reason)" >&2; return 1; }
  [[ "$(_detail)" == *'; heartbeat unreadable'* ]] || { _detail >&2; return 1; }
}

@test "which row: a dispatch record for another issue counts as none recorded" {
  _stalled 9 implement
  _dispatch 12 commit Issue-2
  _fire
  [ "$status" -eq 0 ]
  [ "$(_row 9)" = '!' ]; [ "$(_row 12)" = ' ' ]
  [[ "$(_reason)" == *'dispatch record names p Issue-2; marked 9 implement'* ]] || { echo "$(_reason)" >&2; return 1; }
}

@test "which row: a recorded step that exists only in an older revision block is named \"not a row of the active block\"" {
  printf '%s\n' '## Revision 1' '' '- [x]  0. pull' '- [x]  2. draft' '- [x]  9. implement' '' \
    '## Revision 2' '' '- [x]  2. draft' '- [ ]  4. scope' '' '## Log' > "$CK"
  _dispatch 9 implement
  _use "$TR" tu1 Bash
  _old "$TR" "$WDD"/*
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  grep -qxF -- '- [!]  4. scope' "$CK"
  grep -qxF -- '- [x]  9. implement' "$CK"
  [[ "$(_reason)" == *'dispatched 9 implement, not a row of the active block; marked 4 scope'* ]] \
    || { echo "$(_reason)" >&2; return 1; }
}

@test "which row: a [?] or [P] current row that was not dispatched gets no mark and no STUCK, a log line, the line, exit 5" {
  local g
  for g in '?' P; do
    _reset
    _stalled 9 implement
    rm -f "$WDD/dispatch"
    _g "$g" 9
    cp "$CK" "$BATS_TEST_TMPDIR/before"
    local n0; n0="$(_lines)"
    _fire
    [ "$status" -eq 5 ] || { echo "[$g]: $status $output $stderr" >&2; return 1; }
    [ ! -e "$D/STUCK" ]
    [ "$(_row 9)" = "$g" ]
    run diff "$BATS_TEST_TMPDIR/before" "$CK"
    [ "$(grep -c '^[<>]' <<<"$output")" -eq 1 ]
    grep -qE '^> - [0-9-]+ [0-9:]+  watchdog: killed by the launcher.s watchdog: no STUCK: no row to mark \(step' <<<"$output"
    [ "$(_lines)" -eq $((n0 + 1)) ]
    [[ "$(_detail)" == 'no STUCK: no row to mark (step'* ]]
  done
}

@test "which row: a complete checklist gets no STUCK and exits 5" {
  _stalled 24 cleanup
  _g x 24 19
  _fire
  [ "$status" -eq 5 ]
  [ ! -e "$D/STUCK" ]
  [[ "$(_detail)" == 'no STUCK: no row to mark (checklist complete);'* ]]
}

@test "which row: a dispatched mergemr row at [?] is marked [!] with STUCK" {
  _stalled 20 mergemr
  _g - 19
  _g '?' 20
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(_row 20)" = '!' ]
  [ "$(stuck_header_value "$D/STUCK" Step)" = '20 mergemr' ]
}

# Red-team M1: the issue's "Which row" leaves a [P] row unmarked even when it is the
# dispatched step (a session parked its issue, then was killed); the park stands.
@test "which row: a dispatched row at [P] gets no mark and no STUCK, a log line, the line, exit 5" {
  _stalled 9 implement
  _g P 9
  cp "$CK" "$BATS_TEST_TMPDIR/before"
  local n0; n0="$(_lines)"
  _fire
  [ "$status" -eq 5 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ ! -e "$D/STUCK" ]
  [ "$(_row 9)" = P ]
  run diff "$BATS_TEST_TMPDIR/before" "$CK"
  [ "$(grep -c '^[<>]' <<<"$output")" -eq 1 ]
  grep -qE '^> - [0-9-]+ [0-9:]+  watchdog: killed by the launcher.s watchdog: no STUCK: no row to mark \(step 9 implement is \[P\]\)' <<<"$output"
  [ "$(_lines)" -eq $((n0 + 1)) ]
  [[ "$(_detail)" == 'no STUCK: no row to mark (step 9 implement is [P]);'* ]] || { echo "$(_detail)" >&2; return 1; }
}

# Red-team (redmr): the record's tokens reach the Reason, which ## Log keeps, and the
# detail; one outside its form reads as an unreadable record, as Kind: does (cd42f36c).
@test "which row: a dispatch record with a token outside its form reads unreadable and forges nothing" {
  _stalled 9 implement
  printf 'v1 a; leftovers 9 implement\n' > "$WDD/dispatch"
  _old "$WDD/dispatch"
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(_row 9)" = '!' ]
  [[ "$(_reason)" == *'; dispatch record unreadable; marked 9 implement;'* ]] || { echo "$(_reason)" >&2; return 1; }
  ! grep -qF 'a; leftovers' "$CK" || return 1
  ! grep -qF 'a; leftovers' "$(NF)" || return 1
}

@test "waiting on: STUCK names an unanswered AskUserQuestion, a tool with no result, and the newest subagent's question" {
  _stalled 9 implement
  : > "$TR"; _use "$TR" tu1 AskUserQuestion
  _fire
  [ "$status" -eq 0 ]
  grep -qxF 'Waiting on:  AskUserQuestion in the transcript: an unanswered AskUserQuestion' "$D/STUCK"
  _reset; _stalled 9 implement
  _fire
  [ "$status" -eq 0 ]
  grep -qxF 'Waiting on:  Bash in the transcript: a permission prompt or a call that never returned' "$D/STUCK"
  _reset; _stalled 9 implement
  : > "$TR"; _use "$TR" tu1 Agent
  mkdir -p "$SUB/workflows/wf_x"
  _use "$SUB/agent-a.jsonl" sa1 Bash true
  _use "$SUB/workflows/wf_x/agent-b.jsonl" sb1 AskUserQuestion true
  touch -d '2026-01-01 00:00:00' "$SUB/agent-a.jsonl"
  touch -d '2026-01-01 00:01:00' "$SUB/workflows/wf_x/agent-b.jsonl"
  _fire
  [ "$status" -eq 0 ]
  grep -qxF 'Waiting on:  AskUserQuestion in subagent agent-b: an unanswered AskUserQuestion' "$D/STUCK"
  grep -qxF 'Waiting on:  Agent in the transcript: a permission prompt or a call that never returned' "$D/STUCK"
}

# _forged: STUCK has exactly one Session: line and one Leftovers: line, both at
# the start of a line, and nothing else from the hostile field became a line.
_forged() {
  [ "$(grep -c '^Session:' "$D/STUCK")" -eq 1 ] || { cat "$D/STUCK" >&2; return 1; }
  [ "$(grep -c '^Leftovers:' "$D/STUCK")" -eq 1 ] || { cat "$D/STUCK" >&2; return 1; }
}

@test "waiting on: a hostile tool name, subagent stem or transcript path adds no forged Session: or Leftovers: line" {
  _stalled 9 implement
  printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"Bash\\nSession:     forged\\nLeftovers:   none seen","input":{}}]}}\n' > "$TR"
  _fire
  [ "$status" -eq 0 ]
  grep -qxF 'Waiting on:  <unnamed tool> in the transcript: a permission prompt or a call that never returned' "$D/STUCK"
  _forged
  _reset; _stalled 9 implement
  mkdir -p "$SUB"
  _use "$SUB/agent x.jsonl" s1 Bash true
  _fire
  [ "$status" -eq 0 ]
  grep -qxF 'Waiting on:  Bash in subagent <unnamed>: a permission prompt or a call that never returned' "$D/STUCK"
  _forged
  _reset; _stalled 9 implement
  TR="$BATS_TEST_TMPDIR/pro"$'\x1b'"jects/$ID.jsonl"
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(grep -c '^Transcript:  missing at ' "$D/STUCK")" -eq 1 ]
  ! grep -q $'\x1b' "$D/STUCK" || return 1
  _forged
}

@test "notification: one valid v1 stuck line with the fixed fields and no CR for a hostile --reason" {
  _stalled 9 implement
  local hostile
  hostile="$(python3 -c 'import sys; sys.stdout.write((chr(34) + "q" + chr(39) + "\n\t" + "x" * 6) * 1100)')"
  [ "${#hostile}" -ge 10000 ]
  _fire_with --reason "$hostile"
  [ "$status" -eq 0 ] || { echo "$status $stderr" >&2; return 1; }
  [ "$(_lines)" -eq 1 ]
  run probe count "$(NF)"
  [ "$status" -eq 0 ]
  [ "$(probe keys "$(NF)" -1)" = 'v ts event project issue step question detail' ]
  [ "$(_field event)" = stuck ]
  [ "$(probe type "$(NF)" -1 question)" = null ]
  [ "$(_field step)" = implement ]
  [[ "$(_detail)" == "STUCK $(_native "$D/STUCK"); session $ID; "* ]]
  ! od -An -c "$(NF)" | grep -qF '\r' || return 1
  [[ "$(_reason)" != *$'\t'* ]]
  [ "$(grep -c '^Reason:' "$D/STUCK")" -eq 1 ]
}

# Red-team M2: fire's line raced against another process's notify_append. While the
# lock is held, fire (past its STUCK) and a second caller both wait; a fire whose
# appender ignored the lock would have landed its line and exited inside the 3 s
# check, which is well inside the appender's 10 s lock wait. After release both
# lines land whole.
@test "notification: fire's line and another caller's wait on a held notify lock and land as two whole lines" {
  _stalled 9 implement
  hold_lock wf
  ( bash "$WATCHDOG" fire p Issue-1 --transcript "$TR" --reason r > "$BATS_TEST_TMPDIR/fo" 2>&1
    echo $? > "$BATS_TEST_TMPDIR/frc" ) 3>&- &
  local f=$! o orc=0 events
  for _ in $(seq 1200); do [ -e "$D/STUCK" ] && break; sleep 0.05; done
  [ -e "$D/STUCK" ] || { release; wait "$f"; cat "$BATS_TEST_TMPDIR/fo" >&2; return 1; }
  # The second caller: another process appending a hold line for this project.
  PLUGIN_ROOT="$PLUGIN_ROOT" bash -c '. "$PLUGIN_ROOT/scripts/lib/notify.sh" || exit 4
    notify_append event=hold project=p issue=Issue-1 step=implement question=/x/STUCK "detail=hold 1"' \
    3>&- > "$BATS_TEST_TMPDIR/ho" 2>&1 &
  o=$!
  sleep 3
  [ "$(_lines)" -eq 0 ] || { release; wait "$f" "$o"; return 1; }
  kill -0 "$f" || { release; wait "$o"; cat "$BATS_TEST_TMPDIR/fo" >&2; echo "fire was not waiting" >&2; return 1; }
  release
  wait "$f"
  wait "$o" || orc=$?
  [ "$(cat "$BATS_TEST_TMPDIR/frc")" -eq 0 ] || { cat "$BATS_TEST_TMPDIR/fo" >&2; return 1; }
  [ "$orc" -eq 0 ] || { cat "$BATS_TEST_TMPDIR/ho" >&2; return 1; }
  run probe count "$(NF)"
  [ "$status" -eq 0 ]
  [ "$output" = 2 ]
  events="$(probe field "$(NF)" 1 event; echo; probe field "$(NF)" 2 event; echo)"
  [ "$(sort <<<"$events" | tr '\n' ' ')" = 'hold stuck ' ] || { echo "events: $events" >&2; return 1; }
}

# Final review (Important 1): a launcher that dies while fire runs leaves fire's
# stdout a broken pipe. The line must still land, and fire still exit 0.
@test "notification: with fire's stdout gone before it prints (its launcher gone), the line still lands and fire exits 0" {
  _stalled 9 implement
  run bash -c 'bash "$1" fire p Issue-1 --transcript "$2" --reason r 2> "$3" | true; echo "rc=${PIPESTATUS[0]}"' _ \
    "$WATCHDOG" "$TR" "$BATS_TEST_TMPDIR/fe"
  [ "$output" = "rc=0" ] || { echo "$output" >&2; cat "$BATS_TEST_TMPDIR/fe" >&2; return 1; }
  [ "$(_row 9)" = '!' ]
  [ "$(_lines)" -eq 1 ]
  [[ "$(_detail)" == "STUCK $(_native "$D/STUCK"); session $ID; r"* ]]
}

@test "notification: a two-line quoted reason from native python3 via --reason-file is recorded on one line" {
  _stalled 9 implement
  local sh="$BASH"
  if command -v cygpath >/dev/null 2>&1; then sh="$(cygpath -w "$BASH")"; fi
  # No MSYS_NO_PATHCONV here: python would hand it to fire, whose own config
  # reads need Git Bash's path conversion. The arguments are native already.
  python3 - "$sh" "$(_native "$WATCHDOG")" "$(_native "$TR")" \
    "$(_native "$BATS_TEST_TMPDIR/reason.txt")" <<'PY' > "$BATS_TEST_TMPDIR/py.out" 2>&1
import subprocess, sys
bash, wd, tr, rf = sys.argv[1:5]
with open(rf, "w") as f:
    f.write('line one "quoted"\nline two\n')
r = subprocess.run([bash, wd, "fire", "p", "Issue-1", "--transcript", tr, "--reason-file", rf])
print("rc=%d" % r.returncode)
PY
  grep -qx 'rc=0' "$BATS_TEST_TMPDIR/py.out" || { cat "$BATS_TEST_TMPDIR/py.out" >&2; return 1; }
  [ "$(_lines)" -eq 1 ]
  [[ "$(_reason)" =~ launcher:\ line\ one\ \"quoted\"\ +line\ two$ ]] || { echo "$(_reason)" >&2; return 1; }
  [[ "$(_detail)" =~ \;\ line\ one\ \"quoted\"\ +line\ two ]] || { echo "$(_detail)" >&2; return 1; }
}

@test "fail closed: a trust refusal exits 9 and still writes the line naming it" {
  _stalled 9 implement
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/.config/devagent/trust"
  printf 'x = [\n' > "$HOME/.config/devagent/trust/policy.toml"
  _fire
  [ "$status" -eq 9 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ ! -e "$D/STUCK" ]; [ "$(_row 9)" = ' ' ]
  [ "$(_lines)" -eq 1 ]
  [[ "$(_detail)" == 'no STUCK: writer refused (exit 9);'* ]]
  [[ "$(_detail)" == *'; log skipped: writer refused'* ]]
  # A child's stderr is relayed raw after fire's own line naming the stage.
  [[ "$stderr" == 'watchdog: fire: stage '* ]] || { echo "stderr: $stderr" >&2; return 1; }
  grep -qx 'watchdog: fire: stage writer, exit 9; its stderr follows' <<<"$stderr"
  [ -n "$(sed -n '/^watchdog: fire: stage writer, exit 9;/{n;p;}' <<<"$stderr")" ]
}

@test "fail closed: a try-later exits 10 and still writes the line naming it" {
  _stalled 9 implement
  trust_fixture_home
  STUB_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUB_BIN"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$STUB_BIN/gh"
  chmod +x "$STUB_BIN/gh"
  export PATH="$STUB_BIN:$PATH"
  export GH_STUB_CASE=standard GH_STUB_ARGV_LOG="$BATS_TEST_TMPDIR/argv"
  export GH_STUB_EVENTS_DIR="$BATS_TEST_TMPDIR/ev"
  mkdir -p "$GH_STUB_EVENTS_DIR"
  printf 'none\n' > "$GH_STUB_EVENTS_DIR/user.status"
  echo 1 > "$GH_STUB_EVENTS_DIR/user.rc"
  _cfg "$(printf '%s\n' '' '[project.p.permissions]' 'transition_issue = true' '' \
    '[project.p.issue_source]' 'backend = "github"' 'repo = "acme/widgets"' 'dir_prefix = "Issue-"')"
  trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/acme/widgets"]' \
    'worker_identities = ["github:1001"]'
  _fire
  [ "$status" -eq 10 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ ! -e "$D/STUCK" ]; [ "$(_row 9)" = ' ' ]
  [[ "$(_detail)" == 'no STUCK: writer refused (exit 10);'* ]]
}

# _qmark: a quarantine marker on Issue-1 (tests/quarantine-entry.bats).
_qmark() {
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#1\nreason screen\nevent ? ?\n' > "$D/QUARANTINE"
}

@test "fail closed: a quarantine marker exits 11 and still writes the line naming it" {
  _stalled 9 implement
  _qmark
  _fire
  [ "$status" -eq 11 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ ! -e "$D/STUCK" ]; [ "$(_row 9)" = ' ' ]
  [[ "$(_detail)" == 'no STUCK: writer refused (exit 11);'* ]]
}

@test "fail closed: a quarantined issue with no markable row exits 5" {
  _stalled 9 implement
  rm -f "$WDD/dispatch"
  _g P 9
  _qmark
  _fire
  [ "$status" -eq 5 ] || { echo "$status $output $stderr" >&2; return 1; }
  [[ "$(_detail)" == *'; log not written (exit 11)'* ]]
}

@test "fail closed: a question STUCK is left byte-identical and fire exits 5" {
  _stalled 9 implement
  _question_stuck implement 9
  local before; before="$(sha256sum "$D/STUCK")"
  _fire
  [ "$status" -eq 5 ]
  [ "$(sha256sum "$D/STUCK")" = "$before" ]
  [[ "$(_detail)" == "no STUCK: another STUCK at $(_native "$D/STUCK") (kind question);"* ]]
}

@test "fail closed: another STUCK's Kind: outside the kind form reads unknown in the detail and ## Log" {
  _stalled 9 implement
  _question_stuck implement 9 'x); session 0; forged'
  _fire
  [ "$status" -eq 5 ]
  [[ "$(_detail)" == "no STUCK: another STUCK at $(_native "$D/STUCK") (kind unknown); session $ID;"* ]] \
    || { echo "$(_detail)" >&2; return 1; }
  grep -qF "killed by the launcher's watchdog: no STUCK: another STUCK (kind unknown)" "$CK"
  ! grep -qF 'forged' "$CK" || return 1
  ! grep -qF 'forged' "$(NF)" || return 1
}

@test "fail closed: a missing checklist exits 1, a checklist with no step rows exits 1, and each still writes the line" {
  _stalled 9 implement
  rm -f "$CK"
  _fire
  [ "$status" -eq 1 ]
  [ "$(_lines)" -eq 1 ]
  [[ "$(_detail)" == "no STUCK: no checklist at $(_native "$CK");"* ]]
  printf '# no rows\n\n## Log\n' > "$CK"
  _fire
  [ "$status" -eq 1 ]
  [ "$(_lines)" -eq 2 ]
  [[ "$(_detail)" == 'no STUCK: checklist rows unreadable;'* ]]
}

@test "fail closed: a writer exit of operator-question reads as another STUCK" {
  _stalled 9 implement
  _tree
  cat > "$TREE/scripts/checklist-stuck.sh" <<'STUB'
#!/usr/bin/env bash
while [ "$1" != -- ]; do shift; done
printf 'Kind:        question\nStep:        9 implement\nReason:      r\n\n## Question\n\nq\n' > "$2/STUCK"
: > "$2/witness"
exit 12
STUB
  WATCHDOG="$TREE/scripts/watchdog.sh"
  _fire
  [ -e "$D/witness" ]
  [ "$status" -eq 5 ] || { echo "$status $output $stderr" >&2; return 1; }
  [[ "$(_detail)" == "no STUCK: another STUCK at $(_native "$D/STUCK") (kind question);"* ]]
  grep -qE '^- [0-9-]+ [0-9:]+  watchdog: killed by the launcher.s watchdog: no STUCK: another STUCK \(kind question\)$' "$CK"
}

# Final review (Important 1): with fd 2 closed, the read-back's own stderr note
# must not end fire through errexit.
@test "fail closed: with stderr closed, a writer exit of operator-question still reads as another STUCK" {
  _stalled 9 implement
  _tree
  cat > "$TREE/scripts/checklist-stuck.sh" <<'STUB'
#!/usr/bin/env bash
while [ "$1" != -- ]; do shift; done
printf 'Kind:        question\nStep:        9 implement\nReason:      r\n\n## Question\n\nq\n' > "$2/STUCK"
exit 12
STUB
  run bash -c 'bash "$1" fire p Issue-1 --transcript "$2" --reason r 2>&-' _ "$TREE/scripts/watchdog.sh" "$TR"
  [ "$status" -eq 5 ] || { echo "$status $output" >&2; return 1; }
  [[ "$(_detail)" == "no STUCK: another STUCK at $(_native "$D/STUCK") (kind question);"* ]] || { _detail >&2; return 1; }
  grep -qE '^- [0-9-]+ [0-9:]+  watchdog: killed by the launcher.s watchdog: no STUCK: another STUCK \(kind question\)$' "$CK"
}

@test "fail closed: a writer that writes STUCK then fails (no ## Log) reports the STUCK it left" {
  _stalled 9 implement
  sed -i '/^## Log/,$d' "$CK"
  _fire
  [ "$status" -eq 1 ] || { echo "$status $output $stderr" >&2; return 1; }
  [[ "$(_detail)" == "STUCK $(_native "$D/STUCK") (writer exit 1 after writing);"* ]]
  [ "$(_row 9)" = '!' ]
  _fire
  [ "$status" -eq 0 ]
  [[ "$(_detail)" == *'; re-run: STUCK kept'* ]]
}

@test "fail closed: a failing body mktemp is caught by the exit trap and still writes the line" {
  _stalled 9 implement
  FENV=("TMPDIR=$BATS_TEST_TMPDIR/missing")
  _fire
  [ "$status" -eq 1 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(_lines)" -eq 1 ]
  [[ "$(_detail)" == *'; interrupted at body (status '* ]]
  [ ! -e "$D/STUCK" ]; [ "$(_row 9)" = ' ' ]
}

@test "fail closed: a helper that fails still writes STUCK and the line" {
  _stalled 9 implement
  _tree
  printf 'import sys\nsys.exit(1)\n' > "$TREE/scripts/lib/_watchdog_fire.py"
  WATCHDOG="$TREE/scripts/watchdog.sh"
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  [[ "$(_reason)" == *'launcher: (reason not recorded: helper failed)' ]]
  [[ "$(_detail)" == *'helper failed (exit 1)'* ]]
}

# _usage_leg <args>...: `fire <args>` exits 2 with empty stdout, a prefixed
# stderr and nothing written.
_usage_leg() {
  local before; before="$(_snap)"
  run --separate-stderr bash "$WATCHDOG" fire "$@"
  [ "$status" -eq 2 ] || { echo "fire $*: $status $output $stderr" >&2; return 1; }
  [ -z "$output" ]
  [[ "${stderr_lines[0]}" == 'watchdog: '* ]] || { echo "stderr: $stderr" >&2; return 1; }
  [ "$(_snap)" = "$before" ]
}

@test "usage: each bad call exits 2 and writes nothing" {
  _stalled 9 implement
  _usage_leg p Issue-1 --transcript "$BATS_TEST_TMPDIR/x.jsonl" --reason r
  _usage_leg q Issue-1 --transcript "$TR" --reason r
  _usage_leg p '' --transcript "$TR" --reason r
  _usage_leg p a.b --transcript "$TR" --reason r
  _usage_leg p "I$(printf 'x%.0s' {1..64})" --transcript "$TR" --reason r
  _usage_leg p Issue-1 --transcript "$TR"
  _usage_leg p Issue-1 --transcript "$TR" --reason ' '
  _usage_leg p Issue-1 --transcript "$TR" --reason $'\t\x01 '
  _usage_leg p Issue-1 --transcript "$TR" --reason r --reason r
  _usage_leg p Issue-1 --transcript "$TR" --reason r --bogus x
  _usage_leg p Issue-1 --reason r
  cp "$DA_HOME/config.toml" "$BATS_TEST_TMPDIR/cfg"
  printf 'x = [\n' > "$DA_HOME/config.toml"
  _usage_leg p Issue-1 --transcript "$TR" --reason r
  cp "$BATS_TEST_TMPDIR/cfg" "$DA_HOME/config.toml"
  _g x 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24   # a valid call with no row passes step 1
  _fire
  [ "$status" -eq 5 ]
}

@test "usage: --reason and --reason-file together exit 2 and write nothing" {
  _stalled 9 implement
  printf 'r\n' > "$BATS_TEST_TMPDIR/rf"
  _usage_leg p Issue-1 --transcript "$TR" --reason r --reason-file "$BATS_TEST_TMPDIR/rf"
}

@test "fail closed: when the appender fails, STUCK is written and fire exits 3" {
  _stalled 9 implement
  mkdir "$(NF)"
  _fire
  [ "$status" -eq 3 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(stuck_kind "$D")" = watchdog ]
  [ "$(_row 9)" = '!' ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "STUCK $(_native "$D/STUCK"); session $ID; r"* ]]
}

@test "fail closed: a missing transcript is noted in STUCK and the detail and fire exits 0" {
  _stalled 9 implement
  rm -f "$TR"
  _fire
  [ "$status" -eq 0 ]
  grep -qxF "Transcript:  missing at $(_native "$TR")" "$D/STUCK"
  [[ "$(_detail)" == *'; transcript missing'* ]]
}

@test "re-run: after an exit-3 fire the row is [!]; a second fire for the same session keeps STUCK, writes the line and exits 0" {
  _stalled 9 implement
  mkdir "$(NF)"
  _fire
  [ "$status" -eq 3 ]
  [ "$(_row 9)" = '!' ]
  rmdir "$(NF)"
  local before; before="$(sha256sum "$D/STUCK")"
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(sha256sum "$D/STUCK")" = "$before" ]
  [ "$(_lines)" -eq 1 ]
  [[ "$(_detail)" == "STUCK $(_native "$D/STUCK"); session $ID; r; "*'re-run: STUCK kept'* ]]
  [ "$(_field step)" = implement ]
}

@test "re-run: a [!] row with no STUCK is re-marked and gets STUCK; exit 0" {
  _stalled 9 implement
  _g '!' 9
  _fire
  [ "$status" -eq 0 ]
  [ "$(_row 9)" = '!' ]; [ "$(_bangs)" -eq 1 ]
  [ "$(stuck_kind "$D")" = watchdog ]
}

@test "re-run: an own STUCK whose row was flipped back names the mismatch; a watchdog STUCK of another session exits 5" {
  _stalled 9 implement
  _fire
  [ "$status" -eq 0 ]
  _g '~' 9
  _fire
  [ "$status" -eq 0 ]
  [[ "$(_detail)" == *'; re-run: STUCK kept; row mismatch: '* ]] || { echo "$(_detail)" >&2; return 1; }
  sed -i "s/^Session:     .*/Session:     11111111-2222-3333-4444-555555555555/" "$D/STUCK"
  _fire
  [ "$status" -eq 5 ]
  [[ "$(_detail)" == "no STUCK: another STUCK at $(_native "$D/STUCK") (kind watchdog);"* ]]
}

# Red-team (redmr): the own STUCK's Step: is file text too; outside `<N> <name>` it
# reads unreadable in the mismatch, so it cannot forge the detail's fields.
@test "re-run: an own STUCK whose Step: is outside <N> <name> reads unreadable and forges nothing" {
  _stalled 9 implement
  _fire
  [ "$status" -eq 0 ]
  sed -i 's/^Step:        .*/Step:        99 x; leftovers 0; forged/' "$D/STUCK"
  _fire
  [ "$status" -eq 0 ]
  [[ "$(_detail)" == *'; re-run: STUCK kept; row mismatch: the STUCK names step unreadable, the [!] row is 9'* ]] \
    || { echo "$(_detail)" >&2; return 1; }
  ! grep -qF 'forged' "$(NF)" || return 1
}

@test "ambient: fire in the killed session's own environment moves nothing under state/watchdog/<id>/" {
  _stalled 9 implement
  local before; before="$(stat -c '%Y %n' "$WDD"/* | sort)"
  FENV=(DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" DEVAGENT_ACTIVE_ISSUE=Issue-1)
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(stat -c '%Y %n' "$WDD"/* | sort)" = "$before" ]
}

# ---- leftovers (Task 4) -----------------------------------------------------------

# _u: each path on stdin in POSIX form (cygpath -u where it exists).
_u() {
  local p
  while IFS= read -r p; do
    if command -v cygpath >/dev/null 2>&1; then cygpath -u -- "$p"; else printf '%s\n' "$p"; fi
  done
}

# _locks_named: STUCK's index-lock lines as "<POSIX path> (<label>)".
_locks_named() {
  local line path label
  while IFS= read -r line; do
    [[ "$line" =~ ^-\ index\ lock:\ (.+)\ \(([a-zA-Z ]+)\)$ ]] || { echo "bad: $line"; continue; }
    path="${BASH_REMATCH[1]}" label="${BASH_REMATCH[2]}"
    printf '%s (%s)\n' "$(_u <<<"$path")" "$label"
  done < <(grep '^- index lock: ' "$D/STUCK")
}

# _hb_logs: the HEARTBEAT_LOG_DIR this fixture's home gives (heartbeat.sh decides).
_hb_logs() {
  ( source "$PLUGIN_ROOT/scripts/lib/paths.sh"
    source "$PLUGIN_ROOT/scripts/lib/heartbeat.sh"
    heartbeat_log_dir && printf '%s\n' "$HEARTBEAT_LOG_DIR" )
}

@test "leftovers: index locks in the source tree, the recorded worktree and devDoc, a stray .tmp and staged devDoc changes are named and left in place" {
  _stalled 9 implement
  local g=(git -c user.name=t -c user.email=t@example.invalid) wt="$BATS_TEST_TMPDIR/wt" spk="$BATS_TEST_TMPDIR/spk" t l
  "${g[@]}" -C "$SRC" commit -q --allow-empty -m init
  "${g[@]}" -C "$SRC" worktree add -q -b wt-972 "$wt"
  "${g[@]}" -C "$SRC" worktree add -q -b spk-972 "$spk"
  # worktree_path from the issue's [context.Issue-1] table (a hit wins); the
  # spike worktree from the top-level key, read because Issue-1 is the active issue
  # (state_issue_get's fallback).
  printf 'spike_worktree_path = "%s"\n\n[context.Issue-1]\nworktree_path = "%s"\n' "$spk" "$wt" >> "$DA_HOME/state/p.toml"
  printf 'x\n' > "$D/x"
  git -C "$DEVDOC" add Issue-1/x
  local -a want=()
  for t in "$SRC:source tree" "$wt:worktree" "$spk:spike worktree" "$D:devDoc"; do
    l="$(git -C "${t%%:*}" rev-parse --path-format=absolute --git-path index.lock)"
    : > "$l"
    want+=("$(_u <<<"$l") (${t#*:})")
  done
  : > "$D/.tmp.left1"
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(_locks_named | sort)" = "$(printf '%s\n' "${want[@]}" | sort)" ] \
    || { echo "named: $(_locks_named)"; echo "want: ${want[*]}"; cat "$D/STUCK"; } >&2
  [ "$(_locks_named | sort)" = "$(printf '%s\n' "${want[@]}" | sort)" ]
  grep -qxF -- "- temp file: $(_native "$D/.tmp.left1")" "$D/STUCK"
  grep -qxF -- "- staged devDoc changes: 1 path(s) under $(_native "$D")" "$D/STUCK"
  grep -qxF -- 'Leftovers:   6, none removed or stopped (a lock may belong to another live session)' "$D/STUCK"
  [[ "$(_detail)" == *'; leftovers 6' ]]
  # Nothing was removed or unstaged.
  for t in "$SRC" "$wt" "$spk" "$D"; do
    [ -e "$(git -C "$t" rev-parse --path-format=absolute --git-path index.lock)" ]
  done
  [ -e "$D/.tmp.left1" ]
  [ "$(GIT_OPTIONAL_LOCKS=0 git -C "$DEVDOC" diff --cached --name-only)" = Issue-1/x ]
}

@test "leftovers: a wrapped run of this session still writing is named and left running" {
  _stalled 9 implement
  local logs other=1b4e28ba-2fa1-11d2-883f-0016d3cca427 live="" lr
  logs="$(_hb_logs)"
  [ -n "$logs" ]
  env DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" bash "$PLUGIN_ROOT/libexec/long-run.sh" --merge -- \
    bash -c 'for i in $(seq 60); do [ -e "$1" ] && exit 0; echo x; sleep 0.5; done' _ "$BATS_TEST_TMPDIR/stop" \
    > /dev/null 2>&1 3>&- < /dev/null &
  lr=$!
  BG+=("$lr")
  for _ in $(seq 200); do
    live="$(find "$logs" -maxdepth 1 -name "$ID.*.log" -size +0 2>/dev/null | head -1)"
    [ -z "$live" ] || break
    sleep 0.1
  done
  [ -n "$live" ] || { echo "no live log under $logs" >&2; return 1; }
  # Controls: a static log of this session, a growing log of another session.
  printf 'old\n' > "$logs/$ID.static.log"
  ( for _ in $(seq 100); do [ -e "$BATS_TEST_TMPDIR/stop" ] && exit 0; echo y >> "$logs/$other.1.log"; sleep 0.3; done ) 3>&- &
  BG+=("$!")
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(grep -c '^- wrapped run still writing: ' "$D/STUCK")" -eq 1 ] || { cat "$D/STUCK" >&2; return 1; }
  grep -qxF -- "- wrapped run still writing: $(_native "$live")" "$D/STUCK"
  kill -0 "$lr"
}

@test "leftovers: none seen on a clean fixture" {
  _stalled 9 implement
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  grep -qx 'Leftovers:   none seen' "$D/STUCK"
  ! grep -q '^- ' "$D/STUCK" || false
  [[ "$(_detail)" != *leftovers* ]]
}

# ---- census (Task 5) ----------------------------------------------------------------

# _reap_p: reap --dry-run over this fixture's devDoc (shaped like hold-guards' _reap);
# _reap_n <issue>: that issue's STUCK candidates.
_reap_p() {
  DEVAGENT_DEVDOC_DIR="$DEVDOC" DEVAGENT_PROJECT=p DEVAGENT_PLUGIN_DIR="$PLUGIN_ROOT" \
    DEVAGENT_STATE_DIR="$BATS_TEST_TMPDIR/rstate" run --separate-stderr "$PLUGIN_ROOT/scripts/capture/reap.sh" --dry-run
  [ "$status" -eq 0 ] || { echo "reap rc=$status err=$stderr" >&2; return 1; }
}
_reap_n() { grep -c $'\t'"$1"$'/STUCK\t' <<<"$output" || true; }

@test "census: reap skips a watchdog STUCK and still harvests a later kind" {
  _stalled 9 implement
  _fire
  [ "$status" -eq 0 ] || { echo "$status $output $stderr" >&2; return 1; }
  [ "$(stuck_kind "$D")" = watchdog ]
  mkdir -p "$DEVDOC/Issue-2" "$DEVDOC/Issue-3"
  printf '%s\n' 'Step:        5 improve' 'Reason:      plain stop' 'Created:     2026-11-20 10:00' > "$DEVDOC/Issue-2/STUCK"
  printf '%s\n' 'Kind:        later-kind' 'Step:        5 improve' 'Reason:      later stop' \
    'Created:     2026-11-20 10:00' > "$DEVDOC/Issue-3/STUCK"
  _reap_p
  [ "$(_reap_n Issue-1)" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(_reap_n Issue-2)" -eq 1 ]
  [ "$(_reap_n Issue-3)" -eq 1 ]
}

# ---- resume (Task 6) ----------------------------------------------------------------

@test "resume: unstuck on the pinned issue clears the watchdog STUCK and next dispatches the killed step" {
  _upto 9
  run env DEVAGENT_UNATTENDED=1 "CLAUDE_CODE_SESSION_ID=$ID" bash "$PLUGIN_ROOT/scripts/next.sh" p
  [ "$status" -eq 0 ] || { echo "next: $status $output" >&2; return 1; }
  _use "$TR" tu1 Bash
  _old "$TR" "$WDD"/*
  _fire
  [ "$status" -eq 0 ] || { echo "fire: $status $output $stderr" >&2; return 1; }
  [ "$(_row 9)" = '!' ]
  run env DEVAGENT_ACTIVE_ISSUE=Issue-1 bash "$PLUGIN_ROOT/scripts/unstuck.sh" p
  [ "$status" -eq 0 ] || { echo "unstuck: $status $output" >&2; return 1; }
  [ ! -e "$D/STUCK" ]
  [ "$(_row 9)" = '~' ]
  run env DEVAGENT_ACTIVE_ISSUE=Issue-1 bash "$PLUGIN_ROOT/scripts/next.sh" p
  [ "$status" -eq 0 ] || { echo "next: $status $output" >&2; return 1; }
  [[ "$output" == *'dispatch: p/Issue-1 — step 9 (implement)'* ]] || { echo "next: $output" >&2; return 1; }
}
