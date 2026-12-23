#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/lib_worktree_gitbash.bats — the #944 worktree tests that prove something only
# against Windows git's own output, which spells paths C:/... where the shell has /c/... or
# /tmp/.... Everything else about scripts/lib/worktree.sh is in lib_worktree.bats (untagged).
# Paths are recorded as git prints them: a deleted path recorded through an MSYS mount
# (/tmp/...) does not match git's C:/... entry (a documented limit).
load 'helpers/common'

setup() {
    devagent_test_setup
    local l
    for l in paths io config state active worktree; do
        # shellcheck source=/dev/null
        . "$DEVAGENT_ROOT/scripts/lib/$l.sh"
    done
    git -C "$SOURCE_DIR" worktree add -q --detach "$DEVAGENT_TMP/wt"
    WT="$(git -C "$DEVAGENT_TMP/wt" rev-parse --show-toplevel)"
}
teardown() { devagent_test_teardown; }

# _spellings <path>: the path as git prints it and, for C:/..., as /c/... and c:\...
_spellings() {
    printf '%s\n' "$1"
    [[ $1 =~ ^([A-Za-z]):(/.*)$ ]] || return 0
    printf '/%s%s\n' "${BASH_REMATCH[1],,}" "${BASH_REMATCH[2]}"
    printf '%s:%s\n' "${BASH_REMATCH[1],,}" "${BASH_REMATCH[2]//\//\\}"
}

@test "#944 real porcelain: a worktree is listed and live in every spelling" {
    local p
    while IFS= read -r p; do
        worktree_listed "$SOURCE_DIR" "$p" || { echo "not listed: $p"; return 1; }
        worktree_live "$SOURCE_DIR" "$p" || { echo "not live: $p ($WORKTREE_WHY)"; return 1; }
        [ "$WORKTREE_KIND" = linked ]
    done < <(_spellings "$WT")
}

@test "#944 real porcelain: a deleted worktree is still listed, and the printed restore works" {
    rm -rf "$DEVAGENT_TMP/wt"
    local p remedy cmd
    while IFS= read -r p; do
        worktree_listed "$SOURCE_DIR" "$p" || { echo "not listed: $p"; return 1; }
    done < <(_spellings "$WT")
    remedy="$(worktree_dead_remedy "$TEST_PROJECT" Issue-1 "$WT")"
    cmd="$(grep -oE "git -C '[^']*' worktree add -f [^;]*" <<<"$remedy")"
    bash -c "$cmd"
    worktree_live "$SOURCE_DIR" "$WT"
}
