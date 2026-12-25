#!/usr/bin/env bats
# tests/lib_worktree.bats — scripts/lib/worktree.sh (#944): an issue's recorded worktree.
# The tests that need Windows git's own porcelain are in lib_worktree_gitbash.bats, which
# carries the gitbash tag; this file does not.
load 'helpers/common'
. "${BATS_TEST_DIRNAME}/lib/printed-command.bash"

setup() {
    devagent_test_setup
    CFG="$HOME/.claude/devagent/config.toml"
    STATE="$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    WT="$DEVAGENT_TMP/wt"
    local l
    for l in paths io config state active worktree; do
        # shellcheck source=/dev/null
        . "$DEVAGENT_ROOT/scripts/lib/$l.sh"
    done
}
teardown() { cd /; devagent_test_teardown; }

_mk_wt() { git -C "$SOURCE_DIR" worktree add -q --detach "$WT"; }
_record() { devagent_state_set "$STATE" context.Issue-1.worktree_path "$1"; }
_record_branch() { devagent_state_set "$STATE" context.Issue-1.branch "$1"; }

# _live <path>: worktree_live in this shell (it sets globals); LIVE_RC holds its code.
_live() { LIVE_RC=0; worktree_live "$SOURCE_DIR" "$1" || LIVE_RC=$?; }

# _remedy: the remedy for the recorded path $WT, in REMEDY.
_remedy() { REMEDY="$(worktree_dead_remedy "$TEST_PROJECT" Issue-1 "$WT")"; echo "remedy: $REMEDY"; }

# _run_printed <extended regex>: run the one printed command that matches it (up to the
# clause separator), with <remote> filled in.
_run_printed() { run_printed "${REMEDY//<remote>/origin}" "$1"; }
ADD_RE="git -C '[^']*' worktree add[^;]*"
REMOVE_RE="git -C '[^']*' worktree remove '[^']*'"

# --- paths ---------------------------------------------------------------------------

@test "#944 path_norm agrees with hook_path_norm on every spelling the spec pins" {
    local line n=0 mine theirs
    while IFS= read -r line; do
        eval "set -- ${line#*_norm_is }"
        mine="$(worktree_path_norm "$1")"
        theirs="$(bash -c '. "$1"; hook_path_norm "$2"' _ "$DEVAGENT_ROOT/hooks/lib/hook-common.sh" "$1")"
        [ "$mine" = "$theirs" ] || { echo "'$1': '$mine' vs '$theirs'"; return 1; }
        [ -z "$1" ] || [ -n "$mine" ]
        n=$((n + 1))
    done < <(grep -E '^  _norm_is ' "$DEVAGENT_ROOT/tests/hooks-scaffold.bats")
    [ "$n" -ge 20 ]
}

@test "#944 a missing path matches porcelain's C:/x/wt in all four spellings" {
    [ ! -e /c/x ] && [ ! -e c:/x ] || skip "a real C:/x exists"
    printf '%s\n' '#!/usr/bin/env bash' 'printf "worktree C:/src\nHEAD 0\n\nworktree C:/x/wt\nHEAD 0\ndetached\n\n"' > "$DEVAGENT_TMP/fakegit"
    chmod +x "$DEVAGENT_TMP/fakegit"
    export DEVAGENT_GIT="$DEVAGENT_TMP/fakegit"
    local p
    for p in 'C:/x/wt' 'c:\x\wt' '/c/x/wt' 'C:/x/wt/'; do
        run worktree_listed "$SOURCE_DIR" "$p"
        [ "$status" -eq 0 ] || { echo "not listed: $p"; return 1; }
    done
    for p in 'C:/x/wt2' '/d/x/wt' 'c:/x/Wt' 'C:/x/wt/sub'; do
        run worktree_listed "$SOURCE_DIR" "$p"
        [ "$status" -eq 1 ] || { echo "status $status: $p"; return 1; }
    done
}

@test "#944 existing paths compare by identity, not spelling" {
    mkdir "$DEVAGENT_TMP/a" "$DEVAGENT_TMP/b"
    ln -s "$DEVAGENT_TMP/a" "$DEVAGENT_TMP/link"
    worktree_path_same "$DEVAGENT_TMP/a" "$DEVAGENT_TMP/link"
    run worktree_path_same "$DEVAGENT_TMP/a" "$DEVAGENT_TMP/b"
    [ "$status" -eq 1 ]
    run worktree_path_same "" ""
    [ "$status" -eq 1 ]
    run worktree_path_same "$DEVAGENT_TMP/a" ""
    [ "$status" -eq 1 ]
}

