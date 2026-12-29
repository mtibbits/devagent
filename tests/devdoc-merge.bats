#!/usr/bin/env bats
# tests/devdoc-merge.bats — #1365: scripts/lib/devdoc-merge.py, the devDoc
# merger that merges WBS.md rows by entry (three-way, against the merge base).
#
# Task 1 legs: the CLI grammar and exit codes, the entry key, the value groups
# and their fixed rules, row rendering through wbs-parser.py's own
# render_document (U2), line endings, and the no-new-parser-warning check.
#
# Helpers:
#   _m <base> <ours> <theirs>   write the sides (printf %b; '-' = absent at its
#                               commit), run a one-line 'wbs' manifest for
#                               proj/WBS.md with theirs named origin/main; sets
#                               rc and out (stdout and stderr together)
#   _rows <file> [<key>]        the file's rows through the merger's reader
#                               (wbs-parser.py parse_text): key -> [glyph, text,
#                               meta, parent] as JSON, sorted keys; with <key>,
#                               that row only
#   _sym <base> <ours> <theirs> _m both ways round; both rc 0 and equal _rows,
#                               else it fails; leaves the (theirs, ours) run
# Only the manifest-path leg needs Git Bash (an MSYS mktemp -d path); it carries
# the per-test gitbash tag. The CRLF legs are byte checks any shell can run.

bats_require_minimum_version 1.5.0   # run --separate-stderr

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
. "$(dirname "$BATS_TEST_FILENAME")/lib/hermetic-env.bash"

MERGE="$REPO/scripts/lib/devdoc-merge.py"

# Load the merger (argv[1]) as module m, then run the snippet's body.
PYLOAD='import importlib.util as u, json, sys
s = u.spec_from_file_location("devdoc_merge", sys.argv[1]); m = u.module_from_spec(s); s.loader.exec_module(m)
def rd(p): return open(p, "rb").read().decode("utf-8")
'
PYROWS="$PYLOAD"'
d = m.read_wbs(rd(sys.argv[2]), "here")
rows = {m.key_text(r.key): [r.glyph, r.text, r.meta, m.key_text(r.parent)] for r in d.rows}
sys.stdout.write(json.dumps(rows if len(sys.argv) < 4 else rows.get(sys.argv[3]), sort_keys=True))'

setup() {
  D="$BATS_TEST_TMPDIR/m"
  mkdir -p "$D"
  # The real citation grammar, spelled once in potholes.sh (Issue-585).
  CITE="$(. "$REPO/scripts/lib/potholes.sh" && printf '%s' "$POTHOLES_CITE_TAIL_RE")"
  [ -n "$CITE" ]
}

_side() {   # _side <content|-> <name>: print the manifest field
  if [ "$1" = - ]; then printf -- '-'; else printf '%b' "$1" > "$D/$2"; printf '%s' "$2"; fi
}

_m() {
  rm -f "$D/b" "$D/o" "$D/t" "$D/out"
  local b o t
  b="$(_side "$1" b)"; o="$(_side "$2" o)"; t="$(_side "$3" t)"
  printf 'wbs\tproj/WBS.md\t%s\t%s\t%s\tout\n' "$b" "$o" "$t" > "$D/manifest"
  run python3 -I -X utf8 "$MERGE" "$D/manifest" origin/main "$CITE"
  rc="$status"; out="$output"
}

_rows() {
  python3 -I -X utf8 -c "$PYROWS" "$MERGE" "$@"
}

_sym() {
  local first
  _m "$1" "$2" "$3"
  [ "$rc" -eq 0 ] || { echo "ours first: rc $rc: $out"; return 1; }
  first="$(_rows "$D/out")"
  _m "$1" "$3" "$2"
  [ "$rc" -eq 0 ] || { echo "theirs first: rc $rc: $out"; return 1; }
  SYM="$(_rows "$D/out")"
  [ "$first" = "$SYM" ] || { printf 'asymmetric:\n%s\n%s\n' "$first" "$SYM"; return 1; }
}

_is() {   # _is <got> <want>
  [ "$1" = "$2" ] || { printf 'got:  %s\nwant: %s\n' "$1" "$2"; return 1; }
}

