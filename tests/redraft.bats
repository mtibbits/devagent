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

# _top_pending: the state file's top-level pending_comments_file.
_top_pending() { python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/toy.toml" pending_comments_file; }

@test "redraft --clear-comments clears the issue's own key, not the top level" {
  _tset active_issue '"Issue-8"'
  _tset pending_comments_file '"/eight.md"'
  _tset context.Issue-7.pending_comments_file '"/seven.md"'
  # Compared with what was stored, not with the literal: under Git Bash MSYS
  # converts the fixture's /eight.md argument to its C:/ form.
  local top; top="$(_top_pending)"
  [[ "$top" == */eight.md ]]
  _rd --clear-comments
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_sget pending_comments_file)" = "" ]
  [ "$(_top_pending)" = "$top" ] || { echo "top level: $top -> $(_top_pending)" >&2; return 1; }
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
    printf '%s\n' "$S2" > "$D/analysis/$step.run2.subject"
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
  printf '%s\n' "$S2" > "$D/analysis/redmr.run1.subject"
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

# ---- #1315: the subject a checker was dispatched at (--dispatching, --held) ----

# _sc <step> <run>: the subject file of the step's run.
_sc() { printf '%s' "$D/analysis/$1.run$2.subject"; }

# _held_setup <step>: a source repository, <step> current with no run recorded,
# the subject of its run 1 taken, and its report adopted.
_held_setup() {
  [ -d "$SRC/.git" ] || _repo "$SRC"
  _ckrev "$1"
  mkdir -p "$D/analysis"
  _rd --dispatching "$1"
  [ "$status" -eq 0 ] || { echo "dispatching rc=$status err=$stderr" >&2; return 1; }
  printf 'the report\n' > "$D/analysis/$TODAY-$1-run1.md"
}

# _commit [<dir>]: a commit that changes the tree.
_commit() { printf 'more\n' >> "${1:-$SRC}/f"; _git "${1:-$SRC}" commit -q -am more; }

# _exit1 <snap> <text>: the last run was exit 1, said <text> after `cannot
# tell: `, printed nothing on stdout, and wrote nothing.
_exit1() {
  [ "$status" -eq 1 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == *"redraft.sh: cannot tell: "*"$2"* ]] || { echo "err=$stderr" >&2; return 1; }
  [ -z "$output" ] || { echo "out=$output" >&2; return 1; }
  [ "$(_snap)" = "$1" ] || { echo "something was written" >&2; return 1; }
}

@test "#1315 redraft --dispatching: writes the subject record computes, for the step's next run, over an older one" {
  local step first got
  _repo "$SRC"
  for step in review redmr; do
    _ckrev "$step" "$(_rrl "$step" 1 clean 0)"
    _rd --dispatching "$step"
    [ "$status" -eq 0 ] || { echo "$step: rc=$status err=$stderr" >&2; return 1; }
    first="$(cat "$(_sc "$step" 2)")"
    [ "$output" = "dispatching=$step run=2 subject=$first" ]
    _commit
    _rd --dispatching "$step"
    [ "$status" -eq 0 ]
    got="$(cat "$(_sc "$step" 2)")"
    [ "$got" != "$first" ]
    [ "$(wc -c < "$(_sc "$step" 2)" | tr -d ' ')" -eq 65 ]
    # The subject is the one the real record writes at the same tree.
    run "$CR" "$D" "$step" record --clean --repo "$SRC" --note "0 blocking"
    [ "$status" -eq 0 ] || { echo "record rc=$status out=$output" >&2; return 1; }
    grep -qF "round: $step run 2; clean; rounds 0/3; subject $got; " "$CK"
    [ "$(find "$D/analysis" -name '.*' | wc -l | tr -d ' ')" -eq 0 ]
  done
}

