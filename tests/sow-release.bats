#!/usr/bin/env bats
# tests/sow-release.bats -- #953 Task 12: the statement-of-work baseline
# (<issue-dir>/sow_hash) and the in-work release. Under a trust policy in
# scope, every pull that reaches PASS hands its hash H' (STAGE_SOW) to
# sow_baseline (scripts/lib/sow.sh), which applies rules 0 to 6 in order:
#   0 the post-fetch read failed: no other rule runs; sow_hash is written
#     only when absent on the pull that scaffolded the checklist;
#   1 no current step: sow_hash left alone, a changed hash logged;
#   2 no sow_hash: H' written;
#   3 H' equals sow_hash: nothing;
#   4 anchor draft [ ]/[~] or implement [ ]: revision reconciled, H' written;
#   5 anchor draft [x]: reconcile, append the change line to
#     revisions/r<N>/comments.md, revise.sh --no-chain, then H' written;
#   6 anything else: stuck.sh with the change line, sow_hash kept.
# The real pull.sh, in a plugin copy (P2) whose extra verdict source records
# each pull's STAGE_SOW in $SOWS (a PASS: it prints nothing), on #714's
# quarantine project (qf_project: in-work Issue-7, draft [x]). Pull's stdout
# stays the single `pulled <id>` line on every leg.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
# shellcheck disable=SC2016  # _lib takes shell text for the child bash
# shellcheck disable=SC2153  # DEVDOC is set by qf_project
bats_require_minimum_version 1.5.0   # run --separate-stderr

load 'lib/bats-helpers'
load 'lib/trust-fixture'
load 'lib/quarantine-fixture'

setup() {
  qf_project
  qf_policy separate
  unset DEVAGENT_TEST_QUARANTINE GH_STUB_BODY_JSON GH_STUB_LABELS_JSON GH_STUB_COMMENTS_JSON \
    GH_STUB_TITLE_JSON GH_STUB_CREATED_AT
  P2="$BATS_TEST_TMPDIR/plugin"
  mkdir -p "$P2"
  cp -r "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/templates" "$P2/"
  SOWS="$BATS_TEST_TMPDIR/sows"
  : > "$SOWS"
  # shellcheck disable=SC2016  # shell text appended to the copy
  printf '\n_sow_src() { printf "%%s\\n" "$STAGE_SOW" >> %q; }\nQUARANTINE_SOURCES+=(_sow_src)\n' \
    "$SOWS" >> "$P2/scripts/lib/quarantine.sh"
  PULL="$P2/scripts/pull.sh"
  I7="$DEVDOC/Issue-7"
}

teardown() { teardown_tmp_devagent_home; }

R0="trust: sow_hash was not checked: the post-fetch read failed; the next pull with a working read checks it"
R0S="trust: the post-fetch read failed; sow_hash records the text this pull passed, with no trusted comment, as the plan baseline"
R0W="trust: sow_hash was not written: the post-fetch read failed; the next pull with a working read writes it"

# _body <text>: the ticket body every pull serves from now on.
_body() { qf_ticket "$(jq -n --arg b "$1" '$b')"; }

# _pull [<n>]: pull Issue-<n> (default 7) through P2.
_pull() { run --separate-stderr "$PULL" wid origin "${1:-7}"; }

# _ok [<n>]: the last pull exited 0 and its stdout is exactly `pulled Issue-<n>`.
_ok() {
  [ "$status" -eq 0 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ "$output" = "pulled Issue-${1:-7}" ] || { echo "stdout=[$output]" >&2; return 1; }
}

# _rc10: the last pull exited 10 (try later), its stdout empty.
_rc10() {
  [ "$status" -eq 10 ] || { echo "rc=$status stderr=$stderr" >&2; return 1; }
  [ -z "$output" ] || { echo "stdout=[$output]" >&2; return 1; }
}

_last_sow() { tail -n 1 "$SOWS"; }
_hash() { cat "$DEVDOC/Issue-${1:-7}/sow_hash"; }
_line() { printf 'statement of work changed since the plan (sow_hash %s -> %s)' "$1" "$2"; }
_count() { grep -cxF -- "$1" "$2" || true; }
_revs() { grep -c "^## Revision $1\$" "$DEVDOC/Issue-${2:-7}/checklist.md" || true; }

