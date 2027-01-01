#!/usr/bin/env bats
# #572 AC2/AC3/AC6: the two-project regression fixture. Pointer on projB,
# work (cwd) in projA (testproj), DEVAGENT_ACTIVE_* unset.
#
# Leg 1 (AC2 non-degeneracy): every PROTECTED site completes bare against a
#   POPULATED B at HEAD — run with DEVAGENT_SCOPE_GUARD_OVERRIDE=1, which leg 5
#   proves equivalent to the pre-#572 behavior against a real baseline
#   extraction. A site that cannot reach rc 0 is a fixture bug.
# Leg 2 (AC2/AC6): the same bare invocations REFUSE with a message naming both
#   projects, both issues, the source, and the SCOPE MISMATCH tag. Exit status
#   alone is inadmissible (both observed misfires exited nonzero at HEAD).
# Leg 3 (AC3): B's devdoc is byte-unchanged by the refusing runs, measured via
#   git-tracked pathspecs — and the check itself is mutation-tested.
# Leg 4 (AC6): an EXEMPT site (wbs-show.sh) is demonstrably unaffected.
# Leg 5 (AC6/Q3): guard ON fires; the env opt-out restores baseline-captured
#   behavior on wbs-update.sh — the observed-misfire site — and does not leak.
#
# #664 legs (AC3: the batched read and the source_dir hand-forward change no
# verdict and no tree), over EVERY script docs/resolver-scope-triage.md lists as
# PROTECTED — a set-equality test pins _protected_cmds to the doc's rows:
#   leg M  = leg 2 (projA's tree, pointer on B): every site refuses on scope.
#   leg U  ($PWD under no source_dir): every site warns naming projB and pointer,
#          none refuses, and every effect lands in B as in leg 1.
#   leg F  (B's own tree): every site passes silently, its effects land in B, and
#          each run reads projB's source_dir per key at most once (every later
#          in-process read is the hand-forward or #1199's config-dump memo) and
#          dumps config.toml at most twice (a prime lost inside $( … ) is retaken
#          once).
#          A second pass refuses every config dump, so no run memo is stored,
#          and requires exactly ONE per-key read (the #664 hand-forward, end
#          to end).
#   Each leg is one pass: its token checks run over the outputs _run_at recorded.
#
# #658 legs (a linked worktree counts as its project's tree), over the same set,
# from real worktrees at paths no naming convention covers:
#   leg W  ($PWD in projA's worktree, pointer on B): every site refuses on scope.
#   leg X  ($PWD in projB's worktree): every site passes silently, and its effects
#          land in B as in leg 1.

load 'helpers/common'
. "$BATS_TEST_DIRNAME/lib/python3-spawn-log.bash"

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
BASELINE_SHA="86efe8c"   # pre-#572 master; leg 5 skips its diff half if absent

