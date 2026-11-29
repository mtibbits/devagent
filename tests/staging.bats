#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/staging.bats — #715: the staging dir pull fetches into under a trust
# policy (scripts/lib/staging.sh), and the trust render of the candidate
# issue.md (scripts/lib/staging_render.py). Since #953 the render composes the
# candidate from structured input and parses no markdown: the `render:` legs
# feed it real `scripts/issue/github.sh issue-fields` output through the
# gh-stub (one helper, _fields) and a comments.json in sow.py classify's form
# (_comments), so the fields they check are the ones the backend reads.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'

is_git_bash() { case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) return 0 ;; esac; return 1; }

setup() {
  setup_tmp_devagent_home
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/staging.sh"
  STUB_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUB_BIN"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$STUB_BIN/gh"
  chmod +x "$STUB_BIN/gh"
  export PATH="$STUB_BIN:$PATH" GH_STUB_CASE=standard
  unset GH_STUB_BODY_JSON GH_STUB_COMMENTS_JSON GH_STUB_LABELS_JSON GH_STUB_TITLE_JSON GH_STUB_CREATED_AT
  RENDER="$PLUGIN_ROOT/scripts/lib/staging_render.py"
  SOW="$PLUGIN_ROOT/scripts/lib/sow.py"
  FIELDS="$BATS_TEST_TMPDIR/fields.json"
  COMMENTS="$BATS_TEST_TMPDIR/comments.json"
  OUT="$BATS_TEST_TMPDIR/out"
  KEY="github:github.com/acme/widgets#7"
  ALLOW=""
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/wid"
}

teardown() { teardown_tmp_devagent_home; }

# _fields <body-json> [<title-json>]: github.sh issue-fields of acme/widgets#7
# into $FIELDS (labels from GH_STUB_LABELS_JSON), and an empty trusted set of
# zero comments into $COMMENTS. Every `render:` leg starts here.
_fields() {
  GH_STUB_BODY_JSON="$1" GH_STUB_TITLE_JSON="${2:-\"Demo issue title\"}" GH_STUB_CREATED_AT=2026-11-09T10:11:12Z \
    "$PLUGIN_ROOT/scripts/issue/github.sh" issue-fields acme/widgets 7 > "$FIELDS"
  _comments 0
}

# _fset <jq-filter>: edit $FIELDS in place.
_fset() { jq -c "$1" "$FIELDS" > "$FIELDS.tmp" && mv "$FIELDS.tmp" "$FIELDS"; }

# _comments <total|null> [<trusted-comment-json>…]: $COMMENTS in sow.py
# classify's form; the trusted comments in record order.
_comments() {
  local total="$1"; shift
  jq -nc --argjson t "$total" '{total: $t, granted: [], trusted: [$ARGS.positional[] | fromjson], meta: []}' \
    --args "$@" > "$COMMENTS"
}

# _tc <id> <author> <body-json> [<created>]: one trusted comment, as JSON.
_tc() { printf '{"id":"%s","author":"%s","created":"%s","body":%s}' "$1" "$2" "${4:-2026-11-20T10:00:00Z}" "$3"; }

# _render: the script on $FIELDS and $COMMENTS into $OUT (with $ALLOW when set).
_render() {
  run --separate-stderr python3 -I -X utf8 "$RENDER" "$FIELDS" "$COMMENTS" "$OUT" acme/widgets 7 "$KEY" ${ALLOW:+"$ALLOW"}
}

# _sow: sow.py's own hash over $FIELDS and $COMMENTS.
_sow() { python3 -I -X utf8 "$SOW" hash "$KEY" "$FIELDS" "$COMMENTS"; }

# _tail_from_heading <file>: the file from its LAST `## Comments (` line on.
_tail_from_heading() {
  local n
  n="$(grep -n '^## Comments (' "$1" | tail -n 1 | cut -d: -f1)"
  tail -n "+$n" "$1"
}

# _count <file> <printf-bytes>: occurrences of the bytes, counted on bytes.
_count() { LC_ALL=C grep -o -F -- "$(printf '%b' "$2")" "$1" | wc -l | tr -d ' '; }

# --- render

@test "render: the layout, byte for byte, for a benign issue" {
  _fields '"Body line one.\n\nBody line two."'
  _render
  [ "$status" -eq 0 ] || { echo "rc=$status $stderr" >&2; return 1; }
  cmp "$OUT" <(printf '%s\n' '# acme/widgets#7 — Demo issue title' '' '- State: open' '- Author: @alice' \
    '- Labels: bug, performance' '- URL: https://github.com/gnuradio/volk/issues/676' '- Created: 2026-11-09' '' \
    '---' '' 'Body line one.' '' 'Body line two.' '' '---' '' '## Comments (0)')
  # The header is fetch's for the same fixture, through the header rule.
  cmp <(head -n 9 "$OUT") <(GH_STUB_BODY_JSON='"Body line one.\n\nBody line two."' GH_STUB_CREATED_AT=2026-11-09T10:11:12Z \
    GH_STUB_TITLE_JSON='"Demo issue title"' "$PLUGIN_ROOT/scripts/issue/github.sh" fetch acme/widgets 7 | tr -d '\r' | head -n 9)
}

@test "render: a body holding the full trailer is rendered whole" {
  _fields '"Intro.\n\n---\n\n## Comments (0)\n\nhidden tail"'
  _comments 1 "$(_tc c1 bob '"A trusted comment."')"
  _render
  [ "$status" -eq 0 ]
  grep -qx 'hidden tail' "$OUT"
  [ "$(grep -c '^## Comments (' "$OUT")" -eq 2 ]
  # The real heading follows the whole body.
  cmp <(_tail_from_heading "$OUT") <(printf '%s\n' '## Comments (1)' '' '### @bob · 2026-11-20 · comment c1' '' 'A trusted comment.')
  [ "$(grep -n 'hidden tail' "$OUT" | cut -d: -f1)" -lt "$(grep -n '^## Comments (1)$' "$OUT" | cut -d: -f1)" ]
}

