#!/usr/bin/env bats
bats_require_minimum_version 1.5.0   # #782: run --separate-stderr for mr-checks' bare reason
load 'helpers/common'

setup() { devagent_test_setup; }
teardown() { devagent_test_teardown; }

@test "code/github.sh push-branch invokes git push remote branch" {
    devagent_stub git ""
    run "$DEVAGENT_ROOT/scripts/code/github.sh" push-branch origin fix/1-foo
    [ "$status" -eq 0 ]
    devagent_assert_logged "git push --set-upstream origin fix/1-foo"
}

@test "code/github.sh create-mr calls gh pr create with body file" {
    devagent_stub gh "https://github.com/acme/testproj/pull/42"
    body="$DEVAGENT_TMP/body.md"
    echo "the body" > "$body"
    run "$DEVAGENT_ROOT/scripts/code/github.sh" create-mr acme/testproj "T" "$body" feat/1 main
    [ "$status" -eq 0 ]
    [ "$output" = "https://github.com/acme/testproj/pull/42" ]
    devagent_assert_logged "gh pr create --repo acme/testproj --title T --body-file $body --head feat/1 --base main"
}

@test "code/github.sh create-mr --draft adds --draft flag" {
    devagent_stub gh "https://github.com/acme/testproj/pull/43"
    body="$DEVAGENT_TMP/body.md"
    echo "the body" > "$body"
    run "$DEVAGENT_ROOT/scripts/code/github.sh" create-mr acme/testproj "T" "$body" feat/1 main --draft
    [ "$status" -eq 0 ]
    devagent_assert_logged "--draft"
}

@test "code/github.sh mr-state queries gh and prints state" {
    devagent_stub gh "open"
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-state https://github.com/acme/testproj/pull/42
    [ "$status" -eq 0 ]
    [ "$output" = "open" ]
    devagent_assert_logged "gh pr view https://github.com/acme/testproj/pull/42 --json state --jq .state"
}

# #84: gh stub that emulates `--jq` by piping $GH_STUB_JSON (`pr view`) or
# $GH_STUB_API_JSON (`api`, #592) through real jq. jq 1.7 stands in for gh's
# built-in gojq: byte-identity was validated against real gh 2.45.0 for the #84
# conversation filter (Issue-84 analysis/); the #592 review/inline filters
# (`def entry($…)`, `@base64`, `tostring`, `if … then … end`) only by a live
# read-only smoke on gnuradio/volk#878 (Issue-592 actualWork).
_jq_gh_stub() {
    cat > "$DEVAGENT_STUB_BIN/gh" <<STUB
#!/usr/bin/env bash
printf 'gh' >> "$DEVAGENT_STUB_LOG"
for a in "\$@"; do printf ' %s' "\$a" >> "$DEVAGENT_STUB_LOG"; done
printf '\n' >> "$DEVAGENT_STUB_LOG"
filter=""; prev=""
for a in "\$@"; do [ "\$prev" = "--jq" ] && filter="\$a"; prev="\$a"; done
[ -n "\$filter" ] || { echo "stub-gh: no --jq filter seen" >&2; exit 1; }
if [ "\$1" = api ]; then
    [ "\${GH_STUB_API_RC:-0}" -eq 0 ] || { echo "HTTP 403" >&2; exit "\$GH_STUB_API_RC"; }
    printf '%s' "\${GH_STUB_API_JSON:-[]}" | jq -r "\$filter"
else
    [ "\${GH_STUB_PR_RC:-0}" -eq 0 ] || { echo "GraphQL: Could not resolve to a PullRequest" >&2; exit "\$GH_STUB_PR_RC"; }
    printf '%s' "\$GH_STUB_JSON" | jq -r "\$filter"
fi
STUB
    chmod +x "$DEVAGENT_STUB_BIN/gh"
}

@test "code/github.sh mr-comments emits §9.3 shape from --json comments (#84)" {
    _jq_gh_stub
    export GH_STUB_JSON='{"comments":[{"author":{"login":"reviewer"},"createdAt":"2026-06-12T10:00:00Z","body":"Looks good"},{"author":{"login":"alice"},"createdAt":"2026-06-11T09:00:00Z","body":"One nit"}]}'
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42
    [ "$status" -eq 0 ]
    # Needle deliberately stops at --jq: the filter body is an implementation
    # detail tests must not pin verbatim (multiline filter shares the log line).
    devagent_assert_logged "gh pr view https://github.com/acme/testproj/pull/42 --json comments,reviews --jq"
    [[ "$output" == *"## Comments (2)"* ]]
    [[ "$output" == *"### @reviewer · 2026-06-12"* ]]
    [[ "$output" == *"### @alice · 2026-06-11"* ]]
    [[ "$output" == *"Looks good"* ]]
}

@test "code/github.sh mr-comments emits empty header for zero comments (#84)" {
    _jq_gh_stub
    export GH_STUB_JSON='{"comments":[]}'
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42
    [ "$status" -eq 0 ]
    [[ "$output" == *"## Comments (0)"* ]]
    [[ "$output" != *"### @"* ]]
}

@test "code/github.sh mr-comments propagates gh failure (#84)" {
    devagent_stub gh "" 1
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42
    [ "$status" -ne 0 ]
}

@test "code/github.sh merge-mr defaults to squash" {
    devagent_stub gh ""
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr https://github.com/acme/testproj/pull/42
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh pr merge https://github.com/acme/testproj/pull/42 --squash"
}

@test "code/github.sh merge-mr --method merge passes --merge" {
    devagent_stub gh ""
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr https://github.com/acme/testproj/pull/42 --method merge
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh pr merge https://github.com/acme/testproj/pull/42 --merge"
}

@test "code/github.sh merge-mr --method rebase passes --rebase" {
    devagent_stub gh ""
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr https://github.com/acme/testproj/pull/42 --method rebase
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh pr merge https://github.com/acme/testproj/pull/42 --rebase"
}

@test "code/github.sh merge-mr rejects unknown --method" {
    devagent_stub gh ""
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr https://github.com/acme/testproj/pull/42 --method nonsense
    [ "$status" -ne 0 ]
}

@test "code/github.sh branch-exists returns 0 when present, 1 on a real HTTP 404 (#41, #85)" {
    cat > "$DEVAGENT_TMP/gh" <<'EOF'
#!/usr/bin/env bash
# Two endpoints (#243): the branch probe `api repos/<repo>/branches/<branch>`
# (0 iff it ends in /present, else a real "Branch not found (HTTP 404)"), and
# the repo-readability probe `api repos/<repo>` (no /branches/) which succeeds
# here — this repo IS readable, so an absent branch is a genuine rc 1, not rc 2.
case "$*" in
  *"branches/present") exit 0 ;;
  *"branches/"*)       echo "gh: Branch not found (HTTP 404)" >&2; exit 1 ;;
  *)                   exit 0 ;;   # repo-readability probe: readable
esac
EOF
    chmod +x "$DEVAGENT_TMP/gh"
    DEVAGENT_GH="$DEVAGENT_TMP/gh" run bash "$DEVAGENT_ROOT/scripts/code/github.sh" branch-exists me/repo present
    [ "$status" -eq 0 ]
    DEVAGENT_GH="$DEVAGENT_TMP/gh" run bash "$DEVAGENT_ROOT/scripts/code/github.sh" branch-exists me/repo absent
    [ "$status" -eq 1 ]
}

@test "code/github.sh branch-exists exits 2 when a 404 masks an unreadable private repo (#243)" {
    # GitHub returns HTTP 404 for an AUTHORIZATION failure on a private repo (it
    # hides existence rather than 403). A branch-endpoint 404 is "branch absent"
    # only if the repo itself is readable; when the repo probe also 404s (token
    # can't read the repo at all), branch-exists must fail closed to rc 2 — never
    # rc 1 — so ship.sh does not silently drop a live parent base.
    cat > "$DEVAGENT_TMP/gh" <<'EOF'
#!/usr/bin/env bash
# Token cannot read the repo: every endpoint (branch probe AND repo probe) 404s.
echo "gh: Not Found (HTTP 404)" >&2
exit 1
EOF
    chmod +x "$DEVAGENT_TMP/gh"
    DEVAGENT_GH="$DEVAGENT_TMP/gh" run bash "$DEVAGENT_ROOT/scripts/code/github.sh" branch-exists me/private feat/x
    [ "$status" -eq 2 ]
}