setup() {
  devagent_test_setup    # projA = testproj; $SOURCE_DIR is its git repo
  RUN_CMDS=() RUN_OUTS=() RUN_READS=()   # _run_at's per-test record

  # projB core (pointer on B, env pins unset) + a second commit so the
  # baseline..HEAD diff is exactly one file (mr.md's `files: 1 changed`)
  devagent_fixture_projB 1
  mkdir -p "$ISSUE_B/analysis" "$ISSUE_B/revisions/r1"
  ( cd "$SRC_B" && echo two > f.txt && git add f.txt && git commit -q -m c2 )
  B_BASE="$(git -C "$SRC_B" rev-parse HEAD~1)"
  B_HEAD="$(git -C "$SRC_B" rev-parse HEAD)"

  # B's devdoc is its own git repo (statusreport commits into it; leg 3
  # measures it via tracked pathspecs)
  ( cd "$DOC_B" && git init -q \
    && git config user.email b@example.com && git config user.name B )

  # Issue-9 artifacts
  echo "# projB#9 — fixture issue" > "$ISSUE_B/issue.md"
  cat > "$ISSUE_B/checklist.md" <<'EOF'
- [x]  0. pull
- [x]  2. draft
- [ ]  4. scope
- [ ]  9. implement
- [ ] 23. cleanup

## Log
EOF
  cat > "$ISSUE_B/mr.md" <<EOF
# fixture MR

## Evidence

suite: none @ $B_HEAD
files: 1 changed
EOF
  cat > "$ISSUE_B/revisions/r1/comments.md" <<'EOF'
# projB!9 — Comments

## Comments (1)

### @alice · 2026-08-01

fixture comment
EOF

  ( cd "$DOC_B" && git add -A && git commit -q -m fixture )

  # projB config extras: every opt-in consumer ON so bare completions are
  # observable. The bare keys continue the helper's still-open [project.projB]
  # table (nothing writes the config between the helper and this append).
  cat >> "$HOME/.claude/devagent/config.toml" <<EOF
commit_autostage = true
born_red         = true

[project.projB.permissions]
transition_issue = true
commit_devdoc    = true

[project.projB.issue_source]
backend    = "github"
repo       = "acme/projB"
dir_prefix = "Issue-"
EOF

  cat > "$HOME/.claude/devagent/state/projB.toml" <<EOF
active_issue = "Issue-9"
issue_dir    = "$ISSUE_B"
baseline_sha = "$B_BASE"
branch       = "main"
revision     = 1
mr_url       = "https://example.test/projB/mr/9"
EOF

  # (pointer + env-pin hygiene already done by devagent_fixture_projB)

  # stub issue backend (transition-draft-start) + code backend (comments),
  # both logging argv to the shared $DEVAGENT_STUB_LOG from devagent_test_setup
  STUB_BACKENDS="$DEVAGENT_TMP/stub-issue"
  mkdir -p "$STUB_BACKENDS"
  cat > "$STUB_BACKENDS/github.sh" <<EOF
#!/usr/bin/env bash
printf 'issue/github %s\n' "\$*" >> "$DEVAGENT_STUB_LOG"
# #703: no state-list, so wbs update falls back to local checklists
[ "\$1" = state-list ] && exit 78
exit 0
EOF
  chmod +x "$STUB_BACKENDS/github.sh"
  CODE_STUB="$DEVAGENT_TMP/code-stub.sh"
  cat > "$CODE_STUB" <<EOF
#!/usr/bin/env bash
printf 'code %s\n' "\$*" >> "$DEVAGENT_STUB_LOG"
printf '### @bob · 2026-08-02\n\nstub comment\n'
EOF
  chmod +x "$CODE_STUB"
  export STUB_BACKENDS CODE_STUB
}
teardown() { devagent_test_teardown; }

# _run_at <cwd> <mode> <cmd…> — run a script bare from <cwd>; mode = override|guarded.
# PYTHONUTF8=1 pins the embedded-python stdout encoding: a locale-empty Git
# Bash shell otherwise inherits cp1252 and statusreport's '→' dies mid-write
# (register Issue-559 — pin the harness locale; WSL provides UTF-8 natively)
# Every run is recorded (RUN_CMDS / RUN_OUTS), so a leg checks its tokens on the
# outputs of the runs it already made and no site runs twice (#664). With
# SPAWN_LOG set, the python3 spawn log (SPAWN_BIN) is first on PATH and RUN_READS
# records that run's projB source_dir reads as "<gets> <dumps>": the count of
# `get … project.projB.source_dir` spawns, then of `dump …/config.toml` spawns
# (#1199: config_prime_all's dump answers the run's later config reads, source_dir
# included; a prime taken inside $( … ) is lost and taken again, so a run may dump
# more than once).
_run_at() {
  local cwd="$1" mode="$2"; shift 2
  local ov="" pathpre=""
  [ "$mode" = override ] && ov="DEVAGENT_SCOPE_GUARD_OVERRIDE=1"
  if [ -n "${SPAWN_LOG:-}" ]; then
    : > "$SPAWN_LOG"
    pathpre="PATH='$SPAWN_BIN':\"\$PATH\""
  fi
  run bash -c "cd '$cwd' && env $ov $pathpre \
    PYTHONUTF8=1 \
    DEVAGENT_ISSUE_BACKEND_DIR='$STUB_BACKENDS' \
    DEVAGENT_CODE_BACKEND_CMD='$CODE_STUB' \
    bash $*"
  RUN_CMDS+=("$*"); RUN_OUTS+=("$output")
  if [ -n "${SPAWN_LOG:-}" ]; then
    RUN_READS+=("$(awk -F'\t' '$1 == "py" && $3 == "get" && $5 == "project.projB.source_dir" {g++} $1 == "py" && $3 == "dump" && $4 ~ /config\.toml$/ {d++} END {print g + 0, d + 0}' "$SPAWN_LOG")")
  fi
}
# run a script bare from projA's tree; $1 = mode (override|guarded), rest = cmd
_from_a() { _run_at "$SOURCE_DIR" "$@"; }

