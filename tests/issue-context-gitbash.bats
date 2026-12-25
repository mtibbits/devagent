#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/issue-context-gitbash.bats — #751: the two issue-context.sh tests that
# compare a printed path, tagged so CI also runs them under real Git Bash, where a
# recorded path reads back in its C:/ form. The rest is in tests/issue-context.bats.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'

IC="$PLUGIN_ROOT/scripts/issue-context.sh"

setup() {
  setup_tmp_devagent_home
  _toy
  _ck x
}
teardown() { teardown_tmp_devagent_home; }

# _ck <glyph|none>: Issue-7's checklist, one revision block whose `branch` row
# carries that glyph; `none` leaves the row out.
_ck() {
  {
    printf '%s\n' '# Issue-7 — Workflow checklist' '' '## Revision 1' '' '- [x]  0. pull' '- [x]  2. draft'
    [ "$1" = none ] || printf -- '- [%s]  8. branch\n' "$1"
    printf '%s\n' '- [ ]  9. implement' '' '## Log'
  } > "$CK"
}

_git() { git -C "$1" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "${@:2}"; }

# _repo <dir>: a git repo there with one commit, C1.
_repo() {
  mkdir -p "$1"
  _git "$1" init -q
  printf 'a\n' > "$1/f"; _git "$1" add f; _git "$1" commit -q -m one
  C1="$(_git "$1" rev-parse HEAD)"
}

_ic() { run --separate-stderr "$IC" "$@"; }

# _val <key>: that key's value in the last run's output.
_val() { sed -n "s/^$1=//p" <<< "$output"; }

# _ok: the last run exited 0 and said nothing on stderr.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
_ok() { [[ "$status" -eq 0 && -z "$stderr" ]] || { echo "rc=$status out=$output err=$stderr" >&2; return 1; }; }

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