@test "#1365 wbs: different keys of one row both kept" {
  _sym '- [ ] Title {issue: Issue-1, est: 1w}\n' \
       '- [ ] Title {issue: Issue-1, est: 1w, priority: P1}\n' \
       '- [x] Title {issue: Issue-1, est: 1w, status_src: tracker}\n'
  _m '- [ ] Title {issue: Issue-1, est: 1w}\n' \
     '- [ ] Title {issue: Issue-1, est: 1w, priority: P1}\n' \
     '- [x] Title {issue: Issue-1, est: 1w, status_src: tracker}\n'
  [ "$rc" -eq 0 ]
  _is "$(_rows "$D/out" Issue-1)" \
    '["x", "Title", {"est": "1w", "issue": "Issue-1", "priority": "P1", "status_src": "tracker"}, null]'
}

@test "#1365 wbs: a status changed on one side survives an estimate changed on the other" {
  local b='- [ ] T {issue: Issue-1, est: 1w, est_src: derived}\n'
  local o='- [ ] T {issue: Issue-1, est: 2d, est_src: confirmed}\n'
  local t='- [~] T {issue: Issue-1, est: 1w, est_src: derived, status_src: checklist}\n'
  _sym "$b" "$o" "$t"
  _is "$(_rows "$D/out" Issue-1)" \
    '["~", "T", {"est": "2d", "est_src": "confirmed", "issue": "Issue-1", "status_src": "checklist"}, null]'
}

@test "#1365 wbs: further-along status wins, either side first" {
  # One row per case: base glyph, ours glyph, theirs glyph, the winner's glyph.
  # Each side's status_src names the side, so the winner's must come with it.
  local row bg og tg win src
  for row in ' |~|x|x|theirs' ' |x|~|x|ours' '~| |x|x|theirs' ' |-|~|-|ours'; do
    IFS='|' read -r bg og tg win src <<< "$row"
    _sym "- [$bg] T {issue: Issue-1}\n" \
         "- [$og] T {issue: Issue-1, status_src: checklist}\n" \
         "- [$tg] T {issue: Issue-1, status_src: tracker}\n"
    _m "- [$bg] T {issue: Issue-1}\n" \
       "- [$og] T {issue: Issue-1, status_src: checklist}\n" \
       "- [$tg] T {issue: Issue-1, status_src: tracker}\n"
    [ "$rc" -eq 0 ]
    if [ "$src" = ours ]; then src=checklist; else src=tracker; fi
    _is "$(_rows "$D/out" Issue-1)" "[\"$win\", \"T\", {\"issue\": \"Issue-1\", \"status_src\": \"$src\"}, null]"
  done
}

@test "#1365 wbs: done vs dropped refuses naming issue and key" {
  _m '- [ ] T {issue: Issue-1}\n' '- [x] T {issue: Issue-1}\n' '- [-] T {issue: Issue-1}\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: Issue-1 status: '[x]' here, '[-]' on origin/main (merge base: '[ ]')"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: unranked status refuses" {
  _m '- [ ] T {issue: Issue-1}\n' '- [!] T {issue: Issue-1}\n' '- [x] T {issue: Issue-1}\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: Issue-1 status: '[!]' here, '[x]' on origin/main (merge base: '[ ]')"
  _m '- [ ] T {issue: Issue-1}\n' '- [x] T {issue: Issue-1}\n' '- [P] T {issue: Issue-1}\n'
  [ "$rc" -eq 1 ]
}

@test "#1365 wbs: mr travels with the further-along status" {
  _sym '- [~] T {issue: Issue-1, status_src: mr, mr: open}\n' \
       '- [x] T {issue: Issue-1, status_src: tracker}\n' \
       '- [~] T {issue: Issue-1, status_src: mr, mr: merged}\n'
  _is "$(_rows "$D/out" Issue-1)" '["x", "T", {"issue": "Issue-1", "status_src": "tracker"}, null]'
}

@test "#1365 wbs: equal status takes status_src by precedence" {
  # ours src|ours mr|theirs src|theirs mr|winning src|winning mr ('' = absent)
  local row os om ts tm ws wm o t want
  for row in 'tracker|a|checklist|b|tracker|a' 'checklist|a|mr|b|checklist|a' 'mr|a|||mr|a'; do
    IFS='|' read -r os om ts tm ws wm <<< "$row"
    o="- [x] T {issue: Issue-1, status_src: $os, mr: $om}\n"
    if [ -n "$ts" ]; then t="- [x] T {issue: Issue-1, status_src: $ts, mr: $tm}\n"; else t='- [x] T {issue: Issue-1}\n'; fi
    _sym '- [ ] T {issue: Issue-1}\n' "$o" "$t"
    want="[\"x\", \"T\", {\"issue\": \"Issue-1\", \"mr\": \"$wm\", \"status_src\": \"$ws\"}, null]"
    _is "$(_rows "$D/out" Issue-1)" "$want"
  done
  _m '- [ ] T {issue: Issue-1}\n' '- [x] T {issue: Issue-1, status_src: tracker}\n' '- [x] T {issue: Issue-1, status_src: rumour}\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: Issue-1 status_src: 'tracker' here, 'rumour' on origin/main (merge base: (none))"
}

