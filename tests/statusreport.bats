#!/usr/bin/env bats

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"

# #322: hermetic env (pins / git config / TZ / locale)
. "$(dirname "$BATS_TEST_FILENAME")/lib/hermetic-env.bash"
# #335: pull in the shared _toml.py-backed config helpers. This file keeps its
# own hermetic setup(); `load` only defines the helper functions (and re-sources
# the idempotent hermetic-env guard).
load 'helpers/common'
load 'helpers/devdoc-repo'

setup() {
  TMPROOT="$(mktemp -d)"
  TMPDEV="$TMPROOT/devdoc"
  mkdir -p "$TMPDEV"
  export HOME="$TMPROOT/home"
  mkdir -p "$HOME/.claude/devagent/state" "$HOME/.claude/devagent/secrets"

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

  mkdir -p "$TMPDEV/Issue-100" "$TMPDEV/Issue-101" "$TMPDEV/Issue-103" "$TMPDEV/Issue-104"
  cp "$REPO/tests/fixtures/issues/Issue-100/checklist.md" "$TMPDEV/Issue-100/"
  cp "$REPO/tests/fixtures/issues/Issue-100/STUCK"        "$TMPDEV/Issue-100/"
  cp "$REPO/tests/fixtures/issues/Issue-101/checklist.md" "$TMPDEV/Issue-101/"
  cp "$REPO/tests/fixtures/issues/Issue-103/checklist.md" "$TMPDEV/Issue-103/"
  cp "$REPO/tests/fixtures/issues/Issue-104/checklist.md" "$TMPDEV/Issue-104/"

  cat > "$TMPDEV/WBS.md" <<EOF
# testproj WBS

- [ ] Milestone {est: 5w, milestone: M1}
  - [x] Done leaf {issue: Issue-104, est: 1w}
  - [~] Stuck leaf {issue: Issue-100, est: 1w}
  - [ ] Idle leaf {issue: Issue-103, est: 1w}
  - [ ] Future leaf {est: 1w}
EOF
}

teardown() {
  rm -rf "$TMPROOT"
}

_flip_commit_devdoc_true() {
  devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.testproj.permissions.commit_devdoc" true
}

@test "statusreport writes a dated report to <devdoc>/StatusReports/" {
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  found="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  [ -n "$found" ]
}

@test "statusreport detects stuck, failed-redteam, and idle issues" {
  bash "$REPO/scripts/statusreport.sh" testproj
  report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  grep -q "Issue-100" "$report"
  grep -q "Issue-101" "$report"
  grep -q "Issue-103" "$report"
}

@test "statusreport advances pin in project state by default" {
  bash "$REPO/scripts/statusreport.sh" testproj
  pin="$(python3 "$REPO/scripts/lib/_toml.py" get \
    "$HOME/.claude/devagent/state/testproj.toml" statusreport_last_pin 2>/dev/null)"
  [ -n "$pin" ]
}

@test "statusreport --no-pin leaves pin unchanged" {
  bash -c "source $REPO/scripts/lib/paths.sh; \
           source $REPO/scripts/lib/io.sh; \
           source $REPO/scripts/lib/state.sh; \
           state_init testproj; \
           state_set testproj statusreport_last_pin '2026-05-01T00:00:00+00:00'"
  bash "$REPO/scripts/statusreport.sh" testproj --no-pin
  pin="$(python3 "$REPO/scripts/lib/_toml.py" get \
    "$HOME/.claude/devagent/state/testproj.toml" statusreport_last_pin)"
  [ "$pin" = "2026-05-01T00:00:00+00:00" ]
}

@test "statusreport --window-weeks with no value fails with a clear message (A22)" {
  run bash "$REPO/scripts/statusreport.sh" testproj --window-weeks
  [ "$status" -ne 0 ]
  [[ "$output" != *"unbound variable"* ]]
  [[ "$output" == *"--window-weeks"* ]]
}

@test "statusreport reports velocity and estimate sections" {
  bash "$REPO/scripts/statusreport.sh" testproj
  report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  grep -q "Velocity & estimate" "$report"
  grep -q "Remaining WBS leaves" "$report"
}

@test "statusreport prints summary to stdout" {
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  [[ "$output" == *"Status Report"* ]]
}

@test "statusreport commits to devdoc git repo iff commit_devdoc=true" {
  ( cd "$TMPDEV" && git init -q && git config user.email "t@x" && git config user.name "t" )
  _flip_commit_devdoc_true
  bash "$REPO/scripts/statusreport.sh" testproj
  run git -C "$TMPDEV" log --oneline -n1
  [ "$status" -eq 0 ]
  [[ "$output" == *"statusreport(testproj)"* ]]
}

