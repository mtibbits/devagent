#!/usr/bin/env bats
# The reader of a capture's Dependencies block (#1105): scripts/lib/deps-block.py,
# and its bash door scripts/capture/deps.sh. A refusal is compared whole, so each
# case has its own message.
# shellcheck disable=SC2154  # $stderr is set by run --separate-stderr

bats_require_minimum_version 1.5.0
load 'lib/bats-helpers'

setup() {
  READER="$PLUGIN_ROOT/scripts/lib/deps-block.py"
  DOOR="$PLUGIN_ROOT/scripts/capture/deps.sh"
  DRAFT="$BATS_TEST_TMPDIR/draft.md"
  T=$'\t'
  NO="${T}0${T}-"   # not an issue of the filing target's repo
}

teardown() {
  teardown_tmp_devagent_home
}

# _block <line>...: a draft whose Dependencies heading is on line 3.
_block() {
  printf '%s\n' '# A title' '' '## Dependencies' "$@" '' '## Source' 'prose' > "$DRAFT"
}

_read() { run --separate-stderr python3 "$READER" check "$DRAFT" "$@"; }

# _rows <row>...: the last read gave exactly these rows.
_rows() {
  local want
  want="$(printf '%s\n' "$@")"
  [ "$status" -eq 0 ] || { echo "status $status: $stderr"; return 1; }
  [ "$output" = "$want" ] || { printf 'got:\n%s\nwant:\n%s\n' "$output" "$want"; return 1; }
  [ -z "$stderr" ]
}

# _refused <line> <text>: exit 3, that one line on stderr, nothing on stdout.
_refused() {
  [ "$status" -eq 3 ] || { echo "status $status: $output$stderr"; return 1; }
  [ "$stderr" = "deps-block: line $1: $2" ] || { printf 'got:  %s\nwant: deps-block: line %s: %s\n' "$stderr" "$1" "$2"; return 1; }
  [ -z "$output" ]
}

@test "reader: each reference form gives its row" {
  _block 'Blocked by: #12, owner/repo#13, https://github.com/o/r/issues/14, PROJ-15, disk:16, capture:a-slug'
  _read
  _rows "blocked${T}num${T}#12${T}4$NO" "blocked${T}ref${T}owner/repo#13${T}4$NO" \
    "blocked${T}url${T}https://github.com/o/r/issues/14${T}4$NO" "blocked${T}key${T}PROJ-15${T}4$NO" \
    "blocked${T}disk${T}disk:16${T}4$NO" "blocked${T}capture${T}capture:a-slug${T}4$NO"

  _block 'Not blocking: #12 (a), owner/repo#13 (b), https://gitlab.com/g/s/p/-/issues/14 (c), PROJ-15(d), disk:16 (e), capture:a-slug (f)' 'Blocked by: none'
  _read
  _rows "not${T}num${T}#12${T}4$NO" "not${T}ref${T}owner/repo#13${T}4$NO" \
    "not${T}url${T}https://gitlab.com/g/s/p/-/issues/14${T}4$NO" "not${T}key${T}PROJ-15${T}4$NO" \
    "not${T}disk${T}disk:16${T}4$NO" "not${T}capture${T}capture:a-slug${T}4$NO" "blocked${T}none${T}-${T}5$NO"

  _block 'blocked BY: None'
  _read
  _rows "blocked${T}none${T}-${T}4$NO"
}

# --- which block is live ---------------------------------------------------------

# _skeleton <n>: SKEL (@ stands for the block) and WANT (live|dead); 1 past the last.
_skeleton() {
  WANT=live
  case "$1" in
    1) SKEL='@' ;;
    2) SKEL=$'~~~\n@\n~~~' ;;
    3) SKEL=$'<!-- a -->\n@' ;;
    4) SKEL=$'<!--\n~~~x\n```\n-->\n@' ;;
    5) SKEL=$'```\n@\n```\n\n@' ;;
    6) SKEL=$'--> x <!--\n@' ;;
    7) WANT=dead SKEL=$'```\n@\n```' ;;
    8) WANT=dead SKEL=$'<!--\n@\n-->' ;;
    9) WANT=dead SKEL=$'prose <!-- open\n@\n-->' ;;
    10) WANT=dead SKEL=$'```\n@' ;;
    11) WANT=dead SKEL=$'<!--\n@' ;;
    12) WANT=dead SKEL=$'## Comments (1)\n@' ;;
    13) SKEL=$'<!-- a --> <!-- b\n@' ;;
    14) WANT=dead SKEL=$'\t```\n@\n\t```' ;;
    15) WANT=dead SKEL=$'````\n@\n````' ;;
    16) SKEL=$'@\r' ;;
    *) return 1 ;;
  esac
}

# The shape, not the wording, decides: a line with an opener and a closer in
# either order is one skipped line, so skeletons 6 and 13 are live.
@test "reader: live exactly where flags_get is live" {
  source "$PLUGIN_ROOT/scripts/lib/flags.sh"
  local n=0 live=0 got f="$BATS_TEST_TMPDIR/flags.md"
  while _skeleton "$((n + 1))"; do
    n=$((n + 1))
    printf '%s\n' "# t" "${SKEL//@/$'## Workflow flags\ntier: oneshot\n\n## Next'}" > "$f"
    printf '%s\n' "# t" "${SKEL//@/$'## Dependencies\nBlocked by: none\n\n## Next'}" > "$DRAFT"
    if [ "$n" -eq 16 ]; then
      sed 's/$/\r/' "$f" > "$f.cr"; mv "$f.cr" "$f"
      sed 's/$/\r/' "$DRAFT" > "$DRAFT.cr"; mv "$DRAFT.cr" "$DRAFT"
    fi
    got=dead; ! flags_get "$f" tier > /dev/null || got=live
    [ "$got" = "$WANT" ] || { echo "skeleton $n: flags_get $got, want $WANT"; return 1; }
    _read
    got=dead; [ "$status" -ne 0 ] || got=live
    [ "$got" = "$WANT" ] || { echo "skeleton $n: reader $got ($status $stderr), want $WANT"; return 1; }
    [ "$status" -eq 0 ] || [ "$status" -eq 3 ] || [ "$status" -eq 4 ]
    [ "$WANT" = dead ] || live=$((live + 1))
  done
  [ "$n" -eq 16 ]
  [ "$live" -eq 8 ]
}

