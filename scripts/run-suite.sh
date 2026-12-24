#!/usr/bin/env bash
# scripts/run-suite.sh — mechanism 2/3 (#359; design: Issue-333/designs/
# m2m3-preship-evidence.md, normative). The canonical suite runner + provenance
# artifact. Runs bats + pytest (per tree presence) with the hermetic env-unset
# baked in, and writes <issue-dir>/analysis/<date>-suite-count.txt:
#     head: <sha>  dirty: yes|no
#     tree: <canonical path of the measured checkout>
#     bats: <ok>/<plan> notok=<n>
#     pytest: <passed> passed, <failed> failed, <errors> errors | (none) | (error)
#     python: <interpreter that ran pytest> | (none)
#     suite_env: <NAMES…> | (none)
#     bats_jobs: <N> | (none)   (#593: effective `suite_jobs`, <N> ≤ 2^63-1 (#873); (none) when
#                              the tree has no bats suite — a MISSING bats binary dies at the
#                              plan-line check)
#     file_modes: posix | no-op; no test file references a file mode (scanned: tests/ + root
#                 conftest.py) | (none)   (#600: which #565 branch ran; (none) = no suite)
#     branch: <HEAD's branch>   (#660: run-suite refuses a detached HEAD, so never empty)
#     upstream: <origin's tip of that branch, full sha> | (no-origin) | (unreachable) | (unpushed)
#               (#660: what origin answered in the FRESHNESS block below; (no-origin) is the
#               single-tree case, the other two are degradations preship-evidence names)
#     platform: os=<uname -s> kernel=<uname -r> fs=<filesystem type of the measured tree>
#               modes=posix|no-op   (#654: where the artifact was produced. Grammar and probes
#               in scripts/lib/platform.sh; modes= is the #565 chmod probe below, which runs
#               for EVERY tree; a probe that fails records (unknown). Never a host name, and
#               no override: nothing sets, suppresses or edits this line.)
# On the framework lines, `(none)` means the framework is ABSENT from the measured tree
# and `(error)` means its tests exist but were not MEASURED: pytest could not be run, or
# it printed no summary line that names a test outcome (#709). A suite that ran and had
# nothing to count — all skipped, or nothing collected — records a truthful 0/0. preship-evidence.sh treats
# those differently and refuses to ship on `(error)` (#466). bats has no `(error)` state
# by construction: a bats run with no `1..N` plan line dies below rather than reaching
# the artifact, so the asymmetry is deliberate.
# Producer rule, so the next framework added knows which arm it belongs in: DIE when the
# artifact would be FALSE (#565 chmod no-op under a suite that references file modes,
# #600; #406 truncation; a mid-run HEAD move);
# record `(error)` when it would be UNKNOWN. bats has no unknown state — a run with no
# plan line cannot reach the artifact — so its die is an INSTANCE of that rule, not an
# exemption from it.
# DEVAGENT_PYTEST_PYTHON overrides the interpreter search (see below).
# The optional [project.<name>.suite_env] config table (#603) is exported into
# both suite child processes — for a project whose tests need environment that
# is not derivable from the tree (lawFirm's LAWFIRM_DATA_ROOT, whose data layer
# lives outside git by design). Declaring it in config rather than inheriting it
# from the invoking shell is what keeps the artifact a function of the TREE and
# not of the operator's session (#458).
# The optional [project.<name>] suite_jobs key (#593, integer 1 to 9223372036854775807
# (2^63-1, the bound that keeps `bats_jobs:` true; not a resource limit), default 1)
# runs bats test FILES N at a time (`bats --jobs N --no-parallelize-within-files`,
# GNU parallel required); DEVAGENT_SUITE_JOBS overrides it for one run and is
# scrubbed from both suite children. DEVAGENT_SUITE_JOBS set but empty is refused
# (unset it to use the config), and a key that is a table, an empty string or not a
# single value is refused (#873). The effective value is the artifact's
# bats_jobs: line.
# ISSUE PRECEDENCE (#659). Usage: run-suite.sh <project> <Issue-N>, or
# run-suite.sh [project] in a session that pins DEVAGENT_ACTIVE_ISSUE. The project is
# always the FIRST positional, so the issue is never passed alone (a lone Issue-N is
# read as a project and dies "unknown project"); only both may be omitted, the project
# then coming from DEVAGENT_ACTIVE_PROJECT or the active-project pointer and the issue
# from the pin. The issue is:
#   1. the positional issue argument (validated by active_resolve_issue_src);
#   2. else the session's DEVAGENT_ACTIVE_ISSUE pin (the argument wins when both are set);
#   3. else REFUSE with ISSUE UNSTATED, before any suite runs or anything is written;
#      the message names the directory the shared slot would have chosen.
# The SHARED per-project issue_dir / active_issue slots and the checklist scan are never
# an issue source here: another session's pull, switch or cleanup moves them, and the
# #550 remediation run wrote its artifact into Issue-571's directory through exactly
# that slot. The ONE resolved id picks both the artifact's directory and the measured
# tree below. preship-evidence.sh keeps the shared slot as its last rung (its header).
# The MEASURED TREE is the resolved issue's worktree_path when recorded (its
# [context.<issue>] table, or the top-level copy while that issue is the shared
# active_issue: state_issue_get), else source_dir. That is the commit.sh/ship.sh
# rule, via active_tree_resolve (#571). Invoking from another
# checkout of the SAME project (a linked worktree, or a separate clone: an equal
# origin, or one side's origin is the other side's path) REFUSES via
# active_guard_tree rather than silently measuring the configured tree; a
# mid-run HEAD move also refuses, so the head: stamp always names the tree the
# suites actually ran against.
# FRESHNESS (#660). The measured tree must be ON a branch and must contain its origin's
# tip of that branch. A detached HEAD refuses DETACHED HEAD (naming the SHA). A HEAD
# that does not contain origin's tip of <branch>, asked under a per-call bound of
# DEVAGENT_FETCH_TIMEOUT seconds (default 30), refuses BEHIND ORIGIN (naming both SHAs
# and the branch; a diverged tree too). This applies in EVERY measured tree: the blessed WSL clone is
# its own config's source_dir, so a source_dir exemption would exempt the #570 incident
# this exists for. The comparison is recorded, never skipped: upstream: (no-origin)
# for a tree with no origin (the single-tree case, not a degradation), (unreachable)
# when origin did not answer (failed or timed out), (unpushed) when it has no such branch.
# preship-evidence.sh checks branch: against the issue's recorded branch. Order:
# ISSUE UNSTATED, TREE MISMATCH, the config and filesystem refusals (all local),
# then this one, the step that talks to the network, so the issue, tree, config and
# filesystem refusals never wait on a fetch. Every one fires before any suite runs or
# any artifact is written. Origin is asked with one bounded ls-remote; only when HEAD
# lacks its tip is the one branch fetched into refs/remotes/origin/<branch> (no prune,
# no FETCH_HEAD; upstream_branch_tip's header), the one write run-suite makes outside
# analysis/, and a fresh tree gets none at all. A diverged tree (each side has
# commits the other lacks) refuses under the same tag, but its remedy INTEGRATES
# origin's commits: a fast-forward cannot apply, a push is rejected, and dropping this
# tree's commits is never the printed advice (whole-branch review, 2026-09-27).
# DEVAGENT_TREE_GUARD_OVERRIDE answers a different question (which checkout a run may
# act FROM) and does not silence it; there is no override.
# RUN LOG (#1265). Every run that STARTS a suite appends one LF-terminated line to
# <issue-dir>/analysis/suite-runs.log (the artifact's own issue dir), on every project:
#     <start> head=<sha> bats=<B> pytest=<P> outcome=<O> wall_s=<N>
# <start> is UTC to the second, taken at the START MARK: right before the bats capture,
# or right before the pytest capture when there is no bats suite. <B> is
# <ok>/<plan>,notok=<n> | (none) | (incomplete); <P> is <passed>,<failed>,<errors> |
# (none) | (error) | (incomplete). <O> is green, red (any notok, failed or error count,
# or pytest (error)) or aborted: any exit after the start mark that reached no append
# (no plan line, a truncated suite, HEAD MOVED, a die anywhere later, or a SIGTERM/
# SIGINT, which runs the EXIT handler; a SIGKILL leaves no line). The append marks the
# run logged, so the handler appends only for a run that reached none. The refusals above all
# fire before the start mark and write nothing; a tree with neither framework never
# starts, so it gets no line. A failed append only warns: the exit code and the
# artifact are unchanged.
# BATS STREAM (#857). A run that launches bats writes bats' merged stdout and stderr,
# through tee as bats runs, to <issue-dir>/analysis/<date>-suite.tap. The date tag is
# taken at launch (the artifact's is taken at its write, so a run that crosses
# midnight leaves the two on different dates). The name is reserved for run-suite: a
# run that launches bats replaces a file of that name, and one in which no bats test
# fails removes it.
# It is created right before the start mark; when it cannot be, the run refuses
# before bats starts and logs no run. Every exit after the start mark keeps it (no
# plan line, a truncated suite, HEAD MOVED, a die anywhere later, SIGTERM/SIGINT). A
# run with no `not ok` row that writes its artifact removes it, and with it an
# earlier red run's file of the same date. Only bats decides: a pytest failure does
# not keep the file. Overlapping runs for one issue and date share the name: the
# newest launch owns it, and an older run that ends with no `not ok` row removes it.
# A red run names its failing tests on stderr, on its own line after the summary:
#     run-suite: failing: <name>; <name>; … (stream: <file>)
# It lists the first 10 names (_failing_cap) in the stream's order and ends
# `(+K more: <file>)` when there are more. When no name could be read it says so and
# gives the file.
# The two bats dies (no plan line, truncated) quote the capture's exit status, the
# file's path and its last 15 lines (_stream_tail), each cut to 300 bytes. That status
# can be the wrapper's, env's or tee's as well as bats', and it is never a verdict:
# the plan line and ok + notok == plan decide.
# A kept stream over 5242880 bytes (_stream_cap_bytes) is cut to its head and closed
# with a marker line, on the red path and in the EXIT handler for a run the append has
# not marked logged (so a red run's stream is cut once); a SIGKILL skips the cut.
# The stream is raw output: it can hold a suite_env value or a fixture token, which
# the artifact never records. No script reads an issue's analysis/*.tap. Ship and
# cleanup commit the file to the devdoc repo, and cleanup pushes it. For authors: do
# not paste it, or a die's quoted tail, into mr.md.
# Counts come from `grep -c '^ok '` + the `1..N` plan line — NEVER the tail (#85
# shipped a tail-derived false count). The stream file and the dies' quoted tail are
# for reading only; no count reads them. preship-evidence.sh cross-checks mr.md
# against this artifact (verification #4).
# SUITE SLOT (#1278). When [defaults] suite_slot_dir is set and the project sets
# suite_slot = true (scripts/lib/suite-slot.sh, docs/configuration.md "Suite slot"),
# run-suite takes the machine's one suite slot before it runs anything. Order: a bad slot
# key or seam refuses with the other config refusals (after DEVAGENT_FETCH_TIMEOUT's);
# the slot is taken after every local refusal (ISSUE UNSTATED, TREE MISMATCH, the
# config and #565 refusals, which so never wait) and before the HEAD read, so the
# freshness check, head:, dirty: and the suites all see the tree as it is after the
# wait. While another holder has it, run-suite prints `suite slot: waiting` lines and
# waits up to suite_slot_wait_secs, then refuses SUITE SLOT BUSY (exit 1; nothing run
# or written). When HEAD moved during the wait, the presence probe and the #565 gate
# run again against it. Reentrancy: under `suite-slot.sh run` (the same
# DEVAGENT_SUITE_SLOT_TOKEN) the wrapper holds the slot, and run-suite takes none and
# prints no slot line; SUITE_CHILD_UNSET keeps the token from the suites. ONE EXIT
# handler (_run_suite_on_exit, the only EXIT trap here), installed at the slot's
# acquisition or at the start mark, whichever comes first, does in order: ignore TERM,
# INT and HUP; append `aborted` for a run that started and reached no append (#1265);
# with the slot on, TERM the running suite's process group and wait for it
# (_run_suite_stop_legs), so the slot is never free under a running suite; release the
# slot, which appends its slot.log line and prints `run-suite.sh: suite slot: waited
# <w>s, held <h>s`; cut a kept stream for that same unlogged run (#857); and keep the
# exit status. TERM, INT and HUP stay ignored to the end, so a repeated Ctrl-C does
# nothing while the handler stops the legs (up to 15 s with the slot on). A SIGKILL
# skips it all: the slot is then broken by the next waiter once its beat stops. wall_s
# starts at the start mark, after the wait.
# With the slot ON, each suite leg (the bats and the pytest capture) runs as a process
# group of its own (_run_suite_leg_lead), whose id a temp file run-suite-leg.* under
# TMPDIR holds while it runs. That costs five things the slot-off run does not have: a
# Ctrl-C from a terminal reaches run-suite, not the suite, and the handler then stops
# the suite; a Ctrl-Z stops run-suite while the suite runs on; a SIGKILL or SIGSTOP sent
# to run-suite's process group misses the suite (a SIGKILL still stops it through the
# capture's pipe); a suite that reads the controlling terminal is stopped (SIGTTIN); and
# a SIGTERM to run-suite holds its exit until the suite is gone, up to 15 s. A SIGKILLed
# run-suite leaves its run-suite-leg.* file behind. With the slot OFF the captures are
# exactly as before #1278, no leg file is made, nothing of this prints, nothing is
# created under any slot directory, and the artifact is unchanged.
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
# shellcheck source=lib/paths.sh
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
# shellcheck source=lib/io.sh
. "$DEVAGENT_ROOT/scripts/lib/io.sh"
# shellcheck source=lib/config.sh
. "$DEVAGENT_ROOT/scripts/lib/config.sh"
# shellcheck source=lib/watchdog-limits.sh
. "$DEVAGENT_ROOT/scripts/lib/watchdog-limits.sh"
# shellcheck source=/dev/null
. "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=lib/state.sh
. "$DEVAGENT_ROOT/scripts/lib/state.sh"
# shellcheck source=lib/active.sh
. "$DEVAGENT_ROOT/scripts/lib/active.sh"
# shellcheck source=lib/utf8-locale.sh
. "$DEVAGENT_ROOT/scripts/lib/utf8-locale.sh"
# shellcheck source=lib/secrets.sh
. "$DEVAGENT_ROOT/scripts/lib/secrets.sh"
# shellcheck source=lib/python-interp.sh
. "$DEVAGENT_ROOT/scripts/lib/python-interp.sh"
# shellcheck source=lib/upstream.sh
. "$DEVAGENT_ROOT/scripts/lib/upstream.sh"
# shellcheck source=lib/platform.sh
. "$DEVAGENT_ROOT/scripts/lib/platform.sh"
# shellcheck source=lib/suite-presence.sh
. "$DEVAGENT_ROOT/scripts/lib/suite-presence.sh"
# shellcheck source=lib/suite-slot.sh
. "$DEVAGENT_ROOT/scripts/lib/suite-slot.sh"

