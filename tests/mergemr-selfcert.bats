#!/usr/bin/env bats
# #1097: scripts/mergemr.sh's self-certification scan (lib/selfcert.sh) and stop (rule
# 21). One of four parts of the old tests/mergemr.bats (#1034); the setup, stubs and
# helpers are in tests/helpers/mergemr.bash.
load 'helpers/common'
load 'helpers/mergemr'

# ---- #1097: the self-certification scan (lib/selfcert.sh) -----------------------------
# mergemr's rule 21 and preship's warning read one lib. Its tag-line regex is the one
# the Git Bash job's malformed-line detector greps, so the two cannot drift.

@test "#1097 selfcert: SELFCERT_TAG_RE is the regex gitbash-tagged.sh greps" {
    run bash -c '. "$1" && printf "%s" "$SELFCERT_TAG_RE"' _ "$DEVAGENT_ROOT/scripts/lib/selfcert.sh"
    echo "status=$status output=$output" >&2
    [ "$status" -eq 0 ]
    [ -n "$output" ]
    # the detector's own literal, quotes included, on exactly one line
    [ "$(grep -cF -- "'$output'" "$DEVAGENT_ROOT/scripts/ci/gitbash-tagged.sh")" -eq 1 ]
    grep -F -- "'$output'" "$DEVAGENT_ROOT/scripts/ci/gitbash-tagged.sh" | grep -qF 'grep -niE'
}

# ---- #1097: the self-certification stop (rule 21) -----------------------------------

@test "#1097 selfcert: a workflow file changed in baseline..head stops naming it, every required check green" {
    _req "[\"$GBT\"]"
    _sc_put "$WF" 'on: push'
    _sc_head
    _run
    _stop_is 21 "$(_sc_text "$WF")"
    [[ "$output" == *"CI PASSED: 2 checks on $URL (head ${PR_HEAD:0:7})"* ]]
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 selfcert: two acknowledged runs at one head leave one log line" {
    _req "[\"$GBT\"]"
    _sc_put "$WF" 'on: push'
    _sc_head
    printf '%s reviewed by tess\r\n' "$PR_HEAD" > "$ISSUE_DIR/.devagent-selfcert-ack"   # CRLF, as an editor on Windows saves it
    export MERGE_RC=1                           # the merge call fails: each run ends [!] at rule 19
    for _ in 1 2; do
        _run
        [ "$status" -eq 1 ]
        [[ "$(_reason)" == "mergemr rule 19: merge call failed: "* ]]
        [[ "$output" == *"mergemr: $(_sc_acked "reviewed by tess")"* ]]
        _unstuck                                # its STUCK line is now the last mergemr: log line
    done
    [ "$(_mrlog | grep -cxF "$(_sc_acked "reviewed by tess")")" -eq 1 ]
    # a head recorded again starts over: the line is logged once more, then not again
    _preship
    for _ in 1 2; do
        _run
        [ "$status" -eq 1 ]
        _unstuck
    done
    [ "$(_mrlog | grep -cxF "$(_sc_acked "reviewed by tess")")" -eq 2 ]
    unset MERGE_RC
    _view out=after state=merged mergecommit=cccccccccccccccccccccccccccccccccccccccc
    _run
    [ "$status" -eq 0 ]
    assert_step "$CL" 20 x mergemr
    [ "$(_mrlog | grep -cxF "$(_sc_acked "reviewed by tess")")" -eq 2 ]
}

