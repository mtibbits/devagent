#!/usr/bin/env bats
# bats file_tags=gitbash
# #1388: scripts/devdoc-commit-target.sh commits the devDoc items nobody is editing, on
# this machine, and answers in JSON records. Every repository here is a throwaway one.
load 'helpers/common'
load 'helpers/devdoc-repo'
load 'lib/trust-fixture'
load 'lib/runs-fixture'
bats_require_minimum_version 1.5.0

# One seeded devDoc and its origin for the whole file; each test works on a copy.
setup_file() {
    local R="$BATS_FILE_TMPDIR/seed/dd"
    mkdir -p "$R/a/Issue-1" "$R/a/Issue-2" "$R/b/Issue-1" "$R/templates"
    printf 'v1\n' | tee "$R/a/Issue-1/plan.md" "$R/a/Issue-1/log.txt" "$R/a/Issue-2/plan.md" \
        "$R/b/Issue-1/plan.md" "$R/templates/potholes.md" "$R/a/WBS.md" > /dev/null
    ( cd "$R" && git -c init.defaultBranch=main init -q && git config user.email t@example.com \
      && git config user.name Test && git add -A && git commit -q -m seed )
    git init -q --bare "$BATS_FILE_TMPDIR/seed/origin.git"
    git -C "$R" remote add origin ../origin.git
    git -C "$R" push -q origin main
    find "$R" -name .git -prune -o -type f -exec touch -d '3 hours ago' {} +
}
setup() {
    devagent_test_setup
    unset DEVAGENT_DEVDOC_LOCK_TOKEN DEVAGENT_DEVDOC_LOCK_DEADLINE DEVAGENT_DEVDOC_LOCK_TIMEOUT
    export DEVAGENT_DEVDOC_INDEX_POLL_MS=10
    T="$DEVAGENT_ROOT/scripts/devdoc-commit-target.sh"
    CFG="$HOME/.claude/devagent/config.toml"
    R="$DEVAGENT_TMP/dd"
    cp -a "$BATS_FILE_TMPDIR/seed/." "$DEVAGENT_TMP/"
    ORIGIN="$(git -C "$DEVAGENT_TMP/origin.git" for-each-ref)"
    : > "$CFG"
    _project a "$R/a" true
    _project b "$R/b" false
    BEFORE="$(git -C "$R" rev-parse HEAD)"
}
teardown() {
    local rc=0
    [ "$(git -C "$DEVAGENT_TMP/origin.git" for-each-ref)" = "$ORIGIN" ] || { echo "origin moved"; rc=1; }
    devagent_test_teardown
    return "$rc"
}

# _project <name> <devdoc_dir> <commit_devdoc> [<source_dir>]
_project() {
    printf '[project.%s]\nsource_dir = "%s"\ndevdoc_dir = "%s"\ndefault_baseline = "origin/main"\n[project.%s.permissions]\ncommit_devdoc = %s\n' \
        "$1" "${4:-$DEVAGENT_TMP/src/testproj}" "$2" "$1" "$3" >> "$CFG"
}
# _put <path> <age> [<text>]: write a file of the devDoc and date it.
_put() {
    mkdir -p "$(dirname "$R/$1")"
    printf '%s\n' "${3:-new}" > "$R/$1"
    touch -d "$2 ago" "$R/$1"
}
_sums() { ( cd "$R" && find . -name .git -prune -o -type f -exec sha256sum {} + | sort ); }
# _go <args after v1>: run the target; $output is its records. No run changes a file.
_go() {
    local sums; sums="$(_sums)"
    run --separate-stderr bash "$T" v1 "$@"
    [ "$sums" = "$(_sums)" ] || { echo "a file changed" >&2; return 1; }
}
_commit() { _go commit 90 300 "$@"; }
# _recs: one line per record: committed|held|quiet|note|end|failed <TAB> name <TAB> kinds
_recs() {
    printf '%s\n' "$output" | python3 -c '
import json, sys
for r in map(json.loads, sys.stdin):
    if r["type"] == "item":
        print(r["state"], r["name"], ",".join(h["why"] for h in r["holds"]), sep="|")
    elif r["type"] == "note":
        print("note", r["why"], sep="|")
    elif r["type"] != "begin":
        print(r["type"], r.get("result") or r["why"], sep="|")' | tr -d '\r'
}
_is() { # <status> <line>...: the records, exactly, in any order, and the exit status
    local want="$1"; shift
    [ "$status" -eq "$want" ] || { echo "status $status: $output / $stderr"; return 1; }
    diff <(printf '%s\n' "$@" | sort) <(_recs | sort)
}
# _top <dir>: the repository's top as an item's name spells it. Not "$R" as typed: /tmp is a
# mount under Git Bash and can be a link elsewhere, and git reports the folder behind it.
_top() { ( cd "$(git -C "$1" rev-parse --show-toplevel)" && pwd -P ); }
_new() { git -C "$R" rev-list --count "$BEFORE..HEAD"; }
_files() { git -C "$R" show --name-only --format= "${1:-HEAD}"; }
_text() { [[ "$output" == *"\"why\":\"$1\",\"text\":\"$2"* ]] || { echo "no $1 text '$2' in: $output"; return 1; }; }

@test "#1388 the script exists" { [ -x "$T" ]; }

