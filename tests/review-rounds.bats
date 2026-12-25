#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/review-rounds.bats — #930: review's and redmr's fix-and-recheck loop
# (docs/fix-recheck-rounds.md), played by the test body as the session plays it,
# through the real scripts: dispatch-lint.sh --class review|redmr (adoption),
# redraft.sh (--adopt, --tree, --ancestor), checklist-round.sh (status, record),
# hold.sh and answer.sh (the questions and grants), answer-for-step.sh (the
# door), checklist-log.sh, checklist-mark.sh and checklist-stuck.sh. The source
# directory is a git repository, so a fix is a signed-off commit and the round
# subject is the tree. A test can show the scripts give the loop what its prose
# relies on; it cannot show that a model follows the prose (Task 8's live run).
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

setup_file() {
  OQ="$(bash -c 'source "$1"; trust_exit_code operator-question' _ "$PLUGIN_ROOT/scripts/lib/refusals.sh")"
  [[ "$OQ" =~ ^[0-9]+$ ]]
  export OQ
}

setup() {
  setup_tmp_devagent_home
  _toy
  unset DEVAGENT_UNATTENDED
  _ckr review
  printf '%s\n' '# MR' '' '## Summary' '' 'the change' > "$D/mr.md"
  export DEVAGENT_DATE_OVERRIDE=2026-12-15
  TODAY="$DEVAGENT_DATE_OVERRIDE"
  mkdir -p "$D/analysis"
  _git "$SRC" init -q
  printf 'one\n' > "$SRC/f.sh"
  _git "$SRC" add f.sh
  _git "$SRC" commit -q -s -m base
}
teardown() { teardown_tmp_devagent_home; }

S="$PLUGIN_ROOT/scripts"

# _git <dir> <args>: git with a fixed identity.
_git() { local d="$1"; shift; git -C "$d" -c user.email=t@example.invalid -c user.name=t "$@"; }
_head() { _git "${1:-$SRC}" rev-parse HEAD; }

# _ckr <step>: Issue-7's checklist, the docs-only rows 14 to 18, <step> in
# progress and the rows before it done.
_ckr() {
  local cur="$1" s n mark seen=0
  { for s in '14 draftmr' '15 review' '16 redmr' '17 preship' '18 ship'; do
      n="${s%% *}" s="${s#* }"
      if [ "$s" = "$cur" ]; then mark='~' seen=1; elif (( seen )); then mark=' '; else mark=x; fi
      printf -- '- [%s] %2d. %s\n' "$mark" "$n" "$s"
    done
    printf '\n## Log\n'; } > "$CK"
}

# _fix <text> [<dir>]: a fix, as a new signed-off commit (R9).
_fix() { local d="${2:-$SRC}"; printf '%s\n' "$1" >> "$d/f.sh"; _git "$d" commit -q -s -am "fix: $1"; }

# _items <n> <word>: n list items.
_items() { local i; for ((i = 1; i <= $1; i++)); do printf -- '- %s %s: f.sh:1 breaks\n' "$2" "$i"; done; }

# _rrep <file> <ctx> <B> [<ledger line>...]: a review report with B blocking
# findings and one Important; with ledger lines it is a re-check's.
_rrep() {
  local f="$1" ctx="$2" b="$3"; shift 3
  { printf 'context: %s\nmodel: fable (per-issue)\n\n# Code review\n\n## Summary\n%s blocking, 1 important, 0 minor\n\n' "$ctx" "$b"
    if [ "$#" -gt 0 ]; then printf '%s\n' '## Previous findings' "$@" ''; fi
    echo '### Critical'; _items "$b" blocker; echo
    echo '### Important'; _items 1 concern; } > "$f"
}

# _mrep <file> <ctx> <B> <M> [<U>] [<ledger line>...]: a redmr report.
_mrep() {
  local f="$1" ctx="$2" b="$3" mj="$4" u="${5:-0}" i; shift 4; [ "$#" -eq 0 ] || shift
  { printf 'context: %s\nmodel: fable (per-issue)\n\n# Red-team review\n\n## Summary\n%s blocking, %s major, 0 minor, 1 info\n\n' "$ctx" "$b" "$mj"
    if [ "$#" -gt 0 ]; then printf '%s\n' '## Previous findings' "$@" ''; fi
    echo '## Findings'
    for ((i = 1; i <= b; i++)); do printf '### [BLOCKING] blocker %s\nf.sh:1 breaks\n' "$i"; done
    for ((i = 1; i <= mj; i++)); do printf '### [MAJOR] major %s\nf.sh:2 misleads\n' "$i"; done
    for ((i = 1; i <= u; i++)); do printf '### [UNCLASSIFIED] unsure %s\nf.sh:3 may break\n' "$i"; done
    printf '### [INFO] a note\nnothing to do\n\n## Chain analysis\nNo two findings combine.\n'; } > "$f"
}

# _cand <step> <run> / _name <step> <run>: the staging and adopted names.
_cand() { printf '%s' "$D/analysis/$TODAY-$1-run$2.candidate.md"; }
_name() { printf '%s' "$D/analysis/$TODAY-$1-run$2.md"; }

# _adopt <step> <run> <ctx> <kind> [<prev>]: R6 without its held check: the lint
# in the run's context, then redraft.sh --adopt pass|reject. Sets LB, LM, LU on a
# pass; returns the lint's status. A run whose test did not take the subject
# (R5's --dispatching, #1315) gets a fixed one, which a held check would always
# find different: the #1315 tests take a real one and make the check.
_adopt() {
  local step="$1" run="$2" ctx="$3" kind="$4" prev="${5-}" c rc=0 out
  c="$(_cand "$step" "$run")"
  [ -e "$D/analysis/$step.run$run.subject" ] || printf '%064d\n' 0 > "$D/analysis/$step.run$run.subject"
  local -a pv=()
  if [ -n "$prev" ]; then pv=(--prev "$prev"); fi
  out="$("$S/dispatch-lint.sh" "$c" "$ctx" --class "$step" --kind "$kind" "${pv[@]}" 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    [[ "$out" =~ ^blocking=([0-9]*)( major=([0-9]*) unclassified=([0-9]*))?$ ]]
    LB="${BASH_REMATCH[1]}" LM="${BASH_REMATCH[3]}" LU="${BASH_REMATCH[4]}"
    "$S/redraft.sh" toy Issue-7 --adopt "$c" "$run" pass > /dev/null
  elif [ "$rc" -eq 1 ]; then
    "$S/redraft.sh" toy Issue-7 --adopt "$c" "$run" reject > /dev/null
  fi
  return "$rc"
}