# _complete_all <cwd> <mode> — the 17 PROTECTED sites before _newcomers, run from <cwd>, each
# asserting the effect it has on B (the same trees and files whatever the cwd).
_complete_all() {
  local cwd="$1" mode="$2"
  # 1. checklist-init — scaffolds a checklist via B's template registry
  mkdir -p "$DOC_B/Issue-9x"
  _run_at "$cwd" "$mode" "'$REPO/scripts/checklist-init.sh' '$DOC_B/Issue-9x'"
  [ "$status" -eq 0 ]; [ -f "$DOC_B/Issue-9x/checklist.md" ]
  # 2. wbs-init — creates B's WBS.md
  _run_at "$cwd" "$mode" "'$REPO/scripts/wbs-init.sh'"
  [ "$status" -eq 0 ]; [ -f "$DOC_B/WBS.md" ]
  # 3. wbs-update — reconciles Issue-9 into B's WBS (the observed misfire)
  _run_at "$cwd" "$mode" "'$REPO/scripts/wbs-update.sh'"
  [ "$status" -eq 0 ]
  run grep -c 'Issue-9' "$DOC_B/WBS.md"; [ "$output" -ge 1 ]
  # 3b. wbs-order (#803) — orders B's WBS (already in order: nothing to move)
  _run_at "$cwd" "$mode" "'$REPO/scripts/wbs-order.sh'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"wbs order: already in order"* ]]
  # 3c. wbs-exclude (#761) — adds an exclusion line to B's WBS
  _run_at "$cwd" "$mode" "'$REPO/scripts/wbs-exclude.sh' Issue-12"
  [ "$status" -eq 0 ] || { echo "wbs-exclude.sh failed rc=$status: $output"; false; }
  run grep -cxF '<!-- wbs-exclude: Issue-12 -->' "$DOC_B/WBS.md"; [ "$output" -eq 1 ]
  # 3d. wbs-estimate (#754) — copies Issue-9's confirmed estimate onto B's leaf
  printf '# p\n\n### Size estimate\n\n- Estimate (confirmed): {est: 4-6h, tok: 1M}\n' > "$ISSUE_B/imPlan.md"
  _run_at "$cwd" "$mode" "'$REPO/scripts/wbs-estimate.sh' confirm"
  [ "$status" -eq 0 ] || { echo "wbs-estimate.sh failed rc=$status: $output"; false; }
  run grep -c 'issue: Issue-9, est: 4-6h, .*est_src: confirmed' "$DOC_B/WBS.md"; [ "$output" -eq 1 ]
  # 4. born-red — B has no new tests: writes the NO-NEW-TESTS artifact
  _run_at "$cwd" "$mode" "'$REPO/scripts/born-red.sh'"
  [ "$status" -eq 0 ]
  run bash -c "ls '$ISSUE_B/analysis/'*-born-red.txt"; [ "$status" -eq 0 ]
  # 5. record-scope — writes B's autostage manifest
  _run_at "$cwd" "$mode" "'$REPO/scripts/record-scope.sh'"
  [ "$status" -eq 0 ]; [ -f "$ISSUE_B/.devagent-scope" ]
  # 6. rederive — writes B's rederive artifact
  _run_at "$cwd" "$mode" "'$REPO/scripts/rederive.sh'"
  [ "$status" -eq 0 ]
  run bash -c "ls '$ISSUE_B/analysis/'*-rederive.txt"; [ "$status" -eq 0 ]
  # 7. run-suite — pinned to Issue-9 (#659: an unpinned bare issue refuses); the PROJECT stays bare, which is what this leg exercises
  DEVAGENT_ACTIVE_ISSUE=Issue-9 _run_at "$cwd" "$mode" "'$REPO/scripts/run-suite.sh'"
  [ "$status" -eq 0 ]
  run bash -c "ls '$ISSUE_B/analysis/'*-suite-count.txt"; [ "$status" -eq 0 ]
  # 8. preship-evidence — PASS about B's mr.md (consumes step 7's artifact)
  _run_at "$cwd" "$mode" "'$REPO/scripts/preship-evidence.sh'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"preship-evidence: PASS"* ]]
  # 9. next — reports B's next actionable (skill-backed) step
  _run_at "$cwd" "$mode" "'$REPO/scripts/next.sh'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"/devagent:scope"* ]]
  # 10. transition-draft-start — fires B's transition on the stub tracker
  _run_at "$cwd" "$mode" "'$REPO/scripts/transition-draft-start.sh'"
  [ "$status" -eq 0 ]
  devagent_assert_logged "issue/github transition acme/projB 9 on_draft_start"
  # 11. depends — records into B's dependency graph
  _run_at "$cwd" "$mode" "'$REPO/scripts/depends.sh' Issue-9 on Issue-8"
  [ "$status" -eq 0 ]
  # 12. comments — fetches via the stub code backend into B's revisions/
  _run_at "$cwd" "$mode" "'$REPO/scripts/comments.sh'"
  [ "$status" -eq 0 ] || { echo "comments.sh failed rc=$status: $output"; false; }
  run grep -c 'stub comment' "$ISSUE_B/revisions/r1/comments.md"
  [ "$output" -ge 1 ]
  # 13. revise — appends Revision 2 to B's checklist
  _run_at "$cwd" "$mode" "'$REPO/scripts/revise.sh'"
  [ "$status" -eq 0 ] || { echo "revise.sh failed rc=$status: $output"; false; }
  run grep -c '^## Revision 2' "$ISSUE_B/checklist.md"; [ "$output" -eq 1 ]
  # 14. statusreport — writes and commits B's status report
  _run_at "$cwd" "$mode" "'$REPO/scripts/statusreport.sh'"
  [ "$status" -eq 0 ] || { echo "statusreport.sh failed rc=$status: $output"; false; }
  run bash -c "ls '$DOC_B/StatusReports/'*.md"; [ "$status" -eq 0 ]
}