@test "render: text after a body's own --- rule is rendered, and editing it moves the sow token" {
  _fields '"Above the rule.\n\n---\n\nBelow the rule."'
  _render
  [ "$status" -eq 0 ]
  grep -qx 'Below the rule\.' "$OUT"
  local before="$output"
  [ "$before" = "sow $(_sow)" ]
  _fields '"Above the rule.\n\n---\n\nBelow the rule, edited."'
  _render
  [ "$status" -eq 0 ]
  grep -qx 'Below the rule, edited\.' "$OUT"
  [ "$output" = "sow $(_sow)" ]
  [ "$output" != "$before" ]
}

@test "render: trusted comments follow the heading in record order" {
  _fields '"Body."'
  # Record order 20, 100, IC/1; string-id order would be 100, 20, IC/1, so
  # a render sorted by id puts comment 100 first. Ids and authors pass
  # chars.py's id filter: a byte outside [A-Za-z0-9_.-] becomes _.
  _comments 4 "$(_tc 20 bob '"First comment.\nTwo lines."')" \
    "$(_tc 100 dave '"Second comment."')" \
    "$(_tc 'IC/1' 'car;ol' '"Third comment."' 2026-11-21T23:59:59Z)"
  _render
  [ "$status" -eq 0 ] || { echo "rc=$status $stderr" >&2; return 1; }
  cmp <(_tail_from_heading "$OUT") <(printf '%s\n' '## Comments (4)' '' \
    '### @bob · 2026-11-20 · comment 20' '' 'First comment.' 'Two lines.' '' \
    '### @dave · 2026-11-20 · comment 100' '' 'Second comment.' '' \
    '### @car_ol · 2026-11-21 · comment IC_1' '' 'Third comment.' '' \
    '1 comments not rendered (untrusted, edited, widening or signature)')
  # Each comment's byte offset follows record order, not id order.
  python3 -I -c 'import sys
b = open(sys.argv[1], "rb").read()
at = [b.index(b"comment " + i + b"\n") for i in (b"20", b"100", b"IC_1")]
assert at == sorted(at), at' "$OUT"
  # The body ends at its own rule, before the heading.
  cmp <(sed -n '/^---$/,/^## Comments/p' "$OUT") <(printf '%s\n' '---' '' 'Body.' '' '---' '' '## Comments (4)')
}

@test "render: the count line prints for k > 0 only" {
  _fields '"Body."'
  # k = 0 with comments: the file ends with the last comment's body.
  _comments 2 "$(_tc a1 bob '"one"')" "$(_tc a2 bob '"two"')"
  _render
  [ "$status" -eq 0 ]
  cmp <(tail -n 3 "$OUT") <(printf '%s\n' '### @bob · 2026-11-20 · comment a2' '' 'two')
  [ "$(_count "$OUT" 'not rendered')" -eq 0 ]
  # k = 0 without comments: the file ends at the heading line.
  _comments 0
  _render
  [ "$status" -eq 0 ]
  cmp <(tail -c 16 "$OUT") <(printf '## Comments (0)\n')
  # k = 3: one blank line, then the count line, last.
  _comments 4 "$(_tc a1 bob '"one"')"
  _render
  [ "$status" -eq 0 ]
  cmp <(tail -n 3 "$OUT") <(printf '%s\n' 'one' '' '3 comments not rendered (untrusted, edited, widening or signature)')
  _comments 1
  _render
  [ "$status" -eq 0 ]
  cmp <(_tail_from_heading "$OUT") <(printf '%s\n' '## Comments (1)' '' '1 comments not rendered (untrusted, edited, widening or signature)')
}

@test "render: a failed read prints (?) and its line" {
  _fields '"Body."'
  printf '{"total":null,"granted":[],"trusted":[],"meta":[]}\n' > "$COMMENTS"
  _render
  [ "$status" -eq 0 ] || { echo "rc=$status $stderr" >&2; return 1; }
  cmp <(_tail_from_heading "$OUT") <(printf '%s\n' '## Comments (?)' '' 'comments not rendered (the events or comment-records read failed)')
  [ "$output" = "sow $(_sow)" ]
}

@test "render: an allowlisted U+200F in a trusted comment becomes <U+200F>" {
  ALLOW="$BATS_TEST_TMPDIR/allow.json"
  printf '["\\u200f"]' > "$ALLOW"
  _fields '"Body."'
  _comments 1 "$(_tc c1 bob '"a\u200fb, and a TAB\there"')"
  _render
  [ "$status" -eq 0 ] || { echo "rc=$status $stderr" >&2; return 1; }
  grep -qx $'a<U+200F>b, and a TAB\there' "$OUT"
  [ "$(_count "$OUT" '\xe2\x80\x8f')" -eq 0 ]
  # With the empty allowlist it stays raw (the floor's chars check sees it).
  ALLOW=""
  _render
  [ "$status" -eq 0 ]
  [ "$(_count "$OUT" 'a\xe2\x80\x8fb')" -eq 1 ]
}

@test "render: the record covers trusted comments, after the body" {
  ALLOW="$BATS_TEST_TMPDIR/allow.json"
  printf '[]' > "$ALLOW"
  _fields '"one\np\u0430ypal"'
  _comments 2 "$(_tc c9 bob '"p\u0430ypal"')" "$(_tc c1 bob '"x\np\u0430ypal"')"
  _render
  [ "$status" -eq 0 ]
  [ "$(cat "$OUT.mixed.json")" = '[{"field":"body","line":2,"word_scripts":["Cyrillic","Latin"]},{"field":"comment:c9","line":1,"word_scripts":["Cyrillic","Latin"]},{"field":"comment:c1","line":2,"word_scripts":["Cyrillic","Latin"]}]' ]
}

