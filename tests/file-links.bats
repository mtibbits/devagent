#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/file-links.bats — #1105: scripts/capture/file.sh reads the Dependencies block
# of draft.md before the permission gate. A block it cannot file stops the filing,
# exit 3, with nothing created and nothing left behind; a draft with no block files
# with one warning. #1390: a good block's same-repo blockers become native links and
# the rest is filed as text. What the reader accepts, refuses and renders is
# tests/deps-block.bats; the real disk backend is in tests/disk-callers.bats.
# shellcheck disable=SC2154  # $stderr is set by run --separate-stderr

bats_require_minimum_version 1.5.0
load 'lib/bats-helpers'
load 'lib/file-gate-fixture'

setup() {
  setup_tmp_devagent_home
  fg_setup
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/fl"
  CAP="$DEVDOC/Captures/idea"
  mkdir -p "$CAP" "$BATS_TEST_TMPDIR/fl-src"
  printf '%s\n' '[project.fl]' "source_dir = \"$BATS_TEST_TMPDIR/fl-src\"" "devdoc_dir = \"$DEVDOC\"" '' \
    '[project.fl.issue_source]' 'backend = "github"' 'repo = "o/r"' > "$DA_HOME/config.toml"
  fg_config

  # The tracker: each call is one line in STUB_LOG, and the body of a create is kept.
  # The account's permission is STUB_PERM (WRITE; "fail" fails the read); the link to
  # <N> succeeds unless LINKS/<N> holds an exit code, or "kill", which kills file.sh.
  STUB_DIR="$BATS_TEST_TMPDIR/issue"
  STUB_LOG="$BATS_TEST_TMPDIR/backend.log"
  BODY="$BATS_TEST_TMPDIR/body.md"
  LINKS="$BATS_TEST_TMPDIR/links"
  mkdir -p "$STUB_DIR" "$LINKS"
  cat > "$STUB_DIR/github.sh" <<EOF
#!/usr/bin/env bash
line=""; for a in "\$@"; do line+="[\$a] "; done
printf '%s\n' "\${line% }" >> "$STUB_LOG"
case "\$1" in
  create) cp "\$4" "$BODY"; echo "\${STUB_ID:-7}" ;;
  viewer-permission)
    [ "\${STUB_PERM-WRITE}" != fail ] || { echo 'stub: HTTP 502' >&2; exit 1; }
    printf '%s\n' "\${STUB_PERM-WRITE}" ;;
  link-blocked-by)
    [ -e "$LINKS/\$4" ] || exit 0
    rc="\$(cat "$LINKS/\$4")"
    [ "\$rc" != kill ] || { kill -9 "\$PPID"; exit 0; }
    echo "stub: link \$4 exits \$rc" >&2
    exit "\$rc" ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "$STUB_DIR/github.sh"
  export DEVAGENT_DEVDOC_DIR="$DEVDOC" DEVAGENT_ISSUE_BACKEND_DIR="$STUB_DIR" DEVAGENT_PERMISSION_PUSH_MR=true
  unset DEVAGENT_ISSUE_BACKEND DEVAGENT_REPO_ORIGIN DEVAGENT_REPO_FORK DEVAGENT_PROJECT
  TAIL='file.sh: capture idea was not filed: correct the ## Dependencies block in draft.md, then run /devagent:redissue idea'
  WARN='file.sh: warning: draft.md has no ## Dependencies block, so the issue will state no dependencies'
}

teardown() { teardown_tmp_devagent_home; }

# _draft [<line>...]: a draft with these lines; a block's first line is 4.
_draft() {
  printf '%s\n' "${H1:-# A captured idea}" '' "$@" '' '## Source' 'A chat.' > "$CAP/draft.md"
}

# _reviewed: the draft is reviewed as it stands, which the leak gate asks for.
_reviewed() {
  cp "$CAP/draft.md" "$BATS_TEST_TMPDIR/before.md"
  fg_stamp idea "$DEVDOC"
}

_file() { run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --slug idea --target origin "$@"; }

# _stopped <stderr>: exit 3 with exactly this on stderr; nothing sent, nothing left.
_stopped() {
  [ "$status" -eq 3 ] || { echo "status $status: $output$stderr"; return 1; }
  [ -z "$output" ]
  [ "$stderr" = "$1" ] || { printf 'got:\n%s\nwant:\n%s\n' "$stderr" "$1"; return 1; }
  [ ! -e "$STUB_LOG" ] || { cat "$STUB_LOG"; return 1; }
  [ ! -e "$CAP/.pending" ]
  [ ! -e "$CAP/gate.log" ]
  fg_clean "$CAP"
}

