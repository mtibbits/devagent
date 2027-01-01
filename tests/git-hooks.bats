#!/usr/bin/env bats
# #250: the opt-in pre-push hook mirrors the CI SC2314 bats gate
# (.github/workflows/shellcheck.yml) so a vacuous `! cmd` bats assertion is
# caught locally before a push, not after.
#
# Fixtures are written with printf (NOT heredocs and NOT literal leading `@test`
# lines) so bats' own preprocessor does not mistake the fixture bodies for real
# tests in this file. Every real assertion here uses `run …; [ "$status" -ne 0 ]`,
# so tests/git-hooks.bats is itself SC2314-clean.
#
# Run with no arguments, the hook checks every tests/*.bats in the working tree:
# the #250 tests call it that way. The #1367 tests make real pushes to a bare
# repository, because what the hook lints now depends on the lines git feeds it.

load 'lib/bats-helpers'

setup() {
  HOOK="$PLUGIN_ROOT/.githooks/pre-push"
  INSTALLER="$PLUGIN_ROOT/scripts/install-git-hooks.sh"
  REPO="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$REPO/tests"
  git -C "$REPO" init -q
}

@test "#250: pre-push hook blocks a new vacuous '!' bats assertion (SC2314)" {
  printf '#!/usr/bin/env bats\n@test "x" { ! grep -q nope /dev/null; }\n' \
    > "$REPO/tests/bad.bats"
  run bash -c "cd '$REPO' && '$HOOK' < /dev/null"
  [ "$status" -ne 0 ]
  [[ "$output" == *"SC2314"* ]]
}

@test "#250: pre-push hook passes a clean tests/*.bats tree" {
  printf '#!/usr/bin/env bats\n@test "x" { run grep -q nope /dev/null; [ "$status" -ne 0 ]; }\n' \
    > "$REPO/tests/good.bats"
  run bash -c "cd '$REPO' && '$HOOK' < /dev/null"
  [ "$status" -eq 0 ]
}

@test "#250: pre-push hook is SC2314-specific (a non-SC2314 finding does not block)" {
  # Unquoted $foo trips SC2086, NOT SC2314 — the gate must ignore it.
  printf '#!/usr/bin/env bats\n@test "x" { foo=bar; echo $foo; }\n' \
    > "$REPO/tests/other.bats"
  run bash -c "cd '$REPO' && '$HOOK' < /dev/null"
  [ "$status" -eq 0 ]
}

@test "#250: pre-push hook refuses to pass when shellcheck cannot emit SC2314 (too old)" {
  printf '#!/usr/bin/env bats\n@test "x" { run true; [ "$status" -eq 0 ]; }\n' \
    > "$REPO/tests/good.bats"
  _old_shellcheck
  run bash -c "cd '$REPO' && PATH='$OLD_SC:$PATH' '$HOOK' origin file:///dev/null < /dev/null"
  [ "$status" -ne 0 ]
  [[ "$output" == *"SC2314"* ]]
}

@test "#250: pre-push hook exits 0 when there are no tests/*.bats files" {
  rm -rf "$REPO/tests"
  run bash -c "cd '$REPO' && '$HOOK' < /dev/null"
  [ "$status" -eq 0 ]
}

@test "#250: install-git-hooks.sh points core.hooksPath at .githooks" {
  cp -r "$PLUGIN_ROOT/.githooks" "$REPO/.githooks"
  cp "$INSTALLER" "$REPO/install-git-hooks.sh"
  run bash -c "cd '$REPO' && bash install-git-hooks.sh"
  [ "$status" -eq 0 ]
  [ "$(git -C "$REPO" config core.hooksPath)" = ".githooks" ]
}

# ---- #1367: the hook lints only the bats files a push changes ------------------------
# Real pushes to a bare repository: git hands the hook its two arguments and one line
# for each ref. A counting shellcheck stub records what the hook passed to shellcheck,
# so "none linted" is read from a log and not inferred from an exit status.

_ZERO=0000000000000000000000000000000000000000
_THREE=$'tests/a.bats\ntests/b.bats\ntests/sp ace.bats'

