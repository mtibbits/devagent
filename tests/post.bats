#!/usr/bin/env bats
# bats file_tags=gitbash
# #927: scripts/post.sh's send, end to end: a post that passes, the staging,
# and (Task 4) the holds an operator meets. Tagged for the Git Bash shard; the
# rest of the post suite is tests/post-holds.bats. Every test runs under
# post_setup (tests/lib/post-fixture.bash): its own DA_HOME and HOME, a
# fixture denylist, a canary at the default path, the gh-stub first on PATH.
# No test posts to a real tracker.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/post-fixture'

setup() {
  post_setup
}

# _log_posts: the checklist log's `post` and `edit` entries, without their time
# stamps.
_log_posts() { sed -nE 's/^- [0-9-]+ [0-9:]+  (improve: (post|edit) .*)$/\1/p' "$CK"; }

@test "post: a clean comment to an owned tracker is posted with no prompt" {
  post_send
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 posted $POST_URL" ]
  [ "$(_log_posts)" = "improve: post 01 post-gate: permission pass
improve: post 01 post-gate: tracker pass
improve: post 01 post-gate: names pass
improve: post 01 post-gate: review pass
improve: post 01 posted $POST_URL" ]
  [ "$(post_posts)" -eq 1 ]
  cmp "$POST" "$GH_STUB_GATE_DIR/comment.body"
  [ "$(post_state 01 State)" = posted ]
  [ "$(post_state 01 Url)" = "$POST_URL" ]
  [ "$(post_state 01 Step)" = improve ]
  [ ! -e "$D/posts/01-comment.pending" ]
  [ ! -e "$D/questions" ]
  [ ! -e "$D/STUCK" ]
  post_clean
}

@test "post: the text and the record are staged byte for byte" {
  printf 'zzqcanary marker\r\n\r\nA CRLF comment.\r\nNo final newline' > "$POST"
  pg_record
  post_send
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  cmp "$POST" "$D/posts/01-comment.md"
  cmp "$RECORD" "$D/posts/01-comment.review.md"
  [ "$(post_state 01 Sha256)" = "$("$PG" hash "$POST")" ]
  [ "$(post_state 01 Kind)" = comment ]
  [ "$(post_state 01 Target)" = "$POST_TARGET" ]
  cmp "$POST" "$GH_STUB_GATE_DIR/comment.body"
}

@test "post: eight sends at once get eight numbers" {
  # the first-use record of the denylist path, seeded, so the eight runs race
  # only on the post numbers.
  pg_resolved "$PG_LIST" > "$PG_RECORDED"
  local i pids=() rc=0
  for i in 1 2 3 4 5 6 7 8; do
    printf 'zzqcanary marker\n\nComment number %s.\n' "$i" > "$BATS_TEST_TMPDIR/p$i.md"
    pg_record "$BATS_TEST_TMPDIR/p$i.md" "$BATS_TEST_TMPDIR/r$i.md"
  done
  for i in 1 2 3 4 5 6 7 8; do
    "$POST_SH" alpha Issue-7 --kind comment --target "$POST_TARGET" \
      --file "$BATS_TEST_TMPDIR/p$i.md" --review "$BATS_TEST_TMPDIR/r$i.md" \
      > "$BATS_TEST_TMPDIR/o$i" 2> "$BATS_TEST_TMPDIR/e$i" &
    pids+=("$!")
  done
  for i in "${pids[@]}"; do wait "$i" || rc=$?; done
  [ "$rc" -eq 0 ] || { cat "$BATS_TEST_TMPDIR"/e* >&2; false; }
  [ "$(find "$D/posts" -name '*-comment.state' | wc -l | tr -d ' ')" -eq 8 ]
  [ "$(cat "$BATS_TEST_TMPDIR"/o* | cut -d' ' -f1 | sort -u | wc -l | tr -d ' ')" -eq 8 ]
  [ "$(for i in 01 02 03 04 05 06 07 08; do post_state "$i" Sha256; done | sort -u | wc -l | tr -d ' ')" -eq 8 ]
  [ "$(post_posts)" -eq 8 ]
}

# _options_of <file>: the option lines of a question file.
_options_of() { grep -E '^- `' "$1"; }

@test "post: unattended, a denylisted name holds on a question STUCK" {
  _hit
  DEVAGENT_UNATTENDED=1 post_send
  [ "$status" -eq "$(pg_held)" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 held names-hit" ]
  [ "$( _lib; stuck_kind "$D" )" = question ]
  grep -qE '^- \[\?\]  5\. improve$' "$CK"
  [ "$(_events hold)" -eq 1 ]
  grep -qE '^- [0-9-]+ [0-9:]+  improve: post 01 post-gate: names hold names-hit hits=1 lines=3$' "$CK"
  [ "$(post_state 01 Cause)" = "names-hit hits=1 lines=3" ]
  sed -n '/^## Impediment$/,/^## Options$/p' "$D/STUCK" | grep -q 'hits=1 lines=3'
  [ "$(post_state 01 Question)" = "$(question_number_of "$D/STUCK")" ]
  [[ "$stderr" == *"held on question $(post_state 01 Question)"* ]]
  post_clean
  [ "$(post_posts)" -eq 0 ]
}

@test "post: interactive, the refusal asks in the session" {
  _hit
  post_send
  [ "$status" -eq 3 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 held names-hit
ASK: $D/questions/01-improve.md
  After the reply is recorded, continue: post.sh alpha Issue-7 --resume
  No answer in the session: hold.sh alpha Issue-7 --step improve --no-ask" ]
  [ ! -e "$D/STUCK" ]
  [ "$(_parks)" -eq 0 ]
  [ "$(post_state 01 Question)" = 01 ]
  local asked
  asked="$(_options_of "$D/questions/01-improve.md")"
  # the same refusal, unattended: the STUCK carries the same options.
  post_reset
  DEVAGENT_UNATTENDED=1 post_send
  [ "$status" -eq "$(pg_held)" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$(_options_of "$D/STUCK")" = "$asked" ]
  post_clean
}

@test "resume: an interactive answer is acted on once and logged" {
  local cmd before
  _hit
  post_send
  [ "$status" -eq 3 ] || { echo "rc=$status: $stderr" >&2; false; }
  cmd="$(sed -n 's/^  After the reply is recorded, continue: //p' <<<"$output")"
  [ "$cmd" = "post.sh alpha Issue-7 --resume" ]
  run --separate-stderr "$PLUGIN_ROOT/scripts/answer.sh" alpha Issue-7 01 release --in-session
  [ "$status" -eq 0 ] || { echo "answer: rc=$status: $stderr" >&2; false; }
  _public
  # shellcheck disable=SC2086  # the printed line's words
  pg_run "$PLUGIN_ROOT/scripts/"$cmd
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 posted $POST_URL" ]
  [ "$(grep -cE '^- [0-9-]+ [0-9:]+  improve: acted on question 01 \(release\)$' "$CK")" -eq 1 ]
  before="$(_snap)"
  # shellcheck disable=SC2086
  pg_run "$PLUGIN_ROOT/scripts/"$cmd
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  [ "$(post_posts)" -eq 1 ]
}

# --- body edits (#967) --------------------------------------------------------

@test "post: a clean body edit is sent once and its URL recorded" {
  local url=https://github.com/acme/widgets/issues/7
  post_edit_texts
  post_edit
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 posted $url" ]
  [ "$(_log_posts)" = "improve: edit 01 post-gate: permission pass
improve: edit 01 post-gate: base pass
improve: edit 01 post-gate: tracker pass
improve: edit 01 post-gate: names pass
improve: edit 01 post-gate: review pass
improve: edit 01 posted $url" ]
  [ "$(pg_patches)" -eq 1 ]
  [ "$(post_posts)" -eq 0 ]
  cmp "$POST" "$GH_STUB_GATE_DIR/issue.body"
  cmp "$POST" "$D/posts/01-edit-body.md"
  cmp "$RECORD" "$D/posts/01-edit-body.review.md"
  cmp "$BASE" "$D/posts/01-edit-body.base.md"
  [ "$(post_state 01 State edit-body)" = posted ]
  [ "$(post_state 01 Kind edit-body)" = edit-body ]
  [ "$(post_state 01 Url edit-body)" = "$url" ]
  [ "$(post_state 01 Sha256 edit-body)" = "$("$PG" hash "$POST")" ]
  [ "$(post_state 01 Base-sha256 edit-body)" = "$("$PG" hash "$BASE")" ]
  [ ! -e "$D/posts/01-edit-body.pending" ]
  [ ! -e "$D/questions" ]
  post_clean
  # a comment's sidecar has no base.
  pg_post; pg_record
  post_send
  [ "$status" -eq 0 ]
  [ -f "$D/posts/02-comment.state" ]
  if grep -q '^Base-sha256' "$D/posts/02-comment.state"; then echo "a comment has a base" >&2; false; fi
}

@test "resume: a held body edit is released once, and only with its name public" {
  local before
  _edit_named
  post_edit
  _is 3 "01 held names-hit
$(_ask_block 01)"
  _reply 01 release
  _resume
  _is 3 "01 held names-hit
$(_ask_block 02)"
  [ "$(post_state 01 Question edit-body)" = 02 ]
  [ "$(pg_patches)" -eq 0 ]
  _public
  _reply 02 release
  _resume
  _is 0 "01 posted $POST_EDIT_URL"
  [ "$(pg_patches)" -eq 1 ]
  cmp "$POST" "$GH_STUB_GATE_DIR/issue.body"
  [ "$(post_state 01 State edit-body)" = posted ]
  [ "$(post_state 01 Base-sha256 edit-body)" = "$("$PG" hash "$BASE")" ]
  # the same edit sent again
  rm -f "$GH_STUB_ARGV_LOG"
  before="$(_snap)"
  post_edit
  _is 0 "01 posted unchanged"
  [ "$(_snap)" = "$before" ]
  [ "$(pg_gh_calls)" -eq 0 ]
  post_clean
}

@test "resume: an edit drafted by post-draft.sh is held when its stored base changed" {
  local a="$D/analysis" n=edit-improve-7
  local -a draft=("$PLUGIN_ROOT/scripts/post-draft.sh" alpha Issue-7 --edit "$n" --target "$POST_TARGET")
  post_edit_texts
  pg_run "${draft[@]}"
  _is 0 fresh
  cmp "$BASE" "$a/$n.base.md"
  BASE="$a/$n.base.md" POST="$a/$n.md" RECORD="$a/$n-review.md"
  printf 'The new line, on %s.\n' "$PG_SENTINEL" >> "$POST"
  pg_run "$PLUGIN_ROOT/scripts/post-draft.sh" alpha Issue-7 --record "$n"
  _is 0 ""
  echo '### Blocking (0)' >> "$RECORD"
  post_edit
  _is 3 "01 held names-hit
$(_ask_block 01)"
  pg_run "${draft[@]}"
  _is 0 "staged 01 held"
  _public
  echo 'x' >> "$D/posts/01-edit-body.base.md"
  _reply 01 release
  _resume
  _is 3 "01 held base-damaged
$(_ask_block 02)"
  [ "$(pg_patches)" -eq 0 ]
}

@test "post: issue-body gives the stored bytes" {
  printf 'one\r\n\r\ntwo \303\251, no final newline' > "$BATS_TEST_TMPDIR/stored.md"
  pg_issue_body "$BATS_TEST_TMPDIR/stored.md"
  "$PG_GITHUB" issue-body acme/widgets 7 > "$BATS_TEST_TMPDIR/read.md"
  cmp "$BATS_TEST_TMPDIR/stored.md" "$BATS_TEST_TMPDIR/read.md"
}