@test "#944 a missing path matches through the part of it that exists" {
    mkdir -p "$DEVAGENT_TMP/real/sub"
    ln -s "$DEVAGENT_TMP/real" "$DEVAGENT_TMP/link"
    worktree_path_same "$DEVAGENT_TMP/link/gone" "$DEVAGENT_TMP/real/gone"
    worktree_path_same "$DEVAGENT_TMP/real//gone/" "$DEVAGENT_TMP/real/gone"
    worktree_path_same "$DEVAGENT_TMP/link/gone/too" "$DEVAGENT_TMP/real/gone/too"
    local other
    for other in real/gone2 real/sub real/sub/gone real/gone/too gone; do
        run worktree_path_same "$DEVAGENT_TMP/link/gone" "$DEVAGENT_TMP/$other"
        [ "$status" -eq 1 ] || { echo "status $status: $other"; return 1; }
    done
    run worktree_path_same gone "$DEVAGENT_TMP/real/gone"
    [ "$status" -eq 1 ]
}

@test "#944 worktree_path_for: the configured root, the default root, and a fork issue's leaf" {
    [ "$(worktree_path_for "$TEST_PROJECT" Issue-1)" = "$SOURCE_DIR-wt/issue-1" ]
    devagent_config_set "$CFG" "project.$TEST_PROJECT.worktree_root" "$DEVAGENT_TMP/root"
    [ "$(worktree_path_for "$TEST_PROJECT" Issue-1)" = "$DEVAGENT_TMP/root/issue-1" ]
    [ "$(worktree_path_for "$TEST_PROJECT" Issue-Fork-42)" = "$DEVAGENT_TMP/root/issue-fork-42" ]
    devagent_config_unset "$CFG" "project.$TEST_PROJECT.worktree_root"
    devagent_config_unset "$CFG" "project.$TEST_PROJECT.source_dir"
    run worktree_path_for "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
}

# --- recorded ------------------------------------------------------------------------

@test "#944 worktree_recorded: absent, empty, quoted-empty and null are not recorded; a path is" {
    run worktree_recorded "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    local v
    cp "$STATE" "$DEVAGENT_TMP/state.clean"
    for v in '' '\"\"' null; do                       # as TOML basic-string bodies
        { cat "$DEVAGENT_TMP/state.clean"; printf '\n[context.Issue-1]\nworktree_path = "%s"\n' "$v"; } > "$STATE"
        [ "$(_devagent_toml get "$STATE" context.Issue-1.worktree_path)" = "${v//\\/}" ]
        run worktree_recorded "$TEST_PROJECT" Issue-1
        [ "$status" -eq 1 ] || { echo "recorded: <$v> status $status"; return 1; }
        [ -z "$output" ]
    done
    _record "$WT"
    run worktree_recorded "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$output" = "$WT" ]
}

@test "#944 worktree_recorded: source_dir itself is not recorded" {
    ln -s "$SOURCE_DIR" "$DEVAGENT_TMP/srclink"
    mkdir "$SOURCE_DIR/sub"
    _mk_wt
    local p
    for p in "$SOURCE_DIR" "$SOURCE_DIR/" "$DEVAGENT_TMP/srclink"; do
        _record "$p"
        run worktree_recorded "$TEST_PROJECT" Issue-1
        [ "$status" -eq 1 ] || { echo "recorded: $p"; return 1; }
        [ -z "$output" ]
    done
    cd "$SOURCE_DIR"
    for p in "$WT" "$SOURCE_DIR/sub" .; do
        _record "$p"
        run worktree_recorded "$TEST_PROJECT" Issue-1
        [ "$status" -eq 0 ] || { echo "not recorded: $p"; return 1; }
        [ "$output" = "$p" ]
    done
}

