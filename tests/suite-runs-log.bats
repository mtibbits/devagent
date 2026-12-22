#!/usr/bin/env bats
# #1265 Hypothesis 6: run-suite.sh appends one line per STARTED run to
# <issue-dir>/analysis/suite-runs.log. bats (and python3's pytest leg) are stubbed,
# as in tests/run-suite.bats.
load 'helpers/common'
bats_require_minimum_version 1.5.0   # run --separate-stderr

LOG_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z head=[0-9a-f]{40}([0-9a-f]{24})? bats=([0-9]+/[0-9]+,notok=[0-9]+|\(none\)|\(incomplete\)) pytest=([0-9]+,[0-9]+,[0-9]+|\(none\)|\(error\)|\(incomplete\)) outcome=(green|red|aborted) wall_s=(0|[1-9][0-9]*)$'

setup() {
    devagent_test_setup
    cd "$SOURCE_DIR" || return
    mkdir -p tests && echo '# placeholder' > tests/x.bats
    git add -A && git commit -q -m "seed tests"
    mkdir -p "$DEVAGENT_TMP/binstub"
    # Default stub, as run-suite.bats: 3 planned, 2 ok, 1 not ok.
    _stub_bats '1..3' 'ok 1 a' 'ok 2 b' 'not ok 3 c'
}
teardown() {
    [ -f "$DEVAGENT_TMP/stub.pid" ] && kill "$(cat "$DEVAGENT_TMP/stub.pid")" 2>/dev/null
    devagent_test_teardown
}

_stub_bats() {   # each argument is one echoed line
    local l
    { echo '#!/usr/bin/env bash'; for l in "$@"; do printf 'echo %q\n' "$l"; done; } \
        > "$DEVAGENT_TMP/binstub/bats"
    chmod +x "$DEVAGENT_TMP/binstub/bats"
}
_stub_python3_pytest_rc() {   # as run-suite.bats: pytest gets <summary> and <rc>; the rest is real
    local summary="$1" rc="$2" real_py3
    real_py3="$(command -v python3)"
    cat > "$DEVAGENT_TMP/binstub/python3" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *pytest*) echo "$summary"; exit $rc ;;
  *) exec $real_py3 "\$@" ;;
esac
EOF
    chmod +x "$DEVAGENT_TMP/binstub/python3"
}
_set_suite_jobs() {   # as run-suite.bats (#593): an integer lands bare
    devagent_config_set_int "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.suite_jobs" "$1"
}
_stub_bad_parallel() { devagent_stub parallel '' 1; }
_log() { printf '%s\n' "$DEVDOC_DIR/Issue-1/analysis/suite-runs.log"; }
_art() { ls "$DEVDOC_DIR/Issue-1/analysis/"*-suite-count.txt; }
_run_rs() { PATH="$DEVAGENT_TMP/binstub:$PATH" run "$DEVAGENT_ROOT/scripts/run-suite.sh" "$TEST_PROJECT" Issue-1; }
# Every line matches LOG_RE, and there are exactly <n> of them.
_assert_lines() {
    local n="$1" log; log="$(_log)"
    [ -f "$log" ]
    [ "$(wc -l < "$log")" -eq "$n" ]
    [ "$(grep -cE "$LOG_RE" "$log")" -eq "$n" ]
}
alive() {      # <pid>: the process exists and is not a zombie
    local s=""
    kill -0 "$1" 2>/dev/null || return 1
    if [ -r "/proc/$1/stat" ]; then read -r s < "/proc/$1/stat" || true; fi
    s="${s##*) }"
    [ "${s%% *}" != Z ]
}
# #1317: with the slot off a TERM-stopped run-suite returns before its long-run.sh
# wrapper has ended (run-suite.sh header, "SUITE SLOT"), and the wrapper's pump and
# `end` line write under watchdog/logs once the suite ends. Wait, by elapsed time, until
# the wrapper named in its own log (logs/no-session.<epoch>-<pid>.log) is gone (a zombie
# counts as gone), then pin that it closed its log.
_wait_wrapper_gone() {
    local f rid wpid deadline=$(( EPOCHSECONDS + 15 ))
    f="$(compgen -G "$HOME/.claude/devagent/state/watchdog/logs/no-session.*.log")"
    [ "$(printf '%s\n' "$f" | wc -l)" -eq 1 ]   # one run, one log
    rid="${f##*/no-session.}"; rid="${rid%.log}"; wpid="${rid#*-}"
    [[ "$wpid" =~ ^[1-9][0-9]*$ ]]
    while alive "$wpid"; do
        [ "$EPOCHSECONDS" -lt "$deadline" ] \
            || { echo "#1317: wrapper $wpid still running after 15 s" >&2; return 1; }
        sleep 0.1
    done
    tail -n1 "$f" | grep -qE "^\[long-run\] end [0-9TZ:-]+ run=$rid rc=(0|[1-9][0-9]*)\$"
}

