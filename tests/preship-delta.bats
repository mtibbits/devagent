#!/usr/bin/env bats
# tests/preship-delta.bats — #1241 Task 3: `preship-preflight.sh mode`, the mode
# decider. It prints `delta` and the bound report's path, or `full <reason>`,
# logs one mode line, and on delta writes <issue-dir>/.preship-delta (version 1).
# Real throwaway git repos, as merge-forward.bats: a bare `origin`, an upstream
# working clone that advances it, and the test project's SOURCE_DIR on the issue
# branch. _passed builds each fixture with the real pin, verdict and record, so
# the record is the scripts' own; _moved then runs the command's order up to the
# decider: pin, supersede (intent.md answer Q1).
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
load 'helpers/common'
bats_require_minimum_version 1.5.0

setup() {
    devagent_test_setup
    export ORIGIN="$DEVAGENT_TMP/origin.git" UPWC="$DEVAGENT_TMP/upstream-wc"
    export CFG="$HOME/.claude/devagent/config.toml"
    export STATE="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    export ISSUE_DIR="$DEVDOC_DIR/Issue-1"
    export CL="$ISSUE_DIR/checklist.md"
    export PVH="$DEVAGENT_ROOT/scripts/preship-verified-head.sh"
    export PF="$DEVAGENT_ROOT/scripts/preship-preflight.sh"
    # supersede's preflight state and the decider's work files stay in the fixture
    export TMPDIR="$DEVAGENT_TMP/tmp"
    mkdir -p "$TMPDIR"
    export DEVAGENT_DATE_OVERRIDE=2026-07-09
    D="$DEVAGENT_TMP/delta"
    git -c init.defaultBranch=main init -q --bare "$ORIGIN"
    ( cd "$SOURCE_DIR" \
      && printf 'one\ntwo\nthree\n' > shared.txt \
      && git add shared.txt && git commit -q -m shared \
      && git remote add origin "$ORIGIN" \
      && git push -q origin main \
      && git fetch -q origin \
      && git checkout -q -b feat/1-x \
      && mkdir src tests \
      && printf '@test "keeps its state" { true; }\n' > tests/keep.bats \
      && printf '@test "moves" { true; }\n' > tests/moves.bats \
      && echo tool > src/tool.sh && echo other > src/other.sh \
      && printf 'one\ntwo-branch\nthree\n' > shared.txt \
      && git add -A && git commit -q -m f1 )
    git clone -q -b main "$ORIGIN" "$UPWC"
    git -C "$UPWC" config user.email up@example.com
    git -C "$UPWC" config user.name Upstream
    C0="$(git -C "$SOURCE_DIR" rev-parse main)"
    devagent_state_set "$STATE" branch "feat/1-x"
    devagent_state_set "$STATE" baseline_sha "$C0"
    printf '# Issue-1 MR\n\nA change.\n\n## Evidence\nsuite: 1/1 bats\n' > "$ISSUE_DIR/mr.md"
    printf '\n[project.%s.preship]\ndelta = true\n' "$TEST_PROJECT" >> "$CFG"
}
teardown() { devagent_test_teardown; }

# ---- the fixture -----------------------------------------------------------------

# The stamp a dispatch gets when no tier is configured (rung 1's rc 3 row).
MODEL='agent-default (preship-verifier)'
# The bound report's sections 1 and 2; a leg sets them before _passed. The default
# holds one criterion in the three-line form, whose test file no leg touches
# unless it says so: every delta leg has something to carry.
S1='### AC1. The tool keeps its state
PASS.
tests: tests/keep.bats::keeps its state'
S2='No blocking findings.'

_head() { git -C "$SOURCE_DIR" rev-parse HEAD; }
_sha() { sha256sum < "$1" | cut -c1-64; }

# _report <pinned-head> [model] [tree] [verdict]: write preship.md, five sections.
_report() {
    local st=PASS
    [ "${4:-PASS}" = PASS ] || st=FAIL
    {
        printf 'context: subagent\nmodel: %s\n# Preship verification: Issue-1\n\n' "${2:-$MODEL}"
        printf '## 1. Acceptance criteria executed: %s\n\n%s\n\n' "$st" "$S1"
        printf '## 2. Findings applied and committed: PASS\n\n%s\n\n' "$S2"
        printf '## 3. Push preview: PASS\nClean.\n\n## 4. Evidence cross-check: PASS\nGreen.\n\n'
        printf '## 5. Spec-touch: PASS\nMatches.\n\n'
        printf 'Pinned head: %s\nTree at end: %s\nVerdict: %s\n' "$1" "${3:-clean}" "${4:-PASS}"
    } > "$ISSUE_DIR/preship.md"
}

# _pvh <verb> [args]: the real preship-verified-head.sh, with the issue named.
_pvh() { local verb="$1"; shift; bash "$PVH" "$verb" "$TEST_PROJECT" Issue-1 "$@" >/dev/null; }

# _passed [model] [tree]: a passing preship of HEAD by the real pin, verdict and
# record. Sets VH (the verified head) and REPORT_SHA (the bound report's sha256).
_passed() {
    _pvh pin
    _report "$(_head)" "${1:-$MODEL}" "${2:-clean}"
    _pvh verdict
    _pvh record
    VH="$(_head)"
    REPORT_SHA="$(_sha "$ISSUE_DIR/preship.md")"
}

