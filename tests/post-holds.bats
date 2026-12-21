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
