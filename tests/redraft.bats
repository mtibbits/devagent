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
  # One state transaction, carrying both keys.
  [ "$(grep -c 'state_ctx_set_many' "$RD")" -eq 1 ]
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