@test "#1365 wbs: equal status and status_src with different mr refuses" {
  _m '- [~] T {issue: Issue-1, status_src: mr, mr: draft}\n' \
     '- [~] T {issue: Issue-1, status_src: mr, mr: open}\n' \
     '- [~] T {issue: Issue-1, status_src: mr, mr: closed}\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: Issue-1 mr: 'open' here, 'closed' on origin/main (merge base: 'draft')"
}

@test "#1365 wbs: real title beats placeholder, either side first" {
  # The row is new on both sides: one side holds only the placeholder title.
  _sym '- [ ] Epic\n' \
       '- [ ] Epic\n  - [ ] Issue-7 {issue: Issue-7}\n' \
       '- [ ] Epic\n  - [~] Real title {issue: Issue-7}\n'
  _is "$(_rows "$D/out" Issue-7)" "[\"~\", \"Real title\", {\"issue\": \"Issue-7\"}, \"row 'Epic' #1 under top\"]"
}

@test "#1365 wbs: two real titles refuse" {
  _m '- [ ] Issue-7 {issue: Issue-7}\n' '- [ ] One title {issue: Issue-7}\n' '- [ ] Another title {issue: Issue-7}\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: Issue-7 text: 'One title' here, 'Another title' on origin/main (merge base: 'Issue-7')"
}

@test "#1365 wbs: dependency lists keep both kept plus both added" {
  _sym '- [ ] T {issue: Issue-1, depends_on: [Issue-2, Issue-3]}\n' \
       '- [ ] T {issue: Issue-1, depends_on: [Issue-2, Issue-10]}\n' \
       '- [ ] T {issue: Issue-1, depends_on: [Issue-2, Issue-3, Issue-4]}\n'
  _is "$(_rows "$D/out" Issue-1)" '[" ", "T", {"depends_on": ["Issue-2", "Issue-4", "Issue-10"], "issue": "Issue-1"}, null]'
  grep -qF -- '- [ ] T {issue: Issue-1, depends_on: [Issue-2, Issue-4, Issue-10]}' "$D/out"
  # One entry renders bare: ours dropped the key, theirs swapped Issue-2 for Issue-4.
  _sym '- [ ] T {issue: Issue-1, depends_on: Issue-2}\n' \
       '- [ ] T {issue: Issue-1}\n' \
       '- [ ] T {issue: Issue-1, depends_on: [Issue-2, Issue-4]}\n'
  _is "$(cat "$D/out")" '- [ ] T {issue: Issue-1, depends_on: Issue-4}'
  # Nothing kept by both and nothing added: the key goes.
  _sym '- [ ] T {issue: Issue-1, depends_on: [Issue-2, Issue-3]}\n' \
       '- [ ] T {issue: Issue-1, depends_on: Issue-2}\n' \
       '- [ ] T {issue: Issue-1, depends_on: Issue-3}\n'
  _is "$(cat "$D/out")" '- [ ] T {issue: Issue-1}'
}

