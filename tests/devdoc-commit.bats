#!/usr/bin/env bats
# bats file_tags=gitbash
# #1414: scripts/devdoc-commit.sh, the script of /devagent:devdoc-commit: its options, its
# refusals and its report, over the real devdoc-commit-target.sh (#1388). Every repository
# here is a throwaway one. The report's own rules are in tests/test_devdoc_report.py.
load 'helpers/common'
load 'helpers/devdoc-repo'
load 'lib/runs-fixture'
bats_require_minimum_version 1.5.0

setup_file() {
    local R="$BATS_FILE_TMPDIR/seed/dd"
    mkdir -p "$R/a/Issue-1" "$R/a/Issue-2" "$R/a/Issue-3" "$R/b/Issue-1"
    printf 'v1\n' | tee "$R/a/Issue-1/plan.md" "$R/a/Issue-2/plan.md" "$R/a/Issue-3/plan.md" \
        "$R/b/Issue-1/plan.md" > /dev/null
    ( cd "$R" && git -c init.defaultBranch=main init -q && git config user.email t@example.com \
      && git config user.name Test && git add -A && git commit -q -m seed )
    git init -q --bare "$BATS_FILE_TMPDIR/seed/origin.git"
    git -C "$R" remote add origin ../origin.git
    git -C "$R" push -q origin main
    find "$R" -name .git -prune -o -type f -exec touch -d '3 hours ago' {} +
}
setup() {
    devagent_test_setup
    unset DEVAGENT_UNATTENDED DEVAGENT_DEVDOC_LOCK_TOKEN DEVAGENT_DEVDOC_LOCK_DEADLINE DEVAGENT_DEVDOC_LOCK_TIMEOUT
    export DEVAGENT_DEVDOC_INDEX_POLL_MS=10
    S="$DEVAGENT_ROOT/scripts/devdoc-commit.sh"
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

# _project <name> <devdoc_dir> <commit_devdoc>
_project() {
    printf '[project.%s]\nsource_dir = "%s"\ndevdoc_dir = "%s"\ndefault_baseline = "origin/main"\n[project.%s.permissions]\ncommit_devdoc = %s\n' \
        "$1" "$DEVAGENT_TMP/src/testproj" "$2" "$1" "$3" >> "$CFG"
}
# _put <path> <age> [<text>]: write a file of the devDoc and date it.
_put() {
    mkdir -p "$(dirname "$R/$1")"
    printf '%s\n' "${3:-new}" > "$R/$1"
    touch -d "$2 ago" "$R/$1"
}
_stub() { # <command> <sh text>: a stand-in, first on PATH
    mkdir -p "$DEVAGENT_TMP/stubs"
    printf '#!/bin/sh\n%s\n' "$2" > "$DEVAGENT_TMP/stubs/$1"
    chmod +x "$DEVAGENT_TMP/stubs/$1"
    case ":$PATH:" in *":$DEVAGENT_TMP/stubs:"*) ;; *) PATH="$DEVAGENT_TMP/stubs:$PATH" ;; esac
}
_plugin_copy() { # a copy of scripts/ whose files a test may replace; S is its script
    mkdir -p "$DEVAGENT_TMP/plug"
    cp -a "$DEVAGENT_ROOT/scripts" "$DEVAGENT_TMP/plug/"
    S="$DEVAGENT_TMP/plug/scripts/devdoc-commit.sh"
}
_sums() { ( cd "$R" && find . -name .git -prune -o -type f -exec sha256sum {} + | sort ); }
# _run <args>: the command's script. No run changes a file.
_run() {
    local sums; sums="$(_sums)"
    run --separate-stderr bash "$S" "$@"
    [ "$sums" = "$(_sums)" ] || { echo "a file changed" >&2; return 1; }
}
_is() { # <status> <line>...: the whole report, exactly, and the exit status
    local want="$1"; shift
    [ "$status" -eq "$want" ] || { echo "status $status: $output / $stderr"; return 1; }
    diff <(printf '%s\n' "$@") <(printf '%s\n' "$output")
}
_last() { printf '%s\n' "$output" | tail -n 1; }
_new() { git -C "$R" rev-list --count "$BEFORE..HEAD"; }
_files() { git -C "$R" show --name-only --format= "${1:-HEAD}"; }
# _refused <text>: nothing ran, and the one reason is <text>.
_refused() {
    _is 1 'devdoc-commit' "  failed: $1" || return 1
    [ "$(_new)" -eq 0 ] || { echo "something was committed"; return 1; }
}
_top() { ( cd "$(git -C "$1" rev-parse --show-toplevel)" && pwd -P ); }
_git_bash() { case "$(uname -s)" in MINGW*|MSYS*) return 0 ;; esac; return 1; }

H='devdoc-commit (quiet for 90 min)'
L='devdoc-commit listing (quiet for 90 min)'

@test "#1414 the command's script exists and can be run" { [ -x "$S" ]; }

