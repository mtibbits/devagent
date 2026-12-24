#!/usr/bin/env bats

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'

setup() {
  setup_tmp_devagent_home
  STUB_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUB_BIN"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$STUB_BIN/gh"
  chmod +x "$STUB_BIN/gh"
  export PATH="$STUB_BIN:$PATH"
  export GH_STUB_CASE="standard"

  # Config with both origin and fork issue sources
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/volk"
  mkdir -p "$DEVDOC"
  cat > "$DA_HOME/config.toml" <<EOF
[project.volk]
source_dir = "$BATS_TEST_TMPDIR/volk"
devdoc_dir = "$DEVDOC"

[project.volk.issue_source]
backend = "github"
repo = "gnuradio/volk"
dir_prefix = "Issue-"

[project.volk.issue_source_fork]
backend = "github"
repo = "mtibbits/volk"
dir_prefix = "Issue-Fork-"
EOF
}

teardown() { teardown_tmp_devagent_home; }

@test "pull origin scaffolds Issue-N dir and writes issue.md" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-676" ]
  [ -f "$DEVDOC/Issue-676/issue.md" ]
  [ -f "$DEVDOC/Issue-676/checklist.md" ]
  grep -q "gnuradio/volk#676" "$DEVDOC/Issue-676/issue.md"
}

@test "pull fork uses dir_prefix Issue-Fork-" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk fork 42
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-Fork-42" ]
}

@test "pull marks step 0 done in checklist" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  grep -E '^\- \[x\] +0\. pull' "$DEVDOC/Issue-676/checklist.md"
}

@test "pull appends a log entry naming the source and issue" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  grep -E 'pull: fetched gnuradio/volk#676' "$DEVDOC/Issue-676/checklist.md"
}

@test "pull sets state.active_issue and state.issue_dir" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  grep -q 'active_issue *= *"Issue-676"' "$DA_HOME/state/volk.toml"
  grep -q "issue_dir *= *\"$DEVDOC/Issue-676\"" "$DA_HOME/state/volk.toml"
}

@test "pull keeps mergetoall pre-skipped without all_prs_branch" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  grep -qE '^- \[-\] 19\. mergetoall' "$DEVDOC/Issue-676/checklist.md"
}

@test "pull flips mergetoall to pending when the project sets all_prs_branch" {
  cat > "$DA_HOME/config.toml" <<EOF
[project.volk]
source_dir = "$BATS_TEST_TMPDIR/volk"
devdoc_dir = "$DEVDOC"
all_prs_branch = "dev/all-prs"

[project.volk.issue_source]
backend = "github"
repo = "gnuradio/volk"
dir_prefix = "Issue-"
EOF
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  grep -qE '^- \[ \] 19\. mergetoall' "$DEVDOC/Issue-676/checklist.md"
}

@test "pull is idempotent on issue.md (refetch overwrites, checklist preserved)" {
  "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  # Tamper with the checklist so we can prove it wasn't blown away
  printf '\nUSER-EDIT\n' >> "$DEVDOC/Issue-676/checklist.md"
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  grep -q "USER-EDIT" "$DEVDOC/Issue-676/checklist.md"
}

@test "pull <p> <N> with both sources and no key reads issue_source (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 676
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-676" ]
  grep -q "gnuradio/volk#676" "$DEVDOC/Issue-676/issue.md"
}

# _volk_cfg <project-table-extra> <origin:0|1> <fork:0|1> — a whole config;
# any default_issue_source line goes inside [project.volk], never appended.
_volk_cfg() {
  local extra="$1" origin="$2" fork="$3"
  {
    printf '[project.volk]\nsource_dir = "%s"\ndevdoc_dir = "%s"\n' "$BATS_TEST_TMPDIR/volk" "$DEVDOC"
    [[ -z "$extra" ]] || printf '%s\n' "$extra"
    if [[ "$origin" == 1 ]]; then
      printf '\n[project.volk.issue_source]\nbackend = "github"\nrepo = "gnuradio/volk"\ndir_prefix = "Issue-"\n'
    fi
    if [[ "$fork" == 1 ]]; then
      printf '\n[project.volk.issue_source_fork]\nbackend = "github"\nrepo = "mtibbits/volk"\ndir_prefix = "Issue-Fork-"\n'
    fi
  } > "$DA_HOME/config.toml"
}

# _no_issue_dir — a rejected pull scaffolds nothing.
_no_issue_dir() {
  local n
  n="$(find "$DEVDOC" -maxdepth 1 -name 'Issue-*' | wc -l)"
  [ "$n" -eq 0 ]
}

PULL_USAGE_TEXT='usage: pull.sh <project> <issue-num> [--origin|--fork]'

@test "pull <p> <N> --fork with both sources and no key reads issue_source_fork (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42 --fork
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-Fork-42" ]
  grep -q "mtibbits/volk#42" "$DEVDOC/Issue-Fork-42/issue.md"
}

@test "pull <p> <N> on an origin-only project scaffolds Issue-N from issue_source (#1099)" {
  _volk_cfg "" 1 0
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-42" ]
  grep -q "gnuradio/volk#42" "$DEVDOC/Issue-42/issue.md"
}

@test "pull <p> <N> on a fork-only project reads issue_source_fork (#1099)" {
  _volk_cfg "" 0 1
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-Fork-42" ]
  grep -q "mtibbits/volk#42" "$DEVDOC/Issue-Fork-42/issue.md"
}

@test "default_issue_source = \"fork\": pull volk 42 scaffolds Issue-Fork-42 (#1099)" {
  _volk_cfg 'default_issue_source = "fork"' 1 1
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-Fork-42" ]
  grep -q "mtibbits/volk#42" "$DEVDOC/Issue-Fork-42/issue.md"
}

@test "default_issue_source = \"fork\": pull volk 42 --origin scaffolds Issue-42 (#1099)" {
  _volk_cfg 'default_issue_source = "fork"' 1 1
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42 --origin
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-42" ]
  grep -q "gnuradio/volk#42" "$DEVDOC/Issue-42/issue.md"
}