@test "#1097 selfcert: the issue worktree removed after preship: the scan runs from the repo directory" {
    local wt="$DEVAGENT_TMP/wt"
    _req "[\"$GBT\"]"
    git -C "$SOURCE_DIR" worktree add -q -b feat/1-wt "$wt" feat/1-x
    ( cd "$wt" && mkdir -p .github/workflows && echo 'on: push' > "$WF" \
      && git add -A && git commit -q -m workflow )
    PR_HEAD="$(git -C "$wt" rev-parse HEAD)"
    devagent_state_set "$STATE" verified_head "$PR_HEAD"
    devagent_state_set "$STATE" worktree_path "$wt"
    _view head="$PR_HEAD" rchecks="pass|$GBT|SUCCESS"
    rm -rf "$wt"                                # removed by hand: its commits stay in the repository
    _run
    _stop_is 21 "$(_sc_text "$WF")"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 selfcert merge_mr=false: the [?] line names the workflow path; no STUCK" {
    _req "[\"$GBT\"]"
    _setb permissions.merge_mr false
    _sc_put "$WF" 'on: push'
    _sc_head
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN); required checks at ${PR_HEAD:0:7}: $GBT: success; self-certifying: $WF"
    # an acknowledged diff still names the paths, and says so
    _ack "$PR_HEAD reviewed by tess"
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN); required checks at ${PR_HEAD:0:7}: $GBT: success; self-certifying: $WF (acknowledged)"
    # a diff that cannot be read says why
    devagent_state_set "$STATE" baseline_sha ""
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN); required checks at ${PR_HEAD:0:7}: $GBT: success; self-certifying: unknown (no baseline_sha recorded)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 selfcert merge_mr=false: a PR head that is not the verified head reads unknown, never the verified head's result" {
    local pushed
    _req "[\"$GBT\"]"
    _setb permissions.merge_mr false
    pushed="$(git -C "$SOURCE_DIR" rev-parse main)"      # any commit that is not verified_head
    _view head="$pushed" rchecks="pass|$GBT|SUCCESS"
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN); required checks at ${pushed:0:7}: $GBT: success; self-certifying: unknown (PR head ${pushed:0:7} is not the verified head ${PR_HEAD:0:7})"
    devagent_state_set "$STATE" verified_head ""
    _run
    _wait_is 8 "waiting for merge (green, MERGEABLE/CLEAN); required checks at ${pushed:0:7}: $GBT: success; self-certifying: unknown (no verified head recorded)"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 selfcert R12: auto-merge on with an un-acked workflow change turns auto-merge off, then stops at rule 21" {
    _req "[\"$GBT\"]"
    _sc_put "$WF" 'on: push'
    _sc_head automerge=on
    _run
    [ "$(cat "$MERGE_LOG")" = "$(printf '[%s]\n' "$URL" --disable-auto; echo --)" ]
    _stop_is 21 "$(_sc_text "$WF")"
    [[ "$output" == *"mergemr: auto-merge disabled: head ${PR_HEAD:0:7} $R12_SC"* ]]
    _mrlog | grep -qxF "auto-merge disabled: head ${PR_HEAD:0:7} $R12_SC"
    [ "$(_merges)" -eq 0 ]
}

@test "#1097 selfcert R12: a merge queue with an un-acked workflow change stops; preship does not clear it; acknowledged, it is left to the forge" {
    local text
    _req "[\"$GBT\"]"
    _sc_put "$WF" 'on: push'
    _sc_head queue=true mergestate=BLOCKED
    text="head ${PR_HEAD:0:7} $R12_SC, but the PR is in a merge queue; remove it from the queue on the forge, then run /devagent:unstuck; required checks at ${PR_HEAD:0:7}: $GBT: success; self-certifying: $WF"
    _run
    _stop_is 21 "$text"
    _preship                                    # operator-only: a passing preship leaves it
    assert_step "$CL" 20 '!' mergemr
    [ "$(_reason)" = "mergemr rule 21: $text" ]
    # auto-merge that cannot be turned off stops the same way
    _unstuck
    _view head="$PR_HEAD" rchecks="pass|$GBT|SUCCESS" automerge=on
    MERGE_RC=1 STUB_MERGE_ERR="GraphQL: not allowed" run "$MM" "$TEST_PROJECT" </dev/null
    _stop_is 21 "head ${PR_HEAD:0:7} $R12_SC; could not disable auto-merge: GraphQL: not allowed; disable it on the forge, then run /devagent:unstuck; required checks at ${PR_HEAD:0:7}: $GBT: success; self-certifying: $WF"
    # acknowledged at this head: nothing here still has to decide
    _unstuck
    _ack "$PR_HEAD reviewed by tess"
    _view head="$PR_HEAD" rchecks="pass|$GBT|SUCCESS" queue=true mergestate=BLOCKED
    _run
    _wait_is 12 "merge accepted; waiting (green, MERGEABLE/BLOCKED); required checks at ${PR_HEAD:0:7}: $GBT: success; self-certifying: $WF (acknowledged)"
    [ "$(_merges)" -eq 0 ]
}