# _state <issue> <key>: the issue's state value (state_issue_get).
_state() {
  PLUGIN_ROOT="$PLUGIN_ROOT" bash -c 'for l in paths io config state; do
    source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done; state_issue_get wid "$1" "$2"' _ "$1" "$2"
}

# _lib <script> [args…]: run <script> with pull's libraries loaded, TRUST_IN_SCOPE=1.
_lib() {
  PLUGIN_ROOT="$PLUGIN_ROOT" TRUST_IN_SCOPE=1 bash -c 'set -euo pipefail
    for l in paths io config state checklist log active flags transition trust quarantine issue-source staging sow; do
      source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    '"$1" _ "${@:2}"
}

# _mark <n> <name> <glyph>: set the active block's <name> row of Issue-<n>.
_mark() { _lib 'checklist_mark_by_name "$1" "$2" "$3"' "$DEVDOC/Issue-$1/checklist.md" "$2" "$3"; }

# _cl7 <draft> <implement> [<template>]: Issue-7's checklist, one revision,
# with those glyphs on draft and implement (a `-` template omits nothing).
_cl7() {
  cat > "$I7/checklist.md" <<CL
# Checklist — Issue-7

Template: ${3:-standard}

## Revision 1

- [x]  0. pull
- [$1]  2. draft
- [ ]  4. scope
- [$2]  9. implement
- [ ] 10. quality
- [ ] 24. cleanup

## Log
CL
}

# _oneshot <implement>: Issue-7's checklist on the oneshot template's rows.
_oneshot() {
  cat > "$I7/checklist.md" <<CL
# Checklist — Issue-7

Template: oneshot

## Revision 1

- [x]  0. pull
- [$1]  9. implement
- [ ] 11. document
- [ ] 23. lessonslearned
- [ ] 24. cleanup

## Log
CL
}

# _baseline [<n>]: a first pull of Issue-<n> that records H (no sow_hash: rule 2).
_baseline() {
  _body "${2:-The first statement of work.}"
  _pull "${1:-7}"
  _ok "${1:-7}"
  [ "$(_hash "${1:-7}")" = "$(_last_sow)" ]
}

# ---- release --------------------------------------------------------------------

@test "release: draft [x] appends the change line to rN/comments.md, adds exactly one block, sets pending_comments_file, rebases sow_hash" {
  _baseline
  local h h2
  h="$(_hash)"
  [ "$(_revs 2)" = 0 ]
  _body 'The statement of work, changed.'
  _pull
  _ok
  h2="$(_last_sow)"
  [ "$h2" != "$h" ]
  [ "$(_count "$(_line "$h" "$h2")" "$I7/revisions/r1/comments.md")" = 1 ]
  [ "$(_revs 2)" = 1 ]
  [ -d "$I7/revisions/r2" ]
  [ "$(_state Issue-7 revision)" = 2 ]
  [ "$(_state Issue-7 pending_comments_file)" = "$I7/revisions/r1/comments.md" ]
  [ "$(_hash)" = "$h2" ]
  [ "$(wc -l < "$I7/sow_hash")" = 1 ]
  [ ! -e "$I7/STUCK" ]
  # revise.sh's own line went to stderr.
  [[ "$stderr" == *"revise: advanced to revision 2"* ]]
}

@test "release: fetched MR comments stay above the change line" {
  _baseline
  local h h2 f="$I7/revisions/r1/comments.md"
  h="$(_hash)"
  mkdir -p "$I7/revisions/r1"
  # Fetched MR comments, the file's last line without its LF.
  printf '# MR comments\n\n### @rev1 on foo.sh:3\nPlease rename.' > "$f"
  _body 'The statement of work, changed.'
  _pull
  _ok
  h2="$(_last_sow)"
  [ "$(cat "$f")" = "$(printf '# MR comments\n\n### @rev1 on foo.sh:3\nPlease rename.\n%s' "$(_line "$h" "$h2")")" ]
  [ "$(_state Issue-7 pending_comments_file)" = "$f" ]
  [[ "$stderr" == *"revise: advanced to revision 2 (1 comments pending)"* ]]
  [ "$(_hash)" = "$h2" ]
}

