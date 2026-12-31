# tests/lib/hermetic-env.bash — central test-hermeticity guard (#322).
#
# A single developer-shell export (or a hostile global gitconfig / TZ / locale)
# must not fail the suite. This runs on SOURCE (top-level, not a function) and is
# sourced by every setup layer + bare-setup bats file, so it fires per-test (bats
# sources `load` files in each @test's subprocess) before setup and the body —
# whatever setup path a test uses. Idempotent: safe to source from multiple
# layers (defense-in-depth).
#
# Boundary (#322): this is only the shared guard. Merging the setup layers is
# child #335 — which will collapse the per-layer source lines to one.

unset DEVAGENT_ACTIVE_PROJECT DEVAGENT_ACTIVE_ISSUE DEVAGENT_SUITE_JOBS DEVAGENT_FETCH_TIMEOUT DEVAGENT_BC_MAX_PAGES BC_MAX_PAGES   # #240 session pins; #593 one-run jobs override; #660 one-run fetch bound; #774 paging cap
unset DEVAGENT_COLLECT_TIMEOUT   # #1122: claims-check's one-run pytest collection bound
unset DEVAGENT_DEVDOC_LOCK_DEADLINE   # #749: a run's shared lock deadline must not leak in from a calling cleanup
unset DEVAGENT_DEVDOC_SYNC_SECS   # #1148: cleanup's devDoc sync budget (a one-run knob)
unset DEVAGENT_DEVDOC_INDEX_WAIT_MS DEVAGENT_DEVDOC_INDEX_POLL_MS   # #1056: the index.lock wait's bound and poll; a test sets them after its fixtures
unset DEVAGENT_SHIP_READ_SECS DEVAGENT_SHIP_PUSH_SECS DEVAGENT_SHIP_CREATE_SECS DEVAGENT_MERGETOALL_PUSH_SECS   # #1064: ship's and mergetoall's call bounds; an operator with a slow pre-push hook may export one
unset DEVAGENT_TEST_HOOK_STAMP_SEAM   # #1234: the hook stamp's slow-path test seam; a test sets it per invocation
unset DEVAGENT_LAUNCH_QUERY_SECS   # #1152: launch's per-machine query bound (a one-run knob)
unset DEVAGENT_TEST_SCREEN_CLI DEVAGENT_TEST_SCREEN_TIMEOUT DEVAGENT_TEST_SCREEN_MANAGED   # #717: the screen's test seams (honoured only under test_seams = true)
unset DEVAGENT_UNATTENDED   # #961: a launcher's unattended marker; unset on EVERY source, so a test that needs it sets it after its fixtures
unset CLAUDE_CODE_SESSION_ID DEVAGENT_WATCHDOG_TRANSCRIPT DEVAGENT_WATCHDOG_WRAP   # #932: the session id the heartbeat is keyed by, check's transcript path and the launcher's wrapping opt-in; on every source, like the marker
# #973: the run sweeper's test seams (honoured only under DEVAGENT_RUNS_TEST_SEAMS=1).
# DEVAGENT_RUN_TOKEN is NOT unset: a process a test leaves behind must still carry the
# token of the wrapped run the suite is part of, or that run could not end it.
unset DEVAGENT_RUNS_TEST_SEAMS DEVAGENT_RUNS_GRACE_MS DEVAGENT_RUNS_BOUND_MS DEVAGENT_RUNS_KILL_FAILS
# #974: the seams of the Git Bash route, and WSLENV, which a wrapped run rewrites. On
# Git Bash a wrapped run then sees no WSL: no test scans the developer's distros unless
# it says so, after its fixtures.
unset DEVAGENT_RUNS_WSL_STUB DEVAGENT_RUNS_LXSS DEVAGENT_RUNS_HOST DEVAGENT_RUNS_WSL_BOUND_MS DEVAGENT_RUNS_PID_WAIT_MS DEVAGENT_RUNS_GUARD_IDLE WSLENV
case "${OSTYPE:-}" in msys*|cygwin*) export DEVAGENT_RUNS_TEST_SEAMS=1 DEVAGENT_RUNS_LXSS=absent ;; esac
unset DEVAGENT_HOST_ID DEVAGENT_COST_REPORT   # #1168: efficiency's host override and its test-only cost-report seam
# #1278: the suite slot's reentrancy token (a test run under the slot must not reenter
# it) and its test seams (honoured only under DEVAGENT_SUITE_SLOT_TEST_SEAMS=1), on
# every source: a test that needs one sets it after its fixtures.
unset DEVAGENT_SUITE_SLOT_TOKEN DEVAGENT_SUITE_SLOT_TEST_SEAMS DEVAGENT_SUITE_SLOT_BEAT_SECS DEVAGENT_SUITE_SLOT_POLL_SECS DEVAGENT_SUITE_SLOT_STALE_POLLS DEVAGENT_SUITE_SLOT_NOTE_SECS DEVAGENT_SUITE_SLOT_TOUCH_SECS DEVAGENT_SUITE_SLOT_GAP_SECS DEVAGENT_SUITE_SLOT_CLOCK_SKEW DEVAGENT_SUITE_SLOT_TRACE DEVAGENT_SUITE_SLOT_RECHECK_GATE DEVAGENT_SUITE_SLOT_MKDIR_GATE
# #731: cleanup runs the transcript archiver, which reads ${CLAUDE_CONFIG_DIR:-~/.claude}
# and ${DA_HOME}/config.toml. An inherited DA_HOME would archive fixture transcripts
# into the operator's real archive, an inherited CLAUDE_CONFIG_DIR the operator's
# real transcripts. Cleared ONCE per test shell (the file-scope source, before setup):
# a test body that loads a harness re-sources this guard after setup exported its own
# tmp DA_HOME / CLAUDE_CONFIG_DIR, and those must survive (next.bats #782 leg).
if [ -z "${_DEVAGENT_HERMETIC_HOMES:-}" ]; then
  unset CLAUDE_CONFIG_DIR DA_HOME
  _DEVAGENT_HERMETIC_HOMES=1   # not exported: each test shell clears its own inherited values