@test "code/github.sh branch-exists exits 2 (can't determine) on a network failure, not 1 (#85)" {
    # A transient (no "HTTP 404" in the error) must NOT read as "absent" (1) —
    # ship.sh treats rc 1 as confirmed-absent and would discard the parent base.
    cat > "$DEVAGENT_TMP/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh: error connecting to api.github.com" >&2
exit 1
EOF
    chmod +x "$DEVAGENT_TMP/gh"
    DEVAGENT_GH="$DEVAGENT_TMP/gh" run bash "$DEVAGENT_ROOT/scripts/code/github.sh" branch-exists me/repo whatever
    [ "$status" -eq 2 ]
    # #269: rc 2 carries a network-classified diagnostic on stderr.
    echo "$output" | grep -qi "network"
}

@test "code/github.sh branch-exists exits 2 on a 403 rate-limit, not 1 (#85); rate-limit diagnosed (#269)" {
    cat > "$DEVAGENT_TMP/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh: API rate limit exceeded (HTTP 403)" >&2
exit 1
EOF
    chmod +x "$DEVAGENT_TMP/gh"
    DEVAGENT_GH="$DEVAGENT_TMP/gh" run bash "$DEVAGENT_ROOT/scripts/code/github.sh" branch-exists me/repo whatever
    [ "$status" -eq 2 ]
    # #269: a 403 that names a rate limit must read as rate-limit, never auth.
    echo "$output" | grep -qi "rate-limited"
    run grep -qi "authentication" <<<"$output"
    [ "$status" -ne 0 ]
}

@test "code/github.sh branch-exists exits 2 on an auth failure, distinctly diagnosed (#269)" {
    # A 401/403 with NO rate-limit text is an auth/authz problem (bad/under-scoped
    # token). Both the branch probe and the repo probe fail the same way.
    cat > "$DEVAGENT_TMP/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh: HTTP 401: Bad credentials" >&2
exit 1
EOF
    chmod +x "$DEVAGENT_TMP/gh"
    DEVAGENT_GH="$DEVAGENT_TMP/gh" run bash "$DEVAGENT_ROOT/scripts/code/github.sh" branch-exists me/repo whatever
    [ "$status" -eq 2 ]
    echo "$output" | grep -qi "authentication"
    run grep -qi "network" <<<"$output"
    [ "$status" -ne 0 ]
}