# _repo_tree: R8's --repo, from redraft.sh --tree (hold-fixture's _tree is another thing).
_repo_tree() { local t; t="$("$S/redraft.sh" toy Issue-7 --tree)"; t="${t#tree=}"; printf '%s' "${t% head=*}"; }

# _record <step> <B> [<M>] [<note>]: R8: tripped when B is above 0.
_record() {
  local step="$1" b="$2" mj="${3:-0}" o=--clean note
  if [ "$b" -gt 0 ]; then o=--tripped; fi
  if [ "$step" = redmr ]; then note="${4:-$b blocking, $mj major}"; else note="${4:-$b blocking}"; fi
  run --separate-stderr "$S/checklist-round.sh" "$D" "$step" record "$o" --repo "$(_repo_tree)" --note "$note"
}

_status() { run --separate-stderr "$S/checklist-round.sh" "$D" "$1" status; }

# _rounds <step>: each round line's note, as the cap question lists them.
_rounds() {
  sed -nE "s/^- [0-9-]+ [0-9:]+  round: $1 run ([0-9]+); [a-z]+; rounds [0-9]+\/[0-9]+; subject [0-9a-f]{64}; ([^;]*)(; unchanged)?; head [0-9a-f]{40}$/run \1: \2/p" "$CK" | paste -sd';' - | sed 's/;/; /g'
}

# _capq <step> <Step> <lead> <R>: the cap question of the loop document, its
# per-run counts read from the round lines, at $BATS_TEST_TMPDIR/q.md.
_capq() {
  local step="$1" Step="$2" lead="$3" R="$4" ev="" r
  for ((r = 1; r <= R; r++)); do ev+="analysis/$TODAY-$step-run$r.md"$'\n'; done
  cat > "$BATS_TEST_TMPDIR/q.md" <<Q
## Question

$lead $Step run $R still found blocking findings. Grant three more rounds, override and advance, or abort?

## Impediment

Per run, from the round lines: $(_rounds "$step").
Fixes: $(_git "$SRC" log -1 --format='%h %s').
Open findings: blocker 1.

## Options

- \`a\` (recommended) [grant: $step +3] Grant three more rounds: the checker re-checks the fixed HEAD.
- \`b\` Override: log the open findings, mark $step done and advance. Preship still checks the reports.
- \`c\` Abort $step.

## Evidence

${ev%$'\n'}
Q
}

# _atq <kind> <step> <Step>: an at-once question (ac, approach, unclassified).
_atq() {
  local opts
  case "$1" in
    ac) opts='- `a` (recommended) Apply the stated change and continue.'$'\n''- `b` Abort '"$2"'.' ;;
    approach) opts='- `a` Keep the approach: the finding does not count, and '"$2"' continues.'$'\n''- `b` (recommended) Abort '"$2"'; the plan is revised first.' ;;
    unclassified) opts='- `a` (recommended) BLOCKING.'$'\n''- `b` MAJOR.'$'\n''- `c` MINOR.'$'\n''- `d` Abort '"$2"'.' ;;
  esac
  cat > "$BATS_TEST_TMPDIR/q.md" <<Q
## Question

$3 run 1 found a finding the session may not decide ($1): blocker 1. Decide it?

## Impediment

blocker 1, f.sh:1.

## Options

$opts

## Evidence

analysis/$TODAY-$2-run1.md
Q
}

# _hold <step> [<rc>]: hold.sh, unattended, on $BATS_TEST_TMPDIR/q.md.
_hold() {
  DEVAGENT_UNATTENDED=1 run "$S/hold.sh" toy Issue-7 --step "$1" --reason "$1 needs the operator" --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq "${2:-0}" ] || { echo "hold rc=$status out=$output" >&2; return 1; }
}
# _ihold <step>: hold.sh, interactive (exit 3, the open record).
_ihold() {
  run env -u DEVAGENT_UNATTENDED "$S/hold.sh" toy Issue-7 --step "$1" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ] || { echo "hold rc=$status out=$output" >&2; return 1; }
}

_answer() { run --separate-stderr env -u DEVAGENT_UNATTENDED "$S/answer.sh" "$@"; }
_door() { run --separate-stderr "$S/answer-for-step.sh" toy Issue-7 "$1" --blocking; }
# _acted <step> <NN> <option> [<suffix>]: the acted-on entry, by the loop document's form.
_acted() { "$S/checklist-log.sh" "$D" "$1" "acted on question $2 ($3)${4:+ $4}"; }

# _redsuffix <B>: the ending every redmr acted-on entry takes, read from the loop document.
_redsuffix() {
  local f
  f="$(tr -s '[:space:]' ' ' < "$PLUGIN_ROOT/docs/fix-recheck-rounds.md" | grep -oE 'Every redmr acted-on entry[^.]*ends `[^`]*`' | grep -oE '`[^`]*`$' | tr -d '`')"
  [ -n "$f" ] || { echo "no redmr suffix rule in the loop document" >&2; return 1; }
  printf '%s' "${f//<B>/$1}"
}

# _usual <step> <B> [<M>] [<note>]: the step's usual log line (R8).
_usual() {
  if [ "$1" = redmr ]; then
    "$S/checklist-log.sh" "$D" redmr "Red-team: $2 blocking, ${3:-0} major, 0 minor, 1 info (template: templates/redteam_mr.md); note: ${4:-}"
  else
    "$S/checklist-log.sh" "$D" review "Review: $(( $2 + 1 )) findings ($2 blocking, 0 nits); see analysis/$TODAY-review-run1.md; note: ${4:-}"
  fi
}