# _newcomers <cwd> <mode> — the four PROTECTED scripts leg 1 predates (#664),
# each asserting the tree it acts on, or its verdict alone where it reads none.
# Run after _complete_all: evidence-stamp consumes run-suite's artifact.
_newcomers() {
  local cwd="$1" mode="$2"
  # claims-check (#1122) compares mr.md's `files: 1 changed` with git diff
  # <B_BASE>..HEAD in the tree it resolved — a commit only B's repo has — so a
  # checked files-count with nothing mismatched means it measured B's tree. The
  # claim sits above ## Evidence: claims-check reads nothing inside that block.
  sed -i 's/^# fixture MR$/# fixture MR\n\n- 1 file changed/' "$ISSUE_B/mr.md"
  _run_at "$cwd" "$mode" "'$REPO/scripts/claims-check.sh' '' Issue-9"
  [ "$status" -eq 0 ] || { echo "claims-check.sh failed rc=$status: $output"; false; }
  [[ "$output" == *"files-count 1"* ]] || { echo "claims-check.sh checked no files-count: $output"; false; }
  [[ "$output" == *"; 0 mismatched;"* ]] || { echo "claims-check.sh mismatched: $output"; false; }
  # evidence-stamp (#894) rewrites the Evidence block of B's mr.md from B's newest
  # suite-count artifact (run-suite's) and git in B's tree
  _run_at "$cwd" "$mode" "'$REPO/scripts/evidence-stamp.sh' '' Issue-9"
  [ "$status" -eq 0 ] || { echo "evidence-stamp.sh failed rc=$status: $output"; false; }
  grep -q '^platform: ' "$ISSUE_B/mr.md"
  grep -q "^suite: .* @ $B_HEAD\$" "$ISSUE_B/mr.md"
  # quarantine-check (#714): verdict only. It reads no source_dir and no tree —
  # `grep -n` shows active_guard_scope is its last statement (quarantine-check.sh:49)
  _run_at "$cwd" "$mode" "'$REPO/scripts/quarantine-check.sh'"
  [ "$status" -eq 0 ] || { echo "quarantine-check.sh failed rc=$status: $output"; false; }
  # efficiency (#1168): B has no issue closed in the last 30 days, so it names projB, writes
  # no review and runs no cost-report (nothing to scan)
  _run_at "$cwd" "$mode" "'$REPO/scripts/efficiency.sh'"
  [ "$status" -eq 0 ] || { echo "efficiency.sh failed rc=$status: $output"; false; }
  [[ "$output" == *"efficiency: projB: no review written"* ]] || { echo "efficiency.sh: $output"; false; }
  [ ! -e "$DOC_B/EfficiencyReviews" ]
}