# Every run of up to three lines from a small alphabet, above one block.
@test "reader: agrees with flags_get on every short preamble" {
  source "$PLUGIN_ROOT/scripts/lib/flags.sh"
  local dir="$BATS_TEST_TMPDIR/gen" f v
  mkdir -p "$dir"
  python3 - "$dir" "$READER" > "$BATS_TEST_TMPDIR/reader.txt" <<'PY'
import importlib.util, itertools, pathlib, sys
out = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("deps_block", sys.argv[2])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
alphabet = ["```", "<!--", "-->", "<!-- x -->", "--> <!--", "text"]
n = 0
for size in range(4):
    for seq in itertools.product(alphabet, repeat=size):
        n += 1
        head = "".join(line + "\n" for line in seq)
        (out / ("%04d" % n)).write_text(head + "## Workflow flags\ntier: x\n")
        try:
            live = mod.parse(head + "## Dependencies\nBlocked by: none\n") is not None
        except mod.Refusal:
            live = False
        print("%04d %s" % (n, "live" if live else "dead"))
PY
  for f in "$dir"/*; do
    v=dead; ! flags_get "$f" tier > /dev/null || v=live
    echo "${f##*/} $v"
  done > "$BATS_TEST_TMPDIR/flags.txt"
  [ "$(wc -l < "$BATS_TEST_TMPDIR/flags.txt")" -eq 259 ]
  grep -q live "$BATS_TEST_TMPDIR/flags.txt"
  grep -q dead "$BATS_TEST_TMPDIR/flags.txt"
  cmp "$BATS_TEST_TMPDIR/flags.txt" "$BATS_TEST_TMPDIR/reader.txt"
}

@test "reader: no live block exits 4 with nothing printed" {
  local n=0 body
  for body in 'prose' $'## Depends on\nBlocked by: #5' $'```\n## Dependencies\n```' \
    $'<!--\n## Dependencies\n-->' $'### Dependencies\nBlocked by: #5' $'```\nan open fence hides no heading'; do
    n=$((n + 1))
    printf '# t\n%s\n' "$body" > "$DRAFT"
    _read
    [ "$status" -eq 4 ] || { echo "leg $n: $status $stderr"; return 1; }
    [ -z "$output$stderr" ]
  done
  [ "$n" -eq 6 ]
}

@test "reader: a heading hidden by a fence or comment that never closes is refused" {
  local fence='the ## Dependencies heading is inside a code fence that line 2 opens and nothing closes; close it above the heading'
  local comment='the ## Dependencies heading is inside a comment that line 2 opens and nothing closes; close it above the heading, or on line 2 when it is only text'
  printf '%s\n' '# t' '```' '## Dependencies' 'Blocked by: #5' > "$DRAFT"
  _read
  _refused 3 "$fence"
  printf '%s\n' '# t' 'A template uses `<!--` markers.' '' '## Dependencies' 'Blocked by: #5' > "$DRAFT"
  _read
  _refused 4 "$comment"
  # The remedy works: a closer on the opener's own line.
  printf '%s\n' '# t' 'A template uses `<!-- -->` markers.' '' '## Dependencies' 'Blocked by: #5' > "$DRAFT"
  _read
  _rows "blocked${T}num${T}#5${T}5$NO"
  # An earlier pair that did close is not the one named.
  printf '%s\n' '```' '```' '<!-- a' 'b -->' '```' '## Dependencies' > "$DRAFT"
  _read
  _refused 6 "${fence/line 2/line 5}"
  # The comments section ends the draft, so a closer below it closes nothing.
  printf '%s\n' '# t' '```' '## Dependencies' 'Blocked by: #5' '## Comments (1)' '```' > "$DRAFT"
  _read
  _refused 3 "$fence"
  # A live block above it is read, and the hidden one is not a second heading.
  printf '%s\n' '# t' '## Dependencies' 'Blocked by: none' '## Next' '```' '## Dependencies' > "$DRAFT"
  _read
  _rows "blocked${T}none${T}-${T}3$NO"
}

@test "reader: usage and an unreadable draft exit 2" {
  run python3 "$READER"
  [ "$status" -eq 2 ]
  run python3 "$READER" check
  [ "$status" -eq 2 ]
  run python3 "$READER" check "$DRAFT" --nope x
  [ "$status" -eq 2 ]
  run --separate-stderr python3 "$READER" check "$BATS_TEST_TMPDIR/absent.md"
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$stderr" = "deps-block: cannot read the draft" ]
}

# --- refusals ----------------------------------------------------------------------