@test "release: revise.sh failing first exits non-zero with sow_hash kept, and the next pull revises once and appends once" {
  _baseline
  local h h2 n
  h="$(_hash)"
  _body 'The statement of work, changed.'
  # revise.sh's guard read is the third plain events call of the next pull.
  n="$(cat "$QB_DIR/events.n")"
  echo 1 > "$QB_DIR/events.$((n + 3)).rc"
  _pull
  _rc10
  h2="$(_last_sow)"
  grep -qxF "pull.sh: in-work release: revise.sh failed (exit 10) for Issue-7; sow_hash is unchanged and the next pull retries" <<<"$stderr"
  [ "$(_hash)" = "$h" ]
  [ "$(_revs 2)" = 0 ]
  [ -f "$I7/issue.md" ]   # the text was promoted: the retry is safe
  [ "$(_count "$(_line "$h" "$h2")" "$I7/revisions/r1/comments.md")" = 1 ]
  # The next pull, revise.sh working: one block, one change line.
  _pull
  _ok
  [ "$(_last_sow)" = "$h2" ]
  [ "$(_revs 2)" = 1 ]
  [ "$(_count "$(_line "$h" "$h2")" "$I7/revisions/r1/comments.md")" = 1 ]
  [ "$(wc -l < "$I7/revisions/r1/comments.md")" = 1 ]
  [ "$(_state Issue-7 revision)" = 2 ]
  [ "$(_hash)" = "$h2" ]
}

@test "release: revise.sh failing after its block append is recovered by the next pull (#1240: and clears the verdict record)" {
  _baseline
  local h h2
  h="$(_hash)"
  # A revise.sh that appends its block and fails before its state write.
  mv "$P2/scripts/revise.sh" "$P2/scripts/revise.real.sh"
  cat > "$P2/scripts/revise.sh" <<'WRAP'
#!/usr/bin/env bash
d="$(cd "$(dirname "$0")/.." && pwd)"
if [ -e "$QB_DIR/revise.half" ]; then
  sed 's/{{N}}/2/' "$d/templates/revision_block.md" >> "$DEVDOC_I/checklist.md"
  mkdir -p "$DEVDOC_I/revisions/r2"
  exit 1
fi
exec "$d/scripts/revise.real.sh" "$@"
WRAP
  chmod +x "$P2/scripts/revise.sh"
  export DEVDOC_I="$I7"
  touch "$QB_DIR/revise.half"
  _body 'The statement of work, changed.'
  _pull
  _rc10
  h2="$(_last_sow)"
  grep -qxF "pull.sh: in-work release: revise.sh failed (exit 1) for Issue-7; sow_hash is unchanged and the next pull retries" <<<"$stderr"
  [ "$(_hash)" = "$h" ]
  [ "$(_revs 2)" = 1 ]
  [ "$(_state Issue-7 revision)" = 1 ]
  [ -z "$(_state Issue-7 pending_comments_file)" ]
  # Revision 1's step pointer and verified head, which revise.sh's lost
  # state write would have reset.
  _lib 'state_ctx_set_many wid Issue-7 int last_step 9 str last_step_name implement \
    str verified_head abc123 str preship_pin_head def456 str verified_by forward'
  [ "$(_state Issue-7 verified_head)" = abc123 ]
  # #1240: and the preship record, all eleven keys.
  _lib 'a=(); for k in "${PRESHIP_RECORD_KEYS[@]}"; do a+=(str "$k" "seeded-$k"); done
    state_ctx_set_many wid Issue-7 "${a[@]}"'
  [ "$(_state Issue-7 preship_verdict)" = seeded-preship_verdict ]
  # The next pull finds the new block's draft [ ]: rule 4 reconciles.
  rm "$QB_DIR/revise.half"
  _pull
  _ok
  [ "$(_revs 2)" = 1 ]
  [ "$(_revs 3)" = 0 ]
  [ "$(_state Issue-7 revision)" = 2 ]
  [ "$(_state Issue-7 pending_comments_file)" = "$I7/revisions/r1/comments.md" ]
  # ...and resets what revise.sh's state write resets.
  [ "$(_state Issue-7 last_step)" = 0 ]
  local k
  for k in last_step_name verified_head preship_pin_head verified_by; do
    [ -z "$(_state Issue-7 "$k")" ] || { echo "$k=$(_state Issue-7 "$k")" >&2; return 1; }
  done
  # #1240: sow rule 4's recovered revise write clears the verdict record.
  local rk; rk="$(_lib 'printf "%s\n" "${PRESHIP_RECORD_KEYS[@]}"')"
  [ "$(wc -l <<<"$rk")" -eq 11 ]
  for k in $rk; do
    [ -z "$(_state Issue-7 "$k")" ] || { echo "$k=$(_state Issue-7 "$k")" >&2; return 1; }
  done
  [ "$(_count "$(_line "$h" "$h2")" "$I7/revisions/r1/comments.md")" = 1 ]
  [ "$(_hash)" = "$h2" ]
}

