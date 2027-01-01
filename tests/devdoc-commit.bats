#!/usr/bin/env bats
# bats file_tags=gitbash
# #1414: scripts/devdoc-commit.sh, the script of /devagent:devdoc-commit: its options, its
# refusals and its report, over the real devdoc-commit-target.sh (#1388). Every repository
# here is a throwaway one. The report's own rules are in tests/test_devdoc_report.py.
# shellcheck disable=SC2154  # bats sets $stderr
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
_files() { git -C "$R" show --name-only --format= HEAD; }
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
    devagent_stub hostname elsewhere
    _run --list
    [[ "$output" == *$'\n  local   quiet '* ]]
    devagent_stub hostname box.EXAMPLE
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
    devagent_stub ssh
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
    [ "$(grep -c '^ssh' "$DEVAGENT_STUB_LOG")" -eq 1 ]
}

@test "#1414 the last line and the status agree with the target's result" {
    local case want
    for case in "done" incomplete failed; do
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
    local pid rc sig
    if _git_bash; then skip "a signal sent to a waiting shell is not relied on under Git Bash"; fi
    _put a/Issue-1/plan.md '2 hours'
    printf '#!/bin/sh\ntouch "%s"; sleep 5\n' "$DEVAGENT_TMP/in" > "$R/.git/hooks/pre-commit"
    chmod +x "$R/.git/hooks/pre-commit"
    for sig in TERM HUP; do       # HUP: the terminal or the ssh session went away
        rm -f "$DEVAGENT_TMP/in"; rc=0
        # Its own session, as a terminal or a scheduler gives it: the signal reaches all of
        # it. HUP is set back first, since a suite run under nohup hands it down as ignored.
        python3 -c 'import os, signal, sys; os.setsid(); signal.signal(signal.SIGHUP, signal.SIG_DFL); os.execvp("bash", ["bash"] + sys.argv[1:])' "$S" \
            > "$DEVAGENT_TMP/report" 2>/dev/null 3>&- &
        pid=$!
        wait_for test -e "$DEVAGENT_TMP/in"
        kill "-$sig" -- "-$pid"
        wait "$pid" || rc=$?
        [ "$rc" -eq 1 ] || { echo "$sig: status $rc"; cat "$DEVAGENT_TMP/report"; return 1; }
        [[ "$(tail -n 1 "$DEVAGENT_TMP/report")" == '  failed: '*'some items may have been committed' ]] \
            || { echo "$sig:"; cat "$DEVAGENT_TMP/report"; return 1; }
        # The reader outlived the signal too: the script did not have to end the report for it.
        if grep 'could not be finished' "$DEVAGENT_TMP/report"; then echo "$sig"; return 1; fi
    done
}

@test "#1414 an exported CDPATH does not stop a run started by a relative path" {
    cd "$DEVAGENT_ROOT"
    S=scripts/devdoc-commit.sh
    export CDPATH=.
    _run --list
    _is 0 'devdoc-commit listing (quiet for 90 min)' '  done: nothing to commit'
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
    devagent_stub python3 '' 9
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

@test "#1414 items named to commit are committed and no other" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '1 minute'
    _put a/Issue-3/plan.md '2 hours'
    _run --item local:a/Issue-1 --item local:a/Issue-2
    _is 0 "$H" '  local   committed  a/Issue-1' '          committed  a/Issue-2' '  done: 2 committed'
    [ "$(git -C "$R" status --porcelain)" = ' M a/Issue-3/plan.md' ]
}

@test "#1414 a named item that has no change is reported and the run is incomplete" {
    _run --item local:a/Issue-1
    _is 3 "$H" '  local   held       a/Issue-1   no changed item has that name' '  incomplete: 1 held'
}

@test "#1414 a held-back item is not committed and is reported" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '2 hours'
    _run --hold local:a/Issue-1
    _is 3 "$H" '  local   held       a/Issue-1   the caller held it back' \
        '          committed  a/Issue-2' '  incomplete: 1 committed, 1 held'
    [ "$(git -C "$R" status --porcelain)" = ' M a/Issue-1/plan.md' ]
}

@test "#1414 a held-back name that matches nothing is failed" {
    _put a/Issue-1/plan.md '2 hours'
    _run --hold local:a/Issue-9
    _is 1 "$H" '  failed: no changed item is named a/Issue-9; nothing was committed'
    [ "$(_new)" -eq 0 ]
}