@test "usage: the origin|fork token with a source flag is rejected (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 42 --fork
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot be combined"* ]]
  [[ "$output" == *"$PULL_USAGE_TEXT"* ]]
  _no_issue_dir
}

@test "usage: --origin with --fork is rejected (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42 --origin --fork
  [ "$status" -eq 1 ]
  [[ "$output" == *"at most one of --origin, --fork"* ]]
  [[ "$output" == *"$PULL_USAGE_TEXT"* ]]
  _no_issue_dir
}

@test "usage: a repeated --fork is rejected (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42 --fork --fork
  [ "$status" -eq 1 ]
  [[ "$output" == *"at most one of --origin, --fork"* ]]
  [[ "$output" == *"$PULL_USAGE_TEXT"* ]]
  _no_issue_dir
}

@test "usage: --fork=x is rejected (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42 --fork=x
  [ "$status" -eq 1 ]
  [[ "$output" == *"take no value"* ]]
  [[ "$output" == *"$PULL_USAGE_TEXT"* ]]
  _no_issue_dir
}

@test "usage: an empty --origin= is rejected (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42 --origin=
  [ "$status" -eq 1 ]
  [[ "$output" == *"take no value"* ]]
  [[ "$output" == *"$PULL_USAGE_TEXT"* ]]
  _no_issue_dir
}

@test "usage: a flag before <project> is rejected without a project lookup (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" --fork volk 42
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot come before <project>"* ]]
  [[ "$output" == *"$PULL_USAGE_TEXT"* ]]
  [[ "$output" != *"not found in config.toml"* ]]
  _no_issue_dir
}

@test "usage: an unknown flag is rejected (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42 --auto
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown flag: '--auto'"* ]]
  [[ "$output" == *"$PULL_USAGE_TEXT"* ]]
  _no_issue_dir
}

@test "usage: an extra positional after <issue-num> is rejected (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42 extra
  [ "$status" -eq 1 ]
  [[ "$output" == *"expected <issue-num> [--origin|--fork], got: '42 extra'"* ]]
  [[ "$output" == *"$PULL_USAGE_TEXT"* ]]
  _no_issue_dir
}

@test "--fork on an origin-only project exits 1 naming issue_source_fork (#1099)" {
  _volk_cfg "" 1 0
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42 --fork
  [ "$status" -eq 1 ]
  [[ "$output" == *"issue_source_fork.backend not configured for volk"* ]]
  _no_issue_dir
}

@test "bad key: default_issue_source = \"upstream\" exits 1 naming the key (#1099)" {
  _volk_cfg 'default_issue_source = "upstream"' 1 1
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42
  [ "$status" -eq 1 ]
  [[ "$output" == *"default_issue_source must be \"origin\" or \"fork\", got: 'upstream'"* ]]
  _no_issue_dir
}

@test "bad key: default_issue_source = \"fork\" on an origin-only project exits 1 (#1099)" {
  _volk_cfg 'default_issue_source = "fork"' 1 0
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42
  [ "$status" -eq 1 ]
  [[ "$output" == *'default_issue_source = "fork" but [project.volk.issue_source_fork] has no backend configured'* ]]
  _no_issue_dir
}

@test "bad key: an empty default_issue_source exits 1 naming the key (#1099)" {
  _volk_cfg 'default_issue_source = ""' 1 1
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42
  [ "$status" -eq 1 ]
  [[ "$output" == *"default_issue_source must be \"origin\" or \"fork\", got: ''"* ]]
  _no_issue_dir
}

@test "a bad default_issue_source does not stop a flagged pull (D2, #1099)" {
  _volk_cfg 'default_issue_source = "upstream"' 1 1
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42 --origin
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-42" ]
}

@test "a bad default_issue_source does not stop an old-form pull (D2, #1099)" {
  _volk_cfg 'default_issue_source = "upstream"' 1 1
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 42
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-42" ]
}

@test "a bad number is reported before a bad default_issue_source (#1099)" {
  _volk_cfg 'default_issue_source = "upstream"' 1 1
  run "$PLUGIN_ROOT/scripts/pull.sh" volk notanumber
  [ "$status" -eq 1 ]
  [[ "$output" == *"issue number must be numeric, got: 'notanumber'"* ]]
  [[ "$output" != *"default_issue_source"* ]]
}

@test "old form with the number missing keeps its error text (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin
  [ "$status" -eq 1 ]
  [[ "$output" == *"issue number must be numeric, got: '<none>'"* ]]
}

@test "old form tolerates a trailing note as before (#1099)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676 some note
  [ "$status" -eq 0 ]
  [ -d "$DEVDOC/Issue-676" ]
  grep -q "gnuradio/volk#676" "$DEVDOC/Issue-676/issue.md"
}

@test "pull rejects non-numeric issue number" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin notanumber
  [ "$status" -ne 0 ]
}

@test "pull rejects unknown project with recovery menu (no network)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" nosuchproj origin 1
  [ "$status" -eq 1 ]
  [[ "$output" == *"not found in config.toml"* ]]
  [[ "$output" == *"/devagent:init nosuchproj"* ]]
  # AC6: no scaffold dir created for the bogus project.
  [ ! -d "$BATS_TEST_TMPDIR/devDoc/nosuchproj" ]
}

@test "pull of a new issue clears the previous issue's per-issue keys (#98)" {
  mkdir -p "$DA_HOME/state"
  cat > "$DA_HOME/state/volk.toml" <<CTX
active_issue = "Issue-1"
issue_dir = "$DEVDOC/Issue-1"
branch = "fix/1-old"
mr_url = "https://example.com/pr/1"
CTX
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  grep -qE '^branch = ""$' "$DA_HOME/state/volk.toml"
  grep -qE '^mr_url = ""$' "$DA_HOME/state/volk.toml"
}

@test "pull snapshots the displaced unparked issue's context (#98)" {
  mkdir -p "$DA_HOME/state"
  cat > "$DA_HOME/state/volk.toml" <<CTX
active_issue = "Issue-1"
issue_dir = "$DEVDOC/Issue-1"
branch = "fix/1-old"
CTX
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  v="$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" context.Issue-1.branch)"
  [ "$v" = "fix/1-old" ]
}

