#!/usr/bin/env bats
# #1056: devdoc_commit_paths and devdoc_git_index (scripts/lib/devdoc-repo.sh) — the
# one devDoc commit: a failing git status is an error, a briefly held index.lock is
# waited out within a bound, and any other failure is reported at once.
load 'helpers/common'
load 'helpers/devdoc-repo'
bats_require_minimum_version 1.5.0

setup() {
    devagent_test_setup
    unset DEVAGENT_DEVDOC_LOCK_TOKEN DEVAGENT_DEVDOC_LOCK_DEADLINE
    devdoc_parent_repo_fixture
    R="$DEVDOC_REPO"
    printf 'v1\n' > "$DEVDOC_DIR/f.md"
    git -C "$R" add testproj/f.md
    git -C "$R" commit -q -m f
    printf 'v2\n' > "$DEVDOC_DIR/f.md"
    # another writer's STAGED edit, which no commit here may take
    printf 'edited\n' >> "$R/proj2/Issue-9/checklist.md"
    git -C "$R" add proj2/Issue-9/checklist.md
    SPEC=":(top,literal)testproj/f.md"
    CTL="$DEVAGENT_TMP/ctl"
    LOCK="$R/.git/index.lock"
    export DEVAGENT_DEVDOC_INDEX_POLL_MS=10
    BEFORE="$(git -C "$R" rev-parse HEAD)"
}
teardown() { devagent_test_teardown; }

# _dcp <args…> — call devdoc_commit_paths the way production does (never bare under
# errexit), with the lock release as the EXIT trap. The type probe exits 127 first, so
# no row passes vacuously while the function is missing. $AT and $WHY are what the call
# left in DEVDOC_COMMIT_AT and DEVDOC_COMMIT_WHY.
_dcp() {
    rm -f "$DEVAGENT_TMP/at" "$DEVAGENT_TMP/why"
    run --separate-stderr bash -c '
        set -euo pipefail
        L="$1/scripts/lib"; out="$2"; shift 2
        . "$L/paths.sh"; . "$L/io.sh"; . "$L/config.sh"; . "$L/devdoc-repo.sh"
        type devdoc_commit_paths >/dev/null 2>&1 || exit 127
        trap devdoc_lock_release EXIT
        rc=0; devdoc_commit_paths "$@" || rc=$?
        printf "%s" "$DEVDOC_COMMIT_AT" > "$out/at"
        printf "%s" "$DEVDOC_COMMIT_WHY" > "$out/why"
        exit "$rc"' _ "$DEVAGENT_ROOT" "$DEVAGENT_TMP" "$@"
    AT="$(cat "$DEVAGENT_TMP/at" 2>/dev/null || true)"
    WHY="$(cat "$DEVAGENT_TMP/why" 2>/dev/null || true)"
}

# _gate [<sub> <n>] — use the gate wrapper; hold index.lock for the first <n> calls.
_gate() {
    DEVAGENT_GIT="$(devdoc_git_gate_wrapper "$CTL" "$@")"; export DEVAGENT_GIT
}
_calls() { grep -c "^$1"$'\t' "$CTL/git.log" || true; }
_new_commits() { git -C "$R" rev-list --count "$BEFORE..HEAD"; }
_lines() { printf '%s\n' "$stderr" | grep -c -- "$1" || true; }   # <pattern>
_foreign_still_staged() {
    [ "$(git -C "$R" status --porcelain -- proj2/Issue-9/checklist.md)" = "M  proj2/Issue-9/checklist.md" ]
}

@test "#1056 commits only the named path as devagent with no sign-off" {
    _dcp "$R" --as-devagent -q -m "one path" -- "$SPEC"
    [ "$status" -eq 0 ]
    [ "$(_new_commits)" -eq 1 ]
    [ "$(git -C "$R" show --name-only --format= HEAD)" = testproj/f.md ]
    [ "$(git -C "$R" log -1 --format='%an <%ae>|%s')" = "devagent <devagent@local>|one path" ]
    [[ "$(git -C "$R" log -1 --format=%B)" != *Signed-off-by* ]]
    _foreign_still_staged
    [ "$AT" = commit ]
    [ -z "$WHY" ]
}

