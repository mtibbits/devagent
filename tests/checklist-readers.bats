#!/usr/bin/env bats
# bats file_tags=gitbash
# #1290: the checklist, STUCK and question-record readers of scripts/lib answer
# without starting awk or sed, and the SessionStart renderer calls the same ones.
# tests/lib/readers-base.bash holds the awk readers they replaced; the legs here run
# both over the same fixtures, on this host and in this host's awk, and compare
# stdout and rc. On Git Bash that includes the text-mode rule: awk and sed drop the
# one CR before each LF there, so CR CR LF fixtures are the ones that can differ.
#
# Fixtures are written with printf straight to a file: a CR never passes through
# $( … ), which drops or keeps it by host.

REPO="${BATS_TEST_DIRNAME}/.."
. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"
BASE_READERS="${BATS_TEST_DIRNAME}/lib/readers-base.bash"
BASE_COMMIT=9b5e36d1
CREATED=2026-12-08T10:00:00+00:00

setup() {
  T="$(mktemp -d "$BATS_TEST_TMPDIR/r.XXXXXX")"
  mkdir -p "$T/ck" "$T/hd"
}

# ---- fixtures ----------------------------------------------------------------

# _ck <name> <printf format>: a checklist fixture.
# shellcheck disable=SC2059  # the format is the fixture
_ck() { printf -- "$2" > "$T/ck/$1"; }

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