: "${DEVAGENT_GIT:=git}"

active_resolve_project_try "${1:-}" 2>/dev/null || true
project="$ACTIVE_RESOLVED_PROJECT"
[ -n "$project" ] || die "run-suite: project required (no arg and no active project)"
config_is_project "$project" || die "run-suite: unknown project '$project'"
active_guard_scope run-suite
# #659 ISSUE (header "ISSUE PRECEDENCE"). Refuse here: AFTER the scope guard, so a
# wrong-PROJECT run still dies SCOPE MISMATCH first; BEFORE the tree is resolved, any
# suite runs, or analysis/ exists. The shared slot is read only to NAME it.
issue_unstated="ISSUE UNSTATED"
quarantine_guard_marker "run-suite" "$project" "${2:-}"
issue_arg="${2:-}"
if [ -z "$issue_arg" ] && [ -z "${DEVAGENT_ACTIVE_ISSUE:-}" ]; then
  _slot=""; _slot_rc=0
  _slot="$(state_get "$project" issue_dir 2>/dev/null)" || _slot_rc=$?
  [ "$_slot" = "null" ] && _slot=""
  if [ -n "$_slot" ]; then _slot_note="it currently names '$_slot', where this run would have written"
  elif [ "$_slot_rc" -eq 2 ]; then _slot_note="the state file is unparseable: $(state_path "$project")"
  else _slot_note="the shared slot is empty"
  fi
  die "run-suite: $issue_unstated — no issue was passed and DEVAGENT_ACTIVE_ISSUE is not set, so the only source left is the SHARED per-project issue_dir slot ($_slot_note), which another session's pull, switch or cleanup moves (#659; the #550 remediation run wrote into Issue-571's directory this way). Nothing was run or written. Name the issue: bash \"\$CLAUDE_PLUGIN_ROOT/scripts/run-suite.sh\" $project <Issue-N> — or pin it for this session (export DEVAGENT_ACTIVE_ISSUE=<Issue-N>) and re-run."
