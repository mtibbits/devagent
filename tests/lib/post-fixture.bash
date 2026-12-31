# tests/lib/post-fixture.bash — #927: the shared fixture of tests/post.bats and
# tests/post-holds.bats. Load after lib/bats-helpers.
#
# post_setup runs the leak gate's fixture (pg_setup: its own DA_HOME and HOME,
# a fixture denylist, a canary at the default path, the gh-stub first on PATH)
# and gives project alpha an issue directory, Issue-7, with the rows the hold
# fixture's `_toy` writes and a `## Log`, and alpha's state file. DEVDOC and CK
# name alpha's devdoc and Issue-7's checklist, so the hold fixture's `_snap`,
# `_parks`, `_tree` and `_q` work on it. Neither shared fixture is edited here.
# Every private name is synthesised and starts `zzq` (post_clean).

# The globals set here are read by the suites that load this file.
# shellcheck shell=bash disable=SC2034,SC2154

# shellcheck source=tests/lib/hermetic-env.bash
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322)
# shellcheck source=tests/lib/post-gate-fixture.bash
. "$(dirname "${BASH_SOURCE[0]}")/post-gate-fixture.bash"
# shellcheck source=tests/lib/hold-fixture.bash
. "$(dirname "${BASH_SOURCE[0]}")/hold-fixture.bash"

POST_SH="$PLUGIN_ROOT/scripts/post.sh"
POST_TARGET='acme/widgets#7'
POST_URL='https://github.com/acme/widgets/issues/7#issuecomment-1'
POST_EDIT_URL='https://github.com/acme/widgets/issues/7'

# _post_issue: (re)write Issue-7's checklist, rows as `_toy`'s, and alpha's
# state file.
_post_issue() {
  mkdir -p "$D"
  cat > "$CK" <<'EOF'
- [x]  0. pull
- [x]  2. draft
- [x]  4. scope
- [~]  5. improve
- [ ]  6. prune
- [ ] 12. commit
- [ ] 24. cleanup

## Log
EOF
  cat > "$DA_HOME/state/alpha.toml" <<EOF
active_issue = "Issue-7"
issue_dir = "$D"
EOF
}

post_setup() {
  pg_setup
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/alpha"
  SRC="$BATS_TEST_TMPDIR/src/alpha"
  D="$DEVDOC/Issue-7"
  CK="$D/checklist.md"
  mkdir -p "$SRC"
  _post_issue
  unset DEVAGENT_UNATTENDED DEVAGENT_ISSUE_BACKEND_DIR DEVAGENT_ACTIVE_ISSUE DEVAGENT_ACTIVE_PROJECT
  # shellcheck disable=SC2119  # the fixture post and record, at their defaults
  pg_post
  # shellcheck disable=SC2119
  pg_record
}

# post_send: post.sh's send form for the fixture post, through pg_run (stdout
# and stderr apart; a gate line outside the contract or a sentinel on stderr
# fails the test). A prefix assignment varies POST_SH, POST_TARGET, POST or
# RECORD for one call.
post_send() {
  pg_run "$POST_SH" alpha Issue-7 --kind comment --target "$POST_TARGET" \
    --file "$POST" --review "$RECORD"
}

# post_edit_texts: an edit of a three-line issue body (#967): BASE is the body
# the edit was made from, which the gh-stub serves, and the fixture post is the
# new body, with its review record.
post_edit_texts() {
  BASE="$BATS_TEST_TMPDIR/base.md"
  printf '%s\n' "$PG_CANARY marker" 'The old line.' 'The last line.' > "$BASE"
  printf '%s\n' "$PG_CANARY marker" 'The new line.' 'The last line.' > "$POST"
  # shellcheck disable=SC2119
  pg_record
  pg_issue_body "$BASE"
}

# post_edit: post.sh's send form for that edit, through pg_run.
post_edit() {
  pg_run "$POST_SH" alpha Issue-7 --kind edit-body --base "$BASE" --target "$POST_TARGET" \
    --file "$POST" --review "$RECORD"
}

# _edit_named: that edit, whose new line holds the fixture denylist's entry, so
# the send holds names-hit.
_edit_named() {
  post_edit_texts
  printf '%s\n' "$PG_CANARY marker" "The new line, on $PG_SENTINEL." 'The last line.' > "$POST"
  # shellcheck disable=SC2119
  pg_record
}

# _edit_other: someone else has edited the issue: its body is now OTHER, neither
# the base nor the new text.
_edit_other() {
  OTHER="$BATS_TEST_TMPDIR/other-body.md"
  printf '%s\n' "$PG_CANARY marker" 'The old line.' 'A line someone else added.' 'The last line.' > "$OTHER"
  pg_issue_body "$OTHER"
}

