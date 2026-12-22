#!/usr/bin/env bats
# tests/preship-delta.bats — #1241, #1323: `preship-preflight.sh mode`, the mode decider:
# the delta cases, the change list and the carry list.
# One of four parts; the fixture and helpers are in tests/helpers/preship-delta.bash.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
load 'helpers/common'
load 'helpers/preship-delta'
bats_require_minimum_version 1.5.0

# ---- the six delta cases (#1241's order) ----------------------------------------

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
