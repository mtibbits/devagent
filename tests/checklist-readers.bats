#!/usr/bin/env bats
# bats file_tags=gitbash
# #1290: the checklist, STUCK and question-record readers of scripts/lib answer
# without starting awk or sed, and the SessionStart renderer calls the same ones.
# tests/lib/readers-base.bash holds the awk readers they replaced; the legs here run
# both over the same fixtures, on this host and in this host's awk, and compare
# stdout and rc. On Git Bash that includes the text-mode rule: awk and sed drop the
# one CR before each LF there, so CR CR LF fixtures are the ones that can differ.
#
# The fixtures and the comparison are tests/lib/checklist-readers.bash's. The other legs on
# long files are in tests/checklist-readers-window.bats, which Git Bash's CI job does not run.

REPO="${BATS_TEST_DIRNAME}/.."
. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"
. "${BATS_TEST_DIRNAME}/lib/checklist-readers.bash"
BASE_COMMIT=9b5e36d1
CREATED=2026-12-08T10:00:00+00:00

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
  # A STUCK whose Kind line ends CR CR LF is a question only where awk drops a CR. Its
  # answer line is read by bash, which keeps the second CR, so it has no number.
  case "${OSTYPE:-}" in cygwin*|msys*) WIT[all]="held: Issue-2 question - at implement" ;; esac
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
        diff "$T/old.out" "$T/new.out" >&2 || true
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
  [ "${#names[@]}" -eq 22 ]
  git -C "$REPO" show "$BASE_COMMIT:scripts/lib/checklist.sh" > "$T/checklist.sh"
  git -C "$REPO" show "$BASE_COMMIT:scripts/lib/question-actions.sh" > "$T/question-actions.sh"
  # Both sides are printed by the same bash, so its version cannot matter.
  bash -c '. "$1"; shift; declare -f "$@"' _ "$BASE_READERS" "${names[@]}" > "$T/frozen"
  bash -c '. "$1"; . "$2"; shift 2; declare -f "$@"' _ "$T/checklist.sh" "$T/question-actions.sh" "${names[@]}" > "$T/commit"
  [ "$(grep -c '^[a-z_]* () $' "$T/frozen")" -eq 22 ]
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

@test "readers: a locale that is not installed gives no warning for each load" {
  # bash warns whenever a function that set LC_ALL locally returns to such a value. The
  # shell's own warning at its start names no library.
  local f="$T/ck/loc"
  _ck loc '## Revision 1\n- [x]  2. draft\n- [ ]  4. scope\n'
  # shellcheck disable=SC2016
  LC_ALL=xx_YY.UTF-8 bash -c '. "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/checklist.sh"
    _checklist_active_into "$2"; _checklist_scope_into "$2" 4 num; checklist_next_actionable "$2"
    _checklist_prime "$2"; checklist_revision_number "$2"' _ "$REPO" "$f" > "$T/out" 2> "$T/err"
  [ "$(tr '\n' ' ' < "$T/out")" = "4 1 " ] || { cat "$T/out"; false; }
  _rec "$T/q/loc/questions/01-draft.md" 'Step: 2 draft\n'
  LC_ALL=xx_YY.UTF-8 _lib question_list "$T/q/loc" > "$T/out" 2>> "$T/err"
  grep -q '^open' "$T/out"
  run grep -E '(checklist|question-actions)\.sh' "$T/err"
  [ "$status" -eq 1 ] || { echo "rc $status: $output"; false; }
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
  # The last heading has no LF, so text mode keeps both its CRs: the reader drops one and
  # the $( … ) it came through at base the other.
  _is 'step 2 (draft) at line 2, Revision 1 x (an older block; the active block is Revision 2 y)\n'
  _hd ask 'Kind: question\r\r\nStep: 5 improve\r\r\nReason: r\r\r\n'
  _tm 1 question_report p i "$T/hd/ask" ''
  _is "held: i question - at improve [no row]: $T/hd/ask/STUCK\\n  Reason: r\\n  Answer: (no answer line)\\n"
}