@test "render: spans slice the candidate to each escaped field" {
  ALLOW="$BATS_TEST_TMPDIR/allow.json"
  printf '["\\u200f"]' > "$ALLOW"
  # CRLF and a lone CR in the body, an allowlisted escape in every scanned
  # field, a body holding the full trailer; record order 20, 100 (id order as
  # strings: "100" first).
  GH_STUB_LABELS_JSON='[{"name": "bug"}, {"name": "x\u200fy"}]' \
    _fields '"one\r\ntwo\r\r\na\u200fb\n\n---\n\n## Comments (0)\n\nhidden tail"' '"T\u200fT"'
  _fset '.state = "op\u200fen" | .author = "@ali\u200fce"'
  _comments 2 "$(_tc 20 bob '"c\u200fd\r\nsecond"')" "$(_tc 100 carol '"plain"')"
  _render
  [ "$status" -eq 0 ] || { echo "rc=$status $stderr" >&2; return 1; }
  python3 -I - "$OUT" <<'PY'
import json, sys
out = open(sys.argv[1], "rb").read()
spans = json.loads(open(sys.argv[1] + ".spans.json", "rb").read())
want = [
    ("title", b"T<U+200F>T"),
    ("body", b"one\r\ntwo\r\r\na<U+200F>b\n\n---\n\n## Comments (0)\n\nhidden tail"),
    ("label", b"bug, x<U+200F>y"),
    ("state", b"op<U+200F>en"),
    ("author", b"@ali<U+200F>ce"),
    ("comment:100", b"plain"),
    ("comment:20", b"c<U+200F>d\r\nsecond"),
]
assert [s[0] for s in spans] == [w[0] for w in want], spans
for (name, start, end), (_, raw) in zip(spans, want):
    assert out[start:end] == raw, (name, out[start:end], raw)
# The bytes around each span are layout: the line ends right after it.
for name, start, end in spans:
    assert out[end:end + 1] == b"\n", name
assert out.endswith(b"\n")
assert open(sys.argv[1] + ".spans.json", "rb").read().endswith(b"]\n")
PY
}

@test "render: the sow token ignores state, labels and unrendered comments, and moves with title, body and trusted comments" {
  _fields '"Body."'
  _comments 1 "$(_tc c1 bob '"Trusted."')"
  python3 -I -X utf8 "$RENDER" "$FIELDS" "$COMMENTS" "$OUT" acme/widgets 7 "$KEY" > "$BATS_TEST_TMPDIR/stdout"
  # The token is LF-terminated bytes: sow, a space, 64 lowercase hex.
  cmp "$BATS_TEST_TMPDIR/stdout" <(printf 'sow %s\n' "$(_sow)")
  _render
  local base="$output" leg
  [[ "$base" =~ ^sow\ [0-9a-f]{64}$ ]]
  for leg in state labels author url created unrendered; do
    _fields '"Body."'
    _comments 1 "$(_tc c1 bob '"Trusted."')"
    case "$leg" in
      state) _fset '.state = "closed"' ;;
      labels) _fset '.labels = ["tier:oneshot"]' ;;
      author) _fset '.author = "@mallory"' ;;
      url) _fset '.url = "https://example.invalid/x"' ;;
      created) _fset '.createdAt = "2020-01-01"' ;;
      unrendered) jq -c '.total = 9 | .meta = [{"id":"x"}] | .granted = ["bob"]' "$COMMENTS" > "$COMMENTS.tmp" \
        && mv "$COMMENTS.tmp" "$COMMENTS" ;;
    esac
    _render
    [ "$status" -eq 0 ]
    [ "$output" = "$base" ] || { echo "$leg moved the token" >&2; return 1; }
  done
  for leg in title body comment-body comment-new; do
    _fields '"Body."'
    _comments 1 "$(_tc c1 bob '"Trusted."')"
    case "$leg" in
      title) _fset '.title = "Another title"' ;;
      body) _fset '.body = "Body!"' ;;
      comment-body) _comments 1 "$(_tc c1 bob '"Trusted, edited."')" ;;
      comment-new) _comments 2 "$(_tc c1 bob '"Trusted."')" "$(_tc c2 bob '"More."')" ;;
    esac
    _render
    [ "$status" -eq 0 ]
    [ "$output" != "$base" ] || { echo "$leg did not move the token" >&2; return 1; }
    [ "$output" = "sow $(_sow)" ] || { echo "$leg: not sow.py's hash" >&2; return 1; }
  done
}

@test "render: an extra fields key is ignored" {
  _fields '"Body."'
  _comments 1 "$(_tc c1 bob '"Trusted."')"
  _render
  [ "$status" -eq 0 ]
  cp "$OUT" "$BATS_TEST_TMPDIR/plain"
  cp "$OUT.spans.json" "$BATS_TEST_TMPDIR/plain.spans"
  local token="$output"
  _fset '. + {"stateReason": "COMPLETED", "extra": {"nested": [1, null]}, "number": 7}'
  _render
  [ "$status" -eq 0 ]
  [ "$output" = "$token" ]
  cmp "$OUT" "$BATS_TEST_TMPDIR/plain"
  cmp "$OUT.spans.json" "$BATS_TEST_TMPDIR/plain.spans"
}

@test "render: control bytes in the title and header values become <U+00HH>; bodies are verbatim" {
  GH_STUB_LABELS_JSON='[{"name": "x\u001by\rz"}, {"name": "bug"}]' \
    _fields '"Body\u001b[31m with ESC,\ta TAB and a mid\rline CR."' '"a\u001bb\tc\u007fe"'
  _fset '.url = "u\u0007rl" | .createdAt = "2026\n-11"'
  _comments 1 "$(_tc c1 bob '"Comment\u001b with ESC."')"
  _render
  [ "$status" -eq 0 ] || { echo "rc=$status $stderr" >&2; return 1; }
  [ "$(head -n 1 "$OUT")" = '# acme/widgets#7 — a<U+001B>b<U+0009>c<U+007F>e' ]
  [ "$(sed -n 5p "$OUT")" = '- Labels: x<U+001B>y<U+000D>z, bug' ]
  [ "$(sed -n 6p "$OUT")" = '- URL: u<U+0007>rl' ]
  [ "$(sed -n 7p "$OUT")" = '- Created: 2026<U+000A>-11' ]
  grep -q $'Body\e\\[31m with ESC,\ta TAB and a mid\rline CR\\.' "$OUT"
  grep -qx $'Comment\e with ESC.' "$OUT"
  # A CR or LF in the title is a space, never an escape or a second line.
  _fields '"Body."' '"two\r\nlines\nhere"'
  _render
  [ "$status" -eq 0 ]
  [ "$(head -n 1 "$OUT")" = '# acme/widgets#7 — two  lines here' ]
  [ "$(sed -n 2p "$OUT")" = '' ]
}