# _filed: exit 0, one create of draft.md itself, whose body is the draft's bytes.
_filed() {
  [ "$status" -eq 0 ] || { echo "status $status: $stderr"; return 1; }
  [ "$output" = "https://github.com/o/r/issues/7" ]
  [ "$(cat "$STUB_LOG")" = "[create] [o/r] [${1:-A captured idea}] [$CAP/draft.md]" ]
  cmp "$BODY" "$BATS_TEST_TMPDIR/before.md"
  cmp "$CAP/draft.md" "$BATS_TEST_TMPDIR/before.md"
  [ -f "$CAP/filed.toml" ]
}

@test "a refused block files nothing" {
  local gate n=0 forms='(#N, owner/repo#N, an issue URL, a Jira key or disk:<N>)'
  local capture='a capture: reference cannot be filed yet; name the sibling in prose, or its issue once it is filed'
  # At a closed permission gate too: the refusal comes first, and no plan is printed.
  for gate in true false; do
    export DEVAGENT_PERMISSION_PUSH_MR="$gate"
    _draft '## Dependencies' 'Blocked by: <none, or a list: #12, owner/repo#12, an issue URL, a Jira key, disk:12>'
    _file
    _stopped "deps-block: line 4: Blocked by: still holds the template's placeholder; write none or a list of references
$TAIL"

    # A private name in a bad entry is not printed: the leak gate has not run yet.
    _draft '## Dependencies' "Blocked by: #5, $FG_SENTINEL"
    _file
    _stopped "deps-block: line 4: Blocked by: entry 2 is not a reference $forms
$TAIL"

    _draft '## Dependencies' '- Depends on #980 and #981.'
    _file
    _stopped "deps-block: line 4: a bullet list is not read; put the entries on the Blocked by: line, separated by commas
$TAIL"

    _draft '## Dependencies' 'Blocked by: #5, capture:a-sibling'
    _file
    _stopped "file.sh: draft.md line 4: $capture
$TAIL"

    _draft '## Dependencies' 'Blocked by: none' 'Not blocking: capture:a-sibling (it reads the block)'
    _file
    _stopped "file.sh: draft.md line 5: $capture
$TAIL"
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
  [ ! -e "$CAP/filed.toml" ]

  # Control: the same capture files once its block is good.
  export DEVAGENT_PERMISSION_PUSH_MR=true
  _draft '## Dependencies' 'Blocked by: none'
  _reviewed
  _file
  _filed
}

@test "--yes and --refile do not pass a refused block" {
  _draft '## Dependencies' 'Blocked by: soon'
  export DEVAGENT_PERMISSION_PUSH_MR=false
  _file --yes
  [ "$status" -eq 3 ]
  [ ! -e "$STUB_LOG" ]
  [ ! -e "$CAP/filed.toml" ]

  printf 'issue_num = "3"\n' > "$CAP/filed.toml"
  _file --yes --refile
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"$TAIL" ]]
  [ ! -e "$STUB_LOG" ]
  [ "$(cat "$CAP/filed.toml")" = 'issue_num = "3"' ]
}

# _go <block line>...: draft these lines, review them and file.
_go() {
  rm -f "$STUB_LOG" "$BODY" "$CAP/filed.toml"
  _draft "$@"
  _reviewed
  _file
}

# _ok: filed, with the URL alone on stdout and the draft as it was.
_ok() {
  [ "$status" -eq 0 ] || { echo "status $status: $stderr"; return 1; }
  [ "$output" = "${1:-https://github.com/o/r/issues/7}" ] || { echo "stdout: $output"; return 1; }
  cmp "$CAP/draft.md" "$BATS_TEST_TMPDIR/before.md"
  [ ! -e "$CAP/.pending" ]
}

# _body [<line>...]: the filed body is the draft with its block in these words.
_body() {
  [ "$#" -eq 0 ] || set -- "$@" ''
  printf '%s\n' '# A captured idea' '' "$@" '## Source' 'A chat.' | diff - "$BODY"
}

# _log <line>...: the backend calls, in order; the body file's path reads BODY.
_log() {
  printf '%s\n' "$@" | diff - <(sed -E 's/^(\[create\] .*) \[[^]]*\]$/\1 [BODY]/' "$STUB_LOG")
}

# _states <line>...: the [blocked_by] table of filed.toml.
_states() { printf '%s\n' "$@" | diff - <(sed '1,/^\[blocked_by\]$/d' "$CAP/filed.toml"); }

# _lines <line>...: stderr, without the leak gate's own lines.
_lines() { printf '%s\n' "$@" | diff - <(grep -v '^post-gate: ' <<<"$stderr"); }