# _rev2 <n>: Issue-<n> scaffolded, released once into revision 2 (whose draft
# is then done), its text changed again; prints nothing. RH is its sow_hash.
_rev2() {
  _baseline "$1" "Revision one text of $1."
  _mark "$1" draft x
  _body "Revision two text of $1."
  _pull "$1"
  _ok "$1"
  [ "$(_revs 2 "$1")" = 1 ]
  [ "$(_state "Issue-$1" revision)" = 2 ]
  _mark "$1" draft x
  RH="$(_hash "$1")"
  _body "Revision three text of $1."
}

# _rev3 <n> <leg>: the last pull of Issue-<n> opened revision 3 from r2.
_rev3() {
  local d="$DEVDOC/Issue-$1" h2
  _ok "$1" || { echo "$2" >&2; return 1; }
  h2="$(_last_sow)"
  [ "$(_count "$(_line "$RH" "$h2")" "$d/revisions/r2/comments.md")" = 1 ] || { echo "$2: r2" >&2; return 1; }
  [ "$(grep -c 'statement of work changed' "$d/revisions/r1/comments.md")" = 1 ] || { echo "$2: r1" >&2; return 1; }
  [ "$(_revs 2 "$1")" = 1 ] || { echo "$2: two revision 2 blocks" >&2; return 1; }
  [ "$(_revs 3 "$1")" = 1 ] || { echo "$2: no revision 3" >&2; return 1; }
  [ "$(_state "Issue-$1" revision)" = 3 ] || { echo "$2: state $(_state "Issue-$1" revision)" >&2; return 1; }
  [ "$(_state "Issue-$1" pending_comments_file)" = "$d/revisions/r2/comments.md" ] || { echo "$2: pending" >&2; return 1; }
  [ "$(_hash "$1")" = "$h2" ]
}

@test "release: revision 2 parked and resumed, displaced and returned, operator-parked and re-pulled each give r2, ## Revision 3 and state revision 3" {
  # Parked and resumed.
  _rev2 21
  run --separate-stderr "$P2/scripts/park.sh" wid Issue-21
  [ "$status" -eq 0 ] || { echo "park: $stderr" >&2; return 1; }
  run --separate-stderr "$P2/scripts/resume.sh" wid Issue-21
  [ "$status" -eq 0 ] || { echo "resume: $stderr" >&2; return 1; }
  _pull 21
  _rev3 21 "parked and resumed"
  # Displaced by another pull, and returned to by a re-pull.
  _rev2 22
  _pull 9
  _ok 9
  grep -qE '^Issue-22 *= *true' "$DA_HOME/state/wid.toml"
  _body "Revision three text of 22."
  _pull 22
  _rev3 22 "displaced and returned"
  # Operator-parked and re-pulled: the promote resets state revision to 1.
  _rev2 23
  run --separate-stderr "$P2/scripts/park.sh" wid Issue-23
  [ "$status" -eq 0 ] || { echo "park: $stderr" >&2; return 1; }
  _pull 23
  _rev3 23 "operator-parked and re-pulled"
}

