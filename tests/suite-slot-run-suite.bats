#!/usr/bin/env bats
# tests/suite-slot-run-suite.bats — #1278 Task 4: run-suite.sh takes the
# machine's suite slot (scripts/lib/suite-slot.sh) after its local refusals and
# before its HEAD read, and releases it in its ONE EXIT handler, which also logs
# the run (#1265) and cuts a kept stream (#857). bats (the suite) is stubbed, as
# in tests/suite-runs-log.bats. A fixture holder is a hand-made suite.lock whose
# beat a background loop rewrites every second (as tests/suite-slot.bats).
#
# Every background process a leg starts is recorded (kill.pids, the trace's
# beat-child lines, the stub's pid file) and killed in teardown.
load 'helpers/common'
bats_require_minimum_version 1.5.0   # run --separate-stderr

TS='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
T=$'\t'
REL_RE='^(run-suite|suite-slot)\.sh: suite slot: waited (0|[1-9][0-9]*)s, held (0|[1-9][0-9]*)s$'
HELD_RE="^held$T$TS$T$TS$T(0|[1-9][0-9]*)$T(0|[1-9][0-9]*)($T[^$T]+){4}\$"
CUT857='^# run-suite: stream cut at 5242880 of [0-9]+ bytes \(#857\)$'
FIX_TOKEN=4242.1700000000.7

setup() {
    devagent_test_setup
    cd "$SOURCE_DIR" || return
    mkdir -p tests && echo '# placeholder' > tests/x.bats
    git add -A && git commit -q -m "seed tests"
    mkdir -p "$DEVAGENT_TMP/binstub"
    _stub_bats '1..2' 'ok 1 a' 'ok 2 b'   # green by default
    CFG="$HOME/.claude/devagent/config.toml"
    RS="$DEVAGENT_ROOT/scripts/run-suite.sh"
    WRAP="$DEVAGENT_ROOT/scripts/suite-slot.sh"
    SLOT="$DEVAGENT_TMP/slot" LOCK="$DEVAGENT_TMP/slot/suite.lock" SLOG="$DEVAGENT_TMP/slot/slot.log"
    TRACE="$DEVAGENT_TMP/trace" KILL="$DEVAGENT_TMP/kill.pids"
    TAP="$DEVDOC_DIR/Issue-1/analysis/1999-01-02-suite.tap"
    mkdir -p "$SLOT"
    export DEVAGENT_DATE_OVERRIDE=1999-01-02
    export DEVAGENT_SUITE_SLOT_TEST_SEAMS=1 DEVAGENT_SUITE_SLOT_POLL_SECS=1 \
        DEVAGENT_SUITE_SLOT_BEAT_SECS=1 DEVAGENT_SUITE_SLOT_STALE_POLLS=60 \
        DEVAGENT_SUITE_SLOT_TRACE="$TRACE"
}
teardown() {
    local p f
    for f in "$KILL" "$DEVAGENT_TMP/stub.pid"; do
        [ -f "$f" ] || continue
        while read -r p; do [ -z "$p" ] || kill -9 "$p" 2>/dev/null || true; done < "$f"
    done
    if [ -f "$TRACE" ]; then
        for p in $(sed -n 's/^beat-child //p' "$TRACE"); do kill -9 "$p" 2>/dev/null || true; done
    fi
    devagent_test_teardown
}

# ---- helpers -----------------------------------------------------------------