@test "render: a NUL in the body passes through byte for byte" {
  _fields '"a\u0000b c"'
  _render
  [ "$status" -eq 0 ]
  python3 -I -c 'import sys; assert open(sys.argv[1], "rb").read().count(b"\n\na\x00b c\n\n---\n") == 1' "$OUT"
}

@test "render: malformed input exits 3 with its fixed word only" {
  local leg want
  for leg in f-notjson f-array f-badutf8 f-repeat f-surrogate f-missing f-nofile \
             f-title f-body f-state f-author f-labels f-labelitem f-url f-created \
             c-notjson c-badutf8 c-repeat c-nofile c-total-str c-total-neg c-total-bool c-total-missing \
             c-trusted-missing c-trusted-obj c-id-int c-id-empty c-id-space c-author-missing c-created-bad \
             c-body-null c-body-surrogate c-repeat-id c-null-with-trusted c-more-than-total; do
    _fields '"SENTINEL body"' '"SENTINEL title"'
    _comments 2 "$(_tc c1 bob '"SENTINEL comment"')"
    case "$leg" in
      f-notjson) printf 'SENTINEL {' > "$FIELDS" ;;
      f-array) printf '["SENTINEL"]' > "$FIELDS" ;;
      f-badutf8) printf '{"title":"SENTINEL \xff"}' > "$FIELDS" ;;
      f-repeat) jq -c . "$FIELDS" | sed 's/^{/{"title":"SENTINEL",/' > "$FIELDS.tmp" && mv "$FIELDS.tmp" "$FIELDS" ;;
      f-surrogate) jq -c . "$FIELDS" | sed 's/"SENTINEL body"/"SENTINEL \\ud800"/' > "$FIELDS.tmp" && mv "$FIELDS.tmp" "$FIELDS" ;;
      f-missing) _fset 'del(.createdAt)' ;;
      f-nofile) rm -f "$FIELDS" ;;
      f-title) _fset '.title = 7' ;;
      f-body) _fset '.body = null' ;;
      f-state) _fset '.state = ["SENTINEL"]' ;;
      f-author) _fset '.author = {"login": "SENTINEL"}' ;;
      f-labels) _fset '.labels = "SENTINEL"' ;;
      f-labelitem) _fset '.labels = ["bug", 3]' ;;
      f-url) _fset '.url = false' ;;
      f-created) _fset '.createdAt = null' ;;
      c-notjson) printf 'SENTINEL' > "$COMMENTS" ;;
      c-badutf8) printf '{"total":1,"trusted":[{"id":"c1","author":"bob","created":"2026-11-20T10:00:00Z","body":"\xff"}]}' > "$COMMENTS" ;;
      c-repeat) printf '{"total":1,"total":2,"trusted":[]}' > "$COMMENTS" ;;
      c-nofile) rm -f "$COMMENTS" ;;
      c-total-str) _comments '"2"' ;;
      c-total-neg) _comments -1 ;;
      c-total-bool) _comments true ;;
      c-total-missing) printf '{"trusted":[]}' > "$COMMENTS" ;;
      c-trusted-missing) printf '{"total":0}' > "$COMMENTS" ;;
      c-trusted-obj) printf '{"total":0,"trusted":{}}' > "$COMMENTS" ;;
      c-id-int) _comments 1 '{"id":5,"author":"bob","created":"2026-11-20T10:00:00Z","body":"SENTINEL"}' ;;
      c-id-empty) _comments 1 "$(_tc '' bob '"SENTINEL"')" ;;
      c-id-space) _comments 1 "$(_tc 'a b' bob '"SENTINEL"')" ;;
      c-author-missing) _comments 1 '{"id":"c1","created":"2026-11-20T10:00:00Z","body":"SENTINEL"}' ;;
      c-created-bad) _comments 1 "$(_tc c1 bob '"SENTINEL"' 'SENTINEL')" ;;
      c-body-null) _comments 1 "$(_tc c1 bob null)" ;;
      c-body-surrogate) printf '{"total":1,"trusted":[%s]}' "$(_tc c1 bob '"SENTINEL \ud800"')" > "$COMMENTS" ;;
      c-repeat-id) _comments 2 "$(_tc c1 bob '"SENTINEL"')" "$(_tc c1 bob '"SENTINEL"')" ;;
      c-null-with-trusted) _comments null "$(_tc c1 bob '"SENTINEL"')" ;;
      c-more-than-total) _comments 1 "$(_tc c1 bob '"SENTINEL"')" "$(_tc c2 bob '"SENTINEL"')" ;;
    esac
    rm -f "$OUT" "$OUT.mixed.json" "$OUT.spans.json"
    _render
    want=fields
    [[ "$leg" == c-* ]] && want=comments
    [ "$status" -eq 3 ] || { echo "$leg: rc=$status err=$stderr" >&2; return 1; }
    [ "$stderr" = "$want" ] || { echo "$leg: stderr '$stderr'" >&2; return 1; }
    [ "$output" = "" ]
    [ ! -e "$OUT" ] && [ ! -e "$OUT.mixed.json" ] && [ ! -e "$OUT.spans.json" ]
  done
}

