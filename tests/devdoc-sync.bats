#!/usr/bin/env bats
# bats file_tags=gitbash
# tests/devdoc-sync.bats — #1148: cleanup's devDoc sync with origin
# (devdoc_sync in scripts/lib/devdoc-repo.sh), over a real bare origin and two
# clones: A stands in for the other machine, B for this one. Each helper test
# passes B's subdirectory proj/ as devdoc_dir, as a project's devdoc_dir is.
bats_require_minimum_version 1.5.0
load 'helpers/devdoc-sync'
. "${BATS_TEST_DIRNAME}/lib/changelog-text.bash"

setup() {
    R="$(mktemp -d -t devdoc-sync-XXXXXX)"
    export DEVAGENT_ROOT="$BATS_TEST_DIRNAME/.."
    unset DEVAGENT_DEVDOC_LOCK_TOKEN
    export DEVAGENT_DEVDOC_LOCK_TIMEOUT=2
    sync_fixture "$R"
}
teardown() { chmod -R u+w "$R" 2>/dev/null || true; rm -rf "$R"; }

# _fns <name>… — every name is a defined function (L45: a 127 never passes a test).
_fns() {
    local f bad=()
    for f in "$@"; do [ "$(type -t "$f")" = function ] || bad+=("$f"); done
    [ "${#bad[@]}" -eq 0 ] || { printf 'not a function: %s\n' "${bad[@]}" >&2; return 1; }
}

@test "#1148 sync helpers exist (task 1: the fixture)" {
    _fns sync_fixture sync_commit sync_other sync_snapshot sync_run sync_git_wrapper
    [ "$(git -C "$SYNC_B" rev-parse HEAD)" = "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" ]
    [ -f "$SYNC_B_DOC/WBS.md" ]
    [ -f "$SYNC_B/hd/keep1" ]
    [ -f "$SYNC_B/.gitignore" ]
    [ "$(git -C "$SYNC_B" config user.email)" = t@example.com ]
}

_libs() { . "$DEVAGENT_ROOT/scripts/lib/io.sh"; . "$DEVAGENT_ROOT/scripts/lib/devdoc-repo.sh"; }

@test "#1148 sync helpers exist (task 2: the budget primitives, via devdoc-repo.sh)" {
    _libs
    _fns bounded_now_us bounded_secs_left _upstream_fetch_branch merge_forward_merge
}

@test "#1148 sync helpers exist (task 3: the sync)" {
    _libs
    _fns devdoc_sync devdoc_sync_repo devdoc_unpushed_text _devdoc_sync_state _devdoc_sync_track _devdoc_sync_hold
}

# _st <clone> <path> — the two porcelain status letters of <path>.
_st() { git -C "$1" status --porcelain -- "$2" | cut -c1-2; }
# _calls <wrapper dir> <sub> — how many <sub> calls the wrapper logged.
_calls() { grep -cx -- "$2" "$1/calls" || true; }
# _elapsed <cmd…> — run <cmd…>, ignore its status, and set ELAPSED_US to its wall
# time in µs (empty without bash 5's EPOCHREALTIME). Call it bare, never in $( ).
_elapsed() {
    local t0="${EPOCHREALTIME:-}"
    ELAPSED_US=""
    "$@" || true
    [ -n "$t0" ] || return 0
    ELAPSED_US=$(( ${EPOCHREALTIME//[.,]/} - ${t0//[.,]/} ))
}
# _sync_fail <wrapper dir> — print SYNC_LINE and the wrapper's timestamped calls log
# to stderr, and fail: a red budget leg shows where its time went (#1210).
_sync_fail() {
    {
        printf 'SYNC_LINE=%s\n' "${SYNC_LINE-}"
        printf 'calls log (%s/calls):\n' "$1"
        cat "$1/calls" 2>/dev/null || true
    } >&2
    return 1
}

@test "#1148 diverged: one devagent merge on origin and HEAD; local edits survive" {
    sync_other a.txt 'from A' 'A: a.txt'
    T="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    sync_commit "$SYNC_B" b.txt 'from B' 'B: b.txt'
    H="$(git -C "$SYNC_B" rev-parse HEAD)"
    printf 'edited\n' >> "$SYNC_B/ed"; cp "$SYNC_B/ed" "$BATS_TEST_TMPDIR/ed"
    printf 'staged\n' >> "$SYNC_B/st"; git -C "$SYNC_B" add st
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_RC" = 0 ]; [ "$SYNC_OUTCOME" = merged ]; [ -z "$SYNC_LINE" ]
    M="$(git -C "$SYNC_B" rev-parse HEAD)"
    [ "$M" = "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" ]
    [ "$(git -C "$SYNC_B" log -1 --format=%P "$M")" = "$H $T" ]
    [ "$(git -C "$SYNC_B" log -1 --format='%an <%ae>|%cn <%ce>' "$M")" = 'devagent <devagent@local>|devagent <devagent@local>' ]
    [[ "$(git -C "$SYNC_B" log -1 --format='%s' "$M")" == *main*Issue-7* ]]
    ! git -C "$SYNC_B" log -1 --format='%ae %ce' "$M" | grep -q t@example.com || false
    [ "$(cat "$SYNC_B/a.txt")" = 'from A' ]
    cmp "$SYNC_B/ed" "$BATS_TEST_TMPDIR/ed"
    [ "$(_st "$SYNC_B" ed)" = ' M' ]
    [ "$(_st "$SYNC_B" st)" = 'M ' ]
}

@test "#1148 ahead only, with a local merge and a tag named main" {
    git -C "$SYNC_B" checkout -q -b side
    sync_commit "$SYNC_B" side.txt side 'B: side'
    git -C "$SYNC_B" checkout -q main
    sync_commit "$SYNC_B" b.txt b 'B: b'
    git -C "$SYNC_B" merge -q --no-ff -m 'local merge' side
    git -C "$SYNC_B" tag main
    H="$(git -C "$SYNC_B" rev-parse refs/heads/main)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_RC" = 0 ]; [ "$SYNC_OUTCOME" = pushed ]
    [ "$(git -C "$SYNC_B" rev-parse refs/heads/main)" = "$H" ]
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$H" ]
    ! git -C "$SYNC_ORIGIN" rev-parse -q --verify refs/heads/heads/main || false
}

@test "#1148 behind only: fast-forward, no push" {
    sync_other a.txt 'from A' 'A: a.txt'
    T="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" log)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_RC" = 0 ]; [ "$SYNC_OUTCOME" = fast-forwarded ]
    [ "$(git -C "$SYNC_B" rev-parse HEAD)" = "$T" ]
    [ "$(cat "$SYNC_B/a.txt")" = 'from A' ]
    [ "$(_calls "$BATS_TEST_TMPDIR/w" merge)" -ge 1 ]
    [ "$(_calls "$BATS_TEST_TMPDIR/w" push)" = 0 ]
}

@test "#1148 new remote: empty origin receives HEAD" {
    git -c init.defaultBranch=main init -q --bare "$R/empty.git"
    git -C "$SYNC_B" remote set-url origin "$R/empty.git"
    sync_commit "$SYNC_B" b.txt b 'B: b'
    H="$(git -C "$SYNC_B" rev-parse HEAD)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_RC" = 0 ]; [ "$SYNC_OUTCOME" = pushed ]
    [ "$(git -C "$R/empty.git" rev-parse refs/heads/main)" = "$H" ]
    [ "$(git -C "$SYNC_B" rev-parse HEAD)" = "$H" ]
    [ "$(git -C "$SYNC_B" rev-parse refs/remotes/origin/main)" = "$H" ]
}