_stub_bats() {   # each argument is one echoed line
    local l
    { echo '#!/usr/bin/env bash'; for l in "$@"; do printf 'echo %q\n' "$l"; done; } \
        > "$DEVAGENT_TMP/binstub/bats"
    chmod +x "$DEVAGENT_TMP/binstub/bats"
}
_stub_raw() {    # each argument is one line of the stub's body
    printf '%s\n' '#!/usr/bin/env bash' "$@" > "$DEVAGENT_TMP/binstub/bats"
    chmod +x "$DEVAGENT_TMP/binstub/bats"
}
# slot_on [<wait secs>] — the project opts in and suite_slot_dir names $SLOT;
# the wait defaults to 60 s, not 7200.
slot_on() {
    devagent_config_set "$CFG" defaults.suite_slot_dir "$SLOT"
    devagent_config_set_bool "$CFG" "project.$TEST_PROJECT.suite_slot" true
    devagent_config_set_int "$CFG" defaults.suite_slot_wait_secs "${1:-60}"   # finite: a regression fails, never waits 7200 s
}
_rs() { PATH="$DEVAGENT_TMP/binstub:$PATH" run --separate-stderr "$RS" "$TEST_PROJECT" Issue-1; }
# bg_rs — run-suite in the background, stdout/stderr to $OUT/$ERR, fd 3 closed; RSPID.
bg_rs() {
    OUT="$DEVAGENT_TMP/rs.out" ERR="$DEVAGENT_TMP/rs.err"
    PATH="$DEVAGENT_TMP/binstub:$PATH" "$RS" "$TEST_PROJECT" Issue-1 </dev/null >"$OUT" 2>"$ERR" 3>&- &
    RSPID=$!
    echo "$RSPID" >> "$KILL"
}
_log() { printf '%s\n' "$DEVDOC_DIR/Issue-1/analysis/suite-runs.log"; }
_arts() { find "$DEVDOC_DIR" -name '*-suite-count.txt' | wc -l; }
_art() { ls "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt; }
log_lines() { local n=0; [ ! -f "$(_log)" ] || n="$(grep -c '' "$(_log)")" || true; echo "$n"; }
outcome_lines() { local n=0; [ ! -f "$(_log)" ] || n="$(grep -c " outcome=$1 " "$(_log)")" || true; echo "$n"; }
held_lines() { local n=0; [ ! -f "$SLOG" ] || n="$(grep -c "^held$T" "$SLOG")" || true; echo "$n"; }
# check_held [<cmd>] — exactly one held line, of the pinned shape, for this
# project, Issue-1 and <cmd> (default run-suite.sh).
check_held() {
    local l
    [ "$(held_lines)" -eq 1 ] || { echo "held lines: $(held_lines)"; cat "$SLOG" 2>/dev/null; return 1; }
    l="$(grep "^held$T" "$SLOG")"
    [[ "$l" =~ $HELD_RE ]] || { echo "bad held line: $l"; return 1; }
    [ "$(cut -f6 <<< "$l")" = "$TEST_PROJECT" ] || { echo "project: $l"; return 1; }
    [ "$(cut -f7 <<< "$l")" = "${2:-Issue-1}" ] || { echo "issue: $l"; return 1; }
    [ "$(cut -f8 <<< "$l")" = "${1:-run-suite.sh}" ] || { echo "cmd: $l"; return 1; }
}
beat_pids() { sed -n 's/^beat-child //p' "$TRACE" 2>/dev/null; }
now_ms() { local t="${EPOCHREALTIME//[.,]/}"; NOW_MS=$(( t / 1000 )); }
wait_for() {   # <secs> <command...>: poll every 0.1 s until <command> succeeds
    local end=$(( EPOCHSECONDS + $1 )); shift
    until "$@"; do
        [ "$EPOCHSECONDS" -lt "$end" ] || return 1
        sleep 0.1
    done
}
alive() {      # <pid>: the process exists and is not a zombie
    local s=""
    kill -0 "$1" 2>/dev/null || return 1
    if [ -r "/proc/$1/stat" ]; then read -r s < "/proc/$1/stat" || true; fi
    s="${s##*) }"
    [ "${s%% *}" != Z ]
}
# bwait <secs> <pid> — wait for the background <pid> and return its exit
# status, but SIGKILL it past <secs>: a regression then fails red (137 and a
# note on stderr) in bounded time instead of hanging the file.
bwait() {
    local end=$(( EPOCHSECONDS + $1 )) rc=0
    while alive "$2"; do
        if [ "$EPOCHSECONDS" -ge "$end" ]; then
            echo "bwait: pid $2 still running after $1 s; SIGKILLed" >&2
            kill -9 "$2" 2>/dev/null || true
            break
        fi
        sleep 0.1
    done
    wait "$2" || rc=$?
    return "$rc"
}
# hold_fixture — a hand-made live holder (tests/suite-slot.bats); free_fixture
# releases it.
hold_fixture() {
    mkdir "$LOCK"
    printf 'token=%s\npid=4242\nenv=FixtureEnv\nproject=fixproj\nissue=Issue-9\ncmd=fixture cmd\nstart=2026-12-14T00:00:00Z\n' \
        "$FIX_TOKEN" > "$LOCK/holder"
    ( while :; do printf x > "$LOCK/beat"; sleep 1; done ) </dev/null >/dev/null 2>&1 3>&- &
    LOOP_PID=$!
    echo "$LOOP_PID" >> "$KILL"
}
free_fixture() {
    kill "$LOOP_PID" 2>/dev/null || true
    wait "$LOOP_PID" 2>/dev/null || true
    rm -f "$LOCK/holder" "$LOCK/beat"
    rmdir "$LOCK"
}
# The BEHIND ORIGIN fixture of tests/suite-freshness.bats: a local bare origin
# one commit ahead of SOURCE_DIR's main.
_behind_origin() {
    git -c init.defaultBranch=main init -q --bare "$DEVAGENT_TMP/origin.git"
    git -C "$SOURCE_DIR" remote add origin "$DEVAGENT_TMP/origin.git"
    git -C "$SOURCE_DIR" push -q origin main
    git clone -q "$DEVAGENT_TMP/origin.git" "$DEVAGENT_TMP/mover"
    git -C "$DEVAGENT_TMP/mover" config user.email m@example.com
    git -C "$DEVAGENT_TMP/mover" config user.name Mover
    git -C "$DEVAGENT_TMP/mover" commit -q --allow-empty -m "origin moves main"
    git -C "$DEVAGENT_TMP/mover" push -q origin main
}
OVER_CAP="printf '# '; head -c 6000000 /dev/zero | tr '\\0' x; echo"

# ---- the one EXIT handler ----------------------------------------------------

@test "exit: run-suite.sh has one EXIT trap statement" {
    local f="$RS" body n
    body="$(grep -vE '^[[:space:]]*#' "$f")"
    n="$(grep -cE '\btrap\b.*\bEXIT\b' <<< "$body")" || true
    [ "$n" -eq 1 ] || { grep -nE '\btrap\b.*\bEXIT\b' "$f"; return 1; }
    [ "$(grep -E '\btrap\b.*\bEXIT\b' <<< "$body" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" = 'trap _run_suite_on_exit EXIT' ]
    run grep -cE 'trap[[:space:]]+-[[:space:]]+EXIT' <<< "$body"
    [ "$output" = 0 ]
    run grep -c '_suite_runs_on_exit' "$f"
    [ "$output" = 0 ]
}

@test "exit: a red run over the cap is cut once, slot on and slot off" {
    local leg
    _stub_raw 'echo "1..1"' 'echo "not ok 1 a"' "$OVER_CAP"
    for leg in off on; do
        [ "$leg" = off ] || slot_on
        rm -f "$TAP"
        _rs
        [ "$status" -eq 0 ] || { echo "$leg: $status $stderr"; return 1; }
        [ "$(grep -c 'was cut to its first 5 MB' <<< "$stderr")" -eq 1 ] || { echo "$leg: $stderr"; return 1; }
        [ "$(grep -c '^# run-suite: stream cut at' "$TAP")" -eq 1 ] || { echo "$leg: cut lines"; return 1; }
        tail -n1 "$TAP" | grep -qE "$CUT857"
    done
    check_held
}

# ---- off ---------------------------------------------------------------------

@test "off: no suite slot line, nothing created, the same artifact" {
    local leg
    # 1: no keys; 2: the directory, but the project has not opted in; 3: the
    # project opted in, no directory. The next test is the positive control.
    for leg in 1 2 3; do
        case "$leg" in
            2) devagent_config_set "$CFG" defaults.suite_slot_dir "$SLOT" ;;
            3) devagent_config_unset "$CFG" defaults.suite_slot_dir
               devagent_config_set_bool "$CFG" "project.$TEST_PROJECT.suite_slot" true ;;
        esac
        _rs
        [ "$status" -eq 0 ] || { echo "leg $leg: $status $stderr"; return 1; }
        run grep -c 'suite slot:' <<< "$stderr"
        [ "$output" = 0 ] || { echo "leg $leg: $stderr"; return 1; }
        [ -z "$(ls -A "$SLOT")" ] || { echo "leg $leg: $(ls -A "$SLOT")"; return 1; }
        [ ! -e "$TRACE" ]
        cp "$(_art)" "$DEVAGENT_TMP/art.$leg"
    done
    cmp "$DEVAGENT_TMP/art.1" "$DEVAGENT_TMP/art.2"
    cmp "$DEVAGENT_TMP/art.1" "$DEVAGENT_TMP/art.3"
}

