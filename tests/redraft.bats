#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/redraft.bats — #929: scripts/redraft.sh, the re-draft of improve's
# fix-and-recheck loop (spec §5.2), and its three other forms: --save (copy the
# plan before a Task rewrite), --saved (does a completed re-draft cover the
# plan?) and --adopt (move a linted candidate report to its run's name).
# The round lines are written by hand here, never by the counter, so the
# re-draft and the counter never vouch for each other.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

RD="$PLUGIN_ROOT/scripts/redraft.sh"
CR="$PLUGIN_ROOT/scripts/checklist-round.sh"
S1=1111111111111111111111111111111111111111111111111111111111111111
S2=2222222222222222222222222222222222222222222222222222222222222222
T='- 2026-12-12 09:00  '

setup() {
  setup_tmp_devagent_home
  _toy
  unset DEVAGENT_UNATTENDED
  _ck "$(_rl 1 tripped 1 "$S1")"
  printf '%s\n' '# Plan' '' '## Tasks' '' '- Task 2: the copy' > "$D/imPlan.md"
  _tset last_step 4
  _tset last_step_name '"scope"'
  export DEVAGENT_DATE_OVERRIDE=2026-12-12
  TODAY="$DEVAGENT_DATE_OVERRIDE"
  P1="$D/analysis/$TODAY-imPlan-run1.md"
}
teardown() { teardown_tmp_devagent_home; }

# _rl <run> <tripped|clean> <rounds> <subject>: a hand-written improve round line.
_rl() { printf '%sround: improve run %s; %s; rounds %s/3; subject %s; 14 bugs\n' "$T" "$1" "$2" "$3" "$4"; }

# _ck <log line>...: Issue-7's checklist, one revision block (research and
# spike skipped, improve in progress) whose Log holds exactly those lines.
_ck() {
  cat > "$CK" <<'EOF'
# Issue-7 — Workflow checklist

Template: standard
Active revision: 1

## Revision 1

- [x]  0. pull
- [-]  1. research
- [x]  2. draft
- [-]  3. spike
- [x]  4. scope
- [~]  5. improve
- [ ]  6. prune
- [ ]  7. tighten

## Log
EOF
  [ "$#" -eq 0 ] || printf '%s\n' "$@" >> "$CK"
}

_rd() { run --separate-stderr "$RD" toy Issue-7 "$@"; }

# _sget <key>: Issue-7's state value, read as the scripts read it.
_sget() {
  bash -c 'for l in paths io config state active; do source "$1/scripts/lib/$l.sh"; done; state_ctx_get toy "$2" Issue-7' \
    _ "$PLUGIN_ROOT" "$1"
}

# _refused <id> <snap>: the last run exited 2 with the refusal line of <id>,
# printed nothing on stdout, and wrote nothing.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
_refused() {
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == "redraft.sh: refused ($1): "* ]] || { echo "err=$stderr" >&2; return 1; }
  [ -z "$output" ] || { echo "out=$output" >&2; return 1; }
  [ "$(_snap)" = "$2" ] || { echo "something was written" >&2; return 1; }
}

# _redraft_lines: the Log's redraft lines.
_redraft_lines() { grep -cE '^- [0-9-]+ [0-9:]+  redraft: ' "$CK" || true; }

# _three: the draft, scope and improve rows.
_three() { _rows "$CK" | grep -E ' (draft|scope|improve)$'; }
PENDING="$(printf '%s\n' '- [ ]  2. draft' '- [ ]  4. scope' '- [ ]  5. improve')"

@test "redraft: saves the plan, sets draft, scope and improve pending, leaves research and spike, clears the step pointer" {
  local research spike
  research="$(grep -F '1. research' "$CK")" spike="$(grep -F '3. spike' "$CK")"
  _rd
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$P1" ]
  cmp "$P1" "$D/imPlan.md"
  [ "$(_three)" = "$PENDING" ]
  [ "$(grep -F '1. research' "$CK")" = "$research" ]
  [ "$(grep -F '3. spike' "$CK")" = "$spike" ]
  [ "$(_rows "$CK" | grep -c '^- \[x\]')" -eq 1 ]
  [ "$(_sget last_step)" = 0 ]
  [ "$(_sget last_step_name)" = "" ]
  # One state transaction, carrying both keys (--clear-comments has its own, #751).
  [ "$(grep 'state_ctx_set_many' "$RD" | grep -c 'last_step')" -eq 1 ]
  grep -q 'state_ctx_set_many .*int last_step 0 str last_step_name ""' "$RD"
  [ "$(tail -n 1 "$CK" | cut -c19-)" = "  redraft: run 1: plan saved as analysis/$TODAY-imPlan-run1.md; draft, scope and improve pending" ]
  run "$CR" "$D" improve status
  [ "$status" -eq 0 ]
  [ "$output" = "run=1 rounds=1 allowance=3 next_run=2 kind=full" ]
}

