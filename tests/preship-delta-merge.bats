#!/usr/bin/env bats
# tests/preship-delta-merge.bats — #1241, #1323: `preship-preflight.sh mode`, the mode decider:
# the full reasons of git's merge, mr.md, the change list and the file.
# One of four parts; the fixture and helpers are in tests/helpers/preship-delta.bash.
# shellcheck disable=SC2154  # $stderr is set by `run --separate-stderr`
load 'helpers/common'
load 'helpers/preship-delta'
bats_require_minimum_version 1.5.0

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
    _merge_forward
    ( cd "$SOURCE_DIR" && mkdir b c && git mv a/f1 b/f1 && git mv a/f2 b/f2 && git mv a/f3 c/f3 && git mv a/f4 c/f4 \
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
    _merge_forward_as_is; _rebaseline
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
        [ -f "$DEVAGENT_ROOT/$p" ] || { echo "not a file of this repository: $p"; return 1; }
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

@test "#911 mode full: the change list holds scripts/lib/merge-gates.sh" {
    _passed
    [ -f "$DEVAGENT_ROOT/scripts/lib/merge-gates.sh" ]
    _fix scripts/lib/merge-gates.sh
    _pvh pin
    _mode
    _full "the change list holds scripts/lib/merge-gates.sh"
}

@test "#1241 mode full: git <subcommand> exited <rc>" {
    _passed
    _fix src/fix.sh
    _moved
    local sub n=0
    for sub in rev-parse merge-base diff ls-tree; do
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