# _driver: $T/driver.sh <repo> <base-readers|-> ck|hd <fixture>…: every reader over
# every fixture, one line per call: <function> TAB <args> TAB <fixture> TAB <rc> TAB
# <stdout, quoted>. Each call runs in a $( … ) of its own under errexit, as the step
# commands call the readers. Stderr is dropped: awk's own messages are not compared.
_driver() {
  cat > "$T/driver.sh" <<'E'
set -uo pipefail
repo="$1" base="$2" kind="$3"; shift 3
. "$repo/scripts/lib/paths.sh"; . "$repo/scripts/lib/io.sh"
. "$repo/scripts/lib/checklist.sh"; . "$repo/scripts/lib/question-actions.sh"
[ "$base" = - ] || . "$base"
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
  local kind="$1" calls="$2" lc n bad=0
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
    LC_ALL=$lc bash "$T/driver.sh" "$REPO" "$BASE_READERS" "$kind" "${fx[@]}" > "$T/base.$lc"
    LC_ALL=$lc bash "$T/driver.sh" "$REPO" - "$kind" "${fx[@]}" > "$T/head.$lc"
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

@test "readers: checklist readers equal the base awk readers on every fixture, CR CR LF included" {
  _ck_fixtures
  _compare ck 69 "${CKS[@]}"
}

@test "readers: STUCK and record headers equal the base awk reader, CR CR LF included" {
  _hd_fixtures
  _compare hd 9 "${HDS[@]}"
}

# ---- where.sh over the base read path --------------------------------------------

# _where_trees: $T/new and $T/old, where.sh and scripts/lib; old's libraries end with
# the base readers, so its where.sh reads as it did before.
_where_trees() {
  local r
  for r in new old; do
    mkdir -p "$T/$r/scripts"
    cp "$REPO/scripts/where.sh" "$T/$r/scripts/"
    cp -R "$REPO/scripts/lib" "$T/$r/scripts/"
  done
  cat "$BASE_READERS" >> "$T/old/scripts/lib/question-actions.sh"
}

# _wx <name>: a fixture home $T/w/<name> with one project (acme), Issue-1 active and
# Issue-2 parked. The caller writes the issues' files under $D and $D2.
_wx() {
  WX="$T/w/$1" D="$T/w/$1/dd/Issue-1" D2="$T/w/$1/dd/Issue-2"
  mkdir -p "$WX/da/state" "$D/questions" "$D2/questions"
  printf '[project.acme]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' "$WX/src" "$WX/dd" > "$WX/da/config.toml"
  printf 'active_issue = "Issue-1"\nissue_dir = "%s"\n\n[parked]\nIssue-2 = true\n' "$D" > "$WX/da/state/acme.toml"
  _ck2 "$D/checklist.md" ''
  _ck2 "$D2/checklist.md" ''
}

# The three writers take what stands before each LF ('' or '\r\r') as $2.
# shellcheck disable=SC2059  # the format carries the line ends
_ck2() { # two revision blocks, the [!] row in the older one
  printf -- "## Revision 1$2\n- [x]  0. pull$2\n- [!]  9. implement$2\n## Revision 2 again $2\n- [x]  4. scope$2\n- [~]  9. implement$2\n- [ ] 10. quality$2\n" > "$1"
}
# shellcheck disable=SC2059
_st() { # a plain STUCK
  printf -- "Step:        9 implement$2\nReason:      it broke $2\nLast good:   8 branch$2\nCreated:     $CREATED$2\n" > "$1"
}
# shellcheck disable=SC2059
_q() { # an open question record or STUCK, numbered $3
  printf -- "Kind:        question$2\nStep:        9 implement$2\nReason:      which one $2\n$2\n## Question$2\n$2\nWhich?$2\n$2\n## How to answer$2\n$2\n/devagent:answer acme Issue-2 $3 a$2\n" > "$1"
}

@test "readers: where.sh equals the base readers' where.sh on a CR CR LF checklist, STUCK, question record and Revision heading" {
  local name v rc lc cc='\r\r' bad=0 n=0
  local -A WIT=(
    [checklist]="Current step: 9 (implement) [~]"
    [stuck]="Reason:      it broke"
    [record]="open question: Issue-2 03 at implement"
    [heading]="step 9 (implement) at line 3, Revision 1"
    [held]="held: Issue-2 question"
    [all]="open question: Issue-2 03 at implement"
  )
  # A STUCK whose Kind line ends CR CR LF is a question only where awk drops a CR.
  case "${OSTYPE:-}" in cygwin*|msys*) WIT[all]="held: Issue-2 question 04 at implement" ;; esac
  _where_trees
  _wx checklist
  _ck2 "$D/checklist.md" "$cc"
  _wx stuck
  _st "$D/STUCK" "$cc"
  _wx record
  _q "$D2/questions/03-implement.md" "$cc" 03
  # Only the Kind line ends in a plain LF, so Linux takes this STUCK as a question too.
  _wx held
  _q "$D2/STUCK.crcr" "$cc" 04
  { printf 'Kind:        question\n'; sed -n '2,$p' "$D2/STUCK.crcr"; } > "$D2/STUCK"
  _wx heading
  _st "$D/STUCK" ''
  printf -- '## Revision 1\r\r\n- [x]  0. pull\n- [!]  9. implement\n## Revision 2 again \r\r\n- [~]  9. implement\n' > "$D/checklist.md"
  _wx all
  _ck2 "$D/checklist.md" "$cc"
  _st "$D/STUCK" "$cc"
  _ck2 "$D2/checklist.md" "$cc"
  _q "$D2/STUCK" "$cc" 04
  _q "$D2/questions/03-implement.md" "$cc" 03
  for lc in C C.UTF-8; do
    for name in checklist stuck record held heading all; do
      for v in old new; do
        rc=0
        DA_HOME="$T/w/$name/da" LC_ALL=$lc bash "$T/$v/scripts/where.sh" acme > "$T/$v.out" 2>/dev/null || rc=$?
        printf 'rc %s\n' "$rc" >> "$T/$v.out"
      done
      n=$((n + 1))
      cmp -s "$T/old.out" "$T/new.out" || {
        echo "$lc $name: where.sh differs from the base readers' (<):" >&2
        diff "$T/old.out" "$T/new.out" >&2
        bad=1
      }
      grep -qF -- "${WIT[$name]}" "$T/old.out" && grep -qx 'rc 0' "$T/old.out" || {
        echo "$lc $name: want rc 0 and '${WIT[$name]}' in:" >&2
        cat "$T/old.out" >&2
        bad=1
      }
    done
  done
  [ "$n" -eq 12 ]
  [ "$bad" -eq 0 ]
}

