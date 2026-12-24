#!/usr/bin/env bats

bats_require_minimum_version 1.5.0   # #803: run --separate-stderr for wbs order --dry-run

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
# #322: hermetic env (pins / git config / TZ / locale)
. "$(dirname "$BATS_TEST_FILENAME")/lib/hermetic-env.bash"
# #703: stub issue backends + network shims (no real tracker call)
. "$(dirname "$BATS_TEST_FILENAME")/helpers/wbs-tracker.bash"
# #749: lock stubs (devdoc_lock_stub_holder)
. "$(dirname "$BATS_TEST_FILENAME")/helpers/devdoc-repo.bash"

setup() {
  TMPROOT="$(mktemp -d)"
  TMPDEV="$TMPROOT/devdoc"
  mkdir -p "$TMPDEV"
  export HOME="$TMPROOT/home"
  mkdir -p "$HOME/.claude/devagent/state" "$HOME/.claude/devagent/secrets"

  # Minimum config: testproj points devdoc at $TMPDEV.
  cat > "$HOME/.claude/devagent/config.toml" <<EOF
[defaults]
checklist_template = "standard"

[project.testproj]
source_dir = "$TMPROOT/src"
devdoc_dir = "$TMPDEV"

[project.testproj.issue_source]
backend = "github"
repo    = "acme/testproj"

[project.testproj.code_source]
backend  = "github"
upstream = "acme/testproj"

[project.testproj.permissions]
push_mr            = true
merge_to_all_prs   = true
commit_devdoc      = false
transition_issue   = true
cleanup_on_merge   = false
EOF
  mkdir -p "$TMPROOT/src"

  # #703: wbs update asks the tracker for leaf state. Every backend here is a
  # stub, and gh/glab/curl are shims that log to network.log, which teardown
  # asserts absent. The config above sets no dir_prefix, so the tracker
  # sources stay unconfigured unless a test calls _with_dir_prefix.
  export TMPROOT
  export DEVAGENT_ISSUE_BACKEND_DIR="$TMPROOT/backends"
  wbs_tracker_install_stub "$DEVAGENT_ISSUE_BACKEND_DIR"
  # #704: the MR phase's code backend is the same stub; with no issue-mrs
  # file it exits 78 (no lookup), so no expectation here changes.
  export DEVAGENT_CODE_BACKEND_DIR="$TMPROOT/code-backends"
  wbs_mr_install_stub "$DEVAGENT_CODE_BACKEND_DIR"
  wbs_tracker_install_shims "$TMPROOT/shims" "$TMPROOT/network.log"
  export PATH="$TMPROOT/shims:$PATH"
}

teardown() {
  # #703: no test may reach a real tracker CLI (U6: a failing teardown fails)
  [ ! -e "$TMPROOT/network.log" ]
  rm -rf "$TMPROOT"
}

# #703: configure the origin tracker source (issue_source gains dir_prefix).
_with_dir_prefix() {
  python3 "$REPO/scripts/lib/_toml.py" set "$HOME/.claude/devagent/config.toml" \
    project.testproj.issue_source.dir_prefix '"Issue-"'
  run python3 "$REPO/scripts/lib/_toml.py" get "$HOME/.claude/devagent/config.toml" \
    project.testproj.issue_source.dir_prefix
  [ "$output" = "Issue-" ]
}

# Helper: write an arbitrary scalar to the project state via the
# production toml helper (the script reads via state_get).
_state_set() {
  local key="$1" value="$2"
  python3 "$REPO/scripts/lib/_toml.py" set \
    "$HOME/.claude/devagent/state/testproj.toml" "$key" "\"$value\""
}
_state_set_int() {
  local key="$1" value="$2"
  python3 "$REPO/scripts/lib/_toml.py" set-int \
    "$HOME/.claude/devagent/state/testproj.toml" "$key" "$value"
}
_init_state() {
  # state_init from lib/state.sh handles the touch + initial keys.
  bash -c "source $REPO/scripts/lib/paths.sh; \
           source $REPO/scripts/lib/io.sh; \
           source $REPO/scripts/lib/state.sh; \
           state_init testproj"
}

@test "wbs init scaffolds WBS.md from template" {
  run bash "$REPO/scripts/wbs.sh" init testproj
  [ "$status" -eq 0 ]
  [ -f "$TMPDEV/WBS.md" ]
  grep -q "# testproj WBS" "$TMPDEV/WBS.md"
  grep -q "Recognized keys" "$TMPDEV/WBS.md"
}

@test "wbs init resolves project from single-project config when no arg" {
  run bash "$REPO/scripts/wbs.sh" init
  [ "$status" -eq 0 ]
  [ -f "$TMPDEV/WBS.md" ]
  grep -q "# testproj WBS" "$TMPDEV/WBS.md"
}

@test "wbs init is idempotent (refuses to overwrite without --force)" {
  bash "$REPO/scripts/wbs.sh" init testproj
  echo "hand-edited content" >> "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" init testproj
  [ "$status" -ne 0 ]
  grep -q "hand-edited content" "$TMPDEV/WBS.md"
}

@test "wbs init --force overwrites existing file" {
  bash "$REPO/scripts/wbs.sh" init testproj
  echo "hand-edited" >> "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" init testproj --force
  [ "$status" -eq 0 ]
  run grep -q "hand-edited" "$TMPDEV/WBS.md"
  [ "$status" -ne 0 ]
}

@test "wbs init --force over an existing WBS.md writes the template bytes (#764)" {
  mkdir -p "$TMPDEV/templates"
  printf '# {{PROJECT}} WBS\r\nX\r\n' > "$TMPDEV/templates/wbs_template.md"
  bash "$REPO/scripts/wbs.sh" init testproj
  echo "hand-edited" >> "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" init testproj --force
  [ "$status" -eq 0 ]
  printf '# testproj WBS\r\nX\r\n' > "$TMPROOT/expected.md"
  cmp "$TMPROOT/expected.md" "$TMPDEV/WBS.md"
}

@test "wbs init over an existing WBS.md is refused and leaves it byte-identical (#764)" {
  bash "$REPO/scripts/wbs.sh" init testproj
  echo "hand-edited" >> "$TMPDEV/WBS.md"
  cp "$TMPDEV/WBS.md" "$TMPROOT/before.md"
  run bash "$REPO/scripts/wbs.sh" init testproj
  [ "$status" -eq 1 ]
  [[ "$output" == *"exists; pass --force to overwrite"* ]]
  cmp "$TMPROOT/before.md" "$TMPDEV/WBS.md"
}

@test "wbs init honors an L2 devdoc wbs_template override (#341)" {
  mkdir -p "$TMPDEV/templates"
  printf '# {{PROJECT}} WBS\nCUSTOM-L2-MARKER\n' > "$TMPDEV/templates/wbs_template.md"
  run bash "$REPO/scripts/wbs.sh" init testproj
  [ "$status" -eq 0 ]
  grep -q "CUSTOM-L2-MARKER" "$TMPDEV/WBS.md"
  grep -q "# testproj WBS" "$TMPDEV/WBS.md"
}

@test "wbs init honors an L1 [project.paths].wbs_template override, shadowing devdoc (#341)" {
  # The pre-#341 hand-rolled loop skipped layer 1 entirely — this is the bug.
  mkdir -p "$TMPDEV/templates"
  printf '# {{PROJECT}} WBS\nCUSTOM-L2-MARKER\n' > "$TMPDEV/templates/wbs_template.md"
  local override="$TMPROOT/my_wbs.md"
  printf '# {{PROJECT}} WBS\nCUSTOM-L1-MARKER\n' > "$override"
  cat >> "$HOME/.claude/devagent/config.toml" <<EOF

[project.testproj.paths]
wbs_template = "$override"
EOF
  run bash "$REPO/scripts/wbs.sh" init testproj
  [ "$status" -eq 0 ]
  grep -q "CUSTOM-L1-MARKER" "$TMPDEV/WBS.md"
  run grep -q "CUSTOM-L2-MARKER" "$TMPDEV/WBS.md"
  [ "$status" -ne 0 ]
}

@test "wbs init dies with a clear message when no wbs_template resolves (#341 set -e)" {
  # No devdoc/L1 override AND an empty plugin templates dir → template_resolve
  # returns rc 1. Under set -euo pipefail the command-substitution must not abort
  # the script before the explicit die — the operator gets a diagnostic, not a
  # bare silent exit.
  local emptytpl="$TMPROOT/empty-templates"; mkdir -p "$emptytpl"
  DEVAGENT_PLUGIN_TEMPLATES="$emptytpl" run bash "$REPO/scripts/wbs.sh" init testproj
  [ "$status" -ne 0 ]
  [[ "$output" == *"no wbs_template.md found"* ]]
}

@test "wbs show prints WBS.md contents" {
  cp "$REPO/tests/fixtures/wbs/simple.md" "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" show testproj
  [ "$status" -eq 0 ]
  [[ "$output" == *"Top"* ]]
  [[ "$output" == *"Leaf A"* ]]
  [[ "$output" == *"Leaf B"* ]]
}

@test "wbs show --depth 1 hides children below depth 1" {
  cp "$REPO/tests/fixtures/wbs/nested.md" "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" show testproj --depth 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"Root"* ]]
  [[ "$output" == *"Subgoal A"* ]]
  [[ "$output" != *"Subsubgoal A1"* ]]
}

@test "wbs show --milestone M2 filters to that milestone subtree" {
  cp "$REPO/tests/fixtures/wbs/nested.md" "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" show testproj --milestone M2
  [ "$status" -eq 0 ]
  [[ "$output" == *"Root"* ]]
}

@test "wbs show errors when WBS.md missing" {
  run bash "$REPO/scripts/wbs.sh" show testproj
  [ "$status" -ne 0 ]
  [[ "$output" == *"not found"* ]]
}

@test "wbs show --depth with no value fails with a clear message (A22)" {
  cp "$REPO/tests/fixtures/wbs/nested.md" "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" show testproj --depth
  [ "$status" -ne 0 ]
  [[ "$output" != *"unbound variable"* ]]
  [[ "$output" == *"--depth"* ]]
}

@test "wbs show --milestone with no value fails with a clear message (A22)" {
  cp "$REPO/tests/fixtures/wbs/nested.md" "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" show testproj --milestone
  [ "$status" -ne 0 ]
  [[ "$output" != *"unbound variable"* ]]
  [[ "$output" == *"--milestone"* ]]
}

@test "wbs update appends a new entry for an active issue not yet in WBS" {
  cat > "$TMPDEV/WBS.md" <<EOF
# testproj WBS

- [ ] Existing milestone {est: 2w, milestone: M1}
  - [x] Old leaf {issue: Issue-1, est: 1w}
EOF
  _init_state
  _state_set active_issue "Issue-2"
  _state_set issue_dir "$TMPDEV/Issue-2"
  _state_set_int last_step 3
  _state_set last_step_name "improve"
  mkdir -p "$TMPDEV/Issue-2"
  cat > "$TMPDEV/Issue-2/checklist.md" <<'EOF'
# Issue-2 — Workflow checklist
Template: standard

## Revision 1
- [x] 0. pull
- [~] 5. improve

## Log
- 2026-05-19 10:00  pull: fetched
EOF
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  grep -q "Issue-2" "$TMPDEV/WBS.md"
}

