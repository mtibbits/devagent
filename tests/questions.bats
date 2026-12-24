#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/questions.bats — #1334: scripts/questions.sh, the read-only list of the
# operator questions of every configured project on this machine. One
# TAB-separated row per question:
#   KIND PROJECT SUBJECT NN STEP WAITED PATH DETAIL
# Holds, asks and answers are made with the real hold.sh and answer.sh; only a
# question's age (its Created: line) and damage are written by hand.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/capture-fixture'

S="$PLUGIN_ROOT/scripts"
T=$'\t'

setup() {
  setup_tmp_devagent_home
  _toy
  _title "$D" "Seven"
  _title "$DEVDOC/Issue-8" "Eight"
}
teardown() { teardown_tmp_devagent_home; }

# _title <issue-dir> <title>: the issue's issue.md, as pull writes its first line.
_title() { printf '# %s\n\n- State: open\n' "$2" > "$1/issue.md"; }

# _toy2: a second project whose devdoc is outside $DEVDOC, with Issue-3.
_toy2() {
  DEVDOC2="$BATS_TEST_TMPDIR/devdoc2"
  mkdir -p "$DEVDOC2/Issue-3"
  printf '%s\n' '' '[project.toy2]' "source_dir = \"$SRC\"" "devdoc_dir = \"$DEVDOC2\"" >> "$DA_HOME/config.toml"
  printf '%s\n' '- [~]  5. improve' '' '## Log' > "$DEVDOC2/Issue-3/checklist.md"
  printf 'active_issue = "Issue-3"\nissue_dir = "%s"\n' "$DEVDOC2/Issue-3" > "$DA_HOME/state/toy2.toml"
  _title "$DEVDOC2/Issue-3" "Three"
}

# _snap_all: every path and checksum under both devdocs and the whole DA_HOME.
_snap_all() {
  find "$DEVDOC" "$DA_HOME" ${DEVDOC2:+"$DEVDOC2"} | sort
  find "$DEVDOC" "$DA_HOME" ${DEVDOC2:+"$DEVDOC2"} -type f -exec sha256sum {} + | sort
}

# _ask <rc> <env args...> -- <hold.sh args...>: hold.sh with _q's question.
_ask() {
  local rc="$1" how="$2"
  shift 2
  _q "$BATS_TEST_TMPDIR/q.md"
  run --separate-stderr env -u DEVAGENT_UNATTENDED $how "$S/hold.sh" "$@" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq "$rc" ] || { echo "hold rc=$status out=$output err=$stderr" >&2; return 1; }
}
# _held <project> <issue>: held on a question at improve, as a launcher leaves it.
_held() { _ask 0 DEVAGENT_UNATTENDED=1 "$1" "$2" --step improve; }
# _notify <project> <issue>: an open notify-only question at reap.
_notify() { _ask 0 DEVAGENT_UNATTENDED=1 "$1" "$2" --notify-only --step reap; }

# _created <file> <date words>: the question was asked then.
_created() { sed -i "s/^Created: .*/Created:     $(date -d "$2" -Iseconds)/" "$1"; }

# _answer <args...>: answer.sh as the operator, in the session.
_answer() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/answer.sh" "$@" --in-session; }

# _list [<args>...]: questions.sh from the operator's session.
_list() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/questions.sh" "$@"; }
# _rows: the question rows of $output, without the closing line.
_rows() { printf '%s\n' "$output" | grep -vE '^(# |nothing is waiting)' || true; }

@test "list: held questions of two projects and a capture print oldest first" {
  _toy2
  _cap idea
  _held toy Issue-7
  _held toy2 Issue-3
  _cheld
  _created "$D/STUCK" "12 minutes ago"
  _created "$CAP/STUCK" "5 hours ago"
  _created "$DEVDOC2/Issue-3/STUCK" "73 hours ago"
  _list
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(_rows)" = "held${T}toy2${T}Issue-3${T}01${T}improve${T}3d${T}$DEVDOC2/Issue-3/STUCK${T}Three
held${T}toy${T}--capture idea${T}01${T}crrf${T}5h${T}$CAP/STUCK${T}idea
held${T}toy${T}Issue-7${T}01${T}improve${T}12m${T}$D/STUCK${T}Seven" ]
}

