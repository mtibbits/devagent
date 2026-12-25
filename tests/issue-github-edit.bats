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

# --- edit-body ----------------------------------------------------------------
# The fixture is post-comment's: an owned GitHub tracker, alpha with
# push_mr = true, and a review record. $POST is the new body and $BASE the body
# the edit was made from.

BASE_PASS="post-gate: permission pass
post-gate: base pass"
GATE_PASS="$BASE_PASS
post-gate: tracker pass
post-gate: names pass
post-gate: review pass"
ISSUE_URL=https://github.com/acme/widgets/issues/7

# _texts <base-format> <new-format> [<current-format>]: printf formats for the
# base, the new body with its review record, and the tracker's body (the base
# when not given). A fresh stub state.
_texts() {
  BASE="$BATS_TEST_TMPDIR/base.md"
  rm -f "$GH_STUB_GATE_DIR"/issue.* "$GH_STUB_ARGV_LOG"
  # shellcheck disable=SC2059  # the formats are the fixture
  { printf "$1" > "$BASE"; printf "$2" > "$POST"; printf "${3-$1}" > "$CUR"; }
  pg_record
  pg_issue_body "$CUR"
}
# _ready: a one-line edit of a three-line body.
_ready() { _texts 'one\ntwo\nthree\n' 'one\ntwo, edited\nthree\n'; }
# _edit: edit-body on the fixture texts.
_edit() {
  pg_run "$PG_GITHUB" edit-body acme/widgets 7 --project alpha --issue Issue-7 \
    --file "$POST" --base "$BASE" --review "$RECORD"
}
# _no_write: no PATCH reached the stub, and nothing reached stdout.
_no_write() {
  [ "$(pg_patches)" -eq 0 ] || { echo "a body was written" >&2; return 1; }
  [ ! -e "$GH_STUB_GATE_DIR/issue.body" ] || { echo "a body was written" >&2; return 1; }
  if grep -qF -- '[PATCH]' "$GH_STUB_ARGV_LOG" 2>/dev/null; then echo "a PATCH was made" >&2; return 1; fi
  [ -z "$output" ] || { echo "stdout: $output" >&2; return 1; }
}
# _held <check> <cause…>: exit leak-held, that hold as the only hold and the
# last gate line, and no write.
_held() { pg_holds "$@" && _no_write; }
# _made: the edit was written once, byte for byte, and its URL printed.
_made() {
  [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; return 1; }
  [ "$(pg_gate_lines)" = "$GATE_PASS" ] || { echo "lines: $stderr" >&2; return 1; }
  [ "$output" = "$ISSUE_URL" ] || { echo "stdout: $output" >&2; return 1; }
  [ "$(pg_patches)" -eq 1 ] || { echo "patches: $(pg_patches)" >&2; return 1; }
  cmp "$POST" "$GH_STUB_GATE_DIR/issue.body"
}

@test "[gh edit-body] a clean edit replaces the body once and prints the issue URL" {
  local before
  _ready
  before="$(cat "$POST" "$BASE" | sha256sum)"
  _edit
  _made
  [ "$stderr" = "$GATE_PASS" ]
  [ "$(pg_gets)" -eq 2 ]
  [ "$(tail -n 1 "$GH_STUB_ARGV_LOG")" = \
    "[api] [--hostname] [github.com] [--method] [PATCH] [repos/acme/widgets/issues/7] [-F] [body=@-] GH_HOST=<unset>" ]
  [ "$(cat "$POST" "$BASE" | sha256sum)" = "$before" ]
  # a CRLF body with no final newline is sent as it is.
  _texts 'one\r\ntwo' 'one\r\ntwo\r\nthree'
  _edit
  _made
}

@test "[gh edit-body] its gate lines are post-comment's plus base" {
  _ready
  _edit
  local edit_lines; edit_lines="$(pg_gate_lines)"
  pg_run "$PG_GITHUB" post-comment acme/widgets 7 --project alpha --issue Issue-7 --file "$POST" --review "$RECORD"
  [ "$status" -eq 0 ]
  [ -n "$(pg_gate_lines)" ]
  [ "$(grep -v '^post-gate: base ' <<<"$edit_lines")" = "$(pg_gate_lines)" ]
}

@test "[gh edit-body] a base that differs only in line endings matches" {
  _texts 'one\r\ntwo\r\n' 'one\ntwo\nthree\n' 'one\ntwo\n'
  _edit; _made
  _texts 'one\ntwo\n' 'one\ntwo\nthree\n' 'one\r\ntwo\r\n'
  _edit; _made
  # controls: a lone CR, and a CR CR LF, are not line endings.
  _texts 'one\rtwo\n' 'one\ntwo\nthree\n' 'one\ntwo\n'
  _edit; _held base body-changed
  _texts 'one\r\r\ntwo\n' 'one\ntwo\nthree\n' 'one\ntwo\n'
  _edit; _held base body-changed
}

