# tests/lib/fire-fixture.bash — the fixture of `watchdog.sh fire`'s tests, shared by
# tests/watchdog-fire.bats (#972) and tests/watchdog-sweep.bats (#973). Load after
# lib/bats-helpers, lib/hold-fixture and lib/notify-lock; the test file's own
# setup_file, setup and teardown call the fire_ functions.
# shellcheck shell=bash
# shellcheck disable=SC2034,SC2120  # the globals and the arguments are the test files'
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322, #338)

ID=0f8fad5b-d9cb-469f-a165-70867728950e
WATCHDOG="$PLUGIN_ROOT/scripts/watchdog.sh"

# fire_setup_file: one standard checklist from the real checklist-init.sh, copied by
# every test (the script costs seconds on Git Bash).
fire_setup_file() {
  local h="$BATS_FILE_TMPDIR/home"
  mkdir -p "$h/state" "$BATS_FILE_TMPDIR/tpl/Issue-1"
  printf '[project.p]\ndevdoc_dir = "%s"\n' "$BATS_FILE_TMPDIR/tpl" > "$h/config.toml"
  DA_HOME="$h" "$PLUGIN_ROOT/scripts/checklist-init.sh" "$BATS_FILE_TMPDIR/tpl/Issue-1" > /dev/null 2>&1
  export CK_TEMPLATE="$BATS_FILE_TMPDIR/tpl/Issue-1/checklist.md"
  grep -qE '^- \[ \] +9\. implement$' "$CK_TEMPLATE"
}

# fire_setup: project p (limit 5 s) whose source_dir and devdoc_dir are git
# repos, Issue-1 with the standard checklist (nothing done yet), the session's
# transcript path TR (not yet written) and its heartbeat directory WDD.
fire_setup() {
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

fire_teardown() {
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