@test "code/github.sh merged-pr-head exits 0 when a merged PR has the head, 1 when none (#154)" {
    # Stub gh's `pr list … --jq length`: echo the count of merged PRs for the head.
    cat > "$DEVAGENT_TMP/gh" <<'EOF'
#!/usr/bin/env bash
head=""
while [ $# -gt 0 ]; do [ "$1" = "--head" ] && head="$2"; shift; done
[ "$head" = "dead" ] && { echo 1; exit 0; }   # a merged PR has this head
echo 0; exit 0                                  # no merged PR
EOF
    chmod +x "$DEVAGENT_TMP/gh"
    DEVAGENT_GH="$DEVAGENT_TMP/gh" run bash "$DEVAGENT_ROOT/scripts/code/github.sh" merged-pr-head me/repo dead
    [ "$status" -eq 0 ]
    DEVAGENT_GH="$DEVAGENT_TMP/gh" run bash "$DEVAGENT_ROOT/scripts/code/github.sh" merged-pr-head me/repo live
    [ "$status" -eq 1 ]
}

@test "code/github.sh merged-pr-head exits >=2 (can't determine) when gh errors (#154)" {
    # gh failure (auth/network/bad repo) must NOT read as "no merged PR" — it is
    # "can't determine", so ship.sh leaves the parent base unchanged (fail-open).
    cat > "$DEVAGENT_TMP/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh: network error" >&2; exit 1
EOF
    chmod +x "$DEVAGENT_TMP/gh"
    DEVAGENT_GH="$DEVAGENT_TMP/gh" run bash "$DEVAGENT_ROOT/scripts/code/github.sh" merged-pr-head me/repo whatever
    [ "$status" -ge 2 ]
}

@test "code/github.sh merged-pr-head treats empty/non-numeric stdout as can't-determine, not none (#154)" {
    # gh exits 0 but prints nothing (or a stray notice): an unparseable count is NOT
    # "no merged PR" (rc 1) — it is "can't determine" (rc >= 2), so ship leaves the
    # parent base unchanged rather than trusting an unprovable parent as live.
    cat > "$DEVAGENT_TMP/gh" <<'EOF'
#!/usr/bin/env bash
exit 0      # success, but no stdout at all
EOF
    chmod +x "$DEVAGENT_TMP/gh"
    DEVAGENT_GH="$DEVAGENT_TMP/gh" run bash "$DEVAGENT_ROOT/scripts/code/github.sh" merged-pr-head me/repo whatever
    [ "$status" -ge 2 ]
}

@test "code/github.sh mr-comments conversation-only output is byte-identical to the #84 filter (#592 AC3)" {
    _jq_gh_stub
    GH_STUB_JSON="$(cat "$BATS_TEST_DIRNAME/fixtures/code-github/mr-comments-conversation.json")"
    export GH_STUB_JSON
    "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42 > "$DEVAGENT_TMP/out"
    cmp "$DEVAGENT_TMP/out" "$BATS_TEST_DIRNAME/fixtures/code-github/mr-comments-conversation.golden"
}

@test "code/github.sh mr-comments empty output is byte-exact (#592)" {
    _jq_gh_stub
    export GH_STUB_JSON='{"comments":[],"reviews":[]}'
    "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42 > "$DEVAGENT_TMP/out"
    printf '## Comments (0)\n\n' | cmp - "$DEVAGENT_TMP/out"
}

@test "code/github.sh mr-comments surfaces an inline comment when there are no conversation comments (#592)" {
    _jq_gh_stub
    export GH_STUB_JSON='{"comments":[],"reviews":[{"author":{"login":"jdemel"},"state":"COMMENTED","submittedAt":"2026-09-11T19:24:51Z","body":""}]}'
    export GH_STUB_API_JSON='[{"user":{"login":"jdemel"},"created_at":"2026-09-11T19:24:33Z","path":"kernels/volk/x.h","line":324,"original_line":334,"body":"Use the fast path here."}]'
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42
    [ "$status" -eq 0 ]
    [[ "$output" == *"## Comments (1)"* ]]
    [[ "$output" == *"### @jdemel · 2026-09-11 · kernels/volk/x.h:324"* ]]
    [[ "$output" == *"Use the fast path here."* ]]
    [[ "$output" != *"review:"* ]]          # empty COMMENTED container is dropped
    [ "$(grep -c '^### @' <<<"$output")" -eq 1 ]
    devagent_assert_logged "gh api --hostname github.com --paginate repos/acme/testproj/pulls/42/comments?per_page=100 --jq"
}

@test "code/github.sh mr-comments review entries carry their verdict; COMMENTED containers and PENDING are dropped (#592)" {
    _jq_gh_stub
    export GH_STUB_JSON='{"comments":[{"author":{"login":"alice"},"createdAt":"2026-06-10T00:00:00Z","body":"conv"}],"reviews":[{"author":{"login":"bob"},"state":"CHANGES_REQUESTED","submittedAt":"2026-06-11T00:00:00Z","body":"split it"},{"author":{"login":"carol"},"state":"APPROVED","submittedAt":"2026-06-12T00:00:00Z","body":""},{"author":{"login":"dan"},"state":"COMMENTED","submittedAt":"2026-06-12T00:00:00Z","body":""},{"author":{"login":"erin"},"state":"COMMENTED","submittedAt":"2026-06-13T00:00:00Z","body":"summary note"},{"author":{"login":"me"},"state":"PENDING","submittedAt":null,"body":"my draft"}]}'
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42
    [ "$status" -eq 0 ]
    [[ "$output" == *"## Comments (4)"* ]]
    [[ "$output" == *"### @bob · 2026-06-11 · review: CHANGES_REQUESTED"* ]]
    [[ "$output" == *"### @carol · 2026-06-12 · review: APPROVED"* ]]
    [[ "$output" == *"### @erin · 2026-06-13 · review: COMMENTED"* ]]
    [[ "$output" != *"@dan"* ]]
    [[ "$output" != *"my draft"* ]]
    [[ "$output" == *"### @alice"*"### @bob"* ]]   # conversation before reviews
}

@test "code/github.sh mr-comments anchors outdated inline comments to original_line and file-level ones to the path (#592)" {
    _jq_gh_stub
    export GH_STUB_JSON='{"comments":[],"reviews":[]}'
    export GH_STUB_API_JSON='[{"user":{"login":"u1"},"created_at":"2026-06-01T00:00:00Z","path":"a.sh","line":null,"original_line":334,"body":"outdated"},{"user":{"login":"u2"},"created_at":"2026-06-02T00:00:00Z","path":"b.sh","line":null,"original_line":null,"body":"file-level"}]'
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42
    [ "$status" -eq 0 ]
    [[ "$output" == *"### @u1 · 2026-06-01 · a.sh:334"* ]]
    grep -qx '### @u2 · 2026-06-02 · b.sh' <<<"$output"
}

@test "code/github.sh mr-comments fails closed when the inline-comments call fails, naming the remedy (#592)" {
    _jq_gh_stub
    export GH_STUB_JSON='{"comments":[{"author":{"login":"a"},"createdAt":"2026-06-01T00:00:00Z","body":"x"}],"reviews":[]}'
    export GH_STUB_API_RC=1
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42
    [ "$status" -ne 0 ]                                        # gh's rc, passed through as every verb here does
    [[ "$output" == *"HTTP 403"* ]]                            # the api call itself failed, not the stub guard
    [[ "$output" == *"DEVAGENT_MR_COMMENTS_SKIP_INLINE=1"* ]]
    [[ "$output" != *"## Comments"* ]]
}

@test "code/github.sh mr-comments DEVAGENT_MR_COMMENTS_SKIP_INLINE=1 skips the inline call and marks the gap (#592)" {
    _jq_gh_stub
    export GH_STUB_JSON='{"comments":[{"author":{"login":"a"},"createdAt":"2026-06-01T00:00:00Z","body":"x"}],"reviews":[]}'
    export GH_STUB_API_RC=1
    DEVAGENT_MR_COMMENTS_SKIP_INLINE=1 run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42
    [ "$status" -eq 0 ]
    [[ "$output" == *"## Comments (1)"* ]]
    grep -qx '> inline review comments not fetched (DEVAGENT_MR_COMMENTS_SKIP_INLINE=1)' <<<"$output"
    run grep -q '^gh api' "$DEVAGENT_STUB_LOG"
    [ "$status" -eq 1 ]
}

@test "code/github.sh mr-comments passes a GHE host and strips a URL fragment (#592)" {
    _jq_gh_stub
    export GH_STUB_JSON='{"comments":[],"reviews":[]}'
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments 'https://ghe.example.com/org/repo/pull/7#discussion_r1'
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh api --hostname ghe.example.com --paginate repos/org/repo/pulls/7/comments?per_page=100 --jq"
}

@test "code/github.sh mr-comments refuses a non-PR URL without calling gh (#592)" {
    _jq_gh_stub
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/issues/7
    [ "$status" -eq 2 ]
    [[ "$output" == *"cannot parse PR URL"* ]]
    [ ! -s "$DEVAGENT_STUB_LOG" ]
}

@test "code/github.sh mr-comments fails closed when the pr view call fails (#592)" {
    _jq_gh_stub
    export GH_STUB_PR_RC=1
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments https://github.com/acme/testproj/pull/42
    [ "$status" -ne 0 ]
    [[ "$output" == *"Could not resolve to a PullRequest"* ]]  # gh's own failure, not the stub guard
    [[ "$output" != *"## Comments"* ]]
}

@test "code/github.sh mr-comments hands gh the parsed URL, so a scheme-less one is not read as a cwd branch (#592)" {
    _jq_gh_stub
    export GH_STUB_JSON='{"comments":[],"reviews":[]}'
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-comments github.com/acme/testproj/pull/42/files
    [ "$status" -eq 0 ]
    devagent_assert_logged "gh pr view https://github.com/acme/testproj/pull/42 --json comments,reviews --jq"
    devagent_assert_logged "gh api --hostname github.com --paginate repos/acme/testproj/pulls/42/comments?per_page=100 --jq"
}

# --- issue-mrs (#704) --------------------------------------------------------
# The gh-stub's `api graphql` arm replays tests/fixtures/code-github/
# issue-mrs-*.json (provenance: issue-mrs-README.md), one file per call.
GQL_FIX="$BATS_TEST_DIRNAME/fixtures/code-github"

_gql_stub() {
    cp "$BATS_TEST_DIRNAME/fixtures/gh-stub" "$DEVAGENT_STUB_BIN/gh"
    chmod +x "$DEVAGENT_STUB_BIN/gh"
    export GH_STUB_GRAPHQL_DIR="$DEVAGENT_TMP/gql"
    export GH_STUB_ARGS_LOG="$DEVAGENT_TMP/gh-args.log"
    mkdir -p "$GH_STUB_GRAPHQL_DIR"
}

# _gql_serve <k> <response-file> [rc] [stderr]: the k-th graphql call's reply.
_gql_serve() {
    cp "$2" "$GH_STUB_GRAPHQL_DIR/$1.json"
    [ -z "${3:-}" ] || printf '%s\n' "$3" > "$GH_STUB_GRAPHQL_DIR/$1.rc"
    [ -z "${4:-}" ] || printf '%s\n' "$4" > "$GH_STUB_GRAPHQL_DIR/$1.err"
}

_gql_calls() {
    cat "$GH_STUB_GRAPHQL_DIR/count" 2>/dev/null || echo 0
}

_issue_mrs() {
    run "$DEVAGENT_ROOT/scripts/code/github.sh" issue-mrs "$@"
}

# _gql_batch <n>: a batch reply whose n aliases have empty timelines.
_gql_batch() {
    jq -n --argjson n "$1" '{data: {repository: (reduce range(0; $n) as $k ({};
        .["i\($k)"] = {timelineItems: {totalCount: 0,
          pageInfo: {hasNextPage: false, endCursor: null}, nodes: []}}))}}'
}

# _gql_page <cursor> <hasNextPage> [totalCount]: a page reply holding one PR
# that closes #1.
_gql_page() {
    jq -n --arg c "$1" --argjson more "$2" --argjson total "${3:-2}" '{data: {repository: {issue: {timelineItems: {
        totalCount: $total, pageInfo: {hasNextPage: $more, endCursor: $c},
        nodes: [{source: {__typename: "PullRequest", number: 7, title: "t",
          body: "Closes #1", state: "OPEN", isDraft: false,
          createdAt: "2026-07-01T00:00:00Z", mergedAt: null,
          repository: {nameWithOwner: "acme/testproj"},
          url: "https://github.com/acme/testproj/pull/7", baseRefName: "master"}}]}}}}}'
}

# _gql_truncate <file>: alias i0 reports 2 cross-references, holds 1, has more.
_gql_truncate() {
    jq '.data.repository.i0.timelineItems = {totalCount: 2,
        pageInfo: {hasNextPage: true, endCursor: "C1"},
        nodes: [{source: {__typename: "Issue"}}]}' "$1" > "$1.t"
    mv "$1.t" "$1"
}

# Every issue(number: takes a $variable; no literal number, owner or name.
_query_shape_ok() {
    local q="$1" calls
    [[ "$q" == *'issue(number:'* ]] || return 1
    if grep -qE 'number:[0-9]|owner:"|name:"' <<<"$q"; then return 1; fi
    calls="$(grep -oE 'issue\(number:[^)]*\)' <<<"$q")"
    if grep -vqE '^issue\(number:\$n[0-9]*\)$' <<<"$calls"; then return 1; fi
    return 0
}

