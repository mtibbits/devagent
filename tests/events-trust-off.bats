#!/usr/bin/env bats
# #712 trust-off guard: the new read-only verbs (events, comment-records,
# whoami; #953's issue-fields) are added with no caller outside a trust
# policy. Two standing guards:
#   - a call-shape census over the caller surface, with a positive control
#     (a known caller verb, state-class) and a planted negative control;
#   - the gh-stub tripwire: a new-verb REST path exits 3 unless a test sets
#     GH_STUB_EVENTS_DIR, so any of the gh-stub consumers that reached one
#     would go red.

bats_require_minimum_version 1.5.0   # run --separate-stderr (the #966 stub rows)
load 'lib/bats-helpers'

# _trust_off_hits <root> [verb-alternation]: git grep the caller surface for a
# backend invocation whose verb argument is one of the new verbs, plus any
# reference to the record library. 0 = hit(s) printed, 1 = none, 2 = error.
# Call shape, not the bare word, so prose about "events" is not a hit.
# The backends themselves (scripts/issue) and the library are their homes.
# Allow-list a legitimate hit with one more ':!<path>' pathspec and a
# comment naming the path and the reason:
#   scripts/lib/trust.sh — #713 is whoami's first caller: trust_entry_check
#   runs it under a trust policy only (a no-policy run makes no call; pinned
#   by tests/trust-golden.bats).
#   scripts/lib/quarantine.sh — #714 reads events (and sources the record
#   library) only for an in-scope issue (TRUST_IN_SCOPE=1); out of scope the
#   guard checks the marker alone (pinned by tests/trust-golden.bats).
#   scripts/lib/sow.sh — #953's post-fetch reads (issue-fields, events,
#   events --kinds, comment-records) run only when TRUST_IN_SCOPE=1: every
#   reader returns 3 before any call out of scope (pinned by
#   tests/trust-golden.bats).
#   scripts/lib/post-gate.sh — #966: the leak gate's tracker check asks
#   whoami with trust OFF, to compare the repo owner's id with the account's
#   before a post (spec §9.1 names this caller). It runs only inside a gate
#   run, for a GitHub tracker whose owner is not in auto_post_owners.
#   scripts/lib/claim.sh — #719: the claim reads `events --kinds` coverage
#   through bc_events_coverage only for an in-scope ticket (claim_pull_guard
#   returns first out of scope; pinned by tests/trust-golden.bats).
# Not seen: a verb after an unquoted backend ($be events "$repo") and a
# Python subprocess call; the gh-stub tripwire covers a test that reaches one.
_TRUST_OFF_EXTRA_EXCLUDES=(':!scripts/lib/trust.sh' ':!scripts/lib/quarantine.sh' ':!scripts/lib/sow.sh' ':!scripts/lib/post-gate.sh' ':!scripts/lib/claim.sh')
_trust_off_hits() {
  local root="$1" verbs="${2:-events|comment-records|whoami|issue-fields}" re rc1=0 rc2=0
  re='(["'"'"')}]|\.sh)[[:space:]]+('"$verbs"')[[:space:]]+(["$]|--kinds)'
  # cd, not git -C: MSYS_NO_PATHCONV would also stop a /c/… root translating.
  cd "$root" || return 2
  MSYS_NO_PATHCONV=1 git grep -nE "$re" \
    -- scripts hooks commands skills agents templates ':!scripts/issue' ':!scripts/lib/issue-events.sh' \
       "${_TRUST_OFF_EXTRA_EXCLUDES[@]}" \
    || rc1=$?
  MSYS_NO_PATHCONV=1 git grep -nwE 'bc_events_coverage|issue-events' \
    -- scripts hooks commands skills agents templates ':!scripts/issue' ':!scripts/lib/issue-events.sh' \
       "${_TRUST_OFF_EXTRA_EXCLUDES[@]}" \
    || rc2=$?
  if [ "$rc1" -gt 1 ] || [ "$rc2" -gt 1 ]; then return 2; fi
  if [ "$rc1" -eq 0 ] || [ "$rc2" -eq 0 ]; then return 0; fi
  return 1
}

_stub_setup() {
  STUB_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUB_BIN"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$STUB_BIN/gh"
  chmod +x "$STUB_BIN/gh"
  unset GH_STUB_EVENTS_DIR
}