@test "#1056 -s keeps the repository identity and signs off" {
    _dcp "$R" -s -q -m "signed" -- "$SPEC"
    [ "$status" -eq 0 ]
    [ "$(git -C "$R" log -1 --format='%an <%ae>')" = "Test <t@example.com>" ]
    [[ "$(git -C "$R" log -1 --format=%B)" == *"Signed-off-by: Test <t@example.com>"* ]]
}

@test "#1056 nothing to commit returns 2" {
    git -C "$R" checkout -q -- testproj/f.md
    _gate
    _dcp "$R" -q -m none -- "$SPEC"
    [ "$status" -eq 2 ]
    [ "$AT" = status ]
    [ "$WHY" = "nothing to commit (git status lists no change; is the path ignored?)" ]
    [ "$(_calls status)" -eq 1 ]
    [ "$(_calls add)" -eq 0 ]
    [ "$(_calls commit)" -eq 0 ]
}

@test "#1056 a failing git status returns 1 and is named" {
    _gate
    printf 'garbage\n' > "$R/.git/index"
    _dcp "$R" -q -m bad -- "$SPEC"
    [ "$status" -eq 1 ]
    [ "$AT" = status ]
    [ "$WHY" = "git status failed" ]
    [ "$(git -C "$R" rev-parse HEAD)" = "$BEFORE" ]
    [ "$(_calls status)" -eq 1 ]
    [ "$(_calls add)" -eq 0 ]
}

@test "#1056 mid-merge returns 3 before any add" {
    git -C "$R" rev-parse HEAD > "$R/.git/MERGE_HEAD"
    _gate
    _dcp "$R" -q -m merging -- "$SPEC"
    [ "$status" -eq 3 ]
    [ "$WHY" = "mid-merge (MERGE_HEAD present)" ]
    [ -e "$R/.git/MERGE_HEAD" ]
    [ "$(_calls add)" -eq 0 ]
    [ "$(git -C "$R" rev-parse HEAD)" = "$BEFORE" ]
}

@test "#1056 a lock released during the add is waited out" {
    _gate add 2
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=30000
    _dcp "$R" -q -m waited -- "$SPEC"
    [ "$status" -eq 0 ]
    [ "$(_calls add)" -eq 3 ]
    [ "$(_calls commit)" -eq 1 ]
    [ "$(_new_commits)" -eq 1 ]
    [ "$(_lines 'waiting for .*\.git/index\.lock (held by another git process)')" -eq 1 ]
    [ "$(_lines 'fatal:')" -eq 0 ]
    [ -z "$WHY" ]
}

@test "#1056 a lock released during the commit is waited out" {
    _gate commit 2
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=30000
    _dcp "$R" -q -m waited -- "$SPEC"
    [ "$status" -eq 0 ]
    [ "$(_calls add)" -eq 1 ]
    [ "$(_calls commit)" -eq 3 ]
    [ "$(_new_commits)" -eq 1 ]
}

@test "#1056 a lock held past the bound fails and is left in place" {
    _gate any 999
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=60
    _dcp "$R" -q -m held -- "$SPEC"
    [ "$status" -eq 1 ]
    [ "$AT" = add ]
    [[ "$WHY" == "git add failed (another git process still holds "*".git/index.lock after 60 ms; do not remove it while a git process is running; re-run when it is done)" ]]
    [ "$(_calls add)" -ge 2 ]
    [ "$(_calls commit)" -eq 0 ]
    [ "$(_lines '^fatal:')" -eq 1 ]
    [ -e "$LOCK" ]
    [ "$(git -C "$R" rev-parse HEAD)" = "$BEFORE" ]
}