@test "#1097 selfcert R12: auto-merge on with a diff that cannot be read turns auto-merge off, then stops at rule 21" {
    _req "[\"$GBT\"]"
    devagent_state_set "$STATE" baseline_sha ""
    _view automerge=on rchecks="pass|$GBT|SUCCESS"
    _run
    [ "$(cat "$MERGE_LOG")" = "$(printf '[%s]\n' "$URL" --disable-auto; echo --)" ]
    _stop_is 21 "$(_sc_unknown "no baseline_sha recorded")"
    [[ "$output" == *"mergemr: auto-merge disabled: head ${PR_HEAD:0:7} merges only when its self-certifying diff can be read"* ]]
    [ "$(_merges)" -eq 0 ]
}

@test "#1097 selfcert: a gitbash tag line removed or edited, and a tagged file deleted or renamed, each stop naming the .bats file" {
    local how
    _req "[\"$GBT\"]"
    _sc_put tests/a.bats '#!/usr/bin/env bats' "$TAGLINE" '# a body line'
    _sc_base
    for how in removed edited deleted renamed; do
        git -C "$SOURCE_DIR" reset -q --hard "$SC_BASE"
        case "$how" in
            removed) sed -i '/file_tags/d' "$SOURCE_DIR/tests/a.bats" ;;
            edited)  sed -i 's/file_tags=gitbash/file_tags=slow,gitbash/' "$SOURCE_DIR/tests/a.bats" ;;
            deleted) git -C "$SOURCE_DIR" rm -q tests/a.bats ;;
            renamed) git -C "$SOURCE_DIR" mv tests/a.bats tests/b.bats ;;      # named by its old path
        esac
        _sc_head
        _run
        echo "how=$how" >&2
        _stop_is 21 "$(_sc_text tests/a.bats)"
        _unstuck
    done
    [ ! -e "$MERGE_LOG" ]
}

# inv: green before and after. Reddens when the scan stops on a path that had no tag
# line at the base.
@test "#1097 selfcert: a tag line added to an existing file, and a new tagged file, do not stop" {
    _req "[\"$GBT\"]"
    _sc_put tests/a.bats '#!/usr/bin/env bats' '# a body line'
    _sc_base
    _sc_put tests/a.bats '#!/usr/bin/env bats' "$TAGLINE" '# a body line'
    _sc_put tests/new.bats '#!/usr/bin/env bats' "$TAGLINE"
    _sc_head
    _next_run_merges "$PR_HEAD"
    [[ "$output" != *"self-certifying diff"* ]]
}

@test "#1097 selfcert: a file at any depth under a required_checks_paths directory, and an exact-file entry, each stop naming the file; a sibling path does not" {
    _req "[\"$GBT\"]"
    _proj_key required_checks_paths '["scripts/ci/", "tools/gate.sh"]'
    _sc_put scripts/ci/deep/er/x.sh 'echo x'
    _sc_put tools/gate.sh 'echo gate'
    _sc_put scripts/cia.sh 'echo sibling of the directory'
    _sc_put tools/gate.sh.bak 'echo sibling of the file'
    _sc_base
    _sc_put scripts/ci/deep/er/x.sh 'echo x2'
    _sc_head
    _run
    _stop_is 21 "$(_sc_text scripts/ci/deep/er/x.sh)"
    _unstuck
    git -C "$SOURCE_DIR" reset -q --hard "$SC_BASE"
    _sc_put tools/gate.sh 'echo gate2'
    _sc_head
    _run
    _stop_is 21 "$(_sc_text tools/gate.sh)"
    _unstuck
    git -C "$SOURCE_DIR" reset -q --hard "$SC_BASE"
    _sc_put scripts/cia.sh 'echo sibling2'
    _sc_put tools/gate.sh.bak 'echo sibling2'
    _sc_put scripts/other/ci/y.sh 'echo elsewhere'
    _sc_head
    _next_run_merges "$PR_HEAD"
    [[ "$output" != *"self-certifying diff"* ]]
}

