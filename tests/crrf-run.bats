#!/usr/bin/env bats
# bats file_tags=gitbash
# #928: scripts/capture/crrf-run.sh, what crrf's follow-up mode reads from disk:
# how many red-team runs a capture has had and may have, which answer applies,
# where the draft files and what comes next (`status`); the count of a finished
# run (`save`); and the one filing call (`file`).
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/capture-fixture'
load 'lib/file-gate-fixture'
load 'lib/crrf-fixture'

setup() { _crrf_setup; }
teardown() { teardown_tmp_devagent_home; }

# _stopped: status cannot tell: exit 3, no stdout, stderr names <word>, nothing written.
_stopped() {
  local before
  before="$(_tree_of)"
  run --separate-stderr bash "$CRRF" toy status --capture "$SLUG"
  [ "$status" -eq 3 ] || { echo "$SLUG: rc=$status out=$output err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [[ "$stderr" == *"$1"* ]] || { echo "$SLUG: stderr does not name $1: $stderr" >&2; return 1; }
  [ "$(_tree_of)" = "$before" ]
}

@test "usage: a wrong word, a repeated flag and a bad slug exit 2 and write nothing (#928)" {
  local before n=0 args
  before="$(_snap)"
  while IFS= read -r args; do
    # shellcheck disable=SC2086  # the words are the arguments
    run --separate-stderr bash "$CRRF" $args
    [ "$status" -eq 2 ] || { echo "'$args': rc=$status err=$stderr" >&2; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == *"usage: crrf-run.sh <project> <status|save|file> --capture <slug>"* ]]
    n=$((n + 1))
  done <<'ARGS'

toy
toy status
toy go --capture idea
toy status --capture
toy status --capture idea --capture idea
toy status --capture idea --yes
toy status --capture idea more
toy status --capture ../idea
toy status --capture nothere
barn status --capture idea
ARGS
  [ "$n" -eq 11 ]
  [ "$(_snap)" = "$before" ]
}