@test "#1265 log: green run appends one green line" {
    _stub_bats '1..2' 'ok 1 a' 'ok 2 b'
    _run_rs
    [ "$status" -eq 0 ]
    _assert_lines 1
    grep -q ' bats=2/2,notok=0 pytest=(none) outcome=green wall_s=' "$(_log)"
    grep -q " head=$(git -C "$SOURCE_DIR" rev-parse HEAD) " "$(_log)"
}

@test "#1265 log: inherited count variables do not change the outcome" {
    _stub_bats '1..2' 'ok 1 a' 'ok 2 b'
    errors=2 failed=yes PATH="$DEVAGENT_TMP/binstub:$PATH" run --separate-stderr \
        "$DEVAGENT_ROOT/scripts/run-suite.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    _assert_lines 1
    grep -q ' bats=2/2,notok=0 pytest=(none) outcome=green ' "$(_log)"
    [[ "$stderr" != *"integer expression"* ]]
}

@test "#1265 log: notok makes a red line, exit 0" {
    _run_rs
    [ "$status" -eq 0 ]
    _assert_lines 1
    grep -q ' bats=2/3,notok=1 pytest=(none) outcome=red wall_s=' "$(_log)"
}

@test "#1265 log: pytest failed, errors and (error) each make red" {
    _stub_bats '1..1' 'ok 1 a'
    echo 'def test_ok(): pass' > tests/test_stub.py; git add -A && git commit -q -m "add py test"
    _stub_python3_pytest_rc "1 passed, 1 failed in 0.01s" 1
    _run_rs; [ "$status" -eq 0 ]
    _assert_lines 1
    grep -q ' bats=1/1,notok=0 pytest=1,1,0 outcome=red ' "$(_log)"
    rm "$(_log)"
    _stub_python3_pytest_rc "1 passed, 1 error in 0.01s" 1
    _run_rs; [ "$status" -eq 0 ]
    _assert_lines 1
    grep -q ' pytest=1,0,1 outcome=red ' "$(_log)"
    rm "$(_log)"
    _stub_python3_pytest_rc "internal error" 3
    _run_rs; [ "$status" -eq 0 ]
    _assert_lines 1
    grep -q ' pytest=(error) outcome=red ' "$(_log)"
}

@test "#1265 log: a pytest-only tree logs at the pytest start mark" {
    git rm -q tests/x.bats; mkdir -p tests
    echo 'def test_ok(): pass' > tests/test_stub.py; git add -A && git commit -q -m "pytest only"
    _stub_python3_pytest_rc "2 passed in 0.01s" 0
    _run_rs; [ "$status" -eq 0 ]
    _assert_lines 1
    grep -q ' bats=(none) pytest=2,0,0 outcome=green ' "$(_log)"
}

@test "#1265 log: aborted when bats prints no plan line" {
    _stub_bats 'some error, no plan'
    _run_rs
    [ "$status" -ne 0 ]
    [[ "$output" == *"plan line"* ]]
    _assert_lines 1
    grep -q ' bats=(incomplete) pytest=(none) outcome=aborted ' "$(_log)"
    [ -z "$(_art 2>/dev/null)" ]
}

@test "#1265 log: aborted on a truncated run" {
    _stub_bats '1..5' 'ok 1 a' 'ok 2 b' 'ok 3 c'
    _run_rs
    [ "$status" -ne 0 ]
    [[ "$output" == *"truncated"* ]]
    _assert_lines 1
    grep -q ' bats=3/5,notok=0 pytest=(none) outcome=aborted ' "$(_log)"
}