@test "issue-mrs links closing-keyword PRs whatever their base; mention-only PRs do not link (#704)" {
    _gql_stub
    _gql_serve 1 "$GQL_FIX/issue-mrs-links.json"
    _issue_mrs acme/testproj 6
    [ "$status" -eq 0 ]
    [ "$output" = $'issue\t6\tmerged\nmr\t6\tacme/testproj#21\tmerged\t2026-06-10T04:11:31Z\t2026-06-10T04:27:27Z\thttps://github.com/acme/testproj/pull/21\tchore/shellcheck-scripts-review-followups\nmr\t6\tacme/testproj#22\tclosed\t2026-06-11T09:00:00Z\t-\thttps://github.com/acme/testproj/pull/22\tmaster' ]
    [[ "$output" != *"#99"* ]]
    [ "$(_gql_calls)" -eq 1 ]
}

@test "issue-mrs emits each PR's url and base branch (#734)" {
    _gql_stub
    _gql_serve 1 "$GQL_FIX/issue-mrs-links.json"
    _issue_mrs acme/testproj 6
    [ "$status" -eq 0 ]
    grep -qxF $'mr\t6\tacme/testproj#21\tmerged\t2026-06-10T04:11:31Z\t2026-06-10T04:27:27Z\thttps://github.com/acme/testproj/pull/21\tchore/shellcheck-scripts-review-followups' <<<"$output"
}

@test "issue-mrs asks GraphQL for url and baseRefName (#734)" {
    _gql_stub
    _gql_serve 1 "$GQL_FIX/issue-mrs-links.json"
    _issue_mrs acme/testproj 6
    [ "$status" -eq 0 ]
    sed -n 1p "$GH_STUB_ARGS_LOG" | grep -qF 'url baseRefName'
}

@test "issue-mrs resolves #N against the repository's canonical name, so a renamed repo still links (#704)" {
    _gql_stub
    jq '.data.repository.nameWithOwner = "acme/testproj"' "$GQL_FIX/issue-mrs-links.json" > "$DEVAGENT_TMP/renamed.json"
    _gql_serve 1 "$DEVAGENT_TMP/renamed.json"
    _issue_mrs acme/oldname 6
    [ "$status" -eq 0 ]
    [ "$(head -n 1 <<<"$output")" = $'issue\t6\tmerged' ]
    grep -qF 'nameWithOwner i0:' "$GH_STUB_ARGS_LOG"
}

@test "issue-mrs aggregation rows on recorded shapes (#704)" {
    local issues
    _gql_stub
    _gql_serve 1 "$GQL_FIX/issue-mrs-aggregate.json"
    _issue_mrs acme/testproj 1 2 3 4 5
    [ "$status" -eq 0 ]
    issues="$(grep '^issue' <<<"$output")"
    [ "$issues" = $'issue\t1\topen\nissue\t2\tdraft\nissue\t3\tmerged\nissue\t4\tnone\nissue\t5\tnone' ]
    grep -qxF $'mr\t1\tacme/testproj#32\tdraft\t2026-07-01T00:00:02Z\t-\thttps://github.com/acme/testproj/pull/32\tmaster' <<<"$output"
    grep -qxF $'mr\t5\tacme/testproj#61\tclosed\t2026-07-01T00:00:01Z\t-\thttps://github.com/acme/testproj/pull/61\tmaster' <<<"$output"
}

@test "a fork-repo PR \"Closes #5\" links the fork's 5, not upstream 5 (#704)" {
    _gql_stub
    _gql_serve 1 "$GQL_FIX/issue-mrs-fork.json"
    _gql_serve 2 "$GQL_FIX/issue-mrs-fork.json"
    _issue_mrs me/testproj-fork 5
    [ "$status" -eq 0 ]
    [ "$output" = $'issue\t5\topen\nmr\t5\tme/testproj-fork#3\topen\t2026-08-01T12:00:00Z\t-\thttps://github.com/me/testproj-fork/pull/3\tmaster' ]
    _issue_mrs acme/testproj 5
    [ "$status" -eq 0 ]
    [ "$output" = $'issue\t5\tnone' ]
}

@test "issue-mrs passes repo and ids as variables, never in the query text (#704)" {
    local q
    _gql_stub
    _gql_serve 1 "$GQL_FIX/issue-mrs-fork.json"
    _issue_mrs acme/testproj 12
    [ "$status" -eq 0 ]
    grep -qF '[-F] [n0=12]' "$GH_STUB_ARGS_LOG"
    grep -qF '[-f] [owner=acme]' "$GH_STUB_ARGS_LOG"
    grep -qF '[-f] [name=testproj]' "$GH_STUB_ARGS_LOG"
    q="$(sed -n 's/.*\[query=\(.*\)\] \[-f\] \[owner=.*/\1/p' "$GH_STUB_ARGS_LOG")"
    [ -n "$q" ]
    _query_shape_ok "$q"
    # planted controls: a literal id or owner reddens the shape check
    run _query_shape_ok 'query{repository(owner:$owner,name:$name){i0: issue(number:12){id}}}'
    [ "$status" -ne 0 ]
    run _query_shape_ok 'query{repository(owner:"acme",name:$name){i0: issue(number:$n0){id}}}'
    [ "$status" -ne 0 ]
}

@test "issue-mrs: HTTP 401 from gh exits 3 (auth) (#704)" {
    _gql_stub
    printf '{"message":"Bad credentials","documentation_url":"https://docs.github.com/graphql"}\n' > "$DEVAGENT_TMP/401.json"
    _gql_serve 1 "$DEVAGENT_TMP/401.json" 1 "gh: Bad credentials (HTTP 401)"
    _issue_mrs acme/testproj 6
    [ "$status" -eq 3 ]
}

@test "2B+1 ids take 3 calls; a truncated timeline adds 1 page call (#704)" {
    local B i ids=() line2 n
    B="$(sed -n 's/^GH_ISSUE_MRS_BATCH=\([0-9][0-9]*\)$/\1/p' "$DEVAGENT_ROOT/scripts/code/github.sh")"
    [ "$B" -eq 50 ]   # guard: a silent change to the constant reddens
    for ((i = 1; i <= 2 * B + 1; i++)); do ids+=("$i"); done
    _gql_stub
    _gql_batch "$B" > "$GH_STUB_GRAPHQL_DIR/1.json"
    _gql_truncate "$GH_STUB_GRAPHQL_DIR/1.json"
    _gql_page C2 false > "$GH_STUB_GRAPHQL_DIR/2.json"
    _gql_batch "$B" > "$GH_STUB_GRAPHQL_DIR/3.json"
    _gql_batch 1 > "$GH_STUB_GRAPHQL_DIR/4.json"
    _issue_mrs acme/testproj "${ids[@]}"
    [ "$status" -eq 0 ]
    [ "$(_gql_calls)" -eq 4 ]
    [ "$(wc -l < "$GH_STUB_ARGS_LOG")" -eq 4 ]
    line2="$(sed -n 2p "$GH_STUB_ARGS_LOG")"
    [[ "$line2" == *'[-f] [after=C1]'* ]]
    [[ "$line2" == *'[-F] [n=1]'* ]]
    sed -n 3p "$GH_STUB_ARGS_LOG" | grep -qF '[-F] [n0=51]'
    sed -n 4p "$GH_STUB_ARGS_LOG" | grep -qF '[-F] [n0=101]'
    n="$(grep -c '^issue' <<<"$output")"
    [ "$n" -eq $((2 * B + 1)) ]
    [ "$(head -n 1 <<<"$output")" = $'issue\t1\topen' ]
}

@test "a repeated cursor exits 5 (#704)" {
    _gql_stub
    _gql_batch 1 > "$GH_STUB_GRAPHQL_DIR/1.json"
    _gql_truncate "$GH_STUB_GRAPHQL_DIR/1.json"
    _gql_page C1 true 3 > "$GH_STUB_GRAPHQL_DIR/2.json"
    _issue_mrs acme/testproj 1
    [ "$status" -eq 5 ]
    [ "$(_gql_calls)" -eq 2 ]
}