@test "redraft: refusals write nothing" {
  local before OQ
  OQ="$(bash -c 'source "$1"; trust_exit_code operator-question' _ "$PLUGIN_ROOT/scripts/lib/refusals.sh")"
  before="$(_snap)"
  run --separate-stderr "$RD" toy 7
  _refused bad-issue "$before"
  _rd --bogus
  _refused usage "$before"
  _rd --save --saved
  _refused usage "$before"
  _rd --adopt x 2
  _refused usage "$before"
  _rd --ancestor
  _refused usage "$before"
  _rd --tree --save
  _refused usage "$before"
  run --separate-stderr "$RD" toy
  _refused usage "$before"
  # no-plan: empty, then missing.
  : > "$D/imPlan.md"; before="$(_snap)"
  _rd
  _refused no-plan "$before"
  rm "$D/imPlan.md"; before="$(_snap)"
  _rd
  _refused no-plan "$before"
  printf 'plan\n' > "$D/imPlan.md"
  # no-row: a starter-tier block has no scope or improve row.
  printf '%s\n' '## Revision 1' '' '- [x]  2. draft' '- [~]  9. implement' '' '## Log' "$(_rl 1 tripped 1 "$S1")" > "$CK"
  before="$(_snap)"
  _rd
  _refused no-row "$before"
  # no-tripped-run: no round line, then a clean last line.
  _ck; before="$(_snap)"
  _rd
  _refused no-tripped-run "$before"
  _ck "$(_rl 1 tripped 1 "$S1")" "$(_rl 2 clean 1 "$S2")"; before="$(_snap)"
  _rd
  _refused no-tripped-run "$before"
  # A question STUCK: the operator-question code, nothing on stdout.
  _ck "$(_rl 1 tripped 1 "$S1")"
  _question_stuck improve 5
  before="$(_snap)"
  _rd
  [ "$status" -eq "$OQ" ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
  # A stall: a [!] row and a STUCK that is no question.
  printf 'a reason\n' > "$D/STUCK"
  sed -i 's/^- \[~\]  5\. improve$/- [!]  5. improve/' "$CK"
  before="$(_snap)"
  _rd
  _refused stalled "$before"
}

@test "redraft: bad-issue, no-issue-dir and not-current refuse with _snap equal" {
  local before tok
  before="$(_snap)"
  for tok in ./Issue-7 Issue.7 42 ''; do
    run --separate-stderr "$RD" toy "$tok"
    if [ -z "$tok" ]; then _refused usage "$before"; else _refused bad-issue "$before"; fi
  done
  run --separate-stderr "$RD" toy Issue-9
  _refused no-issue-dir "$before"
  # After answer c improve is done and prune is current: a stray call refuses.
  sed -i -e 's/^- \[~\]  5\. improve$/- [x]  5. improve/' "$CK"
  before="$(_snap)"
  _rd
  _refused not-current "$before"
  _rd --save
  _refused not-current "$before"
}

@test "redraft: only the active block" {
  cat > "$CK" <<EOF
## Revision 1

- [x]  2. draft
- [x]  4. scope
- [x]  5. improve
- [x]  6. prune

## Revision 2

- [x]  2. draft
- [x]  4. scope
- [~]  5. improve
- [ ]  6. prune

## Log
$(_rl 1 clean 0 "$S1")
${T}revise: revision 2 started, 1 comments to address
$(_rl 2 tripped 1 "$S2")
EOF
  local rev1
  rev1="$(sed -n '/^## Revision 1$/,/^## Revision 2$/p' "$CK")"
  _rd
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/analysis/$TODAY-imPlan-run2.md" ]
  [ "$(sed -n '/^## Revision 1$/,/^## Revision 2$/p' "$CK")" = "$rev1" ]
  [ "$(sed -n '/^## Revision 2$/,/^## Log$/p' "$CK" | _three_of)" = "$PENDING" ]
}

# _three_of: the draft, scope and improve rows of stdin.
_three_of() { grep -E '^- \[.\] +[0-9]+\. (draft|scope|improve)$'; }

@test "redraft: a second run writes nothing; an interrupted one is finished" {
  _rd
  [ "$status" -eq 0 ]
  local before; before="$(_snap)"
  _rd
  [ "$status" -eq 0 ]
  [ "$output" = "$P1" ]
  [ "$(_snap)" = "$before" ]
  [ "$(_redraft_lines)" -eq 1 ]
  # Interrupted after the copy and the draft mark: one run completes it.
  _ck "$(_rl 1 tripped 1 "$S1")"
  rm -f "$P1"
  mkdir -p "$D/analysis"
  cp "$D/imPlan.md" "$P1"
  sed -i 's/^- \[x\]  2\. draft$/- [ ]  2. draft/' "$CK"
  _rd
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$P1" ]
  [ "$(_redraft_lines)" -eq 1 ]
  [ "$(_three)" = "$PENDING" ]
  [ "$(find "$D/analysis" -type f | wc -l)" -eq 1 ]
}

@test "--saved: exit 0 only for a completed re-draft of the current plan" {
  local before
  before="$(_snap)"
  _rd --saved
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -n "$stderr" ]
  [ "$(_snap)" = "$before" ]
  _rd
  [ "$status" -eq 0 ]
  before="$(_snap)"
  _rd --saved
  [ "$status" -eq 0 ]
  [ "$output" = "$P1" ]
  [ "$(_snap)" = "$before" ]
  printf 'the new draft\n' >> "$D/imPlan.md"
  before="$(_snap)"
  _rd --saved
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "--saved exits 3 for an unfinished re-draft" {
  mkdir -p "$D/analysis"
  cp "$D/imPlan.md" "$P1"
  local before; before="$(_snap)"
  _rd --saved
  [ "$status" -eq 3 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [[ "$stderr" == *unfinished* ]]
  [ "$(_snap)" = "$before" ]
}

@test "redraft: a saved plan of the same run with other bytes is kept and the copy takes the -redraft name" {
  mkdir -p "$D/analysis"
  local old="$D/analysis/2026-12-01-imPlan-run1.md" rd="$D/analysis/$TODAY-imPlan-run1-redraft.md" sum
  printf 'the plan before the rewrite\n' > "$old"
  sum="$(sha256sum < "$old")"
  _rd
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$rd" ]
  cmp "$rd" "$D/imPlan.md"
  [ "$(sha256sum < "$old")" = "$sum" ]
  tail -n 1 "$CK" | grep -qF "plan saved as analysis/$TODAY-imPlan-run1-redraft.md;"
  _rd --saved
  [ "$status" -eq 0 ]
  [ "$output" = "$rd" ]
  # The short-circuit prints the path the Log line names.
  _rd
  [ "$status" -eq 0 ]
  [ "$output" = "$rd" ]
  # With the -redraft name taken by other bytes too: saved-differs.
  _ck "$(_rl 1 tripped 1 "$S1")"
  printf 'another plan\n' > "$rd"
  local before; before="$(_snap)"
  _rd
  _refused saved-differs "$before"
}

@test "redraft --save: a byte-exact copy, reused when identical, refused over other bytes" {
  local rows; rows="$(_rows "$CK")"
  local log; log="$(sed -n '/^## Log$/,$p' "$CK")"
  _rd --save
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$P1" ]
  cmp "$P1" "$D/imPlan.md"
  [ "$(_rows "$CK")" = "$rows" ]
  [ "$(sed -n '/^## Log$/,$p' "$CK")" = "$log" ]
  [ "$(_sget last_step_name)" = scope ]
  local before; before="$(_snap)"
  _rd --save
  [ "$status" -eq 0 ]
  [ "$output" = "$P1" ]
  [ "$(_snap)" = "$before" ]
  # The plan was rewritten: run 1's copy holds other bytes, under any date.
  printf 'a rewritten Task\n' >> "$D/imPlan.md"
  mv "$P1" "$D/analysis/2026-12-01-imPlan-run1.md"
  before="$(_snap)"
  _rd --save
  _refused saved-differs "$before"
}

@test "redraft --adopt: pass moves to the per-run name and refuses run-taken; reject archives" {
  mkdir -p "$D/analysis"
  local c="$D/analysis/$TODAY-improve-run2.candidate.md"
  printf 'report\n' > "$c"
  _rd --adopt "$c" 2 pass
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/analysis/$TODAY-improve-run2.md" ]
  [ ! -e "$c" ]
  [ "$(cat "$D/analysis/$TODAY-improve-run2.md")" = report ]
  # A second candidate of run 2 never replaces the adopted report.
  printf 'another\n' > "$c"
  local before; before="$(_snap)"
  _rd --adopt "$c" 2 pass
  _refused run-taken "$before"
  # reject: archived under the next attempt number.
  _rd --adopt "$c" 2 reject
  [ "$status" -eq 0 ]
  [ "$output" = "$D/analysis/rejected/$TODAY-improve-attempt1.md" ]
  [ "$(cat "$output")" = another ]
  printf 'third\n' > "$c"
  _rd --adopt "$c" 2 reject
  [ "$output" = "$D/analysis/rejected/$TODAY-improve-attempt2.md" ]
  # A candidate of another run, or not of the staging name, is refused.
  printf 'x\n' > "$D/analysis/$TODAY-improve-run3.candidate.md"
  printf 'x\n' > "$D/analysis/$TODAY-improve-run2.md.bak"
  before="$(_snap)"
  _rd --adopt "$D/analysis/$TODAY-improve-run3.candidate.md" 3 pass
  _refused candidate "$before"
  _rd --adopt "$D/analysis/$TODAY-improve-run3.candidate.md" 2 pass
  _refused candidate "$before"
  _rd --adopt "$D/analysis/$TODAY-improve-run2.md.bak" 2 pass
  _refused candidate "$before"
}

@test "redraft --adopt: run 1 needs no round line" {
  _ck
  mkdir -p "$D/analysis"
  printf 'report\n' > "$D/analysis/$TODAY-improve-run1.candidate.md"
  _rd --adopt "$D/analysis/$TODAY-improve-run1.candidate.md" 1 pass
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/analysis/$TODAY-improve-run1.md" ]
}

@test "redraft: a revision-2 re-draft keeps pending_comments_file" {
  mkdir -p "$D/revisions/r1"
  printf '### @alice\nnit\n' > "$D/revisions/r1/comments.md"
  _tset revision 2
  _tset pending_comments_file '""'
  cat > "$CK" <<EOF
## Revision 1

- [x]  2. draft
- [x]  4. scope
- [x]  5. improve

## Revision 2

- [x]  2. draft
- [x]  4. scope
- [~]  5. improve

## Log
${T}revise: revision 2 started, 1 comments to address
$(_rl 1 tripped 1 "$S1")
EOF
  _rd
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  # State is written by a native python under Git Bash, whose argv MSYS converts
  # to the C:/ form (as revise.sh's write is), so compare the native path.
  local got
  got="$(_sget pending_comments_file)"
  [ "$got" = "$(_native "$D/revisions/r1/comments.md")" ] || { echo "pending_comments_file=$got" >&2; return 1; }
  [ "$(_sget last_step_name)" = "" ]
}

# ---- #751: --clear-comments, the per-issue clear draft runs once the plan is written.

@test "redraft --clear-comments clears the issue's own key, not the top level" {
  _tset active_issue '"Issue-8"'
  _tset pending_comments_file '"/eight.md"'
  _tset context.Issue-7.pending_comments_file '"/seven.md"'
  _rd --clear-comments
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_sget pending_comments_file)" = "" ]
  [ "$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/toy.toml" pending_comments_file)" = /eight.md ]
}

@test "redraft --clear-comments clears the mirror of the active issue" {
  _tset pending_comments_file '"/seven.md"'
  _tset context.Issue-7.pending_comments_file '"/seven.md"'
  _rd --clear-comments
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_sget pending_comments_file)" = "" ]
  run grep -c 'seven\.md' "$DA_HOME/state/toy.toml"
  [ "$output" = 0 ]
}

