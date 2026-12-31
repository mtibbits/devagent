#!/usr/bin/env bats
load 'helpers/common'

setup() {
    devagent_test_setup
    export DEVAGENT_DATE_OVERRIDE=1999-01-02   # #338: freeze the analyze date
    ( cd "$SOURCE_DIR" && git checkout -q -b fix/1-x )
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" branch "fix/1-x"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "HEAD"
    mkdir -p "$DEVAGENT_TMP/fake-scripts"
    cat > "$DEVAGENT_TMP/fake-scripts/analyze-static.sh" <<EOF
#!/usr/bin/env bash
echo "static \$@" >> "$DEVAGENT_STUB_LOG"
EOF
    cat > "$DEVAGENT_TMP/fake-scripts/analyze-sanitizers.sh" <<EOF
#!/usr/bin/env bash
echo "san \$@" >> "$DEVAGENT_STUB_LOG"
EOF
    chmod +x "$DEVAGENT_TMP/fake-scripts/"*.sh
    export DEVAGENT_ANALYZE_STATIC="$DEVAGENT_TMP/fake-scripts/analyze-static.sh"
    export DEVAGENT_ANALYZE_SANITIZERS="$DEVAGENT_TMP/fake-scripts/analyze-sanitizers.sh"
}
teardown() { devagent_test_teardown; }