@test "#1097 selfcert: a required_checks_paths entry that names a submodule stops when its commit moves; one with a trailing / that names a file is unknown" {
    local sub="$DEVAGENT_TMP/subrepo" s1 s2
    git -c init.defaultBranch=main init -q "$sub"
    ( cd "$sub" && git config user.email s@example.com && git config user.name S \
      && echo one > f && git add f && git commit -q -m one && echo two > f && git commit -q -am two )
    s1="$(git -C "$sub" rev-parse HEAD~1)"
    s2="$(git -C "$sub" rev-parse HEAD)"
    _req "[\"$GBT\"]"
    _proj_key required_checks_paths '["vendor/ci/"]'
    # the index alone: a submodule's commit is not an object of this repository
    git -C "$SOURCE_DIR" update-index --add --cacheinfo "160000,$s1,vendor/ci"
    git -C "$SOURCE_DIR" commit -q -m "base: the submodule"
    SC_BASE="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    devagent_state_set "$STATE" baseline_sha "$SC_BASE"
    git -C "$SOURCE_DIR" update-index --cacheinfo "160000,$s2,vendor/ci"
    git -C "$SOURCE_DIR" commit -q -m "head: the submodule moves"
    PR_HEAD="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    devagent_state_set "$STATE" verified_head "$PR_HEAD"
    _view head="$PR_HEAD" rchecks="pass|$GBT|SUCCESS"
    _run
    _stop_is 21 "$(_sc_text vendor/ci)"
    _unstuck
    sed -i 's|"vendor/ci/"|"f1.txt/"|' "$CFG"      # f1.txt is a file: as a pathspec f1.txt/ matches nothing
    _run
    _stop_is 21 "$(_sc_unknown "required_checks_paths entry 'f1.txt/' names no path at ${SC_BASE:0:7} or ${PR_HEAD:0:7}; fix the key, or merge the base forward")"
}

@test "#1097 selfcert: a workflow path with a space and a non-ASCII letter is named exactly under core.quotePath=true" {
    local p=".github/workflows/night ly-é.yml"
    _req "[\"$GBT\"]"
    git -C "$SOURCE_DIR" config core.quotePath true
    _sc_put "$p" 'on: push'
    _sc_head
    _run
    _stop_is 21 "$(_sc_text "$p")"
}

# U3: after a merge-forward, rebaseline.sh leaves baseline_sha..verified_head free of
# the base's own workflow change.
@test "#1097 selfcert: the base alone changed a workflow, merged forward and rebaselined: no stop" {
    local origin="$DEVAGENT_TMP/origin.git" upwc="$DEVAGENT_TMP/upwc" base
    _req "[\"$GBT\"]"
    git -c init.defaultBranch=main init -q --bare "$origin"
    ( cd "$SOURCE_DIR" && git remote add origin "$origin" && git push -q origin main && git fetch -q origin )
    git clone -q -b main "$origin" "$upwc"
    ( cd "$upwc" && git config user.email u@example.com && git config user.name U \
      && mkdir -p .github/workflows && echo 'on: push' > "$WF" && git add -A \
      && git commit -q -m "base: a workflow" && git push -q origin main )
    ( cd "$SOURCE_DIR" && git fetch -q origin && git merge -q --no-edit origin/main )
    PR_HEAD="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    devagent_state_set "$STATE" verified_head "$PR_HEAD"
    _view head="$PR_HEAD" rchecks="pass|$GBT|SUCCESS"
    # before the rebaseline the recorded range still holds the base's own change
    _run
    _stop_is 21 "$(_sc_text "$WF")"
    _unstuck
    run "$DEVAGENT_ROOT/scripts/rebaseline.sh" "$TEST_PROJECT"
    echo "$output" >&2
    [ "$status" -eq 0 ]
    base="$(git -C "$upwc" rev-parse HEAD)"      # the base commit the merge brought in
    [[ "$output" == *"→ ${base:0:7}"* ]]
    _preship
    DEVAGENT_GIT=git
    . "$DEVAGENT_ROOT/scripts/lib/selfcert.sh"
    selfcert_paths "$SOURCE_DIR" "$base" "$PR_HEAD"
    [ "${#SELFCERT_PATHS[@]}" -eq 0 ]
    _next_run_merges "$PR_HEAD"
    [[ "$output" != *"self-certifying diff"* ]]
}

