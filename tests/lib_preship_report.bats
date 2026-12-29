#!/usr/bin/env bats
# Unit tests for scripts/lib/preship-report.sh (#1240): the preship report parser,
# the input digest, the tree predicate, the report locator and the record key list.
# Expected offsets come from grep -b and wc -c, never from the lib (register
# Fork-195: no tautology). CRLF inputs are generated at test time (#962).

load 'helpers/common'
bats_require_minimum_version 1.5.0

ROOT="${BATS_TEST_DIRNAME%/tests}"
LIB="$ROOT/scripts/lib/preship-report.sh"
FX="$ROOT/tests/fixtures/preship-report"
PIN=0123456789abcdef0123456789abcdef01234567

setup() {
  SHIMBIN="$BATS_TEST_TMPDIR/shimbin"
  mkdir -p "$SHIMBIN"
}
teardown() { [ -z "${DEVAGENT_TMP:-}" ] || devagent_test_teardown; }

# parse <file> [awk]: run preship_report_parse, with `awk` forced to the named
# implementation through a PATH shim when one is given.
parse() {
  local f=$1 impl=${2:-}
  if [ -n "$impl" ]; then
    printf '#!/usr/bin/env bash\nexec %s "$@"\n' "$impl" > "$SHIMBIN/awk"
    chmod +x "$SHIMBIN/awk"
    run env PATH="$SHIMBIN:$PATH" bash -c 'source "$1" && preship_report_parse "$2"' _ "$LIB" "$f"
  else
    run bash -c 'source "$1" && preship_report_parse "$2"' _ "$LIB" "$f"
  fi
}

has() {
  printf '%s\n' "$output" | grep -Fxq -- "$1" && return 0
  printf 'missing line: %s\n--- output:\n%s\n' "$1" "$output" >&2
  return 1
}
lacks() {
  printf '%s\n' "$output" | grep -Eq -- "$1" || return 0
  printf 'unexpected match: %s\n--- output:\n%s\n' "$1" "$output" >&2
  return 1
}
# off <file> <ERE>: byte offset of the first line matching, by grep -b.
off() { grep -b -m1 -E -- "$2" "$1" | cut -d: -f1; }
fsize() { wc -c < "$1" | tr -d ' '; }
slice() { tail -c +$(($2 + 1)) "$1" | head -c $(($3 - $2)); }
# to_crlf <in> <out>: rewrite every LF line as CRLF, byte by byte.
to_crlf() {
  local l
  while IFS= read -r l || [ -n "$l" ]; do printf '%s\r\n' "$l"; done < "$1" > "$2"
  od -c "$2" | grep -q '\\r' || { echo "to_crlf: no CR written" >&2; return 1; }
}

@test "#1240 parse: the lib defines preship_report_parse" {
  run bash -c 'source "$1" && type preship_report_parse' _ "$LIB"
  [ "$status" -eq 0 ]
}

@test "#1240 parse: em-dash headings with FAIL in 3 and 4 give fail 3,4 and each section's byte range" {
  local impl f
  for impl in "" gawk mawk; do   # "": the default awk, so the test never passes vacuously
    [ -z "$impl" ] || command -v "$impl" >/dev/null || continue
    for f in "$FX/emdash-fail34.md" crlf; do
      if [ "$f" = crlf ]; then f="$BATS_TEST_TMPDIR/emdash-crlf.md"; to_crlf "$FX/emdash-fail34.md" "$f"; fi
      parse "$f" "$impl"
      [ "$status" -eq 0 ]
      has "verdict fail"
      has "failed 3,4"
      [ "$(printf '%s\n' "$output" | grep -c '^section ')" -eq 5 ]
      local n s e want st
      for n in 1 2 3 4 5; do
        case $n in 3|4) st=FAIL ;; *) st=PASS ;; esac
        s=$(off "$f" "^## $n\\. ")
        if [ "$n" -lt 5 ]; then e=$(off "$f" "^## $((n + 1))\\. "); else e=$(off "$f" '^Pinned head: '); fi
        want="section $n $st $s $e"
        has "$want"
        slice "$f" "$s" "$e" | head -n1 | grep -q "^## $n\\. " || { echo "slice $n ($impl $f) does not start at its heading" >&2; return 1; }
      done
      has "pinned $PIN"
      has "tree clean"
      has "model opus"
    done
  done
}

@test "#1240 parse: colon headings, all PASS, give pass" {
  parse "$FX/colon-pass.md"
  [ "$status" -eq 0 ]
  has "verdict pass"
  has "failed -"
  lacks '^why '
}

@test "#1240 parse: a count parenthetical after the status reads section 1 PASS" {
  grep -Fxq '## 1. Acceptance criteria executed: PASS (4 PASS, 0 FAIL)' "$FX/count-paren.md"
  parse "$FX/count-paren.md"
  has "section 1 PASS $(off "$FX/count-paren.md" '^## 1\. ') $(off "$FX/count-paren.md" '^## 2\. ')"
  has "verdict pass"   # the bold verdict form counts too
}