@test "[gh edit-body] a name the base already holds does not block" {
  local s="$PG_SENTINEL"
  _texts "one\n$s here\nthree\n" "one\n$s here\nthree, edited\n"
  _edit; _made
  # the last line of a base with no final newline, with text put after it.
  _texts "one\n$s here" "one\n$s here\nthree\n"
  _edit; _made
  # a CRLF base and an LF new body.
  _texts "one\r\n$s here\r\nthree\r\n" "one\n$s here\nthree\nfour\n"
  _edit; _made
}

@test "[gh edit-body] an added name holds at its line in the new body" {
  local s="$PG_SENTINEL"
  _texts 'one\ntwo\nthree\n' "one\ntwo\n$s here\nthree\n"
  _edit; _held names names-hit hits=1 lines=3
  # the base holds the same line higher up: only the added copy counts.
  _texts "one\n$s here\nthree\n" "one\n$s here\nthree\nfour\n$s here\n"
  _edit; _held names names-hit hits=1 lines=5
  # an added line that looks like a diff header.
  _texts 'one\ntwo\n' "one\n++ $s\ntwo\n"
  _edit; _held names names-hit hits=1 lines=2
}

@test "[gh edit-body] every line the base lacks is scanned" {
  # The added-lines list itself; the test above holds a name through it.
  local n=0 old new records="$BATS_TEST_TMPDIR/records"
  while IFS='|' read -r old new; do
    _texts "$old" "$new"
    bash -c '. "$1"; . "$2"; trap pg_cleanup EXIT; _gh_added_lines "$3" "$4" "$5"' _ \
      "$PG_GITHUB" "$PG" "$BASE" "$POST" "$records" || { echo "pair: $old -> $new" >&2; false; }
    python3 - "$records" "$BASE" "$POST" <<'PY' || { echo "pair: $old -> $new" >&2; false; }
import sys
rec, base, new = (open(p, "rb").read() for p in sys.argv[1:])
new, base = (s.split(b"\n") for s in (new.removesuffix(b"\n"), base.removesuffix(b"\n")))
seen = set()
for line in rec.split(b"\n")[:-1]:
    n, text = line.split(b"\t", 1)
    assert new[int(n) - 1] == text, (n, text)
    seen.add(int(n))
# What is not recorded is what the edit keeps: lines of the base, in its order.
kept = iter(base)
for i, text in enumerate(new, 1):
    assert i in seen or text in kept, ("not recorded", i, text)
PY
    n=$((n + 1))
  done <<'PAIRS'
a\nb\n|new\na\nb\n
a\nb\n|a\nnew\nb\n
a\nb\n|a\nb\nnew\nlast\n
a\nb\nc\n|a\nchanged\nc\n
a\nb\nc\nd\n|d\nc\nb\na\n
a\nb\nc\n|a\nc\n
a\nb\n|a\n++ a\nb\n
a\nb\n|a\n-- a\nb\n
a\nb\n|a\n@@ -1 +1 @@\nb\nafter\n
a\nb|a\n\\ No newline\nb
a\nb\n|a\n\tindented\nb\n
|first\nsecond
PAIRS
  [ "$n" -eq 12 ]
}

@test "[gh edit-body] a diff with no file header is an error, never a shorter list" {
  local bin="$BATS_TEST_TMPDIR/no-header" records="$BATS_TEST_TMPDIR/records"
  local -a list=(bash -c '. "$1"; . "$2"; trap pg_cleanup EXIT; _gh_added_lines "$3" "$4" "$5"' _
    "$PG_GITHUB" "$PG")
  _texts 'a\n' 'a\nnew\n'
  run "${list[@]}" "$BASE" "$POST" "$records"
  [ "$status" -eq 0 ]
  [ "$(cat "$records")" = $'2\tnew' ]
  mkdir "$bin"
  printf '%s\n' '#!/usr/bin/env bash' "printf '%s\\n' '@@ -1,0 +2 @@' '+new'" 'exit 1' > "$bin/diff"
  chmod +x "$bin/diff"
  PATH="$bin:$PATH" run "${list[@]}" "$BASE" "$POST" "$records"
  [ "$status" -ne 0 ]
}