@test "re-pull of the active issue preserves its in-flight context (#98)" {
  "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/state/volk.toml" branch "fix/676-mid-flight"
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  grep -qE '^branch = "fix/676-mid-flight"$' "$DA_HOME/state/volk.toml"
}

@test "pull of a parked issue drops the parked flag and GCs its stale snapshot (#98 redmr MAJ-1)" {
  mkdir -p "$DA_HOME/state"
  cat > "$DA_HOME/state/volk.toml" <<CTX
active_issue = ""

[context.Issue-676]
branch = "feat/676-OLD"

[parked]
Issue-676 = true
CTX
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" parked.Issue-676
  [ "$status" -ne 0 ]
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" context.Issue-676.branch
  [ "$status" -ne 0 ]
}

@test "park, re-pull, rebranch, resume cannot resurrect the pre-park context (#98 redmr MAJ-1 e2e)" {
  "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/state/volk.toml" branch "feat/676-OLD"
  "$PLUGIN_ROOT/scripts/park.sh" volk
  "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/state/volk.toml" branch "feat/676-NEW"
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  # resume must NOT clobber the live branch with the stale snapshot,
  # whatever its exit status (pull dropped the parked flag → refusal is fine).
  grep -qE '^branch = "feat/676-NEW"$' "$DA_HOME/state/volk.toml"
}

@test "#247: pull displacing an in-flight unparked issue notifies that its context was preserved" {
  mkdir -p "$DA_HOME/state"
  cat > "$DA_HOME/state/volk.toml" <<CTX
active_issue = "Issue-1"
issue_dir = "$DEVDOC/Issue-1"
branch = "fix/1-old"
CTX
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  # Targeted notice: names the displaced issue, says preserved, points to resume.
  [[ "$output" == *"Issue-1"* ]]
  [[ "$output" == *"preserved"* ]]
  [[ "$output" == *"resume"* ]]
}

@test "#247: the displacement notice is distinct from the generic state_set concurrency warning" {
  mkdir -p "$DA_HOME/state"
  cat > "$DA_HOME/state/volk.toml" <<CTX
active_issue = "Issue-1"
issue_dir = "$DEVDOC/Issue-1"
branch = "fix/1-old"
CTX
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  # The #247 notice carries "preserved"; the generic warning does not.
  echo "$output" | grep -i 'preserved' | grep -qi 'Issue-1'
}

@test "#247: re-pull of the same active issue prints NO displacement notice" {
  "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/state/volk.toml" branch "fix/676-mid"
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  [[ "$output" != *"preserved"* ]]
}

@test "#247: pull with no prior active issue prints NO displacement notice" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  [[ "$output" != *"preserved"* ]]
}

@test "#247: pull displacing an issue with no in-flight context prints NO notice (nothing set aside)" {
  mkdir -p "$DA_HOME/state"
  # active_issue set, but NO in-flight keys (branch/baseline/etc all empty) →
  # state_context_save snapshots nothing → no notice.
  cat > "$DA_HOME/state/volk.toml" <<CTX
active_issue = "Issue-1"
issue_dir = "$DEVDOC/Issue-1"
CTX
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676
  [ "$status" -eq 0 ]
  [[ "$output" != *"preserved"* ]]
}

@test "pull.sh never writes the global pointer (#282)" {
  # pull's project is always an explicit positional; its old unconditional
  # active_set_project was the banned arg-clobber. Seed + fingerprint.
  echo 'active_project = "other"' > "$DA_HOME/state/_active.toml"
  touch -d '2026-01-01 00:00:00' "$DA_HOME/state/_active.toml"
  before="$(stat -c '%Y' "$DA_HOME/state/_active.toml"; cat "$DA_HOME/state/_active.toml")"
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 7
  [ "$status" -eq 0 ]
  after="$(stat -c '%Y' "$DA_HOME/state/_active.toml"; cat "$DA_HOME/state/_active.toml")"
  [ "$before" = "$after" ]
}

@test "pull.sh applies a devdoc checklist-template override (#120)" {
  mkdir -p "$DEVDOC/templates"
  printf '# PULL OVERRIDE MARKER #120\n- [ ]  0. pull\n- [ ] 23. cleanup\n\n## Log\n' \
    > "$DEVDOC/templates/checklist-standard.md"
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 7
  [ "$status" -eq 0 ]
  grep -q 'PULL OVERRIDE MARKER #120' "$DEVDOC/Issue-7/checklist.md"
}

# --- #415: displacement parks + is recoverable; re-pull restores -------------
_seed_displaced_676() {   # pull 676, give it a branch, pull 842 → 676 displaced
  "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676 >/dev/null
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/state/volk.toml" branch "feat/676-work"
  "$PLUGIN_ROOT/scripts/pull.sh" volk origin 842 >/dev/null   # displaces Issue-676
}

@test "#415: pull displacing an in-flight issue parks it AND marks it displaced" {
  _seed_displaced_676
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" parked.Issue-676
  [ "$status" -eq 0 ]
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" displaced.Issue-676
  [ "$status" -eq 0 ]
  # Its context snapshot is preserved.
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" context.Issue-676.branch
  [ "$status" -eq 0 ]
}

@test "#415 AC1: displaced issue is recoverable via the advertised resume" {
  _seed_displaced_676
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  [ "$status" -eq 0 ]
  grep -qE '^active_issue = "Issue-676"$' "$DA_HOME/state/volk.toml"
  grep -qE '^branch = "feat/676-work"$' "$DA_HOME/state/volk.toml"   # context restored
}

@test "#415 AC1: displaced issue is recoverable via the advertised switch" {
  _seed_displaced_676
  run "$PLUGIN_ROOT/scripts/switch.sh" volk Issue-676
  [ "$status" -eq 0 ]
  grep -qE '^active_issue = "Issue-676"$' "$DA_HOME/state/volk.toml"
  grep -qE '^branch = "feat/676-work"$' "$DA_HOME/state/volk.toml"
}