@test "statusreport does not commit when commit_devdoc=false" {
  ( cd "$TMPDEV" && git init -q && git config user.email "t@x" && git config user.name "t" )
  # commit_devdoc default is already false in setup().
  bash "$REPO/scripts/statusreport.sh" testproj
  run git -C "$TMPDEV" log --oneline -n1
  [ "$status" -ne 0 ]
}

# --- #423: template resolves through the §12 registry (layers 1-3) -----------
# Helper: point [project.testproj.paths].statusreport_template at PATH.
_set_statusreport_template_override() {
  cat >> "$HOME/.claude/devagent/config.toml" <<EOF

[project.testproj.paths]
statusreport_template = "$1"
EOF
}

@test "statusreport honors [project.X.paths].statusreport_template (layer 1 wins over devdoc)" {
  # Seed a devdoc template (layer 2) that would win under the pre-fix loop...
  mkdir -p "$TMPDEV/templates"
  printf '# %s — DEVDOC_MARKER_423\nStuck: {{STUCK_COUNT}}\n' '{{PROJECT}}' \
    > "$TMPDEV/templates/statusreport_template.md"
  # ...and a config-paths override (layer 1) carrying a UNIQUE sentinel.
  printf '# %s — SENTINEL_OVERRIDE_423\nStuck: {{STUCK_COUNT}}\n' '{{PROJECT}}' \
    > "$TMPROOT/custom_sr_template.md"
  _set_statusreport_template_override "$TMPROOT/custom_sr_template.md"

  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  grep -q "SENTINEL_OVERRIDE_423" "$report"   # layer 1 rendered
  run grep -q "DEVDOC_MARKER_423" "$report"
  [ "$status" -ne 0 ]                          # layer 2 did NOT win
}

@test "statusreport warns and falls through when the configured override file is missing" {
  _set_statusreport_template_override "$TMPROOT/does_not_exist_sr_template.md"
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]                                  # falls through to plugin layer
  [[ "$output" == *"configured override for 'statusreport_template' not found"* ]]
  report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  [ -n "$report" ]                                     # report still rendered
}

@test "statusreport resolves a devdoc-layer template with no config override (regression)" {
  mkdir -p "$TMPDEV/templates"
  printf '# %s — DEVDOC_ONLY_423\nStuck: {{STUCK_COUNT}}\n' '{{PROJECT}}' \
    > "$TMPDEV/templates/statusreport_template.md"
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  grep -q "DEVDOC_ONLY_423" "$report"
}

@test "statusreport surfaces per-issue dispatch-lint reject counts from analysis/rejected/ (#438)" {
  # Seed two rejected archives for Issue-100 and none for Issue-103.
  mkdir -p "$TMPDEV/Issue-100/analysis/rejected"
  : > "$TMPDEV/Issue-100/analysis/rejected/2026-07-01-improve-attempt1.md"
  : > "$TMPDEV/Issue-100/analysis/rejected/2026-07-01-improve-attempt2.md"
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  grep -q "Dispatch-lint rejects (1)" "$report"        # one issue has rejects
  grep -q "Issue-100 (2)" "$report"                    # with its count
  # a zero-reject issue is NOT listed under rejects (no noise)
  run grep -E "Dispatch-lint rejects.*Issue-103|^- Issue-103 \(" "$report"
  [ "$status" -ne 0 ]
}

@test "#1241 statusreport: a delta-check refusal is not counted as a lint reject" {
  # analysis/rejected/ also holds the artifacts preship's delta-check refused;
  # the lint passed those, so they are no dispatch-lint reject.
  mkdir -p "$TMPDEV/Issue-100/analysis/rejected" "$TMPDEV/Issue-103/analysis/rejected"
  : > "$TMPDEV/Issue-100/analysis/rejected/2026-07-01-preship-attempt1.md"
  : > "$TMPDEV/Issue-100/analysis/rejected/2026-07-02-preship-delta-refused1.md"
  : > "$TMPDEV/Issue-103/analysis/rejected/2026-07-02-preship-delta-refused1.md"
  : > "$TMPDEV/Issue-103/analysis/rejected/2026-07-02-preship-delta-refused2.md"
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  grep -q "Dispatch-lint rejects (1)" "$report"        # Issue-100 alone
  grep -q "Issue-100 (1)" "$report"                    # its one lint reject
  run grep -E "^- Issue-103 \(" "$report"
  [ "$status" -ne 0 ]
}