@test "readers: the frozen base file matches commit 9b5e36d1" {
  git -C "$REPO" cat-file -e "$BASE_COMMIT^{commit}" 2>/dev/null \
    || skip "commit $BASE_COMMIT is not in this clone (a shallow checkout)"
  local -a names
  mapfile -t names < <(sed -n 's/^\([a-z_]*\)() {$/\1/p' "$BASE_READERS")
  [ "${#names[@]}" -eq 21 ]
  git -C "$REPO" show "$BASE_COMMIT:scripts/lib/checklist.sh" > "$T/checklist.sh"
  git -C "$REPO" show "$BASE_COMMIT:scripts/lib/question-actions.sh" > "$T/question-actions.sh"
  # Both sides are printed by the same bash, so its version cannot matter.
  bash -c '. "$1"; shift; declare -f "$@"' _ "$BASE_READERS" "${names[@]}" > "$T/frozen"
  bash -c '. "$1"; . "$2"; shift 2; declare -f "$@"' _ "$T/checklist.sh" "$T/question-actions.sh" "${names[@]}" > "$T/commit"
  [ "$(grep -c '^[a-z_]* () $' "$T/frozen")" -eq 21 ]
  diff "$T/commit" "$T/frozen"
}

# ---- stderr, unreadable files and the text view ------------------------------------

# _lib <command…>: the command in a fresh shell with the libraries, as a step
# command has them (errexit off, so a function's own rc is what `run` sees).
_lib() {
  bash -c 'set -uo pipefail; r="$1"; shift
    . "$r/scripts/lib/paths.sh"; . "$r/scripts/lib/io.sh"
    . "$r/scripts/lib/checklist.sh"; . "$r/scripts/lib/question-actions.sh"
    "$@"' _ "$REPO" "$@"
}

@test "readers: invalid bytes print nothing on stderr" {
  # Before #1290 gawk warned `Invalid multibyte data detected` here in a UTF-8 locale.
  # mawk never did, so this test was born red only where awk is gawk.
  local f="$T/ck/invalid" h="$T/hd/invalid/STUCK" err="$T/err"
  _ck invalid '# T \xff\xfe\n## Revision 1\n- [x]  0. pull \xc3\n- [ ]  2. dr\xffaft\n- [~]  4. scope\n## Revision 2 \xff\n- [ ]  9. impl\xc3\n'
  _hd invalid 'Reason: a\xffb \xc3\nKind: que\xffstion\nStep: 5 impr\xe2ove\n'
  export LC_ALL=C.UTF-8
  : > "$err"
  {
    _lib checklist_find_glyph_line "$f" ' '
    _lib checklist_next_actionable "$f"
    _lib checklist_describe_row "$f" 3
    _lib checklist_step_name "$f" 9
    _lib checklist_step_state_by_name "$f" scope
    _lib checklist_revision_number "$f"
    _lib stuck_kind "${h%/*}"
    _lib stuck_header_value "$h" Step
  } > "$T/out" 2> "$err"
  [ "$(wc -l < "$T/out")" -eq 8 ] || { cat -v "$T/out"; false; }
  [ ! -s "$err" ] || { cat -v "$err"; false; }
}