@test "#1315 redraft --adopt: a review or redmr pass without a readable subject moves nothing, and each remedy works as printed" {
  local step other c before
  _repo "$SRC"
  for step in review redmr; do
    other=redmr; [ "$step" = review ] || other=review
    _ckrev "$step" "$(_rrl "$step" 1 clean 0)"
    mkdir -p "$D/analysis"
    c="$D/analysis/$TODAY-$step-run2.candidate.md"
    printf 'report\n' > "$c"
    # The subjects of another run and of the other step are not this run's.
    printf '%s\n' "$S1" > "$(_sc "$step" 1)"
    printf '%s\n' "$S1" > "$(_sc "$other" 2)"
    before="$(_snap)"
    _rd --adopt "$c" 2 pass
    _refused no-subject "$before"
    [[ "$stderr" == *'run --dispatching <step> before the dispatch, then dispatch the checker again'* ]]
    printf '%s\n' "${S1%?}" > "$(_sc "$step" 2)"
    before="$(_snap)"
    _rd --adopt "$c" 2 pass
    _exit1 "$before" "$(_sc "$step" 2) is not one line of 64 lower-case hex digits; run redraft.sh toy Issue-7 --dispatching $step, then dispatch the checker again"
    # The remedy, which is the same for both.
    _rd --dispatching "$step"
    [ "$status" -eq 0 ] || { echo "$step: rc=$status err=$stderr" >&2; return 1; }
    _rd --adopt "$c" 2 pass
    [ "$status" -eq 0 ] || { echo "$step: rc=$status err=$stderr" >&2; return 1; }
    [ "$output" = "$D/analysis/$TODAY-$step-run2.md" ]
    [ -f "$(_sc "$step" 2)" ]
    rm -r "$D/analysis"
  done
}

@test "#1315 redraft --adopt: a reject needs no subject and leaves one in place, and the next --dispatching replaces it" {
  local c old
  _repo "$SRC"
  _ckrev review
  mkdir -p "$D/analysis"
  c="$D/analysis/$TODAY-review-run1.candidate.md"
  printf 'garbled\n' > "$c"
  _rd --adopt "$c" 1 reject
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  _rd --dispatching review
  old="$(cat "$(_sc review 1)")"
  printf 'garbled again\n' > "$c"
  _rd --adopt "$c" 1 reject
  [ "$status" -eq 0 ]
  [ "$(cat "$(_sc review 1)")" = "$old" ]
  _commit
  _rd --dispatching review
  [ "$status" -eq 0 ]
  [ "$(cat "$(_sc review 1)")" != "$old" ]
}

@test "#1315 redraft --adopt: improve needs no subject" {
  local c="$D/analysis/$TODAY-improve-run2.candidate.md"
  mkdir -p "$D/analysis"
  printf 'report\n' > "$c"
  _rd --adopt "$c" 2 pass
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/analysis/$TODAY-improve-run2.md" ]
}

@test "#1315 redraft --dispatching: refusals write nothing" {
  local before old
  _held_setup review
  old="$(cat "$(_sc review 1)")"
  before="$(_snap)"
  _rd --dispatching improve;  _refused usage "$before"
  _rd --dispatching preship;  _refused usage "$before"
  _rd --dispatching;          _refused usage "$before"
  _rd --dispatching review --tree; _refused usage "$before"
  _rd --dispatching redmr;    _refused not-current "$before"
  # A held report is never relabelled.
  _commit
  _rd --dispatching review;   _refused run-taken "$before"
  # A tree with no commit: the old subject stays.
  rm "$D/analysis/$TODAY-review-run1.md"
  mkdir "$BATS_TEST_TMPDIR/empty"
  git -C "$BATS_TEST_TMPDIR/empty" init -q
  _tset worktree_path "\"$BATS_TEST_TMPDIR/empty\""
  before="$(_snap)"
  _rd --dispatching review
  _exit1 "$before" 'HEAD names no commit'
  [ "$(cat "$(_sc review 1)")" = "$old" ]
}

@test "#1315 redraft --dispatching: creates analysis/ when it is missing, and says how to clear a directory in the way" {
  local before
  _repo "$SRC"
  _ckrev review
  [ ! -e "$D/analysis" ]
  _rd --dispatching review
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ -f "$(_sc review 1)" ]
  rm "$(_sc review 1)"
  mkdir "$(_sc review 1)"
  before="$(_snap)"
  _rd --dispatching review
  _exit1 "$before" "$(_sc review 1) is a directory; remove it, then run the step again"
  # The remedy, as printed.
  rmdir "$(_sc review 1)"
  _rd --dispatching review
  [ "$status" -eq 0 ]
  [ -f "$(_sc review 1)" ]
}