@test "#1056 other failures are not retried" {
    printf '#!/bin/sh\necho "hook says no" >&2\nexit 1\n' > "$R/.git/hooks/pre-commit"
    chmod +x "$R/.git/hooks/pre-commit"
    _gate
    _dcp "$R" -q -m hook -- "$SPEC"
    [ "$status" -eq 1 ]
    [ "$AT" = commit ]
    [ "$WHY" = "git commit failed" ]
    [ "$(_calls commit)" -eq 1 ]
    [[ "$stderr" == *"hook says no"* ]]
    [ "$(_lines 'waiting for')" -eq 0 ]
    # index.lock named, but for another reason: nobody holds it
    cat > "$DEVAGENT_TMP/denied" <<'STUB'
#!/usr/bin/env bash
case " $* " in
    *" add "*) echo x >> "$0.adds"
               echo "fatal: Unable to create '/r/.git/index.lock': Permission denied" >&2; exit 128 ;;
esac
exec git "$@"
STUB
    chmod +x "$DEVAGENT_TMP/denied"
    export DEVAGENT_GIT="$DEVAGENT_TMP/denied"
    _dcp "$R" -q -m denied -- "$SPEC"
    [ "$status" -eq 1 ]
    [ "$WHY" = "git add failed" ]
    [ "$(wc -l < "$DEVAGENT_TMP/denied.adds")" -eq 1 ]
}

@test "#1056 a real process releasing the lock lets the commit through" {
    _gate                                    # real git, each call logged once it has run
    touch "$LOCK"
    # another process, which lets go once the first add has failed on its lock
    ( n=0; until grep -q '^add' "$CTL/git.log" 2>/dev/null || [ "$n" -ge 600 ]; do sleep 0.05; n=$((n + 1)); done
      rm -f "$LOCK" ) 3>&- &
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=30000
    _dcp "$R" -q -m released -- "$SPEC"
    wait
    [ "$status" -eq 0 ]
    [ "$(_new_commits)" -eq 1 ]
    [ "$(_calls add)" -ge 2 ]
    [ "$(_lines 'waiting for')" -eq 1 ]
}

@test "#1056 wait 0 is one attempt; a bad value warns once and uses the default" {
    _gate any 999
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=0
    _dcp "$R" -q -m zero -- "$SPEC"
    [ "$status" -eq 1 ]
    [ "$(_calls add)" -eq 1 ]
    [ "$(_lines 'waiting for')" -eq 0 ]
    [[ "$WHY" == *"after 0 ms"* ]]
    rm -f "$LOCK"
    unset DEVAGENT_GIT
    for v in x -1 123456; do
        run --separate-stderr env DEVAGENT_DEVDOC_INDEX_WAIT_MS="$v" DEVAGENT_DEVDOC_INDEX_POLL_MS="$v" bash -c '
            set -euo pipefail
            L="$1/scripts/lib"
            . "$L/paths.sh"; . "$L/io.sh"; . "$L/config.sh"; . "$L/devdoc-repo.sh"
            devdoc_git_index -C "$2" add -A -- testproj/f.md || exit 1
            devdoc_git_index -C "$2" add -A -- testproj/f.md || exit 1
            printf "%s %s\n" "$_DEVDOC_INDEX_WAIT_MS" "$_DEVDOC_INDEX_POLL_MS"' _ "$DEVAGENT_ROOT" "$R"
        [ "$status" -eq 0 ]
        [ "$output" = "3000 200" ]
        [ "$(_lines "WARNING: DEVAGENT_DEVDOC_INDEX_WAIT_MS='$v'.*using 3000")" -eq 1 ]
        [ "$(_lines "WARNING: DEVAGENT_DEVDOC_INDEX_POLL_MS='$v'.*using 200")" -eq 1 ]
        [ "$(_lines WARNING)" -eq 2 ]
    done
}

@test "#1056 --no-add stages nothing when the commit fails" {
    git -C "$R" reset -q
    printf '#!/bin/sh\nexit 1\n' > "$R/.git/hooks/pre-commit"
    chmod +x "$R/.git/hooks/pre-commit"
    _gate
    _dcp "$R" --no-add -q -m unstaged -- "$SPEC"
    [ "$status" -eq 1 ]
    [ "$WHY" = "git commit failed" ]
    [ "$(_calls add)" -eq 0 ]
    [ -z "$(git -C "$R" diff --cached --name-only)" ]
    rm -f "$R/.git/hooks/pre-commit"
    _dcp "$R" --no-add -q -m unstaged -- "$SPEC"
    [ "$status" -eq 0 ]
    [ "$(git -C "$R" show --name-only --format= HEAD)" = testproj/f.md ]
}

