#!/usr/bin/env bats
# tests/devdoc-merge.bats — #1365: scripts/lib/devdoc-merge.py, the devDoc
# merger that merges WBS.md rows by entry (three-way, against the merge base).
#
# Task 1 legs: the CLI grammar and exit codes, the entry key, the value groups
# and their fixed rules, row rendering through wbs-parser.py's own
# render_document (U2), line endings, and the no-new-parser-warning check.
# Task 2 legs: placement (parents, moves, additions, deletions), trailers and
# the preamble, the sibling-order weave, depth, and absent sides.
# Task 3 legs: ownership records (WBS-ownership.jsonl), read and written
# through wbs-estimate.py's own reader and Record.text(); helpers below.
# Task 4 legs: pothole registers (sections, entries, word-level merges);
# helpers below.
#
# Helpers:
#   _m <base> <ours> <theirs>   write the sides (printf %b; '-' = absent at its
#                               commit), run a one-line 'wbs' manifest for
#                               proj/WBS.md with theirs named origin/main; sets
#                               rc and out (stdout and stderr together); on
#                               rc 0 it also fails unless every row of either
#                               side is in the output, or was deleted on one
#                               side and unchanged on the other (_kept)
#   _rows <file> [<key>]        the file's rows through the merger's reader
#                               (wbs-parser.py parse_text): key -> [glyph, text,
#                               meta, parent] as JSON, sorted keys; with <key>,
#                               that row only
#   _sym <base> <ours> <theirs> _m both ways round; both rc 0 and equal _rows,
#                               else it fails; leaves the (theirs, ours) run
#   _kept <b> <o> <t> <out>     the no-row-goes-missing check (files or '-')
#   _ord <file>                 wbs-parser.py order_text's warnings, digits as N
# No leg here needs Git Bash: the manifest-path leg (an MSYS mktemp -d path) is in
# tests/devdoc-sync-entry.bats, which carries the gitbash file tag. The CRLF legs
# are byte checks any shell can run.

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
# Every row of ours or theirs is in the output, unless the base has it, the
# other side deleted it and this side left its values and parent unchanged.
PYKEPT="$PYLOAD"'
B, O, T, M = (m.read_wbs(None if p == "-" else rd(p), "x") for p in sys.argv[2:6])
lost = []
for side, other in ((O, T), (T, O)):
    for r in side.rows:
        rb = B.by_key.get(r.key)
        gone = (rb is not None and r.key not in other.by_key
                and (rb.values(), rb.parent) == (r.values(), r.parent))
        if r.key not in M.by_key and not gone:
            lost.append(m.key_text(r.key))
if lost:
    sys.exit("rows gone missing: " + ", ".join(sorted(set(lost))))'
PYORD="$PYLOAD"'
import re
_new, ws = m.wbs_parser.order_text(rd(sys.argv[2]))
sys.stdout.write(json.dumps([re.sub(r"[0-9]+", "N", w) for w in ws]))'

setup_file() {
  # The real citation grammar, spelled once in potholes.sh (Issue-585).
  CITE="$(. "$REPO/scripts/lib/potholes.sh" && printf '%s' "$POTHOLES_CITE_TAIL_RE")"
  [ -n "$CITE" ]
  export CITE
}

setup() {
  D="$BATS_TEST_TMPDIR/m"
  mkdir -p "$D"
}

_side() {   # _side <content|-> <name>: print the manifest field
  if [ "$1" = - ]; then printf -- '-'; else printf '%b' "$1" > "$D/$2"; printf '%s' "$2"; fi
}

_m() {
  rm -f "$D/b" "$D/o" "$D/t" "$D/out"
  local b o t
  b="$(_side "$1" b)"; o="$(_side "$2" o)"; t="$(_side "$3" t)"
  printf 'wbs\tproj/WBS.md\t%s\t%s\t%s\tout\n' "$b" "$o" "$t" > "$D/manifest"
  _merge
  if [ "$rc" -eq 0 ]; then
    _kept "$(_at "$b")" "$(_at "$o")" "$(_at "$t")" "$D/out"
  fi
}

_merge() {   # run $D/manifest with theirs named origin/main; sets rc and out
  run python3 -I -X utf8 "$MERGE" "$D/manifest" origin/main "$CITE"
  rc="$status"; out="$output"
}

_at() {   # a manifest field as a path for _kept
  if [ "$1" = - ]; then printf -- '-'; else printf '%s' "$D/$1"; fi
}

_kept() {
  python3 -I -X utf8 -c "$PYKEPT" "$MERGE" "$@"
}