@test "#1315 redraft --held: same and none write nothing; no adopted report is refused" {
  local before step
  for step in review redmr; do
    _held_setup "$step"
    before="$(_snap)"
    _rd --held "$step"
    [ "$status" -eq 0 ] || { echo "$step: rc=$status err=$stderr" >&2; return 1; }
    [ "$output" = "held=same run=1" ]
    [ "$(_snap)" = "$before" ]
    # A report adopted before this change has no subject, whatever the tree did.
    rm "$(_sc "$step" 1)"
    _commit
    before="$(_snap)"
    _rd --held "$step"
    [ "$status" -eq 0 ]
    [ "$output" = "held=none run=1" ]
    [ "$(_snap)" = "$before" ]
    rm "$D/analysis/$TODAY-$step-run1.md"
    before="$(_snap)"
    _rd --held "$step"
    _refused no-report "$before"
  done
  _rd --held review;  _refused not-current "$before"
  _rd --held improve; _refused usage "$before"
  _rd --held;         _refused usage "$before"
}

@test "#1315 redraft --held: a moved tree logs the entry under the step's name, then retires the report and its subject" {
  local step old new n
  for step in review redmr; do
    _held_setup "$step"
    old="$(cat "$(_sc "$step" 1)")"
    _commit
    _rd --held "$step"
    [ "$status" -eq 0 ] || { echo "$step: rc=$status err=$stderr" >&2; return 1; }
    [ "$output" = "held=retired run=1" ]
    [ "$(cat "$D/analysis/rejected/$TODAY-$step-run1-retired1.md")" = 'the report' ]
    [ "$(cat "$D/analysis/rejected/$step.run1.$TODAY.retired1.subject")" = "$old" ]
    [ ! -e "$D/analysis/$TODAY-$step-run1.md" ]
    [ ! -e "$(_sc "$step" 1)" ]
    # The entry holds both subjects; the new one is what a dispatch takes now.
    _rd --dispatching "$step"
    new="$(cat "$(_sc "$step" 1)")"
    n="$(sed '1,/^## Log/d' "$CK" | grep -c .)"
    [ "$n" -eq 1 ] || { cat "$CK" >&2; return 1; }
    sed '1,/^## Log/d' "$CK" | grep -qE "^- [0-9-]{10} [0-9:]{5}  $step: run 1 retired, not recorded: the tree moved after its checker was dispatched \(subject $old, now $new\)$"
  done
}

@test "#1315 redraft --held: a malformed subject is exit 1 and moves nothing" {
  local before good sc kind
  _held_setup review
  sc="$(_sc review 1)"
  good="$(cat "$sc")"
  for kind in empty short upper two crcrlf midcr dir; do
    rm -rf "$sc"
    case "$kind" in
      empty)  : > "$sc" ;;
      short)  printf '%s\n' "${good%?}" > "$sc" ;;
      upper)  printf 'A%s\n' "${good#?}" > "$sc" ;;
      two)    printf '%s\n%s\n' "$good" "$good" > "$sc" ;;
      crcrlf) printf '%s\r\r\n' "$good" > "$sc"; [ "$(wc -c < "$sc" | tr -d ' ')" -eq 67 ] ;;
      midcr)  printf '%s\r%s\n' "${good:0:32}" "${good:32}" > "$sc"; [ "$(wc -c < "$sc" | tr -d ' ')" -eq 66 ] ;;
      dir)    mkdir "$sc" ;;
    esac
    before="$(_snap)"
    _rd --held review
    _exit1 "$before" "$sc is not one line of 64 lower-case hex digits; run redraft.sh toy Issue-7 --retire review, then the step again" \
      || { echo "kind=$kind" >&2; return 1; }
  done
  # One CR before the LF is a checkout with autocrlf: the value is good.
  rmdir "$sc"
  printf '%s\r\n' "$good" > "$sc"
  [ "$(od -An -tx1 "$sc" | tr -d ' \n' | tail -c 4)" = 0d0a ]
  _rd --held review
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "held=same run=1" ]
}