@test "#1148 same: no push; a lagging tracking ref catches up" {
    seed="$(git -C "$SYNC_B" rev-parse HEAD)"
    sync_other a.txt 'from A' 'A: a.txt'
    git -C "$SYNC_B" pull -q --ff-only origin main
    git -C "$SYNC_B" update-ref refs/remotes/origin/main "$seed"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" log)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_RC" = 0 ]; [ "$SYNC_OUTCOME" = same ]
    [ "$(git -C "$SYNC_B" rev-parse refs/remotes/origin/main)" = "$(git -C "$SYNC_B" rev-parse HEAD)" ]
    [ "$(_calls "$BATS_TEST_TMPDIR/w" push)" = 0 ]
}

@test "#1148 narrowed fetch refspec: tracking ref is the pushed SHA" {
    git -C "$SYNC_B" config remote.origin.fetch '+refs/heads/other:refs/remotes/origin/other'
    sync_commit "$SYNC_B" b.txt b 'B: b'
    H="$(git -C "$SYNC_B" rev-parse HEAD)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_OUTCOME" = pushed ]
    [ "$(git -C "$SYNC_B" rev-parse refs/remotes/origin/main)" = "$H" ]
    _libs
    rc=0; devdoc_unpushed_text "$SYNC_B" main || rc=$?
    [ "$rc" -eq 1 ]
}

@test "#1148 sync helpers exist (task 4: refusals)" {
    _libs
    _fns devdoc_mid_operation
}

# _refuses <token> [--no-origin] — the sync warns with <token> and changes nothing.
_refuses() {
    local before after
    before="$(sync_snapshot "$SYNC_B" ${2:-})"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_RC" = 1 ] || { echo "rc=$SYNC_RC outcome=$SYNC_OUTCOME line=$SYNC_LINE" >&2; return 1; }
    [ "$SYNC_REASON" = "$1" ] || { echo "reason=$SYNC_REASON (want $1): $SYNC_LINE" >&2; return 1; }
    after="$(sync_snapshot "$SYNC_B" ${2:-})"
    [ "$after" = "$before" ] || { echo "snapshot changed:" >&2; diff <(echo "$before") <(echo "$after") >&2; return 1; }
}
# _leg <name> — a fresh fixture under $R/<name> with origin one commit ahead of B.
_leg() { sync_fixture "$R/$1"; sync_other a.txt 'from A' 'A: a.txt'; }
_lockdir() { printf '%s/devagent-devdoc.lock\n' "$(cd "$SYNC_B" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"; }
_stub_holder() {
    mkdir "$1"
    printf '%s\n' token=4242.1700000000.7 pid=4242 host=otherhost issue=Issue-9 \
        start=2026-11-01T10:00:00Z cmd=cleanup.sh > "$1/holder"
}

@test "#1148 conflict on WBS.md: named, nothing changed" {
    sync_other proj/WBS.md '# proj WBS from A' 'A: WBS'
    sync_commit "$SYNC_B" proj/WBS.md '# proj WBS from B' 'B: WBS'
    _refuses conflict
    # #1365: both sides rewrote the title line (and dropped the rows), so the entry merge
    # refuses too, naming the entry; the hand-merge remedy stays.
    [[ "$SYNC_LINE" == *"conflicts in proj/WBS.md: the text before the first row differs on both sides."* ]]
    [[ "$SYNC_LINE" == *"by hand"* ]]
}

@test "#1148 in the way: edited, deleted, untracked and ignored files named and intact" {
    # leg a: git's own pre-check
    git -C "$SYNC_A" rm -q mod2 >/dev/null
    printf 'origin mod2\n' > "$SYNC_A/mod2"; printf 'origin new1\n' > "$SYNC_A/new1"; printf 'origin x\n' > "$SYNC_A/x.ign"
    git -C "$SYNC_A" add mod2 new1; git -C "$SYNC_A" add -f x.ign
    git -C "$SYNC_A" commit -q -m 'A: mod2 new1 x.ign'; git -C "$SYNC_A" push -q origin main 2>/dev/null
    printf 'B edit\n' >> "$SYNC_B/mod2"; printf 'B new1\n' > "$SYNC_B/new1"; printf 'B x\n' > "$SYNC_B/x.ign"
    cp "$SYNC_B/mod2" "$SYNC_B/new1" "$SYNC_B/x.ign" "$BATS_TEST_TMPDIR/"
    _refuses in-the-way
    [[ "$SYNC_LINE" == *mod2* && "$SYNC_LINE" == *new1* && "$SYNC_LINE" == *x.ign* ]]
    [[ "$SYNC_LINE" == *"Commit the edits to mod2"* ]]
    [[ "$SYNC_LINE" == *"aside (origin now tracks them)"* ]]
    [[ "$SYNC_LINE" != *discard* && "$SYNC_LINE" != *"add -f"* ]]
    for f in mod2 new1 x.ign; do cmp "$SYNC_B/$f" "$BATS_TEST_TMPDIR/$f"; done
    # leg b: an unstaged deletion of a file origin changed refuses before the move
    sync_fixture "$R/b"
    sync_other mod5 'origin mod5' 'A: mod5'
    rm "$SYNC_B/mod5"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" log)"
    _refuses in-the-way
    [[ "$SYNC_LINE" == *"Commit the edits to mod5"* ]]
    [[ "$SYNC_LINE" != *discard* && "$SYNC_LINE" != *"add -f"* ]]
    [ "$(_calls "$BATS_TEST_TMPDIR/w" merge)" = 0 ]
    [ ! -e "$SYNC_B/mod5" ]
    # leg c: a file origin deleted too is not in the way: the move goes ahead, losing nothing
    sync_fixture "$R/c"
    git -C "$SYNC_A" rm -q mod5; git -C "$SYNC_A" commit -q -m 'A: rm mod5'; git -C "$SYNC_A" push -q origin main 2>/dev/null
    rm "$SYNC_B/mod5"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_OUTCOME" = fast-forwarded ] || { echo "$SYNC_REASON: $SYNC_LINE" >&2; false; }
    [ "$(git -C "$SYNC_B" rev-parse HEAD)" = "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" ]
    [ -z "$(git -C "$SYNC_B" status --porcelain)" ]
}

@test "#1148 merge.autoStash=true: same refusal; the staged change kept" {
    git -C "$SYNC_B" config merge.autoStash true
    sync_other mod2 'origin mod2' 'A: mod2'
    printf 'B edit\n' >> "$SYNC_B/mod2"
    _refuses in-the-way
    [ -z "$(git -C "$SYNC_B" stash list)" ]
    sync_fixture "$R/d"                                              # T1's diverged case
    git -C "$SYNC_B" config merge.autoStash true
    sync_other a.txt 'from A' 'A: a.txt'
    sync_commit "$SYNC_B" b.txt b 'B: b'
    printf 'staged\n' >> "$SYNC_B/st"; git -C "$SYNC_B" add st
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_OUTCOME" = merged ]
    [ "$(_st "$SYNC_B" st)" = 'M ' ]
    [ -z "$(git -C "$SYNC_B" stash list)" ]
}