fi
# #710: the per-stage tracker overrides are process-global (every project's
# transition writes them), so an operator shell must not leak one into a test;
# the three retired names too, and the ambient DEVAGENT_PROJECT the backends no
# longer read on the transition path. A test that needs one sets it itself.
unset DEVAGENT_PROJECT \
  DEVAGENT_GITHUB_LABEL_ON_DRAFT_START DEVAGENT_GITHUB_LABEL_ON_SHIP DEVAGENT_GITHUB_LABEL_ON_MERGE \
  DEVAGENT_GITLAB_LABELS_ON_DRAFT_START DEVAGENT_GITLAB_LABELS_ON_SHIP DEVAGENT_GITLAB_LABELS_ON_MERGE \
  DEVAGENT_JIRA_STAGE_ON_DRAFT_START DEVAGENT_JIRA_STAGE_ON_SHIP DEVAGENT_JIRA_STAGE_ON_MERGE \
  DEVAGENT_DISK_STATUS_ON_DRAFT_START DEVAGENT_DISK_STATUS_ON_SHIP DEVAGENT_DISK_STATUS_ON_MERGE \
  DEVAGENT_GITLAB_LABEL_NAMESPACE DEVAGENT_GITHUB_LABEL_IN_PROGRESS DEVAGENT_GITLAB_LABELS_IN_PROGRESS
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null # hostile ~/.gitconfig (e.g. commit.gpgsign)
export TZ=UTC LC_ALL=C.UTF-8                                   # TZ / locale drift (C.UTF-8: deterministic + UTF-8-safe)
# #713: a trust policy on the suite host turns trust on for any fixture whose
# repo it covers, and its identity checks would call the real forge. The
# candidates are scripts/lib/trust.sh's TRUST_SYSTEM_DIRS plus the user
# location; keep the two lists in step.
for _trust_loc in /etc/devagent/trust /c/ProgramData/devagent/trust "$HOME/.config/devagent/trust"; do
  if [ -e "$_trust_loc/policy.toml" ] || [ -L "$_trust_loc/policy.toml" ]; then
    echo "suite host carries a trust policy at $_trust_loc/policy.toml; run the suite where none exists" >&2
    unset _trust_loc
    return 1
  fi
done
unset _trust_loc
