#!/usr/bin/env bats
# tests/review-wave.bats — #669: scripts/review-wave.sh, the verbs of one review
# wave: mode and wait (step 15), next, pass and reopen (step 16). The source
# directory is a git repository; the wave lines and round lines are Log lines of
# the issue's checklist.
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

_rw() { run --separate-stderr "$RW" toy Issue-7 "$@"; }

# _ok <stdout>: the last run exited 0 and printed exactly <stdout>.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
_ok() {
  [ "$status" -eq 0 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ "$output" = "$1" ] || { printf 'want: %s\ngot:  %s\n' "$1" "$output" >&2; return 1; }
}

@test "mode: a tree with no HEAD commit is cannot tell, rc 1" {
  rm -rf "$SRC"
  mkdir -p "$SRC"
  _git "$SRC" init -q
  _rw mode
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == 'review-wave.sh: cannot tell: '* ]]
}

@test "mode: a well-formed id with no issue directory could not run, rc 1" {
  run --separate-stderr "$RW" toy Issue-99 mode
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == 'review-wave: COULD NOT RUN — '* ]]
  rm "$CK"
  _rw mode
  [ "$status" -eq 1 ]
  [[ "$stderr" == 'review-wave: COULD NOT RUN — '* ]]
}

@test "review-wave: usage errors refuse with rc 2 and write nothing" {
  local before; before="$(_snap)"
  local -a c
  for c in '' 'toy' 'toy Issue-7' 'toy Issue-7 mode extra' 'toy Issue-7 nosuch' 'toy Issue-7 range' \
           'toy Issue-7 mode --skip' 'toy Issue-7 --skip mode' 'toy Issue-7 mode --other' 'toy 7 mode'; do
    # shellcheck disable=SC2086  # word-split on purpose
    run --separate-stderr "$RW" $c
    [ "$status" -eq 2 ] || { echo "argv=[$c] rc=$status err=$stderr" >&2; return 1; }
    [ -z "$output" ]
    [[ "$stderr" == 'review-wave.sh: refused ('*'): '* ]] || { echo "argv=[$c] err=$stderr" >&2; return 1; }
  done
  run --separate-stderr "$RW" toy 7 mode
  [[ "$stderr" == 'review-wave.sh: refused (bad-issue): '* ]]
  [ "$(_snap)" = "$before" ]
}

# ==== the wave (#669) ==========================================================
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