@test "#1148 HEAD moved: the late commit is kept" {
    sync_other a.txt 'from A' 'A: a.txt'
    sync_commit "$SYNC_B" b.txt b 'B: b'
    o="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" commit-before-merge)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = head-moved ]
    [[ "$SYNC_LINE" == *"HEAD moved while the sync ran"* ]]
    git -C "$SYNC_B" cat-file -e HEAD:late.txt
    [ "$(git -C "$SYNC_B" log -1 --format=%s)" = late ]
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$o" ]
}

@test "#1148 HEAD moved: branch switched before the hold" {
    sync_other a.txt 'from A' 'A: a.txt'
    o="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"; m="$(git -C "$SYNC_B" rev-parse refs/heads/main)"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" switch-before-lock)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = head-moved ]
    [ "$(git -C "$SYNC_B" rev-parse refs/heads/main)" = "$m" ]
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$o" ]
}

@test "#1148 state refusals: own reason, nothing changed" {
    _leg a; git -C "$SYNC_B" rev-parse HEAD > "$SYNC_B/.git/MERGE_HEAD"
    _refuses mid-merge
    [[ "$SYNC_LINE" == *"(main): the repository is mid-merge."*"Finish the merge by hand"* ]]
    _leg b1; mkdir "$SYNC_B/.git/rebase-merge"
    _refuses mid-rebase
    _leg b2; sync_commit "$SYNC_B" b.txt b 'B: b'
    git -C "$SYNC_B" rebase -q --no-ff -x false HEAD~1 >/dev/null 2>&1 || true
    [ -d "$SYNC_B/.git/rebase-merge" ]
    _refuses mid-rebase
    [[ "$SYNC_LINE" == *"(detached HEAD): the repository is mid-rebase."* ]]
    _leg c; git -C "$SYNC_B" branch up
    sync_commit "$SYNC_B" mod2 'B side' 'B: mod2'
    git -C "$SYNC_B" checkout -q up; sync_commit "$SYNC_B" mod2 'up side' 'up: mod2'; git -C "$SYNC_B" checkout -q main
    git -C "$SYNC_B" rebase -q --apply up >/dev/null 2>&1 || true
    [ -d "$SYNC_B/.git/rebase-apply" ]
    _refuses mid-rebase
    _leg d; git -C "$SYNC_B" checkout -q -b pick
    sync_commit "$SYNC_B" mod2 'pick side' 'pick: mod2'; git -C "$SYNC_B" checkout -q main
    sync_commit "$SYNC_B" mod2 'main side' 'main: mod2'
    git -C "$SYNC_B" cherry-pick pick >/dev/null 2>&1 || true
    [ -e "$SYNC_B/.git/CHERRY_PICK_HEAD" ]
    _refuses mid-cherry-pick
    _leg e; sync_commit "$SYNC_B" mod2 one 'B: one'; c1="$(git -C "$SYNC_B" rev-parse HEAD)"
    sync_commit "$SYNC_B" mod2 two 'B: two'
    git -C "$SYNC_B" revert --no-edit "$c1" >/dev/null 2>&1 || true
    [ -e "$SYNC_B/.git/REVERT_HEAD" ]
    _refuses mid-revert
    _leg f; git -C "$SYNC_B" checkout -q --detach
    _refuses detached
    [[ "$SYNC_LINE" == *"(detached HEAD): HEAD is detached."* ]]
    [[ "$SYNC_LINE" != *"commits not on"* ]]
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=0                           # legs g, h, j: the refusal, without the wait (#1056)
    sync_fixture "$R/g"; sync_commit "$SYNC_B" b.txt b 'B: b'; : > "$SYNC_B/.git/index.lock"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$R/g/w" log)"
    _refuses index-lock
    [[ "$SYNC_LINE" == *"another git process holds "*"/.git/index.lock."* ]]   # git's absolute form (C:/… under Git Bash)
    [ "$(_calls "$R/g/w" push)" = 0 ]
    unset DEVAGENT_GIT
    _leg h; sync_commit "$SYNC_B" a.txt 'B a' 'B: a.txt'; : > "$SYNC_B/.git/index.lock"
    _refuses index-lock
    sync_fixture "$R/i"; git -c init.defaultBranch=main init -q "$R/i/u"; _sync_ident "$R/i/u"
    sync_commit "$R/i/u" other.txt other 'unrelated'
    git -c init.defaultBranch=main init -q --bare "$R/i/u.git"; git -C "$R/i/u" push -q "$R/i/u.git" main 2>/dev/null
    git -C "$SYNC_B" remote set-url origin "$R/i/u.git"
    _refuses unrelated --no-origin
    [[ "$SYNC_LINE" == *"main and origin/main share no history"* ]]
    _leg j; sync_commit "$SYNC_B" b.txt b 'B: b'
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$R/j/w" lock-merges:999)"
    before="$(sync_snapshot "$SYNC_B")"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = index-lock ]
    rm "$SYNC_B/.git/index.lock"                                     # the wrapper's stand-in for another process
    [ "$(sync_snapshot "$SYNC_B")" = "$before" ]
    [ "$(_calls "$R/j/w" push)" = 0 ]
}

# --- #1056: the hold waits out a briefly held index.lock -----------------------

# _diverged_with <wrapper mode> [<bound ms>] — B and origin diverged, B's git wrapped.
_diverged_with() {
    sync_other a.txt 'from A' 'A: a.txt'
    sync_commit "$SYNC_B" b.txt b 'B: b'
    W="$BATS_TEST_TMPDIR/w"
    DEVAGENT_GIT="$(sync_git_wrapper "$W" "$1")"; export DEVAGENT_GIT
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS="${2:-30000}" DEVAGENT_DEVDOC_INDEX_POLL_MS=10
}

@test "#1056 sync waits out an index.lock found before the move" {
    sync_commit "$SYNC_B" b.txt b 'B: b'
    # count the symbolic-ref calls (one per state read) up to the hold's first; the
    # second read inside the hold is the wait's re-read, and it finds the lock gone
    W="$BATS_TEST_TMPDIR/w"
    DEVAGENT_GIT="$(sync_git_wrapper "$W" unlock-at:symbolic-ref:3)"; export DEVAGENT_GIT
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=30000 DEVAGENT_DEVDOC_INDEX_POLL_MS=10
    : > "$SYNC_B/.git/index.lock"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_RC" = 0 ] || { echo "$SYNC_LINE" >&2; false; }
    [ "$SYNC_OUTCOME" = pushed ]
    [ "$(_calls "$W" symbolic-ref)" -ge 3 ]
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$(git -C "$SYNC_B" rev-parse HEAD)" ]
    ! grep -q 'waiting for' "$SYNC_ERR" || false             # the sync promises one line at most
}

@test "#1056 sync waits out an index.lock that appears at the move" {
    _diverged_with lock-merges:2
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_RC" = 0 ] || { echo "$SYNC_LINE" >&2; false; }
    [ "$SYNC_OUTCOME" = merged ]
    [ -z "$SYNC_LINE" ]
    [ -z "$SYNC_REASON" ]
    [ "$(_calls "$W" merge)" -eq 3 ]
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$(git -C "$SYNC_B" rev-parse HEAD)" ]
    [ "$(git -C "$SYNC_B" rev-list --count --merges HEAD)" -eq 1 ]
    [ -e "$SYNC_B/a.txt" ]
    [ -z "$(git -C "$SYNC_B" status --porcelain)" ]
}

