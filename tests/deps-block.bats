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
  _rows "blocked${T}num${T}#12${T}4" "blocked${T}ref${T}owner/repo#13${T}4" \
    "blocked${T}url${T}https://github.com/o/r/issues/14${T}4" "blocked${T}key${T}PROJ-15${T}4" \
    "blocked${T}disk${T}disk:16${T}4" "blocked${T}capture${T}capture:a-slug${T}4"

  _block 'Not blocking: #12 (a), owner/repo#13 (b), https://gitlab.com/g/s/p/-/issues/14 (c), PROJ-15(d), disk:16 (e), capture:a-slug (f)' 'Blocked by: none'
  _read
  _rows "not${T}num${T}#12${T}4" "not${T}ref${T}owner/repo#13${T}4" \
    "not${T}url${T}https://gitlab.com/g/s/p/-/issues/14${T}4" "not${T}key${T}PROJ-15${T}4" \
    "not${T}disk${T}disk:16${T}4" "not${T}capture${T}capture:a-slug${T}4" "blocked${T}none${T}-${T}5"

  _block 'blocked BY: None'
  _read
  _rows "blocked${T}none${T}-${T}4"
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
  _rows "blocked${T}num${T}#5${T}5"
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
  _rows "blocked${T}none${T}-${T}3"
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
  _rows "blocked${T}num${T}#12${T}4" "blocked${T}ref${T}owner/repo#34${T}4" \
    "blocked${T}url${T}https://github.com/o/r/issues/5${T}4" \
    "not${T}num${T}#7${T}6" "not${T}key${T}PROJ-8${T}6"
  # A blank line and a comment on its own lines are skipped inside the block.
  _block '' 'Blocked by: #12,' '' '<!-- a note' 'on two lines -->' $'\t#13'
  _read
  _rows "blocked${T}num${T}#12${T}5" "blocked${T}num${T}#13${T}5"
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
  _rows "blocked${T}none${T}-${T}4" "not${T}num${T}#5${T}5"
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
  _rows "blocked${T}num${T}#5${T}4" "blocked${T}ref${T}other/r#6${T}4"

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
  _rows "blocked${T}num${T}#5${T}4" "blocked${T}ref${T}acme/widgets#5${T}4"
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