@test "#1388 a quiet item is committed and a new one is left" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '1 minute'
    _commit
    _is 0 'committed|a/Issue-1|' 'held|a/Issue-2|busy' 'end|done'
    [ "$(_new)" -eq 1 ]
    [ "$(_files)" = a/Issue-1/plan.md ]
    [ "$(git -C "$R" status --porcelain)" = ' M a/Issue-2/plan.md' ]
    [ "$(git -C "$R" log -1 --format='%an|%s')" = 'devagent|devdoc: a/Issue-1 devdoc-commit' ]
    bash "$T" v1 list 90 300 > "$DEVAGENT_TMP/raw"      # counted from a file: MSYS drops CR in $( )
    [ "$(grep -c '"type":' "$DEVAGENT_TMP/raw")" -eq 3 ]
    [ "$(tr -cd '\r' < "$DEVAGENT_TMP/raw" | wc -c)" -eq 0 ]
}

@test "#1388 a folder with one old and one new file is held whole" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-1/log.txt '1 minute'
    _put a/Issue-2/plan.md '2 hours'
    _put a/Issue-2/same.md '2 hours'
    git -C "$R" add a/Issue-2/same.md; git -C "$R" commit -q -m same
    BEFORE="$(git -C "$R" rev-parse HEAD)"
    _put a/Issue-2/plan.md '2 hours' newer
    touch -d '1 minute ago' "$R/a/Issue-2/same.md"      # unchanged, but just written
    _commit
    _is 0 'held|a/Issue-1|busy' 'held|a/Issue-2|busy' 'end|done'
    [ "$(_new)" -eq 0 ]
}

@test "#1388 mixed repository: a quiet source file is neither listed nor committed" {
    printf 'x\n' > "$R/product.c"; git -C "$R" add product.c; git -C "$R" commit -q -m src
    BEFORE="$(git -C "$R" rev-parse HEAD)"
    : > "$CFG"; _project a "$R/a" true "$R"
    _project b "$R/b" true "$R"
    printf '[project.c]\nsource_dir = "%s"\ndefault_baseline = "origin/dev"\n' "$R" >> "$CFG"
    _put product.c '2 hours'
    _put a/Issue-1/plan.md '2 hours'
    git -C "$R" checkout -q -b fix/9-x
    _go list 90 300
    _is 0 'held|a/Issue-1|branch' 'end|done'
    _commit
    _is 3 'held|a/Issue-1|branch' 'end|incomplete'
    _text branch 'fix/9-x is checked out, not main or dev"'
    git -C "$R" checkout -q main
    _commit
    _is 0 'committed|a/Issue-1|' 'end|done'
    [ "$(git -C "$R" status --porcelain)" = ' M product.c' ]
}

@test "#1388 separate devDoc: items of no project are committed, a pothole register apart" {
    _put note.md '2 hours'
    _put other/Issue-5/x.md '2 hours'
    _put templates/potholes.md '2 hours'
    _put templates/mr.md '1 minute'
    _put a/templates/potholes.md '1 minute'
    _put a/templates/mr.md '2 hours'
    _put a/Captures/idea/draft.md '2 hours'
    _put a/Captures/loose.md '2 hours'
    _put a/WBS.md '2 hours'
    _put a/WBS-ownership.jsonl '2 hours'
    _put a/.devagent-wbs.lock/holder '2 hours'
    _put other/Issue-5/.devagent-wbs.lock/holder '2 hours'
    _put other/.devagent-wbs-tmp.x '2 hours'
    _commit
    _is 0 'committed|note.md|' 'committed|other|' 'committed|templates/potholes.md|' 'held|templates|busy' \
        'held|a/templates/potholes.md|busy' 'committed|a/templates|' 'committed|a/Captures/idea|' \
        'committed|a/Captures/loose.md|' 'committed|a/WBS.md|' 'end|done'
    [ "$(git -C "$R" log --format= --name-only --grep='a/WBS.md' | sort | tr '\n' ' ')" = 'a/WBS-ownership.jsonl a/WBS.md ' ]
    [ -z "$(git -C "$R" ls-files | grep devagent-wbs)" ]
    _go commit 90 300
    _is 0 'held|templates|busy' 'held|a/templates/potholes.md|busy' 'end|done'    # a second run commits nothing
}

@test "#1388 an item touched while the run waits for the lock is held, unless it was named" {
    local lock pid=""
    _put a/Issue-1/plan.md '2 hours'
    for name in '' a/Issue-1; do
        lock="$(devdoc_lock_stub_holder "$R" Issue-9)"
        ( wait_for grep -qs 'waiting for devdoc lock' "$DEVAGENT_TMP/err" || true
          touch "$R/a/Issue-1/plan.md"; rm -rf "$lock" ) 3>&- &
        pid=$!
        rc=0; output="$(bash "$T" v1 commit 90 300 ${name:+--item "$name"} 2> "$DEVAGENT_TMP/err")" || rc=$?
        wait "$pid"; rm -f "$DEVAGENT_TMP/err"; status=$rc stderr=""
        if [ -z "$name" ]; then _is 0 'held|a/Issue-1|busy' 'end|done'; [ "$(_new)" -eq 0 ]
        else _is 0 'committed|a/Issue-1|' 'end|done'; fi
    done
}

