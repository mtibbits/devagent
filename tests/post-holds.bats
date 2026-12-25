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
    "alpha Issue-7 --kind comment --target "$'ac\033[31mme/widgets#7'" ${f[*]}"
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
  POST="$BATS_TEST_TMPDIR/none.md" post_send
  _refused file
  RECORD="$BATS_TEST_TMPDIR" post_send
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
  local cut
  for cut in "rm" "truncate -s 5"; do
    post_reset
    _seed 01 staged
    $cut "$D/posts/01-comment.md"
    post_send
    [ "$status" -eq 0 ] || { echo "$cut: rc=$status: $stderr" >&2; false; }
    [ "$output" = "01 posted $POST_URL" ]
    [ ! -e "$D/posts/02-comment.state" ]
    cmp "$POST" "$D/posts/01-comment.md"
    [ "$(post_posts)" -eq 1 ]
  done
  # from its own staged copies, the originals being gone
  post_reset
  _seed 01 staged
  POST="$D/posts/01-comment.md" RECORD="$D/posts/01-comment.review.md" post_send
  [ "$output" = "01 posted $POST_URL" ] || { echo "rc=$status: $stderr" >&2; false; }
}

@test "post: the target is part of the key, and only a readable, known sidecar decides" {
  post_send
  POST_TARGET='acme/widgets#8' post_send
  [ "$output" = "02 posted ${POST_URL/7#/8#}" ] || { echo "rc=$status: $output $stderr" >&2; false; }
  # a sidecar another session has just created is empty: skipped, not a crash
  post_reset
  mkdir -p "$D/posts"
  : > "$D/posts/01-comment.state"
  post_send
  [ "$output" = "02 posted $POST_URL" ] || { echo "rc=$status: $output $stderr" >&2; false; }
  # a state this version does not know is refused, never sent again
  post_reset
  _seed 01 released
  post_send
  _refused state
  [ "$(pg_gh_calls)" -eq 0 ]
  skip_on_git_bash "a file with no read permission"
  skip_if_root
  post_reset
  _seed 01 posted
  chmod a-r "$D/posts/01-comment.state"
  post_send
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot read $D/posts/01-comment.state"* ]]
  [ "$(pg_gh_calls)" -eq 0 ]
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
  # a pipe whose reader has gone
  post_reset
  run --separate-stderr bash -c 'set -o pipefail; { sleep 1; exec "$0" alpha Issue-7 --kind comment --target "$1" --file "$2" --review "$3"; } | :' \
    "$POST_SH" "$POST_TARGET" "$POST" "$RECORD"
  [ "$status" -eq 0 ] || { echo "pipe: rc=$status: $stderr" >&2; false; }
  [ "$(post_state 01 State)" = posted ]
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
    POST_TARGET="$t" post_send
    _refused usage || { echo "target: $t" >&2; false; }
  done
  [ ! -e "$D/posts" ]
  [ "$(pg_gh_calls)" -eq 0 ]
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

# _tree_send: post_send through the _tree copy's post.sh.
_tree_send() { POST_SH="$TREE/scripts/post.sh" post_send; }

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
    [ "${output%%$'\n'*}" = "01 held cannot-run" ] || { echo "$b: rc=$status out=$output err=$stderr" >&2; false; }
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
  [ "${output%%$'\n'*}" = "01 held post-unconfirmed" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$(post_state 01 Cause)" = post-unconfirmed ]
  [ -e "$D/posts/01-comment.pending" ]
  [ "$(post_posts)" -eq 1 ]
  grep -qF 'may already be on the tracker, and no URL was recorded. What' "$D/questions/01-improve.md"
  [ "$(grep -c 'was not sent' "$D/questions/01-improve.md")" -eq 0 ]
  # gh exits 0 with no html_url: the verb's exit 5, the same cause.
  post_reset
  echo '{"id": 1}' > "$GH_STUB_GATE_DIR/comment.json"
  post_send
  [ "${output%%$'\n'*}" = "01 held post-unconfirmed" ] || { echo "rc=$status: $stderr" >&2; false; }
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
  [ "${output%%$'\n'*}" = "01 held cannot-run" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ ! -e "$D/posts/01-comment.pending" ]
  # the verb exits 9: the post stays staged and post.sh exits 9. While it ran,
  # the marker named this host and a live sender.
  post_reset
  _stub_verb "cp '$D/posts/01-comment.pending' '$BATS_TEST_TMPDIR/seen'; kill -0 \"\$(sed -n 's/^pid //p' '$BATS_TEST_TMPDIR/seen')\" || exit 2; exit 9"
  _tree_send
  [ "$status" -eq 9 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ -z "$output" ]
  [ "$(post_state 01 State)" = staged ]
  [ ! -e "$D/posts/01-comment.pending" ]
  [ "$(post_posts)" -eq 0 ]
  grep -qxF "host $(uname -n)" "$BATS_TEST_TMPDIR/seen"
}

@test "post: a marker with no URL is never sent again" {
  _seed 01 staged
  printf 'pid %s\nhost %s\n' "$(_dead_pid)" "$(uname -n)" > "$D/posts/01-comment.pending"
  post_send
  [ "${output%%$'\n'*}" = "01 held post-unconfirmed" ] || { echo "rc=$status: $stderr" >&2; false; }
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
  _refused busy
  [[ "$stderr" == *"post 01"* ]]
  [ "$(_snap)" = "$before" ]
  [ "$(pg_gh_calls)" -eq 0 ]
  # a pid of another host says nothing about this one's
  printf 'pid %s\nhost %s\n' "$live" "not-$(uname -n)" > "$D/posts/01-comment.pending"
  post_send
  kill "$live" 2>/dev/null || true
  [ "${output%%$'\n'*}" = "01 held post-unconfirmed" ] || { echo "rc=$status: $stderr" >&2; false; }
  post_reset
  _seed 01 staged
  # the same marker with a dead pid holds
  printf 'pid %s\nhost %s\n' "$(_dead_pid)" "$(uname -n)" > "$D/posts/01-comment.pending"
  post_send
  [ "${output%%$'\n'*}" = "01 held post-unconfirmed" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$(pg_gh_calls)" -eq 0 ]
}

# _shim <command> <body>: a wrapper of <command>, first on PATH in SHIM, that
# runs <body> and then the command. ${@: -1} is the target of an ln or mv.
_shim() {
  SHIM="$BATS_TEST_TMPDIR/shim-$1"
  mkdir -p "$SHIM"
  printf '%s\n' '#!/usr/bin/env bash' "$2" "exec \"$(command -v "$1")\" \"\$@\"" > "$SHIM/$1"
  chmod +x "$SHIM/$1"
}

@test "post: a post sent by another session just before the marker is not sent again" {
  # the other session's last writes land after this run read `staged`
  _seed 01 staged
  sed "s|^State:.*|State:       posted|; \$a Url:         $POST_URL" "$D/posts/01-comment.state" > "$BATS_TEST_TMPDIR/posted.state"
  _shim ln "[[ \"\${@: -1}\" != *.pending ]] || cp '$BATS_TEST_TMPDIR/posted.state' '$D/posts/01-comment.state'"
  PATH="$SHIM:$PATH" post_send
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 posted unchanged" ]
  [ "$(pg_gh_calls)" -eq 0 ]
  [ "$(post_state 01 Url)" = "$POST_URL" ]
  [ ! -e "$D/posts/01-comment.pending" ]
  # the other session takes the marker first: busy, and its marker stays
  post_reset
  _seed 01 staged
  _shim ln "[[ \"\${@: -1}\" != *.pending ]] || echo theirs > '$D/posts/01-comment.pending'"
  PATH="$SHIM:$PATH" post_send
  _refused busy
  [ "$(cat "$D/posts/01-comment.pending")" = theirs ]
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "post: a posted comment whose record cannot be written is never sent again" {
  _shim mv "if [[ \"\${@: -1}\" == *-comment.state && -e '$GH_STUB_GATE_DIR/comment.posts' ]]; then exit 1; fi"
  PATH="$SHIM:$PATH" post_send
  [ "$status" -eq 1 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ -z "$output" ]
  [[ "$stderr" == *"post 01 was posted at $POST_URL"* ]]
  [ -e "$D/posts/01-comment.pending" ]
  [ "$(post_state 01 State)" = staged ]
  post_send
  [ "${output%%$'\n'*}" = "01 held post-unconfirmed" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$(post_posts)" -eq 1 ]
}

@test "post: the gate's lines reach the log and no name does" {
  _hit
  post_send
  [ "$(post_state 01 Cause)" = "names-hit hits=1 lines=3" ]
  grep -qE '^- [0-9-]+ [0-9:]+  improve: post 01 post-gate: names hold names-hit hits=1 lines=3$' "$CK"
  grep -qE '^- [0-9-]+ [0-9:]+  improve: post 01 held names-hit$' "$CK"
  post_clean
}

# _ids <question file>: its option ids in order, the recommended one marked *.
_ids() {
  sed -nE 's/^- `([a-z0-9-]+)`( \(recommended\))? .*$/\1\2/p' "$1" \
    | sed 's/ (recommended)/*/' | tr '\n' ' ' | sed 's/ $//'
}

# _fresh: every knob of the options loop back to the fixture's.
_fresh() {
  post_reset
  unset PG_ALPHA_PUSH PG_EXTRA
  pg_config
  printf '%s\n' '# the fixture denylist' "$PG_SENTINEL" > "$PG_LIST"
  rm -f "$PG_RECORDED"
  rm -rf "$HOME/.config/devagent"
  printf '%s\n' '{"name":"widgets","owner":{"login":"acme","id":1001}}' > "$GH_STUB_GATE_DIR/repo.json"
  pg_post
  pg_record
  TREE=""
}

@test "post: each cause offers its options" {
  local cause want proj
  local -A ids=(
    [names-hit]='recompose* release drop'
    [review-missing]='recompose* drop' [review-stale]='recompose* drop' [review-blocking]='recompose* drop'
    [body-changed]='recompose* drop'
    [denylist-missing]='release* drop' [denylist-missing-unrecorded]='release* drop'
    [denylist-empty]='release* drop' [no-utf8-locale]='release* drop'
    [tracker-unavailable]='release* drop' [gate-error]='release* drop' [cannot-run]='release* drop'
    [denylist-moved]='release* drop'
    [unowned]='posted-by-hand* drop' [push-mr]='posted-by-hand* drop' [trust]='posted-by-hand* drop'
    [post-unconfirmed]='posted-by-hand* resend drop'
  )
  # the stub verb's hold lines, in the contract's form.
  local -A line=(
    [review-missing]='post-gate: review hold review-missing'
    [body-changed]='post-gate: base hold body-changed'
    [denylist-missing-unrecorded]='post-gate: names hold denylist-missing-unrecorded'
    [no-utf8-locale]='post-gate: names hold no-utf8-locale'
    [tracker-unavailable]='post-gate: tracker hold tracker-unavailable'
    [gate-error]='post-gate: names hold gate-error scan-failed'
    [denylist-moved]='post-gate: names hold denylist-moved'
  )
  # every cause of the gate's list, and post.sh's own two.
  [ "$(printf '%s\n' "${!ids[@]}" | sort)" = "$(bash -c '. "$1"; printf "%s\n" "${POST_GATE_CAUSES[@]}" cannot-run post-unconfirmed' _ "$PG" | sort)" ]
  for cause in "${!ids[@]}"; do
    _fresh
    proj=alpha
    case "$cause" in
      names-hit) _hit ;;
      review-stale) printf 'Another text.\n' > "$BATS_TEST_TMPDIR/other.md"; pg_record "$BATS_TEST_TMPDIR/other.md" ;;
      review-blocking) pg_record "$POST" "$RECORD" 1 ;;
      unowned) printf '%s\n' '{"name":"widgets","owner":{"login":"acme","id":2002}}' > "$GH_STUB_GATE_DIR/repo.json" ;;
      push-mr) PG_ALPHA_PUSH=false pg_config ;;
      trust)
        # beta, out of scope (its own tracker is unscoped), names the scoped repo.
        trust_fixture_policy "$HOME/.config/devagent/trust"
        PG_EXTRA=$'[project.beta.permissions]\npush_mr = true\n\n[project.beta.issue_source]\nbackend = "github"\nrepo = "acme/gadgets"' pg_config
        mkdir -p "$BATS_TEST_TMPDIR/devDoc/beta/Issue-7" "$BATS_TEST_TMPDIR/src/beta"
        cp "$CK" "$BATS_TEST_TMPDIR/devDoc/beta/Issue-7/checklist.md"
        proj=beta ;;
      denylist-missing) pg_resolved "$PG_LIST" > "$PG_RECORDED"; rm "$PG_LIST" ;;
      denylist-empty) : > "$PG_LIST" ;;
      cannot-run) _stub_verb 'exit 2' ;;
      post-unconfirmed) _stub_verb 'exit 1' ;;
      *) _stub_verb "echo '${line[$cause]}' >&2; exit $(pg_held)" ;;
    esac
    pg_run "${TREE:-$PLUGIN_ROOT}/scripts/post.sh" "$proj" Issue-7 --kind comment --target "$POST_TARGET" \
      --file "$POST" --review "$RECORD"
    [ "$status" -eq 3 ] || { echo "$cause: rc=$status out=$output err=$stderr" >&2; false; }
    [ "${output%%$'\n'*}" = "01 held $cause" ] || { echo "$cause: $output" >&2; false; }
    want="$BATS_TEST_TMPDIR/devDoc/$proj/Issue-7/questions/01-improve.md"
    [ "$(_ids "$want")" = "${ids[$cause]}" ] || { echo "$cause: got $(_ids "$want")" >&2; false; }
    grep -qxF 'posts/01-comment.md' "$want"
    rm -rf "$BATS_TEST_TMPDIR/devDoc/beta" "$TREE"
  done
}