@test "#1265 log: aborted when HEAD moves mid-run" {
    pre="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
    printf '%s\n' '#!/usr/bin/env bash' 'git commit -q --allow-empty -m moved' 'echo "1..1"' 'echo "ok 1 a"' \
        > "$DEVAGENT_TMP/binstub/bats"
    chmod +x "$DEVAGENT_TMP/binstub/bats"
    _run_rs
    [ "$status" -ne 0 ]
    [[ "$output" == *"HEAD MOVED"* ]]
    _assert_lines 1
    grep -q " head=$pre bats=1/1,notok=0 pytest=(none) outcome=aborted " "$(_log)"
}

@test "#1265 log: refusals before the start write nothing" {
    unset DEVAGENT_ACTIVE_ISSUE
    PATH="$DEVAGENT_TMP/binstub:$PATH" run "$DEVAGENT_ROOT/scripts/run-suite.sh" "$TEST_PROJECT"
    [ "$status" -ne 0 ]
    [[ "$output" == *"ISSUE UNSTATED"* ]]
    [ ! -e "$(_log)" ]
    _set_suite_jobs 4
    _stub_bad_parallel
    _run_rs
    [ "$status" -ne 0 ]
    [[ "$output" == *"needs GNU parallel"* ]]
    [ ! -e "$(_log)" ]
}

@test "#1265 log: a tree with no suite writes no line" {
    git rm -q -r tests && git commit -q -m "no suite"
    _run_rs
    [ "$status" -eq 0 ]
    [ -n "$(_art)" ]
    [ ! -e "$(_log)" ]
}

@test "#1265 log: a second run appends" {
    _run_rs; [ "$status" -eq 0 ]
    _run_rs; [ "$status" -eq 0 ]
    _assert_lines 2
}

@test "#1265 log: a failed append warns and changes nothing" {
    export DEVAGENT_DATE_OVERRIDE=2020-03-03
    _run_rs; [ "$status" -eq 0 ]
    cp "$(_art)" "$DEVAGENT_TMP/control.txt"
    rm "$(_log)"; mkdir "$(_log)"
    _run_rs
    [ "$status" -eq 0 ]
    cmp "$(_art)" "$DEVAGENT_TMP/control.txt"
    [[ "$output" == *"run-suite: could not append this run's line to $(_log) — the exit code and the artifact are unchanged (#1265)"* ]]
    # Second leg: a run that dies after the start keeps its exit code.
    _stub_bats 'some error, no plan'
    _run_rs
    [ "$status" -eq 1 ]
    [[ "$output" == *"plan line"* ]]
    [[ "$output" == *"could not append this run's line"* ]]
}

@test "#1265 log: a SIGTERM-stopped run logs aborted" {
    printf '%s\n' '#!/usr/bin/env bash' "echo \$\$ > '$DEVAGENT_TMP/stub.pid'" 'echo "1..2"' \
        "touch '$DEVAGENT_TMP/started'" 'exec sleep 30' > "$DEVAGENT_TMP/binstub/bats"
    chmod +x "$DEVAGENT_TMP/binstub/bats"
    PATH="$DEVAGENT_TMP/binstub:$PATH" "$DEVAGENT_ROOT/scripts/run-suite.sh" "$TEST_PROJECT" Issue-1 \
        > "$DEVAGENT_TMP/rs.out" 2>&1 3>&- &
    pid=$!
    for _ in $(seq 1 100); do [ -e "$DEVAGENT_TMP/started" ] && break; sleep 0.1; done
    [ -e "$DEVAGENT_TMP/started" ]
    kill -TERM "$pid"
    st=0; wait "$pid" || st=$?
    # #1317: the stub prints nothing more, so nothing else ends the suite; stop it, then wait
    # for its wrapper's last write before teardown removes the home.
    kill "$(cat "$DEVAGENT_TMP/stub.pid")"
    rm -f "$DEVAGENT_TMP/stub.pid"   # teardown then signals no reused pid
    _wait_wrapper_gone
    [ "$st" -eq 143 ]
    _assert_lines 1
    grep -q ' bats=(incomplete) pytest=(none) outcome=aborted ' "$(_log)"
}