@test "per-issue NOT_FOUND is missing; other GraphQL errors exit 1 (#704)" {
    _gql_stub
    _gql_serve 1 "$GQL_FIX/issue-mrs-notfound.json" 1 "gh: Could not resolve to an Issue with the number of 9."
    _issue_mrs acme/testproj 6 9
    [ "$status" -eq 0 ]
    [ "$output" = $'issue\t6\topen\nmr\t6\tacme/testproj#21\topen\t2026-06-10T04:11:31Z\t-\thttps://github.com/acme/testproj/pull/21\tmaster\nissue\t9\tmissing' ]
    rm -f "$GH_STUB_GRAPHQL_DIR"/*
    _gql_serve 1 "$GQL_FIX/issue-mrs-ratelimited.json" 1 "gh: API rate limit exceeded for user ID 1."
    _issue_mrs acme/testproj 6 9
    [ "$status" -eq 1 ]
}

@test "an unrecognised PR state exits 5 (#704)" {
    _gql_stub
    _gql_serve 1 "$GQL_FIX/issue-mrs-badstate.json"
    _issue_mrs acme/testproj 7
    [ "$status" -eq 5 ]
    [[ "$output" != *$'issue\t'* ]]
}

@test "issue-mrs emits created/merged per MR in UTC seconds (#704)" {
    _gql_stub
    _gql_serve 1 "$GQL_FIX/issue-mrs-timestamps.json"
    _issue_mrs acme/testproj 8
    [ "$status" -eq 0 ]
    grep -qxF $'mr\t8\tacme/testproj#80\tmerged\t2026-10-07T03:24:16Z\t2026-10-07T05:00:59Z\thttps://github.com/acme/testproj/pull/80\tmaster' <<<"$output"
}

@test "issue-mrs output passes mr-link.py check (#704)" {
    _gql_stub
    _gql_serve 1 "$GQL_FIX/issue-mrs-aggregate.json"
    _issue_mrs acme/testproj 1 2 3 4 5
    [ "$status" -eq 0 ]
    run python3 "$DEVAGENT_ROOT/scripts/lib/mr-link.py" check 1 2 3 4 5 <<<"$output"
    [ "$status" -eq 0 ]
    [ "$output" = 5 ]
}

@test "issue-mrs rejects a non-numeric id with exit 1 and no call; no ids make no call (#704)" {
    _gql_stub
    _issue_mrs acme/testproj 6 x7
    [ "$status" -eq 1 ]
    _issue_mrs acme/testproj
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    _issue_mrs
    [ "$status" -eq 1 ]
    [ "$(_gql_calls)" -eq 0 ]
}

# --- mr-checks (#782) --------------------------------------------------------
# The gh-stub's `pr view` arm serves tests/fixtures/code-github/mr-checks-*.json
# (provenance: mr-checks-README.md) to the real verb and its real jq filter.
CHK_URL=https://github.com/acme/volk/pull/9

_chk() {
    cp "$BATS_TEST_DIRNAME/fixtures/gh-stub" "$DEVAGENT_STUB_BIN/gh"
    chmod +x "$DEVAGENT_STUB_BIN/gh"
    export GH_STUB_PR_CHECKS_FILE="$GQL_FIX/mr-checks-$1.json"
    run --separate-stderr "$DEVAGENT_ROOT/scripts/code/github.sh" mr-checks "$CHK_URL"
}

# _bucket_of <name>: the bucket column of the line naming <name>.
_bucket_of() {
    awk -F'\t' -v n="$1" '$2 == n { print $1 }' <<<"$output"
}

@test "#782 mr-checks turns the recorded #760 rollup into state merged, its head and 12 pass lines" {
    _chk 760
    [ "$status" -eq 0 ]
    local head
    head="$(jq -r .headRefOid "$GQL_FIX/mr-checks-760.json" | tr -d '\r')"
    [ "${lines[0]}" = $'state\tmerged' ]
    [ "${lines[1]}" = $'head\t'"$head" ]
    [ "$(grep -c $'^pass\t' <<<"$output")" -eq 12 ]
    [ "${#lines[@]}" -eq 14 ]
}

@test "#782 mr-checks maps every bucket-table row" {
    _chk buckets
    [ "$status" -eq 0 ]
    local n want
    for want in sc-success:pass sc-pending:pending sc-expected:pending sc-failure:fail sc-error:fail \
                cr-success:pass cr-skipped:pass cr-neutral:pass cr-failure:fail cr-cancelled:fail \
                cr-timed_out:fail cr-action_required:fail cr-startup_failure:fail cr-queued:pending; do
        n="${want%%:*}"
        [ "$(_bucket_of "$n")" = "${want#*:}" ] || { echo "bucket of $n: '$(_bucket_of "$n")'"; false; }
    done
    grep -qxF $'fail\tcr-action_required\thttps://github.com/acme/volk/actions/runs/1/job/86\tACTION_REQUIRED' <<<"$output"
    grep -qxF $'fail\tsc-error\thttps://ci.example/5\tERROR' <<<"$output"
    grep -qxF $'pass\tcr-success\thttps://github.com/acme/volk/actions/runs/1/job/80\tSUCCESS' <<<"$output"
}

@test "#782 mr-checks emits - for an empty link, so the conclusion keeps its own field" {
    _chk nolink
    [ "$status" -eq 0 ]
    grep -qxF $'fail\tsc-nolink\t-\tFAILURE' <<<"$output"
    grep -qxF $'fail\tcr-nolink\t-\tCANCELLED' <<<"$output"
    grep -qxF $'pass\tcr-pass-nolink\t-\tSUCCESS' <<<"$output"
}

@test "#782 mr-checks keeps the latest run per workflow+name (CANCELLED then SUCCESS → one pass)" {
    _chk superseded
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 3 ]
    [ "${lines[2]}" = $'pass\tlint\thttps://github.com/acme/volk/actions/runs/1/job/52\tSUCCESS' ]
}

@test "#782 a queued re-run outranks its completed FAILURE" {
    _chk requeued
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 3 ]
    [ "${lines[2]}" = $'pending\tlint\thttps://github.com/acme/volk/actions/runs/1/job/62' ]
}

@test "#782 mr-checks keeps two workflows' same-named jobs apart" {
    _chk twoworkflows
    [ "$status" -eq 0 ]
    [ "$(grep -c $'\tbuild\t' <<<"$output")" -eq 2 ]
}

@test "#782 mr-checks on an empty rollup prints only state and head" {
    _chk none
    [ "$status" -eq 0 ]
    [ "$output" = $'state\topen\nhead\ta1b2c3d4e5f60718293a4b5c6d7e8f9012345678' ]
}

@test "#782 mr-checks maps a gh failure to exit 1 with reason 'gh exited 1', and gh's 2 also to 1" {
    GH_STUB_PR_CHECKS_RC=1 _chk none
    [ "$status" -eq 1 ]
    [ "${stderr_lines[-1]}" = "gh exited 1" ]
    GH_STUB_PR_CHECKS_RC=2 _chk none
    [ "$status" -eq 1 ]
    [ "${stderr_lines[-1]}" = "gh exited 2" ]
}

@test "#782 mr-checks exits 5 on an unmapped conclusion (STALE)" {
    _chk unmapped
    [ "$status" -eq 5 ]
    [[ "${stderr_lines[-1]}" == "unrecognised rollup: "* ]]
    [[ "$output" != *$'\tlint\t'* ]]
}

@test "#782 mr-checks exits 5 on a non-JSON body" {
    printf 'not json\n' > "$DEVAGENT_TMP/bad.json"
    cp "$BATS_TEST_DIRNAME/fixtures/gh-stub" "$DEVAGENT_STUB_BIN/gh"
    chmod +x "$DEVAGENT_STUB_BIN/gh"
    GH_STUB_PR_CHECKS_FILE="$DEVAGENT_TMP/bad.json" \
        run --separate-stderr "$DEVAGENT_ROOT/scripts/code/github.sh" mr-checks "$CHK_URL"
    [ "$status" -eq 5 ]
    [[ "${stderr_lines[-1]}" == "unrecognised rollup: "* ]]
}

@test "#782 mr-checks without jq exits 1 'jq not on PATH'" {
    load 'lib/doctor-harness'
    cp "$BATS_TEST_DIRNAME/fixtures/gh-stub" "$DEVAGENT_STUB_BIN/gh"
    chmod +x "$DEVAGENT_STUB_BIN/gh"
    export GH_STUB_PR_CHECKS_FILE="$GQL_FIX/mr-checks-none.json"
    curated_path_without jq
    if command -v jq; then false; fi
    run --separate-stderr "$DEVAGENT_ROOT/scripts/code/github.sh" mr-checks "$CHK_URL"
    [ "$status" -eq 1 ]
    [ "${stderr_lines[-1]}" = "jq not on PATH" ]
}

@test "#782 mr-checks with no url exits 1, never 2" {
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-checks
    [ "$status" -eq 1 ]
}

@test "#782 custom.sh and gitlab.sh answer mr-checks with 2 (no verb)" {
    run "$DEVAGENT_ROOT/scripts/code/custom.sh" mr-checks "$CHK_URL"
    [ "$status" -eq 2 ]
    run "$DEVAGENT_ROOT/scripts/code/gitlab.sh" mr-checks "$CHK_URL"
    [ "$status" -eq 2 ]
}

# ---- #1097: a pass line carries its conclusion --------------------------------
# A required check is `success` only on pass + SUCCESS (lib/ci.sh
# ci_required_eval), so the verb says which of its three passing conclusions a
# line had.

@test "#1097 mr-checks: pass lines carry SUCCESS, SKIPPED or NEUTRAL; pending lines stay three fields" {
    _chk buckets
    [ "$status" -eq 0 ]
    grep -qxF $'pass\tcr-skipped\thttps://github.com/acme/volk/actions/runs/1/job/81\tSKIPPED' <<<"$output"
    grep -qxF $'pass\tcr-neutral\thttps://github.com/acme/volk/actions/runs/1/job/82\tNEUTRAL' <<<"$output"
    # a commit status has no conclusion: its state stands in
    grep -qxF $'pass\tsc-success\thttps://ci.example/1\tSUCCESS' <<<"$output"
    # every pass line, not only the three named: four fields, one of the three values
    [ "$(awk -F'\t' '$1 == "pass" { print NF ":" $4 }' <<<"$output" | sort | tr '\n' ' ')" \
        = "4:NEUTRAL 4:SKIPPED 4:SUCCESS 4:SUCCESS " ]
    # every pending line: name and link, nothing after them (not even an empty field)
    [ "$(grep -c $'^pending\t' <<<"$output")" -eq 3 ]
    [ "$(awk -F'\t' '$1 == "pending" { print NF }' <<<"$output" | sort -u)" = 3 ]
}

@test "#1097 mr-checks: a pass line with no link keeps - and its conclusion" {
    _chk nolink
    [ "$status" -eq 0 ]
    grep -qxF $'pass\tcr-pass-nolink\t-\tSUCCESS' <<<"$output"
}

@test "#1097 mr-checks: an empty conclusion prints -, on pass and fail alike" {
    # No recorded body has this shape (a commit status carries no `conclusion` key);
    # jq's `//` keeps an empty string, so this is the one way the field can be empty.
    jq '.statusCheckRollup |= map(if .__typename == "StatusContext" then .conclusion = "" else . end)' \
        "$GQL_FIX/mr-checks-buckets.json" > "$DEVAGENT_TMP/empty-conclusion.json"
    cp "$BATS_TEST_DIRNAME/fixtures/gh-stub" "$DEVAGENT_STUB_BIN/gh"
    chmod +x "$DEVAGENT_STUB_BIN/gh"
    GH_STUB_PR_CHECKS_FILE="$DEVAGENT_TMP/empty-conclusion.json" \
        run --separate-stderr "$DEVAGENT_ROOT/scripts/code/github.sh" mr-checks "$CHK_URL"
    [ "$status" -eq 0 ]
    grep -qxF $'pass\tsc-success\thttps://ci.example/1\t-' <<<"$output"
    grep -qxF $'fail\tsc-failure\thttps://ci.example/4\t-' <<<"$output"
    # a check run's own conclusion is untouched
    grep -qxF $'pass\tcr-success\thttps://github.com/acme/volk/actions/runs/1/job/80\tSUCCESS' <<<"$output"
}

@test "#1097 round trip: github.sh's own lines for the green fixture evaluate success, success, skipped" {
    local l
    _chk green
    [ "$status" -eq 0 ]
    # A code backend that replays what the verb just printed, so lib/ci.sh reads
    # github.sh's own lines and not lines a test wrote by hand.
    printf '%s\n' "$output" > "$DEVAGENT_TMP/mr-checks.out"
    mkdir -p "$DEVAGENT_TMP/code"
    cat > "$DEVAGENT_TMP/code/replay.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = mr-checks ] || exit 2
cat "$REPLAY_FILE"
EOF
    chmod +x "$DEVAGENT_TMP/code/replay.sh"
    export REPLAY_FILE="$DEVAGENT_TMP/mr-checks.out" DEVAGENT_CODE_BACKEND_DIR="$DEVAGENT_TMP/code"
    devagent_config_set "$HOME/.claude/devagent/config.toml" \
        "project.$TEST_PROJECT.code_source.backend" replay
    for l in paths io config state active checklist log ci; do
        # shellcheck source=/dev/null
        source "$DEVAGENT_ROOT/scripts/lib/$l.sh"
    done
    ci_read "$TEST_PROJECT" Issue-1 "$CHK_URL"
    [ "$CI_RESULT" = green ]
    [ "$CI_LINE" = "CI PASSED: 3 checks on $CHK_URL (head a1b2c3d)" ]
    ci_required_eval "bats shard 1 of 4" lint "Analyze (actions)"
    [ "$RC_REPORT" = "bats shard 1 of 4: success; lint: success; Analyze (actions): skipped" ]
    [ "$RC_OK" = 0 ]
    [ "$RC_BAD" = "Analyze (actions) (skipped)" ]
    # the two that ran, without the skipped one: nothing left to stop on
    ci_required_eval "bats shard 1 of 4" lint
    [ "$RC_REPORT" = "bats shard 1 of 4: success; lint: success" ]
    [ "$RC_OK" = 1 ]
}

# --- mr-view (#885) -----------------------------------------------------------
# The gh-stub's `pr view` arm serves $GH_STUB_PR_VIEW_FILE for the mr-view
# selection; its GraphQL call is the k-th file of $GH_STUB_GRAPHQL_DIR.
MV_URL=https://github.com/acme/volk/pull/9

# _mv [view-json] [gql-json]: run mr-view on MV_URL against the two replies.
_mv() {
    rm -rf "$DEVAGENT_TMP/gql"
    _gql_stub
    export GH_STUB_PR_VIEW_FILE="${1:-$GQL_FIX/mr-view-open.json}"
    _gql_serve 1 "${2:-$GQL_FIX/mr-view-gql-open.json}"
    run --separate-stderr "$DEVAGENT_ROOT/scripts/code/github.sh" mr-view "$MV_URL"
}

# _mv_edit [jq-args...] <jq-filter>: mr-view-open.json through the filter, as a file path.
_mv_edit() {
    jq "$@" "$GQL_FIX/mr-view-open.json" > "$DEVAGENT_TMP/mv-edit.json"
    printf '%s' "$DEVAGENT_TMP/mv-edit.json"
}

@test "#885 mr-view prints the mr-checks lines then the extras" {
    local f
    _mv
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" | cmp - "$GQL_FIX/mr-view-open.golden"
    # the first lines are exactly what mr-checks prints for the same body
    export GH_STUB_PR_CHECKS_FILE="$GQL_FIX/mr-view-open.json"
    f="$("$DEVAGENT_ROOT/scripts/code/github.sh" mr-checks "$MV_URL")"
    [ "$(head -n "$(wc -l <<<"$f")" <<<"$output")" = "$f" ]
    # one GraphQL call; owner, name and number travel as variables
    [ "$(_gql_calls)" -eq 1 ]
    grep -qF '[-f] [owner=acme]' "$GH_STUB_ARGS_LOG"
    grep -qF '[-f] [name=volk]' "$GH_STUB_ARGS_LOG"
    grep -qF '[-F] [number=9]' "$GH_STUB_ARGS_LOG"
    grep -qF 'isInMergeQueue' "$GH_STUB_ARGS_LOG"
    grep -qF 'commits{totalCount}' "$GH_STUB_ARGS_LOG"
}

@test "#885 mr-view closes uses owner.login/name" {
    _mv
    [ "$status" -eq 0 ]
    [ "$(grep $'^closes\t' <<<"$output")" = $'closes\tacme/volk\t676\ncloses\tOther-Org/tracker\t12' ]
    _mv "$(_mv_edit '.closingIssuesReferences = []')"
    [ "$status" -eq 0 ]
    run grep -c $'^closes\t' <<<"$output"
    [ "$output" = 0 ]
}

@test "#885 mr-view trailers distinct by exact line, in commit order" {
    local body
    # emails differing only in case stay two; a trailing-space copy is one
    body=$'x\n\nSigned-off-by: A <a@x.org>\nCo-authored-by: B <B@x.org>  \nCo-authored-by: B <b@x.org>\nSigned-off-by: A <a@x.org> \nNot-a-trailer: Signed-off-by: C\n  Signed-off-by: indented <i@x.org>'
    _mv "$(_mv_edit --arg b "$body" '.commits = [{messageBody: $b}, {messageBody: "co-authored-by: B <B@x.org>\nSIGNED-OFF-BY: D <d@x.org>"}]')"
    [ "$status" -eq 0 ]
    [ "$(grep $'^trailer\t' <<<"$output")" = $'trailer\tSigned-off-by: A <a@x.org>\ntrailer\tCo-authored-by: B <B@x.org>\ntrailer\tCo-authored-by: B <b@x.org>\ntrailer\tco-authored-by: B <B@x.org>\ntrailer\tSIGNED-OFF-BY: D <d@x.org>' ]
    grep -qxF $'commits\t2\t2' <<<"$output"
}

@test "#885 mr-view null mergeCommit/autoMergeRequest print - / off; set ones print the oid / on" {
    local oid=0123456789abcdef0123456789abcdef01234567
    _mv
    grep -qxF $'mergecommit\t-' <<<"$output"
    grep -qxF $'automerge\toff' <<<"$output"
    _mv "$(_mv_edit --arg o "$oid" '.state = "MERGED" | .mergeCommit = {oid: $o} | .autoMergeRequest = {mergeMethod: "SQUASH"} | .isDraft = true | .baseRefName = "" | .title = ""')"
    [ "$status" -eq 0 ]
    grep -qxF $'state\tmerged' <<<"$output"
    grep -qxF $'mergecommit\t'"$oid" <<<"$output"
    grep -qxF $'automerge\ton' <<<"$output"
    grep -qxF $'draft\ttrue' <<<"$output"
    grep -qxF $'base\t-' <<<"$output"          # empty is - (Issue-782)
    grep -qxF $'title\t-' <<<"$output"
}

@test "#885 mr-view reads the queue and the commit total from GraphQL" {
    jq -n '{data: {repository: {pullRequest: {isInMergeQueue: true, commits: {totalCount: 260}}}}}' > "$DEVAGENT_TMP/gql.json"
    _mv "" "$DEVAGENT_TMP/gql.json"
    [ "$status" -eq 0 ]
    grep -qxF $'queue\ttrue' <<<"$output"
    grep -qxF $'commits\t260\t2' <<<"$output"
}

@test "#885 mr-view GraphQL failure exits 1 with gh's last line" {
    _gql_stub
    export GH_STUB_PR_VIEW_FILE="$GQL_FIX/mr-view-open.json"
    printf '{"errors":[{"message":"Field isInMergeQueue does not exist"}]}\n' > "$DEVAGENT_TMP/err.json"
    _gql_serve 1 "$DEVAGENT_TMP/err.json" 1 "gh: Field 'isInMergeQueue' doesn't exist on type 'PullRequest'"
    run --separate-stderr "$DEVAGENT_ROOT/scripts/code/github.sh" mr-view "$MV_URL"
    [ "$status" -eq 1 ]
    [ "${stderr_lines[-1]}" = "gh: Field 'isInMergeQueue' doesn't exist on type 'PullRequest'" ]
    [ -z "$output" ]
}

@test "#885 mr-view: a GraphQL reply without the fields exits 5; a pr view failure exits 1, never 2" {
    printf '{"data":{"repository":{"pullRequest":null}}}\n' > "$DEVAGENT_TMP/null.json"
    _mv "" "$DEVAGENT_TMP/null.json"
    [ "$status" -eq 5 ]
    [ -z "$output" ]
    printf 'not json\n' > "$DEVAGENT_TMP/bad.json"
    _mv "$DEVAGENT_TMP/bad.json"
    [ "$status" -eq 5 ]
    # gh's own exit 2 on the pr view call
    _gql_stub
    printf '#!/usr/bin/env bash\necho "gh: cancelled" >&2\nexit 2\n' > "$DEVAGENT_STUB_BIN/gh"
    run --separate-stderr "$DEVAGENT_ROOT/scripts/code/github.sh" mr-view "$MV_URL"
    [ "$status" -eq 1 ]
    [ "${stderr_lines[-1]}" = "gh: cancelled" ]
}

@test "#885 mr-view unparsable URL exits 1 with a bare reason and no gh call" {
    _gql_stub
    printf '#!/usr/bin/env bash\necho called >> "%s"\n' "$DEVAGENT_TMP/called" > "$DEVAGENT_STUB_BIN/gh"
    run --separate-stderr "$DEVAGENT_ROOT/scripts/code/github.sh" mr-view https://github.com/acme/volk/issues/9
    [ "$status" -eq 1 ]
    [ "${stderr_lines[-1]}" = "mr-view: not a PR URL: https://github.com/acme/volk/issues/9" ]
    [ ! -e "$DEVAGENT_TMP/called" ]
    run "$DEVAGENT_ROOT/scripts/code/github.sh" mr-view
    [ "$status" -eq 1 ]
}

# --- mr-behind (#1077) --------------------------------------------------------
# One GraphQL call, the k-th file of $GH_STUB_GRAPHQL_DIR.
BH_HEAD=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
BH_TIP=0f1e2d3c4b5a69788796a5b4c3d2e1f001234567

# _bh <reply-file> [base] [gh-rc] [gh-stderr]: run mr-behind on MV_URL against the reply.
_bh() {
    rm -rf "$DEVAGENT_TMP/gql"
    _gql_stub
    _gql_serve 1 "$1" "${@:3}"
    run --separate-stderr "$DEVAGENT_ROOT/scripts/code/github.sh" mr-behind "$MV_URL" "${2:-main}" "$BH_HEAD"
}

@test "#1077 mr-behind: behind by 2 prints the count and the base tip" {
    local a
    _bh "$GQL_FIX/mr-behind-gql-2.json" release/1.x
    [ "$status" -eq 0 ]
    [ "$output" = $'behind\t2\t'"$BH_TIP" ]
    # one call; everything that names the PR, the base or the head is a variable
    [ "$(_gql_calls)" -eq 1 ]
    for a in '[--hostname] [github.com]' '[-f] [owner=acme]' '[-f] [name=volk]' \
             '[-f] [ref=refs/heads/release/1.x]' "[-f] [head=$BH_HEAD]" \
             'ref(qualifiedName:$ref){compare(headRef:$head){behindBy baseTarget{oid}}}'; do
        grep -qF "$a" "$GH_STUB_ARGS_LOG" || { echo "missing: $a" >&2; return 1; }
    done
}

@test "#1077 mr-behind: behind by 0 prints 0" {
    _bh "$GQL_FIX/mr-behind-gql-0.json"
    [ "$status" -eq 0 ]
    [ "$output" = $'behind\t0\t'"$BH_TIP" ]
}

@test "#1077 mr-behind: a whole count prints as an integer however JSON spells it" {
    sed 's/"behindBy": *2/"behindBy": 2.0/' "$GQL_FIX/mr-behind-gql-2.json" > "$DEVAGENT_TMP/two.json"
    grep -qF '2.0' "$DEVAGENT_TMP/two.json"
    _bh "$DEVAGENT_TMP/two.json"
    [ "$status" -eq 0 ]
    [ "$output" = $'behind\t2\t'"$BH_TIP" ]
}

@test "#1077 mr-behind: an unrecognised reply exits 5 with nothing on stdout" {
    local d="$DEVAGENT_TMP/replies" f ok="$GQL_FIX/mr-behind-gql-0.json"
    mkdir -p "$d"
    : > "$d/empty"
    echo null > "$d/null"
    echo 'not json' > "$d/nonjson"
    cat "$ok" "$ok" > "$d/two-values"
    # GitHub answers a branch that does not exist with ref: null and exit 0
    jq '.data.repository.ref = null' "$ok" > "$d/ref-null"
    jq '.data.repository.ref.compare = null' "$ok" > "$d/compare-null"
    jq '.data.repository.ref.compare.behindBy = "0"' "$ok" > "$d/count-string"
    jq '.data.repository.ref.compare.behindBy = 0.5' "$ok" > "$d/count-fraction"
    jq '.data.repository.ref.compare.behindBy = -1' "$ok" > "$d/count-negative"
    jq '.data.repository.ref.compare.behindBy = 1000000000' "$ok" > "$d/count-huge"
    jq 'del(.data.repository.ref.compare.behindBy)' "$ok" > "$d/no-count"
    jq 'del(.data.repository.ref.compare.baseTarget)' "$ok" > "$d/no-tip"
    jq '.data.repository.ref.compare.baseTarget.oid = "0f1e2d3"' "$ok" > "$d/short-tip"
    for f in "$d"/*; do
        _bh "$f"
        echo "${f##*/}: status=$status output=[$output] stderr=[${stderr_lines[*]}]" >&2
        [ "$status" -eq 5 ]
        [ -z "$output" ]
        [[ "${stderr_lines[-1]}" == "unrecognised record: "?* ]]
    done
}