@test "reader: each refusal has its own message" {
  local seen="$BATS_TEST_TMPDIR/seen" n=0
  : > "$seen"
  # _leg <line> <text> <block line>...
  _leg() {
    local at="$1" text="$2"
    shift 2
    n=$((n + 1))
    _block "$@"
    _read --slug own-slug
    _refused "$at" "$text" || { echo "leg $n"; return 1; }
    printf '%s\n' "$text" >> "$seen"
  }
  local form='(#N, owner/repo#N, an issue URL, a Jira key or disk:<N>)'
  _leg 4 "Blocked by: still holds the template's placeholder; write none or a list of references" \
    'Blocked by: <none, or a list: #12, owner/repo#12, an issue URL, a Jira key, disk:12>'
  _leg 3 'the ## Dependencies block has no Blocked by: line' ''
  _leg 4 'Blocked by: is empty; write none when nothing blocks this issue' 'Blocked by:'
  _leg 5 'Not blocking: is empty; leave the line out' 'Blocked by: none' 'Not blocking:  '
  _leg 4 'Blocked by: entry 2 is empty' 'Blocked by: #1, , #2'
  _leg 6 'a second ## Dependencies heading; the first is on line 3' 'Blocked by: none' '' '## Dependencies'
  _leg 5 'a second Blocked by: line; the first is on line 4' 'Blocked by: #1' 'blocked by: #2'
  _leg 5 'an unknown key; only Blocked by: and Not blocking: are read, each at the start of a line' 'Blocked by: none' 'Depends on: #5'
  _leg 4 'text that belongs to no key; start a line with Blocked by: or Not blocking:, without markup, or indent it to continue the line above' 'This waits for #5.'
  _leg 5 'a bullet list is not read; put the entries on the Blocked by: line, separated by commas' 'Blocked by:' '- #5'
  _leg 4 'a comment on a line with other text is not read; put it on its own line' 'Blocked by: #5 <!-- why -->'
  _leg 4 'Blocked by: none cannot be combined with entries' 'Blocked by: none, #5'
  _leg 5 'Not blocking: does not take none; leave the line out' 'Blocked by: none' 'Not blocking: none'
  _leg 4 "Blocked by: entry 2 is not a reference $form" 'Blocked by: #1, the parser issue'
  _leg 4 'Blocked by: entry 1 has text after its reference; separate references with commas' 'Blocked by: #1 #2'
  _leg 5 'Not blocking: entry 1 needs a reason in parentheses' 'Blocked by: none' 'Not blocking: #5'
  _leg 4 'Blocked by: entry 1 takes no reason' 'Blocked by: #5 (it owns the parser)'
  _leg 5 'Not blocking: has an unclosed parenthesis' 'Blocked by: none' 'Not blocking: #5 (why'
  _leg 4 'Blocked by: entry 3 repeats entry 1' 'Blocked by: #1, #2, #1'
  _leg 5 'Not blocking: entry 1 is also entry 2 of Blocked by:' 'Blocked by: #1, #2' 'Not blocking: #2 (why)'
  _leg 4 'Blocked by: entry 1 is this capture itself' 'Blocked by: capture:own-slug'
  _leg 4 "Blocked by: entry 1 is not a reference $form; when nothing blocks this issue, write none" 'Blocked by: TBD'
  _leg 5 "Not blocking: entry 1 is not a reference $form" 'Blocked by: none' 'Not blocking: TBD (why)'
  [ "$n" -eq 23 ]
  [ "$(sort -u "$seen" | wc -l)" -eq 23 ]
}

@test "reader: the shapes a writer slips into are refused" {
  local n=0 line form='(#N, owner/repo#N, an issue URL, a Jira key or disk:<N>)'
  # Not a reference: a pull request, a wrapped or linked URL, a trailing full stop.
  for line in 'https://github.com/o/r/pull/5' '<https://github.com/o/r/issues/5>' '[x](https://github.com/o/r/issues/5)' \
    '#5.' 'none.' 'proj-5' 'capture:A_b' 'disk:0' 'issue 5' 'a*b/c#5'; do
    n=$((n + 1))
    _block "Blocked by: $line"
    _read
    _refused 4 "Blocked by: entry 1 is not a reference $form; when nothing blocks this issue, write none" || { echo "leg $n: $line"; return 1; }
  done
  [ "$n" -eq 10 ]
  # A bold key and a fence are stray text; an indented bullet is a bullet.
  _block '**Blocked by:** none'
  _read
  _refused 4 'text that belongs to no key; start a line with Blocked by: or Not blocking:, without markup, or indent it to continue the line above'
  _block 'Blocked by: none' '```' 'x' '```'
  _read
  _refused 5 'text that belongs to no key; start a line with Blocked by: or Not blocking:, without markup, or indent it to continue the line above'
  _block 'Blocked by:' '  - #5'
  _read
  _refused 5 'a bullet list is not read; put the entries on the Blocked by: line, separated by commas'
  _block '- Blocked by: #5'
  _read
  _refused 4 'a bullet list is not read; put the entries on the Blocked by: line, separated by commas'
  _block '  Blocked by: #5'
  _read
  _refused 4 'an unknown key; only Blocked by: and Not blocking: are read, each at the start of a line'
  # Text on the line that closes a comment would be lost too.
  _block 'Blocked by: #5,' '<!-- a' 'b --> #6'
  _read
  _refused 6 'a comment on a line with other text is not read; put it on its own line'
}

@test "reader: a wrapped list, and commas inside a reason" {
  _block 'Blocked by: #12, owner/repo#34,' '  https://github.com/o/r/issues/5' \
    'Not blocking: #7 (shares the parser, but either order (or both) works), PROJ-8 (background)'
  _read
  _rows "blocked${T}num${T}#12${T}4$NO" "blocked${T}ref${T}owner/repo#34${T}4$NO" \
    "blocked${T}url${T}https://github.com/o/r/issues/5${T}4$NO" \
    "not${T}num${T}#7${T}6$NO" "not${T}key${T}PROJ-8${T}6$NO"
  # A blank line and a comment on its own lines are skipped inside the block.
  _block '' 'Blocked by: #12,' '' '<!-- a note' 'on two lines -->' $'\t#13'
  _read
  _rows "blocked${T}num${T}#12${T}5$NO" "blocked${T}num${T}#13${T}5$NO"
  # At column 1 a wrapped entry is neither a continuation nor the block's end.
  _block 'Blocked by: #11,' '#12'
  _read
  _refused 5 'text that belongs to no key; start a line with Blocked by: or Not blocking:, without markup, or indent it to continue the line above'
}

