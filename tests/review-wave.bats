#!/usr/bin/env bats
# tests/review-wave.bats — #669: scripts/review-wave.sh. Part A: `range`, the
# diff range step 15's full run reviews: what came after implement's saved
# whole-branch review, or the whole branch when that review is missing or
# unusable. The source directory is a git repository; the implement review is
# a file in the issue's analysis directory, as implement.md writes it.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

RW="$PLUGIN_ROOT/scripts/review-wave.sh"

setup() {
  setup_tmp_devagent_home
  _toy
  unset DEVAGENT_UNATTENDED
  _ckw
  export DEVAGENT_DATE_OVERRIDE=2026-12-17
  TODAY="$DEVAGENT_DATE_OVERRIDE"
  mkdir -p "$D/analysis"
  _repo "$SRC"
  BASE="$(_head)"
  _tset baseline_sha "\"$BASE\""
}
teardown() { teardown_tmp_devagent_home; }

# _git <dir> <args>: git with a fixed identity.
_git() { local d="$1"; shift; git -C "$d" -c user.email=t@example.invalid -c user.name=t "$@"; }
_head() { _git "${1:-$SRC}" rev-parse HEAD; }

# _repo <dir> [<git init args>...]: a repository with one signed-off commit.
_repo() {
  local d="$1"; shift
  mkdir -p "$d"
  _git "$d" init -q "$@"
  printf 'one\n' > "$d/f.sh"
  _git "$d" add f.sh
  _git "$d" commit -q -s -m base
}

# _fix <text>: a new signed-off commit.
_fix() { printf '%s\n' "$1" >> "$SRC/f.sh"; _git "$SRC" commit -q -s -am "fix: $1"; }

# _ckw: Issue-7's checklist, rows 9 to 16, implement done, review in progress.
_ckw() {
  cat > "$CK" <<'EOF'
- [x]  9. implement
- [x] 14. draftmr
- [~] 15. review
- [ ] 16. redmr
- [ ] 17. preship

## Log
EOF
}

# _irev <file> <ctx> <range line|-> [<extra line>...]: an implement review as
# implement.md saves it: context, model, range, then a body that passes
# dispatch-lint --class review --kind full. `-` leaves out the range line.
_irev() {
  local f="$1" ctx="$2" rl="$3"; shift 3
  { printf 'context: %s\nmodel: opus (whole-branch review)\n' "$ctx"
    if [ "$rl" != - ]; then printf '%s\n' "$rl"; fi
    printf '\n# Code review\n\n## Summary\n1 blocking, 1 important, 0 minor\n\n'
    printf '### Critical\n- blocker 1: f.sh:1 breaks\n\n### Important\n- concern 1: f.sh:1 misleads\n'
    if [ "$#" -gt 0 ]; then printf '%s\n' "$@"; fi; } > "$f"
}

# _ir <reviewed> [<ctx>]: today's implement review of <base>..<reviewed>.
_ir() { _irev "$D/analysis/$TODAY-implement-review.md" "${2:-subagent}" "range: $BASE..$1 (whole branch)"; }

_rw() { run --separate-stderr "$RW" toy Issue-7 "$@"; }

# _ok <stdout>: the last run exited 0 and printed exactly <stdout>.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
_ok() {
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "$1" ] || { printf 'want: %s\ngot:  %s\n' "$1" "$output" >&2; return 1; }
}

# _whole <reason>: the whole-branch answer with <reason>.
_whole() { _ok "range: $BASE..$(_head) (whole branch: $1)"; }

@test "range: no implement review answers the whole branch" {
  _fix two
  _rw range
  _whole 'no implement review'
}

@test "range: an implement review at an ancestor answers since implement review" {
  _fix two
  local rev; rev="$(_head)"
  _ir "$rev"
  _fix three
  _rw range
  _ok "range: $rev..$(_head) (since implement review)"
}

@test "range: an implement review at HEAD answers an empty range since it" {
  _fix two
  _ir "$(_head)"
  _rw range
  _ok "range: $(_head)..$(_head) (since implement review)"
}