@test "#1315 redraft --held: the remedy for a malformed subject works as printed" {
  _held_setup review
  printf 'garbage\n' > "$(_sc review 1)"
  _rd --held review
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"run redraft.sh toy Issue-7 --retire review, then the step again"* ]]
  _rd --retire review
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ ! -e "$(_sc review 1)" ]
  _rd --dispatching review
  [ "$status" -eq 0 ]
  printf 'a fresh report\n' > "$D/analysis/$TODAY-review-run1.md"
  _rd --held review
  [ "$output" = "held=same run=1" ]
}

@test "#1315 redraft --held: a move that fails leaves the report adopted and the entry logged; the next call retires" {
  _held_setup review
  _commit
  printf 'in the way\n' > "$D/analysis/rejected"
  _rd --held review
  [ "$status" -eq 1 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ -f "$D/analysis/$TODAY-review-run1.md" ]
  [ -f "$(_sc review 1)" ]
  [ "$(grep -c 'review: run 1 retired, not recorded' "$CK")" -eq 1 ]
  rm "$D/analysis/rejected"
  _rd --held review
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "held=retired run=1" ]
  [ -f "$D/analysis/rejected/$TODAY-review-run1-retired1.md" ]
  [ ! -e "$(_sc review 1)" ]
}

@test "#1315 redraft --held: a report that cannot be moved keeps its subject, so the next call still says retired" {
  # The report's move fails and the subject's would not: a stub mv.
  local bin="$BATS_TEST_TMPDIR/bin"
  _held_setup review
  _commit
  mkdir "$bin"
  cat > "$bin/mv" <<'SH'
#!/usr/bin/env bash
case "$*" in *-review-run1.md*) exit 1 ;; esac
PATH="${PATH#*:}" exec mv "$@"
SH
  chmod +x "$bin/mv"
  PATH="$bin:$PATH" run --separate-stderr "$RD" toy Issue-7 --held review
  [ "$status" -eq 1 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [ -f "$D/analysis/$TODAY-review-run1.md" ]
  [ -f "$(_sc review 1)" ]
  _rd --held review
  [ "$output" = "held=retired run=1" ]
}

@test "#1315 redraft --held: reads the recorded worktree, not source_dir" {
  local wt="$BATS_TEST_TMPDIR/wt"
  _repo "$SRC"
  _git "$SRC" worktree add -q -b feat "$wt"
  _tset worktree_path "\"$wt\""
  _held_setup review
  _commit "$SRC"
  _rd --held review
  [ "$output" = "held=same run=1" ] || { echo "out=$output err=$stderr" >&2; return 1; }
  _commit "$wt"
  _rd --held review
  [ "$output" = "held=retired run=1" ]
}

@test "#1315 redraft --held: a foreign git environment does not change the answer, nor --tree's" {
  local other="$BATS_TEST_TMPDIR/other" v
  _held_setup review
  mkdir "$other"
  _git "$other" init -q
  printf 'z\n' > "$other/z"; _git "$other" add z; _git "$other" commit -q -m other
  # GIT_CEILING_DIRECTORIES changes the answer only where git must look above a
  # directory for its repository: the next test has it.
  for v in "GIT_DIR=$other/.git" "GIT_WORK_TREE=$other" "GIT_COMMON_DIR=$other/.git"; do
    run --separate-stderr env "$v" "$RD" toy Issue-7 --held review
    [ "$status" -eq 0 ] || { echo "$v: rc=$status err=$stderr" >&2; return 1; }
    [ "$output" = "held=same run=1" ] || { echo "$v: $output" >&2; return 1; }
    run --separate-stderr env "$v" "$RD" toy Issue-7 --tree
    [ "$output" = "tree=$SRC head=$(_git "$SRC" rev-parse HEAD)" ] || { echo "$v: $output" >&2; return 1; }
    run --separate-stderr env "$v" "$RD" toy Issue-7 --ancestor "$(_git "$SRC" rev-parse HEAD)"
    [ "$output" = ancestor=yes ] || { echo "$v: rc=$status out=$output err=$stderr" >&2; return 1; }
  done
}

