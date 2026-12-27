#!/usr/bin/env bats
# #1290: _checklist_load's window and prime (scripts/lib/checklist.sh): a long checklist, a
# pipe and a primed file read as the base readers read them. The rest of the comparison is in
# tests/checklist-readers.bats. This file has no gitbash tag: nothing here depends on the
# host, and the window leg runs every fixture twice more, minutes on a Git Bash CI shard.

REPO="${BATS_TEST_DIRNAME}/.."
. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"
. "${BATS_TEST_DIRNAME}/lib/checklist-readers.bash"

# _long <name> <line> <printf format>: a checklist with a first block of three rows,
# log lines, and <format> from line <line> on.
_long() {
  local i
  {
    printf '## Revision 1\n- [x]  2. draft\n- [ ]  4. scope\n- [!]  9. implement\n'
    for ((i = 5; i < $2; i++)); do printf -- '- 2026-12-08 10:00  draft: line %d\n' "$i"; done
    # shellcheck disable=SC2059  # the format is the fixture
    printf -- "$3"
  } > "$T/ck/$1"
}

@test "readers: a file longer than the window reads the same" {
  local k
  _ck_fixtures
  CL_WINDOW=2 _compare ck 69 "${CKS[@]}"
  # The library's own window is 128 lines: what follows starts just before its end, on
  # its last line, on the first line after it and on the next one.
  for k in 127 128 129 130; do
    _long "head_$k" "$k" '## Revision 2\n- [x]  2. draft\n- [~]  4. scope\n- [ ]  9. implement\nend\n'
    _long "row_$k" "$k" '- [~] 99. pull\nend\n'
    _long "bare_$k" "$k" '## Revision 7'
  done
  _long nul 140 'a\000b\n## Revision 2\n- [ ]  4. scope\n'
  _long nul_rows 140 'a\000b\nc\000d\n- [~] 10. quality\nend\n'
  _long plain 400 'end\n'
  # no heading at all, and none before the window's end
  sed 1d "$T/ck/plain" > "$T/ck/headless"
  sed 1d "$T/ck/head_130" > "$T/ck/head_late"
  # shellcheck disable=SC2016
  run bash -c '. "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/checklist.sh"
    _checklist_load "$2/plain"; a=${#_CL_L[@]}; _checklist_load "$2/head_130"; echo "$_CL_WINDOW $a ${#_CL_L[@]}"' _ "$REPO" "$T/ck"
  [ "$output" = "128 128 134" ] || { echo "$output"; false; }
  _compare ck 69 "$T"/ck/head_* "$T"/ck/row_* "$T"/ck/bare_* "$T/ck/nul" "$T/ck/nul_rows" "$T/ck/plain" "$T/ck/headless" "$T/ck/head_late"
}

@test "readers: a pipe longer than the window is read whole" {
  _long pipe 300 '## Revision 2\n- [x]  2. draft\n- [ ]  9. implement\n'
  # shellcheck disable=SC2016
  run bash -c 'set -euo pipefail; . "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/checklist.sh"
    _checklist_active_start <(cat "$2"); checklist_revision_number <(cat "$2"); checklist_next_actionable <(cat "$2")
    stuck_header_value <(printf "Kind: question\n") Kind' _ "$REPO" "$T/ck/pipe"
  [ "$status" -eq 0 ] && [ "$output" = $'300\n2\n9\nquestion' ] || { echo "rc $status: $output"; false; }
}

@test "readers: a primed checklist is never read after a write" {
  _ck prime '## Revision 1\n- [x]  2. draft\n- [ ]  4. scope\n- [ ]  9. implement\n'
  cat > "$T/prime.sh" <<'E'
set -euo pipefail
. "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/checklist.sh"
f="$2"
say() { printf '%s: <%s> <%s>\n' "$1" "$(checklist_next_actionable "$f")" "$(checklist_find_glyph_line "$f" '!')"; }
cp "$f" "$f.keep"
_checklist_prime "$f"
# reused, in a subshell too: the file changes behind it and the answer does not
printf -- '- [!]  7. tighten\n' > "$f"; say primed
_checklist_unprime; say unprimed
for w in "checklist_mark $f 4 !" "checklist_mark_by_name $f scope !" "checklist_mark_line $f 3 !"; do
  cp "$f.keep" "$f"
  _checklist_prime "$f"
  $w
  say "${w%% *}"
done
# another file's load takes the lines over
cp "$f.keep" "$f"
_checklist_prime "$f"
_checklist_active_into "$f.none"
say other
E
  run bash "$T/prime.sh" "$REPO" "$T/ck/prime"
  [ "$status" -eq 0 ] || { echo "rc $status: $output"; false; }
  printf '%s\n' 'primed: <4> <>' 'unprimed: <> <1:7>' 'checklist_mark: <9> <3:4>' \
    'checklist_mark_by_name: <9> <3:4>' 'checklist_mark_line: <9> <3:4>' 'other: <4> <>' > "$T/want"
  diff "$T/want" <(printf '%s\n' "$output")
}