@test "#1414 no option: the quiet item is committed and the new one is left" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '1 minute'
    _run
    _is 0 "$H" \
        '  local   held       a/Issue-2   changed 1 min ago' \
        '          committed  a/Issue-1' \
        '  done: 1 committed, 1 still being edited'
    [ "$(_new)" -eq 1 ]
    [ "$(_files)" = a/Issue-1/plan.md ]
    [ "$(git -C "$R" status --porcelain)" = ' M a/Issue-2/plan.md' ]
}

@test "#1414 the listing shows age, every hold and in flight, and commits nothing" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '1 minute'
    head -c 10485761 /dev/zero > "$R/a/Issue-3/big"; touch -d '1 minute ago' "$R/a/Issue-3/big"
    _put a/Issue-7/plan.md '2 hours'
    _put b/Issue-1/plan.md '2 hours'
    printf '[pulled]\nIssue-7 = true\n' > "$HOME/.claude/devagent/state/a.toml"
    _run --list
    [ "$status" -eq 0 ]
    diff <(printf '%s\n' "$L" \
        'quiet      a/Issue-1   changed 2 h ago' \
        'held       a/Issue-2   changed 1 min ago' \
        'held       a/Issue-3   changed 1 min ago; a/Issue-3/big is 10.0 MB (over 10 MB)' \
        'quiet      a/Issue-7   changed 2 h ago; in flight' \
        'held       b/Issue-1   changed 2 h ago; commit_devdoc is not true for b' \
        '  done: 2 quiet, 2 still being edited, 1 switched off' | sort) \
        <(printf '%s\n' "$output" | sed 's/^  local   //; s/^          //' | sort)
    [ "$(_new)" -eq 0 ]
}

@test "#1414 the report uses this machine's [hosts] name, else local" {
    _put a/Issue-1/plan.md '2 hours'
    printf '[hosts.skullforge]\nhostname = "Box.example"\nssh = "sf"\n[hosts.nuc]\nhostname = "nuc"\n' >> "$CFG"
    _stub hostname 'echo elsewhere'
    _run --list
    [[ "$output" == *$'\n  local   quiet '* ]]
    _stub hostname 'echo box.EXAMPLE'
    _run --list
    _is 0 "$L" '  skullforge   quiet      a/Issue-1   changed 2 h ago' '  done: 1 quiet'
}

@test "#1414 a bad [hosts] table is failed before any commit" {
    _put a/Issue-1/plan.md '2 hours'
    cp "$CFG" "$CFG.good"
    printf '[hosts.nuc]\nssh = "nuc"\n[hosts.local]\nhostname = "x"\n' >> "$CFG"
    _run
    _refused "config: [hosts.nuc] has no hostname; config: [hosts.local]: 'local' is reserved for this machine's rows when no entry matches it"
    cp "$CFG.good" "$CFG"; printf 'oops = = 1\n' >> "$CFG"
    _run
    [ "$status" -eq 1 ]
    [[ "$(_last)" == '  failed: config is not valid TOML: '* ]]
    [ "$(_new)" -eq 0 ]
}

@test "#1414 no ssh call, with --here and without it" {
    local first
    _stub ssh "echo call >> '$DEVAGENT_TMP/ssh.log'"
    ssh probe       # the control: the stub is the one a call would reach
    printf '[hosts.nuc]\nhostname = "nuc"\nssh = "nuc"\n[hosts.sf]\nhostname = "sf"\nssh = "sf"\n' >> "$CFG"
    _put a/Issue-1/plan.md '2 hours'
    _run --list; first="$output"
    _run --list --here
    [ "$output" = "$first" ]
    _run --here
    _is 0 "$H" '  local   committed  a/Issue-1' '  done: 1 committed'
    _run
    _is 0 "$H" '  done: nothing to commit'
    [ "$(wc -l < "$DEVAGENT_TMP/ssh.log")" -eq 1 ]
}

@test "#1414 the last line and the status agree with the target's result" {
    local case want
    for case in done incomplete failed; do
        _put a/Issue-1/plan.md '2 hours' "$case"
        case "$case" in
            incomplete) git -C "$R" rev-parse HEAD > "$R/.git/MERGE_HEAD" ;;
            failed) rm "$CFG" ;;
        esac
        cp -a "$R" "$R.save"
        rc=0; want="$(bash "$DEVAGENT_ROOT/scripts/devdoc-commit-target.sh" v1 commit 90 300)" || rc=$?
        [[ "$(tail -n 1 <<<"$want")" == *"$case"* ]] || { echo "the fixture gave: $want"; return 1; }
        rm -rf "${R:?}"; mv "$R.save" "$R"
        _run
        [ "$status" -eq "$rc" ] || { echo "$case: $status, the target $rc"; return 1; }
        [[ "$(_last)" == "  $case: "* ]] || { echo "$case: $output"; return 1; }
        rm -f "$R/.git/MERGE_HEAD"
    done
    _is 1 'devdoc-commit' '  failed: there is no config.toml'
}

