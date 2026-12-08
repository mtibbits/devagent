# scripts/lib/suite-presence.sh — the ONE suite-presence predicate (#1265).
#
# run-suite.sh decides which frameworks to run from it, and suite-schedule.sh decides
# from it whether a final-head opt-in can take effect, so the two cannot drift.
#
# SETTER-GLOBAL, never `$( … )` (register Issue-282/Issue-120). Call it bare.
#
# shellcheck shell=bash

# suite_presence_probe
#
# Probes the CURRENT directory. Sets SUITE_HAS_BATS and SUITE_HAS_PYTEST to true|false.
# Returns 0.
# shellcheck disable=SC2034  # SUITE_HAS_BATS/SUITE_HAS_PYTEST are the return channel
suite_presence_probe() {
  # Suite presence, probed ONCE and shared by run-suite.sh's #565 gate and both its
  # suite branches, so the gate cannot drift from what actually runs (#600; #605 was exactly
  # that drift). pytest's probe is recursive because `pytest tests/` collects
  # recursively (#466 redmr, at the pytest branch).
  SUITE_HAS_BATS=false;   compgen -G "tests/*.bats" >/dev/null 2>&1 && SUITE_HAS_BATS=true
  SUITE_HAS_PYTEST=false; [ -n "$(find tests -name 'test_*.py' -print -quit 2>/dev/null)" ] && SUITE_HAS_PYTEST=true
  return 0
}