@test "wbs update is idempotent (running twice produces same file)" {
  cp "$REPO/tests/fixtures/wbs/simple.md" "$TMPDEV/WBS.md"
  _init_state
  _state_set active_issue "Issue-1"
  _state_set issue_dir "$TMPDEV/Issue-1"
  _state_set_int last_step 0
  _state_set last_step_name "pull"
  mkdir -p "$TMPDEV/Issue-1"
  echo "# Issue-1 — Workflow checklist" > "$TMPDEV/Issue-1/checklist.md"
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.md.input"
  bash "$REPO/scripts/wbs.sh" update testproj
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.md.first"
  cmp "$TMPDEV/WBS.md.input" "$TMPDEV/WBS.md.first"
  bash "$REPO/scripts/wbs.sh" update testproj
  diff "$TMPDEV/WBS.md" "$TMPDEV/WBS.md.first"
}

@test "wbs usage names update --offline, the tracker and linked MRs (#703, #704)" {
  run bash "$REPO/scripts/wbs.sh"
  [ "$status" -eq 2 ]
  [[ "$output" =~ update\ \[--offline\]\ +set\ issue-leaf\ glyphs\ from\ the\ tracker,\ linked\ MRs,\ else\ checklists\;\ add\ the\ active\ issue ]]
}

@test "updatewbs.md command file exists and references wbs.sh update" {
  [ -f "$REPO/commands/updatewbs.md" ]
  # #446: the invocation now goes through ${CLAUDE_PLUGIN_ROOT}, so the path is
  # quoted (`scripts/wbs.sh" update`); tolerate both the bare and quoted forms.
  grep -qE 'scripts/wbs\.sh"? update' "$REPO/commands/updatewbs.md"
}

@test "wbs update reconciles in-progress leaf from checklist truth" {
  cat > "$TMPDEV/WBS.md" <<EOF
# testproj WBS

- [ ] Plan {est: 1w}
  - [ ] Working leaf {issue: Issue-9, est: 1w}
EOF
  mkdir -p "$TMPDEV/Issue-9"
  cat > "$TMPDEV/Issue-9/checklist.md" <<'EOF'
- [x]  0. pull
- [x]  2. draft
- [~]  9. implement
- [ ] 13. analyze
EOF
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  grep -q "\[~\] Working leaf" "$TMPDEV/WBS.md"
}

@test "wbs update reconciles done leaf when all steps complete (works AFTER active_issue cleared)" {
  cat > "$TMPDEV/WBS.md" <<EOF
# testproj WBS

- [ ] Plan {est: 1w}
  - [~] Working leaf {issue: Issue-9, est: 1w}
EOF
  mkdir -p "$TMPDEV/Issue-9"
  cat > "$TMPDEV/Issue-9/checklist.md" <<'EOF'
- [x]  0. pull
- [x]  2. draft
- [x]  9. implement
- [x] 13. analyze
- [x] 23. cleanup
EOF
  # Note: NO active_issue set. Mimics the post-cleanup state where the
  # operator runs wbs update and the issue's leaf must still flip to [x].
  # #703: with a tracker configured, an all-done checklist on an issue the
  # tracker still lists open is [~]; the sibling test below closes it.
  _with_dir_prefix
  printf '9\topen\n' > "$TMPROOT/state-list.github"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  grep -qxF -- '  - [~] Working leaf {issue: Issue-9, est: 1w, status_src: tracker}' "$TMPDEV/WBS.md"
}

@test "wbs update reconciles done leaf once the tracker closes the issue (#703)" {
  cat > "$TMPDEV/WBS.md" <<EOF
# testproj WBS

- [ ] Plan {est: 1w}
  - [~] Working leaf {issue: Issue-9, est: 1w}
EOF
  mkdir -p "$TMPDEV/Issue-9"
  printf '%s\n' '- [x]  0. pull' '- [x] 23. cleanup' > "$TMPDEV/Issue-9/checklist.md"
  _with_dir_prefix
  printf '9\tdone\n' > "$TMPROOT/state-list.github"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  grep -qxF -- '  - [x] Working leaf {issue: Issue-9, est: 1w, status_src: tracker}' "$TMPDEV/WBS.md"
}

@test "wbs update is idempotent (no spurious diff on a fully-reconciled WBS)" {
  cat > "$TMPDEV/WBS.md" <<EOF
# testproj WBS

- [ ] Plan {est: 1w}
  - [x] Done leaf {issue: Issue-3, est: 1w, status_src: checklist}
EOF
  mkdir -p "$TMPDEV/Issue-3"
  cat > "$TMPDEV/Issue-3/checklist.md" <<'EOF'
- [x]  0. pull
- [x] 23. cleanup
EOF
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.md.input"
  bash "$REPO/scripts/wbs.sh" update testproj
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.md.first"
  cmp "$TMPDEV/WBS.md.input" "$TMPDEV/WBS.md.first"
  bash "$REPO/scripts/wbs.sh" update testproj
  diff "$TMPDEV/WBS.md" "$TMPDEV/WBS.md.first"
}

@test "wbs update --if-exists silently no-ops when WBS.md missing" {
  # No WBS.md created.
  run bash "$REPO/scripts/wbs.sh" update testproj --if-exists
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "wbs update (no --if-exists) errors when WBS.md missing" {
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing"* ]]
}

# #702 — no local checklist is no signal
#
# A leaf whose Issue-N/checklist.md is missing, or has no step rows, keeps
# its glyph. Fixtures are in canonical rendered form, so an unchanged file
# round-trips byte-identical and one whole-file diff checks every leg. The
# Issue-9 control leaf proves reconcile still runs in the same invocation.
# Only the auto-add test sets active_issue. Elsewhere the scan fallback can
# select only a checklist that is already a WBS leaf, so nothing is auto-added.

_reconciled_control_issue() {
  mkdir -p "$TMPDEV/Issue-9"
  cat > "$TMPDEV/Issue-9/checklist.md" <<'EOF'
- [x]  0. pull
- [x] 23. cleanup
EOF
}

# Run update and diff WBS.md against its pre-run copy edited by sed expr $1.
_update_expecting() {
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.expected"
  sed -i "$1" "$TMPDEV/WBS.expected"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  diff "$TMPDEV/WBS.md" "$TMPDEV/WBS.expected"
}

@test "wbs update keeps every non-pending glyph on a leaf with no Issue-N directory (#702)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [x] Closed on tracker {issue: Issue-25, est: 1w}
  - [~] Mid-flight elsewhere {issue: Issue-26, est: 1w}
  - [-] Skipped leaf {issue: Issue-27, est: 1w}
  - [P] Parked leaf {issue: Issue-28, est: 1w}
  - [!] Stuck leaf {issue: Issue-29, est: 1w}
  - [?] Blocked leaf {issue: Issue-30, est: 1w}
  - [ ] Reconciled control {issue: Issue-9, est: 1w}
EOF
  _reconciled_control_issue
  _update_expecting 's/^  - \[ \] Reconciled control \(.*\)}$/  - [x] Reconciled control \1, status_src: checklist}/'
}

@test "wbs update keeps the glyph on a leaf whose checklist has no step rows (#702)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [x] Header-only checklist {issue: Issue-31, est: 1w}
  - [P] Empty checklist {issue: Issue-32, est: 1w}
  - [ ] Reconciled control {issue: Issue-9, est: 1w}
EOF
  mkdir -p "$TMPDEV/Issue-31" "$TMPDEV/Issue-32"
  cat > "$TMPDEV/Issue-31/checklist.md" <<'EOF'
# Issue-31 — Workflow checklist
Template: standard

## Revision 1

## Log
- 2026-10-07 10:00  pull: fetched
EOF
  : > "$TMPDEV/Issue-32/checklist.md"
  _reconciled_control_issue
  _update_expecting 's/^  - \[ \] Reconciled control \(.*\)}$/  - [x] Reconciled control \1, status_src: checklist}/'
}

@test "wbs update still sets [ ] from a checklist whose step rows show no progress (#702 control)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [x] Stale local checklist {issue: Issue-33, est: 1w}
EOF
  mkdir -p "$TMPDEV/Issue-33"
  cat > "$TMPDEV/Issue-33/checklist.md" <<'EOF'
- [ ]  0. pull
- [ ]  2. draft
EOF
  _update_expecting 's/^  - \[x\] Stale local checklist \(.*\)}$/  - [ ] Stale local checklist \1, status_src: checklist}/'
}

@test "wbs update auto-adds an active issue with no checklist as [ ] (#702)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [ ] Existing milestone {est: 2w, milestone: M1}
  - [x] Old leaf {issue: Issue-1, est: 1w}
EOF
  _init_state
  _state_set active_issue "Issue-7"
  _update_expecting '$a- [ ] Unassigned\n  - [ ] Issue-7 {issue: Issue-7, est: ?w}'
}

@test "wbs update: an explicit issue replaces the slot's (#884)" {
  # Step 21 is handed the issue its chain is on; the slot may have moved since.
  mkdir -p "$TMPDEV/Issue-7" "$TMPDEV/Issue-8"
  printf '# testproj WBS\n\n- [ ] Existing milestone {est: 2w, milestone: M1}\n' > "$TMPDEV/WBS.md"
  _init_state
  _state_set active_issue "Issue-8"
  run bash "$REPO/scripts/wbs.sh" update testproj Issue-7
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" != *"ignoring extra arg"* ]]
  grep -qF '{issue: Issue-7, est: ?w}' "$TMPDEV/WBS.md"
  ! grep -qF 'Issue-8' "$TMPDEV/WBS.md" || false
}

@test "wbs update: an extra arg that is no issue still warns (#884)" {
  mkdir -p "$TMPDEV/Issue-7" "$TMPDEV/Issue-8" "$TMPDEV/reports"
  _init_state
  _state_set active_issue "Issue-8"
  local a
  # no such directory, a path, a directory that is no issue's, and a second
  # issue after the first
  for a in "Issue-99" "./Issue-7" "reports" "Issue-8 Issue-7"; do
    printf '# testproj WBS\n\n- [ ] Existing milestone {est: 2w, milestone: M1}\n' > "$TMPDEV/WBS.md"
    # shellcheck disable=SC2086
    run bash "$REPO/scripts/wbs.sh" update testproj $a
    [ "$status" -eq 0 ] || { echo "$a: $output"; false; }
    [[ "$output" == *"wbs update: ignoring extra arg '${a##* }'"* ]] || { echo "$a: $output"; false; }
    grep -qF '{issue: Issue-8, est: ?w}' "$TMPDEV/WBS.md" || { echo "$a"; cat "$TMPDEV/WBS.md"; false; }
  done
}

# #700 — active revision block decides [x]
#
# A leaf is [x] when checklist_current_step reports done (the differences
# are in the scripts/wbs-update.sh header): only the step rows after the last
# `## Revision` heading count, matched the way _checklist_line_re matches
# them. Progress ([~]) and no signal (#702) still
# read every row in the file. Each fixture helper writes one checklist and
# nothing else, so the agreement test runs the real reader on the same bytes.

# Run a function from the real libs (revision.sh sources paths, io, config,
# artifact, state and checklist).
_lib700() {
  bash -c 'source "$1/scripts/lib/revision.sh"; shift; "$@"' _ "$REPO" "$@"
}

# Write stdin to $TMPDEV/<id>/checklist.md.
_cl700() {
  mkdir -p "$TMPDEV/$1"
  cat > "$TMPDEV/$1/checklist.md"
}

# F1: the issue's minimal repro. Revision 1 abandoned, Revision 2 done.
_f700_repro() {
  _cl700 "$1" <<'EOF'
## Revision 1
- [x]  0. pull
- [x]  2. draft
- [ ]  7. tighten
- [ ] 23. cleanup

## Log
- 2026-10-07 10:00  pull: fetched

## Revision 2
- [x]  2. draft
- [x]  7. tighten
- [x] 23. cleanup
EOF
}