fi
# Resolve ONCE, in THIS shell (setter-globals; never $( … ), #282/#120): an invalid id
# dies with the resolver's own message, which the old `issue_context_dir … 2>/dev/null`
# swallowed (register Issue-316). The argument beats the pin (the resolver's order).
active_resolve_issue_src "$project" "$issue_arg"
issue="$ACTIVE_RESOLVED_ISSUE"
# Exhaustive on purpose: state/scan are unreachable after the refusal above, and a
# silent `*)` would mislabel them as the pin if that refusal ever moved (#659 quality).
case "$ACTIVE_ISSUE_RESOLVED_FROM" in
  arg) issue_src="argument" ;;
  env) issue_src="DEVAGENT_ACTIVE_ISSUE" ;;
  *)   die "run-suite: internal error — issue $issue resolved from '$ACTIVE_ISSUE_RESOLVED_FROM', which the #659 refusal should have made unreachable" ;;
esac
issue_dir="$(issue_context_dir "$project" "$issue")" \
  || die "run-suite: could not derive the issue directory for $issue (from $issue_src) — is devdoc_dir configured for '$project'?"
[ -d "$issue_dir" ] \
  || die "run-suite: no issue directory for $issue (from $issue_src): $issue_dir — pull the issue first, or check the id (#659). Nothing was run or written."
active_tree_resolve "$project" "$issue"   # #659 AC2: the SAME id; setter-globals, never $( … ) (#282/#120)
active_guard_tree run-suite               # #571: strictly AFTER active_guard_scope
work_dir="$ACTIVE_TREE_DIR"

# #603: resolve the optional [project.<name>.suite_env] table BEFORE running
# anything, so a malformed declaration dies before a suite burns minutes and
# before any artifact exists to be half-written. Setter-globals; never $( … ).
config_suite_env_resolve "$project"

# #593: [project.<name>] suite_jobs (integer 1..2^63-1; default 1 = the pre-#593 serial
# behaviour for a project that has not audited its suite), overridden for ONE run
# by DEVAGENT_SUITE_JOBS (the A/B seam; the analyze_timeout shape, as branches so
# the die can name its source). Validated here, before either suite runs, for the
# same reason as suite_env above; the effective value lands in the artifact.
# #873: the override is tested with ${…+x}, so a SET-but-empty one dies instead of
# reading as unset. The config read keeps its exit status (stdout alone is the value;
# its stderr is discarded): rc 0 is a value (an empty one dies), rc 1 is absent or not
# a value, told apart by list-keys' status alone (1 absent → the default, 0 a table,
# 3 not a single value), and anything else dies unreadable. A live #1199 run memo
# with no record for the key already means absent, so the default path starts no
# list-keys. No reader message is matched or printed. Then the shape regex, then the
# bound below.
_suite_jobs_max=9223372036854775807   # 2^63-1: the largest value [ -gt ] (below) compares as a number (#873)
_suite_jobs_is_posint() {   # ASCII digits only: under a UTF-8 locale bash's [0-9] also matches ４ or ² (#873)
  local LC_ALL=C
  [[ "$1" =~ ^[1-9][0-9]*$ ]]
}
_suite_jobs_within_bound() {   # digits only, no leading zero (checked first); no arithmetic on >18 digits
  local v="$1" m="$_suite_jobs_max"
  [ "${#v}" -lt "${#m}" ] && return 0
  [ "${#v}" -eq "${#m}" ] || return 1
  [ "${v:0:18}" -lt "${m:0:18}" ] && return 0
  [ "${v:0:18}" -eq "${m:0:18}" ] && [ "${v:18}" -le "${m:18}" ]
}
if [ -n "${DEVAGENT_SUITE_JOBS+x}" ]; then
  suite_jobs_src="DEVAGENT_SUITE_JOBS"
  [ -n "$DEVAGENT_SUITE_JOBS" ] \
    || die "run-suite: DEVAGENT_SUITE_JOBS set but empty is refused — unset it to use [project.$project] suite_jobs (or the default, 1), or give a positive integer (DEVAGENT_SUITE_JOBS=1 forces one serial run). An empty override is never read as unset (#873). Nothing was run or written."
  suite_jobs="$DEVAGENT_SUITE_JOBS"
else
  suite_jobs_src="[project.$project] suite_jobs"
  _sj_rc=0 _sj_lk=-
  suite_jobs="$(config_get_project_field "$project" suite_jobs 2>/dev/null)" || _sj_rc=$?
  if [ "$_sj_rc" = 1 ]; then
    if _config_prime_all_get "project.$project.suite_jobs" && [ "$_CONFIG_ALL_RC" = 1 ]; then
      _sj_lk=1
    else
      _sj_lk=0
      config_list_keys "$(config_path)" "project.$project.suite_jobs" >/dev/null 2>&1 || _sj_lk=$?
    fi
  fi
  case "$_sj_rc/$_sj_lk" in
    0/-) [ -n "$suite_jobs" ] \
           || die "run-suite: [project.$project] suite_jobs is empty — remove the key for the default, 1, or give a positive integer, e.g. suite_jobs = 1 (#873). An empty value is never read as absent. Nothing was run or written." ;;
    1/1) suite_jobs=1 ;;
    1/0) die "run-suite: [project.$project] suite_jobs is a table, not a value — write suite_jobs = <N> (a positive integer) directly under [project.$project], or remove the table for the default, 1: a [project.$project.suite_jobs] header, an inline suite_jobs = { … } or a dotted suite_jobs.<key> = … line (#873). Nothing was run or written." ;;
    1/3) die "run-suite: [project.$project] suite_jobs is not a single value (the config reader cannot print it, e.g. an array of tables) — write suite_jobs = <N>, a positive integer, or remove the key for the default, 1 (#873). Nothing was run or written." ;;
    *)   die "run-suite: could not read [project.$project] suite_jobs from $(config_path) (reader exit $_sj_rc, list-keys exit $_sj_lk) — run python3 \"\$CLAUDE_PLUGIN_ROOT/scripts/lib/_toml.py\" get \"$(config_path)\" project.$project.suite_jobs to see the reader's own message (#873). Nothing was run or written." ;;
  esac
fi
_suite_jobs_is_posint "$suite_jobs" \
  || die "run-suite: suite_jobs must be a positive integer, got '$suite_jobs' from $suite_jobs_src — 1 runs bats serially, N>1 runs test files N at a time via bats --jobs (#593)"
_suite_jobs_within_bound "$suite_jobs" \
  || die "run-suite: suite_jobs $suite_jobs from $suite_jobs_src is above the bound, $_suite_jobs_max (2^63-1, the largest job count bash compares as a number) — a larger value cannot reach bats as the number bats_jobs: records (#873). Give a positive integer up to the bound; the bound keeps the artifact true and is not a resource limit. Nothing was run or written."
# #660: the bound on the FRESHNESS fetch (header). An env var with a constant default,
# not a config key: how long an origin may take to answer is a fact about the session's
# network, not the tree. Tests set it tiny. Validated here, before any network call or
# suite, like suite_jobs above; scrubbed from both suite children below.
fetch_timeout="${DEVAGENT_FETCH_TIMEOUT:-30}"
[[ "$fetch_timeout" =~ ^[1-9][0-9]*$ ]] \
  || die "run-suite: DEVAGENT_FETCH_TIMEOUT must be a positive integer (seconds), got '$fetch_timeout' — it bounds the fetch that decides whether the measured tree is behind origin (#660). Unset it for the default, 30."

