#!/usr/bin/env bats
# Unit tests for scripts/lib/preship-report.sh (#1240): the preship report parser,
# the input digest, the tree predicate, the report locator and the record key list.
# Expected offsets come from grep -b and wc -c, never from the lib (register
# Fork-195: no tautology). CRLF inputs are generated at test time (#962).

load 'lib/bats-helpers'

LIB="$PLUGIN_ROOT/scripts/lib/preship-report.sh"
FX="$PLUGIN_ROOT/tests/fixtures/preship-report"
PIN=0123456789abcdef0123456789abcdef01234567

setup() {
  SHIMBIN="$BATS_TEST_TMPDIR/shimbin"
  mkdir -p "$SHIMBIN"
}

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
  for impl in gawk mawk; do
    command -v "$impl" >/dev/null || continue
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

@test "#1240 parse: fenced headings, verdicts and evidence lines are ignored; a repeated section is unknown" {
  parse "$FX/fenced-heading.md"
  has "verdict pass"
  [ "$(printf '%s\n' "$output" | grep -c '^section 3 ')" -eq 1 ]
  lacks '^evidence '
  parse "$FX/fences-nested.md"
  has "verdict pass"
  [ "$(printf '%s\n' "$output" | grep -c '^section 3 ')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | grep -c '^section 4 PASS ')" -eq 1 ]
  parse "$FX/duplicate-section.md"
  has "verdict unknown"
  has "why duplicate section 3"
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

@test "#1240 parse: an awk without interval expressions gives unknown, not a literal parse" {
  # The lib probes the running awk with /^a{2}$/. This shim rewrites that probe
  # to /^a\{2\}$/, which gawk reads as literal braces, the way an interval-less
  # awk reads {2}; everything else runs on gawk unchanged.
  cat > "$SHIMBIN/awk" <<'SHIM'
#!/usr/bin/env bash
probe='/^a{2}$/' lit='/^a\{2\}$/'
args=()
for a in "$@"; do args+=("${a//"$probe"/"$lit"}"); done
exec gawk "${args[@]}"
SHIM
  chmod +x "$SHIMBIN/awk"
  run env PATH="$SHIMBIN:$PATH" awk 'BEGIN { print ("aa" ~ /^a{2}$/) }'
  [ "$output" = 0 ]   # the shim does what it claims
  run env PATH="$SHIMBIN:$PATH" bash -c 'source "$1" && preship_report_parse "$2"' _ "$LIB" "$FX/colon-pass.md"
  [ "$status" -eq 0 ]
  has "verdict unknown"
  has "why awk lacks interval expressions"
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
