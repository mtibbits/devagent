#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/active-scope-guard-gitbash.bats — #658: the two verdicts of the scope guard's
# worktree test, on the platform where git prints C:/... and the shell has /c/... or
# /tmp/.... On Linux these prove only themselves; everything else about the guard is in
# active-scope-guard.bats (untagged).
load 'helpers/common'

setup() {
  devagent_test_setup
  devagent_fixture_projB 1
  LIB="$BATS_TEST_DIRNAME/../scripts/lib"
  # config spells each source_dir as git prints it: C:/... on Windows
  local cfg="$HOME/.claude/devagent/config.toml"
  devagent_config_set "$cfg" "project.$TEST_PROJECT.source_dir" "$(git -C "$SOURCE_DIR" rev-parse --show-toplevel)"
  devagent_config_set "$cfg" project.projB.source_dir "$(git -C "$SRC_B" rev-parse --show-toplevel)"
  git -C "$SOURCE_DIR" worktree add -q --detach "$DEVAGENT_TMP/ad hoc/a"
  git -C "$SRC_B" worktree add -q --detach "$DEVAGENT_TMP/ad hoc/b"
}
teardown() { devagent_test_teardown; }

# _guard_in <cwd> — the guard from <cwd>, projB resolved by the pointer
_guard_in() {
  run bash -c "cd '$1' || exit 98
for l in paths io config state active; do . '$LIB/'\$l.sh; done
type active_guard_scope >/dev/null || exit 99
active_resolve_project_try ''; active_guard_scope demo"
}

@test "#658 gitbash: from projA's linked worktree with projB resolved the guard dies naming projA" {
  _guard_in "$DEVAGENT_TMP/ad hoc/a"
  [ "$status" -eq 1 ] || { echo "rc=$status: $output"; false; }
  [[ "$output" == *"SCOPE MISMATCH"* ]]
  [[ "$output" == *"inside project '$TEST_PROJECT'"* ]]
}

@test "#658 gitbash: from projB's linked worktree the guard is silent" {
  _guard_in "$DEVAGENT_TMP/ad hoc/b"
  [ "$status" -eq 0 ] || { echo "rc=$status: $output"; false; }
  [ -z "$output" ] || { echo "$output"; false; }
}