# _shim <words> [<stderr line>]: a python3 that fails when its arguments hold <words>.
_shim() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '%s\n' '#!/usr/bin/env bash' "case \"\$*\" in *'$1'*) [ -z '${2:-}' ] || echo '${2:-}' >&2; exit 1 ;; esac" \
    "exec \"$(command -v python3)\" \"\$@\"" > "$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
}

READ1='[viewer-permission] [o/r]'
CREATE='[create] [o/r] [A captured idea] [BODY]'
HAND='add this line to the issue by hand: Blocked by:'
RETRY='retry with /devagent:file --links-only idea; if it fails the same way again, the cause will not pass by itself: fix it, or'

@test "a valid block is filed as text and links" {
  _draft '## Dependencies' 'Blocked by: #12, owner/repo#13,' '  https://github.com/x/y/issues/14, PROJ-15, disk:16' \
    'Not blocking: #17 (shares the parser, either order works), PROJ-18 (background)'
  _reviewed
  _file
  _ok
  _body '## Dependencies' \
    'Blocked by (not linked): owner/repo#13, https://github.com/x/y/issues/14, PROJ-15, disk:16' '' \
    '## Related' 'Not blocking: #17 (shares the parser, either order works), PROJ-18 (background)'
  _log "$READ1" "$CREATE" '[link-blocked-by] [o/r] [7] [12]'
  [[ "$stderr" != *Dependencies* ]]
  [[ "$stderr" != *deps-block* ]]
}

@test "none is filed as written, with no warning" {
  _draft '## Dependencies' 'Blocked by: none'
  _reviewed
  _file
  _filed
  [[ "$stderr" != *Dependencies* ]]
}

@test "no block files with one warning" {
  _draft 'It waits for nothing it names.'
  _reviewed
  _file
  _filed
  [ "$(grep -cxF "$WARN" <<<"$stderr")" -eq 1 ]

  rm "$STUB_LOG" "$CAP/filed.toml"
  H1='# Epic: A big idea' _draft 'Its children state theirs.'
  _reviewed
  _file
  _filed 'Epic: A big idea'
  [ "$(grep -cxF "$WARN" <<<"$stderr")" -eq 1 ]
}

@test "one issue in two spellings is refused for the target's repo" {
  _draft '## Dependencies' 'Blocked by: #5, O/R#5'
  _file
  _stopped "deps-block: line 4: Blocked by: entry 2 repeats entry 1
$TAIL"
}

@test "a reader that cannot run files nothing" {
  _draft '## Dependencies' 'Blocked by: none'
  _shim deps-block.py "Traceback $FG_SENTINEL"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" _file
  _stopped 'file.sh: cannot check the ## Dependencies block (deps-block.py exit 1); nothing was filed'
  [ ! -e "$CAP/filed.toml" ]
}

# ---------------------------------------------------------------- native links (#1390)

@test "links: a same-repo blocker is linked and the cross-repo one stays as text" {
  _go '## Dependencies' 'Blocked by: #1042, mtibbits/gantry#83'
  _ok
  _body '## Dependencies' 'Blocked by (not linked): mtibbits/gantry#83'
  _log "$READ1" "$CREATE" '[link-blocked-by] [o/r] [7] [1042]'
  _states '"1042" = "linked"'
  _lines 'file.sh: link #1042: linked'
}

@test "links: READ, an unknown word, no word and a failed lookup keep every entry as text" {
  local word n=0 said
  for word in READ NONE '' fail 'WRITE X'; do
    n=$((n + 1))
    STUB_PERM="$word" _go '## Dependencies' 'Blocked by: #1042, x/y#83'
    _ok
    _body '## Dependencies' 'Blocked by (not linked): #1042, x/y#83'
    _log "$READ1" "$CREATE"
    case "$word" in
      READ | NONE) said="is $word" ;;
      *) said='could not be read' ;;
    esac
    [ "$(tail -n 1 <<<"$stderr")" = "file.sh: links: the account's permission on o/r $said, so every dependency stays as text" ] \
      || { echo "leg $n: $stderr"; return 1; }
    run grep -c blocked_by "$CAP/filed.toml"
    [ "$output" = 0 ]
  done
  for word in TRIAGE WRITE MAINTAIN ADMIN; do
    n=$((n + 1))
    STUB_PERM="$word" _go '## Dependencies' 'Blocked by: #1042, x/y#83'
    _ok
    _states '"1042" = "linked"'
  done
  [ "$n" -eq 9 ]
}

@test "links: no read when no entry could use it" {
  _go '## Dependencies' 'Blocked by: none'
  _filed
  _go '## Dependencies' 'Blocked by: x/y#83, PROJ-4' 'Not blocking: #9 (background)'
  _ok
  _body '## Dependencies' 'Blocked by (not linked): x/y#83, PROJ-4' '' '## Related' 'Not blocking: #9 (background)'
  _log "$CREATE"
}