@test "redraft --clear-comments with nothing pending writes nothing" {
  local before; before="$(_snap)"
  _rd --clear-comments
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_snap)" = "$before" ]
}

@test "redraft --clear-comments needs no plan and no improve run" {
  _ck
  rm -f "$D/imPlan.md"
  _tset context.Issue-7.pending_comments_file '"/seven.md"'
  _rd --clear-comments
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_sget pending_comments_file)" = "" ]
}

@test "redraft --clear-comments takes no second mode" {
  _tset context.Issue-7.pending_comments_file '"/seven.md"'
  local before; before="$(_snap)"
  _rd --clear-comments --tree
  _refused usage "$before"
  _rd --tree --clear-comments
  _refused usage "$before"
}

# ---- #930: --adopt for review and redmr, and the read-only --tree and --ancestor.

# _ckrev <step>: Issue-7's checklist with the docs-only rows (no scope or improve
# row), <step> in progress and the rows before it done; the Log holds the rest
# of the arguments.
_ckrev() {
  local cur="$1" s n mark seen=0; shift
  { printf '%s\n' '# Issue-7 — Workflow checklist' '' 'Template: docs-only' 'Active revision: 1' '' '## Revision 1' ''
    for s in '9 implement' '14 draftmr' '15 review' '16 redmr' '17 preship' '18 ship'; do
      n="${s%% *}" s="${s#* }"
      if [ "$s" = "$cur" ]; then mark='~' seen=1; elif (( seen )); then mark=' '; else mark=x; fi
      printf -- '- [%s] %2d. %s\n' "$mark" "$n" "$s"
    done
    printf '\n## Log\n'
    [ "$#" -eq 0 ] || printf '%s\n' "$@"; } > "$CK"
}