@test "#1240 parse: a parenthetical then one carried suffix is PASS" {
  parse "$FX/paren-carried.md"
  has "verdict pass"
  printf '%s\n' "$output" | grep -q '^section 2 PASS '
}

@test "#1240 parse: two carried suffixes are unknown" {
  parse "$FX/carried-twice.md"
  [ "$status" -eq 0 ]
  has "verdict unknown"
  has "why unreadable heading at byte $(off "$FX/carried-twice.md" '^## 3\. ')"
}

@test "#1240 parse: of two Verdict lines the last counts" {
  parse "$FX/verdicts-fail-then-pass.md"
  has "verdict pass"
  parse "$FX/verdicts-pass-then-fail.md"
  has "verdict fail"
  has "failed 4"
}

@test "#1240 parse: a verdict status followed by a pipe or a letter is no verdict line" {
  parse "$FX/verdict-pipe.md"
  has "verdict unknown"
  has "why no verdict line"
  parse "$FX/verdict-passed.md"
  has "verdict unknown"
  has "why no verdict line"
}

@test "#1240 parse: a missing section is unknown" {
  parse "$FX/missing-section4.md"
  has "verdict unknown"
  has "why missing section 4"
}

@test "#1240 parse: a verdict that contradicts the statuses is unknown" {
  parse "$FX/fail-no-fail-section.md"
  has "verdict unknown"
  has "why verdict contradicts statuses"
  parse "$FX/pass-with-fail-section.md"
  has "verdict unknown"
  has "why verdict contradicts statuses"
  has "failed 3"
  parse "$FX/pass-with-na.md"
  has "verdict pass"
  printf '%s\n' "$output" | grep -q '^section 3 N/A '
}

@test "#1240 parse: a missing Tree at end line is unknown" {
  parse "$FX/missing-tree.md"
  has "verdict unknown"
  has "why missing Tree at end line"
  has "tree -"
  parse "$FX/missing-pinned.md"
  has "verdict unknown"
  has "why missing Pinned head line"
  has "pinned -"
}

@test "#1240 parse: a quoted Pinned head line in a section body does not end that section" {
  local f="$FX/quoted-pinned.md"
  parse "$f"
  has "verdict pass"
  has "section 3 PASS $(off "$f" '^## 3\. ') $(off "$f" '^## 4\. ')"
  has "pinned $PIN"
}