@test "links: gitlab, jira and a custom backend keep every entry as text" {
  local b n=0 repo id url
  while read -r b repo id url; do
    n=$((n + 1))
    cp "$STUB_DIR/github.sh" "$STUB_DIR/$b.sh"
    export DEVAGENT_ISSUE_BACKEND="$b" DEVAGENT_REPO_ORIGIN="$repo" STUB_ID="$id"
    rm -f "$STUB_LOG" "$CAP/filed.toml"
    _draft '## Dependencies' 'Blocked by: #1042, x/y#83'
    _reviewed
    _file --yes   # no auto_post_owners entry can list a custom tracker
    _ok "$url"
    _body '## Dependencies' 'Blocked by (not linked): #1042, x/y#83'
    [ "$(cut -d' ' -f1 "$STUB_LOG" | grep -vx '\[repo-owner\]\|\[whoami\]')" = '[create]' ] || { cat "$STUB_LOG"; return 1; }
    run grep -c blocked_by "$CAP/filed.toml"
    [ "$output" = 0 ]
  done <<'LEGS'
gitlab grp/r 7 https://gitlab.com/grp/r/-/issues/7
jira ABC ABC-7 https://jira.example/browse/ABC-7
acme t/x 7 https://github.com/t/x/issues/7
LEGS
  [ "$n" -eq 3 ]
}

@test "links: Not blocking moves under Related and draft.md is unchanged" {
  local path
  _go '## Dependencies' 'Blocked by: #1042' 'Not blocking: #9 (background)' '' '## Related' 'See the chat.'
  _ok
  _body '## Related' 'See the chat.' '' 'Not blocking: #9 (background)'
  path="$(sed -nE 's/^\[create\] .* \[([^]]*)\]$/\1/p' "$STUB_LOG")"
  [ -n "$path" ]
  [ "$path" != "$CAP/draft.md" ]
  [ ! -e "$path" ]
}

@test "links: a hostile repo part never reaches the backend" {
  _go '## Dependencies' 'Blocked by: ../..#5, -x/y#6, #1042'
  _ok
  _body '## Dependencies' 'Blocked by (not linked): ../..#5, -x/y#6'
  _log "$READ1" "$CREATE" '[link-blocked-by] [o/r] [7] [1042]'
}

@test "links: a failed write leaves the issue filed" {
  echo 1 > "$LINKS/1042"
  _go '## Dependencies' 'Blocked by: #1042, #1050'
  _ok
  _body
  _log "$READ1" "$CREATE" '[link-blocked-by] [o/r] [7] [1042]' '[link-blocked-by] [o/r] [7] [1050]'
  _states '"1042" = "failed (exit 1)"' '"1050" = "linked"'
  grep -qxF "file.sh: link #1042: failed (exit 1); $RETRY $HAND #1042" <<<"$stderr" || { echo "$stderr"; return 1; }
  grep -qxF 'file.sh: link #1050: linked' <<<"$stderr"
  grep -qxF 'stub: link 1042 exits 1' <<<"$stderr"
}

@test "links: denied and unsupported are refused" {
  echo 3 > "$LINKS/11"; echo 2 > "$LINKS/12"; echo 78 > "$LINKS/13"
  _go '## Dependencies' 'Blocked by: #11, #12, #13'
  _ok
  _states '"11" = "refused (permission denied)"' '"12" = "refused (unsupported)"' '"13" = "refused (unsupported)"'
  grep -qxF "file.sh: link #11: refused (permission denied); $HAND #11" <<<"$stderr" || { echo "$stderr"; return 1; }
  grep -qxF "file.sh: link #12: refused (unsupported); $HAND #12" <<<"$stderr"
  grep -qxF "file.sh: link #13: refused (unsupported); $HAND #13" <<<"$stderr"
}

@test "links: a kill at the first link leaves every link pending" {
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"
  mkdir -p "$TMPDIR"
  echo kill > "$LINKS/1042"
  _go '## Dependencies' 'Blocked by: #1042, #1050'
  [ "$status" -eq 137 ] || { echo "$status $stderr"; return 1; }
  [ "$output" = "https://github.com/o/r/issues/7" ]
  _states '"1042" = "pending"' '"1050" = "pending"'
  [ ! -e "$CAP/.pending" ]

  rm "$LINKS/1042"; echo kill > "$LINKS/1050"
  _go '## Dependencies' 'Blocked by: #1042, #1050'
  [ "$status" -eq 137 ]
  _states '"1042" = "linked"' '"1050" = "pending"'
  run find "$TMPDIR" -name 'devagent-body.*'
  [ -z "$output" ] || { echo "$output"; return 1; }
}