# _rrl <step> <run> <tripped|clean> <rounds>: a hand-written review or redmr round line.
_rrl() { printf '%sround: %s run %s; %s; rounds %s/3; subject %s; 1 blocking; head %s\n' "$T" "$1" "$2" "$3" "$4" "$S1" 1234567890abcdef1234567890abcdef12345678; }

@test "redraft --adopt: a review and a redmr candidate move to the per-run name; run-taken and not-current refuse" {
  local step c before
  mkdir -p "$D/analysis"
  for step in review redmr; do
    _ckrev "$step" "$(_rrl "$step" 1 tripped 1)"
    c="$D/analysis/$TODAY-$step-run2.candidate.md"
    printf '%s report\n' "$step" > "$c"
    _rd --adopt "$c" 2 pass
    [ "$status" -eq 0 ] || { echo "$step: rc=$status err=$stderr" >&2; return 1; }
    [ "$output" = "$D/analysis/$TODAY-$step-run2.md" ]
    [ ! -e "$c" ]
    [ "$(cat "$output")" = "$step report" ]
    printf 'another\n' > "$c"
    before="$(_snap)"
    _rd --adopt "$c" 2 pass
    _refused run-taken "$before"
    # The run's number is the step's own next run, not improve's.
    printf 'x\n' > "$D/analysis/$TODAY-$step-run3.candidate.md"
    before="$(_snap)"
    _rd --adopt "$D/analysis/$TODAY-$step-run3.candidate.md" 3 pass
    _refused candidate "$before"
    rm "$D/analysis/$TODAY-$step-run3.candidate.md"
    # The step is done: its candidate is refused.
    sed -i "s/^- \[~\] \(1[56]\)\. $step\$/- [x] \1. $step/" "$CK"
    before="$(_snap)"
    _rd --adopt "$c" 2 reject
    _refused not-current "$before"
    rm "$c"
  done
}