@test "[gh edit-body] a body changed since the base holds body-changed" {
  # on the first send
  _texts 'one\ntwo\n' 'one\ntwo\nthree\n' 'one\ntwo, by someone else\n'
  _edit; _held base body-changed
  [ "$(pg_gate_lines)" = "post-gate: permission pass
post-gate: base hold body-changed" ]
  # on a second call with the same saved base, after a names-hit was cleared
  _texts 'one\ntwo\n' "one\ntwo\n$PG_SENTINEL\n"
  _edit; _held names names-hit hits=1 lines=3
  printf '%s\n' "# public: $PG_SENTINEL" zzqother > "$PG_LIST"
  printf 'one\ntwo, by someone else\n' > "$CUR"; pg_issue_body "$CUR"
  _edit; _held base body-changed
  # control: with the body as it was, the cleared edit is made.
  pg_issue_body "$BASE"
  _edit; _made
  # between the two reads
  _ready
  printf 'one\ntwo, by someone else\nthree\n' > "$CUR"; pg_issue_body "$CUR" 2
  _edit; _held base body-changed
  [ "$(pg_gate_lines)" = "$GATE_PASS
post-gate: base hold body-changed" ]
  [ "$(pg_gets)" -eq 2 ]
}

@test "[gh edit-body] an edit that already landed writes nothing and exits 0" {
  # _landed: exit 0 with the URL, on the permission and base lines alone.
  _landed() {
    [ "$status" -eq 0 ] || { echo "rc=$status: $stderr" >&2; return 1; }
    [ "$output" = "$ISSUE_URL" ] || { echo "stdout: $output" >&2; return 1; }
    [ "$(pg_gate_lines)" = "$BASE_PASS" ] || { echo "$stderr" >&2; return 1; }
  }
  _texts 'one\n' 'one\ntwo\n' 'one\ntwo\n'
  _edit; _landed
  [ "$(pg_patches)" -eq 0 ]
  _texts 'one\n' 'one\ntwo\n' 'one\r\ntwo\r\n'
  _edit; _landed
  [ "$(pg_patches)" -eq 0 ]
  # it landed between the two reads: nothing is sent.
  _ready
  pg_issue_body "$POST" 2
  _edit
  [ "$status" -eq 0 ]
  [ "$output" = "$ISSUE_URL" ]
  [ "$(pg_gate_lines)" = "$GATE_PASS" ]
  [ "$(pg_patches)" -eq 0 ]
  # gh failed after the tracker took the PATCH: the next call finds it made.
  _ready
  echo 1 > "$GH_STUB_GATE_DIR/issue.patch.rc"
  _edit
  [ "$status" -eq 1 ]
  [ "$(pg_patches)" -eq 1 ]
  _edit; _landed
  [ "$(pg_patches)" -eq 1 ]
}

@test "[gh edit-body] a failed read holds tracker-unavailable" {
  _ready
  echo 1 > "$GH_STUB_GATE_DIR/issue.rc"
  _edit; _held base tracker-unavailable
  [ "$(pg_gate_lines | head -n 1)" = "post-gate: permission pass" ]
  _ready
  echo 1 > "$GH_STUB_GATE_DIR/issue.2.rc"
  _edit; _held base tracker-unavailable
  [ "$(pg_gate_lines | head -n 5)" = "$GATE_PASS" ]
  _ready
  printf '[]\n' > "$GH_STUB_GATE_DIR/issue.json"
  _edit; _held base tracker-unavailable
}

@test "[gh edit-body] under trust it holds trust before any read" {
  _ready
  trust_fixture_policy "$HOME/.config/devagent/trust"
  _edit; _held permission trust
  [ "$(pg_gets)" -eq 0 ]
  # a policy that does not load refuses, before any gate line or read.
  printf 'scopes = [\n' > "$HOME/.config/devagent/trust/policy.toml"
  _edit
  [ "$status" -eq 9 ]
  [ -z "$(pg_gate_lines)" ]
  _no_write
  [ "$(pg_gh_calls)" -eq 0 ]
  # push_mr off holds before any read too.
  rm -rf "$HOME/.config/devagent"
  PG_ALPHA_PUSH=false pg_config
  _edit; _held permission push-mr project=alpha
  [ "$(pg_gets)" -eq 0 ]
}

@test "[gh edit-body] usage faults exit 2 before any gate line" {
  _ready
  local base=(--project alpha --issue Issue-7 --file "$POST" --base "$BASE" --review "$RECORD") i a drop
  # _usage <args…>: exit 2, the verb's usage line, no gate line, no call.
  _usage() {
    pg_run "$PG_GITHUB" edit-body "$@"
    [ "$status" -eq 2 ] || { echo "rc=$status for: $*: $stderr" >&2; return 1; }
    [ -z "$(pg_gate_lines)" ] || { echo "a gate line for: $*" >&2; return 1; }
    [[ "$stderr" == *"github.sh: usage: edit-body <repo> <num> --project <name> --issue <issue-dir-name> --file <body> --base <base> --review <record>"* ]] \
      || { echo "no usage line for: $*: $stderr" >&2; return 1; }
    [ "$(pg_gh_calls)" -eq 0 ] || { echo "a gh call for: $*" >&2; return 1; }
    _no_write
  }
  _usage
  _usage acme/widgets
  _usage acme/widgets 7
  _usage acme/widgets 07 "${base[@]}"
  _usage acme/widgets 12345678901 "${base[@]}"
  _usage a/b/c/d 7 "${base[@]}"
  for i in 0 2 4 6 8; do
    drop=("${base[@]:0:i}" "${base[@]:i+2}")
    _usage acme/widgets 7 "${drop[@]}"                                   # missing
    _usage acme/widgets 7 "${base[@]}" "${base[i]}" "${base[i+1]}"       # repeated
    _usage acme/widgets 7 "${drop[@]}" "${base[i]}" ''                   # empty
    _usage acme/widgets 7 "${drop[@]}" "${base[i]}"                      # no value
  done
  for a in --capture --bogus --draft '--issue capture' stray; do
    _usage acme/widgets 7 "${base[@]}" "$a" x
  done
  # a bare repo while GH_HOST names another host cannot run here: exit 2.
  GH_HOST=ghe.example pg_run "$PG_GITHUB" edit-body acme/widgets 7 "${base[@]}"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"host-qualify the repo"* ]]
  [ -z "$(pg_gate_lines)" ]
  _no_write
}