@test "#1056 sync refuses head-moved when HEAD moves during the wait" {
    _diverged_with lock-then:commit
    o="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = head-moved ] || { echo "$SYNC_REASON: $SYNC_LINE" >&2; false; }
    [ "$(_calls "$W" merge)" -eq 1 ]
    [ "$(git -C "$SYNC_B" log -1 --format=%s)" = late ]
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$o" ]
}

@test "#1056 sync refuses mid-merge when a merge starts during the wait" {
    _diverged_with lock-then:merging
    before="$(git -C "$SYNC_B" rev-parse HEAD; git -C "$SYNC_B" ls-files -s)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = mid-merge ] || { echo "$SYNC_REASON: $SYNC_LINE" >&2; false; }
    [ "$(_calls "$W" merge)" -eq 1 ]                         # the move is not run over it
    [ "$(_calls "$W" reset)" -eq 0 ]
    [ -e "$SYNC_B/.git/MERGE_HEAD" ]
    [ "$(git -C "$SYNC_B" rev-parse HEAD; git -C "$SYNC_B" ls-files -s)" = "$before" ]
}

# _foreign_merge_case <wrapper mode> — B's branch `side` conflicts with B's main in st,
# which origin changed too, so the move would touch the path of that merge.
_foreign_merge_case() {
    git -C "$SYNC_B" checkout -q -b side; sync_commit "$SYNC_B" st side 'side: st'
    git -C "$SYNC_B" checkout -q main; sync_commit "$SYNC_B" st main 'B: st'
    git -C "$SYNC_B" push -q origin main 2>/dev/null
    git -C "$SYNC_A" pull -q --ff-only origin main 2>/dev/null
    sync_other st 'from A' 'A: st'
    sync_commit "$SYNC_B" b.txt b 'B: b'
    W="$BATS_TEST_TMPDIR/w"
    DEVAGENT_GIT="$(sync_git_wrapper "$W" "$1")"; export DEVAGENT_GIT
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=30000 DEVAGENT_DEVDOC_INDEX_POLL_MS=10
}
# _foreign_merge_kept <reason> <merge calls> — refused, and the other merge's conflict stands.
_foreign_merge_kept() {
    [ "$SYNC_REASON" = "$1" ] || { echo "$SYNC_REASON: $SYNC_LINE" >&2; return 1; }
    [ "$(_calls "$W" merge)" -eq "$2" ]
    [ "$(_calls "$W" reset)" -eq 0 ]
    [ "$(git -C "$SYNC_B" ls-files -u -- st | wc -l)" -eq 3 ]
    grep -q '^<<<<<<<' "$SYNC_B/st"
    [ "$(_calls "$W" push)" = 0 ]
}

@test "#1056 sync leaves a merge that ends as the pre-check's wait does" {
    _foreign_merge_case unlock-at:symbolic-ref:3+foreign-merge:1
    : > "$SYNC_B/.git/index.lock"
    sync_run "$SYNC_B_DOC" Issue-7 30
    _foreign_merge_kept mid-merge 1
    [ -e "$SYNC_B/.git/MERGE_HEAD" ]
}

@test "#1056 sync leaves a merge that ends as the move's wait does" {
    _foreign_merge_case lock-merges:1+foreign-merge:2
    sync_run "$SYNC_B_DOC" Issue-7 30
    _foreign_merge_kept mid-merge 2
    [ -e "$SYNC_B/.git/MERGE_HEAD" ]
}

@test "#1056 sync leaves unmerged entries that no operation marks" {
    _foreign_merge_case foreign-merge:1:bare
    sync_run "$SYNC_B_DOC" Issue-7 30
    _foreign_merge_kept git-failed 1
    [[ "$SYNC_LINE" == *"unmerged files"* ]]
}

@test "#1056 sync refuses index-lock past the bound" {
    _diverged_with lock-merges:999 50
    before="$(sync_snapshot "$SYNC_B")"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = index-lock ] || { echo "$SYNC_REASON: $SYNC_LINE" >&2; false; }
    [ "$(_calls "$W" merge)" -ge 2 ]
    [ "$(_calls "$W" push)" = 0 ]
    [ -e "$SYNC_B/.git/index.lock" ]                         # never removed by the sync
    rm "$SYNC_B/.git/index.lock"
    [ "$(sync_snapshot "$SYNC_B")" = "$before" ]
}

@test "#1148 busy lock: skipped for this close" {
    sync_commit "$SYNC_B" b.txt b 'B: b'
    _stub_holder "$(_lockdir)"
    export DEVAGENT_DEVDOC_LOCK_TIMEOUT=60                           # only the deadline can end the wait in time
    export DEVAGENT_DEVDOC_LOCK_DEADLINE=1                           # in the past: one attempt
    local t0=$SECONDS
    _refuses lock-busy
    [ "$SYNC_OUTCOME" = skipped ]
    [[ "$SYNC_LINE" == *"the devDoc lock is busy"*"the next close retries"* ]]
    ! grep -q 'rm -f' "$SYNC_ERR" || false
    [ $((SECONDS - t0)) -lt 10 ]
}

@test "#1148 lock wait spends no network budget" {
    sync_commit "$SYNC_B" b.txt b 'B: b'
    lp="$(_lockdir)"; _stub_holder "$lp"
    export DEVAGENT_DEVDOC_LOCK_TIMEOUT=20
    ( sleep 4; rm -rf "$lp" ) >/dev/null 2>&1 3>&- &
    sync_run "$SYNC_B_DOC" Issue-7 3
    [ "$SYNC_OUTCOME" = pushed ] || { echo "$SYNC_LINE" >&2; false; }
}

@test "#1148 other skips" {
    sync_commit "$SYNC_B" b.txt b 'B: b'
    mkdir "$BATS_TEST_TMPDIR/empty"
    SYNC_PATH="$BATS_TEST_TMPDIR/empty" DEVAGENT_GIT="$(command -v git)" _refuses no-timeout
    [ "$SYNC_OUTCOME" = skipped ]
    [[ "$SYNC_LINE" == *"(main): timeout(1) is not on PATH"*"1 commits not on origin/main"* ]]
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" fail-argv:--git-common-dir:128)"
    _refuses lock-location
    [[ "$SYNC_LINE" == *"the devDoc lock location cannot be determined"* ]]
}

# _partway_fixture — origin modifies hd/keep1 and mod2, deletes del3 and adds add4;
# B has st staged and ed edited (outside the move).
_partway_fixture() {
    printf 'origin keep1\n' > "$SYNC_A/hd/keep1"; printf 'origin mod2\n' > "$SYNC_A/mod2"
    git -C "$SYNC_A" rm -q del3; printf 'origin add4\n' > "$SYNC_A/add4"
    git -C "$SYNC_A" add -A; git -C "$SYNC_A" commit -q -m 'A: partway'; git -C "$SYNC_A" push -q origin main 2>/dev/null
    printf 'staged\n' >> "$SYNC_B/st"; git -C "$SYNC_B" add st
    printf 'edited\n' >> "$SYNC_B/ed"
}
_porcelain() { git -C "$SYNC_B" status --porcelain --untracked-files=all --ignored; }