# F2: factor-ai Issue-85 shape. Pre-#558 numbering, Revision 1 stopped at
# tighten, Revision 2 ran to cleanup; `Active revision:` still reads 1.
_f700_issue85() {
  _cl700 "$1" <<'EOF'
# Issue-85 — Workflow checklist

State key: [ ] pending  [x] done  [-] skipped  [!] stuck  [~] in-progress  [?] blocked-external  [P] parked

Template: standard
Created: 2026-07-27T00:57:14-04:00
Active revision: 1

## Revision 1

- [x]  0. pull
- [-] 22. research
- [x]  1. draft
- [x] 23. spike
- [x]  2. scope
- [x]  3. improve
- [x]  4. prune
- [ ]  5. tighten
- [ ]  6. branch
- [ ]  7. implement
- [ ]  8. quality
- [ ]  9. document
- [ ] 10. commit
- [ ] 11. analyze
- [ ] 12. draftmr
- [ ] 13. review
- [ ] 14. redmr
- [ ] 21. preship
- [ ] 15. ship
- [ ] 16. mergetoall
- [ ] 17. updatewbs
- [ ] 18. impact
- [ ] 19. lessonslearned
- [ ] 20. cleanup

## Log
- 2026-07-27 00:57  pull: fetched mtibbits/factorAI#85, scaffold created
- 2026-07-27 14:25  revise: revision 2 started, 0 comments to address

## Revision 2

- [x]  1. draft
- [x]  2. scope
- [x]  3. improve
- [x]  4. prune
- [x]  5. tighten
- [x]  6. branch
- [x]  7. implement
- [x]  8. quality
- [x]  9. document
- [-] 10. commit
- [-] 11. analyze
- [x] 12. draftmr
- [x] 13. review
- [x] 14. redmr
- [-] 21. preship
- [-] 15. ship
- [-] 16. mergetoall
- [x] 17. updatewbs
- [x] 18. impact
- [x] 19. lessonslearned
- [x] 20. cleanup
EOF
}

# F3: real producers. Revision 1 all [x] except spike [ ] (a row only
# Revision 1 carries) and mergetoall [-]; Revision 2 all [x], mergetoall [-].
# Glyphs are set while the file has one block, then the new block is set in
# the append pipe; checklist_mark is never used (it re-scopes to the last
# block once a second heading exists).
_f700_spike_only_rev1() {
  local cl="$TMPDEV/$1/checklist.md"
  _lib700 checklist_init "$TMPDEV/$1"
  sed -i -e 's/^- \[.\]/- [x]/' \
         -e 's/^- \[x\]  3\. spike$/- [ ]  3. spike/' \
         -e 's/^- \[x\] 19\. mergetoall$/- [-] 19. mergetoall/' "$cl"
  _lib700 revision_block_text 2 \
    | sed -e 's/^- \[.\]/- [x]/' \
          -e 's/^- \[x\] 19\. mergetoall$/- [-] 19. mergetoall/' >> "$cl"
}

# F4: real producers. Revision 1 done from pull through prune, the rest as
# scaffolded; Revision 2 freshly appended, all pending.
_f700_fresh_rev2() {
  local cl="$TMPDEV/$1/checklist.md"
  _lib700 checklist_init "$TMPDEV/$1"
  sed -i 's/^- \[.\]\(  [0-6]\. \)/- [x]\1/' "$cl"
  _lib700 revision_block_text 2 >> "$cl"
}

# F5: a bare `## Revision 2` heading with no rows after a finished Revision 1.
_f700_empty_rev2() {
  _cl700 "$1" <<'EOF'
## Revision 1

- [x]  0. pull
- [-]  1. research
- [x] 23. cleanup

## Log
- 2026-10-11 10:00  revise: revision 2 started

## Revision 2
EOF
}

# F6: Revision 2 done except one stuck, one blocked and one parked row.
_f700_stuck_rev2() {
  _cl700 "$1" <<'EOF'
## Revision 1

- [x]  0. pull
- [x]  2. draft

## Log

## Revision 2

- [x]  2. draft
- [!]  4. scope
- [?]  5. improve
- [P]  6. prune
- [x] 23. cleanup
EOF
}

# F7: one heading (standard checklist_init), with an optional sed edit:
# fresh, partly done, all done.
_f700_one_heading() {
  _lib700 checklist_init "$TMPDEV/$1"
  [ -z "${2:-}" ] || sed -i "$2" "$TMPDEV/$1/checklist.md"
}
_F700_PARTIAL='s/^- \[ \]  0\. pull$/- [x]  0. pull/'
_F700_DONE='s/^- \[ \]/- [x]/'

# F8a: Revision 2 rows tab-separated, all done; Revision 1 partly done.
_f700_tab_rev2() {
  {
    printf '%s\n' '## Revision 1' '' '- [x]  0. pull' '- [ ]  2. draft' '' \
      '## Revision 2' ''
    printf -- '- [x]\t%s.\t%s\n' 2 draft 23 cleanup
  } | _cl700 "$1"
}

# F8b: one heading, every row done except an unknown `[X]` glyph.
_f700_unknown_glyph() {
  _cl700 "$1" <<'EOF'
## Revision 1

- [x]  0. pull
- [x]  2. draft
- [X] 23. cleanup
EOF
}

# F9: F1 with CRLF line endings.
_f700_repro_crlf() {
  _f700_repro "$1"
  sed -i 's/$/\r/' "$TMPDEV/$1/checklist.md"
}

@test "wbs update marks a revisioned checklist done from its active block (#700)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [ ] Minimal repro {issue: Issue-40, est: 1w}
EOF
  _f700_repro Issue-40
  _update_expecting 's/^  - \[ \] Minimal repro \(.*\)}$/  - [x] Minimal repro \1, status_src: checklist}/'
}

@test "wbs update marks a factor-ai Issue-85 shaped checklist done (#700)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [~] Issue-85 shape {issue: Issue-41, est: 1w}
EOF
  _f700_issue85 Issue-41
  _update_expecting 's/^  - \[~\] Issue-85 shape \(.*\)}$/  - [x] Issue-85 shape \1, status_src: checklist}/'
}

@test "wbs update ignores a pending row only revision 1 carries (#700)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [ ] Spike only in revision 1 {issue: Issue-42, est: 1w}
EOF
  _f700_spike_only_rev1 Issue-42
  local cl="$TMPDEV/Issue-42/checklist.md" active
  active="$(tail -n +"$(_lib700 _checklist_active_start "$cl")" "$cl")"
  [[ "$active" == "## Revision 2"$'\n'* ]]
  [[ "$active" == *$'\n- [x]  2. draft\n'* ]]
  [[ "$active" != *". spike"* ]]
  grep -qxF -- '- [ ]  3. spike' "$cl"
  _update_expecting 's/^  - \[ \] Spike only in revision 1 \(.*\)}$/  - [x] Spike only in revision 1 \1, status_src: checklist}/'
}

@test "wbs update keeps a just-started revision in progress (#700)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [x] Fresh revision 2 {issue: Issue-43, est: 1w}
EOF
  _f700_fresh_rev2 Issue-43
  _update_expecting 's/^  - \[x\] Fresh revision 2 \(.*\)}$/  - [~] Fresh revision 2 \1, status_src: checklist}/'
}

@test "wbs update reads an empty active revision block as not done (#700)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [x] Empty revision 2 {issue: Issue-44, est: 1w}
EOF
  _f700_empty_rev2 Issue-44
  _update_expecting 's/^  - \[x\] Empty revision 2 \(.*\)}$/  - [~] Empty revision 2 \1, status_src: checklist}/'
}

@test "wbs update treats stuck, blocked and parked active rows as not done (#700)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [ ] Stuck in revision 2 {issue: Issue-45, est: 1w}
EOF
  _f700_stuck_rev2 Issue-45
  _update_expecting 's/^  - \[ \] Stuck in revision 2 \(.*\)}$/  - [~] Stuck in revision 2 \1, status_src: checklist}/'
}

@test "wbs update reconciles zero- and one-heading checklists as before (#700)" {
  # Zero headings: the Issue-9 control here, plus the earlier no-heading tests.
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [x] One heading fresh {issue: Issue-46, est: 1w}
  - [ ] One heading partial {issue: Issue-47, est: 1w}
  - [ ] One heading done {issue: Issue-48, est: 1w}
  - [ ] Reconciled control {issue: Issue-9, est: 1w}
EOF
  _f700_one_heading Issue-46
  _f700_one_heading Issue-47 "$_F700_PARTIAL"
  _f700_one_heading Issue-48 "$_F700_DONE"
  _reconciled_control_issue
  _update_expecting 's/^  - \[x\] One heading fresh \(.*\)}$/  - [ ] One heading fresh \1, status_src: checklist}/; s/^  - \[ \] One heading partial \(.*\)}$/  - [~] One heading partial \1, status_src: checklist}/; s/^  - \[ \] One heading done \(.*\)}$/  - [x] One heading done \1, status_src: checklist}/; s/^  - \[ \] Reconciled control \(.*\)}$/  - [x] Reconciled control \1, status_src: checklist}/'
}

@test "wbs update matches step rows the way checklist_current_step does (#700)" {
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [~] Epic {est: 4w}
  - [ ] Tab-separated rows {issue: Issue-49, est: 1w}
  - [x] Unknown glyph {issue: Issue-50, est: 1w}
EOF
  _f700_tab_rev2 Issue-49
  _f700_unknown_glyph Issue-50
  _update_expecting 's/^  - \[ \] Tab-separated rows \(.*\)}$/  - [x] Tab-separated rows \1, status_src: checklist}/; s/^  - \[x\] Unknown glyph \(.*\)}$/  - [~] Unknown glyph \1, status_src: checklist}/'
}