@test "#1077 mr-behind: a gh failure exits 1 with gh's last line, never 2" {
    local rc
    for rc in 1 2; do
        _bh "$GQL_FIX/mr-behind-gql-0.json" main "$rc" "gh: Could not resolve to a Repository"
        [ "$status" -eq 1 ]
        [ -z "$output" ]
        [ "${stderr_lines[-1]}" = "gh: Could not resolve to a Repository" ]
    done
}

@test "#1077 mr-behind: bad arguments exit 1 with a bare reason and no gh call" {
    local bh="$DEVAGENT_ROOT/scripts/code/github.sh"
    _gql_stub
    printf '#!/usr/bin/env bash\necho called >> "%s"\n' "$DEVAGENT_TMP/called" > "$DEVAGENT_STUB_BIN/gh"
    run --separate-stderr "$bh" mr-behind https://github.com/acme/volk/issues/9 main "$BH_HEAD"
    [ "$status" -eq 1 ]
    [ "${stderr_lines[-1]}" = "mr-behind: not a PR URL: https://github.com/acme/volk/issues/9" ]
    run --separate-stderr "$bh" mr-behind "$MV_URL" "" "$BH_HEAD"
    [ "$status" -eq 1 ]
    [ "${stderr_lines[-1]}" = "mr-behind: no base branch" ]
    run --separate-stderr "$bh" mr-behind "$MV_URL" main "${BH_HEAD:0:7}"
    [ "$status" -eq 1 ]
    [ "${stderr_lines[-1]}" = "mr-behind: not a commit SHA: ${BH_HEAD:0:7}" ]
    run "$bh" mr-behind "$MV_URL" main
    [ "$status" -eq 1 ]
    [ ! -e "$DEVAGENT_TMP/called" ]
}