@test "redraft --adopt: a reject archives under the step's own slug, numbered from 1" {
  mkdir -p "$D/analysis/rejected"
  printf 'old\n' > "$D/analysis/rejected/2026-12-01-improve-attempt1.md"
  _ckrev review
  local c="$D/analysis/$TODAY-review-run1.candidate.md"
  printf 'garbled\n' > "$c"
  _rd --adopt "$c" 1 reject
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/analysis/rejected/$TODAY-review-attempt1.md" ]
  printf 'garbled again\n' > "$c"
  _rd --adopt "$c" 1 reject
  [ "$output" = "$D/analysis/rejected/$TODAY-review-attempt2.md" ]
  [ "$(cat "$output")" = 'garbled again' ]
}

@test "redraft --adopt: a checklist with a review row and no scope or improve row is accepted" {
  _ckrev redmr
  mkdir -p "$D/analysis"
  printf 'report\n' > "$D/analysis/$TODAY-redmr-run1.candidate.md"
  _rd --adopt "$D/analysis/$TODAY-redmr-run1.candidate.md" 1 pass
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/analysis/$TODAY-redmr-run1.md" ]
}

@test "redraft --adopt: a candidate of another step than the current one is refused" {
  local before f
  _ckrev review
  mkdir -p "$D/analysis"
  for f in redmr-run1 improve-run1; do printf 'x\n' > "$D/analysis/$TODAY-$f.candidate.md"; done
  printf 'x\n' > "$D/analysis/$TODAY-preship-run1.candidate.md"
  before="$(_snap)"
  _rd --adopt "$D/analysis/$TODAY-redmr-run1.candidate.md" 1 pass
  _refused not-current "$before"
  _rd --adopt "$D/analysis/$TODAY-improve-run1.candidate.md" 1 pass
  _refused not-current "$before"
  _rd --adopt "$D/analysis/$TODAY-preship-run1.candidate.md" 1 pass
  _refused candidate "$before"
}