@test "round_scan: ROUND_LAST_LINE is the scope's last run's Log line number" {
  _rec review 1
  _fix a
  _rec review 0
  _rec redmr 0
  local want got
  want="$(grep -n '  round: review run' "$CK" | tail -n 1 | cut -d: -f1)"
  got="$(bash -c 'for l in paths io config state active round; do source "$1/scripts/lib/$l.sh"; done
    round_scan "$2" review; echo "$ROUND_LAST_LINE"' _ "$PLUGIN_ROOT" "$CK")"
  [ -n "$want" ] && [ "$got" = "$want" ] || { echo "want=$want got=$got" >&2; return 1; }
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
  _next 'done'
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
  _next 'done'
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
  for v in mode next wait; do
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

@test "mode and next write nothing" {
  _wave1 1
  _rec redmr 1
  local before v; before="$(_snap)"
  for v in mode next; do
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

# _adopt1 <step> <run> <kind> [<prev>]: take the subject (R5, #1315), lint the
# candidate and adopt it.
_adopt1() {
  local c="$D/analysis/$TODAY-$1-run$2.candidate.md" pv=()
  if [ -n "${4-}" ]; then pv=(--prev "$4"); fi
  "$PLUGIN_ROOT/scripts/redraft.sh" toy Issue-7 --dispatching "$1" > /dev/null
  "$PLUGIN_ROOT/scripts/dispatch-lint.sh" "$c" subagent --class "$1" --kind "$3" "${pv[@]}" > /dev/null 2>&1
  "$PLUGIN_ROOT/scripts/redraft.sh" toy Issue-7 --adopt "$c" "$2" pass > /dev/null
}

@test "end to end: review waits, redmr runs, one joint pass, a forced re-check, done; preship reads every run" {
  _mode wave
  printf 'context: subagent\nmodel: fable\n\n# Code review\n\n## Summary\n0 blocking, 1 important, 0 minor\n\n### Important\n- concern 1: f.sh:1 misleads\n- it reads well otherwise\n' \
    > "$D/analysis/$TODAY-review-run1.candidate.md"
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
  _next 'done'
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

# ---- the joint fix pass (review and redmr run 1, 2026-12-18) -----------------

@test "next: a waiting review run at redmr's allowance answers triage ..., redmr run none, not hold cap; the cap holds after its pass" {
  _wave1 1
  _rec redmr 0
  _fix a; _pass
  _rw reopen
  [ "$status" -eq 0 ] || { echo "reopen rc=$status err=$stderr" >&2; return 1; }
  _rec review 1
  _rw wait
  _mk review x
  _next "dispatch recheck $(_rh redmr 1)"
  _rec redmr 0
  _fix b; _pass
  _rw reopen
  [ "$status" -eq 0 ] || { echo "reopen rc=$status err=$stderr" >&2; return 1; }
  # Review's third tripped run would be its cap; a grant keeps the rounds going.
  _grant review
  _rec review 1
  [ "$status" -eq 0 ]
  _rw wait
  _mk review x
  _next "dispatch recheck $(_rh redmr 2)"
  _rec redmr 0
  _fix c; _pass
  _next 'reopen review (review run 3 tripped)'
  _rw reopen
  _rec review 0
  _rw wait
  _mk review x
  # Three committed passes: redmr's forced re-check is at its allowance, and
  # review run 4 waits. A pass triages it first, also after a commit of it.
  _next 'triage review run 4, redmr run none'
  _fix d
  _next 'triage review run 4, redmr run none'
  _pass
  _next 'hold cap'
}

@test "reopen under an operator-question hold exits operator-question and changes nothing" {
  local oq; oq="$(bash -c 'source "$1"; trust_exit_code operator-question' _ "$PLUGIN_ROOT/scripts/lib/refusals.sh")"
  _wave1 1
  _rec redmr 0
  _fix a; _pass
  _next 'reopen review (review run 1 tripped)'
  _question_stuck redmr 16
  local before; before="$(_snap)"
  _rw reopen
  [ "$status" -eq "$oq" ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [[ "$stderr" == *'is held on an operator question; nothing was changed.'* ]]
  [ "$(_snap)" = "$before" ]
}

@test "reopen --skip is refused (not-reopen) with no wait line" {
  _rec review 0
  _mk review x
  local before; before="$(_snap)"
  _rw reopen --skip
  _refused_rw not-reopen 2 "$before"
}

@test "reopen --skip and pass --skip are refused while redmr is not the current step" {
  _rec review 1
  _rw wait
  [ "$status" -eq 0 ]
  local before; before="$(_snap)"
  _rw reopen --skip
  _refused_rw not-reopen 2 "$before"
  _rw pass --skip
  _refused_rw not-triage 2 "$before"
  [[ "$stderr" == *'no redmr run waiting for triage (run plain pass then)'* ]]
}

@test "reopen repeated prints already and writes nothing" {
  _wave1 1
  _rec redmr 0
  _fix a; _pass
  _rw reopen
  _ok 'wave: review re-opened: review run 1 tripped'
  local before; before="$(_snap)"
  _rw reopen
  _ok already
  [ "$(_snap)" = "$before" ]
}

@test "next: a foreign GIT_DIR in the environment does not change the answer" {
  _wave1 0
  _repo "$BATS_TEST_TMPDIR/other"
  _next 'dispatch full'
  # Another repository whose HEAD is not review's head.
  printf 'two\n' >> "$BATS_TEST_TMPDIR/other/f.sh"
  _git "$BATS_TEST_TMPDIR/other" commit -q -s -am other
  GIT_DIR="$BATS_TEST_TMPDIR/other/.git" _rw next
  _ok 'next: dispatch full'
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

# ---- a retired report in a wave (#1315) ----------------------------------------
# After a retire, `mode` or `next` names the fresh run, not checklist-round.sh's
# status. Neither script changed.

# _rep1 <step> <run>: a candidate with no blocking finding.
_rep1() {
  local f="$D/analysis/$TODAY-$1-run$2.candidate.md"
  if [ "$1" = redmr ]; then
    printf 'context: subagent\nmodel: fable\n\n# Red-team review\n\n## Summary\n0 blocking, 0 major, 0 minor, 1 info\n\n%s## Findings\n### [INFO] a note\nnothing to do\n\n## Chain analysis\nNo two findings combine.\n' "${3:+## Previous findings$'\n\n'}" > "$f"
  else
    printf 'context: subagent\nmodel: fable\n\n# Code review\n\n## Summary\n0 blocking, 1 important, 0 minor\n\n### Important\n- concern 1: f.sh:1 misleads\n- it reads well otherwise\n' > "$f"
  fi
}
# _heldw <step> <answer>: the held check's stdout.
_heldw() {
  run --separate-stderr "$PLUGIN_ROOT/scripts/redraft.sh" toy Issue-7 --held "$1"
  _ok "held=$2"
}

@test "#1315 held in a wave: redmr run 1 retired after a commit: next re-opens review; after an empty commit it is recorded and next says triage" {
  _wave1 0
  _mk redmr '~'
  _rep1 redmr 1
  _adopt1 redmr 1 full
  _git "$SRC" commit -q -s --allow-empty -m empty
  _heldw redmr 'same run=1'
  _fix 'during the hold'
  _heldw redmr 'retired run=1'
  _next 'reopen review (HEAD moved after review run 1)'
  # The same start with only an empty commit.
  _git "$SRC" reset -q --hard "$BASE"
  _ckw
  _wave1 0
  _mk redmr '~'
  _rep1 redmr 1
  _adopt1 redmr 1 full
  _git "$SRC" commit -q -s --allow-empty -m empty
  _heldw redmr 'same run=1'
  _rec redmr 0
  _next 'triage review run 1, redmr run 1'
}

@test "#1315 held in a wave: a retired forced re-check: next still says dispatch recheck from redmr's head while status says full" {
  local h
  _wave1 0
  _mk redmr '~'
  _rec redmr 0
  h="$(_rh redmr 1)"
  _fix 'the joint pass'
  _pass
  _next "dispatch recheck $h"
  _rep1 redmr 2 recheck
  "$PLUGIN_ROOT/scripts/redraft.sh" toy Issue-7 --dispatching redmr > /dev/null
  "$PLUGIN_ROOT/scripts/redraft.sh" toy Issue-7 --adopt "$D/analysis/$TODAY-redmr-run2.candidate.md" 2 pass > /dev/null
  _fix 'during the hold'
  _heldw redmr 'retired run=2'
  _next "dispatch recheck $h"
  run --separate-stderr "$CR" "$D" redmr status
  [[ "$output" == *'next_run=2 kind=full'* ]] || { echo "$output" >&2; return 1; }
}

@test "#1315 held in a wave: a retired review run: mode wave; back at a waiting run's tree, that run waits" {
  _rep1 review 1
  _adopt1 review 1 full
  _fix 'during the hold'
  _heldw review 'retired run=1'
  _mode wave
  # Run 1 is recorded here; run 2 is retired, and the operator takes the commit back.
  _rec review 0
  _mode 'wave, run 1 waits'
  _fix 'a commit'
  _rep1 review 2
  "$PLUGIN_ROOT/scripts/redraft.sh" toy Issue-7 --dispatching review > /dev/null
  "$PLUGIN_ROOT/scripts/redraft.sh" toy Issue-7 --adopt "$D/analysis/$TODAY-review-run2.candidate.md" 2 pass > /dev/null
  _git "$SRC" reset -q --hard HEAD~1
  _heldw review 'retired run=2'
  _mode 'wave, run 1 waits'
}