@test "#1148 part-way: porcelain restored exactly, held file named" {
    _partway_fixture
    cp "$SYNC_B/hd/keep1" "$BATS_TEST_TMPDIR/keep1"
    p0="$(_porcelain)"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" partway:hd/keep1)"
    _refuses part-way
    [ "$(_porcelain)" = "$p0" ]
    [[ "$SYNC_LINE" == *"stopped part-way at hd/keep1: Permission denied"* ]]
    [[ "$SYNC_LINE" == *"the move was undone"* ]]
    [[ "$SYNC_LINE" == *"Free or fix access to hd/keep1"* ]]
    cmp "$SYNC_B/hd/keep1" "$BATS_TEST_TMPDIR/keep1"
    [ ! -e "$SYNC_B/add4" ]
}

@test "#1056 part-way during another process's revert is undone, the revert kept" {
    sync_commit "$SYNC_B" b.txt b 'B: b'
    _partway_fixture
    p0="$(_porcelain)"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" foreign-revert+partway:hd/keep1)"
    sync_run "$SYNC_B_DOC" Issue-7 30                                # git does not refuse a move over a revert
    [ "$SYNC_REASON" = part-way ] || { echo "$SYNC_REASON: $SYNC_LINE" >&2; false; }
    [[ "$SYNC_LINE" == *"the move was undone"* ]]
    git -C "$SYNC_B" rev-parse -q --verify REVERT_HEAD
    [ "$(git -C "$SYNC_B" status --porcelain -- b.txt)" = "D  b.txt" ]
    [ "$(_porcelain | grep -vxF 'D  b.txt')" = "$p0" ]
}

@test "#1148 part-way: a named path git already deleted is restored, not exempt" {
    _partway_fixture
    cp "$SYNC_B/mod2" "$BATS_TEST_TMPDIR/mod2"
    p0="$(_porcelain)"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" partway:mod2:create)"
    _refuses part-way
    [ "$(_porcelain)" = "$p0" ]
    [[ "$SYNC_LINE" == *"stopped part-way at mod2: Permission denied; the move was undone"* ]]
    cmp "$SYNC_B/mod2" "$BATS_TEST_TMPDIR/mod2"
}

@test "#1148 part-way keeps an unstaged edit on a staged-equals-origin path" {
    _partway_fixture
    printf 'origin mod2\n' > "$SYNC_B/mod2"; git -C "$SYNC_B" add mod2   # staged = origin's
    printf 'B further edit\n' >> "$SYNC_B/mod2"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" partway:hd/keep1:skip=mod2)"
    _refuses part-way
    [ "$(cat "$SYNC_B/mod2")" = "$(printf 'origin mod2\nB further edit')" ]
    [ "$(git -C "$SYNC_B" rev-parse :mod2)" = "$(git -C "$SYNC_ORIGIN" rev-parse main:mod2)" ]
    [[ "$SYNC_LINE" == *"the move was undone"* ]]
    [[ "$SYNC_LINE" != *"could not be restored"* ]]
}

@test "#1148 a move whose ref update fails (index and tree already moved) is undone" {
    _partway_fixture
    printf 'origin mod2\n' > "$SYNC_B/mod2"; git -C "$SYNC_B" add mod2   # a skip path: staged = origin's
    printf 'B further edit\n' >> "$SYNC_B/mod2"
    p0="$(_porcelain)"
    : > "$SYNC_B/.git/refs/heads/main.lock"                         # another git process holds the branch ref
    _refuses part-way                                                # real git: no wrapper
    [ "$(_porcelain)" = "$p0" ]
    [[ "$SYNC_LINE" == *"the move stopped part-way (git merge exited 128"*"; the move was undone"* ]]
    [ "$(cat "$SYNC_B/mod2")" = "$(printf 'origin mod2\nB further edit')" ]
    [ ! -e "$SYNC_B/add4" ]
    rm -f "$SYNC_B/.git/refs/heads/main.lock"                       # the next close finishes the move
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_OUTCOME" = fast-forwarded ] || { echo "$SYNC_REASON: $SYNC_LINE" >&2; false; }
}

@test "#1148 held deleted file: leftover, still pushes" {
    git -C "$SYNC_A" rm -q hd/hdel; git -C "$SYNC_A" commit -q -m 'A: rm hdel'; git -C "$SYNC_A" push -q origin main 2>/dev/null
    sync_commit "$SYNC_B" b.txt b 'B: b'
    H="$(git -C "$SYNC_B" rev-parse --short=7 HEAD)"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" unlink-warn:hd/hdel)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_RC" = 1 ]; [ "$SYNC_REASON" = leftover ]; [ "$SYNC_OUTCOME" = merged ]
    [ "$(git -C "$SYNC_B" rev-parse HEAD)" = "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" ]
    [[ "$SYNC_LINE" == "devDoc sync finished for "*"could not delete hd/hdel, which origin deleted (Permission denied)"* ]]
    [[ "$SYNC_LINE" == *"untracked copy of the version in $H"*"its content is in $H, so nothing is lost"* ]]
    [ "$(_st "$SYNC_B" hd/hdel)" = '??' ]
}

@test "#1148 unrestorable paths named as origin's content" {
    _partway_fixture
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" partway:hd/keep1+checkout-fail)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = part-way ]
    [[ "$SYNC_LINE" == *"; del3, mod2 could not be restored and hold origin's content, not a local edit"* ]]   # git's path order
    [[ "$SYNC_LINE" != *"the move was undone"* ]]
}

# _hold <path> <FileShare> <tag> — hold <path> open from another Windows process (read
# access, the given share mode) until _release <tag>; returns once the handle is open.
_hold() {
    local ready="$BATS_TEST_TMPDIR/ready-$3" stop="$BATS_TEST_TMPDIR/stop-$3" n=0
    powershell.exe -NoProfile -NonInteractive -Command "\$f=[IO.File]::Open('$(cygpath -w "$1")','Open','Read','$2'); New-Item -ItemType File -Path '$(cygpath -w "$ready")' | Out-Null; while (-not (Test-Path '$(cygpath -w "$stop")')) { Start-Sleep -Milliseconds 100 }; \$f.Close()" </dev/null >/dev/null 2>&1 3>&- &
    HOLD_PID=$!
    until [ -e "$ready" ] || [ "$n" -ge 300 ]; do sleep 0.1; n=$((n + 1)); done
    [ -e "$ready" ]
}
_release() { : > "$BATS_TEST_TMPDIR/stop-$1"; wait "$HOLD_PID" || true; }   # by the stop file, never by PID