@test "readers: no array is stripped of CRs with a literal CR pattern" {
  # Git Bash's bash reads the inside of `x=( … )` twice and drops the CR, so the pattern is
  # empty there and strips nothing. Every other host strips, so only this sees it there.
  local re="=\(.*\\$'[^']*\\\\r"
  run grep -nE "$re" "$REPO/scripts/lib/checklist.sh" "$REPO/scripts/lib/question-actions.sh" "$REPO/hooks/lib/rehydrate.sh"
  [ "$status" -eq 1 ] || { echo "$output"; false; }
  cat > "$T/planted" <<'EOF'
_ln_out=("${a[@]%$'\r'}")
x+=("${l//$'\r'/}")
EOF
  [ "$(grep -cE "$re" "$T/planted")" -eq 2 ] || { echo "$re"; cat "$T/planted"; false; }
}

@test "readers: in text mode a long checklist is loaded by one awk and reads the same" {
  # Git Bash's bash reads a file one byte per system call: 10,000 lines took a second for
  # each load (#1290). The flag is set by hand, so the path is tested on every host.
  local f fn flag want real late='## Revision 2\n- [x]  2. draft\n- [~]  4. scope\n- [ ]  9. implement\n'
  real="$(command -v awk)"
  mkdir -p "$T/ck" "$T/bin"
  printf '#!/bin/sh\necho x >> "%s"\nexec "%s" "$@"\n' "$T/starts" "$real" > "$T/bin/awk"
  chmod +x "$T/bin/awk"
  _long a_log 300 'end\n'
  _long b_late 300 "${late}log\n"
  _long c_edge 129 "${late}log\n"
  _long d_row 300 "$late"
  _long e_open 300 "${late}- [ ] 10. quality"
  _long f_nul 300 "${late}- [ ]\\000 10. quality\\000\\n"
  for f in "$T"/ck/[a-f]_*; do
    for fn in checklist_current_step checklist_next_actionable checklist_revision_number _checklist_active_start \
      "checklist_step_state 4" "checklist_step_name 9" "checklist_step_state_by_name implement" \
      "checklist_step_num_by_name quality" "checklist_find_glyph_line !" "checklist_describe_row 2" \
      "checklist_describe_row 302" "checklist_step_name_at_line 302"; do
      # shellcheck disable=SC2016,SC2086
      for flag in 0 1; do
        : > "$T/starts"
        PATH="$T/bin:$PATH" bash -c '. "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/checklist.sh"
          _LINES_TEXT_MODE="$2" f="$3" fn="$4"; shift 4; rc=0; "$fn" "$f" "$@" || rc=$?; echo "rc $rc"' \
          _ "$REPO" "$flag" "$f" $fn > "$T/flag$flag" 2>/dev/null
        want=$flag
        # Only the refusal of a line that is no row loads a second time, to say why.
        [[ "$fn" != checklist_describe_row* ]] || grep -qx 'rc 0' "$T/flag0" || want=$((2 * flag))
        [ "$(wc -l < "$T/starts")" -eq "$want" ] || { echo "${f##*/} $fn: flag $flag, $(wc -l < "$T/starts") awk starts"; false; }
      done
      diff "$T/flag0" "$T/flag1" || { echo "${f##*/} $fn"; false; }
    done
  done
}

# _rd <flag> <function> <args…>: one call in a bash of its own, text mode set to <flag>.
_rd() {
  # shellcheck disable=SC2016
  bash -c '. "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/checklist.sh"
    _LINES_TEXT_MODE="$2"; shift 2; "$@"' _ "$REPO" "$@"
}