@test "reader: one issue in two spellings is a duplicate" {
  local gh=(--backend github --repo acme/widgets)
  _block 'Blocked by: #5, Acme/Widgets#5'
  _read "${gh[@]}"
  _refused 4 'Blocked by: entry 2 repeats entry 1'
  _block 'Blocked by: https://github.com/ACME/widgets/issues/5, #5'
  _read "${gh[@]}"
  _refused 4 'Blocked by: entry 2 repeats entry 1'
  _block 'Blocked by: #5' 'Not blocking: https://github.com/acme/widgets/issues/5#issuecomment-1 (x)'
  _read "${gh[@]}"
  _refused 5 'Not blocking: entry 1 is also entry 1 of Blocked by:'
  _block 'Blocked by: #5, disk:5'
  _read --backend disk
  _refused 4 'Blocked by: entry 2 repeats entry 1'
  # Controls: another repo, another host, and a target that is not known.
  _block 'Blocked by: #5, acme/other#5, https://ghes.example/acme/widgets/issues/5'
  _read "${gh[@]}"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  _block 'Blocked by: #5, acme/widgets#5'
  _read
  [ "$status" -eq 0 ]
  _block 'Blocked by: #5, disk:5'
  _read "${gh[@]}"
  [ "$status" -eq 0 ]
}

@test "reader: hostile numbers and bytes" {
  local n=0 ref form='(#N, owner/repo#N, an issue URL, a Jira key or disk:<N>)' long
  long="$(printf '9%.0s' {1..5000})"
  for ref in '#0' '#007' '#12345678901' "#$long" 'o/r#0' 'PROJ-0' "PROJ-$long" 'disk:12345678901' \
    'https://github.com/o/r/issues/007' "https://github.com/o/r/issues/$long"; do
    n=$((n + 1))
    _block "Blocked by: $ref"
    _read
    _refused 4 "Blocked by: entry 1 is not a reference $form; when nothing blocks this issue, write none" || { echo "leg $n"; return 1; }
  done
  [ "$n" -eq 10 ]
  _block 'Blocked by: #1234567890'
  _read
  [ "$status" -eq 0 ]
  _block 'Blocked by: none' $'Not blocking: #5 (caf\xe9)'
  _read
  _rows "blocked${T}none${T}-${T}4$NO" "not${T}num${T}#5${T}5$NO"
  # Control and non-ASCII bytes are no part of a reference.
  _block $'Blocked by: https://github.com/o/r/issues/5?\e[2J'
  _read
  _refused 4 "Blocked by: entry 1 is not a reference $form; when nothing blocks this issue, write none"
}

@test "reader: a refusal repeats no draft text" {
  local n=0 line
  for line in 'Blocked by: zzqsentinel' 'Blocked by: #5 zzqsentinel' 'zzqsentinel: #5' 'zzqsentinel' \
    'Blocked by: #5 (zzqsentinel)' 'Blocked by: zzqsentinel/r#0' '- zzqsentinel'; do
    n=$((n + 1))
    _block "$line"
    _read
    [ "$status" -eq 3 ]
    [[ "$output$stderr" != *zzqsentinel* ]] || { echo "leg $n: $stderr"; return 1; }
  done
  [ "$n" -eq 7 ]
}

@test "reader: CRLF gives the LF rows" {
  _block 'Blocked by: #12,' '  #13' 'Not blocking: #14 (why)'
  _read
  local lf="$output" lines_n
  [ "$status" -eq 0 ]
  lines_n="$(wc -l < "$DRAFT")"
  while IFS= read -r line; do printf '%s\r\n' "$line"; done < "$DRAFT" > "$DRAFT.crlf"
  [ "$(tr -cd '\r' < "$DRAFT.crlf" | wc -c)" -eq "$lines_n" ]
  mv "$DRAFT.crlf" "$DRAFT"
  _read
  [ "$status" -eq 0 ]
  [ "$output" = "$lf" ]
}

@test "reader: the forms are wbs-import's" {
  run python3 - "$PLUGIN_ROOT/scripts/lib" <<'PY'
import importlib.util, pathlib, sys
lib = pathlib.Path(sys.argv[1])
def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod
deps, imp = load("deps_block", lib / "deps-block.py"), load("wbs_import", lib / "wbs-import.py")
cases = [("#12", "num", "12"), ("o/r#13", "ref", "o/r#13"), ("PROJ-14", "key", "PROJ-14"),
         ("https://github.com/o/r/issues/15", "url", "15"), ("https://gl.example/a/b/c/-/work_items/16", "url", "16"),
         ("https://j.example/browse/PROJ-17", "url", "PROJ-17"), ("disk:18", "disk", "18")]
for ref, form, want in cases:
    entry = deps.parse("## Dependencies\nBlocked by: %s\n" % ref)[0]
    assert (entry.form, entry.ref) == (form, ref), entry
    got = imp.parse_ref(ref)[1] if form in ("url", "disk") else imp._value_form(ref, True)[1]
    assert got == want, (ref, got)
print("checked", len(cases))
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "checked 7" ]
}

# --- which entries are the target's own issues (#1390) -------------------------------

@test "reader: same-repo and number columns" {
  local forms='Blocked by: #5, O/R#6, https://github.com/o/r/issues/7, x/y#7, https://gitlab.com/o/r/-/issues/9, PROJ-8, disk:8'
  _block "$forms"
  _read --backend github --repo o/r
  _rows "blocked${T}num${T}#5${T}4${T}1${T}5" "blocked${T}ref${T}O/R#6${T}4${T}1${T}6" \
    "blocked${T}url${T}https://github.com/o/r/issues/7${T}4${T}1${T}7" "blocked${T}ref${T}x/y#7${T}4$NO" \
    "blocked${T}url${T}https://gitlab.com/o/r/-/issues/9${T}4$NO" "blocked${T}key${T}PROJ-8${T}4$NO" \
    "blocked${T}disk${T}disk:8${T}4$NO"

  _block 'Blocked by: #5, disk:6, o/r#7' 'Not blocking: #8 (why)'
  _read --backend disk --repo /srv/tracker
  _rows "blocked${T}num${T}#5${T}4${T}1${T}5" "blocked${T}disk${T}disk:6${T}4${T}1${T}6" \
    "blocked${T}ref${T}o/r#7${T}4$NO" "not${T}num${T}#8${T}5${T}1${T}8"

  # A target of unknown name has no issues of its own.
  _block "$forms"
  _read --backend github
  [ "$status" -eq 0 ]
  [ "$(grep -c "$NO\$" <<<"$output")" -eq 7 ]

  # A host-qualified target: the reader's own identity decides, as in its repeat check.
  _block 'Blocked by: #5, ghe.example/o/r#6, o/r#7, https://github.com/o/r/issues/8'
  _read --backend github --repo ghe.example/o/r
  _rows "blocked${T}num${T}#5${T}4${T}1${T}5" "blocked${T}ref${T}ghe.example/o/r#6${T}4${T}1${T}6" \
    "blocked${T}ref${T}o/r#7${T}4$NO" "blocked${T}url${T}https://github.com/o/r/issues/8${T}4$NO"
}