@test "#1388 a project at the top does not take over one in a one-letter folder" {
    : > "$CFG"; _project top "$R" true; _project a "$R/a" true
    _put a/Issue-1/plan.md '2 hours'
    _commit
    _is 0 'committed|a/Issue-1|' 'end|done'
    [ "$(_files)" = a/Issue-1/plan.md ]
}

@test "#1388 each commit holds one item's paths and a staged file stays staged" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '2 hours'
    _put b/Issue-1/plan.md '1 minute' staged
    git -C "$R" add b/Issue-1/plan.md
    _commit
    _is 0 'committed|a/Issue-1|' 'committed|a/Issue-2|' 'held|b/Issue-1|busy,off' 'end|done'
    [ "$(_files HEAD~1)|$(_files HEAD)" = 'a/Issue-1/plan.md|a/Issue-2/plan.md' ]
    [ "$(git -C "$R" diff --cached --name-only)" = b/Issue-1/plan.md ]
}

_all_held_fixture() {
    head -c 10485761 /dev/zero > "$R/a/big"; touch -d '2 hours ago' "$R/a/big"
    _put a/Issue-3/id '2 hours' '-----BEGIN OPENSSH PRIVATE KEY-----'
    git -C "$R" rm -rq a/Issue-2
    _put a/Issue-4/sub/f '2 hours'; git -C "$R/a/Issue-4/sub" init -q; touch -d '2 hours ago' "$R/a/Issue-4/sub"
    _put a/Issue-5/QUARANTINE '2 hours'
    _put b/Issue-1/plan.md '2 hours'
    _put a/Issue-1/plan.md '2 hours'
    touch -d '2 hours ago' "$R/a"                       # the deleted folder is dated by its parent
}
@test "#1388 each hold is reported with its reason, and naming lifts four of them" {
    _all_held_fixture
    _commit
    _is 3 'held|a/big|large' 'held|a/Issue-2|deleted' 'held|a/Issue-3|key' 'held|a/Issue-4|nested' \
        'held|a/Issue-5|quarantined' 'held|b/Issue-1|off' 'committed|a/Issue-1|' 'end|incomplete'
    _text large 'a/big is 10.0 MB (over 10 MB)'
    _text key 'a/Issue-3/id holds a private key block'
    _text deleted 'all its tracked files were deleted'
    _text nested 'a/Issue-4/sub is another git repository'
    _text quarantined 'the issue is quarantined'
    _text off 'commit_devdoc is not true for b'
    [ "$(_new)" -eq 1 ]
    _commit --item a/Issue-4 --item a/Issue-5 --item b/Issue-1 --item a/none
    _is 3 'held|a/Issue-4|nested' 'held|a/Issue-5|quarantined' 'held|b/Issue-1|off' 'held|a/none|unknown' 'end|incomplete'
    [ "$(_new)" -eq 1 ]
    _put a/Issue-1/plan.md '1 minute' again
    _commit --item a/big --item a/Issue-2 --item a/Issue-3 --item a/Issue-1
    _is 0 'committed|a/big|' 'committed|a/Issue-2|' 'committed|a/Issue-3|' 'committed|a/Issue-1|' 'end|done'
    [ "$(_new)" -eq 5 ]
}

@test "#1388 mid-merge on a branch that is not the default one gives both reasons" {
    printf 'x\n' > "$R/product.c"; git -C "$R" add product.c; git -C "$R" commit -q -m src
    BEFORE="$(git -C "$R" rev-parse HEAD)"
    : > "$CFG"; _project a "$R/a" true "$R"
    git -C "$R" checkout -q -b fix/9-x
    git -C "$R" rev-parse HEAD > "$R/.git/MERGE_HEAD"
    _put a/Issue-1/plan.md '2 hours'
    _commit
    _is 3 'held|a/Issue-1|state,branch' 'end|incomplete'
    [ "$(_new)" -eq 0 ]
}

@test "#1388 mid-merge, mid-rebase, mid-cherry-pick, mid-revert and detached hold everything" {
    local op git_dir="$R/.git"
    _put a/Issue-1/plan.md '2 hours'
    for op in merge rebase cherry-pick revert; do
        case "$op" in
            merge) f=MERGE_HEAD ;; cherry-pick) f=CHERRY_PICK_HEAD ;; revert) f=REVERT_HEAD ;; rebase) f=rebase-merge ;;
        esac
        if [ "$op" = rebase ]; then mkdir "$git_dir/$f"; else git -C "$R" rev-parse HEAD > "$git_dir/$f"; fi
        _commit
        _is 3 'held|a/Issue-1|state' 'end|incomplete' || return 1
        _text state "the devDoc is mid-$op" || return 1
        [ -e "$git_dir/$f" ] || return 1
        rm -rf "${git_dir:?}/$f"
    done
    git -C "$R" checkout -q --detach
    _commit
    _is 3 'held|a/Issue-1|state' 'end|incomplete'
    [ "$(_new)" -eq 0 ]
}

@test "#1388 a conflict with no merge in progress is held" {
    _put a/Issue-1/plan.md '2 hours' mine
    git -C "$R" stash -q
    _put a/Issue-1/plan.md '2 hours' theirs; git -C "$R" commit -qam theirs
    BEFORE="$(git -C "$R" rev-parse HEAD)"
    run git -C "$R" stash pop
    touch -d '2 hours ago' "$R/a/Issue-1/plan.md"
    _put a/Issue-2/plan.md '2 hours'
    _commit
    _is 3 'held|a/Issue-1|conflict' 'committed|a/Issue-2|' 'end|incomplete'
    _commit --item a/Issue-1
    _is 3 'held|a/Issue-1|conflict' 'end|incomplete'
    [ "$(git -C "$R" show HEAD:a/Issue-1/plan.md)" = theirs ]
}