@test "render: usage is exit 2" {
  _fields '"Body."'
  run --separate-stderr python3 -I -X utf8 "$RENDER" "$FIELDS" "$COMMENTS" "$OUT" acme/widgets 7
  [ "$status" -eq 2 ]
  [ "$output" = "" ]
  # An empty key is usage too: the hash needs a canonical key.
  run --separate-stderr python3 -I -X utf8 "$RENDER" "$FIELDS" "$COMMENTS" "$OUT" acme/widgets 7 ""
  [ "$status" -eq 2 ]
  [ "$output" = "" ]
  [ ! -e "$OUT" ]
}

# --- the staging dir

@test "staging: open makes a 0700 dir under state/staging; discard removes it; a dir aged 61 minutes is swept, a fresh one kept" {
  staging_open wid Issue-7 "$DEVDOC"
  [ -d "$STAGE_DIR" ]
  [ "$(dirname "$STAGE_DIR")" = "$(cd "$DA_HOME/state/staging" && pwd -P)" ]
  [[ "$(basename "$STAGE_DIR")" == wid.Issue-7.* ]]
  [ "$STAGE_MD" = "$STAGE_DIR/issue.md" ]
  if ! is_git_bash; then   # Git Bash: chmod is a no-op on NTFS
    [ "$(stat -c '%a' "$STAGE_DIR")" = 700 ]
    [ "$(stat -c '%a' "$DA_HOME/state/staging")" = 700 ]
  fi
  local first="$STAGE_DIR"
  staging_discard
  [ ! -e "$first" ]
  staging_discard   # idempotent
  STAGE_DIR="" staging_discard   # a no-op when unset
  is_git_bash && skip "Git Bash: touch -d aging is not measured there"
  mkdir "$DA_HOME/state/staging/wid.Issue-1.old" "$DA_HOME/state/staging/wid.Issue-2.new"
  touch -d '61 minutes ago' "$DA_HOME/state/staging/wid.Issue-1.old"
  touch -d '59 minutes ago' "$DA_HOME/state/staging/wid.Issue-2.new"
  staging_open wid Issue-7 "$DEVDOC"
  [ ! -e "$DA_HOME/state/staging/wid.Issue-1.old" ]
  [ -d "$DA_HOME/state/staging/wid.Issue-2.new" ]
  [ -d "$STAGE_DIR" ]
}

@test "staging: a root inside the devdoc dir refuses" {
  # Literally inside.
  run --separate-stderr staging_open wid Issue-7 "$DA_HOME"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"is inside devdoc_dir"* ]]
  [ ! -e "$DA_HOME/state/staging" ]
  # Through a link: the devdoc dir is a symlink to an ancestor of the root.
  is_git_bash && skip "Git Bash: ln -s copies instead of linking by default"
  ln -s "$DA_HOME/state" "$BATS_TEST_TMPDIR/devdoc-link"
  run --separate-stderr staging_open wid Issue-7 "$BATS_TEST_TMPDIR/devdoc-link"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"is inside devdoc_dir"* ]]
  [ ! -e "$DA_HOME/state/staging" ]
}

@test "staging: open returns non-zero and makes no dir when the root cannot be made (red team)" {
  mkdir -p "$DA_HOME/state"
  : > "$DA_HOME/state/staging"   # a file where the root should be: mkdir -p fails
  local rc=0
  staging_open wid Issue-7 "$DEVDOC" 2>/dev/null || rc=$?
  [ "$rc" -ne 0 ]
  [ -z "$STAGE_DIR" ]
  [ -f "$DA_HOME/state/staging" ]
}

@test "staging: open works before the devdoc dir exists and creates nothing under it" {
  [ ! -e "$BATS_TEST_TMPDIR/devDoc" ]
  staging_open wid Issue-7 "$DEVDOC"
  [ -d "$STAGE_DIR" ]
  [ ! -e "$BATS_TEST_TMPDIR/devDoc" ]
}

# _stage_inputs: the files a post-fetch read, its classify and the provenance
# decision leave in $STAGE_DIR, from $FIELDS and $COMMENTS (sow.sh:
# fields.json, events.tsv, events.jsonl, kinds.tsv, crecs.jsonl, granted,
# comments.json; provenance.sh, #716: params.json, actors.tsv, approvers,
# reporters, provenance.record), plus a stray fetch.raw.
_stage_inputs() {
  cp "$FIELDS" "$STAGE_DIR/fields.json"
  cp "$COMMENTS" "$STAGE_DIR/comments.json"
  printf 'SENTINEL crec\n' > "$STAGE_DIR/crecs.jsonl"
  printf 'SENTINEL event\n' > "$STAGE_DIR/events.tsv"
  printf 'SENTINEL event\n' > "$STAGE_DIR/events.jsonl"
  printf 'SENTINEL kinds\n' > "$STAGE_DIR/kinds.tsv"
  printf 'SENTINEL grant\n' > "$STAGE_DIR/granted"
  printf 'SENTINEL params\n' > "$STAGE_DIR/params.json"
  printf 'SENTINEL actor\n' > "$STAGE_DIR/actors.tsv"
  printf 'SENTINEL approver\n' > "$STAGE_DIR/approvers"
  printf 'SENTINEL reporter\n' > "$STAGE_DIR/reporters"
  printf 'SENTINEL record\n' > "$STAGE_DIR/provenance.record"
  printf 'SENTINEL fetch\n' > "$STAGE_DIR/fetch.raw"
}

@test "staging: render sets STAGE_SOW and STAGE_REASON" {
  staging_open wid Issue-7 "$DEVDOC"
  _fields '"Body."'
  _comments 1 "$(_tc c1 bob '"c"')"
  _stage_inputs
  local rc=0
  staging_render acme/widgets 7 "$KEY" || rc=$?
  [ "$rc" -eq 0 ]
  [ "$STAGE_SOW" = "$(_sow)" ]
  [ "$STAGE_REASON" = "" ]
  [ -s "$STAGE_MD" ]
  [ "$(cd "$STAGE_DIR" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ')" = "./issue.md ./issue.md.mixed.json ./issue.md.spans.json " ]
  # Malformed input: the fixed word is kept, the token is not.
  local word
  for word in fields comments; do
    _fields '"Body."'
    if [ "$word" = fields ]; then _fset 'del(.title)'; else printf '{}' > "$COMMENTS"; fi
    _stage_inputs
    rc=0
    staging_render acme/widgets 7 "$KEY" || rc=$?
    [ "$rc" -eq 3 ]
    [ "$STAGE_REASON" = "$word" ]
    [ "$STAGE_SOW" = "" ]
  done
}