@test "#944 worktree_recorded never returns another issue's path" {
    mkdir -p "$DEVDOC_DIR/Issue-2"
    devagent_state_set "$STATE" active_issue Issue-2
    devagent_state_set "$STATE" worktree_path "$WT"
    run worktree_recorded "$TEST_PROJECT" Issue-2
    [ "$status" -eq 0 ]
    [ "$output" = "$WT" ]                       # control: the top level answers for its own issue
    run worktree_recorded "$TEST_PROJECT" Issue-1
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    run worktree_recorded "$TEST_PROJECT" ""
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "#944 worktree_recorded: an unreadable state file is rc 2" {
    printf 'this is = not = valid toml\n' >> "$STATE"
    run worktree_recorded "$TEST_PROJECT" Issue-1
    [ "$status" -eq 2 ]
}

# --- live ----------------------------------------------------------------------------

@test "#944 worktree_live: a linked worktree is live, also through a symlink" {
    _mk_wt
    _live "$WT"
    [ "$LIVE_RC" -eq 0 ]
    [ "$WORKTREE_KIND" = linked ]
    ln -s "$WT" "$DEVAGENT_TMP/wtlink"
    _live "$DEVAGENT_TMP/wtlink"
    [ "$LIVE_RC" -eq 0 ]
    [ "$WORKTREE_KIND" = linked ]
}

@test "#944 worktree_live: an empty directory inside another repository is not live" {
    git init -q "$DEVAGENT_TMP/outer"
    mkdir "$DEVAGENT_TMP/outer/left"
    # control: the check active_tree_resolve uses does pass there
    git -C "$DEVAGENT_TMP/outer/left" rev-parse --is-inside-work-tree
    _live "$DEVAGENT_TMP/outer/left"
    [ "$LIVE_RC" -eq 1 ]
    [ -z "$WORKTREE_KIND" ]
    [ "$WORKTREE_WHY" = missing ]
}

@test "#944 worktree_live: missing, relative, subdirectory-of-a-worktree and unrelated-repository paths are not live" {
    _live "$WT"
    [ "$LIVE_RC" -eq 1 ]
    [ "$WORKTREE_WHY" = missing ]
    _mk_wt
    mkdir "$WT/sub"
    _live "$WT/sub"
    [ "$LIVE_RC" -eq 1 ]
    [ "$WORKTREE_WHY" = missing ]
    cd "$DEVAGENT_TMP"
    _live wt
    [ "$LIVE_RC" -eq 1 ]
    [ "$WORKTREE_WHY" = relative ]
    git init -q "$DEVAGENT_TMP/other"
    _live "$DEVAGENT_TMP/other"
    [ "$LIVE_RC" -eq 1 ]
    [ "$WORKTREE_WHY" = other ]
}

# _both <clone> <accepted|refused>: active_guard_tree (from inside <clone>, about to measure
# source_dir) and worktree_live must give the same verdict, and it must be the pinned one.
_both() {
    local guard=refused live=refused out
    out="$(cd "$1" && ACTIVE_TREE_DIR="$SOURCE_DIR" ACTIVE_TREE_FROM=config && active_guard_tree t 2>&1)" || true
    [[ "$out" != *"separate clone"* ]] || guard=accepted
    _live "$1"
    if [ "$LIVE_RC" -eq 0 ]; then [ "$WORKTREE_KIND" = clone ]; live=accepted; fi
    [ "$guard" = "$2" ] && [ "$live" = "$2" ] || { echo "$1: guard=$guard live=$live want $2 ($out)"; return 1; }
}

@test "#944 worktree_live accepts exactly the clones active_guard_tree does" {
    local u=https://example.invalid/acme/testproj c
    git clone -q "$SOURCE_DIR" "$DEVAGENT_TMP/bypath"
    git clone -q "$DEVAGENT_TMP/bypath" "$DEVAGENT_TMP/cloneofclone"
    git clone -q "$SOURCE_DIR" "$DEVAGENT_TMP/noorigin"
    git -C "$DEVAGENT_TMP/noorigin" remote remove origin
    _both "$DEVAGENT_TMP/bypath" accepted             # its origin is source_dir's path; source_dir has none
    _both "$DEVAGENT_TMP/cloneofclone" refused
    _both "$DEVAGENT_TMP/noorigin" refused            # neither side has one
    git clone -q "$SOURCE_DIR" "$DEVAGENT_TMP/byurl"
    git -C "$DEVAGENT_TMP/byurl" remote set-url origin "$u"
    git -C "$SOURCE_DIR" remote add origin "$u.git"
    _both "$DEVAGENT_TMP/byurl" accepted              # equal but for .git
    _both "$DEVAGENT_TMP/noorigin" refused            # only one side has one
    git -C "$DEVAGENT_TMP/byurl" remote set-url origin https://example.invalid/acme/else
    _both "$DEVAGENT_TMP/byurl" refused
    git -C "$SOURCE_DIR" remote set-url origin "$DEVAGENT_TMP/noorigin"
    _both "$DEVAGENT_TMP/noorigin" accepted           # source_dir was cloned from the recorded tree
}

@test "#944 an exported GIT_DIR does not change what worktree_live and worktree_listed see" {
    _mk_wt
    git init -q "$DEVAGENT_TMP/other"
    export GIT_DIR="$DEVAGENT_TMP/other/.git" GIT_WORK_TREE="$DEVAGENT_TMP/other"
    _live "$WT"
    local listed=0
    worktree_listed "$SOURCE_DIR" "$WT" || listed=$?
    [ "$GIT_DIR" = "$DEVAGENT_TMP/other/.git" ]     # the caller's own environment is left alone
    unset GIT_DIR GIT_WORK_TREE
    [ "$LIVE_RC" -eq 0 ]
    [ "$listed" -eq 0 ]
}

@test "#944 head_branch: a branch, also beside a same-named tag; empty when detached; rc 2 when unreadable" {
    _mk_wt
    run worktree_head_branch "$WT"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    git -C "$WT" checkout -q -b feat/x
    git -C "$WT" tag feat/x
    run worktree_head_branch "$WT"
    [ "$status" -eq 0 ]
    [ "$output" = feat/x ]
    run worktree_head_branch "$DEVAGENT_TMP/nowhere"
    [ "$status" -eq 2 ]
}

@test "#944 a failing worktree list is rc 2, and not live" {
    _mk_wt
    cat > "$DEVAGENT_TMP/fakegit" <<'SH'
#!/usr/bin/env bash
case " $* " in *" worktree list "*) echo "fatal: simulated" >&2; exit 128 ;; esac
exec git "$@"
SH
    chmod +x "$DEVAGENT_TMP/fakegit"
    export DEVAGENT_GIT="$DEVAGENT_TMP/fakegit"
    run worktree_listed "$SOURCE_DIR" "$WT"
    [ "$status" -eq 2 ]
    _live "$WT"
    [ "$LIVE_RC" -eq 1 ]
    [ "$WORKTREE_WHY" = unlistable ]
    _remedy
    [[ "$REMEDY" == *"git could not list the worktrees of '$SOURCE_DIR'"* ]]
    [[ "$REMEDY" != *"origin"* ]]
    rm -rf "$WT"                                        # a missing path gets the same answer
    _remedy
    [[ "$REMEDY" == *"git could not list the worktrees of '$SOURCE_DIR'"* ]]
    [[ "$REMEDY" != *"worktree add"* ]]
    [[ "$REMEDY" != *"clear the record"* ]]
}