# inv: green before and after.
@test "#1097 selfcert: no stop for an untouched tag line, a file_tags line without gitbash, a listed path without the paths key, or a workflow change with no required_checks" {
    # no required_checks: a workflow change merges as it always did
    _sc_put "$WF" 'on: push'
    _sc_head
    _next_run_merges "$PR_HEAD"
    [[ "$output" != *"self-certifying"* ]]
    # the same project with a required check: none of these three is watched
    rm -f "$STUB_DIR/merged" "$MERGE_LOG"
    mark_step "$CL" 20 ' '
    _req "[\"$GBT\"]"
    _sc_put tests/a.bats '#!/usr/bin/env bats' "$TAGLINE" '# a body line'
    _sc_put tests/b.bats '#!/usr/bin/env bats' '# bats file_tags=slow' '# a body line'
    _sc_put scripts/ci/x.sh 'echo x'
    _sc_base
    _sc_put tests/a.bats '#!/usr/bin/env bats' "$TAGLINE" '# another body line'
    _sc_put tests/b.bats '#!/usr/bin/env bats' '# bats file_tags=fast' '# a body line'
    _sc_put scripts/ci/x.sh 'echo x2'
    _sc_head
    _next_run_merges "$PR_HEAD"
    [[ "$output" != *"self-certifying diff"* ]]
}

@test "#1097 selfcert remedy: an ack for this head, then unstuck: the next run merges and logs the reason" {
    local form
    _req "[\"$GBT\"]"
    _sc_put "$WF" 'on: push'
    _sc_head
    _run
    _stop_is 21 "$(_sc_text "$WF")"
    # the message's own steps: the ack as "Escapes" writes it, then unstuck
    form="$(grep -oF 'echo "<verified_head> <reason>" > <issue-dir>/.devagent-selfcert-ack' "$DEVAGENT_ROOT/commands/mergemr.md" | head -n 1)"
    [ -n "$form" ]
    form="${form//<verified_head>/$PR_HEAD}"
    form="${form//<reason>/reviewed: the job still runs every tagged file}"
    form="${form//<issue-dir>/$ISSUE_DIR}"
    bash -c "$form"
    _unstuck
    _next_run_merges "$PR_HEAD"
    [[ "$output" == *"mergemr: $(_sc_acked "reviewed: the job still runs every tagged file")"* ]]
    _mrlog | grep -qxF "$(_sc_acked "reviewed: the job still runs every tagged file")"
}

@test "#1097 selfcert: unstuck alone, an ack for another head, an ack with no reason and a zero-byte ack each stop again" {
    local other ack
    _req "[\"$GBT\"]"
    _sc_put "$WF" 'on: push'
    _sc_head
    other="$(git -C "$SOURCE_DIR" rev-parse main)"
    _run
    _stop_is 21 "$(_sc_text "$WF")"
    _unstuck
    _run                                        # unstuck alone
    _stop_is 21 "$(_sc_text "$WF")"
    for ack in "$other reviewed by tess" "$PR_HEAD" "$PR_HEAD   " "${PR_HEAD:0:7} reviewed by tess" \
               "${PR_HEAD^^} reviewed by tess" "reviewed by tess"; do
        _unstuck
        _ack "$ack"
        _run
        echo "ack=[$ack]" >&2
        _stop_is 21 "$(_sc_text "$WF")"
    done
    _unstuck
    : > "$ISSUE_DIR/.devagent-selfcert-ack"     # zero bytes
    _run
    _stop_is 21 "$(_sc_text "$WF")"
    _unstuck
    printf '\n%s reviewed by tess\n' "$PR_HEAD" > "$ISSUE_DIR/.devagent-selfcert-ack"    # not on line 1
    _run
    _stop_is 21 "$(_sc_text "$WF")"
    [ ! -e "$MERGE_LOG" ]
}