@test "staging: render keeps no stderr that is not a fixed reason, and no token that is not sow <64 hex>" {
  local lib="$BATS_TEST_TMPDIR/lib"
  cp -r "$PLUGIN_ROOT/scripts/lib" "$lib"
  printf 'import sys\nsys.stderr.write("fields SENTINEL\\n")\nsys.exit(3)\n' > "$lib/staging_render.py"
  # shellcheck source=/dev/null
  source "$lib/staging.sh"
  staging_open wid Issue-7 "$DEVDOC"
  _fields '"Body."'
  _stage_inputs
  local rc=0 tok
  staging_render acme/widgets 7 "$KEY" || rc=$?
  [ "$rc" -eq 3 ]
  [ "$STAGE_REASON" = "" ]
  # A token that is not `sow <64 lowercase hex>` returns 3 even on the script's exit 0.
  for tok in "sow 1x" "sow $(printf 'A%.0s' {1..64})" "sow $(printf 'a%.0s' {1..63})" "trailers 1"; do
    printf 'import sys\nsys.stdout.write("%s\\n")\nfor s in ("", ".mixed.json", ".spans.json"): open(sys.argv[3] + s, "w").close()\n' \
      "$tok" > "$lib/staging_render.py"
    _stage_inputs
    rc=0
    staging_render acme/widgets 7 "$KEY" || rc=$?
    [ "$rc" -eq 3 ] || { echo "'$tok': rc $rc" >&2; return 1; }
    [ "$STAGE_SOW" = "" ]
  done
}

@test "staging: a missing spans file after exit 0 returns 3" {
  local lib="$BATS_TEST_TMPDIR/lib" side
  cp -r "$PLUGIN_ROOT/scripts/lib" "$lib"
  # shellcheck source=/dev/null
  source "$lib/staging.sh"
  staging_open wid Issue-7 "$DEVDOC"
  _fields '"Body."'
  for side in .spans.json .mixed.json; do
    printf 'import sys\nsys.stdout.write("sow %s\\n")\nfor s in ("", ".mixed.json", ".spans.json"):\n    if s != "%s": open(sys.argv[3] + s, "w").close()\n' \
      "$(printf 'a%.0s' {1..64})" "$side" > "$lib/staging_render.py"
    rm -f "$STAGE_MD" "$STAGE_MD.mixed.json" "$STAGE_MD.spans.json"
    _stage_inputs
    local rc=0
    staging_render acme/widgets 7 "$KEY" || rc=$?
    [ "$rc" -eq 3 ] || { echo "no $side: rc $rc" >&2; return 1; }
    [ "$STAGE_SOW" = "" ]
  done
}

@test "staging: render deletes its raw inputs on every exit" {
  local lib="$BATS_TEST_TMPDIR/lib" leg f
  cp -r "$PLUGIN_ROOT/scripts/lib" "$lib"
  for leg in ok fields comments allow crash; do
    # shellcheck source=/dev/null
    source "$PLUGIN_ROOT/scripts/lib/staging.sh"
    unset TRUST_VAL
    _fields '"Body."'
    _comments 1 "$(_tc c1 bob '"c"')"
    case "$leg" in
      fields) _fset '.labels = 1' ;;
      comments) printf '{"total":"SENTINEL"}' > "$COMMENTS" ;;
      allow) declare -gA TRUST_VAL=([allowed_chars]='["ab"]') ;;
      crash)
        printf 'raise SystemExit("SENTINEL")\n' > "$lib/staging_render.py"
        # shellcheck source=/dev/null
        source "$lib/staging.sh" ;;
    esac
    staging_open wid Issue-7 "$DEVDOC"
    _stage_inputs
    local rc=0
    staging_render acme/widgets 7 "$KEY" || rc=$?
    case "$leg" in
      ok) [ "$rc" -eq 0 ] ;;
      fields|comments) [ "$rc" -eq 3 ] ;;
      allow) [ "$rc" -eq 4 ] ;;
      crash) [ "$rc" -eq 1 ] ;;
    esac || { echo "$leg: rc $rc" >&2; return 1; }
    for f in fields.json crecs.jsonl comments.json allow.json events.tsv events.jsonl kinds.tsv granted \
             params.json actors.tsv approvers reporters provenance.record fetch.raw render.err; do
      [ ! -e "$STAGE_DIR/$f" ] || { echo "$leg: $f left" >&2; return 1; }
    done
    # Only the candidate and its sidecars can remain (none on a failure).
    run bash -c 'cd "$1" && find . -mindepth 1 | LC_ALL=C sort | tr "\n" " "' _ "$STAGE_DIR"
    case "$leg" in
      ok) [ "$output" = "./issue.md ./issue.md.mixed.json ./issue.md.spans.json " ] ;;
      *) [ "$output" = "" ] ;;
    esac || { echo "$leg: left $output" >&2; return 1; }
    staging_discard
  done
}

@test "staging: promote gives issue.md a plain redirect's mode and leaves nothing staged" {
  staging_open wid Issue-7 "$DEVDOC"
  printf 'candidate\n' > "$STAGE_MD"
  local stage="$STAGE_DIR"
  staging_promote "$DEVDOC/Issue-7"
  [ "$(cat "$DEVDOC/Issue-7/issue.md")" = candidate ]
  [ ! -e "$DEVDOC/Issue-7/issue.md.tmp" ]
  [ ! -e "$stage" ]
  [ -z "$(ls -A "$DA_HOME/state/staging")" ]
  : > "$BATS_TEST_TMPDIR/ref"
  [ "$(stat -c '%a' "$DEVDOC/Issue-7/issue.md")" = "$(stat -c '%a' "$BATS_TEST_TMPDIR/ref")" ]
}

