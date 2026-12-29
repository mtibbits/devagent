#!/usr/bin/env bats
# #1199 (Task 5): checklist.sh's revision-scope lookups take ONE awk pass in the
# caller's shell (_checklist_scope_into, _checklist_active_into) where each took
# a nested $( … ) and two awk runs, and the four same-directory temp files take
# their parent by parameter expansion. The reference is a verbatim copy of the
# three base functions (4ba6695b), kept here so no git history is needed.
# Since #1290 the lookups are builtins and print nothing on stderr, so the reference's
# awk messages are dropped in the transcript; stdout, rc and file bytes are compared as
# before. checklist_next_actionable no longer goes through these lookups, so the
# transcript runs the same code for it on both sides: tests/checklist-readers.bats is
# what compares its answers with the awk it had.

load 'lib/bats-helpers'

# ---- the reference: base's functions, verbatim (renamed _ref_*) -----------------
_ref_active_start() {
  awk '/^## Revision / { last = NR } END { print last + 0 }' "$1"
}
_ref_scope_start() {
  local file="$1" target="$2" start
  start="$(_ref_active_start "$file")"
  if (( start > 0 )) && awk -v start="$start" -v t="$target" '
      NR > start && match($0, /^- \[.\][ \t]+[0-9]+\./) {
        num = substr($0, RSTART, RLENGTH)
        sub(/^- \[.\][ \t]+/, "", num); sub(/\.$/, "", num)
        if (num == t) { found = 1; exit }
      }
      END { exit (found ? 0 : 1) }
    ' "$file"; then
    printf '%s\n' "$start"
  else
    printf '0\n'
  fi
}
_ref_scope_start_by_name() {
  local file="$1" target="$2" start
  start="$(_ref_active_start "$file")"
  if (( start > 0 )) && awk -v start="$start" -v t="$target" '
      NR > start && match($0, /^- \[.\][ \t]+[0-9]+\.[ \t]+[A-Za-z][A-Za-z0-9_-]*/) {
        seg = substr($0, RSTART, RLENGTH)
        sub(/^- \[.\][ \t]+[0-9]+\.[ \t]+/, "", seg)
        if (seg == t) { found = 1; exit }
      }
      END { exit (found ? 0 : 1) }
    ' "$file"; then
    printf '%s\n' "$start"
  else
    printf '0\n'
  fi
}

setup() {
  setup_tmp_devagent_home
  C="$BATS_TEST_TMPDIR/corpus"
  mkdir -p "$C"
  LIBS="source '$PLUGIN_ROOT/scripts/lib/paths.sh'; source '$PLUGIN_ROOT/scripts/lib/io.sh'; source '$PLUGIN_ROOT/scripts/lib/checklist.sh'; source '$PLUGIN_ROOT/scripts/lib/log.sh'"
  _corpus
}

teardown() {
  chmod -R u+rw "$BATS_TEST_TMPDIR" 2>/dev/null || true
  teardown_tmp_devagent_home
}

# _rows <glyph> <num:name>...: one checklist row per argument
_rows() {
  local g="$1" r
  shift
  for r in "$@"; do printf -- '- [%s] %2d. %s\n' "$g" "${r%%:*}" "${r#*:}"; done
}

