#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/chars.bats -- #923: the chars.py CLI (scripts/lib/chars.py). Bytes in,
# bytes out, LF only; exit 0 ran, 2 usage, 3 could not run. This file stays
# ASCII: characters are printf \x escapes.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'

setup() {
  CHARS="$PLUGIN_ROOT/scripts/lib/chars.py"
  T="$BATS_TEST_TMPDIR"
  printf 'plain text\n' > "$T/clean"
  printf 'a\xe2\x80\xaeb\r\nc\xe2\x80\x8bd\n' > "$T/hit"
}

_chars() { python3 -I -X utf8 "$CHARS" "$@"; }

# _cand <title> <state> <author> <labels> <body>: a rendered issue.md, each
# argument a printf format.
_cand() {
  # shellcheck disable=SC2059  # the arguments are the test's own formats
  printf "# acme/widgets#7 \xe2\x80\x94 $1\n\n- State: $2\n- Author: $3\n- Labels: $4\n- URL: u\n\n---\n\n$5\n\n---\n\n## Comments (0)\n"
}

# _staged <body-json> <total|null> [<trusted-comment-json>...]: staging_render.py
# on a fixed header, that body and that trusted set, into $T/st with its
# sidecars ($T/st.spans.json among them).
_staged() {
  local body="$1" total="$2"
  shift 2
  printf '{"title":"T","body":%s,"state":"open","author":"@a","labels":["bug"],"url":"u","createdAt":"2026-11-20"}' \
    "$body" > "$T/fields.json"
  jq -nc --argjson t "$total" '{total: $t, granted: [], trusted: [$ARGS.positional[] | fromjson], meta: []}' \
    --args "$@" > "$T/comments.json"
  python3 -I -X utf8 "$PLUGIN_ROOT/scripts/lib/staging_render.py" "$T/fields.json" "$T/comments.json" "$T/st" \
    acme/widgets 7 "github:github.com/acme/widgets#7" > /dev/null
}

# _tc <id> <body-json>: one trusted comment, as JSON.
_tc() { printf '{"id":"%s","author":"bob","created":"2026-11-20T10:00:00Z","body":%s}' "$1" "$2"; }

@test "cli: scan prints hits as LF-only bytes" {
  run --separate-stderr _chars scan body "$T/clean"
  [ "$status" -eq 0 ]
  [ "$output" = "hits 0" ]
  _chars scan body "$T/hit" > "$T/out" 2> "$T/err"
  [ "$(cat "$T/out")" = "$(printf 'hits 2\nbody line 1 U+202E\nbody line 2 U+200B')" ]
  [ "$(tr -cd '\r' < "$T/out" | wc -c)" -eq 0 ]   # byte count: no locale, no $(...) CR-stripping
  [ ! -s "$T/err" ]
}

@test "cli: --max caps the lines, not the total" {
  run --separate-stderr _chars scan body "$T/hit" --max 1
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'hits 2\nbody line 1 U+202E')" ]
}

@test "cli: usage is 2" {
  local -a forms=(
    ''
    'bogus'
    'scan'
    'scan body'
    "scan body $T/clean extra"
    "scan body $T/clean --nope x"
    "scan body $T/clean --max 1 --max 2"
    "scan body $T/clean --allow"
    "scan body $T/clean --max 0"
    "scan body $T/clean --max -1"
    "scan body $T/clean --max 1x"
    "scan nofield $T/clean"
    "scan --candidate $T/clean body"
    "scan body $T/clean --spans $T/clean"
    "scan --candidate $T/clean --spans $T/clean --spans $T/clean"
    "escape $T/clean --spans $T/clean"
    "escape"
    "escape $T/clean --max 3"
    "mixed body"
    "mixed body $T/clean --allow $T/clean"
  )
  local f
  for f in "${forms[@]}"; do
    # shellcheck disable=SC2086  # each form is split on purpose
    run --separate-stderr _chars $f
    [ "$status" -eq 2 ] || { echo "form '$f': rc=$status" >&2; return 1; }
    [ -z "$output" ] || { echo "form '$f': stdout" >&2; return 1; }
  done
  run --separate-stderr _chars scan body "$T/clean" --allow ''
  [ "$status" -eq 2 ]
  run --separate-stderr _chars scan body "$T/clean" --max ''
  [ "$status" -eq 2 ]
}