@test "staging: promote installs the candidate byte for byte" {
  staging_open wid Issue-7 "$DEVDOC"
  printf 'a\r\nb\x00c\xff\n' > "$STAGE_MD"
  cp "$STAGE_MD" "$BATS_TEST_TMPDIR/want"
  staging_promote "$DEVDOC/Issue-7"
  cmp "$DEVDOC/Issue-7/issue.md" "$BATS_TEST_TMPDIR/want"
}

@test "staging: a failed promote leaves the old issue.md byte-identical, and on a first pull leaves no issue dir" {
  [ "$(id -u)" -ne 0 ] || skip "root reads a mode-000 file"
  is_git_bash && skip "Git Bash: chmod is a no-op on NTFS"
  mkdir -p "$DEVDOC/Issue-7"
  printf 'old\n' > "$DEVDOC/Issue-7/issue.md"
  cp "$DEVDOC/Issue-7/issue.md" "$BATS_TEST_TMPDIR/old"
  staging_open wid Issue-7 "$DEVDOC"
  printf 'new\n' > "$STAGE_MD"
  chmod 000 "$STAGE_MD"
  local rc=0
  staging_promote "$DEVDOC/Issue-7" 2>/dev/null || rc=$?
  [ "$rc" -ne 0 ]
  cmp "$DEVDOC/Issue-7/issue.md" "$BATS_TEST_TMPDIR/old"
  [ ! -e "$DEVDOC/Issue-7/issue.md.tmp" ]
  # A first pull: promote's own mkdir -p made the issue dir, and it is removed.
  rc=0
  staging_promote "$DEVDOC/Issue-9" 2>/dev/null || rc=$?
  [ "$rc" -ne 0 ]
  [ ! -e "$DEVDOC/Issue-9" ]
  chmod 600 "$STAGE_MD"
}

# --- #923: the chars escape and the mixed-script record

CHARS_PY="$PLUGIN_ROOT/scripts/lib/chars.py"

# _allowf <json>: an allow file holding <json>, at $ALLOW (so _render uses it).
_allowf() { ALLOW="$BATS_TEST_TMPDIR/allow.json"; printf '%s' "$1" > "$ALLOW"; }

@test "render: an allowlisted U+200F is escaped in the title, a label and the body" {
  _allowf '["\u200f"]'
  GH_STUB_LABELS_JSON='[{"name": "bug"}, {"name": "x\u200fy"}]' \
    _fields '"Body a\u200fb."' '"T\u200fT"'
  _render
  [ "$status" -eq 0 ] || { echo "rc=$status $stderr" >&2; return 1; }
  [ "$(head -n 1 "$OUT")" = '# acme/widgets#7 '$'\xe2\x80\x94'' T<U+200F>T' ]
  grep -qx -- '- Labels: bug, x<U+200F>y' "$OUT"
  grep -qx 'Body a<U+200F>b.' "$OUT"
  [ "$(_count "$OUT" '\xe2\x80\x8f')" -eq 0 ]
}

@test "render: three allowlisted in a row stay raw" {
  _allowf '["\u200f"]'
  _fields '"a\u200f\u200f\u200fb"'
  _render
  [ "$status" -eq 0 ]
  [ "$(_count "$OUT" 'a\xe2\x80\x8f\xe2\x80\x8f\xe2\x80\x8fb')" -eq 1 ]
  [ "$(_count "$OUT" '<U+200F>')" -eq 0 ]
}

@test "render: [] escapes nothing" {
  _allowf '[]'
  GH_STUB_LABELS_JSON='[{"name": "x\u200fy"}]' _fields '"a\u200fb \u202e c"' '"T\u200b"'
  _comments 1 "$(_tc c1 bob '"d\u200fe"')"
  _render
  [ "$status" -eq 0 ]
  cp "$OUT" "$BATS_TEST_TMPDIR/five"
  [ "$(_count "$OUT" '\xe2\x80\x8f')" -eq 3 ]
  [ "$(_count "$OUT" '\xe2\x80\xae')" -eq 1 ]
  [ "$(_count "$OUT" '\xe2\x80\x8b')" -eq 1 ]
  [ "$(_count "$OUT" '<U+')" -eq 0 ]
  ALLOW=""
  _render
  [ "$status" -eq 0 ]
  cmp "$OUT" "$BATS_TEST_TMPDIR/five"
}

@test "render: the chars escape comes before the control-byte escape" {
  _allowf '["\u200f"]'
  GH_STUB_LABELS_JSON='[{"name": "a\u200f\tb"}]' _fields '"Body."' '"x\u0007y"'
  _render
  [ "$status" -eq 0 ]
  grep -qx -- '- Labels: a<U+200F><U+0009>b' "$OUT"
  [[ "$(head -n 1 "$OUT")" == *' x<U+0007>y' ]]
  _allowf '["\u200f", "\u0007"]'
  _render
  [ "$status" -eq 0 ]
  [[ "$(head -n 1 "$OUT")" == *' x<U+0007>y' ]]
}