# --- merge-mr flags (#885) ----------------------------------------------------
SHA40=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678

_merge_stub() {
    cp "$BATS_TEST_DIRNAME/fixtures/gh-stub" "$DEVAGENT_STUB_BIN/gh"
    chmod +x "$DEVAGENT_STUB_BIN/gh"
    export GH_STUB_PR_MERGE_LOG="$DEVAGENT_TMP/merge.log"
}

@test "#885 merge-mr passes --match-head-commit --subject --body in order with GH_PROMPT_DISABLED=1, stdin notty" {
    local cmd
    _merge_stub
    # flags given out of order; a TTY on stdin (script(1)) must not reach gh
    printf -v cmd '%q ' "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr "$MV_URL" \
        --body $'Closes #9\n\nSigned-off-by: A <a@x.org>' --subject 'T (#9)' \
        --match-head-commit "$SHA40" --method squash
    run script -qec "$cmd" /dev/null
    [ "$status" -eq 0 ]
    [ "$(sed -n 1p "$GH_STUB_PR_MERGE_LOG")" = "[pr] [merge] [$MV_URL] [--squash] [--match-head-commit] [$SHA40] [--subject] [T (#9)] [--body] [Closes #9" ]
    [ "$(sed -n 2p "$GH_STUB_PR_MERGE_LOG")" = "" ]
    [ "$(sed -n 3p "$GH_STUB_PR_MERGE_LOG")" = "Signed-off-by: A <a@x.org>]" ]
    [ "$(sed -n 4p "$GH_STUB_PR_MERGE_LOG")" = "GH_PROMPT_DISABLED=1 stdin=notty" ]
    # an empty --body is passed, not dropped
    rm -f "$GH_STUB_PR_MERGE_LOG"
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr "$MV_URL" --subject s --body ""
    [ "$status" -eq 0 ]
    [ "$(sed -n 1p "$GH_STUB_PR_MERGE_LOG")" = "[pr] [merge] [$MV_URL] [--squash] [--subject] [s] [--body] []" ]
    # the --method-only form keeps its argv
    rm -f "$GH_STUB_PR_MERGE_LOG"
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr "$MV_URL" --method rebase
    [ "$status" -eq 0 ]
    [ "$(cat "$GH_STUB_PR_MERGE_LOG")" = "[pr] [merge] [$MV_URL] [--rebase]"$'\n'"GH_PROMPT_DISABLED=1 stdin=notty" ]
}