# _protected_cmds — one invocation per PROTECTED script the triage doc lists:
# leg 1's 17 forms (`depends.sh Issue-9 on Issue-8`, not `list`), then the four
# newer scripts. Pinned to the doc's rows by the set-equality test below.
_protected_cmds() {
  printf '%s\n' \
    "'$REPO/scripts/checklist-init.sh' '$DOC_B/Issue-9x'" \
    "'$REPO/scripts/wbs-init.sh'" \
    "'$REPO/scripts/wbs-update.sh'" \
    "'$REPO/scripts/wbs-order.sh'" \
    "'$REPO/scripts/wbs-exclude.sh' Issue-12" \
    "'$REPO/scripts/wbs-estimate.sh' confirm" \
    "'$REPO/scripts/born-red.sh'" \
    "'$REPO/scripts/record-scope.sh'" \
    "'$REPO/scripts/rederive.sh'" \
    "'$REPO/scripts/run-suite.sh'" \
    "'$REPO/scripts/preship-evidence.sh'" \
    "'$REPO/scripts/next.sh'" \
    "'$REPO/scripts/transition-draft-start.sh'" \
    "'$REPO/scripts/depends.sh' Issue-9 on Issue-8" \
    "'$REPO/scripts/comments.sh'" \
    "'$REPO/scripts/revise.sh'" \
    "'$REPO/scripts/statusreport.sh'" \
    "'$REPO/scripts/claims-check.sh' '' Issue-9" \
    "'$REPO/scripts/evidence-stamp.sh' '' Issue-9" \
    "'$REPO/scripts/quarantine-check.sh'" \
    "'$REPO/scripts/efficiency.sh'"
}
# _cmd_script <cmd> — the script basename an invocation runs
_cmd_script() { printf '%s\n' "$1" | sed -n "s|^'[^']*/scripts/\([a-z0-9-]*\.sh\)'.*|\1|p"; }
# _doc_protected — the doc's PROTECTED rows (the _rows sed of
# tests/resolver-scope-triage.bats, filtered on the class column)
_doc_protected() {
  sed -n 's/^| *`\([a-z0-9-]*\.sh\)` *| *PROTECTED *|.*/\1/p' "$REPO/docs/resolver-scope-triage.md" | sort
}

@test "#664: _protected_cmds covers exactly the triage doc's PROTECTED rows" {
  local doc cmds cmd
  doc="$(_doc_protected)"
  [ "$(printf '%s\n' "$doc" | grep -c .)" -gt 0 ]
  cmds="$(_protected_cmds | while IFS= read -r cmd; do _cmd_script "$cmd"; done | sort)"
  [ "$(printf '%s\n' "$cmds" | grep -c .)" -eq "$(_protected_cmds | grep -c .)" ]
  diff <(printf '%s\n' "$doc") <(printf '%s\n' "$cmds")
}

@test "#572 AC2 leg 1: every PROTECTED site completes bare against populated B at HEAD (override)" {
  _complete_all "$SOURCE_DIR" override
  _newcomers "$SOURCE_DIR" override
  _runs_cover_doc
}

@test "#572 AC2 leg 2: every PROTECTED site refuses bare, naming both projects, both issues, and the source (#664 leg M)" {
  local checked=0 cmd
  mkdir -p "$DOC_B/Issue-9x"
  while IFS= read -r cmd; do
    # #659: pin run-suite's ISSUE so only the SCOPE guard can stop it. Unpinned, the
    # issue refusal alone would keep B unchanged even with no scope guard (leg 3 vacuous).
    case "$cmd" in
      *run-suite.sh*) DEVAGENT_ACTIVE_ISSUE=Issue-9 _from_a guarded "$cmd" ;;
      *)              _from_a guarded "$cmd" ;;
    esac
    [ "$status" -ne 0 ]
    [[ "$output" == *"SCOPE MISMATCH"* ]]
    [[ "$output" == *"projB"*    ]]
    [[ "$output" == *"Issue-9"*  ]]
    [[ "$output" == *"$TEST_PROJECT"* ]]
    [[ "$output" == *"Issue-1"*  ]]
    [[ "$output" == *"pointer"*  ]]
    checked=$((checked + 1))
  done < <(_protected_cmds)
  # floor: every PROTECTED row of the doc was exercised (register: Issue-151)
  [ "$checked" -eq "$(_doc_protected | grep -c .)" ]
  # and nothing was fired at the stub tracker/backend by any refused run
  devagent_refute_logged "issue/github"
  devagent_refute_logged "code "
}