_bad()  { printf '#!/usr/bin/env bats\n@test "x" { ! grep -q nope /dev/null; }\n' > "$1"; }
_good() { printf '#!/usr/bin/env bats\n@test "%s" { run grep -q nope /dev/null; [ "$status" -ne 0 ]; }\n' "${2:-x}" > "$1"; }
_commit() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; }
_readme() { printf '%s\n' "$2" >> "$1/README" && _commit "$1" "$2"; }
_remote_sha() { git -C "$ORIGIN" rev-parse -q --verify "refs/heads/$1" 2>/dev/null || true; }

# $REPO on `main` with the hook enabled and a bare `origin` that already has `main`.
# tests/sub/nested.bats is BAD on purpose: the hook's glob is not recursive, so a
# test that lints it has crossed a `/`.
_push_fixture() {
  ORIGIN="$BATS_TEST_TMPDIR/origin.git"
  git init -q --bare "$ORIGIN"
  git -C "$REPO" symbolic-ref HEAD refs/heads/main
  git -C "$REPO" config user.name tester
  git -C "$REPO" config user.email tester@example.invalid
  git -C "$REPO" config core.hooksPath "$PLUGIN_ROOT/.githooks"
  git -C "$REPO" remote add origin "$ORIGIN"
  mkdir -p "$REPO/tests/sub"
  printf 'readme\n' > "$REPO/README"
  _good "$REPO/tests/a.bats"
  _good "$REPO/tests/b.bats"
  _good "$REPO/tests/sp ace.bats"
  _bad "$REPO/tests/sub/nested.bats"
  _commit "$REPO" base
  git -C "$REPO" push -q --no-verify origin main
}

# A shellcheck that logs `call` for each run and `file <arg>` for each tests/ argument,
# then runs the real one (resolved before PATH changes).
_count_shellcheck() {
  local real stub="$BATS_TEST_TMPDIR/scstub"
  real="$(command -v shellcheck)"
  SC_LOG="$BATS_TEST_TMPDIR/sc.log"
  : > "$SC_LOG"
  mkdir -p "$stub"
  printf '#!/usr/bin/env bash\necho call >> "%s"\nfor a in "$@"; do case "$a" in tests/*) echo "file $a" >> "%s" ;; esac; done\nexec "%s" "$@"\n' \
    "$SC_LOG" "$SC_LOG" "$real" > "$stub/shellcheck"
  chmod +x "$stub/shellcheck"
  export PATH="$stub:$PATH"
}
_linted() { sed -n 's/^file //p' "$SC_LOG" | sort; }
_reset_log() { : > "$SC_LOG"; }

# A shellcheck too old to emit SC2314, in $OLD_SC. The caller puts it on PATH.
_old_shellcheck() {
  OLD_SC="$BATS_TEST_TMPDIR/stub"
  mkdir -p "$OLD_SC"
  printf '#!/usr/bin/env bash\necho "ShellCheck 0.8.0"\nexit 0\n' > "$OLD_SC/shellcheck"
  chmod +x "$OLD_SC/shellcheck"
}

# Exactly one call (the hook's self-test, which shows the stub was the shellcheck the
# hook used) and no tests/ file.
_none_linted() {
  [ "$(grep -c '^call$' "$SC_LOG")" -eq 1 ] || { echo "shellcheck log: $(cat "$SC_LOG")"; return 1; }
  [ -z "$(_linted)" ] || { echo "linted: $(_linted)"; return 1; }
}

# _refused <branch> <remote sha before the push, or empty> <file>
_refused() {
  [ "$status" -ne 0 ] || { echo "not refused: $output"; return 1; }
  [ "$(_remote_sha "$1")" = "$2" ] || { echo "remote $1 moved"; return 1; }
  [[ "$output" == *"vacuous bats '!' assertion(s) found"* ]] || { echo "no refusal text: $output"; return 1; }
  [[ "$output" == *"$3:"* ]] || { echo "$3 not named: $output"; return 1; }
}

# _passed <branch>: the push succeeded and the remote branch is the local one.
_passed() {
  [ "$status" -eq 0 ] || { echo "push failed: $output"; return 1; }
  [ "$(_remote_sha "$1")" = "$(git -C "$REPO" rev-parse "$1")" ] || { echo "remote $1 is not the pushed commit"; return 1; }
}