# _moved [hhmmss]: the next run's steps before the decider, in the command's order
# (answer Q1): pin, then supersede. Sets PIN and REPORT_REL, where supersede puts
# the bound report.
_moved() {
    _pvh pin
    PIN="$(_head)"
    DEVAGENT_TIME_OVERRIDE="${1:-101112}" bash "$PF" supersede "$TEST_PROJECT" Issue-1 "$ISSUE_DIR" >/dev/null
    REPORT_REL="analysis/2026-07-09-${1:-101112}-preship-superseded.md"
}

_mode() { run --separate-stderr bash "$PF" mode "$TEST_PROJECT" Issue-1 "$ISSUE_DIR" "$@"; }

# _set <key> <value>: the issue's state key, written as the step scripts write it.
_set() {
    bash -c '
        set -euo pipefail
        DEVAGENT_ROOT="$1"
        for l in paths io config state active; do . "$DEVAGENT_ROOT/scripts/lib/$l.sh"; done
        state_ctx_set_many "$2" Issue-1 str "$3" "$4"
    ' _ "$DEVAGENT_ROOT" "$TEST_PROJECT" "$1" "$2"
}

# _fix <path> [content]: one commit on the issue branch that writes <path>.
_fix() {
    ( cd "$SOURCE_DIR" && mkdir -p "$(dirname -- "$1")" && printf '%s\n' "${2:-fix}" > "$1" \
      && git add -- "$1" && git commit -q -m "fix $1" )
}

# _upstream_commit <name>: advance origin's main by one new file; print its SHA.
_upstream_commit() {
    ( cd "$UPWC" && echo "$1" > "$1.txt" && git add "$1.txt" && git commit -q -m "$1" \
      && git push -q origin main && git rev-parse HEAD )
}

# _merge_forward: merge the current origin/main into the issue branch (clean).
_merge_forward() {
    ( cd "$SOURCE_DIR" && git fetch -q origin && git merge -q --no-edit origin/main )
}

# _merge_forward_as_is: merge origin/main and commit whatever git leaves.
_merge_forward_as_is() {
    ( cd "$SOURCE_DIR" && git fetch -q origin \
      && { git merge -q --no-edit origin/main >/dev/null 2>&1 || true; } \
      && git add -A && git commit -q --no-edit )
}

