#!/usr/bin/env bats
# tests/issue-context.bats — #751: scripts/issue-context.sh, the one command a
# model-run step takes its issue's tree, branch, baseline and pending review
# comments from. The two tests that compare a path's spelling are in
# tests/issue-context-gitbash.bats, which CI also runs under Git Bash.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/hold-fixture'
load 'lib/issue-context-fixture'
. "${BATS_TEST_DIRNAME}/lib/printed-command.bash"

SHA7=7777777777777777777777777777777777777777
SHA8=8888888888888888888888888888888888888888

# _failed <rc>: the last run exited <rc> with nothing on stdout.
# shellcheck disable=SC2154
_failed() { [[ "$status" -eq "$1" && -z "$output" ]] || { echo "rc=$status (want $1) out=$output err=$stderr" >&2; return 1; }; }

# _tbl <key> <text>: a string in Issue-7's own state table.
_tbl() { _tset "context.Issue-7.$1" "\"$2\""; }

@test "issue-context: no worktree prints source_dir, and the shared issue's own top-level values" {
  _tset branch '"fix/7-top"'
  _tset baseline_sha "\"$SHA7\""
  _ic toy Issue-7
  _ok
  [ "$(_val tree)" = "$SRC" ]
  [ "$(_val branch)" = fix/7-top ]
  [ "$(_val baseline_sha)" = "$SHA7" ]
}

@test "issue-context: a stale worktree_path refuses, naming it" {
  _tbl branch fix/7; _tbl baseline_sha "$SHA7"
  _tbl worktree_path "$BATS_TEST_TMPDIR/gone-wt"
  _ic toy Issue-7
  _failed 1
  [[ "$stderr" == *"gone-wt"* ]]
}

@test "issue-context: the shared slot names another issue" {
  _tset active_issue '"Issue-8"'
  _tset branch '"fix/8"'
  _tset baseline_sha "\"$SHA8\""
  _tset pending_comments_file '"/eight.md"'
  _tbl branch fix/7; _tbl baseline_sha "$SHA7"; _tbl pending_comments_file /seven.md
  local want
  want="tree=$SRC"$'\n'"branch=fix/7"$'\n'"baseline_sha=$SHA7"$'\n'"pending_comments_file=/seven.md"
  _ic toy Issue-7
  _ok
  [ "$output" = "$want" ] || { echo "out=$output" >&2; return 1; }
  export DEVAGENT_ACTIVE_ISSUE=Issue-8
  _ic toy Issue-7
  _ok
  [ "$output" = "$want" ] || { echo "pinned: out=$output" >&2; return 1; }
}

@test "issue-context: before the branch step both are empty" {
  _tbl branch fix/7; _tbl baseline_sha "$SHA7"
  local g
  for g in ' ' '~' '-' none; do
    _ck "$g"
    _ic toy Issue-7
    _ok || { echo "glyph [$g]" >&2; return 1; }
    grep -qx 'branch=' <<< "$output" || { echo "glyph [$g]: $output" >&2; return 1; }
    grep -qx 'baseline_sha=' <<< "$output" || { echo "glyph [$g]: $output" >&2; return 1; }
  done
}

@test "issue-context: a later block with a pending branch row is before the branch step" {
  _tbl branch fix/7; _tbl baseline_sha "$SHA7"; _tbl pending_comments_file /seven.md
  printf '%s\n' '# Issue-7' '' '## Revision 1' '' '- [x]  2. draft' '- [x]  8. branch' \
    '' '## Revision 2' '' '- [ ]  2. draft' '- [ ]  8. branch' '' '## Log' > "$CK"
  _ic toy Issue-7
  _ok
  [ -z "$(_val branch)" ]
  [ -z "$(_val baseline_sha)" ]
  [ "$(_val pending_comments_file)" = /seven.md ]
}

@test "issue-context: branch step done, no context table, another issue active" {
  _tset active_issue '"Issue-8"'
  _tset branch '"fix/8"'
  _tset baseline_sha "\"$SHA8\""
  _ic toy Issue-7
  _failed 3
  [[ "$stderr" == *"state has no branch and no baseline_sha"* ]]
  [ "$(grep -c '^  fix: ' <<< "$stderr")" -eq 2 ]
}

@test "issue-context: branch step done, one key empty" {
  _tset active_issue '"Issue-8"'
  _tbl branch fix/7
  _ic toy Issue-7
  _failed 3
  [[ "$stderr" == *"state has no baseline_sha"* ]]
  [[ "$stderr" != *"has no branch"* ]]
  [ "$(grep -c '^  fix: ' <<< "$stderr")" -eq 1 ]
  _tbl branch ''
  _tbl baseline_sha "$SHA7"
  _ic toy Issue-7
  _failed 3
  [[ "$stderr" == *"state has no branch"* ]]
  [[ "$stderr" != *"no baseline_sha"* ]]
  [ "$(grep -c '^  fix: ' <<< "$stderr")" -eq 1 ]
}