# #1278 THE ONE EXIT HANDLER (header "SUITE SLOT"). Its state starts here, before the
# slot can arm it: a die between the acquisition and the start mark runs it too.
_suite_runs_started=false   # #1265: set by the start mark (_suite_runs_start)
_suite_runs_logged=false    # #1265: set by the append (_suite_runs_append)
_run_suite_exit_armed=false
_run_suite_leg_pidf=""      # slot on: the file holding the running suite leg's process group id
# _run_suite_arm_exit: idempotent; whichever of the slot's acquisition and the start
# mark comes first installs the handler.
_run_suite_arm_exit() {
  $_run_suite_exit_armed && return 0
  _run_suite_exit_armed=true
  trap _run_suite_on_exit EXIT
}
# _run_suite_stop_legs: TERM the process group of a suite leg that is still running
# (_run_suite_leg_lead; slot on only) and wait until none of it is left, KILLing it
# after 10 s and giving up after 15 s. Never fails; with the slot off it does nothing.
_run_suite_stop_legs() {
  local pg="" i=0
  [ -n "$_run_suite_leg_pidf" ] || return 0
  { read -r pg < "$_run_suite_leg_pidf"; } 2>/dev/null || pg=""
  rm -f -- "$_run_suite_leg_pidf" 2>/dev/null || true
  [[ "$pg" =~ ^[1-9][0-9]*$ ]] || return 0
  kill -TERM -- "-$pg" 2>/dev/null || return 0
  while kill -0 -- "-$pg" 2>/dev/null && [ "$i" -lt 150 ]; do
    i=$((i + 1))
    [ "$i" -ne 100 ] || kill -KILL -- "-$pg" 2>/dev/null || true
    sleep 0.1 || true
  done
  return 0
}
# _run_suite_on_exit: the order is the header's. TERM, INT and HUP are ignored first:
# the release opens a deferred-signal section whose set-up is one fork, and a signal
# landing there would abandon the release (scripts/lib/suite-slot.sh,
# _suite_slot_defer_on). The ignore is inherited by the release's own children. The
# #857 cut is gated like the append: a red run's stream was already cut once.
_run_suite_on_exit() {
  local rc=$? pending=false
  trap '' TERM INT HUP
  if $_suite_runs_started && ! $_suite_runs_logged; then pending=true; fi
  # || true: with the log unwritable and stderr too, the append's warn fails, and under
  # set -e that would end the handler before the release.
  if $pending; then _suite_runs_append aborted || true; fi
  _run_suite_stop_legs || true
  suite_slot_release || true
  # After the append and the release, with its status ignored: the cut's warn fails
  # when stderr cannot be written, and that must not cost a durable line.
  if $pending; then _stream_cap || true; fi
  return "$rc"
}
# #1278: resolve the slot's config with the other config refusals; a bad key or seam
# refuses here, before anything waits or runs. Setter-globals; never $( … ).
_suite_slot_rc=0
suite_slot_resolve "$project" || _suite_slot_rc=$?
[ "$_suite_slot_rc" -eq 0 ] \
  || die "run-suite: suite slot: $SUITE_SLOT_ERR — nothing was run or written (#1278)."

cd "$work_dir"

# Suite presence: scripts/lib/suite-presence.sh holds the predicate (#1265), so
# suite-schedule.sh reads the same answer. Setter-global; never $( … ).
# #1278: with the slot on, the HEAD it probed is kept, so a commit made while
# run-suite waits for the slot is probed again after the wait.
_probe_head=""
[ "$SUITE_SLOT_ON" != 1 ] || _probe_head="$("$DEVAGENT_GIT" rev-parse HEAD 2>/dev/null || true)"
suite_presence_probe
has_bats="$SUITE_HAS_BATS"
has_pytest="$SUITE_HAS_PYTEST"

# #565: refuse to manufacture an evidence artifact from a filesystem where chmod is
# a no-op AND the suite could be asserting modes. A mode-asserting suite fails
# wholesale on such a mount, so its artifact would record a red suite that says
# nothing about the branch — and preship-evidence.sh consumes it as authority.
# posix_modes_representable (#289) is checked on BOTH the measured tree and TMPDIR,
# because tests create their fixtures in the latter. Fires only where there is a
# suite to run — has_bats/has_pytest above, the same flags the suites below use,
# so file_modes: (none) means ABSENT, never NOT LOOKED FOR.
# #600: "has a suite" alone was the trigger, and it blocked every Windows project
# whose tests never touch a mode (lectio, pure pytest). Where chmod is a no-op the
# suite source (tests/, plus a root conftest.py pytest would load) is now scanned by
# suite_mode_reference: a reference refuses as before; none proceeds and SAYS so in
# file_modes:, worded as what was NOT seen — never "modes verified" — because the
# scan is a proxy (its LIMITS are in its own comment); a scan that cannot run refuses.
# #654: the probe ITSELF runs for every tree, suite or not. Its answer is also the
# platform: stamp's modes=, and AC1 wants the probe result in every artifact. One run,
# two renderings (file_modes: below, modes= in the stamp), so they cannot disagree. Only
# the gate stays conditional on a suite, so file_modes: (none) still means "no suite".
# Residual, deliberate: posix_modes_representable is FAIL-OPEN on an
# unprobeable dir (mktemp/chmod/stat failure) because its original caller is
# an audit that must still run. For this gate that direction is inverted, so a
# mount where chmod ERRORS (rather than no-ops) is not caught here, and records
# `posix` — which therefore means "no no-op detected", not "modes proven". The
# noacl case this exists for IS caught, because there chmod succeeds and lies.
_noop_dir=""
for _fs_dir in "$work_dir" "${TMPDIR:-/tmp}"; do
  posix_modes_representable "$_fs_dir" || { _noop_dir="$_fs_dir"; break; }
done
if [ -z "$_noop_dir" ]; then platform_modes="posix"; else platform_modes="no-op"; fi
# #654: the stamp, taken before any suite runs: it describes the environment, and a probe
# that fails records (unknown) instead of refusing, so it can never stop the run.
platform_stamp_resolve "$work_dir" "$platform_modes"   # setter-global PLATFORM_BODY; never $( … )
# The gate, as a function so the slot hook below can run it again (#1278).
_run_suite_modes_gate() {
  file_modes_line="file_modes: (none)"
  if $has_bats || $has_pytest; then
    if [ -z "$_noop_dir" ]; then
      file_modes_line="file_modes: posix"
    else
      _mode_scan=(tests); [ -f conftest.py ] && _mode_scan+=(conftest.py)
      _mode_rc=0; suite_mode_reference "${_mode_scan[@]}" || _mode_rc=$?
      case "$_mode_rc" in
        0) die "run-suite: chmod is a NO-OP under '$_noop_dir' and this suite references a file mode ($SUITE_MODE_COUNT lines; first: ${SUITE_MODE_HIT:0:200}) — it cannot pass on this filesystem, so any artifact written here would be false evidence (#565). Run the suite on a native POSIX filesystem; on Windows that means a WSL clone on ext4 with its own ~/.claude/devagent/config.toml, not a /mnt/c checkout or native Git Bash. See README 'Running the test suite'." ;;
        1) warn "run-suite: chmod is a no-op under '$_noop_dir', but no test file references a file mode — proceeding; the artifact records file_modes: no-op (#600)."
           file_modes_line="file_modes: no-op; no test file references a file mode (scanned: tests/ + root conftest.py)" ;;
        *) die "run-suite: chmod is a NO-OP under '$_noop_dir' and run-suite could not scan ${_mode_scan[*]} for file-mode references (${SUITE_MODE_ERR:0:200}) — it cannot tell whether this suite asserts modes, so it refuses rather than risk false evidence (#565/#600). Fix the unreadable file or broken grep, or run the suite on a native POSIX filesystem (see README 'Running the test suite')." ;;
      esac
    fi
  fi
}
_run_suite_modes_gate

# #1278 SUITE SLOT (header): taken here, after every local refusal above and before
# the HEAD read below. The handler is armed first, so a signal during the wait and a
# die after the acquisition both release. Busy (rc 1) and refused (rc 2) wrote nothing.
if [ "$SUITE_SLOT_ON" = 1 ]; then
  _run_suite_arm_exit
  _suite_slot_rc=0
  suite_slot_acquire "$project" "$issue" run-suite.sh || _suite_slot_rc=$?
  case "$_suite_slot_rc" in
    0) ;;
    1) die "run-suite: $SUITE_SLOT_MSG" ;;
    *) die "$SUITE_SLOT_MSG" ;;
  esac
fi

head="$("$DEVAGENT_GIT" rev-parse HEAD 2>/dev/null || true)"
[ -n "$head" ] || die "run-suite: could not resolve HEAD in $work_dir"
# #1278: a HEAD that moved while run-suite waited for the slot is probed again, so the
# bats:/pytest: and file_modes: lines describe the HEAD the artifact stamps. The gate's
# own refusals still fire before the wait; this runs it again only for the new HEAD.
if [ "$SUITE_SLOT_ON" = 1 ] && [ "$head" != "$_probe_head" ]; then
  suite_presence_probe
  has_bats="$SUITE_HAS_BATS"
  has_pytest="$SUITE_HAS_PYTEST"
  _run_suite_modes_gate