@test "#1414 a name on another machine is refused, also with an ssh entry" {
    local name
    _put a/Issue-1/plan.md '2 hours'
    printf '[hosts.skullforge]\nhostname = "box"\n[hosts.nuc]\nhostname = "nuc"\nssh = "nuc"\n' >> "$CFG"
    devagent_stub hostname box
    for name in nowhere:a/Issue-1 nuc:a/Issue-1 local:a/Issue-1 Skullforge:a/Issue-1; do
        _run --item "$name"
        _refused "'$name' is not this machine (skullforge); this command commits on this machine only" || return 1
    done
    _run --hold nuc:a/Issue-1
    _refused "'nuc:a/Issue-1' is not this machine (skullforge); this command commits on this machine only"
    _run --item skullforge:a/Issue-1 --item nuc:a/Issue-1
    _refused "'nuc:a/Issue-1' is not this machine (skullforge); this command commits on this machine only"
    _run --item skullforge:a/Issue-1
    _is 0 "$H" '  skullforge   committed  a/Issue-1' '  done: 1 committed'
}

@test "#1414 a name with no machine or no item is refused" {
    local name
    _put a/Issue-1/plan.md '2 hours'
    for name in a/Issue-1 :a/Issue-1 local:; do
        _run --item "$name"
        _refused "'$name' is not <machine>:<item>" || return 1
    done
}

@test "#1414 each pair of excluding options is refused" {
    local a b
    _put a/Issue-1/plan.md '2 hours'
    while read -r a b; do
        _pair "$a" "$b" || return 1
    done <<'ROWS'
--unattended --list
--unattended --item
--unattended --hold
--list --item
--list --hold
--item --hold
--hold --item
ROWS
}
_pair() {
    local args=() o
    for o in "$@"; do
        args+=("$o")
        case "$o" in --item|--hold) args+=(local:a/Issue-1) ;; esac
    done
    _run "${args[@]}"
    _refused "$1 and $2 exclude each other"
}

@test "#1414 naming to commit is refused in a marked session" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '2 hours'
    export DEVAGENT_UNATTENDED=1
    _run --item local:a/Issue-1
    _refused '--item needs an operator; this session is marked unattended (DEVAGENT_UNATTENDED)'
    _run --hold local:a/Issue-1
    [ "$status" -eq 3 ]
    [ "$(_files)" = a/Issue-2/plan.md ]
}

@test "#1414 the quiet time is the option, else the config, else 90" {
    _put a/Issue-1/plan.md '2 hours'
    _run --list
    [ "${output%%$'\n'*}" = 'devdoc-commit listing (quiet for 90 min)' ]
    printf '[defaults]\ndevdoc_quiet_minutes = 600\n' >> "$CFG"
    _run
    _is 0 'devdoc-commit (quiet for 600 min)' '  local   held       a/Issue-1   changed 2 h ago' \
        '  done: 1 still being edited'
    _run --quiet 30
    _is 0 'devdoc-commit (quiet for 30 min)' '  local   committed  a/Issue-1' '  done: 1 committed'
    sed -i 's/= 600/= "45"/' "$CFG"
    _run --list
    [ "${output%%$'\n'*}" = 'devdoc-commit listing (quiet for 45 min)' ]
}

@test "#1414 a bad quiet time is refused" {
    local bad
    _put a/Issue-1/plan.md '2 hours'
    for bad in 0 -1 1.5 x 05 '9 0' $'\uff14'; do
        LC_ALL=C.UTF-8 _run --quiet "$bad"
        _refused "the quiet time must be a whole number of minutes from 1 up (got '$bad')" || return 1
    done
    _run --quiet ''
    _refused '--quiet needs a value'
    _run --quiet
    _refused '--quiet needs a value'
}