# Give origin's <branch> a commit that $REPO does not have.
_move_remote() {
  local c
  c="$(git -C "$ORIGIN" -c user.name=other -c user.email=other@example.invalid \
    commit-tree -p "refs/heads/$1" -m "moved on the remote" "refs/heads/$1^{tree}")" || return 1
  git -C "$ORIGIN" update-ref "refs/heads/$1" "$c"
}

# _bad_branch <branch> <file>: a branch off main whose one commit makes tests/<file>
# bad. $REPO is back on main afterwards.
_bad_branch() {
  git -C "$REPO" checkout -q -b "$1" main
  _bad "$REPO/tests/$2"
  _commit "$REPO" "$1 is bad"
  git -C "$REPO" checkout -q main
}

# Run the hook as git does, with its two arguments, and <printf format> on stdin.
# Direct runs are for the tests that put a stub ahead on PATH: under `git push`, git's
# own directories can come before it.
_run_hook() {
  run bash -c "cd '$REPO' && printf '$1' | '$HOOK' origin '$ORIGIN'"
}

# A git that exits 1 for one subcommand and is the real git for the rest.
_git_failing() {
  local real
  real="$(command -v git)"
  GITSTUB="$BATS_TEST_TMPDIR/gitstub-$1"
  mkdir -p "$GITSTUB"
  printf '#!/usr/bin/env bash\nfor a in "$@"; do if [ "$a" = "%s" ]; then exit 1; fi; done\nexec "%s" "$@"\n' \
    "$1" "$real" > "$GITSTUB/git"
  chmod +x "$GITSTUB/git"
}

# _failing_git_lints <expected files> <git subcommand>...: `side` adds tests/only.bats.
# With each subcommand failing in turn, the hook is fed side's first push: it passes,
# and lints exactly the expected files.
_failing_git_lints() {
  local want="$1" tip sub
  shift
  _push_fixture
  _count_shellcheck
  git -C "$REPO" checkout -q -b side main
  _good "$REPO/tests/only.bats"
  _commit "$REPO" "side adds a file"
  git -C "$REPO" checkout -q main
  tip="$(git -C "$REPO" rev-parse side)"
  for sub in "$@"; do
    _reset_log
    _git_failing "$sub"
    PATH="$GITSTUB:$PATH" _run_hook "refs/heads/side $tip refs/heads/side $_ZERO\\n"
    [ "$status" -eq 0 ] || { echo "$sub: $output"; return 1; }
    [ "$(_linted)" = "$want" ] || { echo "$sub linted: $(_linted)"; return 1; }
  done
}

@test "#1367: a push that changes no bats file lints none" {
  _push_fixture
  _count_shellcheck
  _readme "$REPO" "readme only"
  run git -C "$REPO" push origin main
  _passed main
  _none_linted

  _reset_log
  _good "$REPO/tests/a.bats" edited
  _commit "$REPO" "edit a"
  run git -C "$REPO" push origin main
  _passed main
  [ "$(_linted)" = "tests/a.bats" ]
}

@test "#1367: an up-to-date push lints none" {
  _push_fixture
  _count_shellcheck
  run git -C "$REPO" push origin main
  [ "$status" -eq 0 ]
  _none_linted
}

@test "#1367: a bare ! in one bats file is refused and the file is named" {
  _push_fixture
  _count_shellcheck
  local before
  before="$(_remote_sha main)"
  _bad "$REPO/tests/sp ace.bats"
  _commit "$REPO" bad
  run git -C "$REPO" push origin main
  _refused main "$before" "tests/sp ace.bats"
  [ "$(_linted)" = "tests/sp ace.bats" ]
}

@test "#1367: the first push of a new branch" {
  _push_fixture
  _count_shellcheck
  git -C "$REPO" checkout -q -b docs
  _readme "$REPO" "docs branch"
  run git -C "$REPO" push origin docs
  _passed docs
  _none_linted

  _reset_log
  git -C "$REPO" checkout -q -b feat main
  _bad "$REPO/tests/a.bats"
  _commit "$REPO" bad
  run git -C "$REPO" push origin feat
  _refused feat "" "tests/a.bats"
  [ "$(_linted)" = "tests/a.bats" ]
}