# ---- on: every exit path releases --------------------------------------------

@test "on: a green run takes and releases the slot" {
    local p
    slot_on
    _rs
    [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
    check_held
    [ "$(grep -cE "$REL_RE" <<< "$stderr")" -eq 1 ] || { echo "$stderr"; return 1; }
    [ "$(log_lines)" -eq 1 ]
    [ "$(outcome_lines green)" -eq 1 ]
    [ ! -e "$TAP" ]
    [ ! -e "$LOCK" ]
    [ "$(beat_pids | grep -c '')" -eq 1 ]
    for p in $(beat_pids); do run alive "$p"; [ "$status" -ne 0 ]; done
}

@test "on: a red run releases" {
    slot_on
    _stub_bats '1..3' 'ok 1 a' 'ok 2 b' 'not ok 3 c'
    _rs
    [ "$status" -eq 0 ]
    check_held
    [ "$(outcome_lines red)" -eq 1 ]
    [ "$(log_lines)" -eq 1 ]
    grep -qx 'not ok 3 c' "$TAP"
    [ ! -e "$LOCK" ]
}

@test "on: a die after acquisition, before the start mark, releases" {
    slot_on
    _behind_origin
    _rs
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"BEHIND ORIGIN"* ]]
    check_held
    [ "$(grep -cE "$REL_RE" <<< "$stderr")" -eq 1 ]
    [ "$(_arts)" -eq 0 ]
    [ ! -e "$(_log)" ]
    [ ! -e "$TAP" ]
    [ ! -e "$LOCK" ]
}