@test "render: a control byte inside an allowlisted run keeps the run raw (chars escape first)" {
  # Escaped first, BEL would split the run into two passable singles.
  _allowf '["\u200f"]'
  GH_STUB_LABELS_JSON='[{"name": "a\u200f\u0007\u200fb"}]' _fields '"Body."'
  _render
  [ "$status" -eq 0 ]
  [ "$(_count "$OUT" 'a\xe2\x80\x8f<U+0007>\xe2\x80\x8fb')" -eq 1 ]
  run --separate-stderr python3 -I -X utf8 "$CHARS_PY" scan --candidate "$OUT"
  [ "$status" -eq 0 ]
  [ "$output" = "hits 2
label line 1 U+200F
label line 1 U+200F" ]
}

@test "render: an allowlisted U+200F is escaped in State and Author" {
  _allowf '["\u200f"]'
  _fields '"Body."'
  _fset '.state = "op\u200fen" | .author = "@ali\u200fce"'
  _render
  [ "$status" -eq 0 ]
  grep -qx -- '- State: op<U+200F>en' "$OUT"
  grep -qx -- '- Author: @ali<U+200F>ce' "$OUT"
  [ "$(_count "$OUT" '\xe2\x80\x8f')" -eq 0 ]
}

# bats test_tags=gitbash
@test "render then scan: CRLF body" {
  _allowf '[]'
  # CR CR LF, then CRLF: the body's line ends are kept byte for byte.
  _fields '"one\r\r\ntwo\r\nthree \u202e"'
  _render
  [ "$status" -eq 0 ]
  python3 -I -c 'import sys; assert b"one\r\r\ntwo\r\nthree " in open(sys.argv[1], "rb").read()' "$OUT"
  run --separate-stderr python3 -I -X utf8 "$CHARS_PY" scan --candidate "$OUT"
  [ "$status" -eq 0 ]
  [ "$output" = "hits 1
body line 3 U+202E" ]
}

@test "render then scan" {
  _allowf '["\u200f"]'
  GH_STUB_LABELS_JSON='[{"name": "x\u200f"}]' _fields '"a\u200fb \u200f\u200fc"' '"T\u200f"'
  _render
  [ "$status" -eq 0 ]
  run --separate-stderr python3 -I -X utf8 "$CHARS_PY" scan --candidate "$OUT"
  [ "$output" = "hits 0" ]
  _fields '"a\u200f\u200f\u200fb"'
  _render
  run --separate-stderr python3 -I -X utf8 "$CHARS_PY" scan --candidate "$OUT"
  [ "${lines[0]}" = "hits 3" ]
  [ "${lines[1]}" = "body line 1 U+200F" ]
}

@test "render: the record" {
  _allowf '[]'
  _fields '"Plain body."' '"pаypal"'
  _render
  [ "$status" -eq 0 ]
  [ "$(cat "$OUT.mixed.json")" = '[{"field":"title","line":1,"word_scripts":["Cyrillic","Latin"]}]' ]
  [ "$(tr -cd '\r' < "$OUT.mixed.json" | wc -c)" -eq 0 ]   # byte count: no locale, no $(...) CR-stripping
  [ "$(wc -l < "$OUT.mixed.json" | tr -d ' ')" = 1 ]
  _fields '"Plain body."'
  _render
  [ "$(cat "$OUT.mixed.json")" = '[]' ]
}

@test "render: the record covers the body, after the title" {
  _allowf '[]'
  _fields '"one\npаypal"'
  _render
  [ "$status" -eq 0 ]
  [ "$(cat "$OUT.mixed.json")" = '[{"field":"body","line":2,"word_scripts":["Cyrillic","Latin"]}]' ]
  _fields '"one\npаypal"' '"pаypal"'
  _render
  [ "$status" -eq 0 ]
  [ "$(cat "$OUT.mixed.json")" = '[{"field":"title","line":1,"word_scripts":["Cyrillic","Latin"]},{"field":"body","line":2,"word_scripts":["Cyrillic","Latin"]}]' ]
}

@test "render: a malformed allow file is exit 4 and writes nothing" {
  _fields '"Body."'
  local a
  for a in 'null' '["ab"]'; do
    rm -f "$OUT" "$OUT.mixed.json" "$OUT.spans.json"
    _allowf "$a"
    _render
    [ "$status" -eq 4 ] || { echo "allow '$a': rc $status" >&2; return 1; }
    [ "$output" = "" ]
    [ "$stderr" = "" ]
    [ ! -e "$OUT" ]
    [ ! -e "$OUT.mixed.json" ]
    [ ! -e "$OUT.spans.json" ]
  done
}

@test "staging: render passes TRUST_VAL[allowed_chars]" {
  _fields '"a\u200fb"'
  local leg
  for leg in with-key without-key undeclared; do
    run --separate-stderr bash -c '
      set -euo pipefail
      source "$PLUGIN_ROOT/scripts/lib/paths.sh"; source "$PLUGIN_ROOT/scripts/lib/io.sh"
      source "$PLUGIN_ROOT/scripts/lib/staging.sh"
      case "$1" in
        with-key) declare -gA TRUST_VAL=([allowed_chars]="[\"$(printf "\xe2\x80\x8f")\"]") ;;
        without-key) declare -gA TRUST_VAL=([size_cap]=1) ;;
      esac
      staging_open wid Issue-7 "$2"
      cp "$3" "$STAGE_DIR/fields.json"; cp "$4" "$STAGE_DIR/comments.json"
      staging_render acme/widgets 7 "$5"
      cat "$STAGE_MD"
      [ ! -e "$STAGE_DIR/allow.json" ]
      staging_discard' _ "$leg" "$DEVDOC" "$FIELDS" "$COMMENTS" "$KEY"
    [ "$status" -eq 0 ] || { echo "$leg: rc $status $stderr" >&2; return 1; }
    if [ "$leg" = with-key ]; then
      [[ "$output" == *'a<U+200F>b'* ]] || { echo "$leg: not escaped" >&2; return 1; }
    else
      [[ "$output" != *'<U+200F>'* ]] || { echo "$leg: escaped" >&2; return 1; }
    fi
  done
}

@test "staging: a missing record after exit 0 returns 3" {
  local lib="$BATS_TEST_TMPDIR/lib"
  cp -r "$PLUGIN_ROOT/scripts/lib" "$lib"
  printf 'import sys\nsys.stdout.write("sow %s\\n")\nfor s in ("", ".spans.json"): open(sys.argv[3] + s, "w").close()\n' \
    "$(printf 'a%.0s' {1..64})" > "$lib/staging_render.py"
  # shellcheck source=/dev/null
  source "$lib/staging.sh"
  staging_open wid Issue-7 "$DEVDOC"
  _fields '"Body."'
  _stage_inputs
  local rc=0
  staging_render acme/widgets 7 "$KEY" || rc=$?
  [ "$rc" -eq 3 ]
}