@test "#1367: a push of several commits" {
  _push_fixture
  _count_shellcheck
  local before
  before="$(_remote_sha main)"
  _bad "$REPO/tests/a.bats"
  _commit "$REPO" bad
  _readme "$REPO" second
  _readme "$REPO" third
  run git -C "$REPO" push origin main
  _refused main "$before" "tests/a.bats"
  [ "$(_linted)" = "tests/a.bats" ]

  _reset_log
  _good "$REPO/tests/a.bats" fixed
  _commit "$REPO" fix
  run git -C "$REPO" push origin main
  _passed main
  [ "$(_linted)" = "tests/a.bats" ]
}

@test "#1367: a push of several refs reads each pushed commit" {
  _push_fixture
  _count_shellcheck
  git -C "$REPO" checkout -q -b ok main
  _readme "$REPO" "ok branch"
  _bad_branch bad only.bats
  run git -C "$REPO" push origin ok bad
  _refused bad "" "tests/only.bats"

  _reset_log
  git -C "$REPO" checkout -q -b d1 main
  _readme "$REPO" "d1 branch"
  git -C "$REPO" checkout -q -b d2 main
  _readme "$REPO" "d2 branch"
  git -C "$REPO" checkout -q main
  run git -C "$REPO" push origin d1 d2
  _passed d1
  _passed d2
  _none_linted
}

@test "#1367: two refs that change the same file are each read" {
  _push_fixture
  _count_shellcheck
  git -C "$REPO" checkout -q -b ok main
  _good "$REPO/tests/a.bats" "ok edit"
  _commit "$REPO" "ok edit"
  _bad_branch bad a.bats
  run git -C "$REPO" push origin ok bad
  _refused bad "" "tests/a.bats"
}

@test "#1367: merges" {
  _push_fixture
  _count_shellcheck
  git -C "$REPO" checkout -q -b feat main
  _readme "$REPO" "feat branch"
  git -C "$REPO" push -q --no-verify origin feat
  git -C "$REPO" checkout -q main
  _good "$REPO/tests/b.bats" "main edit"
  _commit "$REPO" "main edit"
  git -C "$REPO" push -q --no-verify origin main
  git -C "$REPO" checkout -q feat
  git -C "$REPO" merge -q --no-edit main
  run git -C "$REPO" push origin feat
  _passed feat
  _none_linted

  # A merge commit that itself adds the bare `!`: neither parent has it.
  _reset_log
  git -C "$REPO" checkout -q main
  printf 'second main change\n' > "$REPO/OTHER"
  _commit "$REPO" "main again"
  git -C "$REPO" push -q --no-verify origin main
  git -C "$REPO" checkout -q feat
  git -C "$REPO" merge -q --no-commit --no-ff main
  _bad "$REPO/tests/a.bats"
  _commit "$REPO" "merge with a change of its own"
  local before
  before="$(_remote_sha feat)"
  run git -C "$REPO" push origin feat
  _refused feat "$before" "tests/a.bats"
}

@test "#1367: a remote commit missing from the clone checks every file" {
  _push_fixture
  _count_shellcheck
  _move_remote main
  _readme "$REPO" "local change"
  run git -C "$REPO" push --force origin main
  _passed main
  [ "$(_linted)" = "$_THREE" ]

  # A bad file the push does not touch: on both sides already, then the remote moves.
  _reset_log
  _bad "$REPO/tests/b.bats"
  _commit "$REPO" "bad, pushed earlier"
  git -C "$REPO" push -q --no-verify origin main
  _move_remote main
  _readme "$REPO" "another local change"
  local before
  before="$(_remote_sha main)"
  run git -C "$REPO" push --force origin main
  _refused main "$before" "tests/b.bats"
}