@test "#1056 no pathspec commits nothing" {
    _gate
    _dcp "$R" -q -m all
    [ "$status" -eq 1 ]
    [ "$WHY" = "no pathspec given" ]
    [ -z "$AT" ]
    _dcp "$R" -q -m all --
    [ "$status" -eq 1 ]
    [ "$WHY" = "no pathspec given" ]
    [ ! -e "$CTL/git.log" ]
    [ "$(git -C "$R" rev-parse HEAD)" = "$BEFORE" ]
    _foreign_still_staged
}

@test "#1056 no temp file is left" {
    T="$DEVAGENT_TMP/scratch-tmp"; mkdir "$T"
    # at the commit, note how many temp files exist (one: git's stderr); then act
    cat > "$DEVAGENT_TMP/tmpgit" <<'STUB'
#!/usr/bin/env bash
case " $* " in
    *" commit "*) ls "$TMPDIR" | wc -l > "$0.seen"
                  case "$(cat "$0.mode")" in
                      fail) exit 1 ;;
                      term) kill -TERM "$PPID"; exit 1 ;;
                  esac ;;
esac
exec git "$@"
STUB
    chmod +x "$DEVAGENT_TMP/tmpgit"
    export DEVAGENT_GIT="$DEVAGENT_TMP/tmpgit" TMPDIR="$T"
    for leg in fail:1 term:143 ok:0; do
        printf '%s\n' "${leg%%:*}" > "$DEVAGENT_TMP/tmpgit.mode"
        rm -f "$DEVAGENT_TMP/tmpgit.seen"
        _dcp "$R" -q -m "$leg" -- "$SPEC"
        echo "leg $leg: status $status, left: $(ls -A "$T")"
        [ "$status" -eq "${leg#*:}" ]
        [ "$(cat "$DEVAGENT_TMP/tmpgit.seen")" -eq 1 ]
        [ -z "$(ls -A "$T")" ]
    done
}

@test "#1056 an unusable TMPDIR still commits" {
    TMPDIR="$DEVAGENT_TMP/absent" _dcp "$R" -q -m notmp -- "$SPEC"
    [ "$status" -eq 0 ]
    [ "$(_new_commits)" -eq 1 ]
}

@test "#1056 git runs in the C locale and its stdout passes through" {
    cat > "$DEVAGENT_TMP/locgit" <<'STUB'
#!/usr/bin/env bash
case " $* " in *" add "*|*" commit "*) printf '%s\n' "${LC_ALL:-unset}" >> "$0.log" ;; esac
exec git "$@"
STUB
    chmod +x "$DEVAGENT_TMP/locgit"
    export DEVAGENT_GIT="$DEVAGENT_TMP/locgit" LC_ALL=C.UTF-8
    _dcp "$R" -m "shown on stdout" -- "$SPEC"
    [ "$status" -eq 0 ]
    [ "$(cat "$DEVAGENT_TMP/locgit.log")" = "C"$'\n'"C" ]
    [[ "$output" == *"shown on stdout"* ]]
}

@test "#1056 slow git calls before the first lock failure do not spend the bound" {
    _gate commit 1
    cat > "$DEVAGENT_TMP/slowgit" <<STUB
#!/usr/bin/env bash
case " \$* " in *" status "*|*" add "*) sleep 0.2 ;; esac
exec "$DEVAGENT_GIT" "\$@"
STUB
    chmod +x "$DEVAGENT_TMP/slowgit"
    export DEVAGENT_GIT="$DEVAGENT_TMP/slowgit" DEVAGENT_DEVDOC_INDEX_WAIT_MS=100
    _dcp "$R" -q -m slow -- "$SPEC"
    [ "$status" -eq 0 ]
    [ "$(_calls commit)" -eq 2 ]
}