fi
# #660 FRESHNESS (header). After every local refusal above; before the dirty stamp, the
# suites and the write; and against the SAME $head the artifact stamps, so the SHA it
# compared is the SHA it vouches for. upstream_branch_tip is setter-global: never $( … ).
head_detached="DETACHED HEAD"
behind_origin="BEHIND ORIGIN"
_ref_rc=0
_head_ref="$("$DEVAGENT_GIT" symbolic-ref --quiet HEAD 2>/dev/null)" || _ref_rc=$?
# The full ref, stripped by hand: `symbolic-ref --short` prints heads/<b> when a tag
# shares the branch's name (measured, Issue-660 draft).
case "$_ref_rc:$_head_ref" in
  0:refs/heads/?*) head_branch="${_head_ref#refs/heads/}" ;;
  1:*) die "run-suite: $head_detached — $work_dir is not on a branch (HEAD is detached at $head), so its artifact could not say which branch it measured, and a detached SHA is exactly what a stale clone presents (#660; the #570 incident). Nothing was run or written. Check out the branch being shipped and re-run: git -C '$work_dir' checkout <branch> — fetch origin first if the branch is new to this tree; run-suite then fetches origin itself and refuses again, naming both SHAs, if the branch is behind it." ;;
  *)   die "run-suite: could not read which branch HEAD is on in $work_dir (git symbolic-ref exited $_ref_rc) — refusing rather than record a branch it cannot name (#660). Nothing was run or written." ;;
esac
upstream_branch_tip "$work_dir" "$head_branch" "$fetch_timeout" \
  || die "run-suite: $work_dir has an origin, but timeout(1) is not on PATH, so the call that decides whether this tree is behind origin/$head_branch cannot be bounded, and an unbounded one can hang an unattended chain (#660). Nothing was run or written. Put coreutils' timeout on PATH (Linux, WSL and Git Bash ship it)."
case "$UPSTREAM_TIP" in
  "(no-origin)")
    [ -z "$UPSTREAM_TIP_WHY" ] \
      || warn "run-suite: recording upstream: (no-origin) for branch '$head_branch' — $UPSTREAM_TIP_WHY, so the freshness check did not run against them. To have it checked, rename the remote this tree fetches from to origin: git -C '$work_dir' remote rename <name> origin (#660)." ;;
  "(unreachable)"|"(unpushed)")
    warn "run-suite: recording upstream: $UPSTREAM_TIP for branch '$head_branch'${UPSTREAM_TIP_WHY:+ ($UPSTREAM_TIP_WHY)} — this tree could not be compared with origin, and preship-evidence will name that (#660)." ;;
  *)
    _anc_rc=0
    "$DEVAGENT_GIT" merge-base --is-ancestor "$UPSTREAM_TIP" "$head" 2>/dev/null || _anc_rc=$?
    case "$_anc_rc" in
      0) : ;;
      1)
        # Behind only, or diverged? The remedies differ, and a wrong one either cannot
        # apply (a fast-forward of a diverged tree) or discards work.
        if is_fast_forward "$work_dir" "$head" "$UPSTREAM_TIP"; then
          die "run-suite: $behind_origin — $work_dir is on branch '$head_branch' at $head, but origin's '$head_branch' is at $UPSTREAM_TIP (asked just now), which that HEAD does not contain, so an artifact written here would vouch for an older tree than the branch being shipped (#660; the #570 stale clone). No suite ran and no artifact was written. Bring the tree up to date and re-run: git -C '$work_dir' merge --ff-only origin/$head_branch${UPSTREAM_TIP_WHY:+ (fetch origin first: $UPSTREAM_TIP_WHY)}"
        fi
        die "run-suite: $behind_origin — $work_dir is on branch '$head_branch' at $head, and origin's '$head_branch' is at $UPSTREAM_TIP (asked just now): the two have DIVERGED (each has commits the other lacks), so an artifact written here would not vouch for the branch being shipped (#660; the #570 stale clone). No suite ran and no artifact was written. Integrate origin's commits, keeping this tree's own, and re-run: git -C '$work_dir' merge --no-edit origin/$head_branch (or rebase onto it), then push. If this tree's history was rewritten on purpose (a rebase of an already-pushed branch), push it with git -C '$work_dir' push --force-with-lease origin $head_branch instead. Never discard this tree's commits to make this check pass." ;;
      *) die "run-suite: could not compare HEAD $head with origin/$head_branch at $UPSTREAM_TIP (git merge-base --is-ancestor exited $_anc_rc) — refusing rather than guess whether this tree is behind (#660)${UPSTREAM_TIP_WHY:+; $UPSTREAM_TIP_WHY}. No suite ran and no artifact was written." ;;
    esac ;;
esac
# #660 LIMITATION (red-team): the check asks `origin`. A project whose issue branches ship
# to a source_remote other than origin (fork-first: ship.sh pushes there) is compared with
# a remote that never holds the branch, so say so; preship-evidence then withholds its
# single-tree (unpushed) pass (B′), whose "only one copy" premise does not hold there.
_push_remote="$(config_get_project_field "$project" source_remote 2>/dev/null || true)"
if [ -n "$_push_remote" ] && [ "$_push_remote" != "origin" ]; then
  warn "run-suite: this project ships to source_remote '$_push_remote', but the freshness check compares '$head_branch' with origin, which is not where ship pushes it — so the check says nothing about that copy, and preship-evidence will not pass a single-tree (unpushed) on its own (#660 limitation)."
fi
if [ -n "$("$DEVAGENT_GIT" status --porcelain 2>/dev/null)" ]; then dirty=yes; else dirty=no; fi

# #932: the wrapper both suite captures run under (see the bats capture).
# #973: --issue, so an unattended capture is registered for the issue it measures.
_lr_opts=(--merge)
[[ ! "$issue" =~ $WATCHDOG_NAME_RE ]] || _lr_opts+=(--issue "$issue")
watchdog_long_run_argv "$project" "${_lr_opts[@]}"
long_run=("${WATCHDOG_LONG_RUN[@]}" --)
# #1278: with the slot on, each suite leg is a process group the EXIT handler can stop
# before the release (_run_suite_leg_lead). With the slot off the captures are as before.
[ "$SUITE_SLOT_ON" != 1 ] || long_run=(_run_suite_leg_lead "${long_run[@]}")