@test "#415 AC2: re-pull of the displaced issue restores it — does NOT delete the context" {
  _seed_displaced_676
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676   # re-pull the displaced issue
  [ "$status" -eq 0 ]
  grep -qE '^active_issue = "Issue-676"$' "$DA_HOME/state/volk.toml"
  # The preserved branch is RESTORED to the live top level (not lost, and not left
  # stranded in the context table — read the top-level key precisely).
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" branch
  [ "$output" = "feat/676-work" ]
  # the snapshot is consumed by the restore, and the displacement marker cleared
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" context.Issue-676.branch
  [ "$status" -ne 0 ]
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" displaced.Issue-676
  [ "$status" -ne 0 ]
}

@test "#415: operator park clears a leaked displaced marker → re-pull GCs, no MAJ-1 resurrection" {
  # Seed a LEAKED displacement marker on an issue carrying real live work.
  mkdir -p "$DA_HOME/state" "$DEVDOC/Issue-676"
  cat > "$DA_HOME/state/volk.toml" <<CTX
active_issue = "Issue-676"
issue_dir = "$DEVDOC/Issue-676"
branch = "feat/676-REAL-WORK"

[displaced]
Issue-676 = true
CTX
  "$PLUGIN_ROOT/scripts/park.sh" volk            # operator park MUST clear the marker
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" displaced.Issue-676
  [ "$status" -ne 0 ]
  "$PLUGIN_ROOT/scripts/pull.sh" volk origin 676 >/dev/null   # re-pull: fresh start
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" branch
  [ "$output" != "feat/676-REAL-WORK" ]          # #98 MAJ-1: stale context NOT resurrected
}

# --- #537: per-issue tier override -------------------------------------------

@test "pull with tier: oneshot in Workflow flags scaffolds checklist-oneshot (#537)" {
  export GH_STUB_BODY_JSON='"Intro.\n\n## Workflow flags\ntier: oneshot\n\n## Motivation\nStuff."'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 700
  [ "$status" -eq 0 ]
  grep -q '^Template: oneshot$' "$DEVDOC/Issue-700/checklist.md"
  [ "$(grep -cE '^\- \[.\] +[0-9]+\.' "$DEVDOC/Issue-700/checklist.md")" -eq 5 ]
  grep -qE '^\- \[x\] +0\. pull' "$DEVDOC/Issue-700/checklist.md"
  grep -qE '^\- \[ \] +9\. implement' "$DEVDOC/Issue-700/checklist.md"
}

@test "pull rejects unknown tier pre-path with the legal-names list (#537)" {
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: ../evil\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 701
  [ "$status" -ne 0 ]
  [[ "$output" == *"legal tiers: oneshot standard perf docs-only research"* ]]
  [ ! -f "$DEVDOC/Issue-701/checklist.md" ]
}

@test "flags block quoted in a comment does not override the default (#537)" {
  export GH_STUB_COMMENTS_JSON='[{"author": {"login": "bob"}, "createdAt": "2026-05-12T08:14:22Z", "body": "quoting:\n## Workflow flags\ntier: oneshot"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 702
  [ "$status" -eq 0 ]
  grep -q '^Template: standard$' "$DEVDOC/Issue-702/checklist.md"
}

@test "tier flag added after first scaffold is inert on re-pull (#537)" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 703
  [ "$status" -eq 0 ]
  grep -q '^Template: standard$' "$DEVDOC/Issue-703/checklist.md"
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: oneshot\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 703
  [ "$status" -eq 0 ]
  grep -q '^Template: standard$' "$DEVDOC/Issue-703/checklist.md"
}

@test "template boilerplate comment left in the body does not tier the issue (#537 redmr)" {
  export GH_STUB_BODY_JSON='"## Motivation\nStuff.\n\n<!-- Optional per-issue workflow tier (spec §6.3 tier table; delete if unused):\n## Workflow flags\ntier: oneshot\n-->\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 704
  [ "$status" -eq 0 ]
  grep -q '^Template: standard$' "$DEVDOC/Issue-704/checklist.md"
}

@test "#582: flags_validate runs on a RE-PULL, so a post-scaffold key is validated" {
  # AC4. First pull scaffolds from the stub's default body; the key is then added to
  # the issue body on the forge and the issue re-pulled. At HEAD the second pull runs
  # NO validation (flags_validate sits inside the scaffold branch), so this is red.
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 705
  [ "$status" -eq 0 ]
  [[ "$output" != *"boguskey"* ]]
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: oneshot\nboguskey: x\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 705
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "unknown ## Workflow flags key 'boguskey'"
  # ...and the SCAFFOLD-only contract is unchanged: the late tier is still inert
  grep -q '^Template: standard$' "$DEVDOC/Issue-705/checklist.md"
}

# ---- #561: per-issue model steering — body keys and the tier: compat shim ----
#
# Every case asserts the MARKER CONTENT pull.sh wrote AND resolves it through the
# real step-model.sh for a step in each class. Asserting rc alone would pass
# whether or not the marker was written (register: Issue-32 — assert an
# observable per-item effect, never just rc), and resolving pull.sh's OWN
# produced artifact is what pins the two components' format agreement rather
# than a prose promise (register: Issue-232).

_step_tier() {  # <step> <issue-dir> -> stdout tier (stderr dropped)
  "$PLUGIN_ROOT/scripts/step-model.sh" volk "$1" "$2" 2>/dev/null
}

@test "#561 AC1: checking-model: fable steers 5/15/16/17 and leaves the thinking class alone" {
  cat >> "$DA_HOME/config.toml" <<'EOF'

[project.volk.step_models]
thinking = "sonnet"
checking = "opus"
EOF
  export GH_STUB_BODY_JSON='"Intro.\n\n## Workflow flags\nchecking-model: fable\n\n## Motivation\nStuff."'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 710
  [ "$status" -eq 0 ]
  local d="$DEVDOC/Issue-710"
  grep -q '^checking: fable$' "$d/.devagent-step-models"
  run grep -c '^thinking:' "$d/.devagent-step-models"
  [ "$status" -eq 1 ]   # precise no-match, never -ne 0 (register: Issue-337)
  # One step per class: this case pins the writer/reader FORMAT agreement, and
  # the step->class map itself is pinned once in tests/step-model.bats rather than
  # re-walked here (each step-model.sh spawn is ~4s on win32).
  [ "$(_step_tier 16 "$d")" = "fable" ]
  [ "$(_step_tier 9 "$d")" = "sonnet" ]
}