@test "#1315 redraft --held: a git ceiling does not change the answer for a devdoc inside the source repository" {
  _repo "$SRC"
  mkdir "$SRC/devdoc"
  mv "$D" "$SRC/devdoc/Issue-7"
  D="$SRC/devdoc/Issue-7" CK="$SRC/devdoc/Issue-7/checklist.md"
  printf '[project.toy]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' "$SRC" "$SRC/devdoc" > "$DA_HOME/config.toml"
  _tset issue_dir "\"$D\""
  _git "$SRC" add devdoc
  _git "$SRC" commit -q -m devdoc
  _held_setup review
  # At the source's root the ceiling lets git find the source and hides the
  # repository from a call inside the devdoc, whose records would then count.
  run --separate-stderr env "GIT_CEILING_DIRECTORIES=$SRC" "$RD" toy Issue-7 --held review
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "held=same run=1" ] || { echo "out=$output" >&2; return 1; }
}

@test "#1315 redraft --retire: the subject moves with its report and only the report is printed" {
  _held_setup review
  local s; s="$(cat "$(_sc review 1)")"
  _rd --retire review
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$output" = "$D/analysis/rejected/$TODAY-review-run1-retired1.md" ]
  [ "$(cat "$D/analysis/rejected/review.run1.$TODAY.retired1.subject")" = "$s" ]
  [ ! -e "$(_sc review 1)" ]
}

@test "#1315 redraft --held: two retires of one run on two dates keep both subjects" {
  local s1 s2
  _held_setup review
  s1="$(cat "$(_sc review 1)")"
  _commit
  _rd --held review
  [ "$output" = "held=retired run=1" ]
  export DEVAGENT_DATE_OVERRIDE=2026-12-13
  TODAY=2026-12-13
  _rd --dispatching review
  s2="$(cat "$(_sc review 1)")"
  [ "$s1" != "$s2" ]
  printf 'the second report\n' > "$D/analysis/$TODAY-review-run1.md"
  _commit
  _rd --held review
  [ "$output" = "held=retired run=1" ] || { echo "out=$output err=$stderr" >&2; return 1; }
  [ "$(cat "$D/analysis/rejected/review.run1.2026-12-12.retired1.subject")" = "$s1" ]
  [ "$(cat "$D/analysis/rejected/review.run1.2026-12-13.retired1.subject")" = "$s2" ]
  [ ! -e "$(_sc review 1)" ]
}

# _ask <step> [<flag>]: hold.sh, interactive: the open record. Its number.
_ask() {
  _q "$BATS_TEST_TMPDIR/q.md"
  run "$PLUGIN_ROOT/scripts/hold.sh" toy Issue-7 ${2:+"$2"} --step "$1" --reason r --question-file "$BATS_TEST_TMPDIR/q.md"
  [ "$status" -eq 3 ] || { echo "hold rc=$status out=$output" >&2; return 1; }
}
_ans() { run --separate-stderr "$PLUGIN_ROOT/scripts/answer.sh" toy Issue-7 "$1" a --in-session; }

@test "#1315 redraft --held: a retire sets aside the step's open question; its number is not used again and a later answer to it is refused" {
  _held_setup review
  _ask review
  _commit
  _rd --held review
  [ "$output" = "held=retired run=1" ] || { echo "out=$output err=$stderr" >&2; return 1; }
  [ ! -e "$D/questions/01-review.md" ]
  grep -qF '## Question' "$D/analysis/rejected/01-review.run1.$TODAY.retired1.question"
  grep -qE 'review: run 1 retired, not recorded: .*\); question 01 set aside$' "$CK"
  _ans 01
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == *'(no-question)'* ]]
  # The fresh run asks: under a new number, so the old answer does not reach it.
  _rd --dispatching review
  printf 'the second report\n' > "$D/analysis/$TODAY-review-run1.md"
  _ask review
  [ -f "$D/questions/02-review.md" ]
  [ ! -e "$D/questions/01-review.md" ]
  _ans 01
  [ "$status" -eq 2 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  run ! grep -qF '## Answer' "$D/questions/02-review.md"
  [ ! -e "$D/questions/.lock" ]
}

