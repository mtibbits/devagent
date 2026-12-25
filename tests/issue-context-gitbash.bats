#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/issue-context-gitbash.bats — #751: the two issue-context.sh tests that
# compare a printed path, tagged so CI also runs them under real Git Bash, where a
# recorded path reads back in its C:/ form. The rest is in tests/issue-context.bats.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/issue-context-fixture'

# _worktree <dir>: a linked worktree there on branch fix/7, recorded for Issue-7.
_worktree() {
  _repo "$SRC"
  _git "$SRC" worktree add -q -b fix/7 "$1"
  _tset context.Issue-7.branch '"fix/7"'
  _tset context.Issue-7.baseline_sha "\"$C1\""
  _tset context.Issue-7.worktree_path "\"$1\""
}

@test "issue-context: a worktree issue prints the worktree" {
  _worktree "$BATS_TEST_TMPDIR/wt"
  _ic toy Issue-7
  _ok
  [ "$(_val tree)" = "$(_native "$BATS_TEST_TMPDIR/wt")" ] || { echo "out=$output" >&2; return 1; }
  [ "$(_val tree)" != "$SRC" ]
  [ "$(_val branch)" = fix/7 ]
  [ "$(_val baseline_sha)" = "$C1" ]
}

@test "issue-context: a tree path with a space round-trips" {
  _worktree "$BATS_TEST_TMPDIR/w t"
  _ic toy Issue-7
  _ok
  [ "$(_val tree)" = "$(_native "$BATS_TEST_TMPDIR/w t")" ] || { echo "out=$output" >&2; return 1; }
  [ "$(git -C "$(_val tree)" rev-parse --abbrev-ref HEAD)" = fix/7 ]
}