# _corpus: the fixtures, in $C; their names in CORPUS (the unreadable one only
# where a permission bit can make a file unreadable)
_corpus() {
  local all=(0:pull 1:research 2:draft 3:spike 4:scope 9:implement 10:quality 15:review 19:mergetoall 24:cleanup)
  local rev=(2:draft 4:scope 9:implement 10:quality 15:review 19:mergetoall 24:cleanup)
  { printf '# Issue-1\n\n## Revision 1\n\n'; _rows x "${all[@]:0:6}"; _rows ' ' "${all[@]:6}"
    printf '\n## Log\n- 2026-01-01 00:00  pull: x\n'; } > "$C/one-block.md"
  { printf '# Issue-1\n\n## Revision 1\n\n'; _rows x "${all[@]}"
    printf '\n## Log\n- 2026-01-01 00:00  pull: x\n\n## Revision 2\n\n'; _rows ' ' "${rev[@]}"; } > "$C/two-blocks.md"
  { printf '# Issue-1\n\n## Revision 1\n\n'; _rows x "${all[@]}"
    printf '\n## Revision 2\n\n'; _rows ' ' 10:quality 15:review; } > "$C/older-only.md"
  { printf '# Issue-1\n\n'; _rows ' ' "${all[@]}"; printf '\n## Log\n'; } > "$C/no-headings.md"
  sed 's/$/\r/' "$C/two-blocks.md" > "$C/crlf.md"
  printf '%s' "$(cat "$C/two-blocks.md")" > "$C/no-final-lf.md"
  { printf '# Issue-1\n\n## Revision 1\n\n'; _rows x "${all[@]}"
    printf '\n## Revisionx 2\n\n'; _rows ' ' 10:quality; } > "$C/revisionx.md"
  { printf '# Issue-1\n\n## Revision 1\n\n'; _rows x "${all[@]}"
    printf '\n## Revision 2\n\n'; _rows ' ' 15:review 16:review 24:cleanup; } > "$C/dup-names.md"
  { printf '# Issue-1\n\n## Revision 1\n\n'; _rows x "${all[@]:0:3}"
    printf -- '- [ ] 10. qu\377ality\n'; printf 'note \377\376\n'; _rows ' ' 15:review 24:cleanup; } > "$C/bad-utf8.md"
  # the invalid byte where base's lookups never read a row (#1199 review): an
  # older revision block, and a file with no heading
  { printf '# Issue-1\n\n## Revision 1\n\n'; _rows x "${all[@]:0:6}"; printf -- '- [x] 10. qu\377ality\n'
    printf '\n## Revision 2\n\n'; _rows ' ' "${rev[@]}"; } > "$C/bad-utf8-older.md"
  { printf '# Issue-1\n\n'; _rows ' ' "${all[@]:0:6}"; printf -- '- [ ] 10. qu\377ality\n'
    _rows ' ' 15:review 24:cleanup; } > "$C/bad-utf8-no-headings.md"
  CORPUS=(one-block two-blocks older-only no-headings crlf no-final-lf revisionx dup-names bad-utf8 bad-utf8-older bad-utf8-no-headings missing)
  printf 'x\n## Revision 1\n- [ ]  0. pull\n' > "$C/unreadable.md"
  chmod 000 "$C/unreadable.md"
  if ! cat "$C/unreadable.md" >/dev/null 2>&1; then CORPUS+=(unreadable); fi
}

NUMS=(0 1 2 3 10 15 16 19 24 99 '')
NAMES=(pull research draft spike quality review cleanup nope '')