@test "on: a die after the start mark releases and keeps #1265 and #857 behavior" {
    slot_on
    _stub_raw 'echo "1..5"' 'echo "ok 1 a"' 'echo "ok 2 b"' 'echo "ok 3 c"' "$OVER_CAP"
    _rs
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"truncated"* ]]
    check_held
    [ "$(outcome_lines aborted)" -eq 1 ]
    [ "$(log_lines)" -eq 1 ]
    tail -n1 "$TAP" | grep -qE "$CUT857"
    [ ! -e "$LOCK" ]
}

@test "on: SIGTERM releases" {
    local st=0
    slot_on
    _stub_raw "echo \$\$ > '$DEVAGENT_TMP/stub.pid'" 'echo "1..2"' 'echo "ok 1 a"' \
        "touch '$DEVAGENT_TMP/started'" 'exec sleep 30'
    bg_rs
    wait_for 10 test -e "$DEVAGENT_TMP/started"
    wait_for 5 grep -qx 'ok 1 a' "$TAP"
    kill -TERM "$RSPID"
    bwait 120 "$RSPID" || st=$?
    [ "$st" -eq 143 ] || { echo "st=$st"; cat "$ERR"; return 1; }
    check_held
    [ "$(outcome_lines aborted)" -eq 1 ]
    grep -qx 'ok 1 a' "$TAP"
    [ ! -e "$LOCK" ]
    grep -qE "$REL_RE" "$ERR"
}

@test "on: SIGTERM frees the slot only after the legs' held children are reaped" {
    local st=0 spid i
    slot_on
    _stub_raw "echo \$\$ > '$DEVAGENT_TMP/stub.pid'" 'echo "1..2"' \
        "touch '$DEVAGENT_TMP/started'" 'exec sleep 30'
    bg_rs
    wait_for 10 test -e "$DEVAGENT_TMP/started"
    spid="$(cat "$DEVAGENT_TMP/stub.pid")"
    alive "$spid"
    [ -d "$LOCK" ]
    kill -TERM "$RSPID"
    for i in $(seq 1 1000); do [ -d "$LOCK" ] || break; sleep 0.01; done
    [ ! -d "$LOCK" ]
    # The moment the slot is free, the suite is gone.
    run alive "$spid"
    [ "$status" -ne 0 ] || { echo "stub $spid outlived the release"; return 1; }
    bwait 120 "$RSPID" || st=$?
    [ "$st" -eq 143 ]
    check_held
}

@test "on: SIGTERM in an unattended session ends the contained suite before the slot is released" {
    [[ "$OSTYPE" == linux* ]] || skip "runs are contained by setsid on Linux only"
    # Contained (#973), the suite is outside the leg's process group: the wrapper
    # has to end it, and the slot must wait for that. The suite ignores TERM.
    local st=0 spid i wd="$HOME/.claude/devagent/state/watchdog/0f8fad5b-d9cb-469f-a165-70867728950e"
    slot_on
    _stub_raw 'trap "" TERM' "echo \$\$ > '$DEVAGENT_TMP/stub.pid'" 'echo "1..2"' \
        "touch '$DEVAGENT_TMP/started'" 'for i in $(seq 300); do sleep 0.1; done'
    export DEVAGENT_UNATTENDED=1 CLAUDE_CODE_SESSION_ID="${wd##*/}"
    bg_rs
    unset DEVAGENT_UNATTENDED CLAUDE_CODE_SESSION_ID
    wait_for 10 test -e "$DEVAGENT_TMP/started"
    spid="$(cat "$DEVAGENT_TMP/stub.pid")"
    alive "$spid"
    compgen -G "$wd/run.*"
    [ -d "$LOCK" ]
    kill -TERM "$RSPID"
    for i in $(seq 1 2000); do [ -d "$LOCK" ] || break; sleep 0.01; done
    [ ! -d "$LOCK" ]
    run alive "$spid"
    [ "$status" -ne 0 ] || { echo "stub $spid outlived the release"; return 1; }
    bwait 120 "$RSPID" || st=$?
    [ "$st" -eq 143 ]
    check_held
    run compgen -G "$wd/run.*"
    [ "$status" -ne 0 ]
}

@test "on: with stderr on /dev/full, all durable lines are written" {
    [ -c /dev/full ] || skip "no /dev/full on this host"
    local st=0
    slot_on
    _stub_bats 'some error, no plan'
    PATH="$DEVAGENT_TMP/binstub:$PATH" "$RS" "$TEST_PROJECT" Issue-1 > /dev/null 2> /dev/full || st=$?
    [ "$st" -ne 0 ]
    [ "$(outcome_lines aborted)" -eq 1 ] || { echo "st=$st"; cat "$(_log)" "$SLOG"; ls -la "$LOCK" "$DEVDOC_DIR/Issue-1/analysis"; return 1; }
    [ "$(log_lines)" -eq 1 ]
    check_held
    [ ! -e "$LOCK" ]
}

