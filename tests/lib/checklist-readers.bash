# tests/lib/checklist-readers.bash — #1290: the checklist and STUCK fixtures, and the
# comparison of today's readers with the frozen base ones (tests/lib/readers-base.bash),
# shared by tests/checklist-readers.bats and tests/checklist-readers-window.bats.
# The sourcing file sets REPO first.
#
# Fixtures are written with printf straight to a file: a CR never passes through
# $( … ), which drops or keeps it by host.
# shellcheck shell=bash

BASE_READERS="${BATS_TEST_DIRNAME}/lib/readers-base.bash"

setup() {
  T="$(mktemp -d "$BATS_TEST_TMPDIR/r.XXXXXX")"
  mkdir -p "$T/ck" "$T/hd"
}

# ---- fixtures ----------------------------------------------------------------

# _ck <name> <printf format>: a checklist fixture.
# shellcheck disable=SC2059  # the format is the fixture
_ck() { printf -- "$2" > "$T/ck/$1"; }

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

_ck_fixtures() {
  _ck one_block '# T\n\n## Revision 1\n\n- [x]  0. pull\n- [ ]  2. draft\n- [P]  4. scope\n\n## Log\n'
  _ck two_blocks '# T\n\n## Revision 1\n\n- [x]  0. pull\n- [x]  2. draft\n- [-]  3. spike\n- [x]  4. scope\n- [!]  9. implement\n- [ ] 10. quality\n\n## Log\n\n- 2026-12-08 10:00  draft: x\n\n## Revision 2 (after review)\n\n- [x]  2. draft\n- [~]  4. scope\n- [ ]  9. implement\n- [?] 10. quality\n- [ ] 11. document\n'
  _ck older_only '## Revision 1\n- [x]  0. pull\n- [!]  9. implement\n## Revision 2\n- [x]  2. draft\n- [ ]  4. scope\n'
  _ck all_done '## Revision 1\n- [x]  0. pull\n- [-]  2. draft\n- [x]  4. scope\n'
  _ck no_heading '# T\n- [x]  0. pull\n- [~]  2. draft\n- [ ]  4. scope\n- [ ]  9. implement\n'
  _ck no_rows '# T\n\n## Revision 1\n\ntext\n'
  _ck empty ''
  _ck no_final_lf '## Revision 1\n- [x]  2. draft\n- [ ]  4. scope'
  _ck head_no_final_lf '- [x]  2. draft\n- [ ]  4. scope\n## Revision 2'
  _ck tab '## Revision 1\n- [x]\t0.\tpull\n- [ ]\t2.\tdraft\n- [ ] \t 4. \tscope\n'
  _ck vt '## Revision 1\n- [x]\v0.\vpull\n- [ ]\v2.\vdraft\n- [ ]  4. scope\n'
  _ck zeros '## Revision 1\n- [x]  2. draft\n- [~] 09. implement\n- [ ] 010. quality\n- [ ]  9. again\n- [ ] 10. later\n'
  _ck glyphs '## Revision 1\n- [x]  0. pull\n- [-]  2. draft\n- [!]  4. scope\n- [?]  5. improve\n- [P]  6. prune\n- [~]  7. tighten\n- [ ]  9. implement\n- [.] 10. quality\n- [\\] 11. document\n'
  _ck bang_twice '## Revision 1\n- [!]  2. draft\n- [!]  4. scope\n## Revision 2\n- [x]  2. draft\n- [!]  4. scope\n- [ ]  9. implement\n'
  _ck noname '## Revision 1\n- [x]  0. pull\n- [~]  2. draft\n- [ ]  4.\n- [ ]  9. 9lives\n- [ ] 10. a_b-C9 tail\n'
  _ck invalid_bytes '# T \xff\xfe\n## Revision 1\n- [x]  0. pull \xc3\n- [ ]  2. dr\xffaft\n- [~]  4. scope \xe2\x82\n- [ ]  9. implement\n\x80\xc3(\n'
  _ck crlf '## Revision 1\r\n- [x]  2. draft\r\n- [!]  4. scope\r\n## Revision 2 x \r\n- [ ]  2. draft\r\n- [ ]  9. implement\r\n'
  _ck crcrlf '## Revision 1\r\r\n- [x]  2. draft\r\r\n- [!]  4. scope\r\r\n## Revision 2 x \r\r\n- [ ]  2. draft\r\r\n- [ ]  9. implement\r\r\n'
  _ck crcr_no_lf '## Revision 1\n- [ ]  2. draft\n- [!]  4. scope\n## Revision 2\r\r'
  _ck head_tab '## Revision a\tb\n- [ ]  2. draft\n- [!]  4. scope\n## Revision 2\tc \t\n- [ ]  9. implement\n'
  _ck head_tab_one '## Revision a\tb\n- [ ]  2. draft\n- [!]  4. scope\n'
  _ck headx '## Revisionx\n- [ ]  2. draft\n## Revision\n- [ ]  4. scope\n ## Revision 7\n'
  _ck head_abc '## Revision abc\n- [ ]  2. draft\n## Revision 3b\n## Revision  4\n- [ ]  4. scope\n'
  _ck head_010 '## Revision 010\n- [ ]  2. draft\n'
  _ck head_0 '## Revision 0\n- [ ]  2. draft\n'
  _ck head_first '## Revision 5'
  _ck above_head '- [!]  2. draft\n- [ ]  4. scope\n## Revision 2\n- [ ]  9. implement\n'
  # Longer than the 128-line window: one keeps a block below it, one has only log there.
  _long long_late 200 '## Revision 2\n- [x]  2. draft\n- [~]  4. scope\n- [ ]  9. implement\n'
  _long long_log 200 'end\n'
  CKS=("$T"/ck/*)
  # A glyph outside ASCII, or a byte that is no character: mawk matches bytes, so
  # under a UTF-8 locale it is compared only where awk counts characters.
  _ck zz_glyph '## Revision 1\n- [x]  2. draft\n- [\xc3\xa9]  4. scope\n- [\xff]  9. implement\n- [ ] 10. quality\n'
  mkdir "$T/ck/zz_dir"
  CKS+=("$T/ck/zz_missing")
  _ck zz_unreadable '## Revision 1\n- [ ]  2. draft\n'
  chmod 000 "$T/ck/zz_unreadable"
  if [ ! -r "$T/ck/zz_unreadable" ]; then
    CKS+=("$T/ck/zz_unreadable")
  else
    echo "# unreadable file: not compared (chmod 000 does not hold here)" >&3
  fi
  # awk's answer to a directory differs by awk: gawk reads it as empty (rc 0).
  if awk 'END { }' "$T/ck/zz_dir" 2>/dev/null; then
    CKS+=("$T/ck/zz_dir")
  else
    echo "# directory: not compared (this awk refuses one)" >&3
  fi
}

# _hd <name> <printf format>: a directory holding a STUCK.
# shellcheck disable=SC2059  # the format is the fixture
_hd() { mkdir -p "$T/hd/$1"; printf -- "$2" > "$T/hd/$1/STUCK"; }

_hd_fixtures() {
  _hd plain 'Step:        9 implement\nReason:      tests fail\nLast good:   8 branch\nCreated:     x\n'
  _hd question 'Kind:        question\nStep:        5 improve\nReason:      a: b\nBlocking:    no\n\n## Question\n\nKind: other\n'
  _hd empty_then_real 'Kind:\nKind:   \t \nKind:  watchdog \nKind: question\nStep: \nStep: 5 improve\n'
  _hd blank_stop 'Step: 5 improve\n\nKind: question\nReason: late\n'
  _hd tab_stop 'Step: 5 improve\n \t \nKind: question\nReason: late\n'
  _hd head_stop 'Reason: early\n## Question\nKind: question\nStep: 5 improve\n'
  _hd headish 'Reason: early\n##Question\n### x\nKind: question\nStep: 5 improve\n'
  _hd one_word 'Kind: question\nStep: improve\n'
  _hd three_words 'Kind: question\nStep: - crrf r3\n'
  _hd tabs '\tKind: no\nKind:\tquestion\t\nStep:\t5\timprove\t\n'
  _hd prefix 'Kindly: no\nKind : no\nkind: no\nKind:question\nStepper: 1 x\nStep:5 improve\n'
  _hd crlf 'Kind:        question\r\nStep:        5 improve\r\nReason:  r \r\nBlocking:    no\r\n\r\nKind: late\r\n'
  _hd crcrlf 'Kind:        question\r\r\nStep:        5 improve\r\r\nReason:  r \r\r\nBlocking:    no\r\r\n\r\r\nKind: late\r\r\n'
  _hd crcr_blank 'Step: 5 improve\r\r\n\r\r\nKind: question\r\r\n'
  _hd crcr_no_lf 'Step: 5 improve\nKind: question\r\r'
  _hd no_final_lf 'Step: 5 improve\nKind: question'
  _hd invalid_bytes 'Reason: a\xffb \xc3\nKind: question\nStep: 5 impr\xe2ove\n'
  _hd empty ''
  mkdir -p "$T/hd/absent"
  HDS=("$T"/hd/*)
  mkdir -p "$T/hd/zz_dir/STUCK"
  if awk 'END { }' "$T/hd/zz_dir/STUCK" 2>/dev/null; then HDS+=("$T/hd/zz_dir"); fi
}

# ---- the comparison ------------------------------------------------------------

# _frozen: the lines of both drivers that put the base readers in force when <base> is
# not `-`. They stop the driver (rc 3) when the file does not load or today's readers
# are still there, else a comparison would pass today's readers against themselves.
_frozen() {
  cat <<'E'
if [ "$base" != - ]; then
  . "$base" || exit 3
  [[ "$(declare -f checklist_next_actionable)" == *awk* && "$(declare -f _question_report)" != *_question_report_into* ]] \
    || { echo "the base readers are not in force" >&2; exit 3; }
fi
E
}

# _driver: $T/driver.sh <repo> <base-readers|-> ck|hd <fixture>…: every reader over
# every fixture, one line per call: <function> TAB <args> TAB <fixture> TAB <rc> TAB
# <stdout, quoted>. Each call runs in a $( … ) of its own under errexit, as the step
# commands call the readers. Stderr is dropped: awk's own messages are not compared.
_driver() {
  {
    cat <<'E'
set -uo pipefail
repo="$1" base="$2" kind="$3"; shift 3
. "$repo/scripts/lib/paths.sh"; . "$repo/scripts/lib/io.sh"
. "$repo/scripts/lib/checklist.sh"; . "$repo/scripts/lib/question-actions.sh"
E
    _frozen
    cat <<'E'
[ -z "${CL_WINDOW:-}" ] || _CL_WINDOW="$CL_WINDOW"
_active() { _checklist_active_into "$1"; printf '%s\n' "$_CL_ACTIVE"; }
_scope() { _checklist_scope_into "$1" "$2" "$3"; printf '%s %s\n' "$_CL_ACTIVE" "$_CL_START"; }
_c() { # <label> <fn> [<args after the file>…]
  local label="$1" fn="$2" out rc
  shift 2
  out="$(set -e; "$fn" "$FX" "$@" 2>/dev/null)"
  rc=$?
  # A file that cannot be read as lines: these two passed on the rc of their sed (2, or
  # 4 for a directory) under errexit and gave 1 without it. No caller tells the
  # non-zero codes apart, so here, and only here, any failure equals any other.
  case "$rc:$label:${FX##*/}" in
    0:*) ;;
    *:checklist_describe_row:zz_missing | *:checklist_describe_row:zz_unreadable | *:checklist_describe_row:zz_dir \
      | *:checklist_step_name_at_line:zz_missing | *:checklist_step_name_at_line:zz_unreadable | *:checklist_step_name_at_line:zz_dir)
      rc=failed ;;
  esac
  printf '%s\t%s\t%s\t%s\t<%q>\n' "$label" "$*" "${FX##*/}" "$rc" "$out"
}
for FX in "$@"; do
  if [ "$kind" = ck ]; then
    _c _checklist_active_start _checklist_active_start
    _c _checklist_active_into _active
    _c checklist_revision_number checklist_revision_number
    for n in 2 4 9 09 99; do _c _checklist_scope_into _scope "$n" num; done
    for n in draft scope pull nosuch; do
      _c _checklist_scope_into _scope "$n" name
      _c checklist_step_num_by_name checklist_step_num_by_name "$n"
      _c checklist_step_state_by_name checklist_step_state_by_name "$n"
      _c checklist_active_step_state_by_name checklist_active_step_state_by_name "$n"
    done
    _c checklist_current_step checklist_current_step
    for n in 0 4 9 09 10 99; do
      _c checklist_step_state checklist_step_state "$n"
      _c checklist_step_name checklist_step_name "$n"
    done
    for g in ' ' x '!' '~' '?' P .; do _c checklist_find_glyph_line checklist_find_glyph_line "$g"; done
    for n in 0 1 3 4 5 09 010 9999; do
      _c checklist_step_name_at_line checklist_step_name_at_line "$n"
      _c checklist_describe_row checklist_describe_row "$n"
    done
    _c checklist_next_actionable checklist_next_actionable
    for n in 0 2 4 04 9 10 99 abc; do _c checklist_next_actionable checklist_next_actionable "$n"; done
  else
    _c stuck_kind stuck_kind
    FX="$FX/STUCK"
    for n in Kind Step Reason Blocking Nosuch; do _c stuck_header_value stuck_header_value "$n"; done
    _c question_reason question_reason
    _c question_step_row question_step_row
    _c question_step question_step
  fi