@test "wbs update [x] agrees with checklist_current_step done on every #700 fixture" {
  _f700_repro Issue-40
  _f700_issue85 Issue-41
  _f700_spike_only_rev1 Issue-42
  _f700_fresh_rev2 Issue-43
  _f700_empty_rev2 Issue-44
  _f700_stuck_rev2 Issue-45
  _f700_one_heading Issue-46
  _f700_one_heading Issue-47 "$_F700_PARTIAL"
  _f700_one_heading Issue-48 "$_F700_DONE"
  _f700_tab_rev2 Issue-49
  _f700_unknown_glyph Issue-50
  _f700_repro_crlf Issue-51
  local id glyph bash_done wbs_done done_count=0
  {
    printf '# testproj WBS\n\n- [P] Fixtures {est: 4w}\n'
    for id in Issue-{40..51}; do
      printf '  - [P] %s {issue: %s, est: 1w}\n' "$id" "$id"
    done
  } > "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  for id in Issue-{40..51}; do
    [ -f "$TMPDEV/$id/checklist.md" ]
    glyph="$(sed -n "s/^  - \[\(.\)\] $id {issue: .*/\1/p" "$TMPDEV/WBS.md")"
    [ -n "$glyph" ] || { echo "$id: leaf missing from WBS.md"; false; }
    [ "$glyph" != P ] || { echo "$id: leaf not reconciled"; false; }
    run _lib700 checklist_current_step "$TMPDEV/$id/checklist.md"
    bash_done=0 wbs_done=0
    [ "$status" -ne 0 ] || [ "$output" != "done" ] || bash_done=1
    [ "$glyph" != x ] || wbs_done=1
    [ "$bash_done" -eq "$wbs_done" ] || {
      echo "$id: checklist_current_step done=$bash_done (status $status, output: $output); wbs [x]=$wbs_done (glyph '$glyph')"
      false
    }
    done_count=$((done_count + bash_done))
  done
  # The bash reader ran: some fixtures are done.
  [ "$done_count" -ge 1 ]
}

@test "wbs-update header states the active-block status rule (#700)" {
  local header
  header="$(sed -n '1,/^set -euo/p' "$REPO/scripts/wbs-update.sh")"
  [[ "$header" == *checklist_current_step* ]]
  [[ "$header" == *"## Revision"* ]]
}

# #701 — line-local WBS writes
#
# Every leg derives from tests/fixtures/wbs/preserve.md (prose, comments, a
# fenced block, odd meta formatting). Byte facts are checked only with cmp /
# cmp -l: Git Bash grep and sed hide CR.

# The variants tests/helpers/wbs_bytes.py builds (its KINDS).
WBS701_KINDS="lf crlf lf-nofinal crlf-nofinal"

# Write the <kind> variant of preserve.md to WBS.md, and a copy to WBS.input.
_wbs701() {
  python3 "$REPO/tests/helpers/wbs_bytes.py" variant \
    "$REPO/tests/fixtures/wbs/preserve.md" "$1" "$TMPDEV/WBS.md"
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
}

# Issue-1 checklist showing progress: Leaf A reconciles [ ] -> [~].
_wbs701_progress() {
  mkdir -p "$TMPDEV/Issue-1"
  printf '%s\n' '- [x]  0. pull' '- [~]  9. implement' > "$TMPDEV/Issue-1/checklist.md"
}

@test "wbs update leaves an unchanged WBS.md byte-identical in every variant (#701)" {
  local kind
  for kind in $WBS701_KINDS; do
    _wbs701 "$kind"
    run bash "$REPO/scripts/wbs.sh" update testproj
    [ "$status" -eq 0 ]
    cmp "$TMPDEV/WBS.input" "$TMPDEV/WBS.md"
  done
}

@test "wbs update changes only the glyph byte of a reconciled leaf (#701)" {
  # #703: and the status_src value it records (expected bytes built by
  # wbs_bytes.py patch-leaf, independently of the parser)
  local kind
  _wbs701_progress
  for kind in $WBS701_KINDS; do
    _wbs701 "$kind"
    run bash "$REPO/scripts/wbs.sh" update testproj
    [ "$status" -eq 0 ]
    python3 "$REPO/tests/helpers/wbs_bytes.py" patch-leaf \
      "$TMPDEV/WBS.input" "$TMPDEV/expected" "Leaf A" "~" checklist
    cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
  done
}

@test "wbs update ignores node-shaped lines inside a fenced block (#701)" {
  _wbs701 lf
  mkdir -p "$TMPDEV/Issue-9"
  printf '%s\n' '- [x]  0. pull' '- [x] 23. cleanup' > "$TMPDEV/Issue-9/checklist.md"
  _init_state
  _state_set active_issue "Issue-9"
  python3 "$REPO/tests/helpers/wbs_bytes.py" insert-after \
    "$TMPDEV/WBS.input" "$TMPDEV/expected" "    Note under the last leaf." lf \
    "- [ ] Unassigned" "  - [x] Issue-9 {issue: Issue-9, est: ?w, status_src: checklist}"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
}

@test "wbs update auto-add keeps notes with their leaf and the file's line endings (#701)" {
  _wbs701 crlf-nofinal
  _init_state
  _state_set active_issue "Issue-7"
  python3 "$REPO/tests/helpers/wbs_bytes.py" insert-after \
    "$TMPDEV/WBS.input" "$TMPDEV/expected" "    Note under the last leaf." crlf \
    "- [ ] Unassigned" "  - [ ] Issue-7 {issue: Issue-7, est: ?w}"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
}

@test "wbs update does not rewrite a file it did not change (#701)" {
  _wbs701 lf
  chmod a-w "$TMPDEV/WBS.md"
  if [ -w "$TMPDEV/WBS.md" ]; then
    skip "cannot make WBS.md read-only here"
  fi
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/WBS.input" "$TMPDEV/WBS.md"
}

@test "wbs show with no filter prints WBS.md byte-for-byte (#701)" {
  local kind
  for kind in $WBS701_KINDS; do
    _wbs701 "$kind"
    bash "$REPO/scripts/wbs.sh" show testproj > "$TMPROOT/out"
    cmp "$TMPROOT/out" "$TMPDEV/WBS.md"
  done
}

@test "wbs show --milestone prints the matching nodes only, as before (#701)" {
  _wbs701 lf
  bash "$REPO/scripts/wbs.sh" show testproj --milestone M1 > "$TMPROOT/m1.out"
  cmp "$TMPROOT/m1.out" "$REPO/tests/fixtures/wbs/preserve-m1.expected"
}

@test "wbs show --depth leaves fenced and prose lines out (#701)" {
  _wbs701 lf
  run bash "$REPO/scripts/wbs.sh" show testproj --depth 9
  [ "$status" -eq 0 ]
  [[ "$output" == *"Leaf D"* ]]
  [[ "$output" != *"Fenced example"* ]]
  [[ "$output" != *"Note under"* ]]
  [[ "$output" != *"Prose paragraph"* ]]
  [[ "$output" != *"## Notes"* ]]
}

# #865: wbs show prints each node parse warning once on stderr.
_wbs865_show() {
  printf '%s\n' '# T' '' '- [ ] Root' '  - [ ] Sub' \
    "    - [ ] deep {issue: Issue-1, priority: $1}" > "$TMPDEV/WBS.md"
}

@test "wbs show prints a malformed priority warning once on stderr, stdout unchanged (#865)" {
  _wbs865_show high
  bash "$REPO/scripts/wbs.sh" show testproj > "$TMPROOT/out" 2> "$TMPROOT/err"
  cmp "$TMPROOT/out" "$TMPDEV/WBS.md"
  [ "$(wc -l < "$TMPROOT/err")" -eq 1 ]
  grep -Fxq "wbs show: line 5: priority 'high' is not P0, P1, P2, P3 or P4; ignored" "$TMPROOT/err"
}

@test "wbs show --depth 1 still prints the warning once (#865)" {
  _wbs865_show high
  bash "$REPO/scripts/wbs.sh" show testproj --depth 1 > "$TMPROOT/out" 2> "$TMPROOT/err"
  grep -q 'Sub' "$TMPROOT/out"
  [ "$(grep -c 'deep' "$TMPROOT/out")" -eq 0 ]
  [ "$(wc -l < "$TMPROOT/err")" -eq 1 ]
  grep -Fxq "wbs show: line 5: priority 'high' is not P0, P1, P2, P3 or P4; ignored" "$TMPROOT/err"
}

@test "wbs show prints no warning for a valid priority, P0 included (#865, #889)" {
  local p
  for p in P1 P0; do
    _wbs865_show "$p"
    bash "$REPO/scripts/wbs.sh" show testproj > "$TMPROOT/out" 2> "$TMPROOT/err"
    cmp "$TMPROOT/out" "$TMPDEV/WBS.md"
    [ ! -s "$TMPROOT/err" ]
  done
}

@test "wbs show prints malformed satisfies, objective and h warnings once each (#888)" {
  printf '%s\n' '# T' '' '- [ ] Root' \
    '  - [ ] a {issue: Issue-1, h: high}' \
    '  - [ ] b {issue: Issue-2, objective: FR 12}' \
    '  - [ ] c {issue: Issue-3, satisfies: [gantry:FR-1, bad]}' > "$TMPDEV/WBS.md"
  bash "$REPO/scripts/wbs.sh" show testproj > "$TMPROOT/out" 2> "$TMPROOT/err"
  cmp "$TMPROOT/out" "$TMPDEV/WBS.md"
  [ "$(wc -l < "$TMPROOT/err")" -eq 3 ]
  grep -Fxq "wbs show: line 4: h 'high' is not an integer from 0 to 4" "$TMPROOT/err"
  grep -Fxq "wbs show: line 5: objective entry 'FR 12' is not <namespace>:<id>" "$TMPROOT/err"
  grep -Fxq "wbs show: line 6: satisfies entry 'bad' is not <namespace>:<id>" "$TMPROOT/err"
}

@test "wbs show prints malformed thinking and checking warnings once each (#890)" {
  printf '%s\n' '# T' '' '- [ ] Root' \
    '  - [ ] a {issue: Issue-1, thinking: gpt}' \
    '  - [ ] b {issue: Issue-2, checking: [opus, fable]}' \
    '  - [ ] c {issue: Issue-3, thinking: opus/fable}' \
    '  - [ ] d {issue: Issue-4, thinking: opus, checking: inherit}' > "$TMPDEV/WBS.md"
  bash "$REPO/scripts/wbs.sh" show testproj > "$TMPROOT/out" 2> "$TMPROOT/err"
  cmp "$TMPROOT/out" "$TMPDEV/WBS.md"
  [ "$(wc -l < "$TMPROOT/err")" -eq 3 ]
  grep -Fxq "wbs show: line 4: thinking 'gpt' is not one of: sonnet opus haiku fable inherit" "$TMPROOT/err"
  grep -Fxq "wbs show: line 5: checking '[opus, fable]' is not one of: sonnet opus haiku fable inherit" "$TMPROOT/err"
  grep -Fxq "wbs show: line 6: thinking 'opus/fable' is not one of: sonnet opus haiku fable inherit" "$TMPROOT/err"
  run grep -c 'line 7:' "$TMPROOT/err"
  [ "$output" = 0 ]
}

@test "wbs show --depth 1 still prints the model warning once (#890)" {
  printf '%s\n' '# T' '' '- [ ] Root' '  - [ ] Sub' \
    '    - [ ] deep {issue: Issue-1, checking: gpt}' > "$TMPDEV/WBS.md"
  bash "$REPO/scripts/wbs.sh" show testproj --depth 1 > "$TMPROOT/out" 2> "$TMPROOT/err"
  grep -q 'Sub' "$TMPROOT/out"
  [ "$(grep -c 'deep' "$TMPROOT/out")" -eq 0 ]
  [ "$(wc -l < "$TMPROOT/err")" -eq 1 ]
  grep -Fxq "wbs show: line 5: checking 'gpt' is not one of: sonnet opus haiku fable inherit" "$TMPROOT/err"
}

# #888 writer pins (green at HEAD by design): wbs update and wbs order keep
# satisfies, objective and h bytes; each pin asserts its path really ran.
@test "wbs update keeps satisfies, objective and h bytes on a reconciled and an untouched leaf (#888)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] E' \
    '  - [ ] Traced A {issue: Issue-1, satisfies: [gantry:FR-1, gantry:QA-2], objective: gantry:FR-1, h: 3}' \
    '  - [ ] Traced B {issue: Issue-2, satisfies: gantry:QA-2, objective: [gantry:QA-2], h: "0"}' \
    > "$TMPDEV/WBS.md"
  _wbs701_progress
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  python3 "$REPO/tests/helpers/wbs_bytes.py" patch-leaf \
    "$TMPDEV/WBS.input" "$TMPDEV/expected" "Traced A" "~" checklist
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
  # the reconcile really happened (not a vacuous byte-identical pass)
  run cmp -s "$TMPDEV/WBS.input" "$TMPDEV/WBS.md"
  [ "$status" -ne 0 ]
}

@test "wbs order moves a leaf carrying satisfies, objective and h with its bytes kept (#888)" {
  local s t
  s='  - [ ] S {issue: Issue-1, satisfies: [gantry:FR-1, gantry:QA-2], objective: gantry:FR-1, h: 3}'
  t='  - [ ] T {issue: Issue-2, priority: P1, objective: [gantry:QA-2], h: 4}'
  printf '%s\n' '# testproj WBS' '' '- [ ] E' "$s" "$t" > "$TMPDEV/WBS.md"
  printf '%s\n' '# testproj WBS' '' '- [ ] E' "$t" "$s" > "$TMPDEV/expected"
  run cmp -s "$TMPDEV/expected" "$TMPDEV/WBS.md"
  [ "$status" -ne 0 ]
  run bash "$REPO/scripts/wbs.sh" order testproj
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
}