@test "post: under a policy in scope a comment holds and is not written" {
  trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/acme/widgets"]' \
    'worker_identities = ["github:1001"]' "$TRUST_FIXTURE_QUARANTINE"
  PG_ALPHA_PUSH=$'true\ntransition_issue = true' pg_config
  trust_fixture_quarantine_shim
  post_send
  [ "$status" -eq 3 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "${output%%$'\n'*}" = "01 held trust" ]
  [ "$(post_state 01 Cause)" = trust ]
  [ "$(post_posts)" -eq 0 ]
}

@test "post: a hold whose notification line fails still binds its question" {
  pg_resolved "$PG_LIST" > "$PG_RECORDED"
  mkdir -p "$PG_NOTIFY"
  _hit
  DEVAGENT_UNATTENDED=1 post_send
  [ "$status" -eq "$(pg_held)" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ -f "$D/STUCK" ]
  [ "$(post_state 01 Question)" = "$(question_number_of "$D/STUCK")" ]
  [ -n "$(post_state 01 Question)" ]
}

# _crash: post.sh run by a launcher that records its pid, with a gh wrapper
# that runs the stub and then kills post.sh once a comment is recorded.
_crash() {
  local w="$BATS_TEST_TMPDIR/wrap"
  mkdir -p "$w"
  printf '%s\n' '#!/usr/bin/env bash' \
    "\"$STUB_BIN/gh\" \"\$@\"; rc=\$?" \
    "if [ -e \"$GH_STUB_GATE_DIR/comment.posts\" ]; then kill -9 \"\$(cat \"$BATS_TEST_TMPDIR/post.pid\")\"; fi" \
    'exit "$rc"' > "$w/gh"
  chmod +x "$w/gh"
  # TMPDIR: a killed post.sh leaves its private directory behind.
  run --separate-stderr env PATH="$w:$PATH" TMPDIR="$BATS_TEST_TMPDIR" bash -c 'echo "$$" > "$0"; exec "$@"' \
    "$BATS_TEST_TMPDIR/post.pid" "$POST_SH" alpha Issue-7 --kind comment --target "$POST_TARGET" \
    --file "$POST" --review "$RECORD"
  [ "$status" -eq 137 ] || { echo "crash: rc=$status: $stderr" >&2; return 1; }
  [ -e "$D/posts/01-comment.pending" ]
  [ -z "$(post_state 01 Url)" ]
  [ "$(post_state 01 State)" = staged ]
}

