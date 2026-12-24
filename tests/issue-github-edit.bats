#!/usr/bin/env bats
# bats file_tags=gitbash
# #967: the two verbs scripts/issue/github.sh gains for an issue body edit —
# issue-body (the raw read a base is saved from) and edit-body (the gated
# write). Tagged for the Git Bash shard: both compare bytes, and Git Bash's
# text tools mishandle a CR. Every test runs under pg_setup: its own DA_HOME
# and HOME, the gh-stub first on PATH, GH_HOST unset. No test writes to a real
# tracker. A CR fixture is written with printf to a file, never through $( … ).

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/post-gate-fixture'
load 'lib/trust-fixture'

setup() {
  pg_setup
  CUR="$BATS_TEST_TMPDIR/current.md"
}

# _body [<repo> [<num>]]: issue-body with stdout in $OUT, byte for byte.
OUT=""
_body() {
  OUT="$BATS_TEST_TMPDIR/out"
  run --separate-stderr bash -c 'out="$1"; shift; exec "$@" > "$out"' _ "$OUT" "$PG_GITHUB" issue-body "${1:-acme/widgets}" "${2:-7}"
  pg_lines_ok
}

# --- issue-body ---------------------------------------------------------------

@test "[gh issue-body] prints the stored body byte for byte" {
  local fmt n=0
  # CRLF with no final newline; a final newline; a lone CR; CR CR LF; non-ASCII.
  for fmt in 'one\r\ntwo' 'one\ntwo\n' 'one\rtwo\n' 'one\r\r\ntwo\n\n' 'caf\303\251 \342\200\224 x\n'; do
    # shellcheck disable=SC2059  # the format is the fixture
    printf "$fmt" > "$CUR"
    pg_issue_body "$CUR"
    rm -f "$GH_STUB_GATE_DIR/issue.gets" "$GH_STUB_ARGV_LOG"
    _body
    [ "$status" -eq 0 ] || { echo "rc=$status for $fmt: $stderr" >&2; false; }
    [ -z "$stderr" ]
    cmp "$CUR" "$OUT"
    [ "$(pg_gets)" -eq 1 ]
    [ "$(cat "$GH_STUB_ARGV_LOG")" = "[api] [--hostname] [github.com] [repos/acme/widgets/issues/7] GH_HOST=<unset>" ]
    n=$((n + 1))
  done
  [ "$n" -eq 5 ]
  # the host comes from the repo, with GH_HOST unset for the call.
  rm -f "$GH_STUB_ARGV_LOG"
  GH_HOST=github.com _body ghe.example/acme/widgets 12
  [ "$status" -eq 0 ]
  [ "$(cat "$GH_STUB_ARGV_LOG")" = "[api] [--hostname] [ghe.example] [repos/acme/widgets/issues/12] GH_HOST=<unset>" ]
}

@test "[gh issue-body] prints nothing for a null body" {
  local body
  for body in null '""'; do
    printf '{"html_url":"https://github.com/acme/widgets/issues/7","body":%s}\n' "$body" > "$GH_STUB_GATE_DIR/issue.json"
    _body
    [ "$status" -eq 0 ] || { echo "rc=$status for $body: $stderr" >&2; false; }
    [ ! -s "$OUT" ]
    [ -z "$stderr" ]
  done
}

@test "[gh issue-body] failures leave stdout empty and never exit 2" {
  # _fails <rc> <args…>
  _fails() {
    local want="$1"; shift
    pg_run "$PG_GITHUB" issue-body "$@"
    [ "$status" -eq "$want" ] || { echo "rc=$status, want $want, for: $*: $stderr" >&2; return 1; }
    [ -z "$output" ] || { echo "stdout for: $*" >&2; return 1; }
    [ -n "$stderr" ] || { echo "no stderr for: $*" >&2; return 1; }
  }
  local json
  printf 'a body\n' > "$CUR"; pg_issue_body "$CUR"
  _fails 1
  _fails 1 acme/widgets
  _fails 1 acme/widgets 7 extra
  _fails 1 acme/widgets ''
  _fails 1 acme/widgets 0
  _fails 1 acme/widgets 07
  _fails 1 acme/widgets 7x
  _fails 1 acme/widgets 12345678901
  _fails 1 acme 7
  _fails 1 a/b/c/d 7
  _fails 1 --file 7
  GH_HOST=ghe.example _fails 1 acme/widgets 7
  [ "$(pg_gh_calls)" -eq 0 ]
  echo 1 > "$GH_STUB_GATE_DIR/issue.rc"
  _fails 1 acme/widgets 7
  rm "$GH_STUB_GATE_DIR/issue.rc"
  # an answer that is not an issue
  for json in '[]' 'not json' '{}' '{"html_url":"https://github.com/acme/widgets/issues/7"}' \
              '{"html_url":"https://github.com/acme/widgets/issues/7","body":7}' '{"body":"x"}' \
              '{"html_url":"http://github.com/acme/widgets/issues/7","body":"x"}'; do
    printf '%s\n' "$json" > "$GH_STUB_GATE_DIR/issue.json"
    _fails 5 acme/widgets 7 || { echo "answer: $json" >&2; false; }
  done
}

@test "[gh issue-body] refuses under a trust policy in scope" {
  local repo
  printf 'a body\n' > "$CUR"; pg_issue_body "$CUR"
  trust_fixture_policy "$HOME/.config/devagent/trust"
  for repo in acme/widgets github.com/Acme/Widgets; do
    pg_run "$PG_GITHUB" issue-body "$repo" 7
    [ "$status" -eq 9 ] || { echo "rc=$status for $repo: $stderr" >&2; false; }
    [ -z "$output" ]
    [[ "$stderr" == *"trust: the raw body of $repo is not read under a trust policy; pull stages and screens the ticket"* ]]
  done
  [ "$(pg_gh_calls)" -eq 0 ]
  # a policy that does not load refuses as everywhere.
  printf 'scopes = [\n' > "$HOME/.config/devagent/trust/policy.toml"
  pg_run "$PG_GITHUB" issue-body acme/widgets 7
  [ "$status" -eq 9 ]
  [ -z "$output" ]
  [[ "$stderr" == *"trust: policy "* ]]
  [ "$(pg_gh_calls)" -eq 0 ]
  # control: a repo outside the policy's scopes is read.
  trust_fixture_policy "$HOME/.config/devagent/trust"
  _body acme/gadgets
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; false; }
  cmp "$CUR" "$OUT"
}
