#!/usr/bin/env bats
# #968: scripts/capture/stamp-review.sh writes the `Reviewed-sha256:` line that
# ties a capture's redteam.md to the draft it reviewed. The hash, the record
# reader and the final check are the leak gate's own.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/post-gate-fixture'

SLUG=2026-12-24-an-idea

setup() {
  pg_setup
  export DEVAGENT_DEVDOC_DIR="$BATS_TEST_TMPDIR/devDoc/alpha"
  STAMP="$PLUGIN_ROOT/scripts/capture/stamp-review.sh"
  CAP="$DEVAGENT_DEVDOC_DIR/Captures/$SLUG"
  mkdir -p "$CAP"
  printf '%s\n' '# An idea' '' 'Parent epic: 2026-12-24-an-epic' '' '## Motivation' 'Because.' > "$CAP/draft.md"
}

# _record [<blocking-heading>…]: a review record with these headings (default one
# `### Blocking (0)`) and no hash line.
_record() {
  [ "$#" -gt 0 ] || set -- '### Blocking (0)'
  { printf '%s\n' "# Red-team — $SLUG" '' 'Run: 2026-12-24 10:00' ''
    printf '%s\n\n' "$@"
    printf '%s\n' '### Recommended (0)' '' '### Nits (0)' '' 'Verdict: ship'; } > "$CAP/redteam.md"
}
_begin() { run --separate-stderr bash "$STAMP" --begin "${1:-$SLUG}"; }
_end() { run --separate-stderr bash "$STAMP" --end "${1:-$SLUG}"; }
_ok() { [ "$status" -eq 0 ] || { echo "rc=$status; stderr: $stderr" >&2; return 1; }; }
# _refused: exit 3, a reason on stderr, and redteam.md as it was in $BATS_TEST_TMPDIR/before.
_refused() {
  [ "$status" -eq 3 ] || { echo "rc=$status, want 3; stderr: $stderr" >&2; return 1; }
  [[ "$stderr" == "stamp-review.sh: "* ]] || { echo "stderr: $stderr" >&2; return 1; }
  cmp "$BATS_TEST_TMPDIR/before" "$CAP/redteam.md"
  # no temp file is left beside the record.
  [ -z "$(find "$CAP" -name '*redteam.md.*')" ]
}
_gate() { pg_run "$PG" check review --project alpha --capture "$SLUG" --file "$CAP/draft.md" --record "$CAP/redteam.md" --draft; }

@test "stamp-review: begin then end writes one line equal to hash --draft" {
  _begin; _ok
  [ "$(head -n 1 "$CAP/.review-hash")" = "$("$PG" hash --draft "$CAP/draft.md")" ]
  _record
  _end; _ok
  [ "$(grep '^Reviewed-sha256:' "$CAP/redteam.md")" = "Reviewed-sha256: $("$PG" hash --draft "$CAP/draft.md")" ]
  # the rest of the record is as the review wrote it, and the hash is used once.
  grep -qxF 'Verdict: ship' "$CAP/redteam.md"
  grep -qxF 'Run: 2026-12-24 10:00' "$CAP/redteam.md"
  [ ! -e "$CAP/.review-hash" ]
}

@test "stamp-review: end replaces an existing line" {
  _begin; _ok
  _record
  printf 'Reviewed-sha256: %064d\nReviewed-sha256: %064d\r\n' 7 8 >> "$CAP/redteam.md"
  _end; _ok
  [ "$(grep -c '^Reviewed-sha256:' "$CAP/redteam.md")" -eq 1 ]
  _gate
  pg_passes review
}

@test "stamp-review: end refuses a review line that only starts like the hash line" {
  _begin; _ok
  _record
  echo 'Reviewed-sha256: is the line that stamp-review.sh writes.' >> "$CAP/redteam.md"
  cp "$CAP/redteam.md" "$BATS_TEST_TMPDIR/before"
  _end
  _refused
  [[ "$stderr" == *'a line of the review starts `Reviewed-sha256:`'* ]]
  # reworded, the same review is stamped.
  sed -i 's/^Reviewed-sha256: is/The hash line is/' "$CAP/redteam.md"
  _end; _ok
  grep -qxF 'The hash line is the line that stamp-review.sh writes.' "$CAP/redteam.md"
  _gate
  pg_passes review
}

@test "stamp-review: a drive-letter path is converted with cygpath" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '%s\n' '#!/usr/bin/env bash' '[ "$1 $2" = "-u --" ] || exit 1' "echo '$CAP/draft.md'" > "$BATS_TEST_TMPDIR/bin/cygpath"
  chmod +x "$BATS_TEST_TMPDIR/bin/cygpath"
  unset DEVAGENT_DEVDOC_DIR
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" _begin 'C:\devDoc\alpha\Captures\an-idea\draft.md'; _ok
  [ -f "$CAP/.review-hash" ]
}

@test "stamp-review: end refuses when the draft changed after begin" {
  _begin; _ok
  _record
  echo 'One more line.' >> "$CAP/draft.md"
  cp "$CAP/redteam.md" "$BATS_TEST_TMPDIR/before"
  _end
  _refused
  [[ "$stderr" == *"changed"* ]]
}