@test "scope setter: equals the reference functions on every fixture and target" {
  eval "$LIBS"
  local n f t want_a want legs=0
  for n in "${CORPUS[@]}"; do
    f="$C/$n.md"
    want_a="$(_ref_active_start "$f" 2>/dev/null)" || true
    want_a="${want_a:-0}"   # A4: a failed awk is 0, what the wrapper's callers read
    _checklist_active_into "$f" 2>/dev/null
    [ "$_CL_ACTIVE" = "$want_a" ] || { echo "$n active: $_CL_ACTIVE want $want_a"; false; }
    for t in "${NUMS[@]}"; do
      want="$(_ref_scope_start "$f" "$t" 2>/dev/null)"
      _checklist_scope_into "$f" "$t" num 2>/dev/null
      [ "$_CL_START" = "$want" ] && [ "$_CL_ACTIVE" = "$want_a" ] \
        || { echo "$n num [$t]: start=$_CL_START active=$_CL_ACTIVE want $want/$want_a"; false; }
      legs=$((legs + 1))
    done
    for t in "${NAMES[@]}"; do
      want="$(_ref_scope_start_by_name "$f" "$t" 2>/dev/null)"
      _checklist_scope_into "$f" "$t" name 2>/dev/null
      [ "$_CL_START" = "$want" ] && [ "$_CL_ACTIVE" = "$want_a" ] \
        || { echo "$n name [$t]: start=$_CL_START active=$_CL_ACTIVE want $want/$want_a"; false; }
      legs=$((legs + 1))
    done
    # the printing wrappers keep their output
    [ "$(_checklist_scope_start "$f" 10 2>/dev/null)" = "$(_ref_scope_start "$f" 10 2>/dev/null)" ]
    [ "$(_checklist_scope_start_by_name "$f" review 2>/dev/null)" = "$(_ref_scope_start_by_name "$f" review 2>/dev/null)" ]
    [ "$(_checklist_active_start "$f" 2>/dev/null)" = "$(_ref_active_start "$f" 2>/dev/null)" ]
  done
  [ "$legs" -eq $(( ${#CORPUS[@]} * (${#NUMS[@]} + ${#NAMES[@]}) )) ] && [ "${#CORPUS[@]}" -ge 10 ] || { echo "legs: $legs"; false; }
  # the fixtures reach both outcomes: an active-block start, and 0
  _checklist_scope_into "$C/two-blocks.md" 10 num; [ "$_CL_START" -gt 0 ]
  _checklist_scope_into "$C/older-only.md" 1 num; [ "$_CL_START" -eq 0 ] && [ "$_CL_ACTIVE" -gt 0 ]
}

# _transcript <ref|new>: every reader and writer on every fixture, each in a
# subshell (die exits it), from a fresh copy at one fixed path; one block per
# call: the call, rc, stdout, stderr and the file's bytes after it
_transcript() {
  local mode="$1"
  cat > "$BATS_TEST_TMPDIR/drv.sh" <<EOF
$LIBS
C='$C'
if [ "$mode" = ref ]; then
$(declare -f _ref_active_start _ref_scope_start _ref_scope_start_by_name)
  _checklist_active_start() { _ref_active_start "\$@"; }
  _checklist_scope_start() { _ref_scope_start "\$@"; }
  _checklist_scope_start_by_name() { _ref_scope_start_by_name "\$@"; }
  # The lookups are silent (#1290): the reference's awk messages are dropped.
  _checklist_active_into() { _CL_ACTIVE="\$(_ref_active_start "\$1" 2>/dev/null)"; return 0; }
  _checklist_scope_into() {
    _CL_ACTIVE="\$(_ref_active_start "\$1" 2>/dev/null)"
    if [ "\$3" = name ]; then _CL_START="\$(_ref_scope_start_by_name "\$1" "\$2" 2>/dev/null)"; else _CL_START="\$(_ref_scope_start "\$1" "\$2" 2>/dev/null)"; fi
    return 0
  }
fi
W="$BATS_TEST_TMPDIR/work-\$\$"; mkdir -p "\$W"
call() {
  rm -f "\$W/checklist.md"; [ ! -e "\$C/\$1.md" ] || cp -p "\$C/\$1.md" "\$W/checklist.md"
  local fx="\$1"; shift
  local rc=0
  ( "\$@" ) > "\$W/o" 2> "\$W/e" || rc=\$?
  # gawk under a UTF-8 locale (the Git Bash CI job) warns on a fixture's
  # invalid bytes, citing the awk program's line, which differs from base's
  # programs: every warning is still compared, its program line is not
  printf '== %s %s rc=%s\n' "\$fx" "\$*" "\$rc"; cat "\$W/o"; echo '-- err'
  sed 's/ cmd\. line:[0-9]*:/ cmd. line:N:/' "\$W/e"; echo '-- file'
  [ ! -e "\$W/checklist.md" ] || od -An -c "\$W/checklist.md" 2>&1
}
for fx in $(printf '%s ' "${CORPUS[@]}"); do
  f="\$W/checklist.md"
  call "\$fx" checklist_current_step "\$f"
  call "\$fx" checklist_next_actionable "\$f"
  call "\$fx" checklist_next_actionable "\$f" 10
  for t in 0 10 19 99; do
    call "\$fx" checklist_step_state "\$f" "\$t"; call "\$fx" checklist_step_name "\$f" "\$t"
  done
  for t in pull review cleanup nope; do
    call "\$fx" checklist_step_num_by_name "\$f" "\$t"; call "\$fx" checklist_step_state_by_name "\$f" "\$t"
    call "\$fx" checklist_active_step_state_by_name "\$f" "\$t"
  done
  call "\$fx" checklist_mark "\$f" 10 '~'
  call "\$fx" checklist_mark "\$f" 10 '!' quality
  call "\$fx" checklist_mark "\$f" 0 x
  call "\$fx" checklist_mark "\$f" 24 x cleanup
  call "\$fx" checklist_mark "\$f" 99 x
  call "\$fx" checklist_mark_by_name "\$f" review '!'
  call "\$fx" checklist_mark_by_name "\$f" pull '~'
  call "\$fx" checklist_mark_by_name "\$f" nope x
  call "\$fx" checklist_advance "\$f"
done
EOF
  bash "$BATS_TEST_TMPDIR/drv.sh" 2>&1 | sed "s#$BATS_TEST_TMPDIR/work-[0-9]*#<W>#g"
}

@test "checklist readers and writers: output, rc and file bytes equal the reference path" {
  _transcript ref > "$BATS_TEST_TMPDIR/ref.txt"
  _transcript new > "$BATS_TEST_TMPDIR/new.txt"
  diff "$BATS_TEST_TMPDIR/ref.txt" "$BATS_TEST_TMPDIR/new.txt" | head -40
  cmp -s "$BATS_TEST_TMPDIR/ref.txt" "$BATS_TEST_TMPDIR/new.txt"
  # the transcript covered every call on every fixture, and both outcomes
  [ "$(grep -c '^== ' "$BATS_TEST_TMPDIR/new.txt")" -eq $(( ${#CORPUS[@]} * 32 )) ]
  grep -q '^== two-blocks checklist_mark .* 10 ~ rc=0$' "$BATS_TEST_TMPDIR/new.txt"
  grep -q '^== two-blocks checklist_mark .* 0 x rc=1$' "$BATS_TEST_TMPDIR/new.txt"   # #589 refusal
}

# _mktemp_shim: a mktemp first on PATH that logs its template, then runs the real one
_mktemp_shim() {
  local real
  real="$(command -v mktemp)"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/mktemp.log"\nexec %q "$@"\n' "$BATS_TEST_TMPDIR" "$real" \
    > "$BATS_TEST_TMPDIR/bin/mktemp"
  chmod +x "$BATS_TEST_TMPDIR/bin/mktemp"
}

@test "mktemp parent: same directory for absolute, relative, double-slash and bare-name paths" {
  _mktemp_shim
  local W="$BATS_TEST_TMPDIR/w" form cwd p call legs=0 tpl want got
  mkdir -p "$W/sub"
  W="$(cd "$W" && pwd)"
  # <cwd>|<file path> for the three checklist writers; log_append takes the dir
  for form in "$W|$W/sub/checklist.md" "$W|sub/checklist.md" "$W|$W//sub/checklist.md" \
              "$W|sub//checklist.md" "$W|./sub/checklist.md" "$W/sub|checklist.md"; do
    cwd="${form%%|*}" p="${form#*|}"
    for call in "checklist_mark_line '$p' 5 '~'" "checklist_mark '$p' 10 '~'" \
                "checklist_mark_by_name '$p' quality '!'" "log_append \"\$(dirname '$p')\" quality 'a line'"; do
      cp "$C/one-block.md" "$W/sub/checklist.md"
      : > "$BATS_TEST_TMPDIR/mktemp.log"
      run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" bash -c "cd '$cwd' && $LIBS && $call"
      [ "$status" -eq 0 ] || { echo "[$cwd] $call: rc=$status $output"; false; }
      tpl="$(cat "$BATS_TEST_TMPDIR/mktemp.log")"
      [ -n "$tpl" ] && [ "$(grep -c . "$BATS_TEST_TMPDIR/mktemp.log")" -eq 1 ] || { echo "$call: log=$tpl"; false; }
      want="$(cd "$cwd" && cd "$(dirname "$p")" && pwd)"
      got="$(cd "$cwd" && cd "$(dirname "$tpl")" && pwd)"
      [ "$got" = "$want" ] || { echo "[$cwd] $call: template dir $got, want $want"; false; }
      [ -z "$(find "$W" -name '.tmp.*')" ] || { echo "$call left a temp file"; false; }
      legs=$((legs + 1))
    done
  done
  [ "$legs" -eq 24 ] || { echo "legs: $legs"; false; }
}

@test "mktemp parent: devagent_parent_into names dirname's directory, a trailing slash and a backslash included" {
  eval "$LIBS"
  local p want got d="$BATS_TEST_TMPDIR/pp"
  mkdir -p "$d/a/b"
  cd "$d"
  # a/b\c.md: Git Bash's dirname splits on the backslash (a/b), Linux's does not (a)
  for p in a/b/c.md a/b/ a/b// /x x . / a//b ./a 'a/b\c.md' "$d/a/b/c.md" "$d//a/b/"; do
    devagent_parent_into got "$p"
    want="$(dirname "$p")"
    [ "$(cd "$got" 2>/dev/null && pwd)" = "$(cd "$want" 2>/dev/null && pwd)" ] || { echo "[$p] got=$got want=$want"; false; }
  done
  devagent_parent_into got /x; [ "$got" = / ]
  devagent_parent_into got x; [ "$got" = . ]
}