@test "range: a sha256 repository answers 64-hex heads" {
  rm -rf "$SRC"
  _repo "$SRC" --object-format=sha256
  BASE="$(_head)"
  _tset baseline_sha "\"$BASE\""
  [ "${#BASE}" -eq 64 ]
  _fix two
  local rev; rev="$(_head)"
  _ir "$rev"
  _fix three
  _rw range
  _ok "range: $rev..$(_head) (since implement review)"
}

@test "range: an inline implement review answers the whole branch and stays" {
  _fix two
  _ir "$(_head)" inline
  _rw range
  _whole 'implement review was inline'
  [ -f "$D/analysis/$TODAY-implement-review.md" ]
}

@test "range: an implement review dispatch-lint rejects answers the whole branch" {
  _fix two
  printf 'context: subagent\nmodel: opus\nrange: %s..%s (whole branch)\n\n# Code review\n\nno count line\n' \
    "$BASE" "$(_head)" > "$D/analysis/$TODAY-implement-review.md"
  _rw range
  _whole 'implement review rejected by dispatch-lint'
}

@test "range: an implement review with no range line answers the whole branch" {
  _fix two
  _irev "$D/analysis/$TODAY-implement-review.md" subagent -
  _rw range
  _whole 'implement review has no range line'
}

@test "range: an implement review that does not start at baseline_sha answers the whole branch" {
  _fix two
  local mid; mid="$(_head)"
  _fix three
  _irev "$D/analysis/$TODAY-implement-review.md" subagent "range: $mid..$(_head) (whole branch)"
  _fix four
  _rw range
  _whole 'implement review does not start at baseline_sha'
}

@test "range: a reviewed head that is not an ancestor of HEAD answers the whole branch" {
  _fix two
  _fix three
  _ir "$(_head)"
  _git "$SRC" reset -q --hard HEAD~1
  _fix other
  _rw range
  _whole 'reviewed head is not an ancestor of HEAD'
}

@test "range: an appended ## Rulings section still answers since implement review" {
  _fix two
  local rev; rev="$(_head)"
  _irev "$D/analysis/$TODAY-implement-review.md" subagent "range: $BASE..$rev (whole branch)" \
    '' '## Rulings' '- concern 1: not fixed, the text is right as it stands'
  _fix three
  _rw range
  _ok "range: $rev..$(_head) (since implement review)"
}

@test "range: the newest canonical name wins; other names are ignored" {
  _fix two
  local old; old="$(_head)"
  _irev "$D/analysis/2026-12-01-implement-review.md" subagent "range: $BASE..$old (whole branch)"
  _fix three
  local new; new="$(_head)"
  _irev "$D/analysis/2026-12-02-implement-review.md" subagent "range: $BASE..$new (whole branch)"
  _fix four
  _rw range
  _ok "range: $new..$(_head) (since implement review)"
}

@test "range: non-canonical implement review names are ignored" {
  _fix two
  local n
  for n in 2026-01-01-t3-implement-review.md implement-review.md 2026-01-01-implement-review-notes.md; do
    _irev "$D/analysis/$n" subagent "range: $BASE..$(_head) (whole branch)"
  done
  _rw range
  _whole 'no implement review'
}

@test "range: no baseline_sha is cannot tell, rc 1, nothing on stdout" {
  _tunset baseline_sha
  _rw range
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == 'review-wave.sh: cannot tell: '* ]]
}

@test "range: a tree with no HEAD commit is cannot tell, rc 1" {
  rm -rf "$SRC"
  mkdir -p "$SRC"
  _git "$SRC" init -q
  _rw range
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == 'review-wave.sh: cannot tell: '* ]]
}

@test "range: a well-formed id with no issue directory could not run, rc 1" {
  run --separate-stderr "$RW" toy Issue-99 range
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == 'review-wave: COULD NOT RUN — '* ]]
  rm "$CK"
  _rw range
  [ "$status" -eq 1 ]
  [[ "$stderr" == 'review-wave: COULD NOT RUN — '* ]]
}