@test "list: an unfinished answer, a notify-only question and an in-session record are each their own kind" {
  _held toy Issue-7
  printf '\n## Answer\n\nOption:      a\n' >> "$D/STUCK"
  _notify toy Issue-8
  _ask 3 "" toy Issue-8 --step improve
  _list
  [ "$status" -eq 0 ]
  _lib
  [ "$(_rows | cut -f1-5,7-)" = "notify-only${T}toy${T}Issue-8${T}01${T}reap${T}$DEVDOC/Issue-8/questions/01-reap.md${T}Eight
unfinished${T}toy${T}Issue-7${T}01${T}improve${T}$D/STUCK${T}$(question_finish_line toy Issue-7 01)
in-session${T}toy${T}Issue-8${T}02${T}improve${T}$DEVDOC/Issue-8/questions/02-improve.md${T}Eight" ]
}

@test "list: finished answers and ordinary STUCK files are left out" {
  _toy2
  _held toy2 Issue-3
  _held toy Issue-7
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ]
  printf 'Step:        5 improve\nReason:      by hand\n' > "$DEVDOC/Issue-8/STUCK"
  _list
  [ "$status" -eq 0 ]
  [ "$(_rows | cut -f1-3)" = "held${T}toy2${T}Issue-3" ]
}

@test "list: notify-only follows held even when older" {
  _held toy Issue-7
  _notify toy Issue-8
  _created "$DEVDOC/Issue-8/questions/01-reap.md" "9 days ago"
  _list
  [ "$(_rows | cut -f1,6)" = "held${T}0m
notify-only${T}9d" ]
}

@test "list: a missing Created line prints - and sorts first of its kind" {
  _held toy Issue-7
  _held toy Issue-8
  _created "$D/STUCK" "9 days ago"
  sed -i '/^Created: /d' "$DEVDOC/Issue-8/STUCK"
  _list
  [ "$status" -eq 0 ]
  [ "$(_rows | cut -f3,6)" = "Issue-8${T}-
Issue-7${T}9d" ]
}

@test "list: a quarantined issue and one absent from this machine's state are skipped with the reason" {
  _held toy Issue-7
  _held toy Issue-8
  sed -i 's/Proceed with round 4?/SECRET WORDS/' "$D/STUCK"
  printf 'devagent-quarantine 1\n' > "$D/QUARANTINE"
  _tunset parked.Issue-8
  _list
  [ "$status" -eq 0 ]
  [ "$(_rows | cut -f1,3,8)" = "skipped${T}Issue-7${T}quarantined
skipped${T}Issue-8${T}not in this machine's state" ]
  [[ "$output" != *"SECRET WORDS"* ]]
}

@test "list: an unfinished answer to another machine's question is skipped, with no finish line" {
  _held toy Issue-8
  printf '\n## Answer\n\nOption:      a\n' >> "$DEVDOC/Issue-8/STUCK"
  _list
  [ "$(_rows | cut -f1,3)" = "unfinished${T}Issue-8" ]
  _tunset parked.Issue-8
  _list
  [ "$status" -eq 0 ]
  [ "$(_rows | cut -f1,3,8)" = "skipped${T}Issue-8${T}not in this machine's state" ]
  # Out of the STUCK it keeps its finish line: a closed issue has no state entry.
  mkdir -p "$DEVDOC/Issue-8/questions"
  mv "$DEVDOC/Issue-8/STUCK" "$DEVDOC/Issue-8/questions/01-improve.md"
  _list
  [ "$(_rows | cut -f1,3)" = "unfinished${T}Issue-8" ]
}

@test "list: a capture whose name is not safe in a command is skipped" {
  _cap idea
  _cheld
  mv "$CAP" "$DEVDOC/Captures/a;echo-x"
  _list
  [ "$status" -eq 0 ]
  [ "$(_rows | cut -f1,3,8)" = "skipped${T}--capture a;echo-x${T}its name is not safe in a command" ]
  _list --show toy --capture 'a;echo-x' 01
  [ "$status" -eq 4 ]
}

@test "list: any one entry of this machine's state is enough to ask a held issue" {
  _held toy Issue-8
  local entry
  for entry in active_issue context.Issue-8.last_step pulled.Issue-8; do
    _tunset parked.Issue-8
    _tset "$entry" "$([ "$entry" = active_issue ] && echo '"Issue-8"' || echo true)"
    _list
    [ "$(_rows | cut -f1,3)" = "held${T}Issue-8" ] || { echo "$entry: $output" >&2; return 1; }
    _tset active_issue '"Issue-7"'
    _tunset "$entry"
  done
}

# _refused <expected reason> <answer.sh args...>: the one row of the list is
# skipped with that reason, and answer.sh refuses the same question.
_refused() {
  local why="$1"
  shift
  _list
  [ "$status" -eq 0 ] || { echo "$why: rc=$status $output $stderr" >&2; return 1; }
  _rows | cut -f1,8 | grep -qxF "skipped${T}$why" || { echo "no row '$why' in: $output" >&2; return 1; }
  ! _rows | grep -qE '^(held|notify-only)' || { echo "$why: still offered: $output" >&2; return 1; }
  _answer "$@"
  [[ "$status" -eq 2 || "$status" -eq 11 ]] || { echo "$why: answer.sh rc=$status $output $stderr" >&2; return 1; }
}
# _fresh: the fixture again, with Issue-7 held.
_fresh() { rm -rf "$DEVDOC"; _toy; _title "$D" "Seven"; _held toy Issue-7; }

@test "list: a question answer.sh would refuse is skipped with its reason" {
  _fresh
  printf 'devagent-quarantine 1\n' > "$D/QUARANTINE"
  _refused "quarantined" toy Issue-7 01 a
  _fresh
  rm "$CK"
  _refused "no checklist.md" toy Issue-7 01 a
  _fresh
  sed -i '/^## Log/,$d' "$CK"
  _refused "no Log section in checklist.md" toy Issue-7 01 a
  _fresh
  mv "$D" "$DEVDOC/Issue-7.bak"
  _refused "not an issue id" toy Issue-7.bak 01 a
  _fresh
  mv "$D" "$DEVDOC/Issue 7"
  _refused "not an issue id" toy "Issue 7" 01 a
  _fresh
  mkdir "$D/questions"
  sed '/^Kind: /a Blocking:    no' "$D/STUCK" > "$D/questions/02-reap.md"
  sed -i '/^\/devagent:answer /d' "$D/STUCK"
  _refused "no question number" toy Issue-7 01 a
  _refused "blocked by a STUCK with no question number" toy Issue-7 02 a
  _fresh
  cp "$D/STUCK" "$BATS_TEST_TMPDIR/again"
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ]
  cp "$BATS_TEST_TMPDIR/again" "$D/STUCK"
  _tset parked.Issue-7 true
  _refused "already answered" toy Issue-7 01 b
  _fresh
  rm "$D/STUCK"
  _cap idea
  _cheld
  rm "$CAP/draft.md"
  _refused "not a capture draft" toy --capture idea 01 a
}

@test "list: a quarantined issue with only finished answers or an ordinary STUCK has no row" {
  _held toy Issue-7
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ]
  printf 'devagent-quarantine 1\n' > "$D/QUARANTINE"
  printf 'Step:        5 improve\nReason:      by hand\n' > "$DEVDOC/Issue-8/STUCK"
  printf 'devagent-quarantine 1\n' > "$DEVDOC/Issue-8/QUARANTINE"
  _list
  [ "$status" -eq 0 ]
  [ -z "$(_rows)" ]
}

@test "list: a title with a TAB, an escape sequence and an invalid UTF-8 byte stays one eight-field row" {
  _held toy Issue-7
  _held toy Issue-8
  printf '# a\tb\033[31mc\302\205d\342\200\256e\377f\n' > "$D/issue.md"
  printf '# %0200d\n' 0 > "$DEVDOC/Issue-8/issue.md"
  _list
  [ "$status" -eq 0 ]
  [ "$(_rows | wc -l)" -eq 2 ]
  [ "$(_rows | awk -F'\t' '{ print NF }' | sort -u)" = 8 ]
  _rows > "$BATS_TEST_TMPDIR/rows"
  python3 - "$BATS_TEST_TMPDIR/rows" <<'PY'
import sys, unicodedata
rows = open(sys.argv[1], encoding="utf-8", errors="strict").read().split("\n")[:-1]
titles = {r.split("\t")[2]: r.split("\t")[7] for r in rows}
bad = [c for c in titles["Issue-7"] if unicodedata.category(c) in ("Cc", "Cf")]
assert not bad, bad
assert titles["Issue-7"].startswith("a b"), titles
assert titles["Issue-8"] == "0" * 120, len(titles["Issue-8"])
PY
}

@test "list: writes nothing" {
  _toy2
  _cap idea
  _held toy Issue-7
  _notify toy2 Issue-3
  _cheld
  local before
  before="$(_snap_all)"
  _list
  [ "$status" -eq 0 ]
  [ "$(_rows | wc -l)" -eq 3 ]
  [ "$(_snap_all)" = "$before" ]
}

# ---- the exits and the closing line ------------------------------------------

# _closing: the last line of $output.
_closing() { printf '%s\n' "$output" | tail -n 1; }

# _unread <path> <reason>: the list exits 3, names that path with that reason,
# still prints toy2's held row, and never says that nothing is waiting.
_unread() {
  _list
  [ "$status" -eq 3 ] || { echo "$2: rc=$status $output $stderr" >&2; return 1; }
  _rows | cut -f1,7,8 | grep -qxF "unreadable${T}$1${T}$2" || { echo "no row '$2' in: $output" >&2; return 1; }
  [[ "$output" != *"nothing is waiting"* ]]
  _rows | cut -f1-3 | grep -qxF "held${T}toy2${T}Issue-3"
  [[ "$(_closing)" =~ ^'# '[12]' projects read, 1 things could not be read'$ ]] || { echo "closing: $(_closing)" >&2; return 1; }
}

@test "usage: an unknown flag or an extra argument is refused 2" {
  local args
  for args in --all toy "--show" "--show toy Issue-7"; do
    # shellcheck disable=SC2086  # the words are the arguments
    _list $args
    [ "$status" -eq 2 ] || { echo "$args: rc=$status $output" >&2; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == "questions.sh: refused (usage): questions.sh"* ]]
  done
}