@test "post: a crash after the write holds post-unconfirmed and is not sent again" {
  _crash
  post_send
  [ "$status" -eq 3 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "${output%%$'\n'*}" = "01 held post-unconfirmed" ]
  [ "$(_ids "$D/questions/01-improve.md")" = 'posted-by-hand* resend drop' ]
  [ "$(post_posts)" -eq 1 ]
  [ "$(find "$D/questions" -name '*.md' | wc -l | tr -d ' ')" -eq 1 ]
  # unattended, from the same crash
  post_reset
  _crash
  DEVAGENT_UNATTENDED=1 post_send
  [ "$status" -eq "$(pg_held)" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$(_ids "$D/STUCK")" = 'posted-by-hand* resend drop' ]
  [ "$(post_posts)" -eq 1 ]
  [ "$(_events hold)" -eq 1 ]
}

@test "post: a second post of the step is refused while the first is held on a live question" {
  local mode
  for mode in interactive unattended; do
    post_reset
    _hit
    if [ "$mode" = unattended ]; then DEVAGENT_UNATTENDED=1 post_send; else post_send; fi
    [ "$(post_state 01 State)" = held ]
    pg_post "$BATS_TEST_TMPDIR/second.md"
    printf 'A second comment.\n' >> "$BATS_TEST_TMPDIR/second.md"
    pg_record "$BATS_TEST_TMPDIR/second.md" "$BATS_TEST_TMPDIR/second.review.md"
    if [ "$mode" = unattended ]; then export DEVAGENT_UNATTENDED=1; fi
    POST="$BATS_TEST_TMPDIR/second.md" RECORD="$BATS_TEST_TMPDIR/second.review.md" post_send
    unset DEVAGENT_UNATTENDED
    _refused step-held || { echo "$mode" >&2; false; }
    [[ "$stderr" == *"post 01"* ]]
    [ ! -e "$D/posts/02-comment.state" ]
  done
}

@test "post: a post is refused while the step's own question is unanswered" {
  local before
  _q "$BATS_TEST_TMPDIR/q.md"
  run --separate-stderr "$PLUGIN_ROOT/scripts/hold.sh" alpha Issue-7 --step improve --reason r \
    --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ]
  before="$(sha256sum "$D/questions/01-improve.md")"
  post_send
  _refused step-held
  [[ "$stderr" == *"question 01"* ]]
  [ "$(sha256sum "$D/questions/01-improve.md")" = "$before" ]
  [ ! -e "$D/posts" ]
  # the same question as a STUCK
  post_reset
  DEVAGENT_UNATTENDED=1 run --separate-stderr "$PLUGIN_ROOT/scripts/hold.sh" alpha Issue-7 --step improve \
    --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 0 ]
  before="$(sha256sum "$D/STUCK")"
  DEVAGENT_UNATTENDED=1 post_send
  _refused step-held
  [[ "$stderr" == *"question 01"* ]]
  [ "$(sha256sum "$D/STUCK")" = "$before" ]
  [ ! -e "$D/posts" ]
}