@test "on: an unwritable run log with stderr on /dev/full still releases" {
    [ -c /dev/full ] || skip "no /dev/full on this host"
    local st=0
    slot_on
    _stub_bats 'some error, no plan'
    mkdir -p "$(_log)"   # a directory at the run log's path: the append fails, and so does its warn
    PATH="$DEVAGENT_TMP/binstub:$PATH" "$RS" "$TEST_PROJECT" Issue-1 > /dev/null 2> /dev/full || st=$?
    [ "$st" -ne 0 ]
    check_held
    [ ! -e "$LOCK" ]
}

# pgid_of <pid> — field 5 of /proc/<pid>/stat.
pgid_of() { local s; read -r s < "/proc/$1/stat"; s="${s##*) }"; set -- $s; printf '%s\n' "$3"; }

@test "off: the suite legs run in run-suite's process group, and no leg file is made" {
    [ -r /proc/self/stat ] || skip "no /proc/<pid>/stat here (Linux only)"
    local mine leg real_py3
    mine="$(pgid_of "$BASHPID")"
    mkdir -p "$DEVAGENT_TMP/tmpd"
    # Each leg records its own process group and whether a run-suite-leg.* file exists.
    _stub_raw "read -r s < /proc/\$\$/stat; s=\"\${s##*) }\"; set -- \$s; echo \"\$3\" > '$DEVAGENT_TMP/bats.pgid'" \
        "compgen -G '$DEVAGENT_TMP/tmpd/run-suite-leg.*' > '$DEVAGENT_TMP/bats.legf' || true" \
        'echo "1..1"' 'echo "ok 1 a"'
    echo 'def test_ok(): pass' > tests/test_stub.py; git add -A && git commit -q -m "a pytest leg"
    real_py3="$(command -v python3)"
    cat > "$DEVAGENT_TMP/binstub/python3" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *pytest*) read -r s < /proc/\$\$/stat; s="\${s##*) }"; set -- \$s; echo "\$3" > '$DEVAGENT_TMP/py.pgid'
            compgen -G '$DEVAGENT_TMP/tmpd/run-suite-leg.*' > '$DEVAGENT_TMP/py.legf' || true
            echo "1 passed in 0.01s"; exit 0 ;;
  *) exec $real_py3 "\$@" ;;