@test "links: a state that cannot be saved is reported" {
  _shim 'deps-block.py links set'
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" _go '## Dependencies' 'Blocked by: #1042'
  _ok
  _states '"1042" = "pending"'
  _lines 'file.sh: link #1042: linked, but filed.toml was not updated; check that it can be written, then run /devagent:file --links-only idea'
}

@test "links: with no linkable entry filed.toml is as before" {
  _go '## Dependencies' 'Blocked by: x/y#83'
  _ok
  printf '%s\n' '# Written by scripts/capture/file.sh' 'issue_num = "7"' 'url = "https://github.com/o/r/issues/7"' \
    'repo = "o/r"' 'target = "origin"' 'backend = "github"' 'filed_at = "T"' \
    | diff - <(sed 's/^filed_at = ".*"$/filed_at = "T"/' "$CAP/filed.toml")
}

@test "links: a refile replaces the old states" {
  echo 1 > "$LINKS/1042"
  _go '## Dependencies' 'Blocked by: #1042'
  _states '"1042" = "failed (exit 1)"'
  _draft '## Dependencies' 'Blocked by: #1050'
  _reviewed
  _file --refile
  _ok
  _states '"1050" = "linked"'
}

@test "links: a render that fails files nothing" {
  _shim 'deps-block.py render'
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" _go '## Dependencies' 'Blocked by: #1042'
  [ "$status" -eq 3 ] || { echo "$status $stderr"; return 1; }
  [ -z "$output" ]
  _lines 'file.sh: cannot write the issue body (deps-block.py exit 1); nothing was filed'
  _log "$READ1"
  [ ! -e "$CAP/.pending" ]
  [ ! -e "$CAP/filed.toml" ]
}

@test "links: a draft that changes after the check is refused with the reason" {
  # The render is the second read; a python3 that spoils the block just before it.
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '%s\n' '#!/usr/bin/env bash' \
    "case \"\$*\" in *'deps-block.py render'*) sed -i 's/^Blocked by: .*/Blocked by: soon/' '$CAP/draft.md' ;; esac" \
    "exec \"$(command -v python3)\" \"\$@\"" > "$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" _go '## Dependencies' 'Blocked by: #1042'
  [ "$status" -eq 3 ] || { echo "$status $stderr"; return 1; }
  _lines 'file.sh: cannot write the issue body (line 4: Blocked by: entry 1 is not a reference (#N, owner/repo#N, an issue URL, a Jira key or disk:<N>); when nothing blocks this issue, write none); nothing was filed'
  _log "$READ1"
  [ ! -e "$CAP/filed.toml" ]
}

@test "links: the plugin's own github.sh links through gh" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$BATS_TEST_TMPDIR/bin/gh"
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  export DEVAGENT_ISSUE_BACKEND_DIR="$PLUGIN_ROOT/scripts/issue" GH_STUB_ARGV_LOG="$BATS_TEST_TMPDIR/argv" \
    GH_STUB_VIEWER_PERMISSION=TRIAGE GH_STUB_CREATE_URL=https://github.com/o/r/issues/7 GH_STUB_CREATE_BODY="$BODY"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" _go '## Dependencies' 'Blocked by: #1042, x/y#83'
  _ok
  _body '## Dependencies' 'Blocked by (not linked): x/y#83'
  _states '"1042" = "linked"'
  printf '%s\n' '[repo] [view] [github.com/o/r] [--json] [viewerPermission] GH_HOST=<unset>' \
    '[issue] [edit] [7] [--repo] [github.com/o/r] [--add-blocked-by] [1042] GH_HOST=<unset>' | diff - "$GH_STUB_ARGV_LOG"
}

@test "links: the devDoc commit holds the final states" {
  printf '%s\n' '' '[project.fl.permissions]' 'commit_devdoc = true' >> "$DA_HOME/config.toml"
  git -C "$DEVDOC" init -q
  git -C "$DEVDOC" config user.name t
  git -C "$DEVDOC" config user.email t@example.com
  : > "$CAP/.filed.toml.tmp"
  _go '## Dependencies' 'Blocked by: #1042'
  _ok
  git -C "$DEVDOC" show HEAD:Captures/idea/filed.toml | grep -qx '"1042" = "linked"' || { echo "$stderr"; return 1; }
  printf 'Captures/idea/%s\n' draft.md filed.toml gate.log redteam.md \
    | diff - <(git -C "$DEVDOC" show --format= --name-only HEAD | sort)
}

@test "links: the exit-4 plan names the links" {
  export DEVAGENT_PERMISSION_PUSH_MR=false
  _go '## Dependencies' 'Blocked by: #1042, x/y#83, #1050'
  [ "$status" -eq 4 ] || { echo "$status $stderr"; return 1; }
  grep -qxF '  links:   #1042, #1050 (blocked-by, if the account may write them)' <<<"$stderr" || { echo "$stderr"; return 1; }
  [ ! -e "$STUB_LOG" ]
  _go '## Dependencies' 'Blocked by: x/y#83'
  [ "$status" -eq 4 ]
  [[ "$stderr" != *links:* ]]
}