@test "#1097 selfcert: a missing baseline_sha, one that is not a commit, and a paths entry that names no path (wrong case) each stop \"unknown\"" {
    local main none=dddddddddddddddddddddddddddddddddddddddd
    main="$(git -C "$SOURCE_DIR" rev-parse main)"
    _req "[\"$GBT\"]"
    _sc_put "$WF" 'on: push'
    _sc_put scripts/ci/x.sh 'echo x'
    _sc_head
    devagent_state_set "$STATE" baseline_sha ""
    _run
    _stop_is 21 "$(_sc_unknown "no baseline_sha recorded")"
    _unstuck
    devagent_state_set "$STATE" baseline_sha "$none"
    _run
    _stop_is 21 "$(_sc_unknown "${none:0:7} is not a commit in $SOURCE_DIR")"
    _unstuck
    devagent_state_set "$STATE" baseline_sha "$main"
    _proj_key required_checks_paths '["Scripts/ci/"]'      # the directory is scripts/ci/
    _run
    _stop_is 21 "$(_sc_unknown "required_checks_paths entry 'Scripts/ci/' names no path at ${main:0:7} or ${PR_HEAD:0:7}; fix the key, or merge the base forward")"
    [ ! -e "$MERGE_LOG" ]
    # the remedy: fix the key, then unstuck. The entry now names the changed file.
    sed -i 's|"Scripts/ci/"|"scripts/ci/"|' "$CFG"
    _unstuck
    _run
    _stop_is 21 "$(_sc_text "$WF, scripts/ci/x.sh")"
}

@test "#1097 selfcert: a passing preship record does not clear a rule 21 stop" {
    _req "[\"$GBT\"]"
    _sc_put "$WF" 'on: push'
    _sc_head
    _run
    _stop_is 21 "$(_sc_text "$WF")"
    _preship                                    # operator-only: a passing preship leaves it
    assert_step "$CL" 20 '!' mergemr
    [ "$(_reason)" = "mergemr rule 21: $(_sc_text "$WF")" ]
}

@test "#1097 selfcert: more than ten paths are named as the first ten and a count; a path with a line break stays on one line" {
    local i first="" nl
    _req "[\"$GBT\"]"
    for i in 01 02 03 04 05 06 07 08 09 10 11 12; do
        _sc_put ".github/workflows/w$i.yml" 'on: push'
        [ "$i" -gt 10 ] || first+=", .github/workflows/w$i.yml"
    done
    _sc_head
    _run
    _stop_is 21 "$(_sc_text "${first#, } (+2 more)")"
    _unstuck
    git -C "$SOURCE_DIR" reset -q --hard main
    nl=".github/workflows/a"$'\n'"b.yml"
    _sc_put "$nl" 'on: push'
    _sc_head
    _run
    _stop_is 21 "$(_sc_text ".github/workflows/a?b.yml")"      # _reason reads one line
}

# In a partial clone git fetches a missing object by itself, unbounded, on any read
# that touches it. The scan's own reads never do, so the one bounded fetch is the only
# way the commit arrives.
@test "#1097 selfcert: a head the repo directory lacks is fetched by id, bounded, then scanned; in a partial clone too" {
    local clone kind
    local -a filter
    _req "[\"$GBT\"]"
    _sc_put "$WF" 'on: push'
    _sc_head
    _sc_origin
    printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = fetch ] && exec sleep 30; done\nexec git "$@"\n' > "$DEVAGENT_TMP/gitshim"
    chmod +x "$DEVAGENT_TMP/gitshim"
    for kind in full partial; do
        echo "kind=$kind" >&2
        clone="$DEVAGENT_TMP/clone-$kind"
        filter=()
        [ "$kind" = full ] || filter=(--filter=blob:none)
        git clone -q --single-branch -b main "${filter[@]}" "file://$SC_ORIGIN" "$clone"      # main only
        GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL=none run git -C "$clone" cat-file -e "$PR_HEAD^{commit}"
        [ "$status" -ne 0 ]                     # the PR head is not in this clone
        _set source_dir "$clone"
        # a fetch that hangs is cut at the bound: the diff is unknown
        DEVAGENT_GIT="$DEVAGENT_TMP/gitshim" DEVAGENT_MERGEMR_FETCH_SECS=1 run "$MM" "$TEST_PROJECT" </dev/null
        _stop_is 21 "$(_sc_unknown "${PR_HEAD:0:7} is not a commit in $clone")"
        _unstuck
        _run                                    # one fetch of the missing commit from default_baseline's remote
        _stop_is 21 "$(_sc_text "$WF")"
        [ -z "$(git -C "$clone" for-each-ref --contains "$PR_HEAD")" ]      # no ref was written for it
        [ ! -e "$clone/.git/FETCH_HEAD" ]
        _unstuck
    done
}