@test "#1365 wbs: two priorities refuse" {
  _m '- [ ] T {issue: Issue-1, priority: P3}\n' '- [ ] T {issue: Issue-1, priority: P1}\n' '- [ ] T {issue: Issue-1, priority: P2}\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: Issue-1 priority: 'P1' here, 'P2' on origin/main (merge base: 'P3')"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: estimate pair contested refuses" {
  _m '- [ ] T {issue: Issue-1, est: 1w, est_src: derived}\n' \
     '- [ ] T {issue: Issue-1, est: 2d, est_src: confirmed}\n' \
     '- [ ] T {issue: Issue-1, est: 3d, est_src: confirmed}\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: Issue-1 est: '2d' here, '3d' on origin/main (merge base: '1w')"
  # The source alone contested is the same pair.
  _m '- [ ] T {issue: Issue-1, est: 1w}\n' \
     '- [ ] T {issue: Issue-1, est: 2d, est_src: confirmed}\n' \
     '- [ ] T {issue: Issue-1, est: 2d, est_src: derived}\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: Issue-1 est_src: 'confirmed' here, 'derived' on origin/main (merge base: (none))"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: CRLF kept and untouched lines byte-identical" {
  local b o t
  b='# WBS\r\n\r\nSome prose.\r\n- [ ] A {issue: Issue-1}\r\n- [ ] B {issue: Issue-2, est: 1w}\r\n- [ ] C {issue: Issue-3}\r\n'
  o='# WBS\r\n\r\nSome prose.\r\n- [ ] A {issue: Issue-1}\r\n- [ ] B {issue: Issue-2, est: 2h}\r\n- [ ] C {issue: Issue-3}\r\n'
  t='# WBS\r\n\r\nSome prose.\r\n- [ ] A {issue: Issue-1}\r\n- [ ] B {issue: Issue-2, est: 1w, priority: P1}\r\n- [x]  C  {issue: Issue-3}\r\n'
  _m "$b" "$o" "$t"
  [ "$rc" -eq 0 ]
  # CRs counted with python3, never grep (Git Bash CR potholes).
  run python3 -I -X utf8 -c '
import sys
out = open(sys.argv[1], "rb").read(); ours = open(sys.argv[2], "rb").read(); theirs = open(sys.argv[3], "rb").read()
lines = out.splitlines(keepends=True); ol = ours.splitlines(keepends=True); tl = theirs.splitlines(keepends=True)
assert out.count(b"\r") == len(lines) == out.count(b"\r\n") == 6, (out.count(b"\r"), len(lines))
for i in (0, 1, 2, 3):
    assert lines[i] == ol[i], (i, lines[i], ol[i])
assert lines[4] == b"- [ ] B {issue: Issue-2, est: 2h, priority: P1}\r\n", lines[4]
assert lines[5] == tl[5], lines[5]
' "$D/out" "$D/o" "$D/t"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#1365 wbs: mixed line endings refuse" {
  _m '- [ ] T {issue: Issue-1}\n' '- [x] T {issue: Issue-1}\r\n' '- [ ] T {issue: Issue-1, priority: P1}\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: line endings differ: CRLF here, LF on origin/main"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: no warning neither side had" {
  local b='- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n'
  _m "$b" '- [ ] A {issue: Issue-1, priority: high}\n- [ ] B {issue: Issue-2}\n' \
          '- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2, h: 9}\n'
  [ "$rc" -eq 0 ]
  run python3 -I -X utf8 -c "$PYLOAD"'
t = m.wbs_parser.parse_text(rd(sys.argv[2]))
ws = [w.split(": ", 1)[1] for w in m.wbs_parser.collect_parse_warnings(t)] + t["exclusion_warnings"]
sys.stdout.write(json.dumps(ws))' "$MERGE" "$D/out"
  _is "$output" "[\"priority 'high' is not P0, P1, P2, P3 or P4; ignored\", \"h '9' is not an integer from 0 to 4\"]"
  # Control for the refusal branch: a merged text with a third warning.
  run python3 -I -X utf8 -c "$PYLOAD"'
merged = rd(sys.argv[2]) + "- [ ] C {issue: Issue-3, thinking: bogus}\n"
sys.stdout.write(json.dumps(m.new_warnings(merged, rd(sys.argv[3]), rd(sys.argv[4]))))' "$MERGE" "$D/out" "$D/o" "$D/t"
  [ "$status" -eq 0 ]
  [[ "$output" == '["thinking '"'bogus'"' is not one of: '*'"]' ]] || { echo "$output"; false; }
}

@test "#1365 wbs: a row only one side changed is byte-identical to that side's line" {
  _m '- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n' \
     '- [~] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n' \
     '- [ ] A {issue: Issue-1}\n- [x]   B   {issue: Issue-2,  priority: P1}\n'
  [ "$rc" -eq 0 ]
  _is "$(cat "$D/out")" "$(printf '%b' '- [~] A {issue: Issue-1}\n- [x]   B   {issue: Issue-2,  priority: P1}')"
}