@test "#572 AC3 leg 3: B's devdoc is byte-unchanged by the refusing runs — and the check itself reddens on a planted write" {
  _snap() {  # porcelain (untracked+modified) + content hash over TRACKED paths
    git -C "$DOC_B" status --porcelain | sort
    git -C "$DOC_B" ls-files -z | sort -z \
      | xargs -0 -I{} sha256sum "$DOC_B/{}" | awk '{print $1}' | sha256sum
  }
  local before after
  mkdir -p "$DOC_B/Issue-9x"
  # a suite-count artifact for Issue-9, made from B's own tree (the fast path
  # allows it): evidence-stamp's mr.md rewrite is then reachable, so without
  # its guard it runs to completion and this leg goes red (mutant-checked,
  # #664 red-team round 3)
  DEVAGENT_ACTIVE_ISSUE=Issue-9 _run_at "$SRC_B" guarded "'$REPO/scripts/run-suite.sh'"
  [ "$status" -eq 0 ] || { echo "run-suite.sh from B's tree failed rc=$status: $output"; false; }
  run bash -c "ls '$ISSUE_B/analysis/'*-suite-count.txt"; [ "$status" -eq 0 ]
  before="$(_snap)"
  local cmd n=0
  # every PROTECTED site, the newcomers included. claims-check and
  # quarantine-check write nothing, so for them leg M's refusal is the proof
  while IFS= read -r cmd; do
    # #659: pin run-suite's ISSUE so only the SCOPE guard can stop it. Unpinned, the
    # issue refusal alone would keep B unchanged even with no scope guard (leg 3 vacuous).
    case "$cmd" in
      *run-suite.sh*) DEVAGENT_ACTIVE_ISSUE=Issue-9 _from_a guarded "$cmd" ;;
      *)              _from_a guarded "$cmd" ;;
    esac
    [ "$status" -ne 0 ]
    n=$((n + 1))
  done < <(_protected_cmds)
  # floor: every PROTECTED row of the doc ran (register: Issue-151)
  [ "$n" -eq "$(_doc_protected | grep -c .)" ]
  after="$(_snap)"
  [ "$before" = "$after" ]
  # mutation 1: an APPEND to a tracked file must redden the check (the exact
  # Issue-553 shape: a one-line WBS append recorded as "no write landed")
  echo mutation >> "$DOC_B/Issue-9/issue.md"
  after="$(_snap)"
  [ "$before" != "$after" ]
  git -C "$DOC_B" checkout -q -- Issue-9/issue.md
  # mutation 2: a NEW untracked file must redden it too
  echo mutation > "$DOC_B/planted.txt"
  after="$(_snap)"
  [ "$before" != "$after" ]
}

@test "#572 AC6 leg 4: the EXEMPT wbs-show.sh is unaffected by the mismatch" {
  # give B a WBS first (override wbs-init, sanctioned)
  _from_a override "'$REPO/scripts/wbs-init.sh'"
  [ "$status" -eq 0 ]
  # bare, guard active, mismatch conditions: EXEMPT site still completes
  _from_a guarded "'$REPO/scripts/wbs-show.sh'"
  [ "$status" -eq 0 ]
  [[ "$output" != *"SCOPE MISMATCH"* ]]
  [[ "$output" == *"WBS"* ]]
}

@test "#572 AC6 leg 5: guard ON fires on wbs-update; the opt-out restores baseline behavior; no leak" {
  # sanctioned setup: B gets a WBS
  _from_a override "'$REPO/scripts/wbs-init.sh'"
  [ "$status" -eq 0 ]
  cp "$DOC_B/WBS.md" "$DEVAGENT_TMP/wbs.pristine"

  # baseline half: extract the whole pre-#572 scripts tree and capture its
  # bare-run EFFECT against B (skipped when the pinned SHA is unreachable,
  # e.g. a shallow clone; the effect assertion below still runs)
  local have_baseline=0
  if git -C "$REPO" cat-file -e "${BASELINE_SHA}^{commit}" 2>/dev/null; then
    have_baseline=1
    mkdir -p "$DEVAGENT_TMP/baseline"
    git -C "$REPO" archive "$BASELINE_SHA" scripts | tar -x -C "$DEVAGENT_TMP/baseline"
    _from_a guarded "'$DEVAGENT_TMP/baseline/scripts/wbs-update.sh'"
    [ "$status" -eq 0 ]        # the pre-#572 tree happily acts on B — the defect
    cp "$DOC_B/WBS.md" "$DEVAGENT_TMP/wbs.baseline-result"
    cp "$DEVAGENT_TMP/wbs.pristine" "$DOC_B/WBS.md"   # reset
  fi

  # ON (default): refuses, naming the mismatch; WBS untouched
  _from_a guarded "'$REPO/scripts/wbs-update.sh'"
  [ "$status" -ne 0 ]
  [[ "$output" == *"SCOPE MISMATCH"* ]]
  run diff "$DOC_B/WBS.md" "$DEVAGENT_TMP/wbs.pristine"
  [ "$status" -eq 0 ]

  # OFF (per-call override): completes and reconciles B's WBS
  _from_a override "'$REPO/scripts/wbs-update.sh'"
  [ "$status" -eq 0 ]
  [[ "$output" != *"SCOPE MISMATCH"* ]]
  run grep -c 'Issue-9' "$DOC_B/WBS.md"; [ "$output" -ge 1 ]

  # #701: the template preamble survives the write (the pre-#701 renderer
  # dropped it), so the baseline equivalence below compares node lines only.
  grep -q 'Recognized keys' "$DOC_B/WBS.md"

  # equivalence: the override run's EFFECT matches the baseline tree's run
  if [ "$have_baseline" -eq 1 ]; then
    # #703: the one deliberate delta is the status_src provenance key
    run grep -c ', status_src: [a-z]*' "$DOC_B/WBS.md"
    [ "$output" = "1" ]
    grep -E '^[[:space:]]*- \[.\] ' "$DOC_B/WBS.md" \
      | sed 's/, status_src: [a-z]*//' > "$DEVAGENT_TMP/wbs.nodes"
    grep -E '^[[:space:]]*- \[.\] ' "$DEVAGENT_TMP/wbs.baseline-result" > "$DEVAGENT_TMP/wbs.baseline-nodes"
    run diff "$DEVAGENT_TMP/wbs.nodes" "$DEVAGENT_TMP/wbs.baseline-nodes"
    [ "$status" -eq 0 ]
  fi

  # no leak: a fresh bare invocation WITHOUT the variable still refuses
  _from_a guarded "'$REPO/scripts/wbs-update.sh'"
  [ "$status" -ne 0 ]
  [[ "$output" == *"SCOPE MISMATCH"* ]]
}