@test "#1315 redraft --held: a retire sets aside a finished answer the step has not acted on, and no other record" {
  local f
  _held_setup review
  # 01, acted on; 02, notify-only, answered and not acted on; 03, finished and
  # not acted on; 04, the same of another step.
  _ask review; _ans 01
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  "$PLUGIN_ROOT/scripts/checklist-log.sh" "$D" review "acted on question 01 (a)"
  _ask review --notify-only; _ans 02
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  _commit
  # The acted-on answer stays, and so does the notify-only question.
  _rd --held review
  [ "$output" = "held=retired run=1" ] || { echo "out=$output err=$stderr" >&2; return 1; }
  [ -f "$D/questions/01-review.md" ]
  [ -f "$D/questions/02-review.md" ]
  [ -z "$(find "$D/analysis/rejected" -name '*.question')" ]
  _rd --dispatching review
  printf 'the second report\n' > "$D/analysis/$TODAY-review-run1.md"
  _ask review; _ans 03
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  sed 's/review/redmr/g' "$D/questions/03-review.md" > "$D/questions/04-redmr.md"
  _commit
  _rd --held review
  [ "$output" = "held=retired run=1" ] || { echo "out=$output err=$stderr" >&2; return 1; }
  [ ! -e "$D/questions/03-review.md" ]
  [ -f "$D/analysis/rejected/03-review.run1.$TODAY.retired2.question" ]
  [ -f "$D/questions/01-review.md" ]
  [ -f "$D/questions/02-review.md" ]
  [ -f "$D/questions/04-redmr.md" ]
  run "$PLUGIN_ROOT/scripts/answer-for-step.sh" toy Issue-7 review --blocking
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "redraft --held: a retire leaves a post's open question where it is" {
  local before edit
  _held_setup review
  _ask review
  sed -i 's|^analysis/2026-11-20-improve.md$|posts/01-comment.md|' "$D/questions/01-review.md"
  before="$(sha256sum "$D/questions/01-review.md")"
  _commit
  _rd --held review
  [ "$output" = "held=retired run=1" ] || { echo "out=$output err=$stderr" >&2; return 1; }
  [ "$(sha256sum "$D/questions/01-review.md")" = "$before" ]
  grep -qE 'review: run 1 retired, not recorded: ' "$CK"
  run ! grep -q 'set aside' "$CK"
  # and a held edit's question, whose answer waits for --resume (#1374)
  sed 's|^posts/01-comment.md$|posts/01-edit-body.md|' "$D/questions/01-review.md" > "$BATS_TEST_TMPDIR/edit.md"
  mv "$BATS_TEST_TMPDIR/edit.md" "$D/questions/01-review.md"
  _ans 01
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  grep -qxF 'posts/01-edit-body.md' "$D/questions/01-review.md"
  edit="$(sha256sum "$D/questions/01-review.md")"
  _rd --dispatching review
  printf 'the second report\n' > "$D/analysis/$TODAY-review-run1.md"
  _commit
  _rd --held review
  [ "$output" = "held=retired run=1" ] || { echo "out=$output err=$stderr" >&2; return 1; }
  [ "$(sha256sum "$D/questions/01-review.md")" = "$edit" ]
  run ! grep -q 'set aside' "$CK"
}

@test "#1315 redraft --held: a busy question lock, or an unfinished answer, is exit 1 with no entry and the report still adopted" {
  local before t="$BATS_TEST_TMPDIR/tree"
  _held_setup review
  _ask review
  _commit
  # A copied tree whose lock is always busy: the 10 s wait itself is the
  # library's (tests/lib_question.bats).
  mkdir "$t"
  cp -r "$PLUGIN_ROOT/scripts" "$t/"
  printf '\nquestion_lock() { printf "hold: lock busy: %%s\\n" "$1/questions/.lock" >&2; return 1; }\n' >> "$t/scripts/lib/question-actions.sh"
  before="$(_snap)"
  run --separate-stderr "$t/scripts/redraft.sh" toy Issue-7 --held review
  [ "$status" -eq 1 ] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }
  [[ "$stderr" == *'lock busy'* ]]
  [ "$(_snap)" = "$before" ]
  printf '\n## Answer\n\nOption:      a\n' >> "$D/questions/01-review.md"
  before="$(_snap)"
  _rd --held review
  _exit1 "$before" "questions/01-review.md"
  [[ "$stderr" == *'finish it with /devagent:answer toy Issue-7 01 --finish'* ]] || { echo "err=$stderr" >&2; return 1; }
  # A record that cannot be read is repaired, not finished: a directory reads as
  # one on every host.
  rm "$D/questions/01-review.md"
  mkdir "$D/questions/01-review.md"
  before="$(_snap)"
  _rd --held review
  _exit1 "$before" "is unreadable; fix it"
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