@test "#885 merge-mr passes gh's failure through with its stderr" {
    _merge_stub
    GH_STUB_PR_MERGE_RC=1 GH_STUB_PR_MERGE_ERR='Merge method squash merging is not allowed' \
        run --separate-stderr "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr "$MV_URL" --match-head-commit "$SHA40"
    [ "$status" -eq 1 ]
    [ "${stderr_lines[-1]}" = "Merge method squash merging is not allowed" ]
}

@test "#885 merge-mr --disable-auto" {
    _merge_stub
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr "$MV_URL" --disable-auto
    [ "$status" -eq 0 ]
    [ "$(sed -n 1p "$GH_STUB_PR_MERGE_LOG")" = "[pr] [merge] [$MV_URL] [--disable-auto]" ]
    [ "$(sed -n 2p "$GH_STUB_PR_MERGE_LOG")" = "GH_PROMPT_DISABLED=1 stdin=notty" ]
    # --disable-auto is its own form: combined with a merge flag it is usage
    rm -f "$GH_STUB_PR_MERGE_LOG"
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr "$MV_URL" --disable-auto --method squash
    [ "$status" -eq 2 ]
    [ ! -e "$GH_STUB_PR_MERGE_LOG" ]
}

@test "#885 merge-mr rejects a short SHA (exit 2)" {
    _merge_stub
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr "$MV_URL" --match-head-commit a1b2c3d
    [ "$status" -eq 2 ]
    [ "$output" = "code/github.sh: --match-head-commit needs a 40-hex SHA" ]
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr "$MV_URL" --match-head-commit "${SHA40^^}"
    [ "$status" -eq 2 ]
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr "$MV_URL" --match-head-commit
    [ "$status" -eq 2 ]
    run "$DEVAGENT_ROOT/scripts/code/github.sh" merge-mr "$MV_URL" --subject
    [ "$status" -eq 2 ]
    [ ! -e "$GH_STUB_PR_MERGE_LOG" ]
}