# ---- baseline -------------------------------------------------------------------

@test "baseline: an equal hash writes nothing" {
  _baseline
  local h before after
  h="$(_hash)"
  # sow_baseline alone, rule 3: checklist, state and revisions/ unchanged by sha.
  _sums() { { sha256sum "$I7/checklist.md" "$DA_HOME/state/wid.toml" "$I7/sow_hash"
             find "$I7" -path "$I7/revisions*" | sort; } ; }
  before="$(_sums)"
  run _lib 'SOW_READ=ok; sow_baseline wid Issue-7 "$1" "$2"; echo "$SOW_RULE"' "$I7" "$h"
  [ "$status" -eq 0 ]
  [ "$output" = 3 ]
  after="$(_sums)"
  [ "$before" = "$after" ]
  # And end to end: the same text again, draft [x], no release.
  _pull
  _ok
  [ "$(_last_sow)" = "$h" ]
  [ "$(_hash)" = "$h" ]
  [ ! -e "$I7/revisions" ]
  [ "$(_revs 2)" = 0 ]
  [ ! -e "$I7/STUCK" ]
}

@test "baseline: an absent sow_hash is written, with no revision" {
  # Issue-7's draft is [x]: with no baseline, rule 2 still only writes H'.
  [ ! -e "$I7/sow_hash" ]
  _body 'Some statement of work.'
  _pull
  _ok
  [ "$(_hash)" = "$(_last_sow)" ]
  [ "$(cat "$I7/sow_hash")" = "$(_last_sow)" ]
  [ "$(wc -c < "$I7/sow_hash")" = 65 ]
  [ ! -e "$I7/revisions" ]
  [ "$(_revs 2)" = 0 ]
  [ ! -e "$I7/STUCK" ]
  [ ! -e "$I7/sow_hash.tmp" ]
}

@test "baseline: draft [ ] and [~] rebase without a revision" {
  local g
  for g in ' ' '~'; do
    _cl7 "$g" ' '
    rm -f "$I7/sow_hash"
    _baseline 7 "Draft [$g] text."
    _body "Draft [$g] text, changed."
    _pull
    _ok
    [ "$(_hash)" = "$(_last_sow)" ] || { echo "[$g]: not rebased" >&2; return 1; }
    [ ! -e "$I7/revisions" ]
    [ "$(_revs 2)" = 0 ]
    [ ! -e "$I7/STUCK" ]
    [ "$(_state Issue-7 revision)" = 1 ]
  done
}

@test "baseline: an all-done active block is neither revised nor STUCK" {
  local h h2
  _baseline
  h="$(_hash)"
  sed -i 's/^- \[ \]/- [x]/' "$I7/checklist.md"
  _body 'Changed after the work finished.'
  _pull
  _ok
  h2="$(_last_sow)"
  [ "$h2" != "$h" ]
  [ "$(_hash)" = "$h" ]
  [ ! -e "$I7/revisions" ]
  [ "$(_revs 2)" = 0 ]
  [ ! -e "$I7/STUCK" ]
  grep -qF "pull: statement of work changed after the work finished (sow_hash $h -> $h2); not reopened" "$I7/checklist.md"
  # With no baseline at all, rule 1 still comes first: nothing written, <old> is none.
  rm "$I7/sow_hash"
  _pull
  _ok
  [ ! -e "$I7/sow_hash" ]
  grep -qF "pull: statement of work changed after the work finished (sow_hash none -> $h2); not reopened" "$I7/checklist.md"
  # A later pull meeting the same two hashes prints the line but logs nothing new.
  _pull
  _ok
  [[ "$stderr" == *"statement of work changed after the work finished (sow_hash none -> $h2)"* ]]
  [ "$(grep -cF "pull: statement of work changed after the work finished (sow_hash none -> $h2)" "$I7/checklist.md")" = 1 ]
}