@test "issue-context: an unparseable state file refuses" {
  printf 'active_issue = "Issue-7\n[[[\n' > "$DA_HOME/state/toy.toml"
  _ic toy Issue-7
  _failed 1
  [[ "$stderr" == *unparseable* ]]
}

@test "issue-context: usage, and what cannot be resolved" {
  _tbl branch fix/7; _tbl baseline_sha "$SHA7"
  _ic; _failed 2
  _ic toy; _failed 2
  _ic toy Issue-7 more; _failed 2
  _ic toy ../x; _failed 2
  _ic toy 7; _failed 2
  [[ "$stderr" == *"usage: issue-context.sh <project> <Issue-N>"* ]]
  _ic nope Issue-7; _failed 1
  _ic toy Issue-9; _failed 1
  # The same call with a real issue passes, so the refusals above are the input's.
  _ic toy Issue-7; _ok
}

@test "issue-context: writes nothing" {
  _tbl branch fix/7; _tbl baseline_sha "$SHA7"
  local before; before="$(_snap)"
  _ic toy Issue-7; _ok
  [ "$(_snap)" = "$before" ]
  _tbl baseline_sha ''
  before="$(_snap)"
  _ic toy Issue-7; _failed 3
  [ "$(_snap)" = "$before" ]
  _tbl worktree_path "$BATS_TEST_TMPDIR/gone-wt"
  before="$(_snap)"
  _ic toy Issue-7; _failed 1
  [ "$(_snap)" = "$before" ]
}

@test "issue-context: output is four lines in order" {
  _tbl branch fix/7; _tbl baseline_sha "$SHA7"
  _ic toy Issue-7
  _ok
  [ "$(sed 's/=.*//' <<< "$output" | tr '\n' ' ')" = "tree branch baseline_sha pending_comments_file " ]
}

@test "issue-context: the printed baseline remedy works" {
  _repo "$SRC"
  _git "$SRC" branch base
  _git "$SRC" checkout -q -b fix/7
  printf 'b\n' >> "$SRC/f"; _git "$SRC" commit -q -am two
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.toy.default_baseline '"base"'
  _tset branch '"fix/7"'
  _ic toy Issue-7
  _failed 3
  run run_printed "$stderr" 'bash .*rebaseline\.sh .*'
  [ "$status" -eq 0 ] || { echo "remedy: $output" >&2; return 1; }
  _ic toy Issue-7
  _ok
  [ "$(_val baseline_sha)" = "$C1" ]
}

@test "issue-context: with both missing, the two remedies work in the printed order" {
  _repo "$SRC"
  _git "$SRC" branch base
  _git "$SRC" checkout -q -b fix/7
  printf 'b\n' >> "$SRC/f"; _git "$SRC" commit -q -am two
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.toy.default_baseline '"base"'
  _ic toy Issue-7
  _failed 3
  [[ "$stderr" == *"].branch in "*"  fix: then bash "* ]] || { echo "$stderr" >&2; return 1; }
  local fixes="$stderr"
  _tbl branch fix/7
  run run_printed "$fixes" 'bash .*rebaseline\.sh .*'
  [ "$status" -eq 0 ] || { echo "remedy: $output" >&2; return 1; }
  _ic toy Issue-7
  _ok
  [ "$(_val baseline_sha)" = "$C1" ]
}

@test "issue-context: a held issue is answered, where redraft.sh --tree refuses" {
  _tbl branch fix/7; _tbl baseline_sha "$SHA7"
  _question_stuck improve 5
  run "$PLUGIN_ROOT/scripts/redraft.sh" toy Issue-7 --tree
  [ "$status" -eq 12 ] || { echo "rc=$status $output" >&2; return 1; }
  _ic toy Issue-7
  _ok
  [ "$(_val baseline_sha)" = "$SHA7" ]
}

@test "issue-context: the missing-branch remedy names the state file and the tree's branch" {
  _repo "$SRC"
  _git "$SRC" checkout -q -b fix/7
  _tset baseline_sha "\"$SHA7\""
  _ic toy Issue-7
  _failed 3
  [[ "$stderr" == *"  fix: set [context.Issue-7].branch in $DA_HOME/state/toy.toml to the issue's branch; the tree is on: fix/7"* ]]
  _git "$SRC" checkout -q --detach
  _ic toy Issue-7
  _failed 3
  [[ "$stderr" == *"the tree is on: (detached)"* ]]
}