# #1265 RUN LOG (header). _suite_runs_start is the start mark: idempotent, so the bats
# and the pytest capture can both call it. From the first call on, the EXIT handler
# (_run_suite_on_exit, above) appends `aborted` for any exit that reached no append; the
# append marks the run logged, so a run logs one line. _suite_runs_append never dies.
# _suite_runs_started and _suite_runs_logged start false with the handler, above.
# The outcome reads these after the suites; a framework that does not run never sets
# its own, so clear them: an inherited `errors=2` must not turn a green run red.
notok=""; failed=""; errors=""
# #857 BATS STREAM (header): the stream file's path, set once the file exists, and the
# bats capture's exit status. Cleared for the same reason: an inherited tap_file must
# not steer the removal.
tap_file=""; bats_rc=0
_failing_cap=10             # #857: names on the failing: line
_stream_tail=15             # #857: stream lines a bats die quotes
_stream_cap_bytes=5242880   # #857: a kept stream is cut to this many bytes
# _bats_die MSG: die with MSG, then the bats capture's exit status and the stream's
# tail. None of its own commands can stop the run first, so MSG is always printed.
# "the bats capture", not "bats": the status can be the wrapper's, env's or tee's.
# LC_ALL=C and byte cuts: the stream is raw output.
_bats_die() {
  local n k quoted
  n="$(LC_ALL=C grep -ac '' "$tap_file" 2>/dev/null || true)"
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  if [ "$n" -eq 0 ]; then
    die "$1; the bats capture exited $bats_rc; stream kept: $tap_file (empty; a long-run: line above, if any, says why)"
  fi
  k="$_stream_tail"
  if [ "$n" -lt "$k" ]; then k="$n"; fi
  quoted="$(LC_ALL=C tail -n "$_stream_tail" "$tap_file" 2>/dev/null \
              | LC_ALL=C cut -b1-300 | LC_ALL=C sed $'s/\r$//; s/^/  | /' || true)"
  die "$1; the bats capture exited $bats_rc; stream kept: $tap_file; its last $k of $n lines:"$'\n'"$quoted"
}
# _stream_cap: cut a kept stream over _stream_cap_bytes to its head, closed with a
# marker line. None of its own commands can stop the run and it returns 0, but its
# warn fails when stderr cannot be written; the EXIT handler allows for that.
_stream_cap() {
  local size
  [ -n "$tap_file" ] && [ -f "$tap_file" ] || return 0
  size="$(wc -c < "$tap_file" 2>/dev/null || true)"
  size="${size//[!0-9]/}"
  [ -n "$size" ] && [ "$size" -gt "$_stream_cap_bytes" ] || return 0
  if { head -c "$_stream_cap_bytes" "$tap_file" > "$tap_file.cut" \
       && printf '\n# run-suite: stream cut at %s of %s bytes (#857)\n' "$_stream_cap_bytes" "$size" >> "$tap_file.cut" \
       && mv -f -- "$tap_file.cut" "$tap_file"; } 2>/dev/null; then
    warn "run-suite: the kept bats stream was cut to its first 5 MB ($size bytes; #857): $tap_file"
  else
    rm -f -- "$tap_file.cut" 2>/dev/null || true
    warn "run-suite: could not cut the kept bats stream to 5 MB ($size bytes; #857): $tap_file"
  fi
  return 0
}
_suite_runs_start() {
  $_suite_runs_started && return 0
  _suite_runs_started=true
  bounded_now_us; _suite_runs_start_us="$BOUNDED_NOW_US"
  _suite_runs_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"   # date -u: a TZ prefix on printf's %()T is unverified on bash 4.4
  if $has_bats; then _suite_runs_bats="(incomplete)"; else _suite_runs_bats="(none)"; fi
  if $has_pytest; then _suite_runs_pytest="(incomplete)"; else _suite_runs_pytest="(none)"; fi
  _run_suite_arm_exit
  # #1278, slot on only: the file a running leg's process group id goes to
  # (_run_suite_leg_lead), so the handler can stop that leg; the handler removes it.
  # No file (the slot off, or mktemp failed): the handler stops none.
  if [ "$SUITE_SLOT_ON" = 1 ]; then
    _run_suite_leg_pidf="$(mktemp "${TMPDIR:-/tmp}/run-suite-leg.XXXXXX" 2>/dev/null)" \
      || _run_suite_leg_pidf=""
  fi
}
_suite_runs_append() {
  _suite_runs_logged=true
  local log="$issue_dir/analysis/suite-runs.log"
  bounded_now_us
  if ! { mkdir -p "$issue_dir/analysis" \
         && printf '%s head=%s bats=%s pytest=%s outcome=%s wall_s=%s\n' \
              "$_suite_runs_at" "$head" "$_suite_runs_bats" "$_suite_runs_pytest" "$1" \
              "$(( (BOUNDED_NOW_US - _suite_runs_start_us) / 1000000 ))" >> "$log"; } 2>/dev/null; then
    warn "run-suite: could not append this run's line to $log — the exit code and the artifact are unchanged (#1265)"
  fi
  return 0
}
# _run_suite_leg_lead <command…> — #1278, slot on only: the first word of long_run
# (below), so both captures run it without a change to their own lines. It starts
# <command…> (long-run.sh and the suite) as a process group of its own (set -m, inside
# the capture's subshell only), writes that group's id to _run_suite_leg_pidf for the
# EXIT handler, waits, and then empties the file, so the handler never signals a group
# id a later process could reuse. Its status is the command's; stdin and stdout are
# the capture's, as before. The bats capture's tee stays outside the group: it exits
# at the end of its input once the group is gone.
_run_suite_leg_lead() {
  local leg_rc=0
  set -m
  ( "$@" ) <&0 &
  { printf '%s\n' "$!" > "$_run_suite_leg_pidf"; } 2>/dev/null || true
  set +m
  wait "$!" || leg_rc=$?
  { : > "$_run_suite_leg_pidf"; } 2>/dev/null || true
  return "$leg_rc"
}

bats_line="bats: (none)"
bats_jobs_line="bats_jobs: (none)"
if $has_bats; then
  # #565: bats registers @test names in a CHILD process that inherits this
  # environment; without a UTF-8 locale a non-ASCII name can be silently skipped
  # while still counted in the 1..N plan, so the artifact would be thinner than
  # its own plan. See README "Running the test suite" for the mechanism.
  utf8_locale_resolve \
    || die "run-suite: no UTF-8-capable locale found (tried \$LC_ALL, \$LC_CTYPE, \$LANG, then C.UTF-8/en_US.UTF-8/C.utf8/en_US.utf8) — bats would silently skip @test names containing non-ASCII characters (#565). Install a UTF-8 locale or export LC_ALL to one."
  bats_flags=()
  if [ "$suite_jobs" -gt 1 ]; then
    # #593: `bats --jobs` runs test FILES through GNU parallel. bats 1.10.0's own
    # presence probe (bats-exec-suite: `! type -p parallel && parallel --version
    # && …`) is miswired — an ABSENT binary skips its abort, the run reaches
    # `parallel: command not found` inside the TAP stream, and this script
    # would then report "suite truncated", pinning the wrong remedy. So the
    # question is answered here, before bats runs. Captured into a variable,
    # not piped to grep: `parallel --version` prints several lines and an early
    # grep -q exit would SIGPIPE it into a false negative under pipefail. The
    # banner check, not `command -v`: Debian's moreutils also installs a
    # `parallel` that is not GNU parallel (no --version). The probe assumes bats'
    # default binary name, and the scrub below makes that assumption TRUE rather
    # than merely documented: `rush` and friends stay out of scope by exclusion.
    parallel_banner="$(parallel --version 2>/dev/null || true)"
    [[ "$parallel_banner" == "GNU parallel "* ]] \
      || die "run-suite: suite_jobs=$suite_jobs needs GNU parallel on PATH (bats --jobs runs test files through it) and none was found (from $suite_jobs_src). Install the 'parallel' package (Debian/Ubuntu: apt-get install parallel), or run serially: set suite_jobs = 1 in [project.$project] (or remove the key — 1 is the default), or DEVAGENT_SUITE_JOBS=1 (#593)."
    # Across FILES only: each test file is one member of the process pool and
    # the tests inside it still run in order. The parallel-safety audit is at
    # that granularity, and the per-file rules a new test has to meet live in
    # tests/README.md "Parallel execution" (#593) — in the repo, unlike the
    # audit itself. Within-file parallelism needs a per-TEST audit and is off.
    bats_flags=(--jobs "$suite_jobs" --no-parallelize-within-files)
  fi
  # -u DEVAGENT_SUITE_JOBS: the one-run override must not reach the suite — a
  # test that itself invokes this runner would otherwise inherit it and the env
  # branch would silently win over its config (#593; the #240 pin shape).
  # -u BATS_NUMBER_OF_PARALLEL_JOBS -u BATS_NO_PARALLELIZE_ACROSS_FILES
  # -u BATS_PARALLEL_BINARY_NAME: the parallelism knobs bats reads from the
  # ENVIRONMENT rather than from argv (bats-exec-suite:6,7,8; bats-exec-file:5 reads
  # the count again for the within-file pool). The first two inherited make
  # `bats_jobs:` FALSE, in both directions: with no
  # --jobs flag an inherited count of 4 also parallelises WITHIN files — the mode the
  # #593 audit does not cover — while the artifact records 1; and an inherited
  # BATS_NO_PARALLELIZE_ACROSS_FILES turns a --jobs 4 run serial while the artifact
  # records 4. The third would defeat the probe above rather than the artifact: an
  # inherited BATS_PARALLEL_BINARY_NAME=rush leaves the probe asking GNU parallel for
  # a banner while bats reaches for a binary nobody checked, and an absent `rush`
  # surfaces inside the TAP stream as the "truncated suite" die — the precise
  # misdiagnosis the probe exists to prevent, arriving through the one name it does
  # not read. The header's producer rule (DIE when the artifact would be FALSE) is
  # served here by removing the input instead: the artifact is a function of the TREE,
  # not of the operator's session (#458). scripts/born-red.sh:34-36 scrubs the whole
  # BATS_* family for the reentrancy variant of the same hazard.
  # Not absolute, for either set: SUITE_ENV_ASSIGNMENTS is spliced AFTER these flags,
  # and `env -u X X=8` still exports X=8 — so a project that declares one of these
  # names in its own [project.<name>.suite_env] (#603) re-injects it deliberately.
  # #932: the capture runs under libexec/long-run.sh, so a long suite's output is
  # the session's progress. --merge because the capture ended `2>&1`: the suite's
  # stderr joins its stdout in one pipe and their order stays the suite's own.
  # The wrapper sits OUTSIDE the env -u list: it sees the unattended marker, and
  # the suite's children still do not.
  # #857: tee copies that merged stream to the stream file as bats runs. The
  # substitution still reads it, so a killed run-suite still stops the suite: the
  # pipe closes, tee dies on its next write, and the wrapper and bats follow.
  # #1278: with the slot on, long_run starts with _run_suite_leg_lead, so the suite is
  # a process group the EXIT handler TERMs and waits for: a stopped run-suite frees the
  # slot only once the suite is gone; a SIGKILLed one still stops it through the pipe.
  # The file is created as the last act before the start mark, after an rm, so each
  # launch writes a fresh inode and a failure here starts no bats and logs no run.
  _tap_path="$issue_dir/analysis/$(date_tag)-suite.tap"
  { mkdir -p "$issue_dir/analysis" && rm -f -- "$_tap_path" && : > "$_tap_path"; } 2>/dev/null \
    || die "run-suite: could not create the bats stream file $_tap_path (#857) — bats was not started and no run was logged. Make $issue_dir/analysis writable, remove whatever sits at that path, and re-run."
  tap_file="$_tap_path"
  _suite_runs_start   # #1265: the start mark (after the UTF-8 and GNU parallel refusals)
  tap="$("${long_run[@]}" env "${SUITE_CHILD_UNSET[@]}" \
           -u BATS_NUMBER_OF_PARALLEL_JOBS -u BATS_NO_PARALLELIZE_ACROSS_FILES \
           -u BATS_PARALLEL_BINARY_NAME \
           "${SUITE_ENV_ASSIGNMENTS[@]+"${SUITE_ENV_ASSIGNMENTS[@]}"}" \
           LC_ALL="$UTF8_LOCALE" LANG="$UTF8_LOCALE" \
           bats --tap "${bats_flags[@]+"${bats_flags[@]}"}" tests/ | tee -- "$tap_file")" || bats_rc=$?
  ok="$(printf '%s\n' "$tap"    | grep -c '^ok '     || true)"
  notok="$(printf '%s\n' "$tap" | grep -c '^not ok ' || true)"
  plan="$(printf '%s\n' "$tap"  | sed -n 's/^1\.\.\([0-9][0-9]*\)$/\1/p' | tail -1)"
  [ -n "$plan" ] || _bats_die "run-suite: no bats plan line (1..N) — bats did not run cleanly"
  _suite_runs_bats="$ok/$plan,notok=$notok"   # #1265: before the truncation check, so it logs real counts
  # #406: bats --tap emits the plan (1..N) up front, so a killed/crashed run leaves
  # ok+notok < plan while still looking well-formed. Recording ok/plan without this
  # invariant lets a truncated run pass as "green" (the #85 never-trust-the-tail
  # class, one layer up). Fail loud — a truncated suite must not ship evidence.
  [ "$((ok + notok))" -eq "$plan" ] \
    || _bats_die "run-suite: suite truncated — accounted for $((ok + notok)) of $plan planned tests (ok=$ok notok=$notok); a killed/crashed bats run leaves ok+notok<plan"
  bats_line="bats: $ok/$plan notok=$notok"
  bats_jobs_line="bats_jobs: $suite_jobs"