@test "cli: a missing file, a malformed allow file or a candidate outside the fetch layout is 3" {
  run --separate-stderr _chars scan body "$T/missing"
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  local a
  for a in 'null' '{}' '["ab"]' '[1]' '["a"'; do
    printf '%s' "$a" > "$T/allow.json"
    run --separate-stderr _chars scan body "$T/clean" --allow "$T/allow.json"
    [ "$status" -eq 3 ] || { echo "allow '$a': rc=$status" >&2; return 1; }
    [ -z "$output" ] || { echo "allow '$a': stdout" >&2; return 1; }
  done
  run --separate-stderr _chars scan --candidate "$T/clean"
  [ "$status" -eq 3 ]
  [ -z "$output" ]
}

@test "cli: candidate mode names fields in order" {
  local h='\xe2\x80\xae'
  _cand "T$h" "open$h" "@a$h" "bug$h" "one\ntwo$h" > "$T/cand"
  run --separate-stderr _chars scan --candidate "$T/cand"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'hits 5\ntitle line 1 U+202E\nbody line 2 U+202E\nlabel line 1 U+202E\nstate line 1 U+202E\nauthor line 1 U+202E')" ]
  printf '# acme/widgets#7 - T\n\n- State: open\n- Author: @a\n- Labels: \n- URL: u\n\n---\n\nb\n\n---\n\n## Comments (0)\n' > "$T/cand2"
  run --separate-stderr _chars scan --candidate "$T/cand2"
  [ "$status" -eq 3 ]
  [ -z "$output" ]
}

@test "cli: --spans scans exactly the spans, comment fields included" {
  # A hit after the body's own full trailer: the layout parse cuts the body at
  # that trailer, the spans do not. Ids a#1 and a/1 both filter to a_1 (and
  # sort before c1), so two spans share a name: a hit in each is found.
  _staged '"one\n\n---\n\n## Comments (0)\n\ntail\u202e"' 4 \
    "$(_tc c1 '"x\u202e"')" "$(_tc 'a#1' '"z\u202e"')" "$(_tc 'a/1' '"ok\nz\u202e"')"
  [ "$(jq -c '[.[][0]]' "$T/st.spans.json")" = '["title","body","label","state","author","comment:a_1","comment:a_1","comment:c1"]' ]
  run --separate-stderr _chars scan --candidate "$T/st" --spans "$T/st.spans.json"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'hits 4\nbody line 7 U+202E\ncomment:a_1 line 1 U+202E\ncomment:a_1 line 2 U+202E\ncomment:c1 line 1 U+202E')" ]
  # Non-vacuity: the layout parse of the same candidate misses all four.
  run --separate-stderr _chars scan --candidate "$T/st"
  [ "$status" -eq 0 ]
  [ "$output" = "hits 0" ]
  # A hit in only the first, or only the second, of the two a_1 spans.
  local first second
  for first in '"z\u202e"' '"ok"'; do
    if [ "$first" = '"ok"' ]; then second='"z\u202e"'; else second='"ok"'; fi
    _staged '"b"' 2 "$(_tc 'a#1' "$first")" "$(_tc 'a/1' "$second")"
    run --separate-stderr _chars scan --candidate "$T/st" --spans "$T/st.spans.json"
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'hits 1\ncomment:a_1 line 1 U+202E')" ] || { echo "first $first: $output" >&2; return 1; }
  done
  # A failed post-fetch read (`## Comments (?)`): only the spans can read it.
  _staged '"b\u202e"' null
  run --separate-stderr _chars scan --candidate "$T/st" --spans "$T/st.spans.json" --max 1
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'hits 1\nbody line 1 U+202E')" ]
  run --separate-stderr _chars scan --candidate "$T/st"
  [ "$status" -eq 3 ]
  [ -z "$output" ]
}