@test "#1414 leftovers that are busy or switched off end done" {
    _put a/Issue-1/plan.md '1 minute'
    _put b/Issue-1/plan.md '2 hours'
    _run
    _is 0 "$H" '  local   held       a/Issue-1   changed 1 min ago' \
        '          held       b/Issue-1   commit_devdoc is not true for b' \
        '  done: 1 still being edited, 1 switched off'
}

@test "#1414 a left-out repository gets one line" {
    git clone -q "$R" "$DEVAGENT_TMP/dd2"
    _project c "$DEVAGENT_TMP/dd2/a" false
    _run
    _is 0 "$H" "  local   left out   $(_top "$DEVAGENT_TMP/dd2")   no project there has commit_devdoc = true" \
        '  done: nothing to commit'
}

@test "#1414 nothing changed says so" {
    _run
    _is 0 "$H" '  done: nothing to commit'
    _run --list
    _is 0 "$L" '  done: nothing to commit'
}

@test "#1414 a script that stops part-way is failed, with the items it reported" {
    _plugin_copy
    cat > "$DEVAGENT_TMP/plug/scripts/devdoc-commit-target.sh" <<'SH'
printf '{"v":1,"type":"begin","mode":"%s","quiet":%s}\n' "$2" "$3"
printf '{"v":1,"type":"item","name":"a/Issue-1","state":"committed","age":9,"holds":[]}\n'
SH
    _run
    _is 1 "$H" '  local   committed  a/Issue-1' \
        '  failed: the run stopped before it said that it had finished; some items may have been committed'
}

@test "#1414 each line is out before the next commit" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '2 hours'
    cat > "$R/.git/hooks/pre-commit" <<SH
#!/bin/sh
cd "$DEVAGENT_TMP" || exit 1
[ -e one ] || { : > one; exit 0; }
n=0
while [ \$n -lt 300 ]; do
    if grep -q a/Issue-1 report; then echo seen > two; exit 0; fi
    sleep 0.1; n=\$((n + 1))
done
echo late > two
SH
    chmod +x "$R/.git/hooks/pre-commit"
    bash "$S" > "$DEVAGENT_TMP/report"
    [ "$(cat "$DEVAGENT_TMP/two")" = seen ]
    [ "$(_new)" -eq 2 ]
}

@test "#1414 a run stopped by a signal ends failed" {
    local pid rc=0
    if _git_bash; then skip "a signal sent to a waiting shell is not relied on under Git Bash"; fi
    _put a/Issue-1/plan.md '2 hours'
    printf '#!/bin/sh\ntouch "%s"; sleep 5\n' "$DEVAGENT_TMP/in" > "$R/.git/hooks/pre-commit"
    chmod +x "$R/.git/hooks/pre-commit"
    # Its own session, as a terminal or a scheduler gives it: the signal reaches all of it.
    python3 -c 'import os, sys; os.setsid(); os.execvp("bash", ["bash"] + sys.argv[1:])' "$S" \
        > "$DEVAGENT_TMP/report" 2>/dev/null 3>&- &
    pid=$!
    wait_for test -e "$DEVAGENT_TMP/in"
    kill -TERM -- "-$pid"
    wait "$pid" || rc=$?
    [ "$rc" -eq 1 ] || { echo "status $rc"; cat "$DEVAGENT_TMP/report"; return 1; }
    [[ "$(tail -n 1 "$DEVAGENT_TMP/report")" == '  failed: '*'some items may have been committed' ]]
}

@test "#1414 a report nobody can read ends with status 1" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '2 hours'
    _put a/Issue-3/plan.md '2 hours'
    # shellcheck disable=SC2016
    run --separate-stderr bash -c 'bash "$1" | head -n 1; exit "${PIPESTATUS[0]}"' _ "$S"
    [ "$status" -eq 1 ] || { echo "status $status"; return 1; }
    [ "$output" = "$H" ]
    [[ "$stderr" != *Traceback* ]]
}

@test "#1414 a python3 that cannot run still gives a failed last line" {
    _put a/Issue-1/plan.md '2 hours'
    _stub python3 'exit 9'
    _run
    _refused 'python3 could not read the config (exit 9)'
}

@test "#1414 a machine with no python3 gives a failed last line" {
    local bin="$DEVAGENT_TMP/nopy" c
    if _git_bash; then skip "a linked program does not find its DLLs under Git Bash"; fi
    mkdir "$bin"
    for c in bash dirname uname cat mkdir date; do ln -s "$(command -v "$c")" "$bin/$c"; done
    run --separate-stderr env PATH="$bin" bash "$S"
    _refused 'python3 was not found'
}

@test "#1414 a broken reader under --list does not speak of commits" {
    _plugin_copy
    printf 'import sys\nsys.exit(1)\n' > "$DEVAGENT_TMP/plug/scripts/lib/devdoc_report.py"
    _run --list
    _is 1 '  failed: the report could not be finished (exit 1)'
    _run
    _is 1 '  failed: the report could not be finished (exit 1); some items may have been committed'
}