# ---------------------------------------------------------------- --links-only (#1390)

_retry() { run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --links-only --slug idea "$@"; }

# _record <link line>...: the filed.toml of a filed capture, with these links.
_record() {
  printf '%s\n' '# Written by scripts/capture/file.sh' 'issue_num = "7"' 'url = "https://github.com/o/r/issues/7"' \
    "repo = \"${REC_REPO:-o/r}\"" 'target = "origin"' "backend = \"${REC_BACKEND:-github}\"" 'filed_at = "2026-12-29T00:00:00Z"' \
    '' '[blocked_by]' "$@" > "$CAP/filed.toml"
}

# _said <status> <stderr>: this exit and exactly this on stderr, nothing on stdout.
_said() {
  [ "$status" -eq "$1" ] || { echo "status $status: $output$stderr"; return 1; }
  [ -z "$output" ] || { echo "stdout: $output"; return 1; }
  [ "$stderr" = "$2" ] || { printf 'got:\n%s\nwant:\n%s\n' "$stderr" "$2"; return 1; }
}

LINK7='[link-blocked-by] [o/r] [7]'

@test "links-only: writes pending and failed, never refused or linked" {
  _record '"11" = "pending"' '"12" = "failed (exit 1)"' '"13" = "refused (permission denied)"' \
    '"14" = "refused (unsupported)"' '"15" = "linked"'
  DEVAGENT_ISSUE_BACKEND=gitlab DEVAGENT_REPO_ORIGIN=evil/r _retry   # the record says where
  _said 0 $'file.sh: link #11: linked\nfile.sh: link #12: linked'
  _log "$LINK7 [11]" "$LINK7 [12]"
  _states '"11" = "linked"' '"12" = "linked"' '"13" = "refused (permission denied)"' \
    '"14" = "refused (unsupported)"' '"15" = "linked"'
}

@test "links-only: finishes what the kill left" {
  echo kill > "$LINKS/1050"
  _go '## Dependencies' 'Blocked by: #1042, #1050'
  [ "$status" -eq 137 ]
  rm "$LINKS/1050" "$STUB_LOG"
  _retry
  _said 0 'file.sh: link #1050: linked'
  _log "$LINK7 [1050]"
  _states '"1042" = "linked"' '"1050" = "linked"'
}

@test "a filed capture with open links names them and the retry, not --refile" {
  local filed="already filed: $CAP/filed.toml" plain
  plain="$filed (use --refile to re-file)"
  echo kill > "$LINKS/1042"
  _go '## Dependencies' 'Blocked by: #1042, #1050'
  [ "$status" -eq 137 ]
  rm "$LINKS/1042" "$STUB_LOG"
  _file
  _said 3 "$filed, but its links to #1042, #1050 are not written; write them with /devagent:file --links-only idea (--refile would file a second issue)"
  _record '"11" = "failed (exit 1)"' '"12" = "linked"' '"13" = "refused (unsupported)"'
  _file
  _said 3 "$filed, but its links to #11 are not written; write them with /devagent:file --links-only idea (--refile would file a second issue)"
  # Nothing left to write, or a record that cannot be read: as before.
  _record '"12" = "linked"' '"13" = "refused (unsupported)"'
  _file
  _said 3 "$plain"
  _record '"11" = "pending'
  _file
  _said 3 "$plain"
  [ ! -e "$STUB_LOG" ]
}

@test "links-only: refuses without filed.toml, and with .pending alone" {
  _draft '## Dependencies' 'Blocked by: #1042'
  _retry
  _said 3 'file.sh: capture idea has no filed.toml, so it has no links to retry; file it first'
  : > "$CAP/.pending"
  _retry
  _said 3 'file.sh: capture idea has a .pending marker and no filed.toml: the last filing did not finish; check the tracker, then file it with --refile'
  [ ! -e "$STUB_LOG" ]
}

@test "links-only: a damaged filed.toml exits 3" {
  local after='repair or restore it, or add the links to the issue by hand'
  _record '"1042" = "pending'
  _retry
  _said 3 "file.sh: capture idea: filed.toml cannot be read (it is not TOML): $after"
  REC_REPO=--x _record '"1042" = "pending"'
  _retry
  _said 3 "file.sh: capture idea: filed.toml cannot be read (its repo is missing or malformed): $after"
  _record '"1042" = "pending"'
  _shim 'deps-block.py links list'
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" _retry
  _said 3 "file.sh: capture idea: filed.toml cannot be read (deps-block.py exit 1): $after"
  [ ! -e "$STUB_LOG" ]
}