esac
EOF
    chmod +x "$DEVAGENT_TMP/binstub/python3"
    for leg in off on; do
        [ "$leg" = off ] || slot_on
        rm -f "$DEVAGENT_TMP"/*.pgid "$DEVAGENT_TMP"/*.legf
        TMPDIR="$DEVAGENT_TMP/tmpd" PATH="$DEVAGENT_TMP/binstub:$PATH" run --separate-stderr "$RS" "$TEST_PROJECT" Issue-1
        [ "$status" -eq 0 ] || { echo "$leg: $stderr"; return 1; }
        grep -q 'pytest=1,0,0 outcome=green' "$(_log)"
        if [ "$leg" = off ]; then
            # HEAD's captures: the legs share run-suite's group (here, this test's).
            [ "$(cat "$DEVAGENT_TMP/bats.pgid")" = "$mine" ] || { echo "off bats pgid $(cat "$DEVAGENT_TMP/bats.pgid") != $mine"; return 1; }
            [ "$(cat "$DEVAGENT_TMP/py.pgid")" = "$mine" ] || { echo "off pytest pgid $(cat "$DEVAGENT_TMP/py.pgid") != $mine"; return 1; }
            [ ! -s "$DEVAGENT_TMP/bats.legf" ] && [ ! -s "$DEVAGENT_TMP/py.legf" ] || { echo "off: a leg file existed"; return 1; }
        else
            # The positive control: with the slot on each leg is a group of its own,
            # and the handler's leg file exists while it runs.
            [ "$(cat "$DEVAGENT_TMP/bats.pgid")" != "$mine" ]
            [ "$(cat "$DEVAGENT_TMP/py.pgid")" != "$mine" ]
            [ -s "$DEVAGENT_TMP/bats.legf" ]
            [ -s "$DEVAGENT_TMP/py.legf" ]
        fi
        run compgen -G "$DEVAGENT_TMP/tmpd/run-suite-leg.*"
        [ "$status" -ne 0 ] || { echo "$leg: leg file left: $output"; return 1; }
        rm -f "$(_log)"
    done
}

# ---- order -------------------------------------------------------------------

@test "order: with the slot held, the local refusals fire without waiting" {
    local t0 el leg
    export DEVAGENT_SUITE_SLOT_POLL_SECS=3
    slot_on 4
    hold_fixture
    git -C "$SOURCE_DIR" worktree add -q -b wt-branch "$DEVAGENT_TMP/wt" HEAD
    for leg in unstated mismatch jobs fs565; do
        case "$leg" in
            unstated)
                now_ms; t0=$NOW_MS
                PATH="$DEVAGENT_TMP/binstub:$PATH" run --separate-stderr "$RS" "$TEST_PROJECT"
                now_ms
                [[ "$stderr" == *"ISSUE UNSTATED"* ]] || { echo "$leg: $stderr"; return 1; } ;;
            mismatch)
                cd "$DEVAGENT_TMP/wt"
                now_ms; t0=$NOW_MS; _rs; now_ms
                cd "$SOURCE_DIR"
                [[ "$stderr" == *"TREE MISMATCH"* ]] || { echo "$leg: $stderr"; return 1; } ;;
            jobs)
                devagent_config_set_int "$CFG" "project.$TEST_PROJECT.suite_jobs" 0
                now_ms; t0=$NOW_MS; _rs; now_ms
                devagent_config_unset "$CFG" "project.$TEST_PROJECT.suite_jobs"
                [[ "$stderr" == *"suite_jobs must be a positive integer"* ]] || { echo "$leg: $stderr"; return 1; } ;;
            fs565)
                printf '%s\n' 'chmod 600 "$f"' > tests/x.bats
                git add -A && git commit -q -m "a mode reference"
                printf '%s\n' '#!/usr/bin/env bash' 'exit 0'   > "$DEVAGENT_TMP/binstub/chmod"
                printf '%s\n' '#!/usr/bin/env bash' 'echo 644' > "$DEVAGENT_TMP/binstub/stat"
                chmod +x "$DEVAGENT_TMP/binstub/chmod" "$DEVAGENT_TMP/binstub/stat"
                now_ms; t0=$NOW_MS; _rs; now_ms
                [[ "$stderr" == *"chmod is a NO-OP"* ]] || { echo "$leg: $stderr"; return 1; } ;;
        esac
        el=$(( NOW_MS - t0 ))
        echo "# $leg: $el ms of 6000" >&3
        [ "$status" -eq 1 ] || { echo "$leg: status $status"; return 1; }
        [[ "$stderr" != *"suite slot: waiting"* ]] || { echo "$leg waited: $stderr"; return 1; }
        [ "$el" -lt 6000 ]
    done
    [ "$(_arts)" -eq 0 ]
    [ "$(held_lines)" -eq 0 ]
}

@test "order: HEAD is read after the wait" {
    local new st=0
    slot_on
    hold_fixture
    bg_rs
    wait_for 15 grep -q 'suite slot: waiting ' "$ERR" || { cat "$ERR"; return 1; }
    git -C "$SOURCE_DIR" commit -q --allow-empty -m "made during the wait"
    new="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    free_fixture
    bwait 120 "$RSPID" || st=$?
    [ "$st" -eq 0 ] || { cat "$ERR"; return 1; }
    grep -q "^head: $new  dirty: no\$" "$(_art)"
    grep -q " head=$new " "$(_log)"
    check_held
}

@test "order: a commit during the wait that adds the first tests/ file is probed" {
    local st=0
    git rm -q -r tests && git commit -q -m "no suite"
    slot_on
    hold_fixture
    bg_rs
    wait_for 15 grep -q 'suite slot: waiting ' "$ERR" || { cat "$ERR"; return 1; }
    mkdir -p tests && echo '# placeholder' > tests/x.bats
    git add -A && git commit -q -m "the first test file"
    free_fixture
    bwait 120 "$RSPID" || st=$?
    [ "$st" -eq 0 ] || { cat "$ERR"; return 1; }
    run grep -x 'bats: (none)' "$(_art)"
    [ "$status" -ne 0 ]
    grep -qx 'bats: 2/2 notok=0' "$(_art)"
    run grep -x 'file_modes: (none)' "$(_art)"
    [ "$status" -ne 0 ]
    [ "$(outcome_lines green)" -eq 1 ]
}

# ---- busy --------------------------------------------------------------------

@test "busy: wait 0 refuses SUITE SLOT BUSY" {
    slot_on 0
    hold_fixture
    _rs
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"run-suite.sh: run-suite: SUITE SLOT BUSY — $LOCK is held by fixproj/Issue-9"* ]] || { echo "$stderr"; return 1; }
    [[ "$stderr" == *"(suite_slot_wait_secs = 0)"* ]]
    [ "$(_arts)" -eq 0 ]
    [ ! -e "$(_log)" ]
    [ ! -e "$TAP" ]
    [ -d "$LOCK" ]
    [ "$(held_lines)" -eq 0 ]
}

@test "busy: the bound refuses, naming the holder" {
    local t0
    slot_on 2
    hold_fixture
    now_ms; t0=$NOW_MS
    _rs
    now_ms
    [ "$status" -eq 1 ]
    [ $(( NOW_MS - t0 )) -ge 2000 ]
    [[ "$stderr" == *"SUITE SLOT BUSY — $LOCK is held by fixproj/Issue-9 (fixture cmd, FixtureEnv, since 2026-12-14T00:00:00Z); gave up after "*"s (suite_slot_wait_secs = 2)."* ]] \
        || { echo "$stderr"; return 1; }
    [[ "$stderr" == *"run-suite.sh: suite slot: waiting "* ]]
    [ "$(_arts)" -eq 0 ]
    [ ! -e "$(_log)" ]
    [ ! -e "$TAP" ]
    [ "$(held_lines)" -eq 0 ]
}

# ---- reentrancy and hermeticity ----------------------------------------------

@test "reentrancy: suite-slot.sh run -- run-suite.sh takes the slot once" {
    slot_on
    PATH="$DEVAGENT_TMP/binstub:$PATH" run --separate-stderr \
        "$WRAP" run --project "$TEST_PROJECT" -- "$RS" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
    check_held "$RS $TEST_PROJECT Issue-1" -
    [ "$(grep -c 'suite slot:' <<< "$stderr")" -eq 1 ] || { echo "$stderr"; return 1; }
    [[ "$stderr" =~ (^|$'\n')suite-slot\.sh:\ suite\ slot:\ waited ]]
    run grep -c '^run-suite\.sh: suite slot:' <<< "$stderr"   # (run clobbers $stderr: last)
    [ "$output" = 0 ]
    [ "$(beat_pids | grep -c '')" -eq 1 ]
    [ "$(outcome_lines green)" -eq 1 ]
}

@test "hermetic: the token is scrubbed from suite children" {
    run bash -c '. "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/config.sh"; printf "%s " "${SUITE_CHILD_UNSET[@]}"' _ "$DEVAGENT_ROOT"
    [ "$status" -eq 0 ]
    [[ " $output" == *" -u DEVAGENT_SUITE_SLOT_TOKEN "* ]]
    slot_on
    _stub_raw "printf '%s\n' \"\${DEVAGENT_SUITE_SLOT_TOKEN-unset}\" > '$DEVAGENT_TMP/seen'" 'echo "1..1"' 'echo "ok 1 a"'
    # Run-suite's own slot, and an outer wrapper's token: neither reaches the suite.
    _rs
    [ "$status" -eq 0 ]
    [ "$(cat "$DEVAGENT_TMP/seen")" = unset ]
    rm -f "$DEVAGENT_TMP/seen" "$SLOG"
    PATH="$DEVAGENT_TMP/binstub:$PATH" run --separate-stderr \
        "$WRAP" run --project "$TEST_PROJECT" -- "$RS" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ "$(cat "$DEVAGENT_TMP/seen")" = unset ]
    [ "$(held_lines)" -eq 1 ]   # the positive control: a token was held throughout
}

# The broad selector of tests/doctor-hermetic.bats: any non-comment line naming
# the script enrols the file.
_names_slot_runner() { grep -vE '^[[:space:]]*#' "$1" | grep -qE 'run-suite\.sh|suite-slot\.sh'; }
# A file that writes its own stub over scripts/run-suite.sh in a copied root runs
# no real one (tests/preship-preflight.bats:27).
_overwrites_stub() { grep -qE '>[[:space:]]*"[^"]*/scripts/run-suite\.sh"' "$1"; }
# A call (not a definition) of a fixture home helper, or a tmp DA_HOME/HOME export,
# in the file or in a helper it loads.
_HOME_RE='^[[:space:]]*(devagent_test_setup|setup_tmp_devagent_home)([[:space:]]|;|$)|^[[:space:]]*export[[:space:]]+(DA_HOME|HOME)='
_has_fixture_home() {
    local f="$1" l h
    grep -qE "$_HOME_RE" "$f" && return 0
    while read -r l; do
        h="$DEVAGENT_ROOT/tests/$l.bash"
        [ -f "$h" ] && grep -qE "$_HOME_RE" "$h" && return 0
    done < <(sed -n "s/^[[:space:]]*load[[:space:]]\{1,\}['\"]\{0,1\}\([^'\" ]*\)['\"]\{0,1\}.*/\1/p" "$f")
    return 1
}
# Files that only quote the name in prose or a docs fence and never run it.
_MENTION_ONLY=(tests/locale-registration.bats tests/skill_core_preship.bats tests/suite-schedule-docs.bats)