# _fake_clock <adds that find the lock held> — devdoc_commit_paths where the first <adds>
# add calls and every commit fail on the lock, with a clock that only the wait's sleep
# moves. $SLEEPS holds what it slept, $COMMITS one line per commit call.
_fake_clock() {
    SLEEPS="$DEVAGENT_TMP/sleeps" COMMITS="$DEVAGENT_TMP/commits"; : > "$SLEEPS"; : > "$COMMITS"
    cat > "$DEVAGENT_TMP/lockgit" <<EOF
#!/usr/bin/env bash
held() { echo "fatal: Unable to create '/r/.git/index.lock': File exists." >&2; exit 128; }
case " \$* " in
    *" add "*) echo x >> '$DEVAGENT_TMP/adds'; [ "\$(wc -l < '$DEVAGENT_TMP/adds')" -gt $1 ] || held ;;
    *" commit "*) echo x >> '$COMMITS'; held ;;
esac
exec git "\$@"
EOF
    chmod +x "$DEVAGENT_TMP/lockgit"
    DEVAGENT_GIT="$DEVAGENT_TMP/lockgit" run --separate-stderr bash -c '
        set -euo pipefail
        L="$1/scripts/lib"; sl="$2"; shift 2
        . "$L/paths.sh"; . "$L/io.sh"; . "$L/config.sh"; . "$L/devdoc-repo.sh"
        type devdoc_commit_paths >/dev/null 2>&1 || exit 127
        now=1000000
        bounded_now_us() { BOUNDED_NOW_US="$now"; }
        sleep() { echo "$1" >> "$sl"; now=$((now + 10#${1#*.} * 1000)); }
        devdoc_commit_paths "$@" || exit "$?"' _ "$DEVAGENT_ROOT" "$SLEEPS" "$R" -q -m x -- "$SPEC"
}

@test "#1056 the add and the commit share one clock" {
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=30
    _fake_clock 2                                            # the add's wait takes 20 of the 30 ms
    [ "$status" -eq 1 ]
    [ "$(wc -l < "$COMMITS")" -eq 2 ]                        # 4 with a clock of its own
}

@test "#1056 the last pause is cut to the time left" {
    export DEVAGENT_DEVDOC_INDEX_WAIT_MS=30 DEVAGENT_DEVDOC_INDEX_POLL_MS=20
    _fake_clock 999
    [ "$status" -eq 1 ]
    [ "$(tr '\n' ' ' < "$SLEEPS")" = "0.020 0.010 " ]
}

@test "#1056 a lock path holding an apostrophe is recognised" {
    printf "fatal: Unable to create '/a'b/.git/index.lock': File exists.\n" > "$DEVAGENT_TMP/err"
    printf "fatal: Unable to create '/a/.git/index.lock': Permission denied\n" > "$DEVAGENT_TMP/err2"
    run bash -c '
        L="$1/scripts/lib"
        . "$L/paths.sh"; . "$L/io.sh"; . "$L/config.sh"; . "$L/devdoc-repo.sh"
        _devdoc_index_lock_in "$2" || exit 9
        printf "%s\n" "$DEVDOC_INDEX_LOCK"
        rc=0; _devdoc_index_lock_in "$3" || rc=$?
        exit "$rc"' _ "$DEVAGENT_ROOT" "$DEVAGENT_TMP/err" "$DEVAGENT_TMP/err2"
    [ "$status" -eq 1 ]
    [ "$output" = "/a'b/.git/index.lock" ]
}

@test "#1056 docs name the index wait knob and its default" {
    for f in commands/cleanup.md docs/specs/2026-05-19-devagent-plugin-design.md; do
        tr '\n' ' ' < "$DEVAGENT_ROOT/$f" | tr -s ' ' > "$DEVAGENT_TMP/doc"
        grep -qE '`DEVAGENT_DEVDOC_INDEX_WAIT_MS`.{0,120}default 3000' "$DEVAGENT_TMP/doc" || { echo "$f" >&2; false; }
    done
}