# --- the remedy: every printed command is run ----------------------------------------

@test "#944 worktree_dead_remedy: the printed restore works" {
    # unregistered, no branch recorded
    _remedy
    [[ "$REMEDY" != *"worktree add -f"* ]]
    _run_printed "$ADD_RE"
    _live "$WT"; [ "$LIVE_RC" -eq 0 ]
    # registered (the directory was deleted), no branch recorded
    rm -rf "$WT"
    _remedy
    [[ "$REMEDY" == *"worktree add -f"* ]]
    _run_printed "$ADD_RE"
    _live "$WT"; [ "$LIVE_RC" -eq 0 ]
    # registered, on a recorded branch
    git -C "$WT" checkout -q -b fix/1-x
    _record_branch fix/1-x
    rm -rf "$WT"
    _remedy
    _run_printed "$ADD_RE"
    _live "$WT"; [ "$LIVE_RC" -eq 0 ]
    [ "$(git -C "$WT" symbolic-ref --short HEAD)" = fix/1-x ]
    # unregistered, on a recorded branch, with something else at the path
    git -C "$SOURCE_DIR" worktree remove "$WT"
    mkdir "$WT" && touch "$WT/keep"
    _remedy
    [[ "$REMEDY" == *"move '$WT' aside, then "* ]]
    mv "$WT" "$DEVAGENT_TMP/aside"
    _run_printed "$ADD_RE"
    _live "$WT"; [ "$LIVE_RC" -eq 0 ]
    [ -f "$DEVAGENT_TMP/aside/keep" ]
}

