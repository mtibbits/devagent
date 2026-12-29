#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/file-links.bats — #1105: scripts/capture/file.sh reads the Dependencies block
# of draft.md before the permission gate. A block it cannot file stops the filing,
# exit 3, with nothing created and nothing left behind; a draft with no block files
# with one warning; a good block is filed as written. What the reader accepts and
# refuses is tests/deps-block.bats; the real disk backend is in tests/disk-callers.bats.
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
  STUB_DIR="$BATS_TEST_TMPDIR/issue"
  STUB_LOG="$BATS_TEST_TMPDIR/backend.log"
  BODY="$BATS_TEST_TMPDIR/body.md"
  mkdir -p "$STUB_DIR"
  cat > "$STUB_DIR/github.sh" <<EOF
#!/usr/bin/env bash
line=""; for a in "\$@"; do line+="[\$a] "; done
printf '%s\n' "\${line% }" >> "$STUB_LOG"
[ "\$1" = create ] || exit 2
cp "\$4" "$BODY"
echo 7
EOF
  chmod +x "$STUB_DIR/github.sh"
  export DEVAGENT_DEVDOC_DIR="$DEVDOC" DEVAGENT_ISSUE_BACKEND_DIR="$STUB_DIR" DEVAGENT_PERMISSION_PUSH_MR=true
  unset DEVAGENT_ISSUE_BACKEND DEVAGENT_REPO_ORIGIN DEVAGENT_REPO_FORK DEVAGENT_PROJECT
  TAIL='file.sh: capture idea was not filed: correct the ## Dependencies block in draft.md, then run /devagent:redissue idea'
  WARN='file.sh: warning: draft.md has no ## Dependencies block, so the issue will state no dependencies'
}

teardown() { teardown_tmp_devagent_home; }

# _draft [<line>...]: a reviewed draft with these lines; a block's first line is 4.
_draft() {
  printf '%s\n' "${H1:-# A captured idea}" '' "$@" '' '## Source' 'A chat.' > "$CAP/draft.md"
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
  local gate n=0 forms='(#N, owner/repo#N, an issue URL, a Jira key, disk:<N> or capture:<slug>)'
  local capture='a capture: reference cannot be filed yet; name the sibling in prose, or its issue once it is filed'
  for gate in true false; do
    export DEVAGENT_PERMISSION_PUSH_MR="$gate"

    _draft '## Dependencies' 'Blocked by: <none, or a list: #12, owner/repo#12, an issue URL, a Jira key, disk:12>'
    _file
    _stopped "deps-block: line 4: Blocked by: still holds the template's placeholder; write none or a list of references
$TAIL"
    n=$((n + 1))

    # A private name in a bad entry is not printed: the leak gate has not run yet.
    _draft '## Dependencies' "Blocked by: #5, $FG_SENTINEL"
    _file
    _stopped "deps-block: line 4: Blocked by: entry 2 is not a reference $forms
$TAIL"
    n=$((n + 1))

    _draft '## Dependencies' '- Depends on #980 and #981.'
    _file
    _stopped "deps-block: line 4: a bullet list is not read; put the entries on the Blocked by: line, separated by commas
$TAIL"
    n=$((n + 1))

    _draft '## Dependencies' 'Blocked by: #5, capture:a-sibling'
    _file
    _stopped "file.sh: draft.md line 4: $capture
$TAIL"
    n=$((n + 1))

    _draft '## Dependencies' 'Blocked by: none' 'Not blocking: capture:a-sibling (it reads the block)'
    _file
    _stopped "file.sh: draft.md line 5: $capture
$TAIL"
    n=$((n + 1))
  done
  [ "$n" -eq 10 ]
  [ ! -e "$CAP/filed.toml" ]

  # Control: the same capture files once its block is good.
  export DEVAGENT_PERMISSION_PUSH_MR=true
  _draft '## Dependencies' 'Blocked by: none'
  cp "$CAP/draft.md" "$BATS_TEST_TMPDIR/before.md"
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

@test "a valid block is filed as written" {
  _draft '## Dependencies' 'Blocked by: #12, owner/repo#13,' '  https://github.com/x/y/issues/14, PROJ-15, disk:16' \
    'Not blocking: #17 (shares the parser, either order works), PROJ-18 (background)'
  cp "$CAP/draft.md" "$BATS_TEST_TMPDIR/before.md"
  _file
  _filed
  [[ "$stderr" != *Dependencies* ]]
  [[ "$stderr" != *deps-block* ]]
}

@test "none is filed as written, with no warning" {
  _draft '## Dependencies' 'Blocked by: none'
  cp "$CAP/draft.md" "$BATS_TEST_TMPDIR/before.md"
  _file
  _filed
  [[ "$stderr" != *Dependencies* ]]
}

@test "no block files with one warning" {
  _draft 'It waits for nothing it names.'
  cp "$CAP/draft.md" "$BATS_TEST_TMPDIR/before.md"
  _file
  _filed
  [ "$(grep -cxF "$WARN" <<<"$stderr")" -eq 1 ]

  rm "$STUB_LOG" "$CAP/filed.toml"
  H1='# Epic: A big idea' _draft 'Its children state theirs.'
  cp "$CAP/draft.md" "$BATS_TEST_TMPDIR/before.md"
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
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '%s\n' '#!/usr/bin/env bash' \
    "case \"\$*\" in *deps-block.py*) echo 'Traceback $FG_SENTINEL' >&2; exit 1 ;; esac" \
    "exec \"$(command -v python3)\" \"\$@\"" > "$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" _file
  _stopped 'file.sh: cannot check the ## Dependencies block (deps-block.py exit 1); nothing was filed'
  [ ! -e "$CAP/filed.toml" ]
}
