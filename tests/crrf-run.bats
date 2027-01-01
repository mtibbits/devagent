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
load 'lib/trust-fixture'
load 'lib/crrf-fixture'

setup() { _crrf_setup; }
teardown() { teardown_tmp_devagent_home; }

# _stopped: status cannot tell: exit 3, no stdout, stderr names <word>, nothing written.
_stopped() {
  local before
  before="$(_snap)"
  run --separate-stderr bash "$CRRF" toy status --capture "$SLUG"
  [ "$status" -eq 3 ] || { echo "$SLUG: rc=$status out=$output err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [[ "$stderr" == *"$1"* ]] || { echo "$SLUG: stderr does not name $1: $stderr" >&2; return 1; }
  [ "$(_snap)" = "$before" ]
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
  local id verdict runs edit answer want n=0
  while read -r id verdict runs edit answer want; do
    _cap "$id"
    _earlier $((runs - 1))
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
Verdict: ship (two nits, no revise needed)|ship
Verdict: ship — with a caveat|ship
Verdict: ship/revise|none
Verdict: ship%revise|none
Verdict: ship or revise|none
Verdict: ship, revise|none
Verdict: ship? no: revise|none
Verdict: ship-blocked until the door is mended|none
Verdict: ship is not possible yet; revise|none
FORMS
  [ "$n" -eq 17 ]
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
  before="$(_snap)"
  run --separate-stderr bash "$CRRF" toy save --capture idea
  [ "$status" -eq 0 ]; [ "$output" = r1 ]
  [ "$(_snap)" = "$before" ]
  _ran ship
  _status
  [ "${ST[runs]} ${ST[verdict]} ${ST[reviewed]}" = "2 ship current" ]
}

@test "save fills an r<N> that holds no report, and marks the answer that led to the run (#928)" {
  _ran revise 1
  _answered more r1
  _status
  [ "${ST[answer]} ${ST[settled]}" = "01 more r1 new no-ship-verdict" ]
  mkdir "$CAP/revisions/r2"
  _next_is revise - due
  echo 'A second door.' >> "$CAP/draft.md"
  _ran ship
  [ -f "$CAP/revisions/r2/redteam.md" ]
  [ "$(find "$CAP/revisions/r2" -type f | wc -l)" -eq 1 ]
  _status
  [ "${ST[runs]} ${ST[answer]} ${ST[settled]}" = "2 01 more r1 acted no" ]
}

@test "a run past the allowed ones is not counted and not filed until it is granted (#928)" {
  _earlier 2; _ran revise 1
  _report 'Verdict: ship'
  _next_is hold no-ship-verdict due
  run --separate-stderr bash "$CRRF" toy save --capture idea
  [ "$status" -eq 5 ]; [ -z "$output" ]
  [[ "$stderr" == *'3 saved, 3 allowed'* ]]
  # A fourth run that was copied by hand is no better.
  mkdir "$CAP/revisions/r4"; cp "$CAP/redteam.md" "$CAP/revisions/r4/redteam.md"
  _next_is hold no-ship-verdict due
  run --separate-stderr bash "$CRRF" toy file --capture idea
  [ "$status" -eq 5 ]; [ "$(_created)" -eq 0 ]
  rm -r "$CAP/revisions/r4"
  _answered more r3
  _next_is save - due
  bash "$CRRF" toy save --capture idea
  _next_is file - due
}

@test "a report is not counted while a question waits (#928)" {
  _ran revise 1
  _opts; _held r1
  _report 'Verdict: ship'
  run --separate-stderr bash "$CRRF" toy save --capture idea
  [ "$status" -eq 5 ]; [ -z "$output" ]
  [[ "$stderr" == *'next=wait'* ]]
  _next_is wait - held
  [ "${ST[runs]}" = 1 ]
  _canswer 01 more
  _next_is save - due
}

# ---- what an answer settled ---------------------------------------------------

@test "every case settled at this run stays settled, and none at the next (#928)" {
  _ran ship
  _answered go-on r1 'follow-up held: premise'
  _status; [ "${ST[settled]}" = premise ]
  _answered go-on r1 'follow-up held: file-refused'
  _status; [ "${ST[settled]} ${ST[next]}" = "premise,file-refused file" ]
  _answered go-on r1 'follow-up held: file-refused'
  _status; [ "${ST[settled]}" = premise,file-refused ]
  echo 'A new door.' >> "$CAP/draft.md"; _ran ship
  _status; [ "${ST[settled]}" = no ]
}

@test "a question answered in words keeps its case and its denylist cause until it is settled (#928)" {
  _ran ship
  _answered text r1 'follow-up held: premise'
  _status; [ "${ST[settled]} ${ST[cause]} ${ST[case]}" = "no - no-option" ]
  _answered text r1 'follow-up held: no-option'
  _answered go-on r1 'follow-up held: no-option'
  _status; [ "${ST[settled]} ${ST[next]}" = "premise file" ]
  _cap list; _ran ship
  _answered text r1 'leak gate: denylist-missing'
  _status; [ "${ST[cause]} ${ST[case]}" = "denylist-missing no-option" ]
  _opts; _held r1 'follow-up held: no-option'
  _status; [ "${ST[cause]} ${ST[next]}" = "denylist-missing wait" ]
  _canswer 02 go-on
  _status; [ "${ST[cause]} ${ST[settled]} ${ST[next]}" = "- denylist-missing file" ]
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
  # Only where a mode bit can take the right away: not for root, nor on Git Bash.
  _cap draft; chmod 000 "$CAP/draft.md"; [ -r "$CAP/draft.md" ] || _stopped draft.md
  chmod 644 "$CAP/draft.md"
  _cap config; _cfg 'fork_only = true' "$ORIGIN"; _stopped code_source.fork
  echo '[project.toy' > "$DA_HOME/config.toml"; _stopped config.toml
}

# ---- grants, target, callers ---------------------------------------------------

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
  _opts; _held r0 'follow-up held: file-refused'
  _status
  [ "${ST[next]} ${ST[cause]}" = "wait -" ]
}