@test "#1240 parse: tests and fix files lines are returned per item" {
  local f="$FX/evidence-items.md"
  parse "$f"
  [ "$status" -eq 0 ]
  has "verdict pass"
  local a1 a2 f1 f2 s2 s3
  a1=$(off "$f" '^### AC1\. '); a2=$(off "$f" '^### AC2\. ')
  f1=$(off "$f" '^### F1\. '); f2=$(off "$f" '^### F2\. ')
  s2=$(off "$f" '^## 2\. '); s3=$(off "$f" '^## 3\. ')
  [ "$(printf '%s\n' "$output" | grep -c '^item ')" -eq 4 ]   # bullets open no item (r6 B1)
  has "item 1 $a1 $a2 AC1. Parser cases"
  has "item 1 $a2 $s2 AC2. Recording"
  has "item 2 $f1 $f2 F1. BLOCKING: the parser dies inside a subshell"
  has "item 2 $f2 $s3 F2. MAJOR: the digest hides a failed cat"
  [ "$(printf '%s\n' "$output" | grep -c '^evidence ')" -eq 4 ]
  local line s e kind sec item payload
  while IFS= read -r line; do
    s=$(grep -b -F -x -- "$line" "$f" | head -n1 | cut -d: -f1)
    e=$((s + ${#line}))
    case $line in tests:*) kind=tests; payload=${line#tests: } ;; *) kind=fix-files; payload=${line#fix files: } ;; esac
    if [ "$s" -lt "$a2" ]; then sec=1 item=$a1; elif [ "$s" -lt "$s2" ]; then sec=1 item=$a2
    elif [ "$s" -lt "$f2" ]; then sec=2 item=$f1; else sec=2 item=$f2; fi
    has "evidence $sec $kind $s $e $item $payload"
  done < <(grep -E '^(tests|fix files): ' "$f")
  has "evidence 1 tests $(off "$f" '^tests: tests/lib_preship') $(( $(off "$f" '^tests: tests/lib_preship') + $(grep '^tests: tests/lib_preship' "$f" | wc -c) - 1 )) $a1 tests/lib_preship_report.bats::#1240 parse: colon headings, all PASS, give pass; tests/x.bats::a name with ; inside"
  printf '%s\n' "$output" | grep -Fq ' tests/test_mod.py::TestThing::test_case[param-1]'
}

@test "#1240 parse: an evidence line outside any ### entry has no item" {
  local f="$FX/evidence-no-item.md"
  parse "$f"
  has "verdict pass"
  has "tree dirty"
  local s1 s3
  s1=$(off "$f" '^tests: tests/a\.bats'); s3=$(off "$f" '^tests: tests/b\.bats')
  local l1='tests: tests/a.bats::bold lead' l3='tests: tests/b.bats::in section three'
  has "evidence 1 tests $s1 $((s1 + ${#l1})) - ${l1#tests: }"
  has "evidence 3 tests $s3 $((s3 + ${#l3})) - ${l3#tests: }"
  lacks '^item '
}

@test "#1240 parse: a fenced evidence line is ignored" {
  local f="$FX/fenced-evidence.md"
  parse "$f"
  [ "$(printf '%s\n' "$output" | grep -c '^evidence ')" -eq 1 ]
  printf '%s\n' "$output" | grep -Eq "^evidence 1 tests [0-9]+ [0-9]+ $(off "$f" '^### AC1\. ') tests/real\.bats::yes\$"
}

@test "#1240 parse: fenced headings and evidence lines are not read; a fenced FAIL or a repeated section is unknown" {
  parse "$FX/fenced-heading.md"   # a PASS report quoting a FAIL one: fails closed
  has "verdict unknown"
  has "why FAIL line inside a fence"
  [ "$(printf '%s\n' "$output" | grep -c '^section 3 ')" -eq 1 ]
  lacks '^evidence '
  parse "$FX/fences-nested.md"
  has "verdict unknown"
  has "why FAIL line inside a fence"
  [ "$(printf '%s\n' "$output" | grep -c '^section 3 ')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | grep -c '^section 4 PASS ')" -eq 1 ]
  parse "$FX/duplicate-section.md"
  has "verdict unknown"
  has "why duplicate section 3"
}

@test "#1240 parse: a stray fence opener before a quoted passing report is unknown, never pass" {
  # An indented closer read as an opener inverts every later fence; the quoted
  # report's lines would otherwise be the ones read.
  parse "$FX/stray-fence-quoted-pass.md"
  has "verdict unknown"
  has "why unclosed fence"
  # Even parity: the quote left unclosed, or a later fence that flips it back.
  local f
  for f in stray-fence-unclosed-quote stray-fence-appendix; do
    parse "$FX/$f.md"
    has "verdict unknown"
    has "why FAIL line inside a fence"
  done
}

@test "#1240 parse: a line of inline code opens no fence" {
  parse "$FX/inline-code-quoted-pass.md"
  has "verdict fail"
  has "failed 3"
  has "tree dirty"
}

@test "#1240 parse: a rule-1a heading stays inside section 1's range" {
  local f="$FX/rule-1a.md"
  parse "$f"
  has "verdict pass"
  has "section 1 PASS $(off "$f" '^## 1\. ') $(off "$f" '^## 2\. ')"
  lacks '^section 1a'
  has "item 1 $(off "$f" '^### 1a\. ') $(off "$f" '^## 2\. ') 1a. Rule 1a: PASS"
}

@test "#1240 parse: a file with no trailing newline ends its last section at the file size" {
  local f="$BATS_TEST_TMPDIR/no-eol.md"
  { cat "$FX/colon-pass.md"; printf 'Trailing note after the verdict'; } > "$f"
  [ "$(tail -c1 "$f" | od -An -c | tr -d ' ')" = t ]
  # A missing Pinned head line leaves section 5 open to EOF.
  local g="$BATS_TEST_TMPDIR/no-eol-open.md"
  head -c -1 "$FX/missing-pinned.md" > "$g"
  parse "$g"
  has "section 5 PASS $(off "$g" '^## 5\. ') $(fsize "$g")"
  parse "$f"
  has "verdict pass"
}

@test "#1240 parse: an awk without interval expressions parses the same" {
  command -v gawk >/dev/null || skip "gawk not installed"
  # mawk before 1.3.4-20200717 (Debian 12, Ubuntu 22.04) reads {n} as literal
  # braces. This shim makes gawk do the same to every {n} and {n,m} in the program
  # (gawk reads \{n\} as literal braces), so the parse must not depend on them.
  cat > "$SHIMBIN/awk" <<'SHIM'
#!/usr/bin/env bash
args=()
for a in "$@"; do
  while [[ "$a" =~ ^(.*[^\\])\{([0-9]+(,[0-9]*)?)\}(.*)$ ]]; do
    a="${BASH_REMATCH[1]}\\{${BASH_REMATCH[2]}\\}${BASH_REMATCH[4]}"
  done
  args+=("$a")
done
exec gawk "${args[@]}"
SHIM
  chmod +x "$SHIMBIN/awk"
  run env PATH="$SHIMBIN:$PATH" awk 'BEGIN { print ("aa" ~ /^a{2}$/) }'
  [ "$output" = 0 ]   # the shim does what it claims
  local f want
  for f in colon-pass emdash-fail34 paren-carried carried-twice evidence-items; do
    want="$(bash -c 'source "$1" && preship_report_parse "$2"' _ "$LIB" "$FX/$f.md")"
    run env PATH="$SHIMBIN:$PATH" bash -c 'source "$1" && preship_report_parse "$2"' _ "$LIB" "$FX/$f.md"
    [ "$status" -eq 0 ]
    [ "$output" = "$want" ] || { printf '%s differs:\n%s\n--- want\n%s\n' "$f" "$output" "$want"; return 1; }
  done
}

@test "#1240 parse: an unreadable file exits 2; an empty file is unknown with missing section 1" {
  parse "$BATS_TEST_TMPDIR/does-not-exist.md"
  [ "$status" -eq 2 ]
  parse "$FX/empty.md"
  [ "$status" -eq 0 ]
  has "verdict unknown"
  has "why missing section 1"
  has "failed -"
  has "pinned -"
  has "tree -"
}

# ---- Task 2: input digest, tree predicate, locator, key list ------------------

# _proj: a hermetic project (helpers/common), its issue dir, and a scratch plugin
# root whose version and verifier file the digest hashes.
_proj() {
  devagent_test_setup
  CFG="$HOME/.claude/devagent/config.toml"
  ST="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
  ISSUE_DIR="$DEVDOC_DIR/Issue-1"
  PROOT="$DEVAGENT_TMP/plugin"
  mkdir -p "$PROOT/.claude-plugin" "$PROOT/agents"
  printf '{\n  "name": "devagent",\n  "version": "9.9.9"\n}\n' > "$PROOT/.claude-plugin/plugin.json"
  printf 'verifier v1\n' > "$PROOT/agents/preship-verifier.md"
}
# _lib <fn> [args...]: call a lib function with the step scripts' libs sourced.
_lib() {
  run --separate-stderr bash -c '
    for l in paths io config state active ci; do . "$DEVAGENT_ROOT/scripts/lib/$l.sh" || exit 9; done
    . "$DEVAGENT_ROOT/scripts/lib/preship-report.sh" || exit 9
    "$@"' _ "$@"
}
_digest() { _lib preship_inputs_digest "$TEST_PROJECT" "$ISSUE_DIR" "$PROOT"; }
# _req_checks <toml value>: set required_checks right after the project header.
_req_checks() {
  local line out=""
  while IFS= read -r line; do
    out+="$line"$'\n'
    [ "$line" != "[project.$TEST_PROJECT]" ] || out+="required_checks = $1"$'\n'
  done < "$CFG"
  printf '%s' "$out" > "$CFG"
}
# Independent framing, straight from the issue text: <name>\0<len>\0<bytes>.
_frame() { printf '%s\0%s\0' "$1" "$(wc -c < "$2" | tr -d ' ')"; cat "$2"; }
_absent() { printf '%s\0absent' "$1"; }
_lit() { printf '%s\0%s\0%s' "$1" "$(printf '%s' "$2" | wc -c | tr -d ' ')" "$2"; }

@test "#1240 digest: the lib defines the digest, tree, locate and code backend functions" {
  run bash -c 'source "$1" && type preship_inputs_digest preship_tree_state preship_report_locate preship_code_backend_line' _ "$LIB"
  [ "$status" -eq 0 ]
}

@test "#1240 digest: equals an independently framed sha256 of the fixture" {
  _proj
  printf 'line one\nline two\n' > "$BATS_TEST_TMPDIR/issue-lf.md"
  to_crlf "$BATS_TEST_TMPDIR/issue-lf.md" "$ISSUE_DIR/issue.md"
  printf 'review body\n' > "$ISSUE_DIR/analysis/2026-12-01-review.md"
  printf 'review redmr body\n' > "$ISSUE_DIR/analysis/2026-12-02-review-redmr.md"
  mkdir -p "$ISSUE_DIR/evidence/sub"
  printf 'evidence a\n' > "$ISSUE_DIR/evidence/sub/a.txt"
  local want
  want=$( { _frame issue.md "$ISSUE_DIR/issue.md"
            _absent imPlan.md
            _frame analysis/2026-12-01-review.md "$ISSUE_DIR/analysis/2026-12-01-review.md"
            _frame analysis/2026-12-02-review-redmr.md "$ISSUE_DIR/analysis/2026-12-02-review-redmr.md"
            _frame evidence/sub/a.txt "$ISSUE_DIR/evidence/sub/a.txt"
            _lit required-checks.sh ""
            _lit "code backend" ""
            _lit "plugin version" 9.9.9
            _lit "agents/preship-verifier.md sha256" "$(sha256sum < "$PROOT/agents/preship-verifier.md" | cut -c1-64)"
          } | sha256sum | cut -c1-64)
  _digest
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ] || { printf 'got  %s\nwant %s\nstderr %s\n' "$output" "$want" "$stderr"; return 1; }
}

@test "#1240 digest: each input group moves it" {
  _proj
  printf 'issue\n' > "$ISSUE_DIR/issue.md"
  _digest; [ "$status" -eq 0 ]; local prev=$output
  _moved() {
    _digest
    [ "$status" -eq 0 ] || { echo "$1: rc $status: $stderr"; return 1; }
    [ "$output" != "$prev" ] || { echo "$1 did not move the digest"; return 1; }
    prev=$output
  }
  printf 'issue edited\n' > "$ISSUE_DIR/issue.md";                 _moved issue.md
  printf 'plan\n' > "$ISSUE_DIR/imPlan.md";                        _moved imPlan.md
  printf 'r2\n' > "$ISSUE_DIR/analysis/2026-12-01-redmr-r2.md";    _moved redmr-r2
  mkdir -p "$ISSUE_DIR/evidence/x"; printf 'y\n' > "$ISSUE_DIR/evidence/x/y.txt"; _moved evidence
  _req_checks '["Zeta check"]';                                    _moved required_checks
  sed -i 's/9\.9\.9/9.9.10/' "$PROOT/.claude-plugin/plugin.json";  _moved "plugin version"
  printf 'verifier v2\n' > "$PROOT/agents/preship-verifier.md";    _moved "verifier file"
}

@test "#1240 digest: mr.md, preship.md, analysis/rejected/ and a superseded report do not move it" {
  _proj
  printf 'issue\n' > "$ISSUE_DIR/issue.md"
  printf 'review\n' > "$ISSUE_DIR/analysis/2026-12-01-review.md"
  _digest; [ "$status" -eq 0 ]; local d0=$output
  printf 'mr\n' > "$ISSUE_DIR/mr.md"
  printf 'report\n' > "$ISSUE_DIR/preship.md"
  mkdir -p "$ISSUE_DIR/analysis/rejected"
  printf 'rejected\n' > "$ISSUE_DIR/analysis/rejected/2026-12-08-review-preship.md"
  printf 'old\n' > "$ISSUE_DIR/analysis/2026-12-08-120000-preship-superseded.md"
  _digest
  [ "$status" -eq 0 ]
  [ "$output" = "$d0" ]
}

@test "#1240 digest: the code backend entry is the line preship-deferred.sh prints" {
  _proj
  _req_checks '["Zeta check"]'
  git -C "$SOURCE_DIR" commit -q --allow-empty -m base
  devagent_state_set "$ST" baseline_sha "$(git -C "$SOURCE_DIR" rev-parse HEAD)"
  git -C "$SOURCE_DIR" commit -q --allow-empty -m head
  devagent_state_set "$ST" preship_pin_head "$(git -C "$SOURCE_DIR" rev-parse HEAD)"
  run --separate-stderr "$DEVAGENT_ROOT/scripts/preship-deferred.sh" "$TEST_PROJECT" Issue-1
  [ "$status" -eq 0 ] || { echo "deferred rc $status: $stderr"; return 1; }
  local want
  want=$(printf '%s\n' "$output" | grep '^code backend: ')
  [ -n "$want" ]
  _lib preship_code_backend_line "$TEST_PROJECT"
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ] || { printf 'got  %s\nwant %s\n' "$output" "$want"; return 1; }
}

@test "#1240 digest: a failing required-checks.sh fails the digest" {
  _proj
  _req_checks '"not a list"'
  _digest
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -n "$stderr" ]
}