# _hit: a fixture post whose line 3 holds the fixture denylist's entry, and its
# record.
_hit() {
  printf '%s\n' "$PG_CANARY marker" '' "A note on $PG_SENTINEL here." > "$POST"
  # shellcheck disable=SC2119
  pg_record
}

# _events <event>: the notifications file's lines with that event.
_events() {
  python3 -c 'import json, sys
n = 0
try:
    for l in open(sys.argv[1], encoding="utf-8"):
        if l.strip() and json.loads(l).get("event") == sys.argv[2]:
            n += 1
except (FileNotFoundError, IsADirectoryError):
    pass
print(n)' "$PG_NOTIFY" "$1"
}

# post_state <NN> <Key> [<kind>]: a header value of post <NN>'s sidecar, or
# nothing. The kind is comment when not given.
post_state() { ( _lib; stuck_header_value "$D/posts/$1-${3:-comment}.state" "$2" ); }

# post_posts: the comment POSTs the gh-stub took (0 when none).
post_posts() { _pg_count "$GH_STUB_GATE_DIR/comment.posts"; }

# post_answer <QQ> <id>: the operator's answer, interactive.
post_answer() {
  env -u DEVAGENT_UNATTENDED bash "$PLUGIN_ROOT/scripts/answer.sh" alpha Issue-7 "$1" "$2"
}

# post_reset: a fresh issue directory and stub state, for a loop's next leg.
post_reset() {
  rm -rf "$D"
  rm -f "$GH_STUB_GATE_DIR"/comment.* "$GH_STUB_GATE_DIR"/issue.* "$GH_STUB_ARGV_LOG" "$PG_NOTIFY"
  _post_issue
}

# post_clean: no `zzq` name in the checklist, the sidecars, STUCK, questions/,
# the notifications file, or the last run's stdout and stderr. A grep that
# could not run (status above 1) fails it. The staged posts/*.md copies are
# left out: they hold the text byte for byte.
post_clean() {
  local f rc
  local -a files=("$CK")
  for f in "$D"/posts/*.state "$D/STUCK" "$D"/questions/*.md "$PG_NOTIFY"; do
    [ ! -e "$f" ] || files+=("$f")
  done
  rc=0
  grep -qi zzq -- "${files[@]}" || rc=$?
  [ "$rc" -eq 1 ] || { echo "post_clean: zzq found or grep failed (rc $rc)" >&2; grep -il zzq -- "${files[@]}" >&2; return 1; }
  rc=0
  printf '%s\n%s\n' "${output:-}" "${stderr:-}" | grep -qi zzq || rc=$?
  [ "$rc" -eq 1 ] || { echo "post_clean: zzq in the output (rc $rc)" >&2; return 1; }
}

# ---- shared by tests/post-holds.bats and tests/post-resume.bats (#1331) --------

# _code <id>: an exit code, read from the registry by id.
_code() { ( . "$PLUGIN_ROOT/scripts/lib/refusals.sh"; trust_exit_code "$1" ); }

# _refused <id>: the last run exited 2 with one `post.sh: refused (<id>):` line
# as its whole stderr, and printed nothing.
_refused() {
  [ "$status" -eq 2 ] || { echo "rc=$status, want 2; stderr: $stderr" >&2; return 1; }
  [ "$(grep -c '' <<<"$stderr")" -eq 1 ] || { echo "stderr: $stderr" >&2; return 1; }
  [[ "$stderr" == "post.sh: refused ($1): "* ]] || { echo "want id $1; stderr: $stderr" >&2; return 1; }
  [ -z "$output" ] || { echo "stdout: $output" >&2; return 1; }
}

# _seed <NN> <state> [<sha256> [<target> [<kind>]]]: a sidecar for the fixture post
# (its hash unless one is given; a comment unless a kind is), and its staged copies.
_seed() {
  local sha="${3:-}" kind="${5:-comment}"
  [ -n "$sha" ] || sha="$("$PG" hash "$POST")"
  mkdir -p "$D/posts"
  printf '%-13s%s\n' State: "$2" Step: improve Kind: "$kind" Target: "${4:-$POST_TARGET}" \
    Sha256: "$sha" > "$D/posts/$1-$kind.state"
  cp "$POST" "$D/posts/$1-$kind.md"
  cp "$RECORD" "$D/posts/$1-$kind.review.md"
}

# _backend <name>: alpha's issue_source.backend.
_backend() { python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.alpha.issue_source.backend "\"$1\""; }

# _stub_verb <body> [<verb>]: a _tree copy whose github.sh runs <body> for <verb>
# (default post-comment) and is the real backend for every other verb, sourced or
# run. Sets TREE.
_stub_verb() {
  _tree
  mv "$TREE/scripts/issue/github.sh" "$TREE/scripts/issue/github.real.sh"
  {
    printf '%s\n' '#!/usr/bin/env bash' \
      "source \"$TREE/scripts/issue/github.real.sh\"" \
      'if [ "${BASH_SOURCE[0]}" = "$0" ]; then' \
      "  if [ \"\${1:-}\" = ${2:-post-comment} ]; then"
    printf '    %s\n' "$1"
    printf '%s\n' '  fi' '  main "$@"' 'fi'
  } > "$TREE/scripts/issue/github.sh"
  chmod +x "$TREE/scripts/issue/github.sh"
}

# _dead_pid: a pid that was this test's child and has ended.
_dead_pid() { sleep 0 & local p=$!; wait "$p"; printf '%s\n' "$p"; }

# _shim <command> <body>: a wrapper of <command>, first on PATH in SHIM, that
# runs <body> and then the command. ${@: -1} is the target of an ln or mv.
_shim() {
  SHIM="$BATS_TEST_TMPDIR/shim-$1"
  mkdir -p "$SHIM"
  printf '%s\n' '#!/usr/bin/env bash' "$2" "exec \"$(command -v "$1")\" \"\$@\"" > "$SHIM/$1"
  chmod +x "$SHIM/$1"
}

# _ids <question file>: its option ids in order, the recommended one marked *.
_ids() {
  sed -nE 's/^- `([a-z0-9-]+)`( \(recommended\))? .*$/\1\2/p' "$1" \
    | sed 's/ (recommended)/*/' | tr '\n' ' ' | sed 's/ $//'
}