@test "readers: a NUL or a cut-off UTF-8 character hides no row, before a write or after it" {
  # A NUL cuts a mapfile element, and bash 5.1's read takes the LF after a cut-off
  # character with it. The frozen readers have the second bug, so the answers stand here.
  local lc flag k n f
  mkdir -p "$T/ck"
  for n in 0 200; do
    _pad() { local i; for ((i = 0; i < n; i++)); do echo "log line $i"; done; }
    { _pad; printf -- '## Revision 1\n- [x]  2. draft\n- [ ]  4. scope\000\n'; } > "$T/ck/end.$n"
    { _pad; printf -- '## Revision 1\n- [x]  2. draft\n- [ ]\000  4. scope\n- [ ]  9. implement\n'; } > "$T/ck/mid.$n"
    { _pad; printf -- '## Revision 1\n- [x]  2. draft caf\303\n- [ ]  4. scope\n- [ ]  9. implement\n'; } > "$T/ck/cut.$n"
  done
  for lc in C C.UTF-8; do
    for flag in 0 1; do
      for f in "$T"/ck/*.0 "$T"/ck/*.200; do
        k="$lc $flag ${f##*/}"
        export LC_ALL=$lc
        [ "$(_rd $flag checklist_current_step "$f")" = 4 ] || { echo "$k: current step"; false; }
        [ "$(_rd $flag checklist_step_state "$f" 4)" = ' ' ] || { echo "$k: state"; false; }
        [ "$(_rd $flag checklist_step_name "$f" 4)" = scope ] || { echo "$k: name"; false; }
        cp "$f" "$T/w"
        # the writer is awk, which does not take a row with a NUL inside it: no false success
        if [[ "$f" == */mid.* ]]; then
          run _rd $flag checklist_mark "$T/w" 4 x
          [ "$status" -ne 0 ] && cmp -s "$f" "$T/w" || { echo "$k: rc $status: $output"; false; }
          continue
        fi
        _rd $flag checklist_mark "$T/w" 4 x || { echo "$k: a mark that was made reads as failed"; false; }
        [ "$(_rd $flag checklist_step_state "$T/w" 4)" = x ] || { echo "$k: state after the mark"; false; }
      done
    done
  done
}

@test "readers: in text mode a file that awk cannot load is loaded without it" {
  local bin
  _long base 300 '## Revision 2\n- [x]  2. draft\n- [ ]  4. scope\n'
  for bin in 'exit 1' 'echo "- [ ] 99. cut"' 'exec env POSIXLY_CORRECT=1 "$REAL" "$@"'; do
    mkdir -p "$T/bin"
    printf '#!/bin/sh\n%s\n' "$bin" > "$T/bin/awk"
    chmod +x "$T/bin/awk"
    [ "$(REAL="$(command -v awk)" PATH="$T/bin:$PATH" _rd 1 checklist_current_step "$T/ck/base")" = 4 ] || { echo "$bin"; false; }
  done
  # seen long, then emptied
  # shellcheck disable=SC2016
  run _rd 1 eval "f='$T/ck/base'; "'checklist_revision_number "$f"; : > "$f"; checklist_revision_number "$f"'
  [ "$status" -eq 0 ] && [ "$output" = $'2\n1' ] || { echo "rc $status: $output"; false; }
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

# _qdriver: $T/qdriver.sh <repo> <base-readers|-> <dir>…: the list, the reports, the two
# waits and the two open-record finders over every directory. Today's list and reports run twice, on their own and
# with a loader given (the renderer's way in), against the same base answer.
_qdriver() {
  {
    cat <<'E'
set -uo pipefail
repo="$1" base="$2"; shift 2
. "$repo/scripts/lib/paths.sh"; . "$repo/scripts/lib/io.sh"
. "$repo/scripts/lib/checklist.sh"; . "$repo/scripts/lib/question-actions.sh"
E
    _frozen
    cat <<'E'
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
  for s in draft improve implement short; do
    _c "unfinished-$s" _unfinished "$D" "$s"
    _c "open-$s" question_open_record "$D" "$s"
    _c "open-notify-$s" question_open_notify_record "$D" "$s"
  done
done
E
  } > "$T/qdriver.sh"
}

@test "readers: question_list and both reports equal the base functions" {
  local lc w n
  _qd_fixtures
  _qdriver
  for lc in C C.UTF-8; do
    LC_ALL=$lc bash "$T/qdriver.sh" "$REPO" "$BASE_READERS" "${QDS[@]}" > "$T/q.base"
    LC_ALL=$lc bash "$T/qdriver.sh" "$REPO" - "${QDS[@]}" > "$T/q.head"
    n="$(grep -c '^== ' "$T/q.base")"
    [ "$n" -eq $(( ${#QDS[@]} * 19 )) ] || { echo "$n calls over ${#QDS[@]} directories"; false; }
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
  # and an open record of each kind is found
  for w in states/questions/12-implement.md states/questions/03-improve.md; do
    grep -qxF -- "$T/q/$w" "$T/q.base" || { echo "no finder gives: $w"; false; }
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