@test "wbs order and wbs update print only the priority warning beside malformed satisfies, objective and h (#888)" {
  local cmd
  for cmd in order "update --offline"; do
    printf '%s\n' '# testproj WBS' '' '- [ ] E' \
      '  - [ ] S {issue: Issue-1, priority: high, h: high, objective: FR 12, satisfies: [bad]}' \
      '  - [ ] T {issue: Issue-2}' > "$TMPDEV/WBS.md"
    # shellcheck disable=SC2086
    bash "$REPO/scripts/wbs.sh" $cmd testproj > /dev/null 2> "$TMPROOT/err"
    [ "$(grep -cF "wbs ${cmd%% *}: line 4: priority 'high' is not P0, P1, P2, P3 or P4; ignored" "$TMPROOT/err")" -eq 1 ]
    [ "$(grep -cE "satisfies entry|objective entry|h '" "$TMPROOT/err")" -eq 0 ]
  done
}

# #890 writer pins (green at HEAD by design): wbs update and wbs order keep
# thinking and checking bytes; each pin asserts its path really ran.
@test "wbs update keeps thinking and checking bytes on a reconciled and an untouched leaf (#890)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] E' \
    '  - [ ] Leaf A {issue: Issue-1, thinking: opus, checking: fable}' \
    '  - [ ] Leaf B {issue: Issue-2, checking: "inherit", thinking: sonnet}' \
    > "$TMPDEV/WBS.md"
  _wbs701_progress
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  python3 "$REPO/tests/helpers/wbs_bytes.py" patch-leaf \
    "$TMPDEV/WBS.input" "$TMPDEV/expected" "Leaf A" "~" checklist
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
  # the reconcile really happened (not a vacuous byte-identical pass)
  run cmp -s "$TMPDEV/WBS.input" "$TMPDEV/WBS.md"
  [ "$status" -eq 1 ]
}

@test "wbs order moves a leaf carrying thinking and checking with its bytes kept (#890)" {
  local s t
  s='  - [ ] S {issue: Issue-1, thinking: opus, checking: fable}'
  t='  - [ ] T {issue: Issue-2, priority: P1, checking: haiku}'
  printf '%s\n' '# testproj WBS' '' '- [ ] E' "$s" "$t" > "$TMPDEV/WBS.md"
  printf '%s\n' '# testproj WBS' '' '- [ ] E' "$t" "$s" > "$TMPDEV/expected"
  run cmp -s "$TMPDEV/expected" "$TMPDEV/WBS.md"
  [ "$status" -eq 1 ]
  run bash "$REPO/scripts/wbs.sh" order testproj
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
}

@test "wbs order and wbs update print no model warning (#890)" {
  local cmd
  for cmd in order "update --offline"; do
    printf '%s\n' '# testproj WBS' '' '- [ ] E' \
      '  - [ ] S {issue: Issue-1, priority: high, thinking: gpt, checking: [opus, fable]}' \
      '  - [ ] T {issue: Issue-2}' > "$TMPDEV/WBS.md"
    # shellcheck disable=SC2086
    bash "$REPO/scripts/wbs.sh" $cmd testproj > /dev/null 2> "$TMPROOT/err"
    [ "$(grep -cF "wbs ${cmd%% *}: line 4: priority 'high' is not P0, P1, P2, P3 or P4; ignored" "$TMPROOT/err")" -eq 1 ]
    [ "$(grep -cE "thinking '|checking '" "$TMPROOT/err")" -eq 0 ]
  done
}

# #1146: the platform key. wbs show warns on a malformed value on any row;
# wbs update and wbs order neither check nor print it, and keep its bytes.
WBS1146_TAIL="is not windows, linux or macos, or a [list] of distinct ones"

@test "wbs show prints a malformed platform warning once per line (#1146)" {
  local v
  printf '%s\n' '# T' '' '- [ ] Root' \
    '  - [ ] a {issue: Issue-1, platform: Linux}' \
    '  - [ ] b {issue: Issue-2, platform: ubuntu}' \
    '  - [ ] c {issue: Issue-3, platform: []}' \
    '  - [ ] d {issue: Issue-4, platform: [linux, linux]}' \
    '  - [ ] e {issue: Issue-5, platform: [windows, ubuntu]}' \
    '  - [ ] f {issue: Issue-6, platform: }' \
    '  - [ ] g {issue: Issue-7, platform: [windows, linux]}' \
    '  - [ ] h {issue: Issue-8, platform: macos}' > "$TMPDEV/WBS.md"
  bash "$REPO/scripts/wbs.sh" show testproj > "$TMPROOT/out" 2> "$TMPROOT/err"
  cmp "$TMPROOT/out" "$TMPDEV/WBS.md"
  # exactly lines 4-9, once each; the legal lines 10-11 print nothing
  local n=4
  for v in Linux ubuntu '[]' '[linux, linux]' '[windows, ubuntu]' ''; do
    printf "wbs show: line %d: platform '%s' %s\n" "$n" "$v" "$WBS1146_TAIL"
    n=$((n + 1))
  done > "$TMPROOT/want"
  cmp "$TMPROOT/want" "$TMPROOT/err"
}

@test "wbs show warns on a malformed platform on a parent row (#1146)" {
  local want
  want="wbs show: line 3: platform 'ubuntu' $WBS1146_TAIL"
  printf '%s\n' '# T' '' '- [ ] Root {platform: ubuntu}' \
    '  - [ ] c {issue: Issue-1, platform: linux}' > "$TMPDEV/WBS.md"
  bash "$REPO/scripts/wbs.sh" show testproj > "$TMPROOT/out" 2> "$TMPROOT/err"
  [ "$(wc -l < "$TMPROOT/err")" -eq 1 ]
  grep -Fxq "$want" "$TMPROOT/err"
  run --separate-stderr bash "$REPO/scripts/wbs.sh" show testproj --depth 1
  [ "$status" -eq 0 ]
  # shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr` (bats idiom)
  [ "$stderr" = "$want" ]
}

# #1146 writer pins (green at HEAD by design): each asserts its path really ran.
@test "wbs update keeps platform bytes on a reconciled and an untouched leaf (#1146)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] E' \
    '  - [ ] Leaf A {issue: Issue-1, platform: linux}' \
    '  - [ ] Leaf B {issue: Issue-2, platform: [windows, linux]}' \
    > "$TMPDEV/WBS.md"
  _wbs701_progress
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  python3 "$REPO/tests/helpers/wbs_bytes.py" patch-leaf \
    "$TMPDEV/WBS.input" "$TMPDEV/expected" "Leaf A" "~" checklist
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
  # the reconcile really happened (not a vacuous byte-identical pass)
  run cmp -s "$TMPDEV/WBS.input" "$TMPDEV/WBS.md"
  [ "$status" -eq 1 ]
}

@test "wbs order moves a leaf carrying platform with its bytes kept (#1146)" {
  local s t
  s='  - [ ] S {issue: Issue-1, platform: [windows, linux]}'
  t='  - [ ] T {issue: Issue-2, priority: P1, platform: macos}'
  printf '%s\n' '# testproj WBS' '' '- [ ] E' "$s" "$t" > "$TMPDEV/WBS.md"
  printf '%s\n' '# testproj WBS' '' '- [ ] E' "$t" "$s" > "$TMPDEV/expected"
  run cmp -s "$TMPDEV/expected" "$TMPDEV/WBS.md"
  [ "$status" -eq 1 ]
  run bash "$REPO/scripts/wbs.sh" order testproj
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
}

@test "wbs order and wbs update print no platform warning and keep a malformed line's bytes (#1146)" {
  local cmd
  local -a bad=(
    '  - [ ] M1 {platform: Linux}'
    '  - [ ] M2 {platform: ubuntu}'
    '  - [ ] M3 {platform: []}'
    '  - [ ] M4 {platform: [linux, linux]}'
    '  - [ ] M5 {platform: [windows, ubuntu]}'
    '  - [ ] M6 {platform: }'
  )
  for cmd in order "update --offline"; do
    # Rebuilt each pass: the first command may reorder the file.
    _wbs865_order
    printf '%s\n' "${bad[@]}" >> "$TMPDEV/WBS.md"
    # shellcheck disable=SC2086
    bash "$REPO/scripts/wbs.sh" $cmd testproj > /dev/null 2> "$TMPROOT/err"
    [ "$(grep -cF "wbs ${cmd%% *}: line 4: priority 'high' is not P0, P1, P2, P3 or P4; ignored" "$TMPROOT/err")" -eq 1 ]
    [ "$(grep -c "platform '" "$TMPROOT/err")" -eq 0 ]
    [ "$(grep -Fxc -f <(printf '%s\n' "${bad[@]}") "$TMPDEV/WBS.md")" -eq "${#bad[@]}" ]
  done
}

# #887: a `<project>:<issue>` depends_on entry. wbs show warns on a malformed
# one; the order pass reads an own-project prefix as the bare id and a
# foreign entry as absent; the writers keep foreign entries' bytes.
@test "wbs show prints a malformed depends_on prefix warning once on stderr, stdout unchanged (#887)" {
  printf '%s\n' '# T' '' '- [ ] Root' \
    '  - [ ] a {issue: Issue-1, depends_on: [devagent: Issue-726, devagent: Issue-726]}' \
    '  - [ ] b {issue: Issue-2, depends_on: gantry:Issue-71}' > "$TMPDEV/WBS.md"
  bash "$REPO/scripts/wbs.sh" show testproj > "$TMPROOT/out" 2> "$TMPROOT/err"
  cmp "$TMPROOT/out" "$TMPDEV/WBS.md"
  [ "$(wc -l < "$TMPROOT/err")" -eq 1 ]
  grep -Fxq "wbs show: line 4: depends_on entry 'devagent: Issue-726' holds ':' but is not <project>:<issue>; read as a local id" "$TMPROOT/err"
}

@test "wbs order and wbs update order an own-project prefix as the bare id and a foreign entry as absent (#887)" {
  local cmd
  for cmd in order "update --offline"; do
    # Rebuilt each pass: the first command reorders the file.
    printf '%s\n' '# testproj WBS' '' '- [ ] E' \
      '  - [ ] T {issue: Issue-2, depends_on: testproj:Issue-3}' \
      '  - [ ] S {issue: Issue-3}' '- [ ] F' \
      '  - [ ] V {issue: Issue-4, depends_on: gantry:Issue-5}' \
      '  - [ ] W {issue: Issue-5}' > "$TMPDEV/WBS.md"
    # W's issue is the foreign entry's right half: a prefix-stripping bug moves it.
    printf '%s\n' '# testproj WBS' '' '- [ ] E' \
      '  - [ ] S {issue: Issue-3}' \
      '  - [ ] T {issue: Issue-2, depends_on: testproj:Issue-3}' '- [ ] F' \
      '  - [ ] V {issue: Issue-4, depends_on: gantry:Issue-5}' \
      '  - [ ] W {issue: Issue-5}' > "$TMPDEV/expected"
    run cmp -s "$TMPDEV/expected" "$TMPDEV/WBS.md"
    [ "$status" -ne 0 ]
    # shellcheck disable=SC2086
    run bash "$REPO/scripts/wbs.sh" $cmd testproj
    [ "$status" -eq 0 ]
    cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
  done
}

@test "wbs update keeps a line with a foreign depends_on byte-identical, reconciled and untouched (#887)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] E' \
    '  - [ ] Leaf A {issue: Issue-1, depends_on: [gantry:Issue-71, Issue-9]}' \
    '  - [ ] Leaf B {issue: Issue-2, depends_on: "devagent:Issue-726"}' \
    > "$TMPDEV/WBS.md"
  _wbs701_progress
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  python3 "$REPO/tests/helpers/wbs_bytes.py" patch-leaf \
    "$TMPDEV/WBS.input" "$TMPDEV/expected" "Leaf A" "~" checklist
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
  # the reconcile really happened (not a vacuous byte-identical pass)
  run cmp -s "$TMPDEV/WBS.input" "$TMPDEV/WBS.md"
  [ "$status" -ne 0 ]
}