@test "#1148 Windows: a file held open" {
    case "$(uname -s)" in MINGW*|MSYS*) ;; *) skip "holding a file open is Windows-only; 'part-way: porcelain restored exactly' covers the undo everywhere" ;; esac
    # leg a: a reader (a WBS viewer, a scanner) lets others read but not delete: git can
    # check the file, then cannot replace it, so the move stops part-way and is undone.
    _partway_fixture
    p0="$(_porcelain)"; cp "$SYNC_B/hd/keep1" "$BATS_TEST_TMPDIR/keep1"
    _hold "$SYNC_B/hd/keep1" Read a
    sync_run "$SYNC_B_DOC" Issue-7 30 || true
    _release a
    [ "$SYNC_REASON" = part-way ] || { echo "$SYNC_LINE" >&2; false; }
    [[ "$SYNC_LINE" == *"stopped part-way at hd/keep1: "*"the move was undone"* ]]
    [ "$(_porcelain)" = "$p0" ]
    cmp "$SYNC_B/hd/keep1" "$BATS_TEST_TMPDIR/keep1"
    # leg b: a holder that denies even reads. When git must read the file to trust it
    # (an index written in the file's second), it reads as edited and git refuses before
    # writing anything; otherwise the move stops part-way. Either way nothing changes.
    sync_fixture "$R/b"; _partway_fixture
    p0="$(_porcelain)"; cp "$SYNC_B/hd/keep1" "$BATS_TEST_TMPDIR/keep1b"
    _hold "$SYNC_B/hd/keep1" None b
    sync_run "$SYNC_B_DOC" Issue-7 30 || true
    _release b
    case "$SYNC_REASON" in in-the-way|part-way) ;; *) echo "$SYNC_LINE" >&2; false ;; esac
    [ "$(_porcelain)" = "$p0" ]
    cmp "$SYNC_B/hd/keep1" "$BATS_TEST_TMPDIR/keep1b"
}

@test "#1148 POSIX: real git, read-only directory" {
    case "$(uname -s)" in MINGW*|MSYS*) skip "a read-only directory does not hold a file on Windows; 'Windows: a file held open' covers it there" ;; esac
    [ "$(id -u)" != 0 ] || skip "root ignores directory permissions"
    _partway_fixture
    p0="$(_porcelain)"; cp "$SYNC_B/hd/keep1" "$BATS_TEST_TMPDIR/keep1"
    chmod a-w "$SYNC_B/hd"
    _refuses part-way
    chmod u+w "$SYNC_B/hd"
    [ "$(_porcelain)" = "$p0" ]
    [[ "$SYNC_LINE" == *"stopped part-way at hd/keep1: Permission denied"*"the move was undone"* ]]
    cmp "$SYNC_B/hd/keep1" "$BATS_TEST_TMPDIR/keep1"
    # leg b: origin also adds hd/add5, which git cannot create
    sync_fixture "$R/b"; _partway_fixture
    printf 'origin add5\n' > "$SYNC_A/hd/add5"; git -C "$SYNC_A" add hd/add5
    git -C "$SYNC_A" commit -q -m 'A: add5'; git -C "$SYNC_A" push -q origin main 2>/dev/null
    p0="$(_porcelain)"
    chmod a-w "$SYNC_B/hd"
    _refuses part-way
    chmod u+w "$SYNC_B/hd"
    [ "$(_porcelain)" = "$p0" ]
    [[ "$SYNC_LINE" == *"hd/add5: Permission denied"* ]]
    [ ! -e "$SYNC_B/hd/add5" ]
}

@test "#1148 held deleted file: a failed push after the leftover keeps both" {
    git -C "$SYNC_A" rm -q hd/hdel; git -C "$SYNC_A" commit -q -m 'A: rm hdel'; git -C "$SYNC_A" push -q origin main 2>/dev/null
    sync_commit "$SYNC_B" b.txt b 'B: b'
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" unlink-warn:hd/hdel+push-race)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = origin-moved ]
    [[ "$SYNC_LINE" == "devDoc sync refused for "*" Also: the move could not delete hd/hdel"* ]]
}

@test "#1148 fetch: removed origin fails; ref-lock race counts; one retry" {
    sync_commit "$SYNC_B" b.txt b 'B: b'                             # a: B ahead
    mv "$SYNC_ORIGIN" "$R/gone.git"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = fetch-failed ]; [ "$SYNC_OUTCOME" != pushed ]
    [[ "$SYNC_LINE" == *"the fetch failed (git ls-remote exited 128"* ]]
    [[ "$SYNC_LINE" == *"exited 128: "* ]]                           # #843: git's own text follows
    _leg b                                                           # b: behind, the ref-lock race
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$R/b/w" fetch-race)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_OUTCOME" = fast-forwarded ] || { echo "$SYNC_LINE" >&2; false; }
    [ "$(_calls "$R/b/w" fetch)" = 1 ]
    _leg c; DEVAGENT_GIT="$(sync_git_wrapper "$R/c/w" fetch-fail-once)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_RC" = 0 ]; [ "$SYNC_OUTCOME" = fast-forwarded ]
    [ "$(_calls "$R/c/w" fetch)" = 2 ]
    _leg d; DEVAGENT_GIT="$(sync_git_wrapper "$R/d/w" fetch-fail-always)"
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = fetch-failed ]
    [[ "$SYNC_LINE" == *"the fetch failed (git fetch exited 128)"* ]]
    run cat "$SYNC_ERR"
    [[ "$output" != *"synthetic fetch failure"* ]]                   # #843: the retry drops git's text
    [ "$(_calls "$R/d/w" fetch)" = 2 ]
    _leg e; DEVAGENT_GIT="$(sync_git_wrapper "$R/e/w" slow:ls-remote=3)"
    sync_run "$SYNC_B_DOC" Issue-7 2
    [ "$SYNC_REASON" = budget ]; [ "$SYNC_OUTCOME" = skipped ]
    [[ "$SYNC_LINE" == *"the time budget ran out (DEVAGENT_DEVDOC_SYNC_SECS=2)"* ]]
    grep -q '^end ls-remote .* term$' "$R/e/w/calls"
    [ "$(_calls "$R/e/w" fetch)" = 0 ]
}

@test "#1148 origin moved before the push" {
    sync_commit "$SYNC_B" b1.txt b1 'B: b1'; sync_commit "$SYNC_B" b2.txt b2 'B: b2'
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" push-race)"
    _refuses origin-moved --no-origin
    [[ "$SYNC_LINE" == *"origin/main moved before the push (fetch first): ! [rejected]"* ]]
    [[ "$SYNC_LINE" == *"2 commits not on origin/main"* ]]
    sync_fixture "$R/b"                                              # leg b: B fetched first
    sync_commit "$SYNC_B" b1.txt b1 'B: b1'
    DEVAGENT_GIT="$(sync_git_wrapper "$R/b/w" push-race-fetched)"
    _refuses origin-moved --no-origin
    [[ "$SYNC_LINE" == *"(non-fast-forward)"* ]]
}

@test "#1148 a push that lost origin's ref-lock race is origin-moved, not remote-refused" {
    sync_commit "$SYNC_B" b.txt b 'B: b'
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" push-lockref)"
    _refuses origin-moved --no-origin
    [[ "$SYNC_LINE" == *"origin/main moved during the push (another push updated it first): ! [remote rejected] main -> main (failed to update ref)."* ]]
    [[ "$SYNC_LINE" == *"The next close retries."* ]]
    [[ "$SYNC_LINE" != *"Fix what the remote names"* ]]
}