_ord() {
  python3 -I -X utf8 -c "$PYORD" "$MERGE" "$1"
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

@test "#1365 wbs: a row both sides added takes a group only one side holds" {
  # The shape of devDoc merge 4eda78d: here a titled row with a priority under its
  # epic, on origin the placeholder with estimates under Unassigned.
  local b='- [ ] Epic {issue: Issue-1}\n- [ ] Unassigned\n'
  local o='- [ ] Epic {issue: Issue-1}\n  - [ ] Real title {issue: Issue-9, priority: P1}\n- [ ] Unassigned\n'
  local t='- [ ] Epic {issue: Issue-1}\n- [ ] Unassigned\n  - [ ] Issue-9 {issue: Issue-9, est: 3-5h, est_src: derived, tok: 10-18M, tok_src: derived}\n'
  local want='[" ", "Real title", {"est": "3-5h", "est_src": "derived", "issue": "Issue-9", "priority": "P1", "tok": "10-18M", "tok_src": "derived"}, "Issue-1"]'
  _sym "$b" "$o" "$t"
  _is "$(_rows "$D/out" Issue-9)" "$want"
  _m "$b" "$o" "$t"
  [ "$rc" -eq 0 ] || { echo "$out"; false; }
  _is "$(_rows "$D/out" Issue-9)" "$want"
  _is "$(grep -c 'Issue-9' "$D/out")" 1
  # A key both sides hold with different values still refuses.
  _m "$b" '- [ ] Epic {issue: Issue-1}\n  - [ ] Real title {issue: Issue-9, priority: P1}\n- [ ] Unassigned\n' \
          '- [ ] Epic {issue: Issue-1}\n  - [ ] Real title {issue: Issue-9, priority: P2}\n- [ ] Unassigned\n'
  _is "$rc:$out" "1:proj/WBS.md: Issue-9 priority: 'P1' here, 'P2' on origin/main (merge base: (none))"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: a row both sides added takes a field only one side holds when the rest of its group is equal" {
  local b='- [ ] Epic {issue: Issue-1}\n'
  local e='- [ ] Epic {issue: Issue-1}\n  - '
  # mr here with equal glyph and status_src; est_src on origin with equal est.
  _sym "$b" "$e[~] T {issue: Issue-9, status_src: mr, mr: open, est: 3d}\n" \
            "$e[~] T {issue: Issue-9, status_src: mr, est: 3d, est_src: derived}\n"
  _is "$(_rows "$D/out" Issue-9)" \
    '["~", "T", {"est": "3d", "est_src": "derived", "issue": "Issue-9", "mr": "open", "status_src": "mr"}, "Issue-1"]'
  _is "$(grep -c 'Issue-9' "$D/out")" 1
  # Two fields of the group differ (status_src here, mr on origin): the status
  # rule takes one side's whole group, so mr does not join tracker's status.
  _sym "$b" "$e[x] T {issue: Issue-9, status_src: tracker}\n" "$e[x] T {issue: Issue-9, mr: merged}\n"
  _is "$(_rows "$D/out" Issue-9)" '["x", "T", {"issue": "Issue-9", "status_src": "tracker"}, "Issue-1"]'
  # A field both sides hold with different values still refuses.
  _m "$b" "$e[ ] T {issue: Issue-9, est: 3d}\n" "$e[ ] T {issue: Issue-9, est: 1w, est_src: derived}\n"
  _is "$rc:$out" "1:proj/WBS.md: Issue-9 est: '3d' here, '1w' on origin/main (merge base: (none))"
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

@test "#1365 wbs and potholes: a line ends only at CRLF, LF or CR" {
  # A form feed, LINE SEPARATOR, VT, FS or NEL inside a line neither side touched
  # stays in it: the merged text has the sides' line count and those bytes.
  run python3 -I -X utf8 -c '
import os, sys
d = sys.argv[1]
odd = "\x0c\N{LINE SEPARATOR}\x0b\x1c\x85"
note = "Prose" + odd + "kept whole.\n"
rows = "- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n"
sides = {"b": note + rows, "o": note + rows.replace("[ ] A", "[x] A"),
         "t": note + rows.replace("Issue-2}", "Issue-2, priority: P1}")}
reg = "# R\n\n## S\n- an entry" + odd + "in one line (Issue-1).\n"
regs = {"rb": reg, "ro": reg + "- from ours (Issue-2).\n", "rt": reg + "- from theirs (Issue-3).\n"}
for name, text in {**sides, **regs}.items():
    open(os.path.join(d, name), "wb").write(text.encode("utf-8"))
open(os.path.join(d, "manifest"), "w", newline="\n").write(
    "wbs\tproj/WBS.md\tb\to\tt\tout\npotholes\ttemplates/potholes.md\trb\tro\trt\trout\n")
' "$D"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  _merge
  [ "$rc" -eq 0 ] || { echo "$out"; false; }
  run python3 -I -X utf8 -c '
import os, sys
d = sys.argv[1]
odd = "\x0c\N{LINE SEPARATOR}\x0b\x1c\x85"
out = open(os.path.join(d, "out"), "rb").read().decode("utf-8")
want = "Prose" + odd + "kept whole.\n- [x] A {issue: Issue-1}\n- [ ] B {issue: Issue-2, priority: P1}\n"
assert out == want, repr(out)
rout = open(os.path.join(d, "rout"), "rb").read().decode("utf-8")
rwant = ("# R\n\n## S\n- an entry" + odd + "in one line (Issue-1).\n"
         "- from ours (Issue-2).\n- from theirs (Issue-3).\n")
assert rout == rwant, repr(rout)
' "$D"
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
trees = [m.wbs_parser.parse_text(s) for s in (merged, rd(sys.argv[3]), rd(sys.argv[4]))]
sys.stdout.write(json.dumps(m.new_warnings(*trees)))' "$MERGE" "$D/out" "$D/o" "$D/t"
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

@test "#1365 wbs: one issue on two rows refuses and loses nothing" {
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

# ---------------------------------------------------------------- Task 2

@test "#1365 wbs: row moved on one side and edited on the other appears once in its new place" {
  local b='- [ ] Epic A\n  - [ ] Row {issue: Issue-1}\n  - [ ] Stay {issue: Issue-3}\n- [ ] Epic B\n  - [ ] Other {issue: Issue-2}\n'
  local mv='- [ ] Epic A\n  - [ ] Stay {issue: Issue-3}\n- [ ] Epic B\n  - [ ] Other {issue: Issue-2}\n  - [ ] Row {issue: Issue-1}\n'
  local ed='- [ ] Epic A\n  - [~] Row {issue: Issue-1, priority: P1}\n  - [ ] Stay {issue: Issue-3}\n- [ ] Epic B\n  - [ ] Other {issue: Issue-2}\n'
  local want='- [ ] Epic A\n  - [ ] Stay {issue: Issue-3}\n- [ ] Epic B\n  - [ ] Other {issue: Issue-2}\n  - [~] Row {issue: Issue-1, priority: P1}'
  local pair
  for pair in "$mv|$ed" "$ed|$mv"; do
    _m "$b" "${pair%%|*}" "${pair#*|}"
    [ "$rc" -eq 0 ] || { echo "$out"; false; }
    _is "$(grep -c 'Issue-1' "$D/out")" 1
    _is "$(_rows "$D/out" Issue-1)" "[\"~\", \"Row\", {\"issue\": \"Issue-1\", \"priority\": \"P1\"}, \"row 'Epic B' #1 under top\"]"
    _is "$(cat "$D/out")" "$(printf '%b' "$want")"
  done
  # A subtree moved and re-indented on one side: the other side's edit to a
  # row inside it is written at the mover's indentation.
  b='- [ ] Epic A {issue: Issue-10}\n- [ ] Epic B {issue: Issue-20}\n  - [ ] Child {issue: Issue-21}\n'
  mv='- [ ] Epic A {issue: Issue-10}\n  - [ ] Epic B {issue: Issue-20}\n    - [ ] Child {issue: Issue-21}\n'
  ed='- [ ] Epic A {issue: Issue-10}\n- [ ] Epic B {issue: Issue-20}\n  - [x] Child {issue: Issue-21, status_src: tracker}\n'
  want='- [ ] Epic A {issue: Issue-10}\n  - [ ] Epic B {issue: Issue-20}\n    - [x] Child {issue: Issue-21, status_src: tracker}'
  for pair in "$mv|$ed" "$ed|$mv"; do
    _m "$b" "${pair%%|*}" "${pair#*|}"
    [ "$rc" -eq 0 ] || { echo "$out"; false; }
    _is "$(cat "$D/out")" "$(printf '%b' "$want")"
  done
  # Both sides reordered one parent: origin moved R12 after R9, this side moved
  # R1 after R3 and gave R12 a priority. Both moves and the edit are kept,
  # whichever side merges.
  _r12() {   # _r12 <n>…: Epic A with rows R<n> in that order; 12p is R12 with a priority
    local n e
    printf '%s\n' '- [ ] Epic A'
    for n in "$@"; do
      e=''; [ "$n" != 12p ] || { n=12; e=', priority: P1'; }
      printf '  - [ ] R%s {issue: Issue-%s%s}\n' "$n" "$n" "$e"
    done
  }
  b="$(_r12 1 2 3 4 5 6 7 8 9 10 11 12)"
  mv="$(_r12 1 2 3 4 5 6 7 8 9 12 10 11)"
  ed="$(_r12 2 3 1 4 5 6 7 8 9 10 11 12p)"
  for pair in "$mv|$ed" "$ed|$mv"; do
    _m "$b" "${pair%%|*}" "${pair#*|}"
    [ "$rc" -eq 0 ] || { echo "$out"; false; }
    _is "$(cat "$D/out")" "$(_r12 2 3 1 4 5 6 7 8 9 12p 10 11)"
  done
}

@test "#1365 wbs: same row moved to two places refuses" {
  local b='- [ ] Epic A\n  - [ ] Row {issue: Issue-1}\n- [ ] Epic B\n- [ ] Epic C\n'
  _m "$b" '- [ ] Epic A\n- [ ] Epic B\n  - [ ] Row {issue: Issue-1}\n- [ ] Epic C\n' \
          '- [ ] Epic A\n- [ ] Epic B\n- [ ] Epic C\n  - [ ] Row {issue: Issue-1}\n'
  _is "$rc:$out" "1:proj/WBS.md: Issue-1 parent: 'Epic B' here, 'Epic C' on origin/main (merge base: 'Epic A')"
  [ ! -e "$D/out" ]
  # Each side moved one row under the other: no place holds them, it refuses.
  _m '- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n' \
     '- [ ] A {issue: Issue-1}\n  - [ ] B {issue: Issue-2}\n' \
     '- [ ] B {issue: Issue-2}\n  - [ ] A {issue: Issue-1}\n'
  _is "$rc:$out" "1:proj/WBS.md: Issue-1 parent: it would be placed under its own row ('Issue-2')"
}

@test "#1365 wbs: rows added on each side all kept; same issue added on both is one row" {
  local b='- [ ] Epic\n  - [ ] A {issue: Issue-1}\n'
  local o='- [ ] Epic\n  - [ ] A {issue: Issue-1}\n  - [ ] B {issue: Issue-2}\n  - [ ] D {issue: Issue-4}\n- [ ] Top {issue: Issue-5}\n'
  local t='- [ ] Epic\n  - [ ] A {issue: Issue-1}\n  - [ ] C {issue: Issue-3}\n  - [ ] D {issue: Issue-4}\n'
  _sym "$b" "$o" "$t"
  _m "$b" "$o" "$t"
  local i
  for i in 1 2 3 4 5; do _is "$i:$(grep -c "issue: Issue-$i}" "$D/out")" "$i:1"; done
  _is "$(cat "$D/out")" "$(printf '%b' '- [ ] Epic\n  - [ ] A {issue: Issue-1}\n  - [ ] B {issue: Issue-2}\n  - [ ] C {issue: Issue-3}\n  - [ ] D {issue: Issue-4}\n- [ ] Top {issue: Issue-5}')"
}

@test "#1365 wbs: deleted and unchanged is dropped; deleted vs changed refuses" {
  local b='- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n- [ ] C {issue: Issue-3}\n'
  _sym "$b" '- [ ] A {issue: Issue-1}\n- [ ] C {issue: Issue-3}\n' \
            '- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n- [x] C {issue: Issue-3}\n'
  _is "$(cat "$D/out")" "$(printf '%b' '- [ ] A {issue: Issue-1}\n- [x] C {issue: Issue-3}')"
  _m "$b" '- [ ] A {issue: Issue-1}\n- [ ] C {issue: Issue-3}\n' \
          '- [ ] A {issue: Issue-1}\n- [~] B {issue: Issue-2}\n- [ ] C {issue: Issue-3}\n'
  _is "$rc:$out" "1:proj/WBS.md: Issue-2 is deleted here and changed on origin/main"
  _m "$b" '- [ ] A {issue: Issue-1}\n- [~] B {issue: Issue-2}\n- [ ] C {issue: Issue-3}\n' \
          '- [ ] A {issue: Issue-1}\n- [ ] C {issue: Issue-3}\n'
  _is "$rc:$out" "1:proj/WBS.md: Issue-2 is changed here and deleted on origin/main"
  [ ! -e "$D/out" ]
  # A row dropped on one side while the other gave it a new child.
  _m '- [ ] Epic {issue: Issue-5}\n- [ ] Other {issue: Issue-6}\n' \
     '- [ ] Other {issue: Issue-6}\n' \
     '- [ ] Epic {issue: Issue-5}\n  - [ ] New {issue: Issue-7}\n- [ ] Other {issue: Issue-6}\n'
  _is "$rc:$out" "1:proj/WBS.md: Issue-5 is deleted on one side and has a new row under it"
}

@test "#1365 wbs: placeholder under Unassigned vs real title under epic gives one row under the epic" {
  local b='- [ ] Epic {issue: Issue-1}\n- [ ] Unassigned\n'
  local o='- [ ] Epic {issue: Issue-1}\n- [ ] Unassigned\n  - [x] Issue-7 {issue: Issue-7, status_src: tracker}\n'
  local t='- [ ] Epic {issue: Issue-1}\n  - [~] Real title {issue: Issue-7}\n- [ ] Unassigned\n'
  local want='["x", "Real title", {"issue": "Issue-7", "status_src": "tracker"}, "Issue-1"]'
  _sym "$b" "$o" "$t"
  _is "$(_rows "$D/out" Issue-7)" "$want"
  _is "$(grep -c 'Issue-7' "$D/out")" 1
  _m "$b" "$o" "$t"
  _is "$(_rows "$D/out" Issue-7)" "$want"
  _is "$(cat "$D/out")" "$(printf '%b' '- [ ] Epic {issue: Issue-1}\n  - [x] Real title {issue: Issue-7, status_src: tracker}\n- [ ] Unassigned')"
}

@test "#1365 wbs: two top-level sections of the same name keep their own children" {
  local b='- [ ] Unassigned\n  - [ ] A {issue: Issue-1}\n- [ ] Unassigned\n  - [ ] B {issue: Issue-2}\n'
  local o='- [ ] Unassigned\n  - [ ] A {issue: Issue-1}\n  - [ ] C {issue: Issue-3}\n- [ ] Unassigned\n  - [ ] B {issue: Issue-2}\n'
  local t='- [ ] Unassigned\n  - [ ] A {issue: Issue-1}\n- [ ] Unassigned\n  - [ ] B {issue: Issue-2}\n  - [ ] D {issue: Issue-4}\n'
  _sym "$b" "$o" "$t"
  _is "$(_rows "$D/out" Issue-3)" "[\" \", \"C\", {\"issue\": \"Issue-3\"}, \"row 'Unassigned' #1 under top\"]"
  _is "$(_rows "$D/out" Issue-4)" "[\" \", \"D\", {\"issue\": \"Issue-4\"}, \"row 'Unassigned' #2 under top\"]"
  _is "$(cat "$D/out")" "$(printf '%b' '- [ ] Unassigned\n  - [ ] A {issue: Issue-1}\n  - [ ] C {issue: Issue-3}\n- [ ] Unassigned\n  - [ ] B {issue: Issue-2}\n  - [ ] D {issue: Issue-4}')"
}

@test "#1365 wbs: prose fence and directives travel with their row; changed on both sides refuses" {
  local note='    Some prose about A.\n    ~~~\n    - [ ] not a row\n    ~~~\n    <!-- wbs-exclude: Issue-9 -->\n    <!-- wbs-scope: 2026 -->\n'
  local b="# WBS\n\n- [ ] Epic\n  - [ ] A {issue: Issue-1}\n$note  - [ ] B {issue: Issue-2}\n- [ ] Other\n"
  local o="# WBS\n\n- [ ] Epic\n  - [ ] B {issue: Issue-2}\n- [ ] Other\n  - [ ] A {issue: Issue-1}\n$note"
  local t="# WBS\n\n- [ ] Epic\n  - [ ] A {issue: Issue-1}\n$note  - [x] B {issue: Issue-2}\n- [ ] Other\n"
  local want="# WBS\n\n- [ ] Epic\n  - [x] B {issue: Issue-2}\n- [ ] Other\n  - [ ] A {issue: Issue-1}\n$note"
  printf '%b' "$want" > "$D/want"
  _m "$b" "$o" "$t"
  [ "$rc" -eq 0 ] || { echo "$out"; false; }
  cmp "$D/out" "$D/want"
  _m "$b" "$t" "$o"
  [ "$rc" -eq 0 ] || { echo "$out"; false; }
  cmp "$D/out" "$D/want"
  # The fenced bullet stays code: it is no row of the merged file.
  _is "$(_rows "$D/out" | grep -c 'not a row')" 0
  # Changed on one side: taken. Changed on both: refused.
  _m "$b" "${b/about A/about the row A}" "$t"
  [ "$rc" -eq 0 ] || { echo "$out"; false; }
  grep -qF 'Some prose about the row A.' "$D/out"
  _m "$b" "${b/about A/one}" "${b/about A/two}"
  _is "$rc:$out" "1:proj/WBS.md: the lines after Issue-1 differ on both sides"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: preamble changed on both sides refuses" {
  local b='# WBS\n\nIntro.\n- [ ] A {issue: Issue-1}\n'
  _sym "$b" '# WBS\n\nIntro, ours.\n- [ ] A {issue: Issue-1}\n' '# WBS\n\nIntro.\n- [x] A {issue: Issue-1}\n'
  _is "$(cat "$D/out")" "$(printf '%b' '# WBS\n\nIntro, ours.\n- [x] A {issue: Issue-1}')"
  _m "$b" '# WBS\n\nIntro, ours.\n- [ ] A {issue: Issue-1}\n' '# WBS\n\nIntro, theirs.\n- [ ] A {issue: Issue-1}\n'
  _is "$rc:$out" "1:proj/WBS.md: the text before the first row differs on both sides"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: no row of either side goes missing" {
  # _m runs _kept after every fixture in this file that exits 0. Here, the
  # control: _kept fails on an output that lost a row, and passes when the
  # only row missing was deleted on one side and unchanged on the other.
  printf '%b' '- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n' > "$D/b"
  printf '%b' '- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n- [ ] C {issue: Issue-3}\n' > "$D/o"
  printf '%b' '- [ ] A {issue: Issue-1}\n' > "$D/t"
  printf '%b' '- [ ] A {issue: Issue-1}\n' > "$D/lost"
  printf '%b' '- [ ] A {issue: Issue-1}\n- [ ] C {issue: Issue-3}\n' > "$D/good"
  run _kept "$D/b" "$D/o" "$D/t" "$D/lost"
  _is "$status:$output" "1:rows gone missing: Issue-3"
  run _kept "$D/b" "$D/o" "$D/t" "$D/good"
  _is "$status:$output" "0:"
  run _kept - "$D/o" - "$D/good"
  _is "$status:$output" "1:rows gone missing: Issue-2"
  # And the merger itself on that fixture.
  _m '- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n' \
     '- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n- [ ] C {issue: Issue-3}\n' \
     '- [ ] A {issue: Issue-1}\n'
  [ "$rc" -eq 0 ]
  cmp "$D/out" "$D/good"
}

@test "#1365 wbs: both sides reordered one set: moves of different rows all kept; one row moved to two places keeps ours' order" {
  _e() {   # _e <n>…: Epic with rows R<n> in that order
    local n
    printf '%s\n' '- [ ] Epic'
    for n in "$@"; do printf '  - [ ] R%s {issue: Issue-%s}\n' "$n" "$n"; done
  }
  # base | one side | the other side | the merge, the same whichever side merges
  local row b o t want
  for row in '1 2 3|3 1 2|2 3 1|3 1 2' '1 2 3 4 5|1 2 5 3 4|1 3 4 2 5|1 3 4 2 5'; do
    IFS='|' read -r b o t want <<< "$row"
    _m "$(_e $b)" "$(_e $o)" "$(_e $t)"
    [ "$rc" -eq 0 ] || { echo "$out"; false; }
    _is "$(cat "$D/out")" "$(_e $want)"
    _m "$(_e $b)" "$(_e $t)" "$(_e $o)"
    [ "$rc" -eq 0 ] || { echo "$out"; false; }
    _is "$(cat "$D/out")" "$(_e $want)"
  done
  # Both sides moved R1, to different places: each side's merge keeps its own order.
  _m "$(_e 1 2 3 4)" "$(_e 2 3 1 4)" "$(_e 2 3 4 1)"
  [ "$rc" -eq 0 ]
  _is "$(cat "$D/out")" "$(_e 2 3 1 4)"
  _m "$(_e 1 2 3 4)" "$(_e 2 3 4 1)" "$(_e 2 3 1 4)"
  [ "$rc" -eq 0 ]
  _is "$(cat "$D/out")" "$(_e 2 3 4 1)"
  b='- [ ] Epic\n  - [ ] A {issue: Issue-1}\n  - [ ] B {issue: Issue-2}\n  - [ ] C {issue: Issue-3}\n'
  # Only theirs reordered: its order is kept, and ours' new row goes after
  # its nearest preceding row in ours.
  _m "$b" '- [ ] Epic\n  - [ ] A {issue: Issue-1}\n  - [ ] D {issue: Issue-4}\n  - [ ] B {issue: Issue-2}\n  - [ ] C {issue: Issue-3}\n' \
          '- [ ] Epic\n  - [ ] C {issue: Issue-3}\n  - [ ] B {issue: Issue-2}\n  - [ ] A {issue: Issue-1}\n'
  [ "$rc" -eq 0 ]
  _is "$(cat "$D/out")" "$(printf '%b' '- [ ] Epic\n  - [ ] C {issue: Issue-3}\n  - [ ] B {issue: Issue-2}\n  - [ ] A {issue: Issue-1}\n  - [ ] D {issue: Issue-4}')"
}

@test "#1365 wbs: both sides append at the end of a blank-separated section: no blank line between siblings" {
  local A='# WBS\n\n- [ ] Epic A\n  - [ ] a1 {issue: Issue-1}\n  - [ ] a2 {issue: Issue-2}\n'
  local Bs='\n- [ ] Epic B\n  - [ ] b1 {issue: Issue-3}\n'
  local b="$A$Bs\n"
  local o="$A  - [ ] a3 {issue: Issue-4}\n$Bs  - [ ] b2 {issue: Issue-6}\n\n"
  local t="$A  - [ ] a4 {issue: Issue-5}\n$Bs  - [ ] b3 {issue: Issue-7}\n\n"
  printf '%b' "$A  - [ ] a3 {issue: Issue-4}\n  - [ ] a4 {issue: Issue-5}\n$Bs  - [ ] b2 {issue: Issue-6}\n  - [ ] b3 {issue: Issue-7}\n\n" > "$D/want"
  _m "$b" "$o" "$t"
  [ "$rc" -eq 0 ] || { echo "$out"; false; }
  cmp "$D/out" "$D/want" || { cat -A "$D/out"; false; }
  # The parser's order warnings for the merged file equal the sides'.
  _is "$(_ord "$D/out")" "$(_ord "$D/o")"
  _is "$(_ord "$D/out")" "$(_ord "$D/t")"
  _sym "$b" "$o" "$t"
  _is "$(_ord "$D/out")" '[]'
  _is "$(grep -c '^$' "$D/out")" 3
  # Control: the order pass does warn on a blank line between siblings.
  printf '%b' "$A  - [ ] a3 {issue: Issue-4}\n\n  - [ ] a4 {issue: Issue-5}\n" > "$D/gap"
  [[ "$(_ord "$D/gap")" == *"separates two of them"* ]]
  # One side appends while the other deletes the section's last row: the
  # closing blank line stays after the section.
  _m "$b" "$A  - [ ] a3 {issue: Issue-4}\n$Bs\n" "# WBS\n\n- [ ] Epic A\n  - [ ] a1 {issue: Issue-1}\n$Bs\n"
  [ "$rc" -eq 0 ] || { echo "$out"; false; }
  printf '%b' "# WBS\n\n- [ ] Epic A\n  - [ ] a1 {issue: Issue-1}\n  - [ ] a3 {issue: Issue-4}\n$Bs\n" > "$D/want"
  cmp "$D/out" "$D/want" || { cat -A "$D/out"; false; }
}

@test "#1365 wbs: both sides append after a row whose prose and directive follow: written once, after the last" {
  local head='# WBS\n\n- [ ] Epic A\n  - [ ] R1 {issue: Issue-1}\n'
  local note='\nNotes on Epic A: keep this once.\n<!-- wbs-exclude: Issue-99 -->\n'
  local b="$head$note"
  local o="$head  - [ ] R2 {issue: Issue-2}\n$note"
  local t="$head  - [ ] R3 {issue: Issue-3}\n$note"
  printf '%b' "$head  - [ ] R2 {issue: Issue-2}\n  - [ ] R3 {issue: Issue-3}\n$note" > "$D/want"
  _m "$b" "$o" "$t"
  [ "$rc" -eq 0 ] || { echo "$out"; false; }
  cmp "$D/out" "$D/want" || { cat -A "$D/out"; false; }
  _is "$(grep -c 'keep this once' "$D/out")" 1
  _is "$(grep -c 'wbs-exclude' "$D/out")" 1
  # No 'left in order' warning that the sides do not have.
  _is "$(_ord "$D/out")" "$(_ord "$D/o")"
  _is "$(_ord "$D/out")" "$(_ord "$D/t")"
  _sym "$b" "$o" "$t"
  _is "$(grep -c 'keep this once' "$D/out")" 1
  # Moved to new rows under two parents: no one place holds them, it refuses.
  local tail='- [ ] Epic B\n  - [ ] Rb {issue: Issue-5}\n'
  _m "$head$note$tail" "$head  - [ ] R2 {issue: Issue-2}\n$note$tail" \
     "$head$tail  - [ ] R3 {issue: Issue-3}\n$note"
  _is "$rc:$out" "1:proj/WBS.md: the lines after Issue-1 moved to rows added on both sides that are not next to each other"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: lines moved after rows added on both sides refuse when a side changed them or put them after two rows" {
  local head='# WBS\n\n- [ ] Epic A\n  - [ ] R1 {issue: Issue-1}\n'
  local note='\nNotes on Epic A: keep this once.\n<!-- wbs-exclude: Issue-99 -->\n'
  local edited='\nNotes on Epic A: keep this once.\n<!-- wbs-exclude: Issue-99, Issue-98 -->\n'
  local tail='\n- [ ] Epic B\n  - [ ] R5 {issue: Issue-5}\n'
  # This side also edited the directive: neither copy is dropped, so it refuses.
  _m "$head$note$tail" "$head  - [ ] R2 {issue: Issue-2}\n$edited$tail" "$head  - [ ] R3 {issue: Issue-3}\n$note$tail"
  _is "$rc:$out" "1:proj/WBS.md: the lines after Issue-1 moved to rows added on both sides and were changed"
  [ ! -e "$D/out" ]
  _m "$head$note$tail" "$head  - [ ] R3 {issue: Issue-3}\n$note$tail" "$head  - [ ] R2 {issue: Issue-2}\n$edited$tail"
  _is "$rc:$out" "1:proj/WBS.md: the lines after Issue-1 moved to rows added on both sides and were changed"
  # This side added two rows, each followed by the line: one copy is its own, so
  # cutting all but the last would lose a line; it refuses.
  _m "$head  note\n$tail" "$head  - [ ] R2 {issue: Issue-2}\n  note\n  - [ ] R9 {issue: Issue-9}\n  note\n$tail" \
     "$head  - [ ] R3 {issue: Issue-3}\n  note\n$tail"
  _is "$rc:$out" "1:proj/WBS.md: the lines after Issue-1 moved to more than one row added here"
  _m "$head  note\n$tail" "$head  - [ ] R3 {issue: Issue-3}\n  note\n$tail" \
     "$head  - [ ] R2 {issue: Issue-2}\n  note\n  - [ ] R9 {issue: Issue-9}\n  note\n$tail"
  _is "$rc:$out" "1:proj/WBS.md: the lines after Issue-1 moved to more than one row added on origin/main"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: a row whose line would sit at another depth refuses" {
  # Ours moved Epic B's subtree under Epic A (re-indented); theirs gave Epic B
  # a new child at the old indentation, which would not nest under it.
  _m '- [ ] Epic A {issue: Issue-10}\n- [ ] Epic B {issue: Issue-20}\n  - [ ] Child {issue: Issue-21}\n' \
     '- [ ] Epic A {issue: Issue-10}\n  - [ ] Epic B {issue: Issue-20}\n    - [ ] Child {issue: Issue-21}\n' \
     '- [ ] Epic A {issue: Issue-10}\n- [ ] Epic B {issue: Issue-20}\n  - [ ] Child {issue: Issue-21}\n  - [ ] New {issue: Issue-22}\n'
  _is "$rc:$out" "1:proj/WBS.md: Issue-22 would change depth"
  [ ! -e "$D/out" ]
}

@test "#1365 wbs: an absent side is an empty document; absent on both sides is left to git" {
  # Added on both sides (no base): both sides' rows kept.
  _sym - '- [ ] A {issue: Issue-1}\n' '- [ ] B {issue: Issue-2}\n'
  _is "$(cat "$D/out")" "$(printf '%b' '- [ ] B {issue: Issue-2}\n- [ ] A {issue: Issue-1}')"
  # Deleted here: every base row is deleted on that side.
  local b='- [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n'
  _m "$b" - '- [ ] A {issue: Issue-1}\n- [x] B {issue: Issue-2}\n'
  _is "$rc:$out" "1:proj/WBS.md: Issue-2 is deleted here and changed on origin/main"
  _m "$b" - "$b- [ ] C {issue: Issue-3}\n"
  [ "$rc" -eq 0 ] || { echo "$out"; false; }
  _is "$(cat "$D/out")" '- [ ] C {issue: Issue-3}'
  # Absent on both sides: git's result stands, so it is not merged (exit 2).
  _m "$b" - -
  [ "$rc" -eq 2 ]
  [[ "$out" == *"git's result stands"* ]]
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
  # An ownership line with no wbs or wbs-context line for its directory.
  _two 'ownership\tproj/WBS-ownership.jsonl\tb\to\tt\tout\n' "$D/manifest" origin/main "$CITE"
  # A pothole register absent on both sides: git's result stands.
  _two 'potholes\ttemplates/potholes.md\t-\t-\t-\tout\n' "$D/manifest" origin/main "$CITE"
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

@test "#1365 merger --same: git's merged text stands unless it is defective" {
  # Each pair: git's text, then the entry merge's; stdout names the paths whose
  # git text stands (order is not compared).
  printf '%b' '- [ ] E\n  - [ ] A {issue: Issue-1}\n  - [ ] B {issue: Issue-2}\n' > "$D/m1"
  printf '%b' '- [ ] E\n  - [ ] B {issue: Issue-2}\n  - [ ] A {issue: Issue-1}\n' > "$D/g1"   # reordered
  printf '%b' '- [ ] E\n  - [ ] A {issue: Issue-1}\n  - [ ] B {issue: Issue-2}\n  - [ ] A {issue: Issue-1}\n' > "$D/g2"   # twice
  printf '%b' '- [ ] E\n  - [x] A {issue: Issue-1}\n  - [ ] B {issue: Issue-2}\n' > "$D/g3"   # a value
  printf '%b' '- [ ] E\n  - [ ] A {issue: Issue-1}\n- [ ] B {issue: Issue-2}\n' > "$D/g4"     # a parent
  printf '%b' '# R\n\n## S\n- one (Issue-1).\n- two (Issue-2).\n' > "$D/rm"
  printf '%b' '# R\n\n## S\n- two (Issue-2).\n- one (Issue-1).\n' > "$D/rg"
  printf '%b' '# R\n\n## S\n- two (Issue-2).\n' > "$D/rg2"
  { printf 'wbs\ta/WBS.md\tg1\tm1\n'; printf 'wbs\tb/WBS.md\tg2\tm1\n'; printf 'wbs\tc/WBS.md\tg3\tm1\n'
    printf 'wbs\td/WBS.md\tg4\tm1\n'; printf 'potholes\ttemplates/potholes.md\trg\trm\n'
    printf 'potholes\te/templates/potholes.md\trg2\trm\n'; } > "$D/same"
  run --separate-stderr python3 -I -X utf8 "$MERGE" --same "$D/same"
  _is "$status:$output" "0:a/WBS.md
templates/potholes.md"
  # Ownership: an equal record stands (read as entries, so line order is not
  # compared); a different or an unreadable one does not.
  local hd='{"devagent_wbs_ownership": 1}' r1='{"issue": "Issue-1", "key": "est", "value": "1w", "src": "derived"}'
  local r2='{"issue": "Issue-2", "key": "est", "value": "2d", "src": "confirmed"}'
  printf '%s\n' "$hd" "$r1" "$r2" > "$D/om"
  printf '%s\n' "$hd" "$r2" "$r1" > "$D/og1"
  printf '%s\n' "$hd" "$r1" "${r2/2d/3d}" > "$D/og2"
  printf '%s\n' "$hd" 'not a record' > "$D/og3"
  { printf 'ownership\tf/WBS-ownership.jsonl\tog1\tom\n'; printf 'ownership\tg/WBS-ownership.jsonl\tog2\tom\n'
    printf 'ownership\th/WBS-ownership.jsonl\tog3\tom\n'; } > "$D/same"
  run --separate-stderr python3 -I -X utf8 "$MERGE" --same "$D/same"
  _is "$status:$output" "0:f/WBS-ownership.jsonl"
  # A malformed line is exit 2.
  printf 'wbs\ta/WBS.md\tg1\n' > "$D/same"
  run --separate-stderr python3 -I -X utf8 "$MERGE" --same "$D/same"
  [ "$status" -eq 2 ] && [ -z "$output" ] && [ -n "$stderr" ]
}

# ------------------------------------------------------------ ownership (Task 3)
#
#   _r <issue> <key> <value> <src>      one record entry line (printf %b text)
#   _rp <path-json> <key> <value> <src> one path-identity entry line
#   _own <wb> <wo> <wt> <ob> <oo> <ot>  write the WBS.md sides (wb..) and the
#                                       record sides (ob..; '-' = absent), run a
#                                       manifest whose ownership line comes first
#                                       and whose wbs line fills its context; sets
#                                       rc and out; the record lands in $D/out,
#                                       the WBS.md in $D/wout
#   _osym <same six>                    _own both ways round; both rc 0 and the
#                                       same record bytes, else it fails
#   _want <json>                        $D/want: Record.text() of the entries
#                                       [[kind, ident, key, value, src], ...],
#                                       built through wbs-estimate.py itself
#   _crs <file>                         its CR count, by python3

ESTIMATE="$REPO/scripts/lib/wbs-estimate.py"
H='{"devagent_wbs_ownership": 1}\n'
PYWANT='import importlib.util as u, json, sys
s = u.spec_from_file_location("wbs_estimate", sys.argv[1]); e = u.module_from_spec(s); s.loader.exec_module(e)
ents = {}
for kind, ident, key, value, src in json.loads(sys.argv[2]):
    ents[((kind, ident if kind == "issue" else tuple(ident)), key)] = (value, src)
sys.stdout.buffer.write(e.Record("x", "ok", None, ents).text().encode("utf-8"))'

_r() { printf '{"issue": "%s", "key": "%s", "value": "%s", "src": "%s"}\\n' "$@"; }
_rp() { printf '{"path": %s, "key": "%s", "value": "%s", "src": "%s"}\\n' "$@"; }

_own() {
  rm -f "$D"/wb "$D"/wo "$D"/wt "$D"/ob "$D"/oo "$D"/ot "$D/out" "$D/wout"
  local wb wo wt ob oo ot
  wb="$(_side "$1" wb)"; wo="$(_side "$2" wo)"; wt="$(_side "$3" wt)"
  ob="$(_side "$4" ob)"; oo="$(_side "$5" oo)"; ot="$(_side "$6" ot)"
  printf 'ownership\tproj/WBS-ownership.jsonl\t%s\t%s\t%s\tout\nwbs\tproj/WBS.md\t%s\t%s\t%s\twout\n' \
    "$ob" "$oo" "$ot" "$wb" "$wo" "$wt" > "$D/manifest"
  _merge
}

_osym() {
  _own "$1" "$2" "$3" "$4" "$5" "$6"
  [ "$rc" -eq 0 ] || { echo "ours first: rc $rc: $out"; return 1; }
  cp "$D/out" "$D/first"
  _own "$1" "$3" "$2" "$4" "$6" "$5"
  [ "$rc" -eq 0 ] || { echo "theirs first: rc $rc: $out"; return 1; }
  cmp "$D/first" "$D/out" || { printf 'asymmetric:\n%s\n--\n%s\n' "$(cat "$D/first")" "$(cat "$D/out")"; return 1; }
}

_want() {
  python3 -I -X utf8 -c "$PYWANT" "$ESTIMATE" "$1" > "$D/want"
}

_crs() {
  python3 -I -c 'import sys; print(open(sys.argv[1], "rb").read().count(b"\r"))' "$1"
}

@test "#1365 ownership: one-side changes taken; output is Record.text()" {
  local wb='- [ ] A {issue: Issue-1, est: 1w, est_src: derived}\n- [ ] B {issue: Issue-2, est: 2d, est_src: derived}\n- [ ] Sec\n  - [ ] Leaf {est: 1d, est_src: derived}\n- [ ] C {issue: Issue-3}\n'
  local wo='- [ ] A {issue: Issue-1, est: 3d, est_src: confirmed}\n- [ ] B {issue: Issue-2, est: 2d, est_src: derived}\n- [ ] Sec\n  - [ ] Leaf {est: 1d, est_src: derived}\n- [ ] C {issue: Issue-3}\n'
  local wt='- [ ] A {issue: Issue-1, est: 1w, est_src: derived}\n- [ ] B {issue: Issue-2, est: 4d}\n- [ ] Sec\n  - [ ] Leaf {est: 1d, est_src: derived}\n- [ ] C {issue: Issue-3, tok: 200k, tok_src: derived}\n'
  local leaf; leaf="$(_rp '["Sec", "Leaf"]' est 1d derived)"
  # Entry lines out of order on purpose: the output is sorted by Record.text().
  local ob="$H$leaf$(_r Issue-2 est 2d derived)$(_r Issue-1 est 1w derived)"
  local oo="$H$(_r Issue-1 est 3d confirmed)$(_r Issue-2 est 2d derived)$leaf"
  local ot="$H$(_r Issue-3 tok 200k derived)$(_r Issue-1 est 1w derived)$leaf"
  _osym "$wb" "$wo" "$wt" "$ob" "$oo" "$ot"
  _want '[["issue", "Issue-1", "est", "3d", "confirmed"], ["issue", "Issue-3", "tok", "200k", "derived"], ["path", ["Sec", "Leaf"], "est", "1d", "derived"]]'
  cmp "$D/want" "$D/out"
  _is "$(head -n 1 "$D/out")" '{"devagent_wbs_ownership": 1}'
  _is "$(_crs "$D/out")" 0
  # A CRLF record side is read (the reader strips CRs) and written LF.
  _own "$wb" "$wo" "$wt" "$ob" "$(printf '%s' "$oo" | sed 's/\\n/\\r\\n/g')" "$ot"
  [ "$rc" -eq 0 ] || { echo "$out"; false; }
  [ "$(_crs "$D/oo")" -eq 4 ]
  cmp "$D/want" "$D/out"
}

@test "#1365 ownership: contested record takes the side matching the merged row" {
  local wb='- [ ] A {issue: Issue-1, est: 1w, est_src: derived}\n'
  local wo='- [ ] A {issue: Issue-1, est: 2d, est_src: confirmed}\n'
  # Theirs re-recorded the source only, so its record no longer matches its row.
  _osym "$wb" "$wo" "$wb" "$H$(_r Issue-1 est 1w derived)" \
        "$H$(_r Issue-1 est 2d confirmed)" "$H$(_r Issue-1 est 1w confirmed)"
  _want '[["issue", "Issue-1", "est", "2d", "confirmed"]]'
  cmp "$D/want" "$D/out"
  # Added on both sides with different values: the same rule.
  _osym "$wb" "$wo" "$wb" "$H" "$H$(_r Issue-1 est 2d confirmed)" "$H$(_r Issue-1 est 1w confirmed)"
  cmp "$D/want" "$D/out"
}

@test "#1365 ownership: contested with no matching side refuses naming issue and key" {
  local w='- [ ] A {issue: Issue-1, est: 1w, est_src: derived}\n'
  _own "$w" "$w" "$w" "$H$(_r Issue-1 est 1w derived)" \
       "$H$(_r Issue-1 est 2d confirmed)" "$H$(_r Issue-1 est 3d confirmed)"
  _is "$rc:$out" "1:proj/WBS-ownership.jsonl: record Issue-1 est: '2d/confirmed' here, '3d/confirmed' on origin/main (merge base: '1w/derived')"
  [ ! -e "$D/out" ] && [ ! -e "$D/wout" ]
  _own "$w" "$w" "$w" "$H" "$H$(_r Issue-1 est 2d confirmed)" "$H$(_r Issue-1 est 3d confirmed)"
  _is "$rc:$out" "1:proj/WBS-ownership.jsonl: record Issue-1 est: '2d/confirmed' here, '3d/confirmed' on origin/main (merge base: (none))"
  # Deleted against changed refuses, as rows do, both ways round.
  _own "$w" "$w" "$w" "$H$(_r Issue-1 est 1w derived)" "$H" "$H$(_r Issue-1 est 3d confirmed)"
  _is "$rc:$out" "1:proj/WBS-ownership.jsonl: record Issue-1 est is deleted here and changed on origin/main"
  _own "$w" "$w" "$w" "$H$(_r Issue-1 est 1w derived)" "$H$(_r Issue-1 est 3d confirmed)" "$H"
  _is "$rc:$out" "1:proj/WBS-ownership.jsonl: record Issue-1 est is changed here and deleted on origin/main"
  [ ! -e "$D/out" ] && [ ! -e "$D/wout" ]
  # A path identity is named by its row text.
  local p='- [ ] Sec\n  - [ ] Leaf {est: 1d, est_src: derived}\n'
  _own "$p" "$p" "$p" "$H" "$H$(_rp '["Sec", "Leaf"]' est 2d confirmed)" "$H$(_rp '["Sec", "Leaf"]' est 3d confirmed)"
  _is "$rc:$out" "1:proj/WBS-ownership.jsonl: record 'Leaf' est: '2d/confirmed' here, '3d/confirmed' on origin/main (merge base: (none))"
}

@test "#1365 ownership: a record that would stop matching its row refuses" {
  local wb='- [ ] A {issue: Issue-1, est: 1w, est_src: derived}\n'
  local wt='- [ ] A {issue: Issue-1, est: 2d, est_src: derived}\n'
  # Ours recorded the row's value; theirs changed the row: the merged row takes
  # theirs, and the record that matched on every side it came from would not.
  _own "$wb" "$wb" "$wt" "$H" "$H$(_r Issue-1 est 1w derived)" "$H"
  _is "$rc:$out" "1:proj/WBS-ownership.jsonl: record Issue-1 est would no longer match its row"
  [ ! -e "$D/out" ] && [ ! -e "$D/wout" ]
  _own "$wb" "$wt" "$wb" "$H" "$H" "$H$(_r Issue-1 est 1w derived)"
  _is "$rc:$out" "1:proj/WBS-ownership.jsonl: record Issue-1 est would no longer match its row"
  # Control: a record that did not match its row on the side it came from is
  # kept as it is (reconcile settles it, as it would have on that side).
  _osym "$wb" "$wb" "$wt" "$H" "$H$(_r Issue-1 est 1w confirmed)" "$H"
  _want '[["issue", "Issue-1", "est", "1w", "confirmed"]]'
  cmp "$D/want" "$D/out"
}

@test "#1365 ownership: a record whose row is gone is kept (Issue-754)" {
  local wb='- [ ] A {issue: Issue-1, est: 1w, est_src: derived}\n- [ ] B {issue: Issue-2, est: 2d, est_src: derived}\n- [ ] Sec\n  - [ ] Leaf {est: 1d, est_src: derived}\n'
  # Theirs deleted Issue-2's row and renamed the section: neither record has a
  # row in the merged file, and neither is dropped for it.
  local wt='- [ ] A {issue: Issue-1, est: 1w, est_src: derived}\n- [ ] Sec2\n  - [ ] Leaf {est: 1d, est_src: derived}\n'
  local rec; rec="$H$(_r Issue-1 est 1w derived)$(_r Issue-2 est 2d derived)$(_rp '["Sec", "Leaf"]' est 1d derived)"
  _osym "$wb" "$wb" "$wt" "$rec" "$rec" "$rec"
  _want '[["issue", "Issue-1", "est", "1w", "derived"], ["issue", "Issue-2", "est", "2d", "derived"], ["path", ["Sec", "Leaf"], "est", "1d", "derived"]]'
  cmp "$D/want" "$D/out"
  [[ "$(cat "$D/wout")" != *"Issue-2"* ]]
  [[ "$(cat "$D/wout")" == *"Sec2"* ]]
}

@test "#1365 ownership: unreadable side refuses" {
  local w='- [ ] A {issue: Issue-1, est: 1w, est_src: derived}\n'
  local ok; ok="$H$(_r Issue-1 est 1w derived)"
  _own "$w" "$w" "$w" "$ok" 'not a record\n' "$ok"
  _is "$rc:$out" '1:proj/WBS-ownership.jsonl: proj/WBS-ownership.jsonl is unreadable here (line 1 is not the header {"devagent_wbs_ownership": 1})'
  [ ! -e "$D/out" ] && [ ! -e "$D/wout" ]
  _own "$w" "$w" "$w" "$ok" "$ok" "$ok$(_r Issue-1 est 2d derived)"
  _is "$rc:$out" '1:proj/WBS-ownership.jsonl: proj/WBS-ownership.jsonl is unreadable on origin/main (line 3: a second entry for the same leaf and key)'
  _own "$w" "$w" "$w" '\377\376\n' "$ok" "$ok"
  _is "$rc:$out" '1:proj/WBS-ownership.jsonl: proj/WBS-ownership.jsonl is unreadable in the merge base (not UTF-8 at byte 0)'
  [ ! -e "$D/out" ] && [ ! -e "$D/wout" ]
}

@test "#1365 ownership: file added on both sides merges" {
  local w='- [ ] A {issue: Issue-1, est: 1w, est_src: derived}\n- [ ] B {issue: Issue-2, est: 2d, est_src: derived}\n- [ ] C {issue: Issue-3, est: 3d, est_src: confirmed}\n'
  local same; same="$(_r Issue-3 est 3d confirmed)"
  _osym "$w" "$w" "$w" - "$H$(_r Issue-1 est 1w derived)$same" "$H$same$(_r Issue-2 est 2d derived)"
  _want '[["issue", "Issue-1", "est", "1w", "derived"], ["issue", "Issue-2", "est", "2d", "derived"], ["issue", "Issue-3", "est", "3d", "confirmed"]]'
  cmp "$D/want" "$D/out"
  # Added on one side only: that side's entries, re-written as Record.text().
  _osym "$w" "$w" "$w" - "$H$same" -
  _want '[["issue", "Issue-3", "est", "3d", "confirmed"]]'
  cmp "$D/want" "$D/out"
}

@test "#1365 ownership: WBS.md absent on the merged side refuses; wbs-context supplies it" {
  local w='- [ ] A {issue: Issue-1, est: 1w, est_src: derived}\n'
  printf '%b' "$w" > "$D/wb"; cp "$D/wb" "$D/wo"; cp "$D/wb" "$D/wt"; cp "$D/wb" "$D/ctx"
  printf '%b' "$H$(_r Issue-1 est 1w derived)" > "$D/ob"
  printf '%b' "$H" > "$D/oo"
  cp "$D/ob" "$D/ot"
  _run_o() {
    rm -f "$D/out"
    printf '%b' "$1" > "$D/manifest"
    run python3 -I -X utf8 "$MERGE" "$D/manifest" origin/main "$CITE"
  }
  local own='ownership\tproj/WBS-ownership.jsonl\tob\too\tot\tout\n'
  # git's merged WBS.md comes from a wbs-context line: ours' deletion is taken.
  _run_o "${own}wbs-context\tproj/WBS.md\twb\two\twt\tctx\n"
  _is "$status:$output" "0:"
  _want '[]'
  cmp "$D/want" "$D/out"
  # The merged tree has no WBS.md beside the record ('-'): refused.
  _run_o "${own}wbs-context\tproj/WBS.md\twb\two\twt\t-\n"
  _is "$status:$output" "1:proj/WBS-ownership.jsonl: the WBS.md beside it is absent in the merged tree"
  [ ! -e "$D/out" ]
  # No wbs or wbs-context line for its directory: a usage error.
  _run_o "${own}wbs-context\tother/WBS.md\twb\two\twt\tctx\n"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no wbs or wbs-context line"* ]]
  [ ! -e "$D/out" ]
  # Absent on both sides: git's result stands, so it is not merged.
  _run_o "ownership\tproj/WBS-ownership.jsonl\tob\t-\t-\tout\nwbs-context\tproj/WBS.md\twb\two\twt\tctx\n"
  [ "$status" -eq 2 ]
  [[ "$output" == *"git's result stands"* ]]
}

# ---------------------------------------------------------------- potholes
# Task 4 legs: pothole registers (preamble, sections by heading, '- ' entries
# matched by line or by a citation-token superset, word-level merge of an
# entry changed on both sides, the citation written last). Helpers:
#   _p <base> <ours> <theirs>   write the sides (printf %b; '-' = absent), run
#                               a one-line 'potholes' manifest for
#                               templates/potholes.md with theirs named
#                               origin/main and the real POTHOLES_CITE_TAIL_RE;
#                               sets rc and out
#   _pins <file> <heading> <line> <out>
#                               copy <file> with <line> after the last entry of
#                               <heading> (awk; not the merger's reader)

_p() {
  rm -f "$D/b" "$D/o" "$D/t" "$D/out"
  local b o t
  b="$(_side "$1" b)"; o="$(_side "$2" o)"; t="$(_side "$3" t)"
  printf 'potholes\ttemplates/potholes.md\t%s\t%s\t%s\tout\n' "$b" "$o" "$t" > "$D/manifest"
  _merge
}

_pins() {
  H="$2" L="$3" awk '
    /^## / { if (in_ && !done) { print ENVIRON["L"]; done = 1 } in_ = ($0 == ENVIRON["H"]) }
    in_ && !done && last && !/^- / { print ENVIRON["L"]; done = 1 }
    { print; last = /^- / }
    END { if (in_ && !done) print ENVIRON["L"] }' "$1" > "$4"
}

PB='<!-- register -->\n\n# Pothole register\n\n## A\n- a1 (Issue-1).\n- a2 (Issue-2).\n\n## B\n- b1 (Issue-3).\n'

@test "#1365 potholes: entries added on both sides at the end of one section all kept once" {
  local o='<!-- register -->\n\n# Pothole register\n\n## A\n- a1 (Issue-1).\n- a2 (Issue-2).\n- n1 (Issue-4).\n- same (Issue-6).\n\n## B\n- b1 (Issue-3).\n'
  local t='<!-- register -->\n\n# Pothole register\n\n## A\n- a1 (Issue-1).\n- a2 (Issue-2).\n- same (Issue-6).\n- n2 (Issue-5).\n\n## B\n- b1 (Issue-3).\n'
  _p "$PB" "$o" "$t"
  _is "$rc:$out" "0:"
  printf '%b' '<!-- register -->\n\n# Pothole register\n\n## A\n- a1 (Issue-1).\n- a2 (Issue-2).\n- n1 (Issue-4).\n- same (Issue-6).\n- n2 (Issue-5).\n\n## B\n- b1 (Issue-3).\n' > "$D/want"
  cmp "$D/want" "$D/out"
  # Theirs first: the same entries, base plus 3, no blank line between them.
  _p "$PB" "$t" "$o"
  _is "$rc:$out" "0:"
  _is "$(awk '/^## /{s=$0} s=="## A" && /^- /{c++} END{print c}' "$D/out")" 5
  _is "$(awk '/^## A$/{s=1; next} /^## /{s=0} s && /^- /{e=1} s && e && /^$/{getline n; if (n ~ /^- /) print "gap"}' "$D/out")" ""
  _is "$(grep -c '^- same (Issue-6)\.$' "$D/out")" 1
}

@test "#1365 potholes: entry extended on both sides holds both additions, citations last" {
  local h='# R\n\n## A\n'
  _p "$h- X (devagent Issue-1).\n" "$h- X; also Y (devagent Issue-1; devagent Issue-2).\n" \
     "$h- X; also Z (devagent Issue-1; devagent Issue-3).\n"
  _is "$rc:$out" "0:"
  _is "$(tail -n 1 "$D/out")" '- X; also Y; also Z (devagent Issue-1; devagent Issue-2; devagent Issue-3).'
  # Edits at different points all apply; a token spelled in another case is
  # one token (the base's spelling kept).
  _p "$h- Alpha beta gamma (devagent Issue-1).\n" \
     "$h- Alpha BETA gamma (Devagent Issue-1; devagent Issue-2).\n" \
     "$h- Alpha beta gamma, delta (devagent Issue-1; devagent Issue-3).\n"
  _is "$rc:$out" "0:"
  _is "$(tail -n 1 "$D/out")" '- Alpha BETA gamma, delta (devagent Issue-1; devagent Issue-2; devagent Issue-3).'
  # The same addition on both sides is made once; the citation unions.
  _p "$h- X (Issue-1).\n" "$h- X, Y (Issue-1; Issue-2).\n" "$h- X, Y (Issue-1; Issue-3).\n"
  _is "$(tail -n 1 "$D/out")" '- X, Y (Issue-1; Issue-2; Issue-3).'
  # A long body (autojunk off: no repeated token is junk) merges by word.
  local mid; mid="$(printf 'a %.0s' $(seq 120))"
  _p "$h- p ${mid}q (Issue-1).\n" "$h- P ${mid}q (Issue-1; Issue-2).\n" "$h- p ${mid}Q (Issue-1; Issue-3).\n"
  _is "$rc:$out" "0:"
  _is "$(tail -n 1 "$D/out")" "- P ${mid}Q (Issue-1; Issue-2; Issue-3)."
}

@test "#1365 potholes: overlapping rewrites refuse naming the citation" {
  local h='# R\n\n## A\n'
  _p "$h- Use foo here (Issue-1).\n" "$h- Use bar here (Issue-1; Issue-2).\n" "$h- Use baz here (Issue-1; Issue-3).\n"
  _is "$rc:$out" "1:templates/potholes.md: the entry cited (Issue-1) was rewritten differently on both sides"
  [ ! -e "$D/out" ]
  # An insertion inside the other side's rewritten range overlaps too.
  _p "$h- Use foo bar here (Issue-1).\n" "$h- Use qux here (Issue-1; Issue-2).\n" "$h- Use foo new bar here (Issue-1; Issue-3).\n"
  _is "$rc:$out" "1:templates/potholes.md: the entry cited (Issue-1) was rewritten differently on both sides"
  [ ! -e "$D/out" ]
}

@test "#1365 potholes: extended on one side, retired on the other refuses" {
  local b='# R\n\n## A\n- X (Issue-1).\n- W (Issue-2).\n\n## Retired (mechanised)\n'
  local ext='# R\n\n## A\n- X; also Y (Issue-1; Issue-3).\n- W (Issue-2).\n\n## Retired (mechanised)\n'
  local ret='# R\n\n## A\n- W (Issue-2).\n\n## Retired (mechanised)\n- [Issue-1] X — mechanised by Issue-9 (Issue-1).\n'
  _p "$b" "$ext" "$ret"
  _is "$rc:$out" "1:templates/potholes.md: the entry cited (Issue-1) is changed here and deleted on origin/main"
  [ ! -e "$D/out" ]
  _p "$b" "$ret" "$ext"
  _is "$rc:$out" "1:templates/potholes.md: the entry cited (Issue-1) is deleted here and changed on origin/main"
  # Control: retired on one side, untouched on the other, is retired.
  _p "$b" "$b" "$ret"
  _is "$rc:$out" "0:"
  printf '%b' "$ret" > "$D/want"
  cmp "$D/want" "$D/out"
}

@test "#1360 potholes: a curation's drop here and an add there merge" {
  local b='# R\n\n## A\n- X (Issue-1).\n- W (Issue-2).\n\n## Retired (mechanised)\n'
  local drop='# R\n\n## A\n- W (Issue-2).\n\n## Retired (mechanised)\n- [A] X — dropped by curation: too narrow (Issue-1).\n'
  local add='# R\n\n## A\n- X (Issue-1).\n- W (Issue-2).\n- N (Issue-3).\n\n## Retired (mechanised)\n'
  printf '%b' '# R\n\n## A\n- W (Issue-2).\n- N (Issue-3).\n\n## Retired (mechanised)\n- [A] X — dropped by curation: too narrow (Issue-1).\n' > "$D/want"
  _p "$b" "$drop" "$add"
  _is "$rc:$out" "0:"
  cmp "$D/want" "$D/out"
  _p "$b" "$add" "$drop"
  _is "$rc:$out" "0:"
  cmp "$D/want" "$D/out"
}

@test "#1365 potholes: ambiguous amendment match refuses" {
  local h='# R\n\n## A\n'
  # Two new lines both cite a superset of the base entry's tokens.
  _p "$h- X (Issue-1).\n" "$h- X a (Issue-1; Issue-2).\n- X b (Issue-1; Issue-3).\n" "$h- X, c (Issue-1; Issue-4).\n"
  _is "$rc:$out" "1:templates/potholes.md: the entry cited (Issue-1) cannot be matched here"
  [ ! -e "$D/out" ]
  # One new line claimed by two base entries.
  _p "$h- X (Issue-1).\n- Y (Issue-2).\n" "$h- X (Issue-1).\n- Y (Issue-2).\n" "$h- X and Y (Issue-1; Issue-2).\n"
  _is "$rc:$out" "1:templates/potholes.md: the entry cited (Issue-2) cannot be matched on origin/main"
  [ ! -e "$D/out" ]
  # Control: the match is case-insensitive and needs only a superset.
  _p "$h- X (devagent Issue-1).\n- Q (Issue-7).\n" "$h- X more (DEVAGENT Issue-1; devagent Issue-2).\n- Q (Issue-7).\n" "$h- X (devagent Issue-1).\n"
  _is "$rc:$out" "0:"
  printf '%b' "$h- X more (DEVAGENT Issue-1; devagent Issue-2).\n" > "$D/want"
  cmp "$D/want" "$D/out"
}

@test "#1365 potholes: a section added on one side is kept" {
  local o='<!-- register -->\n\n# Pothole register\n\n## A\n- a1 (Issue-1).\n- a2 (Issue-2).\n\n## B\n- b1 (Issue-3).\n\n## C\n- c1 (Issue-5).\n'
  local t='<!-- register -->\n\n# Pothole register\n\n## A\n- a1 (Issue-1).\n- a2 (Issue-2).\n- a3 (Issue-4).\n\n## B\n- b1 (Issue-3).\n'
  _p "$PB" "$o" "$t"
  _is "$rc:$out" "0:"
  printf '%b' '<!-- register -->\n\n# Pothole register\n\n## A\n- a1 (Issue-1).\n- a2 (Issue-2).\n- a3 (Issue-4).\n\n## B\n- b1 (Issue-3).\n\n## C\n- c1 (Issue-5).\n' > "$D/want"
  cmp "$D/want" "$D/out"
  # Added on both sides under one heading: one section, both entries.
  local o2='<!-- register -->\n\n# Pothole register\n\n## A\n- a1 (Issue-1).\n- a2 (Issue-2).\n\n## B\n- b1 (Issue-3).\n\n## C\n- c2 (Issue-6).\n'
  _p "$PB" "$o" "$o2"
  _is "$rc:$out" "0:"
  _is "$(tail -n 3 "$D/out")" "$(printf '## C\n- c1 (Issue-5).\n- c2 (Issue-6).')"
  # Deleted on one side, untouched on the other: dropped; changed: refuses.
  local nob='<!-- register -->\n\n# Pothole register\n\n## A\n- a1 (Issue-1).\n- a2 (Issue-2).\n\n'
  _p "$PB" "$nob" "$PB"
  _is "$rc:$out" "0:"
  printf '%b' "$nob" > "$D/want"
  cmp "$D/want" "$D/out"
  _p "$PB" "$nob" "$PB- b2 (Issue-8).\n"
  _is "$rc:$out" "1:templates/potholes.md: the section '## B' is deleted here and changed on origin/main"
  # A file absent on one side is an empty document: its sections are added.
  _p - - "$PB"
  _is "$rc:$out" "0:"
  printf '%b' "$PB" > "$D/want"
  cmp "$D/want" "$D/out"
}

@test "#1365 potholes: interior non-entry line refuses" {
  _p "$PB" '<!-- register -->\n\n# Pothole register\n\n## A\n- a1 (Issue-1).\n\n- a2 (Issue-2).\n\n## B\n- b1 (Issue-3).\n' "$PB"
  _is "$rc:$out" "1:templates/potholes.md: a line between entries of '## A' is not an entry"
  [ ! -e "$D/out" ]
  # A heading twice on one side, and one entry line twice in a section, refuse.
  _p "$PB" "$PB" "$PB\n## A\n- a9 (Issue-9).\n"
  _is "$rc:$out" "1:templates/potholes.md: the section '## A' is twice on origin/main"
  _p "$PB" "$PB- b1 (Issue-3).\n" "$PB"
  _is "$rc:$out" "1:templates/potholes.md: the entry '- b1 (Issue-3).' is twice in '## B' here"
  [ ! -e "$D/out" ]
}

@test "#1365 potholes: non-entry text changed on one side is taken; on both sides refuses naming the section" {
  local b='<!-- r -->\n\n## A\nlead\n- a1 (Issue-1).\n\n## B\n- b1 (Issue-3).\n'
  local o='<!-- r, ours -->\n\n## A\nlead\n- a1 (Issue-1).\n\n## B\n- b1 (Issue-3).\nb tail\n'
  local t='<!-- r -->\n\n## A\nnew lead\n- a1 (Issue-1).\n- a2 (Issue-2).\n\n## B\n- b1 (Issue-3).\n'
  _p "$b" "$o" "$t"
  _is "$rc:$out" "0:"
  printf '%b' '<!-- r, ours -->\n\n## A\nnew lead\n- a1 (Issue-1).\n- a2 (Issue-2).\n\n## B\n- b1 (Issue-3).\nb tail\n' > "$D/want"
  cmp "$D/want" "$D/out"
  _p "$b" "$o" '<!-- r, theirs -->\n\n## A\nlead\n- a1 (Issue-1).\n\n## B\n- b1 (Issue-3).\n'
  _is "$rc:$out" "1:templates/potholes.md: the text before the first section differs on both sides"
  _p "$b" '<!-- r -->\n\n## A\nours lead\n- a1 (Issue-1).\n\n## B\n- b1 (Issue-3).\n' "$t"
  _is "$rc:$out" "1:templates/potholes.md: the lead lines of '## A' differ on both sides"
  _p "$b" "$o" '<!-- r -->\n\n## A\nlead\n- a1 (Issue-1).\n\n## B\n- b1 (Issue-3).\nother tail\n'
  _is "$rc:$out" "1:templates/potholes.md: the tail lines of '## B' differ on both sides"
  [ ! -e "$D/out" ]
}

@test "#1365 potholes: the seed register merges unchanged, and with an entry added on each side" {
  local seed="$REPO/templates/potholes.md"
  local first last
  first="$(grep -m1 '^## ' "$seed")"; last="$(grep '^## ' "$seed" | sed -n 2p)"
  cp "$seed" "$D/seed"
  printf 'potholes\ttemplates/potholes.md\tseed\tseed\tseed\tout\n' > "$D/manifest"
  run python3 -I -X utf8 "$MERGE" "$D/manifest" origin/main "$CITE"
  _is "$status:$output" "0:"
  cmp "$seed" "$D/out"
  _pins "$seed" "$first" '- New ours (Issue-99991).' "$D/so"
  _pins "$seed" "$last" '- New theirs (Issue-99992).' "$D/st"
  _pins "$D/so" "$last" '- New theirs (Issue-99992).' "$D/want"
  run cmp -s "$D/so" "$seed"; [ "$status" -ne 0 ]
  run cmp -s "$D/st" "$seed"; [ "$status" -ne 0 ]
  printf 'potholes\ttemplates/potholes.md\tseed\tso\tst\tout\n' > "$D/manifest"
  run python3 -I -X utf8 "$MERGE" "$D/manifest" origin/main "$CITE"
  _is "$status:$output" "0:"
  cmp "$D/want" "$D/out"
}