@test "[gh edit-body] an unreadable --file or --base exits 2 before any gate line" {
  _ready
  local good f flag
  good="$POST"
  for f in "$BATS_TEST_TMPDIR/no-such-file" "$BATS_TEST_TMPDIR"; do
    for flag in --file --base; do
      if [ "$flag" = --file ]; then POST="$f" _edit; else BASE="$f" _edit; fi
      [ "$status" -eq 2 ] || { echo "rc=$status for $flag $f: $stderr" >&2; false; }
      [ "$stderr" = "github.sh: edit-body: $flag $f is not a readable file; nothing was written" ]
      [ "$(pg_gh_calls)" -eq 0 ]
      _no_write
    done
  done
  [ "$POST" = "$good" ]
  # no private copy can be made: exit 2 too.
  TMPDIR="$BATS_TEST_TMPDIR/no-such-dir" _edit
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"private snapshot"* ]]
  [ -z "$(pg_gate_lines)" ]
  _no_write
}

@test "[gh edit-body] a --file with no text exits 2 before any gate line" {
  local t
  for t in '' '\n' ' \t\r\n\n'; do
    _texts 'one\ntwo\n' "$t"
    _edit
    [ "$status" -eq 2 ] || { echo "rc=$status for '$t': $stderr" >&2; false; }
    [ "$stderr" = "github.sh: edit-body: --file $POST has no text and would clear the issue; nothing was written" ]
    [ "$(pg_gh_calls)" -eq 0 ]
    _no_write
  done
  # control: one character is text.
  _texts 'one\ntwo\n' '.\n'
  _edit
  [ "$status" -eq 0 ]
}

@test "[gh edit-body] a failed PATCH exits 1; an answer without html_url exits 5" {
  local json
  _ready
  echo 1 > "$GH_STUB_GATE_DIR/issue.patch.rc"
  _edit
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$(pg_gate_lines)" = "$GATE_PASS" ]
  [ "$(pg_patches)" -eq 1 ]
  for json in '{}' '{"html_url":"http://github.com/x"}'; do
    _ready
    printf '%s\n' "$json" > "$GH_STUB_GATE_DIR/issue.patch.json"
    _edit
    [ "$status" -eq 5 ] || { echo "rc=$status for answer: $json: $stderr" >&2; false; }
    [ -z "$output" ]
    [[ "$stderr" == *"the body was probably replaced"* ]]
    [ "$(pg_patches)" -eq 1 ]
  done
}

@test "[gh edit-body] the snapshots are removed on every exit" {
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"
  mkdir "$TMPDIR"
  _ready
  _edit; _made
  [ -z "$(ls -A "$TMPDIR")" ]
  _texts 'one\n' 'one\ntwo\n' 'other\n'
  _edit; _held base body-changed
  [ -z "$(ls -A "$TMPDIR")" ]
  _ready
  echo 1 > "$GH_STUB_GATE_DIR/issue.patch.rc"
  _edit
  [ "$status" -eq 1 ]
  [ -z "$(ls -A "$TMPDIR")" ]
}