@test "#1367: a remote commit missing from the clone checks a ref that is not checked out" {
  _push_fixture
  _count_shellcheck
  git -C "$REPO" checkout -q -b other main
  _bad "$REPO/tests/extra.bats"
  _commit "$REPO" "bad, pushed earlier"
  git -C "$REPO" push -q --no-verify origin other
  _move_remote other
  _readme "$REPO" "local change"
  git -C "$REPO" checkout -q main
  local before
  before="$(_remote_sha other)"
  run git -C "$REPO" push --force origin other
  _refused other "$before" "tests/extra.bats"
}

@test "#1367: a new branch pushed to a URL checks every file" {
  _push_fixture
  _count_shellcheck
  git -C "$REPO" checkout -q -b viaurl
  _readme "$REPO" "pushed to a url"
  run git -C "$REPO" push "$ORIGIN" viaurl
  _passed viaurl
  [ "$(_linted)" = "$_THREE" ]
}

@test "#1367: refs that share files lint each file once" {
  _push_fixture
  _count_shellcheck
  git -C "$REPO" branch r1 main
  git -C "$REPO" branch r2 main
  run git -C "$REPO" push "$ORIGIN" r1 r2
  _passed r1
  _passed r2
  [ "$(_linted)" = "$_THREE" ]
}

@test "#1367: input the hook cannot read checks every file" {
  _push_fixture
  _count_shellcheck
  local blob input
  blob="$(git -C "$REPO" rev-parse main:README)"
  for input in \
    'not a ref line\n' \
    'not a ref line' \
    "refs/heads/main  refs/heads/main $_ZERO\\n" \
    "refs/tags/blobtag $blob refs/tags/blobtag $_ZERO\\n"; do
    _reset_log
    _run_hook "$input"
    [ "$status" -eq 0 ] || { echo "input '$input': $output"; return 1; }
    [ "$(_linted)" = "$_THREE" ] || { echo "input '$input' linted: $(_linted)"; return 1; }
  done
}

@test "#1367: a failing rev-list or diff-tree checks every file of the pushed commit" {
  _failing_git_lints $'tests/a.bats\ntests/b.bats\ntests/only.bats\ntests/sp ace.bats' rev-list diff-tree
}

@test "#1367: a pushed commit that cannot be read checks the working tree" {
  _failing_git_lints "$_THREE" read-tree ls-files checkout-index
}

@test "#1367: a push with literal pathspecs is still checked" {
  # Git passes the option to the hook as GIT_LITERAL_PATHSPECS. Magit sets it on every push.
  _push_fixture
  local before
  before="$(_remote_sha main)"
  _bad "$REPO/tests/a.bats"
  _commit "$REPO" bad
  run git -C "$REPO" --literal-pathspecs push origin main
  _refused main "$before" "tests/a.bats"
}

@test "#1367: a relative TMPDIR does not hide a finding" {
  _push_fixture
  _bad_branch side a.bats
  mkdir "$REPO/reltmp"
  TMPDIR=reltmp _run_hook "refs/heads/side $(git -C "$REPO" rev-parse side) refs/heads/side $_ZERO\\n"
  [ "$status" -ne 0 ] || { echo "passed: $output"; return 1; }
  [[ "$output" == *"tests/a.bats:"* ]] || { echo "not named: $output"; return 1; }
  [ -z "$(ls -A "$REPO/reltmp")" ] || { echo "left behind: $(ls -A "$REPO/reltmp")"; return 1; }
}

@test "#1367: a pushed bats file that shellcheck cannot open checks the working tree" {
  # Only tests/*.bats is taken from the pushed commit, so there the link leads nowhere.
  _push_fixture
  local before
  before="$(_remote_sha main)"
  mkdir "$REPO/lib"
  _bad "$REPO/lib/real.bash"
  ln -s ../lib/real.bash "$REPO/tests/link.bats"
  _commit "$REPO" "a link to a bad file"
  run git -C "$REPO" push origin main
  _refused main "$before" "tests/link.bats"
}

