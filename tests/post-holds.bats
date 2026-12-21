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