@test "#843 a failed object fetch prints nothing of git's" {
    local clone="$DEVAGENT_TMP/clone-843"
    _req "[\"$GBT\"]"
    _sc_put "$WF" 'on: push'
    _sc_head
    _sc_origin
    git clone -q --single-branch -b main "file://$SC_ORIGIN" "$clone"
    _set source_dir "$clone"
    printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = fetch ] && { : > "$DEVAGENT_TMP/fetch-ran"; echo "fatal: marker-843" >&2; exit 1; }; done\nexec git "$@"\n' \
        > "$DEVAGENT_TMP/gitshim"
    chmod +x "$DEVAGENT_TMP/gitshim"
    DEVAGENT_TMP="$DEVAGENT_TMP" DEVAGENT_GIT="$DEVAGENT_TMP/gitshim" run "$MM" "$TEST_PROJECT" </dev/null
    [ -e "$DEVAGENT_TMP/fetch-ran" ]
    [[ "$output" != *"marker-843"* ]]
}

# The entry check and the diff must read an entry the same way: literally. A form git
# would otherwise read as pathspec magic names a path for one and nothing for the other.
@test "#1097 selfcert: a required_checks_paths entry written as pathspec magic names no path: it stops \"unknown\", never matching nothing" {
    local main e
    main="$(git -C "$SOURCE_DIR" rev-parse main)"
    _req "[\"$GBT\"]"
    _sc_put scripts/ci/x.sh 'echo x'
    _sc_head
    _proj_key required_checks_paths '["scripts/ci/"]'
    for e in ':/scripts/ci/' ':(top)scripts/ci/' ':(literal)scripts/ci/'; do
        sed -i "s|^required_checks_paths = .*|required_checks_paths = [\"$e\"]|" "$CFG"
        grep -qxF "required_checks_paths = [\"$e\"]" "$CFG"
        _run
        echo "entry=$e" >&2
        _stop_is 21 "$(_sc_unknown "required_checks_paths entry '$e' names no path at ${main:0:7} or ${PR_HEAD:0:7}; fix the key, or merge the base forward")"
        _unstuck
    done
    [ ! -e "$MERGE_LOG" ]
    # the remedy: the path as git stores it names the changed file
    sed -i 's|^required_checks_paths = .*|required_checks_paths = ["scripts/ci/"]|' "$CFG"
    _run
    _stop_is 21 "$(_sc_text scripts/ci/x.sh)"
}