@test "wbs order moves a leaf carrying a foreign depends_on with its bytes kept (#887)" {
  local s t
  s='  - [ ] S {issue: Issue-1, depends_on: [gantry:Issue-71, Issue-9]}'
  t='  - [ ] T {issue: Issue-2, priority: P1, depends_on: devagent:Issue-726}'
  printf '%s\n' '# testproj WBS' '' '- [ ] E' "$s" "$t" > "$TMPDEV/WBS.md"
  printf '%s\n' '# testproj WBS' '' '- [ ] E' "$t" "$s" > "$TMPDEV/expected"
  run cmp -s "$TMPDEV/expected" "$TMPDEV/WBS.md"
  [ "$status" -ne 0 ]
  run bash "$REPO/scripts/wbs.sh" order testproj
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.md"
}

@test "wbs order and wbs update print no depends_on prefix warning (#887)" {
  local cmd
  for cmd in order "update --offline"; do
    printf '%s\n' '# testproj WBS' '' '- [ ] E' \
      '  - [ ] S {issue: Issue-1, priority: high, depends_on: [a:b:c]}' \
      '  - [ ] T {issue: Issue-2}' > "$TMPDEV/WBS.md"
    # shellcheck disable=SC2086
    bash "$REPO/scripts/wbs.sh" $cmd testproj > /dev/null 2> "$TMPROOT/err"
    [ "$(grep -cF "wbs ${cmd%% *}: line 4: priority 'high' is not P0, P1, P2, P3 or P4; ignored" "$TMPROOT/err")" -eq 1 ]
    [ "$(grep -cF 'depends_on entry' "$TMPROOT/err")" -eq 0 ]
  done
}

@test "wbs-show.sh passes the resolved project to parse_file (#887)" {
  grep -qF 'parse_file(src, project=os.environ["WBS_PROJECT"])' "$REPO/scripts/wbs-show.sh"
}

# #865 guards (green at HEAD): the order pass is the only printer for
# wbs order and wbs update; neither reads node parse_warnings.
_wbs865_order() {
  printf '%s\n' '# testproj WBS' '' '- [ ] E' \
    '  - [ ] S {issue: Issue-1, priority: high}' '  - [ ] T {issue: Issue-2}' \
    > "$TMPDEV/WBS.md"
}

@test "wbs order prints a malformed priority warning once (#865)" {
  _wbs865_order
  bash "$REPO/scripts/wbs.sh" order testproj 2> "$TMPROOT/err"
  [ "$(grep -cF "priority 'high' is not P0, P1, P2, P3 or P4; ignored" "$TMPROOT/err")" -eq 1 ]
  grep -Fxq "wbs order: line 4: priority 'high' is not P0, P1, P2, P3 or P4; ignored" "$TMPROOT/err"
}

@test "wbs update prints a malformed priority warning once (#865)" {
  _wbs865_order
  bash "$REPO/scripts/wbs.sh" update testproj --offline 2> "$TMPROOT/err"
  [ "$(grep -cF "priority 'high' is not P0, P1, P2, P3 or P4; ignored" "$TMPROOT/err")" -eq 1 ]
  grep -Fxq "wbs update: line 4: priority 'high' is not P0, P1, P2, P3 or P4; ignored" "$TMPROOT/err"
}

@test "wbs update is idempotent on a WBS with prose (#701)" {
  _wbs701 crlf
  _wbs701_progress
  bash "$REPO/scripts/wbs.sh" update testproj
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.run1"
  bash "$REPO/scripts/wbs.sh" update testproj
  cmp "$TMPDEV/WBS.run1" "$TMPDEV/WBS.md"
  python3 "$REPO/tests/helpers/wbs_bytes.py" patch-leaf \
    "$TMPDEV/WBS.input" "$TMPDEV/expected" "Leaf A" "~" checklist
  cmp "$TMPDEV/expected" "$TMPDEV/WBS.run1"
}

@test "WBS docs state that non-node lines are kept byte-for-byte (#701)" {
  local spec131
  grep -qF 'byte-for-byte' "$REPO/templates/wbs_template.md"
  grep -qF 'byte-for-byte' "$REPO/commands/wbs.md"
  spec131="$(sed -n '/^### 13.1 /,/^### 13.2 /p' "$REPO/docs/specs/2026-05-19-devagent-plugin-design.md")"
  [[ "$spec131" == *byte-for-byte* ]]
  # #803: priority joins each recognized-keys list, and the order pass is documented
  # #888: satisfies, objective and h join them, with their warning texts
  grep -qF 'depends_on, status_src, mr, priority, satisfies, objective, h' "$REPO/templates/wbs_template.md"
  [[ "$spec131" == *'`priority`, `satisfies`, `objective`, `h`'* ]]
  [[ "$spec131" == *"is not <namespace>:<id>"* ]]
  [[ "$spec131" == *"is not an integer from 0 to 4"* ]]
  grep -qF '`objective`' "$REPO/commands/wbs.md"
  # #890: thinking and checking join them, with their warning text
  grep -qF 'objective, h, thinking, checking' "$REPO/templates/wbs_template.md"
  [[ "$spec131" == *'`h`, `thinking`, `checking`'* ]]
  [[ "$spec131" == *"is not one of: "* ]]
  grep -qF '`thinking`' "$REPO/commands/wbs.md"
  [[ "$spec131" == *'**Ordering (#803).**'* ]]
  grep -qF '`order [--dry-run]`' "$REPO/commands/wbs.md"
}

@test "WBS docs document the <project>:<issue> depends_on notation (#887)" {
  local spec131
  grep -qF '<project>:<issue>' "$REPO/templates/wbs_template.md"
  spec131="$(sed -n '/^### 13.1 /,/^### 13.2 /p' "$REPO/docs/specs/2026-05-19-devagent-plugin-design.md")"
  [[ "$spec131" == *"holds ':' but is not <project>:<issue>; read as a local id"* ]]
  [[ "$spec131" == *'`depends_on` (#887)'* ]]
  grep -qF "is not \`<project>:<issue>\`" "$REPO/commands/wbs.md"
  # [Unreleased] to the end, so a release cut keeps this green.
  awk '/^## \[Unreleased\]/{f=1;next} f' "$REPO/CHANGELOG.md" | grep -qF '<project>:<issue>'
}

@test "WBS docs document the platform key (#1146)" {
  local spec131 tmpl cmd a
  # Whitespace-normalised so a reflow cannot split an anchor; each home is
  # scoped to its own section: spec §13.1, the template's leading `>` header,
  # and commands/wbs.md's Subcommands list.
  spec131="$(sed -n '/^### 13.1 /,/^### 13.2 /p' "$REPO/docs/specs/2026-05-19-devagent-plugin-design.md" | tr -s ' \n' '  ')"
  tmpl="$(awk 'NR>1 && /^>/{print; f=1; next} f{exit}' "$REPO/templates/wbs_template.md" | tr -s ' \n' '  ')"
  cmd="$(sed -n '/^Subcommands:$/,/^Positional /p' "$REPO/commands/wbs.md" | tr -s ' \n' '  ')"
  for a in "$WBS1146_TAIL" \
           '`platform` (#1146)' 'WSL' 'not inherited' 'any platform' \
           'every platform listed' 'in brackets' 'every issue source' \
           'Darwin' 'MINGW'; do
    [[ "$spec131" == *"$a"* ]] || { echo "spec §13.1 lacks: $a"; return 1; }
  done
  for a in 'platform: one of windows' 'macos' 'WSL' 'every platform listed' \
           'in brackets' 'not inherited' 'any platform'; do
    [[ "$tmpl" == *"$a"* ]] || { echo "template header lacks: $a"; return 1; }
  done
  for a in '`platform` (#1146' 'macos' 'WSL' 'every platform listed' \
           'not inherited' 'any platform' 'a `platform` value'; do
    [[ "$cmd" == *"$a"* ]] || { echo "commands/wbs.md Subcommands lacks: $a"; return 1; }
  done
}

@test "WBS docs state the P0 to P4 priority scale (#889)" {
  local spec131
  # Whitespace-normalised so a reflow cannot split a literal.
  spec131="$(sed -n '/^### 13.1 /,/^### 13.2 /p' "$REPO/docs/specs/2026-05-19-devagent-plugin-design.md" | tr -s ' \n' '  ')"
  [[ "$spec131" == *'`P0` to `P4`, P0 the most urgent'* ]]
  [[ "$spec131" == *"is not P0, P1, P2, P3 or P4; ignored"* ]]
  [[ "$spec131" != *'`P1` to `P4`'* ]]
  [[ "$spec131" != *"is not P1, P2"* ]]
  grep -qF 'priority (P0-P4)' "$REPO/templates/wbs_template.md"
  [ "$(grep -cF 'P1-P4' "$REPO/templates/wbs_template.md")" -eq 0 ]
  grep -qF '`priority: P0`-`P4`' "$REPO/commands/wbs.md"
  [ "$(grep -cF '`priority: P1`-`P4`' "$REPO/commands/wbs.md")" -eq 0 ]
  grep -qF '`priority: P0`-`P4`' "$REPO/scripts/wbs-order.sh"
  [ "$(grep -cF '`priority: P1`-`P4`' "$REPO/scripts/wbs-order.sh")" -eq 0 ]
  grep -qF 'priority (P0-P4)' "$REPO/docs/configuration.md"
  [ "$(grep -cF 'P1-P4' "$REPO/docs/configuration.md")" -eq 0 ]
  # [Unreleased] to the end, so a release cut keeps this green.
  awk '/^## \[Unreleased\]/{f=1;next} f' "$REPO/CHANGELOG.md" | grep -qF 'priority: P0'
}

@test "wbs.bats network shim catches a real backend call (#703 control)" {
  _with_dir_prefix
  unset DEVAGENT_ISSUE_BACKEND_DIR
  cat > "$TMPDEV/WBS.md" <<'EOF'
# testproj WBS

- [ ] Leaf {issue: Issue-9, est: 1w}
EOF
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  # the real github.sh reached the gh shim: the guard would have caught it
  [ -e "$TMPROOT/network.log" ]
  grep -q '^gh issue list' "$TMPROOT/network.log"
  rm -f "$TMPROOT/network.log"
}

# --- #803: wbs order ---------------------------------------------------------

# _wbs_order_cfg <key> <raw-value>: append one [project.testproj.wbs] key.
_wbs_order_cfg() {
  local cfg="$HOME/.claude/devagent/config.toml"
  if ! grep -qxF '[project.testproj.wbs]' "$cfg"; then
    printf '\n[project.testproj.wbs]\n' >> "$cfg"
  fi
  printf '%s = %s\n' "$1" "$2" >> "$cfg"
}

# An out-of-order set (S depends on T) and its sorted form.
_wbs_order_fixture() {
  printf '%s\n' '# testproj WBS' '' '- [ ] E' \
    '  - [ ] S {issue: Issue-1, depends_on: Issue-2}' '  - [ ] T {issue: Issue-2}' \
    > "$TMPDEV/WBS.md"
  printf '%s\n' '# testproj WBS' '' '- [ ] E' \
    '  - [ ] T {issue: Issue-2}' '  - [ ] S {issue: Issue-1, depends_on: Issue-2}' \
    > "$TMPDEV/WBS.expected"
  cp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
}