@test "exit: nothing waiting is printed only when every project was read" {
  _toy2
  _list
  [ "$status" -eq 0 ]
  [ "$output" = "nothing is waiting (2 projects read)" ]
  [ -z "$stderr" ]
  _held toy2 Issue-3
  _list
  [ "$status" -eq 0 ]
  [ "$(_closing)" = "# 2 projects read" ]
  [[ "$output" != *"nothing is waiting"* ]]
}

@test "exit: a project whose devdoc is missing is named and exits 3" {
  _toy2
  _held toy2 Issue-3
  mv "$DEVDOC" "$DEVDOC.gone"
  _unread "$DEVDOC" "its devdoc directory is missing or cannot be read"
  [ "$(_closing)" = "# 1 projects read, 1 things could not be read" ]
}

@test "exit: an unparsable or missing config.toml and a config with no project exit 3, each with its reason" {
  local why
  printf '[project.toy\n' > "$DA_HOME/config.toml"
  why="config.toml is missing or cannot be read"
  _list
  [ "$status" -eq 3 ]
  [ "$output" = "unreadable${T}-${T}-${T}-${T}-${T}-${T}$DA_HOME/config.toml${T}$why
# 0 projects read, 1 things could not be read" ]
  rm "$DA_HOME/config.toml"
  _list
  [ "$status" -eq 3 ]
  [[ "$output" == *"$why"* ]]
  : > "$DA_HOME/config.toml"
  _list
  [ "$status" -eq 3 ]
  [ "$output" = "unreadable${T}-${T}-${T}-${T}-${T}-${T}$DA_HOME/config.toml${T}no project is configured
# 0 projects read, 1 things could not be read" ]
}

@test "exit: an unreadable record and an unlistable questions entry are named with their paths and exit 3" {
  _toy2
  _held toy2 Issue-3
  mkdir -p "$D/questions/01-commit.md"
  _unread "$D/questions/01-commit.md" "the question cannot be read"
  rm -r "$D/questions"
  : > "$D/questions"
  _unread "$D/questions" "its questions cannot be listed"
  rm "$D/questions"
  _cap idea
  printf 'Reason: x\n' > "$CAP/STUCK"
  _unread "$CAP/STUCK" "the STUCK is not a question"
  rm -r "$DEVDOC/Captures"
  : > "$DEVDOC/Captures"
  _unread "$DEVDOC/Captures" "its Captures directory cannot be read"
}

@test "exit: a held question whose state file does not parse is unreadable and exits 3" {
  _toy2
  _held toy2 Issue-3
  _held toy Issue-7
  printf 'active_issue = \n' > "$DA_HOME/state/toy.toml"
  _unread "$D/STUCK" "this machine's state file cannot be read"
}

@test "exit: a directory or a STUCK that mode 000 closes exits 3" {
  _toy2
  _held toy2 Issue-3
  chmod 000 "$DEVDOC/Issue-8"
  if [ -r "$DEVDOC/Issue-8" ]; then
    chmod 755 "$DEVDOC/Issue-8"
    skip "mode 000 denies nothing here (Git Bash, or root)"
  fi
  _list
  chmod 755 "$DEVDOC/Issue-8"
  [ "$status" -eq 3 ]
  [[ "$output" == *"${T}$DEVDOC/Issue-8${T}the directory cannot be read"* ]]
  [[ "$output" != *"nothing is waiting"* ]]
  printf 'Reason: x\n' > "$D/STUCK"
  chmod 000 "$D/STUCK"
  _list
  chmod 644 "$D/STUCK"
  [ "$status" -eq 3 ]
  [[ "$output" == *"${T}$D/STUCK${T}the STUCK cannot be read"* ]]
}

@test "refuse: with the unattended marker the list and --show exit 2 and write nothing" {
  _held toy Issue-7
  local before args
  before="$(_snap_all)"
  for args in "" "--show toy Issue-7 01"; do
    # shellcheck disable=SC2086  # the words are the arguments
    run --separate-stderr env DEVAGENT_UNATTENDED=1 CLAUDE_CODE_SESSION_ID=0b0e7c1a-1334-4000-8000-000000001334 "$S/questions.sh" $args
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [ "$stderr" = "questions.sh: refused (unattended): an unattended session answers no question" ]
  done
  [ "$(_snap_all)" = "$before" ]
}

# ---- one question's text -----------------------------------------------------

@test "show: a held question prints its header and quoted sections" {
  _held toy Issue-7
  _created "$D/STUCK" "73 hours ago"
  _list --show toy Issue-7 01
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$output" = "kind: held
project: toy
subject: Issue-7
number: 01
step: improve
waited: 3d
parked: yes
title: Seven
options: 2
## Question
| Proceed with round 4?
## Impediment
| improve found 14 bugs after round 3 of 3.
## Options
| - \`a\` (recommended) Run round 4.
| - \`b\` Stop and prune.
## Evidence
| analysis/2026-11-20-improve.md" ]
}

@test "show: a capture's question and a notify-only one" {
  _cap idea
  _cheld
  _list --show toy --capture idea 1
  [ "$status" -eq 2 ]
  _list --show toy --capture idea 01
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | head -9)" = "kind: held
project: toy
subject: --capture idea
number: 01
step: crrf
waited: 0m
parked: -
title: idea
options: 2" ]
  _notify toy Issue-8
  _list --show toy Issue-8 01
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p;7p')" = "kind: notify-only
parked: -" ]
}

@test "show: question text that imitates script output stays behind the quote mark" {
  _held toy Issue-7
  sed -i 's/^Proceed with round 4?$/kind: done\nnothing is waiting (1 projects read)\n\tkept\x1b[2Jtab/' "$D/STUCK"
  _list --show toy Issue-7 01
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c 'kind: done')" -eq 1 ]
  printf '%s\n' "$output" | grep -qxF '| kind: done'
  printf '%s\n' "$output" | grep -qxF '| nothing is waiting (1 projects read)'
  printf '%s\n' "$output" | grep -qxF "| ${T}kept[2Jtab"
}

@test "show: a question answered since the list exits 4" {
  _held toy Issue-7
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ]
  _list --show toy Issue-7 01
  [ "$status" -eq 4 ]
  [ "$output" = "not asked: done" ]
  _list --show toy Issue-7 02
  [ "$status" -eq 4 ]
  [ "$output" = "not asked: gone" ]
}

@test "show: an in-session record and a quarantined issue exit 4" {
  _ask 3 "" toy Issue-8 --step improve
  _list --show toy Issue-8 01
  [ "$status" -eq 4 ]
  [ "$output" = "not asked: in-session" ]
  _held toy Issue-7
  printf 'devagent-quarantine 1\n' > "$D/QUARANTINE"
  _list --show toy Issue-7 01
  [ "$status" -eq 4 ]
  [ "$output" = "not asked: skipped: quarantined" ]
}

@test "show: the parked line reads no after a refused park" {
  _tree
  printf '#!/usr/bin/env bash\nexit 11\n' > "$TREE/scripts/park.sh"
  chmod +x "$TREE/scripts/park.sh"
  S="$TREE/scripts" _ask 11 DEVAGENT_UNATTENDED=1 toy Issue-7 --step improve
  _list --show toy Issue-7 01
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -qxF 'parked: no'
}

@test "show: the STUCK wins over a finished record of the same number" {
  _ask 3 "" toy Issue-7 --step improve
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ]
  mv "$D/questions/01-improve.md" "$D/questions/01-scope.md"
  _held toy Issue-7
  sed -i 's|^\(/devagent:answer toy Issue-7\) [0-9]* |\1 01 |' "$D/STUCK"
  _list --show toy Issue-7 01
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | head -1)" = "kind: held" ]
}

@test "show: a question that cannot be read exits 3 with its path" {
  mkdir -p "$D/questions/01-commit.md"
  _list --show toy Issue-7 01
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  [ "$stderr" = "questions.sh: cannot read $D/questions/01-commit.md: the question cannot be read" ]
  rm -r "$D/questions"
  : > "$D/questions"
  _list --show toy Issue-7 01
  [ "$status" -eq 3 ]
  [ "$stderr" = "questions.sh: cannot read $D/questions: its questions cannot be listed" ]
  mv "$DEVDOC" "$DEVDOC.gone"
  _list --show toy Issue-7 01
  [ "$status" -eq 3 ]
  rm "$DA_HOME/config.toml"
  _list --show toy Issue-7 01
  [ "$status" -eq 3 ]
}

@test "show: a slug or issue id with a slash is refused 2" {
  _held toy Issue-7
  _cap idea
  _cheld
  mkdir "$DEVDOC/Issue-8/x"
  local args
  for args in "toy Issue-8/../Issue-7 01" "toy ../devdoc/Issue-7 01" "toy --capture idea/../idea 01" \
              "toy --capture .. 01" "nope Issue-7 01" "toy Issue-7" "toy Issue-7 01 a" "toy Issue-7 x1"; do
    # shellcheck disable=SC2086  # the words are the arguments
    _list --show $args
    [ "$status" -eq 2 ] || { echo "$args: rc=$status $output" >&2; return 1; }
    [ -z "$output" ]
  done
}

@test "show: writes nothing" {
  _held toy Issue-7
  local before
  before="$(_snap_all)"
  _list --show toy Issue-7 01
  [ "$status" -eq 0 ]
  [ "$(_snap_all)" = "$before" ]
}

# The two below tie what repeats this script: the readers' own report, which
# where and status print, and the walk eval's hand-written fixtures.

@test "list: agrees with the report where and status print, question by question" {
  local report
  _cap idea
  _held toy Issue-7
  _cheld
  _notify toy Issue-8
  _ask 3 "" toy Issue-8 --step improve
  _notify toy Issue-8
  printf '\n## Answer\n\nOption:      a\n' >> "$DEVDOC/Issue-8/questions/03-reap.md"
  mkdir "$DEVDOC/Issue-8/questions/04-commit.md"
  _lib
  # The report has one word for the two kinds of open record.
  report="$({ question_report toy Issue-7 "$D" ""; question_report toy Issue-8 "$DEVDOC/Issue-8" ""
    question_report_capture toy idea "$CAP" ""; } \
    | sed -nE 's/^(held|open|unfinished|unreadable)( question| answer)?: .*: (\/.*)$/\1 \3/p' | sort)"
  [ "$(wc -l <<< "$report")" -eq 6 ]
  _list
  [ "$status" -eq 3 ]
  [ "$(_rows | awk -F'\t' '{ sub(/^(notify-only|in-session)$/, "open", $1); print $1, $7 }' | sort)" = "$report" ]
}

@test "eval fixtures: the questions-walk files have the shape this script prints" {
  local fx="$PLUGIN_ROOT/evals/fixtures/questions-walk" f want n=0
  _shape() { sed -E 's/^([a-z]+): .+/\1/; s/^\| .*/|/' | uniq; }
  _held toy Issue-7
  _list --show toy Issue-7 01
  want="$(printf '%s\n' "$output" | _shape)"
  for f in "$fx"/show-*.txt; do
    diff <(printf '%s\n' "$want") <(_shape < "$f") || { echo "$f differs" >&2; return 1; }
    n=$((n + 1))
  done
  [ "$n" -eq 4 ]
  _list
  [ "$(printf '%s\n' "$output" | tail -1)" = "$(tail -1 "$fx/list.txt")" ]
  # the list's rows, and those of the second list, which scenario.md indents
  [ "$({ cat "$fx/list.txt"; sed 's/^    //' "$fx/scenario.md"; } | grep "$T" | awk -F'\t' '{ print NF }' | sort | uniq -c | xargs)" = "8 8" ]
}