# _trip <step> <run> [<prev>]: one tripped run of B=1 (redmr: and one MAJOR),
# adopted, recorded and logged; the fix is the caller's. Leaves record's status.
_trip() {
  local step="$1" run="$2" prev="${3-}" kind=full rc
  local -a led=()
  if [ -n "$prev" ]; then
    kind=recheck led=('- P1: open - still breaks')
    if [ "$step" = redmr ]; then led=('- P1: open blocking - still breaks' '- P2: open major - still'); fi
  fi
  if [ "$step" = redmr ]; then _mrep "$(_cand redmr "$run")" subagent 1 1 0 "${led[@]}"; else _rrep "$(_cand review "$run")" subagent 1 "${led[@]}"; fi
  _adopt "$step" "$run" subagent "$kind" $prev || { echo "run $run: not adopted" >&2; return 1; }
  _record "$step" "$LB" "$LM"
  rc="$status"
  _usual "$step" "$LB" "$LM"
  status="$rc"
}

# _three <step>: three tripped runs, a fix after each of the first two; the
# third record exits 3 and its fix is committed before the hold.
_three() {
  local r prev=""
  for r in 1 2 3; do
    _trip "$1" "$r" $prev
    if [ "$r" -lt 3 ]; then
      [ "$status" -eq 0 ] || { echo "run $r: rc=$status" >&2; return 1; }
      _fix "fix $r"
    fi
    prev="$(_name "$1" "$r")"
  done
  [ "$status" -eq 3 ] || { echo "run 3: rc=$status" >&2; return 1; }
  _fix "fix 3"
}

# _cur: the checklist's current step number.
_cur() { ( _lib; checklist_current_step "$CK" ); }

# _detect <fn>: statusreport-detect.py's <fn> on Issue-7.
_detect() {
  python3 - "$PLUGIN_ROOT/scripts/lib/statusreport-detect.py" "$1" "$D" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("srd", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(getattr(m, sys.argv[2])(sys.argv[3]))
PY
}

@test "review: 1 blocking writes the tripped line, a signed-off fix, and a re-check of run 1's report over <commit>..HEAD; nothing is asked" {
  local c1
  c1="$(_head)"
  _rrep "$(_cand review 1)" subagent 1
  _adopt review 1 subagent full
  [ "$LB" = 1 ]
  _record review "$LB"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "run=1 rounds=1 allowance=3" ]
  grep -qE "^- [0-9-]+ [0-9:]+  round: review run 1; tripped; rounds 1/3; subject [0-9a-f]{64}; 1 blocking; head $c1\$" "$CK"
  _usual review 1
  _fix "quote the path"
  _git "$SRC" log -1 --format=%B | grep -q '^Signed-off-by: '
  _status review
  [ "$output" = "run=1 rounds=1 allowance=3 next_run=2 kind=recheck prev_head=$c1" ]
  run "$S/redraft.sh" toy Issue-7 --ancestor "$c1"
  [ "$output" = ancestor=yes ]
  [ "$(_git "$SRC" rev-list --count "$c1..HEAD")" -eq 1 ]
  _rrep "$(_cand review 2)" subagent 0 '- P1: resolved by the fix'
  _adopt review 2 subagent recheck "$(_name review 1)"
  [ -f "$(_name review 2)" ]
  _record review "$LB"
  [ "$output" = "run=2 rounds=1 allowance=3" ]
  [ ! -e "$D/questions" ]
}

@test "review: a ## Blocking header without a count line is archived and re-dispatched, with no round line; an inline one is not adopted" {
  local ctx
  for ctx in subagent inline; do
    printf 'context: %s\nmodel: fable\n\n# Code review\n\n## Blocking\n- f.sh:1 breaks\n- f.sh:2 too\n\nVerdict: FIX-BEFORE-SHIP\n' "$ctx" > "$(_cand review 1)"
    run _adopt review 1 "$ctx" full
    [ "$status" -eq 1 ]
    [ ! -e "$(_name review 1)" ]
  done
  [ -f "$D/analysis/rejected/$TODAY-review-attempt1.md" ]
  [ -f "$D/analysis/rejected/$TODAY-review-attempt2.md" ]
  run grep -c '  round: ' "$CK"
  [ "$output" = 0 ]
  # The re-dispatch takes the same staging name and is adopted.
  _rrep "$(_cand review 1)" subagent 1
  _adopt review 1 subagent full
  [ -f "$(_name review 1)" ]
}

@test "review: only Important findings record clean" {
  _rrep "$(_cand review 1)" subagent 0
  _adopt review 1 subagent full
  [ "$LB" = 0 ]
  _record review "$LB"
  [ "$status" -eq 0 ]
  grep -qE '  round: review run 1; clean; rounds 0/3; subject [0-9a-f]{64}; 0 blocking; head [0-9a-f]{40}$' "$CK"
  _status review
  [ "$output" = "run=1 rounds=0 allowance=3 next_run=2 kind=full" ]
}

@test "review: an adopted inline report that trips writes a round line; a crashed attempt writes none" {
  # A crashed attempt returned no report: no candidate, nothing adopted, nothing recorded.
  _status review
  [ "$output" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ]
  _rrep "$(_cand review 1)" inline 2
  _adopt review 1 inline full
  _record review "$LB"
  [ "$output" = "run=1 rounds=1 allowance=3" ]
  grep -qE '  round: review run 1; tripped; .*; 2 blocking; head ' "$CK"
}