@test "#1148 remote refusal quotes the remote: line" {
    printf '#!/bin/sh\necho "devdoc is frozen for audit   "\nexit 1\n' > "$SYNC_ORIGIN/hooks/pre-receive"
    chmod +x "$SYNC_ORIGIN/hooks/pre-receive"
    sync_commit "$SYNC_B" b.txt b 'B: b'
    _refuses remote-refused
    [[ "$SYNC_LINE" == *"origin refused the push: remote: devdoc is frozen for audit; ! [remote rejected]"* ]]
    [[ "$SYNC_LINE" == *"Fix what the remote names"* ]]
    [[ "$SYNC_LINE" != *moved* ]]
    sync_fixture "$R/b"                                              # leg b: control characters never reach the line
    printf '#!/bin/sh\nprintf "x\\033[31mRED\\033[0m \\033]0;title\\007 y\\rremote: OVER\\n"\nexit 1\n' > "$SYNC_ORIGIN/hooks/pre-receive"
    chmod +x "$SYNC_ORIGIN/hooks/pre-receive"
    sync_commit "$SYNC_B" b.txt b 'B: b'
    sync_run "$SYNC_B_DOC" Issue-7 30
    [ "$SYNC_REASON" = remote-refused ]
    [[ "$SYNC_LINE" == *"RED"*"title"* ]]                                # quoted, whatever git's sideband did to it
    [[ ! "$SYNC_LINE" =~ [[:cntrl:]] ]]
}

@test "#1210 wrapper: slow:<sub>=<s>, bare slow:<s> and call lines" {
    local w l rc=0
    w="$(sync_git_wrapper "$R/n/w" slow:cat-file=1)"                # a named key slows any subcommand
    _elapsed "$w" -C "$SYNC_B" cat-file -e HEAD
    [ -z "$ELAPSED_US" ] || [ "$ELAPSED_US" -ge 1000000 ]
    w="$(sync_git_wrapper "$R/s/w" slow:20)"                       # the bare form: network calls only
    _elapsed "$w" -C "$SYNC_B" cat-file -e HEAD
    [ -z "$ELAPSED_US" ] || [ "$ELAPSED_US" -lt 10000000 ]
    w="$(sync_git_wrapper "$R/s1/w" slow:1)"
    _elapsed "$w" -C "$SYNC_B" ls-remote origin
    [ -z "$ELAPSED_US" ] || [ "$ELAPSED_US" -ge 1000000 ]
    w="$(sync_git_wrapper "$R/l/w" log)"; l="$R/l/w/calls"            # one call line per call, at its exit
    "$w" -C "$SYNC_B" rev-parse HEAD >/dev/null
    "$w" -C "$SYNC_B" cat-file -e HEAD
    "$w" -C "$SYNC_B" ls-remote origin >/dev/null
    "$w" -C "$SYNC_B" rev-parse --verify -q refs/heads/nosuch || rc=$?
    [ "$rc" -ne 0 ]
    [ "$(awk '$1 == "call" { printf "%s ", $2 }' "$l")" = 'rev-parse cat-file ls-remote rev-parse ' ]
    [ "$(grep -cE '^call [^ ]+ [0-9]* [0-9]* ([0-9]+|term)$' "$l")" = 4 ]
    [ "$(awk '$1 == "call" { s = $NF } END { print s }' "$l")" = "$rc" ]
    [ "$(grep -c '^start ' "$l")" = 1 ]
    [ "$(grep -c '^end ' "$l")" = 1 ]
    [ "$(_calls "$R/l/w" cat-file)" = 1 ]
    w="$(sync_git_wrapper "$R/t/w" slow:ls-remote=10)"              # a TERM'd call says so; 3 s to set its trap
    timeout 3 "$w" -C "$SYNC_B" ls-remote origin || true
    grep -Eq '^call ls-remote [0-9]* [0-9]* term$' "$R/t/w/calls"
    if [ -n "${EPOCHREALTIME:-}" ]; then
        [ "$(awk '$1 == "call" && ($3 == "" || $4 < $3)' "$l" "$R/t/w/calls" | wc -l)" -eq 0 ]
    fi
}

@test "#1210 leg diagnostics: _sync_fail prints SYNC_LINE and the timestamped calls log, and fails" {
    local w
    w="$(sync_git_wrapper "$R/d/w" log)"
    "$w" -C "$SYNC_B" rev-parse HEAD >/dev/null
    SYNC_LINE='marker 1210'
    run _sync_fail "$R/d/w"
    [ "$status" -eq 1 ]
    [[ "$output" == *"SYNC_LINE=marker 1210"* ]]
    [[ "$output" == *"calls log ("* ]]
    grep -Eq '^call rev-parse [0-9]* [0-9]* 0$' <<< "$output"
}

@test "#1148 push bounded by what is left of the budget" {
    sync_commit "$SYNC_B" b.txt b 'B: b'
    o="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$BATS_TEST_TMPDIR/w" slow:ls-remote=2,push=4)"
    sync_run "$SYNC_B_DOC" Issue-7 5                                 # ~3 s left for a 4 s push; the full knob (5 s) would let it finish
    [ "$SYNC_REASON" = budget ] || { echo "$SYNC_LINE" >&2; false; }
    grep -q '^end push .* term$' "$BATS_TEST_TMPDIR/w/calls"
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$o" ]
    sync_fixture "$R/b"; sync_commit "$SYNC_B" b.txt b 'B: b'      # leg b: under 1 s left, no push starts
    # left at the push gate = 3 - sleep - overhead, under 1 s for any sleep
    # >= 2, so more overhead only makes the budget skip more certain; a bigger budget
    # or a shorter sleep lets the push start (#1294)
    o="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    DEVAGENT_GIT="$(sync_git_wrapper "$R/b/w" slow:ls-remote=2.5)"   # 2.5, not 2.2: a wall-clock step back of up to ~0.5 s still leaves under 1 s (#1294)
    w0="${EPOCHREALTIME:-}"; w0="${w0//[.,]/}"; m0=""
    if [ -r /proc/uptime ]; then read -r m0 _ < /proc/uptime || m0=""; fi
    sr=0; sync_run "$SYNC_B_DOC" Issue-7 3 || sr=$?
    w1="${EPOCHREALTIME:-}"; w1="${w1//[.,]/}"; m1=""
    if [ -r /proc/uptime ]; then read -r m1 _ < /proc/uptime || m1=""; fi
    if [ -n "$w0" ]; then                                            # counted: dl stand-in (as leg c) to _devdoc_sync_track's rev-parse after cat-file; wall vs mono shows a clock step
        awk -v b=3 -v rc="${SYNC_RC:--}" -v reason="${SYNC_REASON:--}" -v outcome="${SYNC_OUTCOME:--}" \
            -v w0="$w0" -v w1="$w1" -v m0="$m0" -v m1="$m1" '$1 != "call" { next }
             $2 == "rev-parse" && r < 2 { e = $4 }
             $2 == "remote" { if (++r == 2) d = e }
             $2 == "cat-file" && !c { c = 1; next }
             $2 == "rev-parse" && c && h == "" { h = $4 }
             END { cs = "-"; ls = "-"; if (d != "" && h != "") { cs = sprintf("%.3f", (h - d) / 1e6); ls = sprintf("%.3f", b - (h - d) / 1e6) }
                   ms = "-"; if (m0 != "" && m1 != "") ms = sprintf("%.2f", m1 - m0)
                   printf "# leg b: rc=%s reason=%s outcome=%s counted=%s left_at_gate=%s wall=%.3f mono=%s\n", rc, reason, outcome, cs, ls, (w1 - w0) / 1e6, ms }' \
            "$R/b/w/calls" >&3 || true
    fi
    [ "$sr" = 0 ] || _sync_fail "$R/b/w"
    [ "$SYNC_REASON" = budget ] || _sync_fail "$R/b/w"
    [ "$SYNC_OUTCOME" = skipped ] || _sync_fail "$R/b/w"
    [ "$(_calls "$R/b/w" ls-remote)" = 1 ] || _sync_fail "$R/b/w"
    [ "$(_calls "$R/b/w" push)" = 0 ] || _sync_fail "$R/b/w"
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$o" ] || _sync_fail "$R/b/w"
    sync_fixture "$R/c"; sync_other a.txt 'from A' 'A: a.txt'       # leg c: diverged, no time left to push
    sync_commit "$SYNC_B" b.txt b 'B: b'
    # leg c: diverged; cat-file -e, the one unbounded call between the fetch and
    # the hold, outlasts the budget, so under 1 s is left at the push however long
    # the calls before the fetch took (#1210)
    o="$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)"
    DEVAGENT_GIT="$(sync_git_wrapper "$R/c/w" slow:cat-file=3)"
    sync_run "$SYNC_B_DOC" Issue-7 3 || _sync_fail "$R/c/w"
    if [ -n "${EPOCHREALTIME:-}" ]; then                             # o: dl to the fetch's start (dl ~ the end of the rev-parse before the 2nd remote)
        awk -v b=3 '$1 != "call" { next }
             $2 == "rev-parse" && r < 2 { e = $4 }
             $2 == "remote" { if (++r == 2) d = e }
             $2 == "fetch" && f == "" { f = $3 }
             END { if (d != "" && f != "") printf "# leg c: o=%.3f left_at_fetch=%.3f\n", (f - d) / 1e6, b - (f - d) / 1e6 }' \
            "$R/c/w/calls" >&3 || true
    fi
    [ "$SYNC_REASON" = budget ] || _sync_fail "$R/c/w"
    [ "$SYNC_OUTCOME" = skipped ] || _sync_fail "$R/c/w"
    [[ "$SYNC_LINE" == *"before the push; origin/main is merged into main here, not yet pushed"* ]] || _sync_fail "$R/c/w"
    [ "$(_calls "$R/c/w" push)" = 0 ] || _sync_fail "$R/c/w"
    [ "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" = "$o" ] || _sync_fail "$R/c/w"
    [ "$(git -C "$SYNC_B" log -1 --format=%s)" = "devdoc: merge origin/main into main (Issue-7 cleanup)" ] || _sync_fail "$R/c/w"
    [ "$(git -C "$SYNC_B" rev-parse HEAD^2)" = "$o" ] || _sync_fail "$R/c/w"
}