@test "stamp-review: end refuses a record that was not written again since begin" {
  # a stamped capture whose draft changed: its old record reviews another text.
  _begin; _ok
  _record
  _end; _ok
  echo 'One more line.' >> "$CAP/draft.md"
  _gate
  pg_holds review review-stale
  cp "$CAP/redteam.md" "$BATS_TEST_TMPDIR/before"
  _begin; _ok
  _end
  _refused
  [[ "$stderr" == *"not written again since --begin"* ]]
  _gate
  pg_holds review review-stale
  # a record written by a new review is stamped.
  _record
  echo 'A second look.' >> "$CAP/redteam.md"
  _end; _ok
  _gate
  pg_passes review
}

@test "stamp-review: end without begin, and a second end, refuse" {
  _record
  cp "$CAP/redteam.md" "$BATS_TEST_TMPDIR/before"
  _end
  _refused
  [[ "$stderr" == *"--begin"* ]]
  rm "$CAP/redteam.md"
  _begin; _ok
  _record
  _end; _ok
  cp "$CAP/redteam.md" "$BATS_TEST_TMPDIR/before"
  _end
  _refused
  [[ "$stderr" == *"--begin"* ]]
}

@test "stamp-review: no redteam.md refuses" {
  _begin; _ok
  _end
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"redteam.md"* ]]
  [ ! -e "$CAP/redteam.md" ]
}

@test "stamp-review: no draft refuses" {
  rm "$CAP/draft.md"
  _begin
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"draft.md"* ]]
  [ ! -e "$CAP/.review-hash" ]
}

@test "stamp-review: usage and a bad slug exit 2" {
  local row
  _usage2() {
    run --separate-stderr bash "$STAMP" "$@"
    [ "$status" -eq 2 ] || { echo "rc=$status for: $*" >&2; return 1; }
    [ -z "$output" ]
  }
  _usage2
  _usage2 --begin
  _usage2 --begin ""
  _usage2 --begin "$SLUG" extra
  _usage2 --bogus "$SLUG"
  _usage2 "$SLUG"
  for row in ../escape .hidden a/b; do _usage2 --begin "$row"; done
  # control: the same call with a good slug works.
  _begin; _ok
}

@test "stamp-review: end refuses a record the gate cannot read" {
  local row
  for row in '**Summary:** Blocking (0) / Recommended (0) / Nits (0)' '### Blocking (addressed)' two; do
    _begin; _ok
    if [ "$row" = two ]; then _record '### Blocking (0)' '### Blocking (0)'; else _record "$row"; fi
    cp "$CAP/redteam.md" "$BATS_TEST_TMPDIR/before"
    _end
    # a bare call: in a `||` list the helper's own assertions could not fail.
    echo "row: $row"
    _refused
    [[ "$stderr" == *'exactly one `### Blocking (N)` heading'* ]]
  done
}

@test "stamp-review: an absolute draft path needs no DEVAGENT_DEVDOC_DIR" {
  unset DEVAGENT_DEVDOC_DIR
  _begin "$CAP/draft.md"; _ok
  _record
  _end "$CAP/draft.md"; _ok
  _gate
  pg_passes review
  # control: a slug does need it.
  _begin
  [ "$status" -eq 2 ]
  [[ "$stderr" == *DEVAGENT_DEVDOC_DIR* ]]
}

@test "stamp-review: a path of another shape is usage" {
  local row
  cp "$CAP/draft.md" "$BATS_TEST_TMPDIR/draft.md"
  for row in "$CAP" "$CAP/redteam.md" "$BATS_TEST_TMPDIR/draft.md" "$CAP/children/draft.md" /Captures/draft.md; do
    _begin "$row"
    [ "$status" -eq 2 ] || { echo "$row: rc=$status" >&2; false; }
  done
}

@test "stamp-review: a record in the skill's full shape passes" {
  _begin; _ok
  cat > "$CAP/redteam.md" <<EOF
# Red-team — $SLUG

Run: 2026-12-24 10:00

## Review tier: Full

| # | Dimension | Score | Justification |
|---|-----------|-------|---------------|
| 1 | Clarity | :green_circle: | Clean |

**Summary:** Blocking (0) / Recommended (1) / Nits (0)
**Scorecard caption:** 15 dimensions Clean, 0 N/A

### Blocking (0)

### Recommended (1)
- Say which file.

### Nits (0)

## Required Changes (Blocking)

None.

Verdict: ship
EOF
  _end; _ok
  _gate
  pg_passes review
}

@test "stamp-review: the stamped record passes the real gate" {
  _begin; _ok
  _record
  # not yet stamped: the gate holds.
  _gate
  pg_holds review review-missing
  _end; _ok
  _gate
  pg_passes review
  # crrf appends the epic's URL after the review; the record still stands.
  sed -i 's|^Parent epic: .*|& (https://github.com/acme/widgets/issues/9)|' "$CAP/draft.md"
  grep -qF 'issues/9)' "$CAP/draft.md"
  _gate
  pg_passes review
  echo 'Another edit.' >> "$CAP/draft.md"
  _gate
  pg_holds review review-stale
}