@test "hermetic: every test file that runs run-suite.sh uses a fixture config home" {
    local f subjects=() missing=() m
    while IFS= read -r -d '' f; do
        _names_slot_runner "$DEVAGENT_ROOT/$f" || continue
        _overwrites_stub "$DEVAGENT_ROOT/$f" && continue
        for m in "${_MENTION_ONLY[@]}"; do [ "$f" != "$m" ] || continue 2; done
        subjects+=("$f")
        _has_fixture_home "$DEVAGENT_ROOT/$f" || missing+=("$f")
    done < <(git -C "$DEVAGENT_ROOT" ls-files -z -- ':(glob)tests/*.bats')
    printf '# subject: %s\n' "${subjects[@]}" >&3
    [ "${#subjects[@]}" -ge 9 ]
    printf '%s\n' "${subjects[@]}" | grep -qx tests/run-suite.bats
    printf '%s\n' "${subjects[@]}" | grep -qx "tests/${BATS_TEST_FILENAME##*/}"
    [ "${#missing[@]}" -eq 0 ] || { printf 'no fixture home: %s\n' "${missing[@]}"; return 1; }
    # The exclusions stay honest: each mention-only file still names a runner (or
    # the list is stale), and the stub-overwriter is excluded for the stated reason.
    for m in "${_MENTION_ONLY[@]}"; do _names_slot_runner "$DEVAGENT_ROOT/$m"; done
    _overwrites_stub "$DEVAGENT_ROOT/tests/preship-preflight.bats"
    run _has_fixture_home "$DEVAGENT_ROOT/tests/locale-registration.bats"   # the check can fail
    [ "$status" -ne 0 ]
}