@test "baseline: posting a statement comment leaves sow_hash equal" {
  _baseline
  local h
  h="$(_hash)"
  qf_crec 501 2002 2026-11-01T09:00:00Z "" $'```\ndevagent-sig v1 SENTINEL-a\n```'
  _pull
  _ok
  [ "$(_last_sow)" = "$h" ]
  [ "$(_hash)" = "$h" ]
  [ ! -e "$I7/revisions" ]
  [ "$(_revs 2)" = 0 ]
  [ ! -e "$I7/STUCK" ]
}

@test "baseline: a malformed sow_hash dies naming the file" {
  # Even on a finished issue: the check runs before the promote, ahead of every rule.
  sed -i 's/^- \[ \]/- [x]/' "$I7/checklist.md"
  printf 'nothex\n' > "$I7/sow_hash"
  _pull
  [ "$status" -eq 1 ]
  [ "$stderr" = "pull.sh: sow_hash is not one line of 64 lowercase hex digits: $I7/sow_hash; fix it, or delete it to accept the pulled text as the baseline" ]
  [ ! -e "$I7/issue.md" ]
  [ "$(cat "$I7/sow_hash")" = nothex ]
  # sow_baseline holds the same one rule.
  run --separate-stderr _lib 'SOW_READ=ok; sow_baseline wid Issue-7 "$1" "$2"' "$I7" "$(printf 'a%.0s' $(seq 64))"
  [ "$status" -eq 1 ]
  [ "$stderr" = "_: sow_hash is not one line of 64 lowercase hex digits: $I7/sow_hash; fix it, or delete it to accept the pulled text as the baseline" ]
}

@test "baseline: a failed post-fetch read skips the rules" {
  # A failed comment read is unknown to provenance (#716): under QF_OPTIONAL
  # it falls back to the trusted reporter, so the pull passes and rule 0 runs.
  qf_policy separate "${QF_OPTIONAL[@]}"
  qf_crec 501 2002 2026-11-01T09:00:00Z "" 'Approver words in the statement of work.'
  _baseline
  cp "$I7/sow_hash" "$BATS_TEST_TMPDIR/h"
  echo 1 > "$QB_DIR/crecs.rc"
  # draft [x]: no block.
  _pull
  _ok
  [ "$(_last_sow)" != "$(cat "$BATS_TEST_TMPDIR/h")" ]   # the comment is not in H'
  cmp "$I7/sow_hash" "$BATS_TEST_TMPDIR/h"
  [ "$(_revs 2)" = 0 ]
  [ ! -e "$I7/revisions" ]
  grep -qxF "pull.sh: $R0" <<<"$stderr"
  grep -qF "pull: $R0" "$I7/checklist.md"
  # draft [-] with implement [x]: no STUCK.
  _cl7 - x
  _pull
  _ok
  cmp "$I7/sow_hash" "$BATS_TEST_TMPDIR/h"
  [ ! -e "$I7/STUCK" ]
  grep -qxF "pull.sh: $R0" <<<"$stderr"
  grep -qF "pull: $R0" "$I7/checklist.md"
  # The read working again, the text unchanged: nothing written.
  rm "$QB_DIR/crecs.rc"
  _pull
  _ok
  [ "$(_last_sow)" = "$(cat "$BATS_TEST_TMPDIR/h")" ]
  cmp "$I7/sow_hash" "$BATS_TEST_TMPDIR/h"
  [ ! -e "$I7/STUCK" ]
  [ ! -e "$I7/revisions" ]
  [[ "$stderr" != *"sow_hash was not checked"* ]]
}