done
E
  } > "$T/driver.sh"
}

# _hit_and_miss <results>: every reader answered something on one fixture and nothing
# on another. A miss is a non-zero rc, no output, 0, `0 0`, a kind of none, or
# revision 1 (the answer for a file with no heading).
_hit_and_miss() {
  awk -F'\t' '
    { v = $5; gsub(/[<>\\]/, "", v)
      if ($4 != 0 || v == "" || v == "\047\047" || v == "0" || v == "0 0" || v == "none" \
          || ($1 == "checklist_revision_number" && v == "1")) miss[$1] = 1
      else hit[$1] = 1
      seen[$1] = 1 }
    END {
      for (f in seen) {
        if (!(f in hit)) { print f ": no fixture gives an answer"; r = 1 }
        if (!(f in miss)) { print f ": no fixture gives none"; r = 1 }
      }
      exit r
    }' "$1"
}

# _compare ck|hd <calls per fixture> <fixture>…: today's readers against the base
# ones, one locale at a time.
_compare() {
  local kind="$1" calls="$2" lc n pid bad=0
  shift 2
  local -a fx
  _driver
  for lc in C C.UTF-8; do
    fx=("$@")
    if [ "$kind" = ck ]; then
      if [ "$lc" = C ] || [ "$(printf '\303\251' | LC_ALL=$lc awk '{ print length($0) }')" = 1 ]; then
        fx+=("$T/ck/zz_glyph")
      else
        echo "# $lc: the non-ASCII glyph fixture is not compared (this awk matches bytes)" >&3
      fi
    fi
    # bash 5.1's `read` takes the LF after a cut-off UTF-8 character as part of it, so the
    # base readers lose the next line there. Today's answers are pinned in a test of their own.
    if [ "$kind" = ck ] \
      && [ "$(printf 'a\303\nb\n' | LC_ALL=$lc bash -c 'IFS= read -r _; IFS= read -r x; echo "$x"')" != b ]; then
      for n in "${!fx[@]}"; do [ "${fx[n]}" != "$T/ck/invalid_bytes" ] || unset "fx[n]"; done
      echo "# $lc: the invalid-bytes fixture is not compared (this bash's read loses a line)" >&3
    fi
    LC_ALL=$lc bash "$T/driver.sh" "$REPO" "$BASE_READERS" "$kind" "${fx[@]}" > "$T/base.$lc" &
    pid=$!
    LC_ALL=$lc bash "$T/driver.sh" "$REPO" - "$kind" "${fx[@]}" > "$T/head.$lc" || { echo "$lc: the driver failed" >&2; bad=1; }
    wait "$pid" || { echo "$lc: the base driver failed (rc $?)" >&2; bad=1; }
    n="$(($(wc -l < "$T/base.$lc")))"
    echo "# $lc: $n calls compared over ${#fx[@]} fixtures" >&3
    [ "$n" -eq $(( ${#fx[@]} * calls )) ] || { echo "$lc: $n calls, want ${#fx[@]} x $calls" >&2; bad=1; }
    cmp -s "$T/base.$lc" "$T/head.$lc" || {
      echo "$lc: the readers differ from the base ones (<):" >&2
      diff "$T/base.$lc" "$T/head.$lc" | sed -n '1,40p' >&2
      bad=1
    }
    _hit_and_miss "$T/base.$lc" >&2 || bad=1
  done
  [ "$bad" -eq 0 ]
}