@test "#857 a SIGTERM-stopped run keeps its stream and stops the suite" {
    # The stub keeps printing after it starts: a suite that outlived a killed run-suite
    # would reach `finished`. Launched as the leg above launches (background, 3>&-).
    export DEVAGENT_DATE_OVERRIDE=1999-01-02
    tap="$DEVDOC_DIR/Issue-1/analysis/1999-01-02-suite.tap"
    printf '%s\n' '#!/usr/bin/env bash' "echo \$\$ > '$DEVAGENT_TMP/stub.pid'" \
        'echo "1..2"' 'echo "ok 1 a"' "touch '$DEVAGENT_TMP/started'" \
        'for _ in $(seq 1 40); do sleep 0.25; echo "# tick"; done' \
        "touch '$DEVAGENT_TMP/finished'" > "$DEVAGENT_TMP/binstub/bats"
    chmod +x "$DEVAGENT_TMP/binstub/bats"
    PATH="$DEVAGENT_TMP/binstub:$PATH" "$DEVAGENT_ROOT/scripts/run-suite.sh" "$TEST_PROJECT" Issue-1 \
        > "$DEVAGENT_TMP/rs.out" 2>&1 3>&- &
    pid=$!
    for _ in $(seq 1 100); do [ -e "$DEVAGENT_TMP/started" ] && break; sleep 0.1; done
    [ -e "$DEVAGENT_TMP/started" ]
    spid="$(cat "$DEVAGENT_TMP/stub.pid")"
    # Written AS bats runs: the row is in the file while the stub is still printing.
    for _ in $(seq 1 50); do grep -qx 'ok 1 a' "$tap" 2>/dev/null && break; sleep 0.1; done
    grep -qx 'ok 1 a' "$tap"
    kill -0 "$spid"
    kill -TERM "$pid"
    st=0; wait "$pid" || st=$?
    # #1317: the stub dies by SIGPIPE on its next tick; wait for its wrapper's last write
    # before teardown removes the home.
    _wait_wrapper_gone
    rm -f "$DEVAGENT_TMP/stub.pid"   # the stub is gone: teardown then signals no reused pid
    [ "$st" -eq 143 ]
    grep -qx 'ok 1 a' "$tap"                                          # and the stream is kept
    for _ in $(seq 1 150); do kill -0 "$spid" 2>/dev/null || break; sleep 0.1; done
    run kill -0 "$spid"
    [ "$status" -ne 0 ]                                               # the suite stopped within 15 s
    [ ! -e "$DEVAGENT_TMP/finished" ]
    _assert_lines 1
    grep -q ' outcome=aborted ' "$(_log)"
}

@test "#857 a die whose stderr cannot be written still logs aborted, and the stream is cut" {
    [ -c /dev/full ] || skip "no /dev/full on this host"
    export DEVAGENT_DATE_OVERRIDE=1999-01-02
    # A truncated suite whose stream is over the cap: the EXIT trap has a cut to
    # report, and with stderr full that report fails. The run-log line must not
    # depend on it.
    printf '%s\n' '#!/usr/bin/env bash' 'echo "1..5"' 'echo "ok 1 a"' 'echo "ok 2 b"' 'echo "ok 3 c"' \
        "printf '# '; head -c 6000000 /dev/zero | tr '\\0' x; echo" > "$DEVAGENT_TMP/binstub/bats"
    chmod +x "$DEVAGENT_TMP/binstub/bats"
    st=0
    PATH="$DEVAGENT_TMP/binstub:$PATH" "$DEVAGENT_ROOT/scripts/run-suite.sh" "$TEST_PROJECT" Issue-1 \
        > /dev/null 2> /dev/full || st=$?
    [ "$st" -ne 0 ]
    _assert_lines 1
    grep -q ' bats=3/5,notok=0 pytest=(none) outcome=aborted ' "$(_log)"
    tail -n1 "$DEVDOC_DIR/Issue-1/analysis/1999-01-02-suite.tap" \
        | grep -qE '^# run-suite: stream cut at 5242880 of [0-9]+ bytes \(#857\)$'
}

@test "#1265 log: the header names the write" {
    hdr="$(sed -n '1,/^set -euo/p' "$DEVAGENT_ROOT/scripts/run-suite.sh")"
    [[ "$hdr" == *"suite-runs.log"* ]]
    [[ "$hdr" == *"#1265"* ]]
    [[ "$hdr" == *"SIGKILL"* ]]
}