@test "cli: malformed, overlapping or out-of-range spans are exit 3" {
  _staged '"Body."' 1 "$(_tc c1 '"plain"')"
  local len S="$T/st.spans.json" f
  len="$(wc -c < "$T/st")"
  len="${len//[[:space:]]/}"
  cp "$S" "$T/good.json"
  run --separate-stderr _chars scan --candidate "$T/st" --spans "$T/good.json"
  [ "$status" -eq 0 ]
  [ "$output" = "hits 0" ]
  # jq edits of the render's own spans: each breaks exactly one rule.
  local -a edits=(
    '.[1][1] = .[0][1]'                      # body overlaps title
    '. + [.[5]]'                             # a comment span repeated: overlap
    '.[5][2] = ($len + 1)'                   # past the end
    '.[1][1] = -1'                           # before the start
    '.[1] = [.[1][0], .[1][2], .[1][1]]'     # end before start
    '.[1][1] |= tostring'
    '.[1][1] |= . + 0.5'
    '.[1][1] = true'
    '.[1][2] = null'
    'del(.[2])'                              # no label span
    'del(.[1])'                              # no body span
    '.[5][0] = "label"'                      # a second label span
    '.[0][0] = "nofield"'
    '.[5][0] = "comment:a b"'                # not chars.py's id filter
    '.[5][0] = "comment:"'
    '.[0] |= . + [0]'
    '.[0] = "title"'
    '{}'
    'null'
    '[]'
  )
  for f in "${edits[@]}"; do
    jq -c --argjson len "$len" "$f" "$T/good.json" > "$S"
    run --separate-stderr _chars scan --candidate "$T/st" --spans "$S"
    [ "$status" -eq 3 ] || { echo "edit '$f': rc=$status $output" >&2; return 1; }
    [ -z "$output" ] || { echo "edit '$f': stdout" >&2; return 1; }
  done
  for f in '[' '' '\xff'; do
    # shellcheck disable=SC2059  # the test's own bytes
    printf "$f" > "$S"
    run --separate-stderr _chars scan --candidate "$T/st" --spans "$S"
    [ "$status" -eq 3 ] || { echo "raw '$f': rc=$status" >&2; return 1; }
    [ -z "$output" ]
  done
  run --separate-stderr _chars scan --candidate "$T/st" --spans "$T/missing.json"
  [ "$status" -eq 3 ]
  [ -z "$output" ]
}

@test "cli: escape and mixed" {
  printf '["\\u200f"]' > "$T/allow.json"
  printf 'a\xe2\x80\x8fb\n' > "$T/rlm"
  run --separate-stderr _chars escape "$T/rlm" --allow "$T/allow.json"
  [ "$status" -eq 0 ]
  [ "$output" = "a<U+200F>b" ]
  printf 'p\xd0\xb0ypal\n' > "$T/mixed"
  run --separate-stderr _chars mixed title "$T/mixed"
  [ "$status" -eq 0 ]
  [ "$output" = '[{"field":"title","line":1,"word_scripts":["Cyrillic","Latin"]}]' ]
  run --separate-stderr _chars mixed body "$T/clean"
  [ "$status" -eq 0 ]
  [ "$output" = '[]' ]
}

@test "cli: a table that cannot load is exit 3, and the render's exit 4" {
  local lib="$T/lib"
  cp -r "$PLUGIN_ROOT/scripts/lib" "$lib"
  rm "$lib/chars_table.py"
  printf '{"title":"T","body":"B","state":"open","author":"@a","labels":[],"url":"u","createdAt":""}' > "$T/fields.json"
  printf '{"total":0,"granted":[],"trusted":[],"meta":[]}' > "$T/comments.json"
  run --separate-stderr python3 -I -X utf8 "$lib/chars.py" scan body "$T/clean"
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  run --separate-stderr python3 -I -X utf8 "$lib/staging_render.py" "$T/fields.json" "$T/comments.json" "$T/out" \
    acme/widgets 7 "github:github.com/acme/widgets#7"
  [ "$status" -eq 4 ]
  [ -z "$output" ]
  [ ! -e "$T/out" ]
  [ ! -e "$T/out.mixed.json" ]
  [ ! -e "$T/out.spans.json" ]
  # So is a sow.py that cannot load: the token is its hash.
  cp "$PLUGIN_ROOT/scripts/lib/chars_table.py" "$lib/chars_table.py"
  rm "$lib/sow.py"
  run --separate-stderr python3 -I -X utf8 "$lib/staging_render.py" "$T/fields.json" "$T/comments.json" "$T/out" \
    acme/widgets 7 "github:github.com/acme/widgets#7"
  [ "$status" -eq 4 ]
  [ ! -e "$T/out" ]
}