@test "#1097 selfcert: a tagged file that cannot be read at the base, or at the head, stops \"unknown\", never as a file with no tag line" {
    local side nth at
    _req "[\"$GBT\"]"
    _sc_put tests/a.bats '#!/usr/bin/env bats' "$TAGLINE" '# a body line'
    _sc_base
    _sc_put tests/a.bats '#!/usr/bin/env bats' '# bats file_tags=slow,gitbash' '# a body line'
    _sc_head
    # a git whose nth `cat-file blob` fails. One file changed, so the 1st call reads it
    # at the base and the 2nd at the head.
    printf '%s\n' '#!/usr/bin/env bash' \
        'if [[ " $* " == *" cat-file blob "* ]]; then' \
        '    n=$(( $(cat "$BLOB_COUNT" 2>/dev/null || echo 0) + 1 ))' \
        '    echo "$n" > "$BLOB_COUNT"' \
        '    [ "$n" -ne "$FAIL_BLOB" ] || exit 3' \
        'fi' \
        'exec git "$@"' > "$DEVAGENT_TMP/gitshim"
    chmod +x "$DEVAGENT_TMP/gitshim"
    export BLOB_COUNT="$DEVAGENT_TMP/blob-count"
    for side in base head; do
        if [ "$side" = base ]; then nth=1 at="$SC_BASE"; else nth=2 at="$PR_HEAD"; fi
        rm -f "$BLOB_COUNT"
        FAIL_BLOB="$nth" DEVAGENT_GIT="$DEVAGENT_TMP/gitshim" run "$MM" "$TEST_PROJECT" </dev/null
        echo "side=$side" >&2
        _stop_is 21 "$(_sc_unknown "tests/a.bats at ${at:0:7} cannot be read in $SOURCE_DIR (git cat-file exited 3)")"
        _unstuck
    done
    [ ! -e "$MERGE_LOG" ]
    _run                                        # readable again: the edited tag line is what stops
    _stop_is 21 "$(_sc_text tests/a.bats)"
}

@test "#1097 selfcert: in a partial clone a file that is not there is never fetched: the diff is unknown until the operator fetches it" {
    local clone="$DEVAGENT_TMP/partial" at_base at_head
    _req "[\"$GBT\"]"
    _sc_put tests/a.bats '#!/usr/bin/env bats' "$TAGLINE" '# a body line'
    _sc_base
    _sc_put tests/a.bats '#!/usr/bin/env bats' '# a body line'      # the tag line removed
    _sc_head
    at_base="$(git -C "$SOURCE_DIR" rev-parse "$SC_BASE:tests/a.bats")"
    at_head="$(git -C "$SOURCE_DIR" rev-parse "$PR_HEAD:tests/a.bats")"
    _sc_origin
    git clone -q --no-checkout --filter=blob:none "file://$SC_ORIGIN" "$clone"    # every commit and tree, no file
    _set source_dir "$clone"
    _run
    _stop_is 21 "$(_sc_unknown "tests/a.bats at ${SC_BASE:0:7} cannot be read in $clone (git cat-file exited 128)")"
    git -C "$clone" rev-list --objects --missing=print "$SC_BASE" | grep -qxF "?$at_base"      # still not there
    # the remedy: the operator fetches what is missing, then unstuck
    git -C "$clone" fetch -q origin "$at_base" "$at_head"
    _unstuck
    _run
    _stop_is 21 "$(_sc_text tests/a.bats)"
    [ ! -e "$MERGE_LOG" ]
}

# commands/mergemr.md is read by an agent (Issue-461). It names rule 21 and how the
# operator acknowledges it; the acknowledgment is never in a fenced block, which an
# agent reads as a command to run.
@test "#1097 selfcert docs: commands/mergemr.md has rule 21, the order sentence and the operator's acknowledgment, outside every fence" {
    local doc="$DEVAGENT_ROOT/commands/mergemr.md" flat
    flat="$(tr '\n' ' ' < "$doc")"
    grep -q '^| 21 | ' "$doc"
    [[ "$flat" == *'rules 20-21 are operator-only stops; each row states where it sits in the order'* ]]
    [[ "$flat" == *'echo "<verified_head> <reason>" > <issue-dir>/.devagent-selfcert-ack'* ]]
    [[ "$flat" == *'Only the operator writes this file, never an agent'* ]]
    # the stop's text as the script prints it, the issue directory as a placeholder
    grep -qF 'record the review in <issue-dir>/.devagent-selfcert-ack as commands/mergemr.md "Escapes" describes, then /devagent:unstuck' "$doc"
    run awk '/^```/ { f = !f; next } f && /selfcert-ack/ { n++ } END { exit n > 0 }' "$doc"
    [ "$status" -eq 0 ]
}