fi

pytest_line="pytest: (none)"
python_line="python: (none)"
# #466 (redmr): the presence probe must agree with the MEASUREMENT below, which runs
# `pytest tests/` and collects RECURSIVELY. A non-recursive glob called a project with
# tests/unit/test_*.py "absent", and since #466 makes presence load-bearing for the
# Evidence reconstruction, the whole suite then vanished from the green instead of
# merely showing as `, 0 pytest`. `(none)` must mean ABSENT, never NOT LOOKED FOR.
if $has_pytest; then
  # #466: Python projects conventionally carry their interpreter in <tree>/.venv/, where
  # the AMBIENT python3 has no pytest — measuring a 51-test suite with system python3
  # recorded "0 passed" (factor-ai Issue-9). Prefer the tree's own venv: the artifact is
  # a function of the TREE wherever it can be — the venv normally IS part of the tree, so
  # preferring it removes the session dependence that ambient python3 introduced (#458).
  # It is not absolute: DEVAGENT_PYTEST_PYTHON and the fallback arm both admit an
  # interpreter from outside the measured tree, which is why the `python:` line below
  # records which one ran. cwd has been $work_dir since the cd above.
  # Only `.venv/` is honoured — the `venv/` spelling and Windows `.venv/Scripts/` are
  # deliberately out of scope, and a project using either is no longer SILENT: it lands
  # in the `(error)` arm below rather than recording a false zero.
  # Interpreter resolution lives in scripts/lib/python-interp.sh — born-red.sh invokes
  # pytest too and had the same defect, so the fact has ONE home (register Issue-82).
  # Setter-global; never $( … ). $work_dir is the measured tree; source_dir is the
  # fallback for a linked worktree, which an untracked venv never reaches.
  python_interp_resolve "$work_dir" "$(config_get_project_field "$project" source_dir 2>/dev/null || true)"
  py="$PYTHON_INTERP"
  # #466 (redmr): RESTORED after being pruned at step 6, on evidence the prune did not
  # have. Three things make it load-bearing rather than nice-to-have: (a) the artifact is
  # NO LONGER a function of the tree alone — DEVAGENT_PYTEST_PYTHON and the fallback arm
  # both let the interpreter come from outside the measured tree, so two operators at one
  # commit can produce different counts in otherwise byte-identical artifacts (register
  # Issue-106: an artifact pinned to a gitignored, mutable input needs a provenance block
  # INSIDE it); (b) an `(error)` artifact is undiagnosable without knowing WHICH
  # interpreter failed; (c) under the fallback arm the interpreter comes from source_dir
  # while head:/tree: stamp the worktree, and that divergence is exactly what #571's tree
  # guard exists to make visible. NAMES only, like suite_env: — never a value.
  python_line="python: $py"
  # Capture pytest's EXIT CODE. The first draft of the tri-state discriminated
  # "ran, nothing to count" from "could not run" by grepping the summary PROSE, and
  # redmr found that BLOCKING: pytest orders its summary `failed, passed, skipped,
  # deselected, xfailed, xpassed, error`, so `1 skipped, 1 error in 0.01s` matched a
  # `^[0-9]+ skipped` prefix and recorded a clean `0 passed, 0 failed` for a suite that
  # ERRORED — the exact false green this file exists to prevent. The same hand-written
  # category list omitted `xpassed`, so a healthy `1 xpassed` suite recorded (error).
  # Both faults are the same mistake: reading prose where an authoritative signal
  # exists. The exit code IS that signal (pytest documents 0/1/2/3/4/5), with
  # one limit (#709, in the table below): the prose can downgrade an exit 0, never upgrade.
  _suite_runs_start   # #1265: the start mark when there is no bats suite (idempotent)
  pout=""; prc=0
  # #709: the level is SET, not added. `-q` stacks on the project's addopts and on
  # PYTEST_ADDOPTS, and at -qq pytest prints no summary and still exits 0. Argv is parsed
  # after both, so these two win; colour codes would hide the counts in the same way.
  # #932: wrapped like the bats capture above; the wrapper's exit code is pytest's.
  pout="$("${long_run[@]}" env "${SUITE_CHILD_UNSET[@]}" \
            "${SUITE_ENV_ASSIGNMENTS[@]+"${SUITE_ENV_ASSIGNMENTS[@]}"}" \
            "$py" -m pytest tests/ --color=no --verbosity=-1)" || prc=$?
  # Every count is read from the SUMMARY LINE, the last line that starts with a count,
  # reaches an outcome through comma-separated counts, and ends in the duration ("285
  # passed, 9 skipped in Xs", which begins at column 0: #555). Other output is free text
  # (#709): a failure message can say "expected 3 passed", and --co prints node ids such as
  # `test_p[expects 3 passed]`. The duration is what tells pytest's one line, which holds
  # every count, from a reporter that prints one outcome per line (pytest-sugar): the last
  # of those lines alone would drop the other counts.
  # `deselected` and `warnings` are not outcomes. This is NOT the header's forbidden
  # tail-derived count (#85), which is about the bats `1..N`/`^ok ` counting.
  # `|| true`: no match makes grep exit 1, which under this script's `set -euo pipefail`
  # would kill run-suite. No match means a zero count.
  summary="$(printf '%s\n' "$pout" | grep -E '^[= ]*([0-9]+ [^,]+, )*[0-9]+ (passed|failed|errors?|skipped|xfailed|xpassed).* in [0-9.]+ ?s' | tail -1 || true)"
  # ` passed` is matched with its leading space so `1 xpassed` is not read as `1 passed`.
  passed="$(printf '%s\n' "$summary" | grep -oE '(^| )[0-9]+ passed' | grep -oE '[0-9]+' || true)"
  failed="$(printf '%s\n' "$summary" | grep -oE '(^| )[0-9]+ failed' | grep -oE '[0-9]+' || true)"
  # #466 (redmr): pytest ERRORS were invisible to the whole evidence chain — they are
  # not "failed", so `2 passed, 1 error` recorded `0 failed` and shipped green. bats has
  # had the equivalent invariant since #406 (ok+notok == plan); pytest had none.
  errors="$(printf '%s\n' "$summary" | grep -oE '(^| )[0-9]+ errors?' | grep -oE '[0-9]+' || true)"
  # MEASURED vs NOT MEASURED, from the exit code first:
  #   0  with an outcome named: all collected tests passed — including the all-skipped and
  #      all-xpassed suites, which are measurements OF ZERO and must stay shippable (the
  #      point of the original MAJOR-1 fix).
  #   0  with none named (#709): pytest was told not to run or not to report (--co,
  #      -p no:terminal), or a plugin replaced the summary line. Nothing was measured.
  #      --setup-plan lands here too, unless a skipped test gives it an outcome to name.
  #   5  no tests collected — also a measurement of zero (a standalone-script suite).
  #   1  AMBIGUOUS: "tests failed" and "python3 -m pytest with no pytest module" BOTH
  #      exit 1. Discriminate on whether any count was actually parsed — a real run
  #      always reports at least one category; a missing module reports none.
  #   2,3,4,127,… interrupted / internal error / usage error / no interpreter: nothing
  #      was measured.
  if { [ "$prc" -eq 0 ] && [ -n "$summary" ]; } || [ "$prc" -eq 5 ] \
     || { [ "$prc" -eq 1 ] && [ -n "${passed}${failed}${errors}" ]; }; then
    pytest_line="pytest: ${passed:-0} passed, ${failed:-0} failed, ${errors:-0} errors"
    _suite_runs_pytest="${passed:-0},${failed:-0},${errors:-0}"
  else
    # Nothing was measured. This is a DIFFERENT FACT from "this project has no pytest
    # suite" — the two must not share one token, because preship-evidence reconstructs
    # the Evidence line from framework PRESENCE and would read a shared `(none)` as
    # "no pytest here", dropping the unmeasured suite out of the green entirely. An
    # absent-vs-can't-determine ambiguity fails CLOSED (register Issue-243). Recording
    # "0 passed, 0 failed" here is the other false green, and it is what
    # factorAI/Issue-85 and koopmanGNN/Issue-106 shipped.
    pytest_line="pytest: (error)"
    _suite_runs_pytest="(error)"
    # The refusals downstream blame the interpreter first; name this cause where it happens.
    # On exit 1, only when pytest printed something: a missing module writes to stderr alone.
    if [ -z "$summary" ] && { [ "$prc" -eq 0 ] || { [ "$prc" -eq 1 ] && [ -n "$pout" ]; }; }; then
      warn "run-suite: pytest exited $prc but printed no summary line that names a test outcome, so the suite was not measured (#709). Look in the project's addopts and in PYTEST_ADDOPTS for --co, --setup-plan, -p no:terminal, or a plugin that replaces the summary line (--force-sugar). To drop the project's addopts for this run, set PYTEST_ADDOPTS = \"-o addopts=\" in [project.<name>.suite_env] (README, #709)."
    fi
  fi