# _crash [<form>...]: post.sh's send form for the fixture post, or the form
# given, run by a launcher that records its pid, with a gh wrapper that runs the
# stub and then, once this run's comment is recorded, kills the launcher and then
# the sender the marker names: --resume sends from a subshell, which outlives a
# killed parent. The sender waits for this gh, so neither goes on between the two.
_crash() {
  local w="$BATS_TEST_TMPDIR/wrap" n st=staged
  local -a form=(--kind comment --target "$POST_TARGET" --file "$POST" --review "$RECORD")
  if [ "$#" -gt 0 ]; then form=("$@") st=held; fi
  n="$(post_posts)"
  mkdir -p "$w"
  printf '%s\n' '#!/usr/bin/env bash' \
    "\"$STUB_BIN/gh\" \"\$@\"; rc=\$?" \
    "if [ -e \"$GH_STUB_GATE_DIR/comment.posts\" ] && [ \"\$(grep -c '' \"$GH_STUB_GATE_DIR/comment.posts\")\" -gt $n ]; then" \
    "  kill -9 \"\$(cat \"$BATS_TEST_TMPDIR/post.pid\")\" 2>/dev/null" \
    "  kill -9 \"\$(sed -n 's/^pid //p' \"$D/posts/01-comment.pending\")\" 2>/dev/null" \
    'fi' 'exit "$rc"' > "$w/gh"
  chmod +x "$w/gh"
  # TMPDIR: a killed post.sh leaves its private directory behind.
  run --separate-stderr env PATH="$w:$PATH" TMPDIR="$BATS_TEST_TMPDIR" bash -c 'echo "$$" > "$0"; exec "$@"' \
    "$BATS_TEST_TMPDIR/post.pid" "$POST_SH" alpha Issue-7 "${form[@]}"
  [ "$status" -eq 137 ] || { echo "crash: rc=$status: $output $stderr" >&2; return 1; }
  [ -e "$D/posts/01-comment.pending" ] || { echo "crash: no marker" >&2; return 1; }
  [ -z "$(post_state 01 Url)" ]
  [ "$(post_state 01 State)" = "$st" ] || { echo "crash: $(post_state 01 State)" >&2; return 1; }
  [ "$(post_posts)" -eq $((n + 1)) ]
}

# _qfiles: the question files' names and checksums.
_qfiles() { find "$D" -maxdepth 2 \( -name STUCK -o -path '*/questions/*.md' \) -exec sha256sum {} + | sort; }

# _stub_hold <file> <rc>: a _tree copy whose hold.sh copies <file> to the
# issue's STUCK (when <file> is not -) and exits <rc>. Sets TREE.
_stub_hold() {
  _tree
  printf '%s\n' '#!/usr/bin/env bash' \
    "[ \"$1\" = - ] || cp \"$1\" \"$D/STUCK\"" "exit $2" > "$TREE/scripts/hold.sh"
  chmod +x "$TREE/scripts/hold.sh"
}