@test "#1148 failing git command named, lock released" {
    local sub
    for sub in merge push commit-tree merge-base merge-tree; do
        sync_fixture "$R/$sub"
        case "$sub" in
            merge) sync_other a.txt A 'A: a' ;;                      # behind
            push) sync_commit "$SYNC_B" b.txt b 'B: b' ;;            # ahead
            *) sync_other a.txt A 'A: a'; sync_commit "$SYNC_B" b.txt b 'B: b' ;;   # diverged
        esac
        export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$R/$sub/w" "fail:$sub:2")"
        _refuses git-failed
        [[ "$SYNC_LINE" == *"git $sub exited 2"* ]] || { echo "$sub: $SYNC_LINE" >&2; false; }
    done
}

@test "#1148 the executable remedies let the next sync finish" {
    _done() {
        sync_run "$SYNC_B_DOC" Issue-7 30
        case "$SYNC_OUTCOME" in pushed|merged|fast-forwarded) ;; *) echo "$1: $SYNC_LINE" >&2; return 1 ;; esac
        [ "$(git -C "$SYNC_B" rev-parse HEAD)" = "$(git -C "$SYNC_ORIGIN" rev-parse refs/heads/main)" ]
    }
    sync_fixture "$R/c"                                              # conflict -> a hand merge
    sync_other proj/WBS.md '# from A' 'A: WBS'; sync_commit "$SYNC_B" proj/WBS.md '# from B' 'B: WBS'
    _refuses conflict
    git -C "$SYNC_B" merge -q origin/main >/dev/null 2>&1 || true
    printf '# resolved\n' > "$SYNC_B/proj/WBS.md"; git -C "$SYNC_B" add proj/WBS.md; git -C "$SYNC_B" commit -q --no-edit
    _done conflict
    sync_fixture "$R/e"                                              # in the way, edited -> commit it
    printf '%s\n' '# proj WBS from A' '- [ ] leaf one' '- [ ] leaf two' > "$SYNC_A/proj/WBS.md"
    git -C "$SYNC_A" commit -q -am 'A: WBS line 1'; git -C "$SYNC_A" push -q origin main 2>/dev/null
    printf '%s\n' '# proj WBS' '- [ ] leaf one' '- [x] leaf two' > "$SYNC_B/proj/WBS.md"
    _refuses in-the-way
    git -C "$SYNC_B" commit -q -am 'B: WBS line 3'
    _done edited
    sync_fixture "$R/u"                                              # in the way, untracked -> move it aside
    sync_other new1 'origin new1' 'A: new1'; printf 'B new1\n' > "$SYNC_B/new1"
    _refuses in-the-way
    mv "$SYNC_B/new1" "$R/u/new1.aside"
    _done untracked
    _leg detached; git -C "$SYNC_B" checkout -q --detach              # detached -> checkout main
    _refuses detached
    git -C "$SYNC_B" checkout -q main
    _done detached
    _leg pick; git -C "$SYNC_B" checkout -q -b pick                  # mid-cherry-pick -> resolve, --continue
    sync_commit "$SYNC_B" mod2 'pick side' 'pick: mod2'; git -C "$SYNC_B" checkout -q main
    sync_commit "$SYNC_B" mod2 'main side' 'main: mod2'
    git -C "$SYNC_B" cherry-pick pick >/dev/null 2>&1 || true
    _refuses mid-cherry-pick
    printf 'resolved\n' > "$SYNC_B/mod2"; git -C "$SYNC_B" add mod2
    GIT_EDITOR=true git -C "$SYNC_B" cherry-pick --continue >/dev/null
    _done cherry-pick
    sync_fixture "$R/p"; _partway_fixture                            # part-way -> re-run unwrapped
    export DEVAGENT_GIT; DEVAGENT_GIT="$(sync_git_wrapper "$R/p/w" partway:hd/keep1)"
    _refuses part-way
    unset DEVAGENT_GIT
    _done part-way
}

@test "#1148 docs name the knob and the new commit_devdoc meaning" {
    local R0="$BATS_TEST_DIRNAME/.."
    grep -q 'DEVAGENT_DEVDOC_SYNC_SECS' "$R0/commands/cleanup.md"
    grep -q 'DEVAGENT_DEVDOC_SYNC_SECS' "$R0/docs/specs/2026-05-19-devagent-plugin-design.md"
    grep -q 'commit_devdoc .*syncs it' "$R0/docs/configuration.md"
    grep -q "devDoc sync (#1148)" "$R0/docs/specs/2026-05-19-devagent-plugin-design.md"
    grep -q 'commits not on origin/<branch>, oldest' "$R0/commands/status.md"
    local cl; cl="$(changelog_text "$R0")"
    [[ "$cl" == *'cleanup syncs devDoc with origin and reports a failed sync (#1148)'* ]]
}