@test "analyze.sh runs static then sanitizers and marks step 13 done" {
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    static_line=$(grep -n '^static ' "$DEVAGENT_STUB_LOG" | head -1 | cut -d: -f1)
    san_line=$(grep -n '^san '    "$DEVAGENT_STUB_LOG" | head -1 | cut -d: -f1)
    [ "$static_line" -lt "$san_line" ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 x analyze
    grep -q 'analyze: static + sanitizers complete' "$DEVDOC_DIR/Issue-1/checklist.md"
}

# ---- #55: analyze knob dispatch --------------------------------------------

_stub_shellcheck_analyzer() {
    printf '#!/usr/bin/env bash\necho "shellcheck $*" >> "%s"\n' "$DEVAGENT_STUB_LOG" \
        > "$DEVAGENT_TMP/fake-scripts/analyze-shellcheck.sh"
    chmod +x "$DEVAGENT_TMP/fake-scripts/analyze-shellcheck.sh"
    export DEVAGENT_ANALYZE_SHELLCHECK="$DEVAGENT_TMP/fake-scripts/analyze-shellcheck.sh"
}

@test "analyze = shellcheck runs the shellcheck analyzer, not static/sanitizers (#55)" {
    _set_analyze shellcheck
    _stub_shellcheck_analyzer
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -q '^shellcheck ' "$DEVAGENT_STUB_LOG"
    run grep -E '^(static|san) ' "$DEVAGENT_STUB_LOG"
    [ "$status" -ne 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 x analyze
    grep -q 'analyze: shellcheck' "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "analyze = shellcheck execs the REAL analyzer (no bash/stub crutch) (#55 preship)" {
    # Pins the committed exec bit: the dispatch runs the script directly, so a
    # 100644 mode dies with exit 126 — invisible to every `bash ...` invocation.
    _set_analyze shellcheck
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [ -f "$DEVDOC_DIR/Issue-1/analysis/${DEVAGENT_DATE_OVERRIDE}-shellcheck.txt" ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 x analyze
}

@test "analyze = none self-marks step 11 [-] with a logged reason (#55)" {
    _set_analyze none
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    if [ -f "$DEVAGENT_STUB_LOG" ]; then
        run grep -E '^(static|san|shellcheck) ' "$DEVAGENT_STUB_LOG"
        [ "$status" -ne 0 ]
    fi
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 '-' analyze
    grep -q 'analyze: skipped' "$DEVDOC_DIR/Issue-1/checklist.md"
    grep -q '^last_step[[:space:]]*=[[:space:]]*"13"' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "unknown analyze value dies naming the legal values, step unmarked (#55)" {
    _set_analyze cppchek
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"cmake"* && "$output" == *"shellcheck"* && "$output" == *"none"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 ' ' analyze
    if [ -f "$DEVAGENT_STUB_LOG" ]; then
        run grep -E '^(static|san) ' "$DEVAGENT_STUB_LOG"
        [ "$status" -ne 0 ]
    fi
}

@test "analyze = \"\" (empty) behaves as cmake (#55)" {
    _set_analyze ""
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -q '^static ' "$DEVAGENT_STUB_LOG"
    grep -q '^san ' "$DEVAGENT_STUB_LOG"
    grep -q 'analyze: static + sanitizers complete' "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "a failing sanitizer leg leaves step 11 UNMARKED through analyze.sh (#117 e2e)" {
    # End-to-end through the REAL sanitizers script (no fake crutch): a ctest
    # failure must exit analyze.sh nonzero BEFORE the state write / step-13
    # mark / completion log — so an --auto chain (next.sh set -e) halts.
    touch "$SOURCE_DIR/CMakeLists.txt"                 # pass the loud-skip guard
    export DEVAGENT_ANALYZE_SANITIZERS="$DEVAGENT_ROOT/scripts/analyze-sanitizers.sh"
    devagent_stub cmake ""                             # configure + build succeed
    devagent_stub ctest "FAIL: 1/2" 1                  # ctest fails every leg
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"ctest exit=1"* ]]
    [[ "$output" == *"$DEVDOC_DIR/Issue-1/analysis/"* ]]
    # Step 11 stays [ ]; no completion log; state's last_step never advanced.
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 ' ' analyze
    run grep -q 'analyze: static + sanitizers complete' "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$status" -ne 0 ]
    grep -qE '^last_step[[:space:]]*=[[:space:]]*5$' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "an unresolvable baseline leaves step 11 UNMARKED through analyze.sh (#314 e2e)" {
    # analyze = shellcheck + the REAL analyzer + a bad baseline: analyze.sh must
    # exit nonzero BEFORE the step-13 mark / state write (so an --auto chain
    # halts), not mark step 13 [x] on a vacuous empty scope.
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not installed"
    _set_analyze shellcheck
    export DEVAGENT_ANALYZE_SHELLCHECK="$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh"
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "no-such-baseline-ref-314"
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"unresolvable"* ]]     # die-only fragment (#314 review)
    # Step 11 stays [ ]; completion log absent; last_step never advanced past 5.
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 ' ' analyze
    run grep -q 'shellcheck (diff-scoped) complete' "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$status" -ne 0 ]
    grep -qE '^last_step[[:space:]]*=[[:space:]]*5$' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "a failed shellcheck scan leaves step 13 UNMARKED through analyze.sh (#675 e2e)" {
    # A bogus SHELLCHECK_OPTS makes shellcheck itself fail with exit 3 — outside
    # 2 and 126+, so a classifier catching only those fails here. Pre-#675 the
    # `|| true` read it as 0 findings and step 13 was marked [x].
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not installed"
    _set_analyze shellcheck
    export DEVAGENT_ANALYZE_SHELLCHECK="$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh"
    printf '#!/usr/bin/env bash\ncd /x\n' > "$SOURCE_DIR/tool.sh"   # untracked: in scope
    local artifact="$DEVDOC_DIR/Issue-1/analysis/${DEVAGENT_DATE_OVERRIDE}-shellcheck.txt"
    run env SHELLCHECK_OPTS=--bogus "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"scan FAILED (exit=3)"* ]]   # die-only fragment
    grep -qx 'shellcheck: exit=3' "$artifact"
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 ' ' analyze
    grep -qE '^last_step[[:space:]]*=[[:space:]]*5$' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
    run grep -cE '^(total findings in scoped files|NEW findings):' "$artifact"
    [ "$status" -eq 1 ]
    run grep -c 'shellcheck (diff-scoped) complete' "$DEVDOC_DIR/Issue-1/checklist.md"
    [ "$status" -eq 1 ]
    # Recovery: the die message's own remedy (fix the setting, re-run) marks it.
    run env -u SHELLCHECK_OPTS "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 x analyze
    grep -q 'shellcheck (diff-scoped) complete' "$DEVDOC_DIR/Issue-1/checklist.md"
    grep -qx 'shellcheck: exit=1' "$artifact"
    run grep -c 'exit=3' "$artifact"
    [ "$status" -eq 1 ]
}

# ---- #885: self-marks by name -----------------------------------------------
@test "#885 analyze marks its row by name on a checklist whose row number differs" {
    shift_steps_from "$DEVDOC_DIR/Issue-1/checklist.md" analyze     # analyze is now 14
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"refusing to mark"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 14 x analyze
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 15 ' ' draftmr
    grep -q '^last_step[[:space:]]*=[[:space:]]*"14"' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

@test "#885 analyze = none skips its row by name on a checklist whose row number differs" {
    _set_analyze none
    shift_steps_from "$DEVDOC_DIR/Issue-1/checklist.md" analyze
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    [[ "$output" != *"refusing to mark"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 14 '-' analyze
    grep -q '^last_step[[:space:]]*=[[:space:]]*"14"' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"
}

# ---- #692: a failed re-run reopens step 13 -----------------------------------

_state_last_step() { grep -E '^last_step[[:space:]]*=' "$HOME/.claude/devagent/state/$TEST_PROJECT.toml"; }
_failed_log_lines() { grep -c 'analyze: failed: ' "$DEVDOC_DIR/Issue-1/checklist.md" || true; }
# _stub_family <static|sanitizers> <rc> - a fake leg that logs its call and exits <rc>.
_stub_family() {
    local tag=static; [ "$1" = static ] || tag=san
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit %s\n' "$tag" "$DEVAGENT_STUB_LOG" "$2" \
        > "$DEVAGENT_TMP/fake-scripts/analyze-$1.sh"
}
# _real_shellcheck_family - the real analyzer over one untracked file with a finding.
_real_shellcheck_family() {
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not installed"
    _set_analyze shellcheck
    export DEVAGENT_ANALYZE_SHELLCHECK="$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh"
    printf '#!/usr/bin/env bash\ncd /x\n' > "$SOURCE_DIR/tool.sh"
}
_analyze() { run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1; }

@test "a failed shellcheck re-run clears an earlier [x] on step 13 (#692 e2e)" {
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    _real_shellcheck_family
    _analyze
    [ "$status" -eq 0 ]
    assert_step "$cl" 13 x analyze
    DEVAGENT_DATE_OVERRIDE=1999-01-03 SHELLCHECK_OPTS=--bogus _analyze
    [ "$status" -eq 1 ]
    [[ "$output" == *"scan FAILED (exit=3)"* ]]
    [[ "$output" == *"analyze.sh: step 13 (analyze) is pending [ ]: the shellcheck family exited 1"* ]]
    assert_step "$cl" 13 ' ' analyze
    [ "$(_failed_log_lines)" -eq 1 ]
    grep -qF 'analyze: failed: the shellcheck family exited 1; this step is pending [ ]' "$cl"
    [[ "$(_state_last_step)" == *'"13"'* ]]
}

@test "a failing sanitizer leg on re-run clears an earlier [x] on step 13 (#692)" {
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    _analyze
    [ "$status" -eq 0 ]
    assert_step "$cl" 13 x analyze
    _stub_family sanitizers 1
    _analyze
    [ "$status" -eq 1 ]
    assert_step "$cl" 13 ' ' analyze
    [ "$(_failed_log_lines)" -eq 1 ]
    grep -qF 'analyze: failed: the cmake family exited 1; this step is pending [ ]' "$cl"
    [[ "$(_state_last_step)" == *'"13"'* ]]
}

@test "a failing static leg skips the sanitizers and keeps its exit status (#692)" {
    _stub_family static 5
    _analyze
    [ "$status" -eq 5 ]
    grep -q '^static ' "$DEVAGENT_STUB_LOG"
    run grep -c '^san ' "$DEVAGENT_STUB_LOG"
    [ "$status" -eq 1 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 ' ' analyze
    grep -qF 'analyze: failed: the cmake family exited 5;' "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "a death before the artifact header on a re-run also clears [x] (#692)" {
    # preship-evidence's declared blind spot: no artifact is written, so this row is the
    # one record of the failure.
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    _real_shellcheck_family
    mark_step "$cl" 13 x
    devagent_state_set "$HOME/.claude/devagent/state/$TEST_PROJECT.toml" baseline_sha "no-such-baseline-ref-692"
    DEVAGENT_DATE_OVERRIDE=1999-01-03 _analyze
    [ "$status" -ne 0 ]
    [ ! -e "$DEVDOC_DIR/Issue-1/analysis/1999-01-03-shellcheck.txt" ]
    assert_step "$cl" 13 ' ' analyze
    [ "$(_failed_log_lines)" -eq 1 ]
}

@test "a failed run leaves a [!] row for unstuck (#692)" {
    # unstuck.sh dies on a STUCK file with no [!] row, so the mark has to stay.
    local cl="$DEVDOC_DIR/Issue-1/checklist.md"
    mark_step "$cl" 13 '!'
    printf 'stuck on step 13\n' > "$DEVDOC_DIR/Issue-1/STUCK"
    _stub_family static 1
    _analyze
    [ "$status" -eq 1 ]
    assert_step "$cl" 13 '!' analyze
    grep -qF 'analyze: failed: the cmake family exited 1; this step stays [!]' "$cl"
    [[ "$output" == *"analyze.sh: step 13 (analyze) stays [!]: the cmake family exited 1"* ]]
    run "$DEVAGENT_ROOT/scripts/unstuck.sh" "$TEST_PROJECT"
    [ "$status" -eq 0 ]
    [ ! -e "$DEVDOC_DIR/Issue-1/STUCK" ]
}

@test "an analyze key that cannot be read stops the step before any analyzer (#692)" {
    printf '\n[project.%s.analyze]\nmode = "none"\n' "$TEST_PROJECT" >> "$HOME/.claude/devagent/config.toml"
    _analyze
    [ "$status" -eq 1 ]
    [[ "$output" == *"cannot read the analyze key of [project.$TEST_PROJECT]"* ]]
    [ ! -s "$DEVAGENT_STUB_LOG" ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 ' ' analyze
}

# ---- #1066: the log line names the legs that ran ------------------------------------

_real_analyzer() {
    command -v shellcheck >/dev/null 2>&1 || skip "shellcheck not installed"
    _set_analyze shellcheck
    export DEVAGENT_ANALYZE_SHELLCHECK="$DEVAGENT_ROOT/scripts/analyze-shellcheck.sh"
}

@test "flake8 missing with a *.py changed: step 13 is done and the log says the leg did not run (#1066 e2e)" {
    _real_analyzer
    load 'lib/doctor-harness'
    curated_path_without flake8
    if command -v flake8; then false; fi
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 x analyze
    grep -qF 'analyze: shellcheck (diff-scoped) complete; legs: shellcheck not run (no shell file changed), sc2314 not run (no *.bats changed), flake8 not run (flake8 not found on PATH); sanitizers skipped:' \
        "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "the log line names the legs that ran (#1066)" {
    _real_analyzer
    load 'lib/flake8-stub'
    printf '#!/usr/bin/env bash\necho a\n' > "$SOURCE_DIR/a.sh"
    printf '#!/usr/bin/env bats\n@test t { ! grep -q x /dev/null; }\n' > "$SOURCE_DIR/a.bats"
    printf 'x = 1\n' > "$SOURCE_DIR/a.py"
    _stub_flake8 0
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -qE 'analyze: shellcheck \(diff-scoped\) complete; legs: shellcheck exit=0, sc2314 exit=1, flake8 exit=0; sanitizers skipped: none exist for bash \(bats suite is the dynamic coverage\)$' \
        "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "with no artifact to read the log line names no legs (#1066)" {
    # Green before #1066 by design: the line an analyzer without legs has always had.
    _set_analyze shellcheck
    _stub_shellcheck_analyzer
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    grep -qE 'analyze: shellcheck \(diff-scoped\) complete; sanitizers skipped: none exist for bash \(bats suite is the dynamic coverage\)$' \
        "$DEVDOC_DIR/Issue-1/checklist.md"
}

@test "a failed flake8 leaves step 13 unmarked, and its last remedy marks it (#1066 e2e)" {
    _real_analyzer
    load 'lib/flake8-stub'
    printf 'x = 1\n' > "$SOURCE_DIR/m.py"
    _stub_flake8 2
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -ne 0 ]
    [[ "$output" == *"flake8 scan FAILED (exit=2)"*"take flake8 off PATH"* ]]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 ' ' analyze
    load 'lib/doctor-harness'
    curated_path_without flake8
    run "$DEVAGENT_ROOT/scripts/analyze.sh" "$TEST_PROJECT" Issue-1
    [ "$status" -eq 0 ]
    assert_step "$DEVDOC_DIR/Issue-1/checklist.md" 13 x analyze
}