# _runs_cover_doc — the runs this test recorded are exactly the doc's PROTECTED
# set, one run each (no site ran twice, none was skipped)
_runs_cover_doc() {
  local c
  diff <(_doc_protected) <(for c in "${RUN_CMDS[@]}"; do _cmd_script "$c"; done | sort)
}

@test "#664 leg U: from outside every source_dir every PROTECTED site warns naming projB and pointer and none refuses on scope" {
  local cwd="$DEVAGENT_TMP" d s i bad=""
  # the cwd is under no fixture source_dir and inside no git repo
  d="$cwd"
  while :; do
    for s in "$SOURCE_DIR" "$SRC_B"; do [ ! "$d" -ef "$s" ]; done
    [ "$(dirname "$d")" = "$d" ] && break
    d="$(dirname "$d")"
  done
  run git -C "$cwd" rev-parse --is-inside-work-tree
  [ "$status" -ne 0 ]
  _complete_all "$cwd" guarded
  _newcomers "$cwd" guarded
  _runs_cover_doc
  for i in "${!RUN_OUTS[@]}"; do
    case "${RUN_OUTS[$i]}" in *"SCOPE MISMATCH"*) bad+="refused: ${RUN_CMDS[$i]}"$'\n' ;; esac
    case "${RUN_OUTS[$i]}" in *"could NOT be cross-checked"*) : ;; *) bad+="no undecidable warning: ${RUN_CMDS[$i]}"$'\n' ;; esac
    case "${RUN_OUTS[$i]}" in *"'projB' (resolved from pointer)"*) : ;; *) bad+="warning does not name projB and pointer: ${RUN_CMDS[$i]}"$'\n' ;; esac
  done
  [ -z "$bad" ] || { printf '%s' "$bad"; false; }
}

@test "#664 leg F: from projB's own tree every PROTECTED site passes silently and reads projB's source_dir per key at most once and config.toml at most twice" {
  local i g d bad=""
  SPAWN_BIN="$DEVAGENT_TMP/spawnbin" SPAWN_LOG="$DEVAGENT_TMP/spawn.log"
  python3_spawn_log_install "$SPAWN_BIN" "$SPAWN_LOG"
  _complete_all "$SRC_B" guarded
  _newcomers "$SRC_B" guarded
  _runs_cover_doc
  [ "${#RUN_READS[@]}" -eq "${#RUN_CMDS[@]}" ]
  for i in "${!RUN_OUTS[@]}"; do
    case "${RUN_OUTS[$i]}" in *"SCOPE MISMATCH"*|*"could NOT be cross-checked"*) bad+="not silent: ${RUN_CMDS[$i]}"$'\n' ;; esac
    # at most one per-key get: every later in-process read came from the
    # hand-forward or the dump's memo. At most two dumps: one prime lost inside
    # $( … ) and retaken (12 sites today), never a prime per read. At least one
    # read of either kind is only a floor: config_is_project's dump meets it.
    read -r g d <<< "${RUN_READS[$i]}"
    { [ "$g" -le 1 ] && [ "$d" -le 2 ] && [ "$((g + d))" -ge 1 ]; } \
      || bad+="gets=$g dumps=$d: $(_cmd_script "${RUN_CMDS[$i]}")"$'\n'
  done
  [ -z "$bad" ] || { printf '%s' "$bad"; false; }
}