@test "status prints every line, in order, and writes nothing (#928)" {
  local before
  before="$(_snap)"
  run --separate-stderr bash "$CRRF" toy status --capture idea
  [ "$status" -eq 0 ]
  [ "$output" = "dir=$CAP
runs=0
allowed=3
verdict=-
reviewed=-
answer=-
settled=no
target=origin
number=-
record=-
cause=-
case=-
state=due
next=review" ]
  [ "$(_snap)" = "$before" ]
}

# ---- the state table ---------------------------------------------------------
# _s<row> sets one capture up; the word after it is what `status` must print.
_s1() { _answered drop r0; printf 'issue_num = "41"\n' > "$CAP/filed.toml"; mkdir "$CAP/grants.log"; }
_s2() { _opts; _held r0; }
_s2b() { _cq; _casked; }
_s4() { _answered drop r0; }
_s4b() { _s4; _mark_acted 01; }
_s5() { _answered by-hand r0; }
_s6() { _answered stop r0; }
_s6b() { _s6; _mark_acted 01; }
_s7() { _report 'Verdict: ship'; }
_s8() { : > "$CAP/.pending"; }
_s10() { _answered text r0; }
_s10b() { _answered odd r0; }
_s11() { printf '# Epic: barns\n\nBody.\n' > "$CAP/draft.md"; }
_s12() { printf '\n## Dependencies\n\nBlocked by: <none, or a list of references>\n' >> "$CAP/draft.md"; }
_s13() { :; }

@test "the state table: each row gives its next, case and state (#928)" {
  local fn want n=0
  while read -r fn want; do
    _cap "row-${fn#_}"
    "$fn"
    _next_is $want
    n=$((n + 1))
  done <<'ROWS'
_s1 filed - filed
_s2 wait - held
_s2b wait - held
_s4 dropped - dropped
_s4b dropped - dropped
_s5 by-hand - held
_s6 stop - held
_s6b review - due
_s7 save - due
_s8 hold filing-unknown due
_s10 hold no-option due
_s10b hold no-option due
_s11 hold epic due
_s12 write - due
_s13 review - due
ROWS
  [ "$n" -eq 15 ]
  # Row 1 names the number, and row 9 comes before any run is spent.
  SLUG=row-s1; _status; [ "${ST[number]}" = 41 ]
  _cfg 'fork_first = true' "$ORIGIN"
  _cap row-s9
  _next_is hold no-target due
  [ "${ST[runs]} ${ST[target]}" = "0 none" ]
}

@test "the verdict table: stale or current, the verdict, the runs left and the answer (#928)" {
  local id verdict runs edit answer want i n=0
  while read -r id verdict runs edit answer want; do
    _cap "$id"
    for ((i = 1; i < runs; i++)); do _ran revise 1; done
    if [ "$verdict" = none ]; then _ran 'hold on' ; else _ran "$verdict"; fi
    [ "$answer" = - ] || _answered "$answer" "r$runs"
    # The grant of `more` is not what these rows are about.
    rm -f "$CAP/grants.log"
    [ "$edit" = - ] || echo 'One more line.' >> "$CAP/draft.md"
    _next_is $want
    n=$((n + 1))
  done <<'ROWS'
stale-left ship 1 edit - review - due
stale-none ship 3 edit - hold no-ship-verdict due
ship-more ship 1 - more revise - due
ship ship 3 - - file - due
ship-go-on ship 1 - go-on file - due
split-go-on split 1 - go-on revise - due
split-more split 1 - more revise - due
split split 1 - - hold split-verdict due
split-none split 3 - go-on hold split-verdict due
revise-left revise 2 - - revise - due
revise-none revise 3 - - hold no-ship-verdict due
none-left none 1 - - review - due
none-none none 3 - - hold no-ship-verdict due
ROWS
  [ "$n" -eq 13 ]
}

@test "verdict forms: what redissue writes reads as written, and no more (#928)" {
  local line want n=0
  while IFS='|' read -r line want; do
    _cap "form-$n"
    _report "${line//%/|}"
    [ "$n" -ne 4 ] || { sed 's/$/\r/' "$CAP/redteam.md" > "$CAP/crlf" && mv "$CAP/crlf" "$CAP/redteam.md"; }
    bash "$CRRF" toy save --capture "$SLUG"
    _status
    [ "${ST[verdict]}" = "$want" ] || { echo "'$line': ${ST[verdict]}, want $want" >&2; return 1; }
    n=$((n + 1))
  done <<'FORMS'
Verdict: ship|ship
**Verdict:** revise|revise
**Verdict: split**|split
Verdict: ship. The barn is sound.|ship
Verdict: ship|ship
Verdict: ship % revise % split|none
Verdict: shipped|none
READY TO POST|none
FORMS
  [ "$n" -eq 8 ]
  _cap two; _report $'Verdict: ship\nVerdict: revise'; bash "$CRRF" toy save --capture two
  _status; [ "${ST[verdict]}" = none ]
  _cap same; _report $'Verdict: ship\n**Verdict: ship**'; bash "$CRRF" toy save --capture same
  _status; [ "${ST[verdict]}" = ship ]
  _cap blocked; _ran ship 1
  _status; [ "${ST[verdict]}" = none ]
  # A run saved by hand, from before the stamp: no Blocking heading to read.
  _cap old; mkdir -p "$CAP/revisions/r1"; echo 'Verdict: ship' > "$CAP/revisions/r1/redteam.md"
  _status; [ "${ST[verdict]} ${ST[reviewed]}" = "none stale" ]
}

# ---- save --------------------------------------------------------------------

@test "save counts a run once, and an unstamped report is no run (#928)" {
  local before
  run --separate-stderr bash "$CRRF" toy save --capture idea
  [ "$status" -eq 5 ]; [ -z "$output" ]
  printf '### Blocking (0)\n\nVerdict: ship\n' > "$CAP/redteam.md"
  _next_is review - due
  rm "$CAP/redteam.md"
  _report 'Verdict: revise' 2
  run --separate-stderr bash "$CRRF" toy save --capture idea
  [ "$status" -eq 0 ]; [ "$output" = r1 ]
  cmp "$CAP/redteam.md" "$CAP/revisions/r1/redteam.md"
  before="$(_tree_of)"
  run --separate-stderr bash "$CRRF" toy save --capture idea
  [ "$status" -eq 0 ]; [ "$output" = r1 ]
  [ "$(_tree_of)" = "$before" ]
  _ran ship
  _status
  [ "${ST[runs]} ${ST[verdict]} ${ST[reviewed]}" = "2 ship current" ]
}

@test "save fills an r<N> that holds no report, and marks the answer that led to the run (#928)" {
  _ran revise 1
  _answered more r1
  _status
  [ "${ST[answer]} ${ST[settled]}" = "01 more r1 new yes" ]
  mkdir "$CAP/revisions/r2"
  _next_is revise - due
  echo 'A second door.' >> "$CAP/draft.md"
  _ran ship
  [ -f "$CAP/revisions/r2/redteam.md" ]
  [ "$(find "$CAP/revisions/r2" -type f | wc -l)" -eq 1 ]
  _status
  [ "${ST[runs]} ${ST[answer]} ${ST[settled]}" = "2 01 more r1 acted no" ]
}

# ---- what cannot be told -----------------------------------------------------

@test "a gap in the runs and every file that cannot be read stop it with exit 3 (#928)" {
  _cap gap; _ran revise 1; _ran revise 1; rm "$CAP/revisions/r1/redteam.md"; _stopped revisions
  # A directory of the file's name is unreadable for root and on Git Bash too.
  _cap grants; mkdir "$CAP/grants.log"; _stopped grants.log
  _cap plain; printf 'Step:        2 draft\nReason:      by hand\n' > "$CAP/STUCK"; _stopped STUCK
  _cap record; _answered go-on r0; rm "$CAP/questions/01-crrf.md"; mkdir "$CAP/questions/01-crrf.md"; _stopped 01-crrf.md
  _cap filed; echo 'issue_num = ' > "$CAP/filed.toml"; _stopped filed.toml
  _cap numberless; echo 'url = "x"' > "$CAP/filed.toml"; _stopped filed.toml
  _cap report; mkdir "$CAP/redteam.md"; _stopped redteam.md
  _cap config; _cfg 'fork_only = true' "$ORIGIN"; _stopped code_source.fork
  echo '[project.toy' > "$DA_HOME/config.toml"; _stopped config.toml
}

# ---- grants, target, callers ---------------------------------------------------

@test "a grant written by answer.sh raises the runs allowed to 4 (#928)" {
  _ran revise 1; _ran revise 1; _ran revise 1
  _next_is hold no-ship-verdict due
  _answered more r3
  _next_is revise - due
  [ "${ST[runs]} ${ST[allowed]}" = "3 4" ]
}

# _target <want> <project keys> [<table>…]
_target() {
  local want="$1"
  shift
  _cfg "$@"
  _status
  [ "${ST[target]}" = "$want" ] || { echo "$*: target ${ST[target]}, want $want" >&2; return 1; }
}

@test "the target: a fork project files to its fork or nowhere, any other by #1099 (#928)" {
  local both='default_issue_source = "origin"'
  _target fork $'fork_first = true\n'"$both" "$ORIGIN" "$FORK"
  _target fork $'fork_only = true\n'"$both"$'\ncode_source.fork = "me/r"' "$ORIGIN" "$FORK"
  _target none 'fork_first = true' "$ORIGIN"
  _target fork 'default_issue_source = "fork"' "$ORIGIN" "$FORK"
  _target fork '' "$FORK"
  _target origin '' "$ORIGIN" "$FORK"
  _target none ''
  _target none '' "$ORIGIN" $'[project.toy.default_issue_source]\nbarn = "x"'
  _target none 'default_issue_source = "barn"' "$ORIGIN"
  [[ "$stderr" == *'must be "origin" or "fork"'* ]]
}

@test "the cause of a denylist question is its own, and only while it waits (#928)" {
  _opts '- `fixed` (recommended) I restored the denylist; file again.' '- `stop` File nothing more in this run.'
  _held - 'leak gate: denylist-missing'
  _status
  [ "${ST[cause]} ${ST[record]}" = "denylist-missing $CAP/STUCK" ]
  _canswer 01 fixed
  _status
  [ "${ST[cause]} ${ST[answer]} ${ST[settled]}" = "- 01 fixed - new no" ]
  [ "${ST[record]}" = "$CAP/questions/01-crrf.md" ]
}