@test "#1388 a busy lock and a failing hook hold the item, and the others still run" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '2 hours'
    lock="$(devdoc_lock_stub_holder "$R" Issue-9)"
    DEVAGENT_DEVDOC_LOCK_TIMEOUT=0 _commit
    _is 3 'held|a/Issue-1|lock' 'held|a/Issue-2|lock' 'end|incomplete'
    rm -rf "$lock"
    printf '#!/bin/sh\n! git diff --cached --name-only | grep -q Issue-1\n' > "$R/.git/hooks/pre-commit"
    chmod +x "$R/.git/hooks/pre-commit"
    _commit
    _is 3 'held|a/Issue-1|failed' 'committed|a/Issue-2|' 'end|incomplete'
    _text failed 'git commit failed'
}

@test "#1388 the marker quarantine.sh writes holds an issue, and so does a dangling one" {
    mkdir "$R/a/Issue-5" "$R/a/Issue-6"
    ( . "$DEVAGENT_ROOT/scripts/lib/io.sh"; . "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
      quarantine_marker_write "$R/a/Issue-5" k chars 2026-01-01T00:00:00Z 1 )
    [ "$(ls "$R/a/Issue-5")" = QUARANTINE ]
    find "$R/a/Issue-5" -type f -exec touch -d '2 hours ago' {} +
    _commit
    _is 3 'held|a/Issue-5|quarantined' 'end|incomplete'
    rm -rf "$R/a/Issue-5"
    ln -s nowhere "$R/a/Issue-6/QUARANTINE" 2>/dev/null && [ -L "$R/a/Issue-6/QUARANTINE" ] || skip "no dangling link here"
    touch -h -d '2 hours ago' "$R/a/Issue-6/QUARANTINE"
    _commit
    _is 3 'held|a/Issue-6|quarantined' 'end|incomplete'
}

@test "#1388 after one wait for a held lock the later items get one attempt each" {
    local lock
    for i in 1 2 3; do _put "a/Issue-$i/plan.md" '2 hours'; done
    lock="$(devdoc_lock_stub_holder "$R" Issue-9)"
    DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 _commit
    _is 3 'held|a/Issue-1|lock' 'held|a/Issue-2|lock' 'held|a/Issue-3|lock' 'end|incomplete'
    [ "$(grep -c 'waiting for devdoc lock' <<<"$stderr")" -eq 1 ]
    rm -rf "$lock"
}

# _stub_git <case arms>: a git for the front of a run's PATH; what no arm ends goes to the real one.
_stub_git() {
    mkdir -p "$DEVAGENT_TMP/gbin"
    printf '#!/bin/sh\ncase "$*" in\n%s\nesac\nexec "%s" "$@"\n' "$1" "$(command -v git)" > "$DEVAGENT_TMP/gbin/git"
    chmod +x "$DEVAGENT_TMP/gbin/git"
}
@test "#1388 an item the second look cannot see is reported, not dropped" {
    _put a/Issue-1/plan.md '2 hours'
    _stub_git '*"status --porcelain -z"*":(top,literal)a/Issue-1"*) exit 0 ;;'
    PATH="$DEVAGENT_TMP/gbin:$PATH" _commit
    _is 3 'held|a/Issue-1|failed' 'end|incomplete'
    _text failed 'it is still changed, but git did not find it under the lock'
    [ "$(_new)" -eq 0 ]
}

@test "#1388 an item is still changed when only its first path was committed meanwhile" {
    _put a/Issue-1/a.md '2 hours'
    _put a/Issue-1/b.md '2 hours'
    _stub_git "*\"status --porcelain -z\"*\":(top,literal)a/Issue-1\"*) cd '$R' && git add a/Issue-1/a.md && git commit -q -m other -- a/Issue-1/a.md; exit 0 ;;"
    PATH="$DEVAGENT_TMP/gbin:$PATH" _commit
    [ "$(_files)" = a/Issue-1/a.md ]
    _is 3 'held|a/Issue-1|failed' 'end|incomplete'
}

@test "#1388 an item another session commits meanwhile gives no record, or unknown when named" {
    _put a/Issue-1/plan.md '2 hours'
    _stub_git "*\"status --porcelain -z\"*\":(top,literal)a/Issue-1\"*) ( cd '$R' && git add a/Issue-1 && git commit -q -m other -- a/Issue-1 ) >/dev/null ;;"
    PATH="$DEVAGENT_TMP/gbin:$PATH" _commit
    [ "$(_new)" -eq 1 ]
    _is 0 'end|done'
    _put a/Issue-1/plan.md '2 hours' again
    PATH="$DEVAGENT_TMP/gbin:$PATH" _commit --item a/Issue-1
    [ "$(_new)" -eq 2 ]
    _is 3 'held|a/Issue-1|unknown' 'end|incomplete'
}