@test "reader: a hostile repo part is never the same repo" {
  _block 'Blocked by: ../..#5, -x/y#6, o/r/../r#7, #8'
  _read --backend github --repo o/r
  _rows "blocked${T}ref${T}../..#5${T}4$NO" "blocked${T}ref${T}-x/y#6${T}4$NO" \
    "blocked${T}ref${T}o/r/../r#7${T}4$NO" "blocked${T}num${T}#8${T}4${T}1${T}8"
}

# --- render: the body that is filed (#1390) ------------------------------------------

# _body <want file> [<flag>...]: render the draft for the github target o/r; compare the bytes.
_body() {
  local want="$1" rc=0
  shift
  RENDERED=$((${RENDERED:-0} + 1))
  python3 "$READER" render "$DRAFT" --backend github --repo o/r "$@" > "$DRAFT.out" 2> "$DRAFT.err" || rc=$?
  [ "$rc" -eq 0 ] || { echo "render $RENDERED: exit $rc: $(cat "$DRAFT.err")"; return 1; }
  [ ! -s "$DRAFT.err" ]
  cmp "$DRAFT.out" "$want" || { diff "$DRAFT.out" "$want"; echo "render $RENDERED"; return 1; }
  # Every line is a draft line, blank, the new heading, or the label with draft references.
  local line ref
  while IFS= read -r line; do
    line="${line%$'\r'}"
    case "$line" in
      '' | '## Related') continue ;;
      'Blocked by (not linked): '*)
        while IFS= read -r ref; do grep -qF -- "$ref" "$DRAFT" || { echo "not in the draft: $ref"; return 1; }; done \
          < <(printf '%s\n' "${line#*: }" | sed 's/, /\n/g')
        continue ;;
    esac
    tr -d '\r' < "$DRAFT" | grep -qxF -- "$line" || { echo "not a draft line: $line"; return 1; }
  done < "$DRAFT.out"
}

_lines() { printf '%s\n' "$@" > "$BATS_TEST_TMPDIR/want"; }

@test "render: each shape of the block" {
  local W="$BATS_TEST_TMPDIR/want"
  # Mixed: the target's own issues are linked, the rest stays as text, in draft order.
  _block 'Blocked by: #12, x/y#83, O/R#13, PROJ-4'
  _lines '# A title' '' '## Dependencies' 'Blocked by (not linked): x/y#83, PROJ-4' '' '## Source' 'prose'
  _body "$W" --links
  # Nothing is linked without --links.
  _lines '# A title' '' '## Dependencies' 'Blocked by (not linked): #12, x/y#83, O/R#13, PROJ-4' '' '## Source' 'prose'
  _body "$W"
  # All linked: the section goes, with its blank lines.
  _block 'Blocked by: #12, #13'
  _lines '# A title' '' '## Source' 'prose'
  _body "$W" --links
  # None could be linked.
  _block 'Blocked by: x/y#83'
  _lines '# A title' '' '## Dependencies' 'Blocked by (not linked): x/y#83' '' '## Source' 'prose'
  _body "$W" --links
  # none stays as written; the other line moves.
  _block 'blocked BY: None' 'Not blocking: #7 (shares the parser)'
  _lines '# A title' '' '## Dependencies' 'blocked BY: None' '' '## Related' 'Not blocking: #7 (shares the parser)' '' '## Source' 'prose'
  _body "$W" --links
  # A wrapped list becomes one line.
  _block 'Blocked by: #12, x/y#83,' '  #13,' '  x/z#84'
  _lines '# A title' '' '## Dependencies' 'Blocked by (not linked): x/y#83, x/z#84' '' '## Source' 'prose'
  _body "$W" --links
  # A comment stays with a block that stays, and goes with one that goes.
  _block '<!-- a note' 'on two lines -->' 'Blocked by: #12, x/y#83'
  _lines '# A title' '' '## Dependencies' '<!-- a note' 'on two lines -->' 'Blocked by (not linked): x/y#83' '' '## Source' 'prose'
  _body "$W" --links
  _block '<!-- a note' 'on two lines -->' '' 'Blocked by: #12'
  _lines '# A title' '' '## Source' 'prose'
  _body "$W" --links
  [ "$RENDERED" -eq 8 ]
}