@test "readers: an unreadable file gives rc 2 and one cannot-read line, and the setters answer 0 silently" {
  # A missing file, so that it runs on Git Bash, where chmod 000 does not hold.
  local f="$T/no/checklist.md" fn
  local want="checklist.sh: cannot read $f"
  for fn in _checklist_active_start checklist_revision_number checklist_next_actionable; do
    run _lib "$fn" "$f"
    [ "$status" -eq 2 ] && [ "$output" = "$want" ] || { echo "$fn: rc $status: $output"; false; }
  done
  run _lib checklist_find_glyph_line "$f" '!'
  [ "$status" -eq 1 ] && [[ "$output" == *"no such file '$f'"* ]] || { echo "rc $status: $output"; false; }
  : > "$T/locked"; chmod 000 "$T/locked"
  if [ ! -r "$T/locked" ]; then
    run _lib checklist_find_glyph_line "$T/locked" '!'
    [ "$status" -eq 2 ] && [ "$output" = "checklist.sh: cannot read $T/locked" ] || { echo "rc $status: $output"; false; }
  fi
  # shellcheck disable=SC2016
  run bash -c 'set -euo pipefail; . "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/checklist.sh"
    _CL_ACTIVE=7 _CL_START=7
    _checklist_active_into "$2"; echo "active $_CL_ACTIVE"
    _CL_ACTIVE=7
    _checklist_scope_into "$2" 4 num; echo "num $_CL_ACTIVE $_CL_START"
    _CL_ACTIVE=7 _CL_START=7
    _checklist_scope_into "$2" scope name; echo "name $_CL_ACTIVE $_CL_START"' _ "$REPO" "$f"
  [ "$status" -eq 0 ] && [ "$output" = $'active 0\nnum 0 0\nname 0 0' ] || { echo "rc $status: $output"; false; }
  for fn in stuck_header_value question_reason; do
    run _lib "$fn" "$f" Kind
    [ "$status" -eq 2 ] && [ -z "$output" ] || { echo "$fn: rc $status: $output"; false; }
  done
}

@test "readers: text mode drops one CR before each LF and none from an unterminated last line" {
  # Git Bash's awk and sed read text this way (Decision 1 of #1290); the flag is set
  # by hand here, so the rule is tested on every host.
  _hd crcr 'Reason: a\r\r\nKind: b\r\r\n'
  _hd open 'Reason: a\nKind: b\r\r'
  _ck heads '## Revision 1 x\r\r\n- [ ]  2. draft\r\r\n## Revision 2 y\r\r'
  # shellcheck disable=SC2016
  _tm() { # <flag> <command…>: its stdout, od-dumped by the caller
    bash -c 'set -uo pipefail; . "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/checklist.sh"
      . "$1/scripts/lib/question-actions.sh"; _LINES_TEXT_MODE="$2"; shift 2; "$@"' _ "$REPO" "$@" > "$T/tm.out"
  }
  _is() { printf -- "$1" > "$T/tm.want"; cmp "$T/tm.want" "$T/tm.out" || { od -c "$T/tm.out"; return 1; }; }
  _tm 0 stuck_header_value "$T/hd/crcr/STUCK" Kind;   _is 'b\r\n'
  _tm 1 stuck_header_value "$T/hd/crcr/STUCK" Kind;   _is 'b\n'
  _tm 1 stuck_header_value "$T/hd/open/STUCK" Reason; _is 'a\n'
  _tm 1 stuck_header_value "$T/hd/open/STUCK" Kind;   _is 'b\r\n'
  _tm 0 checklist_describe_row "$T/ck/heads" 2
  _is 'step 2 (draft) at line 2, Revision 1 x\r (an older block; the active block is Revision 2 y\r)\n'
  _tm 1 checklist_describe_row "$T/ck/heads" 2
  _is 'step 2 (draft) at line 2, Revision 1 x (an older block; the active block is Revision 2 y\r)\n'
  _hd ask 'Kind: question\r\r\nStep: 5 improve\r\r\nReason: r\r\r\n'
  _tm 1 question_report p i "$T/hd/ask" ''
  _is "held: i question - at improve [no row]: $T/hd/ask/STUCK\\n  Reason: r\\n  Answer: (no answer line)\\n"
}

# ---- long files --------------------------------------------------------------------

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

# ---- the question list and the two reports -------------------------------------------

# _rec <file> <printf format>: a question record or STUCK.
# shellcheck disable=SC2059  # the format is the fixture
_rec() { mkdir -p "${1%/*}"; printf -- "$2" > "$1"; }