# _qfiles: the question files' names and checksums.
_qfiles() { find "$D" -maxdepth 2 \( -name STUCK -o -path '*/questions/*.md' \) -exec sha256sum {} + | sort; }

@test "post: the same text held again reports the hold and asks nothing new" {
  local before
  _hit
  post_send
  [ "$status" -eq 3 ]
  before="$(_qfiles)"
  post_send
  [ "$status" -eq 3 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 held names-hit
ASK: $D/questions/01-improve.md
  No answer in the session: hold.sh alpha Issue-7 --step improve --no-ask" ]
  [ "$(_qfiles)" = "$before" ]
  # once the answer is recorded: leak-held, and nothing is sent.
  run --separate-stderr post_answer 01 drop
  [ "$status" -eq 0 ] || { echo "answer: rc=$status: $stderr" >&2; false; }
  post_send
  [ "$status" -eq "$(pg_held)" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 held names-hit" ]
  [[ "$stderr" == *"question 01 is answered"* ]]
  [ "$(post_posts)" -eq 0 ]
  # unattended
  post_reset
  DEVAGENT_UNATTENDED=1 post_send
  [ "$status" -eq "$(pg_held)" ]
  before="$(_qfiles)"
  DEVAGENT_UNATTENDED=1 post_send
  [ "$status" -eq "$(pg_held)" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 held names-hit" ]
  [ "$(_qfiles)" = "$before" ]
  [ "$(_events hold)" -eq 1 ]
  # a post held with no question
  post_reset
  _seed 01 held
  printf '%-13s%s\n' Cause: 'names-hit hits=1 lines=3' >> "$D/posts/01-comment.state"
  post_send
  [ "$status" -eq 1 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 held names-hit" ]
  [ ! -e "$D/questions" ]
}

@test "post: a failed hold leaves the post held with no question" {
  printf 'Step:        2 draft\nReason:      fixture\n' > "$D/STUCK"
  _hit
  post_send
  [ "$status" -eq 1 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 held names-hit" ]
  [ "$(post_state 01 State)" = held ]
  [ -z "$(post_state 01 Question)" ]
  [[ "$stderr" == *"held with no question"* ]]
  post_send
  [ "$status" -eq 1 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 held names-hit" ]
}

@test "post: a STUCK that is not this post's is never bound" {
  _question_stuck improve 5
  sed -i 's/toy/alpha/g' "$D/STUCK"
  printf '\n## Answer\n\nOption:      a\n' >> "$D/STUCK"
  local before
  before="$(sha256sum "$D/STUCK")"
  _hit
  DEVAGENT_UNATTENDED=1 post_send
  [ "$status" -eq 1 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$(post_state 01 State)" = held ]
  [ -z "$(post_state 01 Question)" ]
  [ "$(sha256sum "$D/STUCK")" = "$before" ]
}

@test "post: the printed no-answer line turns the ask into a hold" {
  _hit
  post_send
  [ "$status" -eq 3 ]
  local cmd
  cmd="$(sed -n 's/^  No answer in the session: //p' <<<"$output")"
  [ "$cmd" = "hold.sh alpha Issue-7 --step improve --no-ask" ]
  # shellcheck disable=SC2086  # the printed line's words
  run --separate-stderr "$PLUGIN_ROOT/scripts/"$cmd
  [ "$status" -eq 0 ] || { echo "hold: rc=$status: $stderr" >&2; false; }
  [ -f "$D/STUCK" ]
  post_send
  [ "$status" -eq "$(pg_held)" ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "01 held names-hit" ]
  [ "$(post_state 01 Question)" = 01 ]
  [ "$(question_number_of "$D/STUCK")" = 01 ]
}

@test "post: the default-path canary trips a run that reads it" {
  PG_PATHS=none pg_config
  post_send
  [ "${output%%$'\n'*}" = "01 held names-hit" ] || { echo "rc=$status: $output $stderr" >&2; false; }
  [ "$(post_state 01 Cause)" = "names-hit hits=1 lines=1" ]
}

# _writer: post.sh's sidecar writers, their functions taken from the script as
# written (post.sh runs on load, so it is not sourced whole).
_writer() {
  local fn
  _lib
  . "$PLUGIN_ROOT/scripts/lib/io.sh"
  for fn in _refuse _paths _sidecar_lines _sidecar_write _stage; do
    eval "$(sed -n "/^$fn() {\$/,/^}\$/p" "$POST_SH")"
  done
  declare -gA POST_RULE=([posts-full]=full)
  step=improve kind=comment target="$POST_TARGET" sha="$ZEROS"
  posts_dir="$D/posts" sidecar="$D/posts/01-comment.state"
  mkdir -p "$posts_dir"
}

@test "post: a sidecar write that fails reports it and keeps the record" {
  _writer
  [ "$(type -t _sidecar_write)" = function ]
  _sidecar_write staged
  local before rc=0
  before="$(cat "$sidecar")"
  # every write fails (EFBIG): the held write must say so, and leave the
  # staged record as it was.
  ( trap '' XFSZ; ulimit -f 0; _sidecar_write held post-unconfirmed ) 2>/dev/null || rc=$?
  [ "$rc" -ne 0 ] || { echo "a failed write returned 0" >&2; false; }
  [ "$(cat "$sidecar")" = "$before" ]
  [ "$(post_state 01 State)" = staged ]
  # staging: the number is given back, and no other is tried
  rm "$sidecar"
  rc=0
  ( trap '' XFSZ; ulimit -f 0; _stage ) 2>/dev/null || rc=$?
  [ "$rc" -eq 1 ] || { echo "a failed stage returned $rc" >&2; false; }
  [ -z "$(ls -A "$posts_dir")" ]
}

@test "post: a staged post that holds over the step's live question writes no question" {
  local before mode
  _q "$BATS_TEST_TMPDIR/q.md"
  for mode in record stuck; do
    post_reset
    _hit
    _seed 01 staged
    if [ "$mode" = record ]; then
      run --separate-stderr "$PLUGIN_ROOT/scripts/hold.sh" alpha Issue-7 --step improve --reason r \
        --question-file "$BATS_TEST_TMPDIR/q.md"
      [ "$status" -eq 3 ]
    else
      DEVAGENT_UNATTENDED=1 run --separate-stderr "$PLUGIN_ROOT/scripts/hold.sh" alpha Issue-7 --step improve \
        --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
      [ "$status" -eq 0 ]
    fi
    before="$(_qfiles)"
    post_send
    [ "$status" -eq 1 ] || { echo "$mode: rc=$status: $stderr" >&2; false; }
    [ "$output" = "01 held names-hit" ]
    [ -z "$(post_state 01 Question)" ]
    [ "$(_qfiles)" = "$before" ]
  done
}

# _stub_hold <file> <rc>: a _tree copy whose hold.sh copies <file> to the
# issue's STUCK (when <file> is not -) and exits <rc>. Sets TREE.
_stub_hold() {
  _tree
  printf '%s\n' '#!/usr/bin/env bash' \
    "[ \"$1\" = - ] || cp \"$1\" \"$D/STUCK\"" "exit $2" > "$TREE/scripts/hold.sh"
  chmod +x "$TREE/scripts/hold.sh"
}

# _stuck_src <out> <step> <N> <evidence> [answered]: a rendered question STUCK.
_stuck_src() {
  ( _lib
    _q "$BATS_TEST_TMPDIR/sq.md"
    sed -i "s|^analysis/2026-11-20-improve.md\$|$4|" "$BATS_TEST_TMPDIR/sq.md"
    question_render "$BATS_TEST_TMPDIR/sq.md" alpha Issue-7 "$2" "$3" r "4 scope" 07 \
      2026-12-22T10:00:00-05:00 > "$1" )
  [ -z "${5:-}" ] || printf '\n## Answer\n\nOption:      a\n' >> "$1"
}

@test "post: a STUCK is bound only when it is this post's unanswered question of the step" {
  local s="$BATS_TEST_TMPDIR/stuck.src" leg
  for leg in ours foreign answered other-step; do
    post_reset
    _hit
    case "$leg" in
      ours) _stuck_src "$s" improve 5 posts/01-comment.md ;;
      foreign) _stuck_src "$s" improve 5 posts/09-comment.md ;;
      answered) _stuck_src "$s" improve 5 posts/01-comment.md answered ;;
      other-step) _stuck_src "$s" prune 6 posts/01-comment.md ;;
    esac
    _stub_hold "$s" 1
    _tree_send
    if [ "$leg" = ours ]; then
      [ "$status" -eq "$(pg_held)" ] || { echo "$leg: rc=$status: $stderr" >&2; false; }
      [ "$(post_state 01 Question)" = 07 ]
    else
      [ "$status" -eq 1 ] || { echo "$leg: rc=$status: $stderr" >&2; false; }
      [ -z "$(post_state 01 Question)" ] || { echo "$leg: bound" >&2; false; }
    fi
    rm -rf "$TREE"
  done
}

@test "post: a trust or quarantine code from hold.sh passes through" {
  local id
  for id in host try-later quarantine-refused; do
    post_reset
    _hit
    _stub_hold - "$(_code "$id")"
    _tree_send
    [ "$status" -eq "$(_code "$id")" ] || { echo "$id: rc=$status: $stderr" >&2; false; }
    [ "$output" = "01 held names-hit" ]
    rm -rf "$TREE"
  done
}

@test "post: of two matching posts, a posted one decides before a staged one" {
  _seed 01 staged
  _seed 02 posted
  post_send
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$output" = "02 posted unchanged" ]
  [ "$(pg_gh_calls)" -eq 0 ]
}

# --- body edits (#967) --------------------------------------------------------

@test "post: edit-body without --base, or a comment with one, is usage and stages nothing" {
  local before
  post_edit_texts
  before="$(_snap)"
  local -a f=(--target acme/widgets#7 --file "$POST" --review "$RECORD")
  pg_run "$POST_SH" alpha Issue-7 --kind edit-body "${f[@]}"
  _refused usage
  pg_run "$POST_SH" alpha Issue-7 --kind comment --base "$BASE" "${f[@]}"
  _refused usage
  pg_run "$POST_SH" alpha Issue-7 --kind edit-body --base "$BASE" --base "$BASE" "${f[@]}"
  _refused usage
  pg_run "$POST_SH" alpha Issue-7 --kind edit-body --base "" "${f[@]}"
  _refused usage
  pg_run "$POST_SH" alpha Issue-7 --kind edit-body "${f[@]}" --base
  _refused usage
  # a base that cannot be read has its own rule text.
  pg_run "$POST_SH" alpha Issue-7 --kind edit-body --base "$BATS_TEST_TMPDIR/no-such" "${f[@]}"
  _refused file
  [ "$stderr" = "post.sh: refused (file): --base must name a readable regular file" ]
  [ "$(_snap)" = "$before" ]
  [ "$(pg_gh_calls)" -eq 0 ]
  # control: the same edit with its base is sent.
  post_edit
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
}

@test "post: a changed body holds body-changed and offers recompose and drop" {
  local q
  post_edit_texts
  printf '%s\n' "$PG_CANARY marker" 'Another hand wrote this.' 'The last line.' > "$BATS_TEST_TMPDIR/cur.md"
  pg_issue_body "$BATS_TEST_TMPDIR/cur.md"
  post_edit
  [ "$status" -eq 3 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "${output%%$'\n'*}" = "01 held body-changed" ]
  [ "$(post_state 01 Cause edit-body)" = body-changed ]
  [ "$(post_state 01 Question edit-body)" = 01 ]
  q="$D/questions/01-improve.md"
  [ "$(_ids "$q")" = "recompose* drop" ]
  grep -qF "Post 01, an edit of the body of acme/widgets#7, was not sent: body-changed." "$q"
  grep -qxF 'The issue body is no longer the one this edit was made from: `body-changed`.' "$q"
  grep -qF 'Read the body again, rebuild the edit, review it afresh and post it as a new post; this post closes as superseded.' "$q"
  grep -qxF 'posts/01-edit-body.md' "$q"
  grep -qE '^- [0-9-]+ [0-9:]+  improve: edit 01 held body-changed$' "$CK"
  [ "$(pg_patches)" -eq 0 ]
  # the same edit again: nothing is read or sent.
  rm -f "$GH_STUB_ARGV_LOG"
  post_edit
  [ "$status" -eq 3 ]
  [ "${output%%$'\n'*}" = "01 held body-changed" ]
  [ "$(pg_gh_calls)" -eq 0 ]
  # another send while the question is live is refused, naming the edit.
  pg_post; pg_record
  post_send
  _refused step-held
  [[ "$stderr" == *"edit 01 is held on question 01"* ]]
}

@test "post: under a policy in scope a body edit holds and is not written" {
  post_edit_texts
  trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/acme/widgets"]' \
    'worker_identities = ["github:1001"]' "$TRUST_FIXTURE_QUARANTINE"
  PG_ALPHA_PUSH=$'true\ntransition_issue = true' pg_config
  trust_fixture_quarantine_shim
  post_edit
  [ "$status" -eq 3 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "${output%%$'\n'*}" = "01 held trust" ]
  [ "$(post_state 01 Cause edit-body)" = trust ]
  [ "$(pg_gets)" -eq 0 ]
  [ "$(pg_patches)" -eq 0 ]
}

@test "post: the base is part of an edit's identity" {
  post_edit_texts
  post_edit
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  rm -f "$GH_STUB_ARGV_LOG"
  post_edit
  [ "$status" -eq 0 ]
  [ "$output" = "01 posted unchanged" ]
  [ "$(pg_gh_calls)" -eq 0 ]
  # the same new text, rebuilt on a newer body, is another edit.
  printf '%s\n' "$PG_CANARY marker" 'A newer line.' 'The last line.' > "$BASE"
  pg_issue_body "$BASE"
  post_edit
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "${output%% *}" = 02 ]
  [ "$(pg_patches)" -eq 2 ]
  [ "$(post_state 02 Base-sha256 edit-body)" = "$("$PG" hash "$BASE")" ]
}

@test "post: a number is never shared by two kinds" {
  post_send
  [ "$status" -eq 0 ]
  [ -f "$D/posts/01-comment.state" ]
  post_edit_texts
  post_edit
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "${output%% *}" = 02 ]
  [ -f "$D/posts/02-edit-body.state" ]
  pg_post; printf 'Another comment.\n' >> "$POST"; pg_record
  post_send
  [ "$status" -eq 0 ]
  [ "${output%% *}" = 03 ]
  # the reverse: the first number is an edit's.
  post_reset
  post_edit_texts
  post_edit
  [ "${output%% *}" = 01 ]
  pg_post; pg_record
  post_send
  [ "${output%% *}" = 02 ]
}

@test "post: an edit with no text is refused and stages nothing" {
  local before
  post_edit_texts
  before="$(_snap)"
  printf ' \r\n\n' > "$POST"
  pg_record
  post_edit
  _refused file
  [ "$stderr" = "post.sh: refused (file): the --file of an edit must have text: without any it would clear the issue" ]
  [ "$(_snap)" = "$before" ]
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "post: an edit is sent from its staged copies" {
  local args="$BATS_TEST_TMPDIR/args"
  post_edit_texts
  _stub_verb "printf '%s\n' \"\$@\" > '$args'; exit 1" edit-body
  POST_SH="$TREE/scripts/post.sh" post_edit
  [ "$status" -eq 3 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "$(cat "$args")" = "edit-body
acme/widgets
7
--project
alpha
--issue
Issue-7
--file
$D/posts/01-edit-body.md
--base
$D/posts/01-edit-body.base.md
--review
$D/posts/01-edit-body.review.md" ] || { cat "$args" >&2; false; }
}

@test "post: an edit whose write is unconfirmed says edit, not comment" {
  local q="$D/questions/01-improve.md"
  post_edit_texts
  echo 1 > "$GH_STUB_GATE_DIR/issue.patch.rc"
  post_edit
  [ "$status" -eq 3 ] || { echo "rc=$status: $stderr" >&2; false; }
  [ "${output%%$'\n'*}" = "01 held post-unconfirmed" ]
  [ "$(_ids "$q")" = "posted-by-hand* resend drop" ]
  grep -qF 'The tracker may already hold this edit' "$q"
  grep -qF 'The edit is on the tracker; the post closes as posted-by-hand.' "$q"
  grep -qF 'The edit is not on the tracker; send it once more.' "$q"
  if grep -qi comment "$q"; then cat "$q" >&2; false; fi
  if grep -E '  improve: ' "$CK" | grep -q 'post 01'; then cat "$CK" >&2; false; fi
  [ "$(pg_patches)" -eq 1 ]
}