@test "baseline: a failed read on the first pull records the passed text, so the comment the plan never saw revises it (#953 redmr)" {
  # A failed comment read is unknown to provenance (#716): under QF_OPTIONAL
  # it falls back to the trusted reporter, so the pull passes and rule 0 runs.
  qf_policy separate "${QF_OPTIONAL[@]}"
  qf_crec 501 2002 2026-11-01T09:00:00Z "" 'Approver words in the statement of work.'
  echo 1 > "$QB_DIR/crecs.rc"
  [ ! -e "$DEVDOC/Issue-9" ]
  _pull 9
  _ok 9
  # The scaffolding pull writes H' (no comment) as the baseline.
  [ "$(_hash 9)" = "$(_last_sow)" ]
  grep -qxF "pull.sh: $R0S" <<<"$stderr"
  grep -qF "pull: $R0S" "$DEVDOC/Issue-9/checklist.md"
  [[ "$stderr" != *"$R0"* ]]
  local h
  h="$(_hash 9)"
  # The plan is built from that text; then the read works and the comment arrives.
  _mark 9 draft x
  rm "$QB_DIR/crecs.rc"
  _pull 9
  _ok 9
  [ "$(_last_sow)" != "$h" ]
  [ "$(_hash 9)" = "$(_last_sow)" ]
  [ "$(_revs 2 9)" = 1 ]
  grep -qxF "$(_line "$h" "$(_last_sow)")" "$DEVDOC/Issue-9/revisions/r1/comments.md"
}

@test "baseline: a failed read with no sow_hash on an existing issue writes none, and says so (#953 redmr)" {
  # A failed comment read is unknown to provenance (#716): under QF_OPTIONAL
  # it falls back to the trusted reporter, so the pull passes and rule 0 runs.
  qf_policy separate "${QF_OPTIONAL[@]}"
  qf_crec 501 2002 2026-11-01T09:00:00Z "" 'Approver words in the statement of work.'
  [ ! -e "$I7/sow_hash" ]
  echo 1 > "$QB_DIR/crecs.rc"
  _pull
  _ok
  [ ! -e "$I7/sow_hash" ]
  grep -qxF "pull.sh: $R0W" <<<"$stderr"
  [[ "$stderr" != *"$R0"* && "$stderr" != *"$R0S"* ]]
  # The read working again: rule 2 writes H', the comment in it.
  rm "$QB_DIR/crecs.rc"
  _pull
  _ok
  [ "$(_hash)" = "$(_last_sow)" ]
  [ ! -e "$I7/revisions" ]
}

@test "recovery: rule 4's lost-write keys are revise.sh's comment-revision keys (#953 redmr)" {
  # The two writes must reset the same keys: a key revise.sh gains (as #1125
  # added verified_by) must reach rule 4's recovery too.
  local rk sk
  rk="$(grep -A1 'state_ctx_set_many "$PROJECT" "$ISSUE" int revision "$n_new" str pending_comments_file' \
    "$PLUGIN_ROOT/scripts/revise.sh" | grep -oE '(int|str) [a-z_]+' | awk '$2 != "revision" {print $2}' | sort)"
  sk="$(grep -A1 'upd+=(str pending_comments_file' "$PLUGIN_ROOT/scripts/lib/sow.sh" \
    | grep -oE '(int|str) [a-z_]+' | awk '{print $2}' | sort)"
  [ -n "$rk" ] && [ -n "$sk" ]
  [ "$rk" = "$sk" ] || { printf 'revise.sh: %s\nsow.sh: %s\n' "$rk" "$sk" >&2; return 1; }
  [[ "$sk" == *verified_by* ]]
}

# ---- stuck ----------------------------------------------------------------------

@test "stuck: draft [-] with implement [x] writes STUCK naming the change, no block, sow_hash kept" {
  _cl7 - x
  _baseline
  local h h2
  h="$(_hash)"
  _body 'The statement of work, changed.'
  _pull
  _ok
  h2="$(_last_sow)"
  [ -f "$I7/STUCK" ]
  grep -qxF "Reason:      $(_line "$h" "$h2")" "$I7/STUCK"
  [ "$(_hash)" = "$h" ]
  [ "$(_revs 2)" = 0 ]
  [ ! -e "$I7/revisions" ]
  grep -qxF -- '- [!]  4. scope' "$I7/checklist.md"
}