@test "trust-off: no caller surface invokes a new verb" {
  run _trust_off_hits "$PLUGIN_ROOT"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "trust-off: the census predicate sees a known caller verb" {
  run _trust_off_hits "$PLUGIN_ROOT" state-class
  [ "$status" -eq 0 ]
  # line-free: the caller's file plus its call text (a line pin goes stale).
  [[ "$output" == *"scripts/lib/depends.sh:"*"state-class"* ]]
}

@test "trust-off: a planted backend call reddens the census" {
  local r="$BATS_TEST_TMPDIR/r"
  mkdir -p "$r/scripts/issue"
  git -C "$r" init -q
  # shellcheck disable=SC2016  # literal shell text planted in a scratch repo
  printf '%s\n' '"$be" events "$repo" "$num"' > "$r/scripts/x.sh"
  # shellcheck disable=SC2016
  printf '%s\n' '"$be" events "$repo" "$num"' > "$r/scripts/issue/y.sh"
  git -C "$r" add -A
  run _trust_off_hits "$r"
  [ "$status" -eq 0 ]
  [[ "$output" == *"scripts/x.sh:1:"* ]]
  [[ "$output" != *"scripts/issue/y.sh"* ]]
}

@test "trust-off: a planted events --kinds call reddens the census" {
  local r="$BATS_TEST_TMPDIR/r"
  mkdir -p "$r/scripts"
  git -C "$r" init -q
  # shellcheck disable=SC2016  # literal shell text planted in a scratch repo
  printf '%s\n' '"$be" events --kinds "$repo"' > "$r/scripts/z.sh"
  git -C "$r" add -A
  run _trust_off_hits "$r"
  [ "$status" -eq 0 ]
  [[ "$output" == *"scripts/z.sh:1:"* ]]
}

@test "trust-off: each allow-listed home exists and carries a new-verb token" {
  # The census excludes these paths; an exclusion that names nothing (a
  # rename) would silently widen nothing and hide a typo (W266).
  local home
  for home in scripts/issue scripts/lib/issue-events.sh scripts/lib/trust.sh scripts/lib/sow.sh scripts/lib/post-gate.sh; do
    [ -e "$PLUGIN_ROOT/$home" ]
    run grep -rlwE 'events|comment-records|whoami|issue-fields' "$PLUGIN_ROOT/$home"
    [ "$status" -eq 0 ]
  done
}

@test "trust-off: the census finds trust.sh's whoami call without its exclusion" {
  # positive control for the #713 allow-list entry: the exclusion hides a real
  # hit, so dropping it must redden the census.
  _TRUST_OFF_EXTRA_EXCLUDES=()
  run _trust_off_hits "$PLUGIN_ROOT" whoami
  [ "$status" -eq 0 ]
  [[ "$output" == *"scripts/lib/trust.sh:"*"whoami"* ]]
}

@test "trust-off: the census finds sow.sh's calls without its exclusion" {
  # positive control for the #953 allow-list entry: sow.sh's issue-fields,
  # events and comment-records calls are real hits that only its exclusion hides.
  _TRUST_OFF_EXTRA_EXCLUDES=(':!scripts/lib/trust.sh' ':!scripts/lib/quarantine.sh' ':!scripts/lib/post-gate.sh' ':!scripts/lib/claim.sh')
  run _trust_off_hits "$PLUGIN_ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"scripts/lib/sow.sh:"*"issue-fields"* ]]
  [[ "$output" == *"scripts/lib/sow.sh:"*"comment-records"* ]]
  [[ "$output" == *"scripts/lib/sow.sh:"*" events "* ]]
  # Every hit is sow.sh's: pull.sh itself calls none of these verbs.
  [[ "$output" != *"scripts/pull.sh"* ]]
  [ -z "$(printf '%s\n' "$output" | grep -v '^scripts/lib/sow.sh:')" ]
}

@test "trust-off: the census finds post-gate.sh's whoami call without its exclusion" {
  # positive control for the #966 allow-list entry, the twin of the trust.sh
  # test above: the exclusion hides a real hit.
  _TRUST_OFF_EXTRA_EXCLUDES=(':!scripts/lib/trust.sh' ':!scripts/lib/quarantine.sh' ':!scripts/lib/sow.sh')
  run _trust_off_hits "$PLUGIN_ROOT" whoami
  [ "$status" -eq 0 ]
  [[ "$output" == *"scripts/lib/post-gate.sh:"*"whoami"* ]]
  [[ "$output" != *"scripts/lib/trust.sh:"* ]]
}

@test "gh-stub api: repos/<r> serves repo.json only under GH_STUB_GATE_DIR, and a comment POST exits 3 without it" {
  _stub_setup
  unset GH_STUB_GATE_DIR
  local d="$BATS_TEST_TMPDIR/gate" ev="$BATS_TEST_TMPDIR/ev" body="$BATS_TEST_TMPDIR/body.md"
  local post=(api --hostname github.com --method POST repos/o/r/issues/5/comments -F body=@-)
  mkdir -p "$d" "$ev"
  printf '%s\n' '{"owner":{"id":7,"login":"o"}}' > "$d/repo.json"
  printf 'line one\n\nline two, no final newline' > "$body"
  # --- the knob unset: every answer is today's ---
  run "$STUB_BIN/gh" api --hostname github.com repos/o/r
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
  run "$STUB_BIN/gh" "${post[@]}" < "$body"
  [ "$status" -eq 3 ]
  [[ "$output" == *"stub-gh: api: comment POST with GH_STUB_GATE_DIR unset"* ]]
  [ ! -e "$d/comment.posts" ]
  # with only the events knob, a POST is still not served (never as the list).
  printf '[]\n' > "$ev/comments.json"
  GH_STUB_EVENTS_DIR="$ev" run "$STUB_BIN/gh" "${post[@]}" < "$body"
  [ "$status" -eq 3 ]
  [ ! -e "$d/comment.posts" ]
  # --- GH_STUB_GATE_DIR set ---
  export GH_STUB_GATE_DIR="$d"
  run "$STUB_BIN/gh" api --hostname github.com repos/o/r
  [ "$status" -eq 0 ]
  [ "$output" = '{"owner":{"id":7,"login":"o"}}' ]
  echo 1 > "$d/repo.rc"; echo 'gh: HTTP 404' > "$d/repo.err"
  run "$STUB_BIN/gh" api --hostname github.com repos/o/r
  [ "$status" -eq 1 ]
  [[ "$output" == *"gh: HTTP 404"* ]]
  rm "$d/repo.json" "$d/repo.rc" "$d/repo.err"
  run "$STUB_BIN/gh" api --hostname github.com repos/o/r
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
  run --separate-stderr "$STUB_BIN/gh" "${post[@]}" < "$body"
  [ "$status" -eq 0 ]
  [ "$(jq -r .html_url <<<"$output")" = "https://github.com/o/r/issues/5#issuecomment-1" ]
  cmp "$body" "$d/comment.body"
  [ "$(grep -c '' "$d/comment.posts")" -eq 1 ]
  run "$STUB_BIN/gh" "${post[@]}" <<<"second"
  [ "$status" -eq 0 ]
  [ "$(grep -c '' "$d/comment.posts")" -eq 2 ]
  [ "$(cat "$d/comment.body")" = second ]
  printf '%s\n' '{"message":"no url here"}' > "$d/comment.json"
  echo 1 > "$d/comment.rc"; echo 'gh: HTTP 502' > "$d/comment.err"
  run --separate-stderr "$STUB_BIN/gh" "${post[@]}" <<<"third"
  [ "$status" -eq 1 ]
  [ "$output" = '{"message":"no url here"}' ]
  [[ "$stderr" == *"gh: HTTP 502"* ]]
  [ "$(grep -c '' "$d/comment.posts")" -eq 3 ]
  # a POST that is not the comment write, or does not send the body on stdin, is a stub failure.
  rm "$d/comment.json" "$d/comment.rc" "$d/comment.err"
  run "$STUB_BIN/gh" api --hostname github.com --method POST repos/o/r/issues/5/comments -f body=inline
  [ "$status" -eq 3 ]
  run "$STUB_BIN/gh" api --hostname github.com --method POST repos/o/r/issues <<<"x"
  [ "$status" -eq 3 ]
  [ "$(grep -c '' "$d/comment.posts")" -eq 3 ]
  # --- both knobs: the POST is the write, the paginated GET is still the list ---
  export GH_STUB_EVENTS_DIR="$ev"
  run "$STUB_BIN/gh" api --hostname github.com --paginate "repos/o/r/issues/5/comments?per_page=100"
  [ "$status" -eq 0 ]
  [ "$output" = "[]" ]
  [ "$(grep -c '' "$d/comment.posts")" -eq 3 ]
  run "$STUB_BIN/gh" "${post[@]}" <<<"fourth"
  [ "$status" -eq 0 ]
  [ "$(grep -c '' "$d/comment.posts")" -eq 4 ]
  [ "$(cat "$d/comment.body")" = fourth ]
}

@test "gh-stub api: an issue GET and a body PATCH are served only under GH_STUB_GATE_DIR" {
  _stub_setup
  unset GH_STUB_GATE_DIR
  local d="$BATS_TEST_TMPDIR/gate" ev="$BATS_TEST_TMPDIR/ev" body="$BATS_TEST_TMPDIR/body.md"
  local get=(api --hostname github.com repos/o/r/issues/5)
  local patch=(api --hostname github.com --method PATCH repos/o/r/issues/5 -F body=@-)
  mkdir -p "$d" "$ev"
  printf 'new one\r\n\nnew two \303\251, no final newline' > "$body"
  # --- the knob unset: neither is served ---
  run "$STUB_BIN/gh" "${get[@]}"
  [ "$status" -eq 3 ]
  [[ "$output" == *"stub-gh: api: issue GET with GH_STUB_GATE_DIR unset"* ]]
  run "$STUB_BIN/gh" "${patch[@]}" < "$body"
  [ "$status" -eq 3 ]
  [[ "$output" == *"stub-gh: api: issue PATCH with GH_STUB_GATE_DIR unset"* ]]
  # --- GH_STUB_GATE_DIR set ---
  export GH_STUB_GATE_DIR="$d"
  run "$STUB_BIN/gh" "${get[@]}"                      # no payload: a stub failure
  [ "$status" -eq 3 ]
  rm -f "$d/issue.gets"
  printf '%s\n' '{"html_url":"https://github.com/o/r/issues/5","body":"every"}' > "$d/issue.json"
  printf '%s\n' '{"html_url":"https://github.com/o/r/issues/5","body":"second"}' > "$d/issue.2.json"
  run "$STUB_BIN/gh" "${get[@]}"
  [ "$status" -eq 0 ]
  [ "$(jq -r .body <<<"$output")" = every ]
  run "$STUB_BIN/gh" "${get[@]}"
  [ "$status" -eq 0 ]
  [ "$(jq -r .body <<<"$output")" = second ]
  [ "$(grep -c '' "$d/issue.gets")" -eq 2 ]
  echo 1 > "$d/issue.3.rc"
  run "$STUB_BIN/gh" "${get[@]}"
  [ "$status" -eq 1 ]
  # a PATCH stores stdin byte for byte, and every later GET returns it.
  printf '%s\n' '{"html_url":"https://github.com/o/r/issues/5","body":"stale"}' > "$d/issue.4.json"
  run "$STUB_BIN/gh" "${patch[@]}" < "$body"
  [ "$status" -eq 0 ]
  [ "$(jq -r .html_url <<<"$output")" = "https://github.com/o/r/issues/5" ]
  cmp "$body" "$d/issue.body"
  [ "$(grep -c '' "$d/issue.patches")" -eq 1 ]
  "$STUB_BIN/gh" "${get[@]}" > "$BATS_TEST_TMPDIR/got.json"
  python3 -c 'import json, sys
sys.exit(json.load(open(sys.argv[1], "rb"))["body"].encode() != open(sys.argv[2], "rb").read())' \
    "$BATS_TEST_TMPDIR/got.json" "$body"
  # a PATCH that fails after the write: the body is recorded all the same.
  echo 1 > "$d/issue.patch.rc"
  run "$STUB_BIN/gh" "${patch[@]}" <<<"after the failure"
  [ "$status" -eq 1 ]
  rm "$d/issue.patch.rc"
  run "$STUB_BIN/gh" "${get[@]}"
  [ "$(jq -r .body <<<"$output")" = "after the failure" ]
  printf '%s\n' '{"message":"no url"}' > "$d/issue.patch.json"
  run "$STUB_BIN/gh" "${patch[@]}" <<<"x"
  [ "$status" -eq 0 ]
  [ "$output" = '{"message":"no url"}' ]
  # a PATCH that does not send the body on stdin, or is on another path.
  run "$STUB_BIN/gh" api --hostname github.com --method PATCH repos/o/r/issues/5 -f body=x
  [ "$status" -eq 3 ]
  run "$STUB_BIN/gh" api --hostname github.com --method PATCH repos/o/r/issues/comments/5 -F body=@- <<<"x"
  [ "$status" -eq 3 ]
  [ "$(grep -c '' "$d/issue.patches")" -eq 3 ]
  # the comment POST and the paginated comment list answer as before.
  run "$STUB_BIN/gh" api --hostname github.com --method POST repos/o/r/issues/5/comments -F body=@- <<<"c"
  [ "$status" -eq 0 ]
  [ "$(cat "$d/comment.body")" = c ]
  printf '[]\n' > "$ev/comments.json"
  GH_STUB_EVENTS_DIR="$ev" run "$STUB_BIN/gh" api --hostname github.com --paginate "repos/o/r/issues/5/comments?per_page=100"
  [ "$status" -eq 0 ]
  [ "$output" = "[]" ]
}

@test "gh-stub api: an unknown path exits 3 naming it" {
  _stub_setup
  run "$STUB_BIN/gh" api --hostname github.com repos/o/r/pulls/1/reviews
  [ "$status" -eq 3 ]
  [[ "$output" == *"stub-gh: api: unknown path repos/o/r/pulls/1/reviews"* ]]
}

@test "gh-stub api: branches, repos/<r> and pulls comments keep their answers" {
  _stub_setup
  run "$STUB_BIN/gh" api repos/o/r/branches/feat/x
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
  run "$STUB_BIN/gh" api repos/o/r --jq .default_branch
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
  run "$STUB_BIN/gh" api --hostname github.com --paginate "repos/o/r/pulls/7/comments?per_page=100" --jq '.[]'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run "$STUB_BIN/gh" api --hostname github.com --paginate "repos/o/r/pulls/7/comments?per_page=100" --jq 'length'
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test "gh-stub api: each new-verb path exits 3 while GH_STUB_EVENTS_DIR is unset" {
  _stub_setup
  local p
  for p in "repos/o/r/issues/5/events?per_page=100" "repos/o/r/issues/5/comments?per_page=100" user; do
    run "$STUB_BIN/gh" api --hostname github.com --paginate "$p"
    [ "$status" -eq 3 ]
    [[ "$output" == *"new-verb call with GH_STUB_EVENTS_DIR unset: ${p%%\?*}"* ]]
  done
}

@test "gh-stub api: events and comments without --paginate exit 3" {
  _stub_setup
  export GH_STUB_EVENTS_DIR="$BATS_TEST_TMPDIR/ev"
  mkdir -p "$GH_STUB_EVENTS_DIR"
  echo '[]' > "$GH_STUB_EVENTS_DIR/events.json"
  echo '[]' > "$GH_STUB_EVENTS_DIR/comments.json"
  run "$STUB_BIN/gh" api --hostname github.com "repos/o/r/issues/5/events?per_page=100"
  [ "$status" -eq 3 ]
  [[ "$output" == *"without --paginate"* ]]
  run "$STUB_BIN/gh" api --hostname github.com "repos/o/r/issues/5/comments?per_page=100"
  [ "$status" -eq 3 ]
  [[ "$output" == *"without --paginate"* ]]
  run "$STUB_BIN/gh" api --hostname github.com --paginate "repos/o/r/issues/5/events?per_page=100"
  [ "$status" -eq 0 ]
  [ "$output" = "[]" ]
}

@test "gh-stub api: api and api graphql both log argv with GH_HOST" {
  _stub_setup
  export GH_STUB_ARGV_LOG="$BATS_TEST_TMPDIR/argv"
  export GH_STUB_GRAPHQL_DIR="$BATS_TEST_TMPDIR/gql"
  export GH_STUB_GRAPHQL_COUNT="$BATS_TEST_TMPDIR/count"
  mkdir -p "$GH_STUB_GRAPHQL_DIR"
  echo '{}' > "$GH_STUB_GRAPHQL_DIR/1.json"
  ( unset GH_HOST; "$STUB_BIN/gh" api repos/o/r >/dev/null )
  GH_HOST=ghe.example "$STUB_BIN/gh" api graphql --hostname x -f query=q >/dev/null
  run cat "$GH_STUB_ARGV_LOG"
  [ "${lines[0]}" = "[api] [repos/o/r] GH_HOST=<unset>" ]
  [ "${lines[1]}" = "[api] [graphql] [--hostname] [x] [-f] [query=q] GH_HOST=ghe.example" ]
  [ "${#lines[@]}" -eq 2 ]
}

@test "trust-off tripwire fires through the backend" {
  _stub_setup
  export PATH="$STUB_BIN:$PATH"
  bats_require_minimum_version 1.5.0
  run --separate-stderr "$PLUGIN_ROOT/scripts/issue/github.sh" whoami foo/bar
  # #713: the stub's assertion exit prints no HTTP status line, which whoami
  # reads as could-not-run (75); the tripwire is the stderr line below.
  [ "$status" -eq 75 ]
  [ -z "$output" ]
  [[ "$stderr" == *"stub-gh: new-verb call with GH_STUB_EVENTS_DIR unset: user"* ]]
}