@test "#1388 a lock that git cannot place holds the item with that reason" {
    _put a/Issue-1/plan.md '2 hours'
    _stub_git "*\"status --porcelain\"*) touch '$DEVAGENT_TMP/scanned' ;;
*--git-common-dir*) [ ! -e '$DEVAGENT_TMP/scanned' ] || exit 128 ;;"
    PATH="$DEVAGENT_TMP/gbin:$PATH" _commit
    _is 3 'held|a/Issue-1|failed' 'end|incomplete'
    _text failed 'git cannot say where the devDoc lock is'
    [ "$(_new)" -eq 0 ]
}

@test "#1388 a listing past its time limit names the items it did not look at" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '1 minute'
    _stub_git '*ls-files*) sleep 2 ;;'
    PATH="$DEVAGENT_TMP/gbin:$PATH" _go list 90 1
    _is 3 'held|a/Issue-1|time' 'held|a/Issue-2|busy,time' 'end|incomplete'
}

@test "#1388 a refused trust check holds its project's items" {
    local pol="$HOME/.config/devagent/trust/policy.toml"
    _put a/Issue-1/plan.md '2 hours'
    _put note.md '2 hours'
    _put c/Issue-1/plan.md '2 hours'
    _project c "$R/c" true
    trust_fixture_policy "${pol%/*}"
    printf '[project.c.issue_source]\nbackend = "github"\nrepo = "acme/widgets"\n' >> "$CFG"
    _go list 90 300
    # c is in the policy's scope and lacks transition_issue; a and b are outside it.
    _is 0 'quiet|a/Issue-1|' 'held|c/Issue-1|trust' 'quiet|note.md|' 'end|done'
    _text trust 'the trust check refused c (exit 9)'
    mkdir "$DEVAGENT_TMP/tbin"
    printf '#!/bin/sh\ncase "$*" in *" gate "*) exit "$GATE_RC" ;; esac\nexit 1\n' > "$DEVAGENT_TMP/tbin/timeout"
    chmod +x "$DEVAGENT_TMP/tbin/timeout"
    GATE_RC=124 PATH="$DEVAGENT_TMP/tbin:$PATH" _go list 90 300
    _text trust 'the trust check of a did not finish in time'
    GATE_RC=10 PATH="$DEVAGENT_TMP/tbin:$PATH" _go list 90 300
    _text trust 'the trust check of a could not run'
    _commit
    _is 3 'committed|a/Issue-1|' 'held|c/Issue-1|trust' 'committed|note.md|' 'end|incomplete'
    # A policy nobody can read allows nothing, a note of no project included.
    printf 'not toml\n' > "$pol"
    _put a/Issue-1/plan.md '2 hours' again
    _put note.md '2 hours' again
    _put b/Issue-1/plan.md '2 hours'
    BEFORE="$(git -C "$R" rev-parse HEAD)"
    _commit --item note.md --item a/Issue-1
    _is 3 'held|a/Issue-1|trust' 'held|note.md|trust' 'end|incomplete'
    _commit
    _is 3 'held|a/Issue-1|trust' 'held|b/Issue-1|trust' 'held|c/Issue-1|trust' 'held|note.md|trust' 'end|incomplete'
    _text trust 'no project there passed the trust check'
    [ "$(_new)" -eq 0 ]
}

@test "#1388 git cannot read a repository: one note, incomplete, and the others still run" {
    local N; N="$(_top "$R")"
    mkdir -p "$DEVAGENT_TMP/bad/c" "$DEVAGENT_TMP/bad/d" "$DEVAGENT_TMP/off/e"
    printf 'junk\n' > "$DEVAGENT_TMP/bad/.git"
    git init -q "$DEVAGENT_TMP/off"
    _project c "$DEVAGENT_TMP/bad/c" true
    _project d "$DEVAGENT_TMP/bad/d" true
    _project e "$DEVAGENT_TMP/off/e" false
    _put a/Issue-1/plan.md '2 hours'
    _go list 90 300
    _is 3 'note|bad-repo' 'note|off' "quiet|$N//a/Issue-1|" 'end|incomplete'
    _commit
    _is 3 'note|bad-repo' 'note|off' "committed|$N//a/Issue-1|" 'end|incomplete'
    printf 'x' > "$R/.git/index"
    _commit
    _is 3 'note|bad-repo' 'note|bad-repo' 'note|off' 'end|incomplete'
}

@test "#1388 a path that cannot be read holds its item, and a folder above the items is said" {
    chmod 000 "$R/a/Issue-2"
    [ ! -r "$R/a/Issue-2" ] || { chmod 755 "$R/a/Issue-2"; skip "chmod does not take reading away here (Git Bash, root)"; }
    _put a/Issue-1/plan.md '2 hours'
    _commit
    chmod 755 "$R/a/Issue-2"
    _is 3 'committed|a/Issue-1|' 'held|a/Issue-2|unreadable' 'end|incomplete'
    _text unreadable 'cannot read a/Issue-2'
    chmod 000 "$R/a"
    _go list 90 300
    chmod 755 "$R/a"
    [[ "$(_recs)" == *'note|unseen'*'end|incomplete' ]]
}

@test "#1388 held-back names" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '2 hours'
    _commit --hold a/Issue-1 --hold a/Isue-2
    _is 1 'failed|bad-hold'
    [ "$(_new)" -eq 0 ]
    _commit --hold a/Issue-1
    _is 3 'held|a/Issue-1|kept' 'committed|a/Issue-2|' 'end|incomplete'
}