@test "links-only: .pending beside filed.toml warns and retries" {
  local warn='file.sh: capture idea also has a .pending marker: the last filing may not have finished; retrying the links of github:o/r#7, the one filed.toml records'
  # A kill after filed.toml is written and before the marker is cleared.
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *.pending*) kill -9 "$PPID"; exit ;; esac' \
    "exec \"$(command -v rm)\" \"\$@\"" > "$BATS_TEST_TMPDIR/bin/rm"
  chmod +x "$BATS_TEST_TMPDIR/bin/rm"
  _draft '## Dependencies' 'Blocked by: #1042'
  _reviewed
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" _file
  [ "$status" -eq 137 ] || { echo "$status $stderr"; return 1; }
  [ -e "$CAP/.pending" ]
  _states '"1042" = "pending"'
  _retry
  _said 0 "$warn"$'\nfile.sh: link #1042: linked'

  # A refile that died: the old issue is the one on record.
  rm "$CAP/.pending"
  echo 1 > "$LINKS/1042"
  _go '## Dependencies' 'Blocked by: #1042'
  STUB_ID=a/b _file --refile
  [ "$status" -eq 3 ]
  [ -e "$CAP/.pending" ]
  rm "$LINKS/1042"
  _retry
  _said 0 "$warn"$'\nfile.sh: link #1042: linked'
}

@test "links-only: an entry that fails again exits 3" {
  _record '"11" = "failed (exit 1)"' '"12" = "pending"' '"13" = "pending"'
  echo 1 > "$LINKS/11"; echo 3 > "$LINKS/12"
  _retry
  [ "$status" -eq 3 ] || { echo "$status $stderr"; return 1; }
  [ -z "$output" ]
  _states '"11" = "failed (exit 1)"' '"12" = "refused (permission denied)"' '"13" = "linked"'
  # A refused link is final, so it is not left open.
  rm "$LINKS/11"
  _retry
  _said 0 'file.sh: link #11: linked'
}