@test "render: Not blocking moves under Related" {
  local W="$BATS_TEST_TMPDIR/want" nb='Not blocking: #7 (why),' more='  PROJ-8 (background)'
  # No such section: a new one stands where the block was.
  _block 'Blocked by: #12' "$nb" "$more"
  _lines '# A title' '' '## Related' "$nb" "$more" '' '## Source' 'prose'
  _body "$W" --links
  # An existing one, below the block, takes the lines at its end.
  printf '%s\n' '# t' '' '## Dependencies' 'Blocked by: #12' "$nb" "$more" '' '## Related' '- #3' '' '## Source' 'prose' > "$DRAFT"
  _lines '# t' '' '## Related' '- #3' '' "$nb" "$more" '' '## Source' 'prose'
  _body "$W" --links
  # Relationships counts too; so does one above the block.
  printf '%s\n' '# t' '' '## Relationships' 'Parent: #3' '' '## Dependencies' 'Blocked by: x/y#1' "$nb" "$more" '' '## Source' > "$DRAFT"
  _lines '# t' '' '## Relationships' 'Parent: #3' '' "$nb" "$more" '' '## Dependencies' 'Blocked by (not linked): x/y#1' '' '## Source'
  _body "$W" --links
  # A sub-heading ends the part the lines join; so does a heading that holds a comment.
  printf '%s\n' '# t' '## Dependencies' 'Blocked by: #12' "$nb" "$more" '## Related' '- #3' '### More' 'x' > "$DRAFT"
  _lines '# t' '## Related' '- #3' '' "$nb" "$more" '' '### More' 'x'
  _body "$W" --links
  printf '%s\n' '# t' '## Dependencies' 'Blocked by: #12' "$nb" "$more" '## Related' '- #3' '' '## Source <!-- s -->' 'x' > "$DRAFT"
  _lines '# t' '## Related' '- #3' '' "$nb" "$more" '' '## Source <!-- s -->' 'x'
  _body "$W" --links
  # One inside a fence is not live, and one that ends in an open comment would hide the lines.
  printf '%s\n' '# t' '```' '## Related' '```' '## Dependencies' 'Blocked by: #12' "$nb" "$more" > "$DRAFT"
  _lines '# t' '```' '## Related' '```' '## Related' "$nb" "$more"
  _body "$W" --links
  printf '%s\n' '# t' '## Dependencies' 'Blocked by: #12' "$nb" "$more" '' '## Related' 'x' '<!-- open' 'y' > "$DRAFT"
  _lines '# t' '## Related' "$nb" "$more" '' '## Related' 'x' '<!-- open' 'y'
  _body "$W" --links
  # Nor may a comment that the block itself leaves open hide them, or go with the block.
  printf '%s\n' '# t' '## Dependencies' 'Blocked by: x/y#1' "$nb" "$more" '<!-- open' '' '## Source' 'x' > "$DRAFT"
  _lines '# t' '## Dependencies' 'Blocked by (not linked): x/y#1' '' '## Related' "$nb" "$more" '' '<!-- open' '' '## Source' 'x'
  _body "$W" --links
  printf '%s\n' '# t' '## Dependencies' 'Blocked by: #12' "$nb" "$more" '<!-- open' '' '## Source' 'x' > "$DRAFT"
  _lines '# t' '## Related' "$nb" "$more" '' '<!-- open' '' '## Source' 'x'
  _body "$W" --links
  # The end of a file with no final newline.
  printf '# t\n\n## Dependencies\nBlocked by: x/y#1\n%s\n%s' "$nb" "$more" > "$DRAFT"
  printf '# t\n\n## Dependencies\nBlocked by (not linked): x/y#1\n\n## Related\n%s\n%s' "$nb" "$more" > "$W"
  _body "$W" --links
  printf '# t\n\n## Dependencies\nBlocked by: #1\n%s\n%s\n\n## Related\n- #3' "$nb" "$more" > "$DRAFT"
  printf '# t\n\n## Related\n- #3\n\n%s\n%s' "$nb" "$more" > "$W"
  _body "$W" --links
  [ "$RENDERED" -eq 11 ]
}

@test "render: CRLF and bytes that are not UTF-8 survive" {
  local W="$BATS_TEST_TMPDIR/want"
  printf '%s\r\n' '# t' $'caf\xe9' '## Dependencies' 'Blocked by: #1, x/y#2' $'Not blocking: #7 (caf\xe9)' '' '## Source' 'x' > "$DRAFT"
  printf '%s\r\n' '# t' $'caf\xe9' '## Dependencies' 'Blocked by (not linked): x/y#2' '' '## Related' $'Not blocking: #7 (caf\xe9)' '' '## Source' 'x' > "$W"
  _body "$W" --links
  # No final newline: the moved line gets the draft's ending, the last line none.
  printf '## Related\r\n- #3\r\n\r\n## Dependencies\r\nBlocked by: none\r\nNot blocking: #7 (x)' > "$DRAFT"
  printf '## Related\r\n- #3\r\n\r\nNot blocking: #7 (x)\r\n\r\n## Dependencies\r\nBlocked by: none' > "$W"
  _body "$W"
}

@test "render: refusals, no block and usage are check's" {
  _block 'Blocked by: soon'
  run --separate-stderr python3 "$READER" render "$DRAFT" --backend github --repo o/r
  _refused 4 'Blocked by: entry 1 is not a reference (#N, owner/repo#N, an issue URL, a Jira key or disk:<N>); when nothing blocks this issue, write none'
  printf '# t\n' > "$DRAFT"
  run --separate-stderr python3 "$READER" render "$DRAFT"
  [ "$status" -eq 4 ]
  [ -z "$output$stderr" ]
  run --separate-stderr python3 "$READER" render "$BATS_TEST_TMPDIR/absent.md"
  [ "$status" -eq 2 ]
  [ "$stderr" = "deps-block: cannot read the draft" ]
  run python3 "$READER" check "$DRAFT" --links
  [ "$status" -eq 2 ]
}

# --- links set: one link's state in filed.toml (#1390) -------------------------------

# _toml_file: a filed.toml as file.sh writes it, two links pending.
_toml_file() {
  FILED="$BATS_TEST_TMPDIR/cap/filed.toml"
  mkdir -p "${FILED%/*}"
  printf '%s\n' '# Written by file.sh' 'issue_num = "7"' 'backend = "github"' 'repo = "o/r"' 'target = "origin"' \
    'filed_at = "2026-12-29T00:00:00Z"' 'url = "https://github.com/o/r/issues/7"' '' '[blocked_by]' \
    '"1042" = "pending"' '"104" = "pending"' > "$FILED"
}

_set() { run --separate-stderr python3 "$READER" links set "$FILED" "$@"; }