@test "wbs order reorders, then a second run says already in order (#803)" {
  _wbs_order_fixture
  run bash "$REPO/scripts/wbs.sh" order testproj
  [ "$status" -eq 0 ]
  [ "$output" = "wbs order: reordered 1 of 1 sibling sets in $TMPDEV/WBS.md" ]
  cmp "$TMPDEV/WBS.md" "$TMPDEV/WBS.expected"
  run bash "$REPO/scripts/wbs.sh" order testproj
  [ "$status" -eq 0 ]
  [ "$output" = "wbs order: already in order" ]
  cmp "$TMPDEV/WBS.md" "$TMPDEV/WBS.expected"
}

@test "wbs order --dry-run prints an a/ b/ diff and writes nothing (#803)" {
  _wbs_order_fixture
  run --separate-stderr bash "$REPO/scripts/wbs.sh" order testproj --dry-run
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "--- a/WBS.md" ]
  [ "${lines[1]}" = "+++ b/WBS.md" ]
  [[ "$output" != *"wbs order:"* ]]
  [[ "$stderr" == *"wbs order: would reorder 1 of 1 sibling sets in $TMPDEV/WBS.md"* ]]
  [[ "$stderr" == *"wbs order: dry run; nothing written"* ]]
  cmp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
}

@test "wbs order rejects an unknown flag and an extra argument (#803)" {
  _wbs_order_fixture
  run bash "$REPO/scripts/wbs.sh" order testproj --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"wbs order: unknown flag '--bogus'"* ]]
  cmp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
  run bash "$REPO/scripts/wbs.sh" order testproj extra
  [ "$status" -eq 2 ]
  [[ "$output" == *"wbs order: unexpected argument 'extra'"* ]]
  cmp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
}

@test "wbs order: an invalid config value exits 2 and writes nothing (#803)" {
  _wbs_order_fixture
  cfg="$HOME/.claude/devagent/config.toml"
  cp "$cfg" "$cfg.base"
  _wbs_order_cfg order_on_update '"maybe"'
  run bash "$REPO/scripts/wbs.sh" order testproj
  [ "$status" -eq 2 ]
  [ "$output" = "wbs order: [project.testproj.wbs] order_on_update must be true or false, got 'maybe'" ]
  cmp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
  cp "$cfg.base" "$cfg"
  _wbs_order_cfg completed_last 1
  run bash "$REPO/scripts/wbs.sh" order testproj
  [ "$status" -eq 2 ]
  [ "$output" = "wbs order: [project.testproj.wbs] completed_last must be true or false, got '1'" ]
  cmp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
}

@test "wbs order: a missing WBS.md exits 1 (#803)" {
  run bash "$REPO/scripts/wbs.sh" order testproj
  [ "$status" -eq 1 ]
  [[ "$output" == *"wbs order: $TMPDEV/WBS.md missing"* ]]
  [ ! -e "$TMPDEV/WBS.md" ]
}

@test "wbs order: an unresolvable project exits 2 (#803)" {
  _wbs_order_fixture
  printf '\n[project.other]\nsource_dir = "%s/other"\ndevdoc_dir = "%s/other-devdoc"\n' \
    "$TMPROOT" "$TMPROOT" >> "$HOME/.claude/devagent/config.toml"
  run env -u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_ACTIVE_ISSUE bash "$REPO/scripts/wbs.sh" order
  [ "$status" -eq 2 ]
  [[ "$output" == *"pass project explicitly"* ]]
  cmp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
}

# --- #749: WBS.md writers take the devDoc lock (the side lock outside git) ----

_wbs_one_leaf() {
  printf '%s\n' '# testproj WBS' '' '- [ ] Leaf {issue: Issue-9, est: 1w}' > "$TMPDEV/WBS.md"
}

@test "#749: wbs update outside git takes the side lock and succeeds" {
  _wbs_one_leaf
  lp="$(devdoc_lock_stub_holder "$TMPDEV" Issue-5)"
  [ "$lp" = "$(cd "$TMPDEV" && pwd -P)/.devagent-wbs.lock" ]
  DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 1 ]
  [[ "$output" == *"devdoc lock $lp is held"* ]]
  [[ "$output" == *"re-run /devagent:wbs update testproj"* ]]
  rm -f "$lp/holder" && rmdir "$lp"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  [ ! -e "$lp" ]
}

@test "#749: wbs update makes its tracker call before taking the lock" {
  _with_dir_prefix
  _wbs_one_leaf
  mkdir -p "$TMPROOT/lockcheck"
  cat > "$TMPROOT/lockcheck/github.sh" <<EOF
#!/usr/bin/env bash
if [ "\$1" = state-list ]; then
  if [ -e "$TMPDEV/.devagent-wbs.lock" ]; then echo held > "$TMPROOT/lock-seen"; else echo free > "$TMPROOT/lock-seen"; fi
  printf '9\tdone\n'
  exit 0
fi
exit 78
EOF
  chmod +x "$TMPROOT/lockcheck/github.sh"
  DEVAGENT_ISSUE_BACKEND_DIR="$TMPROOT/lockcheck" run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  [ "$(cat "$TMPROOT/lock-seen")" = free ]
  grep -q '^- \[x\] Leaf {issue: Issue-9' "$TMPDEV/WBS.md"
}

@test "#749: wbs order holds the lock around its write; --dry-run takes none" {
  _wbs_order_fixture
  lp="$(devdoc_lock_stub_holder "$TMPDEV" Issue-5)"
  DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run bash "$REPO/scripts/wbs.sh" order testproj
  [ "$status" -eq 1 ]
  [[ "$output" == *"devdoc lock $lp is held"* ]]
  cmp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
  DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run bash "$REPO/scripts/wbs.sh" order testproj --dry-run
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/WBS.md" "$TMPDEV/WBS.input"
}

@test "#749: wbs init --force exits 1 on a held lock" {
  _wbs_one_leaf
  cp "$TMPDEV/WBS.md" "$TMPROOT/before.md"
  lp="$(devdoc_lock_stub_holder "$TMPDEV" Issue-5)"
  DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run bash "$REPO/scripts/wbs.sh" init testproj --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"devdoc lock $lp is held"* ]]
  cmp "$TMPDEV/WBS.md" "$TMPROOT/before.md"
}

# --- #749: the WBS.md replace is atomic, retried, and fails loudly ------------

_wbs_progress_leaf() {
  _wbs_one_leaf
  mkdir -p "$TMPDEV/Issue-9"
  printf '%s\n' '- [x]  0. pull' '- [ ]  2. draft' > "$TMPDEV/Issue-9/checklist.md"
  cp "$TMPDEV/WBS.md" "$TMPROOT/before.md"
}

@test "#749: an injected sharing violation below the bound still writes" {
  _wbs_progress_leaf
  DEVAGENT_TEST_WBS_REPLACE_FAILS=3 run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  grep -q '^- \[~\] Leaf {issue: Issue-9, est: 1w, status_src: checklist}$' "$TMPDEV/WBS.md"
  [ ! -e "$TMPDEV/.devagent-wbs-tmp.WBS.md" ]
}

@test "#749: an injected sharing violation past the bound exits non-zero naming the file" {
  _wbs_progress_leaf
  DEVAGENT_TEST_WBS_REPLACE_FAILS=99 run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 1 ]
  [[ "$output" == *"wbs update: cannot write "*"WBS.md: "* ]]   # path form differs under Git Bash (MSYS-converted)
  [[ "$output" == *" - WBS.md was NOT updated (is it open in another program?); re-run /devagent:wbs update testproj"* ]]
  [[ "$output" != *Traceback* ]]
  cmp "$TMPDEV/WBS.md" "$TMPROOT/before.md"
  [ ! -e "$TMPDEV/.devagent-wbs-tmp.WBS.md" ]
}

@test "#749: no script sets the replace seam" {
  run git -C "$REPO" grep -l DEVAGENT_TEST_WBS_REPLACE_FAILS -- scripts commands skills
  [ "$status" -eq 0 ]
  [ "$output" = "scripts/lib/wbs-parser.py" ]
  # positive control: the same grep finds a planted setter
  ctl="$TMPROOT/ctl"; mkdir -p "$ctl/scripts"
  git -C "$ctl" init -q
  printf 'export DEVAGENT_TEST_WBS_REPLACE_FAILS=1\n' > "$ctl/scripts/planted.sh"
  git -C "$ctl" add -A
  run git -C "$ctl" grep -l DEVAGENT_TEST_WBS_REPLACE_FAILS -- scripts commands skills
  [ "$output" = "scripts/planted.sh" ]
}

@test "#749: wbs init template mode leaves no lock behind" {
  run bash "$REPO/scripts/wbs.sh" init testproj
  [ "$status" -eq 0 ]
  [ -f "$TMPDEV/WBS.md" ]
  [ ! -e "$TMPDEV/.devagent-wbs.lock" ]
}

# --- #754: reconcile every run; the auto-add carries a confirmed estimate ---------

HDR754='{"devagent_wbs_ownership": 1}'

# _plan754 <issue> <confirmed body>: an issue dir whose imPlan.md confirms an estimate.
_plan754() {
  mkdir -p "$TMPDEV/$1"
  printf '# p\n\n## Scope evaluation\n\n### Size estimate\n\n- Estimate (scope): {est: 1h}\n- Estimate (confirmed): {%s}\n' "$2" \
    > "$TMPDEV/$1/imPlan.md"
}

_active754() { _init_state; _state_set active_issue "${1:-Issue-7}"; }

_seed754() {
  printf '%s\n' '# testproj WBS' '' '- [ ] Existing milestone {est: 2w}' '  - [x] Old leaf {issue: Issue-1, est: 1w}' > "$TMPDEV/WBS.md"
}

@test "wbs update auto-adds a confirmed estimate with provenance keys and record entries (#754)" {
  _seed754
  _active754
  _plan754 Issue-7 'est: 4-6h, tok: 1M'
  _update_expecting '$a- [ ] Unassigned\n  - [ ] Issue-7 {issue: Issue-7, est: 4-6h, est_src: confirmed, tok: 1M, tok_src: confirmed}'
  [ "$(cat "$TMPDEV/WBS-ownership.jsonl")" = "$HDR754
{\"issue\": \"Issue-7\", \"key\": \"est\", \"value\": \"4-6h\", \"src\": \"confirmed\"}
{\"issue\": \"Issue-7\", \"key\": \"tok\", \"value\": \"1M\", \"src\": \"confirmed\"}" ]
}

@test "wbs update auto-adds ?w for a scope-only plan, an unreadable estimate line and a QUARANTINE marker (#754)" {
  _active754
  local kind
  for kind in scope unreadable quarantine; do
    _seed754
    rm -rf "$TMPDEV/Issue-7" "$TMPDEV/WBS-ownership.jsonl"
    _plan754 Issue-7 'est: 4-6h'
    case "$kind" in
      scope) printf '# p\n\n### Size estimate\n\n- Estimate (scope): {est: 4-6h}\n' > "$TMPDEV/Issue-7/imPlan.md" ;;
      unreadable) printf '# p\n\n### Size estimate\n\n- Estimate (confirmed): est 4-6h\n' > "$TMPDEV/Issue-7/imPlan.md" ;;
      quarantine) printf 'devagent-quarantine 1\nkey github:github.com/acme/testproj#7\nreason screen\nevent ? ?\n' > "$TMPDEV/Issue-7/QUARANTINE" ;;
    esac
    _update_expecting '$a- [ ] Unassigned\n  - [ ] Issue-7 {issue: Issue-7, est: ?w}'
    [ ! -e "$TMPDEV/WBS-ownership.jsonl" ] || { echo "$kind wrote a record"; false; }
    if [ "$kind" = unreadable ]; then
      [ "$(grep -c 'imPlan.md line 5 is not a readable estimate line' <<< "$output")" -eq 1 ]
    fi
  done
}