@test "#944 worktree_dead_remedy: a recorded branch that is in use elsewhere or gone is dealt with first" {
    git -C "$SOURCE_DIR" checkout -q -b fix/1-x
    _record_branch fix/1-x
    _remedy
    [[ "$REMEDY" == *"switch '$SOURCE_DIR' off fix/1-x, then "* ]]
    git -C "$SOURCE_DIR" checkout -q main
    _run_printed "$ADD_RE"
    _live "$WT"; [ "$LIVE_RC" -eq 0 ]
    git -C "$SOURCE_DIR" worktree remove "$WT"
    # gone here, present on a remote
    git init -q --bare "$DEVAGENT_TMP/r.git"
    git -C "$SOURCE_DIR" remote add origin "$DEVAGENT_TMP/r.git"
    git -C "$SOURCE_DIR" push -q origin fix/1-x
    git -C "$SOURCE_DIR" branch -q -D fix/1-x
    _remedy
    _run_printed "git -C '[^']*' branch fix/1-x origin/fix/1-x"
    _run_printed "$ADD_RE"
    _live "$WT"; [ "$LIVE_RC" -eq 0 ]
}

@test "#944 worktree_dead_remedy: a branch held by another deleted worktree is freed first" {
    git -C "$SOURCE_DIR" worktree add -q -b fix/1-x "$DEVAGENT_TMP/old"
    rm -rf "$DEVAGENT_TMP/old"
    _record_branch fix/1-x
    _remedy
    [[ "$REMEDY" != *"switch "* ]]
    _run_printed "$REMOVE_RE"
    _run_printed "$ADD_RE"
    _live "$WT"; [ "$LIVE_RC" -eq 0 ]
}

@test "#944 worktree_dead_remedy: a directory inside a checkout is never moved" {
    mkdir "$SOURCE_DIR/sub"
    touch "$SOURCE_DIR/sub/f"
    git -C "$SOURCE_DIR" add sub
    git -C "$SOURCE_DIR" commit -q -m sub
    WT="$SOURCE_DIR/sub"
    _remedy
    [[ "$REMEDY" == *"is a directory inside the checkout '$SOURCE_DIR'"*"[context.Issue-1].worktree_path in $STATE"* ]]
    [[ "$REMEDY" != *"aside"* ]]
    [[ "$REMEDY" != *"worktree add"* ]]
}

# _clear_and_branch: follow the printed clear clause, then step 8.
_clear_and_branch() {
    [[ "$REMEDY" == *"clear the record: "* ]]
    [[ "$REMEDY" == *"[context.Issue-1].worktree_path = \"\""*"$STATE"* ]]
    if grep -qE "$REMOVE_RE" <<<"$REMEDY"; then _run_printed "$REMOVE_RE"; fi
    _record ""
    devagent_state_set "$STATE" worktree_path ""
    if [[ "$REMEDY" == *"[context.Issue-1].branch = \"\""* ]]; then _record_branch ""; fi
    run "$DEVAGENT_ROOT/scripts/branch.sh" "$TEST_PROJECT" Issue-1
    echo "$output"
    [ "$status" -eq 0 ]
}

@test "#944 worktree_dead_remedy: the printed clear works with use_worktree=false" {
    printf bug > "$DEVDOC_DIR/Issue-1/.devagent-type"; printf x > "$DEVDOC_DIR/Issue-1/.devagent-title"
    _record "$WT"
    _remedy                                             # unregistered, no branch recorded
    [[ "$REMEDY" != *"worktree remove"* ]]
    _clear_and_branch
    # registered, with the issue's branch checked out in the deleted worktree
    git -C "$SOURCE_DIR" checkout -q main
    git -C "$SOURCE_DIR" worktree add -q "$WT" fix/1-x
    rm -rf "$WT"
    _record "$WT"
    _remedy
    [[ "$REMEDY" == *"worktree remove"* ]]
    _clear_and_branch
    [ "$(git -C "$SOURCE_DIR" symbolic-ref --short HEAD)" = fix/1-x ]
}