@test "#561 AC2: implementation-model: haiku steers 2/9/10/11/14 only" {
  cat >> "$DA_HOME/config.toml" <<'EOF'

[project.volk.step_models]
thinking = "sonnet"
checking = "opus"
EOF
  export GH_STUB_BODY_JSON='"## Workflow flags\nimplementation-model: haiku\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 711
  [ "$status" -eq 0 ]
  local d="$DEVDOC/Issue-711"
  grep -q '^thinking: haiku$' "$d/.devagent-step-models"
  run grep -c '^checking:' "$d/.devagent-step-models"
  [ "$status" -eq 1 ]
  [ "$(_step_tier 9 "$d")" = "haiku" ]
  [ "$(_step_tier 16 "$d")" = "opus" ]
}

@test "#561 AC1+AC2: both keys together write one line per class" {
  export GH_STUB_BODY_JSON='"## Workflow flags\nchecking-model: fable\nimplementation-model: sonnet\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 712
  [ "$status" -eq 0 ]
  local d="$DEVDOC/Issue-712"
  grep -q '^checking: fable$' "$d/.devagent-step-models"
  grep -q '^thinking: sonnet$' "$d/.devagent-step-models"
  [ "$(_step_tier 16 "$d")" = "fable" ]
  [ "$(_step_tier 9 "$d")" = "sonnet" ]
}

@test "#561 AC3: tier: opus-checking pulls with a warning — the koopman-gnn#106 shape" {
  # Pre-#561 this body died pre-path ("unknown tier 'opus-checking'"), blocking
  # the pull of an already-drafted issue. It must now succeed, leave the template
  # on the project default chain, and steer the checking class.
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: opus-checking\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 713
  [ "$status" -eq 0 ]
  [[ "$output" == *"model annotation, not a template tier"* ]]
  [[ "$output" == *"prefer 'checking-model:'"* ]]
  local d="$DEVDOC/Issue-713"
  grep -q '^Template: standard$' "$d/checklist.md"
  grep -q '^checking: opus$' "$d/.devagent-step-models"
  [ "$(_step_tier 16 "$d")" = "opus" ]
}

@test "#561 AC3: fable-checking shims too; bogus-checking still dies as a tier" {
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: fable-checking\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 714
  [ "$status" -eq 0 ]
  grep -q '^checking: fable$' "$DEVDOC/Issue-714/.devagent-step-models"
  # NOT a shim (bogus is not a legal model) => falls through to tier_require_legal
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: bogus-checking\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 715
  [ "$status" -ne 0 ]
  [[ "$output" == *"legal tiers: oneshot standard perf docs-only research"* ]]
  [ ! -f "$DEVDOC/Issue-715/checklist.md" ]
  [ ! -f "$DEVDOC/Issue-715/.devagent-step-models" ]
}

@test "#561 AC9: explicit checking-model beats the tier: shim, with a warning" {
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: opus-checking\nchecking-model: fable\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 716
  [ "$status" -eq 0 ]
  [[ "$output" == *"beats 'tier: opus-checking'"* ]]
  local d="$DEVDOC/Issue-716"
  grep -q '^checking: fable$' "$d/.devagent-step-models"
  [ "$(_step_tier 16 "$d")" = "fable" ]
}

@test "#561 AC8: an illegal model token dies listing the tokens, BEFORE any write" {
  export GH_STUB_BODY_JSON='"## Workflow flags\nchecking-model: bogus\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 717
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown model token 'bogus'"* ]]
  [[ "$output" == *"sonnet opus haiku fable inherit"* ]]
  # fail-closed: neither artifact exists, so a fail-open write is caught even if
  # the rc were wrong
  [ ! -f "$DEVDOC/Issue-717/checklist.md" ]
  [ ! -f "$DEVDOC/Issue-717/.devagent-step-models" ]
  # same for the thinking key
  export GH_STUB_BODY_JSON='"## Workflow flags\nimplementation-model: ../evil\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 718
  [ "$status" -ne 0 ]
  [[ "$output" == *"sonnet opus haiku fable inherit"* ]]
  [ ! -f "$DEVDOC/Issue-718/checklist.md" ]
}

@test "#561: model keys are SCAFFOLD-ONLY — inert on re-pull, existing marker never stomped" {
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 719
  [ "$status" -eq 0 ]
  [ ! -f "$DEVDOC/Issue-719/.devagent-step-models" ]
  # a key added after first scaffold does not retro-write the marker
  export GH_STUB_BODY_JSON='"## Workflow flags\nchecking-model: fable\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 719
  [ "$status" -eq 0 ]
  [ ! -f "$DEVDOC/Issue-719/.devagent-step-models" ]
  # and a hand-authored marker outranks a first-scaffold key: warn, do not stomp
  export GH_STUB_BODY_JSON='"## Workflow flags\nchecking-model: fable\n"'
  mkdir -p "$DEVDOC/Issue-720"
  printf 'haiku' > "$DEVDOC/Issue-720/.devagent-step-models"
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 720
  [ "$status" -eq 0 ]
  [[ "$output" == *"already exists"* ]]
  [ "$(cat "$DEVDOC/Issue-720/.devagent-step-models")" = "haiku" ]
}

@test "#561: a model key quoted in a tracker comment cannot steer" {
  export GH_STUB_COMMENTS_JSON='[{"author": {"login": "bob"}, "createdAt": "2026-05-12T08:14:22Z", "body": "quoting:\n## Workflow flags\nchecking-model: fable"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 721
  [ "$status" -eq 0 ]
  [ ! -f "$DEVDOC/Issue-721/.devagent-step-models" ]
}