# ---- --resume (#1331) -----------------------------------------------------------

# _is <status> <stdout>: the last run's exit and its whole stdout.
_is() {
  [ "$status" -eq "$1" ] || { echo "rc=$status, want $1; out: $output; err: $stderr" >&2; return 1; }
  [ "$output" = "$2" ] || { echo "out: $output" >&2; echo "want: $2" >&2; return 1; }
}

# _resume: post.sh's --resume form, through pg_run.
_resume() { pg_run "$POST_SH" alpha Issue-7 --resume; }

# _held <NN> <cause> [<QQ>]: a held comment with a text of its own, bound to
# question <QQ> when one is given.
_held() {
  # shellcheck disable=SC2119  # the fixture post and record, at their defaults
  pg_post
  printf 'Comment %s.\n' "$1" >> "$POST"
  # shellcheck disable=SC2119
  pg_record
  _seed "$1" held "$(sed -n 's/^Reviewed-sha256: //p' "$RECORD")"
  printf '%-13s%s\n' Cause: "$2" >> "$D/posts/$1-comment.state"
  [ -z "${3:-}" ] || printf '%-13s%s\n' Question: "$3" >> "$D/posts/$1-comment.state"
}

# _pq <QQ> <NN> [<option> [<text> [<kind>]]]: improve's record <QQ> about post <NN>,
# a comment unless a kind is given, with every option a post's question can have;
# answered and done when an option is given ((none) for a text alone).
_pq() {
  local q="$D/questions/$1-improve.md"
  mkdir -p "$D/questions"
  ( _lib
    # shellcheck disable=SC2016  # the backticks are the question's markdown
    printf '%s\n' '## Question' '' "Post $2: what now?" '' '## Impediment' '' 'It was held.' '' '## Options' '' \
      '- `recompose` (recommended) Rewrite it.' '- `release` Send it.' '- `resend` Send it once more.' \
      '- `posted-by-hand` It is there.' '- `drop` Do not send it.' '' '## Evidence' '' "posts/$2-${5:-comment}.md" \
      > "$BATS_TEST_TMPDIR/pq.md"
    question_render "$BATS_TEST_TMPDIR/pq.md" alpha Issue-7 improve 5 r "4 scope" "$1" t > "$q" )
  [ -z "${3:-}" ] || _done "$q" "$3" "${4:-(none)}"
}

# _own <QQ>: improve's own open record <QQ>, about no post.
_own() {
  mkdir -p "$D/questions"
  ( _lib; _q "$BATS_TEST_TMPDIR/q.md"
    question_render "$BATS_TEST_TMPDIR/q.md" alpha Issue-7 improve 5 r "4 scope" "$1" t > "$D/questions/$1-improve.md" )
}

# _done <record> <option> [<text>]: a finished `## Answer` block.
_done() {
  printf '\n## Answer\n\nOption:      %s\nText:        %s\nAnswered:    t\nBy:          operator\nDone:        t\n' \
    "$2" "${3:-(none)}" >> "$1"
}

# _acted <QQ> <option>: improve's acted-on entry, and _acted_n: how many there are.
_acted() { "$PLUGIN_ROOT/scripts/checklist-log.sh" "$D" improve "acted on question $1 ($2)"; }
_acted_n() { grep -cE '^- [0-9-]+ [0-9:]+  improve: acted on question ' "$CK" || true; }

# _dead_marker <NN> [<kind>]: the marker of a sender that has ended. The kind is
# comment when not given.
_dead_marker() { printf 'pid %s\nhost %s\n' "$(_dead_pid)" "$(uname -n)" > "$D/posts/$1-${2:-comment}.pending"; }

# _ask_block <QQ>: the three lines post.sh prints for improve's open record <QQ>.
_ask_block() {
  printf '%s\n' "ASK: $D/questions/$1-improve.md" \
    '  After the reply is recorded, continue: post.sh alpha Issue-7 --resume' \
    '  No answer in the session: hold.sh alpha Issue-7 --step improve --no-ask'
}

# _reply <QQ> <option>: post_answer, which must take the answer.
_reply() {
  run --separate-stderr post_answer "$1" "$2"
  [ "$status" -eq 0 ] || { echo "answer $1 $2: rc=$status: $stderr" >&2; return 1; }
}

# _public: the fixture name, on a `# public:` line of the denylist, which keeps
# another entry (a list with none left holds denylist-empty).
_public() { printf '%s\n' "# public: $PG_SENTINEL" zzqother >> "$PG_LIST"; }