@test "#944 worktree_dead_remedy: the clear clause under use_worktree=true, and when it is left out" {
    printf bug > "$DEVDOC_DIR/Issue-1/.devagent-type"; printf x > "$DEVDOC_DIR/Issue-1/.devagent-title"
    devagent_config_set_bool "$CFG" "project.$TEST_PROJECT.use_worktree" true
    WT="$SOURCE_DIR-wt/issue-1"
    mkdir -p "$WT" && touch "$WT/keep"
    _remedy                                             # step 8 would fail on the leftover
    [[ "$REMEDY" != *"clear the record"* ]]
    rm -rf "$WT"
    git -C "$SOURCE_DIR" worktree add -q --detach "$WT"
    rm -rf "$WT"
    _record "$WT"
    _remedy                                             # registered and deleted, at the default path
    _clear_and_branch
    git -C "$SOURCE_DIR" worktree remove "$WT"
    _remedy                                             # branch.sh recorded a branch: it exists
    [[ "$REMEDY" != *"clear the record"* ]]
    [[ "$REMEDY" == *"worktree add"* ]]
    git -C "$SOURCE_DIR" branch -q -D fix/1-x
    _record "$WT"
    _remedy                                             # the recorded branch is gone too
    [[ "$REMEDY" == *"to give up the commits of fix/1-x"* ]]
    _clear_and_branch
}

@test "#944 worktree_dead_remedy: the clear works for a recorded branch that is gone, use_worktree=false" {
    printf bug > "$DEVDOC_DIR/Issue-1/.devagent-type"; printf x > "$DEVDOC_DIR/Issue-1/.devagent-title"
    _record "$WT"
    _record_branch fix/1-x
    _remedy
    [[ "$REMEDY" == *"to give up the commits of fix/1-x"* ]]
    _clear_and_branch
}

@test "#944 worktree_dead_remedy: a leftover directory git still lists is moved before the clear too" {
    printf bug > "$DEVDOC_DIR/Issue-1/.devagent-type"; printf x > "$DEVDOC_DIR/Issue-1/.devagent-title"
    _mk_wt
    rm -rf "$WT"
    mkdir "$WT"
    _record "$WT"
    _remedy
    [[ "$REMEDY" == *"clear the record: move '$WT' aside, then run git -C "* ]]
    mv "$WT" "$DEVAGENT_TMP/aside"
    _clear_and_branch
}

@test "#944 worktree_dead_remedy: an unrecognised checkout is never moved, and the origin fix works" {
    git clone -q "$SOURCE_DIR" "$WT"
    git -C "$WT" remote set-url origin https://user:s3cret@example.invalid/a/b
    git -C "$SOURCE_DIR" remote add origin https://example.invalid/acme/testproj.git
    _live "$WT"
    [ "$LIVE_RC" -eq 1 ]
    [ "$WORKTREE_WHY" = other ]
    _remedy
    [[ "$REMEDY" != *"aside"* ]]
    [[ "$REMEDY" != *"worktree add"* ]]
    [[ "$REMEDY" != *"s3cret"* ]]
    [[ "$REMEDY" != *"example.invalid"* ]]
    [[ "$REMEDY" == *"git -C '$WT' remote set-url origin <url>"* ]]
    git -C "$WT" remote set-url origin "$(git -C "$SOURCE_DIR" remote get-url origin)"
    _live "$WT"
    [ "$LIVE_RC" -eq 0 ]
}

@test "#944 worktree_dead_remedy: a relative record only asks for the absolute path" {
    WT=rel/wt
    _remedy
    [ "$REMEDY" = "record the worktree's absolute path under [context.Issue-1].worktree_path in $STATE" ]
}