@test "review-wave: usage errors refuse with rc 2 and write nothing" {
  local before; before="$(_snap)"
  local -a c
  for c in '' 'toy' 'toy Issue-7' 'toy Issue-7 range extra' 'toy Issue-7 nosuch' \
           'toy Issue-7 range --skip' 'toy Issue-7 --skip range' 'toy Issue-7 range --other' 'toy 7 range'; do
    # shellcheck disable=SC2086  # word-split on purpose
    run --separate-stderr "$RW" $c
    [ "$status" -eq 2 ] || { echo "argv=[$c] rc=$status err=$stderr" >&2; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == 'review-wave.sh: refused ('*'): '* ]] || { echo "argv=[$c] err=$stderr" >&2; return 1; }
  done
  run --separate-stderr "$RW" toy 7 range
  [[ "$stderr" == 'review-wave.sh: refused (bad-issue): '* ]]
  [ "$(_snap)" = "$before" ]
}

@test "range: writes nothing: tree, index and issue directory unchanged" {
  _fix two
  _ir "$(_head)"
  _fix three
  local before st ix
  before="$(_snap)"
  st="$(_git "$SRC" status --porcelain=v2 --branch)"
  ix="$(sha256sum < "$SRC/.git/index")"
  _rw range
  [ "$status" -eq 0 ]
  [ "$(_snap)" = "$before" ]
  [ "$(_git "$SRC" status --porcelain=v2 --branch)" = "$st" ]
  [ "$(sha256sum < "$SRC/.git/index")" = "$ix" ]
}

@test "preship-preflight reports leaves the implement review out of the chain" {
  _fix two
  _ir "$(_head)"
  printf 'context: subagent\nmodel: fable\n\n# Code review\n\n## Summary\n0 blocking\n' > "$D/analysis/$TODAY-review-run1.md"
  run --separate-stderr "$PLUGIN_ROOT/scripts/preship-preflight.sh" reports toy Issue-7 "$D"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$output" == *"$TODAY-review-run1.md"* ]]
  [[ "$output" != *implement-review* ]]
}

# ==== Part B: the wave (#669) ===================================================
# Rounds are recorded with checklist-round.sh record --repo, wave lines only by
# review-wave.sh itself; a typed line appears only where a damaged one is the
# point.

CR="$PLUGIN_ROOT/scripts/checklist-round.sh"
CM="$PLUGIN_ROOT/scripts/checklist-mark.sh"
CLOG="$PLUGIN_ROOT/scripts/checklist-log.sh"

# _rec <step> <B>: one run of <step> recorded at HEAD, tripped when B is above
# 0. record's exit is 0, 3 or 4 (the cap and no change are recorded runs).
_rec() {
  local o=--clean note="$2 blocking"
  if [ "$2" -gt 0 ]; then o=--tripped; fi
  if [ "$1" = redmr ]; then note="${3:-$2 blocking, 0 major}"; fi
  run --separate-stderr "$CR" "$D" "$1" record "$o" --repo "$SRC" --note "$note"
  [[ "$status" =~ ^(0|3|4)$ ]] || { echo "record $1 rc=$status err=$stderr" >&2; return 1; }
}

# _mk <step> <glyph>: checklist-mark.sh by name.
_mk() { "$CM" --by-name "$D" "$1" "$2" > /dev/null; }

# _rh <step> <run>: the head of that run's round line.
_rh() { sed -nE "s/^- [0-9-]+ [0-9:]+  round: $1 run $2; .*; head ([0-9a-f]+)\$/\1/p" "$CK"; }

# _last: the Log's last line, after the stamp.
_last() { tail -n 1 "$CK" | cut -c19-; }

# _wave1 <B>: review run 1 recorded at HEAD with B blocking, its wait line, and
# review marked done: the state step 16 starts from.
_wave1() {
  _rec review "$1"
  _rw wait
  [ "$status" -eq 0 ] || { echo "wait rc=$status err=$stderr" >&2; return 1; }
  _mk review x
}

