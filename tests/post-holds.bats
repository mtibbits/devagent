#!/usr/bin/env bats
# #927: scripts/post.sh's refusals, the same-post lookup, the marker and the
# holds. Untagged: the Git Bash shard runs tests/post.bats only. Every test
# runs under post_setup (tests/lib/post-fixture.bash): its own DA_HOME and
# HOME, a fixture denylist, the gh-stub first on PATH. No test posts to a real
# tracker.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/post-fixture'
load 'lib/trust-fixture'

setup() {
  post_setup
}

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

@test "post: a malformed call is usage and writes nothing" {
  local before
  before="$(_snap)"
  local -a f=(--file "$POST" --review "$RECORD")
  local -a calls=(
    ""
    "alpha"
    "alpha Issue-7 --target acme/widgets#7 ${f[*]}"
    "alpha Issue-7 --kind comment ${f[*]}"
    "alpha Issue-7 --kind comment --target acme/widgets#7 --review $RECORD"
    "alpha Issue-7 --kind comment --target acme/widgets#7 --file $POST"
    "alpha Issue-7 --kind edit-body --target acme/widgets#7 ${f[*]}"
    "alpha Issue-7 --kind comment --target acme/widgets ${f[*]}"
    "alpha Issue-7 --kind comment --target acme/widgets#0 ${f[*]}"
    "alpha Issue-7 --kind comment --target acme/wid#gets#7 ${f[*]}"
    "alpha Issue-7 --kind comment --target acme/widgets#7 --frob x ${f[*]}"
    "alpha Issue-7 --kind comment --kind comment --target acme/widgets#7 ${f[*]}"
    "alpha Issue-7 --kind comment --target acme/widgets#7 --resume ${f[*]}"
    "alpha Issue-7 extra --kind comment --target acme/widgets#7 ${f[*]}"
    "alpha ./Issue-7 --kind comment --target acme/widgets#7 ${f[*]}"
    "nosuch Issue-7 --kind comment --target acme/widgets#7 ${f[*]}"
  )
  local c
  for c in "${calls[@]}"; do
    # shellcheck disable=SC2086  # argv words
    pg_run "$POST_SH" $c
    _refused usage || { echo "call: $c" >&2; false; }
  done
  # an empty value, and a value-less flag at the end
  pg_run "$POST_SH" alpha Issue-7 --kind "" --target acme/widgets#7 "${f[@]}"
  _refused usage
  pg_run "$POST_SH" alpha Issue-7 --target acme/widgets#7 "${f[@]}" --kind
  _refused usage
  [ "$(_snap)" = "$before" ]
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "post: an issue with no checklist, no Log or no open row is refused" {
  rm "$CK"
  post_send
  _refused issue
  [ ! -e "$D/posts" ]
  _post_issue
  sed -i '/^## Log/d' "$CK"
  post_send
  _refused no-log
  _post_issue
  sed -i -E 's/^- \[[ ~]\]/- [x]/' "$CK"
  post_send
  _refused no-step
  [ ! -e "$D/posts" ]
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "post: an unreadable --file or --review is refused before staging" {
  local before
  before="$(_snap)"
  pg_run "$POST_SH" alpha Issue-7 --kind comment --target "$POST_TARGET" --file "$BATS_TEST_TMPDIR/none.md" --review "$RECORD"
  _refused file
  pg_run "$POST_SH" alpha Issue-7 --kind comment --target "$POST_TARGET" --file "$POST" --review "$BATS_TEST_TMPDIR"
  _refused file
  [ "$(_snap)" = "$before" ]
  [ ! -e "$D/posts" ]
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "post: a quarantined issue writes nothing and exits the quarantine code" {
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#7\nreason screen\nevent ? ?\n' > "$D/QUARANTINE"
  local before
  before="$(_snap)"
  post_send
  [ "$status" -eq "$(_code quarantine-refused)" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "post: a refused trust entry check writes nothing and exits its code" {
  # alpha's tracker in scope, and whoami (1001) a trusted approver, not a worker.
  trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/acme/widgets"]' \
    'worker_identities = ["github:2002"]' 'trusted_approvers = ["github:1001"]'
  local before
  before="$(_snap)"
  post_send
  [ "$status" -eq "$(_code host)" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  [ ! -e "$GH_STUB_GATE_DIR/comment.posts" ]
}

# _seed <NN> <state> [<sha256> [<target>]]: a sidecar for the fixture post (its
# hash unless one is given), and its staged copies.
_seed() {
  local sha="${3:-}"
  [ -n "$sha" ] || sha="$("$PG" hash "$POST")"
  mkdir -p "$D/posts"
  printf '%-13s%s\n' State: "$2" Step: improve Kind: comment Target: "${4:-$POST_TARGET}" \
    Sha256: "$sha" > "$D/posts/$1-comment.state"
  cp "$POST" "$D/posts/$1-comment.md"
  cp "$RECORD" "$D/posts/$1-comment.review.md"
}
ZEROS=0000000000000000000000000000000000000000000000000000000000000000

@test "post: a taken number is never reused" {
  _seed 01 posted "$ZEROS"
  _seed 02 held "${ZEROS//0/a}"
  local before
  before="$(sha256sum "$D"/posts/0[12]-comment.*)"
  post_send
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "03 posted $POST_URL" ]
  [ "$(sha256sum "$D"/posts/0[12]-comment.*)" = "$before" ]
  [ "$(post_posts)" -eq 1 ]
}

@test "post: a posted, hand-posted or dropped post is unchanged" {
  local st before
  for st in posted posted-by-hand dropped; do
    post_reset
    _seed 01 "$st"
    before="$(_snap)"
    post_send
    [ "$status" -eq 0 ] || { echo "$st: rc=$status: $stderr" >&2; false; }
    [ "$output" = "01 $st unchanged" ]
    [ "$(_snap)" = "$before" ]
    [ "$(pg_gh_calls)" -eq 0 ]
  done
}

@test "post: a superseded post does not match, and a staged one is sent" {
  _seed 01 superseded
  post_send
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "02 posted $POST_URL" ]
  [ "$(post_state 01 State)" = superseded ]
  post_reset
  _seed 01 staged
  rm "$D/posts/01-comment.md"
  post_send
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 posted $POST_URL" ]
  [ ! -e "$D/posts/02-comment.state" ]
  cmp "$POST" "$D/posts/01-comment.md"
  [ "$(post_posts)" -eq 1 ]
}

@test "post: a failed log line or a closed stdout leaves the post posted" {
  if [ -w /dev/full ]; then
    run --separate-stderr bash -c '"$0" alpha Issue-7 --kind comment --target "$1" --file "$2" --review "$3" > /dev/full' \
      "$POST_SH" "$POST_TARGET" "$POST" "$RECORD"
    [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
    [ "$(post_state 01 State)" = posted ]
    [ "$(post_state 01 Url)" = "$POST_URL" ]
    [ ! -e "$D/posts/01-comment.pending" ]
    post_send
    [ "$output" = "01 posted unchanged" ]
  fi
  skip_on_git_bash "a directory that refuses a temp file"
  skip_if_root
  post_reset
  mkdir -p "$D/posts"
  chmod a-w "$D"
  post_send
  chmod u+w "$D"
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 posted $POST_URL" ]
  [[ "$stderr" == *"post.sh: could not log"* ]]
  [ "$(post_state 01 State)" = posted ]
  [ "$(post_state 01 Url)" = "$POST_URL" ]
  [ ! -e "$D/posts/01-comment.pending" ]
  post_send
  [ "$output" = "01 posted unchanged" ]
  [ "$(post_posts)" -eq 1 ]
}

@test "post: a malformed repo is refused at the door" {
  local t
  for t in 'acme#7' 'a/b/c/d#7' $'acme/widgets#\xd9\xa5'; do
    pg_run "$POST_SH" alpha Issue-7 --kind comment --target "$t" --file "$POST" --review "$RECORD"
    _refused usage || { echo "target: $t" >&2; false; }
  done
  [ ! -e "$D/posts" ]
  [ "$(pg_gh_calls)" -eq 0 ]
}

# _backend <name>: alpha's issue_source.backend.
_backend() { python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.alpha.issue_source.backend "\"$1\""; }

# _stub_verb <body>: a _tree copy whose github.sh runs <body> for post-comment
# and is the real backend for every other verb, sourced or run. Sets TREE.
_stub_verb() {
  _tree
  mv "$TREE/scripts/issue/github.sh" "$TREE/scripts/issue/github.real.sh"
  {
    printf '%s\n' '#!/usr/bin/env bash' \
      "source \"$TREE/scripts/issue/github.real.sh\"" \
      'if [ "${BASH_SOURCE[0]}" = "$0" ]; then' \
      '  if [ "${1:-}" = post-comment ]; then'
    printf '    %s\n' "$1"
    printf '%s\n' '  fi' '  main "$@"' 'fi'
  } > "$TREE/scripts/issue/github.sh"
  chmod +x "$TREE/scripts/issue/github.sh"
}

# _tree_send: post_send through the _tree copy's post.sh.
_tree_send() {
  pg_run "$TREE/scripts/post.sh" alpha Issue-7 --kind comment --target "$POST_TARGET" \
    --file "$POST" --review "$RECORD"
}

# _hit: a fixture post whose line 3 holds the fixture denylist's entry, and its
# record.
_hit() {
  printf '%s\n' "$PG_CANARY marker" '' "A note on $PG_SENTINEL here." > "$POST"
  pg_record
}

# _dead_pid: a pid that was this test's child and has ended.
_dead_pid() { sleep 0 & local p=$!; wait "$p"; printf '%s\n' "$p"; }

@test "post: gitlab, jira, disk and custom trackers hold cannot-run and no outside backend runs" {
  local ext="$BATS_TEST_TMPDIR/ext" b n
  mkdir -p "$ext"
  for n in github gitlab jira disk custom; do
    printf '%s\n' '#!/usr/bin/env bash' "printf '%s\n' \"\$*\" >> \"$ext/record\"" > "$ext/$n.sh"
    chmod +x "$ext/$n.sh"
  done
  export DEVAGENT_ISSUE_BACKEND_DIR="$ext"
  for b in gitlab jira disk custom; do
    post_reset
    _backend "$b"
    post_send
    [ "$output" = "01 held cannot-run" ] || { echo "$b: rc=$status out=$output err=$stderr" >&2; false; }
    [ "$(post_state 01 State)" = held ]
    [ "$(post_state 01 Cause)" = cannot-run ]
    [ ! -e "$D/posts/01-comment.pending" ]
  done
  [ ! -e "$ext/record" ]
  [ "$(post_posts)" -eq 0 ]
}

@test "post: a gh that records the comment and then fails holds post-unconfirmed" {
  echo 1 > "$GH_STUB_GATE_DIR/comment.rc"
  post_send
  [ "$output" = "01 held post-unconfirmed" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$(post_state 01 Cause)" = post-unconfirmed ]
  [ -e "$D/posts/01-comment.pending" ]
  [ "$(post_posts)" -eq 1 ]
  # gh exits 0 with no html_url: the verb's exit 5, the same cause.
  post_reset
  echo '{"id": 1}' > "$GH_STUB_GATE_DIR/comment.json"
  post_send
  [ "$output" = "01 held post-unconfirmed" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ -e "$D/posts/01-comment.pending" ]
  [ "$(post_posts)" -eq 1 ]
}

@test "post: a refusal that wrote nothing leaves no marker" {
  # the gate holds
  _hit
  post_send
  [ "$(post_state 01 State)" = held ]
  [ ! -e "$D/posts/01-comment.pending" ]
  [ "$(post_posts)" -eq 0 ]
  # the verb exits 2
  pg_post; pg_record
  post_reset
  _stub_verb 'exit 2'
  _tree_send
  [ "$output" = "01 held cannot-run" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ ! -e "$D/posts/01-comment.pending" ]
  # the verb exits 9: the post stays staged and post.sh exits 9
  post_reset
  _stub_verb 'exit 9'
  _tree_send
  [ "$status" -eq 9 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ -z "$output" ]
  [ "$(post_state 01 State)" = staged ]
  [ ! -e "$D/posts/01-comment.pending" ]
  [ "$(post_posts)" -eq 0 ]
}

@test "post: a marker with no URL is never sent again" {
  _seed 01 staged
  printf 'pid %s\nhost %s\n' "$(_dead_pid)" "$(uname -n)" > "$D/posts/01-comment.pending"
  post_send
  [ "$output" = "01 held post-unconfirmed" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$(post_state 01 Cause)" = post-unconfirmed ]
  [ -e "$D/posts/01-comment.pending" ]
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "post: a post another session is sending is refused, not held" {
  _seed 01 staged
  sleep 30 &
  local live=$! before
  printf 'pid %s\nhost %s\n' "$live" "$(uname -n)" > "$D/posts/01-comment.pending"
  before="$(_snap)"
  post_send
  kill "$live" 2>/dev/null || true
  _refused busy
  [[ "$stderr" == *"post 01"* ]]
  [ "$(_snap)" = "$before" ]
  [ "$(pg_gh_calls)" -eq 0 ]
  # the same marker with a dead pid holds
  printf 'pid %s\nhost %s\n' "$(_dead_pid)" "$(uname -n)" > "$D/posts/01-comment.pending"
  post_send
  [ "$output" = "01 held post-unconfirmed" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "post: the gate's lines reach the log and no name does" {
  _hit
  post_send
  [ "$(post_state 01 Cause)" = "names-hit hits=1 lines=3" ]
  grep -qE '^- [0-9-]+ [0-9:]+  improve: post 01 post-gate: names hold names-hit hits=1 lines=3$' "$CK"
  grep -qE '^- [0-9-]+ [0-9:]+  improve: post 01 held names-hit$' "$CK"
  post_clean
}