@test "#1315 statusreport: a retired report is not counted as a lint reject" {
  # A report that was adopted, so the lint passed it, and then set aside by an
  # abort or by the held check.
  mkdir -p "$TMPDEV/Issue-100/analysis/rejected" "$TMPDEV/Issue-103/analysis/rejected"
  : > "$TMPDEV/Issue-100/analysis/rejected/2026-07-01-review-attempt1.md"
  : > "$TMPDEV/Issue-100/analysis/rejected/2026-07-02-review-run1-retired1.md"
  : > "$TMPDEV/Issue-103/analysis/rejected/2026-07-02-improve-run2-retired1.md"
  : > "$TMPDEV/Issue-103/analysis/rejected/2026-07-02-redmr-run1-retired12.md"
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  grep -q "Dispatch-lint rejects (1)" "$report"        # Issue-100 alone
  grep -q "Issue-100 (1)" "$report"                    # its one lint reject
  run grep -E "^- Issue-103 \(" "$report"
  [ "$status" -ne 0 ]
}

@test "statusreport with no reject archives renders the section as (none), no noise (#438)" {
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  grep -q "Dispatch-lint rejects (0)" "$report"
  # the section body renders the shared empty marker, not per-issue noise
  grep -qA1 "Dispatch-lint rejects (0)" "$report"
}

# Run statusreport over WBS fixture $1 and save its roll-up and remaining
# count to $2 (#701).
_rollup_of() {
  local report
  cp "$REPO/tests/fixtures/wbs/$1" "$TMPDEV/WBS.md"
  rm -rf "$TMPDEV/StatusReports"
  bash "$REPO/scripts/statusreport.sh" testproj --no-pin > /dev/null
  report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
  sed -n '/^## WBS roll-up$/,/^## Velocity/p' "$report" > "$2"
  grep '^- Remaining WBS leaves:' "$report" >> "$2"
}

@test "statusreport roll-up and remaining leaves ignore prose and fenced lines (#701)" {
  _rollup_of preserve.md "$TMPROOT/a.txt"
  _rollup_of preserve-stripped.md "$TMPROOT/b.txt"
  cmp "$TMPROOT/a.txt" "$TMPROOT/b.txt"
  grep -qxF -- '- Remaining WBS leaves: 3' "$TMPROOT/a.txt"
}

# --- #749: the devdoc commit holds only the report -----------------------------

# A devdoc repo with one seed commit (so a merge can be in progress).
_seed_devdoc_repo() {
  ( cd "$TMPDEV" && git -c init.defaultBranch=main init -q && git config user.email "t@x" \
    && git config user.name "t" && git add -A && git commit -q -m seed )
}

@test "#749: statusreport's commit holds only its report" {
  _seed_devdoc_repo
  _flip_commit_devdoc_true
  printf 'foreign\n' > "$TMPDEV/other.txt"
  git -C "$TMPDEV" add other.txt                       # another session's staged file
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  run git -C "$TMPDEV" show --name-only --format= HEAD
  [ "$output" = "StatusReports/$(date -u +'%Y-%m-%d').md" ]
  run git -C "$TMPDEV" status --porcelain -- other.txt
  [ "$output" = "A  other.txt" ]
}

@test "#749: statusreport names a mid-merge devdoc repository" {
  _seed_devdoc_repo
  _flip_commit_devdoc_true
  ( cd "$TMPDEV" && git checkout -q -b side && printf 's\n' > side.txt && git add side.txt \
    && git commit -q -m side && git checkout -q main && git merge -q --no-commit --no-ff side )
  before="$(git -C "$TMPDEV" rev-parse HEAD)"
  _seed_pin
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -ne 0 ]
  [[ "$output" == *"mid-merge"* ]]
  [ "$(git -C "$TMPDEV" rev-parse HEAD)" = "$before" ]
  [ "$(_pin)" = "2026-05-01T00:00:00+00:00" ]
  git -C "$TMPDEV" rev-parse -q --verify MERGE_HEAD
}

# --- #749: a failed devdoc commit is a failure, and the pin waits for it -------

_seed_pin() {
  bash -c "source $REPO/scripts/lib/paths.sh; source $REPO/scripts/lib/io.sh; \
           source $REPO/scripts/lib/state.sh; state_init testproj; \
           state_set testproj statusreport_last_pin '2026-05-01T00:00:00+00:00'"
}
_pin() {
  python3 "$REPO/scripts/lib/_toml.py" get "$HOME/.claude/devagent/state/testproj.toml" statusreport_last_pin
}

@test "#749: a failed commit exits non-zero and leaves the pin" {
  _seed_devdoc_repo
  _flip_commit_devdoc_true
  _seed_pin
  printf '#!/bin/sh\nexit 1\n' > "$TMPDEV/.git/hooks/pre-commit"; chmod +x "$TMPDEV/.git/hooks/pre-commit"
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -ne 0 ]
  [[ "$output" == *"devdoc commit failed for $TMPDEV/StatusReports/"* ]]
  [[ "$output" == *"git commit failed"* ]]
  [[ "$output" == *"the pin is unchanged"* ]]
  [ "$(_pin)" = "2026-05-01T00:00:00+00:00" ]
}