@test "hermetic: the slot's names are in hermetic-env.bash and tests/README.md" {
    local names n lib="$DEVAGENT_ROOT/scripts/lib/suite-slot.sh"
    # Every name the code spells in full, plus the seams _suite_slot_seams builds
    # from its `for n in …` lists.
    names="$( { git -C "$DEVAGENT_ROOT" grep -ho 'DEVAGENT_SUITE_SLOT_[A-Z_]*[A-Z]' -- scripts
                sed -n 's/^[[:space:]]*for n in \([A-Z_ ]*\); do$/\1/p' "$lib" | tr ' ' '\n' \
                  | sed '/^$/d; s/^/DEVAGENT_SUITE_SLOT_/'; } | LC_ALL=C sort -u )"
    [ "$(grep -c '' <<< "$names")" -eq 12 ] || { echo "$names"; return 1; }
    for n in TOKEN TEST_SEAMS BEAT_SECS POLL_SECS STALE_POLLS NOTE_SECS TOUCH_SECS GAP_SECS \
             CLOCK_SKEW TRACE RECHECK_GATE MKDIR_GATE; do
        grep -qx "DEVAGENT_SUITE_SLOT_$n" <<< "$names"
    done
    while read -r n; do
        grep -qE "^unset .*\\b$n\\b" "$DEVAGENT_ROOT/tests/lib/hermetic-env.bash" || { echo "not unset: $n"; return 1; }
        grep -q "$n" "$DEVAGENT_ROOT/tests/README.md" || { echo "not in README: $n"; return 1; }
    done <<< "$names"
    # The README's literal copy of the suite-child list carries the token too.
    grep -q -- '-u DEVAGENT_SUITE_SLOT_TOKEN' "$DEVAGENT_ROOT/tests/README.md"
}

# ---- no held pipe ------------------------------------------------------------

@test "fd: out=\$(run-suite.sh) returns within 5 s after a green run and after a die following acquisition" {
    local t0 el out
    export DEVAGENT_SUITE_SLOT_BEAT_SECS=30
    slot_on
    now_ms; t0=$NOW_MS
    out="$(PATH="$DEVAGENT_TMP/binstub:$PATH" "$RS" "$TEST_PROJECT" Issue-1 2>/dev/null)"
    now_ms; el=$(( NOW_MS - t0 ))
    echo "# margin (green): $el ms of 5000" >&3
    [ "$el" -lt 5000 ]
    [ "$(outcome_lines green)" -eq 1 ]
    _behind_origin
    now_ms; t0=$NOW_MS
    out="$(PATH="$DEVAGENT_TMP/binstub:$PATH" "$RS" "$TEST_PROJECT" Issue-1 2>/dev/null)" || true
    now_ms; el=$(( NOW_MS - t0 ))
    echo "# margin (die): $el ms of 5000" >&3
    [ "$el" -lt 5000 ]
    [ "$(held_lines)" -eq 2 ]
    [ "$(beat_pids | grep -c '')" -eq 2 ]
    [ ! -e "$LOCK" ]
}

@test "fd: a nested bats test that runs run-suite with the slot finishes without waiting on fd 3" {
    local t0 el bats_bin
    bats_bin="$(command -v bats)"
    export DEVAGENT_SUITE_SLOT_BEAT_SECS=30 RS
    slot_on
    # No line of this file may start with the nested test's header: bats 1.10.0
    # (CI's apt bats) rewrites such a line even inside a heredoc.
    { printf '@test "%s" {\n' 'nested: run-suite under the slot'; cat <<'EOF'; } > "$DEVAGENT_TMP/nested.bats"
  PATH="$DEVAGENT_TMP/binstub:$PATH" run "$RS" "$TEST_PROJECT" Issue-1
  [ "$status" -eq 0 ]
}
EOF
    now_ms; t0=$NOW_MS
    run "$bats_bin" "$DEVAGENT_TMP/nested.bats"
    now_ms; el=$(( NOW_MS - t0 ))
    echo "# margin: $el ms of 10000" >&3
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [ "$el" -lt 10000 ]
    check_held
    [ -n "$(beat_pids)" ]
}