# ---- #561: the LABEL channel -----------------------------------------------
#
# Source is the backend-rendered `- Labels:` HEADER line of the issue.md pull.sh
# just wrote (operator answer A1). Driven through the Task-0 GH_STUB_LABELS_JSON
# knob, so these exercise the same path a real forge payload would.

@test "#561 AC4: tier:impl-opus + tier:check-fable with NO flags block (factorAI#85)" {
  # The concrete miss this channel closes: factorAI#85 carried tier:check-fable
  # and ran every checking step at opus, the config floor, because nothing
  # consumed labels.
  cat >> "$DA_HOME/config.toml" <<'EOF'

[project.volk.step_models]
thinking = "sonnet"
checking = "opus"
EOF
  export GH_STUB_LABELS_JSON='[{"name":"tier:impl-opus"},{"name":"tier:check-fable"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 730
  [ "$status" -eq 0 ]
  local d="$DEVDOC/Issue-730"
  grep -q '^checking: fable$' "$d/.devagent-step-models"
  grep -q '^thinking: opus$' "$d/.devagent-step-models"
  [ "$(_step_tier 16 "$d")" = "fable" ]
  [ "$(_step_tier 9 "$d")" = "opus" ]
}

@test "#561 AC5: label tier:opus-checking with no flags block (koopman-gnn shape)" {
  export GH_STUB_LABELS_JSON='[{"name":"tier:opus-checking"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 731
  [ "$status" -eq 0 ]
  local d="$DEVDOC/Issue-731"
  grep -q '^checking: opus$' "$d/.devagent-step-models"
  [ "$(_step_tier 16 "$d")" = "opus" ]
}

@test "#561 AC6: a body source beats a conflicting label, with a warning" {
  export GH_STUB_LABELS_JSON='[{"name":"tier:check-opus"}]'
  export GH_STUB_BODY_JSON='"## Workflow flags\nchecking-model: fable\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 732
  [ "$status" -eq 0 ]
  [[ "$output" == *"beats label 'tier:check-opus'"* ]]
  grep -q '^checking: fable$' "$DEVDOC/Issue-732/.devagent-step-models"
  # the body tier: shim outranks a label too
  export GH_STUB_LABELS_JSON='[{"name":"tier:check-fable"}]'
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: opus-checking\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 733
  [ "$status" -eq 0 ]
  [[ "$output" == *"beats label 'tier:check-fable'"* ]]
  grep -q '^checking: opus$' "$DEVDOC/Issue-733/.devagent-step-models"
}

@test "#561 AC7: two same-class labels naming DIFFERENT models die naming both" {
  export GH_STUB_LABELS_JSON='[{"name":"tier:check-fable"},{"name":"tier:opus-checking"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 734
  [ "$status" -ne 0 ]
  [[ "$output" == *"tier:check-fable"* ]]
  [[ "$output" == *"tier:opus-checking"* ]]
  [ ! -f "$DEVDOC/Issue-734/checklist.md" ]
  [ ! -f "$DEVDOC/Issue-734/.devagent-step-models" ]
}

@test "#561 AC7: a same-class label conflict dies EVEN WHEN a body key would win" {
  # Operator answer A2: labels are validated unconditionally, BEFORE precedence.
  # A same-class pair is ambiguous authored intent ON THE FORGE — a fact about the
  # issue regardless of the body — and letting a body key mask it would surface
  # the failure later on some other issue with no body key (the fail-open shape
  # of register Issue-558).
  # NB the two labels must name DIFFERENT models to be a conflict at all:
  # tier:check-opus and tier:opus-checking both resolve to opus.
  export GH_STUB_LABELS_JSON='[{"name":"tier:check-opus"},{"name":"tier:fable-checking"}]'
  export GH_STUB_BODY_JSON='"## Workflow flags\nchecking-model: haiku\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 735
  [ "$status" -ne 0 ]
  [ ! -f "$DEVDOC/Issue-735/.devagent-step-models" ]
  [ ! -f "$DEVDOC/Issue-735/checklist.md" ]
}

@test "#561 AC7: a recognized-shape label with an illegal model token dies pre-write" {
  export GH_STUB_LABELS_JSON='[{"name":"tier:check-bogus"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 736
  [ "$status" -ne 0 ]
  [[ "$output" == *"sonnet opus haiku fable inherit"* ]]
  [[ "$output" == *"tier:check-bogus"* ]]
  [ ! -f "$DEVDOC/Issue-736/checklist.md" ]
  [ ! -f "$DEVDOC/Issue-736/.devagent-step-models" ]
}

@test "#561 AC7: unrecognized tier:* labels warn and are ignored — they never die" {
  # The label namespace is shared forge metadata anyone may write, and template
  # selection stays body-only. A die here would also halt an --auto chain on
  # someone else's label hygiene (register: Issue-242).
  export GH_STUB_LABELS_JSON='[{"name":"tier:standard"},{"name":"tier:frobnicate"},{"name":"bug"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 737
  [ "$status" -eq 0 ]
  [[ "$output" == *"tier:standard"* ]]
  [[ "$output" == *"tier:frobnicate"* ]]
  # an ordinary label is the common case and must stay SILENT
  [[ "$output" != *"'bug'"* ]]
  # a template tier name used as a LABEL does not select a template
  grep -q '^Template: standard$' "$DEVDOC/Issue-737/checklist.md"
  [ ! -f "$DEVDOC/Issue-737/.devagent-step-models" ]
}

@test "#561: two same-class labels naming the SAME model are idempotent, not a conflict" {
  export GH_STUB_LABELS_JSON='[{"name":"tier:check-fable"},{"name":"tier:check-fable"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 738
  [ "$status" -eq 0 ]
  grep -q '^checking: fable$' "$DEVDOC/Issue-738/.devagent-step-models"
  # exactly one line for the class
  run grep -c '^checking:' "$DEVDOC/Issue-738/.devagent-step-models"
  [ "$output" = "1" ]
}