@test "#944 worktree_dead_remedy with no source_dir prints only the clear clause" {
    devagent_config_unset "$CFG" "project.$TEST_PROJECT.source_dir"
    run env -u DEVAGENT_GIT bash -c 'set -euo pipefail
        for l in paths io config state active worktree; do . "$1/scripts/lib/$l.sh"; done
        worktree_dead_remedy "$2" Issue-1 "$3"' _ "$DEVAGENT_ROOT" "$TEST_PROJECT" "$WT"
    [ "$status" -eq 0 ]
    [[ "$output" == "clear the record: "* ]]
    [[ "$output" != *"git -C ''"* ]]
    [[ "$output" != *"worktree add"* ]]
}

# --- worktree_stamp (#689) -----------------------------------------------------------

@test "#689 worktree_stamp: a clean linked worktree" {
    type worktree_stamp
    git -C "$SOURCE_DIR" worktree add -q -b fix/1-x "$WT"
    worktree_stamp "$WT"
    [ "$WORKTREE_STAMP" = "head: $(git -C "$WT" rev-parse HEAD)  dirty: no
tree: $(cd "$WT" && pwd -P)
branch: fix/1-x" ]
}

@test "#689 worktree_stamp: an untracked file is dirty: yes; a detached HEAD is (detached)" {
    type worktree_stamp
    _mk_wt
    touch "$WT/new.sh"
    worktree_stamp "$WT"
    [[ "$WORKTREE_STAMP" == *"  dirty: yes"$'\n'*$'\n'"branch: (detached)" ]]
}

@test "#689 worktree_stamp: no commit, a failing git status or an unreadable branch is rc 1 with a reason" {
    type worktree_stamp
    local rc
    git -c init.defaultBranch=main init -q "$DEVAGENT_TMP/unborn"
    rc=0; worktree_stamp "$DEVAGENT_TMP/unborn" || rc=$?
    [ "$rc" -eq 1 ]
    [[ "$WORKTREE_STAMP_WHY" == *"commit"* ]]
    [ -z "$WORKTREE_STAMP" ]

    # HEAD on a ref outside refs/heads: git names a commit but no branch, and that is not
    # a detached HEAD.
    _mk_wt
    git -C "$SOURCE_DIR" update-ref refs/remotes/origin/x HEAD
    git -C "$WT" symbolic-ref HEAD refs/remotes/origin/x
    rc=0; worktree_stamp "$WT" || rc=$?
    [ "$rc" -eq 1 ]
    [[ "$WORKTREE_STAMP_WHY" == *"branch"* ]]

    printf '%s\n' '#!/usr/bin/env bash' \
        'case " $* " in *" status "*) exit 128 ;; esac' 'exec git "$@"' > "$DEVAGENT_TMP/fakegit"
    chmod +x "$DEVAGENT_TMP/fakegit"
    export DEVAGENT_GIT="$DEVAGENT_TMP/fakegit"
    rc=0; worktree_stamp "$SOURCE_DIR" || rc=$?
    [ "$rc" -eq 1 ]
    [[ "$WORKTREE_STAMP_WHY" == *"status"* ]]
    [ -z "$WORKTREE_STAMP" ]
}

@test "#689 worktree_stamp: does not rewrite the measured tree's index" {
    type worktree_stamp
    local f="$SOURCE_DIR/stamped.txt" before
    echo a > "$f"
    git -C "$SOURCE_DIR" add stamped.txt
    git -C "$SOURCE_DIR" commit -q -m stamped
    touch -t 200101010000 "$f"              # stat-dirty: a plain git status refreshes the index
    before="$(cksum < "$SOURCE_DIR/.git/index")"
    worktree_stamp "$SOURCE_DIR"
    [[ "$WORKTREE_STAMP" == *"  dirty: no"* ]]
    [ "$(cksum < "$SOURCE_DIR/.git/index")" = "$before" ]
}

@test "#689 worktree_stamp: an exported GIT_DIR does not change the stamp" {
    type worktree_stamp
    git -C "$SOURCE_DIR" worktree add -q -b fix/1-x "$WT"
    git -c init.defaultBranch=main init -q "$DEVAGENT_TMP/other"
    worktree_stamp "$WT"
    local want="$WORKTREE_STAMP"
    export GIT_DIR="$DEVAGENT_TMP/other/.git" GIT_WORK_TREE="$DEVAGENT_TMP/other"
    worktree_stamp "$WT"
    unset GIT_DIR GIT_WORK_TREE
    [ "$WORKTREE_STAMP" = "$want" ]
}