@test "redraft --retire: the unrecorded report of the next run moves to rejected/, a recorded one stays, and a repeat prints nothing" {
  local before step
  mkdir -p "$D/analysis"
  for step in review redmr; do
    _ckrev "$step" "$(_rrl "$step" 1 tripped 1)"
    printf 'run 1\n' > "$D/analysis/2026-12-01-$step-run1.md"
    printf 'run 2, held\n' > "$D/analysis/$TODAY-$step-run2.md"
    _rd --retire "$step"
    [ "$status" -eq 0 ] || { echo "$step: rc=$status err=$stderr" >&2; return 1; }
    [ "$output" = "$D/analysis/rejected/$TODAY-$step-run2-retired1.md" ]
    [ "$(cat "$output")" = 'run 2, held' ]
    [ ! -e "$D/analysis/$TODAY-$step-run2.md" ]
    # The recorded run's report stays where it is.
    [ "$(cat "$D/analysis/2026-12-01-$step-run1.md")" = 'run 1' ]
    # Nothing left to retire: nothing printed, nothing written.
    before="$(_snap)"
    _rd --retire "$step"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(_snap)" = "$before" ]
    # A second abort of the same run takes the next free number.
    printf 'run 2, held again\n' > "$D/analysis/$TODAY-$step-run2.md"
    _rd --retire "$step"
    [ "$output" = "$D/analysis/rejected/$TODAY-$step-run2-retired2.md" ]
  done
  # Another step than the current one, or one that is not a loop step, is refused.
  before="$(_snap)"
  _rd --retire review
  _refused not-current "$before"
  _rd --retire preship
  _refused usage "$before"
  _rd --retire
  _refused usage "$before"
}

# _git <dir> <args>: git with a fixed identity.
_git() { local d="$1"; shift; git -C "$d" -c user.email=t@example.invalid -c user.name=t "$@"; }

# _repo <dir>: a repository with two commits on its branch; C1 and C2 name them.
_repo() {
  mkdir -p "$1"
  _git "$1" init -q
  printf 'a\n' > "$1/f"; _git "$1" add f; _git "$1" commit -q -m one
  C1="$(_git "$1" rev-parse HEAD)"
  printf 'b\n' >> "$1/f"; _git "$1" commit -q -am two
  C2="$(_git "$1" rev-parse HEAD)"
}

@test "redraft --tree prints the recorded worktree, else source_dir" {
  local before wt
  _repo "$SRC"
  before="$(_snap)"
  _rd --tree
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "tree=$SRC head=$C2" ]
  [ "$(_snap)" = "$before" ]
  wt="$BATS_TEST_TMPDIR/wt"
  _git "$SRC" worktree add -q -b feat "$wt" "$C1"
  _tset worktree_path "\"$wt\""
  before="$(_snap)"
  _rd --tree
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "tree=$(_native "$wt") head=$C1" ]
  [ "$(_snap)" = "$before" ]
}