@test "#1240 tree: clean, a modified tracked file is dirty, an untracked file stays clean" {
  _proj
  _lib preship_tree_state "$SOURCE_DIR"
  [ "$status" -eq 0 ]; [ "$output" = clean ]
  printf 'x\n' >> "$SOURCE_DIR/README.md"
  _lib preship_tree_state "$SOURCE_DIR"
  [ "$status" -eq 0 ]; [ "$output" = dirty ]
  git -C "$SOURCE_DIR" checkout -q -- README.md
  printf 'u\n' > "$SOURCE_DIR/untracked.txt"
  _lib preship_tree_state "$SOURCE_DIR"
  [ "$status" -eq 0 ]; [ "$output" = clean ]
  _lib preship_tree_state "$DEVAGENT_TMP/not-a-repo"
  [ "$status" -eq 1 ]; [ -z "$output" ]
}

@test "#1240 locate: finds the matching file in preship.md or analysis/ and never in analysis/rejected/" {
  _proj
  mkdir -p "$ISSUE_DIR/analysis/rejected"
  printf 'report A\n' > "$ISSUE_DIR/preship.md"
  printf 'report B\n' > "$ISSUE_DIR/analysis/2026-12-08-120000-preship-superseded.md"
  printf 'report C\n' > "$ISSUE_DIR/analysis/rejected/2026-12-08-preship.md"
  local h
  h=$(sha256sum < "$ISSUE_DIR/preship.md" | cut -c1-64)
  _lib preship_report_locate "$ISSUE_DIR" "$h"
  [ "$status" -eq 0 ]; [ "$output" = preship.md ]
  h=$(sha256sum < "$ISSUE_DIR/analysis/2026-12-08-120000-preship-superseded.md" | cut -c1-64)
  _lib preship_report_locate "$ISSUE_DIR" "$h"
  [ "$status" -eq 0 ]; [ "$output" = analysis/2026-12-08-120000-preship-superseded.md ]
  h=$(sha256sum < "$ISSUE_DIR/analysis/rejected/2026-12-08-preship.md" | cut -c1-64)
  _lib preship_report_locate "$ISSUE_DIR" "$h"
  [ "$status" -eq 1 ]; [ -z "$output" ]
}