# _qd_fixtures: issue and capture directories under $T/q, their names in QDS.
_qd_fixtures() {
  local q="$T/q" ans='## How to answer\n\n' cl
  cl='## Revision 1\n- [x]  2. draft\n- [!]  5. improve\n## Revision 2\n- [x]  2. draft\n- [~]  5. improve\n- [ ]  9. implement\n'
  # every state, blocking and not, out of number order
  _rec "$q/states/checklist.md" "$cl"
  _rec "$q/states/questions/12-implement.md" 'Kind: question\nStep:        9 implement\nReason:      r\n\n## Question\n\nq\n'
  _rec "$q/states/questions/03-improve.md" 'Step: 5 improve\nBlocking:    no\n\n## Question\n'
  _rec "$q/states/questions/007-draft.md" 'Step: 2 draft\n\n## Answer\n\nOption:      a\n'
  _rec "$q/states/questions/04-draft.md" 'Step: 2 draft\n\n## Answer\n\nOption:      a\nDone:        2026-12-08\n'
  _rec "$q/states/questions/05-improve.md" 'Step: 5 improve\n\n## Answer\n\nText:\n'
  _rec "$q/states/questions/5-short.md" 'Step: 5 improve\n'
  _rec "$q/states/questions/12345-long.md" 'Step: 5 improve\n'
  _rec "$q/states/questions/notes.md" 'Step: 5 improve\n'
  mkdir "$q/states/questions/06-improve.md"
  # a question STUCK, its number taken by a leftover, and equal numbers
  _rec "$q/held/checklist.md" "$cl"
  _rec "$q/held/STUCK" "Kind:        question\nStep:        5 improve\nReason:      which: one \n\n## Question\n\n/devagent:answer p i 09 z\n\n$ans/devagent:answer p Issue-2 02 a\n"
  _rec "$q/held/questions/02-improve.md" 'Step: 5 improve\n'
  _rec "$q/held/questions/002-draft.md" 'Step: 2 draft\n\n## Answer\n'
  _rec "$q/held/questions/01-draft.md" 'Step: 2 draft\n'
  _rec "$q/held/questions/0002-implement.md" 'Step: 9 implement\n'
  _rec "$q/held/questions/001-improve.md" 'Step: 5 improve\n'
  # an answered STUCK; one with no answer line, no reason and no row; one unreadable
  _rec "$q/answered/checklist.md" "$cl"
  _rec "$q/answered/STUCK" "Kind: question\nStep: 9 implement\nReason: r\n\n$ans/devagent:answer p Issue-2 0010 yes\n\n## Answer\n\nOption:      yes\n"
  _rec "$q/bare/checklist.md" "$cl"
  _rec "$q/bare/STUCK" 'Kind: question\nStep: 7 tighten\n\n## Question\n'
  _rec "$q/bare_done/STUCK" 'Kind: question\nStep: 7 tighten\n\n## Answer\nDone:        x\n'
  # a STUCK that is no question, a dangling one, and a directory of that name
  _rec "$q/stray/STUCK" 'Step: 5 improve\nReason: tests fail\n'
  _rec "$q/stray/questions/01-improve.md" 'Step: 5 improve\n'
  mkdir -p "$q/stuck_dir/STUCK"
  # Step: headers of one word, three words and none; a name taken from the file name
  _rec "$q/steps/questions/01-one.md" 'Step: improve\n'
  _rec "$q/steps/questions/02-three.md" 'Step:\t-\tcrrf \t r3\n'
  _rec "$q/steps/questions/03-none.md" '\nStep: 5 improve\n'
  _rec "$q/steps/questions/04-a b.md" 'Reason: x\n'
  _rec "$q/steps/questions/05-.md" ''
  _rec "$q/capture/STUCK" "Kind: question\nStep: - crrf r3\nReason: r\n\n$ans/devagent:answer p --capture slug 03 a\n"
  # line ends: CR LF, CR CR LF and a last line with no LF
  _rec "$q/crlf/checklist.md" "$cl"
  _rec "$q/crlf/STUCK" 'Kind: question\r\nStep: 5 improve\r\nReason: r \r\n\r\n## How to answer\r\n/devagent:answer p Issue-2 02 a\r\n'
  _rec "$q/crlf/questions/01-draft.md" 'Step: 2 draft\r\nBlocking: no\r\n\r\n## Answer\r\n\r\nOption:      a\r\n'
  _rec "$q/crcr/checklist.md" "$cl"
  _rec "$q/crcr/STUCK" 'Kind: question\nStep: 5 improve\r\r\nReason: r \r\r\n\r\r\n## How to answer\r\r\n/devagent:answer p Issue-2 02 a\r\r\n'
  _rec "$q/crcr/questions/01-draft.md" 'Step: 2 draft\r\r\nBlocking: no\r\r\n\r\r\n## Answer\r\r\n\r\r\nOption:      a\r\r\n'
  _rec "$q/open_end/STUCK" "Kind: question\nStep: 5 improve\nReason: r\n\n$ans/devagent:answer p Issue-2 02 a"
  _rec "$q/open_end/questions/01-draft.md" 'Step: 2 draft\n\n## Answer\nDone:        x'
  _rec "$q/bytes/questions/01-draft.md" 'Reason: \xff\nStep: 2 dr\xc3aft\n'
  # no question at all, and a list that fails
  mkdir -p "$q/empty/questions" "$q/nothing"
  _rec "$q/file/questions" 'x\n'
  QDS=("$q"/*)
  # Symlinks and unreadable files, where the host has them.
  mkdir -p "$q/zz_links/questions" "$q/zz_locked/questions"
  if ln -s nowhere "$q/zz_links/STUCK" 2>/dev/null && [ -L "$q/zz_links/STUCK" ]; then
    ln -s nowhere "$q/zz_links/questions/01-draft.md"
    QDS+=("$q/zz_links")
  fi
  _rec "$q/zz_locked/questions/01-draft.md" 'Step: 2 draft\n'
  chmod 000 "$q/zz_locked/questions/01-draft.md"
  if [ ! -r "$q/zz_locked/questions/01-draft.md" ]; then QDS+=("$q/zz_locked"); fi
  QDS+=("$q/zz_absent")
}

# _qdriver: $T/qdriver.sh <repo> <base-readers|-> <dir>…: the list, the reports and the
# two waits over every directory. Today's list and reports run twice, on their own and
# with a loader given (the renderer's way in), against the same base answer.
_qdriver() {
  cat > "$T/qdriver.sh" <<'E'
set -uo pipefail
repo="$1" base="$2"; shift 2
. "$repo/scripts/lib/paths.sh"; . "$repo/scripts/lib/io.sh"
. "$repo/scripts/lib/checklist.sh"; . "$repo/scripts/lib/question-actions.sh"
[ "$base" = - ] || . "$base"
_unfinished() { question_unfinished_record "$1" "$2" || return 1; printf '%s\n' "<$_QU_STATE> <$_QU_NN> <$_QU_PATH>"; }
_list() {
  if [ "$base" != - ]; then question_list "$1"; return; fi
  _question_list_into "$1" _lines_loader || return 1
  (( ${#_QL_ROWS[@]} == 0 )) || printf '%s\n' "${_QL_ROWS[@]}"
}
_report() {
  if [ "$base" != - ]; then _question_report "$@"; return; fi
  _question_report_into "$@" _lines_loader || return 1
  printf '%s' "$_QR_OUT"
}
_c() { # <label> <fn> <args…>
  local label="$1" out rc
  shift
  out="$(set -e; "$@" 2>/dev/null; printf .)"
  rc=$?
  printf '== %s %s rc=%s\n%s\n' "$label" "${D##*/}" "$rc" "$out"
}
for D in "$@"; do
  _c list question_list "$D"
  _c list-loader _list "$D"
  _c report question_report p Issue-2 "$D" '  '
  _c report-loader _report issue p Issue-2 "$D" '  '
  _c capture question_report_capture p slug "$D" ''
  _c capture-loader _report capture p slug "$D" ''
  _c waits question_capture_waits "$D"
  for s in draft improve implement short; do _c "unfinished-$s" _unfinished "$D" "$s"; done