# #1199 redmr: with the run memo live, leg F cannot see the hand-forward (the
# memo answers every later read). This pass refuses every `_toml.py dump` (rc 2,
# which config_prime_all takes silently, so no memo is stored) and restores the
# #664 assertion end to end: exactly one per-key read of projB's source_dir.
@test "#664 leg F, run memo off: every PROTECTED site passes silently and reads projB's source_dir exactly once" {
  local i g d bad=""
  python3_spawn_log_install "$DEVAGENT_TMP/spawnlog" "$DEVAGENT_TMP/spawn.log"
  SPAWN_BIN="$DEVAGENT_TMP/spawnbin-nodump" SPAWN_LOG="$DEVAGENT_TMP/spawn.log"
  mkdir -p "$SPAWN_BIN"
  printf '#!/usr/bin/env bash\ncase "${2:-}" in dump) echo refused >> %q; exit 2 ;; esac\nexec %q "$@"\n' \
    "$DEVAGENT_TMP/dump-refused.log" "$DEVAGENT_TMP/spawnlog/python3" > "$SPAWN_BIN/python3"
  chmod +x "$SPAWN_BIN/python3"
  _complete_all "$SRC_B" guarded
  _newcomers "$SRC_B" guarded
  _runs_cover_doc
  [ "${#RUN_READS[@]}" -eq "${#RUN_CMDS[@]}" ]
  # the shim was on the path: dumps were attempted and refused
  [ -s "$DEVAGENT_TMP/dump-refused.log" ]
  for i in "${!RUN_OUTS[@]}"; do
    case "${RUN_OUTS[$i]}" in *"SCOPE MISMATCH"*|*"could NOT be cross-checked"*) bad+="not silent: ${RUN_CMDS[$i]}"$'\n' ;; esac
    # one read proves the guard ran its fast path; exactly one means every later
    # in-process read came from the hand-forward
    read -r g d <<< "${RUN_READS[$i]}"
    [ "$g" -eq 1 ] && [ "$d" -eq 0 ] || bad+="gets=$g dumps=$d: $(_cmd_script "${RUN_CMDS[$i]}")"$'\n'
  done
  [ -z "$bad" ] || { printf '%s' "$bad"; false; }
}

@test "#658 leg W: from projA's linked worktree every PROTECTED site refuses on scope" {
  local wt="$DEVAGENT_TMP/adhoc/a-wt" checked=0 cmd
  git -C "$SOURCE_DIR" worktree add -q --detach "$wt"
  [ -f "$wt/.git" ]
  mkdir -p "$DOC_B/Issue-9x"
  while IFS= read -r cmd; do
    # the issue is pinned for #659's reason (leg 2): run-suite must reach the scope guard
    DEVAGENT_ACTIVE_ISSUE=Issue-9 _run_at "$wt" guarded "$cmd"
    [ "$status" -ne 0 ] || { echo "not refused: $cmd: $output"; false; }
    [[ "$output" == *"SCOPE MISMATCH"* ]] || { echo "no mismatch: $cmd: $output"; false; }
    [[ "$output" == *"inside project '$TEST_PROJECT'"* ]] || { echo "wrong project: $cmd: $output"; false; }
    checked=$((checked + 1))
  done < <(_protected_cmds)
  [ "$checked" -eq "$(_doc_protected | grep -c .)" ]
  devagent_refute_logged "issue/github"
  devagent_refute_logged "code "
}

@test "#658 leg X: from projB's linked worktree every PROTECTED site passes silently" {
  local wt="$DEVAGENT_TMP/adhoc/b-wt" i bad=""
  git -C "$SRC_B" worktree add -q --detach "$wt"
  [ -f "$wt/.git" ]
  # The evidence scripts also ask which TREE they measure, and refuse from a
  # worktree of it (#571). That is a different question from the scope.
  export DEVAGENT_TREE_GUARD_OVERRIDE=1
  _complete_all "$wt" guarded
  _newcomers "$wt" guarded
  _runs_cover_doc
  for i in "${!RUN_OUTS[@]}"; do
    case "${RUN_OUTS[$i]}" in *"SCOPE MISMATCH"*|*"could NOT be cross-checked"*) bad+="not silent: ${RUN_CMDS[$i]}"$'\n' ;; esac
  done
  [ -z "$bad" ] || { printf '%s' "$bad"; false; }
}