@test "#1388 a name with a space, a quote, a \$ and a backtick is committed as it is" {
    local n; n="it's \$(touch $DEVAGENT_TMP/ran) \`touch ran\`"
    n="${n//\//_}"
    _put "a/$n/f.md" '2 hours'
    _commit --item "a/$n"
    _is 0 "committed|a/$n|" 'end|done'
    [ "$(git -C "$R" log -1 --format=%s)" = "devdoc: a/$n devdoc-commit" ]
    [ ! -e "$R/ran" ]; [ ! -e "$PWD/ran" ]
}

@test "#1388 a control character is exact in the name and ? in every text" {
    local n=$'x\x1b[31m\ny'
    case "$(uname -s)" in MINGW*|MSYS*) skip "MSYS stores a control character as another one" ;; esac
    mkdir "$R/a/$n" 2>/dev/null && [ -d "$R/a/$n" ] || skip "this filesystem takes no control character"
    _put "a/$n/id" '2 hours' '-----BEGIN PRIVATE KEY-----'
    _commit
    [ "$status" -eq 3 ]
    [[ "$output" == *'"name":"a/x\u001b[31m\ny"'*'"text":"a/x?[31m?y/id holds a private key block"'* ]]
    _commit --item "a/$n"
    [ "$status" -eq 0 ]
    [ "$(git -C "$R" log -1 --format=%s)" = 'devdoc: a/x?[31m?y devdoc-commit' ]
}

@test "#1388 the listing shows age and in flight and commits nothing" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '1 minute'
    _put a/Issue-7/plan.md '2 hours'
    _put a/Captures/new/draft.md '2 hours'
    _put a/Captures/done/filed.toml '2 hours'
    _put a/note.md '2 hours'
    printf 'active_issue = "Issue-1"\n[parked]\nIssue-2 = true\n[pulled]\nIssue-7 = true\n' > "$HOME/.claude/devagent/state/a.toml"
    _go list 90 300
    _is 0 'quiet|a/Issue-1|' 'held|a/Issue-2|busy' 'quiet|a/Issue-7|' 'quiet|a/Captures/new|' \
        'quiet|a/Captures/done|' 'quiet|a/note.md|' 'end|done'
    [ "$(_new)" -eq 0 ]
    run python3 -c '
import json, sys
r = [x for x in map(json.loads, sys.stdin) if x["type"] == "item"]
print(sorted(x["name"][2:] for x in r if x["flight"]), all(60 <= x["age"] < 7300 for x in r))' <<<"$output"
    [ "$output" = "['Captures/new', 'Issue-1', 'Issue-2', 'Issue-7'] True" ]
}

@test "#1388 a deletion counts from its folder's time" {
    _put a/Issue-1/plan.md '2 hours'
    rm "$R/a/Issue-1/log.txt"
    _commit
    _is 0 'held|a/Issue-1|busy' 'end|done'
    touch -d '2 hours ago' "$R/a/Issue-1"
    _commit
    _is 0 'committed|a/Issue-1|' 'end|done'
    [ "$(git -C "$R" show --name-status --format= HEAD | tr '\t\n' '  ')" = 'D a/Issue-1/log.txt M a/Issue-1/plan.md ' ]
}

@test "#1388 the script uses the quiet time it is given" {
    printf '[defaults]\ndevdoc_quiet_minutes = 600\n' >> "$CFG"
    # the key #1414 gives the command; this script reads none
    _put a/Issue-1/plan.md '1 hour'
    _go commit 90 300; _is 0 'held|a/Issue-1|busy' 'end|done'
    _go commit 30 99999999999999999999; _is 0 'committed|a/Issue-1|' 'end|done'
}

@test "#1388 a bad argument or version is refused and nothing is committed" {
    local args why
    _put a/Issue-1/plan.md '2 hours'
    while IFS='|' read -r why args; do
        read -ra args <<<"$args"
        run --separate-stderr bash "$T" "${args[@]}"
        [ "$(_recs)" = "failed|$why" ] && [ "$status" -eq 1 ] || { echo "$why ${args[*]}: $status $output"; return 1; }
    done <<'ROWS'
protocol|
protocol|v2 commit 90 300
protocol|commit 90 300
usage|v1
usage|v1 both 90 300
usage|v1 commit
usage|v1 commit 90
usage|v1 commit 0 300
usage|v1 commit 90.5 300
usage|v1 commit 090 300
usage|v1 commit 90 0
usage|v1 commit 90 1.5
usage|v1 commit 90 -5
usage|v1 commit 90 5m
usage|v1 commit 90 300 a/Issue-1
usage|v1 commit 90 300 --item
usage|v1 commit 90 300 --item a/Issue-1 --hold a/Issue-1
usage|v1 list 90 300 --item a/Issue-1
usage|v1 list 90 300 --hold a/Issue-1
ROWS
    run --separate-stderr bash "$T" v1 commit 90 300 --item ''
    [ "$(_recs)" = 'failed|usage' ]
    loc="$(locale -a 2>/dev/null | grep -im1 '^en_US\.utf-\?8$' || true)"
    if [ -n "$loc" ]; then          # elsewhere [0-9] takes digits bash cannot count with
        for args in '9٣ 300' '90 9٣'; do
            # shellcheck disable=SC2086  # two arguments
            LC_ALL="$loc" run --separate-stderr bash "$T" v1 commit $args
            [ "$output" = '{"v":1,"type":"failed","why":"usage","text":"the '"$([ "$args" = '90 9٣' ] && echo 'time limit must be a whole number of seconds' || echo 'quiet time must be a whole number of minutes')"' from 1 up"}' ]
        done
    fi
    printf 'broken [\n' > "$CFG"
    _commit
    _is 1 'failed|config'
    [ "$(_new)" -eq 0 ]
}