@test "wbs update's remedy for a malformed confirmed line on a new leaf runs the step-7 entry point (#754)" {
  _seed754
  _active754
  _plan754 Issue-7 'est: 3 days'
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  grep -qxF -- '  - [ ] Issue-7 {issue: Issue-7, est: ?w}' "$TMPDEV/WBS.md"
  local remedy="bash $REPO/scripts/wbs-estimate.sh confirm testproj Issue-7"
  [[ "$output" == *"; the new leaf keeps est: ?w; once the line reads, copy it with: $remedy"* ]]
  [[ "$output" != *"and re-run"* ]]
  # the printed remedy: fix the line, run the printed command; the leaf is filled and owned
  _plan754 Issue-7 'est: 4-6h'
  run $remedy
  [ "$status" -eq 0 ]
  grep -qF 'Issue-7 {issue: Issue-7, est: 4-6h, est_src: confirmed}' "$TMPDEV/WBS.md"
  grep -qF '{"issue": "Issue-7", "key": "est", "value": "4-6h", "src": "confirmed"}' "$TMPDEV/WBS-ownership.jsonl"
}

@test "wbs update auto-adds ?w with no issue dir and with an unreadable imPlan.md (#754)" {
  _seed754
  _active754
  _update_expecting '$a- [ ] Unassigned\n  - [ ] Issue-7 {issue: Issue-7, est: ?w}'
  _seed754
  mkdir -p "$TMPDEV/Issue-7/imPlan.md"   # a directory: read_file raises OSError
  _update_expecting '$a- [ ] Unassigned\n  - [ ] Issue-7 {issue: Issue-7, est: ?w}'
  [ ! -e "$TMPDEV/WBS-ownership.jsonl" ]
}

@test "wbs update leaves an existing ?w leaf alone (#754)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] Seven {issue: Issue-7, est: ?w}' > "$TMPDEV/WBS.md"
  _active754
  _plan754 Issue-7 'est: 4-6h'
  _update_expecting ''
  [ ! -e "$TMPDEV/WBS-ownership.jsonl" ]
}

@test "wbs update reconciles a hand-edited derived value on an issue-less leaf (#754)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] Epic' '  - [ ] Write docs {est: 9h, est_src: derived, owner: @me}' > "$TMPDEV/WBS.md"
  printf '%s\n%s\n' "$HDR754" '{"path": ["Epic", "Write docs"], "key": "est", "value": "4-6h", "src": "derived"}' > "$TMPDEV/WBS-ownership.jsonl"
  printf '%s\n' '# testproj WBS' '' '- [ ] Epic' '  - [ ] Write docs {est: 9h, owner: @me}' > "$TMPROOT/expected"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/WBS.md" "$TMPROOT/expected"
  [ "$(cat "$TMPDEV/WBS-ownership.jsonl")" = "$HDR754" ]
  [[ "$output" == *"wbs update: 'Write docs': est edited by hand (recorded '4-6h', found '9h'); est_src removed, value kept"* ]]
}

@test "wbs update reports an orphan once and leaves it (#754)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] Three {issue: Issue-3, est: 1w, est_src: confirmed}' > "$TMPDEV/WBS.md"
  cp "$TMPDEV/WBS.md" "$TMPROOT/before"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/WBS.md" "$TMPROOT/before"
  [ "$(grep -c 'est_src: confirmed has no record entry' <<< "$output")" -eq 1 ]
}

@test "wbs update keeps an issue-less leaf's entry under an inserted line, and drops it after a rename (#754)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] Epic' '  - [ ] Write docs {est: 4-6h, est_src: derived}' > "$TMPDEV/WBS.md"
  local entry='{"path": ["Epic", "Write docs"], "key": "est", "value": "4-6h", "src": "derived"}'
  printf '%s\n%s\n' "$HDR754" "$entry" > "$TMPDEV/WBS-ownership.jsonl"
  sed -i '3i Some prose above the epic.' "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  grep -qxF "$entry" "$TMPDEV/WBS-ownership.jsonl"
  sed -i 's/Write docs/Write the docs/' "$TMPDEV/WBS.md"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  [[ "$output" == *"'Write docs': est record entry dropped (no single node matches it)"* ]]
  [ "$(cat "$TMPDEV/WBS-ownership.jsonl")" = "$HDR754" ]
  grep -qxF '  - [ ] Write the docs {est: 4-6h, est_src: derived}' "$TMPDEV/WBS.md"
}

@test "wbs update --offline reconciles (#754)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] Three {issue: Issue-3, est: 4-6h}' > "$TMPDEV/WBS.md"
  printf '%s\n%s\n' "$HDR754" '{"issue": "Issue-3", "key": "est", "value": "4-6h", "src": "confirmed"}' > "$TMPDEV/WBS-ownership.jsonl"
  run bash "$REPO/scripts/wbs.sh" update testproj --offline
  [ "$status" -eq 0 ]
  [[ "$output" == *"Issue-3: est_src removed by hand; est '4-6h' is operator-owned (record entry dropped)"* ]]
  [ "$(cat "$TMPDEV/WBS-ownership.jsonl")" = "$HDR754" ]
}

@test "wbs update re-keys a path entry when its leaf gains an issue (#754)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] Epic' '  - [ ] Write docs {issue: Issue-5, est: 4-6h, est_src: derived}' > "$TMPDEV/WBS.md"
  printf '%s\n%s\n' "$HDR754" '{"path": ["Epic", "Write docs"], "key": "est", "value": "4-6h", "src": "derived"}' > "$TMPDEV/WBS-ownership.jsonl"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  [[ "$output" == *"Issue-5: est record entry re-keyed from path 'Epic > Write docs'"* ]]
  [[ "$output" != *"no record entry"* ]]
  [ "$(sed -n 2p "$TMPDEV/WBS-ownership.jsonl")" = '{"issue": "Issue-5", "key": "est", "value": "4-6h", "src": "derived"}' ]
}

@test "wbs update with an unreadable record reconciles nothing, keeps its bytes, exits 0 (#754)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] Three {issue: Issue-3, est: 9h, est_src: confirmed}' > "$TMPDEV/WBS.md"
  cp "$TMPDEV/WBS.md" "$TMPROOT/before"
  printf '<<<<<<< HEAD\n' > "$TMPDEV/WBS-ownership.jsonl"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  cmp "$TMPDEV/WBS.md" "$TMPROOT/before"
  [ "$(cat "$TMPDEV/WBS-ownership.jsonl")" = "<<<<<<< HEAD" ]
  [ "$(grep -c 'ownership record .* is unreadable' <<< "$output")" -eq 1 ]
}

@test "wbs update reconciles under cleanup's call shape and after an aborted tracker phase (#754)" {
  local entry='{"issue": "Issue-3", "key": "est", "value": "4-6h", "src": "confirmed"}'
  printf '%s\n' '# testproj WBS' '' '- [ ] Three {issue: Issue-3, est: 4-6h}' > "$TMPDEV/WBS.md"
  printf '%s\n%s\n' "$HDR754" "$entry" > "$TMPDEV/WBS-ownership.jsonl"
  run bash "$REPO/scripts/wbs-update.sh" --if-exists --skip-state-slot testproj
  [ "$status" -eq 0 ]
  [ "$(cat "$TMPDEV/WBS-ownership.jsonl")" = "$HDR754" ]
  printf '%s\n%s\n' "$HDR754" "$entry" > "$TMPDEV/WBS-ownership.jsonl"
  _with_dir_prefix
  printf '' > "$TMPROOT/state-list.github.acme_testproj"
  printf '1\n' > "$TMPROOT/state-list.github.acme_testproj.rc"
  printf 'HTTP 401\n' > "$TMPROOT/state-list.github.acme_testproj.err"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  [[ "$output" == *"tracker lookup failed"* ]]
  [ "$(cat "$TMPDEV/WBS-ownership.jsonl")" = "$HDR754" ]
}

@test "wbs update reconciles a stale key on a leaf that became a group (#754)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] Seven {issue: Issue-7, est: 9h, est_src: confirmed}' '  - [ ] child' > "$TMPDEV/WBS.md"
  printf '%s\n%s\n' "$HDR754" '{"issue": "Issue-7", "key": "est", "value": "4-6h", "src": "confirmed"}' > "$TMPDEV/WBS-ownership.jsonl"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  grep -qxF -- '- [ ] Seven {issue: Issue-7, est: 9h}' "$TMPDEV/WBS.md"
}

@test "wbs update record save failure exits 4 and cleanup warns that the record was not saved (#754)" {
  _seed754
  _active754
  _plan754 Issue-7 'est: 4-6h'
  local blocker="$TMPDEV/.devagent-wbs-tmp.WBS-ownership.jsonl"
  mkdir "$blocker"; touch "$blocker/x"   # the record's temp cannot be replaced
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 4 ]
  grep -qF 'Issue-7 {issue: Issue-7, est: 4-6h, est_src: confirmed}' "$TMPDEV/WBS.md"
  local remedy="bash $REPO/scripts/wbs-estimate.sh confirm testproj Issue-7"
  [[ "$output" == *"WBS.md was written but $TMPDEV/WBS-ownership.jsonl was not ("* ]]
  [[ "$output" == *"fix the cause, reset them to ?w, and re-run: $remedy"* ]]
  # the printed remedy: fix the cause, reset to ?w, run the line; the key is then owned
  rm -rf "$blocker"
  sed -i 's/est: 4-6h, est_src: confirmed/est: ?w, est_src: confirmed/' "$TMPDEV/WBS.md"
  run $remedy
  [ "$status" -eq 0 ]
  grep -qF 'Issue-7 {issue: Issue-7, est: 4-6h, est_src: confirmed}' "$TMPDEV/WBS.md"
  grep -qxF '{"issue": "Issue-7", "key": "est", "value": "4-6h", "src": "confirmed"}' "$TMPDEV/WBS-ownership.jsonl"
  # cleanup maps exit 4 to its own warning
  run grep -c 'WBS.md was updated but its ownership record was not saved' "$REPO/scripts/cleanup.sh"
  [ "$output" -ge 1 ]
}

@test "wbs update record save failure with WBS.md unchanged exits 1 and names a plain re-run (#754)" {
  printf '%s\n' '# testproj WBS' '' '- [ ] One {issue: Issue-1, est: 1w}' > "$TMPDEV/WBS.md"
  cp "$TMPDEV/WBS.md" "$TMPROOT/before"
  printf '%s\n%s\n' "$HDR754" '{"issue": "Issue-99", "key": "est", "value": "1h", "src": "confirmed"}' > "$TMPDEV/WBS-ownership.jsonl"
  local blocker="$TMPDEV/.devagent-wbs-tmp.WBS-ownership.jsonl"
  mkdir "$blocker"; touch "$blocker/x"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 1 ]
  cmp "$TMPDEV/WBS.md" "$TMPROOT/before"
  [[ "$output" != *"WBS.md was written"* ]]
  [[ "$output" == *"cannot save $TMPDEV/WBS-ownership.jsonl ("*"); WBS.md is unchanged; fix the cause and re-run: /devagent:wbs update testproj"* ]]
  # the printed remedy
  rm -rf "$blocker"
  run bash "$REPO/scripts/wbs.sh" update testproj
  [ "$status" -eq 0 ]
  [ "$(cat "$TMPDEV/WBS-ownership.jsonl")" = "$HDR754" ]
}