# ---- #1062: the closing line, which record reads ------------------------------

# _closing <want> <file> [awk]: the parse prints exactly one closing line, <want>,
# directly after its model line.
_closing() {
  parse "$2" "${3:-}"
  [ "$status" -eq 0 ] || { echo "status $status on $2"; return 1; }
  local got; got="$(printf '%s\n' "$output" | sed -n '/^model /{n;p;}')"
  [ "$got" = "closing $1" ] && [ "$(printf '%s\n' "$output" | grep -c '^closing ')" -eq 1 ] \
    || { printf 'want closing %s (awk: %s) for:\n%s\n--- got\n%s\n' "$1" "${3:-default}" "$(cat "$2")" "$output"; return 1; }
}

@test "#1062 closing: the verdict-line table, under every awk" {
  local impl row want f="$BATS_TEST_TMPDIR/r.md" n=0
  for impl in "" gawk mawk; do
    [ -z "$impl" ] || command -v "$impl" >/dev/null || continue
    while IFS= read -r row; do
      want="${row%%|*}"
      printf '%b' "${row#*|}" > "$f"
      _closing "$want" "$f" "$impl" || return 1
      n=$((n + 1))
    done <<'EOF'
pass|x\nVerdict: PASS\n
pass|x\nVerdict: PASS — all five verifications pass\n
pass|x\nVerdict: PASS (gate open)\n
pass|x\r\nVerdict: PASS\r\n
pass|x\nVerdict: PASS.\n
pass|x\n**Verdict: PASS**\n
pass|Verdict: FAIL\nfixed\nVerdict: PASS\n
pass|x\nVerdict: PASS
other|x\nVerdict: FAIL\n
other|x\nVerdict: SHIP\n
other|x\nVerdict: PASSED\n
other|x\nVerdict: PASS/FAIL\n
other|x\n## Verdict: PASS\n
other|Verdict: PASS\nVerdict: SHIP\n
other|Verdict: PASS\n## Verdict: FAIL\n
other|Verdict: PASS\n  Verdict: FAIL\n
other|Verdict: PASS\n> Verdict: FAIL\n
other|Verdict: PASS\n- Verdict: FAIL\n
other|Verdict: PASS\n_Verdict: FAIL_\n
other|Verdict: PASS\n| Verdict: FAIL |\n
other|Verdict: PASS\n+ Verdict: FAIL\n
other|Verdict: PASS\n1. Verdict: FAIL\n
other|Verdict: PASS\n1) Verdict: FAIL\n
other|Verdict: PASS\n\tVerdict: FAIL\n
other|Verdict: PASS\nVerdict\t: FAIL\n
other|Verdict: PASS\nVerdict\t-\tFAIL\n
other|Verdict: PASS\n**Final** verdict: FAIL\n
other|Verdict: PASS\nFinal **verdict**: FAIL\n
other|Verdict: PASS\nverdict: fail\n
other|Verdict: PASS\nVERDICT: FAIL\n
other|Verdict: PASS\n**Verdict**: FAIL\n
other|Verdict: PASS\nVerdict : FAIL\n
other|Verdict: PASS\nVerdict - FAIL\n
other|Verdict: PASS\nVerdict — FAIL\n
other|Verdict: PASS\nVerdict – FAIL\n
other|Verdict: PASS\nFinal verdict: FAIL\n
other|Verdict: PASS\n**Final verdict:** FAIL\n
other|Verdict: PASS\n_Final verdict: FAIL_\n
pass|VERDICT: FAIL\nfixed\nVerdict: PASS\n
pass|Verdict: PASS\nThe verdict above: from the closing step\n
pass|Verdict: PASS\n- verdict-show: prints it\n
other|```\nVerdict: SHIP\n```\n
other|```\nVerdict: PASS\n```\n
other|```\nVerdict: PASS\n```\ncut off mid-sen
other|## 1. x: FAIL\n```\nVerdict: PASS\n
other|x\nVerdict: PASS\n```\na stray opener after the verdict\n
other|## 1. x: FAIL\n```sh\nrun\n## 2. y: FAIL\nThe earlier report ended:\n```\nVerdict: PASS\n```\ncut off mid-sen
pass|```\nVerdict: PASS\n```\nVerdict: PASS\n
other|Verdict: PASS\n```\nVerdict: SHIP\n```\n
other|no verdict here\n
other|
EOF
  done
  [ "$n" -ge 51 ]
}