@test "#1388 at the time limit no further item starts" {
    local limit=5
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '2 hours'
    case "$(uname -s)" in MINGW*|MSYS*) limit=20 ;; esac    # its scan alone takes seconds
    printf '#!/bin/sh\nsleep %s\n' "$limit" > "$R/.git/hooks/pre-commit"; chmod +x "$R/.git/hooks/pre-commit"
    _go commit 90 "$limit"
    _is 3 'committed|a/Issue-1|' 'held|a/Issue-2|time' 'end|incomplete'
    [ ! -e "$(devdoc_lock_test_path "$R")" ]
}

@test "#1388 each item is out before the next commit starts" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '2 hours'
    printf '#!/bin/sh\ncat "%s" >> "%s"\n' "$DEVAGENT_TMP/out" "$DEVAGENT_TMP/seen" > "$R/.git/hooks/pre-commit"
    chmod +x "$R/.git/hooks/pre-commit"
    bash "$T" v1 commit 90 300 > "$DEVAGENT_TMP/out"
    [ "$(grep -c '"name":"a/Issue-1","state":"committed"' "$DEVAGENT_TMP/seen")" -eq 1 ]
}

@test "#1388 TERM leaves no lock and no end record" {
    local pid
    case "$(uname -s)" in MINGW*|MSYS*) skip "a signal sent to a waiting shell is not relied on under Git Bash" ;; esac
    _put a/Issue-1/plan.md '2 hours'
    printf '#!/bin/sh\ntouch "%s"; sleep 5\n' "$DEVAGENT_TMP/in" > "$R/.git/hooks/pre-commit"
    chmod +x "$R/.git/hooks/pre-commit"
    bash "$T" v1 commit 90 300 > "$DEVAGENT_TMP/out" 3>&- &
    pid=$!
    wait_for test -e "$DEVAGENT_TMP/in"
    kill "$pid"; rc=0; wait "$pid" || rc=$?
    [ "$rc" -ne 0 ]
    wait_for test ! -e "$(devdoc_lock_test_path "$R")"  # the item in hand finishes, then lets go
    output="$(cat "$DEVAGENT_TMP/out")"
    [[ "$(_recs)" != *'end|'* ]]
}

@test "#1388 an answer that cannot be written commits nothing" {
    _put a/Issue-1/plan.md '2 hours'
    run bash -c 'bash "$1" v1 commit 90 300 > /dev/full 2>/dev/null' _ "$T"
    [ "$status" -eq 1 ]
    [ "$(_new)" -eq 0 ]
}

@test "#1388 a reader that goes away ends the run with status 1" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '2 hours'
    # shellcheck disable=SC2016
    run --separate-stderr bash -c '{ sleep 1; bash "$1" v1 commit 90 300; } | true; exit "${PIPESTATUS[0]}"' _ "$T"
    [ "$status" -eq 1 ] || { echo "status $status"; return 1; }
    [ "$(_new)" -eq 0 ]
    # shellcheck disable=SC2016
    run --separate-stderr bash -c 'bash "$1" v1 commit 90 300 | head -n 1; exit "${PIPESTATUS[0]}"' _ "$T"
    [ "$status" -eq 1 ] || { echo "status $status"; return 1; }
    [ "$(_new)" -eq 1 ]
    [[ "$stderr" != *Traceback* ]]
}

@test "#1388 a lock message nobody can read ends the run, not the item as failed" {
    local lock
    _put a/Issue-1/plan.md '2 hours'
    lock="$(devdoc_lock_stub_holder "$R" Issue-9)"
    # shellcheck disable=SC2016
    DEVAGENT_DEVDOC_LOCK_TIMEOUT=1 run bash -c '{ sleep 1; bash "$1" v1 commit 90 300 2>&1 >"$2"; } | true; exit "${PIPESTATUS[0]}"' _ "$T" "$DEVAGENT_TMP/out"
    output="$(cat "$DEVAGENT_TMP/out")"
    _is 1 'failed|crash'
    [ -d "$lock" ]
    rm -rf "$lock"
}