@test "#1414 a bad quiet time in the config is refused, and not when the option is given" {
    local bad shown
    _put a/Issue-1/plan.md '2 hours'
    cp "$CFG" "$CFG.good"
    while IFS='|' read -r bad shown; do
        { cat "$CFG.good"; printf '[defaults]\ndevdoc_quiet_minutes = %s\n' "$bad"; } > "$CFG"
        _run
        _refused "[defaults] devdoc_quiet_minutes must be a whole number of minutes from 1 up (got '$shown')" || return 1
    done <<'ROWS'
0|0
4.5|4.5
""|
"x"|x
{ a = 1 }|no number
[[1]]|[[1]]
ROWS
    { cat "$CFG.good"; printf '[[defaults.devdoc_quiet_minutes]]\na = 1\n'; } > "$CFG"
    _run
    _refused "[defaults] devdoc_quiet_minutes must be a whole number of minutes from 1 up (got 'no number')"
    for bad in 'defaults = 5' '[[defaults]]'; do
        { printf '%s\n' "$bad"; cat "$CFG.good"; } > "$CFG"
        _run
        _refused '[defaults] in config.toml is not a table' || return 1
    done
    _run --quiet 90
    _is 0 "$H" '  local   committed  a/Issue-1' '  done: 1 committed'
}

@test "#1414 a bad time limit is refused" {
    local bad
    _put a/Issue-1/plan.md '2 hours'
    for bad in 0 x; do
        _run --time-limit "$bad"
        _refused "the time limit must be a whole number of seconds from 1 up (got '$bad')" || return 1
    done
    _run --time-limit
    _refused '--time-limit needs a value'
}

@test "#1414 the script passes the time limit it is given, else 300" {
    _plugin_copy
    # shellcheck disable=SC2016
    printf 'printf %%s "$4" > "%s"\n' "$DEVAGENT_TMP/limit" > "$DEVAGENT_TMP/plug/scripts/devdoc-commit-target.sh"
    _run --time-limit 7
    [ "$(cat "$DEVAGENT_TMP/limit")" = 7 ]
    _run
    [ "$(cat "$DEVAGENT_TMP/limit")" = 300 ]
}

@test "#1414 --unattended with stdin closed commits only quiet items" {
    _put a/Issue-1/plan.md '2 hours'
    _put a/Issue-2/plan.md '1 minute'
    _put a/Issue-3/id '2 hours' '-----BEGIN OPENSSH PRIVATE KEY-----'
    head -c 10485761 /dev/zero > "$R/a/big"; touch -d '2 hours ago' "$R/a/big"
    run --separate-stderr bash -c 'bash "$1" --unattended 0<&-' _ "$S"
    [ "$status" -eq 3 ]
    [ "$(_last)" = '  incomplete: 1 committed, 2 held, 1 still being edited' ]
    [ "$(_new)" -eq 1 ]
    [ "$(_files)" = a/Issue-1/plan.md ]
}

@test "#1414 --slash lists, and in a marked session commits" {
    _put a/Issue-1/plan.md '2 hours'
    _run --slash --quiet 60
    _is 0 'devdoc-commit listing (quiet for 60 min)' '  local   quiet      a/Issue-1   changed 2 h ago' '  done: 1 quiet'
    [ "$(_new)" -eq 0 ]
    DEVAGENT_UNATTENDED=1 _run --slash
    [ "$(_new)" -eq 1 ]
    _put a/Issue-2/plan.md '2 hours'
    _run --slash --unattended
    _is 0 "$H" '  local   committed  a/Issue-2' '  done: 1 committed'
}

@test "#1414 an unknown, joined or positional argument is refused" {
    local bad
    _put a/Issue-1/plan.md '2 hours'
    for bad in --frob --quiet=5 a/Issue-1 '' -- $'--a\eb'; do
        _run "$bad"
        _refused "unexpected argument '${bad//$'\e'/?}' (see --help)" || return 1
    done
    _run --help
    [ "$status" -eq 0 ]
    [[ "$output" == 'usage: devdoc-commit.sh '* ]]
}

@test "#1414 two repositories: a name is taken as the listing prints it" {
    local N
    git clone -q "$R" "$DEVAGENT_TMP/dd2"
    _project c "$DEVAGENT_TMP/dd2/a" true
    N="$(_top "$R")"
    _put a/Issue-1/plan.md '2 hours'
    _run --list
    [[ "$output" == *"quiet      $N//a/Issue-1   changed"* ]]
    _run --item "local:$N//a/Issue-1"
    _is 0 "$H" "  local   committed  $N//a/Issue-1" '  done: 1 committed'
}