@test "links set: one line changes, the mode stays" {
  local n=0 state want="$BATS_TEST_TMPDIR/want"
  for state in linked 'failed (exit 1)' 'failed (exit 255)' 'refused (permission denied)' 'refused (unsupported)' pending; do
    n=$((n + 1))
    _toml_file
    python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" validate "$FILED"
    chmod 0640 "$FILED"
    printf 'stale' > "${FILED%/*}/.filed.toml.tmp"
    sed "s/^\"104\" = .*/\"104\" = \"$state\"/" "$FILED" > "$want"
    _set 104 "$state"
    [ "$status" -eq 0 ] || { echo "$state: $status $stderr"; return 1; }
    [ -z "$output$stderr" ]
    cmp "$FILED" "$want"
    [ "$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$FILED")" = 0o640 ]
    [ "$(ls -A "${FILED%/*}")" = filed.toml ]
  done
  [ "$n" -eq 6 ]
}

# _left <status> <stderr>: the call changed nothing and left nothing.
_left() {
  [ "$status" -eq "$1" ] || { echo "status $status: $stderr"; return 1; }
  [ -z "$output" ]
  [ -z "$2" ] || [ "$stderr" = "deps-block: filed.toml: $2" ] || { echo "got: $stderr"; return 1; }
  cmp "$FILED" "$BATS_TEST_TMPDIR/before"
  [ "$(ls -A "${FILED%/*}")" = filed.toml ]
}

@test "links set: a file it cannot trust is left alone" {
  _toml_file; cp "$FILED" "$BATS_TEST_TMPDIR/before"
  _set 9 linked
  _left 3 'it records no link to #9'
  local state
  for state in 'done' 'failed (exit 0)' 'failed (exit 1); x' $'linked\n' ''; do
    _set 104 "$state"
    _left 2 ''
  done
  _set 0104 linked
  _left 2 ''
  _set 104
  _left 2 ''

  printf '[blocked_by\n' > "$FILED"; cp "$FILED" "$BATS_TEST_TMPDIR/before"
  _set 104 linked
  _left 3 'it is not TOML'
  printf 'issue_num = "7"\n' > "$FILED"; cp "$FILED" "$BATS_TEST_TMPDIR/before"
  _set 104 linked
  _left 3 'it has no [blocked_by] table'
  # The entry is there but not on a line of its own, so no one line can be replaced.
  printf 'blocked_by = { "104" = "pending" }\n' > "$FILED"; cp "$FILED" "$BATS_TEST_TMPDIR/before"
  _set 104 linked
  _left 3 'the entry for #104 is not on a line of its own'

  _toml_file; cp "$FILED" "$BATS_TEST_TMPDIR/before"
  run --separate-stderr python3 - "$READER" "$FILED" <<'PY'
import importlib.util, pathlib, sys
def refuse(self, target):
    raise PermissionError("held open")
pathlib.Path.replace = refuse
spec = importlib.util.spec_from_file_location("deps_block", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
sys.exit(mod.main(["links", "set", sys.argv[2], "104", "linked"]))
PY
  _left 3 'it cannot be written'

  rm "$FILED"
  _set 104 linked
  [ "$status" -eq 3 ]
  [ "$stderr" = 'deps-block: filed.toml: it cannot be read' ]
  [ -z "$(ls -A "${FILED%/*}")" ]
}

# A pin: green before #1390 too.
@test "reader: deps-block.py and disk-issue.py parse as Python 3.8" {
  run python3 - "$PLUGIN_ROOT/scripts/lib" <<'PY'
import ast, pathlib, sys
for name in ("deps-block.py", "disk-issue.py"):
    ast.parse((pathlib.Path(sys.argv[1]) / name).read_text(encoding="utf-8"), feature_version=(3, 8))
    print(name)
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "${#lines[@]}" -eq 2 ]
}

# --- the bash door -------------------------------------------------------------------

# _capture <block line>...: a capture idea of project wid, whose origin is acme/widgets.
_capture() {
  if [ -z "${DEVDOC:-}" ]; then
    setup_tmp_devagent_home
    DEVDOC="$BATS_TEST_TMPDIR/devDoc/wid"
    mkdir -p "$DEVDOC/Captures/idea"
    printf '%s\n' '[project.wid]' "devdoc_dir = \"$DEVDOC\"" "source_dir = \"$BATS_TEST_TMPDIR\"" \
      '[project.wid.issue_source]' 'backend = "GitHub"' 'repo = "acme/widgets"' > "$DA_HOME/config.toml"
    export DEVAGENT_DEVDOC_DIR="$DEVDOC"
  fi
  _block "$@"
  cp "$DRAFT" "$DEVDOC/Captures/idea/draft.md"
}

_door() {
  local before
  before="$(cd "$DEVDOC" && find . -type f -exec sha256sum {} + | sort)"
  run --separate-stderr bash "$DOOR" "$@"
  [ "$before" = "$(cd "$DEVDOC" && find . -type f -exec sha256sum {} + | sort)" ]
}

@test "deps.sh: check passes the reader's answer through" {
  _capture 'Blocked by: #5, other/r#6'
  _door check --slug idea
  _rows "blocked${T}num${T}#5${T}4${T}1${T}5" "blocked${T}ref${T}other/r#6${T}4$NO"

  # The default filing target gives #5 its repo.
  _capture 'Blocked by: #5, acme/widgets#5'
  _door check --slug idea
  _refused 4 'Blocked by: entry 2 repeats entry 1'
  _capture 'Blocked by: capture:idea'
  _door check --slug idea
  _refused 4 'Blocked by: entry 1 is this capture itself'

  _capture 'Blocked by: none' 'Not blocking: capture:other (why)'
  _door check --slug idea
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  [ "$stderr" = 'deps.sh: draft.md line 5: a capture: reference cannot be filed yet; name the sibling in prose, or its issue once it is filed' ]

  printf '# t\n' > "$DEVDOC/Captures/idea/draft.md"
  _door check --slug idea
  [ "$status" -eq 4 ]
  [ -z "$output" ]
  [ "$stderr" = 'deps.sh: draft.md has no ## Dependencies block' ]

  # No project owns the devdoc: the block is checked, for a tracker of unknown name.
  _capture 'Blocked by: #5, acme/widgets#5'
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.wid.devdoc_dir "$BATS_TEST_TMPDIR/elsewhere"
  _door check --slug idea
  _rows "blocked${T}num${T}#5${T}4$NO" "blocked${T}ref${T}acme/widgets#5${T}4$NO"
}

@test "deps.sh: usage, a bad target key and a reader that cannot run" {
  _capture 'Blocked by: none'
  local n=0 args
  for args in '' 'check' 'check --slug' 'order --slug idea' 'check --slug idea more' 'check --slug ../idea' 'check --slug absent'; do
    n=$((n + 1))
    # shellcheck disable=SC2086  # the words of a leg are its arguments
    _door $args
    [ "$status" -eq 2 ] || { echo "leg $n ($args): $status"; return 1; }
    [ -z "$output" ]
  done
  [ "$n" -eq 7 ]

  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in *deps-block.py*) echo "Traceback zzqsentinel" >&2; exit 1 ;; esac' \
    "exec $(command -v python3) \"\$@\"" > "$BATS_TEST_TMPDIR/bin/python3"
  chmod +x "$BATS_TEST_TMPDIR/bin/python3"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" _door check --slug idea
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = 'deps.sh: cannot check the ## Dependencies block (deps-block.py exit 1)' ]

  # A config that cannot be parsed is not a devdoc without a project.
  cp "$DA_HOME/config.toml" "$BATS_TEST_TMPDIR/good.toml"
  printf '[project.wid\n' > "$DA_HOME/config.toml"
  _door check --slug idea
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = 'deps.sh: cannot read config.toml; run /devagent:doctor' ]
  cp "$BATS_TEST_TMPDIR/good.toml" "$DA_HOME/config.toml"

  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.wid.default_issue_source upstream
  _door check --slug idea
  [ "$status" -eq 1 ]
  [[ "$stderr" == *'default_issue_source must be "origin" or "fork"'* ]]
}

# --- links list: the filing and its links, for --links-only (#1390) -----------------

_list() { run --separate-stderr python3 "$READER" links list "$FILED"; }

@test "links list: the filing and its states" {
  _toml_file
  sed -i 's/^"104" = .*/"104" = "refused (permission denied)"/' "$FILED"
  _list
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [ "$output" = $'filing\t7\tgithub\to/r\torigin\nlink\t1042\tpending\nlink\t104\trefused (permission denied)' ] || { echo "$output"; return 1; }

  sed -i 's/^backend = .*/backend = "Disk"/; s/^repo = .*/repo = "disk"/; s/^target = .*/target = "fork"/' "$FILED"
  _list
  [ "${lines[0]}" = $'filing\t7\tDisk\tdisk\tfork' ] || { echo "$output$stderr"; return 1; }

  # A host-qualified repo is one too.
  _toml_file
  sed -i 's#^repo = .*#repo = "ghe.example.com/o/r.x_y-z"#' "$FILED"
  _list
  [ "${lines[0]}" = $'filing\t7\tgithub\tghe.example.com/o/r.x_y-z\torigin' ] || { echo "$output$stderr"; return 1; }

  # What github.sh takes is what a filing records: a part may start with a hyphen.
  _toml_file
  sed -i 's#^repo = .*#repo = "o/-r"#' "$FILED"
  _list
  [ "${lines[0]}" = $'filing\t7\tgithub\to/-r\torigin' ] || { echo "$output$stderr"; return 1; }

  # No table: nothing to say, whatever else the file holds.
  printf 'issue_num = "ABC-7"\nbackend = "jira"\n' > "$FILED"
  _list
  [ "$status" -eq 0 ]
  [ -z "$output$stderr" ]
}

@test "links list: a value file.sh would not write is refused" {
  local n=0 change want
  while IFS='|' read -r change want; do
    n=$((n + 1))
    _toml_file
    sed -i "$change" "$FILED"
    cp "$FILED" "$BATS_TEST_TMPDIR/before"
    _list
    _left 3 "$want" || { echo "leg $n: $change"; return 1; }
  done <<'LEGS'
s/^issue_num = .*//|its issue_num is missing or malformed
s/^issue_num = .*/issue_num = 7/|its issue_num is missing or malformed
s/^issue_num = .*/issue_num = "-7"/|its issue_num is missing or malformed
s/^backend = .*//|its backend is missing or malformed
s/^backend = .*/backend = "gitlab"/|its backend is missing or malformed
s/^backend = .*/backend = "Disk"/|its repo is missing or malformed
s/^repo = .*/repo = 5/|its repo is missing or malformed
s/^repo = .*/repo = "-o\/r"/|its repo is missing or malformed
s/^repo = .*/repo = "..\/.."/|its repo is missing or malformed
s/^repo = .*/repo = "-h\/o\/r"/|its repo is missing or malformed
s/^repo = .*/repo = "o\/r\\n"/|its repo is missing or malformed
s/^repo = .*/repo = "o"/|its repo is missing or malformed
s/^target = .*//|its target is missing or malformed
s/^target = .*/target = "both"/|its target is missing or malformed
s/^"104" = .*/"0104" = "pending"/|a link's issue number is malformed
s/^"104" = .*/"104" = "done"/|the state of the link to #104 is malformed
s/^"104" = .*/"104" = 1/|the state of the link to #104 is malformed
s/^\[blocked_by\]/[blocked_by/|it is not TOML
LEGS
  [ "$n" -eq 18 ]
  printf 'blocked_by = "x"\n' > "$FILED"; cp "$FILED" "$BATS_TEST_TMPDIR/before"
  _list
  _left 3 'its blocked_by is not a table'
  rm "$FILED"
  _list
  [ "$status" -eq 3 ]
  [ "$stderr" = 'deps-block: filed.toml: it cannot be read' ]
}