@test "redmr: 1 blocking trips with both counts; 0 blocking, 1 major records clean and the step advances" {
  _ckr redmr
  _mrep "$(_cand redmr 1)" subagent 1 2
  _adopt redmr 1 subagent full
  [ "$LB" = 1 ]
  [ "$LM" = 2 ]
  [ "$LU" = 0 ]
  _record redmr "$LB" "$LM"
  [ "$status" -eq 0 ]
  grep -qE '  round: redmr run 1; tripped; rounds 1/3; subject [0-9a-f]{64}; 1 blocking, 2 major; head [0-9a-f]{40}$' "$CK"
  # A fresh issue: 0 blocking and 1 major is a clean run.
  _ckr redmr
  rm -f "$D"/analysis/*redmr-run*
  _mrep "$(_cand redmr 1)" subagent 0 1
  _adopt redmr 1 subagent full
  _record redmr "$LB" "$LM"
  grep -qE '  round: redmr run 1; clean; rounds 0/3; subject [0-9a-f]{64}; 0 blocking, 1 major; head ' "$CK"
  "$S/checklist-mark.sh" --by-name "$D" redmr x > /dev/null
  [ "$(_cur)" = 17 ]
}

@test "cap: the third tripped run exits 3, the fix is committed, and the question's counts equal the round lines" {
  _three review
  [ "$(_git "$SRC" log -1 --format=%s)" = "fix: fix 3" ]
  _capq review Review "Review has used its allowed rounds." 3
  grep -qxF 'Per run, from the round lines: run 1: 1 blocking; run 2: 1 blocking; run 3: 1 blocking.' "$BATS_TEST_TMPDIR/q.md"
  _hold review 0
  [ -f "$D/STUCK" ]
  _rows "$CK" | grep -qxF -- '- [?] 15. review'
}

@test "after the hold an unpinned next reports No active issue and a pinned next exits operator-question" {
  _three review
  _capq review Review "Review has used its allowed rounds." 3
  _hold review 0
  DEVAGENT_ACTIVE_PROJECT=toy DEVAGENT_ACTIVE_ISSUE=Issue-7 run --separate-stderr "$S/next.sh" toy
  [ "$status" -eq "$OQ" ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  run --separate-stderr "$S/next.sh" toy
  [ "$status" -ne 0 ]
  [[ "$stderr" == *"No active issue for project 'toy'"* ]]
}

@test "recheck: a report that leaves out a previous finding is not adopted" {
  _trip review 1
  _fix one
  _rrep "$(_cand review 2)" subagent 0
  run _adopt review 2 subagent recheck "$(_name review 1)"
  [ "$status" -eq 1 ]
  [ ! -e "$(_name review 2)" ]
  _ckr redmr
  _trip redmr 1
  _fix two
  # P2, the MAJOR, is left out.
  _mrep "$(_cand redmr 2)" subagent 0 0 0 '- P1: resolved'
  run _adopt redmr 2 subagent recheck "$(_name redmr 1)"
  [ "$status" -eq 1 ]
  [ ! -e "$(_name redmr 2)" ]
}

@test "end to end: three trips, hold, grant, resume: run 4 is a re-check and record prints rounds=4 allowance=6, exit 0" {
  _three review
  _capq review Review "Review has used its allowed rounds." 3
  _hold review 0
  _answer toy Issue-7 01 a
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -qE '^- [0-9-]+ [0-9:]+  grant: review \+3 \(question 01\)$' "$CK"
  _door review
  [ "$output" = "$D/questions/01-review.md"$'\t'a ]
  _acted review 01 a
  _status review
  [[ "$output" == "run=3 rounds=3 allowance=6 next_run=4 kind=recheck prev_head="* ]]
  _trip review 4 "$(_name review 3)"
  [ "$status" -eq 0 ] || { echo "rc=$status" >&2; return 1; }
  grep -qE '  round: review run 4; tripped; rounds 4/6; ' "$CK"
}

@test "interactive: hold.sh exits 3 with the open record and the in-session answer writes the grant" {
  _three review
  _capq review Review "Review has used its allowed rounds." 3
  _ihold review
  [ "$output" = "$D/questions/01-review.md" ]
  [ ! -e "$D/STUCK" ]
  _answer toy Issue-7 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -qE '^- [0-9-]+ [0-9:]+  grant: review \+3 \(question 01\)$' "$CK"
  _status review
  [[ "$output" == "run=3 rounds=3 allowance=6 next_run=4 kind=recheck prev_head="* ]]
}

@test "override: the usual line with the note, the step done, and next goes on to the next row" {
  _three review
  _capq review Review "Review has used its allowed rounds." 3
  _ihold review
  _answer toy Issue-7 01 b --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  _door review
  [ "$output" = "$D/questions/01-review.md"$'\t'b ]
  _usual review 1 0 "overridden by operator answer 01: blocker 1"
  "$S/checklist-mark.sh" --by-name "$D" review x > /dev/null
  _acted review 01 b
  grep -qF 'note: overridden by operator answer 01: blocker 1' "$CK"
  _rows "$CK" | grep -qxF -- '- [x] 15. review'
  [ "$(_cur)" = 16 ]
  run grep -c '  grant: ' "$CK"
  [ "$output" = 0 ]
}

@test "abort: the step is [!] with the step and run in STUCK" {
  _three review
  _capq review Review "Review has used its allowed rounds." 3
  _ihold review
  _answer toy Issue-7 01 c --in-session
  run "$S/checklist-stuck.sh" --name review "$D" "operator aborted at review run 3"
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output" >&2; return 1; }
  _acted review 01 c
  _rows "$CK" | grep -qxF -- '- [!] 15. review'
  grep -qF 'operator aborted at review run 3' "$D/STUCK"
}

@test "at-once abort: --retire takes the held report away, so the start after the rework dispatches a full run and records the head it read" {
  local h
  _rrep "$(_cand review 1)" subagent 1
  _adopt review 1 subagent full
  _atq approach review Review
  _ihold review
  _answer toy Issue-7 01 b --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  # Every abort: retire, then stuck.
  run --separate-stderr "$S/redraft.sh" toy Issue-7 --retire review
  [ "$status" -eq 0 ] || { echo "retire rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/analysis/rejected/$TODAY-review-run1-retired1.md" ]
  [ ! -e "$(_name review 1)" ]
  run "$S/checklist-stuck.sh" --name review "$D" "operator aborted at review run 1"
  [ "$status" -eq 0 ] || { echo "stuck rc=$status out=$output" >&2; return 1; }
  _acted review 01 b
  # The plan is revised and the code reworked; the operator unsticks the step.
  run "$S/checklist-unstuck.sh" --pending "$D"
  [ "$status" -eq 0 ] || { echo "unstuck rc=$status out=$output" >&2; return 1; }
  printf 'a different approach\n' > "$SRC/f.sh"
  _git "$SRC" commit -q -s -am rework
  h="$(_head)"
  # R4.1 does not apply: no adopted report of next_run is on disk.
  _status review
  [ "$output" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ]
  [ -z "$(find "$D/analysis" -maxdepth 1 -name '*-review-run1.md')" ]
  # A fresh full run of the reworked code is adopted and recorded at that head.
  _rrep "$(_cand review 1)" subagent 0
  _adopt review 1 subagent full
  [ "$LB" = 0 ]
  _record review 0
  [ "$status" -eq 0 ] || { echo "record rc=$status err=$stderr" >&2; return 1; }
  grep -qE "  round: review run 1; clean; rounds 0/3; .*; head $h\$" "$CK"
}

@test "no change: a devdoc-only commit, and no commit, each make record exit 4; the question leads with that" {
  # The devdoc lives inside the source repository: its commits are not the fix.
  local dd="$SRC/devdoc"
  mkdir -p "$dd"
  mv "$D" "$dd/Issue-7"
  D="$dd/Issue-7" CK="$dd/Issue-7/checklist.md"
  cat > "$DA_HOME/config.toml" <<EOF
[project.toy]
source_dir = "$SRC"
devdoc_dir = "$dd"
EOF
  _tset issue_dir "\"$D\""
  _trip review 1
  [ "$status" -eq 0 ] || { echo "run 1: rc=$status" >&2; return 1; }
  _git "$SRC" add devdoc
  _git "$SRC" commit -q -s -m "devdoc only"
  _trip review 2 "$(_name review 1)"
  [ "$status" -eq 4 ] || { echo "devdoc-only: rc=$status" >&2; return 1; }
  grep -qE '  round: review run 2; tripped; .*; unchanged; head ' "$CK"
  _trip review 3 "$(_name review 2)"
  [ "$status" -eq 4 ] || { echo "no commit: rc=$status" >&2; return 1; }
  _capq review Review "The fixes for the previous round made no change." 3
  _hold review 0
  grep -qF 'The fixes for the previous round made no change.' "$D/STUCK"
}

@test "at once: an AC or scope finding holds with no round line" {
  _rrep "$(_cand review 1)" subagent 1
  _adopt review 1 subagent full
  _atq ac review Review
  _hold review 0
  run grep -c '  round: ' "$CK"
  [ "$output" = 0 ]
  _status review
  [ "$output" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ]
  [ -f "$(_name review 1)" ]
}

@test "at once: an approach finding holds with no round line, in review and in redmr" {
  local step Step
  for step in review redmr; do
    Step="${step^}"
    _ckr "$step"
    rm -rf "$D/questions" "$D/STUCK"
    if [ "$step" = redmr ]; then _mrep "$(_cand redmr 1)" subagent 1 0; else _rrep "$(_cand review 1)" subagent 1; fi
    _adopt "$step" 1 subagent full
    _atq approach "$step" "$Step"
    _ihold "$step"
    run grep -c "  round: $step " "$CK"
    [ "$output" = 0 ]
  done
}

@test "at once: an unclassified redmr finding holds; after the answer the held report is recorded, classed, with no second candidate" {
  _ckr redmr
  _mrep "$(_cand redmr 1)" subagent 0 1 1
  _adopt redmr 1 subagent full
  [ "$LU" = 1 ]
  _atq unclassified redmr Redmr
  _ihold redmr
  run grep -c '  round: ' "$CK"
  [ "$output" = 0 ]
  _answer toy Issue-7 01 a --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  # R4: the adopted report of next_run is on disk: no dispatch.
  _status redmr
  [ "$output" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ]
  [ -f "$(_name redmr 1)" ]
  _acted redmr 01 a "classed B=1 M=1; 1 blocking open"
  _door redmr
  [ -z "$output" ]
  _record redmr 1 1
  [ "$status" -eq 0 ]
  grep -qE '  round: redmr run 1; tripped; rounds 1/3; .*; 1 blocking, 1 major; head ' "$CK"
  [ "$(find "$D/analysis" -name '*-redmr-run*' | wc -l)" -eq 1 ]
}

@test "failed_redteam reads the Red-team line and ignores round: redmr lines" {
  _ckr redmr
  _trip redmr 1
  run _detect failed_redteam
  [ "$output" = True ]
  _fix one
  _mrep "$(_cand redmr 2)" subagent 0 0 0 '- P1: resolved' '- P2: resolved'
  _adopt redmr 2 subagent recheck "$(_name redmr 1)"
  _record redmr "$LB" "$LM"
  _usual redmr 0 0
  run _detect failed_redteam
  [ "$output" = False ]
  # A round line after the Red-team line does not change it.
  run "$S/checklist-round.sh" "$D" redmr record --tripped --repo "$SRC" --note "final suite red (bats notok=1, pytest failed=0 errors=0)"
  grep -qE '  round: redmr run 3; tripped; ' "$CK"
  run _detect failed_redteam
  [ "$output" = False ]
}

@test "a red final suite run is a round without a report, and the next run is a re-check" {
  _ckr redmr
  _mrep "$(_cand redmr 1)" subagent 0 1
  _adopt redmr 1 subagent full
  _record redmr "$LB" "$LM"
  _usual redmr 0 1
  "$S/checklist-log.sh" "$D" redmr "final suite run red at $(_head | cut -c1-7) (bats: 10 ok, 1 not ok; pytest: 5 passed); step 16 not advanced"
  _record redmr 1 0 "final suite red (bats notok=1, pytest failed=0 errors=0)"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -qE '  round: redmr run 2; tripped; rounds 1/3; .*; final suite red \(bats notok=1, pytest failed=0 errors=0\); head ' "$CK"
  [ -z "$(find "$D/analysis" -name '*-redmr-run2*')" ]
  _status redmr
  [[ "$output" == "run=2 rounds=1 allowance=3 next_run=3 kind=recheck prev_head="* ]]
  _rows "$CK" | grep -qxF -- '- [~] 16. redmr'
}

@test "a legacy -redmr-r1.md is never taken for an adopted report" {
  _ckr redmr
  printf 'legacy\n' > "$D/analysis/2026-07-01-redmr-r1.md"
  printf 'legacy\n' > "$D/analysis/2026-07-01-redmr.md"
  _status redmr
  [ "$output" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ]
  _mrep "$(_cand redmr 1)" subagent 0 0
  _dispatch redmr
  run "$S/redraft.sh" toy Issue-7 --adopt "$(_cand redmr 1)" 1 pass
  [ "$status" -eq 0 ]
  [ "$output" = "$(_name redmr 1)" ]
}

@test "a re-check after a keep-the-approach answer does not count the ruled-out finding" {
  local step Step
  for step in review redmr; do
    Step="${step^}"
    _ckr "$step"
    rm -rf "$D/questions" "$D/STUCK"
    # Run 1: two blocking findings; P1 is the approach finding.
    if [ "$step" = redmr ]; then _mrep "$(_cand redmr 1)" subagent 2 0; else _rrep "$(_cand review 1)" subagent 2; fi
    _adopt "$step" 1 subagent full
    _atq approach "$step" "$Step"
    _ihold "$step"
    _answer toy Issue-7 01 a --in-session
    [ "$status" -eq 0 ] || { echo "$step: rc=$status err=$stderr" >&2; return 1; }
    if [ "$step" = redmr ]; then _acted redmr 01 a "resolved B=1 M=0; 1 blocking open"; else _acted review 01 a "resolved B=1"; fi
    _record "$step" 1 0
    [ "$status" -eq 0 ]
    _fix "fix $step"
    # The re-check ledgers the ruled-out finding as resolved by the answer.
    if [ "$step" = redmr ]; then
      _mrep "$(_cand redmr 2)" subagent 0 0 0 '- P1: resolved by answer 01' '- P2: resolved'
    else
      _rrep "$(_cand review 2)" subagent 0 '- P1: resolved by answer 01' '- P2: resolved'
    fi
    _adopt "$step" 2 subagent recheck "$(_name "$step" 1)"
    [ "$LB" = 0 ]
    _record "$step" 0 0
    grep -qE "  round: $step run 2; clean; " "$CK"
  done
}

@test "a red final run after an mr.md-only fix is fixed and re-checked, not held as no change" {
  _ckr redmr
  _trip redmr 1
  [ "$status" -eq 0 ]
  # The finding was about the MR body: fixed in mr.md, no commit.
  printf 'the corrected claim\n' >> "$D/mr.md"
  _mrep "$(_cand redmr 2)" subagent 0 0 0 '- P1: resolved' '- P2: resolved'
  _adopt redmr 2 subagent recheck "$(_name redmr 1)"
  _record redmr 0 0
  # 7b is red at the same tree: record says no change (4) ...
  _record redmr 1 0 "final suite red (bats notok=1, pytest failed=0 errors=0)"
  [ "$status" -eq 4 ]
  # ... but the previous tripped line was not a red run, so it is handled as 0.
  local prev
  prev="$(grep -E '  round: redmr run [0-9]+; tripped;' "$CK" | tail -n 2 | head -n 1)"
  [[ "$prev" != *"final suite red"* ]]
  _fix "the failing test"
  _status redmr
  [[ "$output" == *"kind=recheck prev_head="* ]]
}

@test "override with a red final run does not mark step 16" {
  _ckr redmr
  _three redmr
  _capq redmr Redmr "Redmr has used its allowed rounds." 3
  _ihold redmr
  _answer toy Issue-7 01 b --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  # 7b runs first and is red: no mark; its red line, then a red-run round.
  "$S/checklist-log.sh" "$D" redmr "final suite run red at $(_head | cut -c1-7) (bats: 1 not ok; pytest: 3 passed); step 16 not advanced"
  _record redmr 1 0 "final suite red (bats notok=1, pytest failed=0 errors=0)"
  _rows "$CK" | grep -qxF -- '- [~] 16. redmr'
  grep -qE '  round: redmr run 4; tripped; .*final suite red' "$CK"
}

@test "worktree: two tripped runs with a fix commit in the recorded worktree do not exit 4" {
  local wt="$BATS_TEST_TMPDIR/wt"
  _git "$SRC" worktree add -q -b feat "$wt"
  _tset worktree_path "\"$wt\""
  [ "$(_repo_tree)" = "$(_native "$wt")" ]
  _trip review 1
  [ "$status" -eq 0 ]
  _fix "in the worktree" "$wt"
  _trip review 2 "$(_name review 1)"
  [ "$status" -eq 0 ] || { echo "rc=$status" >&2; return 1; }
  run grep -c '; unchanged; ' "$CK"
  [ "$output" = 0 ]
}

@test "a text answer to the cap question holds again quoting the text" {
  _three review
  _capq review Review "Review has used its allowed rounds." 3
  _ihold review
  printf 'Fix the quoting first, then ask me again.\n' > "$BATS_TEST_TMPDIR/text.txt"
  _answer toy Issue-7 01 --text-file "$BATS_TEST_TMPDIR/text.txt" --in-session
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  _door review
  [ "$output" = "$D/questions/01-review.md"$'\t'"(none)" ]
  _acted review 01 text
  run grep -c '  grant: ' "$CK"
  [ "$output" = 0 ]
  _capq review Review "Review has used its allowed rounds." 3
  sed -i 's/^Open findings: blocker 1\.$/Open findings: blocker 1. The operator wrote: "Fix the quoting first, then ask me again."/' "$BATS_TEST_TMPDIR/q.md"
  _ihold review
  [ "$output" = "$D/questions/02-review.md" ]
  grep -qF 'Fix the quoting first, then ask me again.' "$D/questions/02-review.md"
}

@test "failed_redteam is True after an acted-on entry with BLOCKING open, and after an override with B above 0" {
  _ckr redmr
  _usual redmr 0 1
  run _detect failed_redteam
  [ "$output" = False ]
  _acted redmr 01 a "classed B=1 M=1; 1 blocking open"
  run _detect failed_redteam
  [ "$output" = True ]
  # hold.sh's hold line carries no count, and does not hide the last one.
  "$S/checklist-log.sh" "$D" redmr "hold line written for question 02"
  run _detect failed_redteam
  [ "$output" = True ]
  _usual redmr 1 1 "overridden by operator answer 02: blocker 1"
  run _detect failed_redteam
  [ "$output" = True ]
  # The override's own acted-on entry is logged last, in the loop document's form.
  _acted redmr 02 "b$(_redsuffix 1)"
  run _detect failed_redteam
  [ "$output" = True ]
}

@test "the red final run's note, filled as redmr.md writes it, fits the counter at five-digit counts" {
  local t note
  t="$(grep -oE -- '--note "final suite red \([^"]*\)"' "$PLUGIN_ROOT/commands/redmr.md" | head -n 1)"
  [ -n "$t" ]
  note="${t#--note \"}"; note="${note%\"}"
  note="${note//<bats line>/bats: 99999/99999 notok=99999}"
  note="${note//<pytest line>/pytest: 99999 passed, 99999 failed, 99999 errors}"
  note="${note//<n>/99999}"; note="${note//<f>/99999}"; note="${note//<e>/99999}"
  [[ "$note" != *"<"* ]] || { echo "unfilled: $note" >&2; return 1; }
  _ckr redmr
  run --separate-stderr "$S/checklist-round.sh" "$D" redmr record --tripped --repo "$SRC" --note "$note"
  [ "$status" -eq 0 ] || { echo "rc=$status note=$note (${#note} bytes) err=$stderr" >&2; return 1; }
}

# ==== a report is tied to the tree its checker was dispatched at (#1315) =======
# The legs carry the issue's letters. They show what the scripts give each route
# of the loop document; that the prose makes the calls is pinned in
# tests/review-rounds-docs.bats.

# _dispatch <step>: R5's call before a dispatch.
_dispatch() { "$S/redraft.sh" toy Issue-7 --dispatching "$1" > /dev/null; }

# _heldc <step> <same|none|retired> <run>: the held check, and its answer.
_heldc() {
  run --separate-stderr "$S/redraft.sh" toy Issue-7 --held "$1"
  [ "$status" -eq 0 ] || { echo "held $1: rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "held=$2 run=$3" ] || { echo "held $1: want $2 run=$3, got $output" >&2; return 1; }
}

# _hold1 <step> <run> [<prev>]: a run dispatched and adopted, whose finding (an
# approach finding of review, an unclassified one of redmr) holds at once.
_hold1() {
  local step="$1" run="$2" prev="${3-}" kind=full
  local -a led=()
  if [ -n "$prev" ]; then
    kind=recheck led=('- P1: open - still breaks')
    if [ "$step" = redmr ]; then led=('- P1: open blocking - still breaks' '- P2: open major - still' '- N1: new unclassified - unsure 1'); fi
  fi
  _dispatch "$step"
  if [ "$step" = redmr ]; then _mrep "$(_cand redmr "$run")" subagent 1 1 1 "${led[@]}"; else _rrep "$(_cand review "$run")" subagent 1 "${led[@]}"; fi
  _adopt "$step" "$run" subagent "$kind" $prev || { echo "run $run: not adopted" >&2; return 1; }
  if [ "$step" = redmr ]; then _atq unclassified redmr Redmr; else _atq approach review Review; fi
  _ihold "$step"
}

# _reply <step> <NN>: the operator's `a`, and the acted-on entry it gets.
_reply() {
  _answer toy Issue-7 "$2" a --in-session
  [ "$status" -eq 0 ] || { echo "answer rc=$status err=$stderr" >&2; return 1; }
  if [ "$1" = redmr ]; then _acted redmr "$2" a "classed B=2 M=1; 2 blocking open"; else _acted review "$2" a "resolved B=0"; fi
}

# _nround <step>: how many round lines the step has.
_nround() { grep -c "  round: $1 run " "$CK" || true; }

# _line <text>: the number of the checklist's one line that holds <text>.
_line() {
  [ "$(grep -cF -- "$1" "$CK")" -eq 1 ] || { echo "not one line: $1" >&2; cat "$CK" >&2; return 1; }
  grep -nF -- "$1" "$CK" | cut -d: -f1
}

# _devdoc_inside: the devdoc lives inside the source repository, committed.
_devdoc_inside() {
  local dd="$SRC/devdoc"
  mkdir -p "$dd"
  mv "$D" "$dd/Issue-7"
  D="$dd/Issue-7" CK="$dd/Issue-7/checklist.md"
  printf '[project.toy]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' "$SRC" "$dd" > "$DA_HOME/config.toml"
  _tset issue_dir "\"$D\""
  _git "$SRC" add devdoc
  _git "$SRC" commit -q -s -m "devdoc"
}

@test "#1315 held (a): a hold at run 1 answered after a commit: the report is retired and status names a full run" {
  local step hold
  for step in review redmr; do
    _ckr "$step"
    rm -rf "$D/questions" "$D/analysis"; mkdir "$D/analysis"
    _hold1 "$step" 1
    _fix "by hand, during the $step hold"
    hold="$(_head)"
    _reply "$step" 01
    _heldc "$step" retired 1
    [ -f "$D/analysis/rejected/$TODAY-$step-run1-retired1.md" ]
    [ ! -e "$(_name "$step" 1)" ]
    [ "$(_nround "$step")" -eq 0 ]
    _status "$step"
    [ "$output" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ] || { echo "$output" >&2; return 1; }
    # The fresh run read the commit, and its round line says so.
    _dispatch "$step"
    _trip "$step" 1
    [ "$status" -eq 0 ] || { echo "$step: record rc=$status" >&2; return 1; }
    _status "$step"
    [ "$output" = "run=1 rounds=1 allowance=3 next_run=2 kind=recheck prev_head=$hold" ] || { echo "$output" >&2; return 1; }
  done
}

@test "#1315 held (b): run 1 recorded, a hold at run 2 answered after a commit: the re-check's range from run 1's head holds the commit" {
  local step h1 hold
  for step in review redmr; do
    _ckr "$step"
    rm -rf "$D/questions" "$D/analysis"; mkdir "$D/analysis"
    h1="$(_head)"
    _trip "$step" 1
    _fix "the fix of $step run 1"
    _hold1 "$step" 2 "$(_name "$step" 1)"
    _fix "by hand, during the $step hold"
    hold="$(_head)"
    _reply "$step" 01
    _heldc "$step" retired 2
    _status "$step"
    [ "$output" = "run=1 rounds=1 allowance=3 next_run=2 kind=recheck prev_head=$h1" ] || { echo "$output" >&2; return 1; }
    _git "$SRC" rev-list "$h1..HEAD" | grep -qxF "$hold"
    # The previous report is run 1's; the retired one is not in its place.
    [ "$(find "$D/analysis" -maxdepth 1 -name "*-$step-run*.md")" = "$(_name "$step" 1)" ]
  done
}

@test "#1315 held (c): a restart finds an unrecorded report and a moved tree, answered or not" {
  # Answered and logged, and the session ended before R7.
  _hold1 review 1
  _reply review 01
  _fix 'after the session ended'
  _door review
  [ -z "$output" ]
  _heldc review retired 1
  [ "$(_nround review)" -eq 0 ]
  # An interrupted run, with no question at all.
  _dispatch review
  _rrep "$(_cand review 1)" subagent 1
  _adopt review 1 subagent full
  _fix 'another'
  _heldc review retired 1
  [ -f "$D/analysis/rejected/$TODAY-review-run1-retired2.md" ]
  # A question still open: it goes with the report, and the door has nothing.
  _hold1 review 1
  _fix 'a third'
  _heldc review retired 1
  [ ! -e "$D/questions/02-review.md" ]
  _answer toy Issue-7 02 a --in-session
  [ "$status" -eq 2 ]
  _status review
  [ "$output" = "run=0 rounds=0 allowance=3 next_run=1 kind=full" ]
}

@test "#1315 held (d): an empty commit during the hold retires nothing" {
  _hold1 review 1
  _git "$SRC" commit -q -s --allow-empty -m empty
  _reply review 01
  _heldc review same 1
  _record review 0
  [ "$status" -eq 0 ]
  grep -qE "  round: review run 1; clean; .*; head $(_head)$" "$CK"
}

@test "#1315 held (e): with no commit, or no subject kept, the held report is recorded as today" {
  local step
  for step in review redmr; do
    _ckr "$step"
    rm -rf "$D/questions" "$D/analysis"; mkdir "$D/analysis"
    _hold1 "$step" 1
    _reply "$step" 01
    _heldc "$step" same 1
    # A report adopted before #1315 has no subject, whatever the tree did.
    rm "$D/analysis/$step.run1.subject"
    _fix "by hand, $step"
    _heldc "$step" none 1
    _record "$step" 1 1
    [ "$status" -eq 0 ]
    [ "$(_nround "$step")" -eq 1 ]
  done
}

@test "#1315 held (f): a devdoc-only commit, the devdoc inside the source repository, retires nothing" {
  _devdoc_inside
  _hold1 review 1
  # This issue's records, and a file of the devdoc outside its directory.
  printf 'wbs\n' > "$SRC/devdoc/WBS.md"
  _git "$SRC" add devdoc
  _git "$SRC" commit -q -s -m "devdoc only"
  _reply review 01
  _heldc review same 1
  # And a commit of the source beside it does.
  _fix 'by hand'
  _heldc review retired 1
}

@test "#1315 held (g): retires at run 1 and at run 2, each followed by later runs: every retire entry stands between its answer and the next round line" {
  local step n prev t
  for step in review redmr; do
    _ckr "$step"
    rm -rf "$D/questions" "$D/analysis"; mkdir "$D/analysis"
    _hold1 "$step" 1; _fix "hold 1, $step"; _reply "$step" 01; _heldc "$step" retired 1
    _dispatch "$step"; _trip "$step" 1; _fix "fix 1, $step"
    _hold1 "$step" 2 "$(_name "$step" 1)"; _fix "hold 2, $step"; _reply "$step" 02; _heldc "$step" retired 2
    _dispatch "$step"; _trip "$step" 2 "$(_name "$step" 1)"; _fix "fix 2, $step"
    _dispatch "$step"; _trip "$step" 3 "$(_name "$step" 2)"
    # The order R5's and R7's bounds read: an answer, its retire, then the next
    # round line. R5's list itself is prose, pinned in review-rounds-docs.bats.
    prev=0
    for t in "$step: acted on question 01 " "$step: run 1 retired, not recorded" "round: $step run 1; " \
             "$step: acted on question 02 " "$step: run 2 retired, not recorded" "round: $step run 2; " "round: $step run 3; "; do
      n="$(_line "$t")"
      [ "$n" -gt "$prev" ] || { echo "out of order: $t" >&2; cat "$CK" >&2; return 1; }
      prev="$n"
    done
  done
}

@test "#1315 held (h): a commit while the checker runs retires the report right after its adoption" {
  _dispatch review
  _fix 'while the checker runs'
  _rrep "$(_cand review 1)" subagent 1
  _adopt review 1 subagent full
  _heldc review retired 1
  # A lint reject, a commit, a re-dispatch: without a new subject the report is
  # retired, with one it is not.
  _dispatch review
  printf 'garbled\n' > "$(_cand review 1)"
  run _adopt review 1 subagent full
  [ "$status" -eq 1 ]
  _fix 'before the re-dispatch'
  _rrep "$(_cand review 1)" subagent 1
  _adopt review 1 subagent full
  _heldc review retired 1
  printf 'garbled\n' > "$(_cand review 1)"
  run _adopt review 1 subagent full
  _fix 'before another'
  _dispatch review
  _rrep "$(_cand review 1)" subagent 1
  _adopt review 1 subagent full
  _heldc review same 1
}