# _pass: `pass`, which must succeed.
_pass() { _rw pass; [ "$status" -eq 0 ] || { echo "pass rc=$status err=$stderr" >&2; return 1; }; }

# _next <want>: `next` prints exactly `next: <want>`.
_next() { _rw next; _ok "next: $1"; }
_mode() { _rw mode; _ok "mode: $1"; }

# _refused_rw <id> <rc> <snap>: the last run exited <rc> with that refusal and wrote nothing.
_refused_rw() {
  [ "$status" -eq "$2" ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == "review-wave.sh: refused ($1): "* ]] || { echo "err=$stderr" >&2; return 1; }
  [ -z "$output" ] || { echo "out=$output" >&2; return 1; }
  [ "$(_snap)" = "$3" ] || { echo "something was written" >&2; return 1; }
}

# _grant <step>: the cap question held and answered `a`: a grant of three rounds.
_grant() {
  local s="$1"
  cat > "$BATS_TEST_TMPDIR/q.md" <<Q
## Question

${s^} has used its allowed rounds. Grant three more rounds, override and advance, or abort?

## Impediment

The joint passes committed fixes three times.

## Options

- \`a\` (recommended) [grant: $s +3] Grant three more rounds: the checker re-checks the fixed HEAD.
- \`b\` Override: log the open findings, mark $s done and advance. Preship still checks the reports.
- \`c\` Abort $s.

## Evidence

analysis/$TODAY-$s-run1.md
Q
  DEVAGENT_UNATTENDED=1 run "$PLUGIN_ROOT/scripts/hold.sh" toy Issue-7 --step "$s" --reason "$s needs the operator" --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 0 ] || { echo "hold rc=$status out=$output" >&2; return 1; }
  run --separate-stderr env -u DEVAGENT_UNATTENDED "$PLUGIN_ROOT/scripts/answer.sh" toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "answer rc=$status err=$stderr" >&2; return 1; }
  "$CLOG" "$D" "$s" "acted on question 01 (a)"
}

@test "round_scan: ROUND_LINES holds each run's Log line number" {
  _rec review 1
  _fix a
  _rec review 0
  _rec redmr 0
  local want got
  want="$(grep -n '  round: review run' "$CK" | cut -d: -f1 | paste -sd' ')"
  got="$(bash -c 'for l in paths io config state active round; do source "$1/scripts/lib/$l.sh"; done
    round_scan "$2" review; echo "${ROUND_LINES[*]}"' _ "$PLUGIN_ROOT" "$CK")"
  [ "$got" = "$want" ] || { echo "want=$want got=$got" >&2; return 1; }
  [ "$(wc -w <<< "$got")" -eq 2 ]
}

@test "mode: alone with no redmr row, or redmr [x] or [-]" {
  sed -i '/16\. redmr/d' "$CK"
  _mode alone
  _ckw
  _mk redmr x
  _mode alone
  _mk redmr -
  _mode alone
}

@test "mode: wave with a pending redmr row and no run; run 1 at HEAD waits" {
  _mode wave
  _rec review 0
  _mode 'wave, run 1 waits'
  _rec review 0
  _mode 'wave, run 2 waits'
}

@test "mode: wave after HEAD moved past review's run" {
  _rec review 1
  _fix a
  _mode wave
}

@test "mode: wave after a revise: line, so a new revision gets a full review" {
  _rec review 0
  "$CLOG" "$D" revise "revision 2 started"
  _mode wave
}

@test "mode: wave after a cap hold with R9's commit, answered with a grant" {
  _rec review 1; _fix a
  _rec review 1; _fix b
  _rec review 1
  [ "$status" -eq 3 ]
  _fix r9
  _grant review
  _mode wave
}

@test "wait writes exactly the wait line under step wave; a repeat prints already and writes nothing" {
  _rec review 0
  _rw wait
  _ok 'wave: review run 1 waits for redmr'
  [ "$(_last)" = '  wave: review run 1 waits for redmr' ]
  local before; before="$(_snap)"
  _rw wait
  _ok already
  [ "$(_snap)" = "$before" ]
}

@test "wait is refused (not-waiting) under alone and when review has not run at HEAD" {
  local before
  _mk redmr x
  _rec review 0
  before="$(_snap)"
  _rw wait
  _refused_rw not-waiting 2 "$before"
  [[ "$stderr" == *'mode: alone'* ]]
  _ckw
  before="$(_snap)"
  _rw wait
  _refused_rw not-waiting 2 "$before"
}

@test "next: alone on a pre-change log with round lines and no wave line" {
  _rec review 0
  _mk review x
  _rec redmr 1
  _next alone
}

@test "next: alone after a revise: line" {
  _wave1 0
  "$CLOG" "$D" revise "revision 2 started"
  _next alone
}

@test "next: alone after an override at review's cap, with R9's commit and no wait line" {
  _rec review 1; _fix a
  _rec review 1; _fix b
  _rec review 1
  _fix r9
  "$CLOG" "$D" review "acted on question 01 (b)"
  _mk review x
  _next alone
}

@test "next: dispatch full after review waits and redmr has not run" {
  _wave1 0
  _next 'dispatch full'
}

@test "next: triage both run 1s; again after a commit of the pass in progress" {
  _wave1 0
  _rec redmr 1
  _next 'triage review run 1, redmr run 1'
  _fix partial
  _next 'triage review run 1, redmr run 1'
}

@test "next: reopen when HEAD moved after review run 1 and redmr owes a run" {
  _wave1 0
  _fix stray
  _next 'reopen review (HEAD moved after review run 1)'
}

@test "next: reopen after a pass over a tripped review run" {
  _wave1 1
  _rec redmr 0
  _fix a
  _pass
  _next 'reopen review (review run 1 tripped)'
}

@test "next: dispatch recheck <redmr head> after a pass over a tripped redmr run 1" {
  _wave1 0
  _rec redmr 1
  local m1; m1="$(_rh redmr 1)"
  _fix a
  _pass
  _next "dispatch recheck $m1"
}

@test "next: forced re-check after a committed pass over two clean run 1s; done when the pass fixed nothing" {
  _wave1 0
  _rec redmr 0
  local m1; m1="$(_rh redmr 1)"
  _pass
  _ok "wave: pass over review run 1, redmr run 1; fixes none"
  _next done
  # The same, with a commit in the pass.
  _ckw
  _wave1 0
  _rec redmr 0
  m1="$(_rh redmr 1)"
  _fix a
  _pass
  _next "dispatch recheck $m1"
}

@test "next: every committed pass gets a forced re-check until the allowance; then hold cap, which a grant raises (D3)" {
  _wave1 0
  _rec redmr 0
  _fix a; _pass
  _next "dispatch recheck $(_rh redmr 1)"
  _rec redmr 0
  _next 'triage review run none, redmr run 2'
  _fix b; _pass
  _next "dispatch recheck $(_rh redmr 2)"
  _rec redmr 0
  _fix c; _pass
  _next 'hold cap'
  _grant redmr
  _next "dispatch recheck $(_rh redmr 3)"
}

@test "next: both tripped: reopen, then after review's re-check waits, dispatch recheck" {
  _wave1 1
  _rec redmr 1
  local m1; m1="$(_rh redmr 1)"
  _fix a
  _pass
  _next 'reopen review (review run 1 tripped)'
  _rw reopen
  [ "$status" -eq 0 ] || { echo "reopen rc=$status err=$stderr" >&2; return 1; }
  _rec review 0
  _rw wait
  _mk review x
  _next "dispatch recheck $m1"
}

@test "next: triage review run 2, redmr run none, at HEAD and after a pass-in-progress commit; pass records it" {
  _wave1 1
  _rec redmr 0
  _pass
  _next 'reopen review (review run 1 tripped)'
  _rw reopen
  _rec review 0
  _rw wait
  _mk review x
  local r2; r2="$(_rh review 2)"
  _next 'triage review run 2, redmr run none'
  _fix a
  _next 'triage review run 2, redmr run none'
  _pass
  _ok "wave: pass over review run 2, redmr run none; fixes $r2..$(_head)"
  [ "$(_last)" = "  wave: pass over review run 2, redmr run none; fixes $r2..$(_head)" ]
}

@test "next: triage after a red final suite run, a round of its own" {
  _wave1 0
  _rec redmr 0
  _pass
  _next done
  _rec redmr 1 "final suite red (bats notok=1, pytest failed=0 errors=0)"
  _next 'triage review run none, redmr run 2'
}

@test "pass: base is the newest run head of either step; review run none takes redmr's head" {
  _wave1 0
  _fix between
  _rec redmr 1
  local m1; m1="$(_rh redmr 1)"
  _fix a
  _pass
  _ok "wave: pass over review run 1, redmr run 1; fixes $m1..$(_head)"
  _rec redmr 0
  local m2; m2="$(_rh redmr 2)"
  _fix b
  _pass
  _ok "wave: pass over review run none, redmr run 2; fixes $m2..$(_head)"
}

@test "pass is refused (not-triage) unless next says triage" {
  _wave1 0
  local before; before="$(_snap)"
  _rw pass
  _refused_rw not-triage 2 "$before"
  [[ "$stderr" == *'next: dispatch full'* ]]
}

@test "wait and pass round-trip 64-hex heads in a sha256 repository" {
  rm -rf "$SRC"
  _repo "$SRC" --object-format=sha256
  BASE="$(_head)"
  _tset baseline_sha "\"$BASE\""
  _wave1 0
  _rec redmr 0
  local m1; m1="$(_rh redmr 1)"
  [ "${#m1}" -eq 64 ]
  _fix a
  _pass
  _ok "wave: pass over review run 1, redmr run 1; fixes $m1..$(_head)"
  _next "dispatch recheck $m1"
}

@test "reopen marks review pending, clears the step pointer and logs the reason" {
  _tset last_step 15
  _tset last_step_name '"review"'
  _wave1 1
  _rec redmr 0
  _fix a
  _pass
  _rw reopen
  _ok 'wave: review re-opened: review run 1 tripped'
  [ "$(_last)" = '  wave: review re-opened: review run 1 tripped' ]
  _rows "$CK" | grep -qxF -- '- [ ] 15. review'
  run grep -E '^last_step_name' "$DA_HOME/state/toy.toml"
  [ "${#lines[@]}" -ge 1 ]
  local l
  for l in "${lines[@]}"; do [ "$l" = 'last_step_name = ""' ] || { echo "state: $output" >&2; return 1; }; done
}

@test "reopen is refused (not-reopen) unless next says reopen" {
  _wave1 0
  local before; before="$(_snap)"
  _rw reopen
  _refused_rw not-reopen 2 "$before"
  [[ "$stderr" == *'next: dispatch full'* ]]
}

@test "reopen --skip is accepted in an open wave while redmr is current" {
  _wave1 0
  _rw reopen --skip
  _ok 'wave: review re-opened: redmr skipped'
  _rows "$CK" | grep -qxF -- '- [ ] 15. review'
}

@test "--skip on any verb but pass and reopen, and --other, are usage errors, rc 2" {
  local before v; before="$(_snap)"
  for v in range mode next wait; do
    _rw "$v" --skip
    _refused_rw usage 2 "$before"
  done
  _rw reopen --other
  _refused_rw usage 2 "$before"
}

@test "a damaged wave line is rc 1 with a refusal naming the remedy, never alone" {
  _wave1 0
  printf -- '- 2026-12-17 10:00  wave: review run one waits\n' >> "$CK"
  local before; before="$(_snap)"
  local v
  for v in mode next; do
    _rw "$v"
    _refused_rw damaged-wave-line 1 "$before"
    [[ "$stderr" == *'fix or remove that Log line by hand'* ]]
  done
}

@test "mode, next and range write nothing" {
  _wave1 1
  _rec redmr 1
  local before v; before="$(_snap)"
  for v in mode next range; do
    _rw "$v"
    [ "$status" -eq 0 ] || { echo "$v rc=$status err=$stderr" >&2; return 1; }
  done
  [ "$(_snap)" = "$before" ]
}

# _detect <fn>: statusreport-detect.py's <fn> on Issue-7.
_detect() {
  python3 - "$PLUGIN_ROOT/scripts/lib/statusreport-detect.py" "$1" "$D" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("srd", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(getattr(m, sys.argv[2])(sys.argv[3]))
PY
}

@test "failed_redteam still reads True after a Red-team blocking line and a pass line" {
  _wave1 0
  _rec redmr 1
  "$CLOG" "$D" redmr "Red-team: 1 blocking, 0 major, 0 minor, 1 info (template: templates/redteam_mr.md); note: "
  _fix a
  _pass
  run _detect failed_redteam
  [ "$output" = True ]
}

@test "a forced redmr re-check with an empty ## Previous findings passes the lint against a clean run 1" {
  local p="$BATS_TEST_TMPDIR/prev.md" r="$BATS_TEST_TMPDIR/r.md"
  printf 'context: subagent\nmodel: fable\n\n# Red-team review\n\n## Summary\n0 blocking, 0 major, 0 minor, 1 info\n\n## Findings\n### [INFO] a note\nnothing to do\n\n## Chain analysis\nNo two findings combine.\n' > "$p"
  printf 'context: subagent\nmodel: fable\n\n# Red-team re-check\n\n## Summary\n0 blocking, 0 major, 0 minor, 1 info\n\n## Previous findings\n\n## Findings\n### [INFO] the fix range\nthe pass changed one line and broke nothing\n\n## Chain analysis\nNo two findings combine.\n' > "$r"
  run --separate-stderr "$PLUGIN_ROOT/scripts/dispatch-lint.sh" "$r" subagent --class redmr --kind recheck --prev "$p"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = 'blocking=0 major=0 unclassified=0' ]
}

# _adopt1 <step> <run> <kind> [<prev>]: lint the candidate and adopt it.
_adopt1() {
  local c="$D/analysis/$TODAY-$1-run$2.candidate.md" pv=()
  if [ -n "${4-}" ]; then pv=(--prev "$4"); fi
  "$PLUGIN_ROOT/scripts/dispatch-lint.sh" "$c" subagent --class "$1" --kind "$3" "${pv[@]}" > /dev/null 2>&1
  "$PLUGIN_ROOT/scripts/redraft.sh" toy Issue-7 --adopt "$c" "$2" pass > /dev/null
}

@test "end to end: review waits, redmr runs, one joint pass, a forced re-check, done; preship reads every run" {
  _mode wave
  printf 'context: subagent\nmodel: fable\nrange: %s..%s (whole branch: no implement review)\n\n# Code review\n\n## Summary\n0 blocking, 1 important, 0 minor\n\n### Important\n- concern 1: f.sh:1 misleads\n- it reads well otherwise\n' \
    "$BASE" "$(_head)" > "$D/analysis/$TODAY-review-run1.candidate.md"
  _adopt1 review 1 full
  _rec review 0
  _mode 'wave, run 1 waits'
  _rw wait
  _mk review x
  _mk redmr '~'
  _next 'dispatch full'
  printf 'context: subagent\nmodel: fable\n\n# Red-team review\n\n## Summary\n0 blocking, 0 major, 1 minor, 0 info\n\n## Findings\n### [MINOR] wording\nmr.md says one file\n\n## Chain analysis\nNo two findings combine.\n' > "$D/analysis/$TODAY-redmr-run1.candidate.md"
  _adopt1 redmr 1 full
  _rec redmr 0
  _next 'triage review run 1, redmr run 1'
  _fix 'the concern'
  _pass
  _next "dispatch recheck $(_rh redmr 1)"
  printf 'context: subagent\nmodel: fable\n\n# Red-team re-check\n\n## Summary\n0 blocking, 0 major, 0 minor, 1 info\n\n## Previous findings\n\n## Findings\n### [INFO] the fix range\none line changed\n\n## Chain analysis\nNo two findings combine.\n' > "$D/analysis/$TODAY-redmr-run2.candidate.md"
  _adopt1 redmr 2 recheck "$D/analysis/$TODAY-redmr-run1.md"
  _rec redmr 0
  _next 'triage review run none, redmr run 2'
  _pass
  _ok 'wave: pass over review run none, redmr run 2; fixes none'
  _next done
  run --separate-stderr "$PLUGIN_ROOT/scripts/preship-preflight.sh" reports toy Issue-7 "$D"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [[ "$output" == *"$TODAY-review-run1.md"* ]]
  [[ "$output" == *"$TODAY-redmr-run1.md"*"$TODAY-redmr-run2.md"* ]]
}

@test "U4: after reopen, next.sh dispatches review and doctor reports no step-coherence FAIL" {
  load 'lib/doctor-harness'
  _tset last_step 15
  _tset last_step_name '"review"'
  _tset branch '"perf/7-x"'
  _wave1 1
  _mk redmr '~'
  _rec redmr 0
  _fix a
  _pass
  _rw reopen
  [ "$status" -eq 0 ] || { echo "reopen rc=$status err=$stderr" >&2; return 1; }
  DEVAGENT_ACTIVE_PROJECT=toy DEVAGENT_ACTIVE_ISSUE=Issue-7 run --separate-stderr "$PLUGIN_ROOT/scripts/next.sh" toy
  [[ "$output$stderr" == *'dispatch: toy/Issue-7 — step 15 (review)'* ]] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  stub_claude_cli enabled
  run "$PLUGIN_ROOT/scripts/doctor.sh" toy
  if grep -E 'step coherence' <<< "$output" | grep -qiE 'fail'; then echo "$output" >&2; return 1; fi
}

# ---- final review's fix pass (implement review 2026-12-17, Important 1-3) -----

@test "skip: the policy's own sequence: pass --skip over the waiting review report, then reopen --skip, repeatable" {
  _wave1 1
  local r1; r1="$(_rh review 1)"
  _fix 'the joint pass over the review report'
  _rw pass --skip
  _ok "wave: pass over review run 1, redmr run none; fixes $r1..$(_head)"
  _rw reopen --skip
  _ok 'wave: review re-opened: redmr skipped'
  local before; before="$(_snap)"
  _rw reopen --skip
  _ok already
  [ "$(_snap)" = "$before" ]
}

@test "pass --skip is refused (not-triage) when no review report waits" {
  _rec review 0
  _mk review x
  local before; before="$(_snap)"
  _rw pass --skip
  _refused_rw not-triage 2 "$before"
}

@test "next: an override after a HEAD-moved re-open advances to redmr, never re-opens again" {
  _wave1 0
  _fix stray
  _next 'reopen review (HEAD moved after review run 1)'
  _rw reopen
  _rec review 1
  _fix r9
  "$CLOG" "$D" review "acted on question 01 (b)"
  _mk review x
  _next 'dispatch full'
}

@test "next: a fix R9 committed at review's hold is re-checked by redmr after a fixes-none pass (grant)" {
  _wave1 1
  _rec redmr 0
  local m1; m1="$(_rh redmr 1)"
  _pass
  _rw reopen
  _rec review 1
  _fix r9
  _grant review
  _rec review 0
  _rw wait
  _mk review x
  _next "dispatch recheck $m1"
}

@test "next: a fix R9 committed at review's hold is re-checked by redmr after a fixes-none pass (override)" {
  _wave1 1
  _rec redmr 0
  local m1; m1="$(_rh redmr 1)"
  _pass
  _rw reopen
  _rec review 1
  _fix r9
  "$CLOG" "$D" review "acted on question 01 (b)"
  _mk review x
  _next "dispatch recheck $m1"
}