@test "#1388 two repositories with the same path give two names" {
    local R2="$DEVAGENT_TMP/dd2" N N2
    git clone -q "$R" "$R2"
    N="$(_top "$R")" N2="$(_top "$R2")"
    _project c "$R2/a" true
    _put a/Issue-1/plan.md '2 hours'
    cp "$R/a/Issue-1/plan.md" "$R2/a/Issue-1/plan.md"; touch -d '2 hours ago' "$R2"/a/Issue-1/*
    _go list 90 300
    _is 0 "quiet|$N//a/Issue-1|" "quiet|$N2//a/Issue-1|" 'end|done'
    _commit --item "$N2//a/Issue-1"
    _is 0 "committed|$N2//a/Issue-1|" 'end|done'
    [ "$(_new)" -eq 0 ]
    _commit --item a/Issue-1
    _is 3 'held|a/Issue-1|unknown' 'end|incomplete'
    sed -i '/project.c.permissions/,$s/true/false/' "$CFG"      # the other one is switched off: same name
    _commit
    _is 0 "committed|$N//a/Issue-1|" 'note|off' 'end|done'
}

@test "#1388 a run makes no ssh call" {
    mkdir "$DEVAGENT_TMP/sshbin"
    printf '#!/bin/sh\necho call >> "%s"\n' "$DEVAGENT_TMP/ssh.log" > "$DEVAGENT_TMP/sshbin/ssh"; chmod +x "$DEVAGENT_TMP/sshbin/ssh"
    PATH="$DEVAGENT_TMP/sshbin:$PATH" ssh probe
    printf '[hosts.nuc]\nhostname = "nuc"\nssh = "nuc"\n' >> "$CFG"
    _put a/Issue-1/plan.md '2 hours'
    PATH="$DEVAGENT_TMP/sshbin:$PATH" _commit
    _is 0 'committed|a/Issue-1|' 'end|done'
    [ "$(cat "$DEVAGENT_TMP/ssh.log")" = call ]
}

@test "#1388 a name in a left-out repository gets its reason, and a missing devdoc_dir keeps its project" {
    local R2="$DEVAGENT_TMP/off" N N2
    mkdir -p "$R2/e/Issue-1"; printf 'v1\n' | tee "$R2/e/Issue-1/x" "$R2/loose.md" > /dev/null
    git -c init.defaultBranch=main init -q "$R2"
    N="$(_top "$R")" N2="$(_top "$R2")"
    touch -d '2 hours ago' "$R2/e/Issue-1/x" "$R2/loose.md"
    _project e "$R2/e" false
    _commit --item "$N2//e/Issue-1" --item "$N2//loose.md"
    _is 0 'note|off' "held|$N2//e/Issue-1|off" "held|$N2//loose.md|off" 'end|done'
    _text off 'commit_devdoc is not true for any project there'
    [ -z "$(git -C "$R2" for-each-ref)" ]
    # The folder of the switched-off project b is gone: its deletion is still b's.
    rm -r "$R/b"; touch -d '2 hours ago' "$R"
    _commit
    _is 3 'note|off' "held|$N//b/Issue-1|deleted,off" 'end|incomplete'
    [ "$(_new)" -eq 0 ]
}

@test "#1388 the caller's environment and git settings change nothing" {
    local want var
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-8/new.md '2 hours'         # new files only
    mkdir "$DEVAGENT_TMP/elsewhere"
    git init -q "$DEVAGENT_TMP/elsewhere/r"
    _go list 90 300
    want="$(_recs)"
    _is 0 'quiet|a/Issue-1|' 'quiet|a/Issue-8|' 'end|done'
    for var in GIT_DIR="$DEVAGENT_TMP/elsewhere/r/.git" GIT_WORK_TREE="$DEVAGENT_TMP/elsewhere" \
        GIT_INDEX_FILE="$DEVAGENT_TMP/elsewhere/index" GIT_COMMON_DIR="$DEVAGENT_TMP/elsewhere/r/.git" \
        GIT_CEILING_DIRECTORIES="$R" CDPATH="$DEVAGENT_TMP/elsewhere"; do
        run --separate-stderr env "$var" bash "$T" v1 list 90 300
        [ "$(_recs)" = "$want" ] || { echo "$var: $output"; return 1; }
    done
    # A module planted where the rules run, on a path the caller's environment names.
    printf 'import sys\nsys.exit(0)\n' > "$R/json.py"; touch -d '1 minute ago' "$R/json.py"
    PYTHONPATH=. _go list 90 300
    _is 0 'quiet|a/Issue-1|' 'quiet|a/Issue-8|' 'held|json.py|busy' 'end|done'
    # A user who hides new files from git status; the entry of the caller's own stays.
    GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=status.showUntrackedFiles GIT_CONFIG_VALUE_0=no \
        GIT_CONFIG_KEY_1=user.name GIT_CONFIG_VALUE_1=Kept GIT_LITERAL_PATHSPECS=1 _commit
    _is 0 'committed|a/Issue-1|' 'committed|a/Issue-8|' 'held|json.py|busy' 'end|done'
}

@test "#1388 rules that give no verdict end the run as failed" {
    local real; real="$(command -v python3)"
    _put a/Issue-1/plan.md '2 hours'
    mkdir "$DEVAGENT_TMP/pbin"
    printf '#!/bin/sh\ncase "$*" in *"devdoc_commit.py judge "*) exit 0 ;; esac\nexec "%s" "$@"\n' "$real" > "$DEVAGENT_TMP/pbin/python3"
    chmod +x "$DEVAGENT_TMP/pbin/python3"
    PATH="$DEVAGENT_TMP/pbin:$PATH" _commit
    _is 1 'failed|crash'
    # Under the lock too: only the scan's look gives one.
    sed -i 's|) exit 0 ;;|) [ ! -e "$0.ran" ] \|\| exit 1; touch "$0.ran" ;;|' "$DEVAGENT_TMP/pbin/python3"
    PATH="$DEVAGENT_TMP/pbin:$PATH" _commit
    [ -e "$DEVAGENT_TMP/pbin/python3.ran" ]
    _is 1 'failed|crash'
    [ "$(_new)" -eq 0 ]
}