# ---- file ----------------------------------------------------------------------

# _file_is <rc> <line>…: `file` exits <rc> and prints exactly these lines.
_file_is() {
  local rc="$1"
  shift
  run --separate-stderr bash "$CRRF" toy file --capture "$SLUG"
  [ "$status" -eq "$rc" ] || { echo "file rc=$status, want $rc; out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "$(printf '%s\n' "$@")" ] || { echo "out=$output err=$stderr" >&2; return 1; }
}

# _fake_file: crrf-run.sh from a copied tree whose file.sh logs its arguments and
# the state of the answer, writes $FAKE_FILED to filed.toml and exits $FAKE_RC.
_fake_file() {
  _tree
  CRRF="$TREE/scripts/capture/crrf-run.sh" CALLS="$BATS_TEST_TMPDIR/calls"
  rm -f "$CALLS"
  cat > "$TREE/scripts/capture/file.sh" <<EOF
#!/usr/bin/env bash
echo "\$* acted=\$(cat "$DEVDOC/Captures/"*/questions/*.md 2>/dev/null | grep -c '^Acted:')" >> "$CALLS"
[ -z "\${FAKE_FILED:-}" ] || echo "\$FAKE_FILED" > "$DEVDOC/Captures/idea/filed.toml"
exit "\${FAKE_RC:-0}"
EOF
  chmod +x "$TREE/scripts/capture/file.sh"
}
_calls() { if [ -e "$CALLS" ]; then wc -l < "$CALLS" | tr -d ' '; else echo 0; fi; }

@test "file: a ship verdict files once, with no variable exported (#928)" {
  _ran ship
  _file_is 0 result=filed number=7 exit=0 causes=-
  [ "$(_created)" -eq 1 ]
  grep -qx 'issue_num = "7"' "$CAP/filed.toml"
  _next_is filed - filed
  _file_is 5 ''
  [ "$(_created)" -eq 1 ]
}

@test "file: push_mr false holds whatever is exported, and a disk tracker asks no gate (#928)" {
  _ran ship
  _cfg '' "$ORIGIN"
  export DEVAGENT_PERMISSION_PUSH_MR=true
  _file_is 6 result=refused number=- exit=4 causes=-
  [[ "$stderr" == *'push_mr=false'* ]]
  [ "$(_created)" -eq 0 ]
  mkdir -p "$BATS_TEST_TMPDIR/issues"
  _cfg '' "[project.toy.issue_source]"$'\n''backend = "disk"'$'\n'"repo = \"$BATS_TEST_TMPDIR/issues\""
  unset DEVAGENT_ISSUE_BACKEND_DIR
  _file_is 0 result=filed number=1 exit=0 causes=-
}

@test "file: the configured tracker wins over an exported one (#928)" {
  _ran ship
  export DEVAGENT_ISSUE_BACKEND=gitlab DEVAGENT_REPO_ORIGIN=evil/repo DEVAGENT_REPO_FORK=evil/repo
  _file_is 0 result=filed number=7 exit=0 causes=-
  [ "$(grep '^create ' "$STUB_LOG")" = 'create o/r' ]
}

@test "file: a fork project files with --target fork (#928)" {
  local keys n=0
  _fake_file
  for keys in 'fork_first = true' $'fork_only = true\ncode_source.fork = "me/r"'; do
    _cfg "$keys"$'\ndefault_issue_source = "origin"' "$ORIGIN" "$FORK"
    _cap "fork$n"; _ran ship
    rm -f "$CALLS"
    FAKE_RC=3 _file_is 6 result=refused number=- exit=3 causes=-
    [ "$(cat "$CALLS")" = "--slug fork$n --target fork acted=0" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

@test "file: every refusal is one call, never --yes (#928)" {
  local rc n=0
  _fake_file
  _ran ship
  for rc in 3 4 9 10 "$(fg_held)" 1 77; do
    n=$((n + 1))
    rm -f "$CALLS"
    FAKE_RC="$rc" _file_is 6 result=refused number=- "exit=$rc" causes=-
    [ "$(_calls)" -eq 1 ]
    run grep -c -- --yes "$CALLS"
    [ "$output" = 0 ]
  done
  [ "$n" -eq 7 ]
  # An exit 0 that filed nothing, or left no number to read, is not a filing.
  FAKE_RC=0 _file_is 6 result=unknown number=- exit=0 causes=-
  FAKE_FILED='issue_num = ""' FAKE_RC=0 _file_is 6 result=unknown number=- exit=0 causes=-
}

@test "file: a create whose end is not known is unknown, and is never tried again (#928)" {
  _ran ship
  STUB_DIES=1 _file_is 6 result=unknown number=- exit=1 causes=-
  [ -e "$CAP/.pending" ]
  _next_is hold filing-unknown due
  _file_is 5 ''
  [ "$(_created)" -eq 1 ]
}

@test "file: a leak-held refusal names its causes (#928)" {
  _ran ship
  bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" record-denylist --project toy --capture idea
  rm "$FG_LIST"
  _file_is 6 result=refused number=- "exit=$(fg_held)" causes=denylist-missing
}

@test "file: a tracker that is not the account's is held as unowned (#928)" {
  _cfg '' $'[project.toy.issue_source]\nbackend = "github"\nrepo = "stranger/r"' "$OPEN_GATE"
  _ran ship
  _file_is 6 result=refused number=- "exit=$(fg_held)" causes=unowned
  [ "$(_created)" -eq 0 ]
}

@test "file: only the reviewed text of a ship verdict is filed (#928)" {
  local v n=0
  _fake_file
  for v in revise split ship/revise; do
    _cap "not$n"; _ran "$v"
    _file_is 5 ''
    n=$((n + 1))
  done
  [ "$n" -eq 3 ]
  _cap edited; _ran ship; echo 'A new door.' >> "$CAP/draft.md"
  _file_is 5 ''
  [[ "$stderr" == *'not to be filed now'* ]]
  [ "$(_calls)" -eq 0 ]
}

@test "file: the answer is marked before the call, once, and a mark that fails files nothing (#928)" {
  _fake_file
  _ran ship
  _answered go-on r1
  # The copied tree gives up on a taken lock at once, not after 10 s.
  sed -i.bak 's/wait="${2:-10}"/wait=0/' "$TREE/scripts/lib/question-actions.sh"
  ! cmp -s "$TREE/scripts/lib/question-actions.sh" "$PLUGIN_ROOT/scripts/lib/question-actions.sh" || return 1
  echo $$ > "$CAP/questions/.lock"
  run --separate-stderr bash "$CRRF" toy file --capture idea
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_calls)" -eq 0 ]
  rm "$CAP/questions/.lock"
  FAKE_RC=4 _file_is 6 result=refused number=- exit=4 causes=-
  [ "$(cat "$CALLS")" = "--slug idea --target origin acted=1" ]
  # The run that ended between the mark and the call: the next one files.
  CRRF="$PLUGIN_ROOT/scripts/capture/crrf-run.sh"
  _next_is file - due
  _file_is 0 result=filed number=7 exit=0 causes=-
  [ "$(_created)" -eq 1 ]
  [ "$(grep -c '^Acted:' "$CAP/questions/01-crrf.md")" -eq 1 ]
}

@test "the mode reads and makes no ledger of its callers (#928)" {
  _ran revise 1; _ran ship
  _file_is 0 result=filed number=7 exit=0 causes=-
  run bash -c "find '$DEVDOC' -name 'followups.toml' -o -name 'reap*' -o -name '*FU-*'"
  [ -z "$output" ]
  run grep -cE 'followups\.toml|FU-|split\.toml|reap' "$PLUGIN_ROOT/scripts/capture/crrf-run.sh"
  [ "$output" = 0 ]
}

# ---- under a trust policy --------------------------------------------------------

# _policy <line>…: toy files to acme/widgets, in scope of a policy with these
# lines; the account is github:1001, by the gh stub.
_policy() {
  mkdir -p "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/ev"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$BATS_TEST_TMPDIR/bin/gh"
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export GH_STUB_EVENTS_DIR="$BATS_TEST_TMPDIR/ev" GH_STUB_ARGS_LOG="$BATS_TEST_TMPDIR/args"
  export DEVAGENT_ISSUE_BACKEND_DIR="$PLUGIN_ROOT/scripts/issue"
  echo '{"login":"worker","id":1001,"type":"User"}' > "$GH_STUB_EVENTS_DIR/user.json"
  _cfg '' $'[project.toy.issue_source]\nbackend = "github"\nrepo = "acme/widgets"\ndir_prefix = "Issue-"' \
    $'[project.toy.permissions]\ntransition_issue = true\npush_mr = '"$1"
  shift
  trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/acme/widgets"]' "$@"
}
_gh_creates() { if [ -e "$GH_STUB_ARGS_LOG" ]; then grep -c 'issue create' "$GH_STUB_ARGS_LOG" || true; else echo 0; fi; }

@test "file: under a policy its file gate decides, not push_mr (#928)" {
  local worker='worker_identities = ["github:1001"]'
  _ran ship
  _policy true "$worker" 'file = false'
  _file_is 6 result=refused number=- exit=4 causes=-
  [ "$(_gh_creates)" -eq 0 ]
  _policy false "$worker" 'file = true'
  run --separate-stderr bash "$CRRF" toy file --capture idea
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "${lines[0]}" = result=filed ]
  [ "$(_gh_creates)" -eq 1 ]
}

@test "a trust check that refuses the filing refuses the question too, and nothing is written (#928)" {
  local rc before
  _ran ship
  _opts
  _policy true 'worker_identities = ["github:2002"]' 'trusted_approvers = ["github:1001"]'
  _status; before="$(_snap)$output"
  for rc in 9 10; do
    # 10: the account lookup gets no answer at all.
    [ "$rc" -eq 9 ] || printf '#!/usr/bin/env bash\nexit 1\n' > "$BATS_TEST_TMPDIR/bin/gh"
    run --separate-stderr bash "$CRRF" toy file --capture idea
    [ "$status" -eq "$rc" ] || { echo "file rc=$status, want $rc: $stderr" >&2; return 1; }
    [ -z "$output" ]
    DEVAGENT_UNATTENDED=1 run --separate-stderr "$PLUGIN_ROOT/scripts/hold.sh" toy --capture idea --step crrf \
      --run r1 --reason 'follow-up held: file-refused' --question-file "$BATS_TEST_TMPDIR/q.md"
    [ "$status" -eq "$rc" ] || { echo "hold rc=$status, want $rc: $stderr" >&2; return 1; }
    _status
    [ "$(_snap)$output" = "$before" ]
  done
  [ "$(_gh_creates)" -eq 0 ]
}