fi

# #571 AC2: the stamp at the top and the suites below are two reads of one tree. If
# HEAD moved between them, no single SHA describes what was executed — refuse rather
# than record a HEAD the suite never ran against. Residual window (register Issue-558):
# the microseconds between this check and the write below; `dirty` is still the
# PRE-run reading, deliberately — re-deriving it here would false-fire on any run
# that leaves untracked build output.
head_after="$("$DEVAGENT_GIT" rev-parse HEAD 2>/dev/null || true)"
[ "$head_after" = "$head" ] \
  || die "run-suite: HEAD MOVED mid-run in $work_dir ($head -> ${head_after:-<unresolvable>}) — the suite did not execute against one tree; no artifact written. Re-run at a stable HEAD."

date_str="$(date_tag)"   # #413: honor the #338 DEVAGENT_DATE_OVERRIDE freeze seam
mkdir -p "$issue_dir/analysis"
artifact="$issue_dir/analysis/${date_str}-suite-count.txt"
# #571: tree: is an IDENTITY, not a display string — canonicalized (pwd -P) so the
# stamp survives symlink/case spelling variance; cwd has been $work_dir since the
# cd above. Inserted AFTER head:, so the SHA stays the artifact's first data line
# and no prefix-anchored consumer moves.
tree_canon="$(pwd -P)"
# #603: NAMES ONLY, never values — a declared variable may legitimately hold a
# token, and this artifact is quoted into MR bodies. Recording the names is what
# lets a later reader tell a data-root-fed run from a bare one; without it, a red
# artifact and a green one are indistinguishable on their face (register
# Issue-106: an artifact pinned to a gitignored, mutable input needs a provenance
# block INSIDE the artifact). Appended after python: so every prefix-anchored
# consumer of head:/tree:/bats:/pytest: is unmoved — a consumer anchors on a
# line's prefix, never on its line number, so an appended line moves nothing.
if [ "${#SUITE_ENV_NAMES[@]}" -eq 0 ]; then
  suite_env_line="suite_env: (none)"
else
  suite_env_line="suite_env: ${SUITE_ENV_NAMES[*]}"
fi
{
  echo "head: $head  dirty: $dirty"
  echo "tree: $tree_canon"
  echo "$bats_line"
  echo "$pytest_line"
  echo "$python_line"
  echo "$suite_env_line"
  # #593: appended after suite_env:, under the same rule.
  echo "$bats_jobs_line"
  # #600: appended after bats_jobs:, under the same prefix-not-position rule.
  echo "$file_modes_line"
  # #660: appended after file_modes:, under the same prefix-not-position rule.
  echo "branch: $head_branch"
  echo "upstream: $UPSTREAM_TIP"
  # #654: appended after upstream:, under the same prefix-not-position rule.
  echo "platform: $PLATFORM_BODY"
} > "$artifact"
# #1265 RUN LOG: green or red, from the counts (never the prose).
if $_suite_runs_started; then
  if [ "${notok:-0}" -gt 0 ] || [ "${failed:-0}" -gt 0 ] || [ "${errors:-0}" -gt 0 ] \
     || [ "$pytest_line" = "pytest: (error)" ]; then
    _suite_runs_append red
  else
    _suite_runs_append green
  fi
fi
# #857: a bats run with no `not ok` row that wrote its artifact removes the stream; a
# red one keeps it, cut to the cap.
if [ -n "$tap_file" ]; then
  if [ "${notok:-0}" -eq 0 ]; then
    rm -f -- "$tap_file" 2>/dev/null \
      || warn "run-suite: could not remove the green run's stream $tap_file (#857) — the artifact is unchanged"
  else
    _stream_cap
  fi
fi
echo "run-suite: wrote $artifact (issue=$issue from $issue_src; branch=$head_branch; upstream=$UPSTREAM_TIP; $bats_line; $pytest_line; dirty=$dirty; tree=$tree_canon)" >&2
# #857: name the failing tests, on a line of their own so the summary line above stays
# as it was. One awk pass over $tap, the bytes notok was counted from: it prints how
# many names it shows, then those names. No `| head`: an early-closing reader would
# SIGPIPE the writer under pipefail.
if [ -n "$tap_file" ] && [ "${notok:-0}" -gt 0 ]; then
  _failing="$(printf '%s\n' "$tap" | LC_ALL=C awk -v cap="$_failing_cap" '
    /^not ok [0-9]+ / {
      if (shown < cap) {
        name = $0; sub(/^not ok [0-9]+ /, "", name); sub(/\r$/, "", name)
        names = (shown ? names "; " : "") name; shown++
      }
    }
    END { print shown + 0; print names }' || true)"
  _shown="${_failing%%$'\n'*}"
  [[ "$_shown" =~ ^[0-9]+$ ]] || _shown=0
  _more=$((notok - _shown))
  if [ "$_shown" -eq 0 ]; then
    echo "run-suite: failing: (no test name could be read; stream: $tap_file)" >&2
  elif [ "$_more" -gt 0 ]; then
    echo "run-suite: failing: ${_failing#*$'\n'} (+$_more more: $tap_file)" >&2
  else
    echo "run-suite: failing: ${_failing#*$'\n'} (stream: $tap_file)" >&2
  fi
fi