@test "links-only: a closed gate exits 4 and --yes opens it" {
  export DEVAGENT_PERMISSION_PUSH_MR=false
  _record '"11" = "pending"' '"12" = "failed (exit 1)"' '"13" = "linked"'
  cp "$CAP/filed.toml" "$BATS_TEST_TMPDIR/before"
  _retry
  [ "$status" -eq 4 ] || { echo "$status $stderr"; return 1; }
  [ -z "$output" ]
  [ "$(sed -n '1,7p' <<<"$stderr")" = 'Permission gate: push_mr=false

Plan:
  backend: github
  repo:    o/r
  issue:   #7
  links:   #11, #12 (blocked-by)' ] || { echo "$stderr"; return 1; }
  [ ! -e "$STUB_LOG" ]
  cmp "$CAP/filed.toml" "$BATS_TEST_TMPDIR/before"
  _retry --yes
  _said 0 $'file.sh: link #11: linked\nfile.sh: link #12: linked'
}

@test "links-only: --target and --refile are usage errors" {
  _record '"11" = "pending"'
  _retry --target origin
  _said 2 '--links-only takes no --target and no --refile'
  _retry --refile
  _said 2 '--links-only takes no --target and no --refile'
  run --separate-stderr "$PLUGIN_ROOT/scripts/capture/file.sh" --links-only
  _said 2 '--slug required'
  [ ! -e "$STUB_LOG" ]
}

@test "links-only: never reads draft.md" {
  _record '"11" = "pending"'
  printf 'no title, and never reviewed\n\n## Dependencies\nBlocked by: <none, or a list\n' > "$CAP/draft.md"
  _retry
  _said 0 'file.sh: link #11: linked'
  _record '"11" = "pending"'
  rm "$CAP/draft.md"
  _retry
  _said 0 'file.sh: link #11: linked'
  [ ! -e "$CAP/gate.log" ]
}

@test "links-only: with nothing to retry it exits 0 at a closed gate" {
  export DEVAGENT_PERMISSION_PUSH_MR=false
  local none='file.sh: no link of capture idea is left to retry'
  _record '"11" = "linked"' '"12" = "refused (unsupported)"'
  _retry
  _said 0 "$none"
  # a capture filed without links has no table at all
  printf '%s\n' 'issue_num = "7"' 'repo = "o/r"' 'target = "origin"' 'backend = "github"' > "$CAP/filed.toml"
  _retry
  _said 0 "$none"
  [ ! -e "$STUB_LOG" ]
}

@test "links-only: the devDoc commit holds the final states" {
  printf '%s\n' '' '[project.fl.permissions]' 'commit_devdoc = true' >> "$DA_HOME/config.toml"
  git -C "$DEVDOC" init -q
  _record '"11" = "pending"'
  _retry
  _said 0 'file.sh: link #11: linked'
  [ "$(git -C "$DEVDOC" log -1 --format=%s)" = 'devdoc: links of idea (o/r#7)' ]
  git -C "$DEVDOC" show HEAD:Captures/idea/filed.toml | grep -qx '"11" = "linked"'
}

@test "links-only: disk takes its folder from config and asks no gate" {
  local folder="$BATS_TEST_TMPDIR/FOLDER-MARK"
  mkdir -p "$folder"
  printf '# An issue\n\nText.\n' > "$folder/7.md"
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.fl.issue_source.backend '"disk"'
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.fl.issue_source.repo "\"$folder\""
  REC_BACKEND=disk REC_REPO=disk _record '"1042" = "failed (exit 1)"'
  cp "$CAP/filed.toml" "$BATS_TEST_TMPDIR/before"
  export DEVAGENT_PERMISSION_PUSH_MR=false DEVAGENT_REPO_ORIGIN="$BATS_TEST_TMPDIR/elsewhere"

  # A disk.sh in another backends dir may send it anywhere, so it is gated.
  cp "$STUB_DIR/github.sh" "$STUB_DIR/disk.sh"
  _retry
  [ "$status" -eq 4 ] || { echo "$status $stderr"; return 1; }
  grep -qx '  repo:    disk' <<<"$stderr"
  [[ "$stderr" != *FOLDER-MARK* ]]
  [ ! -e "$STUB_LOG" ]

  unset DEVAGENT_ISSUE_BACKEND_DIR
  _retry
  _said 0 'file.sh: link #1042: linked'
  grep -qx 'blocked_by: 1042' "$folder/7.md"
  _states '"1042" = "linked"'

  # The recorded target names the section; this project has no fork.
  sed 's/^target = .*/target = "fork"/' "$BATS_TEST_TMPDIR/before" > "$CAP/filed.toml"
  _retry
  _said 3 'file.sh: capture idea was filed on disk, and [project.fl.issue_source_fork] names no disk folder; no link was written'

  # No project owns the devDoc: that is the cause to name.
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.fl.devdoc_dir '"/nowhere"'
  _retry
  _said 3 "file.sh: capture idea was filed on disk, and no single project in config.toml owns its devDoc, so the folder is not known; no link was written"
}

# ---------------------------------------------------------------- the contract docs (#1390)

@test "docs: spec 9.1 and file.md name the link verbs, exits and states" {
  local spec doc verbs exits want n=0
  spec="$PLUGIN_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md"
  verbs="$(sed -n '/^### 9\.1 Issue backend contract/,/^### 9\.2 /p' "$spec")"
  exits="$(sed -n '/^\*\*The link verbs (#1390)\.\*\*/,/^\*\*The disk backend (#1009)\.\*\*/p' <<<"$verbs")"
  doc="$(tr '\n' ' ' < "$PLUGIN_ROOT/commands/file.md" | tr -s ' ')"
  [ -n "$exits" ]
  grep -qE '^link-blocked-by +<repo> <num> <blocker> ' <<<"$verbs"
  grep -qE '^viewer-permission <repo> ' <<<"$verbs"
  for want in '| 0 | linked, or already linked |' '| 2 | unsupported' '| 3 | permission denied |' '| other |'; do
    n=$((n + 1))
    grep -qF "$want" <<<"$exits" || { echo "spec 9.1: $want"; return 1; }
  done
  for want in '`pending`' '`linked`' '`failed (exit <n>)`' '`refused (permission denied)`' '`refused (unsupported)`' \
    '`file.sh: link' '--links-only --slug <slug>' '`0` every link is written' '· `2` usage ·' '`3` no `filed.toml`' \
    '`4` the gate is closed' '`9` any trust policy'; do
    n=$((n + 1))
    [[ "$doc" == *"$want"* ]] || { echo "file.md: $want"; return 1; }
  done
  [ "$n" -eq 16 ]

  # README: the two rows of the contract, and what filing does with a dependency.
  local readme="$PLUGIN_ROOT/README.md" filing
  grep -qE '^\| `link-blocked-by` +\| `<repo> <num> <blocker>`' "$readme"
  grep -qE '^\| `viewer-permission` +\| `<repo>`' "$readme"
  filing="$(sed -n '/^### Filing a capture/,/^## Trust policy/p' "$readme" | tr '\n' ' ' | tr -s ' ')"
  for want in 'native blocked-by link' '`Blocked by (not linked):`' '`/devagent:file --links-only <slug>`'; do
    [[ "$filing" == *"$want"* ]] || { echo "README: $want"; return 1; }
  done
}