@test "redraft --ancestor: yes, no, and an unknown commit exits 1" {
  local before side
  _repo "$SRC"
  _git "$SRC" checkout -q -b side "$C1"
  printf 'c\n' > "$SRC/g"; _git "$SRC" add g; _git "$SRC" commit -q -m side
  side="$(_git "$SRC" rev-parse HEAD)"
  _git "$SRC" checkout -q -
  before="$(_snap)"
  _rd --ancestor "$C1"
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = ancestor=yes ]
  _rd --ancestor "$side"
  [ "$status" -eq 0 ]
  [ "$output" = ancestor=no ]
  _rd --ancestor 0123456789abcdef0123456789abcdef01234567
  [ "$status" -eq 1 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [[ "$stderr" == "redraft.sh: cannot tell: "* ]]
  [ "$(_snap)" = "$before" ]
  # Not a commit id: usage.
  _rd --ancestor --tree
  _refused usage "$before"
  _rd --ancestor HEAD
  _refused usage "$before"
}

# ---- --save-replaced and --blob (#1339) ----------------------------------------

@test "redraft --save-replaced: a byte-exact copy, numbered when the name is taken, reused when identical" {
  local a="$D/analysis/$TODAY-imPlan-replaced"
  # draft current, no round line, no analysis directory.
  _ck
  sed -i -e 's/^- \[x\]  2\. draft$/- [ ]  2. draft/' "$CK"
  rm -rf "$D/analysis"
  printf 'no newline at the end \xc3\xa9' > "$D/imPlan.md"
  cp "$CK" "$BATS_TEST_TMPDIR/ck"
  _rd --save-replaced
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$a.md" ]
  cmp "$a.md" "$D/imPlan.md"
  # Identical: the copy is reused, under another date too, and nothing is written.
  mv "$a.md" "$D/analysis/2026-12-01-imPlan-replaced.md"
  local before; before="$(_snap)"
  _rd --save-replaced
  [ "$status" -eq 0 ]
  [ "$output" = "$D/analysis/2026-12-01-imPlan-replaced.md" ]
  [ "$(_snap)" = "$before" ]
  # Other bytes under today's name: the next free number, and no copy is touched.
  echo one > "$a.md"
  _rd --save-replaced; [ "$output" = "$D/analysis/2026-12-01-imPlan-replaced.md" ]
  echo two > "$D/imPlan.md"
  _rd --save-replaced; [ "$status" -eq 0 ]; [ "$output" = "$a-2.md" ]
  echo three > "$D/imPlan.md"
  _rd --save-replaced; [ "$status" -eq 0 ]; [ "$output" = "$a-3.md" ]
  [ "$(cat "$a.md")" = one ]
  [ "$(cat "$a-2.md")" = two ]
  [ "$(cat "$a-3.md")" = three ]
  cmp "$CK" "$BATS_TEST_TMPDIR/ck"
  # A later step current changes nothing.
  sed -i -e 's/^- \[ \]  2\. draft$/- [x]  2. draft/' "$CK"
  _rd --save-replaced; [ "$status" -eq 0 ]; [ "$output" = "$a-3.md" ]
}

@test "redraft --blob prints the plan's hash and writes nothing" {
  local before
  before="$(_snap)"
  _rd --blob
  [ "$status" -eq 0 ]
  [ "$output" = "imPlan.md blob $(git hash-object --no-filters "$D/imPlan.md")" ]
  [ "$(_snap)" = "$before" ]
  local first="$output"
  echo more >> "$D/imPlan.md"
  _rd --blob
  [ "$status" -eq 0 ]
  [ "$output" != "$first" ]
}

@test "redraft --save-replaced and --blob read no round line" {
  _ck "${T}round: improve run one; not a round line"
  _rd --saved
  [ "$status" -eq 1 ]
  [[ "$stderr" == *malformed* ]]
  _rd --blob
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  _rd --save-replaced
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  cmp "$output" "$D/imPlan.md"
}

@test "redraft --save-replaced and --blob: refusals write nothing" {
  local before m
  before="$(_snap)"
  for m in --save-replaced --blob; do
    _rd "$m" --save
    _refused usage "$before"
    _rd --tree "$m"
    _refused usage "$before"
  done
  : > "$D/imPlan.md"
  before="$(_snap)"
  for m in --save-replaced --blob; do _rd "$m"; _refused no-plan "$before"; done
  rm "$D/imPlan.md"
  before="$(_snap)"
  for m in --save-replaced --blob; do _rd "$m"; _refused no-plan "$before"; done
}