@test "#561: later forge label edits do NOT retro-edit the marker" {
  export GH_STUB_LABELS_JSON='[{"name":"tier:check-fable"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 739
  [ "$status" -eq 0 ]
  grep -q '^checking: fable$' "$DEVDOC/Issue-739/.devagent-step-models"
  export GH_STUB_LABELS_JSON='[{"name":"tier:check-haiku"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 739
  [ "$status" -eq 0 ]
  grep -q '^checking: fable$' "$DEVDOC/Issue-739/.devagent-step-models"
  run grep -c 'haiku' "$DEVDOC/Issue-739/.devagent-step-models"
  [ "$status" -eq 1 ]
}

@test "#561 A1: a - Labels: line in the BODY or a COMMENT cannot steer (header-only)" {
  # The label-channel twin of the #537 flags-block-in-a-comment case at
  # tests/pull.bats:353-359, and the reason issue_labels is header-scoped rather
  # than a file grep. Each case pairs the negative with a live channel: the stub's
  # real header labels are non-tier:*, so a marker appearing at all means the
  # body/comment line leaked through.
  export GH_STUB_BODY_JSON='"Intro.\n\n- Labels: tier:check-opus\n\n## Motivation\nStuff."'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 740
  [ "$status" -eq 0 ]
  [ ! -f "$DEVDOC/Issue-740/.devagent-step-models" ]
  unset GH_STUB_BODY_JSON
  export GH_STUB_COMMENTS_JSON='[{"author": {"login": "bob"}, "createdAt": "2026-05-12T08:14:22Z", "body": "- Labels: tier:check-haiku"}]'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 741
  [ "$status" -eq 0 ]
  [ ! -f "$DEVDOC/Issue-741/.devagent-step-models" ]
}

# ---- #561 AC12: backwards compatibility, in-suite regression net ------------
#
# The EVIDENCE for AC12 is the two-checkout capture-diff recorded in the issue's
# analysis/<date>-byte-identical.txt (plan Task 9b) — a hermetic bats run sits at
# ONE checkout and cannot compare against the merge base. These cases are the
# regression net that keeps the pinned behavior from drifting afterwards.

@test "#561 AC12: no model keys and no steering labels writes NO marker at all" {
  cat >> "$DA_HOME/config.toml" <<'EOF'

[project.volk.step_models]
thinking = "sonnet"
checking = "opus"
default  = "haiku"
EOF
  # the stub's DEFAULT labels (bug, performance) are deliberately non-tier:*
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 750
  [ "$status" -eq 0 ]
  local d="$DEVDOC/Issue-750"
  [ ! -f "$d/.devagent-step-models" ]
  grep -q '^Template: standard$' "$d/checklist.md"
  # every class resolves the config chain, exactly as before #561
  [ "$(_step_tier 16 "$d")" = "opus" ]
  [ "$(_step_tier 9 "$d")"  = "sonnet" ]
  [ "$(_step_tier 12 "$d")" = "haiku" ]
  # and pull emitted no steering warning at all
  [[ "$output" != *"steering label"* ]]
  [[ "$output" != *"model annotation"* ]]
}

@test "#561 AC12: a LEGACY bare-token marker keeps its exact shipped behavior" {
  cat >> "$DA_HOME/config.toml" <<'EOF'

[project.volk.step_models]
thinking = "sonnet"
checking = "opus"
default  = "haiku"
EOF
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 751
  [ "$status" -eq 0 ]
  local d="$DEVDOC/Issue-751"
  # hand-dropped legacy marker, the #291 flow
  printf 'fable' > "$d/.devagent-step-models"
  # checking class takes the token; nothing else sees it
  [ "$(_step_tier 16 "$d")" = "fable" ]
  [ "$(_step_tier 9 "$d")" = "sonnet" ]
  [ "$(_step_tier 12 "$d")" = "haiku" ]
  # reserved token still rc 2, still checking-only
  printf 'inherit' > "$d/.devagent-step-models"
  run "$PLUGIN_ROOT/scripts/step-model.sh" volk 16 "$d"
  [ "$status" -eq 2 ]
  run "$PLUGIN_ROOT/scripts/step-model.sh" volk 9 "$d"
  [ "$status" -eq 0 ]
  [ "$output" = "sonnet" ]
}

# ---- #553: an empty flags heading must not leave the block open ----
@test "pull: an empty flags heading plus prose cannot make a prose line die as a model token (#553)" {
  # The die-class shape, and the strongest born-red in the #553 set: at the parent
  # commit pull.sh DIES here (rc != 0), because the prose line parses as a real
  # checking-model value and model_token_require_legal rejects it. The residual is
  # therefore a hard pull failure, not merely a spurious warning.
  export GH_STUB_BODY_JSON='"## Workflow flags\n\nprose about the flags block\nchecking-model: whatever-we-wrote-in-prose\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 760
  [ "$status" -eq 0 ]
  [[ "$output" != *"unknown model token"* ]]
  [ -f "$DEVDOC/Issue-760/checklist.md" ]
  [ ! -f "$DEVDOC/Issue-760/.devagent-step-models" ]
}

@test "#885 pull marks its row by name on a checklist whose row number differs" {
  mkdir -p "$DEVDOC/templates"
  printf '# OVERRIDE #885\n- [ ]  1. pull\n- [ ]  2. draft\n- [ ] 24. cleanup\n\n## Log\n' \
    > "$DEVDOC/templates/checklist-standard.md"
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 7
  [ "$status" -eq 0 ]
  [[ "$output" != *"refusing to mark"* ]]
  grep -qE '^- \[x\]  1\. pull' "$DEVDOC/Issue-7/checklist.md"
  grep -qE '^- \[ \]  2\. draft' "$DEVDOC/Issue-7/checklist.md"
}

@test "pull with tier: starter in Workflow flags scaffolds checklist-starter (#989)" {
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: starter\n\nDo it."'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 789
  [ "$status" -eq 0 ]
  f="$DEVDOC/Issue-789/checklist.md"
  grep -q '^Template: starter$' "$f"
  [ "$(grep -cE '^- \[.\] +[0-9]+\.' "$f")" -eq 13 ]
  grep -qE '^- \[x\] +0\. pull' "$f"
  grep -qE '^- \[ \]  9\. implement' "$f"
  grep -qE '^- \[-\] 19\. mergetoall' "$f"
}