_rebaseline() {
    run "$DEVAGENT_ROOT/scripts/rebaseline.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# _gitwrap <subcommand> <rc>: GITWRAP, a DEVAGENT_GIT that prints nothing and
# exits <rc> for <subcommand>, and is git for every other call.
_gitwrap() {
    GITWRAP="$DEVAGENT_TMP/gitwrap"
    printf '%s\n' '#!/usr/bin/env bash' \
        "for a in \"\$@\"; do [ \"\$a\" != '$1' ] || exit $2; done" \
        'exec git "$@"' > "$GITWRAP"
    chmod +x "$GITWRAP"
}

# ---- what a run left ---------------------------------------------------------------

# _modelog: the messages of the log's `preship: mode ...` entries, in order.
_modelog() {
    grep -E '^- [0-9-]+ [0-9:]+  preship: mode ' "$CL" | sed -E 's/^- [0-9-]+ [0-9:]+  preship: //'
}
# _lastmode: the last mode line's message.
_lastmode() { _modelog | tail -n 1; }

# _full <reason> [n]: the run printed exactly `full <reason>` and exited 0, left
# no .preship-delta, and logged the test's <n>th mode line (default: its first and
# only one), `mode full (<reason>)`.
_full() {
    [ "$status" -eq 0 ] || { printf 'status %s\nstdout: %s\nstderr: %s\n' "$status" "$output" "$stderr"; return 1; }
    [ "$output" = "full $1" ] || { printf 'got:  %s\nwant: full %s\nstderr: %s\n' "$output" "$1" "$stderr"; return 1; }
    [ ! -e "$ISSUE_DIR/.preship-delta" ] || { echo ".preship-delta was left"; return 1; }
    [ "$(_modelog | wc -l)" -eq "${2:-1}" ] || { echo "mode lines:"; _modelog; return 1; }
    [ "$(_lastmode)" = "mode full ($1)" ] || { echo "mode lines:"; _modelog; return 1; }
}

# _delta [n]: the run printed `delta` and the bound report's path and exited 0,
# that path holds the recorded report, .preship-delta exists, and the test's <n>th
# mode line (default: its first and only one) is a `mode delta` one.
_delta() {
    [ "$status" -eq 0 ] || { printf 'status %s\nstdout: %s\nstderr: %s\n' "$status" "$output" "$stderr"; return 1; }
    [ "$output" = "delta"$'\n'"report $REPORT_REL" ] || { printf 'got:\n%s\nstderr: %s\n' "$output" "$stderr"; return 1; }
    [ "$(_sha "$ISSUE_DIR/$REPORT_REL")" = "$REPORT_SHA" ]
    [ -f "$ISSUE_DIR/.preship-delta" ]
    [ "$(_modelog | wc -l)" -eq "${1:-1}" ] || { echo "mode lines:"; _modelog; return 1; }
    [[ "$(_lastmode)" == "mode delta ("* ]] || { echo "mode lines:"; _modelog; return 1; }
}

# _split: read .preship-delta as version 1 says and write its parts to $D.head (the
# six lines after the version line), $D.carry (the K carry lines), $D.changes (the
# N paths, NUL-ended) and $D.idir (the M issue-directory paths, NUL-ended). Fails
# on any other shape: a count that does not match, bytes after the last list.
_split() {
    python3 - "$ISSUE_DIR/.preship-delta" "$D" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
out = sys.argv[2]
head = data.split(b"\n", 7)
assert len(head) == 8, "fewer than seven lines"
assert head[0] == b"preship-delta 1", head[0]
pairs = [line.split(b" ", 1) for line in head[1:7]]
assert [p[0] for p in pairs] == [b"from", b"pin", b"base", b"report", b"carry", b"paths"], pairs
k, n = int(pairs[4][1]), int(pairs[5][1])
rest = head[7].split(b"\n", k)
assert len(rest) == k + 1, "fewer than K carry lines"
carry, tail = rest[:k], rest[k]
fields = tail.split(b"\0")
assert fields[-1] == b"", "the last list is not NUL-ended"
fields.pop()
assert len(fields) > n and fields[n].startswith(b"idir "), "no idir line after N paths"
m = int(fields[n][5:])
assert len(fields) == n + 1 + m, "M does not match the paths after the idir line"
open(out + ".head", "wb").write(b"".join(line + b"\n" for line in head[1:7]))
open(out + ".carry", "wb").write(b"".join(line + b"\n" for line in carry))
open(out + ".changes", "wb").write(b"".join(p + b"\0" for p in fields[:n]))
open(out + ".idir", "wb").write(b"".join(p + b"\0" for p in fields[n + 1:]))
PY
}
# _hdr <key>: a header value of the file _split read.
_hdr() { sed -n "s/^$1 //p" "$D.head"; }

# ---- the six delta cases (issue.md's order) ----------------------------------------

@test "#1241 mode delta: a fix commit on top of verified_head" {
    _passed
    _fix src/fix.sh
    _moved
    _mode
    _delta
    _split
    [ "$(cat "$D.head")" = "from $VH"$'\n'"pin $PIN"$'\n'"base $VH"$'\n'"report $REPORT_SHA"$'\n'"carry 1"$'\n'"paths 1" ]
    printf 'src/fix.sh\0' | cmp - "$D.changes"
    printf '1 AC1. The tool keeps its state\n' | cmp - "$D.carry"
    printf 'analysis/2026-07-09-101112-preship-superseded.md\0checklist.md\0mr.md\0' | cmp - "$D.idir"
    [ "$(_lastmode)" = "mode delta (from ${VH:0:7}, 1 paths, 1 carriable, base verified_head)" ]
}

@test "#1241 mode delta: a clean merge-forward (empty delta)" {
    _passed
    local t base
    t="$(_upstream_commit u1)"
    _merge_forward; _rebaseline
    _moved
    _mode
    _delta
    _split
    base="$(_hdr base)"
    [ "$(_hdr from)" = "$VH" ]
    [ "$(_hdr pin)" = "$PIN" ]
    [ "$base" = "$(git -C "$SOURCE_DIR" rev-parse 'HEAD^{tree}')" ]   # git's merge is the merge commit's tree
    git -C "$SOURCE_DIR" diff --quiet "$base" "$PIN"                  # the delta is empty
    printf 'u1.txt\0' | cmp - "$D.changes"                            # the list is the base's file
    [ "$(_lastmode)" = "mode delta (from ${VH:0:7}, 1 paths, 1 carriable, base merge of ${t:0:7})" ]
}

@test "#1241 mode delta: a merge whose text conflict was resolved by hand" {
    _passed
    local t base
    t="$( cd "$UPWC" && printf 'one\ntwo-base\nthree\n' > shared.txt && echo u1 > u1.txt \
      && git add -A && git commit -q -m base && git push -q origin main && git rev-parse HEAD )"
    ( cd "$SOURCE_DIR" && git fetch -q origin \
      && { git merge -q --no-edit origin/main >/dev/null 2>&1 || true; } \
      && printf 'one\ntwo-both\nthree\n' > shared.txt && git add shared.txt && git commit -q --no-edit )
    _rebaseline
    _moved
    _mode
    _delta
    _split
    base="$(_hdr base)"
    [ "$(git -C "$SOURCE_DIR" cat-file -t "$base")" = tree ]
    [ "$(git -C "$SOURCE_DIR" diff --name-only "$base" "$PIN")" = shared.txt ]   # the delta is the resolution
    printf 'shared.txt\0u1.txt\0' | cmp - "$D.changes"                           # the list adds the base's file
    [ "$(_lastmode)" = "mode delta (from ${VH:0:7}, 2 paths, 1 carriable, base merge of ${t:0:7})" ]
}

@test "#1241 mode delta: two successive merges of the base" {
    _passed
    local t1 t2 base
    t1="$(_upstream_commit u1)"
    _merge_forward; _rebaseline
    t2="$(_upstream_commit u2)"
    _merge_forward
    # rebaseline.sh ran between the merges only: the second base commit is newer
    # than the recorded baseline, and the change list holds its file all the same.
    _moved
    _mode
    _delta
    _split
    base="$(_hdr base)"
    [ "$(git -C "$SOURCE_DIR" diff --name-only "$base" "$PIN")" = u2.txt ]
    printf 'u1.txt\0u2.txt\0' | cmp - "$D.changes"
    [ "$(_lastmode)" = "mode delta (from ${VH:0:7}, 2 paths, 1 carriable, base merge of ${t1:0:7})" ]
    # and once rebaseline.sh has run again: the delta is empty, the list is the same
    _rebaseline
    _pvh pin
    _mode
    _delta 2
    _split
    base="$(_hdr base)"
    [ "$base" = "$(git -C "$SOURCE_DIR" rev-parse 'HEAD^{tree}')" ]
    git -C "$SOURCE_DIR" diff --quiet "$base" "$PIN"
    printf 'u1.txt\0u2.txt\0' | cmp - "$D.changes"
    [ "$(_lastmode)" = "mode delta (from ${VH:0:7}, 2 paths, 1 carriable, base merge of ${t2:0:7})" ]
}

@test "#1241 mode delta: a fix commit, then a merge" {
    _passed
    local t base
    _fix src/fix.sh
    t="$(_upstream_commit u1)"
    _merge_forward; _rebaseline
    _moved
    _mode
    _delta
    _split
    base="$(_hdr base)"
    [ "$(git -C "$SOURCE_DIR" cat-file -t "$base")" = tree ]
    [ "$(git -C "$SOURCE_DIR" diff --name-only "$base" "$PIN")" = src/fix.sh ]
    printf 'src/fix.sh\0u1.txt\0' | cmp - "$D.changes"
    [ "$(_lastmode)" = "mode delta (from ${VH:0:7}, 2 paths, 1 carriable, base merge of ${t:0:7})" ]
}

@test "#1241 mode delta: a merge, then a fix commit" {
    _passed
    local t base
    t="$(_upstream_commit u1)"
    _merge_forward; _rebaseline
    _fix src/fix.sh
    _moved
    _mode
    _delta
    _split
    base="$(_hdr base)"
    [ "$(git -C "$SOURCE_DIR" cat-file -t "$base")" = tree ]
    [ "$(git -C "$SOURCE_DIR" diff --name-only "$base" "$PIN")" = src/fix.sh ]
    printf 'src/fix.sh\0u1.txt\0' | cmp - "$D.changes"
    [ "$(_lastmode)" = "mode delta (from ${VH:0:7}, 2 paths, 1 carriable, base merge of ${t:0:7})" ]
}

# ---- the change list and the carry list ----------------------------------------------

@test "#1241 mode delta: a rename lists both paths, and a path with a space or a newline survives" {
    _passed
    ( cd "$SOURCE_DIR" && git mv src/other.sh src/renamed.sh && echo x > 'a b.txt' && echo y > $'nl\nfile.txt' \
      && git add -A && git commit -q -m shapes )
    _moved
    _mode
    _delta
    _split
    [ "$(_hdr paths)" = 4 ]
    printf 'a b.txt\0nl\nfile.txt\0src/other.sh\0src/renamed.sh\0' | cmp - "$D.changes"
}

@test "#1241 mode delta: the carry lines are exactly the carriable items" {
    S1='### AC1. The tool keeps its state
PASS.
tests: tests/keep.bats::keeps its state

### AC2. The tool moves
PASS.
tests: tests/moves.bats::moves'
    S2='### F1. MAJOR: the tool read a stale listing
Located in `src/tool.sh`.
fix files: src/tool.sh

### F2. MINOR: the other tool printed a stale count
Located in `src/other.sh`.
fix files: src/other.sh'
    _passed
    ( cd "$SOURCE_DIR" && echo '# changed' >> tests/moves.bats && echo changed >> src/other.sh \
      && git commit -q -am "touch the second criterion's test and the second finding's fix" )
    _moved
    _mode
    _delta
    _split
    [ "$(_hdr carry)" = 2 ]
    printf '1 AC1. The tool keeps its state\n2 F1. MAJOR: the tool read a stale listing\n' | cmp - "$D.carry"
    printf 'src/other.sh\0tests/moves.bats\0' | cmp - "$D.changes"
    [ "$(_lastmode)" = "mode delta (from ${VH:0:7}, 2 paths, 2 carriable, base verified_head)" ]
}

@test "#1241 mode delta: a tree below its repo's top level lists whole repo paths" {
    ( cd "$SOURCE_DIR" && mkdir sub && echo in > sub/in.txt && git add sub && git commit -q -m sub )
    _set worktree_path "$SOURCE_DIR/sub"
    # with this, a git diff run in sub/ lists only sub/'s paths, as names relative to it
    git -C "$SOURCE_DIR" config diff.relative true
    _passed
    _fix src/fix.sh
    _moved
    _mode
    _delta
    _split
    printf 'src/fix.sh\0' | cmp - "$D.changes"
    printf '1 AC1. The tool keeps its state\n' | cmp - "$D.carry"   # tests/keep.bats, by its whole repo path
}

@test "#1241 mode delta: an item whose test lies in an issue directory inside the tree is not carried" {
    mv "$DEVDOC_DIR" "$SOURCE_DIR/devdoc"
    devagent_config_set "$CFG" "project.$TEST_PROJECT.devdoc_dir" "$SOURCE_DIR/devdoc"
    devagent_state_set "$STATE" issue_dir "$SOURCE_DIR/devdoc/Issue-1"
    ISSUE_DIR="$SOURCE_DIR/devdoc/Issue-1"
    CL="$ISSUE_DIR/checklist.md"
    ( cd "$SOURCE_DIR" && mkdir -p devdoc/Issue-1/tests \
      && printf '@test "x" { true; }\n' > devdoc/Issue-1/tests/in.bats \
      && git add devdoc/Issue-1/tests/in.bats && git commit -q -m "a test in the issue directory" )
    S1+=$'\n\n### AC2. The issue directory holds a test\nPASS.\ntests: devdoc/Issue-1/tests/in.bats::x'
    _passed
    _fix src/fix.sh
    _moved
    _mode
    _delta
    _split
    printf '1 AC1. The tool keeps its state\n' | cmp - "$D.carry"
}

@test "#1241 mode delta: the pin is preship_pin_head, not a later HEAD" {
    _passed
    _fix src/fix.sh
    _moved
    _fix src/late.sh                  # committed after step 2a recorded the pin
    _mode
    _delta
    _split
    [ "$(_hdr pin)" = "$PIN" ]
    [ "$(_hdr pin)" != "$(_head)" ]
    printf 'src/fix.sh\0' | cmp - "$D.changes"
    [ "$(_lastmode)" = "mode delta (from ${VH:0:7}, 1 paths, 1 carriable, base verified_head)" ]
}

@test "#1241 mode: the issue directory's prefix is its physical path below the tree's top level" {
    local top="$DEVAGENT_TMP/ptop" rc=0
    mkdir -p "$top/devdoc/Issue-1" "${top}x/Issue-1" "$DEVAGENT_TMP/pout/Issue-1"
    ln -s "$top/devdoc" "$DEVAGENT_TMP/plink"
    # shellcheck source=../scripts/lib/preship-delta.sh
    . "$DEVAGENT_ROOT/scripts/lib/preship-delta.sh"
    _preship_delta_prefix "$top" "$top/devdoc/Issue-1" || rc=$?
    [ "$rc" -eq 0 ]
    [ "$_PRESHIP_DELTA_PREFIX" = devdoc/Issue-1 ]
    # reached through a symlink that lies outside the tree, it is where it really is
    rc=0
    _preship_delta_prefix "$top" "$DEVAGENT_TMP/plink/Issue-1" || rc=$?
    [ "$rc" -eq 0 ]
    [ "$_PRESHIP_DELTA_PREFIX" = devdoc/Issue-1 ]
    # outside the tree the prefix is empty, also for a sibling whose name starts with the top's
    rc=0
    _preship_delta_prefix "$top" "$DEVAGENT_TMP/pout/Issue-1" || rc=$?
    [ "$rc" -eq 0 ]
    [ -z "$_PRESHIP_DELTA_PREFIX" ]
    rc=0
    _preship_delta_prefix "$top" "${top}x/Issue-1" || rc=$?
    [ "$rc" -eq 0 ]
    [ -z "$_PRESHIP_DELTA_PREFIX" ]
    # the top level itself holds every tracked path: 1, which the decider reads as nothing to carry
    rc=0
    _preship_delta_prefix "$top" "$top" || rc=$?
    [ "$rc" -eq 1 ]
    # a directory that cannot be entered
    rc=0
    _preship_delta_prefix "$top" "$top/none" || rc=$?
    [ "$rc" -eq 2 ]
}

@test "#1241 mode full: nothing to carry" {
    _passed
    _fix tests/keep.bats '@test "keeps its state" { true; }  # changed'   # the one evidence line's file
    _moved
    _mode
    _full 'nothing to carry'
}

@test "#1241 mode full: the carry list cannot be computed" {
    _passed
    _fix src/fix.sh
    _moved
    local real
    real="$(command -v python3)"
    printf '%s\n' '#!/usr/bin/env bash' \
        'case " $* " in *preship-delta-check.py*) exit 3 ;; esac' \
        "exec '$real' \"\$@\"" > "$DEVAGENT_STUB_BIN/python3"
    chmod +x "$DEVAGENT_STUB_BIN/python3"
    _mode
    _full 'cannot list carriable items (exit 3)'
}

# ---- full: one leg per reason, in the conditions' order ----------------------------

@test "#1241 mode full: not enabled" {
    _passed
    _fix src/fix.sh
    _moved
    devagent_config_unset "$CFG" "project.$TEST_PROJECT.preship.delta"     # absent
    _mode
    _full 'not enabled'
    devagent_config_set_bool "$CFG" "project.$TEST_PROJECT.preship.delta" false
    _mode
    _full 'not enabled' 2
}

@test "#1241 mode full: preship.delta is not a boolean" {
    _passed
    _fix src/fix.sh
    _moved
    devagent_config_set "$CFG" "project.$TEST_PROJECT.preship.delta" true   # the string "true"
    _mode
    _full 'preship.delta is not a boolean'
}

@test "#1241 mode full: no pin" {
    _passed                                        # record cleared the pin
    _fix src/fix.sh
    _mode
    _full 'no pin'
}

@test "#1241 mode full: verified_by is empty" {
    _passed
    _fix src/fix.sh
    _moved
    _set verified_by ""
    _mode
    _full 'verified_by is empty'
}

@test "#1241 mode full: verified_by is forward" {
    _passed
    _fix src/fix.sh
    _moved
    _set verified_by forward
    _mode
    _full 'verified_by is forward'
}

@test "#1241 mode full: no verified_head" {
    _passed
    _fix src/fix.sh
    _moved
    _set verified_head ""
    _mode
    _full 'no verified_head'
}

@test "#1241 mode full: verified_head <vh7> is not a commit" {
    _passed
    _fix src/fix.sh
    _moved
    _set verified_head 1234567890123456789012345678901234567890
    _mode
    _full 'verified_head 1234567 is not a commit'
}

@test "#1241 mode full: the pin is verified_head (HEAD equal to verified_head)" {
    _passed
    _moved
    _mode
    _full 'the pin is verified_head'
}

@test "#1241 mode full: verified_head <vh7> is not an ancestor of the pin (a rebased branch)" {
    _passed
    git -C "$SOURCE_DIR" commit -q --amend -m "f1, rewritten"
    _moved
    [ "$PIN" != "$VH" ]
    _mode
    _full "verified_head ${VH:0:7} is not an ancestor of the pin"
}

@test "#1241 mode full: verdict-show exited <rc>" {
    _passed
    _fix src/fix.sh
    _moved
    git -C "$SOURCE_DIR" checkout -q --detach      # verdict-show refuses a HEAD off the issue branch
    _mode
    _full 'verdict-show exited 1'
}

@test "#1241 mode full: verdict fail" {
    _passed
    _fix src/a.sh
    _moved 101112
    _report "$(_head)" "$MODEL" clean FAIL         # the next run failed: no record
    _pvh verdict
    _fix src/b.sh
    _moved 101113
    _mode
    _full 'verdict fail'
}

@test "#1241 mode full: verdict unknown" {
    _passed
    _fix src/a.sh
    _moved 101112
    _pvh verdict --unknown                         # the next run's report was rejected twice
    _fix src/b.sh
    _moved 101113
    _mode
    _full 'verdict unknown'
}

@test "#1241 mode full: verdict none" {
    _pvh pin                                       # a pass recorded with no verdict record
    _pvh record
    _fix src/fix.sh
    _moved
    _mode
    _full 'verdict none'
}

@test "#1241 mode full: verdict head is not verified_head" {
    _passed
    _fix src/a.sh
    _moved 101112
    _report "$(_head)"                             # the next run passed and was never recorded
    _pvh verdict
    _fix src/b.sh
    _moved 101113
    _mode
    _full 'verdict head is not verified_head'
}

@test "#1241 mode full: inputs changed" {
    _passed
    echo 'a new criterion' > "$ISSUE_DIR/issue.md"
    _fix src/fix.sh
    _moved
    _mode
    _full 'inputs changed'
}

@test "#1241 mode full: tree dirty at the verdict" {
    _passed "$MODEL" dirty                         # the report's own Tree at end line
    _fix src/fix.sh
    _moved
    _mode
    _full 'tree dirty at the verdict'
}

@test "#1241 mode full: tree dirty now" {
    _passed
    _fix src/fix.sh
    _moved
    echo dirt >> "$SOURCE_DIR/src/tool.sh"
    _mode
    _full 'tree dirty now'
}

@test "#1241 mode full: model <recorded> is not <stamp>" {
    _passed opus                                   # and no tier is configured: the stamp is the agent default
    _fix src/fix.sh
    _moved
    _mode
    _full 'model opus is not agent-default (preship-verifier)'
}

@test "#1241 mode full: no report matches the record" {
    _passed
    echo 'edited after the record' >> "$ISSUE_DIR/preship.md"
    _fix src/fix.sh
    _moved
    _mode
    _full 'no report matches the record'
}

@test "#1241 mode full: baseline does not resolve" {
    _passed
    _fix src/fix.sh
    _moved
    _set baseline_sha 1234567890123456789012345678901234567890
    _mode
    _full 'baseline does not resolve'
}

@test "#1241 mode full: recorded baseline <r7> is not an ancestor of baseline_sha <b7>" {
    local t
    t="$(_upstream_commit u1)"
    _merge_forward; _rebaseline                    # the passing run's baseline is the merged base commit
    _passed
    _fix src/fix.sh
    _set baseline_sha "$C0"                        # and the state's is back at the fork point
    _moved
    _mode
    _full "recorded baseline ${t:0:7} is not an ancestor of baseline_sha ${C0:0:7}"
}

@test "#1241 mode full: baseline_sha <b7> is not an ancestor of the pin" {
    _passed
    local t
    t="$(_upstream_commit u1)"
    git -C "$SOURCE_DIR" fetch -q origin           # the base moved on and nothing merged it
    _fix src/fix.sh
    _set baseline_sha "$t"
    _moved
    _mode
    _full "baseline_sha ${t:0:7} is not an ancestor of the pin"
}

# ---- full: git's merge of verified_head and the moved baseline ---------------------

@test "#1241 mode full: git's merge exited <rc> (merge_forward_merge 2)" {
    _passed
    _upstream_commit u1 >/dev/null
    _merge_forward; _rebaseline
    _moved
    _gitwrap merge-tree 7
    DEVAGENT_GIT="$GITWRAP" _mode
    _full "git's merge exited 7"
}

@test "#1241 mode full: a conflicted path contains a newline (merge_forward_merge 3)" {
    local nl=$'a\nb.txt'
    ( cd "$SOURCE_DIR" && echo branch > "$nl" && git add -A && git commit -q -m "the branch adds it" )
    _passed
    ( cd "$UPWC" && echo base > "$nl" && git add -A && git commit -q -m "the base adds it too" && git push -q origin main )
    _merge_forward_as_is; _rebaseline
    _moved
    _mode
    _full 'a conflicted path contains a newline'
}

@test "#1241 mode full: git reports a conflict but names no path (merge_forward_merge 4)" {
    # merge-forward.bats's directory-rename split: merge-tree exits 1 with no conflicted path
    ( cd "$UPWC" && mkdir a && for i in 1 2 3 4; do echo "file $i content line" > "a/f$i"; done \
      && git add a && git commit -q -m dir && git push -q origin main )
    ( cd "$SOURCE_DIR" && git fetch -q origin && git merge -q --no-edit origin/main \
      && mkdir b c && git mv a/f1 b/f1 && git mv a/f2 b/f2 && git mv a/f3 c/f3 && git mv a/f4 c/f4 \
      && git commit -q -m split )
    _rebaseline
    _passed
    ( cd "$UPWC" && echo new > a/new && git add a/new && git commit -q -m new && git push -q origin main )
    _merge_forward_as_is; _rebaseline
    _moved
    _mode
    _full 'git reports a conflict but names no path'
}

@test "#1241 mode full: non-text conflict in <path> (a modify/delete conflict)" {
    _passed
    ( cd "$UPWC" && git rm -q shared.txt && git commit -q -m drop && git push -q origin main )
    ( cd "$SOURCE_DIR" && git fetch -q origin \
      && { git merge -q --no-edit origin/main >/dev/null 2>&1 || true; } \
      && git add shared.txt && git commit -q --no-edit )
    _rebaseline
    _moved
    _mode
    _full 'non-text conflict in shared.txt'
}

@test "#1241 mode full: merge driver: <path> has merge=<value> (merge_forward_drivers 1)" {
    ( cd "$SOURCE_DIR" && echo 'shared.txt merge=union' > .gitattributes \
      && git add .gitattributes && git commit -q -m attrs )
    _passed
    _upstream_commit u1 >/dev/null
    _merge_forward; _rebaseline
    _moved
    _mode
    _full 'merge driver: shared.txt has merge=union'
}

@test "#1241 mode full: merge driver: a failed git call (merge_forward_drivers 2)" {
    _passed
    _upstream_commit u1 >/dev/null
    _merge_forward; _rebaseline
    _moved
    _gitwrap check-attr 7
    DEVAGENT_GIT="$GITWRAP" _mode
    _full 'merge driver: git check-attr exited 7'
}

@test "#1241 mode full: merge driver: a wrong record count (merge_forward_drivers 3)" {
    _passed
    _upstream_commit u1 >/dev/null
    _merge_forward; _rebaseline
    _moved
    _gitwrap check-attr 0                          # no record for the merged tree's seven paths
    DEVAGENT_GIT="$GITWRAP" _mode
    _full 'merge driver: git check-attr returned 0 records for 7 paths'
}

@test "#1241 mode full: merge driver: a configured driver named text (merge_forward_drivers 4)" {
    _passed
    _upstream_commit u1 >/dev/null
    _merge_forward; _rebaseline
    git -C "$SOURCE_DIR" config merge.text.driver true
    _moved
    _mode
    _full "merge driver: merge.text.driver is configured; a driver named text or binary replaces git's built-in merge"
}

# ---- full: mr.md and the change list -------------------------------------------------

@test "#1241 mode full: merge gate at mr.md:<L>" {
    _passed
    printf '\nThe merge gate is a green required check.\n' >> "$ISSUE_DIR/mr.md"   # line 8
    _fix src/fix.sh
    _moved
    _mode
    _full 'merge gate at mr.md:8'
}

@test "#1241 mode full: cannot read mr.md" {
    _passed
    _fix src/fix.sh
    _moved
    rm "$ISSUE_DIR/mr.md"
    _mode
    _full 'cannot read mr.md'
}

@test "#1241 mode full: an mr.md that preship-evidence.sh treats as having no Evidence block" {
    _passed
    _fix src/fix.sh
    _moved
    # three headings that are not the block: indented, a deeper level, another case
    printf '# Issue-1 MR\n\n  ## Evidence\n### Evidence\n## evidence\nsuite: 1/1 bats\n' > "$ISSUE_DIR/mr.md"
    run --separate-stderr bash "$DEVAGENT_ROOT/scripts/preship-evidence.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"mr.md has no '## Evidence' block; skipping evidence checks"* ]]
    _mode
    _full 'no Evidence block in mr.md'
    # and one both read as the block: column 0, with text after it
    printf '## Evidence (suite)\n' >> "$ISSUE_DIR/mr.md"
    run --separate-stderr bash "$DEVAGENT_ROOT/scripts/preship-evidence.sh" "$TEST_PROJECT" Issue-1
    [[ "$stderr" != *"has no '## Evidence' block"* ]]
    _mode
    _delta 2
}

@test "#1241 mode full: the change list holds <path>, for each of condition 9's twelve paths" {
    _passed
    local p n=0
    for p in scripts/preship-preflight.sh scripts/preship-verified-head.sh \
             scripts/lib/preship-delta.sh scripts/lib/preship-delta-check.py \
             scripts/lib/preship-report.sh scripts/lib/merge-forward.sh \
             agents/preship-verifier.md commands/preship.md \
             skills/core-preship/SKILL.md scripts/step-model.sh scripts/lib/config.sh \
             scripts/dispatch-lint.sh; do
        n=$((n + 1))
        git -C "$SOURCE_DIR" reset -q --hard "$VH"
        _fix "$p"                                  # alone in the change list
        _pvh pin
        _mode
        _full "the change list holds $p" "$n" || { echo "path: $p"; return 1; }
    done
    [ "$n" -eq 12 ]
    # a path that only ends like one of them is not on the list
    git -C "$SOURCE_DIR" reset -q --hard "$VH"
    _fix docs/scripts/step-model.sh
    _pvh pin
    REPORT_REL=preship.md
    _mode
    _delta 13
}

@test "#1241 mode full: git <subcommand> exited <rc>" {
    _passed
    _fix src/fix.sh
    _moved
    local sub n=0
    for sub in merge-base diff ls-tree; do
        n=$((n + 1))
        _gitwrap "$sub" 5
        DEVAGENT_GIT="$GITWRAP" _mode
        _full "git $sub exited 5" "$n" || { echo "subcommand: $sub"; return 1; }
    done
}

@test "#1241 mode full: no usable tree" {
    _passed
    _fix src/fix.sh
    _moved
    mkdir "$DEVAGENT_TMP/not-a-tree"
    _set worktree_path "$DEVAGENT_TMP/not-a-tree"
    _mode
    _full 'no usable tree'
}

@test "#1241 mode full: cannot write .preship-delta" {
    _passed
    _fix src/fix.sh
    _moved
    mkdir "$ISSUE_DIR/.preship-delta"              # in the file's place, and not the decider's to remove
    _mode
    [ "$status" -eq 0 ]
    [ "$output" = 'full cannot write .preship-delta' ]
    [ -d "$ISSUE_DIR/.preship-delta" ]
    [ -z "$(ls -A "$ISSUE_DIR/.preship-delta")" ]
    [ "$(_modelog)" = 'mode full (cannot write .preship-delta)' ]
    [ -z "$(find "$ISSUE_DIR" -name '.preship-delta.*')" ]   # no temp file left beside it
}

# ---- the stamp: one leg per row of rung 1's table ----------------------------------

# _marker <text>: the per-issue marker.
_marker() { printf '%s' "$1" > "$ISSUE_DIR/.devagent-step-models"; }
# _tier <toml value>: [project.<p>.step_models] checking.
_tier() { printf '\n[project.%s.step_models]\nchecking = %s\n' "$TEST_PROJECT" "$1" >> "$CFG"; }

@test "#1241 mode: a fable marker stamps \"fable (per-issue)\", as step-model.sh 17 resolves fable" {
    _marker fable
    run --separate-stderr bash "$DEVAGENT_ROOT/scripts/step-model.sh" "$TEST_PROJECT" 17 "$ISSUE_DIR"
    [ "$status" -eq 0 ]
    [ "$output" = fable ]                          # the tier a full run is dispatched at
    _passed 'fable (per-issue)'
    _fix src/a.sh
    _moved 101112
    _mode
    _delta
    _passed opus                                   # the same marker, and a head verified by a run stamped opus
    _fix src/b.sh
    _moved 101113
    _mode
    _full 'model opus is not fable (per-issue)' 2
}

@test "#1241 mode: a configured tier stamps the plain tier" {
    _tier '"sonnet"'
    _passed sonnet
    _fix src/fix.sh
    _moved
    _mode
    _delta
}

@test "#1241 mode: an inherit marker stamps \"inherit (per-issue)\"" {
    _tier '"sonnet"'
    _marker inherit
    _passed 'inherit (per-issue)'
    _fix src/fix.sh
    _moved
    _mode
    _delta
}

@test "#1241 mode: a configured inherit tier stamps \"inherit\"" {
    _tier '"inherit"'
    _passed inherit
    _fix src/fix.sh
    _moved
    _mode
    _delta
}

@test "#1241 mode: with no tier configured the stamp is \"agent-default (preship-verifier)\"" {
    run --separate-stderr bash "$DEVAGENT_ROOT/scripts/step-model.sh" "$TEST_PROJECT" 17 "$ISSUE_DIR"
    [ "$status" -eq 3 ]
    _passed 'agent-default (preship-verifier)'
    _fix src/fix.sh
    _moved
    _mode
    _delta
}

@test "#1241 mode full: step-model.sh exited 1 (a marker it refuses)" {
    _passed
    _fix src/fix.sh
    _moved
    _marker 'two tokens'
    _mode
    _full 'step-model.sh exited 1'
}

@test "#1241 mode full: stamp (step-model exit <rc>), for an exit that is not 0, 1, 2 or 3" {
    _passed
    _fix src/fix.sh
    _moved
    local root="$DEVAGENT_TMP/root"                # the real scripts, with step-model.sh replaced
    mkdir "$root"
    cp -r "$DEVAGENT_ROOT/scripts" "$root/"
    printf '%s\n' '#!/usr/bin/env bash' 'exit 7' > "$root/scripts/step-model.sh"
    run --separate-stderr bash "$root/scripts/preship-preflight.sh" mode "$TEST_PROJECT" Issue-1 "$ISSUE_DIR"
    _full 'stamp (step-model exit 7)'
}

# ---- the file and the interface ----------------------------------------------------

@test "#1241 mode: the named issue decides, also when the shared active_issue is another issue's" {
    _marker fable
    _passed 'fable (per-issue)'
    _fix src/fix.sh
    _moved
    # Issue-1's own table gets what it read from the shared slot. The slot then goes
    # to Issue-9, which has no marker, and whose pin, baseline, verified_by and
    # verdict would each give a full run.
    _set issue_dir "$ISSUE_DIR"
    _set branch feat/1-x
    _set baseline_sha "$C0"
    mkdir -p "$DEVDOC_DIR/Issue-9"
    devagent_state_set "$STATE" active_issue Issue-9
    devagent_state_set "$STATE" issue_dir "$DEVDOC_DIR/Issue-9"
    devagent_state_set "$STATE" baseline_sha "$VH"
    devagent_state_set "$STATE" preship_pin_head "$VH"
    devagent_state_set "$STATE" verified_by forward
    devagent_state_set "$STATE" preship_verdict fail
    _mode
    _delta
    _split
    [ "$(_hdr pin)" = "$PIN" ]
    printf 'src/fix.sh\0' | cmp - "$D.changes"
    [ ! -e "$DEVDOC_DIR/Issue-9/.preship-delta" ]
}

@test "#1241 mode: a stale .preship-delta is removed on full" {
    _passed
    _moved
    echo 'preship-delta 1' > "$ISSUE_DIR/.preship-delta"
    _mode
    _full 'the pin is verified_head'               # which asserts the file is gone
}

@test "#1241 mode: an extra argument is usage, and supersede stays last in the usage string" {
    _passed
    _fix src/fix.sh
    _moved
    _mode extra
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    [[ "$stderr" == *"preship-preflight: mode takes no arguments"* ]]
    [ "$(_modelog | wc -l)" -eq 0 ]
    [ ! -e "$ISSUE_DIR/.preship-delta" ]
    local usage
    usage="$(grep -m1 '^usage=' "$PF")"
    [[ "$usage" == *'| reports | mode | delta-check | supersede"' ]]
}