# ---- #1340: --file on the two copy modes -----------------------------------------

@test "#1340 redraft --save-replaced --file: a byte-exact copy beside the file, numbered when the name is taken, reused when identical" {
  local f stem a before
  rm -rf "$D/analysis"
  for f in mr.md lessonsLearned.md; do
    stem="${f%.md}"
    a="$D/$stem-replaced"
    printf 'no newline at the end \xc3\xa9' > "$D/$f"
    _rd --save-replaced --file "$f"
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
    [ "$output" = "$a.md" ]
    cmp "$a.md" "$D/$f"
    # Identical: the copy is reused and nothing is written, with the flags in either order.
    before="$(_snap)"
    _rd --file "$f" --save-replaced
    [ "$status" -eq 0 ]
    [ "$output" = "$a.md" ]
    [ "$(_snap)" = "$before" ]
    # Other bytes: the next free number, and no older copy is touched.
    echo two > "$D/$f"
    _rd --save-replaced --file "$f"; [ "$status" -eq 0 ]; [ "$output" = "$a-2.md" ]
    echo three > "$D/$f"
    _rd --save-replaced --file "$f"; [ "$status" -eq 0 ]; [ "$output" = "$a-3.md" ]
    [ "$(cat "$a.md")" = "$(printf 'no newline at the end \xc3\xa9')" ]
    [ "$(cat "$a-2.md")" = two ]
    [ "$(cat "$a-3.md")" = three ]
    # An older copy with these bytes is reused, whatever its number.
    echo two > "$D/$f"
    _rd --save-replaced --file "$f"; [ "$status" -eq 0 ]; [ "$output" = "$a-2.md" ]
  done
  # The copies sit beside the file, never under analysis/, and the plan's own copy is not made.
  [ ! -e "$D/analysis" ]
}

@test "#1340 redraft --blob --file prints the file's own name and hash, and writes nothing" {
  local f before first
  for f in mr.md lessonsLearned.md; do
    echo body > "$D/$f"
    before="$(_snap)"
    _rd --blob --file "$f"
    [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
    [ "$output" = "$f blob $(git hash-object --no-filters "$D/$f")" ]
    [ "$(_snap)" = "$before" ]
    first="$output"
    _rd --file "$f" --blob
    [ "$output" = "$first" ]
    echo more >> "$D/$f"
    _rd --blob --file "$f"
    [ "$status" -eq 0 ]
    [ "$output" != "$first" ]
  done
  # Without --file both modes still read the plan.
  _rd --blob
  [ "$output" = "imPlan.md blob $(git hash-object --no-filters "$D/imPlan.md")" ]
}

@test "#1340 redraft --file: refusals write nothing" {
  local before m
  echo body > "$D/mr.md"
  before="$(_snap)"
  for m in --save-replaced --blob; do
    # Another name, an empty one, a missing one, and a repeat.
    _rd "$m" --file imPlan.md;                 _refused usage "$before"
    _rd "$m" --file ../mr.md;                  _refused usage "$before"
    _rd "$m" --file MR.md;                     _refused usage "$before"
    _rd "$m" --file '';                        _refused usage "$before"
    _rd "$m" --file;                           _refused usage "$before"
    _rd "$m" --file mr.md --file mr.md;        _refused usage "$before"
    _rd "$m" --file mr.md --file lessonsLearned.md; _refused usage "$before"
  done
  # Any other mode, or none.
  _rd --file mr.md;                            _refused usage "$before"
  _rd --save --file mr.md;                     _refused usage "$before"
  _rd --file mr.md --saved;                    _refused usage "$before"
  _rd --tree --file mr.md;                     _refused usage "$before"
  _rd --ancestor 1234567 --file mr.md;         _refused usage "$before"
  _rd --retire improve --file mr.md;           _refused usage "$before"
  # A missing and an empty file.
  for m in --save-replaced --blob; do
    _rd "$m" --file lessonsLearned.md;         _refused no-file "$before"
  done
  : > "$D/mr.md"
  before="$(_snap)"
  for m in --save-replaced --blob; do
    _rd "$m" --file mr.md;                     _refused no-file "$before"
  done
  # The plan is not needed when --file names another file.
  echo body > "$D/mr.md"
  rm "$D/imPlan.md"
  _rd --blob --file mr.md
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
}