@test "#749: nothing to commit exits 0 and advances the pin" {
  _seed_devdoc_repo
  _flip_commit_devdoc_true
  printf '# %s pin-free\nStuck: {{STUCK_COUNT}}\n' '{{PROJECT}}' > "$TMPROOT/pinfree.md"
  _set_statusreport_template_override "$TMPROOT/pinfree.md"
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  _seed_pin
  run bash "$REPO/scripts/statusreport.sh" testproj          # same day, same bytes
  [ "$status" -eq 0 ]
  [ "$(_pin)" != "2026-05-01T00:00:00+00:00" ]
}

@test "#749: a held lock past the bound exits non-zero and leaves the pin" {
  _seed_devdoc_repo
  _flip_commit_devdoc_true
  _seed_pin
  lp="$(devdoc_lock_stub_holder "$TMPDEV" Issue-5)"
  DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -ne 0 ]
  [[ "$output" == *"$lp"* ]]
  [[ "$output" == *"devdoc lock timeout"* ]]
  [[ "$output" == *"re-run /devagent:statusreport testproj"* ]]
  [ "$(_pin)" = "2026-05-01T00:00:00+00:00" ]
}

# _gate_sr <sub> <n> — $W: a git that finds index.lock held for the first <n> <sub> calls.
_gate_sr() {
  W="$(devdoc_git_gate_wrapper "$TMPROOT/gate")"
  printf '%s %s\n' "$1" "$2" > "$TMPROOT/gate/index-lock-tries"
  export DEVAGENT_DEVDOC_INDEX_POLL_MS=10
}

@test "#1056 a corrupt devDoc index fails the report and leaves the pin" {
  _seed_devdoc_repo
  _flip_commit_devdoc_true
  _seed_pin
  before="$(git -C "$TMPDEV" rev-parse HEAD)"
  printf 'garbage\n' > "$TMPDEV/.git/index"
  run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -ne 0 ]
  [[ "$output" == *"devdoc commit failed for $TMPDEV/StatusReports/"*" - git status failed - "* ]]
  [ "$(_pin)" = "2026-05-01T00:00:00+00:00" ]
  [ "$(git -C "$TMPDEV" rev-parse HEAD)" = "$before" ]
}

@test "#1056 a briefly held index.lock does not fail the report" {
  _seed_devdoc_repo
  _flip_commit_devdoc_true
  _seed_pin
  _gate_sr add 2
  DEVAGENT_DEVDOC_INDEX_WAIT_MS=30000 DEVAGENT_GIT="$W" run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -eq 0 ]
  [ "$(_pin)" != "2026-05-01T00:00:00+00:00" ]
  [ "$(git -C "$TMPDEV" log -1 --format='%an <%ae>')" = "t <t@x>" ]
  [[ "$(git -C "$TMPDEV" log -1 --format=%B)" == *"Signed-off-by: t <t@x>"* ]]
  [ "$(git -C "$TMPDEV" show --name-only --format= HEAD)" = "StatusReports/$(date -u +'%Y-%m-%d').md" ]
}

@test "#1056 an index.lock held past the bound fails the report and leaves the pin" {
  _seed_devdoc_repo
  _flip_commit_devdoc_true
  _seed_pin
  before="$(git -C "$TMPDEV" rev-parse HEAD)"
  _gate_sr any 999
  DEVAGENT_DEVDOC_INDEX_WAIT_MS=50 DEVAGENT_GIT="$W" run bash "$REPO/scripts/statusreport.sh" testproj
  [ "$status" -ne 0 ]
  [[ "$output" == *" - git add failed (another git process still holds "*".git/index.lock after 50 ms; "* ]]
  [ "$(_pin)" = "2026-05-01T00:00:00+00:00" ]
  [ "$(git -C "$TMPDEV" rev-parse HEAD)" = "$before" ]
}

@test "#909 statusreport counts a STUCK of every old form" {
  . "$REPO/tests/lib/stuck-forms.bash"
  printf '# %s\nStuck: {{STUCK_COUNT}} {{STUCK_LIST}}\n' '{{PROJECT}}' > "$TMPROOT/stuck909.md"
  _set_statusreport_template_override "$TMPROOT/stuck909.md"
  local f n=0 report
  for f in "${STUCK_OLD_FORMS[@]}"; do
    stuck_old_form "$f" "$TMPDEV/Issue-100/STUCK" 6 prune 'waiting on the token key' 5 improve
    rm -rf "$TMPDEV/StatusReports"
    run bash "$REPO/scripts/statusreport.sh" testproj
    [ "$status" -eq 0 ]
    report="$(find "$TMPDEV/StatusReports" -name '*.md' | head -n1)"
    grep -qxF 'Stuck: 1 - Issue-100' "$report" || { echo "$f:" >&2; cat "$report" >&2; return 1; }
    n=$((n + 1))
  done
  [ "$n" -eq 3 ]
}