done
E
}

@test "readers: question_list and both reports equal the base functions" {
  local lc w n
  _qd_fixtures
  _qdriver
  for lc in C C.UTF-8; do
    LC_ALL=$lc bash "$T/qdriver.sh" "$REPO" "$BASE_READERS" "${QDS[@]}" > "$T/q.base"
    LC_ALL=$lc bash "$T/qdriver.sh" "$REPO" - "${QDS[@]}" > "$T/q.head"
    n="$(grep -c '^== ' "$T/q.base")"
    [ "$n" -eq $(( ${#QDS[@]} * 11 )) ] || { echo "$n calls over ${#QDS[@]} directories"; false; }
    cmp -s "$T/q.base" "$T/q.head" || { diff "$T/q.base" "$T/q.head" | sed -n '1,60p'; false; }
  done
  # the fixtures reach every line the reports have
  for w in '  held: Issue-2 question 02 at improve [~]: ' '  held: Issue-2 question - at tighten [no row]: ' \
    '    Reason: which: one' '    Reason: (no reason)' '    Answer: /devagent:answer p Issue-2 02 a' \
    '    Answer: (no answer line)' '    Finish: /devagent:answer p Issue-2 0010 --finish' \
    "    Finish: (no answer line; read the STUCK's ## How to answer section)" \
    '  open question: Issue-2 03 at improve (notify-only): ' '  unfinished answer: Issue-2 007 at draft: ' \
    '  unreadable question: Issue-2 06: ' 'held: capture slug question 03 at crrf: ' \
    'unreadable question: capture slug --: ' '  Finish: /devagent:answer p --capture slug 007 --finish' \
    '<unfinished> <007> ' '== waits nothing rc=1' '== waits file rc=2' '== waits held rc=0' '== list file rc=1'; do
    grep -qF -- "$w" "$T/q.base" || { echo "no fixture gives: $w"; false; }
  done
}

# ---- the renderer -------------------------------------------------------------------

@test "readers: the renderer holds no reader of its own" {
  local src="$REPO/hooks/lib/rehydrate.sh" i pat own fn
  local -a pats=('_checklist_line_re' '- \\\[' '## Revision' '## How to answer' 'QUESTION_ANSWER_RE' '(^|[^A-Za-z ])(Kind|Step|Reason|Blocking):')
  local -a planted=('[[ $l =~ $_checklist_line_re ]]' "re='^- \\[.\\] '" "[[ \$l == '## Revision '* ]]" '[[ $l != "## How to answer" ]]'
    '[[ $l =~ $QUESTION_ANSWER_RE ]]' '[[ $l == "Kind:"* ]]')
  grep -vE '^[[:space:]]*#' "$src" > "$T/code"
  [ "$(wc -l < "$T/code")" -gt 100 ]
  [ "${#pats[@]}" -eq 6 ] && [ "${#planted[@]}" -eq 6 ]
  for i in "${!pats[@]}"; do
    pat="${pats[$i]}"
    printf '%s\n' "${planted[$i]}" | grep -qE -- "$pat" || { echo "pattern does not match its planted line: $pat"; false; }
    ! grep -nE -- "$pat" "$T/code" || { echo "the renderer spells a reader: $pat"; false; }
  done
  # every library function it calls exists, and it calls them
  own="$(grep -oE '^_?[a-z_]+\(\)' "$T/code" | tr -d '()')"
  grep -oE '(^|[^A-Za-z0-9_])_?(lines|checklist|stuck|question)_[a-z_]+' "$T/code" | sed 's/^[^a-z_]//' | sort -u \
    | grep -vxF -- "$own" > "$T/calls"
  [ "$(wc -l < "$T/calls")" -ge 8 ] || { cat "$T/calls"; false; }
  while IFS= read -r fn; do
    # shellcheck disable=SC2016
    bash -c '. "$1/scripts/lib/checklist.sh"; . "$1/scripts/lib/question-actions.sh"; declare -F "$2"' _ "$REPO" "$fn" > /dev/null \
      || { echo "not a library function: $fn"; false; }
  done < "$T/calls"
}