@test "#1365 wbs: rows without an issue are keyed by parent, text and same-text count" {
  local b='- [ ] Epic\n  - [ ] Note\n  - [ ] Note\n'
  _sym "$b" '- [ ] Epic\n  - [ ] Note {priority: P1}\n  - [ ] Note\n' \
            '- [ ] Epic\n  - [ ] Note\n  - [x] Note\n'
  _m "$b" '- [ ] Epic\n  - [ ] Note {priority: P1}\n  - [ ] Note\n' \
          '- [ ] Epic\n  - [ ] Note\n  - [x] Note\n'
  _is "$(cat "$D/out")" "$(printf '%b' '- [ ] Epic\n  - [ ] Note {priority: P1}\n  - [x] Note')"
}

@test "#1365 wbs: same-text sibling deleted on one side and edited on the other refuses" {
  local b='- [ ] Epic\n  - [ ] Note\n  - [ ] Note\n'
  _m "$b" '- [ ] Epic\n  - [ ] Note\n' '- [ ] Epic\n  - [ ] Note\n  - [ ] Note {priority: P1}\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: row 'Note': rows of that text under one parent were added or deleted here and edited on origin/main"
  _m "$b" '- [ ] Epic\n  - [ ] Note {priority: P1}\n  - [ ] Note\n' '- [ ] Epic\n  - [ ] Note\n'
  [ "$rc" -eq 1 ]
  _is "$out" "proj/WBS.md: row 'Note': rows of that text under one parent were added or deleted on origin/main and edited here"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: one issue on two rows refuses naming the side" {
  local one='- [ ] T {issue: Issue-1}\n' two='- [ ] T {issue: Issue-1}\n- [ ] U {issue: Issue-1}\n'
  _m "$one" "$two" "$one"
  _is "$rc:$out" "1:proj/WBS.md: Issue-1 is on two rows here"
  _m "$one" "$one" "$two"
  _is "$rc:$out" "1:proj/WBS.md: Issue-1 is on two rows on origin/main"
  _m "$two" "$one" "$one"
  _is "$rc:$out" "1:proj/WBS.md: Issue-1 is on two rows in the merge base"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: U2 render_document on a one-line document keeps the terminator" {
  # wbs-parser.py's own render_document, on a one-line document parsed from one
  # row line: verbatim, glyph-patched, spliced and regenerated lines keep \r\n.
  run python3 -I -X utf8 -c "$PYLOAD"'
p = m.wbs_parser
line = "  - [ ] T {issue: Issue-1, est: 1w}\r\n"
def one(edit):
    d = p.parse_text(line); n = d["children"][0]; edit(n); return p.render_document(d)
assert one(lambda n: None) == line
assert one(lambda n: n.update(glyph="x")) == "  - [x] T {issue: Issue-1, est: 1w}\r\n"
assert one(lambda n: n["meta"].update(est="2h")) == "  - [ ] T {issue: Issue-1, est: 2h}\r\n"
assert one(lambda n: n["meta"].update(priority="P1")) == "  - [ ] T {issue: Issue-1, est: 1w, priority: P1}\r\n"
assert m.render_row(line, "~", "T2", {"issue": "Issue-1", "est": "1w"}) == "  - [~] T2 {issue: Issue-1, est: 1w}\r\n"
assert m.render_row("- [ ] T {issue: Issue-1}", " ", "T", {"issue": "Issue-1", "est": "2h"}) == "- [ ] T {issue: Issue-1, est: 2h}"
' "$MERGE"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "#1365 merger: rows added, removed or moved are not merged yet (exit 2)" {
  _m '- [ ] A {issue: Issue-1}\n' '- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n' '- [x] A {issue: Issue-1}\n'
  [ "$rc" -eq 2 ]
  [[ "$out" == *"not merged yet"* ]]
  [ ! -e "$D/out" ]
}