@test "stuck: an operator STUCK holds the in-work release until unstuck; then the next pull revises" {
  _cl7 x ' '
  _baseline
  local h h2 hold
  h="$(_hash)"
  # The operator stops the issue at scope, after draft.
  _mark 7 scope '!'
  printf 'Reason:      operator: wait for legal\n' > "$I7/STUCK"
  _body 'The statement of work, changed.'
  _pull
  _ok
  h2="$(_last_sow)"
  hold="$(_line "$h" "$h2"); not applied while the issue is STUCK: the first pull after /devagent:unstuck applies it"
  [[ "$stderr" == *"$hold"* ]]
  [ "$(_revs 2)" = 0 ]
  [ ! -e "$I7/revisions" ]
  [ "$(_hash)" = "$h" ]
  [ "$(cat "$I7/STUCK")" = "Reason:      operator: wait for legal" ]
  grep -qxF -- '- [!]  4. scope' "$I7/checklist.md"
  # Held again on the next pull: logged once, still no block.
  _pull
  _ok
  [ "$(grep -cF "pull: $hold" "$I7/checklist.md")" = 1 ]
  [ "$(_revs 2)" = 0 ]
  # Unstuck: the next pull applies the change (rule 5).
  rm "$I7/STUCK"
  _mark 7 scope ' '
  _pull
  _ok
  [ "$(_revs 2)" = 1 ]
  [ "$(_count "$(_line "$h" "$h2")" "$I7/revisions/r1/comments.md")" = 1 ]
  [ "$(_hash)" = "$h2" ]
}

@test "stuck: a STUCK that stands is not rewritten by the next pull's rule 6" {
  _cl7 - x
  _baseline
  local h h2
  h="$(_hash)"
  _body 'The statement of work, changed.'
  _pull
  _ok
  h2="$(_last_sow)"
  grep -qxF "Reason:      $(_line "$h" "$h2")" "$I7/STUCK"
  # The operator adds to the reason; the next pull leaves the file alone.
  printf 'Note:        operator: looking into it\n' >> "$I7/STUCK"
  cp "$I7/STUCK" "$BATS_TEST_TMPDIR/stuck.before"
  _pull
  _ok
  cmp "$I7/STUCK" "$BATS_TEST_TMPDIR/stuck.before"
  [[ "$stderr" == *"not applied while the issue is STUCK"* ]]
  [ "$(_hash)" = "$h" ]
  [ "$(_revs 2)" = 0 ]
}

@test "stuck: stuck.sh failing exits 10 with sow_hash kept" {
  _cl7 - x
  _baseline
  local h h2 n
  h="$(_hash)"
  _body 'The statement of work, changed.'
  # stuck.sh's guard read is the third plain events call of the next pull.
  n="$(cat "$QB_DIR/events.n")"
  echo 1 > "$QB_DIR/events.$((n + 3)).rc"
  _pull
  _rc10
  grep -qE '^pull\.sh: in-work release: stuck\.sh failed \(exit [0-9]+\) for Issue-7; sow_hash is unchanged and the next pull retries$' <<<"$stderr"
  [ ! -e "$I7/STUCK" ]
  [ "$(_hash)" = "$h" ]
  [ -f "$I7/issue.md" ]
  # The next pull retries and marks it STUCK.
  _pull
  _ok
  h2="$(_last_sow)"
  grep -qxF "Reason:      $(_line "$h" "$h2")" "$I7/STUCK"
  [ "$(_hash)" = "$h" ]
}

# ---- oneshot --------------------------------------------------------------------

@test "oneshot: implement [x] and [~] write STUCK with no block and sow_hash kept; implement [ ] rebases" {
  local h h2 g
  # implement [ ]: nothing has acted on the text, so H' is the new baseline.
  _oneshot ' '
  _baseline
  _body 'Oneshot text, changed once.'
  _pull
  _ok
  h="$(_last_sow)"
  [ "$(_hash)" = "$h" ]
  [ ! -e "$I7/STUCK" ]
  _body 'Oneshot text, changed twice.'
  for g in x '~'; do
    _oneshot "$g"
    rm -f "$I7/STUCK"
    _pull
    _ok
    h2="$(_last_sow)"
    [ -f "$I7/STUCK" ] || { echo "[$g]: no STUCK" >&2; return 1; }
    grep -qxF "Reason:      $(_line "$h" "$h2")" "$I7/STUCK"
    [ "$(_hash)" = "$h" ]
    [ "$(_revs 2)" = 0 ]
    [ ! -e "$I7/revisions" ]
  done
}