@test "#1062 closing: a FAIL then a fenced PASS is other, whatever else is missing" {
  local f="$BATS_TEST_TMPDIR/r.md" tail='\n```\nVerdict: PASS\n```\n'
  { cat "$FX/emdash-fail34.md"; printf '%b' "$tail"; } > "$f"
  _closing other "$f"; has "verdict fail"
  { grep -v '^Tree at end:' "$FX/emdash-fail34.md"; printf '%b' "$tail"; } > "$f"
  _closing other "$f"; has "verdict unknown"
  { printf 'x\nVerdict: FAIL\n'; printf '%b' "$tail"; } > "$f"
  _closing other "$f"
}

@test "#1062 closing: a fenced FAIL before a last PASS is other" {
  local f="$BATS_TEST_TMPDIR/r.md"
  printf 'x\n```\nVerdict: FAIL\n```\nVerdict: PASS\n' > "$f"
  _closing other "$f"
}

@test "#1062 closing: a report the parser calls unknown still prints it" {
  _closing pass "$FX/missing-section4.md"
  has "verdict unknown"
}

@test "#1062 closing agrees with verdict on every fixture" {
  local f v c np=0 nf=0
  for f in "$FX"/*.md; do
    parse "$f"; [ "$status" -eq 0 ]
    v="$(printf '%s\n' "$output" | sed -n 's/^verdict //p')"
    c="$(printf '%s\n' "$output" | sed -n 's/^closing //p')"
    case "$v" in
      pass) np=$((np + 1)); [ "$c" = pass ] || { echo "$f: verdict pass, closing '$c'"; return 1; } ;;
      fail) nf=$((nf + 1)); [ "$c" = other ] || { echo "$f: verdict fail, closing '$c'"; return 1; } ;;
    esac
  done
  [ "$np" -ge 1 ]; [ "$nf" -ge 1 ]
}

@test "#1240 keys: PRESHIP_RECORD_KEYS lists the twelve record keys in order" {
  run bash -c 'source "$1" && printf "%s\n" "${PRESHIP_RECORD_KEYS[@]}"' _ "$LIB"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 12 ]
  [ "$output" = "$(printf '%s\n' preship_verdict preship_verdict_head preship_verdict_failed preship_verdict_report preship_verdict_model preship_verdict_inputs preship_verdict_baseline preship_verdict_tree preship_pin_tree preship_pin_baseline preship_pin_inputs preship_pin_report)" ]
}

@test "#1240 the spec's state-key paragraph names every key in PRESHIP_RECORD_KEYS" {
  local spec="$ROOT/docs/specs/2026-05-19-devagent-plugin-design.md" k para n=0
  para="$(awk '/^Per-issue context \(#98, #240\)/{f=1} f&&/^$/{exit} f' "$spec")"
  [ -n "$para" ]
  while IFS= read -r k; do
    n=$((n + 1))
    [[ "$para" == *"\`$k\`"* ]] || { echo "the spec paragraph lacks \`$k\`"; return 1; }
  done < <(bash -c 'source "$1" && printf "%s\n" "${PRESHIP_RECORD_KEYS[@]}"' _ "$LIB")
  [ "$n" -eq 12 ]
}

# ---- #930: preship_latest_report <issue-dir> review|redmr ----------------------

# _fresh <fn> [args...]: <fn> with the lib alone sourced, so it needs no other lib.
_fresh() { run --separate-stderr bash -c 'source "$1"; shift; "$@"' _ "$LIB" "$@"; }
_lr() { _fresh preship_latest_report "$@"; }

@test "#930 latest report: run 10 beats run 9, the later date beats the higher run, legacy -r<N> and unsuffixed names are still read" {
  local d="$BATS_TEST_TMPDIR/Issue-7" a
  a="$d/analysis"; mkdir -p "$a"
  touch "$a/2026-12-15-review-run9.md" "$a/2026-12-15-review-run10.md"
  _lr "$d" review
  [ "$status" -eq 0 ]
  [ "$output" = analysis/2026-12-15-review-run10.md ]
  touch "$a/2026-12-16-review-run1.md"
  _lr "$d" review
  [ "$output" = analysis/2026-12-16-review-run1.md ]
  # Within a date: -run<N> over -r<N> over unsuffixed, then the highest N.
  touch "$a/2026-12-17-redmr.md"
  _lr "$d" redmr
  [ "$output" = analysis/2026-12-17-redmr.md ]
  touch "$a/2026-12-17-redmr-r2.md" "$a/2026-12-17-redmr-r10.md"
  _lr "$d" redmr
  [ "$output" = analysis/2026-12-17-redmr-r10.md ]
  touch "$a/2026-12-17-redmr-run1.md"
  _lr "$d" redmr
  [ "$output" = analysis/2026-12-17-redmr-run1.md ]
  # An older date's legacy name only: still read.
  rm -f "$a"/*
  touch "$a/2026-10-01-redmr-r3.md"
  _lr "$d" redmr
  [ "$output" = analysis/2026-10-01-redmr-r3.md ]
  # Review falls back to the legacy root review.md.
  printf 'r\n' > "$d/review.md"
  _lr "$d" review
  [ "$status" -eq 0 ]
  [ "$output" = review.md ]
}

@test "#930 latest report: review-redmr.md, a candidate, a rejected report and comment-1.review.md never match; none returns 1" {
  local d="$BATS_TEST_TMPDIR/Issue-7" a
  a="$d/analysis"; mkdir -p "$a/rejected"
  touch "$a/2026-12-15-review-redmr.md" "$a/2026-12-15-review-run2.candidate.md" "$a/2026-12-15-redmr-run1.candidate.md" \
        "$a/rejected/2026-12-16-review-run3.md" "$a/rejected/2026-12-16-redmr-run3.md" "$a/comment-1.review.md" \
        "$a/2026-12-15-redmr-run0.md" "$a/2026-12-15-redmr-runx.md"
  _lr "$d" review
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  _lr "$d" redmr
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  _lr "$d" preship
  [ "$status" -eq 2 ]
}

@test "#930 digest: a leftover candidate does not change the inputs digest" {
  _proj
  printf 'issue\n' > "$ISSUE_DIR/issue.md"
  printf 'review\n' > "$ISSUE_DIR/analysis/2026-12-15-review-run1.md"
  _digest; [ "$status" -eq 0 ]; local prev=$output
  printf 'staged\n' > "$ISSUE_DIR/analysis/2026-12-15-review-run2.candidate.md"
  printf 'staged\n' > "$ISSUE_DIR/analysis/2026-12-15-redmr-run1.candidate.md"
  _digest; [ "$status" -eq 0 ]
  [ "$output" = "$prev" ]
}

_chain() { _fresh preship_report_chain "$@"; }

@test "#930 report chain: the runs since the last full run, highest last; a legacy latest is alone; none returns 1" {
  local d="$BATS_TEST_TMPDIR/Issue-7" a
  a="$d/analysis"; mkdir -p "$a"
  _chain "$d" review
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  printf '## Summary\n1 blocking\n' > "$a/2026-12-14-review-run1.md"
  printf '## Summary\n1 blocking\n\n## Previous findings\n- P1: open\n' > "$a/2026-12-14-review-run2.md"
  printf '## Summary\n1 blocking\n' > "$a/2026-12-15-review-run3.md"
  printf '## Summary\n0 blocking\n\n## Previous findings\n- P1: resolved\n' > "$a/2026-12-15-review-run4.md"
  printf '## Summary\n0 blocking\n\n## Previous findings\n- P1: resolved\n' > "$a/2026-12-16-review-run5.md"
  _chain "$d" review
  [ "$status" -eq 0 ]
  [ "$output" = "analysis/2026-12-15-review-run3.md analysis/2026-12-15-review-run4.md analysis/2026-12-16-review-run5.md" ]
  # A fenced '## Previous findings' is not a ledger: run 5 is then a full run.
  printf '## Summary\n0 blocking\n\n~~~\n## Previous findings\n~~~\n' > "$a/2026-12-16-review-run5.md"
  _chain "$d" review
  [ "$output" = "analysis/2026-12-16-review-run5.md" ]
  # A legacy report of a later date is alone.
  printf 'legacy\n' > "$a/2026-12-17-review-r2.md"
  _chain "$d" review
  [ "$output" = "analysis/2026-12-17-review-r2.md" ]
}

@test "#911 parse: a section 6 PASS is read; a section 6 FAIL under a PASS verdict is unknown" {
  local f="$BATS_TEST_TMPDIR/six.md"
  sed 's/^Pinned head: /## 6. Owed checks gated: PASS\n&/' "$FX/colon-pass.md" > "$f"
  parse "$f"
  has "verdict pass"
  has "section 6 PASS $(off "$f" '^## 6\. ') $(off "$f" '^Pinned head: ')"
  sed -i 's/^## 6\. .*/## 6. Owed checks gated: FAIL/' "$f"
  parse "$f"
  has "verdict unknown"
  has "why verdict contradicts statuses"
  has "failed 6"
}