@test "#1365 merger: usage errors exit 2" {
  local ok='- [ ] T {issue: Issue-1}\n'
  printf '%b' "$ok" > "$D/b"; cp "$D/b" "$D/o"; cp "$D/b" "$D/t"
  _two() {   # _two <manifest text|-> [args...]: rc 2, nothing on stdout, a reason on stderr
    if [ "$1" != - ]; then printf '%b' "$1" > "$D/manifest"; fi
    shift
    run --separate-stderr python3 -I -X utf8 "$MERGE" "$@"
    [ "$status" -eq 2 ] || { echo "rc $status: $output / $stderr"; return 1; }
    [ -z "$output" ] || { echo "stdout: $output"; return 1; }
    [ -n "$stderr" ]
    [ ! -e "$D/out" ]
  }
  _two - ''
  _two - "$D/manifest" origin/main
  _two - "$D/manifest" origin/main "$CITE" extra
  _two - "$D/nope" origin/main "$CITE"
  _two 'nonsense\tproj/WBS.md\tb\to\tt\tout\n' "$D/manifest" origin/main "$CITE"
  _two 'wbs\tproj/WBS.md\tb\to\tt\n' "$D/manifest" origin/main "$CITE"
  _two 'wbs\tproj/WBS.md\tb\to\tt\tout\r\n' "$D/manifest" origin/main "$CITE"
  _two "wbs\tproj/WBS.md\t$D/b\to\tt\tout\n" "$D/manifest" origin/main "$CITE"
  _two 'wbs\tproj/WBS.md\tb\to\tmissing\tout\n' "$D/manifest" origin/main "$CITE"
  _two 'wbs\tproj/WBS.md\tb\to\tt\t-\n' "$D/manifest" origin/main "$CITE"
  _two 'wbs\tproj/WBS.md\tb\to\tt\tout\nwbs\tproj/WBS.md\tb\to\tt\tout2\n' "$D/manifest" origin/main "$CITE"
  _two 'ownership\tproj/WBS-ownership.jsonl\tb\to\tt\tout\n' "$D/manifest" origin/main "$CITE"
  _two 'potholes\ttemplates/potholes.md\tb\to\tt\tout\n' "$D/manifest" origin/main "$CITE"
  # A crash (here a blob that is not UTF-8) is exit 2 too: exit 1 is only a refusal.
  printf '\377\376- [ ] T\n' > "$D/t"
  _two 'wbs\tproj/WBS.md\tb\to\tt\tout\n' "$D/manifest" origin/main "$CITE"
  [[ "$stderr" == *"internal error"* ]]
}

@test "#1365 merger: kinds run wbs first, and a wbs-context line is read, never written" {
  printf '%b' '- [ ] T {issue: Issue-1, priority: P3}\n' > "$D/b"
  printf '%b' '- [ ] T {issue: Issue-1, priority: P1}\n' > "$D/o"
  printf '%b' '- [ ] T {issue: Issue-1, priority: P2}\n' > "$D/t"
  printf '%b' '- [ ] T {issue: Issue-1}\n' > "$D/ctx"
  # The potholes line comes first but runs last: the wbs refusal is the answer.
  printf 'potholes\ttemplates/potholes.md\tb\to\tt\tpout\nwbs\tproj/WBS.md\tb\to\tt\tout\n' > "$D/manifest"
  run python3 -I -X utf8 "$MERGE" "$D/manifest" origin/main "$CITE"
  _is "$status:$output" "1:proj/WBS.md: Issue-1 priority: 'P1' here, 'P2' on origin/main (merge base: 'P3')"
  [ ! -e "$D/out" ] && [ ! -e "$D/pout" ]
  # A wbs-context line alone: exit 0, its <out> (an input) untouched.
  printf 'wbs-context\tother/WBS.md\tb\to\tt\tctx\n' > "$D/manifest"
  run python3 -I -X utf8 "$MERGE" "$D/manifest" origin/main "$CITE"
  _is "$status:$output" "0:"
  _is "$(cat "$D/ctx")" '- [ ] T {issue: Issue-1}'
}

# bats test_tags=gitbash
@test "#1365 merger: blob paths resolve against the manifest's directory (mktemp -d)" {
  # Git Bash: the manifest's own path is MSYS (argv, converted for python3);
  # its contents name blobs relative to it, so no MSYS path is read from a file.
  local d
  d="$(mktemp -d)"
  printf '%b' '- [ ] T {issue: Issue-1}\n' > "$d/base"
  printf '%b' '- [ ] T {issue: Issue-1, priority: P1}\n' > "$d/ours"
  printf '%b' '- [x] T {issue: Issue-1}\n' > "$d/theirs"
  printf 'wbs\tproj/WBS.md\tbase\tours\ttheirs\tmerged\n' > "$d/manifest"
  cd "$BATS_TEST_TMPDIR"
  run python3 -I -X utf8 "$MERGE" "$d/manifest" origin/main "$CITE"
  [ "$status" -eq 0 ] || { echo "$output"; rm -rf "$d"; false; }
  _is "$(cat "$d/merged")" '- [x] T {issue: Issue-1, priority: P1}' || { rm -rf "$d"; false; }
  [ ! -e "$BATS_TEST_TMPDIR/merged" ]
  rm -rf "$d"
}