@test "pull with tier: starter flips mergetoall when all_prs_branch is set (#989 AC2)" {
  cat > "$DA_HOME/config.toml" <<CFG
[project.volk]
source_dir = "$BATS_TEST_TMPDIR/volk"
devdoc_dir = "$DEVDOC"
all_prs_branch = "dev/all-prs"

[project.volk.issue_source]
backend = "github"
repo = "gnuradio/volk"
dir_prefix = "Issue-"
CFG
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: starter\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 790
  [ "$status" -eq 0 ]
  grep -q '^Template: starter$' "$DEVDOC/Issue-790/checklist.md"
  grep -qE '^- \[ \] 19\. mergetoall' "$DEVDOC/Issue-790/checklist.md"
}

@test "an unknown tier's legal list ends in starter (#989 AC3)" {
  export GH_STUB_BODY_JSON='"## Workflow flags\ntier: bogus\n"'
  run "$PLUGIN_ROOT/scripts/pull.sh" volk origin 791
  [ "$status" -ne 0 ]
  grep -qE 'legal tiers: oneshot standard perf docs-only research starter$' <<<"$output"
  [ ! -f "$DEVDOC/Issue-791/checklist.md" ]
}

@test "pull-forms table: pull.sh accepts and rejects every row (#1099)" {
  local table="$PLUGIN_ROOT/tests/fixtures/pull-forms.tsv"
  local rows=0 args outcome n st out id repo
  local -a argv
  while IFS=$'\t' read -r args outcome; do
    [[ -z "$args" || "$args" == \#* ]] && continue
    rows=$((rows + 1))
    # Per-row reset: an earlier row's dir or state never satisfies a later row.
    rm -rf "$DEVDOC"/Issue-*
    rm -f "$DA_HOME/state/volk.toml"
    read -ra argv <<<"$args"
    st=0
    out="$("$PLUGIN_ROOT/scripts/pull.sh" "${argv[@]}" 2>/dev/null)" || st=$?
    n="${outcome#* }"
    case "$outcome" in
      "default "*|"origin "*) id="Issue-$n" repo="gnuradio/volk" ;;
      "fork "*)               id="Issue-Fork-$n" repo="mtibbits/volk" ;;
      reject)
        [ "$st" -eq 1 ] || { echo "row: $args (status $st)" >&2; return 1; }
        [ -z "$out" ] || { echo "row: $args (stdout '$out')" >&2; return 1; }
        [ -z "$(find "$DEVDOC" -maxdepth 1 -name 'Issue-*')" ] || { echo "row: $args" >&2; return 1; }
        continue
        ;;
      *)
        echo "row: $args — unknown outcome '$outcome'" >&2
        return 1
        ;;
    esac
    # Every accepted row prints exactly its "pulled <id>" stdout line.
    [ "$st" -eq 0 ] || { echo "row: $args (status $st)" >&2; return 1; }
    [ "$out" = "pulled $id" ] || { echo "row: $args (stdout '$out')" >&2; return 1; }
    [ -d "$DEVDOC/$id" ] || { echo "row: $args" >&2; return 1; }
    grep -q "$repo#$n" "$DEVDOC/$id/issue.md" || { echo "row: $args" >&2; return 1; }
  done < "$table"
  [ "$rows" -eq 21 ]
}

@test "a failed pull prints nothing on stdout (#1099)" {
  run --separate-stderr "$PLUGIN_ROOT/scripts/pull.sh" volk 42 --auto
  [ "$status" -eq 1 ]
  [ "$output" = "" ]
}

@test "cost-report keys a flagless pull from pull.sh's real output (#891)" {
  _volk_cfg 'default_issue_source = "fork"' 1 1
  run "$PLUGIN_ROOT/scripts/pull.sh" volk 42
  [ "$status" -eq 0 ]
  local dir="$BATS_TEST_TMPDIR/transcripts"
  mkdir -p "$dir"
  export PULL_CMD="bash \"$PLUGIN_ROOT/scripts/pull.sh\" volk 42" PULL_OUT="$output"
  run python3 - "$dir/s.jsonl" <<'PY'
import json, os, sys
usage = {"input_tokens": 1}
recs = [
    {"type": "user", "message": {"content": "<command-name>/devagent:pull</command-name>\n<command-args>volk 42</command-args>"}},
    {"type": "assistant", "message": {"id": "m1", "usage": usage, "content": [
        {"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": os.environ["PULL_CMD"]}}]}},
    {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1", "content": os.environ["PULL_OUT"]}]}},
    {"type": "assistant", "message": {"id": "m2", "usage": usage, "content": []}},
]
with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.writelines(json.dumps(r) + "\n" for r in recs)
PY
  [ "$status" -eq 0 ]
  run python3 "$PLUGIN_ROOT/scripts/lib/cost-report.py" --transcripts "$dir" --issue Issue-Fork-42 --summary
  [ "$status" -eq 0 ]
  [[ "$output" == "volk/Issue-Fork-42: "*" 2 calls,"* ]]
}

@test "docs show only the new pull form (#1099)" {
  # No tracked doc, script or template spells the positional origin|fork form
  # (register Issue-461/583). The guard and its positive control read one regex.
  local re='(/devagent:pull|pull\.sh"?) +[^ ]+ +<?(origin|fork)\b'
  run git -C "$PLUGIN_ROOT" grep -nE "$re" -- '*.md' 'scripts/*' 'templates/*' ':!docs/plans/**' ':!CHANGELOG.md' ':!changelog.d/**'
  [ "$status" -eq 1 ]
  run bash -c 'printf "%s\n" "/devagent:pull myproj origin 42" | grep -cE "$1"' _ "$re"
  [ "$output" = "1" ]
}

@test "file.md documents default_issue_source as its default target (#1099)" {
  grep -qF 'default_issue_source' "$PLUGIN_ROOT/commands/file.md"
  run grep -F '(default: `origin`)' "$PLUGIN_ROOT/commands/file.md"
  [ "$status" -eq 1 ]
}