@test "#1367: a readable ref and an unreadable line are both checked, in either order" {
  _push_fixture
  _count_shellcheck
  _bad_branch side a.bats
  # The working tree has a finding of its own, in a file the ref does not touch, so
  # each half of the check is visible in the output.
  _bad "$REPO/tests/b.bats"
  local tip ref input
  tip="$(git -C "$REPO" rev-parse side)"
  ref="refs/heads/side $tip refs/heads/side $_ZERO"
  for input in "$ref\\nnot a ref line\\n" "not a ref line\\n$ref\\n"; do
    _reset_log
    _run_hook "$input"
    [ "$status" -ne 0 ] || { echo "input '$input' passed: $output"; return 1; }
    [[ "$output" == *"tests/a.bats:"* ]] || { echo "the ref was not checked: $output"; return 1; }
    [[ "$output" == *"tests/b.bats:"* ]] || { echo "the working tree was not checked: $output"; return 1; }
    [ "$(_linted)" = $'tests/a.bats\ntests/a.bats\ntests/b.bats\ntests/sp ace.bats' ] \
      || { echo "input '$input' linted: $(_linted)"; return 1; }
  done
}

@test "#1367: deleting a bats file passes" {
  _push_fixture
  _count_shellcheck
  git -C "$REPO" rm -q tests/b.bats
  _commit "$REPO" "delete b"
  run git -C "$REPO" push origin main
  _passed main
  _none_linted

  _reset_log
  git -C "$REPO" rm -q "tests/sp ace.bats"
  _good "$REPO/tests/a.bats" edited
  _commit "$REPO" "delete one, edit another"
  run git -C "$REPO" push origin main
  _passed main
  [ "$(_linted)" = "tests/a.bats" ]
}

@test "#1367: deleting a remote branch passes" {
  _push_fixture
  _count_shellcheck
  git -C "$REPO" push -q --no-verify origin main:gone
  run git -C "$REPO" push origin :gone
  [ "$status" -eq 0 ]
  [ -z "$(_remote_sha gone)" ]
  _none_linted

  _reset_log
  git -C "$REPO" push -q --no-verify origin main:gone
  _bad_branch bad a.bats
  run git -C "$REPO" push origin :gone bad
  _refused bad "" "tests/a.bats"
  [ -n "$(_remote_sha gone)" ]
}

@test "#1367: a push from a linked worktree reads that branch" {
  _push_fixture
  _count_shellcheck
  local wt="$BATS_TEST_TMPDIR/wt"
  git -C "$REPO" worktree add -q -b wtb "$wt" main
  _bad "$wt/tests/a.bats"
  _commit "$wt" bad
  run git -C "$wt" push origin wtb
  _refused wtb "" "tests/a.bats"
  [ "$(_linted)" = "tests/a.bats" ]
  [ -z "$(git -C "$REPO" status --porcelain)" ]
  [ -z "$(git -C "$wt" status --porcelain)" ]
}

@test "#1367: a push from a tree with no bats files still reads the pushed ref" {
  _push_fixture
  _count_shellcheck
  _bad_branch bad a.bats
  git -C "$REPO" checkout -q --orphan empty
  git -C "$REPO" rm -rqf .
  printf 'nothing here\n' > "$REPO/NOTE"
  _commit "$REPO" "no tests at all"
  [ -z "$(find "$REPO" -path "$REPO/.git" -prune -o -name '*.bats' -print)" ]
  run git -C "$REPO" push origin bad
  _refused bad "" "tests/a.bats"
}

@test "#1367: a push that changes no bats file is refused when shellcheck is too old" {
  _push_fixture
  _old_shellcheck
  local before
  _readme "$REPO" "readme only"
  before="$(_remote_sha main)"
  run env PATH="$OLD_SC:$PATH" git -C "$REPO" push origin main
  [ "$status" -ne 0 ]
  [[ "$output" == *"does not emit SC2314"* ]]
  [ "$(_remote_sha main)" = "$before" ]
}

@test "#1367: a push that changes no bats file is refused when shellcheck is missing" {
  _push_fixture
  local base tip
  base="$(git -C "$REPO" rev-parse main)"
  _readme "$REPO" "readme only"
  tip="$(git -C "$REPO" rev-parse main)"
  load 'lib/doctor-harness'
  curated_path_without shellcheck
  if command -v shellcheck; then false; fi
  _run_hook "refs/heads/main $tip refs/heads/main $base\\n"
  [ "$status" -ne 0 ]
  [[ "$output" == *"shellcheck not found"* ]]
}