@test "#1414 an escape character prints as ?" {
    if _git_bash; then skip "MSYS stores a control character as another one; test_control_characters covers it"; fi
    _put $'a/Issue-\e[1m/plan.md' '2 hours'
    _run
    _is 0 "$H" '  local   committed  a/Issue-?[1m' '  done: 1 committed'
}

# --- the command page -------------------------------------------------------
PAGE="$BATS_TEST_DIRNAME/../commands/devdoc-commit.md"

@test "#1414 a name quoted as the page says is committed as it is and runs nothing" {
    local item q="'\\''" line
    # shellcheck disable=SC2016
    item='a/Issue 9'"'"'s $(touch ran1) `touch ran2`'
    # The rule as the page gives it; with another rule this test has to change too.
    tr '\n' ' ' < "$PAGE" | grep -qF "Write each \`<machine>:<item>\` in single quotes, and write a single quote inside it as \`'\\''\`."
    _put "$item/plan.md" '1 minute'
    line="bash '$S' --item 'local:${item//\'/$q}'"
    cd "$DEVAGENT_TMP"
    run --separate-stderr bash -c "$line"
    _is 0 "$H" "  local   committed  $item" '  done: 1 committed'
    [ "$(git -C "$R" show --name-only --format= -z HEAD | tr -d '\0')" = "$item/plan.md" ]
    [ ! -e ran1 ]
    [ ! -e ran2 ]
}

@test "#1414 the page, the usage and the written list have the same options" {
    local want
    want="$(printf '%s\n' --here --hold --item --list --quiet --time-limit --unattended)"
    diff <(echo "$want") <(sed -n 's/^| `\(--[a-z-]*\).*/\1/p' "$PAGE" | sort -u)
    diff <(echo "$want") <(bash "$S" --help | grep -oE -- '--[a-z-]+' | sort -u)
}

@test "#1414 the page's calls run the command's script" {
    local calls
    calls="$(awk '/^ *```bash/{on=1; next} /^ *```/{on=0} on' "$PAGE" | sed 's/^ *//')"
    [ "$(grep -c . <<<"$calls")" -eq 2 ]
    [ "$(grep -c '^bash "${CLAUDE_PLUGIN_ROOT}/scripts/devdoc-commit.sh"' <<<"$calls")" -eq 2 ]
    [[ "$(sed -n 1p <<<"$calls")" == *' --slash'* ]]
    [[ "$(sed -n 2p <<<"$calls")" != *--slash* ]]
}

@test "#1414 the page gives the defaults and the statuses of the script" {
    local quiet limit
    read -r quiet limit < <(sed -n 's/^readonly QUIET_MINUTES=\([0-9]*\) LIMIT_SECONDS=\([0-9]*\)$/\1 \2/p' "$S")
    [ -n "$limit" ]
    grep -E '^\| `--quiet' "$PAGE" | grep -qF "else $quiet"
    grep -E '^\| `--time-limit' "$PAGE" | grep -qF "$limit"
    grep -qF '`0` **done**, `3` **incomplete**, `1` **failed**' "$PAGE"
}

# --- the documents ----------------------------------------------------------
@test "#1414 the config docs, the skeleton and the script agree on the quiet time" {
    local line='# devdoc_quiet_minutes = 90' f
    grep -q '^readonly QUIET_MINUTES=90 ' "$S"
    for f in docs/configuration.md templates/config.toml.skel; do
        [ "$(grep -cE "^$line( |\$)" "$DEVAGENT_ROOT/$f")" -eq 1 ] || { echo "$f"; return 1; }
    done
    # The skeleton's own line, switched on, is one the script reads.
    { echo '[defaults]'; grep -E "^$line" "$DEVAGENT_ROOT/templates/config.toml.skel" | sed 's/^# //; s/90/600/'; } >> "$CFG"
    _run --list
    _is 0 'devdoc-commit listing (quiet for 600 min)' '  done: nothing to commit'
}

@test "#1414 the Hosts section names this command as a reader" {
    local hosts
    hosts="$(awk '/^## /{on=($0 == "## Hosts")} on' "$DEVAGENT_ROOT/docs/configuration.md" | tr '\n' ' ')"
    [[ "$hosts" == *'`/devagent:devdoc-commit` (#1414) reads the `[hosts]` tables for this machine'"'"'s name only'* ]]
    [[ "$hosts" != *'No other command reads them'* ]]
}
